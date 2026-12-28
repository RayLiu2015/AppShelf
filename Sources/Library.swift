import Foundation

enum Kind: String, Codable, CaseIterable, Identifiable {
    case app = "应用", web = "网页", game = "游戏"
    var id: Self { self }
    var symbol: String {
        switch self { case .app: "macwindow"; case .web: "safari"; case .game: "gamecontroller" }
    }
}

enum Scope: Hashable {
    case all, favorites, recent, kind(Kind), group(String), archived, discover, tasks
    var label: String {
        switch self {
        case .all: "全部作品"
        case .favorites: "个人收藏"
        case .recent: "最近打开"
        case .kind(let k): k.rawValue
        case .group(let g): g
        case .archived: "已归档"
        case .discover: "发现"
        case .tasks: "定时任务"
        }
    }
    var icon: String {
        switch self {
        case .all: "square.grid.2x2.fill"
        case .favorites: "star"
        case .recent: "clock"
        case .kind(let k): k.symbol
        case .group: "folder.fill"
        case .archived: "archivebox"
        case .discover: "sparkle.magnifyingglass"
        case .tasks: "calendar.badge.clock"
        }
    }
}

struct ShelfError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}
let fm = FileManager.default
let home = fm.homeDirectoryForCurrentUser
func local(_ path: String) -> URL {
    URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
}
func shortPath(_ file: URL) -> String {
    let p = file.standardizedFileURL.path
    return p.hasPrefix(home.path + "/") ? "~" + p.dropFirst(home.path.count) : p
}
extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var folded: String { folding(options: [.caseInsensitive,.diacriticInsensitive,.widthInsensitive], locale: Locale(identifier: "zh_CN")).lowercased() }
}
enum Target {
    static func site(_ value: String) -> URL? {
        guard !value.contains(where: { $0.isWhitespace || $0.isNewline || $0 == "\\" }),
              let u = URLComponents(string: value), ["https","http"].contains(u.scheme?.lowercased() ?? ""),
              u.user == nil, u.password == nil, let host = u.host, !host.isEmpty,
              u.port.map({ (1...65535).contains($0) }) ?? true else { return nil }
        return u.url
    }
    static func canonical(_ text: String) -> String {
        if let url = site(text), var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            parts.scheme = parts.scheme?.lowercased()
            parts.host = parts.host?.lowercased()
            if parts.path.isEmpty { parts.path = "/" }
            if parts.port == (parts.scheme == "https" ? 443 : 80) { parts.port = nil }
            return parts.string ?? text
        }
        return local(text).resolvingSymlinksInPath().path
    }
    static func allowed(_ file: URL) -> Bool {
        let url = file.resolvingSymlinksInPath()
        return !url.pathComponents.contains { [".Trash", ".Trashes", "回收站"].contains($0) }
    }
    static func resolve(_ text: String) throws -> URL {
        if let url = site(text) { return url }
        guard text.hasPrefix("/") || text.hasPrefix("~/") else {
            throw ShelfError("填写完整的 http 或 https 网址，或选择本机的应用、HTML 网页。")
        }
        let file = local(text)
        guard allowed(file) else { throw ShelfError("不能打开回收站里的项目。") }
        guard fm.fileExists(atPath: file.path) else { throw ShelfError("找不到原文件，编辑入口后可以重新定位。") }
        let actual = file.resolvingSymlinksInPath()
        guard actual.pathExtension.lowercased() == file.pathExtension.lowercased() else { throw ShelfError("请选择原始文件。") }
        switch file.pathExtension.lowercased() {
        case "app":
            guard let executable = Bundle(url: actual)?.executableURL, fm.isExecutableFile(atPath: executable.path)
            else { throw ShelfError("这个应用没有可运行的程序。") }
        case "htm", "html":
            guard (try? actual.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { throw ShelfError("请选择 HTML 文件。") }
        default: throw ShelfError("仅支持本机应用、HTML 网页和 HTTP 或 HTTPS 网址。")
        }
        return file
    }
}

