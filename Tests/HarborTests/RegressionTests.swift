import Foundation
import Darwin
import AppKit
import XCTest
@testable import Harbor

final class IndependentReview: XCTestCase {
    func testFailedOverwritePreservesPriorFile() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("HarborLocalFiles-" + UUID().uuidString)
        try fm.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer { try? fm.removeItem(at:dir) }
        let client = try SFTP(host:"",socket:"",localTest:dir)
        defer { client.stop() }
        try client.start()
        let folder = try client.list(".").0
        let original = dir.appendingPathComponent("original.txt")
        let bytes = Data("sample".utf8)
        try bytes.write(to:original)
        XCTAssertThrowsError(try client.rename(from:folder + "/unavailable.tmp",to:folder + "/original.txt",overwrite:true))
        XCTAssertTrue(fm.fileExists(atPath:original.path),"original removed after failed overwrite")
        XCTAssertEqual(try? Data(contentsOf:original),bytes)
    }

    @MainActor func testSingleInputDoesNotRebroadcast() throws {
        _ = NSApplication.shared
        let suite = "Harbor.BoundedTest." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName:suite))
        defer { defaults.removePersistentDomain(forName:suite) }
        let workspace = Workspace(defaults:defaults)
        workspace.open()
        workspace.open()
        let tabs = workspace.tabs
        XCTAssertEqual(tabs.count,2)
        var calls = [Int]()
        for (index,tab) in tabs.enumerated() {
            let handler = try XCTUnwrap(tab.view.onUserInput)
            tab.view.onUserInput = { bytes in
                calls.append(index)
                // Never pass a third event through. No actual process is started.
                if calls.count < 3 { handler(bytes) }
            }
        }
        workspace.broadcast = true
        tabs[0].view.send(data:Array("x".utf8)[...])
        XCTAssertEqual(calls, [0], "only initial user input should trigger the user callback")
    }

    func testBackupRejectsUnsafeKeyPathsAndAllowsCrossMacPaths() throws {
        let passphrase = "тестовая фраза 1234"
        var valid = Library()
        var remoteHost = try Host.parse("alice@example.invalid")
        remoteHost.key = "/Users/other/.ssh/work_key"
        valid.hosts = [remoteHost]
        valid.keys = [remoteHost.key]
        let sealed = try Backup.seal(valid, password: passphrase)
        let restored = try Backup.open(sealed, password: passphrase)
        XCTAssertEqual(restored.hosts.first?.key, "/Users/other/.ssh/work_key")

        for badKey in ["../bad", "/tmp/%h", "/tmp/a.pub", "/tmp/a\nb"] {
            var badLib = Library()
            var h = try Host.parse("alice@example.invalid")
            h.key = badKey
            badLib.hosts = [h]
            badLib.keys = [badKey]
            // Reject invalid data before it can replace an existing, usable file.
            XCTAssertThrowsError(try Backup.seal(badLib, password: passphrase), badKey)
            badLib.keys = []
            XCTAssertThrowsError(try Backup.seal(badLib, password: passphrase), badKey)
        }
    }

    func testPastedKeyTrailingWhitespaceAndReservedKeyNames() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("HarborPasteCheck-" + UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: dir) }

        let keyPath = dir.appendingPathComponent("src_key").path
        let gen = Process()
        gen.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen")
        gen.arguments = ["-q", "-t", "ed25519", "-N", "", "-f", keyPath]
        try gen.run()
        gen.waitUntilExit()
        XCTAssertEqual(gen.terminationStatus, 0)

        let raw = try String(contentsOfFile: keyPath, encoding: .utf8)
        let padded = raw.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.isEmpty ? "" : String($0) + "  \t" }
            .joined(separator: "\n")
        let parsed = try PastedKey(padded)
        let saved = try parsed.save(name: "trimmed_key", directory: dir)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: saved)), Data(raw.utf8))

        for badName in ["config", "rc", "known_hosts", "authorized_keys", "id.PUB", "../escape"] {
            XCTAssertFalse(Keys.validNewKeyName(badName), badName)
        }
    }

    func testDownloadDanglingSymlinkPolicy() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("HarborSymlink-" + UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: dir) }

        let client = try SFTP(host: "", socket: "", localTest: dir)
        defer { client.stop() }
        try client.start()
        let folder = try client.list(".").0
        let remoteSrc = dir.appendingPathComponent("src.txt")
        let payload = Data("fresh data".utf8)
        try payload.write(to: remoteSrc)

        let missingTarget = dir.appendingPathComponent("should-not-exist.txt")
        let dangling = dir.appendingPathComponent("dangling-link")
        try fm.createSymbolicLink(atPath: dangling.path, withDestinationPath: missingTarget.path)

        XCTAssertThrowsError(try client.download(folder + "/src.txt", to: dangling, expected: UInt64(payload.count), replace: false) { _ in })
        var st = Darwin.stat()
        XCTAssertEqual(lstat(dangling.path, &st), 0)
        XCTAssertEqual(st.st_mode & S_IFMT, S_IFLNK)
        XCTAssertFalse(fm.fileExists(atPath: missingTarget.path))

        try client.download(folder + "/src.txt", to: dangling, expected: UInt64(payload.count), replace: true) { _ in }
        XCTAssertEqual(lstat(dangling.path, &st), 0)
        XCTAssertEqual(st.st_mode & S_IFMT, S_IFREG)
        XCTAssertEqual(try Data(contentsOf: dangling), payload)
        XCTAssertFalse(fm.fileExists(atPath: missingTarget.path))
    }

    @MainActor func testCloseAfterReopenAndTitleSync() throws {
        _ = NSApplication.shared
        let suite = "Harbor.TitleSync." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let ws = Workspace(defaults: defaults)
        var host = try Host.parse("server.invalid")
        host.name = "Old"
        host.group = "Work/Prod"
        ws.save(host)
        ws.library.collapsed = ["Work", "Work/Prod"]
        ws.open(host)
        let original = try XCTUnwrap(ws.current)
        XCTAssertEqual(original.title, "Old")

        host.name = "New"
        host.favorite = true
        ws.save(host)
        XCTAssertEqual(original.title, "New")
        XCTAssertEqual(ws.library.collapsed, ["Work", "Work/Prod"])

        original.live = false
        ws.reopen(original)
        let replacement = try XCTUnwrap(ws.current)
        XCTAssertFalse(replacement === original)
        XCTAssertEqual(replacement.title, "New")

        ws.close(original, force: true)
        XCTAssertTrue(ws.tabs.isEmpty)
    }

    func testFingerprintInfoSkipsFIFO() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("HarborFIFO-" + UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: dir) }
        let fifo = dir.appendingPathComponent("id_fifo").path
        XCTAssertEqual(mkfifo(fifo, 0o600), 0)
        XCTAssertNil(Keys.fingerprintInfo(fifo))
    }
}
