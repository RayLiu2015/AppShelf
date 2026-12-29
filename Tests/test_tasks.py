"""Offline integration tests. Use a private home, fake model CLIs and synthetic tasks."""
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shlex
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import tomllib
import unittest


ROOT = Path(__file__).resolve().parent.parent
PROMPT = '原任务 "run" 🪴\n$(touch SHOULD_NOT_EXIST)\nstatus = "ACTIVE"\n\t保留反斜杠 \\'
RULE = "FREQ=WEEKLY;BYDAY=MO,WE;BYHOUR=9,17;BYMINUTE=15;BYSECOND=0"


class TaskTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory(prefix="AppShelf ' 任务 ")
        self.addCleanup(folder.cleanup)
        self.home = Path(folder.name).resolve()
        self.root = self.home / ".codex"
        self.env = dict(os.environ, HOME=str(self.home), CODEX_HOME=str(self.root))
        self.runner = self.home / "task-runner"
        shutil.copy(ROOT / "Scripts/task-runner", self.runner)
        shutil.copy(ROOT / "Sources/task_bridge.py", self.home)
        self.bin = self.home / ".local/bin"
        self.bin.mkdir(parents=True)
        (self.bin/"python3.12").symlink_to(sys.executable)
        self.install("agy", '''
import sys,json
if "models" in sys.argv:
    print("gemini-test\\tGemini Test")
else:
    assert sys.argv[sys.argv.index("--model")+1] == "gemini-test"
    assert "--dangerously-skip-permissions" not in sys.argv
    prompt = json.load(sys.stdin)["message"]["content"]
    assert prompt not in str(sys.argv)
    print(json.dumps({"event":"init","conversation_id":"cli-test","init":{"model":"gemini-test"}}))
    for state in ["running","done"]:
        print(json.dumps({"event":"step_update","step_update":{"step_index":1,"tool_name":"read","state":state}}))
    print(json.dumps({"event":"result","result":{"conversation_id":"cli-test","status":"SUCCESS","response":"agy:" + prompt}}))
''')
        self.install("dsh", '''
import sys,json,pathlib
if "--dump-config-schema" in sys.argv:
    print(json.dumps({"x-cordis":{"entries":[{"id":"llm-deepseek","configRef":"#/$defs/x"},
        {"id":"deepseek-account","name":"test-account"}]},
        "$defs":{"x":{"anyOf":[{"properties":{"models":{"default":[{"id":"deepseek-test","name":"DS"}]}}}]}}}))
    sys.exit(1)
elif "--dump-config" in sys.argv:
    print("- id: agent-default-model\\n    provider: deepseek-account\\n    model: deepseek-test")
else:
    patch = pathlib.Path(sys.argv[sys.argv.index("--patch")+1]).read_text()
    assert 'model: "deepseek-test"' in patch and "test-account" in patch and sys.argv[-1] == "-"
    print("dsh:" + sys.stdin.read())
''')
        self.file = self.config("test")
        self.before = self.file.read_bytes()

    def install(self, name, body):
        cli = self.bin / name
        cli.write_text("#!/usr/bin/env python3\n" + body)
        cli.chmod(0o700)

    def config(self, key, heartbeat=False):
        path = self.root / "automations" / key / "automation.toml"
        path.parent.mkdir(parents=True)
        fields = dict(version=1, id=key, kind="heartbeat" if heartbeat else "cron", name="示例",
                      prompt=PROMPT, model_prompt_sha256=hashlib.sha256(PROMPT.encode()).hexdigest(),
                      status="ACTIVE", rrule=RULE, created_at=1, updated_at=2, future_field=True)
        if heartbeat:
            fields.update(target_thread_id="thread")
        else:
            fields.update(model="native", reasoning_effort="high", cwds=[str(self.home)])
        path.write_text("".join(f"{k} = {json.dumps(v,ensure_ascii=False)}\n" for k, v in fields.items()) +
                        '# preserve comment\nnotification_policy = "failed_runs_only"\n')
        return path

    def call(self, *args, value=None, ok=True):
        proc = subprocess.run(args, cwd=self.home, env=self.env, text=True,
                              input=json.dumps(value), capture_output=True, timeout=25)
        self.assertEqual(proc.returncode == 0, ok, proc.stderr)
        return proc.stdout.strip() if ok else proc.stderr.strip()

    def request(self, *args, **kw):
        return json.loads(self.call(self.runner, *args, **kw))

    def row(self, key="test"):
        return next(x for x in self.request("list")["rows"] if x["id"] == key)

    def save(self, key="test", **changes):
        self.request("save", value=self.row(key) | changes)
        return tomllib.loads((self.root / "automations" / key / "automation.toml").read_text())

    def test_switch_dispatch_restore(self):
        original = tomllib.loads(self.before.decode())
        first = self.save(provider="Antigravity", model="gemini-test")
        self.assertNotIn(PROMPT, first["prompt"])
        self.assertNotIn("model_prompt_sha256", first)
        self.assertEqual(self.row()["prompt"], PROMPT)
        self.assertEqual(first["rrule"], RULE)
        cmd = shlex.split(first["prompt"].splitlines()[-1])
        self.assertEqual(self.call(*cmd), "agy:" + PROMPT)
        receipt = self.row()["receipt"]
        self.assertEqual(receipt["status"], "模型已返回")
        self.assertEqual(receipt["reportedModel"], "gemini-test")
        self.assertEqual(receipt["toolSteps"], 1)
        self.assertLessEqual(receipt["startedAt"],receipt["at"])
        self.assertEqual(set(receipt), {"at","startedAt","status","reportedModel","toolSteps"})
        self.assertFalse((self.home / "SHOULD_NOT_EXIST").exists())
        self.save(status="PAUSED")
        self.call(*cmd, ok=False)
        self.save(status="ACTIVE")
        other = self.save(provider="DeepSeek", model="deepseek-test")
        self.call(*cmd, ok=False)
        new = shlex.split(other["prompt"].splitlines()[-1])
        self.assertEqual(self.call(*new), "dsh:" + PROMPT)
        restored = self.save(provider="Codex", model="")
        self.call(*new, ok=False)
        self.assertEqual(restored | {"updated_at":2}, original)
        self.assertIn("# preserve comment", self.file.read_text())
        backups = list(self.home.glob("Library/Application Support/AppShelf/Tasks/backups/test/*"))
        self.assertIn(self.before, [p.read_bytes() for p in backups])
        self.assertTrue(all(p.stat().st_mode & 0o077 == 0 for p in backups))

    def test_heartbeat(self):
        self.config("heart", True)
        with sqlite3.connect(self.root / "state_5.sqlite") as db:
            db.execute("CREATE TABLE threads(id TEXT,cwd TEXT)")
            db.execute("INSERT INTO threads VALUES (?,?)", ("thread", str(self.home)))
        result = self.save("heart", provider="Antigravity", model="gemini-test")
        self.assertEqual(result["target_thread_id"], "thread")
        self.assertNotIn("model",result)
        self.assertEqual(self.call(*shlex.split(result["prompt"].splitlines()[-1])), "agy:" + PROMPT)
        changed = self.save("heart", prompt="全新任务")
        self.assertEqual(self.row("heart")["prompt"], "全新任务")
        self.assertNotIn("model_prompt_sha256", self.save("heart", provider="Codex", model=""))
        self.assertEqual(changed["rrule"], RULE)

    def test_invalid_or_stale_edits(self):
        stale = self.row()
        for invalid in (dict(model="--unsafe", provider="DeepSeek"), dict(id="../test"),
                        dict(rule="bad"),dict(status="BROKEN"),dict(prompt=" ")):
            self.call(self.runner, "save", value=stale | invalid, ok=False)
        self.assertEqual(self.file.read_bytes(), self.before)
        self.save(name="更新",rule="FREQ=DAILY;BYHOUR=10;BYMINUTE=30;BYSECOND=0")
        self.call(self.runner, "save", value=stale, ok=False)
        self.assertEqual(self.row()["name"], "更新")
        self.file.rename(self.home / "saved")
        self.file.symlink_to(self.home / "saved")
        self.call(self.runner, "save", value=stale, ok=False)

    def test_failed_execution_and_modified_wrapper(self):
        cfg = self.save(provider="Antigravity",model="gemini-test")
        cmd = shlex.split(cfg["prompt"].splitlines()[-1])
        self.install("agy", 'import sys; print("sensitive",file=sys.stderr);sys.exit(7)')
        message = self.call(*cmd, ok=False)
        self.assertIn("7", message)
        self.assertNotIn("sensitive",message)
        self.assertEqual(self.row()["receipt"]["status"], "调用失败")
        self.file.write_text(self.file.read_text().replace("仅执行","改为执行"))
        self.assertTrue(self.row()["warning"])
        self.call(*cmd, ok=False)

    def test_sync_and_account_protection(self):
        dbpath = self.root / "sqlite/codex.db"
        dbpath.parent.mkdir()
        with sqlite3.connect(dbpath) as db:
            db.execute("""CREATE TABLE automations(id, status, next_run_at, last_run_at, updated_at,
                       account_id, user_id, installation_id, legacy_automation_id, name, prompt, rrule)""")
            db.execute("INSERT INTO automations VALUES (?,?,?,?,?,?,?,?,?,?,?,?)",
                       ("test", "ACTIVE", 30000, 10000, 2, None, None, None, None, "示例", PROMPT, RULE))
        original = dbpath.read_bytes()
        self.assertTrue(self.row()["synced"])
        self.assertEqual(self.row()["next"], 30000)
        self.save(status="PAUSED")
        self.assertFalse(self.row()["synced"])
        self.assertEqual(original, dbpath.read_bytes())
        with sqlite3.connect(dbpath) as db:
            db.execute("UPDATE automations SET account_id = 'other'")
        self.assertTrue(self.row()["warning"])
        self.call(self.runner, "save", value=self.row() | {"status":"ACTIVE"}, ok=False)

    def test_unsupported_model_and_mismatched_result(self):
        cfg = self.save(provider="Antigravity",model="gemini-test")
        cmd = shlex.split(cfg["prompt"].splitlines()[-1])
        for model, session in [("fallback","a"),("gemini-test","b"),(None,"a"),("gemini-test",None)]:
            with self.subTest(model=model, session=session):
                events = [{"event":"result","result":{"conversation_id":session,"status":"SUCCESS","response":"APPSHELF_OK"}}]
                if model:
                    events.insert(0,{"event":"init","conversation_id":"a" if session else None,"init":{"model":model}})
                self.install("agy", "\n".join("print("+repr(json.dumps(event))+")" for event in events))
                self.call(*cmd,ok=False)
                receipt = self.row()["receipt"]
                self.assertEqual(receipt["status"],"调用失败")
                self.assertEqual(receipt.get("reportedModel"),model)
                self.call(self.runner,"probe","Antigravity","gemini-test",ok=False)

    def test_antigravity_denial_is_not_a_success_or_empty_reply(self):
        cfg = self.save(provider="Antigravity", model="gemini-test")
        cmd = shlex.split(cfg["prompt"].splitlines()[-1])
        private = "do-not-store-this-command"
        actions = [{"tool":"Bash", "command":private}]
        cases = [
            ("SUCCESS", "", actions, "权限受阻"),
            ("SUCCESS", "APPSHELF_OK", actions, "权限受阻"),
            ("ERROR", private, actions, "权限受阻"),
            ("ERROR", private, [], "调用失败"),
            ("SUCCESS", "  ", [], "未收到正文"),
            ("SUCCESS", None, None, "未收到正文"),
            ("SUCCESS", "APPSHELF_OK", [], "模型已返回"),
        ]
        for status, reply, denied, expected in cases:
            with self.subTest(status=status, reply=reply, denied=bool(denied)):
                step = dict(step_index=63, tool_name="run_command", tool_info={"error":private})
                events = [
                    dict(event="init", conversation_id="a", init=dict(model="gemini-test")),
                    dict(event="step_update", step_update=step | {"state":"ACTIVE"}),
                    dict(event="step_update", step_update=step | {"state":"ERROR" if denied else "DONE"}),
                    dict(event="result", result=dict(conversation_id="a", status=status,
                                                      response=reply, denied_actions=denied)),
                ]
                self.install("agy", "\n".join("print("+repr(json.dumps(event))+")" for event in events))
                success = expected == "模型已返回"
                message = self.call(*cmd, ok=success)
                if denied:
                    self.assertIn("授权", message)
                self.assertNotIn(private, message)
                receipt = self.row()["receipt"]
                self.assertEqual(receipt["status"], expected)
                self.assertEqual(receipt["reportedModel"], "gemini-test")
                self.assertEqual(receipt["toolSteps"], 1)
                self.assertEqual(receipt.get("deniedActions"), 1 if denied else None)
                path = self.home / "Library/Application Support/AppShelf/Tasks/receipts" / (cmd[-1]+".json")
                before = path.read_bytes()
                self.assertNotIn(private.encode(), before)
                result = self.call(self.runner,"probe","Antigravity","gemini-test",ok=success)
                self.assertNotIn(private, result)
                self.assertEqual(before, path.read_bytes())

    def test_modified_binding_does_not_change_the_model(self):
        cfg = self.save(provider="Antigravity",model="gemini-test")
        cmd = shlex.split(cfg["prompt"].splitlines()[-1])
        path = self.home / "Library/Application Support/AppShelf/Tasks/bindings" / (cmd[-1]+".json")
        data = json.loads(path.read_bytes())
        path.write_text(json.dumps(data | {"provider":"DeepSeek","model":"deepseek-test"}))
        self.assertTrue(self.row()["warning"])
        self.call(*cmd,ok=False)
        self.assertIsNone(self.row()["receipt"])

    def test_launchd_read_only(self):
        path = self.home / "Library/LaunchAgents/test.plist"
        path.parent.mkdir(parents=True)
        content = plistlib.dumps(dict(Label="org.example.clock",StartInterval=3600,
            StartCalendarInterval=[dict(Hour=10,Minute=5,Weekday=1),dict(Minute=30)],
            ProgramArguments=["/bin/sh","/tmp/demo.sh","private_arg"]))
        path.write_bytes(content)
        row = self.row("test.plist")
        self.assertEqual(row["kind"],"launchd")
        self.assertIn("周一 10:05",row["rule"])
        self.assertIn("*:30",row["rule"])
        self.assertNotIn("private_arg",str(row))
        self.call(self.runner,"save",value=row,ok=False)
        self.assertEqual(path.read_bytes(),content)


if __name__ == "__main__":
    unittest.main()
