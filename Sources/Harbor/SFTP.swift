import SwiftUI
import Darwin
import AppKit

struct SFTPCancelled: LocalizedError {
    var errorDescription: String? { L("SFTP operation canceled.", "Операция SFTP отменена.") }
}

struct RemoteItem: Identifiable, Equatable {
    let name: String
    let size: UInt64?
    let mode: UInt32
    let mtime: UInt32?
    init(name: String, size: UInt64?, mode: UInt32, mtime: UInt32? = nil) {
        self.name = name
        self.size = size
        self.mode = mode
        self.mtime = mtime
    }
    var id: String { name }
    var displayName: String { Self.display(name) }
    static func display(_ value: String) -> String {
        value.unicodeScalars.map { scalar in
            if CharacterSet.controlCharacters.contains(scalar) || !PastePolicy.permitted(String(scalar)) {
                return "[U+" + String(scalar.value, radix: 16, uppercase: true) + "]"
            }
            return String(scalar)
        }.joined()
    }
    var folder: Bool { mode & 0xf000 == 0x4000 }
    var regular: Bool { mode & 0xf000 == 0x8000 }
    var symlink: Bool { mode & 0xf000 == 0xa000 }
    var formattedSize: String {
        guard let size else { return "—" }
        return ByteCountFormatter.string(fromByteCount: Int64(clamping: size), countStyle: .file)
    }
    var octalMode: String {
        String(format: "%04o", mode & 0o7777)
    }
    var permissionsText: String {
        let typeChar: String
        switch mode & 0xf000 {
        case 0x4000: typeChar = "d"
        case 0xa000: typeChar = "l"
        case 0x8000: typeChar = "-"
        default: typeChar = "?"
        }
        let bits = [(0o400, "r"), (0o200, "w"), (0o100, "x"),
                    (0o040, "r"), (0o020, "w"), (0o010, "x"),
                    (0o004, "r"), (0o002, "w"), (0o001, "x")]
        return typeChar + bits.map { (mode & UInt32($0.0)) != 0 ? $0.1 : "-" }.joined()
    }
    var modifiedDate: Date? {
        guard let mtime, mtime > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(mtime))
    }
}

// SFTP v3. Filenames are length-prefixed UTF-8 bytes, never shell commands.
private struct Packet {
    var data = Data()
    var index = 0
    var remaining: Int { max(0, data.count - index) }
    mutating func put<T: FixedWidthInteger>(_ x: T) {
        withUnsafeBytes(of: x.bigEndian) { data.append(contentsOf: $0) }
    }
    mutating func put(_ bytes: Data) { put(UInt32(bytes.count)); data.append(bytes) }
    mutating func put(_ text: String) { put(Data(text.utf8)) }
    mutating func take(_ n: Int) throws -> Data {
        guard n >= 0, n <= data.count - index else { throw Problem(L("Incomplete SFTP response.", "Неполный ответ SFTP.")) }
        defer { index += n }
        return data.subdata(in: index..<index + n)
    }
    mutating func number<T: FixedWidthInteger>(_ type: T.Type) throws -> T {
        try take(MemoryLayout<T>.size).withUnsafeBytes { T(bigEndian: $0.loadUnaligned(as: T.self)) }
    }
    mutating func u32() throws -> UInt32 { try number(UInt32.self) }
    mutating func blob() throws -> Data { try take(Int(u32())) }
    mutating func string() throws -> String {
        guard let s = String(data: try blob(), encoding: .utf8), !s.utf8.contains(0) else {
            throw Problem(L("Filename is not valid UTF-8.", "Имя файла не в UTF-8."))
        }
        return s
    }
    mutating func attrs(name: String) throws -> RemoteItem {
        let flags = try u32()
        let size = flags & 1 != 0 ? try number(UInt64.self) : nil
        if flags & 2 != 0 { _ = try take(8) }
        let mode = flags & 4 != 0 ? try u32() : 0
        var mtime: UInt32?
        if flags & 8 != 0 {
            _ = try u32() // atime
            mtime = try u32()
        }
        if flags & 0x80000000 != 0 {
            let extCount = try u32()
            guard UInt64(extCount) * 8 <= UInt64(remaining) else { throw Problem(L("Invalid SFTP attributes.", "Некорректные атрибуты SFTP.")) }
            for _ in 0..<extCount { _ = try blob(); _ = try blob() }
        }
        return RemoteItem(name: name, size: size, mode: mode, mtime: mtime)
    }
}

final class SFTP {
    private static let chunkSize = 32768
    private static let pipelineDepth = 8
    private let process = Process()
    private let input = Pipe(), output = Pipe()
    private var seq: UInt32 = 0
    private var atomicRename = false
    private let lock = NSLock()
    private var stopped = false
    private var cancelled = false
    private var inputClosed = false
    private var outputClosed = false

    private var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    init(host: String, socket: String, localTest: URL? = nil) throws {
        if let localTest {
            process.executableURL = URL(fileURLWithPath: "/usr/libexec/sftp-server")
            process.arguments = ["-d", localTest.path]
        } else {
            guard Host.validHost(host), FileManager.default.fileExists(atPath: socket) else {
                throw Problem(L("Connect via SSH first.", "Сначала подключитесь по SSH."))
            }
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
            process.arguments = ["-F", "/dev/null", "-S", socket, "-o", "BatchMode=yes", "-o", "ProxyCommand=/usr/bin/false", "-s", "--", host, "sftp"]
        }
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        // Prevent SIGPIPE even inside test runners where SIGPIPE isn't ignored.
        let writeFD = input.fileHandleForWriting.fileDescriptor
        if writeFD >= 0 {
            _ = fcntl(writeFD, F_SETNOSIGPIPE, 1)
        }
        // Close parent-side unused ends immediately so EOF propagates properly.
        try? input.fileHandleForReading.close()
        try? output.fileHandleForWriting.close()
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
        stop()
    }

    func stop() {
        lock.lock()
        let alreadyStopped = stopped
        stopped = true
        let closeInput = !inputClosed
        inputClosed = true
        lock.unlock()

        if closeInput {
            try? input.fileHandleForWriting.close()
        }
        if !alreadyStopped && process.isRunning {
            process.terminate()
        }
    }

    private func closeSession() {
        stop()
        lock.lock()
        let closeOutput = !outputClosed
        outputClosed = true
        lock.unlock()
        if closeOutput {
            try? output.fileHandleForReading.close()
        }
        if process.processIdentifier > 0 {
            if !process.isRunning {
                process.waitUntilExit()
            } else {
                let proc = process
                DispatchQueue.global(qos: .utility).async {
                    let deadline = ProcessInfo.processInfo.systemUptime + 0.5
                    while proc.isRunning && ProcessInfo.processInfo.systemUptime < deadline {
                        usleep(20_000)
                    }
                    if proc.isRunning { kill(proc.processIdentifier, SIGKILL) }
                    proc.waitUntilExit()
                }
            }
        }
    }

    deinit {
        closeSession()
    }

