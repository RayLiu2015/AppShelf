"""Synthetic output trees only. No model requests, apps, user files or remote sites."""
import json
import os
from pathlib import Path
import plistlib
import sqlite3
import subprocess
import sys
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parents[1]/"Sources/discover.py"


class DiscoveryTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.home = Path(temporary.name).resolve()
        self.codex = self.home/".codex"
        self.codex.mkdir()

    def scan(self, **options):
        p = subprocess.run([sys.executable,"-I","-B",str(SCRIPT)],input=json.dumps(options),
                           capture_output=True,text=True,check=True,timeout=15,
                           env=dict(os.environ,HOME=str(self.home),CODEX_HOME=str(self.codex)))
        res = json.loads(p.stdout)
        self.assertEqual(res["issues"],[])
        return res["entries"]

    def write(self, name, text):
        path = self.home/name
        path.parent.mkdir(parents=True,exist_ok=True)
        path.write_text(text)
        return path

    def app(self, base, name, identifier):
        path = self.home/base/(name+".app/Contents")
        exe = self.write(path/"MacOS"/name, "never run")
        exe.chmod(0o700)
        (path/"Info.plist").write_bytes(plistlib.dumps(dict(CFBundleIdentifier=identifier,CFBundleExecutable=name)))

    def test_apps(self):
        self.app("Github/One/.build","本地","test.one")
        self.app("Applications","安装","test.one")
        self.app("Developer/Two","本地","test.two")
        self.app("Applications","Self","local.appshelf.launcher")
        self.app("Applications","Browser helper","com.anthropic.claude-code-url-handler")
        values=self.scan()
        self.assertEqual(len(values),2)
        one=next(v for v in values if v["name"]=="安装")
        self.assertEqual(one["target"],"~/Applications/安装.app")
        self.assertEqual(one["project"],"~/Github/One")

    def test_pages(self):
        body="<title>同名项目</title><main>版本一</main>"
        page=self.write("Documents/Codex/2026/One/site/index.html",body)
        self.write("Documents/Codex/2026/One/charts/start.html","<title>启动</title>")
        self.write("Library/Application Support/Claude/scratch-workspaces/a/b/One/site/index.html",body)
        self.write(".gemini/antigravity/scratch/Two/index.html",body+"two")
        for name in ("node_modules","tests","backup",".git","templates"):
            self.write("Documents/Codex/"+name+"/index.html",name)
        self.write("Documents/Codex/work/denied.html","<title>403 Forbidden</title>")
        (page.parent/"link.html").symlink_to(page)
        values=self.scan(localPages=True)
        self.assertEqual(len(values),2)
        one=next(v for v in values if v["extras"])
        self.assertEqual(one["origins"],["Claude","Codex"])
        self.assertEqual(one["extras"][0]["name"],"启动")
        self.assertEqual(self.scan(localPages=True),values)
        self.assertEqual(self.scan(),[])
        self.write("Documents/Codex/chess.html","<title>国际象棋</title>")
        game,=self.scan()
        self.assertEqual(game["kind"],"游戏")

    def test_renamed_app(self):
        self.app("Github/Daybook/.build","Daybook","local.daybook.first")
        self.app("Documents/Codex/archiveNumber/Daybook/.build","Daybook","app.daybook.desktop")
        self.app("Applications","Installed","local.daybook.first")
        self.app("Developer/Unrelated/.build","Daybook","other.daybook.desktop")
        values = self.scan()
        self.assertEqual(len(values),2)
        merged = next(v for v in values if v["name"]=="Installed")
        self.assertEqual(merged["project"],"~/Github/Daybook")
        self.assertEqual(merged["extras"],[dict(name="Daybook",target="~/Documents/Codex/archiveNumber/Daybook/.build/Daybook.app")])
        self.assertEqual(values,self.scan())

    def test_workspace_and_local_server(self):
        project=self.home/"Work/Example"
        self.write(project/"index.html","<title>棋盘</title>")
        self.write(project/"server.py","PORT=8877")
        self.write(project/"README.md","地址 http://127.0.0.1:8877")
        self.write(".gemini/config/projects/test.json",json.dumps({"projectResources":{"resources":[
            {"gitFolder":{"folderUri":project.as_uri()}}]}}))
        self.assertFalse(self.scan())
        item,=self.scan(localPages=True)
        self.assertEqual(item["target"],"http://127.0.0.1:8877")
        self.assertEqual(item["origins"],["Antigravity"])

    def test_custom_and_project(self):
        pkg=self.write("Manual/Example/package.json",'{"name":"Web","scripts":{"dev":"vite"}}')
        self.assertFalse(self.scan())
        options=dict(folders=[str(pkg.parent)],localPages=True)
        self.assertFalse(self.scan(folders=options["folders"]))
        source,=self.scan(**options)
        self.assertTrue(source["projectOnly"])
        self.write(pkg.parent/"dist/index.html","<title>国际象棋</title>")
        built,=self.scan(**options)
        self.assertFalse(built["projectOnly"])
        self.assertEqual(built["kind"],"游戏")
        self.assertTrue(set(source["keys"]) & set(built["keys"]))

    def test_sites(self):
        path=self.codex/"thread_history_1.sqlite"
        site=dict(id="site",title="网站",current_live_url="https://one.chatgpt.site",status="active",current_user_role="owner")
        def call(db,tool,result,stamp=1):
            data=dict(tool=tool,server="codex_apps",result={"structuredContent":result},status="completed")
            db.execute("INSERT INTO thread_items VALUES('mcpToolCall',?,?)",(stamp,json.dumps(data)))
        with sqlite3.connect(path) as db:
            db.execute("CREATE TABLE thread_items(item_type,created_at_ms,item_json)")
            call(db,"sites.list_sites",dict(items=[site,site|dict(id="other",current_user_role="viewer"),
                site|dict(id="unsafe",current_live_url="https://one.chatgpt.site/?key=private")]))
            call(db,"sites.get_site",site|dict(extra="no-private-data"))
            call(db,"sites.deploy_site_version",dict(project_id="bad",title="bad",type="publish",
                status="failed",url="https://failed.chatgpt.site"))
            db.execute("INSERT INTO thread_items VALUES('userMessage',?,?)",(1,"user text is not JSON"))
        self.write("Documents/Codex/project/.openai/hosting.json",'{"project_id":"site"}')
        self.write("Documents/Codex/project/dist/index.html","<title>local build</title>")
        one,=self.scan()
        self.assertEqual(one["target"],site["current_live_url"])
        self.assertEqual(one["project"],"~/Documents/Codex/project")
        with sqlite3.connect(path) as db:
            call(db,"sites.save_version_and_deploy_private",dict(project_id="new",title="新网站",type="publish",
                 status="succeeded",url="https://new.chatgpt.site"),2)
        self.assertEqual(len(self.scan()),2)
        self.assertEqual(self.scan(sites=False),[])
        self.assertEqual(len(self.scan(sites=False,localPages=True)),1)
        cache=(self.home/"Library/Application Support/AppShelf/site-index.json").read_text()
        for key in ("no-private-data","unsafe","private","other","failed"):
            self.assertNotIn(key,cache)


if __name__ == "__main__":
    unittest.main()
