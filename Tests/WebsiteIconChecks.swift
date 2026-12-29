import AppKit

// A synthetic origin, including a private-site failure, without contacting the network.
private final class IconOrigin: URLProtocol {
    static var html: Data?
    static var calls = 0
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.calls += 1
        precondition(request.url?.absoluteString == "https://demo.chatgpt.site/")
        precondition(request.value(forHTTPHeaderField:"Cache-Control") == "no-cache")
        let response = HTTPURLResponse(url:request.url!,statusCode:Self.html == nil ? 401 : 200,
                                       httpVersion:nil,headerFields:nil)!
        client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
        if let html = Self.html { client?.urlProtocol(self,didLoad:html) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@main
struct WebsiteIconChecks {
    @MainActor static func main() async throws {
        let item = Work(name:"Movie",kind:.web,target:"https://EXAMPLE.org:443/editor?id=42#private")
        let request = WebsiteIcon(item)!
        precondition(request.origin.absoluteString == "https://example.org/")
        precondition(request.filename == WebsiteIcon(Work(target:"https://example.org/x"))?.filename)
        precondition(request.filename != WebsiteIcon(Work(target:"https://other.example.org/"))?.filename)
        precondition(WebsiteIcon(Work(target:"~/Applications/Demo.app")) == nil)
        precondition(WebsiteIcon(Work(target:item.target,glyph:"heart")) == nil)
        precondition(WebsiteIcon(Work(target:item.target,image:"~/custom.png")) == nil)
        precondition(WebsiteIcon(Work(kind:.game,target:item.target)) != nil)
        precondition(WebsiteIcon.origin(of:URL(string:"file:///tmp/thing")!) == nil)
        precondition(WebsiteIcon.origin(of:URL(string:"https://a:b@example.org")!) == nil)

        let links = WebsiteIcon.links("""
            <link rel='stylesheet' href='no.css'>
            <link href="/asset.svg?abc&amp;def" rel="shortcut icon">
            <LINK REL=apple-touch-icon HREF='/touch.png'>
            <link rel='manifest' href='manifest.json'>
            """)
        precondition(links == ["/touch.png","/asset.svg?abc&def"])
        let svg = Data(#"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 16 16"><rect width="16" height="16" fill="blue"/></svg>"#.utf8)
        let uri = "data:image/svg+xml;base64," + svg.base64EncodedString()
        precondition(WebsiteIcon.inline(uri)==svg)
        let bytes = WebsiteIcon.png(svg)!
        precondition(NSBitmapImageRep(data:bytes)?.pixelsWide==256)
        precondition(WebsiteIcon.png(bytes) != nil)
        for invalid in ["<html>Login</html>", "<svg><image href='other.jpg'/></svg>", "<svg><script>ignored</script></svg>"] {
            precondition(WebsiteIcon.png(Data(invalid.utf8)) == nil)
        }
        let temp = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let developer = temp.appendingPathComponent("Developer")
        let dir = developer.appendingPathComponent("demo")
        defer { try? fm.removeItem(at:temp) }
        try fm.createDirectory(at:dir.appendingPathComponent(".openai"),withIntermediateDirectories:true)
        try Data(#"{"project_id":"owned"}"#.utf8).write(to:dir.appendingPathComponent(".openai/hosting.json"))
        try Data("<link rel='icon' href='\(uri)'>".utf8).write(to:dir.appendingPathComponent("index.html"))
        let page = dir.appendingPathComponent("index.html")
        func source(_ id:String, linked:Bool = false, revision:Double = 1, verified:Bool = true,
                    project:URL? = nil, entry:URL? = nil) -> WebsiteIcon {
            var work = Work()
            let path = (entry ?? page).path
            let keys = ["site:"+id] + (linked ? [DiscoveryIndex.key(path)] : [])
            let copies = linked ? [Shortcut(name:"打开本地副本",target:path)] : []
            let source = linked && verified ? Discovered.IconSource(project:(project ?? dir).path,page:path) : nil
            work.adopt(Discovered(keys:keys,origins:["Codex Sites"],modified:revision,projectOnly:false,
                                  name:"Example",project:dir.path,target:"https://demo.chatgpt.site/",
                                  kind:.web,extras:copies,iconSource:source))
            return WebsiteIcon(work)!
        }
        let matched = await source("owned").fromProject()
        let mismatched = await source("other",linked:true).fromProject()
        precondition(matched?.png == bytes && mismatched == nil)
        let manifest = dir.appendingPathComponent(".openai/hosting.json")
        try fm.removeItem(at:manifest)
        let key = source("owned",linked:true)
        let unlinked = await source("owned").fromProject()
        let unverified = await source("owned",linked:true,verified:false).fromProject()
        let project = temp.appendingPathComponent("Documents/Codex/sample")
        let entry = project.appendingPathComponent("dist/index.html")
        try fm.createDirectory(at:entry.deletingLastPathComponent(),withIntermediateDirectories:true)
        try fm.copyItem(at:page,to:entry)
        let nested = await source("owned",linked:true,project:project,entry:entry).fromProject()
        precondition(nested?.png == bytes)
        let outside = await source("owned",linked:true,entry:entry).fromProject()
        precondition(unlinked == nil && unverified == nil && outside == nil)
        try fm.createSymbolicLink(at:manifest,withDestinationURL:dir.appendingPathComponent("missing"))
        let vetoed = await key.fromProject()
        precondition(vetoed == nil)
        try fm.removeItem(at:manifest)
        let file = dir.appendingPathComponent("example/icons/test.png")
        try WebsiteIcon.store(bytes,at:file)
        precondition(WebsiteIcon.read(file)==bytes)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [IconOrigin.self]
        let cache = temp.appendingPathComponent("Cache")
        let imported = temp.appendingPathComponent("Imported")
        let icons = WebsiteIcons(cache:cache,imported:imported,session:URLSession(configuration:config))
        let empty = await icons.load(key,network:false)
        precondition(empty == nil)
        let original = await icons.load(key)
        precondition(original == bytes && IconOrigin.calls == 0)
        let red = Data(String(decoding:svg,as:UTF8.self).replacingOccurrences(of:"blue",with:"red").utf8)
        let changed = WebsiteIcon.png(red)!
        let redURI = "data:image/svg+xml," + String(decoding:red,as:UTF8.self).addingPercentEncoding(withAllowedCharacters:.alphanumerics)!
        let updated = Data("<link rel='icon' href='\(redURI)'>".utf8)
        try updated.write(to:page)
        let inlineChange = await icons.load(key)
        precondition(inlineChange == changed && changed != bytes)
        let mark = dir.appendingPathComponent("mark.svg")
        try Data("<link rel='icon' href='/mark.svg?v=2'>".utf8).write(to:page)
        try svg.write(to:mark)
        let first = await icons.load(key)
        try red.write(to:mark)
        let second = await icons.load(key)
        let cacheOnly = await icons.load(key,network:false)
        precondition(first == bytes && second == changed && cacheOnly == changed && IconOrigin.calls == 0)
        try fm.removeItem(at:mark)
        try fm.createSymbolicLink(at:mark,withDestinationURL:file)
        let symlink = await key.fromProject()
        precondition(symlink == nil)
        let stale = await icons.load(key)
        let retry = await icons.load(key)
        precondition(stale == changed && retry == changed && IconOrigin.calls == 1)
        try fm.removeItem(at:mark)
        try svg.write(to:mark)
        let restored = await icons.load(key)
        precondition(restored == bytes && IconOrigin.calls == 1)

        let remote = source("remote")
        let published = source("remote",revision:2)
        precondition(remote != published && remote.filename == published.filename)
        IconOrigin.html = Data("<link rel='icon' href='\(uri)'>".utf8)
        let online = await icons.load(remote)
        IconOrigin.html = updated
        let held = await icons.load(remote)
        let next = await icons.load(published)
        precondition(online == bytes && held == bytes && next == changed && IconOrigin.calls == 3)
        IconOrigin.html = nil
        let failed = await icons.load(source("remote",revision:3))
        IconOrigin.html = Data("<link rel='icon' href='\(uri)'>".utf8)
        let recovered = await icons.load(source("remote",revision:4))
        precondition(failed == changed && recovered == bytes && IconOrigin.calls == 5)
        try WebsiteIcon.store(changed,at:imported.appendingPathComponent(key.filename))
        let custom = await icons.load(key)
        precondition(custom == changed && IconOrigin.calls == 5)
        let plain = WebsiteIcon(Work(target:"https://demo.chatgpt.site/path?q=private"))!
        let now = Date()
        let start = await icons.load(plain,now:now)
        IconOrigin.html = updated
        let before = await icons.load(plain,now:now.addingTimeInterval(899))
        let after = await icons.load(plain,now:now.addingTimeInterval(900))
        precondition(start == bytes && before == bytes && after == changed && IconOrigin.calls == 7)
        // A new publication must take precedence over an older local export across later scans.
        let newer = source("cloud",linked:true,revision:now.timeIntervalSince1970+10)
        let released = await icons.load(newer,now:now)
        let subsequent = await icons.load(newer,now:now.addingTimeInterval(90))
        IconOrigin.html = nil
        let offline = await icons.load(newer,now:now.addingTimeInterval(910))
        precondition(released == changed && subsequent == changed && offline == changed && IconOrigin.calls == 9)
        print("通过网站图标来源匹配、手工覆盖、内嵌和同名文件更新、重新发布、缓存与离线恢复检查")
    }
}
