import AppKit
import XCTest
@testable import Harbor

final class DevelopmentTests: XCTestCase {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("HarborDev-" + UUID().uuidString)
    let suite = "Harbor.Test." + UUID().uuidString
    let passphrase = "тестовая фраза 1234"
    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    }
    override func tearDownWithError() throws {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        try FileManager.default.removeItem(at: dir)
    }
    @MainActor private func workspace() throws -> Workspace {
        _ = NSApplication.shared
        return Workspace(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
    }

    func testEncryptedBackupRoundTrip() throws {
        var h = try Host.parse("alice@test.invalid:2201")
        h.reconnect = true; h.monitoring = true; h.group = "Мои/Проект"
        h.key = "/some-mac/.ssh/only-a-path"
        var lib = Library()
        lib.hosts = [h]; lib.keys = [h.key]; lib.recent = [h.id]
        lib.folders = ["Мои",h.group,"Пустая"]; lib.collapsed = ["Мои"]
        lib.snippets = [Snippet(title:"Status",command:"uptime")]
        let a = try Backup.seal(lib,password: passphrase)
        let b = try Backup.seal(lib,password: passphrase)
        XCTAssertNotEqual(a,b)
        XCTAssertNil(a.range(of: Data(h.address.utf8)))
        let url = dir.appendingPathComponent("sample.harbor")
        try a.write(to:url)
        let restored = try Backup.read(url,password:passphrase)
        XCTAssertEqual(lib.hosts,restored.hosts)
        XCTAssertEqual(lib.keys,restored.keys)
        XCTAssertEqual(lib.folders,restored.folders)
        XCTAssertEqual(lib.recent,restored.recent)
        XCTAssertEqual(lib.collapsed,restored.collapsed)
        XCTAssertEqual(lib.snippets,restored.snippets)
    }
    func testBackupRejectsDamageAndWrongPassword() throws {
        XCTAssertThrowsError(try Backup.seal(Library(),password:"short"))
        var data = try Backup.seal(Library(),password:passphrase)
        XCTAssertThrowsError(try Backup.open(data,password:"different password"))
        data[data.count-1] ^= 1
        XCTAssertThrowsError(try Backup.open(data,password:passphrase))
        XCTAssertThrowsError(try Backup.open(Data(),password:passphrase))
    }
    @MainActor func testLockOnLaunchAndWhileRunning() throws {
        let ws = try workspace()
        ws.autoLock()
        XCTAssertFalse(ws.locked)
        ws.lockEnabled = true
        ws.panel = .settings
        ws.broadcast = true
        ws.autoLock()
        ws.open()
        XCTAssertTrue(ws.locked)
        XCTAssertTrue(ws.tabs.isEmpty)
        XCTAssertFalse(ws.broadcast)
        XCTAssertNil(ws.panel)
        let reopened = try workspace()
        XCTAssertTrue(reopened.locked)
    }
    @MainActor func testSplitRetainsSessions() throws {
        let ws = try workspace()
        ws.open()
        let first = try XCTUnwrap(ws.current)
        ws.divide(sideBySide:true)
        XCTAssertEqual(ws.tabs.count,2)
        XCTAssertEqual(ws.split?.first,first.id)
        let second = try XCTUnwrap(ws.current)
        XCTAssertEqual(ws.split?.second,second.id)
        ws.divide(sideBySide:false)
        XCTAssertEqual(ws.split?.sideBySide,false)
        XCTAssertEqual(ws.tabs.count,2)
        ws.close(second,force:true)
        XCTAssertTrue(ws.current === first)
        XCTAssertNil(ws.split)
        ws.close(first,force:true)
    }
    @MainActor func testBroadcastToSelectedPTYs() async throws {
        let ws = try workspace()
        defer { for tab in ws.tabs { ws.close(tab, force: true) } }
        let paths = (0..<3).map { dir.appendingPathComponent("input-\($0)") }
        for path in paths {
            ws.open()
            let tab = try XCTUnwrap(ws.current)
            tab.view.startProcess(executable: "/usr/bin/tee", args: [path.path], environment: ["TERM=xterm-256color"])
            XCTAssertTrue(tab.view.process.running)
        }
        let inputs = { paths.map { (try? Data(contentsOf: $0)) ?? Data() } }
        for _ in 0..<100 {
            if paths.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(paths.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
        // Bound callback depth even if a future regression re-emits received input.
        var calls = 0
        for tab in ws.tabs {
            let handler = try XCTUnwrap(tab.view.onUserInput)
            tab.view.onUserInput = { bytes in
                calls += 1
                if calls <= 3 { handler(bytes) }
            }
        }
        ws.tabs[2].broadcastIncluded = false
        ws.broadcast = true
        ws.tabs[0].view.send(data: Array("one\r".utf8)[...])
        ws.broadcast = false
        ws.tabs[2].view.send(data: Array("two\r".utf8)[...])
        for _ in 0..<100 {
            if inputs().allSatisfy({ !$0.isEmpty }) { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(inputs(), [Data("one\n".utf8), Data("one\n".utf8), Data("two\n".utf8)])
    }
    @MainActor func testReconnectAfterTransportLoss() async throws {
        try await checkReconnect(protected: false)
    }

    @MainActor func testMacKeychainReconnect() async throws {
        try await checkReconnect(protected: true)
    }

    @MainActor private func checkReconnect(protected: Bool) async throws {
        guard let peer = ProcessInfo.processInfo.environment["HARBOR_TEST_PEER"] else { throw XCTSkip("Use local-ssh.sh") }
        _ = NSApplication.shared
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Integration/fixture.cjs").path
        let options = ["-F","/dev/null","-o","StrictHostKeyChecking=yes","-o","BatchMode=yes","-o","IdentityAgent=none",
                       "-o","UserKnownHostsFile=\(peer)/known_hosts","-o","ProxyCommand=node \"\(fixture)\" \"\(peer)\""]
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        let ws = Workspace(defaults: prefs) { $0.start(sshOptions: options, defaults: prefs) }
        var host = try Host.parse("harbor.invalid")
        host.key = peer + "/client"
        let disposable = dir.appendingPathComponent("protected client")
        let answer = "тест " + UUID().uuidString
        var cleanup = false
        defer { if cleanup { try? SSHKeychain.forget(disposable.path, defaults: prefs) } }
        if protected {
            // Different file, same public identity as the local test fixture. No .pub sibling.
            try FileManager.default.copyItem(atPath: host.key, toPath: disposable.path)
            host.key = disposable.path
            let tool = Process()
            tool.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen")
            tool.arguments = ["-q", "-p", "-P", "", "-N", answer, "-f", host.key]
            tool.environment = ["PATH": "/usr/bin:/bin", "SSH_ASKPASS_REQUIRE": "never"]
            tool.standardInput = FileHandle.nullDevice
            tool.standardOutput = FileHandle.nullDevice
            tool.standardError = FileHandle.nullDevice
            try tool.run()
            tool.waitUntilExit()
            XCTAssertEqual(tool.terminationStatus,0)
            XCTAssertTrue(try Keys.hasPassphrase(host.key))
            XCTAssertEqual(try SSHKeychain.status(host.key),.missing)
            cleanup = true
            XCTAssertThrowsError(try SSHKeychain.remember(host.key,phrase:"invalid",defaults:prefs))
            XCTAssertFalse(SSHKeychain.enabled(host.key,defaults:prefs))
            try SSHKeychain.remember(host.key,phrase:answer,defaults:prefs)
            XCTAssertEqual(try SSHKeychain.status(host.key),.saved)
            let reopened = try XCTUnwrap(UserDefaults(suiteName:suite))
            XCTAssertTrue(SSHKeychain.enabled(host.key,defaults:reopened))
            for retry in [false,true] {
                let args = host.sshArgs(socket:"/tmp/unused",retry:retry,defaults:reopened)
                XCTAssertTrue(args.contains("UseKeychain=yes"))
                XCTAssertFalse(args.contains(answer))
            }
            ws.save(host)
            XCTAssertFalse(String(describing:prefs.dictionaryRepresentation()).contains(answer))
            let encoded = try JSONEncoder().encode(ws.library)
            XCTAssertFalse(encoded.contains(Data(answer.utf8)))
            let restored = try Backup.open(Backup.seal(ws.library,password:passphrase),password:passphrase)
            XCTAssertEqual(restored.hosts,[host])
            let empty = UserDefaults(suiteName: "Harbor.Test." + UUID().uuidString)!
            XCTAssertFalse(restored.hosts[0].sshArgs(socket:"/tmp/unused",defaults:empty).contains("UseKeychain=yes"))
        }
        ws.open(host)
        defer { for tab in ws.tabs { ws.close(tab, force: true) } }
        let first = try XCTUnwrap(ws.current)
        first.start(sshOptions: options, defaults: prefs)
        for _ in 0..<80 where !first.ready && first.live { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertTrue(first.ready)
        first.view.send(data: [100][...])
        for _ in 0..<60 where first.retryDelay == nil { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertNotNil(first.retryDelay)
        for _ in 0..<160 where ws.current === first || ws.current?.ready != true { try await Task.sleep(nanoseconds: 50_000_000) }
        let second = try XCTUnwrap(ws.current)
        XCTAssertFalse(second === first)
        XCTAssertEqual(second.id, first.id)
        XCTAssertEqual(second.attempts, 1)
        XCTAssertTrue(second.ready)
        XCTAssertFalse(second.broadcastIncluded)
        second.view.send(data: [113][...])
        for _ in 0..<60 where second.live { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertTrue(second.success)
        XCTAssertNil(second.retryDelay)
        if protected {
            // The same filename must not automatically opt a replacement key in.
            let parked = dir.appendingPathComponent("parked")
            try FileManager.default.moveItem(at: disposable, to: parked)
            try FileManager.default.copyItem(atPath: peer + "/client", toPath: disposable.path)
            XCTAssertFalse(SSHKeychain.enabled(host.key,defaults:prefs))
            try FileManager.default.removeItem(at:disposable)
            try FileManager.default.moveItem(at: parked, to: disposable)
            XCTAssertTrue(SSHKeychain.enabled(host.key,defaults:prefs))
            try SSHKeychain.forget(host.key,defaults:prefs)
            cleanup = false
            XCTAssertEqual(try SSHKeychain.status(host.key),.missing)
            XCTAssertFalse(SSHKeychain.enabled(host.key,defaults:prefs))
            XCTAssertFalse(host.sshArgs(socket:"/tmp/unused",retry:true,defaults:prefs).contains("UseKeychain=yes"))
            XCTAssertTrue(FileManager.default.fileExists(atPath:host.key))
        }
    }

    @MainActor func testConnectionDefaultsAndMigration() throws {
        XCTAssertEqual(Host().login, "root")
        for text in ["host.invalid", "ssh://host.invalid", "ssh -p 2222 host.invalid"] {
            let h = try Host.parse(text)
            XCTAssertEqual(h.login, "root")
            XCTAssertTrue(h.monitoring && h.reconnect)
        }
        XCTAssertEqual(try Host.parse("ssh deploy@host.invalid").login, "deploy")
        XCTAssertEqual(try Host.parse("ssh -l admin host.invalid").login, "admin")
        XCTAssertFalse(Host(login: "").sshArgs(socket: "/tmp/unused").contains("-l"))
        let defaults = try XCTUnwrap(UserDefaults(suiteName:suite))
        var original = Host(address:"host.invalid", login:"deploy", key:"/test/example")
        original.monitoring = false
        original.reconnect = false
        var lib = Library()
        lib.hosts = [original]
        defaults.set(try JSONEncoder().encode(lib), forKey:"library.v1")
        let ws = try workspace()
        let h = try XCTUnwrap(ws.library.hosts.first)
        XCTAssertEqual(h.login, "deploy")
        XCTAssertTrue(h.monitoring && h.reconnect)
        XCTAssertEqual(ws.library.keys, [original.key])
        ws.save(original)
        ws.addKey(original.key)
        let reopened = try workspace()
        XCTAssertEqual(reopened.library.hosts.first,original)
        XCTAssertEqual(reopened.library.keys,[original.key])
    }

    func testRetryPolicy() throws {
        let h = try Host.parse("sample.invalid")
        XCTAssertNil(RetrySchedule.delay(code:0,previouslyReady:true,attempt:0))
        XCTAssertNil(RetrySchedule.delay(code:255,previouslyReady:false,attempt:0))
        XCTAssertNil(RetrySchedule.delay(code:1,previouslyReady:true,attempt:0))
        XCTAssertEqual((0...5).compactMap { RetrySchedule.delay(code:255,previouslyReady:true,attempt:$0) },[3,10,30])
        let args = h.sshArgs(socket:"/tmp/unused",retry:true)
        XCTAssertTrue(args.contains("BatchMode=yes"))
        XCTAssertTrue(args.contains("StrictHostKeyChecking=yes"))
        XCTAssertFalse(h.sshArgs(socket:"/tmp/unused").contains("BatchMode=yes"))
    }
    @MainActor func testCancelledRetryDoesNotOpenSession() throws {
        var h = try Host.parse("sample.invalid")
        h.reconnect = true
        let ws = try workspace()
        ws.open(h)
        let tab = try XCTUnwrap(ws.current)
        tab.ready = true
        tab.live = false
        tab.onExit?(255)
        XCTAssertEqual(tab.retryDelay,3)
        ws.lockWorkspace()
        XCTAssertNil(tab.retryDelay)
        XCTAssertNil(tab.retryTask)
        XCTAssertFalse(tab.started)
        ws.close(tab,force:true)
    }
    func testMonitorParsing() throws {
        let stats = try ServerStats.parse("welcome\nHBRSTAT 0 49 100 86401\n")
        XCTAssertEqual(stats.duration, L("1d 0h", "1 д 0 ч"))
        XCTAssertThrowsError(try ServerStats.parse("HBRSTAT 101 10 5 1"))
        XCTAssertThrowsError(try ServerStats.parse("missing"))
        XCTAssertThrowsError(try ServerStats.parse("HBRSTAT -1 0 0 0"))
    }
    func testMonitorOverExistingSSH() throws {
        guard let socket = ProcessInfo.processInfo.environment["HARBOR_TEST_SOCKET"] else { throw XCTSkip("Use local-ssh.sh") }
        XCTAssertEqual(try ServerStats.sample(host:"harbor.invalid",socket:socket),
                       ServerStats(cpu:37,memory:61,disk:48,uptime:92251))
    }
    func testMacFolderAndTransfer() throws {
        let fm = FileManager.default
        let server = dir.appendingPathComponent("server")
        try fm.createDirectory(at:server,withIntermediateDirectories:false)
        let source = dir.appendingPathComponent("исходный файл")
        let bytes = Data("sample".utf8)
        try bytes.write(to:source)
        let local = try MacEntry.list(dir)
        XCTAssertTrue(local.first?.folder == true)
        XCTAssertEqual(local.last?.size,bytes.count)
        let client = try SFTP(host:"",socket:"",localTest:server)
        defer { client.stop() }
        try client.start()
        let path = server.appendingPathComponent("копия").path
        try client.upload(source,to:path) { _ in }
        let item = try XCTUnwrap(try client.list(".").1.first { $0.name == "копия" })
        let out = try MacFolder.destination(item,in:dir)
        try client.download(path,to:out,expected:item.size,replace:false) { _ in }
        XCTAssertEqual(try Data(contentsOf:out),bytes)
        XCTAssertThrowsError(try MacFolder.destination(item,in:dir))
        try Data("new".utf8).write(to:out)
        XCTAssertThrowsError(try client.download(path,to:out,expected:item.size,replace:false) { _ in })
        XCTAssertEqual(try Data(contentsOf:out),Data("new".utf8))
        XCTAssertThrowsError(try MacFolder.destination(RemoteItem(name:"../bad",size:nil,mode:0o100600),in:dir))
    }
}