    private func read(_ n: Int) throws -> Data {
        var data = Data()
        data.reserveCapacity(n)
        let handle = output.fileHandleForReading
        while data.count < n {
            if isCancelled { throw SFTPCancelled() }
            let fdValue = handle.fileDescriptor
            guard fdValue >= 0 else {
                if isCancelled { throw SFTPCancelled() }
                throw Problem(L("SFTP channel closed. Check the connection and SFTP access.", "Канал SFTP закрыт. Проверьте соединение и доступ к SFTP."))
            }
            var fd = pollfd(fd: fdValue, events: Int16(POLLIN), revents: 0)
            let result = poll(&fd, 1, 30_000)
            if result == -1 && errno == EINTR { continue }
            if isCancelled { throw SFTPCancelled() }
            guard result > 0 else {
                stop()
                throw Problem(L("The SFTP server did not respond within 30 seconds. Try again.", "Сервер SFTP не ответил за 30 секунд. Повторите операцию."))
            }
            if fd.revents & Int16(POLLERR | POLLNVAL) != 0 {
                throw Problem(L("SFTP channel closed. Check the connection and SFTP access.", "Канал SFTP закрыт. Проверьте соединение и доступ к SFTP."))
            }
            guard let part = try handle.read(upToCount: n - data.count), !part.isEmpty else {
                if isCancelled { throw SFTPCancelled() }
                throw Problem(L("SFTP channel closed. Check the connection and SFTP access.", "Канал SFTP закрыт. Проверьте соединение и доступ к SFTP."))
            }
            data.append(part)
        }
        return data
    }

    private func sendPacket(_ p: Packet) throws {
        if isCancelled { throw SFTPCancelled() }
        var frame = Packet()
        frame.put(p.data)
        do {
            try input.fileHandleForWriting.write(contentsOf: frame.data)
        } catch {
            if isCancelled { throw SFTPCancelled() }
            throw Problem(L("SFTP channel closed. Check the connection and SFTP access.", "Канал SFTP закрыт. Проверьте соединение и доступ к SFTP."))
        }
    }

    private func receivePacket() throws -> Packet {
        var header = Packet(data: try read(4))
        let count = try header.u32()
        guard count <= 4_194_304 else { throw Problem(L("SFTP packet too large.", "Слишком большой пакет SFTP.")) }
        return Packet(data: try read(Int(count)))
    }

    private func exchange(_ p: Packet) throws -> Packet {
        try sendPacket(p)
        return try receivePacket()
    }

    private func nextSeq() -> UInt32 {
        seq &+= 1
        return seq
    }

    private func sendRequest(_ op: UInt8, _ build: (inout Packet) -> Void) throws -> UInt32 {
        let id = nextSeq()
        var p = Packet()
        p.put(op)
        p.put(id)
        build(&p)
        try sendPacket(p)
        return id
    }

    private func parseReply(_ packet: Packet, expectedId: UInt32, expectedType: UInt8, op: UInt8) throws -> Packet? {
        var r = packet
        let type = try r.number(UInt8.self)
        guard try r.u32() == expectedId else { throw Problem(L("Invalid SFTP response ID.", "Неверный номер ответа SFTP.")) }
        if type == 101 {
            let code = try r.u32()
            if code == 1 && (op == 12 || op == 5) { return nil }
            guard code == 0 && expectedType == 101 else {
                let message = (try? r.string()) ?? ""
                throw Problem("SFTP (\(code))  \(message)")
            }
            return r
        }
        guard type == expectedType else { throw Problem(L("Unexpected SFTP response.", "Неожиданный ответ SFTP.")) }
        return r
    }

    func start() throws {
        var request = Packet()
        request.put(UInt8(1)); request.put(UInt32(3))
        var reply = try exchange(request)
        guard try reply.number(UInt8.self) == 2, try reply.u32() == 3 else {
            throw Problem(L("The server must support SFTP version 3.", "Нужен сервер с поддержкой SFTP 3."))
        }
        while reply.remaining > 0 {
            let name = try reply.string()
            let value = try reply.blob()
            if name == "posix-rename@openssh.com", value == Data("1".utf8) { atomicRename = true }
        }
    }

    @discardableResult private func request(_ op: UInt8, _ expected: UInt8 = 101, _ build: (inout Packet) -> Void) throws -> Packet? {
        let id = try sendRequest(op, build)
        return try parseReply(try receivePacket(), expectedId: id, expectedType: expected, op: op)
    }

    private func handle(_ op: UInt8, _ path: String, _ flags: UInt32 = 0) throws -> Data {
        let reply = try request(op, 102) { p in
            p.put(path)
            if op == 3 {
                p.put(flags)
                if flags & 8 != 0 {
                    p.put(UInt32(4)) // SSH_FILEXFER_ATTR_PERMISSIONS
                    p.put(UInt32(0o600))
                } else {
                    p.put(UInt32(0))
                }
            }
        }
        guard var packet = reply else { throw Problem(L("Missing SFTP handle.", "Нет дескриптора SFTP.")) }
        return try packet.blob()
    }

    private func close(_ h: Data) throws { try request(4) { $0.put(h) } }

    func stat(_ path: String) throws -> RemoteItem {
        guard var r = try request(17, 105, { $0.put(path) }) else { throw Problem(L("Could not read file information.", "Не удалось получить сведения о файле.")) }
        return try r.attrs(name: path.fileName)
    }

    func lstat(_ path: String) throws -> RemoteItem {
        guard var r = try request(7, 105, { $0.put(path) }) else { throw Problem(L("Could not read file information.", "Не удалось получить сведения о файле.")) }
        return try r.attrs(name: path.fileName)
    }

    func mkdir(_ path: String, mode: UInt32 = 0o755) throws {
        try request(14) { p in
            p.put(path)
            p.put(UInt32(4))
            p.put(mode & 0o7777)
        }
    }

    func remove(_ path: String) throws {
        try request(13) { $0.put(path) }
    }

    func rmdir(_ path: String) throws {
        try request(15) { $0.put(path) }
    }

    func chmod(_ path: String, mode: UInt32) throws {
        try request(9) { p in
            p.put(path)
            p.put(UInt32(4))
            p.put(mode & 0o7777)
        }
    }

    func rename(from oldPath: String, to newPath: String, overwrite: Bool = false) throws {
        guard overwrite else {
            try request(18) { $0.put(oldPath); $0.put(newPath) }
            return
        }
        // Never unlink the destination. Even a failed reply can follow a committed rename.
        guard atomicRename else {
            throw Problem(L("This server does not support atomic replacement. Save the file under a new name.", "Сервер не поддерживает атомарную замену. Сохраните файл под новым именем."))
        }
        try request(200) { p in
            p.put("posix-rename@openssh.com")
            p.put(oldPath)
            p.put(newPath)
        }
    }

    func list(_ path: String) throws -> (String, [RemoteItem]) {
        guard var canonical = try request(16, 104, { $0.put(path) }),
              try canonical.u32() == 1 else { throw Problem(L("Directory not found.", "Каталог не найден.")) }
        let dir = try canonical.string()
        guard dir.hasPrefix("/"), dir.utf8.count <= 16384 else { throw Problem(L("Invalid SFTP path.", "Неверный путь SFTP.")) }
        let h = try handle(11, dir)
        defer { try? close(h) }
        var entries = [RemoteItem]()
        var names = Set<String>()
        var listingBudget = 32 * 1024 * 1024
        var packets = 0
        while var reply = try request(12, 104, { $0.put(h) }) {
            listingBudget -= reply.data.count
            packets += 1
            guard listingBudget >= 0, packets <= 10000 else { throw Problem(L("File list too large.", "Слишком большой список файлов.")) }
            let count = try reply.u32()
            if count == 0 { break }
            guard UInt64(count) * 12 <= UInt64(reply.remaining) else { throw Problem(L("Invalid SFTP file list.", "Некорректный список файлов SFTP.")) }
            for _ in 0..<count {
                let name = try reply.string()
                _ = try reply.blob()
                let entry = try reply.attrs(name: name)
                if name != ".", name != "..", !name.isEmpty, !name.contains("/"), names.insert(name).inserted {
                    guard name.utf8.count <= 4096 else { throw Problem(L("Filename too long.", "Слишком длинное имя файла.")) }
                    entries.append(entry)
                }
                guard entries.count < 100000 else { throw Problem(L("Too many files in this folder.", "Слишком много файлов в папке.")) }
            }
        }
        return (dir, entries.sorted { $0.folder != $1.folder ? $0.folder : $0.name.localizedStandardCompare($1.name) == .orderedAscending })
    }

