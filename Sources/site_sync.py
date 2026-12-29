"""Read the current account's published Sites via the local Codex app server."""
import contextlib
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time

# The runner uses python -I. Import only from the installed app's Resources folder.
sys.path.insert(0, str(Path(__file__).resolve().parent))
from discover import HOME, STORE, live_url


class SyncError(Exception):
    pass


def published_sites(page, stamp):
    """Complete every page before replacing the previous account snapshot."""
    sites, cursors, cursor = {}, set(), None
    while True:
        args = {"role":"owner", "limit":50}
        if cursor:
            args["cursor"] = cursor
        data = page(args)
        if (not isinstance(data,dict) or data.get("partial_results")
                or not isinstance(data.get("items"),list)):
            raise SyncError("Sites 清单不完整，已保留上次结果。")
        for row in data["items"]:
            if not isinstance(row,dict):
                raise SyncError("无法识别 Sites 清单，已保留上次结果。")
            if row.get("current_user_role") != "owner" or row.get("status") != "active" or row.get("disabled_by"):
                continue
            url, key, name = row.get("current_live_url"), row.get("id"), row.get("title")
            if not live_url(url) or not isinstance(key,str) or not key or not isinstance(name,str) or not name.strip():
                continue
            modified = row.get("updated_at")
            sites[key] = dict(name=name.strip(),url=url,seen=stamp,
                              modified=modified if isinstance(modified,str) else None)
        cursor = data.get("cursor")
        if cursor is None:
            return sites
        if not isinstance(cursor,str) or not cursor or cursor in cursors:
            raise SyncError("Sites 分页异常，已保留上次结果。")
        cursors.add(cursor)


def list_account_sites(stamp):
    candidates = (HOME/".local/bin/codex", Path("/opt/homebrew/bin/codex"), Path("/usr/local/bin/codex"))
    cli = next((p for p in candidates if p.is_file() and os.access(p,os.X_OK)),None)
    if cli is None:
        raise SyncError("未找到本机 Codex CLI，已保留上次结果。")
    with tempfile.TemporaryDirectory(prefix="appshelf-sites-") as work:
        # No prompt, model turn, project configuration or approval responses.
        proc = subprocess.Popen([str(cli),"app-server","--stdio","--disable","hooks"],
                                cwd=work,stdin=subprocess.PIPE,stdout=subprocess.PIPE,
                                stderr=subprocess.DEVNULL,text=True,encoding="utf-8",
                                start_new_session=True)
        seq = 0

        def call(method, params):
            nonlocal seq
            seq += 1
            proc.stdin.write(json.dumps(dict(id=seq,method=method,params=params))+"\n")
            proc.stdin.flush()
            for line in proc.stdout:
                obj = json.loads(line)
                if "method" in obj:
                    if "id" in obj:
                        raise SyncError("Sites 需要交互确认，请在 Codex 中检查连接。")
                    continue
                if obj.get("id") != seq:
                    continue
                result = obj.get("result")
                if "error" in obj or not isinstance(result,dict) or result.get("isError"):
                    raise SyncError("Sites 暂时不可用，请检查网络和 Codex 登录状态。")
                return result
            raise SyncError("Codex 连接已结束，已保留上次结果。")

        def timeout(*_):
            raise TimeoutError()

        previous = signal.signal(signal.SIGALRM, timeout)
        signal.alarm(60)
        try:
            call("initialize",dict(clientInfo=dict(name="appshelf",title="AppShelf",version="1.4.0"),
                                   capabilities=dict(explicitGatewayOauth=True)))
            proc.stdin.write('{"method":"initialized","params":{}}\n')
            thread = call("thread/start",dict(cwd=work,ephemeral=True,sandbox="read-only",approvalPolicy="on-request"))
            thread_id = thread["thread"]["id"]

            def page(args):
                result = call("mcpServer/tool/call",dict(threadId=thread_id,server="codex_apps",
                                                       tool="sites.list_sites",arguments=args))
                return result.get("structuredContent")
            return published_sites(page,stamp)
        finally:
            signal.alarm(0)
            signal.signal(signal.SIGALRM, previous)
            with contextlib.suppress(OSError):
                proc.stdin.close()
            proc.stdout.close()
            for sig in (signal.SIGTERM,signal.SIGKILL):
                try:
                    proc.wait(timeout=2)
                    break
                except subprocess.TimeoutExpired:
                    with contextlib.suppress(ProcessLookupError):
                        os.killpg(proc.pid,sig)
            proc.wait(timeout=2)


def sync():
    stamp = time.time_ns()//1_000_000
    sites = list_account_sites(stamp)
    snapshot = json.dumps(dict(syncedAt=stamp,sites=sites),ensure_ascii=False).encode()
    if len(snapshot) >= 4_000_000:
        raise SyncError("Sites 清单过大，已保留上次结果。")
    STORE.mkdir(mode=0o700,parents=True,exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=STORE,delete=False) as tmp:
        try:
            tmp.write(snapshot)
            tmp.flush()
            os.replace(tmp.name,STORE/"site-account.json")
        finally:
            Path(tmp.name).unlink(missing_ok=True)
    return {"count":len(sites)}


if __name__ == "__main__":
    os.umask(0o077)
    try:
        result = sync()
    except SyncError as error:
        result = {"error":str(error)}
    except (TimeoutError,subprocess.TimeoutExpired):
        result = {"error":"Sites 同步超时，已保留上次结果。"}
    except Exception:
        # Never propagate a raw connector response or account fields to the UI.
        result = {"error":"未能更新 Sites 清单，已保留上次结果。"}
    print(json.dumps(result,ensure_ascii=False))
