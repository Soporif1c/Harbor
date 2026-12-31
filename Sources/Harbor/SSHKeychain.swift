import SwiftUI
import CryptoKit
import Darwin

// Only an opt-in tied to this file on this Mac is kept in preferences.
// Neither the opt-in nor the passphrase is part of the portable Library.
enum SSHKeychain {
    enum Status: Equatable { case plain, missing, saved }
    private static var unavailable: Problem { Problem(L("Could not access Keychain. Unlock your Mac and try again.", "Не удалось проверить Связку ключей. Разблокируйте Mac и повторите попытку.")) }

    private static func preference(_ path: String) -> String {
        "ssh.keychain." + Data(SHA256.hash(data: Data(path.utf8))).base64EncodedString()
    }

    private static func identity(_ path: String) -> String? {
        var st = stat()
        guard path.hasPrefix("/"), stat(path, &st) == 0, st.st_mode & S_IFMT == S_IFREG,
              st.st_mode & 0o077 == 0, st.st_uid == getuid() else { return nil }
        return "\(st.st_dev).\(st.st_ino).\(st.st_size).\(st.st_mtimespec.tv_sec).\(st.st_mtimespec.tv_nsec)"
    }

    static func enabled(_ path: String, defaults: UserDefaults = .standard) -> Bool {
        guard let token = defaults.string(forKey: preference(path)), !path.isEmpty else { return false }
        return identity(path) == token
    }

    static func sharedByHarbor(_ path: String, defaults: UserDefaults = .standard) -> Bool {
        guard let id = identity(path) else { return false }
        return defaults.string(forKey: preference(path) + ".agent") == id
    }

    private static func check(_ path: String) throws -> String {
        try Keys.validate(path)
        guard let id = identity(path) else { throw Problem(L("Select a private key with 0600 permissions.", "Выберите личный ключ с правами 0600.")) }
        return id
    }

