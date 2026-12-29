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

    def publication(self, tool, result, stamp=1):
        with sqlite3.connect(self.codex/"thread_history_1.sqlite") as db:
            db.execute("CREATE TABLE IF NOT EXISTS thread_items(item_type,created_at_ms,item_json)")
            data=dict(tool="sites."+tool,server="codex_apps",result={"structuredContent":result},status="completed")
            db.execute("INSERT INTO thread_items VALUES('mcpToolCall',?,?)",(stamp,json.dumps(data)))

    def test_published_snapshot(self):
        url="https://word-notes-abc123.user.chatgpt.site"
        publish=dict(project_id="study",title="Word Notes",url=url,type="publish",status="succeeded")
        self.publication("save_version_and_deploy_private",publish)
        self.write("Developer/word-notes/index.html","<title>Word Notes</title>")
        self.write("Developer/word-notes/guide.html","<title>Help</title>")
        self.write("Developer/other/index.html","<title>Word Notes</title><p>Different project</p>")
        self.assertEqual(self.scan(sites=False),[])
        cache=self.home/"Library/Application Support/AppShelf/site-index.json"
        self.assertFalse(cache.exists())
        one,=self.scan()
        self.assertEqual(one["target"],url)
        self.assertEqual(one["project"],"~/Developer/word-notes")
        self.assertEqual(one["origins"],["Codex Sites","本机"])
        self.assertIn("site:study",one["keys"])
        self.assertEqual(one["extras"],[dict(name="打开本地副本",target="~/Developer/word-notes/index.html")])
        self.assertEqual(one["iconSource"],dict(project=one["project"],page=one["extras"][0]["target"]))
        self.assertEqual(self.scan(),[one])
        self.assertEqual(len(self.scan(localPages=True)),3)
        self.assertEqual(cache.stat().st_mode & 0o777,0o600)
        self.publication("get_site",dict(id="study",title="Word Notes",status="active",current_user_role="owner",
                                         current_live_url=None,current_preview_url=url),2)
        self.assertEqual(self.scan(),[])

    def test_icon_source_uses_the_matched_export(self):
        self.publication("get_site",dict(id="demo",title="Practice",status="active",current_user_role="owner",
                                         current_live_url="https://practice.chatgpt.site"))
        self.write("Developer/study-site/.openai/hosting.json",'{"project_id":"demo"}')
        self.write("Developer/study/index.html","<title>Practice</title>")
        one,=self.scan()
        self.assertEqual(one["project"],"~/Developer/study-site")
        self.assertEqual(one["iconSource"],dict(project="~/Developer/study",page="~/Developer/study/index.html"))
        self.write("Developer/study/index.html","<title>Unrelated</title>")
        one,=self.scan()
        self.assertNotIn("iconSource",one)

    def test_site_identity_and_ambiguity(self):
        def site(key,host):
            return dict(id=key,title="Notes",status="active",current_user_role="owner",
                        current_live_url="https://"+host+".chatgpt.site")
        a,b=site("first","notes-abc123"),site("second","notes-abc456")
        self.publication("list_sites",dict(items=[a,b]))
        for project,key in [("One","first"),("Two","second"),("Mirror","first")]:
            self.write("Developer/"+project+"/.openai/hosting.json",json.dumps({"project_id":key}))
            self.write("Developer/"+project+"/index.html","<title>Identical template</title>")
        self.write("Developer/notes/index.html","<title>Notes</title>")
        items=self.scan(localPages=True)
        self.assertEqual(len(items),3)
        self.assertEqual({i["target"] for i in items},{a["current_live_url"],b["current_live_url"],"~/Developer/notes/index.html"})
        first=next(i for i in items if "site:first" in i["keys"])
        self.assertEqual({copy["target"] for copy in first["extras"]},
                         {"~/Developer/One/index.html","~/Developer/Mirror/index.html"})
        self.assertNotIn("site:second",first["keys"])
        self.publication("get_site",b | dict(status="suspended"),2)
        self.write("Developer/notes/.openai/hosting.json",'{"project_id":"unknown"}')
        one,=self.scan()
        self.assertEqual(len(one["extras"]),2)
        linked=self.home/"Developer/notes/.openai/hosting.json"
        linked.unlink()
        linked.symlink_to(self.home/"Developer/One/.openai/hosting.json")
        self.assertEqual(self.scan(),[one])
        self.publication("get_site",a | dict(current_live_url="https://renamed.chatgpt.site"),3)
        renamed,=self.scan()
        self.assertEqual(renamed["target"],"https://renamed.chatgpt.site")
        self.assertEqual(renamed["extras"],one["extras"])

    def test_no_preview_or_untrusted_site(self):
        site=dict(id="preview",title="Draft",status="active",current_user_role="owner",
                  url="https://draft.chatgpt.site",expected_url="https://draft.chatgpt.site")
        self.publication("list_sites",dict(items=[site,site|dict(id="shared",current_user_role="editor",
                        current_live_url="https://shared.chatgpt.site")]))
        for i,url in enumerate(["https://user@one.chatgpt.site","https://one.chatgpt.site/?secret",
                                "https://one.chatgpt.site/preview","https://one.chatgpt.site.evil.test",
                                "https://a\nb.chatgpt.site","https://one.chatgpt.site:8080"]):
            self.publication("get_site",site|dict(id=str(i),current_live_url=url))
        publish=dict(project_id="failed",title="Fail",type="publish",status="failed",url="https://bad.chatgpt.site")
        self.publication("get_deployment_status",publish)
        self.publication("get_deployment_status",publish|dict(type="preview",status="succeeded"))
        self.assertEqual(self.scan(),[])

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
        self.assertEqual(one["extras"],[dict(name="打开本地副本",target="~/Documents/Codex/project/dist/index.html")])
        self.assertEqual(one["iconSource"],dict(project=one["project"],page=one["extras"][0]["target"]))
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
