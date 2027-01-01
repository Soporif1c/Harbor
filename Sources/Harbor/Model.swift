import SwiftUI
import Darwin
import LocalAuthentication
import AppKit
import UniformTypeIdentifiers

struct Problem: LocalizedError {
    var errorDescription: String?
    init(_ text: String) { errorDescription = text }
}
extension String {
    var clean: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var shortPath: String { (self as NSString).abbreviatingWithTildeInPath }
    var fileName: String { (self as NSString).lastPathComponent }
    func matches(_ pattern: String) -> Bool { range(of: pattern, options: .regularExpression) != nil }
}
enum TunnelKind: String, Codable, CaseIterable, Identifiable {
    case local, remote, dynamic
    var id: String { rawValue }
    var title: String {
        switch self {
        case .local: return L("Local (-L)", "Локальный (-L)")
        case .remote: return L("Remote (-R)", "Удалённый (-R)")
        case .dynamic: return "SOCKS5 (-D)"
        }
    }
    var shortLabel: String {
        switch self {
        case .local: return "-L"
        case .remote: return "-R"
        case .dynamic: return "SOCKS5"
        }
    }
}
struct Snippet: Codable, Identifiable, Equatable {
    var id = UUID()
    var title: String
    var command: String
    var autoRun: Bool = false

    static let titleLimit = 256
    static let commandLimit = 65_536

    var contentIssue: String? {
        if title.clean.isEmpty { return L("Enter a snippet name.", "Введите название сниппета.") }
        if command.isEmpty { return L("Enter a command.", "Введите команду.") }
        if title.utf8.contains(0) || command.utf8.contains(0) {
            return L("Remove the null character from the name or command before saving.", "В названии или команде есть нулевой символ. Удалите его перед сохранением.")
        }
        return nil
    }

    var sizeIssue: String? {
        if title.utf8.count > Self.titleLimit {
            return L("Shorten the name. It uses \(title.utf8.count) UTF-8 bytes. The limit is \(Self.titleLimit).", "Сократите название. В нём \(title.utf8.count) байт UTF-8, разрешено \(Self.titleLimit).")
        }
        if command.utf8.count > Self.commandLimit {
            return L("Shorten the command. It uses \(command.utf8.count) UTF-8 bytes. The limit is \(Self.commandLimit).", "Сократите команду. В ней \(command.utf8.count) байт UTF-8, разрешено \(Self.commandLimit).")
        }
        return nil
    }

    var editorIssue: String? { sizeIssue ?? contentIssue }

    var menuTitle: String {
        guard title.utf8.count > Self.titleLimit else { return title }
        return String(title.prefix(96)) + "…"
    }

    // Older versions accepted longer fields. Preserve their bytes on import and
    // re-export. Both file formats independently bound the entire payload.
    static func validateArchive(_ items: [Snippet]) throws {
        var ids = Set<UUID>()
        for (index, item) in items.enumerated() {
            if let issue = item.contentIssue { throw Problem(L("Snippet #\(index + 1). \(issue)", "Сниппет №\(index + 1). \(issue)")) }
            guard ids.insert(item.id).inserted else { throw Problem(L("Duplicate ID in snippet #\(index + 1).", "Повторяется идентификатор сниппета №\(index + 1).")) }
        }
    }
}
struct Host: Codable, Identifiable, Equatable {
    var id = UUID()
    var name = "", address = "", login = "", port = "", key = "", group = ""
    var favorite = false
    var icon: ProfileIcon?
    var localPort = "", target = "localhost", remotePort = ""
    var tunnelKind: TunnelKind = .local
    var jump = ""
    var forwardAgent = false
    var reconnect = true
    var monitoring = true

    enum CodingKeys: String, CodingKey {
        case id, name, address, login, port, key, group, favorite, icon
        case localPort, target, remotePort, tunnelKind, jump, forwardAgent, reconnect, monitoring
    }
    init(
        id: UUID = UUID(),
        name: String = "",
        address: String = "",
        login: String = "root",
        port: String = "",
        key: String = "",
        group: String = "",
        favorite: Bool = false,
        localPort: String = "",
        target: String = "localhost",
        remotePort: String = "",
        tunnelKind: TunnelKind = .local,
        jump: String = "",
        forwardAgent: Bool = false
    ) {
        self.id = id
        self.name = name
        self.address = address
        self.login = login
        self.port = port
        self.key = key
        self.group = group
        self.favorite = favorite
        self.localPort = localPort
        self.target = target
        self.remotePort = remotePort
        self.tunnelKind = tunnelKind
        self.jump = jump
        self.forwardAgent = forwardAgent
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        address = try c.decodeIfPresent(String.self, forKey: .address) ?? ""
        login = try c.decodeIfPresent(String.self, forKey: .login) ?? ""
        port = try c.decodeIfPresent(String.self, forKey: .port) ?? ""
        key = try c.decodeIfPresent(String.self, forKey: .key) ?? ""
        group = try c.decodeIfPresent(String.self, forKey: .group) ?? ""
        icon = try c.decodeIfPresent(ProfileIcon.self, forKey: .icon)
        favorite = try c.decodeIfPresent(Bool.self, forKey: .favorite) ?? false
        localPort = try c.decodeIfPresent(String.self, forKey: .localPort) ?? ""
        target = try c.decodeIfPresent(String.self, forKey: .target) ?? "localhost"
        remotePort = try c.decodeIfPresent(String.self, forKey: .remotePort) ?? ""
        tunnelKind = try c.decodeIfPresent(TunnelKind.self, forKey: .tunnelKind) ?? .local
        jump = try c.decodeIfPresent(String.self, forKey: .jump) ?? ""
        reconnect = try c.decodeIfPresent(Bool.self, forKey: .reconnect) ?? true
        monitoring = try c.decodeIfPresent(Bool.self, forKey: .monitoring) ?? true
        forwardAgent = try c.decodeIfPresent(Bool.self, forKey: .forwardAgent) ?? false
    }