    var checkpoint: (() throws -> Void)?

    private func fetchRange(handle h: Data, expected: UInt64, writeChunk: (UInt64, Data) throws -> Void, progress: (UInt64) -> Void) throws {
        var inFlight = [UInt32: (offset: UInt64, length: Int)]()
        var pendingShort = [(offset: UInt64, length: Int)]()
        var nextOffset: UInt64 = 0
        var received: UInt64 = 0
        var sawEOF = false

        func enqueue() throws {
            while inFlight.count < Self.pipelineDepth && !sawEOF {
                let req: (offset: UInt64, length: Int)
                if !pendingShort.isEmpty {
                    req = pendingShort.removeFirst()
                } else if nextOffset < expected {
                    let len = Int(min(UInt64(Self.chunkSize), expected - nextOffset))
                    req = (nextOffset, len)
                    nextOffset += UInt64(len)
                } else {
                    break
                }
                let id = try sendRequest(5) { p in
                    p.put(h)
                    p.put(req.offset)
                    p.put(UInt32(req.length))
                }
                inFlight[id] = req
            }
        }

        try enqueue()
        while !inFlight.isEmpty {
            try checkpoint?()
            var packet = try receivePacket()
            let type = try packet.number(UInt8.self)
            let id = try packet.u32()
            guard let req = inFlight.removeValue(forKey: id) else {
                throw Problem(L("Invalid SFTP response ID.", "Неверный номер ответа SFTP."))
            }
            if type == 101 {
                let code = try packet.u32()
                if code == 1 {
                    sawEOF = true
                    continue
                }
                let message = (try? packet.string()) ?? ""
                throw Problem("SFTP (\(code))  \(message)")
            }
            guard type == 103 else { throw Problem(L("Unexpected SFTP response.", "Неожиданный ответ SFTP.")) }
            let chunk = try packet.blob()
            guard !chunk.isEmpty, chunk.count <= req.length else { throw Problem(L("The file size changed.", "Размер файла изменился.")) }
            try writeChunk(req.offset, chunk)
            received += UInt64(chunk.count)
            progress(received)
            if chunk.count < req.length {
                pendingShort.append((req.offset + UInt64(chunk.count), req.length - chunk.count))
            }
            try enqueue()
        }

        if received != expected {
            throw Problem(L("Downloaded file size mismatch.", "Размер скачанного файла не совпадает."))
        }

        // Confirm EOF at expected offset so growing files are detected cleanly.
        if let extra = try request(5, 103, { $0.put(h); $0.put(expected); $0.put(UInt32(1)) }) {
            var e = extra
            if let data = try? e.blob(), !data.isEmpty {
                throw Problem(L("The file size changed.", "Размер файла изменился."))
            }
        }
    }