struct Shortcut: Codable, Equatable {
    var name: String
    var target: String
}
struct Work: Codable, Identifiable, Equatable {
    var id = UUID()
    var name = ""
    var kind = Kind.app
    var target = ""
    var group = ""
    var note = ""
    var project = ""
    var image = ""
    var glyph = ""
    var tint = 0
    var favorite = false
    var archived = false
    var lastOpened: Date?
    var extras: [Shortcut] = []
    var discovery: Discovered?
    var webURL: URL? { Target.site(target) }
    var isLocal: Bool { target.hasPrefix("/") || target.hasPrefix("~/") }
    var sourceLabel: String {
        if isProjectOnly { return "网页工程" }
        if let site = webURL { return site.host ?? target }
        return target.lowercased().hasSuffix(".app") ? "Mac 应用" : "本地网页"
    }
    var searchText: String {
        let words = [name,group,note,kind.rawValue,sourceLabel,target,project,discovery?.attribution ?? "", extras.map(\.name).joined(separator:" ")].joined(separator:" ")
        let pinyin = (name.applyingTransform(.toLatin, reverse:false) ?? name).folded.split(separator:" ")
        return words.folded + " " + pinyin.joined() + " " + String(pinyin.compactMap(\.first))
    }
    static func from(_ url: URL) -> Work {
        var work = Work()
        if url.isFileURL {
            work.target = shortPath(url)
            work.name = url.deletingPathExtension().lastPathComponent
            if url.pathExtension.lowercased() == "app" {
                if (Bundle(url: url)?.object(forInfoDictionaryKey:"LSApplicationCategoryType") as? String)?.contains("games") == true {
                    work.kind = .game
                }
            } else { work.kind = .web }
            let folder = url.deletingLastPathComponent()
            if folder.deletingLastPathComponent().path == home.appendingPathComponent("Developer").path {
                work.project = shortPath(folder)
            }
        } else {
            work.target = url.absoluteString
            work.kind = .web
            work.name = url.host ?? ""
        }
        work.tint = work.name.utf8.reduce(0) { ($0 + Int($1)) % 8 }
        return work
    }
}

struct Library: Codable, Equatable {
    var version = 1
    var groups: [String] = []
    var items: [Work] = []
    var suggestions: [Work] = []
    var discovery: DiscoveryOptions?