    var title: String { name.isEmpty ? address : name }
    var endpoint: String {
        (login.isEmpty ? "" : login + "@") + (address.contains(":") ? "[\(address)]" : address) + (port.isEmpty ? "" : ":" + port)
    }
    var tunnelBadge: String? {
        guard !localPort.isEmpty else { return nil }
        switch tunnelKind {
        case .local: return "-L \(localPort) → \(remotePort)"
        case .remote: return "-R \(remotePort) → \(localPort)"
        case .dynamic: return "SOCKS5 :\(localPort)"
        }
    }
    static func validHost(_ s: String) -> Bool {
        guard !s.isEmpty, !s.utf8.contains(0) else { return false }
        if s.contains(":") {
            var ip = in6_addr()
            return inet_pton(AF_INET6, s, &ip) == 1
        }
        return s.count <= 253 && s.matches(#"\A[A-Za-z0-9_][A-Za-z0-9_.-]*\z"#)
    }
    static func validLogin(_ s: String) -> Bool {
        !s.utf8.contains(0) && s.matches(#"\A[A-Za-z0-9_][A-Za-z0-9_.+-]*\z"#)
    }
    static func validPort(_ s: String) -> Bool {
        !s.utf8.contains(0) && s.matches(#"\A[0-9]{1,5}\z"#) && (UInt16(s) ?? 0) > 0
    }
    private static func parseEndpoint(_ raw: String, error: Problem) throws -> (login: String, address: String, port: String) {
        var s = raw
        var login = "", address = "", port = ""
        if let at = s.firstIndex(of: "@") {
            login = String(s[..<at])
            guard !login.isEmpty, validLogin(login) else { throw error }
            s = String(s[s.index(after: at)...])
        }
        if s.hasPrefix("[") {
            guard let end = s.firstIndex(of: "]") else { throw error }
            address = String(s[..<end].dropFirst())
            let suffix = s[s.index(after: end)...]
            if !suffix.isEmpty {
                guard suffix.first == ":", suffix.count > 1 else { throw error }
                port = String(suffix.dropFirst())
                guard validPort(port) else { throw error }
            }
        } else if s.filter({ $0 == ":" }).count == 1, let sep = s.firstIndex(of: ":") {
            address = String(s[..<sep])
            port = String(s[s.index(after: sep)...])
            guard validPort(port) else { throw error }
        } else {
            address = s
        }
        guard validHost(address) else { throw error }
        return (login, address, port)
    }
    static func validJump(_ raw: String) -> Bool {
        let s = raw.clean
        guard !s.isEmpty, !s.utf8.contains(0), s.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              s.rangeOfCharacter(from: .controlCharacters) == nil else { return false }
        let hops = s.split(separator: ",", omittingEmptySubsequences: false)
        guard !hops.isEmpty else { return false }
        let dummy = Problem("bad jump")
        for hop in hops {
            let item = String(hop)
            guard !item.isEmpty, (try? parseEndpoint(item, error: dummy)) != nil else { return false }
        }
        return true
    }
    func validated() throws -> Self {
        var h = self
        h.name = name.clean
        h.address = address.clean
        h.login = login.clean
        h.group = group.clean
        h.port = port.clean
        h.key = key.clean
        h.localPort = localPort.clean
        h.remotePort = remotePort.clean
        h.target = target.clean.isEmpty ? "localhost" : target.clean
        h.jump = jump.clean
        guard Self.validHost(h.address) else { throw Problem(L("Enter an IP address, hostname or SSH config alias.", "Укажите IP, имя хоста или псевдоним из SSH config.")) }
        guard h.login.isEmpty || Self.validLogin(h.login) else { throw Problem(L("Check the username.", "Проверьте имя пользователя.")) }
        guard h.port.isEmpty || Self.validPort(h.port) else { throw Problem(L("The port must be between 1 and 65535.", "Порт должен быть от 1 до 65535.")) }
        if !h.key.isEmpty { try Keys.validate(h.key) }
        if !h.jump.isEmpty {
            guard Self.validJump(h.jump) else {
                throw Problem(L("Check the jump host (ProxyJump), for example user@bastion:22.", "Проверьте адрес бастиона (ProxyJump), например user@bastion:22."))
            }
        }
        switch h.tunnelKind {
        case .dynamic:
            if !h.localPort.isEmpty {
                guard Self.validPort(h.localPort) else { throw Problem(L("Check the local SOCKS5 port (1–65535).", "Проверьте локальный порт SOCKS5 (1–65535).")) }
            }
        case .local, .remote:
            if !h.localPort.isEmpty || !h.remotePort.isEmpty {
                guard Self.validPort(h.localPort), Self.validPort(h.remotePort), Self.validHost(h.target) else {
                    throw Problem(L("Check the tunnel address and both ports.", "Проверьте адрес и оба порта туннеля."))
                }
            }
        }
        return h
    }
    static func parse(_ raw: String) throws -> Self {
        var s = raw.clean
        let invalid = Problem(L("Enter user@host:2222 or an SSH config alias.", "Введите адрес в формате user@host:2222 или имя из SSH config."))
        guard !s.isEmpty, !s.utf8.contains(0) else { throw invalid }
        var h = Host(login: "")
        if s.hasPrefix("ssh://") {
            s = String(s.dropFirst(6))
            if s.hasSuffix("/") { s = String(s.dropLast()) }
            let ep = try parseEndpoint(s, error: invalid)
            h.login = ep.login.isEmpty ? "root" : ep.login
            h.address = ep.address
            h.port = ep.port
            return try h.validated()
        }
        if s.hasPrefix("ssh ") {
            let tokens = s.dropFirst(4).split(whereSeparator: { $0.isWhitespace }).map(String.init)
            var idx = 0
            var positional: String?
            while idx < tokens.count {
                let tok = tokens[idx]
                if tok == "-p" {
                    idx += 1
                    guard idx < tokens.count, validPort(tokens[idx]) else { throw invalid }
                    h.port = tokens[idx]
                } else if tok.hasPrefix("-p"), tok.count > 2 {
                    let value = String(tok.dropFirst(2))
                    guard validPort(value) else { throw invalid }
                    h.port = value
                } else if tok == "-l" {
                    idx += 1
                    guard idx < tokens.count, validLogin(tokens[idx]) else { throw invalid }
                    h.login = tokens[idx]
                } else if tok.hasPrefix("-l"), tok.count > 2 {
                    let value = String(tok.dropFirst(2))
                    guard validLogin(value) else { throw invalid }
                    h.login = value
                } else if tok.hasPrefix("-") {
                    throw Problem(L("Quick Connect only supports the -p and -l options.", "В быстром подключении поддерживаются только флаги -p и -l."))
                } else {
                    guard positional == nil else { throw invalid }
                    positional = tok
                }
                idx += 1
            }
            guard let target = positional else { throw invalid }
            let ep = try parseEndpoint(target, error: invalid)
            if h.login.isEmpty { h.login = ep.login.isEmpty ? "root" : ep.login }
            h.address = ep.address
            if h.port.isEmpty { h.port = ep.port }
            return try h.validated()
        }
        let ep = try parseEndpoint(s, error: invalid)
        h.login = ep.login.isEmpty ? "root" : ep.login
        h.address = ep.address
        h.port = ep.port
        return try h.validated()
    }
    func sshArgs(socket: String, retry: Bool = false, commandOnly: Bool = false, defaults: UserDefaults = .standard) -> [String] {
        var args = commandOnly
            ? ["-t", "-o", "ControlMaster=no", "-o", "ControlPath=none", "-o", "ClearAllForwardings=yes", "-o", "ForwardAgent=no"]
            : ["-M", "-S", socket, "-o", "ControlPersist=no"]
        args += ["-o", "ServerAliveInterval=30", "-o", "ServerAliveCountMax=3"]
        if retry {
            args += ["-o","BatchMode=yes","-o","StrictHostKeyChecking=yes","-o","ConnectTimeout=12","-o","ConnectionAttempts=1"]
        }
        if !login.isEmpty { args += ["-l", login] }
        if !port.isEmpty { args += ["-p", port] }
        if !jump.isEmpty { args += ["-J", jump] }
        if !commandOnly && forwardAgent { args += ["-o", "ForwardAgent=yes"] }
        if !key.isEmpty {
            if SSHKeychain.enabled(key, defaults: defaults) { args += ["-o", "UseKeychain=yes"] }
            args += ["-o", "IdentitiesOnly=yes", "-i", key]
        }
        if !commandOnly && !localPort.isEmpty {
            let dest = target.contains(":") ? "[\(target)]" : target
            switch tunnelKind {
            case .local:
                args += ["-o", "ExitOnForwardFailure=yes", "-L", "127.0.0.1:\(localPort):\(dest):\(remotePort)"]
            case .remote:
                args += ["-o", "ExitOnForwardFailure=yes", "-R", "127.0.0.1:\(remotePort):\(dest):\(localPort)"]
            case .dynamic:
                args += ["-o", "ExitOnForwardFailure=yes", "-D", "127.0.0.1:\(localPort)"]
            }
        }
        return args + ["--", address]
    }
    static func configDetails(in contents: String) -> [(alias: String, summary: String)] {
        struct Entry {
            var aliases: [String]
            var hostName = ""
            var user = ""
            var port = ""
        }
        var entries = [Entry]()
        var current: Entry?
        for line in contents.split(separator: "\n") {
            let stripped = line.prefix(while: { $0 != "#" })
            let parts = stripped.split(whereSeparator: { $0.isWhitespace || $0 == "=" })
            guard let directive = parts.first?.lowercased() else { continue }
            let values = parts.dropFirst().map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: "\"")) }
            switch directive {
            case "host":
                if let c = current { entries.append(c) }
                let valid = values.filter { validHost($0) }
                current = valid.isEmpty ? nil : Entry(aliases: valid)
            case "match":
                if let c = current { entries.append(c) }
                current = nil
            case "hostname":
                if current != nil, current!.hostName.isEmpty, let v = values.first { current!.hostName = v }
            case "user":
                if current != nil, current!.user.isEmpty, let v = values.first { current!.user = v }
            case "port":
                if current != nil, current!.port.isEmpty, let v = values.first { current!.port = v }
            default:
                break
            }
        }
        if let c = current { entries.append(c) }
        var seen = Set<String>()
        var result = [(alias: String, summary: String)]()
        for entry in entries {
            let ep = (entry.user.isEmpty ? "" : entry.user + "@") + entry.hostName + (entry.port.isEmpty ? "" : ":" + entry.port)
            for alias in entry.aliases where seen.insert(alias).inserted {
                result.append((alias: alias, summary: ep))
            }
        }
        return result
    }
    static func aliases(in contents: String) -> [String] {
        configDetails(in: contents).map(\.alias)
    }
}
enum Keys {
    static let directory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh")
    static func validKeyPathSyntax(_ path: String) -> Bool {
        path.hasPrefix("/") && path.utf8.count <= 4096 && !path.contains("%") && !path.contains("$")
            && !path.hasSuffix(".pub") && !path.utf8.contains(0)
            && path.rangeOfCharacter(from: .controlCharacters) == nil
    }
    static func validNewKeyName(_ name: String) -> Bool {
        let reserved = ["config", "authorized_keys", "authorized_keys2", "known_hosts", "known_hosts2", "rc", "environment"]
        return name.matches(#"\A[A-Za-z0-9_][A-Za-z0-9_.-]{0,95}\z"#)
            && !reserved.contains(name.lowercased())
            && !name.lowercased().hasSuffix(".pub")
    }
    static func readRegularFile(_ path: String, maxBytes: Int, missingMessage: String, tooLargeMessage: String) throws -> Data {
        guard path.hasPrefix("/"), !path.utf8.contains(0) else { throw Problem(missingMessage) }
        let fd = Darwin.open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw Problem(missingMessage) }
        defer { Darwin.close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { throw Problem(missingMessage) }
        guard info.st_size >= 0, info.st_size <= maxBytes else { throw Problem(tooLargeMessage) }
        let data = try readExact(fd: fd, limit: maxBytes + 1)
        guard data.count <= maxBytes else { throw Problem(tooLargeMessage) }
        return data
    }
    private static func readExact(fd: Int32, limit: Int) throws -> Data {
        var buffer = [UInt8](repeating: 0, count: min(max(limit, 1), 4096))
        var result = Data()
        while result.count < limit {
            let remaining = min(buffer.count, limit - result.count)
            let count = Darwin.read(fd, &buffer, remaining)
            if count > 0 {
                result.append(buffer, count: count)
            } else if count == 0 {
                break
            } else if errno == EINTR {
                continue
            } else if errno == EAGAIN || errno == EWOULDBLOCK {
                break
            } else {
                throw Problem(L("Could not read the key file.", "Не удалось прочитать файл ключа."))
            }
        }
        return result
    }
    private static func openRegular(_ path: String, missingMessage: String) throws -> (fd: Int32, info: stat) {
        let fd = Darwin.open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw Problem(missingMessage) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            Darwin.close(fd)
            throw Problem(missingMessage)
        }
        return (fd, info)
    }
    static func validate(_ path: String, offerFix: Bool = false) throws {
        guard validKeyPathSyntax(path)
        else { throw Problem(L("Choose an OpenSSH or PEM private key without the .pub extension.", "Выберите файл приватного ключа OpenSSH или PEM без расширения .pub.")) }
        let fd = Darwin.open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            if errno == ENOENT {
                throw Problem(L("Key file not found at \(path.shortPath). Select it again.", "Файл ключа не найден: \(path.shortPath). Выберите ключ заново."))
            }
            throw Problem(L("Choose an OpenSSH or PEM private key without the .pub extension.", "Выберите файл приватного ключа OpenSSH или PEM без расширения .pub."))
        }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            Darwin.close(fd)
            throw Problem(L("Choose an OpenSSH or PEM private key without the .pub extension.", "Выберите файл приватного ключа OpenSSH или PEM без расширения .pub."))
        }
        defer { Darwin.close(fd) }
        let headerBytes = try readExact(fd: fd, limit: 64)
        let header = String(decoding: headerBytes, as: UTF8.self)
        guard header.matches(#"\A-----BEGIN (OPENSSH |RSA |EC |DSA |ENCRYPTED )?PRIVATE KEY-----"#) else {
            throw Problem(L("Unknown key format. Choose an OpenSSH or PEM private key.", "Формат ключа не распознан. Нужен приватный ключ OpenSSH или PEM."))
        }
        if info.st_mode & 0o077 != 0 {
            guard offerFix, Thread.isMainThread, info.st_uid == getuid(), info.st_nlink == 1 else {
                throw Problem(L("Key permissions are too broad. Restrict access to the owner (chmod 600).", "У ключа слишком широкие права. Оставьте доступ только владельцу (chmod 600)."))
            }
            let alert = NSAlert()
            alert.messageText = L("Restrict key access?", "Ограничить доступ к ключу?")
            alert.informativeText = L("OpenSSH may reject this key. Remove group and other users’ access to ", "OpenSSH может отклонить ключ с такими правами. Убрать доступ для группы и остальных пользователей у файла ") + path.shortPath + "?"
            alert.addButton(withTitle: L("Cancel", "Отмена"))
            alert.addButton(withTitle: L("Restrict Access", "Ограничить доступ"))
            guard alert.runModal() == .alertSecondButtonReturn else { throw Problem(L("Permissions unchanged. The key was not added.", "Права не изменены. Ключ не добавлен.")) }
            guard fchmod(fd, info.st_mode & 0o700) == 0 else { throw Problem(L("Could not change key permissions.", "Не удалось изменить права ключа.")) }
        }
    }
    static func inspect(_ path: String) -> (exists: Bool, secure: Bool, hasPub: Bool) {
        var info = stat()
        guard stat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            return (false, false, false)
        }
        var pubInfo = stat()
        let hasPub = stat(path + ".pub", &pubInfo) == 0 && (pubInfo.st_mode & S_IFMT) == S_IFREG
        return (true, info.st_mode & 0o077 == 0, hasPub)
    }
    static func fixPermissions(_ path: String) throws {
        guard path.hasPrefix("/"), !path.utf8.contains(0) else { throw Problem(L("Invalid key path.", "Некорректный путь к ключу.")) }
        let (fd, info) = try openRegular(path, missingMessage: L("Key file not found.", "Файл ключа не найден."))
        defer { Darwin.close(fd) }
        guard info.st_uid == getuid(), info.st_nlink == 1 else {
            throw Problem(L("Can’t change permissions on a file owned by another user or with hard links.", "Нельзя изменить права: файл принадлежит другому пользователю или имеет жёсткие ссылки."))
        }
        guard fchmod(fd, info.st_mode & 0o700) == 0 else { throw Problem(L("Could not change key permissions.", "Не удалось изменить права ключа.")) }
    }
    static func hasPassphrase(_ path: String) throws -> Bool {
        let (fd, info) = try openRegular(path, missingMessage: L("Key unavailable.", "Ключ недоступен."))
        defer { Darwin.close(fd) }
        guard info.st_size > 0, info.st_size <= 131072 else { throw Problem(L("Check the key file size.", "Проверьте размер ключа.")) }
        let bytes = try readExact(fd: fd, limit: 131073)
        return try PastedKey(String(decoding: bytes, as: UTF8.self)).encrypted
    }
    static func choose() throws -> (path: String, remember: Bool)? {
        let p = NSOpenPanel()
        p.directoryURL = directory
        p.showsHiddenFiles = true
        p.prompt = L("Add Key", "Добавить ключ")
        p.message = L("Choose a private key. The file will stay in place.", "Выберите приватный ключ. Файл останется на месте.")
        let choice = NSButton(checkboxWithTitle: L("Remember Passphrase", "Запомнить кодовую фразу"), target: nil, action: nil)
        choice.sizeToFit()
        p.accessoryView = choice
        p.isAccessoryViewDisclosed = true
        guard p.runModal() == .OK, let url = p.url else { return nil }
        var path = url.path
        if path.hasSuffix(".pub") { path = String(path.dropLast(4)) }
        try validate(path, offerFix: true)
        return (path, choice.state == .on)
    }
    private static func fingerprint(_ url: URL) throws -> String {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen")
        task.arguments = ["-E", "sha256", "-l", "-f", url.path]
        task.standardInput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        let output = Pipe()
        task.standardOutput = output
        try task.run()
        let bytes = output.fileHandleForReading.readDataToEndOfFile()
        output.fileHandleForReading.closeFile()
        task.waitUntilExit()
        let fields = String(decoding: bytes, as: UTF8.self).split(separator: " ")
        guard task.terminationStatus == 0, fields.count >= 2, fields[1].hasPrefix("SHA256:") else {
            throw Problem(L("OpenSSH could not verify the key pair. Copy canceled. Check legacy PEM pairs separately.", "OpenSSH не смог сверить ключи. Копирование отменено. Для старого PEM проверьте пару отдельно."))
        }
        return String(fields[1])
    }
    static func fingerprintInfo(_ path: String) -> String? {
        guard validKeyPathSyntax(path) else { return nil }
        let pub = path + ".pub"
        var info = stat()
        let target: String
        if stat(pub, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG {
            target = pub
        } else if stat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG {
            target = path
        } else {
            return nil
        }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen")
        task.arguments = ["-E", "sha256", "-l", "-f", target]
        task.standardInput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        let output = Pipe()
        task.standardOutput = output
        guard (try? task.run()) != nil else { return nil }
        let bytes = output.fileHandleForReading.readDataToEndOfFile()
        output.fileHandleForReading.closeFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { return nil }
        let parts = String(decoding: bytes, as: UTF8.self).clean.split(separator: " ")
        guard parts.count >= 2, parts[1].hasPrefix("SHA256:") else { return nil }
        let algo = parts.last?.hasPrefix("(") == true ? " " + String(parts.last!) : ""
        return String(parts[1]) + algo
    }
    static func publicLine(_ path: String) throws -> String {
        try validate(path)
        let pubPath = path + ".pub"
        let (fd, _) = try openRegular(pubPath, missingMessage: L("Could not find \(path.fileName).pub next to the private key.", "Рядом с ключом не найден файл \(path.fileName).pub."))
        defer { Darwin.close(fd) }
        let data = try readExact(fd: fd, limit: 32769)
        let line = String(decoding: data, as: UTF8.self).clean
        let parts = line.split(separator: " ")
        guard line.utf8.count < 32768, parts.count >= 2, !line.contains(where: \.isNewline),
              ["ssh-", "ecdsa-", "sk-"].contains(where: { parts[0].hasPrefix($0) }),
              Data(base64Encoded: String(parts[1])) != nil else { throw Problem(L("Check the contents of the .pub file.", "Проверьте содержимое файла .pub.")) }
        let result = parts.prefix(2).joined(separator: " ")
        // ssh-keygen -l may use the adjacent .pub instead of the key itself.
        // Present an isolated reference without a sibling .pub. No private copy.
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("HarborVerify-" + UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: dir) }
        let privateRef = dir.appendingPathComponent("identity")
        let publicRef = dir.appendingPathComponent("candidate")
        try fm.createSymbolicLink(atPath: privateRef.path, withDestinationPath: path)
        try Data((result + "\n").utf8).write(to: publicRef, options: .withoutOverwriting)
        guard try fingerprint(privateRef) == fingerprint(publicRef) else {
            throw Problem(L("The .pub file doesn’t match the private key. Copy canceled.", "Файл .pub не соответствует выбранному приватному ключу. Копирование отменено."))
        }
        return result
    }
}
struct Library: Codable {
    var hosts = [Host]()
    var keys = [String]()
    var recent = [UUID]()
    var folders: [String]? = []
    var collapsed: Set<String>? = []
    var snippets: [Snippet]? = nil
    var folderIcons: [String: ProfileIcon]?

