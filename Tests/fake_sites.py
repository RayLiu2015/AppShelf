"""Read-only stand-in for codex app-server in a disposable home."""
import json
from pathlib import Path
import sys

assert sys.argv[1:] == ["app-server","--stdio","--disable","hooks"]
home = Path.home()
pages = json.loads((home/"pages.json").read_text())
for line in sys.stdin:
    msg = json.loads(line)
    method, params = msg["method"],msg["params"]
    with (home/"calls.log").open("a") as log:
        print(method,file=log)
    if method=="initialize":
        result = {}
    elif method=="initialized":
        continue
    elif method=="thread/start":
        assert params["ephemeral"] and params["sandbox"]=="read-only"
        assert Path(params["cwd"]).resolve() == Path.cwd().resolve()
        result = {"thread":{"id":"test"}}
    elif method=="mcpServer/tool/call":
        assert params["server"]=="codex_apps" and params["tool"]=="sites.list_sites"
        assert params["threadId"]=="test" and params["arguments"]["role"]=="owner"
        page = pages[params["arguments"].get("cursor","first")]
        if page == "approval":
            print(json.dumps({"id":77,"method":"mcpServer/elicitation/request","params":{}}),flush=True)
            continue
        if page == "error":
            result = {"isError":True,"content":[{"text":"never-display"}]}
        else:
            result = {"structuredContent":page}
    else:
        raise AssertionError("unexpected method")
    print(json.dumps({"id":msg["id"],"result":result}),flush=True)