    func download(_ remote: String, to url: URL, expected: UInt64?, replace: Bool = true, progress: (UInt64) -> Void) throws {
        guard let expected else { throw Problem(L("The server did not report a file size. Download canceled.", "Сервер не сообщил размер файла. Скачивание отменено.")) }
        let h = try handle(3, remote, 1)
        defer { try? close(h) }
        let fm = FileManager.default
        // itemReplacementDirectory may create an empty destination on macOS.
        // Stage on the destination volume without touching the final name.
        let dir = url.deletingLastPathComponent().appendingPathComponent(".harbor-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: dir) }
        let tmp = dir.appendingPathComponent("payload")
        guard fm.createFile(atPath: tmp.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw Problem(L("Could not create the file.", "Не удалось создать файл."))
        }
        let out = try FileHandle(forWritingTo: tmp)
        var outClosed = false
        defer { if !outClosed { try? out.close() } }
        try fetchRange(handle: h, expected: expected, writeChunk: { offset, chunk in
            try out.seek(toOffset: offset)
            try out.write(contentsOf: chunk)
        }, progress: progress)
        try checkpoint?()
        try out.close()
        outClosed = true
        var dstStat = Darwin.stat()
        let dstExists = Darwin.lstat(url.path, &dstStat) == 0
        if replace && dstExists {
            if (dstStat.st_mode & S_IFMT) == S_IFLNK {
                guard Darwin.rename(tmp.path, url.path) == 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            } else {
                _ = try fm.replaceItemAt(url, withItemAt: tmp)
            }
        } else if renamex_np(tmp.path, url.path, UInt32(RENAME_EXCL)) != 0 {
            if errno == EEXIST {
                throw Problem(L("A file with this name already exists on your Mac.", "На Mac уже есть файл с таким именем."))
            }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private func writeAllPipelined(handle h: Data, readNext: () throws -> Data?, progress: (UInt64) -> Void) throws {
        var inFlight = Set<UInt32>()
        var offset: UInt64 = 0
        var acked: UInt64 = 0
        var sizes = [UInt32: UInt64]()
        var doneReading = false

        func drainOne() throws {
            var packet = try receivePacket()
            let type = try packet.number(UInt8.self)
            let id = try packet.u32()
            guard inFlight.remove(id) != nil, let sz = sizes.removeValue(forKey: id) else {
                throw Problem(L("Invalid SFTP response ID.", "Неверный номер ответа SFTP."))
            }
            guard type == 101 else { throw Problem(L("Unexpected SFTP response.", "Неожиданный ответ SFTP.")) }
            let code = try packet.u32()
            guard code == 0 else {
                let message = (try? packet.string()) ?? ""
                throw Problem("SFTP (\(code))  \(message)")
            }
            acked += sz
            progress(acked)
        }

        while !doneReading || !inFlight.isEmpty {
            do {
                try checkpoint?()
            } catch {
                // Consume outstanding write replies so CLOSE and REMOVE can clean up.
                for _ in 0..<inFlight.count { try drainOne() }
                throw error
            }
            while !doneReading && inFlight.count < Self.pipelineDepth {
                guard let bytes = try readNext(), !bytes.isEmpty else {
                    doneReading = true
                    break
                }
                let writeOffset = offset
                offset += UInt64(bytes.count)
                let id = try sendRequest(6) { p in
                    p.put(h)
                    p.put(writeOffset)
                    p.put(bytes)
                }
                inFlight.insert(id)
                sizes[id] = UInt64(bytes.count)
            }
            if !inFlight.isEmpty {
                try drainOne()
            }
        }
    }

    func upload(_ url: URL, to remote: String, overwrite: Bool = false, progress: (UInt64) -> Void) throws {
        let fd = Darwin.open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { throw Problem(L("Could not open the local file.", "Не удалось открыть локальный файл.")) }
        var st = Darwin.stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            Darwin.close(fd)
            throw Problem(L("Only regular files can be uploaded.", "Можно отправлять только обычные файлы."))
        }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try upload(file, to: remote, overwrite: overwrite, progress: progress)
    }

    func upload(_ file: FileHandle, to remote: String, overwrite: Bool, progress: (UInt64) -> Void) throws {
        try stream(to: remote, overwrite: overwrite, readNext: { try file.read(upToCount: Self.chunkSize) }, progress: progress)
    }

    // Pass bounded blocks directly from one SFTP connection to another.
    func forward(_ source: String, to recipient: SFTP, path: String, progress: (UInt64) -> Void) throws {
        let item = try lstat(source)
        guard item.regular, let size = item.size else { throw Problem(L("Regular files only", "Только обычные файлы")) }
        let input = try handle(3, source, 1)
        defer { try? close(input) }
        var offset: UInt64 = 0
        try recipient.stream(to: path, overwrite: false, readNext: {
            let count = UInt32(min(UInt64(Self.chunkSize), max(1, size - offset)))
            guard var reply = try self.request(5, 103, { $0.put(input); $0.put(offset); $0.put(count) }) else {
                if offset == size { return nil }
                throw Problem(L("Source truncated", "Исходный файл уменьшился"))
            }
            let data = try reply.blob()
            guard !data.isEmpty, data.count <= Int(count), UInt64(data.count) <= size - offset else {
                throw Problem(L("Source changed", "Исходный файл изменился"))
            }
            offset += UInt64(data.count)
            return data
        }, progress: progress)
    }

    private func stream(to remote: String, overwrite: Bool, readNext: () throws -> Data?, progress: (UInt64) -> Void) throws {
        guard let slash = remote.lastIndex(of: "/"), remote.last != "/" else {
            throw Problem(L("SFTP path not allowed.", "Недопустимый путь SFTP."))
        }
        let tmp = String(remote[...slash]) + ".harbor-" + UUID().uuidString
        let h = try handle(3, tmp, 2 | 8 | 32)
        var closed = false
        do {
            guard var attrs = try request(8, 105, { $0.put(h) }) else {
                throw Problem(L("Could not verify permissions.", "Не удалось проверить права."))
            }
            let created = try attrs.attrs(name: tmp)
            guard created.regular, created.mode & 0o077 == 0 else {
                throw Problem(L("The server did not confirm owner-only permissions. Upload canceled.", "Сервер не подтвердил закрытые права на файл. Отправка отменена."))
            }
            try writeAllPipelined(handle: h, readNext: readNext, progress: progress)
            try checkpoint?()
            closed = true
            try close(h)
            try rename(from: tmp, to: remote, overwrite: overwrite)
        } catch {
            if !closed { try? close(h) }
            if !isCancelled { _ = try? remove(tmp) }
            throw error
        }
    }

    func readBytes(_ remote: String, maxBytes: UInt64) throws -> Data {
        let item = try lstat(remote)
        guard item.regular else { throw Problem(L("Only regular text files can be edited.", "Редактировать можно только обычные текстовые файлы.")) }
        guard let expected = item.size else { throw Problem(L("The server did not report a file size.", "Сервер не сообщил размер файла.")) }
        guard expected <= maxBytes else {
            throw Problem(L("File exceeds the size limit. Download it to your Mac.", "Файл превышает лимит размера. Скачайте его на Mac."))
        }
        let h = try handle(3, remote, 1)
        defer { try? close(h) }
        var bytes = [UInt8](repeating: 0, count: Int(expected))
        try fetchRange(handle: h, expected: expected, writeChunk: { offset, chunk in
            let start = Int(offset)
            bytes.replaceSubrange(start..<(start + chunk.count), with: chunk)
        }, progress: { _ in })
        return Data(bytes)
    }

    func readText(_ remote: String, maxBytes: UInt64 = 1_048_576) throws -> String {
        let bytes = try readBytes(remote, maxBytes: maxBytes)
        guard !bytes.contains(0), let text = String(bytes: bytes, encoding: .utf8) else {
            throw Problem(L("This file contains binary data or is not encoded in UTF-8.", "Файл содержит двоичные данные или не в кодировке UTF-8."))
        }
        return text
    }

    func writeText(_ text: String, to remote: String) throws {
        guard let slash = remote.lastIndex(of: "/"), remote.last != "/" else {
            throw Problem(L("SFTP path not allowed.", "Недопустимый путь SFTP."))
        }
        let existingMode: UInt32? = (try? lstat(remote)).flatMap { $0.regular ? ($0.mode & 0o777) : nil }
        let payload = Data(text.utf8)
        let tmp = String(remote[...slash]) + ".harbor-" + UUID().uuidString
        let h = try handle(3, tmp, 2 | 8 | 32)
        var closed = false
        do {
            guard var attrs = try request(8, 105, { $0.put(h) }) else {
                throw Problem(L("Could not verify permissions.", "Не удалось проверить права."))
            }
            let created = try attrs.attrs(name: tmp)
            guard created.regular, created.mode & 0o077 == 0 else {
                throw Problem(L("The server did not confirm owner-only permissions. Save canceled.", "Сервер не подтвердил закрытые права на файл. Сохранение отменено."))
            }
            var cursor = 0
            try writeAllPipelined(handle: h, readNext: {
                guard cursor < payload.count else { return nil }
                let end = min(cursor + Self.chunkSize, payload.count)
                defer { cursor = end }
                return payload.subdata(in: cursor..<end)
            }, progress: { _ in })
            if let existingMode, existingMode != 0o600 {
                try request(10) { p in
                    p.put(h)
                    p.put(UInt32(4))
                    p.put(existingMode)
                }
            }
            closed = true
            try close(h)
            try rename(from: tmp, to: remote, overwrite: true)
        } catch {
            if !closed { try? close(h) }
            if !isCancelled { _ = try? remove(tmp) }
            throw error
        }
    }
}

struct EditingFile: Identifiable {
    let id = UUID()
    let path: String
    let name: String
    var content: String
    let original: String
    var keepBackup = true

    init(path: String, name: String, content: String) {
        self.path = path
        self.name = name
        self.content = content
        original = content
    }
}

// Own the mutable document independently of the sheet. SwiftUI can remove
// the entire workspace on lock without calling the sheet's onDisappear.
final class EditorDraft: ObservableObject, Identifiable {
    @Published var file: EditingFile
    var id: UUID { file.id }
    init(_ file: EditingFile) { self.file = file }
}

final class FileStore: ObservableObject {
    var profileID: UUID?
    @Published var selectedName: String?
    @Published var path = "." {
        didSet { if !path.utf8.elementsEqual(oldValue.utf8) { selectedName = nil } }
    }
    @Published var items = [RemoteItem]() {
        didSet {
            if let selectedName, !items.contains(where: { $0.name.utf8.elementsEqual(selectedName.utf8) }) {
                self.selectedName = nil
            }
        }
    }
    @Published var busy = false {
        didSet {
            if !busy && pendingPath != nil { scheduleFollow() }
        }
    }
    private var pendingPath: String?
    private var followWork: DispatchWorkItem?

    func follow(_ directory: String?) {
        pendingPath = directory
        scheduleFollow()
    }

    private func scheduleFollow() {
        followWork?.cancel()
        followWork = nil
        guard pendingPath != nil, !busy, draft == nil, preview == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.busy, self.draft == nil, self.preview == nil, let directory = self.pendingPath else { return }
            self.pendingPath = nil
            if !self.loaded || self.path != directory { self.load(directory) }
        }
        followWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }
    @Published var loaded = false
    @Published var status = ""
    @Published var progressFraction: Double?
    @Published var problem: String?
    @Published var draft: EditorDraft? {
        didSet { if draft == nil && pendingPath != nil { scheduleFollow() } }
    }
    @Published var preview: FilePreview? {
        didSet { if preview == nil && pendingPath != nil { scheduleFollow() } }
    }
    let host: String, socket: String
    let transfers = TransferQueue()
    private var channel: SFTP?
    private var lastProgressUpdate: CFAbsoluteTime = 0
    init(host: String, socket: String) { self.host = host; self.socket = socket }
    func cancel() { channel?.cancel() }
    func child(_ name: String) -> String { path == "/" ? "/" + name : path + "/" + name }

    private func reportProgress(done: UInt64, total: UInt64?, label: String? = nil) {
        let now = CFAbsoluteTimeGetCurrent()
        let isComplete = total.map { done >= $0 } ?? false
        guard isComplete || now - lastProgressUpdate >= 0.08 else { return }
        lastProgressUpdate = now
        let text = ByteCountFormatter.string(fromByteCount: Int64(clamping: done), countStyle: .file)
        let frac = total.flatMap { $0 > 0 ? min(1.0, Double(done) / Double($0)) : nil }
        DispatchQueue.main.async {
            self.status = label.map { "\($0) \(text)" } ?? text
            self.progressFraction = frac
        }
    }

    func load(_ folder: String, operation: ((SFTP, @escaping (UInt64) -> Void) throws -> Void)? = nil) {
        guard !busy else { return }
        busy = true
        status = L("Loading…", "Загрузка…")
        progressFraction = nil
        lastProgressUpdate = 0
        do {
            let client = try SFTP(host: host, socket: socket)
            channel = client
            DispatchQueue.global(qos: .userInitiated).async {
                defer {
                    client.stop()
                    DispatchQueue.main.async {
                        if self.channel === client { self.channel = nil }
                    }
                }
                do {
                    try client.start()
                    try operation?(client) { count in
                        self.reportProgress(done: count, total: nil)
                    }
                    let (dir, entries) = try client.list(folder)
                    DispatchQueue.main.async {
                        self.path = dir
                        self.items = entries
                        self.busy = false
                        self.loaded = true
                        self.progressFraction = nil
                        self.status = operation == nil ? "" : L("Done", "Готово")
                    }
                } catch is SFTPCancelled {
                    DispatchQueue.main.async {
                        self.busy = false
                        self.progressFraction = nil
                        self.status = L("Canceled", "Отменено")
                    }
                } catch {
                    DispatchQueue.main.async {
                        self.busy = false
                        self.progressFraction = nil
                        self.status = ""
                        self.problem = error.localizedDescription
                    }
                }
            }
        } catch {
            busy = false
            progressFraction = nil
            status = ""
            problem = error.localizedDescription
        }
    }

    private func localFileSize(_ url: URL) -> UInt64? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let n = attrs[.size] as? NSNumber else { return nil }
        return n.uint64Value
    }

