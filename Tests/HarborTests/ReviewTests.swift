import Foundation
import Darwin
import XCTest
@testable import Harbor

final class ReviewTests: XCTestCase {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("HarborTests-\(UUID().uuidString)")
    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    func makePair(_ name: String, locked: Bool = false) throws -> String {
        let path = dir.appendingPathComponent(name).path
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen")
        p.arguments = ["-q", "-t", "ed25519", "-f", path, "-N", locked ? "temporary-fixture" : "", "-C", name]
        try p.run()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0)
        return path
    }

    @MainActor func testTextImportAndSavedKeyList() throws {
        let suite = "Harbor.Keys." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let ws = Workspace(defaults: defaults)
        for locked in [true,false] {
            let name = locked ? "locked" : "plain"
            let path = try makePair("source-" + name, locked: locked)
            let input = try String(contentsOfFile:path, encoding:.utf8)
            let key = try PastedKey(input.replacingOccurrences(of:"\n",with:"\r\n").clean)
            let saved = try key.save(name:name,directory:dir)
            XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath:saved)),Data(input.utf8))
            XCTAssertEqual(try FileManager.default.attributesOfItem(atPath:saved)[.posixPermissions] as? Int,0o600)
            ws.addKey(saved)
            ws.addKey(saved)
            XCTAssertFalse(try XCTUnwrap(defaults.data(forKey:"library.v1")).contains(Data(input.utf8)))
            XCTAssertThrowsError(try key.save(name:name,directory:dir))
            for bad in ["../bad","bad.pub","config","known_hosts","bad/name","rc","bad\nname"] {
                XCTAssertThrowsError(try key.save(name:bad,directory:dir))
            }
        }
        XCTAssertEqual(Workspace(defaults: defaults).library.keys,ws.library.keys)
        XCTAssertEqual(ws.library.keys.count,2)
    }

    func testPEMImport() throws {
        let p = Process()
        let path = dir.appendingPathComponent("source")
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen")
        p.arguments = ["-q","-t","ecdsa","-m","PEM","-N","","-f",path.path]
        try p.run()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus,0)
        let input = try String(contentsOf:path,encoding:.utf8)
        let key = try PastedKey(input)
        XCTAssertEqual(key.format,"PEM")
        let saved = try key.save(name:"example.pem",directory:dir)
        XCTAssertEqual(try Data(contentsOf:URL(fileURLWithPath:saved)), Data(input.utf8))
    }

    func testRejectInvalidOrConflictingPaste() throws {
        let first = try makePair("first")
        let contents = try String(contentsOfFile:first,encoding:.utf8)
        let key = try PastedKey(contents)
        for invalid in ["", "ssh-ed25519 sample",contents+contents,String(contents.dropLast(10))] {
            XCTAssertThrowsError(try PastedKey(invalid))
        }
        let link = dir.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(atPath:link.path,withDestinationPath:first)
        XCTAssertThrowsError(try key.save(name:"link",directory:dir))
        try Data().write(to:dir.appendingPathComponent("orphan.pub"))
        XCTAssertThrowsError(try key.save(name:"orphan",directory:dir))
        XCTAssertEqual(try Data(contentsOf:URL(fileURLWithPath:first)),Data(contents.utf8))
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath:dir.path).contains { $0.hasPrefix(".harbor-key-") })
    }

    func testKeychainNotRequiredForPlainKeys() throws {
        let path = try makePair("unencrypted")
        XCTAssertFalse(try Keys.hasPassphrase(path))
        XCTAssertEqual(try SSHKeychain.status(path), .plain)
        XCTAssertThrowsError(try SSHKeychain.remember(path, phrase:"unused"))
        XCTAssertThrowsError(try SSHKeychain.forget(path))
        XCTAssertFalse(SSHKeychain.enabled(path))
    }

    func testKeychainInputBoundaries() throws {
        let path = try makePair("protected", locked: true)
        XCTAssertTrue(try Keys.hasPassphrase(path))
        for value in ["a\nb", "a\0b", String(repeating: "a",count:1024)] {
            XCTAssertThrowsError(try SSHKeychain.remember(path,phrase:value))
        }
        XCTAssertFalse(SSHKeychain.enabled(path))
    }

    func testRespectKeychainPreference() throws {
        let args = try Host.parse("sample.invalid").sshArgs(socket: "/tmp/unused")
        XCTAssertFalse(args.contains("UseKeychain=yes"))
    }

    func testCheckAdjacentPublicKey() throws {
        let first = try makePair("first key", locked: true)
        let second = try makePair("second")
        XCTAssertTrue(try Keys.publicLine(first).hasPrefix("ssh-ed25519 "))
        let other = try Data(contentsOf: URL(fileURLWithPath: second + ".pub"))
        try other.write(to: URL(fileURLWithPath: first + ".pub"))
        XCTAssertThrowsError(try Keys.publicLine(first))
    }

    func testKeyCopyOnlyPublicFields() throws {
        let path = try makePair("key with comment")
        XCTAssertEqual(try Keys.publicLine(path).split(separator: " ").count, 2)
    }

    func testKeyFIFOAndNonBlockingValidation() throws {
        let fifo = dir.appendingPathComponent("id_fifo").path
        XCTAssertEqual(mkfifo(fifo, 0o600), 0)
        XCTAssertThrowsError(try Keys.validate(fifo))
    }

    func testPrivateUpload() throws {
        let client = try SFTP(host: "", socket: "", localTest: dir)
        defer { client.stop() }
        try client.start()
        let input = dir.appendingPathComponent("input.dat")
        try Data("unit test".utf8).write(to: input)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: input.path)
        let folder = try client.list(".").0
        try client.upload(input, to: folder + "/output.dat") { _ in }
        let item = try XCTUnwrap(try client.list(".").1.first { $0.name == "output.dat" })
        XCTAssertEqual(item.mode & 0o077, 0)
    }

    func testUnknownSizePreservesOldFile() throws {
        let client = try SFTP(host: "", socket: "", localTest: dir)
        defer { client.stop() }
        try client.start()
        let input = dir.appendingPathComponent("input")
        let out = dir.appendingPathComponent("out")
        let original = Data("before".utf8)
        try Data("after".utf8).write(to: input)
        try original.write(to: out)
        XCTAssertThrowsError(try client.download(input.path, to: out, expected: nil) { _ in })
        XCTAssertEqual(try Data(contentsOf: out), original)
    }

    func testSFTPLongName() throws {
        let client = try SFTP(host: "", socket: "", localTest: dir)
        defer { client.stop() }
        try client.start()
        let source = dir.appendingPathComponent("input")
        try Data("ok".utf8).write(to: source)
        let folder = try client.list(".").0
        let name = String(repeating: "x", count: 220)
        try client.upload(source, to: folder + "/" + name) { _ in }
        XCTAssertTrue(try client.list(".").1.contains { $0.name == name })
    }

    func testSFTPAdvancedOperations() throws {
        let client = try SFTP(host: "", socket: "", localTest: dir)
        defer { client.stop() }
        try client.start()
        let folder = try client.list(".").0

        // Pipelined upload & download larger than 8 * 32 KB window
        let big = Data((0..<524_288).map { UInt8(truncatingIfNeeded: $0 &* 31 ^ ($0 >> 7)) })
        let localIn = dir.appendingPathComponent("big.in")
        let localOut = dir.appendingPathComponent("big.out")
        try big.write(to: localIn)
        let remoteBig = folder + "/big.bin"
        try client.upload(localIn, to: remoteBig) { _ in }
        XCTAssertThrowsError(try client.upload(localIn, to: remoteBig, overwrite: false) { _ in })
        try client.upload(localIn, to: remoteBig, overwrite: true) { _ in }
        let statBig = try client.stat(remoteBig)
        XCTAssertEqual(statBig.size, UInt64(big.count))
        try client.download(remoteBig, to: localOut, expected: statBig.size) { _ in }
        XCTAssertEqual(try Data(contentsOf: localOut), big)

        // chmod, rename, mkdir, rmdir
        try client.chmod(remoteBig, mode: 0o644)
        XCTAssertEqual(try client.stat(remoteBig).mode & 0o777, 0o644)
        let sub = folder + "/nested"
        try client.mkdir(sub)
        let moved = sub + "/moved.bin"
        try client.rename(from: remoteBig, to: moved)

        // Symlink stat resolution
        let link = folder + "/moved-link"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: moved)
        XCTAssertTrue(try client.lstat(link).symlink)
        XCTAssertTrue(try client.stat(link).regular)
        XCTAssertEqual(try client.stat(link).size, UInt64(big.count))

        // Text read/write preserving permissions
        let cfg = folder + "/app.conf"
        try Data("key=old\n".utf8).write(to: URL(fileURLWithPath: cfg))
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: cfg)
        XCTAssertEqual(try client.readText(cfg), "key=old\n")
        try client.writeText("key=new\n", to: cfg)
        XCTAssertEqual(try client.readText(cfg), "key=new\n")
        XCTAssertEqual(try client.stat(cfg).mode & 0o777, 0o644)

        // Binary rejection in readText
        XCTAssertThrowsError(try client.readText(moved))

        // Cleanup via SFTP
        try client.remove(link)
        try client.remove(moved)
        try client.rmdir(sub)
        try client.remove(cfg)
    }

    func testFolderSiblingsAndDeepMove() throws {
        var lib = Library()
        try lib.changeFolder("", to: "Клиенты/А/Б/В/Тест")
        try lib.changeFolder("", to: "Клиенты/АА/Тест")
        var h = try Host.parse("user@server.invalid")
        h.group = "Клиенты/А/Б/В/Тест"; h.favorite = true
        lib.hosts = [h]
        lib.collapsed = ["Клиенты/А/Б"]
        try lib.changeFolder("Клиенты/А", to: "Новая/А")
        XCTAssertTrue(lib.paths.contains("Клиенты/АА/Тест"))
        XCTAssertEqual(lib.hosts.first?.group, "Новая/А/Б/В/Тест")
        XCTAssertEqual(lib.rows(search: "user").count, 6)
        XCTAssertTrue(lib.hosts.first?.favorite == true)
        XCTAssertEqual(lib.collapsed, ["Новая/А/Б"])
    }

    func testLegacyV1LibraryBackwardCompatibility() throws {
        let json = """
        {
          "hosts": [{
            "id": "11111111-1111-1111-1111-111111111111",
            "name": "Legacy",
            "address": "legacy.invalid",
            "login": "root",
            "port": "2222",
            "key": "",
            "group": "Prod",
            "favorite": true,
            "localPort": "15432",
            "target": "localhost",
            "remotePort": "5432"
          }],
          "keys": [],
          "recent": ["11111111-1111-1111-1111-111111111111"],
          "folders": ["Prod"],
          "collapsed": []
        }
        """
        let lib = try JSONDecoder().decode(Library.self, from: Data(json.utf8))
        XCTAssertEqual(lib.hosts.count, 1)
        XCTAssertEqual(lib.hosts[0].tunnelKind, .local)
        XCTAssertEqual(lib.hosts[0].jump, "")
        XCTAssertFalse(lib.hosts[0].forwardAgent)
    }

    private func verifySSHConfig(_ args: [String]) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        p.arguments = ["-G", "-F", "/dev/null"] + args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        try p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        pipe.fileHandleForReading.closeFile()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0)
        return String(decoding: data, as: UTF8.self)
    }

    func testExtendedQuickParseAndJumpAndTunnels() throws {
        let p1 = try Host.parse("ssh -p 2222 -l deploy example.invalid")
        XCTAssertEqual(p1.login, "deploy")
        XCTAssertEqual(p1.port, "2222")
        XCTAssertEqual(p1.address, "example.invalid")

        let p2 = try Host.parse("ssh://user@example.invalid:2200/")
        XCTAssertEqual(p2.endpoint, "user@example.invalid:2200")

        XCTAssertThrowsError(try Host.parse("ssh -oProxyCommand=evil example.invalid"))
        XCTAssertThrowsError(try Host.parse("ssh example.invalid extra"))

        var remote = p1
        remote.jump = "bastion@jump.invalid:2222"
        remote.tunnelKind = .remote
        remote.localPort = "3000"
        remote.remotePort = "8080"
        remote.target = "localhost"
        let rCfg = try verifySSHConfig(remote.validated().sshArgs(socket: "/tmp/unused"))
        XCTAssertTrue(rCfg.contains("proxyjump bastion@jump.invalid:2222"))
        XCTAssertTrue(rCfg.contains("remoteforward"))

        var socks = p1
        socks.tunnelKind = .dynamic
        socks.localPort = "1080"
        socks.remotePort = ""
        let dCfg = try verifySSHConfig(socks.validated().sshArgs(socket: "/tmp/unused"))
        XCTAssertTrue(dCfg.contains("dynamicforward"))

        XCTAssertFalse(Host.validJump("bad host"))
        XCTAssertFalse(Host.validJump("-oProxyCommand=x"))
    }

    func testPastePolicyAndSanitize() {
        XCTAssertTrue(PastePolicy.permitted("пример\t123\nстрока"))
        XCTAssertFalse(PastePolicy.permitted("текст\u{1b}"))
        XCTAssertFalse(PastePolicy.permitted("файл\u{202e}.txt"))
        XCTAssertFalse(PastePolicy.permitted("тест\u{2066}x\u{2069}"))
        XCTAssertFalse(PastePolicy.permitted("тег\u{e0001}ok"))
        XCTAssertEqual(PastePolicy.sanitize("a\u{1b}b\u{202e}c\u{e0001}\td\n"), "abc\td\n")
    }

    @MainActor func testReadOnlyRecovery() throws {
        let suite = "Harbor.Test." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let original = Data("invalid".utf8)
        defaults.set(original, forKey: "library.v1")
        let ws = Workspace(defaults: defaults)
        XCTAssertTrue(ws.readOnly)
        ws.save(try Host.parse("sample.invalid"))
        XCTAssertEqual(defaults.data(forKey: "library.v1"), original)
    }

    func testRemoteDisplayAndHostInput() {
        XCTAssertEqual(RemoteItem.display("тест\n1"), "тест[U+A]1")
        XCTAssertEqual(RemoteItem.display("данные.txt"), "данные.txt")
        XCTAssertFalse(Host.validHost("::1\u{0}suffix"))
    }
}
