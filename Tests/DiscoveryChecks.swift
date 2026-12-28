import Foundation

@main
struct DiscoveryChecks {
    static func main() throws {
        let tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:tmp,withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:tmp) }
        let file = LibraryFile(file:tmp.appendingPathComponent("db/library.json"))
        let original = tmp.appendingPathComponent("board.html")
        let moved = tmp.appendingPathComponent("new.html")
        try Data("<title>test</title>".utf8).write(to:original)

        func scan(_ url:URL) -> ScanReport {
            let input = Discovered(keys:["html:abc", DiscoveryIndex.key(url.path)],origins:["Claude","Codex"],
                                   modified:123,projectOnly:false,name:"棋盘",project:tmp.path,
                                   target:url.path,kind:.game,extras:[])
            return ScanReport(entries:[input],issues:[],scanned:2)
        }
        var library = Library()
        precondition(library.incorporate(scan(original))==1)
        let id = library.items[0].id
        library.items[0].name = "我的棋盘"
        library.items[0].note = "备注"
        library.items[0].favorite = true
        library.items[0].lastOpened = Date(timeIntervalSince1970:1000)
        library.items[0].archived = true
        let saved = library
        precondition(library.incorporate(scan(original))==0 && library==saved)
        try fm.moveItem(at:original,to:moved)
        precondition(library.incorporate(scan(moved))==0)
        let item = library.items[0]
        precondition(item.target==moved.path && item.archived && item.name=="我的棋盘" && item.id==id)
        precondition(item.favorite && item.note=="备注" && item.lastOpened==saved.items[0].lastOpened)
        precondition(library.filter(.archived,"claude").count==1)
        library.exclude(item)
        precondition(library.incorporate(scan(moved))==0 && library.items.isEmpty)
        library.preferences.ignored=[]
        precondition(library.incorporate(scan(moved))==1)
        try file.write(library,replacing:Library())
        let reloaded = try file.read()
        precondition(reloaded==library)
        var manual = Library()
        try manual.save(.from(moved))
        let known = manual
        precondition(manual.incorporate(scan(moved))==0 && manual==known)
        let data = try JSONSerialization.jsonObject(with:JSONEncoder().encode(known)) as! [String:Any]
        precondition(data["discovery"] == nil)
        let legacy = try JSONDecoder().decode(DiscoveryOptions.self,
            from:Data(#"{"enabled":true,"sites":true,"folders":[],"ignored":[]}"#.utf8))
        precondition(!legacy.includesLocalPages)
        func webpage(_ url:String) -> Work {
            var work = Work()
            work.adopt(Discovered(keys:[DiscoveryIndex.key(url)],origins:["Claude"],modified:123,
                                  projectOnly:false,name:"本机报告",project:"",target:url,kind:.web,extras:[]))
            return work
        }
        var automatic = webpage(moved.path)
        automatic.lastOpened = Date(timeIntervalSince1970:550)
        let published = webpage("https://example.chatgpt.site")
        var pages = Library(items:[automatic,webpage("http://localhost:8877"),webpage("http://127.0.0.1:8877"),published])
        pages.preferences = legacy
        precondition(pages.filter(.all)==[published] && pages.filter(.kind(.web))==[published])
        precondition(pages.filter(.recent).isEmpty && pages.filter(.discover,found:pages.items)==[published])
        pages.preferences.includesLocalPages = true
        precondition(pages.filter(.all).count==4 && pages.filter(.recent)==[automatic])
        let restored = try JSONDecoder().decode(Library.self,from:JSONEncoder().encode(pages))
        precondition(restored.preferences.includesLocalPages && restored.filter(.all)==pages.items)
        pages.preferences.includesLocalPages = false
        pages.items[1].favorite = true
        pages.items[2].note = "手工整理"
        precondition(pages.filter(.all).count==3 && pages.filter(.favorites).count==1)
        try pages.save(.from(moved))
        precondition(pages.filter(.all).count==4 && pages.items.count==4)
        precondition(pages.items[0].discovery==nil && pages.items[0].lastOpened==automatic.lastOpened)
        pages.preferences.includesLocalPages = true
        precondition(pages.filter(.all).count==4)
        func app(_ name:String, extras:[Shortcut] = []) -> Discovered {
            Discovered(keys:["bundle:" + name],origins:["本机"],modified:12,projectOnly:false,
                       name:name,project:"",target:"~/Applications/" + name + ".app",kind:.app,extras:extras)
        }
        let older = app("旧版")
        let newer = app("新版")
        let merged = app("新版",extras:[Shortcut(name:older.name,target:older.target)])
        let one = ScanReport(entries:[merged],issues:[],scanned:2)
        var versions = Library()
        precondition(versions.incorporate(ScanReport(entries:[older,newer],issues:[],scanned:2))==2)
        versions.items[0].favorite = true
        versions.items[0].lastOpened = Date(timeIntervalSince1970:456)
        var edited = versions
        edited.items[0].note = "保留"
        precondition(edited.incorporate(one)==0 && edited.items.count==2 && edited.items[0].note=="保留")
        precondition(versions.incorporate(one)==0 && versions.items.count==1)
        precondition(versions.items[0].favorite && versions.items[0].lastOpened==edited.items[0].lastOpened)
        precondition(versions.items[0].extras==merged.extras && versions.items[0].name==newer.name)
        precondition(versions.incorporate(one)==0 && versions.items.count==1)
        precondition(versions.incorporate(ScanReport(entries:[older,newer],issues:[],scanned:2))==1)
        precondition(Set(versions.items.map(\.name)) == [older.name,newer.name])
        if CommandLine.arguments.count == 2 {
            let report = try JSONDecoder().decode(ScanReport.self,from:Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[1])))
            var live = Library()
            let count = live.incorporate(report)
            let snapshot = live
            precondition(count == report.entries.count)
            precondition(live.incorporate(report)==0 && live==snapshot)
            print("扫描回放：首次 \(count)，重复新增 0")
        }
        print("通过自动入库、搬移、归档、忽略、恢复、旧版手工条目和幂等检查")
    }
}
