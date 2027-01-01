import AppKit
import XCTest
@testable import Harbor

final class IconTests: XCTestCase {
    let suite = "Harbor.Icons." + UUID().uuidString
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        try FileManager.default.removeItem(at: temp)
    }

    @MainActor private func workspace() throws -> Workspace {
        _ = NSApplication.shared
        return Workspace(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
    }

    @MainActor func testSymbolsAndSingleGlyphs() {
        for name in ProfileIcon.symbols {
            XCTAssertNotNil(NSImage(systemSymbolName: name, accessibilityDescription: nil), name)
        }
        for item in ProfileIcon.glyphs + ["👩🏾‍💻", "🏳️‍🌈", "Я"] {
            XCTAssertTrue(ProfileIcon.glyph(item).valid, item)
        }
        for item in ["", " ", "\n", "🇨🇦🇫🇷", "abc", "\u{202e}", "\u{200d}", "a" + String(repeating: "\u{0301}", count: 40)] {
            XCTAssertFalse(ProfileIcon.glyph(item).valid)
        }
    }

    func testFolderIconSurvivesRemovalOfLastLegacyHost() throws {
        let host = Host(address: "example.invalid", group: "West/Lab")
        var lib = Library(hosts: [host], folders: nil)
        lib.setFolderIcon(.glyph("🌍"), at: host.group)
        lib.hosts.removeAll()
        XCTAssertTrue(lib.paths.contains(host.group))
        let password = UUID().uuidString
        let restored = try Backup.open(Backup.seal(lib, password: password), password: password)
        XCTAssertEqual(restored.folderIcons?[host.group], .glyph("🌍"))
        lib.deleteEmptyFolder("West")
        XCTAssertTrue(lib.folderIcons?.isEmpty == true)
    }

    func testMoveRejectsOverlongDescendantWithoutChangingIcons() throws {
        let parent = String(repeating: "A", count: 4094)
        let child = parent + "/B"
        var lib = Library(folders: [child], folderIcons: [child: .glyph("🗂️")])
        XCTAssertThrowsError(try lib.changeFolder(parent, to: "C/" + parent))
        XCTAssertEqual(lib.folders, [child])
        XCTAssertEqual(lib.folderIcons?[child], .glyph("🗂️"))
        XCTAssertThrowsError(try Library.normalized(child + "x"))
        XCTAssertThrowsError(try ExportBundle(folders: [child + "x"]).encoded())
    }

    func testFolderSubtreeAndReset() throws {
        var lib = Library()
        try lib.editFolder("", to: " Work / Lab / East ", icon: .glyph("🧪"))
        lib.setFolderIcon(.symbol("folder.fill", .green), at: "Work/Lab")
        lib.setFolderIcon(.glyph("🏠"), at: "Work")
        try lib.changeFolder("Work/Lab", to: "Other/Renamed")
        XCTAssertEqual(lib.folderIcons?["Other/Renamed/East"], .glyph("🧪"))
        XCTAssertEqual(lib.folderIcons?["Other/Renamed"], .symbol("folder.fill", .green))
        XCTAssertNil(lib.folderIcons?["Work/Lab"])
        XCTAssertThrowsError(try lib.editFolder("Other/Renamed", to: "Work", icon: nil))
        XCTAssertEqual(lib.folderIcons?["Work"], .glyph("🏠"))
        try lib.editFolder("Other/Renamed", to: "Other/Renamed", icon: nil)
        XCTAssertNil(lib.folderIcons?["Other/Renamed"])
        lib.deleteEmptyFolder("Other")
        try lib.changeFolder("", to: "Other/Renamed/East")
        XCTAssertEqual(lib.folderIcons, ["Work": .glyph("🏠")])
    }

    @MainActor func testOldLibraryAndLiveTabIcon() throws {
        let ws = try workspace()
        let old = Data(#"{"hosts":[{"address":"demo.invalid","favorite":true}],"folders":["Test"],"keys":[],"recent":[]}"#.utf8)
        ws.replaceLibrary(try JSONDecoder().decode(Library.self, from: old))
        let original = try XCTUnwrap(ws.library.hosts.first)
        XCTAssertNil(original.icon)
        XCTAssertNil(ws.library.folderIcons)
        ws.library.setIcon(.glyph("🇬🇧"), forHost: original.id)
        ws.moveHost(original.id, to: "Test")
        ws.library.setFolderIcon(.symbol("network", .blue), at: "Test")
        let reloaded = try workspace()
        XCTAssertTrue(reloaded.library.hosts[0].favorite)
        XCTAssertEqual(reloaded.library.icon(for: original), .glyph("🇬🇧"))
        XCTAssertEqual(reloaded.library.folderIcons?["Test"], .symbol("network", .blue))
        reloaded.library.deleteEmptyFolder("Test")
        XCTAssertNotNil(reloaded.library.folderIcons?["Test"])
        reloaded.library.setIcon(nil, forHost: original.id)
        XCTAssertNil(try workspace().library.icon(for: original))
        reloaded.remove(original)
        reloaded.library.setIcon(.glyph("🌍"), forHost: original.id)
        XCTAssertTrue(reloaded.library.hosts.isEmpty)
    }

    @MainActor func testThumbnailAndPortableIcons() throws {
        let file = temp.appendingPathComponent("private-name.png")
        let input = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 160, pixelsHigh: 80,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        memset(try XCTUnwrap(input.bitmapData), 255, input.bytesPerRow * input.pixelsHigh)
        try XCTUnwrap(input.representation(using: .png, properties: [:])).write(to: file)
        let icon = try ProfileIcon.load(file)
        try FileManager.default.removeItem(at: file)
        guard case .bitmap(let bytes) = icon else { return XCTFail("No image") }
        let image = try XCTUnwrap(ProfileIcon.image(bytes))
        XCTAssertEqual(image.width, 48)
        XCTAssertEqual(image.height, 48)
        XCTAssertEqual(bytes[3], 0)
        XCTAssertEqual(bytes[(24 * 48 + 24) * 4 + 3], 255)
        var host = Host(address: "sample.invalid", group: "East/Work")
        host.icon = icon
        let folders: [String: ProfileIcon] = ["East": .glyph("🌍"), "East/Work": .symbol("network", .red)]
        let lib = Library(hosts: [host], folders: ["East/Work"], folderIcons: folders)
        let password = UUID().uuidString
        let restored = try Backup.open(Backup.seal(lib, password: password), password: password)
        XCTAssertEqual(restored.hosts.first?.icon, icon)
        XCTAssertEqual(restored.folderIcons, folders)
        let export = ExportBundle(hosts: lib.hosts, folders: lib.paths, folderIcons: folders)
        let json = try export.encoded()
        XCTAssertFalse(String(decoding: json, as: UTF8.self).contains(file.lastPathComponent))
        let url = temp.appendingPathComponent("test.json")
        try json.write(to: url)
        let ws = try workspace()
        try ws.importProfiles(from: url)
        XCTAssertEqual(ws.library.folderIcons, folders)
        XCTAssertEqual(ws.library.hosts.first?.icon, icon)
        ws.library.setFolderIcon(.glyph("🐧"), at: "East")
        try ws.importProfiles(from: url)
        XCTAssertEqual(ws.library.folderIcons?["East"], .glyph("🐧"))
        XCTAssertEqual(ws.library.hosts.count, 1)
    }

    @MainActor func testBadIconsRejectedBeforeImport() throws {
        let ws = try workspace()
        let url = temp.appendingPathComponent("test.json")
        for icon in [ProfileIcon.bitmap(Data([1])), .symbol("invalid", nil), .glyph("ab")] {
            let item = ExportBundle(folders: ["Work"], folderIcons: ["Work": icon])
            XCTAssertThrowsError(try item.encoded())
            try JSONEncoder().encode(item).write(to: url)
            XCTAssertThrowsError(try ws.importProfiles(from: url))
            XCTAssertTrue(ws.library.paths.isEmpty)
        }
        XCTAssertThrowsError(try ExportBundle(folderIcons: ["Ghost": .glyph("👻")]).encoded())
        XCTAssertThrowsError(try ProfileIcon.load(url))
        XCTAssertNil(ProfileIcon.image(Data([1, 2])))
    }
}
