import Foundation

@main
struct Checks {
    static var count = 0
    static func expect(_ ok:Bool,_ name:String) throws {
        guard ok else { throw ShelfError("测试失败：" + name) }
        count += 1
    }
    static func rejects(_ name:String,_ body:() throws -> Void) throws {
        do { try body() } catch { count += 1; return }
        throw ShelfError("错误接受：" + name)
    }
    static func checkReceipts() throws {
        func item(_ receipt:[String:Any]?) throws -> ScheduledItem {
            var row:[String:Any] = [
                "id":"test", "kind":"heartbeat", "name":"示例", "prompt":"测试", "status":"ACTIVE",
                "rule":"FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR;BYHOUR=8,10;BYMINUTE=15",
                "cwd":"/tmp", "file":"test", "revision":"a", "warning":"", "nativeModel":"跟随会话",
                "provider":"Antigravity", "model":"selected", "last":900000, "synced":true
            ]
            row["receipt"] = receipt
            return try JSONDecoder().decode(ScheduledItem.self,from:JSONSerialization.data(withJSONObject:row))
        }
        let fresh = try item(nil)
        try expect(fresh.waitingForReceipt && fresh.editable,"已同步但尚未调用")
        try expect(fresh.schedule.contains("08:15、10:15"),"保留多时段显示")
        let legacy = try item(["status":"模型已返回","at":901000])
        try expect(!legacy.waitingForReceipt && legacy.receipt?.warning == nil,"兼容旧回执")
        let previous = try item(["status":"模型已返回","startedAt":800000,"at":901000])
        try expect(previous.waitingForReceipt,"上一次调用晚结束不能覆盖本轮状态")
        let blocked = try item(["status":"权限受阻","at":950000,"startedAt":901000,
                                "reportedModel":"selected","toolSteps":5,"deniedActions":1])
        try expect(!blocked.waitingForReceipt && blocked.receipt?.warning?.contains("1 项") == true,"提示权限受阻")
        try expect(blocked.receipt?.reportedModel == blocked.model && blocked.receipt?.toolSteps == 5,"模型与工具回执")
        for status in ["调用失败", "未收到正文"] {
            let failed = try item(["status":status,"at":902000])
            try expect(failed.receipt?.warning != nil,"异常回执 \(status)")
        }
    }
    static func main() throws {
        try checkReceipts()
        let tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:tmp,withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:tmp) }
        let file = LibraryFile(file:tmp.appendingPathComponent("AppShelf/library.json"))
        var data = try file.read()
        try expect(data == Library(),"初始库")
        try data.changeGroup(nil,to:"游戏室")
        try rejects("同名分组") { try data.changeGroup(nil,to:" 游戏室 ") }
        try rejects("空组名") { try data.changeGroup(nil,to:"  ") }
        let site = Work(name:"云笔记",kind:.web,target:"https://Example.org:443",group:"游戏室",note:"记录",favorite:true,lastOpened:Date(timeIntervalSince1970:150))
        try data.save(site)
        try expect(data.filter(.all,"ybj").count == 1,"拼音首字母")
        try expect(data.filter(.all,"yunbiji").count == 1,"全拼")
        try expect(data.filter(.all,"笔记 记录").count == 1,"多词搜索")
        try expect(data.filter(.kind(.game)).isEmpty,"按类型")
        try expect(data.filter(.favorites) == [site],"收藏")
        try rejects("去重") { try data.save(Work(name:"测试",target:"https://example.org/")) }
        try rejects("空名字") { try data.save(Work(name:" ",target:"https://example.org/b")) }
        for bad in ["javascript:alert(1)","file:///bin/sh","data:text/html,hello","https://","http://x y","ssh://example.org", "http://name:secret@example.org/","//invalid","http://localhost:88888","~/Developer/丢失.html","/bin/sh"] {
            try rejects("无效入口") { _ = try Target.resolve(bad) }
        }
        try expect(Target.site("http://127.0.0.1:8765/") != nil,"本机游戏")
        try expect(Target.site("https://example.org/页面") != nil,"中文网址")
        for trash in [".Trash", ".Trashes", "回收站"] {
            try expect(!Target.allowed(tmp.appendingPathComponent("\(trash)/foo.app")), "回收站")
        }
        let demo = tmp.appendingPathComponent("Demo")
        let deep = demo.appendingPathComponent("deep")
        try fm.createDirectory(at:deep,withIntermediateDirectories:true)
        let page = demo.appendingPathComponent("游戏.html")
        for f in [page,deep.appendingPathComponent("深层.html"),demo.appendingPathComponent(".隐藏.html"),demo.appendingPathComponent("脚本.command")] {
            try Data("<title>Local</title>".utf8).write(to:f)
        }
        let sym = demo.appendingPathComponent("假网页.html")
        let script = demo.appendingPathComponent("脚本.command")
        try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:script.path)
        try rejects("可执行脚本"){ _ = try Target.resolve(script.path) }
        try fm.createSymbolicLink(at:sym,withDestinationURL:demo.appendingPathComponent("脚本.command"))
        try rejects("伪装文件"){ _ = try Target.resolve(sym.path) }
        try expect(data.discover(in:tmp).map(\.name) == ["游戏"],"浅层发现")
        var localGame = Work.from(page)
        localGame.kind = .game
        localGame.project = demo.path
        localGame.lastOpened = Date()
        try data.save(localGame)
        try expect(data.discover(in:tmp).isEmpty,"已添加去重")
        try expect(data.filter(.recent).first?.id == localGame.id,"最近打开")
        data.move(localGame.id,onto:site.id)
        try expect(data.items.first?.id == localGame.id,"向前排序")
        data.move(localGame.id,onto:site.id)
        try expect(data.items.last?.id == localGame.id,"向后排序")
        try data.changeGroup("游戏室",to:"新分组")
        try expect(data.filter(.group("新分组")).map(\.id) == [site.id],"重命名保留成员")
        data.deleteGroup("新分组")
        try expect(data.items[0].group == "" && data.items.count == 2,"删除分组保留作品")
        try file.write(data,replacing:Library())
        let persisted = try file.read()
        try expect(persisted == data,"写盘重载")
        data.items[1].archived=true
        try expect(data.filter(.all).count==1 && data.filter(.archived).count==1 && data.filter(.recent).count==1,"归档")
        try expect(data.discover(in:tmp).isEmpty,"归档后不重复发现")
        try file.write(data,replacing:persisted)
        try rejects("旧版本写入") { try file.write(persisted,replacing:persisted) }
        let backup = LibraryFile(file:file.file.deletingLastPathComponent().appendingPathComponent("previous.json"))
        try expect(try backup.read()==persisted,"恢复副本")
        data.items[1].archived=false
        try expect(data==persisted && fm.fileExists(atPath:page.path),"恢复入口保留文件")
        try Data("bad".utf8).write(to:file.file)
        try rejects("损坏保护") { try file.write(data,replacing:Library()) }
        try fm.removeItem(at:file.file)
        try rejects("主库缺失保护") { _ = try file.read() }
        print("通过 \(count) 项应用架测试")
    }
}
