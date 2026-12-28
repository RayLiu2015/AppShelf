import AppKit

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
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at:dir) }
        try fm.createDirectory(at:dir.appendingPathComponent(".openai"),withIntermediateDirectories:true)
        try Data(#"{"project_id":"owned"}"#.utf8).write(to:dir.appendingPathComponent(".openai/hosting.json"))
        try Data("<link rel='icon' href='\(uri)'>".utf8).write(to:dir.appendingPathComponent("index.html"))
        func source(_ id:String) -> WebsiteIcon {
            var work = Work()
            work.adopt(Discovered(keys:["site:"+id],origins:["Codex Sites"],modified:1,projectOnly:false,
                                  name:"Example",project:dir.path,target:item.target,kind:.web,extras:[]))
            return WebsiteIcon(work)!
        }
        let matched = await source("owned").fromProject()
        let mismatched = await source("other").fromProject()
        precondition(matched != nil && mismatched == nil)
        let file = dir.appendingPathComponent("example/icons/test.png")
        try WebsiteIcon.store(bytes,at:file)
        precondition(WebsiteIcon.read(file)==bytes)
        let cacheOnly = await WebsiteIcons.shared.load(source("missing-"+UUID().uuidString),network:false)
        precondition(cacheOnly==nil)
        print("通过网站图标来源匹配、手工覆盖、链接解析、图片解码、离线缓存与无效输入检查")
    }
}
