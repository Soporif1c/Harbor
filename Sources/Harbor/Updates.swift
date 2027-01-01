import SwiftUI
import CryptoKit
import Darwin

struct ReleaseVersion: Comparable {
    let value: String
    private let parts: [Int]
    init?(_ value: String) {
        let fields = value.split(separator: ".", omittingEmptySubsequences: false)
        guard fields.count == 3, fields.allSatisfy({ field in
            guard let number = Int(field), number >= 0 else { return false }
            return String(number) == field
        }) else { return nil }
        self.value = value
        parts = fields.compactMap { Int($0) }
    }
    static func < (lhs: Self, rhs: Self) -> Bool { lhs.parts.lexicographicallyPrecedes(rhs.parts) }
}

struct HarborRelease: Decodable {
    struct Asset: Decodable {
        let id: Int
        let name: String
        let size: Int
    }
    let tag_name: String
    let draft: Bool
    let prerelease: Bool
    let assets: [Asset]

    func newer(than current: ReleaseVersion) throws -> ReleaseVersion? {
        guard !draft, !prerelease else { return nil }
        guard tag_name.first == "v", let number = ReleaseVersion(String(tag_name.dropFirst())) else {
            throw UpdateError.invalid
        }
        return number > current ? number : nil
    }
    func asset(_ name: String, limit: Int) throws -> Asset {
        let files = assets.filter { $0.name == name }
        guard files.count == 1, let file = files.first, file.id > 0,
              (1...limit).contains(file.size) else { throw UpdateError.invalid }
        return file
    }
}

enum UpdateError: LocalizedError {
    case unavailable, invalid, install
    var errorDescription: String? {
        switch self {
        case .unavailable:
            return L("Cannot reach GitHub Releases. Check your connection.",
                     "Не удалось получить релиз с GitHub. Проверьте подключение.")
        case .invalid:
            return L("Update verification failed. Nothing was installed.",
                     "Обновление не прошло проверку. Установка отменена.")
        case .install:
            return L("Use the DMG to install Harbor in Applications or ~/Applications.",
                     "Установите Harbor из DMG в «Программы» или ~/Applications.")
        }
    }
}

// No sign-in, persistent cookies or external processes. Release metadata can
// choose only a numeric asset ID. The archive is verified before extraction.
private final class GitHubRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(ReleaseClient.allowed(request.url) ? request : nil)
    }
}

enum ReleaseClient {
    static let page = URL(string: "https://github.com/Soporif1c/Harbor/releases/latest")!
    private static let endpoint = URL(string: "https://api.github.com/repos/Soporif1c/Harbor/releases/")!

    static func allowed(_ url: URL?) -> Bool {
        guard let url, url.scheme == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443, let host = url.host?.lowercased() else { return false }
        return ["api.github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com"].contains(host)
    }

    static func request(asset: Int?, limit: Int) async throws -> Data {
        guard limit > 0, asset.map({ $0 > 0 }) ?? true else { throw UpdateError.invalid }
        let url = endpoint.appendingPathComponent(asset.map { "assets/\($0)" } ?? "latest")
        var request = URLRequest(url: url)
        request.setValue(asset == nil ? "application/vnd.github+json" : "application/octet-stream", forHTTPHeaderField: "Accept")
        request.setValue("Harbor-macOS", forHTTPHeaderField: "User-Agent")
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 90
        let session = URLSession(configuration: config, delegate: GitHubRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              allowed(response.url) else { throw UpdateError.unavailable }
        guard response.expectedContentLength <= limit else { throw UpdateError.invalid }
        var result = Data()
        for try await byte in bytes {
            guard result.count < limit else { throw UpdateError.invalid }
            if result.count % 32768 == 0 { try Task.checkCancellation() }
            result.append(byte)
        }
        return result
    }

    static func fetch(current: ReleaseVersion, publicKey: Data) async throws -> VerifiedUpdate? {
        let release = try JSONDecoder().decode(HarborRelease.self, from: await request(asset: nil, limit: 1_048_576))
        guard let next = try release.newer(than: current) else { return nil }
        func download(_ name: String, limit: Int) async throws -> Data {
            let item = try release.asset(name, limit: limit)
            let data = try await request(asset: item.id, limit: item.size)
            guard data.count == item.size else { throw UpdateError.invalid }
            return data
        }
        let signature = try await download("Harbor-macOS.zip.sig", limit: 64)
        let archive = try await download("Harbor-macOS.zip", limit: 64 * 1024 * 1024)
        return try VerifiedUpdate(version: next, archive: archive, signature: signature, publicKey: publicKey)
    }
}

// Hold the authenticated bytes in memory until a confirmed quit. Never trust a
// previously extracted app or an archive in a writable Downloads directory.
struct VerifiedUpdate {
    let version: ReleaseVersion
    private let archive: Data

