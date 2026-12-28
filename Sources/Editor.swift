import SwiftUI
import UniformTypeIdentifiers

struct GroupSheet: View {
    @EnvironmentObject var shelf:Shelf
    @Environment(\.dismiss) var dismiss
    let old:String?
    @State var name:String
    @State var message = ""
    init(_ old:String?) { self.old=old; _name = State(initialValue:old ?? "") }
    var body: some View {
        VStack(alignment:.leading,spacing:18) {
            Text(old == nil ? "新建分组" : "重新命名").font(.title2.bold())
            TextField("分组名称",text:$name).controlSize(.large)
            if !message.isEmpty { Text(message).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("完成") {
                    do {
                        try shelf.update { try $0.changeGroup(old,to:name) }
                        if old == nil || shelf.scope == .group(old ?? "") { shelf.show(.group(name.trimmed)) }
                        dismiss()
                    } catch { message = error.localizedDescription }
                }.keyboardShortcut(.defaultAction).disabled(name.trimmed.isEmpty)
            }
        }.padding(24).frame(width:338)
    }
}

struct Editor:View {
    @EnvironmentObject var shelf:Shelf
    @Environment(\.dismiss) var dismiss
    @State var work:Work
    @State private var message = ""
    @State private var customizing = false
    var editing:Bool { shelf.library.items.contains { $0.id == work.id } }
    var customIcon:Bool { work.image.isEmpty && !work.target.lowercased().hasSuffix(".app") }
    func choose(folder:Bool) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = folder
        panel.canChooseFiles = !folder
        panel.allowsMultipleSelection = false
        panel.prompt = "选择"
        if !folder { panel.allowedContentTypes = [.applicationBundle,.html] }
        if panel.runModal() == .OK, let file = panel.url {
            if folder { work.project = shortPath(file); return }
            let new = Work.from(file)
            work.target = new.target
            work.image = ""
            if work.name.trimmed.isEmpty { work.name = new.name }
            if work.kind != .game { work.kind = new.kind }
            if work.project.isEmpty { work.project = new.project }
        }
    }
    func save() {
        if work.name.trimmed.isEmpty, let url=Target.site(work.target.trimmed) {
            work.name = url.host ?? ""
        }
        do { try shelf.commit(work); dismiss() }
        catch { message = error.localizedDescription }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:18) {
            HStack(spacing:17) {
                WorkIcon(item:work,size:57,hasBadge:false,allowNetwork:false)
                VStack(alignment:.leading, spacing:4) {
                    Text(editing ? "编辑作品" : "添加作品").font(.system(size:21,weight:.bold))
                    Text("只保存入口，原文件留在原处。").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button { work.favorite.toggle() } label: {
                    Image(systemName:work.favorite ? "star.fill" : "star")
                        .foregroundStyle(work.favorite ? Color.orange : Color.secondary)
                        .font(.system(size:18))
                }.buttonStyle(.plain).help(work.favorite ? "取消收藏" : "加入收藏")
            }
            Grid(alignment:.leading,horizontalSpacing:14,verticalSpacing:13) {
                GridRow {
                    Text("入口").gridColumnAlignment(.trailing)
                    HStack {
                        TextField("粘贴网址，或选择 .app、.html 文件",text:$work.target).textContentType(.URL)
                            .onChange(of:work.target) { old, next in
                                if work.kind == .app, Target.site(old.trimmed) == nil, Target.site(next.trimmed) != nil {
                                    work.kind = .web
                                }
                            }
                        Button("选择文件…") { choose(folder:false) }
                    }
                }
                GridRow {
                    Text("名称")
                    TextField("作品名称",text:$work.name)
                }
                GridRow {
                    Text("类型")
                    Picker("类型",selection:$work.kind) {
                        ForEach(Kind.allCases) { k in Text(k.rawValue).tag(k) }
                    }.pickerStyle(.segmented).labelsHidden()
                }
                GridRow {
                    Text("分组")
                    Picker("分组",selection:$work.group) {
                        Text("无分组").tag("")
                        ForEach(shelf.library.groups,id:\.self) { Text($0).tag($0) }
                    }.labelsHidden().frame(maxWidth:.infinity)
                }
                GridRow {
                    Text("工程")
                    HStack {
                        TextField("可选，关联源码目录",text:$work.project)
                        Button("选择目录…") { choose(folder:true) }
                    }
                }
                GridRow {
                    Text("备注")
                    TextField("可选，用途、别名或玩法",text:$work.note)
                }
            }.controlSize(.large)
            if customIcon {
                DisclosureGroup("自定图标",isExpanded:$customizing) {
                    VStack(alignment:.leading,spacing:8) {
                        if work.webURL != nil {
                            Button("使用网站图标",systemImage:"globe") { work.glyph = "" }
                                .disabled(work.glyph.isEmpty)
                        }
                        HStack(spacing:12) {
                            ForEach(palettes.indices,id:\.self) { i in
                                Button { work.tint=i } label: {
                                    Circle().fill(LinearGradient(colors:palettes[i].map { Color(hex:$0) },startPoint:.top,endPoint:.bottom))
                                        .frame(width:23,height:23)
                                        .overlay { if work.tint==i { Image(systemName:"checkmark").foregroundStyle(.white).bold() } }
                                }.buttonStyle(.plain)
                            }
                        }
                        LazyVGrid(columns:Array(repeating:GridItem(.fixed(38)),count:8)) {
                            ForEach(symbols,id:\.self) { glyph in
                                Button { work.glyph=glyph } label: {
                                    Image(systemName:glyph).frame(width:35,height:25)
                                        .background(.blue.opacity(work.glyph==glyph ? 0.18 : 0),in:RoundedRectangle(cornerRadius:6))
                                        .contentShape(Rectangle())
                                }.buttonStyle(.plain)
                            }
                        }.frame(width:364)
                    }.padding(.top,8)
                }
            }
            if !message.isEmpty { Text(message).foregroundStyle(.red).fixedSize(horizontal:false,vertical:true) }
            HStack {
                if editing && !work.archived {
                    Button("归档",systemImage:"archivebox") {
                        shelf.change(work){ $0.archived=true }
                        dismiss()
                    }.buttonStyle(.plain).foregroundStyle(.secondary)
                }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(editing ? "保存" : "添加") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(work.target.trimmed.isEmpty)
            }.controlSize(.large)
        }.padding(25).frame(width:510)
    }
}