    func icon(for destination: Host?) -> ProfileIcon? {
        guard let id = destination?.id else { return nil }
        return hosts.first { $0.id == id }?.icon
    }

    mutating func setIcon(_ icon: ProfileIcon?, forHost id: UUID) {
        guard let index = hosts.firstIndex(where: { $0.id == id }) else { return }
        hosts[index].icon = icon
    }

    mutating func retainIconFolders() {
        guard let icons = folderIcons, !icons.isEmpty else { return }
        let existing = Set(folders ?? [])
        let missing = icons.keys.filter { !existing.contains($0) }
        if !missing.isEmpty { folders = (folders ?? []) + missing }
    }
    mutating func collectKeys() {
        var seen = Set<String>()
        keys = (keys + hosts.map(\.key)).filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}
struct ExportBundle: Codable {
    var version = 1
    var hosts = [Host]()
    var folders = [String]()
    var snippets = [Snippet]()
    var folderIcons: [String: ProfileIcon]?
    static let limit = 5 * 1024 * 1024
    static var tooLarge: String { L("JSON exceeds 5 MB. Use an encrypted backup.", "JSON превышает 5 МБ. Используйте зашифрованную резервную копию.") }

    func encoded() throws -> Data {
        try Snippet.validateArchive(snippets)
        try ProfileIcon.validate(hosts, folders: folders, icons: folderIcons)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(self)
        guard data.count <= Self.limit else { throw Problem(Self.tooLarge) }
        return data
    }

