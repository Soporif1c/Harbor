import SwiftUI
import AppKit
import Darwin
import class SwiftTerm.LocalProcessTerminalView
import class SwiftTerm.TerminalView
import class SwiftTerm.Terminal
import protocol SwiftTerm.LocalProcessTerminalViewDelegate

enum PastePolicy {
    static func isDisallowed(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 9, 10, 13:
            return false
        case 0...31, 127...159, 0x061c, 0x200e...0x200f, 0x202a...0x202e, 0x2066...0x2069, 0xe0000...0xe007f:
            return true
        default:
            return false
        }
    }
    static func permitted(_ text: String) -> Bool {
        !text.unicodeScalars.contains(where: isDisallowed)
    }
    static func sanitize(_ text: String) -> String {
        String(text.unicodeScalars.filter { !isDisallowed($0) })
    }
}

final class Console: LocalProcessTerminalView {
    var focused: (() -> Void)?
    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { focused?() }
        return ok
    }
    var onUserInput: ((ArraySlice<UInt8>) -> Void)?
    private var inProtocolReply = false

    override func send(source: SwiftTerm.Terminal, data: ArraySlice<UInt8>) {
        inProtocolReply = true
        defer { inProtocolReply = false }
        super.send(source: source, data: data)
    }

    override func send(source: TerminalView, data: ArraySlice<UInt8>) {
        super.send(source: source, data: data)
        if !inProtocolReply {
            onUserInput?(data)
        }
    }

    override func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        guard let url = URL(string: link),
              let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
              let host = url.host, !host.isEmpty else { return }
        let safeURL = RemoteItem.display(link)
        let alert = NSAlert()
        alert.messageText = L("Open link in browser?", "Открыть ссылку в браузере?")
        alert.informativeText = L("Domain: \(RemoteItem.display(host))\n\n\(safeURL)", "Домен: \(RemoteItem.display(host))\n\n\(safeURL)")
        alert.addButton(withTitle: L("Open", "Открыть"))
        alert.addButton(withTitle: L("Cancel", "Отмена"))
        if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(url) }
    }

    override func paste(_ sender: Any) {
        guard let raw = NSPasteboard.general.string(forType: .string), !raw.isEmpty else { return }
        var text = raw
        if !PastePolicy.permitted(text) {
            let alert = NSAlert()
            alert.messageText = L("Hidden control characters detected", "Обнаружены скрытые управляющие символы")
            alert.informativeText = L("The clipboard contains invisible or control characters. Cancel or remove them before pasting.", "Буфер обмена содержит невидимые или управляющие символы. Можно отменить вставку или удалить их перед вставкой.")
            alert.addButton(withTitle: L("Cancel", "Отмена"))
            alert.addButton(withTitle: L("Clean and Paste", "Очистить и вставить"))
            guard alert.runModal() == .alertSecondButtonReturn else { return }
            text = PastePolicy.sanitize(text)
            guard !text.isEmpty else { return }
        }
        if text.contains(where: \.isNewline) {
            let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            let previewLines = lines.prefix(6).map { line in
                let s = String(line)
                return s.count > 120 ? String(s.prefix(120)) + "…" : s
            }
            var preview = previewLines.joined(separator: "\n")
            if lines.count > 6 {
                preview += L("\n… (\(lines.count - 6) more lines)", "\n… (ещё \(lines.count - 6) стр.)")
            }
            let alert = NSAlert()
            alert.messageText = L("Paste \(lines.count) lines?", "Вставить несколько строк (\(lines.count))?")
            alert.informativeText = L("Commands may run immediately after pasting:\n\n\(preview)", "Команды могут выполниться сразу после вставки:\n\n\(preview)")
            alert.addButton(withTitle: L("Cancel", "Отмена"))
            alert.addButton(withTitle: L("Paste", "Вставить"))
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        pasteSnapshot(text)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu(title: L("Terminal", "Терминал"))
        let copyItem = menu.addItem(withTitle: L("Copy", "Копировать"), action: #selector(copy(_:)), keyEquivalent: "c")
        copyItem.target = self
        copyItem.isEnabled = selectionActive

        let pasteItem = menu.addItem(withTitle: L("Paste", "Вставить"), action: #selector(paste(_:)), keyEquivalent: "v")
        pasteItem.target = self
        pasteItem.isEnabled = !(NSPasteboard.general.string(forType: .string) ?? "").isEmpty

        let selectItem = menu.addItem(withTitle: L("Select All", "Выделить всё"), action: #selector(selectAll(_:)), keyEquivalent: "a")
        selectItem.target = self

        menu.addItem(.separator())

        let findItem = menu.addItem(withTitle: L("Find…", "Найти…"), action: #selector(openFindPanel(_:)), keyEquivalent: "f")
        findItem.target = self

        let clearItem = menu.addItem(withTitle: L("Clear Scrollback", "Очистить буфер прокрутки"), action: #selector(clearHistory(_:)), keyEquivalent: "")
        clearItem.target = self
        return menu
    }

    @objc func openFindPanel(_ sender: Any?) {
        let item = NSMenuItem()
        item.tag = Int(NSFindPanelAction.showFindPanel.rawValue)
        performFindPanelAction(item)
    }

    @objc func clearHistory(_ sender: Any?) {
        getTerminal().clearScrollback()
        needsDisplay = true
    }
}

enum Job {
    case local, ssh(Host), create(String), command(RemoteAction)
}

final class Session: ObservableObject, Identifiable, LocalProcessTerminalViewDelegate {
    let id: UUID
    let job: Job
    var host: Host? { if case let .ssh(h) = job { return h }; return nil }
    var action: RemoteAction? { if case let .command(a) = job { return a }; return nil }
    var destination: Host? { host ?? action?.host }
    @Published var customTitle: String?
    var title: String { customTitle ?? host?.title ?? L("Local", "Локальный") }
    let view = Console(frame: NSRect(x: 0, y: 0, width: 780, height: 420))
    @Published var live = true
    @Published var success = false
    @Published var showFiles = false { didSet { syncFiles() } }
    @Published var ready = false { didSet { syncFiles() } }
    @Published var size = ""
    @Published var terminalTitle = ""
    @Published var remoteDirectory: String?
    @Published var followTerminal = true { didSet { syncFiles() } }
    var hasOSC7 = false
    @Published var broadcastIncluded = true
    @Published var reconnectEnabled = false
    @Published var monitorEnabled = false
    @Published var dualFiles = false
    @Published var retryDelay: Int?
    var attempts = 0
    private var readySince: TimeInterval?
    var retryTask: Task<Void, Never>?
    var onExit: ((Int32?) -> Void)?
    var started = false
    var socket = ""
    @Published var inspectingCharts = false
    var files: FileStore?
    let localFiles = MacFolder()
    private var timer: Timer?
    private var stopped = false
    static let ink = NSColor(srgbRed: 0.048, green: 0.068, blue: 0.11, alpha: 1)

    init(_ job: Job, id: UUID = UUID()) throws {
        self.id = id
        self.job = job
        if let action {
            guard action.valid else { throw Problem(L("Invalid command.", "Недопустимая команда.")) }
            _ = try action.host.validated()
            customTitle = RemoteItem.display(action.title) + " · " + action.host.title
            broadcastIncluded = false
        }
        if let host {
            reconnectEnabled = host.reconnect
            monitorEnabled = host.monitoring
            var template = Array("/tmp/harbor.XXXXXXXX".utf8CString)
            guard mkdtemp(&template) != nil else { throw Problem(L("Could not create the SSH socket directory.", "Не удалось создать каталог для сокета SSH.")) }
            socket = String(cString: template) + "/ssh"
            files = FileStore(host: host.address, socket: socket)
            files?.profileID = host.id
        }
        view.processDelegate = self
        view.nativeBackgroundColor = Self.ink
        view.nativeForegroundColor = NSColor(srgbRed: 0.87, green: 0.91, blue: 0.98, alpha: 1)
        view.caretColor = .systemMint
        view.selectedTextBackgroundColor = NSColor(srgbRed: 0.15, green: 0.30, blue: 0.44, alpha: 1)
        view.changeScrollback(12000)
    }

    deinit {
        stop()
    }

    func start(sshOptions: [String] = [], master: String? = nil, defaults: UserDefaults = .standard) {
        guard !started, live else { return }
        started = true
        var exe: String, args: [String]
        switch job {
        case .local: exe = "/bin/zsh"; args = ["-l"]
        case .ssh(let h): exe = "/usr/bin/ssh"; args = sshOptions + h.sshArgs(socket: socket, retry: attempts > 0, defaults: defaults)
        case .command(let action):
            exe = "/usr/bin/ssh"
            if let master {
                args = ["-F","/dev/null","-S",master,"-o","BatchMode=yes","-o","ProxyCommand=/usr/bin/false",
                        "-o","ClearAllForwardings=yes","-o","ForwardAgent=no","-t","--",action.host.address,action.command]
            } else {
                args = sshOptions + action.host.sshArgs(socket: "", commandOnly: true, defaults: defaults) + [action.command]
            }
        case .create(let path): exe = "/usr/bin/ssh-keygen"; args = ["-q", "-t", "ed25519", "-f", path, "-C", path.fileName]
        }
        let env = ProcessInfo.processInfo.environment
        var vars = ["TERM=xterm-256color", "COLORTERM=truecolor", "LANG=en_US.UTF-8", "TERM_PROGRAM=Harbor", "SHELL=/bin/zsh"]
        for name in ["HOME", "PATH", "USER", "LOGNAME", "SSH_AUTH_SOCK", "TMPDIR", "DISPLAY"] {
            if let value = env[name] { vars.append(name + "=" + value) }
        }
        view.startProcess(executable: exe, args: args, environment: vars, currentDirectory: NSHomeDirectory())
        if !view.process.running {
            live = false
            cleanupSocketDir()
            return
        }
        if host != nil {
            let t = Timer(timeInterval: 0.45, repeats: true) { [weak self] timer in
                guard let self, self.live, !self.socket.isEmpty else { timer.invalidate(); return }
                var st = stat()
                if lstat(self.socket, &st) == 0 && (st.st_mode & S_IFMT) == S_IFSOCK {
                    self.readySince = ProcessInfo.processInfo.systemUptime
                    self.ready = true
                    timer.invalidate()
                }
            }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
        let win = view.getWindowSize()
        size = "\(win.ws_col) × \(win.ws_row)"
    }

    private func cleanupSocketDir() {
        guard !socket.isEmpty else { return }
        let sock = socket
        socket = ""
        let dir = (sock as NSString).deletingLastPathComponent
        unlink(sock)
        try? FileManager.default.removeItem(atPath: dir)
    }

    func cancelRetry() {
        retryTask?.cancel()
        retryTask = nil
        retryDelay = nil
    }
    func stop() {
        cancelRetry()
        if stopped { return }
        stopped = true
        timer?.invalidate()
        timer = nil
        files?.follow(nil)
        files?.cancel()
        files?.transfers.cancelAll(immediate: true)

        let sock = socket
        socket = ""
        let sockDir = sock.isEmpty ? nil : (sock as NSString).deletingLastPathComponent
        if !sock.isEmpty { unlink(sock) }

        let wasRunning = view.process.running
        let pid = view.process.shellPid
        live = false

        if wasRunning && pid > 0 {
            kill(-pid, SIGHUP)
            kill(pid, SIGHUP)
            view.terminate()
            DispatchQueue.global(qos: .utility).async {
                var reaped = false
                for _ in 0..<15 {
                    var status: Int32 = 0
                    let r = waitpid(pid, &status, WNOHANG)
                    if r == pid || (r == -1 && errno == ECHILD) {
                        reaped = true
                        break
                    }
                    usleep(100_000)
                }
                if !reaped {
                    kill(-pid, SIGKILL)
                    kill(pid, SIGKILL)
                    var status: Int32 = 0
                    _ = waitpid(pid, &status, WNOHANG)
                }
                if let sockDir {
                    try? FileManager.default.removeItem(atPath: sockDir)
                }
            }
        } else {
            if let sockDir {
                try? FileManager.default.removeItem(atPath: sockDir)
            }
        }
    }

    func find() {
        view.openFindPanel(nil)
    }

    func clearScrollback() {
        view.clearHistory(nil)
    }

    func insertSnippet(_ snippet: Snippet) {
        guard live else { return }
        let payload = snippet.autoRun ? snippet.command + "\r" : snippet.command
        view.pasteSnapshot(payload)
        view.window?.makeFirstResponder(view)
    }

    func insertEscapedPath(_ path: String) {
        guard live else { return }
        let escaped = "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        view.pasteSnapshot(escaped)
        view.window?.makeFirstResponder(view)
    }

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {
        DispatchQueue.main.async { self.size = "\(newCols) × \(newRows)" }
    }

    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        let cleaned = RemoteItem.display(title).clean
        let limited = cleaned.count > 80 ? String(cleaned.prefix(80)) + "…" : cleaned
        let directory = RemoteDirectory.shellTitle(title)
        DispatchQueue.main.async {
            self.terminalTitle = limited
            if let directory { self.receiveDirectory(directory, explicit: false) }
        }
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        guard let directory, let path = RemoteDirectory.osc7(directory) else { return }
        DispatchQueue.main.async { self.receiveDirectory(path, explicit: true) }
    }

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        DispatchQueue.main.async {
            guard !self.stopped else { return }
            self.success = exitCode == 0
            self.live = false
            self.stop()
            // Reset the retry budget after a stable connection, not during rapid disconnects.
            if let since = self.readySince, ProcessInfo.processInfo.systemUptime - since >= 60 {
                self.attempts = 0
            }
            self.onExit?(exitCode)
        }
    }
}

final class TerminalHostView: NSView {
    private weak var hosted: Console?
    var onAttach: ((NSWindow) -> Void)?

    func mount(_ console: Console) {
        // An outgoing SwiftUI pane may still receive updates after its console
        // was transferred. Only a new binding may claim the view.
        guard hosted !== console else { return }
        unmount()
        hosted = console
        if window != nil { attach() }
    }

    func unmount() {
        if hosted?.superview === self { hosted?.removeFromSuperview() }
        hosted = nil
    }

    private func attach() {
        guard let console = hosted else { return }
        if console.superview !== self {
            console.removeFromSuperview()
            console.autoresizingMask = []
            addSubview(console)
        }
        resizeConsole()
        console.needsDisplay = true
        DispatchQueue.main.async { [weak self, weak console] in
            guard let self, let console, console.superview === self, let window = self.window else { return }
            self.onAttach?(window)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { attach() }
    }

    private func resizeConsole() {
        // Split views pass through zero and partial frames during reparenting.
        // Preserve the last usable PTY size until the next real layout.
        guard let console = hosted, console.superview === self,
              bounds.width >= 80, bounds.height >= 44, console.frame != bounds else { return }
        console.frame = bounds
        console.needsDisplay = true
    }

    override func layout() {
        super.layout()
        resizeConsole()
    }
    override func resizeSubviews(withOldSize oldSize: NSSize) {
        resizeConsole()
    }
}

struct TerminalPane: NSViewRepresentable {
    let session: Session
    var focus = true
    @AppStorage("font") var font = 14.0
    func makeNSView(context: Context) -> TerminalHostView {
        let host = TerminalHostView(frame: .zero)
        host.mount(session.view)
        return host
    }
    func updateNSView(_ host: TerminalHostView, context: Context) {
        host.onAttach = { [weak session, focus] window in
            guard let session else { return }
            session.start()
            if focus { window.makeFirstResponder(session.view) }
        }
        host.mount(session.view)
        if session.view.font.pointSize != font {
            session.view.font = .monospacedSystemFont(ofSize: font, weight: .regular)
        }
    }
    static func dismantleNSView(_ host: TerminalHostView, coordinator: ()) { host.unmount() }
}

struct ShellView: View {
    @ObservedObject var tab: Session
    var paired = false
    private var connectionStatus: String {
        if let n = tab.retryDelay { return L("Retrying in \(n)s", "Повтор через \(n) с") }
        if !tab.live { return L("Ended", "Завершён") }
        if tab.action != nil { return L("SSH command", "Команда SSH") }
        if tab.host == nil { return L("Local session", "Локальный сеанс") }
        if tab.attempts > 0 { return tab.ready ? L("SSH reconnected", "SSH восстановлен") : L("Connecting (\(tab.attempts) of 3)", "Подключение \(tab.attempts) из 3") }
        return tab.ready ? L("SSH connected", "SSH подключён") : L("Waiting for sign-in", "Ожидание входа")
    }
    @EnvironmentObject var ws: Workspace
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                ProfileMark(icon: ws.library.icon(for: tab.destination), fallback: tab.destination == nil ? "terminal" : "server.rack", size: 16)
                Text(tab.destination?.endpoint ?? "zsh")
                    .font(.system(.callout, design: .monospaced))
                    .lineLimit(1)
                if let h = tab.host, !paired {
                    if !h.jump.isEmpty {
                        Label(h.jump, systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .help(L("ProxyJump via \(h.jump)", "ProxyJump через \(h.jump)"))
                    }
                    if let badge = h.tunnelBadge {
                        Text(badge)
                            .font(.caption.monospacedDigit())
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 5))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                if tab.action == nil {
                    Menu {
                        if ws.snippets.isEmpty {
                            Text(L("No saved snippets", "Нет сохранённых сниппетов"))
                        } else {
                            ForEach(ws.snippets) { snippet in
                                Button(snippet.menuTitle) { tab.insertSnippet(snippet) }
                            }
                        }
                        Divider()
                        Button(L("Manage Snippets…", "Управлять сниппетами…")) { ws.panel = .snippets }
                    } label: {
                        Image(systemName: "text.insert").font(.system(size: 14, weight: .medium))
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .help(L("Command Snippets", "Сниппеты команд"))
                    .disabled(!tab.live)

                    if ws.liveTabCount >= 2 {
                        Button {
                            ws.broadcast.toggle()
                        } label: {
                            Image(systemName: "rectangle.on.rectangle.angled")
                                .foregroundStyle(ws.broadcast ? Color.orange : .primary)
                        }
                        .buttonStyle(.borderless)
                        .help(ws.broadcast ? L("Turn Off Multi-Exec", "Выключить синхроввод (Multi-Exec)") : L("Enable Multi-Exec for Open Tabs", "Включить синхроввод в открытые вкладки (Multi-Exec)"))
                        if ws.broadcast {
                            Toggle("", isOn: $tab.broadcastIncluded)
                                .toggleStyle(.checkbox)
                                .labelsHidden()
                                .help(L("Include in Multi-Exec", "Участвовать в синхровводе"))
                        }
                    }
                }

                if paired {
                    IconButton(icon: "arrow.up.left.and.arrow.down.right", hint: L("Maximize This Pane", "Развернуть эту панель")) { ws.select(tab); ws.split = nil }
                } else {
                IconButton(icon: "magnifyingglass", hint: L("Find  ⌘F", "Найти  ⌘F")) { tab.find() }
                IconButton(icon: "plus.square.on.square", hint: L("Duplicate Tab", "Дублировать вкладку")) { ws.open(tab.destination) }
                }
                if let h = tab.host {
                    ServerMenu(tab: tab)
                    IconButton(icon: "waveform.path.ecg", hint: L("Server monitoring", "Мониторинг сервера")) { tab.monitorEnabled.toggle() }
                        .foregroundStyle(tab.monitorEnabled ? Color.accent : .secondary)
                    if !paired {
                    IconButton(icon: "sidebar.right", hint: L("Remote sidebar", "Файлы справа")) {
                        if tab.dualFiles { tab.dualFiles = false } else { tab.showFiles.toggle() }
                    }.disabled(!tab.ready || !tab.live).foregroundStyle(tab.showFiles && !tab.dualFiles ? Color.accent : .secondary)
                    IconButton(icon: "bookmark", hint: L("Save or Edit Server", "Сохранить или изменить сервер")) {
                        ws.panel = .host(ws.library.hosts.first(where: { $0.id == h.id }) ?? h)
                    }
                    }
                    Button {
                        if paired { ws.select(tab); ws.split = nil }
                        if tab.dualFiles {
                            tab.dualFiles = false
                        } else {
                            tab.showFiles = true
                            tab.dualFiles = true
                        }
                    } label: { Label("SFTP", systemImage: "folder") }
                        .buttonStyle(.bordered)
                        .tint(tab.showFiles ? Color.accent : nil)
                        .disabled(!tab.ready || !tab.live)
                        .help(tab.ready ? L("Remote Files", "Файлы на сервере") : L("Available after SSH sign-in", "Доступно после входа по SSH"))
                }
            }.padding(.horizontal, 16).frame(height: 46)
            if tab.monitorEnabled, !tab.inspectingCharts, tab.live, tab.ready, let host = tab.host {
                MonitorStrip(host: host.address, socket: tab.socket)
            }
            if ws.broadcast {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                    Text(tab.broadcastIncluded
                         ? L("Multi-Exec is on. Input goes to all selected tabs.", "Синхроввод активен: ввод отправляется во все отмеченные вкладки.")
                         : L("Multi-Exec is on. This tab is excluded.", "Синхроввод активен, но эта вкладка исключена."))
                    Spacer()
                    Button(L("Turn Off", "Отключить")) { ws.broadcast = false }.buttonStyle(.bordered).controlSize(.small)
                }
                .font(.caption)
                .foregroundStyle(.orange)
                .padding(.horizontal, 16).padding(.vertical, 6)
                .background(Color.orange.opacity(0.12))
            }
            if !paired && tab.ready && tab.showFiles && tab.dualFiles && tab.live, let store = tab.files {
                TransferView(tab: tab, store: store)
            } else {
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    TerminalPane(session: tab, focus: !paired || ws.current === tab).padding(10).background(Color(nsColor: Session.ink))
                    if !tab.live {
                        HStack {
                            if let seconds = tab.retryDelay {
                                Text(L("Reconnecting in \(seconds)s", "Автопереподключение через \(seconds) с")).lineLimit(1)
                                Button(L("Cancel", "Отмена")) { tab.cancelRetry() }
                            } else {
                                if !tab.success && tab.attempts > 0 && !tab.ready {
                                    Text(L("Could not reconnect. Open a session manually to enter your password.", "Повторный вход не удался. Для ввода пароля откройте сеанс вручную."))
                                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                                } else {
                                    Text(tab.success ? L("Session ended", "Сеанс завершён") : L("Session interrupted", "Сеанс прерван")).lineLimit(1)
                                }
                            }
                            Spacer()
                            if tab.action == nil {
                                Button(L("Reopen", "Открыть заново")) { ws.reopen(tab) }.buttonStyle(.borderedProminent)
                            } else {
                                Button(L("Close", "Закрыть")) { ws.close(tab) }
                            }
                        }.padding(12)
                    }
                }
                if !paired, tab.ready, tab.showFiles, tab.live, let files = tab.files {
                    Divider()
                    VStack(spacing: 0) {
                        HStack {
                            Button(L("Dual Pane", "Две панели"), systemImage: "rectangle.split.2x1") { tab.dualFiles = true }
                            Spacer()
                            IconButton(icon: "xmark", hint: L("Hide remote files", "Скрыть файлы сервера")) { tab.showFiles = false }
                        }.padding(.horizontal, 12).padding(.top, 6)
                        FilePane(store: files, followTerminal: $tab.followTerminal) { path in
                            tab.insertEscapedPath(path)
                        }
                    }.frame(width: 310)
                }
            }
            }
            HStack(spacing: 8) {
                Circle().fill(tab.live ? (tab.host == nil || tab.ready ? Color.accent : .orange) : .secondary).frame(width: 7, height: 7)
                Text(connectionStatus).lineLimit(1)
                if let path = tab.remoteDirectory {
                    Text(path).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle).help(path)
                } else if !tab.terminalTitle.isEmpty {
                    Text("·").foregroundStyle(.tertiary)
                    Text(tab.terminalTitle).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                if tab.host != nil {
                    Toggle(isOn: Binding(get: { tab.reconnectEnabled }, set: { ws.setReconnect($0, for: tab) })) {
                        Label(paired ? L("Auto", "Авто") : L("Auto-reconnect", "Автопереподключение"), systemImage: "arrow.triangle.2.circlepath")
                    }.toggleStyle(.switch).controlSize(.mini).fixedSize()
                        .help(L("Retry up to three times after a disconnect. This setting is saved in the server profile.", "После обрыва SSH — до трёх попыток. Для сохранённого сервера выбор запоминается."))
                }
                if !paired {
                    Text(tab.size).monospacedDigit()
                    Text("UTF-8")
                }
            }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 16).frame(height: 28)
        }
        .onChange(of: tab.live) { _, _ in
            ws.refreshBroadcastState()
        }
    }
}
