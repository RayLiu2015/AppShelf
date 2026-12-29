"""Read local project and publication metadata. Never run a discovered file."""
import contextlib
from datetime import datetime
import hashlib
import html
import json
import os
from pathlib import Path
import plistlib
import re
import sqlite3
import sys
import tempfile
from urllib.parse import urlsplit, unquote

HOME = Path.home()
CODEX = Path(os.environ.get("CODEX_HOME") or HOME / ".codex").absolute()
SUPPORT = HOME / "Library/Application Support"
STORE = SUPPORT / "AppShelf"
SKIP = set("""node_modules vendor deps pods carthage __pycache__ cache caches checkouts dist-packages
    site-packages deriveddata intermediates.noindex xcuserdata archive backup backups 回收站 备份
    framework frameworks third_party third-party oh_modules venv coverage reports fixtures fixture tests test
    examples example templates template samples private auto-runs 参考资料 research bower_components reverse apktool raw payload unpacked testchatserver
    build-tools debug-iphoneos release-iphoneos debug-iphonesimulator artifacts-cache""".split())
OUTPUTS = {"dist", "build", "out", ".build", ".output", "public", "web", "site", "www",
           "outputs", "output", "exports", "dashboard", "pages", "html", "release", "artifacts"}
IGNORED_SUFFIXES = {".framework", ".bundle", ".xcodeproj", ".xcworkspace", ".photoslibrary", ".appex",
                    ".plugin", ".xctest", ".xcarchive", ".dSYM", ".playground"}
GAME = re.compile(r'游戏|棋牌|象棋|天平|数独|扫雷|五子棋|贪吃蛇|拼图|俄罗斯方块|消消乐|迷宫|球球|\b(?:game|chess|sudoku|tetris|snake|puzzle)\b', re.I)


def read_json(path, default=None):
    try:
        if not path.is_symlink() and path.stat().st_size < 4_000_000:
            return json.loads(path.read_bytes())
    except (OSError, ValueError):
        pass
    return default


def compact(path):
    if path.is_relative_to(HOME):
        return "~/" + str(path.relative_to(HOME))
    return str(path)


def fingerprint(s):
    return hashlib.sha256(s.encode()).hexdigest()


def file_key(path):
    return "path:" + fingerprint(str(path))


def local_uri(s):
    if not isinstance(s, str):
        return None
    uri = urlsplit(s)
    if uri.scheme == 'file' and not uri.netloc:
        return Path(unquote(uri.path))
    return Path(s) if s.startswith("/") else None


@contextlib.contextmanager
def database(path):
    if not path.is_file() or path.is_symlink():
        raise OSError("missing metadata")
    with contextlib.closing(sqlite3.connect(path.as_uri() + "?mode=ro", uri=True, timeout=0.5)) as db:
        db.execute("pragma query_only=on")
        yield db


def site_rows(db, after):
    # Only return selected fields of completed Sites calls. Do not load messages, arguments,
    # deployment credentials, access lists or authentication fields into the application.
    return db.execute("""
        WITH calls AS MATERIALIZED (
            SELECT rowid AS seq, json_extract(item_json,'$.tool') AS tool
            FROM thread_items
            WHERE rowid > ? AND item_type = 'mcpToolCall' AND instr(item_json,'sites.') > 0
              AND json_valid(item_json)
              AND json_extract(item_json,'$.server')='codex_apps'
              AND json_extract(item_json,'$.status')='completed'
              AND json_extract(item_json,'$.tool') IN ('sites.list_sites','sites.get_site','sites.create_site',
                'sites.update_site_metadata','sites.change_site_slug',
                'sites.save_version_and_deploy_private','sites.deploy_private_site_version',
                'sites.deploy_site_version','sites.get_deployment_status','sites.save_version_and_deploy_site')
        ), results(seq, created_at_ms, tool, obj) AS (
            SELECT seq, created_at_ms, tool, json_extract(item_json,'$.result.structuredContent')
            FROM calls JOIN thread_items AS t ON t.rowid=calls.seq WHERE tool != 'sites.list_sites'
            UNION ALL
            SELECT seq, created_at_ms, tool, value
            FROM calls JOIN thread_items AS t ON t.rowid=calls.seq,
                 json_each(item_json,'$.result.structuredContent.items') AS listing
            WHERE tool = 'sites.list_sites' AND listing.type='object'
        )
        SELECT created_at_ms, tool, coalesce(json_extract(obj,'$.project_id'),json_extract(obj,'$.id')),
            json_extract(obj,'$.title'), CASE WHEN json_extract(obj,'$.type')='publish'
              THEN json_extract(obj,'$.url') ELSE json_extract(obj,'$.current_live_url') END,
            json_extract(obj,'$.status'),json_extract(obj,'$.current_user_role'),json_extract(obj,'$.type'),
            json_extract(obj,'$.updated_at')
        FROM results WHERE obj IS NOT NULL ORDER BY seq
    """, (after,))