    // One fixed executable, one filename. A fresh agent has no cached keys and exits
    // with ssh-add. Only an explicit user action can affect the shared agent.
    private static func run(_ path: String, phrase: String = "", remove: Bool = false,
                            shared: Bool = false) throws -> Bool {
        guard phrase.utf8.count <= 1023, !phrase.utf8.contains(0), !phrase.contains(where: \.isNewline)
        else { throw Problem(L("Use a single-line passphrase of up to 1023 bytes.", "Кодовая фраза должна быть одной строкой до 1023 байт.")) }
        var args = ["-q", "-k"]
        if remove { args.append("-d") }
        if !shared || !remove { args.append("--apple-use-keychain") }
        args.append(path)
        let envMap: [String: String]
        let executable: String
        let argv: [String]
        var folder: String?
        defer {
            if let folder {
                try? FileManager.default.removeItem(atPath: folder)
            }
        }
        if shared {
            guard let socket = ProcessInfo.processInfo.environment["SSH_AUTH_SOCK"], !socket.isEmpty else {
                throw Problem(L("The shared ssh-agent is unavailable.", "Общий ssh-agent недоступен."))
            }
            executable = "/usr/bin/ssh-add"
            argv = [executable] + args
            envMap = ["PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory(), "LC_ALL": "C", "SSH_ASKPASS_REQUIRE": "never", "SSH_AUTH_SOCK": socket]
        } else {
            var name = Array("/private/tmp/harbor-agent.XXXXXXXX".utf8CString)
            guard mkdtemp(&name) != nil else { throw unavailable }
            let dir = String(cString: name)
            folder = dir
            executable = "/usr/bin/ssh-agent"
            argv = [executable, "-a", dir + "/agent", "/usr/bin/ssh-add"] + args
            envMap = ["PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory(), "LC_ALL": "C", "SSH_ASKPASS_REQUIRE": "never"]
        }

        // Detach from any controlling /dev/tty so OpenSSH ssh-add always reads stdin instead of hanging on /dev/tty.
        var inPipe: [Int32] = [-1, -1]
        var errPipe: [Int32] = [-1, -1]
        guard pipe(&inPipe) == 0 else { throw unavailable }
        guard pipe(&errPipe) == 0 else {
            Darwin.close(inPipe[0])
            Darwin.close(inPipe[1])
            throw unavailable
        }
        for fd in inPipe + errPipe {
            _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        }
        _ = fcntl(inPipe[1], F_SETNOSIGPIPE, 1)

        var inReadOpen = true
        var inWriteOpen = true
        var errReadOpen = true
        var errWriteOpen = true
        defer {
            if inReadOpen { Darwin.close(inPipe[0]) }
            if inWriteOpen { Darwin.close(inPipe[1]) }
            if errReadOpen { Darwin.close(errPipe[0]) }
            if errWriteOpen { Darwin.close(errPipe[1]) }
        }

        // Supply exactly one answer over stdin (<= 1024 bytes fits easily in the kernel pipe buffer).
        // Closing inPipe[1] sends EOF so OpenSSH cannot prompt repeatedly.
        if !phrase.isEmpty {
            var data = Data(phrase.utf8)
            data.append(10)
            defer { data.resetBytes(in: data.indices) }
            try data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                var offset = 0
                while offset < raw.count {
                    let n = Darwin.write(inPipe[1], base.advanced(by: offset), raw.count - offset)
                    if n < 0 && errno == EINTR { continue }
                    guard n > 0 else { throw unavailable }
                    offset += n
                }
            }
        }
        Darwin.close(inPipe[1])
        inWriteOpen = false

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, inPipe[0], STDIN_FILENO)
        posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, errPipe[1], STDERR_FILENO)

        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))

        let cArgs = argv.map { strdup($0) } + [nil]
        let cEnv = envMap.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            cArgs.forEach { if let p = $0 { free(p) } }
            cEnv.forEach { if let p = $0 { free(p) } }
        }

        var pid: pid_t = 0
        guard posix_spawn(&pid, executable, &actions, &attr, cArgs, cEnv) == 0, pid > 0 else {
            throw unavailable
        }
        Darwin.close(inPipe[0])
        inReadOpen = false
        Darwin.close(errPipe[1])
        errWriteOpen = false

        let deadline = ProcessInfo.processInfo.systemUptime + 15
        var errData = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        var status: Int32 = 0
        var exited = false

        while ProcessInfo.processInfo.systemUptime < deadline {
            if errReadOpen {
                var fd = pollfd(fd: errPipe[0], events: Int16(POLLIN), revents: 0)
                let ready = poll(&fd, 1, 50)
                if ready > 0 && fd.revents & Int16(POLLIN) != 0 {
                    let count = Darwin.read(errPipe[0], &buffer, buffer.count)
                    if count > 0 {
                        if errData.count < 8192 {
                            let take = min(count, 8192 - errData.count)
                            errData.append(buffer, count: take)
                        }
                    } else if count == 0 {
                        Darwin.close(errPipe[0])
                        errReadOpen = false
                    }
                } else if ready > 0 && fd.revents & Int16(POLLHUP | POLLERR | POLLNVAL) != 0 {
                    Darwin.close(errPipe[0])
                    errReadOpen = false
                }
            } else {
                usleep(20_000)
            }

            let reaped = waitpid(pid, &status, WNOHANG)
            if reaped == pid {
                exited = true
                break
            }
            if reaped == -1 && errno != EINTR {
                break
            }
        }

        if !exited {
            kill(-pid, SIGTERM)
            var reaped = false
            for _ in 0..<4 {
                let r = waitpid(pid, &status, WNOHANG)
                if r == pid || (r == -1 && errno == ECHILD) { reaped = true; break }
                usleep(50_000)
            }
            if !reaped {
                kill(-pid, SIGKILL)
                var r: pid_t
                repeat { r = waitpid(pid, &status, 0) } while r == -1 && errno == EINTR
            }
            throw unavailable
        }

        // Drain any remaining stderr bytes quickly after exit.
        if errReadOpen {
            while errData.count < 8192 {
                var fd = pollfd(fd: errPipe[0], events: Int16(POLLIN), revents: 0)
                guard poll(&fd, 1, 10) > 0, fd.revents & Int16(POLLIN) != 0 else { break }
                let count = Darwin.read(errPipe[0], &buffer, min(buffer.count, 8192 - errData.count))
                if count <= 0 { break }
                errData.append(buffer, count: count)
            }
            Darwin.close(errPipe[0])
            errReadOpen = false
        }

        guard (status & 0x7f) == 0 else { throw unavailable }
        let exitCode = (status >> 8) & 0xff
        if exitCode == 0 { return true }
        // -d can report 1 when the item was removed but the fresh agent was empty.
        // Confirm by trying a new non-interactive load, never by exit code alone.
        if exitCode == 1 && remove { return false }
        if exitCode == 1 && errData.range(of: Data("Enter passphrase".utf8)) != nil { return false }
        throw unavailable
    }

    static func status(_ path: String) throws -> Status {
        _ = try check(path)
        guard try Keys.hasPassphrase(path) else { return .plain }
        return try run(path) ? .saved : .missing
    }

    static func remember(_ path: String, phrase: String, addToAgent: Bool = false,
                         defaults: UserDefaults = .standard) throws {
        let id = try check(path)
        guard try Keys.hasPassphrase(path) else {
            if addToAgent {
                guard try run(path, shared: true) else { throw unavailable }
                return
            }
            throw Problem(L("This key does not require a passphrase.", "Этот ключ не требует кодовой фразы."))
        }
        guard try run(path, phrase: phrase) else {
            throw Problem(L("Incorrect passphrase. Check the keyboard layout and try again.", "Кодовая фраза не подошла. Проверьте раскладку и повторите ввод."))
        }
        guard try run(path), identity(path) == id else { throw unavailable }
        defaults.set(id, forKey: preference(path))
        if addToAgent {
            guard (try? run(path, shared: true)) == true else {
                throw Problem(L("Passphrase saved. Could not add the key to the shared ssh-agent.", "Фраза сохранена. Добавить ключ в общий ssh-agent не удалось."))
            }
            defaults.set(id, forKey: preference(path) + ".agent")
        }
    }

    static func forget(_ path: String, removeFromAgent: Bool = false,
                       defaults: UserDefaults = .standard) throws {
        let id = try check(path)
        guard try Keys.hasPassphrase(path) else { throw Problem(L("This key has no passphrase.", "Ключ без кодовой фразы.")) }
        _ = try run(path, remove: true)
        guard try !run(path), identity(path) == id else { throw unavailable }
        defaults.removeObject(forKey: preference(path))
        defaults.removeObject(forKey: preference(path) + ".agent")
        if removeFromAgent {
            // ssh-add -d may prefer the adjacent .pub. Never remove an unrelated key.
            if Keys.inspect(path).hasPub, (try? Keys.publicLine(path)) == nil {
                throw Problem(L("Passphrase removed. Could not verify .pub. The shared agent was left unchanged.", "Фраза забыта. Не удалось сверить .pub, общий агент оставлен без изменений."))
            }
            guard (try? run(path, remove: true, shared: true)) == true else {
                throw Problem(L("Passphrase removed. The shared agent did not have this key or could not unload it.", "Фраза забыта. В общем агенте ключ отсутствует или его не удалось выгрузить."))
            }
        }
    }
}

