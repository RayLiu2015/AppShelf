import SwiftUI

struct DiscoverySettings: View {
    @EnvironmentObject private var shelf: Shelf
    @Environment(\.dismiss) private var dismiss
    @State private var options = DiscoveryOptions()
    @State private var error = ""

    var body: some View {
        VStack(alignment:.leading,spacing:11) {
            Label("发现设置",systemImage:"sparkle.magnifyingglass").font(.title2.bold())
            Toggle("自动收录新作品",isOn:$options.enabled).toggleStyle(.switch)
            Text("启动、回到前台和运行期间每 90 秒检查本机作品。")
                .foregroundStyle(.secondary).font(.callout)
            Toggle("自动收录已发布的 Codex Sites 网站",isOn:$options.sites)
            Text("启动时和运行期间每 15 分钟同步当前账号，包括手机发布的网站。优先打开线上版，右键可打开本地副本。关闭后保留已收录的网站。")
                .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal:false,vertical:true)
            Toggle("自动收录本地网页",isOn:$options.includesLocalPages)
            Text("包括 HTML、网页工程和本机服务。关闭后隐藏自动收录的本地网页，保留游戏和手动添加、收藏或编辑过的作品。")
                .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal:false,vertical:true)
            Divider()
            Text("扫描范围").font(.headline)
            Text("包括 Codex、Claude 和 Antigravity 的本地作品目录、关联项目中的常用输出位置，以及用户目录下的 Applications、Developer、Projects 和 Github。来源标签表示发现位置或工具关联。")
                .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            HStack {
                Text("其他目录").font(.headline)
                Spacer()
                Button("添加目录…",systemImage:"folder.badge.plus") { add() }
            }
            List {
                if options.folders.isEmpty { Text("没有额外目录").foregroundStyle(.secondary) }
                ForEach(options.folders,id:\.self) { path in
                    HStack {
                        Text(path).lineLimit(1).truncationMode(.middle).help(path)
                        Spacer()
                        Button("移除") { options.folders.removeAll { $0 == path } }
                    }
                }
            }.frame(height:62)
            Text("已忽略的作品（\(options.ignored.count)）").font(.headline)
            List {
                if options.ignored.isEmpty { Text("右键作品可选择「忽略此作品」").foregroundStyle(.secondary) }
                ForEach(options.ignored) { item in
                    HStack {
                        Text(item.name).lineLimit(1)
                        Spacer()
                        Button("恢复收录") { options.ignored.removeAll { $0.id == item.id } }
                    }
                }
            }.frame(height:68)
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("完成") {
                    do {
                        let old = shelf.library.preferences
                        try shelf.update { $0.preferences = options }
                        dismiss()
                        if options.enabled && options.sites && (!old.enabled || !old.sites) { shelf.syncSites(force:true) }
                        if options.enabled { shelf.scan(force:true) }
                    } catch { self.error = error.localizedDescription }
                }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width:545).onAppear { options = shelf.library.preferences }
    }

    private func add() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            let dir = url.standardizedFileURL
            guard ![home.path,"/",home.appendingPathComponent("Library").path].contains(dir.path),
                  Target.allowed(dir),dir.pathExtension != "app" else {
                error = "请选择具体的作品目录。"
                continue
            }
            let path = shortPath(dir)
            if !options.folders.contains(path) { options.folders.append(path) }
        }
    }
}
