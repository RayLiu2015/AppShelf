import SwiftUI
import Darwin

@main
struct AppShelf: App {
    @StateObject private var shelf = Shelf()
    var body: some Scene {
        Window("应用架", id:"shelf") {
            Panel().environmentObject(shelf)
                .environment(\.websiteIconRefresh,shelf.iconRefresh)
                .onReceive(Timer.publish(every:90, on:.main, in:.common).autoconnect()) { _ in
                    if shelf.dialog == nil { shelf.scan() }
                }
                .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in
                    if shelf.dialog == nil { shelf.refresh() }
                }
                .onReceive(NotificationCenter.default.publisher(for:NSWindow.didBecomeMainNotification)) { event in
                    guard let window = event.object as? NSWindow, window.title == "应用架" else { return }
                    window.isMovableByWindowBackground = true
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width:1140,height:758)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing:.newItem) {
                Button("添加作品…") { shelf.add() }.keyboardShortcut("n").disabled(shelf.dialog != nil)
                Button("新建分组…") { shelf.dialog = .group(nil) }.keyboardShortcut("n",modifiers:[.command,.shift]).disabled(shelf.dialog != nil)
            }
            CommandGroup(after:.textEditing) {
                Button(shelf.scope == .tasks ? "搜索任务" : "搜索作品") { shelf.focusSearch.toggle() }.keyboardShortcut("f").disabled(shelf.dialog != nil)
            }
            CommandMenu("资料库") {
                Button("全部作品") { shelf.show(.all) }.keyboardShortcut("1")
                Button("个人收藏") { shelf.show(.favorites) }.keyboardShortcut("2")
                Button("最近打开") { shelf.show(.recent) }.keyboardShortcut("3")
                Button("定时任务") { shelf.show(.tasks) }.keyboardShortcut("4")
                Divider()
                Button("发现新作品") { shelf.show(.discover) }.keyboardShortcut("r")
                Button("发现设置…") { shelf.dialog = .discovery }.disabled(shelf.dialog != nil)
                Button("显示资料库文件") { shelf.reveal(shelf.file.file.path) }
            }
        }
    }
}