struct RememberChoice: View {
    @Binding var remember: Bool
    var body: some View {
        Toggle(L("Remember Passphrase", "Запомнить кодовую фразу"), isOn: $remember)
            .toggleStyle(.checkbox)
            .help(L("Save to macOS Keychain for sign-in and reconnection", "Сохранить в Связке ключей macOS для подключения и повторного входа"))
    }
}

struct KeyRequest: Identifiable {
    let path: String
    var forget = false
    var id: String { path }
}

struct PassphraseSheet: View {
    @EnvironmentObject private var ws: Workspace
    @Environment(\.dismiss) private var dismiss
    let path: String
    var forget = false
    @State private var phrase = ""
    @State private var state: SSHKeychain.Status?
    @State private var busy = false
    @State private var issue = ""
    @State private var shared = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                BadgeIcon(icon: forget ? "lock.open" : "lock.shield")
                VStack(alignment: .leading, spacing: 4) {
                    Text(forget ? L("Forget passphrase?", "Забыть кодовую фразу?") : L("Remember Passphrase", "Запомнить кодовую фразу")).font(.title2.bold())
                    Text(path.shortPath).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle)
                }
            }
            if forget {
                Text(L("This removes the OpenSSH entry for this file from macOS Keychain. Other apps using the entry will be affected. The key file and active connections will remain.", "Запись OpenSSH для этого файла будет удалена из Связки ключей macOS. Это затронет и другие приложения, использующие эту запись. Файл ключа и открытые подключения сохранятся."))
            } else if state == .plain {
                Text(L("This key has no passphrase. You can use it right away.", "Этот ключ без кодовой фразы. Его можно использовать сразу."))
            } else if state == .saved {
                if SSHKeychain.enabled(path) {
                    Label(L("Passphrase saved. Automatic sign-in is enabled.", "Кодовая фраза сохранена. Автоматический вход включён."), systemImage: "checkmark.shield.fill").foregroundStyle(.green)
                } else {
                    Text(L("This passphrase is already in Keychain. Allow Harbor to use it for connections, including after a restart?", "Фраза уже есть в Связке ключей. Разрешить Harbor использовать её при подключении и после перезапуска Mac?"))
                }
            } else if state == .missing {
                Text(L("Enter the private key passphrase. OpenSSH will verify it and save it in Keychain on this Mac.", "Введите фразу от приватного ключа. OpenSSH проверит её и сохранит в Связке ключей этого Mac."))
                SecureField(L("Passphrase", "Кодовая фраза"), text: $phrase).textFieldStyle(.roundedBorder).focused($focused).disabled(busy)
            } else if issue.isEmpty {
                ProgressView(L("Checking key…", "Проверяю ключ…")).controlSize(.small)
            }
            if forget || state != nil {
                Toggle(forget ? L("Also remove from shared ssh-agent", "Также выгрузить из общего ssh-agent") : L("Also add to shared ssh-agent", "Также добавить в общий ssh-agent"), isOn: $shared)
                    .toggleStyle(.checkbox).disabled(busy)
            }
            if !issue.isEmpty { Text(issue).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Button(busy ? L("Please wait…", "Подождите…") : L("Close", "Закрыть")) { dismiss() }.keyboardShortcut(.cancelAction).disabled(busy)
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                if forget {
                    Button(L("Forget Passphrase", "Забыть кодовую фразу"), role: .destructive) { submit() }.disabled(busy)
                } else {
                    Button(state == .plain ? L("Add to Agent", "Добавить в агент") : state == .saved ? L("Use", "Использовать") : L("Remember", "Запомнить")) { submit() }
                        .buttonStyle(Primary()).keyboardShortcut(.defaultAction)
                        .disabled(busy || state == nil || (state == .plain && !shared) || (state == .missing && phrase.isEmpty))
                }
            }
        }
        .padding(24).frame(width: 510).interactiveDismissDisabled(busy)
        .task {
            guard !forget else {
                shared = SSHKeychain.sharedByHarbor(path)
                return
            }
            do {
                let keyPath = path
                let result = try await Task.detached { try SSHKeychain.status(keyPath) }.value
                guard !Task.isCancelled else { return }
                state = result
                focused = result == .missing
            } catch { issue = error.localizedDescription }
        }
        .onDisappear { phrase = "" }
    }

    private func submit() {
        guard !busy, !ws.locked else { return }
        busy = true
        issue = ""
        let answer = phrase, keyPath = path, remove = forget, agent = shared
        phrase = ""
        Task {
            do {
                try await Task.detached {
                    if remove { try SSHKeychain.forget(keyPath, removeFromAgent: agent) }
                    else { try SSHKeychain.remember(keyPath, phrase: answer, addToAgent: agent) }
                }.value
                if !ws.locked { dismiss() }
            } catch {
                issue = error.localizedDescription
                focused = true
            }
            busy = false
        }
    }
}