def live_url(value):
    # Accept only a published origin. Never cache preview links, paths or credentials.
    return isinstance(value, str) and bool(re.fullmatch(
        r"https://(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+chatgpt\.site/?", value))


def sites(warnings):
    path = STORE / "site-index.json"
    cache = read_json(path, {}) or {}
    if not isinstance(cache,dict) or not isinstance(cache.get("sites"),dict):
        cache = {}
    items = {key:site for key,site in cache.get("sites",{}).items()
             if isinstance(site,dict) and isinstance(site.get("name"),str)
             and isinstance(site.get("seen"),int) and live_url(site.get("url"))}
    try:
        files = [p for p in CODEX.glob("thread_history_*.sqlite") if not p.is_symlink() and p.is_file()]
        if not files:
            return items
        files.sort(key=lambda f:f.stat().st_mtime,reverse=True)
        file = files[0]
        with database(file) as db:
            high = db.execute("SELECT coalesce(max(rowid),0) FROM thread_items").fetchone()[0]
            ident = str(file.stat().st_ino)
            old = cache.get("cursor", 0) if cache.get("db") == ident else 0
            if not isinstance(old,int) or len(items) != len(cache.get("sites",{})):
                old = 0
            # In-progress rows can be completed in place after first observation.
            for stamp, tool, key, name, url, state, role, kind, modified in site_rows(db, max(0,old-800) if old<=high else 0):
                if not isinstance(key,str) or not key or not isinstance(stamp,int) or stamp < items.get(key,{}).get("seen",0):
                    continue
                if tool in ("sites.get_site","sites.list_sites","sites.create_site",
                            "sites.update_site_metadata","sites.change_site_slug"):
                    if state in ("suspended","deleting") or (role and role!="owner") or (state=="active" and role=="owner" and not url):
                        items.pop(key,None)
                        continue
                    if state != "active" or (role!="owner" and tool!="sites.create_site"):
                        continue
                elif state != "succeeded" or kind != "publish" or role not in (None,"owner"):
                    continue
                if not live_url(url) or not isinstance(name,str) or not name.strip():
                    continue
                items[key] = dict(name=name.strip(), url=url, seen=stamp, modified=modified)
        fresh = dict(sites=items, cursor=high, db=ident)
        if high != old or not path.exists() or fresh != cache:
            STORE.mkdir(mode=0o700, parents=True, exist_ok=True)
            with tempfile.NamedTemporaryFile(dir=STORE,delete=False) as tmp:
                tmp.write(json.dumps(fresh,ensure_ascii=False).encode())
            os.replace(tmp.name,path)
    except (sqlite3.Error, OSError, ValueError, TypeError):
        warnings.append("无法更新 Codex Sites 本机索引，保留已收录的站点。")
    return items


def account_sites(local, warnings):
    # A complete owner listing takes precedence over old desktop history. Keep
    # local publications made after the request started until the next refresh.
    path = STORE/"site-account.json"
    if not path.exists():
        return local
    snapshot = read_json(path)
    if (not isinstance(snapshot,dict) or not isinstance(snapshot.get("syncedAt"),int)
            or not isinstance(snapshot.get("sites"),dict)):
        warnings.append("无法读取 Sites 账号清单，请重新同步。")
        return local
    stamp = snapshot["syncedAt"]
    result = {}
    for key,site in snapshot["sites"].items():
        if (isinstance(site,dict) and key and isinstance(site.get("name"),str)
                and site.get("seen")==stamp and live_url(site.get("url"))):
            result[key] = site
    result.update({k:s for k,s in local.items() if s["seen"]>stamp})
    return result