    static func read(_ url: URL) throws -> Self {
        let data = try Keys.readRegularFile(url.path, maxBytes: limit, missingMessage: L("Could not read the profiles file.", "Не удалось прочитать файл профилей."), tooLargeMessage: tooLarge)
        let bundle = try JSONDecoder().decode(Self.self, from: data)
        try Snippet.validateArchive(bundle.snippets)
        try ProfileIcon.validate(bundle.hosts, folders: bundle.folders, icons: bundle.folderIcons)
        return bundle
    }
}
enum Page: Hashable { case home, keys, tab(UUID) }
enum Panel: Identifiable {
    case hostIcon(UUID), folderIcon(String)
    case folder(String, String), host(Host), generate, config, settings, support, snippets, command(RemoteAction)
    var id: String {
        switch self {
        case .hostIcon(let id): return "hostIcon:\(id)"
        case .folderIcon(let path): return "folderIcon:\(path)"
        case .folder(let old, let parent): return "folder:\(old):\(parent)"
        case .host(let h): return "host:\(h.id.uuidString)"
        case .generate: return "generate"
        case .config: return "config"
        case .settings: return "settings"
        case .support: return "support"
        case .snippets: return "snippets"
        case .command(let action): return action.id.uuidString
        }
    }
}
@MainActor final class Workspace: ObservableObject {
    @Published var library = Library() {
        didSet {
            guard !readOnly else {
                error = L("Library damaged. Saving is disabled to preserve your original data.", "Хранилище повреждено. Изменения не сохраняются. Исходные данные оставлены без изменений.")
                return
            }
            if let data = try? JSONEncoder().encode(library) { defaults.set(data, forKey: "library.v1") }
        }
    }
    @Published var locked = false
    @Published var lockEnabled = false { didSet { defaults.set(lockEnabled, forKey: "lockEnabled") } }
    @Published var idleMinutes = 5 { didSet { defaults.set(idleMinutes, forKey: "idleMinutes") } }
    @Published var authenticating = false
    @Published var authMessage = ""
    var authContext: LAContext?
    var authToken = UUID()
    @Published var page = Page.home
    @Published var panel: Panel?
    @Published var tabs = [Session]()
    @Published var split: PanePair?
    @Published var error: String?
    @Published var selectedHostID: UUID?
    @Published var showRemoteFiles = true {
        didSet {
            defaults.set(showRemoteFiles, forKey: "showRemoteFiles")
            for tab in tabs where tab.host != nil {
                tab.dualFiles = false
                tab.showFiles = showRemoteFiles
            }
        }
    }
    @Published var followRemoteFolder = true {
        didSet {
            defaults.set(followRemoteFolder, forKey: "followRemoteFolder")
            for tab in tabs where tab.host != nil { tab.followTerminal = followRemoteFolder }
        }
    }
    @Published var sidebar = true
    @Published var closing: Session?
    @Published var query = ""
    @Published var quick = ""
    @Published var quickKey = ""
    @Published var broadcast = false
    var current: Session? { tabs.first { page == .tab($0.id) } }
    var liveTabCount: Int { tabs.filter { $0.live && $0.action == nil }.count }
    var snippets: [Snippet] { library.snippets ?? [] }
    let defaults: UserDefaults
    var didRestore = false
    @Published var features = Features() {
        didSet {
            defaults.set(try? JSONEncoder().encode(features), forKey: "features.v1")
            if !features.enabled(.restore) { defaults.removeObject(forKey: "layout.v1") }
        }
    }
    let launchRetry: (Session) -> Void
    private(set) var readOnly = false
    init(defaults: UserDefaults = .standard, launchRetry: @escaping (Session) -> Void = { $0.start() }) {
        self.launchRetry = launchRetry
        self.defaults = defaults
        if let data = defaults.data(forKey: "features.v1"),
           let value = try? JSONDecoder().decode(Features.self, from: data) { features = value }
        showRemoteFiles = defaults.object(forKey: "showRemoteFiles") as? Bool ?? true
        followRemoteFolder = defaults.object(forKey: "followRemoteFolder") as? Bool ?? true
        lockEnabled = defaults.bool(forKey: "lockEnabled")
        locked = lockEnabled
        if let n = defaults.object(forKey: "idleMinutes") as? Int, [0,1,5,15,30].contains(n) { idleMinutes = n }
        Self.cleanupEmptySocketDirs()
        let policy = "connectionDefaultsApplied"
        guard defaults.object(forKey: "library.v1") != nil else {
            defaults.set(true, forKey: policy)
            return
        }
        guard let data = defaults.data(forKey: "library.v1"),
              var value = try? JSONDecoder().decode(Library.self, from: data) else {
            readOnly = true
            error = L("Could not read the server list. Saving is disabled to preserve your original data.", "Не удалось прочитать список серверов. Запись отключена, чтобы сохранить исходные данные.")
            return
        }
        // Old local builds wrote false even when the user never touched these defaults.
        // Never repeat this migration on later edits or when importing a backup.
        let migrate = !defaults.bool(forKey: policy)
        let oldKeys = value.keys
        value.collectKeys()
        value.retainIconFolders()
        if migrate {
            for index in value.hosts.indices {
                value.hosts[index].monitoring = true
                value.hosts[index].reconnect = true
            }
        }
        library = value
        if (migrate || oldKeys != value.keys), let encoded = try? JSONEncoder().encode(value) {
            defaults.set(encoded, forKey: "library.v1")
            defaults.set(true, forKey: policy)
        }
    }
    private static func cleanupEmptySocketDirs() {
        // A live SSH process can still be authenticating with an empty socket directory.
        let fm = FileManager.default
        let uid = getuid()
        let now = time(nil)
        for root in ["/tmp", "/private/tmp"] {
            for name in (try? fm.contentsOfDirectory(atPath: root)) ?? []
            where name.matches(#"\Aharbor(-agent)?\.[A-Za-z0-9]{8}\z"#) {
                var st = stat()
                let full = root + "/" + name
                if lstat(full, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR, st.st_uid == uid,
                   now - st.st_mtimespec.tv_sec > 86400 { _ = rmdir(full) }
            }
        }
    }
    func addKey(_ path: String) {
        if !path.isEmpty, !library.keys.contains(path) { library.keys.append(path) }
    }
    func save(_ host: Host) {
        addKey(host.key)
        let oldGroup = library.hosts.first(where: { $0.id == host.id })?.group
        ensureFolder(host.group, expand: oldGroup != host.group)
        for tab in tabs where tab.host?.id == host.id {
            tab.customTitle = host.title
            tab.reconnectEnabled = host.reconnect
            tab.monitorEnabled = host.monitoring
            if !host.reconnect { tab.cancelRetry() }
        }
        if let i = library.hosts.firstIndex(where: { $0.id == host.id }) { library.hosts[i] = host }
        else { library.hosts.append(host) }
    }
    func remove(_ host: Host) {
        features.colors[host.id] = nil
        features.directories[host.id] = nil
        if selectedHostID == host.id { selectedHostID = nil }
        library.hosts.removeAll { $0.id == host.id }
        library.recent.removeAll { $0 == host.id }
    }
    func replaceLibrary(_ next: Library) {
        var updated = next
        updated.collectKeys()
        updated.retainIconFolders()
        library = updated
        let valid = Set(updated.hosts.map(\.id))
        features.prune(keeping: valid)
        if let selectedHostID, !valid.contains(selectedHostID) { self.selectedHostID = nil }
        query = ""
        if !updated.keys.contains(quickKey) { quickKey = "" }
        broadcast = false
    }
    @discardableResult
    func saveSnippet(_ snippet: Snippet) -> Bool {
        guard !readOnly, !locked else { return false }
        if let message = snippet.editorIssue { error = message; return false }
        var list = library.snippets ?? []
        if let i = list.firstIndex(where: { $0.id == snippet.id }) { list[i] = snippet }
        else { list.append(snippet) }
        library.snippets = list
        return true
    }
    func removeSnippet(_ snippet: Snippet) {
        var list = library.snippets ?? []
        list.removeAll { $0.id == snippet.id }
        library.snippets = list
    }
    func open(_ host: Host? = nil) {
        guard !locked else { return }
        do {
            let profile = try host?.validated()
            let session = try Session(profile.map { .ssh($0) } ?? .local)
            session.showFiles = profile != nil && showRemoteFiles
            session.followTerminal = followRemoteFolder
            bind(session)
            if broadcast { session.broadcastIncluded = false }
            tabs.append(session)
            page = .tab(session.id)
            if let h = profile, library.hosts.contains(where: { $0.id == h.id }) {
                library.recent.removeAll { $0 == h.id }
                library.recent.insert(h.id, at: 0)
            }
        } catch { self.error = error.localizedDescription }
    }
    func broadcastInput(from source: Session, data: ArraySlice<UInt8>) {
        guard !locked, broadcast, source.action == nil, source.live, source.broadcastIncluded, source.host == nil || source.ready else { return }
        let targets = tabs.filter { $0 !== source && $0.action == nil && $0.live && $0.broadcastIncluded && ($0.host == nil || $0.ready) }
        guard !targets.isEmpty else { return }
        for target in targets {
            // Writing directly to the PTY prevents a second user-input event.
            target.view.process.send(data: data)
        }
    }
    func refreshBroadcastState() {
        if broadcast && liveTabCount < 2 { broadcast = false }
    }
    func connect() {
        do {
            let raw = quick.clean
            var h = try Host.parse(raw)
            let explicitLogin = raw.contains("@") || raw.matches(#"(^|\s)-l(\s|\S)"#)
            if !explicitLogin {
                if library.hosts.contains(where: { $0.address == h.address && $0.login.isEmpty }) {
                    h.login = ""
                } else {
                    let configURL = Keys.directory.appendingPathComponent("config")
                    if let text = try? String(contentsOf: configURL, encoding: .utf8),
                       Host.configDetails(in: text).contains(where: { $0.alias == h.address && $0.summary.contains("@") }) {
                        h.login = ""
                    }
                }
            }
            h.key = quickKey
            open(h)
        } catch { self.error = error.localizedDescription }
    }
    func close(_ tab: Session, force: Bool = false) {
        if tab.live && !force { closing = tab; return }
        guard let i = tabs.firstIndex(where: { $0 === tab }) ?? (force ? tabs.firstIndex(where: { $0.id == tab.id }) : nil) else { return }
        let target = tabs[i]
        if split?.contains(target.id) == true { split = nil }
        target.stop()
        tabs.remove(at: i)
        refreshBroadcastState()
        if page == .tab(target.id) { page = tabs.isEmpty ? .home : .tab(tabs[min(i, tabs.count - 1)].id) }
    }
    func cycle(_ delta: Int) {
        guard !tabs.isEmpty else { return }
        let i = tabs.firstIndex(where: { .tab($0.id) == page }) ?? (delta > 0 ? -1 : 0)
        select(tabs[(i + delta + tabs.count) % tabs.count])
    }
    func exportProfiles() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Harbor-Profiles.json"
        panel.prompt = L("Export", "Экспортировать")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let bundle = ExportBundle(hosts: library.hosts, folders: library.paths, snippets: snippets, folderIcons: library.folderIcons)
            try bundle.encoded().write(to: url, options: .atomic)
        } catch { self.error = error.localizedDescription }
    }
    func importProfiles() {
        guard !readOnly else {
            error = L("Library damaged. Import is disabled to preserve your original data.", "Хранилище повреждено. Импорт отключён, чтобы не перезаписать исходные данные.")
            return
        }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.prompt = L("Import", "Импортировать")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try importProfiles(from: url) }
        catch { self.error = error.localizedDescription }
    }