struct PassphraseBadge: View {
    let path: String
    let revision: Int
    @State private var status: SSHKeychain.Status?
    @State private var failed = false

    var body: some View {
        HStack(spacing: 4) {
            if status == .saved {
                Label(L("Passphrase saved", "Фраза сохранена"), systemImage: "checkmark.shield.fill").foregroundStyle(.green)
            } else if status == .plain {
                Text(L("No passphrase", "Без кодовой фразы")).foregroundStyle(.secondary)
            } else if status == .missing {
                Label(L("Passphrase required", "Нужна кодовая фраза"), systemImage: "lock").foregroundStyle(.orange)
            } else if failed {
                Text(L("Keychain unavailable", "Связка ключей недоступна")).foregroundStyle(.secondary)
            }
        }
        .font(.caption)
        .task(id: "\(path)#\(revision)") {
            status = nil
            failed = false
            let keyPath = path
            let encrypted = try? await Task.detached(priority: .utility) { try Keys.hasPassphrase(keyPath) }.value
            guard !Task.isCancelled else { return }
            if encrypted == false {
                status = .plain
                return
            }
            guard SSHKeychain.enabled(keyPath) else { return }
            do {
                let value = try await Task.detached(priority: .utility) { try SSHKeychain.status(keyPath) }.value
                if !Task.isCancelled { status = value }
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}
