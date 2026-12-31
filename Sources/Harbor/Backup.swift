import SwiftUI
import CryptoKit
import CommonCrypto
import Security

// HBRB1 fixes the entire format: 16-byte salt, PBKDF2-HMAC-SHA256 with
// 600000 rounds, AES-256-GCM combined nonce/ciphertext/tag. Authenticate the header.
enum Backup {
    static let magic = Data("HBRB1".utf8)
    static let limit = 8 * 1024 * 1024
    static let overhead = magic.count + 16 + 12 + 16
    static var invalid: Problem { Problem(L("Incorrect password or damaged backup.", "Неверный пароль или файл резервной копии повреждён.")) }
    private static func derive(_ password: String, salt: Data) throws -> SymmetricKey {
        guard !password.isEmpty, password.utf8.count <= 4096, !password.utf8.contains(0) else { throw Problem(L("Check the password length.", "Проверьте длину пароля.")) }
        var result = [UInt8](repeating: 0, count: 32)
        defer { result.withUnsafeMutableBytes { _ = memset_s($0.baseAddress!, $0.count, 0, $0.count) } }
        let status = password.withCString { ptr in
            salt.withUnsafeBytes { bytes in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), ptr, password.utf8.count,
                                     bytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                     CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600_000, &result, 32)
            }
        }
        guard status == kCCSuccess else { throw Problem(L("Could not process the password.", "Не удалось обработать пароль.")) }
        return SymmetricKey(data: result)
    }
    static func seal(_ library: Library, password: String) throws -> Data {
        guard password.clean.count >= 12 else { throw Problem(L("Use at least 12 characters for the password.", "Задайте пароль длиной от 12 символов.")) }
        try validate(library)
        let plain = try JSONEncoder().encode(library)
        guard plain.count <= limit else { throw Problem(L("The library exceeds 8 MB.", "Размер библиотеки превышает 8 МБ.")) }
        var random = [UInt8](repeating: 0, count: 16)
        guard SecRandomCopyBytes(kSecRandomDefault, 16, &random) == errSecSuccess else {
            throw Problem(L("The system random number generator failed.", "Ошибка системного генератора случайных данных."))
        }
        let salt = Data(random), header = magic + salt
        guard let box = try AES.GCM.seal(plain, using: derive(password, salt: salt), authenticating: header).combined else {
            throw Problem(L("Could not create the backup.", "Не удалось создать копию."))
        }
        return header + box
    }
    static func open(_ file: Data, password: String) throws -> Library {
        guard file.count > overhead, file.count <= limit + overhead, file.starts(with: magic) else { throw invalid }
        let header = file.prefix(magic.count + 16)
        let key = try derive(password, salt: Data(header.suffix(16)))
        let plain: Data
        do {
            let box = try AES.GCM.SealedBox(combined: file.dropFirst(header.count))
            plain = try AES.GCM.open(box, using: key, authenticating: header)
        } catch { throw invalid }
        let result = try JSONDecoder().decode(Library.self, from: plain)
        try validate(result)
        return result
    }

    // Enforce the same invariants before writing a backup and after opening it.
    private static func validate(_ result: Library) throws {
        try Snippet.validateArchive(result.snippets ?? [])
        guard Set(result.hosts.map(\.id)).count == result.hosts.count,
              Set(result.keys).count == result.keys.count else { throw Problem(L("The library contains a duplicate server ID or key path.", "В библиотеке повторяется сервер или путь к ключу.")) }
        for path in (result.folders ?? []) + Array(result.collapsed ?? []) + result.hosts.map(\.group) {
            guard path.utf8.count <= 4096, try Library.normalized(path) == path else { throw Problem(L("Check the server folder paths.", "Проверьте пути к папкам серверов.")) }
        }
        for keyPath in result.keys {
            guard Keys.validKeyPathSyntax(keyPath) else { throw Problem(L("Invalid SSH key path.", "Некорректный путь к ключу SSH.")) }
        }
        for host in result.hosts {
            guard host.key.isEmpty || Keys.validKeyPathSyntax(host.key) else { throw Problem(L("Invalid SSH key path in a server profile.", "Некорректный путь к ключу SSH в профиле сервера.")) }
            var copy = host
            copy.key = "" // Keep references even when restoring on a different Mac.
            _ = try copy.validated()
        }
    }
    static func read(_ url: URL, password: String) throws -> Library {
        let data = try Keys.readRegularFile(url.path, maxBytes: limit + overhead, missingMessage: invalid.errorDescription!, tooLargeMessage: invalid.errorDescription!)
        return try open(data, password: password)
    }
}