def workspace_roots():
    # Resolve paths from project metadata only. Generic home folders are never traversal roots.
    states = sorted(CODEX.glob("state_*.sqlite"),key=lambda f:f.stat().st_mtime,reverse=True)
    if states:
        with contextlib.suppress(sqlite3.Error, OSError):
            with database(states[0]) as db:
                for (cwd,) in db.execute("SELECT DISTINCT cwd FROM threads WHERE cwd IS NOT NULL"):
                    yield Path(cwd), "Codex"
    for source in ["antigravity", "antigravity-cli", "antigravity-ide"]:
        with contextlib.suppress(sqlite3.Error, OSError):
            with database(HOME/".gemini"/source/"conversation_summaries.db") as db:
                for (uris,) in db.execute("SELECT DISTINCT workspace_uris FROM conversation_summaries WHERE workspace_uris!=''"):
                    with contextlib.suppress(ValueError,TypeError):
                        for uri in json.loads(uris):
                            yield local_uri(uri), "Antigravity"
    for file in (HOME/".gemini/config/projects").glob("*.json"):
        cfg = read_json(file, {})
        for entry in cfg.get("projectResources",{}).get("resources",[]):
            yield local_uri(entry.get("gitFolder",entry).get("folderUri")), "Antigravity"
    for product in ("Antigravity","Antigravity IDE"):
        for file in (SUPPORT/product/"User/workspaceStorage").glob("*/workspace.json"):
            yield local_uri(read_json(file,{}).get("folder")), "Antigravity"
    for folder in (HOME/".claude/projects").glob("*"):
        index = read_json(folder/"sessions-index.json",{})
        if index.get("originalPath"):
            yield Path(index["originalPath"]), "Claude"
        # Current Claude Code also encodes working directories as path components joined by '-'.
        prefix = str(HOME).replace("/", "-") + "-"
        if folder.name.startswith(prefix):
            parts = folder.name[len(prefix):].split("-")
            root = HOME
            current = ""
            for part in parts:
                current = current + "-" + part if current else part
                if current and (root/current).is_dir() and not (root/current).is_symlink():
                    root /= current
                    current = ""
            if not current:
                yield root, "Claude"


def roots(custom):
    defaults = [
        (HOME/"Documents/Codex","Codex"), (CODEX/"visualizations","Codex"), (CODEX/"outputs","Codex"),
        (HOME/"Documents/Claude","Claude"), (HOME/"Documents/Claude Code","Claude"),
        (HOME/"Claude","Claude"), (HOME/".claude/artifacts","Claude"), (HOME/".claude/projects","Claude"),
        (HOME/".claude/outputs","Claude"), (SUPPORT/"Claude/scratch-workspaces","Claude"),
        (HOME/"Documents/Antigravity","Antigravity"), (HOME/"Antigravity","Antigravity"),
        (HOME/"Developer","本机"),
        (HOME/"Projects","本机"), (HOME/"Github","本机"), (HOME/"Applications","本机")]
    for product in ("antigravity","antigravity-cli","antigravity-ide"):
        for leaf in ("brain","scratch","playground","artifacts","projects"):
            defaults.append((HOME/".gemini"/product/leaf,"Antigravity"))
    added = [Path(x).expanduser().absolute() for x in custom if isinstance(x,str) and x.startswith(("/","~/"))]
    for p in added:
        if p not in (HOME,Path("/"), HOME/"Library") and ".." not in p.parts and not p.is_symlink():
            yield p,"自选目录","full"
    for p, label in defaults:
        if p.is_dir() and not p.is_symlink():
            mode = "installed" if p==HOME/"Applications" else "full"
            yield p,label,mode
    for p, label in workspace_roots():
        if not p or p == HOME or not p.is_relative_to(HOME) or ".." in p.parts:
            continue
        parts = p.relative_to(HOME).parts
        if any(s.startswith(".") or s in ("Library","multica_workspaces","Downloads") for s in parts):
            continue
        if any(p.is_relative_to(r) for r,_ in defaults) or not p.is_dir() or p.resolve()!=p:
            continue
        if len(parts)<2 and not (p/".git").is_dir():
            continue
        if "-wt-" in p.name or "worktrees" in parts or p.name.lower() in {"node_modules","vendor","backup","archive","fixtures","templates"}:
            continue
        yield p,label,"project"


