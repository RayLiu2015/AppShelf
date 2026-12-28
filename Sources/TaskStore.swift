import Foundation
import Combine

struct ScheduledItem: Codable, Identifiable, Equatable {
    let id: String
    var name, status, rule, prompt, provider, model: String
    let kind, cwd, file, revision, warning, nativeModel: String
    struct Receipt: Codable, Equatable {
        let at: Double
        let status: String
        let startedAt: Double?
        let reportedModel: String?
        let toolSteps: Int?
        let deniedActions: Int?

        var warning: String? {
            switch status {
            case "权限受阻":
                let count = deniedActions.map { "\($0) 项" } ?? "部分"
                return "Antigravity 拒绝了\(count)需要确认的操作。请先核对已执行的步骤，再检查 CLI 权限或切回原始 Codex。"
            case "未收到正文":
                return "未收到最终回复，无法确认完成。请在 Codex 中核查本轮执行记录。"
            case "调用失败":
                return "请在 Codex 中核查失败原因和已执行的步骤。应用架不会自动重试。"
            default:
                return nil
            }
        }
    }
    let next, last: Double?
    let receipt: Receipt?
    let synced: Bool?
    var isAgent: Bool { kind == "launchd" }
    var active: Bool { status == "ACTIVE" }
    var statusTitle: String { isAgent ? status : active ? "已启用" : "已暂停" }
    var category: String { isAgent ? "launchd" : kind == "cron" ? "独立任务" : "会话任务" }
    var modelTitle: String { provider == "Codex" ? "Codex · " + nativeModel : provider + " · " + model }
    var schedule: String { isAgent ? rule : Schedule.summary(rule) }
    var editable: Bool { !isAgent && warning.isEmpty }
    var waitingForReceipt: Bool {
        guard active, provider != "Codex", !isAgent else { return false }
        guard let receipt else { return true }
        guard let last else { return false }
        return last > (receipt.startedAt ?? receipt.at) + 3000
    }
}

enum Schedule {
    static let days = ["MO","TU","WE","TH","FR","SA","SU"]
    static let names = ["周一","周二","周三","周四","周五","周六","周日"]
    static func summary(_ value: String) -> String {
        var fields: [String:String] = [:]
        for pair in value.split(separator:";") {
            let kv = pair.split(separator:"=", maxSplits:1)
            if kv.count == 2 { fields[String(kv[0])] = String(kv[1]) }
        }
        let interval = fields["INTERVAL"].flatMap(Int.init) ?? 1
        let freq = fields["FREQ"] ?? ""
        let daysShown = fields["BYDAY"]?.split(separator:",").map(String.init) ?? []
        let prefix: String
        if interval == 1 && daysShown == Array(days.prefix(5)) {
            prefix = "周一至周五"
        } else if interval == 1 && !daysShown.isEmpty {
            prefix = daysShown.map { token in
                days.firstIndex(of:token).map { names[$0] } ?? token
            }.joined(separator:"、")
        } else {
            guard let unit = ["DAILY":"天","WEEKLY":"周","HOURLY":"小时","MINUTELY":"分钟","MONTHLY":"月"][freq]
            else { return "自定义时间" }
            prefix = interval == 1 ? "每" + unit : "每 \(interval) " + unit
        }
        let hours = (fields["BYHOUR"] ?? "").split(separator:",").compactMap { Int($0) }
        let minutes = (fields["BYMINUTE"] ?? "0").split(separator:",").compactMap { Int($0) }
        let times = hours.flatMap { hour in minutes.map { String(format:"%02d:%02d",hour,$0) } }
        var parts = [prefix] + (times.isEmpty ? [] : [times.joined(separator:"、")])
        if let count = fields["COUNT"] { parts.append("共 \(count) 次") }
        if let until = fields["UNTIL"] { parts.append("截止 " + until) }
        if fields.keys.contains(where:{ !["INTERVAL","FREQ","BYDAY","BYHOUR","BYMINUTE","BYSECOND","COUNT","UNTIL"].contains($0) })
            || (interval > 1 && !daysShown.isEmpty) { return "自定义时间" }
        return parts.joined(separator:"  ")
    }
}

struct ModelOption: Codable, Hashable {
    let provider, model, title: String
}

struct TaskList: Decodable {
    let rows: [ScheduledItem]
    let issues: [String]
}
struct Catalog: Decodable {
    let choices: [ModelOption]
    let issues: [String]
}
struct BridgeMessage: Decodable { let message: String }

enum TaskBridge {
    static func request<Response: Decodable & Sendable>(_ arguments:[String], item:ScheduledItem? = nil, input payloadData:Data? = nil) async throws -> Response {
        try await Task.detached(priority:.userInitiated) {
            guard let file = Bundle.main.url(forResource:"task-runner", withExtension:nil) else {
                throw ShelfError("缺少任务执行工具，请重新构建应用架。")
            }
            let process = Process()
            process.executableURL = URL(fileURLWithPath:"/bin/sh")
            process.arguments = [file.path] + arguments
            let output = Pipe(), input = Pipe()
            process.standardInput = input
            process.standardOutput = output
            process.standardError = output
            let payload = try payloadData ?? item.map { try JSONEncoder().encode($0) }
            try process.run()
            if let payload { try input.fileHandleForWriting.write(contentsOf:payload) }
            try input.fileHandleForWriting.close()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                throw ShelfError(String(decoding:data.prefix(600),as:UTF8.self).trimmed)
            }
            return try JSONDecoder().decode(Response.self,from:data)
        }.value
    }
}

@MainActor
final class TaskStore: ObservableObject {
    @Published var rows: [ScheduledItem] = []
    @Published var issues: [String] = []
    @Published var loading = false
    @Published var saving = false
    @Published var notice = ""
    @Published var error = ""
    @Published var models: [ModelOption] = []
    @Published var modelIssues: [String] = []
    @Published var scanning = false

    func load() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            let result: TaskList = try await TaskBridge.request(["list"])
            rows = result.rows.sorted { a,b in
                if a.isAgent != b.isAgent { return !a.isAgent }
                if a.statusTitle != b.statusTitle {
                    return a.active || a.status == "已加载"
                }
                if let n = a.next, let m = b.next, n != m { return n < m }
                if (a.next == nil) != (b.next == nil) { return a.next != nil }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
            issues = result.issues
        } catch {
            issues = [error.localizedDescription]
            rows = []
        }
    }

    func scan() async {
        guard !scanning else { return }
        scanning = true
        defer { scanning = false }
        do {
            let result: Catalog = try await TaskBridge.request(["models"])
            models = result.choices
            modelIssues = result.issues
        } catch {
            modelIssues = [error.localizedDescription]
        }
    }

    func save(_ item: ScheduledItem) async throws {
        guard !saving && item.editable else { throw ShelfError("当前无法保存任务。") }
        saving = true
        defer { saving = false }
        let result: BridgeMessage = try await TaskBridge.request(["save"],item:item)
        notice = result.message
        await load()
    }
}
