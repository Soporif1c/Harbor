import SwiftUI
import Darwin

final class TransferGate {
    private struct WeakClient { weak var value: SFTP? }
    private let condition = NSCondition()
    private var paused = false
    private var stopped = false
    private var aborted = false
    private var clients = [WeakClient]()

    var isCancelled: Bool {
        condition.lock()
        defer { condition.unlock() }
        return stopped
    }

    func attach(_ client: SFTP) {
        client.checkpoint = { [weak self] in try self?.check() }
        condition.lock()
        clients.removeAll { $0.value == nil || $0.value === client }
        clients.append(WeakClient(value: client))
        let abortNow = aborted
        condition.unlock()
        if abortNow { client.cancel() }
    }

    func pause(_ value: Bool) {
        condition.lock()
        paused = value
        condition.broadcast()
        condition.unlock()
    }
    func cancel() {
        condition.lock()
        stopped = true
        condition.broadcast()
        condition.unlock()
    }
    func abortClients() {
        condition.lock()
        stopped = true
        aborted = true
        let active = clients.compactMap(\.value)
        clients.removeAll()
        condition.broadcast()
        condition.unlock()
        for client in active { client.cancel() }
    }
    func check() throws {
        condition.lock()
        defer { condition.unlock() }
        while paused && !stopped { condition.wait() }
        if stopped { throw SFTPCancelled() }
    }
}

final class TransferWorker {
    let client: SFTP
    let gate: TransferGate
    let progress: (UInt64) -> Void
    private var completed: UInt64 = 0
    private var remaining = 20_000
    init(_ client: SFTP, _ gate: TransferGate, progress: @escaping (UInt64) -> Void) {
        self.client = client
        self.gate = gate
        self.progress = progress
        gate.attach(client)
    }
    private func step(_ depth: Int) throws {
        try gate.check()
        remaining -= 1
        guard remaining >= 0, depth <= 48 else {
            throw Problem(L("Folder limit exceeded (20,000 items or 48 levels).", "Лимит папки — 20 000 объектов или 48 уровней."))
        }
    }
    static func leaf(_ name: String) throws -> String {
        guard name != ".", name != "..", !name.isEmpty, !name.contains("/"), !name.utf8.contains(0) else {
            throw Problem(L("Invalid filename", "Недопустимое имя файла"))
        }
        return name
    }
    private func report(_ n: UInt64) { progress(completed &+ n) }

    func upload(_ url: URL, to remote: String, overwrite: Bool, directory: Bool = false) throws {
        guard url.isFileURL, remote.hasPrefix("/") else { throw POSIXError(.EINVAL) }
        let parent = url.deletingLastPathComponent()
        let fd = Darwin.open(parent.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(.EACCES) }
        defer { Darwin.close(fd) }
        try send(fd, name: url.lastPathComponent, path: remote, depth: 0, overwrite: overwrite, directory: directory)
    }

