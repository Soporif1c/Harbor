import SwiftUI
import XCTest
@testable import Harbor

final class FeatureTests: XCTestCase {
    let fm = FileManager.default
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("HarborFeatures-" + UUID().uuidString)
    let suite = "Harbor.Features." + UUID().uuidString
    override func setUpWithError() throws {
        try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    }
    override func tearDownWithError() throws {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        try fm.removeItem(at: dir)
    }
    private func localSFTP() throws -> SFTP {
        let c = try SFTP(host: "", socket: "", localTest: dir)
        try c.start()
        return c
    }

    @MainActor func testPreferencesAndLayout() throws {
        _ = NSApplication.shared
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let ws = Workspace(defaults: defaults)
        XCTAssertEqual(Feature.allCases.count, 10)
        XCTAssertFalse(ws.features.enabled(.restore))
        ws.restoreLayout()
        ws.features.set(.restore, true)
        ws.features.set(.charts, false)
        let host = Host(address: "harbor.invalid", login: "demo")
        ws.library.hosts = [host]
        ws.features.colors[host.id] = .red
        ws.features.toggle("/opt", host: host.id)
        ws.features.toggle("relative", host: host.id)
        ws.open(host)
        let first = try XCTUnwrap(ws.current)
        ws.open()
        let second = try XCTUnwrap(ws.current)
        ws.divide(with: first, sideBySide: false)
        ws.tabs.append(try Session(.command(RemoteAction(host: host, title: "Test", command: "printf test"))))
        ws.rememberLayout()
        let encoded = try XCTUnwrap(defaults.data(forKey: "layout.v1"))
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains(host.address))
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("printf"))
        let restored = Workspace(defaults: defaults)
        restored.locked = true
        restored.restoreLayout()
        XCTAssertTrue(restored.tabs.isEmpty)
        restored.locked = false
        restored.restoreLayout()
        restored.restoreLayout()
        XCTAssertEqual(restored.tabs.map(\.id), [first.id, second.id])
        XCTAssertEqual(restored.current?.id, first.id)
        XCTAssertEqual(restored.split?.second, first.id)
        XCTAssertEqual(restored.split?.sideBySide, false)
        XCTAssertEqual(restored.features.directories[host.id], ["/opt"])
        XCTAssertNil(restored.features.directories[UUID()])
        XCTAssertEqual(restored.features.colors[host.id], .red)
        XCTAssertFalse(restored.features.enabled(.charts))
        XCTAssertFalse(restored.tabs.contains(where: { $0.started }))
        restored.features.set(.restore, false)
        XCTAssertNil(defaults.object(forKey: "layout.v1"))
    }

    func testManagerCommandsAreRestrictedToKnownActionsAndIDs() throws {
        let id = String(repeating: "a", count: 64)
        let list = try ServerTool.docker.list("\(id) web running\n\(id) web running\ngarbage\nHARBOR_OK\n")
        XCTAssertEqual(list, [ServiceRecord(id: id, name: "web", state: "running")])
        XCTAssertEqual(try ServerTool.docker.command(for: id, operation: .restart, root: true), "docker restart -- " + id)
        XCTAssertThrowsError(try ServerTool.docker.list("no permission"))
        let services = try ServerTool.services.list("ssh.service loaded active running SSH\nHARBOR_OK\n")
        XCTAssertEqual(services.first?.state, "active")
        XCTAssertEqual(try ServerTool.services.command(for: "ssh.service", operation: .start, root: false), "sudo systemctl start -- ssh.service")
        for bad in ["-bad.service", "space name.service", "bad\n.service", "../test.service", "x;.service", "x*.service", "$(test).service"] {
            XCTAssertThrowsError(try ServerTool.services.command(for: bad, operation: .stop, root: true))
            XCTAssertThrowsError(try ServerTool.services.command(for: bad, operation: nil, root: true))
            XCTAssertThrowsError(try ServerTool.docker.command(for: bad, operation: nil, root: true))
        }
    }

    func testHistoryAndResetCounters() throws {
        let first = try SamplePoint("HBRSTAT 10 5 4 200\nNET 2048 100\n", time: Date(timeIntervalSince1970: 0))
        let second = try SamplePoint("HBRSTAT 20 50 40 202\nNET 4096 80\nPID CPU\n1 test\n", time: Date(timeIntervalSince1970: 2))
        XCTAssertEqual(second.rates(after: first), [1, 0])
        XCTAssertTrue(second.processes.contains("1 test"))
        XCTAssertTrue(first.rates(after: second).isEmpty)
        XCTAssertThrowsError(try SamplePoint("bad"))
    }

    func testQuickPreviewLimits() throws {
        XCTAssertEqual(try FilePreview(name: "a", data: Data("текст".utf8)).text, "текст")
        XCTAssertThrowsError(try FilePreview(name: "a", data: Data([0,128])))
        XCTAssertThrowsError(try FilePreview(name: "a", data: Data(repeating: 65, count: 1_048_577)))
        let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        XCTAssertNotNil(try FilePreview(name: "tiny.png", data: png).image)
    }

    func testSafeEditorBackupAndConflict() throws {
        let client = try localSFTP()
        defer { client.stop() }
        let target = dir.appendingPathComponent("sample.conf")
        try Data("a=1\n".utf8).write(to: target)
        var file = EditingFile(path: target.path, name: "sample.conf", content: "a=1\n")
        file.content = "a=2\n"
        try client.saveEdit(file, backup: true, folder: dir)
        XCTAssertEqual(try client.readText(target.path), "a=2\n")
        let path = try XCTUnwrap(fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).first { $0.pathExtension == "bak" })
        XCTAssertEqual(try Data(contentsOf: path), Data("a=1\n".utf8))
        XCTAssertEqual(try fm.attributesOfItem(atPath: path.path)[.posixPermissions] as? Int, 0o600)
        XCTAssertThrowsError(try client.saveEdit(file, backup: false))
        let link = dir.appendingPathComponent("copy")
        try fm.createSymbolicLink(at: link, withDestinationURL: dir)
        XCTAssertThrowsError(try EditorBackup.save(file, into: link))
        let unchanged = EditingFile(path: target.path, name: "sample.conf", content: "a=2\n")
        XCTAssertThrowsError(try client.saveEdit(unchanged, backup: true, folder: link))
        XCTAssertEqual(try client.readText(target.path), "a=2\n")
    }

    func testFolderQueueAndNoOverwrite() throws {
        let client = try localSFTP()
        defer { client.stop() }
        let worker = TransferWorker(client, TransferGate()) { _ in }
        let source = dir.appendingPathComponent("source")
        let folder = source.appendingPathComponent("a b")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let original = Data(repeating: 7, count: 600_000)
        try original.write(to: folder.appendingPathComponent("test.bin"))
        try fm.createSymbolicLink(at: source.appendingPathComponent("link"), withDestinationURL: dir)
        let remote = dir.appendingPathComponent("uploaded").path
        try worker.upload(source, to: remote, overwrite: false, directory: true)
        XCTAssertFalse(fm.fileExists(atPath: remote + "/link"))
        XCTAssertThrowsError(try worker.upload(source, to: remote, overwrite: true, directory: true))
        let restored = dir.appendingPathComponent("downloaded")
        XCTAssertThrowsError(try worker.download(remote, to: restored))
        XCTAssertThrowsError(try worker.upload(source, to: remote+"2", overwrite: false))
        try worker.download(remote, to: restored, directory: true)
        XCTAssertEqual(try Data(contentsOf: restored.appendingPathComponent("a b/test.bin")), original)
        XCTAssertThrowsError(try worker.download(remote, to: restored, directory: true))
        XCTAssertThrowsError(try worker.upload(source.appendingPathComponent("link"), to: remote+"/target", overwrite: false))
        for value in ["..", ".", "", "some/dir", "a\u{0}b"] { XCTAssertThrowsError(try TransferWorker.leaf(value)) }
    }

    func testServerToServerStreamingAndCollision() throws {
        let source = try localSFTP(), dest = try localSFTP()
        defer { source.stop(); dest.stop() }
        let value = Data(repeating: 41, count: 410_241)
        let a = dir.appendingPathComponent("original"), b = dir.appendingPathComponent("copy")
        try value.write(to: a)
        try source.forward(a.path, to: dest, path: b.path) { _ in }
        XCTAssertEqual(try Data(contentsOf: b), value)
        try Data("new".utf8).write(to: a)
        XCTAssertThrowsError(try source.forward(a.path, to: dest, path: b.path) { _ in })
        XCTAssertEqual(try Data(contentsOf: b), value)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dir.path).sorted(), ["copy","original"])
    }

    func testPauseResumeAndCancel() throws {
        let gate = TransferGate()
        let entered = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        gate.pause(true)
        DispatchQueue.global().async {
            entered.signal()
            try? gate.check()
            finished.signal()
        }
        XCTAssertEqual(entered.wait(timeout: .now()+2), .success)
        XCTAssertEqual(finished.wait(timeout: .now()+0.1), .timedOut)
        gate.pause(false)
        XCTAssertEqual(finished.wait(timeout: .now()+2), .success)
        gate.cancel()
        XCTAssertThrowsError(try gate.check())
    }

    @MainActor func testEditorViewAndSettingsCanMount() throws {
        _ = NSApplication.shared
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let ws = Workspace(defaults: defaults)
        let window = NSWindow(contentRect: NSRect(x:0,y:0,width:710,height:560), styleMask:.borderless, backing:.buffered, defer:false)
        let store = FileStore(host: "harbor.invalid", socket: "")
        store.loaded = true
        store.items = [.init(name: "test.ini", size: 12, mode: 0o100600)]
        let file = EditingFile(path: "/sample.txt", name: "sample.txt", content: "server {\n  listen 80;\n}\n")
        XCTAssertEqual(SupportPage.destination.absoluteString, "https://www.donationalerts.com/r/taptishka")
        let views = [AnyView(SupportPage()), AnyView(FeatureSettings()), AnyView(RemoteEditorSheet(store: store, draft: EditorDraft(file), enhanced: true)),
                     AnyView(FilePane(store: store, followTerminal: .constant(true)))]
        for view in views {
            let host = NSHostingView(rootView: view.environmentObject(ws))
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(host.fittingSize.width, 0)
            if let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) { host.cacheDisplay(in: host.bounds, to: image) }
        }
        window.contentView = nil
    }

    func testToolsOverSSH() throws {
        guard let socket = ProcessInfo.processInfo.environment["HARBOR_TEST_SOCKET"] else { throw XCTSkip("Use local-ssh.sh") }
        func read(_ query: String) throws -> String {
            try ServerStats.read(host: "harbor.invalid", socket: socket, query: query)
        }
        let point = try SamplePoint(read(ServerTool.charts.script))
        XCTAssertEqual(point.counters, [4096, 2048])
        for tool in [ServerTool.docker, .services] {
            let item = try XCTUnwrap(tool.list(read(tool.script)).first)
            XCTAssertTrue(item.name.hasPrefix("web"))
            XCTAssertEqual(try read(tool.command(for: item.id, operation: nil, root: false)), "sample log\n")
        }
    }

    @MainActor func testQueueOverSSH() async throws {
        guard let socket = ProcessInfo.processInfo.environment["HARBOR_TEST_SOCKET"] else { throw XCTSkip("Use local-ssh.sh") }
        let queue = TransferQueue()
        queue.toggle()
        var completed = [Int]()
        for index in 1...2 {
            queue.add(.init(title: "sample", host: "harbor.invalid", socket: socket) { worker in
                let result = try worker.client.list(".")
                XCTAssertEqual(result.0, "/demo")
            } finish: { error in
                XCTAssertNil(error)
                completed.append(index)
            })
        }
        XCTAssertEqual(queue.waiting.count, 2)
        XCTAssertNil(queue.current)
        queue.toggle()
        for _ in 0..<200 where completed.count < 2 { try await Task.sleep(nanoseconds: 25_000_000) }
        XCTAssertEqual(completed, [1, 2])
        XCTAssertNil(queue.current)
        queue.toggle()
        queue.add(.init(title: "cancel", host: "harbor.invalid", socket: socket) { _ in
            XCTFail("Cancelled job ran")
        } finish: { error in XCTAssertTrue(error is SFTPCancelled) })
        queue.cancelAll()
        XCTAssertTrue(queue.waiting.isEmpty)
        XCTAssertFalse(queue.paused)
    }

    @MainActor func testDisableKeepsMetadata() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let ws = Workspace(defaults: defaults)
        let id = UUID()
        ws.features.toggle("/opt", host: id)
        ws.features.colors[id] = .green
        for f in Feature.allCases { ws.features.set(f, false) }
        let reopened = Workspace(defaults: defaults)
        XCTAssertTrue(Feature.allCases.allSatisfy { !reopened.features.enabled($0) })
        XCTAssertNil(reopened.features.color(id))
        reopened.features.set(.tags, true)
        reopened.features.set(.folders, true)
        XCTAssertNotNil(reopened.features.color(id))
        XCTAssertEqual(reopened.features.directories[id], ["/opt"])
    }

    func testCancelledUploadCleansStagingFile() throws {
        let c = try localSFTP()
        defer { c.stop() }
        let source = dir.appendingPathComponent("source")
        try Data(repeating: 19, count: 800_000).write(to: source)
        let gate = TransferGate()
        let worker = TransferWorker(c, gate) { _ in gate.cancel() }
        XCTAssertThrowsError(try worker.upload(source, to: dir.path + "/copy", overwrite: false))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dir.path), ["source"])
        XCTAssertEqual(try c.list(".").1.count, 1)
    }

    @MainActor func testPrivateDragTokenAndLock() throws {
        _ = NSApplication.shared
        let ws = Workspace(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        ws.open(Host(address: "harbor.invalid", login: "demo"))
        let tab = try XCTUnwrap(ws.current)
        tab.showFiles = false
        tab.ready = true
        let store = try XCTUnwrap(tab.files)
        let file = FileOffer(store: store, item: .init(name: "demo.txt", size: 10, mode: 0o100600), workspace: ws)
        let promise = HarborFilePromise(fileType: "public.data", delegate: file)
        promise.userInfo = file
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        XCTAssertTrue(promise.writableTypes(for: board).contains(FileOffer.type))
        XCTAssertEqual(promise.pasteboardPropertyList(forType: FileOffer.type) as? Data, Data(file.token.utf8))
        XCTAssertTrue(file.source(ws) === store)
        ws.locked = true
        XCTAssertNil(file.source(ws))
        ws.locked = false
        ws.features.set(.drag, false)
        XCTAssertNil(file.source(ws))
    }
}