    // Terminal output can change the directory while a confirmation is open.
    // Never apply an old selection to a different directory.
    func stillIn(_ directory: String) -> Bool {
        guard path.utf8.elementsEqual(directory.utf8), !busy else {
            problem = L("The directory is changing or has changed. Check the path and try again.",
                        "Папка меняется или уже изменилась. Проверьте путь и повторите действие.")
            return false
        }
        return true
    }

    func upload(urls: [URL]? = nil, queued: Bool = false, confirmedDrop: Bool = false) {
        let targetDir = path
        let selected: [URL]
        if let urls {
            selected = urls.filter(\.isFileURL)
        } else {
            let panel = NSOpenPanel()
            panel.prompt = L("Upload", "Отправить")
            panel.allowsMultipleSelection = true
            panel.canChooseDirectories = queued
            guard panel.runModal() == .OK else { return }
            selected = panel.urls
        }
        guard !selected.isEmpty, stillIn(targetDir) else { return }
        let folders = Set(selected.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true })
        if !folders.isEmpty {
            guard queued else { problem = L("Enable the transfer queue to upload folders.", "Для отправки папок включите очередь."); return }
            if !confirmedDrop {
                let alert = NSAlert()
                alert.messageText = L("Upload folders including hidden files?", "Загрузить папки вместе со скрытыми файлами?")
                alert.informativeText = folders.prefix(5).map { RemoteItem.display($0.path) }.joined(separator: "\n") +
                    "\n→ \(host)  \(RemoteItem.display(targetDir))"
                alert.addButton(withTitle: L("Cancel", "Отмена"))
                alert.addButton(withTitle: L("Upload", "Отправить"))
                guard alert.runModal() == .alertSecondButtonReturn, stillIn(targetDir) else { return }
            }
        }
        let existingNames = Set(items.map(\.name))
        let conflicts = selected.filter { existingNames.contains($0.lastPathComponent) }
        guard Set(selected.map(\.lastPathComponent)).count == selected.count else {
            problem = L("The selected files share a name. Upload them separately.", "У выбранных файлов совпадают имена. Отправьте их по отдельности.")
            return
        }
        var overwrite = false
        var filesToSend = selected
        if !conflicts.isEmpty {
            let alert = NSAlert()
            alert.messageText = conflicts.count == 1
                ? L("“\(RemoteItem.display(conflicts[0].lastPathComponent))” already exists", "Файл «\(RemoteItem.display(conflicts[0].lastPathComponent))» уже существует")
                : L("\(conflicts.count) files already exist on the server", "\(conflicts.count) файлов уже существуют на сервере")
            alert.informativeText = L("Choose how to handle duplicate names.", "Выберите действие для совпадающих имён.")
            alert.addButton(withTitle: L("Cancel", "Отмена"))
            alert.addButton(withTitle: L("Replace", "Заменить"))
            if selected.count > conflicts.count {
                alert.addButton(withTitle: L("Skip Existing", "Пропустить существующие"))
            }
            let reply = alert.runModal()
            if reply == .alertSecondButtonReturn {
                overwrite = true
            } else if reply == .alertThirdButtonReturn {
                filesToSend = selected.filter { !existingNames.contains($0.lastPathComponent) }
            } else {
                return
            }
        }
        guard !filesToSend.isEmpty, stillIn(targetDir) else { return }
        if queued {
            for url in filesToSend {
                let target = child(url.lastPathComponent)
                let replace = overwrite && existingNames.contains(url.lastPathComponent)
                enqueue("↑ " + RemoteItem.display(url.lastPathComponent)) { worker in
                    try worker.upload(url, to: target, overwrite: replace, directory: folders.contains(url))
                }
            }
            return
        }
        let totalCount = filesToSend.count
        load(targetDir) { client, _ in
            for (index, url) in filesToSend.enumerated() {
                let dest = targetDir == "/" ? "/" + url.lastPathComponent : targetDir + "/" + url.lastPathComponent
                let totalSize = self.localFileSize(url)
                let prefix = totalCount > 1 ? "\(index + 1)/\(totalCount):" : nil
                try client.upload(url, to: dest, overwrite: overwrite && existingNames.contains(url.lastPathComponent)) { count in
                    self.reportProgress(done: count, total: totalSize, label: prefix)
                }
            }
        }
    }

    func openItem(_ item: RemoteItem) {
        if item.folder {
            load(child(item.name))
            return
        }
        if item.symlink {
            let target = child(item.name)
            guard !busy else { return }
            busy = true
            status = L("Checking link…", "Проверка ссылки…")
            do {
                let client = try SFTP(host: host, socket: socket)
                channel = client
                DispatchQueue.global(qos: .userInitiated).async {
                    defer {
                        client.stop()
                        DispatchQueue.main.async {
                            if self.channel === client { self.channel = nil }
                        }
                    }
                    do {
                        try client.start()
                        let resolved = try client.stat(target)
                        if resolved.folder {
                            let (dir, entries) = try client.list(target)
                            DispatchQueue.main.async {
                                self.path = dir
                                self.items = entries
                                self.busy = false
                                self.loaded = true
                                self.status = ""
                            }
                        } else if resolved.regular {
                            DispatchQueue.main.async {
                                self.busy = false
                                self.status = ""
                                self.download(RemoteItem(name: item.name, size: resolved.size, mode: resolved.mode, mtime: resolved.mtime))
                            }
                        } else {
                            DispatchQueue.main.async {
                                self.busy = false
                                self.status = ""
                                self.problem = L("This link points to an unsupported file type.", "Ссылка указывает на неподдерживаемый тип файла.")
                            }
                        }
                    } catch {
                        DispatchQueue.main.async {
                            self.busy = false
                            self.status = ""
                            if !(error is SFTPCancelled) { self.problem = error.localizedDescription }
                        }
                    }
                }
            } catch {
                busy = false
                status = ""
                problem = error.localizedDescription
            }
            return
        }
        if item.regular {
            download(item)
        }
    }

    func sendToMac(_ item: RemoteItem, folder: MacFolder) {
        guard !busy, !folder.loading else { return }
        do {
            let directory = folder.url
            let destination = try MacFolder.destination(item, in: directory)
            let source = child(item.name)
            load(path) { client, _ in
                let current = try client.lstat(source)
                guard current.regular else { throw Problem(L("The file changed. Refresh the list.", "Файл изменился. Обновите список.")) }
                try client.download(source, to: destination, expected: current.size, replace: false) { count in
                    self.reportProgress(done: count, total: current.size)
                }
                DispatchQueue.main.async { if folder.url == directory { folder.load() } }
            }
        } catch { problem = error.localizedDescription }
    }

    func download(_ item: RemoteItem, queued: Bool = false) {
        let directory = path
        let panel = NSSavePanel()
        panel.nameFieldStringValue = item.displayName.replacingOccurrences(of: ":", with: "_")
        guard panel.runModal() == .OK, let url = panel.url, stillIn(directory) else { return }
        let source = child(item.name)
        var st = Darwin.stat()
        let approvedReplacement = lstat(url.path, &st) == 0
        if queued && item.regular {
            enqueue("↓ " + item.displayName) { worker in
                try worker.download(source, to: url, replace: approvedReplacement)
            }
            return
        }
        load(path) { client, _ in
            let freshSize = (try? client.stat(source).size) ?? item.size
            try client.download(source, to: url, expected: freshSize, replace: approvedReplacement) { count in
                self.reportProgress(done: count, total: freshSize)
            }
        }
    }

    func previewItem(_ item: RemoteItem) { editText(item, previewOnly: true) }

    func editText(_ item: RemoteItem, previewOnly: Bool = false) {
        guard !busy else { return }
        let target = child(item.name)
        busy = true
        status = L("Opening…", "Открытие…")
        do {
            let client = try SFTP(host: host, socket: socket)
            channel = client
            DispatchQueue.global(qos: .userInitiated).async {
                defer {
                    client.stop()
                    DispatchQueue.main.async {
                        if self.channel === client { self.channel = nil }
                    }
                }
                do {
                    try client.start()
                    if previewOnly {
                        let data = try client.readBytes(target, maxBytes: 8 * 1024 * 1024)
                        let result = try FilePreview(name: item.displayName, data: data)
                        DispatchQueue.main.async {
                            self.busy = false
                            self.status = ""
                            self.preview = result
                        }
                        return
                    }
                    let text = try client.readText(target)
                    DispatchQueue.main.async {
                        self.busy = false
                        self.status = ""
                        self.draft = EditorDraft(EditingFile(path: target, name: item.displayName, content: text))
                    }
                } catch is SFTPCancelled {
                    DispatchQueue.main.async { self.busy = false; self.status = "" }
                } catch {
                    DispatchQueue.main.async { self.busy = false; self.status = ""; self.problem = error.localizedDescription }
                }
            }
        } catch {
            busy = false
            status = ""
            problem = error.localizedDescription
        }
    }

    func saveText(_ file: EditingFile, backup: Bool = false) {
        guard !busy, draft?.id == file.id else { return }
        guard file.content.utf8.count <= 1_048_576 else { problem = L("The editor limit is 1 MB.", "Лимит редактора — 1 МБ."); return }
        load(path) { client, _ in
            try client.saveEdit(file, backup: backup)
            DispatchQueue.main.async { if self.draft?.id == file.id { self.draft = nil } }
        }
    }

    func createFolder(name: String) {
        let clean = name.clean
        guard !clean.isEmpty, !clean.contains("/"), clean != ".", clean != ".." else {
            problem = L("Enter a valid folder name without a slash.", "Укажите корректное имя папки без символа /.")
            return
        }
        let target = child(clean)
        load(path) { client, _ in
            try client.mkdir(target)
        }
    }

    func renameItem(_ item: RemoteItem, to newName: String) {
        let clean = newName.clean
        guard !clean.isEmpty, !clean.contains("/"), clean != ".", clean != ".." else {
            problem = L("Enter a valid new name without a slash.", "Укажите корректное новое имя без символа /.")
            return
        }
        guard clean != item.name else { return }
        let src = child(item.name)
        let dst = child(clean)
        load(path) { client, _ in
            try client.rename(from: src, to: dst, overwrite: false)
        }
    }

    func deleteItem(_ item: RemoteItem) {
        let target = child(item.name)
        load(path) { client, _ in
            if item.folder { try client.rmdir(target) }
            else { try client.remove(target) }
        }
    }

    func chmodItem(_ item: RemoteItem, octal: String) {
        let clean = octal.clean
        guard clean.matches(#"\A[0-7]{3,4}\z"#), let mode = UInt32(clean, radix: 8) else {
            problem = L("Enter octal permissions, such as 600, 644 or 755.", "Укажите права в восьмеричном формате, например 600, 644 или 755.")
            return
        }
        let target = child(item.name)
        load(path) { client, _ in
            try client.chmod(target, mode: mode)
        }
    }
}