    func importProfiles(from url: URL) throws {
        guard !locked, !readOnly else { throw Problem(L("Import is unavailable right now.", "Импорт сейчас недоступен.")) }
        // Validate the entire snippet list before touching any existing profiles.
        let bundle = try ExportBundle.read(url)
        var added = 0
        for folder in bundle.folders {
            if let normalized = try? Library.normalized(folder), !normalized.isEmpty {
                ensureFolder(normalized)
            }
        }
        for rawHost in bundle.hosts {
            var h = rawHost
            h.group = (try? Library.normalized(h.group)) ?? ""
            // Imported key paths might not exist on this Mac; drop invalid keys rather than failing whole import.
            if !h.key.isEmpty, (try? Keys.validate(h.key)) == nil { h.key = "" }
            guard let valid = try? h.validated() else { continue }
            let duplicate = library.hosts.contains {
                $0.id == valid.id || ($0.address == valid.address && $0.port == valid.port && $0.login == valid.login && $0.group == valid.group)
            }
            if !duplicate {
                save(valid)
                added += 1
            }
        }
        if let icons = bundle.folderIcons {
            let paths = Set(library.paths)
            var mergedIcons = library.folderIcons ?? [:]
            for (path, icon) in icons where paths.contains(path) && mergedIcons[path] == nil {
                mergedIcons[path] = icon
            }
            library.folderIcons = mergedIcons
            library.retainIconFolders()
        }
        struct Content: Hashable {
            let title: String
            let command: String
            let autoRun: Bool
            init(_ item: Snippet) {
                title = item.title
                command = item.command
                autoRun = item.autoRun
            }
        }
        var merged = snippets
        var ids = Set(merged.map(\.id))
        var seen = Set(merged.map(Content.init))
        for var item in bundle.snippets {
            guard seen.insert(Content(item)).inserted else { continue }
            // A changed command from a prior export must not replace the local edit.
            if ids.contains(item.id) { item.id = UUID() }
            ids.insert(item.id)
            merged.append(item)
        }
        if merged.count != snippets.count { library.snippets = merged }
        else if added == 0 && bundle.folders.isEmpty {
            error = L("No new profiles found in this file.", "Новых профилей в файле не найдено.")
        }
    }
    func resetCorruptedLibrary() {
        guard readOnly else { return }
        let alert = NSAlert()
        alert.messageText = L("Reset the damaged library?", "Сбросить повреждённое хранилище?")
        alert.informativeText = L("This will replace the unreadable server list with an empty one.", "Текущий нечитаемый список серверов будет заменён пустым.")
        alert.addButton(withTitle: L("Cancel", "Отмена"))
        alert.addButton(withTitle: L("Reset", "Сбросить"))
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        readOnly = false
        defaults.removeObject(forKey: "library.v1")
        replaceLibrary(Library())
    }
}