    func filter(_ scope: Scope, _ query: String = "", found: [Work] = []) -> [Work] {
        if scope == .tasks { return [] }
        let terms = query.folded.split(whereSeparator: \.isWhitespace)
        var result = (scope == .discover ? found : items).filter { item in
            if hidesLocalPage(item) { return false }
            if !terms.isEmpty {
                let index = item.searchText
                guard terms.allSatisfy({ index.contains($0) }) else { return false }
            }
            if scope == .archived { return item.archived }
            guard !item.archived else { return false }
            switch scope {
            case .recent: return item.lastOpened != nil
            case .favorites: return item.favorite
            case .kind(let k): return item.kind == k
            case .group(let g): return item.group == g
            default: return true
            }
        }
        if scope == .recent { result.sort { ($0.lastOpened ?? .distantPast) > ($1.lastOpened ?? .distantPast) } }
        return result
    }
    mutating func move(_ id: UUID, onto destination: UUID) {
        guard let from = items.firstIndex(where: { $0.id == id && !$0.archived }),
              let to = items.firstIndex(where: { $0.id == destination && !$0.archived }), from != to else { return }
        let work = items.remove(at:from)
        items.insert(work,at:to)
    }
    mutating func changeGroup(_ old: String?, to name: String) throws {
        let g = name.trimmed
        guard !g.isEmpty, g.count <= 30 else { throw ShelfError("分组名称需要 1 到 30 个字。") }
        guard !groups.contains(where: {$0 != old && $0.folded == g.folded}) else { throw ShelfError("已有同名分组。") }
        if let old, let i = groups.firstIndex(of: old) {
            groups[i] = g
            for j in items.indices where items[j].group == old { items[j].group = g }
        } else { groups.append(g) }
    }
    mutating func deleteGroup(_ name: String) {
        groups.removeAll { $0 == name }
        for i in items.indices where items[i].group == name { items[i].group = "" }
    }
    mutating func save(_ input: Work) throws {
        var work = input
        work.name = work.name.trimmed
        work.target = work.target.trimmed
        work.note = work.note.trimmed
        work.project = work.project.trimmed
        guard !work.name.isEmpty else { throw ShelfError("给作品起个名字。") }
        let url = try work.resolved(work.target)
        let key = Target.canonical(work.target)
        let identity = DiscoveryIndex.key(work.target)
        if let duplicate = items.first(where: { $0.id != work.id && !hidesLocalPage($0) && $0.matchingKeys.contains(identity) }) {
            throw ShelfError("「\(duplicate.name)」已在\(duplicate.archived ? "归档中，请先恢复" : "应用架中")。")
        }
        if url.isFileURL { work.target = shortPath(url) }
        if !work.project.isEmpty {
            let folder = local(work.project)
            guard (work.project.hasPrefix("/") || work.project.hasPrefix("~/")), Target.allowed(folder),
                  (try? folder.resourceValues(forKeys:[.isDirectoryKey]).isDirectory) == true,
                  folder.pathExtension.lowercased() != "app" else { throw ShelfError("工程目录不存在，请重新选择或清空。") }
            work.project = shortPath(folder)
        }
        if !groups.contains(work.group) { work.group = "" }
        if let index = items.firstIndex(where: { $0.id == work.id }) {
            if Target.canonical(items[index].target) != key {
                work.extras = []
                work.lastOpened = nil
                if let old = items[index].discovery, !old.projectOnly {
                    preferences.ignored.append(.init(id:UUID(),name:items[index].name,keys:old.keys))
                    work.discovery = nil
                }
            }
            items[index] = work
        } else if let index = items.firstIndex(where: { hidesLocalPage($0) && DiscoveryIndex.key($0.target) == identity }) {
            // Re-adding a hidden automatic page explicitly turns it into a manual entry.
            work.id = items[index].id
            work.lastOpened = items[index].lastOpened
            items[index] = work
        } else { items.append(work) }
        suggestions.removeAll { $0.id == work.id || Target.canonical($0.target) == key }
    }
    func discover(in root: URL) -> [Work] {
        var known = Set(items.flatMap { [$0.target] + $0.extras.map(\.target) }.map(Target.canonical))
        var result = suggestions.filter { known.insert(Target.canonical($0.target)).inserted }
        func children(_ folder: URL) -> [URL] {
            (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isSymbolicLinkKey,.isDirectoryKey], options: .skipsHiddenFiles)) ?? []
        }
        func ordinary(_ file: URL) -> Bool {
            (try? file.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink) == false && Target.allowed(file)
        }
        let first = children(root).filter(ordinary)
        let folders = first.filter { $0.hasDirectoryPath && $0.pathExtension.isEmpty && !["archive","backup","回收站","备份","node_modules"].contains($0.lastPathComponent.lowercased()) }
        for url in (first + folders.flatMap(children)).sorted(by: { $0.path < $1.path }) {
            guard ["app","html","htm"].contains(url.pathExtension.lowercased()), ordinary(url),
                  Bundle.main.bundleURL.standardizedFileURL != url.standardizedFileURL,
                  known.insert(Target.canonical(url.path)).inserted,
                  (try? Target.resolve(url.path)) != nil else { continue }
            result.append(.from(url))
        }
        return result
    }
}

struct LibraryFile {
    var file: URL
    static let live = LibraryFile(file: home.appendingPathComponent("Library/Application Support/AppShelf/library.json"))
    private var backup: URL { file.deletingLastPathComponent().appendingPathComponent("previous.json") }
    func read() throws -> Library {
        if !fm.fileExists(atPath:file.path) {
            guard !fm.fileExists(atPath:backup.path) else { throw ShelfError("原资料库缺失，已保留 previous.json，请先恢复。") }
            return Library()
        }
        let value = try JSONDecoder().decode(Library.self, from:Data(contentsOf:file))
        guard value.version == 1, Set(value.items.map(\.id)).count == value.items.count,
              Set(value.groups).count == value.groups.count else { throw ShelfError("资料库版本或内容异常。") }
        return value
    }
    func write(_ value: Library, replacing previous: Library) throws {
        guard try read() == previous else { throw ShelfError("资料库已在别处修改，请重新打开应用架后再试。") }
        let folder = file.deletingLastPathComponent()
        try fm.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        func put(_ contents: Data, at url: URL) throws {
            try contents.write(to:url, options:.atomic)
            try fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:url.path)
        }
        if fm.fileExists(atPath:file.path) { try put(Data(contentsOf:file), at:backup) }
        try put(encoder.encode(value), at:file)
    }
}
