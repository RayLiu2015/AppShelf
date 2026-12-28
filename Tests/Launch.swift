import AppKit
import Foundation

// Launch a clean, disposable test application. Never open a user's entry.
@main struct LaunchCheck {
    @MainActor static func main() throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let folder = URL(fileURLWithPath: CommandLine.arguments[1])
        let bundle = folder.appendingPathComponent("Probe.app")
        let store = LibraryFile(file:folder.appendingPathComponent("test/library.json"))
        let shelf = Shelf(file:store, discoveryRoot:folder)
        let item = Work.from(bundle)
        try shelf.commit(item)
        shelf.launch(item)
        let deadline = Date().addingTimeInterval(9)
        while (shelf.entries(.recent).isEmpty || !fm.fileExists(atPath:folder.appendingPathComponent("opened").path)) && Date() < deadline && shelf.error == nil {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        if let failure = shelf.error { throw ShelfError(failure) }
        let recent = try store.read().filter(.recent)
        guard recent.first?.id == item.id, fm.fileExists(atPath:folder.appendingPathComponent("opened").path) else {
            throw ShelfError("未收到临时应用启动回执")
        }
        print("通过本机启动、回执与最近打开记录检查")
    }
}