def text_head(path, limit=131072):
    if path.is_symlink() or not path.is_file():
        return ""
    with path.open("rb") as f:
        return f.read(limit).decode("utf-8","ignore")


def title_of(head):
    m = re.search(r"<title(?:\s[^>]*)?>(.*?)</title>", head, re.I | re.S)
    if not m:
        return ""
    return " ".join(html.unescape(re.sub("<[^>]+>","",m[1])).split())[:110]


def project_of(path, root):
    folder = path.parent
    for p in path.parents:
        if p==root.parent:
            break
        if ((p/".git").exists() or (p/"package.json").exists() or (p/"Info.plist").exists()
                or (p/"server.py").exists() or (not (p/".openai").is_symlink() and (p/".openai/hosting.json").is_file())):
            return p
    if folder.name.lower() in OUTPUTS | {"charts"} and folder != root:
        return folder.parent
    return folder


def web_project(folder):
    pkg = read_json(folder/"package.json",{})
    if not isinstance(pkg,dict):
        return False
    scripts = pkg.get("scripts",{})
    return isinstance(scripts,dict) and any(re.search(r"\b(?:vite|next|nuxt|astro|webpack|react-scripts|http-server|vinext|svelte-kit)\b",str(scripts.get(k,""))) for k in ("dev","serve","preview","start","build"))


def local_server(folder):
    if not (folder/"server.py").is_file():
        return None
    readme = text_head(folder/"README.md",8192)
    m = re.search(r'http://(?:localhost|127\.0\.0\.1):(\d{2,5})\b',readme)
    if m and int(m[1])<=65535 and re.search(r"\b"+m[1]+r"\b",text_head(folder/"server.py")):
        return m[0]


def walk(root, mode, issues):
    """Dedicated output folders are recursive. Shared code repositories use entry locations."""
    def failure(error):
        if error.errno in (1,13):
            issues.add("部分目录没有读取权限：" + compact(root))
    for current, folders, files in os.walk(root, onerror=failure):
        folder = Path(current)
        depth = len(folder.relative_to(root).parts)
        for sub in sorted(folders):
            p = folder/sub
            name = sub.lower()
            if p.is_symlink() or name in SKIP or name in ("tool-results","subagents","sessions","session-env") or name.startswith(".") and name not in (".build",".output"):
                folders.remove(sub)
            elif name.endswith(".app"):
                folders.remove(sub)
                yield p
            elif (p.suffix in IGNORED_SUFFIXES or mode=="installed" or depth>=12 or
                  name.startswith(("patrol-","backup-","probe.","pending-site-export","site-staging")) or "-wt-" in name):
                folders.remove(sub)
            elif root == HOME/"Github" and depth==1 and name not in OUTPUTS | {"games","sites","apps"}:
                folders.remove(sub)
            elif mode=="project":
                if depth==0 and name not in OUTPUTS | {"notes","scripts","apps","sites","tools","games","dashboard"}:
                    if (p/".openai/hosting.json").is_file() or (p/"dist/index.html").is_file() or (p/".build").is_dir():
                        continue
                    folders.remove(sub)
                elif depth==1 and folder.name=="notes" and name!="exports":
                    folders.remove(sub)
                elif depth==1 and folder.name=="scripts" and not (p/"index.html").is_file():
                    folders.remove(sub)
                elif depth>=5:
                    folders.remove(sub)
        if mode=="installed":
            continue
        if "package.json" in files and web_project(folder):
            package = read_json(folder/"package.json",{})
            if (mode=="full" and root!=HOME/"Github" or folder==root or depth==1) and (
                    not (package.get("main") or package.get("types")) or (folder/"app").is_dir()):
                yield folder/"package.json"
        if not (folder/".openai").is_symlink() and (folder/".openai/hosting.json").is_file():
            yield folder/".openai/hosting.json"
        for name in sorted(files):
            if name.startswith(".") or not name.lower().endswith((".htm",".html")):
                continue
            f = folder/name
            if not f.is_symlink() and f.is_file():
                yield f


