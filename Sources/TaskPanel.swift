import SwiftUI

struct TaskPanel: View {
    @EnvironmentObject private var shelf: Shelf
    @StateObject private var store = TaskStore()
    @State private var agents = false
    @State private var selected: String?
    @State private var editing: ScheduledItem?
    @FocusState private var focus: Bool
    private var tasks: [ScheduledItem] {
        store.rows.filter { row in
            guard row.isAgent == agents else { return false }
            let words = [row.name,row.statusTitle,row.schedule,row.category,row.modelTitle,row.cwd,row.prompt]
                .joined(separator:" ").folded
            return shelf.query.folded.split(separator:" ").allSatisfy { words.contains($0) }
        }
    }
    private var focused: ScheduledItem? { tasks.first { $0.id == selected } ?? tasks.first }
    private var header: some View {
        HStack(spacing:12) {
            Text("定时任务").font(.system(size:25,weight:.bold))
            Spacer()
            HStack {
                Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索任务或模型",text:$shelf.query).textFieldStyle(.plain).focused($focus)
                    .onExitCommand { shelf.query = ""; focus = false }
                if !shelf.query.isEmpty {
                    Button { shelf.query = "" } label: { Image(systemName:"xmark.circle.fill") }.buttonStyle(.plain)
                }
            }.padding(.horizontal,12).frame(maxWidth:220).frame(height:34)
                .background(.background.opacity(0.65),in:Capsule())
            Button { Task { store.notice = ""; await store.load() } } label: {
                Image(systemName:"arrow.clockwise").frame(width:24,height:23)
            }.buttonStyle(.borderless).help("重新读取本机任务").disabled(store.loading || store.saving)
        }.padding(.top,46).padding(.bottom,18)
    }

