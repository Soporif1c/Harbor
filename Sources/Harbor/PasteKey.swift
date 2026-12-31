import SwiftUI
import Darwin

struct PastedKey {
    let format: String
    private let bytes: Data
    let encrypted: Bool
    private static var invalid: Problem { Problem(L("Could not recognize the private key. Copy one complete OpenSSH or PEM key, including the first and last lines.", "Не удалось распознать приватный ключ. Скопируйте один ключ OpenSSH или PEM целиком, включая первую и последнюю строки.")) }

    init(_ raw: String) throws {
        guard raw.utf8.count <= 131072 else { throw Self.invalid }
        let text = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").clean
        let lines = text.components(separatedBy: "\n").map {
            $0.replacingOccurrences(of: #"[ \t]+\z"#, with: "", options: .regularExpression)
        }
        let types = ["OPENSSH ", "RSA ", "EC ", "DSA ", "ENCRYPTED ", ""]
        guard let kind = types.first(where: { lines.first == "-----BEGIN \($0)PRIVATE KEY-----" }),
              lines.last == "-----END \(kind)PRIVATE KEY-----", lines.count >= 3 else { throw Self.invalid }
        var body = lines.dropFirst().dropLast()
        let legacy = body.first == "Proc-Type: 4,ENCRYPTED"
        if legacy {
            guard body.count > 3, body.dropFirst().first?.matches(#"\ADEK-Info: [A-Z0-9-]+,[0-9a-fA-F]+\z"#) == true,
                  body.dropFirst(2).first == "" else { throw Self.invalid }
            body = body.dropFirst(3)
        }
        guard !body.contains(""), let decoded = Data(base64Encoded: body.joined()), decoded.count >= 48 else { throw Self.invalid }
        if kind == "OPENSSH " {
            guard decoded.starts(with: "openssh-key-v1\0".utf8), !legacy else { throw Self.invalid }
            encrypted = !decoded.dropFirst("openssh-key-v1\0".utf8.count).starts(with: [0,0,0,4] + Array("none".utf8))
            format = "OpenSSH"
        } else {
            guard legacy || decoded.first == 0x30 else { throw Self.invalid }
            encrypted = legacy || kind == "ENCRYPTED "
            format = "PEM"
        }
        bytes = Data((lines.joined(separator: "\n") + "\n").utf8)
    }

    var description: String {
        encrypted ? L("\(format) · passphrase checked at login", "\(format) · проверка пароля при подключении") : L("\(format) · text hidden", "\(format) · текст скрыт")
    }

    func save(name: String, directory: URL = Keys.directory) throws -> String {
        guard Keys.validNewKeyName(name) else {
            throw Problem(L("Use letters A–Z, digits, periods, hyphens or underscores. Omit the path and .pub extension.", "Укажите имя ключа латиницей без пути и расширения .pub. Допустимы цифры, точка, дефис и подчёркивание."))
        }
        var info = stat()
        guard mkdir(directory.path, 0o700) == 0 || errno == EEXIST,
              lstat(directory.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == getuid(), info.st_mode & 0o022 == 0 else {
            throw Problem(L("Use a personal ~/.ssh directory that is not a symlink or writable by other users.", "Нужна личная папка ~/.ssh без символьной ссылки и без права записи у других пользователей."))
        }
        let target = directory.appendingPathComponent(name).path
        let exists = Problem(L("This name is taken. Enter a different name or choose an existing key from the list.", "Имя уже занято. Укажите другое имя или выберите существующий ключ из списка."))
        for path in [target, target + ".pub"] {
            guard lstat(path, &info) != 0, errno == ENOENT else { throw exists }
        }
        let failure = Problem(L("Could not save the key in ~/.ssh. Check folder permissions and free space.", "Не удалось сохранить ключ в ~/.ssh. Проверьте права на папку и свободное место."))
        let tmp = directory.appendingPathComponent(".harbor-key-" + UUID().uuidString).path
        let fd = Darwin.open(tmp, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw failure }
        var committed = false
        defer {
            Darwin.close(fd)
            if !committed { unlink(tmp) }
        }
        guard fchmod(fd, 0o600) == 0 else { throw failure }
        try bytes.withUnsafeBytes { buf in
            var offset = 0
            while offset < buf.count {
                let n = Darwin.write(fd, buf.baseAddress!.advanced(by: offset), buf.count - offset)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw failure }
                offset += n
            }
        }
        guard fsync(fd) == 0 else { throw failure }
        try Keys.validate(tmp)
        // No passphrase or key material goes into arguments, stdout or a shell.
        if format == "OpenSSH" {
            guard Keys.fingerprintInfo(tmp) != nil else { throw Self.invalid }
        }
        if !encrypted {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen")
            process.arguments = ["-y", "-P", "", "-f", tmp]
            process.environment = ["PATH": "/usr/bin:/bin", "LC_ALL": "C", "SSH_ASKPASS_REQUIRE": "never"]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw Self.invalid }
        }
        guard renamex_np(tmp, target, UInt32(RENAME_EXCL)) == 0 else {
            if errno == EEXIST { throw exists }
            throw failure
        }
        committed = true
        return target
    }
}

struct PasteKeySheet: View {
    @EnvironmentObject private var ws: Workspace
    @Environment(\.dismiss) private var dismiss
    var onAdded: (String) -> Void
    @State private var key: PastedKey?
    @State private var remember = false
    @State private var savedPath: String?
    @State private var name = ""
    @State private var issue = ""
    @State private var clearClipboard = true
    @State private var change = -1
    @FocusState private var naming: Bool

