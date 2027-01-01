import SwiftUI

extension String {
    var parentFolder:String { split(separator:"/").dropLast().joined(separator:"/") }
    func inside(_ base:String) -> Bool { self == base || hasPrefix(base + "/") }
    func adding(_ name:String) -> String { isEmpty ? name : self + "/" + name }
    var ancestors:[String] {
        var path = ""
        return split(separator:"/").map { part in
            path = path.adding(String(part))
            return path
        }
    }
}
extension Library {
    var paths:[String] {
        let all = (folders ?? []) + hosts.map(\.group)
        return Set(all.flatMap(\.ancestors)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
    static let pathLimit = 4096
    static var pathTooLong: Problem {
        Problem(L("A folder path exceeds 4,096 UTF-8 bytes. Shorten it before saving.",
                  "Путь к папке превышает 4096 байт в UTF-8. Сократите его перед сохранением."))
    }
    static func normalized(_ raw:String) throws -> String {
        guard raw.utf8.count <= pathLimit else { throw pathTooLong }
        if raw.clean.isEmpty { return "" }
        let parts = raw.split(separator:"/",omittingEmptySubsequences:false).map { String($0).clean }
        guard !parts.contains(where:{ $0.isEmpty || $0 == "." || $0 == ".." || $0.rangeOfCharacter(from:.controlCharacters) != nil }) else {
            throw Problem(L("Check the folder names between slashes.", "Проверьте имена папок между символами /."))
        }
        return parts.joined(separator:"/")
    }
    mutating func changeFolder(_ old:String, to new:String) throws {
        let next = try Self.normalized(new)
        let all = paths
        guard !next.isEmpty else { throw Problem(L("Enter a folder name.", "Укажите название папки.")) }
        guard old.isEmpty || all.contains(old) else { throw Problem(L("Folder not found.", "Папка не найдена.")) }
        if old == next { return }
        guard old.isEmpty || !next.inside(old) else { throw Problem(L("You can’t move a folder inside itself.", "Нельзя переместить папку внутрь неё самой.")) }
        guard !all.contains(next) else { throw Problem(L("This folder already exists.", "Такая папка уже есть.")) }
        func moved(_ path:String) -> String {
            guard !old.isEmpty, path.inside(old) else { return path }
            return next + path.dropFirst(old.count)
        }
        let movedPaths = all.map(moved)
        guard movedPaths.allSatisfy({ $0.utf8.count <= Self.pathLimit }) else { throw Self.pathTooLong }
        if let icons = folderIcons {
            folderIcons = Dictionary(uniqueKeysWithValues: all.compactMap { path in
                icons[path].map { (moved(path), $0) }
            })
        }
        folders = Array(Set(movedPaths + next.ancestors))
        collapsed = Set((collapsed ?? []).map(moved)).subtracting(next.ancestors)
        for i in hosts.indices { hosts[i].group = moved(hosts[i].group) }
    }
    mutating func setFolderIcon(_ icon: ProfileIcon?, at path: String) {
        guard paths.contains(path) else { return }
        // Old libraries can derive a folder solely from a host's group.
        if icon != nil {
            if folders?.contains(path) != true { folders = (folders ?? []) + [path] }
            if folderIcons == nil { folderIcons = [:] }
        }
        folderIcons?[path] = icon
    }
    mutating func editFolder(_ old: String, to path: String, icon: ProfileIcon?) throws {
        let next = try Self.normalized(path)
        try changeFolder(old, to: next)
        setFolderIcon(icon, at: next)
    }
    mutating func deleteEmptyFolder(_ path: String) {
        guard !path.isEmpty, hasNoHosts(in: path) else { return }
        folders?.removeAll { $0.inside(path) }
        collapsed = collapsed?.filter { !$0.inside(path) }
        folderIcons = folderIcons?.filter { !$0.key.inside(path) }
    }
    func isEmpty(_ path:String) -> Bool {
        !hosts.contains { $0.group.inside(path) } && !paths.contains { $0 != path && $0.inside(path) }
    }
    func hasNoHosts(in path:String) -> Bool {
        !hosts.contains { $0.group.inside(path) }
    }
    enum Row:Identifiable {
        case folder(String), host(Host)
        var id:String {
            switch self { case .folder(let p): return "f" + p; case .host(let h): return "h" + h.id.uuidString }
        }
        var depth:Int {
            switch self {
            case .folder(let path): return path.parentFolder.split(separator:"/").count
            case .host(let h): return h.group.split(separator:"/").count
            }
        }
    }
    func rows(search:String) -> [Row] {
        let visible = hosts.filter { search.isEmpty || [$0.title,$0.endpoint,$0.group].joined(separator:" ").localizedCaseInsensitiveContains(search) }
        let byPath = Dictionary(grouping:visible,by:\.group).mapValues { group in
            group.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
        var list = paths
        if !search.isEmpty {
            let folders = Set(visible.flatMap { $0.group.ancestors } + list.filter { $0.localizedCaseInsensitiveContains(search) }.flatMap(\.ancestors))
            list = list.filter(folders.contains)
        }
        let nested = Dictionary(grouping:list,by:\.parentFolder)
        var output = [Row]()
        var pending:[Row] = [.folder("")]
        while let row = pending.popLast() {
            if case let .folder(path) = row {
                if !path.isEmpty { output.append(row) }
                if search.isEmpty && collapsed?.contains(path) == true { continue }
                pending += (byPath[path] ?? []).reversed().map(Row.host)
                pending += (nested[path] ?? []).reversed().map(Row.folder)
            } else { output.append(row) }
        }
        return output
    }
}
extension Workspace {
    func ensureFolder(_ path:String, expand: Bool = true) {
        guard !path.isEmpty else { return }
        library.folders = Array(Set((library.folders ?? []) + path.ancestors))
        if expand { library.collapsed?.subtract(path.ancestors) }
    }
    func moveHost(_ id:UUID,to path:String) {
        guard let i = library.hosts.firstIndex(where:{$0.id == id}) else { return }
        library.hosts[i].group = path
        ensureFolder(path)
    }
    func moveFolder(_ path:String,to parent:String) {
        do { try library.changeFolder(path,to:parent.adding(path.fileName)) }
        catch { self.error = error.localizedDescription }
    }
    func acceptDrop(_ items:[String],into path:String) -> Bool {
        guard let item = items.first else { return false }
        if item.hasPrefix("harbor-host:"), let id = UUID(uuidString:String(item.dropFirst("harbor-host:".count))),
           library.hosts.contains(where:{$0.id == id}) { moveHost(id,to:path); return true }
        if item.hasPrefix("harbor-folder:") {
            let old = String(item.dropFirst("harbor-folder:".count))
            guard library.paths.contains(old) else { return false }
            moveFolder(old,to:path)
            return true
        }
        return false
    }
}
struct FolderEditor: View {
    @EnvironmentObject var ws:Workspace
    @Environment(\.dismiss) var dismiss
    var old:String
    @State var parent:String
    @State private var name = ""
    @State private var icon: ProfileIcon?
    @State private var issue = ""
    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            HStack {
                EditIconButton(icon: $icon, fallback: "folder.fill")
                Text(old.isEmpty ? L("New Folder", "Новая папка") : L("Edit Folder", "Изменить папку")).font(.title2.bold())
            }
            TextField(L("Folder name", "Название папки"),text:$name).textFieldStyle(.roundedBorder)
            Picker(L("Inside", "Внутри"),selection:$parent) {
                Text(L("Servers", "Серверы")).tag("")
                ForEach(ws.library.paths.filter { old.isEmpty || !$0.inside(old) },id:\.self) { path in Text(path).tag(path) }
            }
            Text(L("Use / to create several levels at once, such as Clients/London/Test.", "Через / можно создать несколько уровней сразу, например Клиенты/Москва/Тест.")).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            if !issue.isEmpty { Text(issue).foregroundStyle(.red) }
            HStack {
                Button(L("Cancel", "Отмена")) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(old.isEmpty ? L("Create", "Создать") : L("Save", "Сохранить")) {
                    do {
                        try ws.library.editFolder(old, to: parent.adding(name), icon: icon)
                        ws.query = ""
                        dismiss()
                    } catch { issue = error.localizedDescription }
                }.buttonStyle(Primary()).keyboardShortcut(.defaultAction).disabled(name.clean.isEmpty)
            }
        }.padding(24).frame(width:410).onAppear { name = old.fileName; icon = ws.library.folderIcons?[old] }
    }
}
struct ServerTree: View {
    @EnvironmentObject var ws:Workspace
    @State private var target = false
    var body:some View {
        let rows = ws.library.rows(search:ws.query)
        ScrollView {
            LazyVStack(alignment:.leading,spacing:2) {
                if rows.isEmpty {
                    Text(ws.query.isEmpty ? L("No servers yet", "Пока нет серверов") : L("No results", "Ничего не найдено")).foregroundStyle(.secondary).padding(10)
                    if ws.query.isEmpty { Button(L("Import from SSH Config", "Импорт из SSH config")) { ws.panel = .config }.buttonStyle(.link).padding(.leading,10) }
                } else {
                    if ws.query.isEmpty, ws.library.hosts.contains(where:\.favorite) {
                        Text(L("Favorites", "Избранное")).font(.caption.bold()).foregroundStyle(.secondary).padding(6)
                        ForEach(ws.library.hosts.filter(\.favorite)) { h in HostRow(h:h,compact:true) }
                        Divider().padding(.vertical,5)
                    }
                    if !ws.library.paths.isEmpty {
                        Label(L("All Servers", "Все серверы"),systemImage:"tray").font(.caption.bold()).foregroundStyle(.secondary).padding(6)
                            .frame(maxWidth:.infinity,alignment:.leading).background(Color.accent.opacity(target ? 0.22 : 0),in:RoundedRectangle(cornerRadius:7))
                            .help(L("Drop here to move to the top level", "Перетащите сюда, чтобы переместить в корень"))
                            .dropDestination(for:String.self) { items,_ in ws.acceptDrop(items,into:"") } isTargeted: { target = $0 }
                    }
                    ForEach(rows) { row in
                        Group {
                            switch row {
                            case .folder(let path): FolderRow(path:path)
                            case .host(let host):
                                HostRow(h:host,compact:true).padding(.leading, host.group.isEmpty ? 0 : 16)
                            }
                        }.padding(.leading,CGFloat(min(row.depth,6))*12)
                    }
                }
            }
        }
    }
}
struct FolderRow: View {
    @EnvironmentObject var ws:Workspace
    var path:String
    @State private var target = false
    @State private var over = false
    @State private var confirm = false
    var expanded:Bool { !ws.query.isEmpty || ws.library.collapsed?.contains(path) != true }
    @ViewBuilder var menu:some View {
        Button(L("New Server Here…", "Новый сервер здесь…")) { var h = Host(); h.group = path; ws.panel = .host(h) }
        Button(L("New Subfolder…", "Новая подпапка…")) { ws.panel = .folder("",path) }
        Divider()
        Button(IconChooser.title, systemImage: "paintpalette") { ws.panel = .folderIcon(path) }
        Button(L("Edit Folder…", "Изменить папку…")) { ws.panel = .folder(path,path.parentFolder) }
        Menu(L("Move to", "Переместить в")) {
            ForEach([""] + ws.library.paths.filter { !$0.inside(path) },id:\.self) { parent in
                Button(parent.isEmpty ? L("All Servers", "Все серверы") : parent) { ws.moveFolder(path,to:parent) }.disabled(parent == path.parentFolder)
            }
        }
        Button(L("Delete Empty Folder", "Удалить пустую папку"),role:.destructive) { confirm = true }.disabled(!ws.library.hasNoHosts(in:path))
    }
    var body:some View {
        HStack(spacing:4) {
            Button {
                if !ws.query.isEmpty { ws.query = "" }
                var set = ws.library.collapsed ?? []
                if set.contains(path) { set.remove(path) } else { set.insert(path) }
                ws.library.collapsed = set
            } label: {
                HStack(spacing:7) {
                    Image(systemName:expanded ? "chevron.down" : "chevron.right").font(.system(size:10,weight:.bold)).foregroundStyle(.secondary).frame(width:11)
                    ProfileMark(icon: ws.library.folderIcons?[path], fallback: expanded ? "folder.fill" : "folder")
                    Text(path.fileName).fontWeight(.medium).lineLimit(1)
                    Spacer(minLength:0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            Menu { menu } label: { Image(systemName:"ellipsis").frame(width:18,height:22) }.menuIndicator(.hidden).menuStyle(.borderlessButton).fixedSize()
        }.padding(6).background(Color.accent.opacity(target ? 0.25 : over ? 0.08 : 0),in:RoundedRectangle(cornerRadius:8))
            .help(path).onHover { over = $0 }.contextMenu { menu }
            .draggable("harbor-folder:" + path)
            .dropDestination(for:String.self) { items,_ in ws.acceptDrop(items,into:path) } isTargeted: { target = $0 }
            .alert(L("Delete folder “\(path.fileName)”?", "Удалить папку «\(path.fileName)»?"),isPresented:$confirm) {
                Button(L("Cancel", "Отмена"),role:.cancel) {}
                Button(L("Delete", "Удалить"),role:.destructive) {
                    ws.library.deleteEmptyFolder(path)
                }
            }
    }
}