def app_info(p):
    info = p/"Contents/Info.plist"
    if not info.is_file() or info.is_symlink():
        return None
    with info.open("rb") as fp:
        d = plistlib.load(fp)
    identifier = d.get("CFBundleIdentifier","").lower()
    exe = d.get("CFBundleExecutable","")
    if (identifier in ("local.appshelf.launcher","com.anthropic.claude-code-url-handler")
            or ".preview." in identifier or not exe or "/" in exe or d.get("LSBackgroundOnly")
            or d.get("CFBundlePackageType","APPL")!="APPL"
            or not os.access(p/"Contents/MacOS"/exe,os.X_OK)):
        return None
    version = str(d.get("CFBundleShortVersionString", d.get("CFBundleVersion", "")))
    numbers = [int(part) for part in re.findall(r"\d+", version)[:4]]
    return identifier, "games" in d.get("LSApplicationCategoryType",""), exe.casefold(), tuple(-n for n in numbers)


def html_info(path, root, project):
    head = text_head(path)
    if not head.strip() or "\0" in head:
        return None
    title = title_of(head)
    if re.search(r"^(?:[45]\d\d\b|access denied|just a moment|tencent edgeone|edgeone agent observability)",title,re.I):
        return None
    if "work" in path.relative_to(root).parts and re.search(
            r'<link[^>]+canonical|og:url|/_next/static/|doxygen\.css|cloudflare',head,re.I):
        return None
    if re.search(r"\{[%{].*(?:block|extends|include|url_for)\b",head):
        return None
    if path.name.lower()=="index.html" and not title:
        title = project.name
    name = title or path.stem.replace("-"," ")
    if not title and path.is_relative_to(CODEX/"visualizations"):
        heading = re.search(r"<h[12][^>]*>([^<>]{8,90})</h[12]>",head,re.I)
        if heading:
            name = html.unescape(heading[1]).strip()
    with path.open("rb") as fp:
        sha = hashlib.file_digest(fp, "sha256").hexdigest()
    # A shared loader is not the same page when the adjacent scripts differ.
    for src in re.findall(r'<(?:script|link)\b[^>]*(?:src|href)=["\']([^"\']+)["\']',head,re.I)[:12]:
        if ":" in src or src.startswith(("/","#")):
            continue
        sibling = path.parent/src.split("?")[0]
        if ".." in sibling.parts or not sibling.is_file() or sibling.is_symlink():
            continue
        if sibling.stat().st_size <= 16_000_000:
            with sibling.open("rb") as fp:
                sha = fingerprint(sha + hashlib.file_digest(fp, "sha256").hexdigest())
        else:
            sha = fingerprint(sha + str(sibling))
    return name, "html:" + sha


def link_site_copies(records, projects, published):
    """Link a local entry point only when it identifies one published Site."""
    pages = {}
    for record in records:
        if record["kind"] == "web" and record["target"].startswith(("~/","/")):
            path = Path(record["target"]).expanduser()
            pages.setdefault(path.parent,[]).append((path,record))
    for folder,files in pages.items():
        if folder != HOME/"Developer":
            indexes = [(p,r) for p,r in files if p.stem.casefold()=="index"]
            if len(indexes or files)!=1:
                continue
            files = indexes or files
        for path,record in files:
            project = Path(record["project"]).expanduser()
            if folder != project and folder.name not in OUTPUTS and folder != project/"dist/client":
                continue
            key = projects.get(project)
            if not key:
                # An invalid, conflicting or unrecognised manifest vetoes guessing.
                manifest = project/".openai/hosting.json"
                if manifest.parent.is_symlink() or manifest.is_symlink() or manifest.exists():
                    continue
                try:
                    title = title_of(text_head(path)).casefold()
                except OSError:
                    continue
                if not title:
                    continue
                # A static export can sit beside a separate project-site checkout.
                sibling = projects.get(project.parent/(project.name+"-site"))
                if sibling:
                    expected = published[sibling]["name"].strip().casefold()
                    if title in (expected,expected.replace("· 我的","· ")):
                        key = sibling
                    else:
                        continue
                else:
                    stem = path.stem if folder==HOME/"Developer" else project.name
                    slug = re.sub(r"[^a-z0-9]+","-",stem.casefold()).strip("-")
                    if not slug:
                        continue
                    matches = [k for k,site in published.items()
                               if title == " ".join(site["name"].split()).casefold()
                               and re.fullmatch(re.escape(slug)+r"(?:-[a-z0-9]{6})?",
                                                urlsplit(site["url"]).hostname.split(".")[0])]
                    if len(matches)!=1:
                        continue
                    key = matches[0]
            # Two independent deployments can have byte-identical index files.
            record["keys"] = [k for k in record["keys"] if not k.startswith("html:")] + ["site:"+key]
            record["offline"] = True


