import AppKit
import XCTest
@testable import Harbor

final class SnippetTests: XCTestCase {
    let suite = "Harbor.Snippets." + UUID().uuidString
    let passphrase = UUID().uuidString
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let fullTitle = String(repeating: "я", count: 128)
    let fullCommand = String(repeating: "a", count: 65_536)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        try FileManager.default.removeItem(at: directory)
    }

    @MainActor private func workspace() throws -> Workspace {
        _ = NSApplication.shared
        return Workspace(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
    }

    @MainActor func testEditorUTF8BoundariesAndRejectedEdits() throws {
        let ws = try workspace()
        let item = Snippet(title: fullTitle, command: fullCommand, autoRun: true)
        XCTAssertEqual(item.title.utf8.count, 256)
        XCTAssertEqual(item.command.utf8.count, 65_536)
        XCTAssertTrue(ws.saveSnippet(item))
        for (title, command) in [(fullTitle + "a", "x"), (fullTitle + "я", "x"),
                                 ("test", fullCommand + "a"), ("test", String(repeating: "я", count: 32_769))] {
            let edit = Snippet(id: item.id, title: title, command: command)
            XCTAssertNotNil(edit.sizeIssue)
            XCTAssertFalse(ws.saveSnippet(edit))
            XCTAssertEqual(ws.snippets, [item])
        }
        XCTAssertEqual(try workspace().snippets, [item])
        let data = try Backup.seal(ws.library, password: passphrase)
        XCTAssertEqual(try Backup.open(data, password: passphrase).snippets, [item])
    }

    func testLegacyEncryptedSnippetRemainsIntactAfterTwoRestores() throws {
        var library = Library()
        library.hosts = [try Host.parse("alice@test.invalid")]
        library.folders = ["Работа"]
        let original = [
            Snippet(title: fullTitle + "я", command: "uptime"),
            Snippet(title: "Длинная", command: fullCommand + "x"),
            Snippet(title: fullTitle + "b", command: fullCommand + "\nконец\n", autoRun: true)
        ]
        library.snippets = original
        let url = directory.appendingPathComponent("prior.harbor")
        for _ in 0..<2 {
            try Backup.seal(library, password: passphrase).write(to: url, options: .atomic)
            library = try Backup.read(url, password: passphrase)
            XCTAssertEqual(library.snippets, original)
            XCTAssertEqual(library.snippets?.map { Data($0.command.utf8) }, original.map { Data($0.command.utf8) })
            XCTAssertEqual(library.hosts.first?.login, "alice")
            XCTAssertEqual(library.folders, ["Работа"])
        }
    }

    @MainActor func testLegacyJSONImportPreservesBothSidesOfConflict() throws {
        let ws = try workspace()
        let local = Snippet(title: "На Mac", command: "date")
        XCTAssertTrue(ws.saveSnippet(local))
        let imported = Snippet(id: local.id, title: fullTitle + "я", command: fullCommand + "a", autoRun: true)
        let url = directory.appendingPathComponent("profiles.json")
        try ExportBundle(snippets: [imported]).encoded().write(to: url)
        try ws.importProfiles(from: url)
        try ws.importProfiles(from: url)
        let reopened = try workspace()
        XCTAssertEqual(reopened.snippets.count, 2)
        XCTAssertEqual(reopened.snippets.first, local)
        let restored = try XCTUnwrap(reopened.snippets.last)
        XCTAssertNotEqual(restored.id, local.id)
        XCTAssertEqual(restored.title, imported.title)
        XCTAssertEqual(restored.command, imported.command)
        XCTAssertTrue(restored.autoRun)
        let shortened = Snippet(id: restored.id, title: "Исправлено", command: "uptime")
        XCTAssertTrue(reopened.saveSnippet(shortened))
        XCTAssertEqual(reopened.snippets, [local, shortened])
    }

    @MainActor func testInvalidSnippetsFailBeforeWritingOrImporting() throws {
        let ws = try workspace()
        let url = directory.appendingPathComponent("profiles.json")
        let host = try Host.parse("alice@test.invalid")
        for bad in [Snippet(title: "   ", command: "a"), Snippet(title: "a", command: ""),
                    Snippet(title: "b\0c", command: "a"), Snippet(title: "b", command: "a\0b")] {
            XCTAssertFalse(ws.saveSnippet(bad))
            var library = Library()
            library.snippets = [bad]
            XCTAssertThrowsError(try Backup.seal(library, password: passphrase))
            let bundle = ExportBundle(hosts: [host], folders: ["Work"], snippets: [bad])
            XCTAssertThrowsError(try bundle.encoded())
            try JSONEncoder().encode(bundle).write(to: url)
            XCTAssertThrowsError(try ws.importProfiles(from: url))
            XCTAssertTrue(ws.library.hosts.isEmpty && ws.library.paths.isEmpty && ws.snippets.isEmpty)
        }
    }

    func testDuplicateIDsAndTotalFileLimitsStillApply() throws {
        var library = Library()
        let item = Snippet(title: "Title", command: "date")
        library.snippets = [item, item]
        XCTAssertThrowsError(try Backup.seal(library, password: passphrase))
        XCTAssertThrowsError(try ExportBundle(snippets: [item, item]).encoded())
        let huge = Snippet(title: "Title", command: String(repeating: "a", count: Backup.limit + 1))
        library.snippets = [huge]
        XCTAssertThrowsError(try Backup.seal(library, password: passphrase))
        XCTAssertThrowsError(try ExportBundle(snippets: [huge]).encoded())
    }
}