struct BackupSheet: View {
    @EnvironmentObject var ws: Workspace
    @Environment(\.dismiss) var dismiss
    var restore: Bool
    @State private var password = ""
    @State private var confirmation = ""
    @State private var working = false
    @State private var preview: Library?
    @State private var message = ""
    @State private var task: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                BadgeIcon(icon: restore ? "arrow.counterclockwise" : "lock.doc")
                Text(restore ? L("Restore from Backup", "Восстановление из копии") : L("Encrypted Backup", "Зашифрованная копия")).font(.title2.bold())
            }
            if let preview {
                Text(L("Servers: \(preview.hosts.count) · Folders: \(preview.paths.count) · Snippets: \(preview.snippets?.count ?? 0)", "Серверов — \(preview.hosts.count), папок — \(preview.paths.count), сниппетов — \(preview.snippets?.count ?? 0)."))
                if preview.snippets?.contains(where: { $0.sizeIssue != nil }) == true {
                    Text(L("Long snippets will be restored in full. If you edit them later, the current size limits will apply.", "В копии есть длинные сниппеты. Они восстановятся целиком. При редактировании нужно будет уложиться в текущие лимиты."))
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Text(L("This will replace your library. Open sessions will keep running. Only restore backups you trust.", "Этот список заменит текущую библиотеку. Открытые сеансы продолжат работу. Восстанавливайте только собственные копии.")).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button(L("Cancel", "Отмена")) { dismiss() }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button(L("Replace Library", "Заменить библиотеку"), role: .destructive) {
                        guard !ws.locked, !ws.readOnly else { return }
                        var restored = preview
                        restored.collectKeys()
                        ws.library = restored
                        ws.query = ""; ws.quickKey = ""; ws.broadcast = false
                        dismiss()
                    }
                }
            } else {
                Text(L("Includes profiles, folders, favorites, snippets and key paths. Private key files and Keychain passwords stay on this Mac.", "В копию входят профили, папки, избранное, сниппеты и пути к ключам. Приватные ключи и пароли из Связки ключей остаются на Mac.")).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                SecureField(restore ? L("Backup password", "Пароль копии") : L("Password (at least 12 characters)", "Пароль от 12 символов"), text: $password)
                if !restore {
                    SecureField(L("Confirm password", "Повторите пароль"), text: $confirmation)
                    Text(L("Keep this password safe. You’ll need it to restore your backup.", "Сохраните пароль в надёжном месте. Без него восстановить копию нельзя.")).font(.callout).foregroundStyle(.secondary)
                }
                if !message.isEmpty { Text(message).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
                HStack {
                    Button(L("Cancel", "Отмена")) { dismiss() }.keyboardShortcut(.cancelAction)
                    Spacer()
                    if working { ProgressView().controlSize(.small) }
                    Button(restore ? L("Choose Backup…", "Выбрать копию…") : L("Save…", "Сохранить…")) { choose() }
                        .buttonStyle(Primary()).keyboardShortcut(.defaultAction)
                        .disabled(password.isEmpty || (!restore && (password.clean.count < 12 || password != confirmation)))
                }
            }
        }.textFieldStyle(.roundedBorder).padding(24).frame(width: 470)
        .disabled(working).interactiveDismissDisabled(working)
        .onDisappear { task?.cancel(); password = ""; confirmation = ""; preview = nil }
    }
    private func choose() {
        let picker: NSSavePanel = restore ? NSOpenPanel() : NSSavePanel()
        if !restore { picker.nameFieldStringValue = "Harbor-" + Date.now.formatted(.iso8601.year().month().day()) + ".harbor" }
        guard picker.runModal() == .OK, let url = picker.url, !ws.locked else { return }
        let code = password, library = ws.library, reading = restore
        working = true
        message = ""
        task = Task { @MainActor in
            defer { working = false }
            do {
                let restored = try await Task.detached(priority: .userInitiated) { () throws -> Library? in
                    if reading { return try Backup.read(url, password: code) }
                    try Backup.seal(library, password: code).write(to: url, options: .atomic)
                    return nil
                }.value
                guard !Task.isCancelled, !ws.locked else { return }
                if let restored { preview = restored }
                else { dismiss() }
            } catch { message = error.localizedDescription }
        }
    }
}
