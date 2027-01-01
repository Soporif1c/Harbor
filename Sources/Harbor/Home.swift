import SwiftUI

struct Home:View {
    @EnvironmentObject var ws:Workspace
    @State private var pasteKey = false
    @State private var keyRequest: KeyRequest?
    @FocusState var focus:Bool
    private var recent:[Host] {
        let saved = ws.library.hosts
        return ws.library.recent.compactMap { id in saved.first { $0.id == id } } + saved.filter { !ws.library.recent.contains($0.id) }
    }
    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:22) {
                HStack {
                    Text(L("Overview", "Обзор")).font(.system(size:27,weight:.bold))
                    Spacer()
                    Button { ws.panel = .config } label: { Label(L("Import from SSH Config", "Импорт из SSH config"),systemImage:"square.and.arrow.down") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                }
                ZStack(alignment:.leading) {
                    LinearGradient(colors:[Color(0x102944),Color(0x14425b),Color(0x21767f)],startPoint:.leading,endPoint:.trailing)
                    HarborArt().frame(width:385,height:210).frame(maxWidth:.infinity,alignment:.trailing)
                    LinearGradient(stops:[.init(color:Color(0x102944),location:0),.init(color:Color(0x102944).opacity(0.94),location:0.36),.init(color:.clear,location:0.81)],startPoint:.leading,endPoint:.trailing)
                    VStack(alignment:.leading,spacing:12) {
                        Label("SSH",systemImage:"chevron.left.forwardslash.chevron.right").font(.system(size:12,weight:.bold,design:.monospaced)).foregroundStyle(Color.mintText)
                        Text(L("Quick Connect", "Быстрое подключение")).font(.system(size:23,weight:.bold))
                        HStack(spacing:6) {
                            Image(systemName:"chevron.right").fontWeight(.bold).foregroundStyle(Color.mintText)
                            TextField("",text:$ws.quick,prompt:Text("root@host:2222").foregroundColor(.white.opacity(0.9)))
                                .textFieldStyle(.plain).font(.system(size:14,design:.monospaced))
                                .onSubmit { ws.connect() }.focused($focus)
                            Button { ws.connect() } label: { Image(systemName:"arrow.right").fontWeight(.bold).frame(width:34,height:32).background(Color.mintText,in:RoundedRectangle(cornerRadius:8)).foregroundStyle(Color(0x102944)) }
                                .buttonStyle(.plain).help(L("Connect  ↩", "Подключиться  ↩"))
                        }.padding(.leading,13).padding(.trailing,6).frame(maxWidth:385,minHeight:46)
                            .background(Color.black.opacity(0.30),in:RoundedRectangle(cornerRadius:12))
                            .overlay(RoundedRectangle(cornerRadius:12).stroke(focus ? Color.mintText.opacity(0.65) : .white.opacity(0.18)))
                        Menu {
                            Button(L("Automatic", "Автоматически")) { ws.quickKey = "" }
                            ForEach(ws.library.keys,id:\.self) { path in Button(path.shortPath) { ws.quickKey = path } }
                            Divider()
                            Button(L("Paste Private Key", "Вставить приватный ключ")) { pasteKey = true }
                            Button(L("Choose File…", "Выбрать файл…")) {
                                do {
                                    if let choice = try Keys.choose() {
                                        ws.addKey(choice.path)
                                        ws.quickKey = choice.path
                                        if choice.remember { keyRequest = KeyRequest(path: choice.path) }
                                    }
                                }
                                catch { ws.error = error.localizedDescription }
                            }
                        } label: {
                            HStack {
                                Image(systemName:"key")
                                Text(ws.quickKey.isEmpty ? L("Choose key automatically", "Ключ автоматически") : ws.quickKey.fileName).lineLimit(1)
                                Image(systemName:"chevron.down").font(.caption2)
                            }.foregroundStyle(.white.opacity(0.83))
                        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    }.foregroundStyle(.white).padding(25)
                }.frame(height:210).clipShape(RoundedRectangle(cornerRadius:20))
                .sheet(item: $keyRequest) { PassphraseSheet(path: $0.path) }
                .sheet(isPresented: $pasteKey) { PasteKeySheet { path in ws.quickKey = path } }
                HStack(spacing:14) {
                    Tile(title:L("New Server", "Новый сервер"),icon:"server.rack",color:.accent,shortcut:"⌘N") { ws.panel = .host(Host()) }
                    Tile(title:L("Terminal", "Терминал"),icon:"terminal",color:Color(0x779cff),shortcut:"⌘T") { ws.open() }
                    Tile(title:L("SSH Keys", "Ключи SSH"),icon:"key",color:Color(0xbd8af3),shortcut:"⌘K") { ws.page = .keys }
                }
                HStack {
                    Text(ws.library.recent.isEmpty ? L("My Servers", "Мои серверы") : L("Recent and Saved", "Недавние и сохранённые")).font(.title3.bold())
                    Spacer()
                    Text("\(recent.count)").foregroundStyle(.secondary).monospacedDigit()
                }
                if recent.isEmpty {
                    HStack(spacing:14) {
                        BadgeIcon(icon:"square.stack.3d.up",color:.secondary,size:44)
                        VStack(alignment:.leading,spacing:5) {
                            Text(L("Save your first server", "Сохраните первый сервер")).fontWeight(.semibold)
                            Text(L("It will appear here and in the sidebar.", "Он появится здесь и в боковой панели.")).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(L("Add", "Добавить")) { ws.panel = .host(Host()) }.buttonStyle(Primary())
                    }.padding(19).card()
                } else {
                    LazyVStack(spacing:8) { ForEach(recent) { h in HostRow(h:h,compact:false).padding(10).card(11) } }
                }
            }.frame(maxWidth:960).padding(30).frame(maxWidth:.infinity)
        }.onReceive(NotificationCenter.default.publisher(for:.focusQuick)) { _ in focus = true }
    }
}
extension Notification.Name { static let focusQuick = Notification.Name("focusQuick") }
struct HostRow: View {
    @EnvironmentObject var ws:Workspace
    var h:Host
    var compact:Bool
    @State private var over = false
    @State private var confirm = false
    @ViewBuilder var options: some View {
        Button(L("Connect", "Подключиться")) { ws.open(h) }
        Divider()
        Button(L("Update Ubuntu…", "Обновить Ubuntu…"), systemImage: "arrow.down.circle") {
            ws.panel = .command(.update(h))
        }
        Button(L("Reboot Server…", "Перезагрузить сервер…"), systemImage: "restart") {
            ws.panel = .command(.reboot(h))
        }
        Menu(L("My Commands", "Мои команды")) {
            ForEach(ws.snippets) { snippet in
                Button(RemoteItem.display(snippet.menuTitle)) {
                    ws.panel = .command(RemoteAction(host: h, title: snippet.menuTitle, command: snippet.command))
                }
            }
            Divider()
            Button(L("Add or Edit…", "Добавить или изменить…")) { ws.panel = .snippets }
        }
        Divider()
        Button(IconChooser.title, systemImage: "paintpalette") { ws.panel = .hostIcon(h.id) }
        if ws.features.enabled(.tags) {
            Menu(L("Server Color", "Цвет сервера")) {
                ForEach(ServerColor.allCases, id: \.self) { tag in
                    Button(tag.title, systemImage: ws.features.colors[h.id] == tag ? "checkmark" : "circle.fill") {
                        ws.features.colors[h.id] = tag
                    }.tint(tag.color)
                }
                Button(L("Clear Color", "Убрать цвет")) { ws.features.colors[h.id] = nil }
            }
        } else { EnableFeature(feature: .tags) }
        Menu(L("Move to", "Переместить в")) {
            ForEach([""] + ws.library.paths,id:\.self) { path in
                Button(path.isEmpty ? L("No Folder", "Без папки") : path) { ws.moveHost(h.id,to:path) }.disabled(h.group == path)
            }
        }
        Button(L("Edit…", "Изменить…")) { ws.panel = .host(h) }
        Button(h.favorite ? L("Remove from Favorites", "Убрать из избранного") : L("Add to Favorites", "В избранное")) { var copy = h; copy.favorite.toggle(); ws.save(copy) }
        Divider()
        Button(L("Remove from List", "Удалить из списка"),role:.destructive) { confirm = true }
    }
    var body:some View {
        HStack(spacing:5) {
            HStack(spacing:10) {
                if let color = ws.features.color(h.id) { Circle().fill(color).frame(width: 8, height: 8) }
                ProfileMark(icon: h.icon, fallback: compact && h.favorite ? "star.fill" : "server.rack",
                            tint: compact ? (h.favorite ? .orange : .secondary) : .accent,
                            size: compact ? 17 : 38, badge: !compact)
                    .overlay(alignment: .bottomTrailing) {
                        if h.favorite && h.icon != nil {
                            Image(systemName: "star.fill").font(.system(size: 9)).foregroundStyle(.orange)
                                .shadow(radius: 1).offset(x: 3, y: 2)
                        }
                    }
                VStack(alignment:.leading,spacing:3) {
                    Text(h.title).fontWeight(.medium)
                    Text(h.endpoint).font(.system(size:11,design:.monospaced)).foregroundStyle(.secondary)
                }.lineLimit(1)
                Spacer()
                if !compact { Text(h.group).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary); Image(systemName:"arrow.up.right").padding(.horizontal,10) }
            }.contentShape(Rectangle())
            .onTapGesture(count: 2) { ws.selectedHostID = h.id; ws.open(h) }
            .onTapGesture { ws.selectedHostID = h.id }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { ws.open(h) }
            .help(L("Double-click to connect", "Двойной щелчок для подключения"))
            Menu { options } label: { Image(systemName:"ellipsis").frame(width:20,height:24) }.menuIndicator(.hidden).menuStyle(.borderlessButton).fixedSize()
        }.padding(6).background(ws.selectedHostID == h.id ? Color.accent.opacity(0.13) : Color.primary.opacity(over ? 0.06 : 0),in:RoundedRectangle(cornerRadius:9))
            .onHover { over = $0 }.contextMenu { options }.draggable("harbor-host:" + h.id.uuidString)
            .alert(L("Remove “\(h.title)” from Harbor?", "Удалить «\(h.title)» из Harbor?"),isPresented:$confirm) {
                Button(L("Cancel", "Отмена"),role:.cancel) {}
                Button(L("Delete", "Удалить"),role:.destructive) { ws.remove(h) }
            } message: { Text(L("Your keys and SSH config will stay in place.", "Ключи и SSH config останутся на месте.")) }
    }
}
struct Sidebar: View {
    @EnvironmentObject var ws:Workspace
    @Environment(\.colorScheme) var scheme
    func nav(_ title:String,_ icon:String,_ page:Page) -> some View {
        Button { ws.page = page } label: {
            HStack(spacing:12) {
                Image(systemName:icon).frame(width:18).foregroundStyle(ws.page == page ? Color.accent : .secondary)
                Text(title).fontWeight(.medium)
                Spacer()
                if page == .keys { Text("\(ws.library.keys.count)").foregroundStyle(.secondary) }
            }.padding(.horizontal,12).frame(height:36).background(Color.accent.opacity(ws.page == page ? 0.14 : 0),in:RoundedRectangle(cornerRadius:10)).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
    var body: some View {
        VStack(spacing:6) {
            HStack { Spacer(); IconButton(icon:"sidebar.left",hint:L("Hide Sidebar  ⌘S", "Скрыть панель  ⌘S")) { ws.sidebar = false } }.frame(height:38)
            HStack(spacing:8) {
                Image(nsImage:NSApp.applicationIconImage).resizable().frame(width:40,height:40)
                Text("Harbor").font(.system(size:21,weight:.bold,design:.rounded)); Spacer()
            }.padding(.bottom,12)
            nav(L("Overview", "Обзор"),"square.grid.2x2",.home)
            nav(L("SSH Keys", "Ключи SSH"),"key",.keys)
            Divider().padding(.vertical,10)
            HStack {
                Text(L("SERVERS", "СЕРВЕРЫ")).font(.system(size:11,weight:.semibold)).tracking(1).foregroundStyle(.secondary)
                Spacer()
                IconButton(icon:"folder.badge.plus",hint:L("New Folder  ⇧⌘N", "Новая папка  ⇧⌘N")) { ws.panel = .folder("","") }
                IconButton(icon:"plus",hint:L("New Server  ⌘N", "Новый сервер  ⌘N")) { ws.panel = .host(Host()) }
            }.padding(.leading,8)
            HStack {
                Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                TextField(L("Search", "Поиск"),text:$ws.query).textFieldStyle(.plain)
                if !ws.query.isEmpty { Button { ws.query = "" } label: { Image(systemName:"xmark.circle.fill") }.buttonStyle(.plain) }
            }.padding(9).background(.primary.opacity(0.055),in:RoundedRectangle(cornerRadius:9))
            ServerTree()
            Divider()
            HStack {
                Button { ws.panel = .settings } label: { Label(L("Settings", "Настройки"),systemImage:"gearshape") }.buttonStyle(.plain)
                Spacer()
                IconButton(icon:"terminal",hint:L("Local Terminal  ⌘T", "Локальный терминал  ⌘T")) { ws.open() }
            }.padding(7)
        }.padding(.horizontal,14).padding(.bottom,8).frame(width:252).background(scheme == .dark ? Color(0x111925) : Color(0xeceff4))
    }
}