    var body: some View {
        VStack(alignment:.leading,spacing:0) {
            header
            HStack(spacing:12) {
                Picker("任务来源",selection:$agents) {
                    Text("Codex  \(store.rows.filter { !$0.isAgent }.count)").tag(false)
                    Text("launchd  \(store.rows.filter(\.isAgent).count)").tag(true)
                }.labelsHidden().pickerStyle(.segmented).frame(width:248)
                Spacer()
                if store.loading || store.saving { ProgressView().controlSize(.small) }
                Text(agents ? "仅查看 · 用户 LaunchAgents" : "由 Codex 调度")
                    .font(.callout).foregroundStyle(.secondary)
            }.padding(.bottom,14)
            if !store.issues.isEmpty {
                Label(store.issues.joined(separator:"\n"),systemImage:"exclamationmark.triangle")
                    .foregroundStyle(.orange).lineLimit(3).help(store.issues.joined(separator:"\n")).padding(.bottom,8)
            }
            if !store.notice.isEmpty && !agents {
                Label(store.notice,systemImage:"checkmark.circle").foregroundStyle(.secondary).padding(.bottom,8)
            }
            if let item = focused {
                HStack(spacing:0) {
                    ScrollView {
                        LazyVStack(spacing:4) {
                            ForEach(tasks) { task in
                                Button { selected = task.id } label: {
                                    TaskRow(item:task,chosen:task.id == item.id)
                                }.buttonStyle(.plain)
                            }
                        }.padding(7)
                    }.frame(minWidth:220,idealWidth:275,maxWidth:310)
                    Divider()
                    detail(item).frame(minWidth:320,maxWidth:.infinity)
                }.background(.regularMaterial,in:RoundedRectangle(cornerRadius:18))
                .clipShape(RoundedRectangle(cornerRadius:18))
                .overlay(RoundedRectangle(cornerRadius:18).strokeBorder(.secondary.opacity(0.14)))
            } else if !store.loading {
                ContentUnavailableView(shelf.query.isEmpty ? (agents ? "没有用户定时脚本" : "没有本地 Codex 任务") : "没有匹配的任务",
                                       systemImage: "calendar.badge.clock",
                                       description:Text(shelf.query.isEmpty ? (agents ? "检查 ~/Library/LaunchAgents" : "请在 Codex 中创建定时任务后刷新。") : "换个关键词试试。"))
            } else { Spacer() }
        }.padding(.horizontal,25).padding(.bottom,24)
        .task { await store.load() }
        .onReceive(Timer.publish(every:30,on:.main,in:.common).autoconnect()) { _ in
            guard NSApp.isActive, !agents, editing == nil, !store.saving,
                  store.rows.contains(where:{ !$0.isAgent && ($0.synced == false || ($0.active && $0.provider != "Codex")) })
            else { return }
            Task { await store.load() }
        }
        .onChange(of:agents) { _,_ in shelf.query = ""; selected = nil }
        .onChange(of:shelf.focusSearch) { _,_ in focus = true }
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in
            if editing == nil && !store.saving { Task { await store.load() } }
        }
        .sheet(item:$editing) { item in
            TaskEditor(store:store, item:item)
        }
        .alert("无法保存",isPresented:Binding(get:{ !store.error.isEmpty },set:{ if !$0 { store.error = "" } })) {
            Button("知道了") {}
        } message: { Text(store.error) }
    }

    private func detail(_ item:ScheduledItem) -> some View {
        VStack(alignment:.leading,spacing:0) {
            ScrollView {
                VStack(alignment:.leading,spacing:16) {
                    HStack {
                        Text(item.category).font(.callout).foregroundStyle(.secondary)
                        Spacer()
                        statusLabel(item)
                    }
                    Text(item.name).font(.system(size:20,weight:.semibold)).textSelection(.enabled)
                    if !item.warning.isEmpty { Text(item.warning).foregroundStyle(.orange) }
                    if !item.isAgent {
                        field("执行模型",item.modelTitle)
                        if item.provider != "Codex" { field("调度","Codex · " + item.nativeModel) }
                    }
                    field("执行时间",item.schedule)
                    if !item.isAgent {
                        field("配置版本", item.synced == true ? "Codex 已读取" : "尚未确认同步")
                    }
                    if item.active { field("下次计划",time(item.next) ?? "暂无记录") }
                    if let last = time(item.last) { field("上次触发",last) }
                    if item.waitingForReceipt {
                        field("模型回执",item.receipt == nil ? "切换后尚无调用记录" : "最近触发后尚无新回执")
                    }
                    if let receipt = item.receipt, let stamp = time(receipt.at) {
                        field(item.waitingForReceipt ? "之前调用" : "模型调用",receipt.status + " · " + stamp)
                        if let warning = receipt.warning, !item.waitingForReceipt {
                            Label(warning,systemImage:"exclamationmark.triangle")
                                .foregroundStyle(.orange).fixedSize(horizontal:false,vertical:true)
                        }
                        if let reported = receipt.reportedModel {
                            field("实际模型",reported + (reported == item.model ? " · 与选择一致" : " · 与选择不符"))
                                .foregroundStyle(reported == item.model ? Color.primary : Color.red)
                        }
                        if let steps = receipt.toolSteps {
                            field("工具步骤","\(steps) 次 · 执行结果请在 Codex 查看")
                        }
                    }
                    if !item.cwd.isEmpty { field("工作目录",item.cwd) }
                    Divider()
                    Text(item.isAgent ? "程序或脚本" : "任务内容").font(.headline)
                    Text(item.prompt.isEmpty ? "未指定" : item.prompt)
                        .lineSpacing(4).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)
                    if item.isAgent {
                        Label("只读展示定时规则。加载状态与脚本执行结果可能不同。",systemImage:"lock")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }.frame(maxWidth:.infinity,alignment:.leading).padding(21)
            }.id(item.id)
            Divider()
            HStack {
                Button { shelf.reveal(item.file) } label: { Image(systemName:"folder") }.help("在访达中显示配置文件")
                Spacer()
                if item.editable {
                    Button(item.active ? "暂停" : "启用") { toggle(item) }
                    Button("编辑与切换模型") { editing = item }.buttonStyle(.borderedProminent)
                } else {
                    Text("只读").foregroundStyle(.secondary)
                }
            }.padding(15).disabled(store.saving || store.loading)
        }
    }

    private func toggle(_ item:ScheduledItem) {
        let action = item.active ? "暂停" : "启用"
        guard shelf.confirm("\(action)「\(item.name)」？",
                            item.active ? "已开始的任务会继续执行。" : "Codex 将按原计划调度，执行模型为 \(item.modelTitle)。", action)
        else { return }
        var changed = item
        changed.status = item.active ? "PAUSED" : "ACTIVE"
        selected = item.id
        Task {
            do { try await store.save(changed) }
            catch { store.error = error.localizedDescription }
        }
    }

    private func field(_ title:String,_ value:String) -> some View {
        HStack(alignment:.firstTextBaseline,spacing:12) {
            Text(title).foregroundStyle(.secondary).frame(width:56,alignment:.leading)
            Text(value).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
        }
    }

    private func time(_ ms:Double?) -> String? {
        ms.map { Date(timeIntervalSince1970:$0/1000).formatted(date:.abbreviated,time:.shortened) }
    }
}

private func statusLabel(_ item:ScheduledItem) -> some View {
    HStack(spacing:5) {
        Circle().fill(item.active || item.status == "已加载" ? Color(hex:0x199f81) : .secondary).frame(width:7,height:7)
        Text(item.statusTitle).font(.caption).foregroundStyle(.secondary)
    }
}

private struct TaskRow: View {
    let item: ScheduledItem
    let chosen: Bool
    var body: some View {
        VStack(alignment:.leading,spacing:6) {
            Text(item.name).font(.system(size:14,weight:.semibold)).lineLimit(2).truncationMode(.middle)
            Text(item.schedule).foregroundStyle(.secondary).lineLimit(1).font(.callout).monospacedDigit()
            HStack {
                statusLabel(item)
                if let receipt = item.receipt, receipt.warning != nil, !item.waitingForReceipt {
                    Label(receipt.status,systemImage:"exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange).lineLimit(1)
                }
                Spacer(minLength:4)
                if !item.isAgent {
                    Text(item.provider == "Codex" ? item.category : item.provider).font(.caption)
                        .lineLimit(1).foregroundStyle(item.provider == "Codex" ? .secondary : Color.skyBlue)
                }
            }
        }.padding(12).frame(maxWidth:.infinity,alignment:.leading)
            .background(Color.skyBlue.opacity(chosen ? 0.15 : 0),in:RoundedRectangle(cornerRadius:12))
            .contentShape(Rectangle())
    }
}
