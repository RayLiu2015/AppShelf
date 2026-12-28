"""Optional 90-second, end-to-end check of the installed timer using a disposable home."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import time

app = Path(__file__).resolve().parents[1]/".build/应用架.app/Contents/MacOS/AppShelf"
with tempfile.TemporaryDirectory(prefix="appshelf-auto-") as tmp:
    home = Path(tmp).resolve()
    library = home/"Library/Application Support/AppShelf/library.json"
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
        first = entries(1,15)
        assert len(first)==1 and first[0]["name"]=="AppShelf Sample Game"
        print("启动自动收录通过",flush=True)
        for folder in (home/"Documents/Claude",home/".gemini/antigravity/scratch/demo"):
            folder.mkdir(parents=True)
            (folder/"new.html").write_text("<title>AppShelf Next Game</title>")
            (folder/"local.html").write_text("<title>Local report</title>")
        final = entries(2,130)
        assert len(final)==2 and len({i["id"] for i in final})==2
        new = next(i for i in final if i["name"]=="AppShelf Next Game")
        assert set(new["discovery"]["origins"])=={"Claude","Antigravity"}
        print("运行期间自动收录通过，跳过本地网页，同一游戏跨工具只入库一次，耗时",round(time.monotonic()-started),"秒")
    finally:
        if proc.poll() is None:
            proc.terminate()
            proc.wait(timeout=10)