struct RemoteFileRow: View {
    let item: RemoteItem
    @Binding var selection: String?
    let activate: () -> Void

    private var label: some View {
        HStack(spacing: 6) {
            Image(systemName: item.folder ? "folder.fill" : item.symlink ? "arrowshape.turn.up.right" : "doc")
                .foregroundStyle(item.folder ? Color.accent : item.symlink ? Color.orange : .secondary)
                .frame(width: 16)
            Text(item.displayName).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 4)
            if item.regular {
                Text(item.formattedSize).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            } else if item.symlink {
                Text(L("link", "ссылка")).font(.caption2).foregroundStyle(.secondary)
            }
        }.padding(.vertical, 4).padding(.horizontal, 4).contentShape(Rectangle())
    }

    var body: some View {
        let selected = selection == item.id
        Group {
            if item.folder {
                Button(action: activate) { label }.buttonStyle(.plain)
            } else {
                label
                    .background(selected ? Color.accent.opacity(0.2) : .clear, in: RoundedRectangle(cornerRadius: 5))
                    .onTapGesture { selection = item.id }
                    .simultaneousGesture(TapGesture(count: 2).onEnded { activate() })
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityAction { selection = item.id }
                    .accessibilityAction(named: Text(item.symlink ? L("Open", "Открыть") : L("Download", "Скачать"))) { activate() }
                    .disabled(!item.regular && !item.symlink)
            }
        }
        .help("\(item.displayName)  ·  \(item.permissionsText) (\(item.octalMode))")
    }
}