    init(version: ReleaseVersion, archive: Data, signature: Data, publicKey: Data) throws {
        let key = try Curve25519.Signing.PublicKey(rawRepresentation: publicKey)
        let message = Data("Harbor-update-v1\n\(version.value)\n".utf8) + archive
        guard key.isValidSignature(signature, for: message) else { throw UpdateError.invalid }
        self.version = version
        self.archive = archive
    }

    static func readKey(_ app: URL) throws -> Data {
        let url = app.appendingPathComponent("Contents/Resources/UpdatePublicKey.txt")
        guard let data = Data(base64Encoded: try String(contentsOf: url, encoding: .utf8).clean),
              data.count == 32 else { throw UpdateError.invalid }
        return data
    }

    static func installed(_ url: URL) -> Bool {
        let paths = ["/Applications/Harbor.app", NSHomeDirectory() + "/Applications/Harbor.app"]
        return paths.contains(url.path) && url.resolvingSymlinksInPath().path == url.path
    }

    private static func check(_ app: URL, version: ReleaseVersion) throws {
        let info = try Data(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        let plist = try PropertyListSerialization.propertyList(from: info, format: nil) as? [String: Any]
        guard plist?["CFBundleIdentifier"] as? String == "local.harbor.ssh",
              plist?["CFBundleExecutable"] as? String == "Harbor",
              plist?["CFBundleShortVersionString"] as? String == version.value,
              let minimum = plist?["LSMinimumSystemVersion"] as? String else { throw UpdateError.invalid }
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let system = "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
        guard system.compare(minimum, options: .numeric) != .orderedAscending else { throw UpdateError.install }
    }

    private func run(_ path: String, _ arguments: [String]) throws {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: path)
        task.arguments = arguments
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        try task.run()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { throw UpdateError.invalid }
    }

    func replace(_ installedApp: URL, current: ReleaseVersion) throws {
        guard version > current else { throw UpdateError.invalid }
        let fm = FileManager.default
        let parent = installedApp.deletingLastPathComponent()
        let stage = parent.appendingPathComponent(".Harbor-update-" + UUID().uuidString)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: stage) }
        let zip = stage.appendingPathComponent("Harbor.zip"), newApp = stage.appendingPathComponent("Harbor.app")
        try archive.write(to: zip, options: .withoutOverwriting)
        try run("/usr/bin/ditto", ["-x", "-k", zip.path, stage.path])
        try Self.check(newApp, version: version)
        try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", newApp.path])
        try Self.check(installedApp, version: current)
        guard try Self.readKey(installedApp) == Self.readKey(newApp),
              renamex_np(newApp.path, installedApp.path, UInt32(RENAME_SWAP)) == 0 else {
            throw UpdateError.install
        }
    }
}

// AppKit ignores a quit request while the SwiftUI settings sheet is open.
// Keep the request until the sheet has closed, then consume it exactly once.
enum UpdateQuit {
    case idle, dismissingSettings, terminating

    mutating func request() {
        if self == .idle { self = .dismissingSettings }
    }

    mutating func didDismiss() -> Bool {
        guard self == .dismissingSettings else { return false }
        self = .terminating
        return true
    }

    // Only the explicit button requests a restart. Consume that intent before
    // installation so neither a cancelled quit nor a failed swap can reopen Harbor.
    mutating func finish(automatic: Bool, install: () throws -> Void, restart: () throws -> Void) throws {
        let requested = self == .terminating
        self = .idle
        guard automatic || requested else { return }
        try install()
        if requested { try restart() }
    }
}

enum UpdateRelaunch {
    // Launch Services would activate the old process while it is terminating.
    // Wait for that PID to disappear. Pass the exact bundle path as an argument,
    // never interpolate it into shell code or resolve Harbor by application name.
    static func schedule(_ app: URL, after pid: pid_t) throws {
        guard pid > 1, app.isFileURL else { throw UpdateError.install }
        let binary = app.appendingPathComponent("Contents/MacOS/Harbor")
        var info = stat()
        guard lstat(binary.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw UpdateError.install }
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = ["-c", """
            count=0
            while kill -0 "$1" 2>/dev/null; do
                [ "$count" -lt 300 ] || exit 1
                /bin/sleep 0.1
                count=$((count+1))
            done
            [ "$(/usr/bin/stat -f '%d:%i' "$2/Contents/MacOS/Harbor")" = "$3" ] || exit 1
            /usr/bin/codesign --verify --deep --strict "$2" || exit 1
            exec /usr/bin/open "$2"
            """, "harbor-relaunch", String(pid), app.path, "\(info.st_dev):\(info.st_ino)"]
        helper.environment = ["PATH": "/usr/bin:/bin"]
        helper.currentDirectoryURL = URL(fileURLWithPath: "/")
        helper.standardInput = FileHandle.nullDevice
        helper.standardOutput = FileHandle.nullDevice
        helper.standardError = FileHandle.nullDevice
        try helper.run()
    }
}

