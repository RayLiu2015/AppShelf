"""Exercise the actual runner with a synthetic home, CLI and account."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SITE = dict(id="demo",title="Practice",status="active",current_user_role="owner",
            current_live_url="https://practice.chatgpt.site",updated_at="2026-09-02T00:00:00Z",
            current_preview_url="never-display",access_policy={"private":"never-display"})


def fake_cli(home):
    folder = home/".local/bin"
    folder.mkdir(parents=True,exist_ok=True)
    f = folder/"codex"
    f.write_text("#!"+sys.executable+"\n"+(ROOT/"Tests/fake_sites.py").read_text())
    f.chmod(0o700)


class AccountTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name).resolve()
        self.cache = self.home/"Library/Application Support/AppShelf/site-account.json"
        self.runner = self.home/"task-runner"
        shutil.copy(ROOT/"Scripts/task-runner",self.runner)
        for name in ("discover.py","site_sync.py"):
            shutil.copy(ROOT/"Sources"/name,self.home)
        fake_cli(self.home)
        (self.home/".local/bin/python3.12").symlink_to(sys.executable)

    def call(self,cmd,**options):
        env = dict(os.environ,HOME=str(self.home),CODEX_HOME=str(self.home/".codex"))
        result = subprocess.run([self.runner,cmd],input=json.dumps(options),text=True,capture_output=True,
                                env=env,check=True,timeout=10)
        self.assertNotIn("never-display",result.stdout+result.stderr)
        return json.loads(result.stdout)

    def sync(self,first,**pages):
        (self.home/"pages.json").write_text(json.dumps(dict(first=first,**pages)))
        return self.call("sync-sites")

    def test_phone_only_and_copy(self):
        rows = [SITE,SITE|dict(id="editor",current_user_role="editor"),SITE|dict(id="draft",current_live_url=None),
                SITE|dict(id="blocked",disabled_by="openai"),SITE|dict(id="paused",status="suspended"),
                SITE|dict(id="bad",current_live_url="https://temp.chatgpt.site/?token=1")]
        self.assertEqual(self.sync(dict(items=[],cursor="next"),next=dict(items=rows,cursor=None)),{"count":1})
        self.assertNotIn("never-display",self.cache.read_text())
        self.assertEqual(self.cache.stat().st_mode & 0o777,0o600)
        saved=json.loads(self.cache.read_bytes())["sites"]
        self.assertEqual(list(saved),["demo"])
        self.assertEqual(set(saved["demo"]),{"name","url","seen","modified"})
        self.assertFalse((self.home/".codex").exists())
        self.assertFalse(self.call("discover",sites=False)["entries"])
        first,=self.call("discover")["entries"]
        self.assertEqual(first["target"],SITE["current_live_url"])
        self.assertEqual(first["extras"],[])
        local=self.home/"Developer/practice"
        local.mkdir(parents=True)
        (local/"index.html").write_text("<title>Practice</title>")
        merged,=self.call("discover")["entries"]
        self.assertEqual(merged["target"],first["target"])
        self.assertEqual(merged["extras"][0]["target"],"~/Developer/practice/index.html")
        self.assertEqual((self.home/"calls.log").read_text().count("mcpServer/tool/call"),2)

    def test_incomplete_or_failed_preserves_last_success(self):
        self.sync(dict(items=[SITE]))
        before=self.cache.read_bytes()
        for page in ["approval","error",dict(items=[],partial_results=True),dict(items=[],cursor="next"),{}]:
            response=self.sync(dict(items=[],cursor="next"),next=page)
            self.assertIn("error",response)
            self.assertEqual(self.cache.read_bytes(),before)
        (self.home/".local/bin/codex").write_text("#!/bin/sh\nexit 1\n")
        self.assertIn("error",self.call("sync-sites"))
        self.assertEqual(self.cache.read_bytes(),before)

    def test_authoritative_result_and_later_local_publish(self):
        self.sync(dict(items=[SITE]))
        stamp=json.loads(self.cache.read_bytes())["syncedAt"]
        idx=self.cache.with_name("site-index.json")
        def local(seen):
            return dict(name="Desktop",url="https://desktop.chatgpt.site",seen=seen)
        idx.write_text(json.dumps(dict(sites={"demo":local(stamp-1),"stale":local(stamp-1)})))
        one,=self.call("discover")["entries"]
        self.assertEqual(one["name"],"Practice")
        idx.write_text(json.dumps(dict(sites={"new":local(stamp+1)})))
        self.assertEqual(len(self.call("discover")["entries"]),2)
        self.assertEqual(self.sync(dict(items=[])),{"count":0})
        self.assertFalse(self.call("discover")["entries"])


if __name__=="__main__":
    unittest.main()