struct FilePane: View {
    @EnvironmentObject var ws: Workspace
    @ObservedObject var store: FileStore
    @Binding var followTerminal: Bool
    var local: MacFolder? = nil
    var onInsertPath: (String) -> Void = { _ in }
    @State private var hidden = false
    @State private var filter = ""
    @FocusState private var listFocused: Bool
    @State private var choosing = false
    @State private var marked = Set<String>()
    private var queued: Bool { ws.features.enabled(.transfers) }
    @State private var pathDraft = "."
    @State private var dropTarget = false
    @State private var confirmationPath = ""
    @State private var showNewFolder = false
    @State private var newFolderName = ""
    @State private var renaming: RemoteItem?
    @State private var renameDraft = ""
    @State private var chmodTarget: RemoteItem?
    @State private var chmodDraft = "644"
    @State private var deleting: RemoteItem?

    private var visibleItems: [RemoteItem] {
        store.items.filter { item in
            (hidden || !item.name.hasPrefix(".")) &&
            (filter.clean.isEmpty || item.displayName.localizedCaseInsensitiveContains(filter.clean))
        }
    }

    private func activate(_ item: RemoteItem, in directory: String) {
        guard store.stillIn(directory), store.items.contains(item) else { return }
        if choosing && queued { mark(item) }
        else if item.regular, let local {
            if queued { store.receive([item], local: local) }
            else { store.sendToMac(item, folder: local) }
        } else if item.regular { store.download(item, queued: queued) }
        else { store.openItem(item) }
    }

