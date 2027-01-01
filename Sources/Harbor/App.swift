import SwiftUI

@main struct HarborApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var app
    @StateObject private var ws = Workspace()
    @AppStorage("theme") var theme = "dark"
    @AppStorage("font") var font = 14.0
    init() { signal(SIGPIPE, SIG_IGN) }
    var body: some Scene {
        Window("Harbor", id: "main") {
            WorkspaceGate().environmentObject(ws)
                .environment(\.locale, LanguageSettings.shared.locale)
                .preferredColorScheme(theme == "auto" ? nil : (theme == "light" ? .light : .dark))
                .onAppear {
                    app.ws = ws
                    if !ws.locked { ws.restoreLayout(); Updates.shared.scheduledCheck() }
                }
                .onChange(of: ws.locked) { _, locked in
                    if !locked { ws.restoreLayout(); Updates.shared.scheduledCheck() }
                }
                .onReceive(Timer.publish(every: 3600, on: .main, in: .common).autoconnect()) { _ in
                    if !ws.locked { Updates.shared.scheduledCheck() }
                }
        }.windowStyle(.hiddenTitleBar).defaultSize(width: 1120, height: 750)
        .commands {
            CommandGroup(replacing: .newItem) {
                if !ws.locked {
                    Button(L("New Server…", "Новый сервер…")) { ws.panel = .host(Host()) }.keyboardShortcut("n")
                    Button(L("New Folder…", "Новая папка…")) { ws.panel = .folder("", "") }.keyboardShortcut("n", modifiers: [.command, .shift])
                    Button(L("Local Terminal", "Локальный терминал")) { ws.open() }.keyboardShortcut("t")
                    Button(L("Quick Connect", "Быстрое подключение")) {
                        ws.page = .home
                        DispatchQueue.main.async { NotificationCenter.default.post(name: .focusQuick, object: nil) }
                    }.keyboardShortcut("l")
                    Button(L("SSH Keys", "Ключи SSH")) { ws.page = .keys }.keyboardShortcut("k")
                    Button(L("Command Snippets…", "Сниппеты команд…")) { ws.panel = .snippets }.keyboardShortcut("j", modifiers: [.command, .shift])
                    Button(L("Close Tab", "Закрыть вкладку")) {
                        if let tab = ws.current { ws.close(tab) } else { NSApp.keyWindow?.performClose(nil) }
                    }.keyboardShortcut("w")
                }
            }
            CommandGroup(after: .appInfo) {
                Button(SupportPage.title + "…", systemImage: "heart") { ws.panel = .support }
                    .disabled(ws.locked || ws.panel != nil)
                Button(L("Check for Updates…", "Проверить обновления…")) {
                    ws.panel = .settings
                    Updates.shared.check()
                }.disabled(ws.locked || ws.panel != nil)
            }
            CommandGroup(replacing: .appSettings) {
                if !ws.locked {
                    Button(L("Settings…", "Настройки…")) { ws.panel = .settings }.keyboardShortcut(",")
                }
            }
            CommandMenu(L("Terminal", "Терминал")) {
                if !ws.locked {
                    if ws.lockEnabled {
                        Button(L("Lock Harbor", "Заблокировать Harbor")) { ws.lockWorkspace() }.keyboardShortcut("l", modifiers: [.control, .command])
                    }
                    Button(L("Split Vertically", "Разделить по вертикали")) { ws.divide(sideBySide: true) }.keyboardShortcut("d").disabled(ws.current == nil)
                    Button(L("Split Horizontally", "Разделить по горизонтали")) { ws.divide(sideBySide: false) }.keyboardShortcut("d",modifiers:[.command,.shift]).disabled(ws.current == nil)
                    Button(L("Maximize Active Pane", "Оставить активную панель")) { ws.split = nil }.keyboardShortcut(.return,modifiers:[.command,.shift]).disabled(ws.split == nil)
                    Button(L("Find", "Найти")) { ws.current?.find() }.keyboardShortcut("f").disabled(ws.current == nil)
                    Button(L("Clear Scrollback", "Очистить буфер прокрутки")) { ws.current?.clearScrollback() }
                        .keyboardShortcut("k", modifiers: [.command, .option]).disabled(ws.current == nil)
                    Divider()
                    Button(L("Increase Font Size", "Увеличить шрифт")) { font = min(24, font + 1) }.keyboardShortcut("=")
                    Button(L("Decrease Font Size", "Уменьшить шрифт")) { font = max(11, font - 1) }.keyboardShortcut("-")
                    Button(L("Reset Font Size", "Размер шрифта по умолчанию")) { font = 14 }.keyboardShortcut("0")
                    Divider()
                    Button(L("Sidebar", "Боковая панель")) { ws.sidebar.toggle() }.keyboardShortcut("s")
                    Button(L("Next Tab", "Следующая вкладка")) { ws.cycle(1) }.keyboardShortcut("]", modifiers: [.command, .shift])
                    Button(L("Previous Tab", "Предыдущая вкладка")) { ws.cycle(-1) }.keyboardShortcut("[", modifiers: [.command, .shift])
                }
            }
        }
    }
}
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var ws: Workspace?
    func applicationDidFinishLaunching(_ notification: Notification) { NSApp.activate(ignoringOtherApps: true) }
    func applicationWillTerminate(_ notification: Notification) { Updates.shared.installOnQuit() }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let ws else { return .terminateNow }
        guard ws.tabs.contains(where: { $0.live || $0.retryDelay != nil }) else {
            ws.rememberLayout()
            return .terminateNow
        }
        let alert = NSAlert()
        alert.messageText = L("Close all sessions?", "Закрыть все сеансы?")
        alert.informativeText = L("Active connections and file transfers will stop.", "Активные подключения и передача файлов будут прерваны.")
        alert.addButton(withTitle: L("Cancel", "Отмена"))
        alert.addButton(withTitle: L("Close", "Закрыть"))
        guard alert.runModal() == .alertSecondButtonReturn else {
            if NSApp.windows.allSatisfy({ !$0.isVisible }) { NSApp.windows.first(where: { $0.title == "Harbor" })?.makeKeyAndOrderFront(nil) }
            Updates.shared.cancelQuit()
            return .terminateCancel
        }
        ws.rememberLayout()
        ws.tabs.forEach { $0.stop() }
        return .terminateNow
    }
}
struct Root: View {
    @EnvironmentObject var ws: Workspace
    @Environment(\.colorScheme) var scheme
    var body: some View {
        HStack(spacing: 0) {
            if ws.sidebar { Sidebar(); Divider() }
            VStack(spacing: 0) {
                TabBar()
                Divider()
                Group {
                    switch ws.page {
                    case .home: Home()
                    case .keys: KeysView()
                    case .tab:
                        PaneLayout()
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }.background(scheme == .dark ? Color.base : Color(0xf6f7fa))
            .ignoresSafeArea(.container, edges: .top).frame(minWidth: 940, minHeight: 636)
            .sheet(item: $ws.panel, onDismiss: { Updates.shared.panelDidDismiss() }) { panel in
                switch panel {
                case .hostIcon(let id):
                    IconChooser(initial: ws.library.hosts.first(where: { $0.id == id })?.icon, fallback: "server.rack") {
                        ws.library.setIcon($0, forHost: id)
                    }
                case .folderIcon(let path):
                    IconChooser(initial: ws.library.folderIcons?[path], fallback: "folder.fill") {
                        ws.library.setFolderIcon($0, at: path)
                    }
                case .folder(let old, let parent): FolderEditor(old: old, parent: parent)
                case .host(let h): HostEditor(h: h)
                case .generate: KeyTool()
                case .config: ConfigImport()
                case .settings: Preferences()
                case .support: SupportPage()
                case .snippets: SnippetsSheet()
                case .command(let action): ConfirmCommand(action: action)
                }
            }
            .alert("Harbor", isPresented: Binding(get: { ws.error != nil }, set: { _ in ws.error = nil })) {} message: { Text(ws.error ?? "") }
            .alert(L("Close session?", "Закрыть сеанс?"), isPresented: Binding(get: { ws.closing != nil }, set: { if !$0 { ws.closing = nil } }), presenting: ws.closing) { tab in
                Button(L("Cancel", "Отмена"), role: .cancel) {}
                Button(L("Close", "Закрыть"), role: .destructive) { ws.close(tab, force: true) }
            } message: { tab in Text(L("The session “\(tab.title)” will end.", "Работа в сеансе «\(tab.title)» будет прервана.")) }
    }
}
struct TabBar: View {
    @EnvironmentObject var ws: Workspace
    var body: some View {
        HStack(spacing: 9) {
            if !ws.sidebar {
                IconButton(icon: "sidebar.left", hint: L("Sidebar", "Боковая панель")) { ws.sidebar = true }.padding(.leading, 72)
            }
            IconButton(icon: "house", hint: L("Overview  ⌘L", "Обзор  ⌘L")) { ws.page = .home }
                .foregroundStyle(ws.page == .home ? Color.accent : .secondary)
            Divider().frame(height: 18)
            if ws.tabs.isEmpty {
                Text(ws.page == .keys ? L("SSH Keys", "Ключи SSH") : L("Workspace", "Рабочее пространство")).foregroundStyle(.secondary)
                Spacer()
            } else {
                ScrollViewReader { reader in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            ForEach(ws.tabs) { tab in TabLabel(tab: tab).id(Page.tab(tab.id)) }
                        }
                    }.onChange(of: ws.page) { _, page in reader.scrollTo(page) }
                }
            }
            if ws.current != nil { PaneMenu() }
            if ws.lockEnabled {
                IconButton(icon: "lock", hint: L("Lock Harbor  ⌃⌘L", "Заблокировать Harbor  ⌃⌘L")) { ws.lockWorkspace() }
            }
            Menu {
                Button(L("New Folder…", "Новая папка…")) { ws.panel = .folder("", "") }.keyboardShortcut("n", modifiers: [.command, .shift])
                Button(L("Local Terminal", "Локальный терминал")) { ws.open() }
                Button(L("New Server…", "Новый сервер…")) { ws.panel = .host(Host()) }
                Button(L("Generate SSH Key…", "Создать SSH-ключ…")) { ws.panel = .generate }
                Divider()
                Button(L("Command Snippets…", "Сниппеты команд…")) { ws.panel = .snippets }
            } label: { Image(systemName: "plus").font(.title3).frame(width: 26, height: 26) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help(L("New Tab", "Новая вкладка"))
        }.padding(.horizontal, 15).frame(height: 50)
    }
}
struct TabLabel: View {
    @EnvironmentObject var ws: Workspace
    @ObservedObject var tab: Session
    var body: some View {
        HStack(spacing: 7) {
            Button { ws.select(tab) } label: {
                HStack(spacing: 6) {
                    ProfileMark(icon: tab.live ? ws.library.icon(for: tab.destination) : nil,
                                fallback: tab.live ? (tab.destination == nil ? "terminal" : "server.rack") : "stop.circle",
                                tint: tab.live ? (ws.features.color(tab.destination?.id) ?? .accent) : .secondary, size: 15)
                    Text(tab.title).lineLimit(1).frame(maxWidth: 145)
                    if ws.broadcast && tab.live && tab.broadcastIncluded {
                        Circle().fill(Color.orange).frame(width: 6, height: 6)
                            .help(L("Included in Multi-Exec", "Включён в синхроввод (Multi-Exec)"))
                    }
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            Button { ws.close(tab) } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary).frame(width: 17, height: 20) }.buttonStyle(.plain)
        }.padding(.horizontal, 10).frame(height: 32)
            .modifier(HarborDrop(ws: ws, target: tab, local: nil))
            .background(.primary.opacity(ws.page == .tab(tab.id) ? 0.1 : 0.025), in: RoundedRectangle(cornerRadius: 9))
    }
}
