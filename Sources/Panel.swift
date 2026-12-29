import SwiftUI

enum Destination: Hashable {
    case work(UUID), rail(Scope)
}

struct Rectangles: PreferenceKey {
    static let defaultValue: [Destination:CGRect] = [:]
    static func reduce(value:inout [Destination:CGRect],nextValue:()->[Destination:CGRect]) {
        value.merge(nextValue()) { _,new in new }
    }
}

extension View {
    func measureTarget(_ destination:Destination) -> some View {
        background(GeometryReader { proxy in
            Color.clear.preference(key:Rectangles.self,value:[destination:proxy.frame(in:.named("surface"))])
        })
    }
}

@MainActor
final class Movement: ObservableObject {
    var frames:[Destination:CGRect] = [:]
    @Published var work: Work?
    @Published var point: CGPoint = .zero
    var target: Destination? {
        guard let work else { return nil }
        return frames.first { destination, rect in
            guard rect.contains(point) else { return false }
            switch destination {
            case .work(let id): return id != work.id && point.y > 102
            case .rail(.favorites), .rail(.group): return point.y > 105
            default: return false
            }
        }?.key
    }
    func finish(_ shelf:Shelf) {
        defer { work=nil }
        guard let work, let target else { return }
        switch target {
        case .rail(let section): shelf.place(work,in:section)
        case .work(let id) where shelf.scope != .recent:
            shelf.perform { $0.move(work.id, onto:id) }
        default: break
        }
    }
}

