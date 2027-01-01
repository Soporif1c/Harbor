import SwiftUI

struct HostEditor: View {
    @EnvironmentObject var ws: Workspace
    @Environment(\.dismiss) var dismiss
    @State var h: Host
    @State private var pasteKey = false
    @State private var keyRequest: KeyRequest?
    @State private var generate = false
    @State private var tunnel = false
    @State private var issue = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                EditIconButton(icon: $h.icon, fallback: "server.rack")
                Text(ws.library.hosts.contains(where: { $0.id == h.id }) ? L("Edit Server", "Изменить сервер") : L("New Server", "Новый сервер")).font(.title2.bold())
                Spacer()
                Toggle(L("Favorites", "Избранное"), isOn: $h.favorite).toggleStyle(.checkbox)
            }
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow { Text(L("Name", "Название")); TextField(L("For example, Work VPS", "Например, Рабочий VPS"), text: $h.name) }
                GridRow {
                    Text(L("Server", "Сервер"))
                    HStack { TextField(L("IP or SSH config alias", "IP или имя из SSH config"), text: $h.address); Text(L("Port", "Порт")); TextField(L("Auto", "Авто"), text: $h.port).frame(width: 74) }
                }
                GridRow { Text(L("User", "Пользователь")); TextField(L("Use OpenSSH default", "По умолчанию из OpenSSH"), text: $h.login) }
                GridRow {
                    Text(L("Jump host", "Бастион"))
                    TextField(L("ProxyJump, e.g. user@bastion:22", "ProxyJump, например user@bastion:22"), text: $h.jump)
                }
                GridRow {
                    Text(L("Folder", "Папка"))
                    HStack {
                        TextField(L("For example, Work/Production", "Например, Работа/Продакшен"), text: $h.group)
                        Menu(L("Select", "Выбрать")) {
                            Button(L("No Folder", "Без папки")) { h.group = "" }
                            ForEach(ws.library.paths, id: \.self) { path in Button(path) { h.group = path } }
                        }.fixedSize()
                    }
                }
                GridRow {
                    Text(L("SSH key", "Ключ SSH"))
                    Picker("", selection: $h.key) {
                        Text(L("Automatic or password", "Автоматически или по паролю")).tag("")
                        ForEach(ws.library.keys, id: \.self) { p in Text(p.shortPath).tag(p) }
                    }.labelsHidden().frame(maxWidth: 385)
                }
                GridRow {
                    Color.clear.frame(width: 1, height: 1)
                    HStack {
                        Button(L("Choose File…", "Выбрать файл…"), systemImage: "folder") {
                            do {
                                if let choice = try Keys.choose() {
                                    ws.addKey(choice.path)
                                    h.key = choice.path
                                    issue = ""
                                    if choice.remember { keyRequest = KeyRequest(path: choice.path) }
                                }
                            }
                            catch { issue = error.localizedDescription }
                        }
                        Button(L("Paste Private Key", "Вставить приватный ключ"), systemImage: "doc.on.clipboard") { pasteKey = true }
                        Button(L("Generate…", "Создать…"), systemImage: "plus") { generate = true }
                    }
                }
                GridRow {
                    Text(L("SSH agent", "Агент SSH"))
                    HStack {
                        if !h.key.isEmpty {
                            Button(L("Remember Passphrase…", "Запомнить кодовую фразу…"), systemImage: "lock") {
                                keyRequest = KeyRequest(path: h.key)
                            }
                        }
                        Spacer()
                        Toggle("ForwardAgent", isOn: $h.forwardAgent)
                            .toggleStyle(.checkbox)
                            .help(L("Only enable for servers you fully trust", "Включайте только для полностью доверенных серверов"))
                    }
                }
            }.textFieldStyle(.roundedBorder)
            HStack(spacing: 18) {
                Toggle(L("Auto-reconnect", "Автопереподключение"), isOn: $h.reconnect)
                    .help(L("Retry three times without password prompts or replaying commands", "Три попытки без повторного ввода пароля и без повтора команд"))
                Toggle(L("Server monitoring", "Мониторинг сервера"), isOn: $h.monitoring)
                    .help(L("Fetch CPU, memory, disk usage and uptime over SSH every 10 seconds", "Получать CPU, память, диск и время работы через SSH каждые 10 секунд"))
            }.toggleStyle(.checkbox)
            Divider()
            HStack {
                Toggle(L("SSH tunnel", "SSH-туннель"), isOn: $tunnel)
                Spacer()
                if tunnel {
                    Picker(L("Type", "Тип"), selection: $h.tunnelKind) {
                        ForEach(TunnelKind.allCases) { kind in
                            Text(kind.title).tag(kind)
                        }
                    }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 320)
                }
            }
            if tunnel {
                switch h.tunnelKind {
                case .local:
                    HStack {
                        Text("Mac 127.0.0.1:")
                        TextField(L("Port", "Порт"), text: $h.localPort).frame(width: 72)
                        Image(systemName: "arrow.right")
                        TextField(L("Destination host", "Хост назначения"), text: $h.target)
                        TextField(L("Port", "Порт"), text: $h.remotePort).frame(width: 72)
                    }.textFieldStyle(.roundedBorder)
                case .remote:
                    HStack {
                        Text(L("Server 127.0.0.1:", "Сервер 127.0.0.1:"))
                        TextField(L("Port", "Порт"), text: $h.remotePort).frame(width: 72)
                        Image(systemName: "arrow.right")
                        TextField(L("Local host", "Локальный хост"), text: $h.target)
                        TextField(L("Port", "Порт"), text: $h.localPort).frame(width: 72)
                    }.textFieldStyle(.roundedBorder)
                case .dynamic:
                    HStack {
                        Text(L("SOCKS5 proxy on Mac 127.0.0.1:", "SOCKS5 прокси на Mac 127.0.0.1:"))
                        TextField("1080", text: $h.localPort).frame(width: 84)
                        Spacer()
                    }.textFieldStyle(.roundedBorder)
                }
            }
            if !issue.isEmpty { Text(issue).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Button(L("Cancel", "Отмена")) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(L("Save", "Сохранить")) { submit(false) }
                Button(L("Save and Connect", "Сохранить и подключиться")) { submit(true) }.keyboardShortcut(.defaultAction).buttonStyle(Primary())
            }
        }.padding(26).frame(width: 630).onAppear { tunnel = !h.localPort.isEmpty }
        .sheet(isPresented: $pasteKey) { PasteKeySheet { path in h.key = path; issue = "" } }
        .sheet(item: $keyRequest) { PassphraseSheet(path: $0.path) }
        .sheet(isPresented: $generate) { KeyTool { path in h.key = path; issue = "" } }
    }
    func submit(_ connect: Bool) {
        do {
            if !tunnel {
                h.localPort = ""
                h.remotePort = ""
            } else if h.tunnelKind == .dynamic {
                if h.localPort.clean.isEmpty { throw Problem(L("Enter a local SOCKS5 port.", "Укажите локальный порт SOCKS5.")) }
                h.remotePort = ""
            } else if h.localPort.clean.isEmpty || h.remotePort.clean.isEmpty {
                throw Problem(L("Enter both tunnel ports.", "Укажите оба порта туннеля."))
            }
            h.group = try Library.normalized(h.group)
            let value = try h.validated()
            ws.save(value)
            dismiss()
            if connect { ws.open(value) }
        } catch { issue = error.localizedDescription }
    }
}
struct KeyTool: View {
    @EnvironmentObject var ws: Workspace
    @Environment(\.dismiss) var dismiss
    @State private var remember = false
    @State private var createdPath: String?
    var onCreated: (String) -> Void = { _ in }
    @State private var name = "id_ed25519_harbor"
    @State private var job: Session?
    @State private var issue = ""
    var body: some View {
        if let createdPath {
            PassphraseSheet(path: createdPath)
        } else {
            editor
        }
    }
    private var editor: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack { BadgeIcon(icon: "key.fill"); Text(L("New Ed25519 Key", "Новый ключ Ed25519")).font(.title2.bold()) }
            if let job {
                KeyConsole(session: job) { path in
                    ws.addKey(path)
                    onCreated(path)
                    if remember { createdPath = path }
                }
            } else {
                HStack { Text("~/.ssh/").monospaced(); TextField(L("Filename", "Имя файла"), text: $name).textFieldStyle(.roundedBorder) }
                Text(L("Next, ssh-keygen will ask for your passphrase twice. Your input will be hidden.", "На следующем шаге ssh-keygen попросит дважды ввести кодовую фразу. Ввод не отображается.")).foregroundStyle(.secondary)
                RememberChoice(remember: $remember)
                if remember { Text(L("After generating the key, confirm its passphrase for macOS Keychain.", "После создания подтвердите фразу для Связки ключей macOS.")).font(.caption).foregroundStyle(.secondary) }
                if !issue.isEmpty { Text(issue).foregroundStyle(.red) }
                HStack {
                    Button(L("Cancel", "Отмена")) { dismiss() }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button(L("Continue", "Продолжить")) { start() }.keyboardShortcut(.defaultAction).buttonStyle(Primary())
                }
            }
        }.padding(24).frame(width: 540).onDisappear { job?.stop() }.interactiveDismissDisabled(job?.live == true)
    }
    func start() {
        do {
            guard Keys.validNewKeyName(name) else { throw Problem(L("Use letters A–Z, digits, periods, hyphens or underscores. Reserved SSH filenames are unavailable.", "Используйте латинские буквы и цифры, точку, дефис или подчёркивание. Служебные имена SSH запрещены.")) }
            let path = Keys.directory.appendingPathComponent(name).path
            let fm = FileManager.default
            try fm.createDirectory(at: Keys.directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            var info = stat()
            for item in [path, path + ".pub"] {
                guard lstat(item, &info) != 0, errno == ENOENT else { throw Problem(L("This file already exists. Choose a different name.", "Такой файл уже существует. Выберите другое имя.")) }
            }
            job = try Session(.create(path))
        } catch { issue = error.localizedDescription }
    }
}
struct KeyConsole: View {
    @Environment(\.dismiss) var dismiss
    @ObservedObject var session: Session
    var created: (String) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("Enter the passphrase in the terminal and press Return. Your input is hidden.", "Введите пароль в терминале и нажмите Return. Символы скрыты.")).foregroundStyle(.secondary)
            TerminalPane(session: session).padding(10).background(Color(nsColor: Session.ink)).frame(height: 150).clipShape(RoundedRectangle(cornerRadius: 10))
            HStack {
                if !session.live {
                    Text(session.success ? L("Done", "Готово") : L("Command failed", "Не удалось выполнить команду")).foregroundStyle(session.success ? Color.accent : .red)
                }
                Spacer()
                Button(session.live ? L("Cancel", "Отмена") : L("Close", "Закрыть")) { dismiss() }
            }
        }.onChange(of: session.live) { _, live in
            if !live, session.success, case let .create(path) = session.job { created(path) }
        }
    }
}
struct KeysView: View {
    @State private var pasteKey = false
    @State private var keyRequest: KeyRequest?
    @EnvironmentObject var ws: Workspace
    @State private var copied = ""
    @State private var target = false
    @State private var fingerprints = [String: String]()
    @State private var revision = 0
    func add(_ url: URL? = nil) {
        do {
            if let url {
                guard url.isFileURL else { return }
                let p = url.pathExtension == "pub" ? url.deletingPathExtension().path : url.path
                try Keys.validate(p, offerFix: true)
                ws.addKey(p)
                loadFingerprint(p)
            } else if let choice = try Keys.choose() {
                ws.addKey(choice.path)
                loadFingerprint(choice.path)
                if choice.remember { keyRequest = KeyRequest(path: choice.path) }
            }
        } catch { ws.error = error.localizedDescription }
    }
    func copy(_ p: String) {
        do {
            let line = try Keys.publicLine(p)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(line, forType: .string)
            copied = p
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { if copied == p { copied = "" } }
        } catch { ws.error = error.localizedDescription }
    }
    func loadFingerprint(_ p: String) {
        DispatchQueue.global(qos: .utility).async {
            let fp = Keys.fingerprintInfo(p)
            DispatchQueue.main.async {
                if let fp { fingerprints[p] = fp }
            }
        }
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    Text(L("SSH Keys", "Ключи SSH")).font(.system(size: 27, weight: .bold))
                    Spacer()
                    Button(L("Paste Private Key", "Вставить приватный ключ"), systemImage: "doc.on.clipboard") { pasteKey = true }
                    Button(L("Generate Ed25519", "Создать Ed25519"), systemImage: "plus") { ws.panel = .generate }.buttonStyle(Primary())
                }
                Button { add() } label: {
                    VStack(spacing: 10) {
                        BadgeIcon(icon: "key", color: Color(0xb78af5), size: 50)
                        Text(L("Drop a key here or choose a file", "Перетащите ключ или выберите файл")).font(.title3.bold())
                        Text(L("Harbor saves only the path to your OpenSSH or PEM private key.", "Harbor запомнит только путь к приватному ключу OpenSSH или PEM.")).foregroundStyle(.secondary)
                    }.padding(28).frame(maxWidth: .infinity).contentShape(Rectangle())
                        .background(Color.accent.opacity(target ? 0.13 : 0.035), in: RoundedRectangle(cornerRadius: 18))
                        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.accent.opacity(target ? 1 : 0.5), style: StrokeStyle(lineWidth: 1.2, dash: [6, 5])))
                }.buttonStyle(.plain)
                .dropDestination(for: URL.self) { urls, _ in urls.forEach { add($0) }; return !urls.isEmpty } isTargeted: { target = $0 }
                ForEach(ws.library.keys, id: \.self) { p in
                    let _ = revision
                    let state = Keys.inspect(p)
                    HStack(spacing: 12) {
                        BadgeIcon(icon: state.exists ? "key.fill" : "exclamationmark.triangle", color: !state.exists ? .red : (state.secure ? .accent : .orange))
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 8) {
                                Text(p.fileName).fontWeight(.semibold)
                                if !state.exists {
                                    Text(L("file missing", "файл не найден")).font(.caption2).foregroundStyle(.red)
                                } else if !state.secure {
                                    Text(L("open permissions", "широкие права")).font(.caption2).foregroundStyle(.orange)
                                } else if state.hasPub {
                                    Text("0600 · .pub").font(.caption2).foregroundStyle(.secondary)
                                } else {
                                    Text(L("no .pub", "нет .pub")).font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                            if state.exists && state.secure {
                                PassphraseBadge(path: p, revision: revision)
                            }
                            Text(p.shortPath).foregroundStyle(.secondary).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
                            if let fp = fingerprints[p] {
                                Text(fp).foregroundStyle(.tertiary).font(.caption2.monospaced()).lineLimit(1).truncationMode(.middle)
                            }
                        }
                        Spacer()
                        if state.exists && !state.secure {
                            Button(L("Fix Permissions", "Исправить права")) {
                                do { try Keys.fixPermissions(p); revision += 1 }
                                catch { ws.error = error.localizedDescription }
                            }
                        }
                        if state.exists && state.secure {
                            Button { keyRequest = KeyRequest(path: p) } label: {
                                Image(systemName: "lock.shield")
                            }.help(L("Remember Passphrase", "Запомнить кодовую фразу")).accessibilityLabel(L("Remember Passphrase", "Запомнить кодовую фразу"))
                        }
                        Button(copied == p ? L("Copied", "Скопировано") : L("Copy .pub", "Копировать .pub")) { copy(p) }
                            .disabled(!state.exists || !state.hasPub)
                        Menu {
                            Button(L("New Server with This Key", "Новый сервер с этим ключом")) { var h = Host(); h.key = p; ws.panel = .host(h) }
                            Button(L("Remember Passphrase…", "Запомнить кодовую фразу…")) { keyRequest = KeyRequest(path: p) }
                                .disabled(!state.exists || !state.secure)
                            Button(L("Forget Passphrase…", "Забыть кодовую фразу…"), role: .destructive) {
                                keyRequest = KeyRequest(path: p, forget: true)
                            }.disabled(!state.exists || !state.secure)
                            Divider()
                            Button(L("Show in Finder", "Показать в Finder")) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)]) }
                            Divider()
                            Button(L("Remove from List", "Убрать из списка"), role: .destructive) {
                                if ws.library.hosts.contains(where: { $0.key == p }) { ws.error = L("Change the key in linked profiles first.", "Сначала измените ключ в связанных профилях."); return }
                                if ws.quickKey == p { ws.quickKey = "" }
                                ws.library.keys.removeAll { $0 == p }
                            }
                        } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize()
                    }.padding(16).card()
                }
                Text(L("To grant access, add the contents of .pub to ~/.ssh/authorized_keys for the remote user. Keep the private key on your Mac.", "Для доступа к серверу добавьте содержимое .pub в ~/.ssh/authorized_keys нужного пользователя на сервере. Приватный ключ оставьте на Mac.")).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.padding(30)
        }
        .sheet(item: $keyRequest, onDismiss: { revision += 1 }) { request in
            PassphraseSheet(path: request.path, forget: request.forget)
        }
        .sheet(isPresented: $pasteKey, onDismiss: { revision += 1 }) { PasteKeySheet { path in loadFingerprint(path) } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in revision += 1 }
        .onAppear {
            for p in ws.library.keys where fingerprints[p] == nil {
                loadFingerprint(p)
            }
        }
    }
}
struct ConfigImport: View {
    @EnvironmentObject var ws: Workspace
    @Environment(\.dismiss) var dismiss
    @State private var entries = [(alias: String, summary: String)]()
    @State private var selected = Set<String>()
    @State private var issue = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L("Import from SSH Config", "Импорт из SSH config")).font(.title2.bold())
            Text(L("Aliases from ~/.ssh/config, excluding wildcards and Include. OpenSSH reads the connection settings when you sign in.", "Имена из ~/.ssh/config без масок и Include. Настройки этих подключений OpenSSH прочитает при входе.")).foregroundStyle(.secondary)
            if entries.isEmpty {
                Text(issue.isEmpty ? L("No new aliases found.", "Новых имён не найдено.") : issue).padding(.vertical, 24)
            } else {
                List(entries, id: \.alias) { item in
                    Toggle(isOn: Binding(
                        get: { selected.contains(item.alias) },
                        set: { if $0 { selected.insert(item.alias) } else { selected.remove(item.alias) } }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.alias).fontWeight(.medium)
                            if !item.summary.isEmpty {
                                Text(item.summary).font(.caption.monospaced()).foregroundStyle(.secondary)
                            }
                        }
                    }
                }.frame(height: 235)
            }
            HStack {
                Button(L("Cancel", "Отмена")) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(L("Add (\(selected.count))", "Добавить (\(selected.count))")) {
                    for entry in entries where selected.contains(entry.alias) {
                        var h = Host(login: "")
                        h.address = entry.alias
                        ws.save(h)
                    }
                    dismiss()
                }.buttonStyle(Primary()).disabled(selected.isEmpty)
            }
        }.padding(24).frame(width: 510)
        .onAppear {
            let url = Keys.directory.appendingPathComponent("config")
            guard FileManager.default.fileExists(atPath: url.path) else {
                issue = L("Could not find ~/.ssh/config.", "Файл ~/.ssh/config не найден.")
                return
            }
            do {
                let text = try String(contentsOf: url, encoding: .utf8)
                entries = Host.configDetails(in: text).filter { item in
                    !ws.library.hosts.contains(where: { $0.address == item.alias })
                }
                selected = Set(entries.map(\.alias))
            } catch { issue = error.localizedDescription }
        }
    }
}
struct SnippetsSheet: View {
    @EnvironmentObject var ws: Workspace
    @Environment(\.dismiss) var dismiss
    @State private var title = ""
    @State private var command = ""
    @State private var autoRun = false
    @State private var editingID: UUID?
    var body: some View {
        let draft = Snippet(id: editingID ?? UUID(), title: title.clean, command: command, autoRun: autoRun)
        let issue = draft.editorIssue
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                BadgeIcon(icon: "text.insert")
                Text(L("Command Snippets", "Сниппеты команд")).font(.title2.bold())
            }
            Text(L("Right-click a server to run a saved snippet after reviewing it.", "Для запуска сниппета нажмите правой кнопкой на сервер и выберите «Мои команды»."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !ws.snippets.isEmpty {
                List {
                    ForEach(ws.snippets) { snippet in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(snippet.menuTitle).fontWeight(.semibold).lineLimit(1)
                                    if snippet.autoRun {
                                        Text(L("auto-run", "автозапуск")).font(.caption2).foregroundStyle(.orange)
                                    }
                                }
                                Text(String(snippet.command.prefix(160))).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            Button(L("Edit", "Изменить")) {
                                editingID = snippet.id
                                title = snippet.title
                                command = snippet.command
                                autoRun = snippet.autoRun
                            }.buttonStyle(.borderless)
                            Button(role: .destructive) { ws.removeSnippet(snippet) } label: {
                                Image(systemName: "trash")
                            }.buttonStyle(.borderless)
                        }
                    }
                }.frame(height: 180)
            } else {
                Text(L("Save commands you use often, such as docker ps, and insert them into any session with one click.", "Сохраните частые команды (например, просмотр логов или docker ps), чтобы вставлять их в любой сеанс одним кликом."))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                Text(editingID == nil ? L("New Snippet", "Новый сниппет") : L("Edit Snippet", "Редактировать сниппет")).font(.headline)
                TextField(L("Name", "Название"), text: $title).textFieldStyle(.roundedBorder)
                TextField(L("Command", "Команда"), text: $command).textFieldStyle(.roundedBorder).font(.system(.body, design: .monospaced))
                if let issue, (!draft.title.isEmpty && !command.isEmpty) || draft.sizeIssue != nil {
                    Text(issue).font(.caption).foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Toggle(L("Run immediately (send Return)", "Выполнить сразу (добавить Enter)"), isOn: $autoRun).toggleStyle(.checkbox)
            }
            HStack {
                if editingID != nil {
                    Button(L("Reset", "Сбросить")) { editingID = nil; title = ""; command = ""; autoRun = false }
                }
                Spacer()
                Button(L("Save", "Сохранить")) {
                    guard ws.saveSnippet(draft) else { return }
                    editingID = nil; title = ""; command = ""; autoRun = false
                }.disabled(issue != nil || ws.readOnly || ws.locked)
                Button(L("Done", "Готово")) { dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(Primary())
            }
        }.padding(24).frame(width: 520)
    }
}
private enum BackupMode: String, Identifiable {
    case save, restore
    var id: String { rawValue }
}
struct Preferences: View {
    @State private var showFeatures = false
    @State private var showSupport = false
    @State private var backup: BackupMode?
    @EnvironmentObject var ws: Workspace
    @Environment(\.dismiss) var dismiss
    @AppStorage("theme") var theme = "dark"
    @AppStorage("font") var font = 14.0
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L("Settings", "Настройки")).font(.title2.bold())
                Spacer()
                Button(L("Features…", "Возможности…"), systemImage: "switch.2") { showFeatures = true }
            }
            Picker(L("Language", "Язык"), selection: Binding(
                get: { LanguageSettings.shared.choice },
                set: { LanguageSettings.shared.choice = $0 }
            )) {
                Text(L("Follow macOS", "Как в macOS")).tag(LanguageChoice.system)
                Text(verbatim: "English").tag(LanguageChoice.english)
                Text(verbatim: "Русский").tag(LanguageChoice.russian)
            }.pickerStyle(.segmented)
            Picker(L("Appearance", "Интерфейс"), selection: $theme) {
                Text(L("System", "Системный")).tag("auto"); Text(L("Light", "Светлый")).tag("light"); Text(L("Dark", "Тёмный")).tag("dark")
            }.pickerStyle(.segmented)
            HStack {
                Text(L("Terminal font", "Шрифт терминала"))
                Slider(value: $font, in: 11...24, step: 1)
                Text("\(Int(font)) pt").monospacedDigit()
            }
            Text("❯ ssh user@host").font(.system(size: font, design: .monospaced)).foregroundStyle(Color.mintText)
                .padding().frame(maxWidth: .infinity, alignment: .leading).background(Color(nsColor: Session.ink), in: RoundedRectangle(cornerRadius: 10))
            Divider()
            Toggle(L("Show remote files on the right", "Показывать файлы сервера справа"), isOn: $ws.showRemoteFiles)
            Toggle(L("Follow the terminal directory", "Следовать за папкой терминала"), isOn: $ws.followRemoteFolder)
            Divider()
            Toggle(L("Lock with Touch ID or Mac password", "Блокировка через Touch ID или пароль Mac"), isOn: Binding(get: { ws.lockEnabled }, set: { ws.authenticate(enable: $0) }))
                .disabled(ws.authenticating)
            if ws.lockEnabled {
                Picker(L("When Mac is idle", "При бездействии Mac"), selection: $ws.idleMinutes) {
                    Text(L("Only at launch and when Mac locks", "Только при запуске и блокировке Mac")).tag(0)
                    ForEach([1,5,15,30], id: \.self) { Text(L("\($0) min", "\($0) мин")).tag($0) }
                }
            }
            if !ws.authMessage.isEmpty { Text(ws.authMessage).font(.caption).foregroundStyle(.secondary) }
            Divider()
            HStack {
                Label(L("Encrypted Backups", "Зашифрованные копии"), systemImage: "lock.doc").fontWeight(.semibold)
                Spacer()
                Button(L("Create…", "Создать…")) { backup = .save }.disabled(ws.readOnly)
                Button(L("Restore…", "Восстановить…")) { backup = .restore }.disabled(ws.readOnly)
            }
            HStack {
                Menu(L("Unencrypted JSON", "JSON без шифрования")) {
                    Button(L("Export Profiles and Snippets…", "Экспорт профилей и сниппетов…")) { ws.exportProfiles() }
                    Button(L("Import…", "Импорт…")) { ws.importProfiles() }.disabled(ws.readOnly)
                }.fixedSize()
                Spacer()
                if ws.readOnly {
                    Button(L("Reset Library…", "Сбросить базу…"), role: .destructive) { ws.resetCorruptedLibrary() }
                }
            }
            Divider()
            UpdateControls()
            HStack {
                Text("Harbor \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")   ·   SwiftTerm + OpenSSH").font(.caption).foregroundStyle(.secondary)
                Button { showSupport = true } label: {
                    Label(L("Support", "Поддержать"), systemImage: "heart.fill")
                        .foregroundStyle(Color(0xe95376))
                }.buttonStyle(.plain).help(SupportPage.title)
                Spacer()
                Button(L("Done", "Готово")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 510)
        .sheet(isPresented: $showSupport) { SupportPage() }
        .sheet(isPresented: $showFeatures) { FeatureSettings() }
        .sheet(item: $backup) { mode in BackupSheet(restore: mode == .restore) }
    }
}

