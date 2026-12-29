"""Optional 90-second, end-to-end check of the installed timer using a disposable home."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
from test_site_sync import fake_cli, SITE
import base64
import hashlib

app = Path(__file__).resolve().parents[1]/".build/应用架.app/Contents/MacOS/AppShelf"
with tempfile.TemporaryDirectory(prefix="appshelf-auto-") as tmp:
    # Match Foundation's spelling of the home path (/var, not /private/var) for discovery keys.
    home = Path(tmp)
    library = home/"Library/Application Support/AppShelf/library.json"
    interpreters = home/".local/bin"
    interpreters.mkdir(parents=True)
    (interpreters/"python3.12").symlink_to(sys.executable)
    fake_cli(home)
    art = dict(SITE,id="art",title="Icon Sample",current_live_url="https://icon-sample.chatgpt.site")
    (home/"pages.json").write_text(json.dumps({"first":{"items":[SITE,art],"cursor":None}}))
    page = home/"Developer/icon-sample/index.html"
    page.parent.mkdir(parents=True)
    page.write_text('<title>Icon Sample</title><link rel="icon" href="/mark.svg">')
    mark = page.with_name("mark.svg")
    svg = '<svg xmlns="http://www.w3.org/2000/svg" width="32" height="32"><rect width="32" height="32" fill="blue"/></svg>'
    mark.write_text(svg)
    rendered = home/"Library/Caches/local.appshelf.launcher/WebsiteIcons"/(hashlib.sha256(b"site:art").hexdigest()+".png")
    # Seed the icon cache so the disposable app never requests a website.
    icons = library.parent/"WebsiteIcons"
    icons.mkdir(parents=True)
    (icons/(hashlib.sha256(b"site:demo").hexdigest()+".png")).write_bytes(base64.b64decode(
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII="))
    codex = home/"Documents/Codex/Session/outputs"
    codex.mkdir(parents=True)
    (codex/"hello.html").write_text("<title>AppShelf Sample Game</title>")
    (codex/"preview.html").write_text("<title>AppShelf Preview</title>")
    env = dict(os.environ,HOME=str(home),CFFIXED_USER_HOME=str(home),CODEX_HOME=str(home/".codex"))
    started = time.monotonic()
    proc = subprocess.Popen([app],env=env,cwd=home,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)

    def entries(expected, timeout):
        limit = time.monotonic()+timeout
        while time.monotonic()<limit and proc.poll() is None:
            if library.is_file():
                rows = json.loads(library.read_bytes())["items"]
                if len(rows) >= expected:
                    return rows
            time.sleep(0.5)
        raise RuntimeError("Timed out waiting for automatic discovery")

    try:
        first = entries(3,15)
        assert len(first)==3 and {row["name"] for row in first}=={"AppShelf Sample Game","Practice","Icon Sample"}
        phone = next(row for row in first if row["name"]=="Practice")
        assert phone["target"]==SITE["current_live_url"] and not phone["extras"]
        print("启动自动收录通过，账号站点无本地文件、无本机发布记录",flush=True)
        for _ in range(40):
            if rendered.exists():
                break
            time.sleep(0.25)
        old_icon = rendered.read_bytes()
        assert old_icon.startswith(b"\x89PNG")
        mark.write_text(svg.replace("blue","red"))
        for folder in (home/"Documents/Claude",home/".gemini/antigravity/scratch/demo"):
            folder.mkdir(parents=True)
            (folder/"new.html").write_text("<title>AppShelf Next Game</title>")
            (folder/"local.html").write_text("<title>Local report</title>")
        site = home/"Developer/practice"
        (site/".openai").mkdir(parents=True)
        (site/".openai/hosting.json").write_text('{"project_id":"demo"}')
        (site/"index.html").write_text("<title>Practice</title>")
        (site/"favicon.svg").write_text('<svg xmlns="http://www.w3.org/2000/svg" width="32" height="32"><circle cx="16" cy="16" r="12" fill="blue"/></svg>')
        final = entries(4,130)
        assert len(final)==4 and len({i["id"] for i in final})==4
        new = next(i for i in final if i["name"]=="AppShelf Next Game")
        assert set(new["discovery"]["origins"])=={"Claude","Antigravity"}
        live = next(i for i in final if i["name"]=="Practice")
        assert live["id"]==phone["id"] and live["target"]==phone["target"]
        assert live["extras"] == [{"name":"打开本地副本","target":"~/Developer/practice/index.html"}]
        assert (home/"calls.log").read_text().count("mcpServer/tool/call")==1
        for _ in range(40):
            if rendered.read_bytes() != old_icon:
                break
            time.sleep(0.25)
        assert rendered.read_bytes() != old_icon
        print("无发布声明的已关联站点只替换同名 SVG 后，运行中的应用自动更新图标")
        print("定时收录通过，线上站点与本地副本合并，普通网页跳过，游戏去重，耗时",round(time.monotonic()-started),"秒")
    finally:
        if proc.poll() is None:
            proc.terminate()
            proc.wait(timeout=10)
