import AppKit
import CryptoKit
import ImageIO

/// Never send the saved path, search query or fragment with an icon request.
struct WebsiteIcon: Hashable, Sendable {
    let origin: URL
    let site: String?
    let project: String?

    init?(_ item: Work) {
        guard item.image.isEmpty, item.glyph.isEmpty, let url = item.webURL,
              let root = Self.origin(of:url) else { return nil }
        origin = root
        let metadata = item.target == item.discovery?.target ? item.discovery : nil
        site = metadata?.keys.first { $0.hasPrefix("site:") }
        project = site == nil || metadata?.project.isEmpty != false ? nil : metadata?.project
    }

    static func origin(of url:URL) -> URL? {
        guard var c = URLComponents(url:url,resolvingAgainstBaseURL:true),
              let scheme = c.scheme?.lowercased(), ["http","https"].contains(scheme),
              let host = c.host?.lowercased(), !host.isEmpty, c.user == nil, c.password == nil else { return nil }
        c.scheme = scheme
        c.host = host
        if c.port == (scheme == "https" ? 443 : 80) { c.port = nil }
        c.path = "/"
        c.query = nil
        c.fragment = nil
        return c.url
    }

    var filename: String {
        SHA256.hash(data:Data((site ?? origin.absoluteString).utf8)).map { String(format:"%02x",$0) }.joined() + ".png"
    }

    // Private site artwork imported from an owner's source survives cache eviction.
    static let imported = home.appendingPathComponent("Library/Application Support/AppShelf/WebsiteIcons")
    static let cache = home.appendingPathComponent("Library/Caches/local.appshelf.launcher/WebsiteIcons")

    static func store(_ png:Data,at url:URL) throws {
        try fm.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true,
                               attributes:[.posixPermissions:0o700])
        try png.write(to:url,options:.atomic)
        try fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:url.path)
    }

    static let limit = 1_500_000
    static func read(_ file:URL, maximum:Int = limit) -> Data? {
        guard let stat = try? file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey]),
              stat.isRegularFile == true, stat.isSymbolicLink != true,
              let handle = try? FileHandle(forReadingFrom:file) else { return nil }
        defer { try? handle.close() }
        return try? handle.read(upToCount:maximum)
    }

    // Extract explicit icon declarations without executing HTML, styles or scripts.
    static func links(_ html:String) -> [String] {
        let tags = html.matches(of: #/(?i)<link\b[^>]*>/#)
        var touch:[String] = [], icons:[String] = []
        for match in tags.prefix(96) {
            var fields:[String:String] = [:]
            for attribute in match.0.matches(of: #/(?i)\s(rel|href)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))/#) {
                let (_,name,dq,sq,plain) = attribute.output
                fields[name.lowercased()] = String(dq ?? sq ?? plain ?? "")
            }
            guard let href = fields["href"]?.replacingOccurrences(of:"&amp;",with:"&"), !href.isEmpty,
                  let rel = fields["rel"]?.lowercased().split(whereSeparator:{ $0.isWhitespace }) else { continue }
            if rel.contains("apple-touch-icon") || rel.contains("apple-touch-icon-precomposed") {
                touch.append(href)
            } else if rel.contains("icon") {
                icons.append(href)
            }
        }
        return touch + icons
    }

    static func inline(_ href:String) -> Data? {
        let parts = href.split(separator:",",maxSplits:1)
        guard parts.count==2, parts[0].lowercased().hasPrefix("data:image/") else { return nil }
        if parts[0].lowercased().hasSuffix(";base64") { return Data(base64Encoded:String(parts[1])) }
        return parts[1].removingPercentEncoding?.data(using:.utf8)
    }

    /// Rasterize static assets only. Never hand an arbitrary HTML response to a web view.
    @MainActor static func png(_ data:Data) -> Data? {
        guard !data.isEmpty, data.count <= limit else { return nil }
        let image:NSImage
        if let source = CGImageSourceCreateWithData(data as CFData,nil),
           let type = CGImageSourceGetType(source) as? String,
           ["public.png","public.jpeg","com.microsoft.ico","com.compuserve.gif","org.webmproject.webp"].contains(type) {
            let options = [kCGImageSourceCreateThumbnailFromImageAlways:true,
                           kCGImageSourceThumbnailMaxPixelSize:256] as CFDictionary
            guard let bitmap = CGImageSourceCreateThumbnailAtIndex(source,0,options) else { return nil }
            image = NSImage(cgImage:bitmap,size:.zero)
        } else {
            guard data.count <= 256_000, let text = String(data:data,encoding:.utf8),
                  text.firstMatch(of: #/(?i)^\s*(?:<\?xml[^>]*>\s*)?<svg\b/#) != nil,
                  text.firstMatch(of: #/(?i)<!|<\?(?!xml\b)|<\s*(?:script|foreignObject|image|style|use)\b|\bhref\s*=|@import|url\(\s*[^#\s]/#) == nil,
                  let vector = NSImage(data:data) else { return nil }
            image = vector
        }
        let size = image.size
        guard size.width > 0, size.height > 0, size.width <= 8192, size.height <= 8192,
              let rep = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:256,pixelsHigh:256,bitsPerSample:8,
                    samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0),
              let context = NSGraphicsContext(bitmapImageRep:rep) else { return nil }
        let scale = 256 / max(size.width,size.height)
        let w = size.width * scale, h = size.height * scale
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        image.draw(in:NSRect(x:(256-w)/2,y:(256-h)/2,width:w,height:h),from:.zero,operation:.copy,fraction:1)
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using:.png,properties:[:])
    }

    func fromProject() async -> Data? {
        guard let project, let site else { return nil }
        let root = local(project).resolvingSymlinksInPath()
        guard Target.allowed(root), let info = Self.read(root.appendingPathComponent(".openai/hosting.json"),maximum:65536),
              let manifest = try? JSONSerialization.jsonObject(with:info) as? [String:Any],
              let id = manifest["project_id"] as? String, site == "site:"+id else { return nil }
        for sub in ["dist","public",""] {
            let folder = root.appendingPathComponent(sub)
            guard folder.resolvingSymlinksInPath().path == folder.path else { continue }
            var names = ["apple-touch-icon.png","favicon.svg","favicon.png","favicon.ico"]
            if let html = Self.read(folder.appendingPathComponent("index.html"),maximum:131072) {
                names = Self.links(String(decoding:html,as:UTF8.self)) + names
            }
            for value in names.prefix(12) {
                if let raw = Self.inline(value), let png = await Self.png(raw) { return png }
                guard let c = URLComponents(string:value), c.scheme == nil, c.host == nil, !c.path.isEmpty,
                      !c.path.split(separator:"/").contains("..") else { continue }
                let url = folder.appendingPathComponent(c.path)
                guard url.resolvingSymlinksInPath().path.hasPrefix(folder.path+"/"),
                      let data = Self.read(url), let png = await Self.png(data) else { continue }
                return png
            }
        }
        return nil
    }
}