    // Resolve every child relative to its open directory, never through links.
    private func send(_ parent: Int32, name: String, path: String, depth: Int, overwrite: Bool, directory expectedDirectory: Bool) throws {
        try step(depth)
        let leaf = try Self.leaf(name)
        var st = stat()
        guard fstatat(parent, leaf, &st, AT_SYMLINK_NOFOLLOW) == 0 else { throw POSIXError(.ENOENT) }
        let type = st.st_mode & S_IFMT
        guard type == (expectedDirectory ? S_IFDIR : S_IFREG) else {
            throw Problem(L("Item changed or unsupported. Refresh the folder.", "Объект изменился или не поддерживается. Обновите папку."))
        }
        let fd = openat(parent, leaf, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { throw POSIXError(.EACCES) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var actual = stat()
        guard fstat(fd, &actual) == 0, actual.st_dev == st.st_dev, actual.st_ino == st.st_ino else { throw POSIXError(.ESTALE) }
        if type == S_IFREG {
            try client.upload(handle, to: path, overwrite: overwrite, progress: report)
            completed &+= UInt64(max(0, actual.st_size))
            return
        }
        let copy = dup(fd)
        guard copy >= 0 else { throw POSIXError(.EMFILE) }
        guard let directory = fdopendir(copy) else { Darwin.close(copy); throw POSIXError(.EACCES) }
        defer { closedir(directory) }
        try client.mkdir(path, mode: 0o700)
        while true {
            errno = 0
            guard let entry = readdir(directory) else {
                if errno != 0 { throw POSIXError(.EIO) }
                break
            }
            guard let child = withUnsafeBytes(of: entry.pointee.d_name, { ptr in
                String(validatingUTF8: ptr.baseAddress!.assumingMemoryBound(to: CChar.self))
            }) else { throw POSIXError(.EILSEQ) }
            if child == "." || child == ".." { continue }
            var info = stat()
            guard fstatat(fd, child, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw POSIXError(.ENOENT) }
            if info.st_mode & S_IFMT == S_IFLNK { continue }
            try send(fd, name: child, path: path + "/" + child, depth: depth + 1, overwrite: false, directory: info.st_mode & S_IFMT == S_IFDIR)
        }
    }

    func download(_ remote: String, to url: URL, replace: Bool = false, directory: Bool = false, depth: Int = 0) throws {
        try step(depth)
        let item = try client.lstat(remote)
        guard item.folder == directory, item.regular || item.folder else {
            throw Problem(L("Item changed or unsupported. Refresh the folder.", "Объект изменился или не поддерживается. Обновите папку."))
        }
        if item.regular {
            try client.download(remote, to: url, expected: item.size, replace: replace, progress: report)
            completed &+= item.size ?? 0
            return
        }
        guard item.folder, !replace else { throw POSIXError(.EINVAL) }
        // Never merge into a pre-existing directory or symlink.
        guard Darwin.mkdir(url.path, 0o700) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let (_, children) = try client.list(remote)
        for child in children where child.folder || child.regular {
            let name = try Self.leaf(child.name)
            let local = try Self.leaf(child.displayName.replacingOccurrences(of: ":", with: "_"))
            try download(remote + "/" + name, to: url.appendingPathComponent(local, isDirectory: child.folder), directory: child.folder, depth: depth + 1)
        }
    }
}

final class TransferQueue: ObservableObject {
    struct Job {
        let title: String
        let host: String
        let socket: String
        let run: (TransferWorker) throws -> Void
        let finish: (Error?) -> Void
    }
    @Published private(set) var current: String?
    @Published private(set) var waiting: [Job] = []
    @Published private(set) var paused = false
    @Published private(set) var bytes: UInt64 = 0
    private var gate: TransferGate?

    func add(_ job: Job) {
        guard waiting.count < 512 else { job.finish(Problem(L("Queue full", "Очередь заполнена"))); return }
        waiting.append(job)
        next()
    }
    func toggle() {
        paused.toggle()
        gate?.pause(paused)
        if !paused { next() }
    }
    func cancelAll(immediate: Bool = false) {
        let pending = waiting
        waiting = []
        paused = false
        if let activeGate = gate {
            activeGate.cancel()
            if immediate {
                activeGate.abortClients()
            } else {
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.5) {
                    activeGate.abortClients()
                }
            }
        }
        for job in pending { job.finish(SFTPCancelled()) }
    }
    private func next() {
        guard gate == nil, !paused, !waiting.isEmpty else { return }
        let job = waiting.removeFirst()
        let token = TransferGate()
        gate = token
        current = job.title
        bytes = 0
        DispatchQueue.global(qos: .utility).async { [self] in
            var failure: Error?
            do {
                try token.check()
                let client = try SFTP(host: job.host, socket: job.socket)
                token.attach(client)
                defer { client.stop() }
                try client.start()
                var last = 0.0
                let worker = TransferWorker(client, token) { count in
                    let now = ProcessInfo.processInfo.systemUptime
                    guard now - last >= 0.15 else { return }
                    last = now
                    DispatchQueue.main.async { if self.gate === token { self.bytes = count } }
                }
                try job.run(worker)
            } catch { failure = token.isCancelled ? SFTPCancelled() : error }
            let result = failure
            DispatchQueue.main.async {
                self.gate = nil
                self.current = nil
                job.finish(result)
                if self.waiting.isEmpty { self.paused = false }
                self.next()
            }
        }
    }
}

extension FileStore {
    func enqueue(_ title: String, local: MacFolder? = nil, completion: ((Error?) -> Void)? = nil,
                 run: @escaping (TransferWorker) throws -> Void) {
        let original = path
        transfers.add(.init(title: title, host: host, socket: socket, run: run) { [weak self, weak local] error in
            completion?(error)
            guard let self else { return }
            if let error, !(error is SFTPCancelled) { self.problem = title + "\n" + error.localizedDescription }
            if self.transfers.waiting.isEmpty {
                local?.load()
                if (self.path == original || original == ".") && !self.busy && !(error is SFTPCancelled) { self.load(self.path) }
            }
        })
    }

    func receive(_ items: [RemoteItem], local: MacFolder?) {
        guard !items.isEmpty else { return }
        let directory = path
        let destination: URL
        if let local { destination = local.url }
        else {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            guard panel.runModal() == .OK, let url = panel.url, stillIn(directory) else { return }
            destination = url
        }
        for item in items where item.regular || item.folder {
            let source = child(item.name)
            do {
                let name = try TransferWorker.leaf(item.displayName.replacingOccurrences(of: ":", with: "_"))
                let url = destination.appendingPathComponent(name, isDirectory: item.folder)
                enqueue("↓ " + item.displayName, local: local) { try $0.download(source, to: url, directory: item.folder) }
            } catch { problem = error.localizedDescription }
        }
    }
}

struct QueueBar: View {
    @ObservedObject var queue: TransferQueue
    @State private var show = false
    var body: some View {
        if let title = queue.current {
            HStack(spacing: 6) {
                Button { show.toggle() } label: { Label("\(queue.waiting.count + 1)", systemImage: "list.bullet") }
                    .popover(isPresented: $show) {
                        VStack(alignment: .leading) {
                            Text(Feature.transfers.title).font(.headline)
                            Text(title).foregroundStyle(Color.accent)
                            List(Array(queue.waiting.enumerated()), id: \.offset) { _, job in Text(job.title).lineLimit(1) }
                        }.padding().frame(width: 350, height: 245)
                    }
                VStack(alignment: .leading) {
                    Text(title).lineLimit(1).truncationMode(.middle)
                    Text(ByteCountFormatter.string(fromByteCount: Int64(clamping: queue.bytes), countStyle: .file)).foregroundStyle(.secondary)
                }.font(.caption)
                Spacer(minLength: 0)
                IconButton(icon: queue.paused ? "play.fill" : "pause.fill", hint: queue.paused ? L("Resume", "Продолжить") : L("Pause", "Пауза")) { queue.toggle() }
                IconButton(icon: "xmark", hint: L("Cancel queue", "Отменить очередь")) { queue.cancelAll() }
            }
        }
    }
}