    var body: some View {
        if let savedPath { PassphraseSheet(path: savedPath) }
        else { editor }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                BadgeIcon(icon: "key.fill")
                Text(L("Paste Private Key", "Вставить приватный ключ")).font(.title2.bold())
            }
            Text(L("Copy the entire key, including the BEGIN and END lines. Harbor hides its contents and saves it on this Mac with 0600 permissions.", "Скопируйте ключ целиком, включая строки BEGIN и END. Harbor скроет его содержимое и сохранит файл на этом Mac с правами 0600."))
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 12) {
                if let key {
                    Label(key.description, systemImage: "lock.fill").foregroundStyle(Color.accent)
                    HStack {
                        Text("~/.ssh/").monospaced()
                        TextField(L("Filename, e.g. work_vpn", "Имя файла, например work_vpn"), text: $name)
                            .textFieldStyle(.roundedBorder).focused($naming)
                            .onChange(of: name) { _, value in
                                if value.contains("-----BEGIN") || value.contains(where: \.isNewline) || value.count > 96 {
                                    name = ""
                                    issue = L("Enter a filename only.", "Здесь нужно только имя файла.")
                                }
                            }
                    }
                    if key.encrypted { RememberChoice(remember: $remember) }
                    Toggle(L("Clear clipboard after saving", "Очистить буфер обмена после сохранения"), isOn: $clearClipboard).toggleStyle(.checkbox)
                    Button(L("Paste Another Key", "Вставить другой ключ")) { paste() }
                } else {
                    Button(L("Paste from Clipboard", "Вставить из буфера обмена"), systemImage: "doc.on.clipboard") { paste() }
                        .keyboardShortcut("v", modifiers: .command).buttonStyle(Primary())
                    Text(L("OpenSSH and PEM supported", "Поддерживаются OpenSSH и PEM")).font(.caption).foregroundStyle(.secondary)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(16).card()
            if !issue.isEmpty { Text(issue).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            Text(L("The key will be available for all servers. Profiles store only its file path.", "Ключ появится в списке для всех серверов. В профилях хранится только путь к файлу."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(L("Cancel", "Отмена")) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(L("Save Key", "Сохранить ключ")) { save() }.buttonStyle(Primary()).keyboardShortcut(.defaultAction)
                    .disabled(key == nil || name.clean.isEmpty || ws.readOnly || ws.locked)
            }
        }.padding(24).frame(width: 520).onDisappear { key = nil }
    }

    private func paste() {
        key = nil
        remember = false
        issue = ""
        let board = NSPasteboard.general
        change = board.changeCount
        do {
            key = try PastedKey(board.string(forType: .string) ?? "")
            naming = true
        } catch { issue = error.localizedDescription }
    }

    private func save() {
        guard let key, !ws.locked, !ws.readOnly else { return }
        do {
            let path = try key.save(name: name.clean)
            ws.addKey(path)
            onAdded(path)
            let board = NSPasteboard.general
            if clearClipboard && board.changeCount == change { board.clearContents() }
            self.key = nil
            if remember && key.encrypted { savedPath = path } else { dismiss() }
        } catch { issue = error.localizedDescription }
    }
}
