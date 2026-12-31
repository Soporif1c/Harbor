import Foundation
import Darwin
import AppKit
import SwiftUI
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

    func testNetworkCounterAwkScriptsHandleHighTrafficAndTunnelColumns() throws {
        func runAwk(_ script: String, input: String) throws -> String {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/awk")
            p.arguments = [script]
            let inPipe = Pipe()
            let outPipe = Pipe()
            p.standardInput = inPipe
            p.standardOutput = outPipe
            p.standardError = FileHandle.nullDevice
            try p.run()
            try inPipe.fileHandleForWriting.write(contentsOf: Data(input.utf8))
            try inPipe.fileHandleForWriting.close()
            let output = outPipe.fileHandleForReading.readDataToEndOfFile()
            try outPipe.fileHandleForReading.close()
            p.waitUntilExit()
            XCTAssertEqual(p.terminationStatus, 0)
            return String(decoding: output, as: UTF8.self).clean
        }

        let linuxInput = """
        Inter-|   Receive                                                |  Transmit
         face |bytes    packets errs drop fifo frame compressed multicast|bytes    packets errs drop fifo colls carrier compressed
            lo:98765432 100 0 0 0 0 0 0 98765432 100 0 0 0 0 0 0
          eth0:  1024  10 0 0 0 0 0 0   2048  20 0 0 0 0 0 0
          eth1:52428800  50 0 0 0 0 0 0 10485760  60 0 0 0 0 0 0
        """
        XCTAssertEqual(try runAwk(ServerTool.linuxNetAwk, input: linuxInput), "NET 52429824 10487808")

        let darwinInput = """
        Name       Mtu   Network       Address            Ipkts Ierrs     Ibytes    Opkts Oerrs     Obytes  Coll
        lo0        16384 <Link#1>                         71673     0  291748624    71673     0  291748624     0
        en0        1500  <Link#14>   02:00:00:00:00:01  2608559     0       1000  1015610     0       2000     0
        utun5      1500  <Link#27>                       721579     0       3000   488679     0       4000     0
        """
        XCTAssertEqual(try runAwk(ServerTool.darwinNetAwk, input: darwinInput), "NET 4000 6000")
    }

    func testTransferGateAbortsHungSFTPAndForwardsCheckpoint() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("HarborGate-" + UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: dir) }

        let client = try SFTP(host: "", socket: "", localTest: dir)
        defer { client.stop() }
        try client.start()

        let gate = TransferGate()
        gate.attach(client)
        XCTAssertNotNil(client.checkpoint)
        gate.abortClients()
        XCTAssertTrue(gate.isCancelled)
        XCTAssertThrowsError(try client.list(".")) { error in
            XCTAssertTrue(error is SFTPCancelled)
        }

        let file = EditingFile(path: "/tmp/конфиг.txt", name: "конфиг", content: "a=1\n")
        let saved = try EditorBackup.save(file, into: dir)
        XCTAssertTrue(saved.lastPathComponent.hasSuffix("-file.bak"))
        XCTAssertEqual(try Data(contentsOf: saved), Data("a=1\n".utf8))
    }

    @MainActor func testFileStoreDefersFollowDuringEditorAndReplaceLibraryPrunesMetadata() async throws {
        _ = NSApplication.shared
        let suite = "Harbor.Prune." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = FileStore(host: "harbor.invalid", socket: "")
        store.loaded = true
        store.path = "/opt"
        store.draft = EditorDraft(EditingFile(path: "/opt/app.conf", name: "app.conf", content: "x=1"))
        store.follow("/tmp")
        try await Task.sleep(nanoseconds: 200_000_000)
        // Follow must not start SFTP or report a connection error while editor is open.
        XCTAssertFalse(store.busy)
        XCTAssertNil(store.problem)
        store.draft = nil
        for _ in 0..<40 where store.problem == nil && !store.busy {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertNotNil(store.problem)

        let ws = Workspace(defaults: defaults)
        let kept = Host(address: "kept.invalid", login: "root")
        let dropped = Host(address: "dropped.invalid", login: "root")
        ws.features.colors[kept.id] = .green
        ws.features.colors[dropped.id] = .red
        ws.features.toggle("/var", host: kept.id)
        ws.features.toggle("/etc", host: dropped.id)
        ws.selectedHostID = dropped.id

        var next = Library()
        next.hosts = [kept]
        ws.replaceLibrary(next)
        XCTAssertEqual(ws.features.colors[kept.id], .green)
        XCTAssertNil(ws.features.colors[dropped.id])
        XCTAssertEqual(ws.features.directories[kept.id], ["/var"])
        XCTAssertNil(ws.features.directories[dropped.id])
        XCTAssertNil(ws.selectedHostID)
    }

    @MainActor func testCodeEditorExternalSyncAndDismantle() throws {
        _ = NSApplication.shared
        var value = "initial"
        let binding = Binding(get: { value }, set: { value = $0 })
        let editor = CodeEditor(text: binding, findRequest: 0)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 240),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let host = NSHostingView(rootView: editor)
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        func findTextView(_ view: NSView) -> NSTextView? {
            if let tv = view as? NSTextView { return tv }
            for sub in view.subviews {
                if let tv = findTextView(sub) { return tv }
            }
            return nil
        }
        let textView = try XCTUnwrap(findTextView(host))
        XCTAssertEqual(textView.string, "initial")
        value = "updated"
        host.rootView = CodeEditor(text: Binding(get: { value }, set: { value = $0 }), findRequest: 0)
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(textView.string, "updated")

        let coordinator = editor.makeCoordinator()
        let scroll = try XCTUnwrap(textView.enclosingScrollView)
        let pending = DispatchWorkItem {}
        coordinator.work = pending
        CodeEditor.dismantleNSView(scroll, coordinator: coordinator)
        XCTAssertTrue(pending.isCancelled)
        XCTAssertNil(coordinator.work)
        XCTAssertNil(coordinator.observer)
    }

    @MainActor func testEditorDraftKeepsBackupChoiceAndCannotReviveCancelledEdit() {
        let store = FileStore(host: "harbor.invalid", socket: "")
        let draft = EditorDraft(EditingFile(path: "/app.conf", name: "app.conf", content: "a=1"))
        store.draft = draft
        let sheet = RemoteEditorSheet(store: store, draft: draft, enhanced: true)
        sheet.draft.file.content = "a=2"
        sheet.draft.file.keepBackup = false
        XCTAssertEqual(store.draft?.file.content, "a=2")
        XCTAssertEqual(store.draft?.file.original, "a=1")
        XCTAssertEqual(store.draft?.file.keepBackup, false)
        store.draft = nil
        sheet.draft.file.content = "late change"
        XCTAssertNil(store.draft)
        store.draft = EditorDraft(EditingFile(path: "/app.conf", name: "app.conf", content: "a=3"))
        store.saveText(sheet.draft.file)
        XCTAssertNil(store.problem)
        XCTAssertEqual(store.draft?.file.content, "a=3")
    }

    @MainActor func testPreviewHoldsOnlyLastPendingPath() async throws {
        let store = FileStore(host: "harbor.invalid", socket: "")
        store.loaded = true
        store.path = "/opt"
        store.preview = try FilePreview(name: "app.conf", data: Data("x=1".utf8))
        store.follow("/tmp")
        try await Task.sleep(nanoseconds: 250_000_000)
        XCTAssertNil(store.problem)
        store.follow("/opt")
        store.preview = nil
        try await Task.sleep(nanoseconds: 250_000_000)
        XCTAssertNil(store.problem)
        XCTAssertEqual(store.path, "/opt")
    }
}