struct NavigationRail: View {
    @EnvironmentObject var shelf:Shelf
    @Environment(\.colorScheme) var scheme
    @State var hover:Scope?
    @EnvironmentObject var movement:Movement
    private let tags = [0x1ca692,0x7571ee,0xf2a536,0xef6474,0x3d9cf4]
    func row(_ scope:Scope,_ tint:Int? = nil) -> some View {
        let chosen = shelf.scope == scope
        let total = shelf.entries(scope).count
        return Button { shelf.show(scope) } label: {
            HStack(spacing:11) {
                Image(systemName:scope.icon)
                    .font(.system(size:15,weight:.medium))
                    .foregroundStyle(tint.map{ Color(hex:$0) } ?? (chosen ? Color.skyBlue : .secondary))
                    .frame(width:19)
                Text(scope.label).font(.system(size:14,weight:chosen ? .semibold : .medium))
                    .lineLimit(1).foregroundStyle(chosen && scheme == .light ? Color(hex:0x1461d4) : Color.ink)
                Spacer(minLength:2)
                if total > 0 {
                    Text("\(total)").font(.system(size:12,weight:.medium,design:.rounded)).monospacedDigit()
                        .foregroundStyle(chosen ? Color.skyBlue : .secondary)
                }
            }.padding(.horizontal,12).frame(height:37)
                .background(chosen ? Color.skyBlue.opacity(scheme == .dark ? 0.30 : 0.13) : .primary.opacity(movement.target == .rail(scope) ? 0.12 : (hover==scope ? 0.05 : 0)),in:RoundedRectangle(cornerRadius:11))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { if $0 { hover=scope } else if hover==scope { hover=nil } }
        .measureTarget(.rail(scope))
    }
    func section(_ title:String, plus:Bool = false) -> some View {
        HStack {
            Text(title).font(.system(size:12,weight:.semibold)).foregroundStyle(.secondary)
            Spacer()
            if plus {
                Button { shelf.dialog = .group(nil) } label: {
                    Image(systemName:"plus").font(.system(size:13,weight:.medium)).frame(width:20,height:20)
                }.buttonStyle(.plain).foregroundStyle(.secondary).help("新建分组")
            }
        }.padding(.horizontal,12).padding(.top,18).padding(.bottom,3)
    }
    var body:some View {
        VStack(alignment:.leading,spacing:0) {
            HStack(spacing:10) {
                Brand(size:34).shadow(color:Color.skyBlue.opacity(0.25),radius:3,y:2)
                Text("应用架").font(.system(size:20,weight:.bold))
            }.padding(.horizontal,12).padding(.top,53).padding(.bottom,21)
            ScrollView {
                VStack(alignment:.leading,spacing:3) {
                    row(.all)
                    row(.favorites)
                    row(.recent)
                    row(.tasks)
                    section("类型")
                    ForEach(Kind.allCases) { row(.kind($0)) }
                    section("我的分组",plus:true)
                    ForEach(Array(shelf.library.groups.enumerated()),id:\.element) { index, name in
                        row(.group(name),tags[index%tags.count]).contextMenu {
                            Button("重新命名…") { shelf.dialog = .group(name) }
                            Button("删除分组…",role:.destructive) { shelf.removeGroup(name) }
                        }
                    }
                }
            }.scrollIndicators(.automatic).padding(.bottom,8)
            Divider().padding(.horizontal,10).padding(.bottom,9)
            row(.discover)
            row(.archived)
        }.padding(.horizontal,13).padding(.bottom,19).frame(width:195)
            .background(.ultraThinMaterial).background((scheme == .dark ? Color.black : Color.white).opacity(0.40))
            .overlay(alignment:.trailing) { Divider().opacity(0.5) }
    }
}

struct Tile:View {
    @EnvironmentObject var shelf:Shelf
    @Environment(\.colorScheme) var scheme
    @State var hover = false
    @EnvironmentObject var movement:Movement
    var targeted:Bool { movement.target == .work(item.id) && shelf.scope != .recent }
    let item:Work
    let list:Bool
    var selected:Bool { shelf.cursor == item.id }
    var more: some View {
        Menu { WorkMenu(item:item) } label: {
            Image(systemName:"ellipsis").font(.system(size:13,weight:.bold))
                .frame(width:25,height:24)
                .background(.regularMaterial,in:Circle())
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("更多操作")
    }
    var hint:String {
        switch shelf.scope {
        case .archived: "恢复"
        case .discover: shelf.contains(item) ? "打开" : "添加"
        default: "打开"
        }
    }
    var body:some View {
        Group {
            if list {
                HStack(spacing:12) {
                    Button { shelf.launch(item) } label: {
                        HStack(spacing:14) {
                            WorkIcon(item:item,size:42,hasBadge:false)
                            VStack(alignment:.leading,spacing:4) {
                                HStack(spacing:5) {
                                    Text(item.name).font(.system(size:15,weight:.semibold))
                                    if item.favorite { Image(systemName:"star.fill").foregroundStyle(.orange) }
                                }
                                Text(item.note.isEmpty ? item.target : item.note)
                                    .font(.callout).foregroundStyle(.secondary).truncationMode(.middle)
                            }.frame(maxWidth:.infinity,alignment:.leading)
                            Text(item.group).frame(width:82,alignment:.leading).foregroundStyle(.secondary)
                            Text(item.kind.rawValue).frame(width:44,alignment:.leading)
                            if shelf.missing.contains(item.id) { Text("入口失效").foregroundStyle(.red).frame(width:142,alignment:.leading) }
                            else if shelf.scope == .recent, let time=item.lastOpened {
                                Text(time,style:.relative).foregroundStyle(.secondary).frame(width:142,alignment:.leading)
                            } else {
                                VStack(alignment:.leading,spacing:3) {
                                    Text(item.discovery?.attribution ?? item.sourceLabel).truncationMode(.tail)
                                    if let date = item.discovery?.date { Text(date,style:.date).font(.caption) }
                                }.foregroundStyle(.secondary).frame(width:142,alignment:.leading)
                            }
                        }.lineLimit(1).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    more
                }.padding(.horizontal,14).frame(height:68).background(.regularMaterial,in:RoundedRectangle(cornerRadius:14))
            } else {
                Button { shelf.launch(item) } label: {
                    VStack(spacing:13) {
                        WorkIcon(item:item,size:76).scaleEffect(hover ? 1.045 : 1)
                            .animation(.easeOut(duration:0.14),value:hover)
                            .overlay(alignment:.topLeading) {
                                if item.favorite {
                                    Image(systemName:"star.fill").font(.system(size:14)).foregroundStyle(.orange)
                                        .padding(3).background(.background,in:Circle()).offset(x:-5,y:-4)
                                }
                            }
                        VStack(spacing:3) {
                            Text(item.name).font(.system(size:14,weight:.medium)).lineLimit(1).truncationMode(.middle)
                            if shelf.missing.contains(item.id) {
                                Text("入口失效").font(.caption).foregroundStyle(.red)
                            } else if item.isProjectOnly {
                                Text("网页工程 · 在访达中打开").font(.caption).foregroundStyle(.secondary)
                            } else if shelf.scope == .discover {
                                Text(item.discovery?.attribution ?? item.sourceLabel)
                                    .lineLimit(1).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }.frame(maxWidth:.infinity).frame(height:141).contentShape(Rectangle())
                }.buttonStyle(.plain).overlay(alignment:.topTrailing) {
                    if hover { more.padding(.top,4).padding(.trailing,3) }
                }
            }
        }
        .background(RoundedRectangle(cornerRadius:18).fill(scheme == .dark ? Color.white.opacity(0.11) : Color.white.opacity(0.55)).opacity(hover || selected ? 1 : 0))
        .overlay(RoundedRectangle(cornerRadius:18).strokeBorder(Color.skyBlue.opacity(selected || targeted ? 0.64 : 0),lineWidth:2).allowsHitTesting(false))
        .onHover { hover=$0 }
        .measureTarget(.work(item.id))
        .opacity(movement.work?.id == item.id ? 0.32 : 1)
        .simultaneousGesture(DragGesture(minimumDistance:7,coordinateSpace:.named("surface"))
            .onChanged { value in
                guard shelf.scope != .discover, !item.archived else { return }
                if movement.work == nil { movement.work=item }
                movement.point=value.location
            }
            .onEnded { value in
                movement.point=value.location
                movement.finish(shelf)
            })
        .contextMenu { WorkMenu(item:item) }
        .help(([hint + "「" + item.name + "」",item.note,item.target,item.discovery?.attribution ?? "",
                item.discovery?.date.formatted(date:.abbreviated,time:.shortened) ?? ""]).filter { !$0.isEmpty }.joined(separator:"\n"))
    }
}

struct Panel:View {
    @EnvironmentObject var shelf:Shelf
    @Environment(\.colorScheme) var scheme
    @AppStorage("showList") private var list = false
    @FocusState private var search:Bool
    @State private var dropping = false
    @StateObject private var movement = Movement()
    var results:[Work] { shelf.entries() }
    func move(_ delta:Int) {
        let all = results
        guard !all.isEmpty else { return }
        let i = all.firstIndex { $0.id == shelf.cursor } ?? (delta > 0 ? -delta : all.count)
        shelf.cursor = all[min(all.count-1,max(0,i+delta))].id
    }
    func openSelected() {
        let all = results
        if let work = all.first(where:{ $0.id == shelf.cursor }) ?? all.first { shelf.launch(work) }
    }
    var searchField:some View {
        HStack(spacing:8) {
            Image(systemName:"magnifyingglass").fontWeight(.medium).foregroundStyle(.secondary)
            TextField("搜索作品",text:$shelf.query).textFieldStyle(.plain).focusEffectDisabled()
                .focused($search).onSubmit { openSelected() }
                .onKeyPress(.downArrow) { move(1); return .handled }
                .onKeyPress(.upArrow) { move(-1); return .handled }
                .onExitCommand { shelf.query=""; search=false }
            if shelf.query.isEmpty {
                Text("⌘F").font(.system(size:11,weight:.medium)).foregroundStyle(.secondary)
            } else {
                Button { shelf.query=""; search=true } label: { Image(systemName:"xmark.circle.fill").foregroundStyle(.secondary) }.buttonStyle(.plain)
            }
        }.font(.system(size:14)).padding(.horizontal,12).frame(minWidth:135,maxWidth:246).frame(height:35)
            .background(.background.opacity(0.62),in:Capsule())
            .overlay(Capsule().strokeBorder(search ? Color.skyBlue.opacity(0.75) : .secondary.opacity(0.18),lineWidth:search ? 2 : 1))
    }
    var header:some View {
        HStack(spacing:12) {
            Text(shelf.scope.label).font(.system(size:25,weight:.bold)).lineLimit(1)
            Spacer(minLength:4)
            searchField
            HStack(spacing:2) {
                ForEach([false,true],id:\.self) { mode in
                    Button { list=mode } label:{
                        Image(systemName:mode ? "list.bullet" : "square.grid.2x2.fill")
                            .font(.system(size:14,weight:.medium))
                            .foregroundStyle(list==mode ? Color.ink : .secondary)
                            .frame(width:34,height:29)
                            .background(.background.opacity(list==mode ? 0.95 : 0),in:Capsule())
                            .shadow(color:.black.opacity(list==mode ? 0.08 : 0),radius:1,y:1)
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).help(mode ? "列表" : "图标")
                }
            }.padding(3).background(.primary.opacity(0.062),in:Capsule())
            Button { shelf.add() } label: {
                Label("添加",systemImage:"plus").font(.system(size:14,weight:.semibold))
                    .foregroundStyle(.white).padding(.horizontal,16).frame(height:35)
                    .background(Color.skyBlue,in:Capsule()).contentShape(Capsule())
            }.buttonStyle(.plain).help("添加作品  ⌘N")
        }.padding(.horizontal,32).padding(.top,46).padding(.bottom,22)
    }
    var empty:some View {
        VStack(spacing:12) {
            Image(systemName:shelf.query.isEmpty ? shelf.scope.icon : "magnifyingglass").font(.system(size:36,weight:.light)).foregroundStyle(.secondary)
            if shelf.scanning && shelf.query.isEmpty && [.all,.discover].contains(shelf.scope) {
                ProgressView("正在自动收录本机作品…")
            } else if !shelf.query.isEmpty {
                Text("没有匹配的作品").font(.title3.bold())
                Button("清除搜索") { shelf.query="" }
            } else {
                switch shelf.scope {
                case .favorites: Text("右键点按作品，选择「加入收藏」")
                case .recent: Text("从应用架打开的作品会出现在这里")
                case .archived: Text("归档的作品会出现在这里，原文件留在原处")
                case .discover: Text("暂时没有发现新作品")
                case .group: Text("在作品的右键菜单中选择「移到分组」")
                default: Button("添加第一个作品…") { shelf.add() }
                }
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity).padding(.bottom,118)
    }
    @ViewBuilder var hintLine:some View {
        if shelf.scope == .discover {
            HStack {
                if shelf.scanning { ProgressView().controlSize(.small) }
                VStack(alignment:.leading,spacing:3) {
                    Text(shelf.scanning ? "正在查找作品…" : (shelf.library.preferences.enabled ? shelf.scanMessage : "自动收录已关闭"))
                        .foregroundStyle(.secondary).lineLimit(1)
                    if shelf.library.preferences.sites {
                        if shelf.syncingSites {
                            Text("正在同步 Sites 账号…").font(.caption).foregroundStyle(.secondary)
                        } else if let issue = shelf.siteSyncError {
                            Label(issue,systemImage:"exclamationmark.triangle").font(.caption)
                                .foregroundStyle(.orange).lineLimit(1).help(issue)
                        } else if !shelf.siteSyncMessage.isEmpty {
                            Text(shelf.siteSyncMessage).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if !shelf.scanIssues.isEmpty {
                    Image(systemName:"exclamationmark.triangle.fill").foregroundStyle(.orange)
                        .help(shelf.scanIssues.joined(separator:"\n"))
                }
                Spacer()
                if shelf.library.preferences.sites {
                    Button("同步 Sites",systemImage:"arrow.triangle.2.circlepath.icloud") {
                        shelf.syncSites(force:true)
                    }.disabled(shelf.syncingSites || shelf.damaged != nil)
                        .help("立即从当前 Codex 账号读取你发布的网站，包括在手机上发布的网站")
                }
                Button("发现设置",systemImage:"slider.horizontal.3") { shelf.dialog = .discovery }
                Button("重新扫描",systemImage:"arrow.clockwise") { shelf.scan(force:true) }.disabled(shelf.scanning)
            }.padding(.horizontal,32).padding(.bottom,8)
        } else if shelf.scope == .archived {
            Text("点按即可恢复。归档和移除入口都不会删除原文件。").foregroundStyle(.secondary).padding(.horizontal,32)
        } else if shelf.scope == .recent && !results.isEmpty {
            HStack {
                Text("按上次从应用架打开的时间排序").foregroundStyle(.secondary)
                Spacer()
                Button("清除记录") {
                    if shelf.confirm("清除最近打开记录？","作品与收藏不受影响。","清除",destructive:true) {
                        shelf.perform { data in for i in data.items.indices { data.items[i].lastOpened=nil } }
                    }
                }
            }.padding(.horizontal,32)
        }
    }
    func content(_ size:CGSize)->some View {
        let n = list ? 1 : max(1,Int((size.width-42)/146))
        let rows = (results.count+n-1)/n
        let spacing: CGFloat = list ? 7 : min(30,max(5,(size.height-178-141*3)/2))
        let compact = !list && CGFloat(rows)*(141+spacing)-spacing > size.height-126
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:list ? 0 : 6),count:n),spacing:spacing) {
                    ForEach(results) { item in Tile(item:item,list:list).id(item.id) }
                }.padding(.horizontal,list ? 30 : 22).padding(.top,7).padding(.bottom,compact ? 44 : 14)
            }
            .background {
                if compact {
                    LinearGradient(colors:[.clear,(scheme == .dark ? Color(hex:0x1c3458) : Color(hex:0xe4f2ff)).opacity(0.88)],startPoint:.center,endPoint:.bottom)
                }
            }
            .onChange(of:shelf.cursor) { _,id in if let id { proxy.scrollTo(id) } }
            .onChange(of:shelf.scope) { _,_ in if let id=results.first?.id { proxy.scrollTo(id,anchor:.top) } }
        }
    }
    var body: some View {
        ZStack {
            Lake()
            HStack(spacing:0) {
                NavigationRail()
                if shelf.scope == .tasks {
                    TaskPanel()
                } else {
                    VStack(alignment:.leading,spacing:0) {
                        header
                        hintLine
                        if let issue = shelf.damaged {
                            VStack { Text(issue); Button("在访达中检查") { shelf.project(shelf.file.file.deletingLastPathComponent().path) } }
                                .frame(maxWidth:.infinity,maxHeight:.infinity)
                        } else if results.isEmpty { empty }
                        else { GeometryReader { proxy in content(proxy.size) } }
                    }
                }
            }.foregroundStyle(Color.ink)
            if let held = movement.work {
                WorkIcon(item:held,size:60,hasBadge:false).opacity(0.85)
                    .position(movement.point).allowsHitTesting(false)
            }
            if dropping {
                RoundedRectangle(cornerRadius:20).fill(.ultraThinMaterial)
                    .overlay(RoundedRectangle(cornerRadius:20).strokeBorder(Color.skyBlue,style:StrokeStyle(lineWidth:3,dash:[9])))
                    .overlay(Label("松开以添加作品",systemImage:"plus.circle").font(.title2.bold())).padding(10).allowsHitTesting(false)
            }
        }
        .environmentObject(movement)
        .coordinateSpace(name:"surface")
        .onPreferenceChange(Rectangles.self) { movement.frames=$0 }
        .frame(minWidth:868,minHeight:634)
        .ignoresSafeArea()
        .dropDestination(for:URL.self) { urls,_ in shelf.drop(urls) } isTargeted:{ dropping=$0 }
        .onChange(of:shelf.focusSearch) { _,_ in search = shelf.scope != .tasks }
        .onChange(of:shelf.query) { _,_ in shelf.cursor = shelf.query.isEmpty ? nil : results.first?.id }
        .onChange(of:shelf.scope) { _,_ in search=false }
        .sheet(item:$shelf.dialog) { value in
            switch value {
            case .discovery: DiscoverySettings().environmentObject(shelf)
            case .work(let item): Editor(work:item).environmentObject(shelf)
            case .group(let name): GroupSheet(name).environmentObject(shelf)
            }
        }
        .alert("应用架",isPresented:Binding(get:{ shelf.error != nil },set:{ if !$0 { shelf.error=nil } })) {
            Button("知道了"){ shelf.error=nil }
        } message:{ Text(shelf.error ?? "") }
    }
}