@MainActor final class Updates: ObservableObject {
    static let shared = Updates()
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    @Published private(set) var busy = false
    @Published private(set) var ready: VerifiedUpdate?
    @Published private var failure: UpdateError?
    @Published private var lastCheck = UserDefaults.standard.object(forKey: "lastUpdateCheck") as? Date
    @Published var automatic = (UserDefaults.standard.object(forKey: "automaticUpdates") as? Bool) ?? true {
        didSet {
            UserDefaults.standard.set(automatic, forKey: "automaticUpdates")
            if automatic { check() }
            else { pending?.cancel(); ready = nil }
        }
    }
    private var pending: Task<VerifiedUpdate?, Error>?
    private var attempted: Date?
    private var quit = UpdateQuit.idle
    var summary: String {
        if busy { return L("Checking GitHub…", "Проверка GitHub…") }
        if let ready {
            if !automatic {
                return L("Version \(ready.version.value) is ready to install.", "Версия \(ready.version.value) готова к установке.")
            }
            return L("Version \(ready.version.value) will install when you quit.",
                     "Версия \(ready.version.value) установится при выходе.")
        }
        if let failure { return failure.localizedDescription }
        if let lastCheck {
            let time = lastCheck.formatted(date: .abbreviated, time: .shortened)
            return L("Last checked \(time)", "Последняя проверка \(time)")
        }
        return L("Updates are downloaded from GitHub Releases.", "Обновления загружаются с GitHub Releases.")
    }

    func scheduledCheck() {
        guard automatic, VerifiedUpdate.installed(Bundle.main.bundleURL) else { return }
        if let lastCheck, abs(lastCheck.timeIntervalSinceNow) < 86400 { return }
        if let attempted, abs(attempted.timeIntervalSinceNow) < 3600 { return }
        check()
    }

    func check() {
        guard !busy, ready == nil, let current = ReleaseVersion(Self.version) else { return }
        busy = true
        failure = nil
        attempted = Date()
        let app = Bundle.main.bundleURL
        let work = Task.detached(priority: .utility) {
            try await ReleaseClient.fetch(current: current, publicKey: VerifiedUpdate.readKey(app))
        }
        pending = work
        Task {
            defer { busy = false; pending = nil }
            let result = await work.result
            guard !work.isCancelled else { return }
            switch result {
            case .success(let update):
                if update != nil && !VerifiedUpdate.installed(app) { failure = .install; return }
                ready = update
                lastCheck = Date()
                UserDefaults.standard.set(lastCheck, forKey: "lastUpdateCheck")
            case .failure(let error):
                failure = error as? UpdateError ?? .unavailable
            }
        }
    }

    func installAndRestart(dismiss: DismissAction) {
        guard ready != nil else { return }
        quit.request()
        dismiss()
    }

    func panelDidDismiss() {
        guard quit.didDismiss() else { return }
        DispatchQueue.main.async {
            guard self.quit == .terminating else { return }
            NSApp.terminate(nil)
        }
    }

    func cancelQuit() {
        quit = .idle
    }

    func installOnQuit() {
        guard automatic || quit == .terminating else { return }
        let app = Bundle.main.bundleURL
        guard let ready, let current = ReleaseVersion(Self.version), VerifiedUpdate.installed(app) else { return }
        var installed = false
        do {
            try quit.finish(automatic: automatic, install: {
                try ready.replace(app, current: current)
                installed = true
            }, restart: {
                try UpdateRelaunch.schedule(app, after: getpid())
            })
        } catch {
            let alert = NSAlert()
            if installed {
                alert.messageText = L("Harbor was updated", "Harbor обновлён")
                alert.informativeText = L("Please reopen Harbor from Applications.", "Откройте Harbor снова из «Программ».")
            } else {
                UserDefaults.standard.removeObject(forKey: "lastUpdateCheck")
                alert.messageText = L("Harbor was not updated", "Harbor не обновлён")
                alert.informativeText = UpdateError.install.localizedDescription
            }
            alert.runModal()
        }
    }
}

struct UpdateControls: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var updates = Updates.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Toggle(L("Update on quit", "Обновлять при выходе"), isOn: $updates.automatic)
                Spacer()
                if updates.busy { ProgressView().controlSize(.small) }
                if updates.ready != nil {
                    Button(L("Install and Restart", "Установить и перезапустить")) { updates.installAndRestart(dismiss: dismiss) }
                } else {
                    Button(L("Check Now", "Проверить сейчас")) { updates.check() }.disabled(updates.busy)
                }
            }
            HStack {
                Text(updates.summary).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Link("GitHub ↗", destination: ReleaseClient.page)
            }.font(.caption)
        }
    }
}
