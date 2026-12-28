import SwiftUI

struct TaskEditor: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: TaskStore
    let original: ScheduledItem
    @State private var draft: ScheduledItem
    @State private var replaceTime = false
    @State private var days = Set(Schedule.days)
    @State private var time = Calendar.current.date(bySettingHour:9,minute:0,second:0,of:Date()) ?? Date()
    @State private var testing = false
    @State private var result = ""
    @State private var error = ""
    @State private var failedTest = false
    @State private var confirm = false

    init(store:TaskStore,item:ScheduledItem) {
        self.store = store
        self.original = item
        _draft = State(initialValue:item)
    }

    private var newRule: String {
        if !replaceTime { return original.rule }
        let selected = Schedule.days.filter { days.contains($0) }
        let freq = selected.count == 7 ? "DAILY" : "WEEKLY;BYDAY=" + selected.joined(separator:",")
        let calendar = Calendar.current
        return "\(freq);BYHOUR=\(calendar.component(.hour,from:time));BYMINUTE=\(calendar.component(.minute,from:time));BYSECOND=0"
    }
    private var busy: Bool { testing || store.saving }
    private var changed: Bool { draft != original || newRule != original.rule }
    private var chosen: ModelOption? {
        store.models.first { $0.provider == draft.provider && $0.model == draft.model }
    }
    private var modelChanged: Bool { draft.provider != original.provider || draft.model != original.model }
    private var needsConfirm: Bool { (draft.provider != "Codex" && (modelChanged || draft.prompt != original.prompt)) || replaceTime }

    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            HStack {
                Text("编辑定时任务").font(.title2.bold())
                Spacer()
                Label("Codex 调度", systemImage:"calendar.badge.clock").foregroundStyle(.secondary)
            }
            TextField("任务名称",text:$draft.name).textFieldStyle(.roundedBorder)
            modelPicker
            Divider()
            HStack {
                Text("执行时间").font(.headline)
                Spacer()
                Toggle("替换原计划",isOn:$replaceTime).toggleStyle(.switch).controlSize(.small)
            }
            if replaceTime {
                HStack(spacing:5) {
                    ForEach(Schedule.days.indices,id:\.self) { i in
                        let key = Schedule.days[i]
                        Toggle(Schedule.names[i],isOn:Binding(get:{ days.contains(key) },set:{
                            if $0 { days.insert(key) } else { days.remove(key) }
                        })).toggleStyle(.button)
                    }
                    Spacer()
                    DatePicker("时间",selection:$time,displayedComponents:.hourAndMinute).labelsHidden()
                }
                Text("替换后每个选中日触发一次，原多时段和截止条件将移除。").font(.callout).foregroundStyle(.orange)
            } else {
                Text(original.schedule).foregroundStyle(.secondary).lineLimit(2).help(original.schedule)
            }
            Text("任务内容").font(.headline)
            TextEditor(text:$draft.prompt).font(.body).scrollContentBackground(.hidden).padding(8)
                .background(.background,in:RoundedRectangle(cornerRadius:9))
                .overlay(RoundedRectangle(cornerRadius:9).strokeBorder(.secondary.opacity(0.22)))
                .frame(minHeight:100,idealHeight:180)
            if !error.isEmpty { Text(error).foregroundStyle(.red).lineLimit(3).textSelection(.enabled) }
            HStack {
                Text(original.statusTitle + " · " + original.category).foregroundStyle(.secondary)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(store.saving ? "保存中…" : "保存") {
                    if needsConfirm { confirm = true } else { save() }
                }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                .disabled(!changed || (failedTest && modelChanged) || draft.name.trimmed.isEmpty || draft.prompt.trimmed.isEmpty ||
                          (replaceTime && days.isEmpty) || (modelChanged && draft.provider != "Codex" && chosen == nil))
            }
        }.padding(24).frame(width:620,height:640)
        .disabled(busy).interactiveDismissDisabled(busy || changed)
        .task { if store.models.isEmpty { await store.scan() } }
        .alert("保存任务变更？",isPresented:$confirm) {
            Button("取消",role:.cancel) {}
            Button("确认保存") { save() }
        } message: {
            Text("执行模型为 \(draft.modelTitle)。\n\(Schedule.summary(newRule))。"
                 + (draft.provider == "Codex" ? "" : "\n任务正文将交给所选 CLI 及其服务商，可能涉及本机项目数据和模型费用。请确认权限范围和数据可用性。"))
        }
    }

    private var modelPicker: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text("执行模型").font(.headline)
                Spacer()
                if store.scanning { ProgressView().controlSize(.small) }
                Button("刷新模型",systemImage:"arrow.clockwise") {
                    Task { await store.scan() }
                }.buttonStyle(.borderless).disabled(store.scanning)
            }
            HStack {
                Menu {
                    Button("原始 Codex · " + original.nativeModel) { select("Codex","") }
                    Divider()
                    ForEach(["Antigravity","DeepSeek","Claude Code","Codex CLI"],id:\.self) { provider in
                        let choices = store.models.filter { $0.provider == provider }
                        if !choices.isEmpty {
                            Menu(provider) {
                                ForEach(choices,id:\.self) { choice in
                                    Button { select(provider,choice.model) } label: {
                                        if choice == chosen { Label(choice.title,systemImage:"checkmark") }
                                        else { Text(choice.title) }
                                    }
                                }
                            }
                        }
                    }
                } label: {
                    Text(chosen.map { $0.provider + " · " + $0.title } ?? draft.modelTitle).lineLimit(1)
                }.frame(maxWidth:.infinity)
                if draft.provider != "Codex" {
                    Button(testing ? "测试中…" : "测试连接") { test() }
                        .help("在临时目录发送一条固定测试文本，可能消耗少量额度。")
                }
            }
            if draft.provider == "Codex" {
                Text("Codex 按原方式执行。切换仅影响当前任务。").foregroundStyle(.secondary)
            } else {
                Text("所选 CLI 不继承 Codex 的聊天历史、专属工具和授权。需要人工确认的操作可能受阻，失败时不会自动换模型。")
                    .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
            if !store.modelIssues.isEmpty {
                Text(store.modelIssues.joined(separator:"  ")).font(.caption).foregroundStyle(.orange)
                    .lineLimit(2).help(store.modelIssues.joined(separator:"\n"))
            }
            if !result.isEmpty { Text(result).font(.callout).foregroundStyle(.green) }
        }
    }

    private func select(_ provider:String,_ model:String) {
        draft.provider = provider
        draft.model = model
        result = ""
        error = ""
        failedTest = false
    }
    private func test() {
        testing = true
        error = ""
        result = ""
        Task {
            defer { testing = false }
            do {
                let message: BridgeMessage = try await TaskBridge.request(["probe",draft.provider,draft.model])
                result = message.message
                failedTest = false
            } catch {
                self.error = error.localizedDescription
                failedTest = true
            }
        }
    }
    private func save() {
        var value = draft
        value.rule = newRule
        Task {
            do {
                try await store.save(value)
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}