private final class SameOrigin: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session:URLSession, task:URLSessionTask, willPerformHTTPRedirection response:HTTPURLResponse,
                    newRequest request:URLRequest) async -> URLRequest? {
        guard let initial = task.originalRequest?.url, let next = request.url,
              WebsiteIcon.origin(of:next) == WebsiteIcon.origin(of:initial) else { return nil }
        return request
    }
}

actor WebsiteIcons {
    static let shared = WebsiteIcons()
    private var pending: [WebsiteIcon:Task<Data?,Never>] = [:]
    private var retryAfter: [WebsiteIcon:Date] = [:]
    private let session:URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 10
        return URLSession(configuration:config,delegate:SameOrigin(),delegateQueue:nil)
    }()

    func load(_ key:WebsiteIcon, network:Bool = true) async -> Data? {
        if let saved = WebsiteIcon.read(WebsiteIcon.imported.appendingPathComponent(key.filename)) { return saved }
        let file = WebsiteIcon.cache.appendingPathComponent(key.filename)
        let cached = WebsiteIcon.read(file)
        if cached != nil, let modified = try? file.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate,
           modified > Date().addingTimeInterval(-604800) { return cached }
        guard network, (retryAfter[key] ?? .distantPast) < Date() else { return cached }
        if let task = pending[key] { return await task.value ?? cached }
        let task = Task<Data?,Never> {
            if let local = await key.fromProject() { return local }
            return await fetch(key.origin)
        }
        pending[key] = task
        let result = await task.value
        pending[key] = nil
        if let result {
            try? WebsiteIcon.store(result,at:file)
        } else {
            retryAfter[key] = Date().addingTimeInterval(3600)
        }
        return result ?? cached
    }

    private func get(_ url:URL,html:Bool = false) async throws -> Data? {
        let (bytes,response) = try await session.bytes(from:url)
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return nil }
        let maximum = html ? 131072 : WebsiteIcon.limit
        guard html || response.expectedContentLength <= maximum else { return nil }
        var data = Data()
        for try await byte in bytes {
            if data.count == maximum { return html ? data : nil }
            data.append(byte)
            if html && byte == 62 && data.suffix(7).elementsEqual("</head>".utf8) { break }
        }
        return data
    }

    private func fetch(_ root:URL) async -> Data? {
        guard let host = root.host, host.contains("."), !host.hasSuffix(".local"),
              !host.hasSuffix(".localhost"), !host.hasPrefix("127."), !host.allSatisfy({ $0.isNumber || $0=="." }) else { return nil }
        let html:Data?
        do { html = try await get(root,html:true) } catch { return nil }
        if html == nil && host.hasSuffix(".chatgpt.site") { return nil }
        let links = html.map { WebsiteIcon.links(String(decoding:$0,as:UTF8.self)) } ?? []
        var seen = Set<URL>()
        for href in Array(links.prefix(5)) + ["/apple-touch-icon.png","/favicon.svg","/favicon.ico"] {
            if let raw = WebsiteIcon.inline(href), let icon = await WebsiteIcon.png(raw) { return icon }
            guard let url = URL(string:href,relativeTo:root)?.absoluteURL,
                  WebsiteIcon.origin(of:url)==root, seen.insert(url).inserted,
                  let bytes = try? await get(url), let icon = await WebsiteIcon.png(bytes) else { continue }
            return icon
        }
        return nil
    }
}