def scan(custom, include_sites=True, local_pages=False):
    warnings, records, processed, projects = [], [], set(), {}
    published = account_sites(sites(warnings),warnings) if include_sites else {}
    locations = {}
    for root, label, mode in roots(custom):
        locations.setdefault((root,mode),set()).add(label)
    errors = set()
    for (root, mode), labels in locations.items():
        if not root.is_dir():
            if root in [Path(x).expanduser() for x in custom]:
                errors.add("目录不可用：" + compact(root))
            continue
        for path in walk(root, mode, errors):
            if path in processed or ".Trash" in path.parts:
                continue
            processed.add(path)
            try:
                project = project_of(path, root)
                if path.name=="hosting.json":
                    project = path.parent.parent
                    info = read_json(path,{})
                    key = info.get("project_id") if isinstance(info,dict) else None
                    if isinstance(key,str) and key in published:
                        projects[project] = key
                    continue
                if path.name=="package.json":
                    projects.setdefault(path.parent,None)
                    continue
                modified = path.stat().st_mtime
                target, name, game = compact(path), path.stem, False
                keys, group = [file_key(path)], ""
                if path.suffix.lower()==".app":
                    result = app_info(path)
                    if not result:
                        continue
                    identifier, game, executable, version = result
                    if identifier:
                        keys.append("bundle:"+identifier)
                    if mode=="installed":
                        project = None
                    elif (project.name.casefold()==executable and executable in identifier.split(".")
                          and len(executable)>=4 and executable not in {"main","electron","runner","demo","unknown","application","launcher","client","desktop","test"}):
                        # A renamed build can change bundle ID. Require the same distinctive
                        # project, executable and identifier component in both source trees.
                        group = "family:"+fingerprint(executable)
                    kind, rank = "app", (110 if mode=="installed" else 70)
                else:
                    data = html_info(path,root,project)
                    if not data:
                        continue
                    name, sha = data
                    keys.append(sha)
                    kind = "web"
                    rank = 60 if path.stem.lower()=="index" else 40
                    if "outputs" in path.parts:
                        rank += 10
                    if path.parent.name in {"charts","site"} and (path.parent.parent/"site/index.html").is_file():
                        group = "pages:"+fingerprint(str(path.parent.parent))
                        project = path.parent.parent
                    if path.is_relative_to(CODEX/"visualizations"):
                        parts = path.relative_to(CODEX/"visualizations").parts
                        if len(parts)>=5:
                            scope = "/".join(parts[:4])
                            keys.append("visual:"+fingerprint(scope+":"+name))
                            relative = "/".join(v for v in parts[4:] if not re.fullmatch("v[0-9]+",v))
                            group = "versions:"+fingerprint(scope+":"+relative)
                            if any(re.fullmatch("v[0-9]+",v) for v in parts[4:]):
                                rank += 2
                        if path.stat().st_size > 1000000:
                            rank += 3
                    if path.name=="index.html":
                        server = local_server(path.parent)
                        if server:
                            target = server
                            keys.append("url:"+server)
                records.append(dict(name=name,target=target,kind=kind,keys=keys,project=compact(project) if project else "",
                                    origins=sorted(labels),modified=modified,rank=rank,game=game,group=group,
                                    version=version if kind=="app" else ()))
            except (OSError, ValueError, TypeError, KeyError, AttributeError, plistlib.InvalidFileException):
                continue
    if published:
        link_site_copies(records,projects,published)
    for folder, key in projects.items():
        project = compact(folder)
        entries = [r for r in records if r["project"]==project and r["kind"]=="web"]
        identity = "project:"+fingerprint(str(folder))
        for record in entries:
            p = Path(record["target"])
            if p.name=="index.html" and (p.parent.name in OUTPUTS or p.parent==Path(project)):
                record["keys"].append(identity)
                if p.parent.name in ("dist","out","build"):
                    record["rank"] += 12
        if not key and not any(identity in r["keys"] for r in entries):
            package = read_json(folder/"package.json",{})
            name = package.get("name") or folder.name
            records.append(dict(name=name,target=project,kind="project",keys=[identity,file_key(folder)],
                                project=project,origins=sorted({label for (p,_),sources in locations.items()
                                    if folder.is_relative_to(p) for label in sources}),
                                modified=folder.stat().st_mtime,rank=5,game=False,group=""))
    for key, site in published.items():
        url = site["url"]
        if not live_url(url):
            continue
        folder = next((p for p,k in projects.items() if k==key),None)
        keys = ["site:"+key, "url:"+url.rstrip("/")]
        if folder:
            keys.append("project:"+fingerprint(str(folder)))
        stamp = site["seen"]/1000
        with contextlib.suppress(ValueError,TypeError):
            stamp = datetime.fromisoformat(site.get("modified")).timestamp()
        records.append(dict(name=site["name"],target=url,kind="web",project=compact(folder) if folder else "",
                            origins=["Codex Sites"],keys=keys,rank=120,modified=stamp,game=False,group=""))
    # Group first so published sites keep their matching local project and aliases.
    entries = merge(records)
    if not local_pages:
        entries = [entry for entry in entries if not entry["projectOnly"] and
                   (entry["kind"] in ("应用","游戏") or live_url(entry["target"]))]
        copies = {r["target"] for r in records if r.get("offline")}
        for entry in entries:
            if live_url(entry["target"]):
                entry["extras"] = [alias for alias in entry["extras"]
                                   if live_url(alias["target"]) or alias["target"] in copies]
    return dict(entries=entries, issues=warnings+sorted(errors), scanned=len(records))


