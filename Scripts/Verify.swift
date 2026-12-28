import AppKit
import Foundation

// Validate that Launch Services has a handler, without opening any application or URL.
@main struct Verify {
    @MainActor static func main() throws {
        guard fm.fileExists(atPath:LibraryFile.live.file.path) else { throw ShelfError("还没有资料库") }
        let catalog = try LibraryFile.live.read()
        var handled=0, unavailable=0
        for work in catalog.filter(.all) {
            for address in [work.target] + work.extras.map(\.target) {
                do {
                    let url = try work.resolved(address)
                    if !work.isProjectOnly && (url.pathExtension != "app" || !url.isFileURL) {
                        guard NSWorkspace.shared.urlForApplication(toOpen:url) != nil else { throw ShelfError("没有默认打开方式") }
                    }
                    handled += 1
                } catch {
                    print("需检查「\(work.name)」",error.localizedDescription)
                    unavailable += 1
                }
            }
        }
        for kind in Kind.allCases { print(kind.rawValue, catalog.filter(.kind(kind)).count) }
        print("已核对主入口与附加入口 \(handled) 个，待处理 \(unavailable) 个。未实际打开。")
        if unavailable != 0 { exit(1) }
    }
}