    private func fileRow(_ item: RemoteItem, in directory: String) -> some View {
        HStack(spacing: 3) {
            if choosing && queued && (item.folder || item.regular) {
                Button { mark(item) } label: { Image(systemName: marked.contains(item.id) ? "checkmark.circle.fill" : "circle") }
                    .buttonStyle(.plain)
            }
            RemoteFileRow(item: item, selection: Binding(get: { store.selectedName }, set: {
                store.selectedName = $0
                listFocused = true
            })) { activate(item, in: directory) }
            if ws.features.enabled(.drag), item.regular {
                DragGrip(store: store, item: item).frame(width: 19, height: 22)
                    .help(L("Drag to Finder, Mac pane or another SSH tab", "Перетащите в Finder, на Mac или другую вкладку SSH"))
            }
        }
        .contextMenu {
            if item.folder {
                if queued {
                    Button(L("Download Folder…", "Скачать папку…")) { store.receive([item], local: local) }
                } else { EnableFeature(feature: .transfers) }
            }
            if item.folder || item.symlink {
                Button(L("Open", "Открыть")) { store.openItem(item) }
            }
            if item.regular {
                if ws.features.enabled(.preview) {
                    Button(L("Quick Preview · Space", "Быстрый просмотр · Пробел")) { store.previewItem(item) }
                } else { EnableFeature(feature: .preview) }
                if let local { Button(L("Download to Mac Folder", "В папку на Mac")) {
                    if queued { store.receive([item], local: local) } else { store.sendToMac(item, folder: local) }
                } }
                Button(L("Download…", "Скачать…")) { store.download(item, queued: queued) }
                Button(L("Edit Text…", "Редактировать текст…")) { store.editText(item) }
                if !ws.features.enabled(.editor) { EnableFeature(feature: .editor) }
                if !ws.features.enabled(.drag) { EnableFeature(feature: .drag) }
            }
            Divider()
            Button(L("Insert Path in Terminal", "Вставить путь в терминал")) { onInsertPath(store.child(item.name)) }
            Button(L("Copy Path", "Копировать путь")) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(store.child(item.name), forType: .string)
            }
            Divider()
            Button(L("Rename…", "Переименовать…")) { confirmationPath = directory; renameDraft = item.name; renaming = item }
            Button(L("Permissions (chmod)…", "Права доступа (chmod)…")) { confirmationPath = directory; chmodDraft = String(format: "%03o", item.mode & 0o777); chmodTarget = item }
            Button(item.folder ? L("Delete Empty Folder…", "Удалить пустую папку…") : L("Delete…", "Удалить…"), role: .destructive) { confirmationPath = directory; deleting = item }
        }
    }

    private func mark(_ item: RemoteItem) {
        if !marked.insert(item.id).inserted { marked.remove(item.id) }
    }

    var body: some View {
        let directory = store.path
        let visible = visibleItems
        let batch = visible.filter { marked.contains($0.id) }
        let selected = visible.first { $0.id == store.selectedName && $0.regular }
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                if let id = store.profileID, ws.library.hosts.contains(where: { $0.id == id }) { FolderStars(store: store, id: id) }
                IconButton(icon: "arrow.up", hint: L("Up One Level", "На уровень выше")) { store.load(store.child("..")) }
                TextField(L("Path", "Путь"), text: $pathDraft)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.caption, design: .monospaced))
                    .onSubmit {
                        let next = pathDraft.clean
                        if !next.isEmpty { store.load(next) }
                    }
                    .help(RemoteItem.display(store.path))
                IconButton(icon: "arrow.clockwise", hint: L("Refresh", "Обновить")) { store.load(store.path) }
            }
            HStack(spacing: 4) {
                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass").font(.caption2).foregroundStyle(.secondary)
                    TextField(L("Filter", "Фильтр"), text: $filter).textFieldStyle(.plain).font(.caption)
                    if !filter.isEmpty {
                        Button { filter = "" } label: { Image(systemName: "xmark.circle.fill").font(.caption2) }.buttonStyle(.plain)
                    }
                }.padding(.horizontal, 6).padding(.vertical, 4).background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
                if queued {
                    IconButton(icon: choosing ? "checkmark.circle.fill" : "checklist", hint: L("Select files and folders", "Выбрать файлы и папки")) {
                        choosing.toggle(); marked.removeAll()
                    }
                }
                IconButton(icon: "folder.badge.plus", hint: L("New Folder", "Новая папка")) { confirmationPath = directory; newFolderName = ""; showNewFolder = true }
                IconButton(icon: hidden ? "eye" : "eye.slash", hint: L("Hidden Files", "Скрытые файлы")) { hidden.toggle() }
                IconButton(icon: followTerminal ? "link.circle.fill" : "link.circle", hint: L("Follow Terminal Directory", "Следовать за каталогом терминала")) {
                    followTerminal.toggle()
                }.foregroundStyle(followTerminal ? Color.accent : .secondary)
            }
            Divider()
            ScrollView {
                LazyVStack(spacing: 2) {
                    if visible.isEmpty && !store.busy {
                        Text(store.items.isEmpty ? L("Empty folder", "Папка пуста") : L("No results", "Ничего не найдено"))
                            .font(.caption).foregroundStyle(.secondary).padding(.vertical, 16)
                    }
                    ForEach(visible) { item in
                        fileRow(item, in: directory)
                    }
                }
                // Keep keyboard focus on the list, independent of lazy row reuse.
                .focusable()
                .focused($listFocused)
                .focusEffectDisabled()
                .onKeyPress(.space) {
                    guard ws.features.enabled(.preview), let selected, !ws.locked, !store.busy else { return .ignored }
                    store.previewItem(selected)
                    return .handled
                }
            }
            .overlay {
                if dropTarget {
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.accent, style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
                        .background(Color.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                guard ws.features.enabled(.drag), !ws.locked, store.loaded, !store.busy, !urls.isEmpty else { return false }
                store.confirmDrop(urls, queued: queued)
                return true
            } isTargeted: { dropTarget = $0 }
            Divider()
            if store.busy, let frac = store.progressFraction {
                ProgressView(value: frac).progressViewStyle(.linear)
            }
            HStack {
                Button(L("Upload", "Отправить"), systemImage: "arrow.up.doc") { store.upload(queued: queued) }
                Spacer()
                if choosing && queued {
                    Button(L("Download", "Скачать") + " (\(batch.count))") {
                        store.receive(batch, local: local)
                        marked = []; choosing = false
                    }.disabled(batch.isEmpty)
                } else if let selected, !store.busy {
                    Button(local == nil ? L("Download…", "Скачать…") : L("To Mac", "На Mac"),
                           systemImage: local == nil ? "arrow.down.doc" : "arrow.left") {
                        activate(selected, in: directory)
                    }.disabled(local?.loading == true)
                } else {
                    if store.busy { ProgressView().controlSize(.small) }
                    Text(store.status).font(.caption).lineLimit(1)
                }
            }
        }
        .disabled(store.busy)
        .safeAreaInset(edge: .bottom) { QueueBar(queue: store.transfers) }
        .padding(12)
        .safeAreaInset(edge: .bottom) {
            if store.busy {
                Button(L("Cancel Operation", "Прервать операцию")) { store.cancel() }
                    .controlSize(.small).padding(.bottom, 8)
            }
        }
        .onAppear {
            pathDraft = RemoteItem.display(store.path)
            if !store.loaded { store.load(store.path) }
        }
        .onChange(of: queued) { _, _ in marked = []; choosing = false }
        .onChange(of: store.path) { _, value in
            marked = []
            pathDraft = RemoteItem.display(value)
        }
        .alert("SFTP", isPresented: Binding(get: { store.draft == nil && store.problem != nil }, set: { _ in store.problem = nil })) {} message: {
            Text(store.problem ?? "")
        }
        .alert(L("New Folder", "Новая папка"), isPresented: $showNewFolder) {
            TextField(L("Folder name", "Имя папки"), text: $newFolderName)
            Button(L("Cancel", "Отмена"), role: .cancel) {}
            Button(L("Create", "Создать")) { if store.stillIn(confirmationPath) { store.createFolder(name: newFolderName) } }
        }
        .alert(L("Rename", "Переименовать"), isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { item in
            TextField(L("New name", "Новое имя"), text: $renameDraft)
            Button(L("Cancel", "Отмена"), role: .cancel) {}
            Button(L("Save", "Сохранить")) { if store.stillIn(confirmationPath) { store.renameItem(item, to: renameDraft) } }
        }
        .alert(L("Permissions (chmod)", "Права доступа (chmod)"), isPresented: Binding(get: { chmodTarget != nil }, set: { if !$0 { chmodTarget = nil } }), presenting: chmodTarget) { item in
            TextField(L("For example, 600, 644, 755", "Например, 600, 644, 755"), text: $chmodDraft)
            Button(L("Cancel", "Отмена"), role: .cancel) {}
            Button(L("Apply", "Применить")) { if store.stillIn(confirmationPath) { store.chmodItem(item, octal: chmodDraft) } }
        } message: { item in
            Text(L("Current permissions for “\(item.displayName)”: \(item.permissionsText) (\(item.octalMode))", "Текущие права «\(item.displayName)»: \(item.permissionsText) (\(item.octalMode))"))
        }
        .alert(L("Delete on server?", "Удалить на сервере?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { item in
            Button(L("Cancel", "Отмена"), role: .cancel) {}
            Button(L("Delete", "Удалить"), role: .destructive) { if store.stillIn(confirmationPath) { store.deleteItem(item) } }
        } message: { item in
            Text(item.folder ? L("This will delete the empty folder “\(item.displayName)”.", "Пустая папка «\(item.displayName)» будет удалена.") : L("This will permanently delete “\(item.displayName)”.", "Файл «\(item.displayName)» будет удалён без возможности восстановления."))
        }
        .sheet(item: $store.preview) { preview in PreviewSheet(preview: preview) }
        .sheet(item: $store.draft) { draft in
            RemoteEditorSheet(store: store, draft: draft, enhanced: ws.features.enabled(.editor))
        }
    }
}

struct RemoteEditorSheet: View {
    @ObservedObject var store: FileStore
    @Environment(\.dismiss) var dismiss
    @ObservedObject var draft: EditorDraft
    private var file: EditingFile { draft.file }
    var enhanced: Bool
    @State private var findRequest = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                BadgeIcon(icon: "doc.text")
                VStack(alignment: .leading, spacing: 2) {
                    Text(file.name).font(.headline)
                    Text(RemoteItem.display(file.path)).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                Text(L("\(file.content.utf8.count) bytes", "\(file.content.utf8.count) байт")).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            if enhanced {
                HStack {
                    Toggle(L("Back up on this Mac before saving", "Копия на Mac перед сохранением"), isOn: $draft.file.keepBackup)
                        .help(L("Unencrypted, owner-only copy in Application Support", "Незашифрованная копия в Application Support с доступом только владельцу"))
                    Button(L("Backups", "Копии")) {
                        do { NSWorkspace.shared.open(try EditorBackup.folder()) } catch { store.problem = error.localizedDescription }
                    }
                    Spacer()
                    Button(L("Find", "Найти"), systemImage: "magnifyingglass") { findRequest += 1 }.keyboardShortcut("f")
                }
                CodeEditor(text: $draft.file.content, findRequest: findRequest)
                    .frame(minHeight: 305)
            } else {
                TextEditor(text: $draft.file.content).font(.system(size: 13, design: .monospaced)).frame(minHeight: 340)
            }
            HStack {
                Text(store.busy ? L("Saving…", "Сохранение…") : L("UTF-8 · Atomic file replacement", "UTF-8 · Атомарная замена файла")).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(L("Cancel", "Отмена")) { store.draft = nil; dismiss() }.keyboardShortcut(.cancelAction)
                Button(L("Save", "Сохранить")) { store.saveText(file, backup: enhanced && file.keepBackup) }.buttonStyle(Primary()).keyboardShortcut("s", modifiers: .command)
            }
        }
        .padding(22)
        .frame(width: 680, height: 470)
        .disabled(store.busy).interactiveDismissDisabled(store.busy)
        .alert("SFTP", isPresented: Binding(get: { store.problem != nil }, set: { _ in store.problem = nil })) {} message: { Text(store.problem ?? "") }
    }
}