def merge(records):
    # Transitive grouping covers both project copies and separate build/install locations.
    by_key, groups = {}, {}
    for i, entry in enumerate(records):
        keys = entry["keys"] + ([entry["group"]] if entry["group"] else [])
        matches = {by_key[k] for k in keys if k in by_key}
        members = [entry]
        for j in matches:
            members.extend(groups.pop(j))
        groups[i] = members
        for member in members:
            for k in member["keys"] + ([member["group"]] if member["group"] else []):
                by_key[k] = i
    output = []
    for members in groups.values():
        members.sort(key=lambda r:(-r["rank"],r.get("version",()),-r["modified"],r["target"]))
        main = members[0]
        keys = sorted({k for r in members for k in r["keys"]})
        extras, seen = [], set()
        copies = [r for r in members if r.get("offline")]
        for copy in copies:
            label = "打开本地副本"
            if len(copies)>1:
                label += " · " + copy["target"].removeprefix("~/Developer/")
            extras.append(dict(name=label,target=copy["target"]))
        for r in members:
            if (r["group"] or r["kind"]=="app") and r!=main and seen.isdisjoint(r["keys"]):
                extras.append(dict(name=r["name"], target=r["target"]))
            seen.update(r["keys"])
        origins = sorted({s for r in members for s in r["origins"]})
        project = next((r["project"] for r in members if r["project"]), "")
        if main["kind"]=="app":
            primary = set(main["keys"])
            project = next((r["project"] for r in members if r["project"] and not primary.isdisjoint(r["keys"])),project)
        kind = "游戏" if main["game"] or GAME.search(main["name"]) else "网页" if main["kind"]!="app" else "应用"
        output.append(dict(name=main["name"],target=main["target"],kind=kind,project=project,
                           origins=origins,keys=keys,modified=main["modified"],extras=extras,
                           projectOnly=main["kind"]=="project"))
        # An export may live in a different checkout from the deployment manifest.
        # Use only a copy explicitly matched to this published site, never an arbitrary alias.
        if copies and live_url(main["target"]):
            site_keys = {k for k in main["keys"] if k.startswith("site:")}
            copy = next((r for r in copies if not site_keys.isdisjoint(r["keys"])),None)
            if copy:
                output[-1]["iconSource"] = dict(project=copy["project"],page=copy["target"])
    return sorted(output,key=lambda r:(-r["modified"],r["name"],r["target"]))


if __name__ == "__main__":
    os.umask(0o077)
    options = json.load(sys.stdin)
    print(json.dumps(scan(options.get("folders",[]),options.get("sites",True),
                          options.get("localPages") is True),ensure_ascii=False))
