import SwiftUI
import UniformTypeIdentifiers

enum Dialog: Identifiable {
    case work(Work), group(String?), discovery
    var id: String {
        switch self { case .discovery: "discovery"; case .work(let w): w.id.uuidString; case .group(let g): "group-" + (g ?? "") }
    }
}
@MainActor
final class Shelf: ObservableObject {
    @Published private(set) var library = Library()
    @Published var found: [Work] = []
    @Published var scope: Scope = .all
    @Published var query = ""
    @Published var dialog: Dialog?
    @Published var error: String?
    @Published var damaged: String?
    @Published var missing: Set<UUID> = []
    @Published var focusSearch = false
    @Published var cursor: UUID?
    @Published var scanning = false
    @Published private(set) var iconRefresh = 0
    @Published var scanMessage = ""
    @Published var scanIssues: [String] = []
    @Published private(set) var syncingSites = false
    @Published private(set) var siteSyncMessage = ""
    @Published private(set) var siteSyncError: String?
    private var lastSiteAttempt = Date.distantPast
    private var pendingScan = false
    private var lastScan = Date.distantPast
    let file: LibraryFile
    private let discoveryRoot: URL
    init(file: LibraryFile = .live, discoveryRoot: URL = home.appendingPathComponent("Developer")) {
        self.file = file
        self.discoveryRoot = discoveryRoot
        do { library = try file.read(); refresh() }
        catch { damaged = "未能读取本机资料库。为保护原文件，已暂停写入。\n" + error.localizedDescription }
    }
    func refresh() {
        if file.file == LibraryFile.live.file {
            found = library.suggestions
            scan()
        } else {
            found = library.discover(in:discoveryRoot)
        }
        updateMissing()
    }
    private func updateMissing() {
        missing = Set(library.items.filter { !library.hidesLocalPage($0) && $0.isLocal && (try? $0.resolved($0.target)) == nil }.map(\.id))
    }
    func syncSites(force:Bool = false) {
        let options = library.preferences
        guard file.file == LibraryFile.live.file, damaged == nil, options.sites, !syncingSites,
              force || (options.enabled && Date().timeIntervalSince(lastSiteAttempt) >= 15*60) else { return }
        lastSiteAttempt = Date()
        syncingSites = true
        siteSyncError = nil
        Task {
            defer { syncingSites = false }
            do {
                let report:SiteSyncReport = try await TaskBridge.request(["sync-sites"])
                guard library.preferences.sites else { return }
                guard let count = report.count, report.error == nil else {
                    siteSyncError = report.error ?? "未能读取 Sites 清单"
                    return
                }
                let time = Date().formatted(date:.omitted,time:.shortened)
                siteSyncMessage = "Sites 已同步 \(count) 个网站 · \(time)"
                if library.preferences.enabled || force { scan(force:true) }
            } catch {
                siteSyncError = "未能同步 Sites，请检查 Codex 连接。"
            }
        }
    }
    func scan(force: Bool = false) {
        let options = library.preferences
        guard file.file == LibraryFile.live.file, damaged == nil else { return }
        if !options.enabled && !force { iconRefresh += 1 }
        syncSites()
        if scanning {
            if force { pendingScan = true }
            return
        }
        guard force || (options.enabled && Date().timeIntervalSince(lastScan) > 12) else { return }
        scanning = true
        Task {
            defer {
                scanning = false
                iconRefresh += 1
                lastScan = Date()
                if pendingScan {
                    pendingScan = false
                    if library.preferences.enabled { scan(force:true) }
                }
            }
            do {
                let input = try JSONEncoder().encode(options)
                let report:ScanReport = try await TaskBridge.request(["discover"],input:input)
                guard library.preferences == options else { return }
                var count = 0
                try update { count = $0.incorporate(report) }
                found = library.suggestions
                updateMissing()
                scanIssues = report.issues
                scanMessage = "识别到 \(report.entries.count) 件 · 本次新增 \(count) 件"
            } catch {
                scanIssues = [error.localizedDescription]
                scanMessage = "扫描未完成，已保留原资料库"
            }
        }
    }
    func contains(_ item:Work) -> Bool { library.items.contains { $0.id == item.id } }
    func ignore(_ item:Work) {
        guard confirm("忽略「\(item.name)」？","从资料库移除入口并停止自动收录，可在发现设置中恢复。原文件会保留。","忽略") else { return }
        perform { $0.exclude(item) }
    }
    func entries(_ filter:Scope? = nil) -> [Work] {
        let section = filter ?? scope
        if section == .discover {
            let auto = library.items.filter { $0.discovery != nil && !$0.archived }.sorted {
                ($0.discovery?.modified ?? 0) > ($1.discovery?.modified ?? 0)
            }
            return library.filter(.discover,filter == nil ? query : "",found:auto + found)
        }
        return library.filter(section,filter == nil ? query : "")
    }
    func show(_ next:Scope) {
        query = ""; cursor = nil; scope = next
        if next == .discover { refresh() }
    }
    func update(_ operation: (inout Library) throws -> Void) throws {
        if let damaged { throw ShelfError(damaged) }
        var copy = library
        try operation(&copy)
        if copy != library {
            try file.write(copy,replacing:library)
            library = copy
        }
    }
    func perform(_ operation:(inout Library) throws -> Void) {
        do { try update(operation) } catch { self.error = error.localizedDescription }
    }
    func change(_ work:Work, _ action: (inout Work) -> Void) {
        perform { data in
            if let i = data.items.firstIndex(where: { $0.id == work.id }) { action(&data.items[i]) }
        }
    }
    func place(_ source:Work, in scope:Scope) {
        switch scope {
        case .group(let name): change(source) { $0.group = name }
        case .favorites: change(source) { $0.favorite = true }
        default: break
        }
    }
    func add(_ initial:Work? = nil) {
        var work = initial ?? Work()
        switch scope {
        case .kind(let kind): work.kind = kind
        case .favorites: work.favorite = true
        case .group(let group): work.group = group
        default: break
        }
        dialog = .work(work)
    }
    func commit(_ work:Work) throws {
        try update { try $0.save(work) }
        if !entries().contains(where: { $0.id == work.id }) || scope == .discover {
            show(work.archived ? .archived : .all)
        }
        refresh()
    }
    func confirm(_ title:String,_ detail:String,_ button:String,destructive:Bool = false) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle:button).hasDestructiveAction = destructive
        alert.addButton(withTitle:"取消")
        return alert.runModal() == .alertFirstButtonReturn
    }
    func forget(_ item:Work) {
        guard confirm("从应用架移除「\(item.name)」？","只移除入口和打开记录，保留原文件与网页。","移除入口",destructive:true) else { return }
        perform { $0.exclude(item) }
        refresh()
    }
    func removeGroup(_ name:String) {
        guard confirm("删除分组「\(name)」？","组内作品会留在资料库里。","删除分组",destructive:true) else { return }
        perform { $0.deleteGroup(name) }
        if scope == .group(name) { show(.all) }
    }
    func project(_ path:String) {
        let url = local(path)
        guard Target.allowed(url), fm.fileExists(atPath:url.path),
              NSWorkspace.shared.selectFile(nil,inFileViewerRootedAtPath:url.path)
        else { error = "无法在访达中打开目录，请检查路径。"; return }
    }
    func reveal(_ path:String) {
        let url = local(path)
        guard Target.allowed(url), fm.fileExists(atPath:url.path) else { error = "找不到文件，请重新定位入口。"; return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
    func launch(_ item:Work, shortcut:Shortcut? = nil) {
        if scope == .discover && !contains(item) { dialog = .work(item); return }
        if item.archived { change(item){ $0.archived = false }; return }
        let target = shortcut?.target ?? item.target
        do {
            let url = try item.resolved(target)
            if item.isProjectOnly && target == item.target {
                project(target)
                if error == nil { record(item) }
                return
            }
            if url.isFileURL && url.pathExtension.lowercased() == "app" {
                let config = NSWorkspace.OpenConfiguration()
                config.createsNewApplicationInstance = false
                NSWorkspace.shared.openApplication(at:url, configuration:config) { _, failure in
                    Task { @MainActor in
                        if let failure { self.error = failure.localizedDescription }
                        else { self.record(item) }
                    }
                }
            } else {
                guard NSWorkspace.shared.open(url) else { throw ShelfError("无法打开「\(item.name)」，请检查入口。") }
                record(item)
            }
        } catch { self.error = error.localizedDescription; refresh() }
    }
    func record(_ item:Work) { change(item) { $0.lastOpened = Date() } }
    func drop(_ urls:[URL]) -> Bool {
        guard let url = urls.first else { return false }
        guard urls.count == 1 else { error = "请每次拖入一个应用或网址，以便确认名称与分组。"; return false }
        do {
            _ = try Target.resolve(url.isFileURL ? url.path : url.absoluteString)
            add(.from(url)); return true
        } catch { self.error = error.localizedDescription; return false }
    }
}

struct WorkMenu:View {
    @EnvironmentObject var shelf:Shelf
    var item:Work
    var body:some View {
        if shelf.scope == .discover && !shelf.contains(item) {
            Button("添加到应用架…") { shelf.dialog = .work(item) }
        } else if item.archived {
            Button("恢复到资料库") { shelf.change(item){ $0.archived = false } }
            Button("编辑…") { shelf.dialog = .work(item) }
            Button("移除入口…",role:.destructive) { shelf.forget(item) }
        } else {
            Button("打开") { shelf.launch(item) }
            ForEach(item.extras, id:\.target) { link in
                Button(link.name) { shelf.launch(item,shortcut:link) }
            }
            Divider()
            Button(item.favorite ? "取消收藏" : "加入收藏", systemImage: item.favorite ? "star.slash" : "star") {
                shelf.change(item) { $0.favorite.toggle() }
            }
            Button("移到最前",systemImage:"arrow.up.to.line") {
                shelf.perform { data in
                    if let first = data.items.first(where:{ !$0.archived }) { data.move(item.id,onto:first.id) }
                }
            }
            Menu("移到分组") {
                ForEach([""]+shelf.library.groups,id:\.self) { g in
                    Button { shelf.change(item){ $0.group = g } } label: {
                        if item.group == g { Label(g.isEmpty ? "无分组" : g,systemImage:"checkmark") }
                        else { Text(g.isEmpty ? "无分组" : g) }
                    }
                }
            }
            Button("编辑…",systemImage:"pencil") { shelf.dialog = .work(item) }
        }
        Divider()
        if item.isLocal {
            Button("在访达中显示",systemImage:"magnifyingglass") { shelf.reveal(item.target) }
        }
        if !item.project.isEmpty {
            Button("打开工程目录",systemImage:"folder") { shelf.project(item.project) }
        }
        Button(item.isLocal ? "复制路径" : "复制网址",systemImage:"doc.on.doc") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(item.isLocal ? local(item.target).path : item.target, forType:.string)
        }
        if !item.archived && shelf.contains(item) {
            Divider()
            if item.discovery != nil {
                Button("忽略此作品…",systemImage:"eye.slash") { shelf.ignore(item) }
            }
            Button("归档",systemImage:"archivebox") { shelf.change(item) { $0.archived = true } }
        }
    }
}