struct SupportPage: View {
    static let destination = URL(string: "https://www.donationalerts.com/r/taptishka")!
    static var title: String { L("Support Harbor", "Поддержать Harbor") }
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing: 18) {
            ZStack(alignment: .leading) {
                Color.base
                HarborArt().accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 9) {
                    Image(systemName: "heart.fill").font(.system(size: 24)).foregroundStyle(Color(0xff7c96))
                    Text("Harbor").foregroundStyle(.white).font(.system(size: 30, weight: .bold, design: .rounded))
                }.padding(.leading, 25)
            }.frame(height: 164).clipShape(RoundedRectangle(cornerRadius: 16))
            Text(Self.title).font(.title.bold())
            Text(L("If Harbor makes your work easier, you can thank the developer with a voluntary donation. All features are available without donating.",
                   "Если Harbor помогает вам в работе, можно поблагодарить разработчика любой суммой. Все функции доступны и без пожертвований."))
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).lineSpacing(3)
            Link(destination: Self.destination) {
                HStack(spacing: 9) {
                    Image(systemName: "heart.fill")
                    Text(L("Donate via DonationAlerts", "Поддержать через DonationAlerts"))
                    Image(systemName: "arrow.up.right")
                }.frame(maxWidth: .infinity)
            }.buttonStyle(Primary()).help(Self.destination.absoluteString)
            Text(L("DonationAlerts opens in your browser. Harbor does not collect payment details.",
                   "DonationAlerts откроется в браузере. Harbor не собирает платёжные данные."))
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            Button(L("Done", "Готово")) { dismiss() }.keyboardShortcut(.cancelAction)
        }.padding(24).frame(width: 424)
    }
}
