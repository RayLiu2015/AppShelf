import AppKit
import CryptoKit
import ImageIO

/// Never send the saved path, search query or fragment with an icon request.
struct WebsiteIcon: Hashable, Sendable {
    let origin: URL
    let site: String?
    let project: String?
    let page: String?
    let published: Date?

    init?(_ item: Work) {
        guard item.image.isEmpty, item.glyph.isEmpty, let url = item.webURL,
              let root = Self.origin(of:url) else { return nil }
        origin = root
        let metadata = item.target == item.discovery?.target ? item.discovery : nil
        site = metadata?.keys.first { $0.hasPrefix("site:") }
        let source = metadata?.iconSource
        let folder = source?.project ?? metadata?.project ?? ""
        project = site == nil || folder.isEmpty ? nil : folder
        published = site == nil ? nil : metadata?.date
        page = source?.page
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

    var identity: String { site ?? origin.absoluteString }
    var filename: String {
        SHA256.hash(data:Data(identity.utf8)).map { String(format:"%02x",$0) }.joined() + ".png"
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

    static func modified(_ file: URL) -> Date {
        (try? file.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }

    struct Artwork: Sendable {
        let png: Data
        let modified: Date
    }

    func fromProject() async -> Artwork? {
        guard let project, let site, project.hasPrefix("~/") || project.hasPrefix("/") else { return nil }
        let root = local(project)
        let shared = root.path == home.appendingPathComponent("Developer").path
        guard root.path != "/", root.path != home.path, Target.allowed(root),
              root.resolvingSymlinksInPath().path == root.path else { return nil }
        let manifest = root.appendingPathComponent(".openai/hosting.json")
        var pages = [URL]()
        if let page {
            let file = local(page)
            guard file.path.hasPrefix(root.path+"/"), Target.allowed(file),
                  !shared || file.deletingLastPathComponent().path == root.path,
                  ["html","htm"].contains(file.pathExtension.lowercased()),
                  !file.lastPathComponent.hasPrefix("."), file.resolvingSymlinksInPath().path == file.path,
                  (try? file.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile) == true else { return nil }
            pages.append(file)
        }
        if !shared {
            // A conflicting, unreadable or symlinked manifest always vetoes a title/slug match.
            for file in [manifest.deletingLastPathComponent(),manifest] {
                if (try? fm.destinationOfSymbolicLink(atPath:file.path)) != nil { return nil }
            }
            if fm.fileExists(atPath:manifest.path) {
                guard let info = Self.read(manifest,maximum:65536),
                      let fields = try? JSONSerialization.jsonObject(with:info) as? [String:Any],
                      let id = fields["project_id"] as? String, site == "site:"+id else { return nil }
                if pages.isEmpty {
                    pages = ["dist/index.html","public/index.html","index.html"].map { root.appendingPathComponent($0) }
                }
            }
        }
        for file in pages {
            let folder = file.deletingLastPathComponent()
            guard folder.resolvingSymlinksInPath().path == folder.path else { continue }
            var names = shared ? [] : ["apple-touch-icon.png","favicon.svg","favicon.png","favicon.ico","logo.svg","logo.png"]
            if let html = Self.read(file,maximum:131072) {
                names = Self.links(String(decoding:html,as:UTF8.self)) + names
            }
            let updated = Self.modified(file)
            for value in names.prefix(12) {
                if let raw = Self.inline(value), let png = await Self.png(raw) {
                    return Artwork(png:png,modified:updated)
                }
                guard let c = URLComponents(string:value), c.scheme == nil, c.host == nil, !c.path.isEmpty,
                      !c.path.split(separator:"/").contains(where:{ $0.hasPrefix(".") && $0 != "." }) else { continue }
                let url = folder.appendingPathComponent(c.path).standardizedFileURL
                guard url.path.hasPrefix(folder.path+"/"), url.resolvingSymlinksInPath().path == url.path,
                      !shared || url.deletingLastPathComponent().path == folder.path,
                      let data = Self.read(url), let png = await Self.png(data) else { continue }
                return Artwork(png:png,modified:max(updated,Self.modified(url)))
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
    private let cache: URL
    private let imported: URL
    private let session: URLSession
    private var pending: [String:(key:WebsiteIcon,task:Task<Data?,Never>)] = [:]
    private var checked: [String:(key:WebsiteIcon,until:Date)] = [:]

    init(cache:URL = WebsiteIcon.cache, imported:URL = WebsiteIcon.imported, session:URLSession? = nil) {
        self.cache = cache
        self.imported = imported
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 10
        self.session = session ?? URLSession(configuration:config,delegate:SameOrigin(),delegateQueue:nil)
    }

    func load(_ key:WebsiteIcon, network:Bool = true, now:Date = Date()) async -> Data? {
        if let saved = WebsiteIcon.read(imported.appendingPathComponent(key.filename)) { return saved }
        let file = cache.appendingPathComponent(key.filename)
        let cached = WebsiteIcon.read(file)
        guard network else { return cached }
        if let active = pending[key.identity] {
            if active.key == key { return await active.task.value }
            active.task.cancel()
        }
        let task = Task<Data?,Never> {
            // A linked export can change without a new URL, publication timestamp or filename.
            let local = await key.fromProject()
            let last = checked[key.identity]
            let current = local.map { $0.modified >= (key.published ?? .distantPast) } ?? false
            var result: Data?
            if current {
                result = local?.png
            } else if !Task.isCancelled && (last?.key != key || (last?.until ?? .distantPast) <= now) {
                result = await fetch(key.origin)
                if !Task.isCancelled { checked[key.identity] = (key,now.addingTimeInterval(15*60)) }
            }
            guard !Task.isCancelled else { return nil }
            // A private site may reject anonymous requests. Keep the newest usable copy.
            if result == nil, let local, cached == nil || local.modified > WebsiteIcon.modified(file) {
                result = local.png
            }
            if let result, result != cached { try? WebsiteIcon.store(result,at:file) }
            pending[key.identity] = nil
            return result ?? cached
        }
        pending[key.identity] = (key,task)
        return await task.value
    }

    private func get(_ url:URL,html:Bool = false) async throws -> Data? {
        var request = URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData)
        request.setValue("no-cache",forHTTPHeaderField:"Cache-Control")
        let (bytes,response) = try await session.bytes(for:request)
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
        for href in Array(links.prefix(5)) + ["/apple-touch-icon.png","/favicon.svg","/favicon.png","/favicon.ico"] {
            if let raw = WebsiteIcon.inline(href), let icon = await WebsiteIcon.png(raw) { return icon }
            guard let url = URL(string:href,relativeTo:root)?.absoluteURL,
                  WebsiteIcon.origin(of:url)==root, seen.insert(url).inserted,
                  let bytes = try? await get(url), let icon = await WebsiteIcon.png(bytes) else { continue }
            return icon
        }
        return nil
    }
}
