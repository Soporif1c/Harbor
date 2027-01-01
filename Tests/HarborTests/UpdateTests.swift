import CryptoKit
import XCTest
@testable import Harbor

final class UpdateTests: XCTestCase {
    let old = ReleaseVersion("0.1.0")!
    let next = ReleaseVersion("0.1.1")!

    func testQuitIsDeferredUntilDismissalAndConsumedOnce() {
        var request = UpdateQuit.idle
        XCTAssertFalse(request.didDismiss(), "Closing ordinary settings must never quit")
        request.request()
        request.request()
        XCTAssertEqual(request, .dismissingSettings)
        XCTAssertTrue(request.didDismiss())
        XCTAssertEqual(request, .terminating)
        XCTAssertFalse(request.didDismiss())
    }

    func testRestartOnlyAfterConfirmedSuccessfulInstall() throws {
        var calls = [String]()
        var quit = UpdateQuit.idle
        func install() { calls.append("install") }
        func restart() { calls.append("restart") }
        try quit.finish(automatic: false, install: install, restart: restart)
        XCTAssertTrue(calls.isEmpty)
        try quit.finish(automatic: true, install: install, restart: restart)
        XCTAssertEqual(calls, ["install"])
        calls.removeAll()
        quit.request()
        XCTAssertTrue(quit.didDismiss())
        quit = .idle // applicationShouldTerminate was cancelled
        try quit.finish(automatic: true, install: install, restart: restart)
        XCTAssertEqual(calls, ["install"])
        calls.removeAll()
        quit.request()
        XCTAssertTrue(quit.didDismiss())
        XCTAssertThrowsError(try quit.finish(automatic: true, install: { throw UpdateError.invalid }, restart: restart))
        XCTAssertEqual(quit, .idle)
        XCTAssertTrue(calls.isEmpty)
        for automatic in [false, true] {
            quit.request()
            XCTAssertTrue(quit.didDismiss())
            try quit.finish(automatic: automatic, install: install, restart: restart)
            try quit.finish(automatic: false, install: install, restart: restart)
            XCTAssertEqual(calls, ["install", "restart"])
            calls.removeAll()
        }
    }

    func testRestartRejectsMissingBundleOrProcess() {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        XCTAssertThrowsError(try UpdateRelaunch.schedule(missing, after: getpid()))
        XCTAssertThrowsError(try UpdateRelaunch.schedule(missing, after: 0))
    }

    func testVersionAndReleasePolicy() throws {
        for bad in ["v0.1.1", "1.1", "1.0.0-beta", "01.0.0", "1.-1.2", "1..0", "1.0.0\n", "1.0.0/"] {
            XCTAssertNil(ReleaseVersion(bad))
        }
        XCTAssertGreaterThan(ReleaseVersion("0.10.0")!, ReleaseVersion("0.9.9")!)
        func release(_ tag: String, _ draft: Bool = false, _ beta: Bool = false) -> HarborRelease {
            HarborRelease(tag_name: tag, draft: draft, prerelease: beta, assets: [])
        }
        XCTAssertNil(try release("v0.1.1", true).newer(than: old))
        XCTAssertNil(try release("v0.1.1", false, true).newer(than: old))
        XCTAssertNil(try release("v0.1.0").newer(than: next))
        XCTAssertNil(try release("v0.1.1").newer(than: next))
        XCTAssertEqual(try release("v0.1.1").newer(than: old), next)
        XCTAssertThrowsError(try release("0.1.1").newer(than: old))
    }

    func testPublicReleaseRedirects() {
        for host in ["api.github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com"] {
            XCTAssertTrue(ReleaseClient.allowed(URL(string: "https://" + host + "/asset")))
        }
        for url in ["https://example.org/", "http://api.github.com/", "https://api.github.com.invalid/a",
                    "https://api.github.com:9443/", "https://user@api.github.com/", "file:///tmp/archive"] {
            XCTAssertFalse(ReleaseClient.allowed(URL(string: url)))
        }
    }

    func testAssetLimitsAndNames() throws {
        let good = HarborRelease.Asset(id: 1, name: "asset", size: 64)
        func get(_ items: [HarborRelease.Asset]) throws -> Int {
            try HarborRelease(tag_name: "v0.1.1", draft: false, prerelease: false, assets: items)
                .asset("asset", limit: 64).id
        }
        XCTAssertEqual(try get([good]), 1)
        XCTAssertThrowsError(try get([good,good]))
        XCTAssertThrowsError(try get([]))
        XCTAssertThrowsError(try get([.init(id: 1, name: "asset", size: 65)]))
        XCTAssertThrowsError(try get([.init(id: -1, name: "asset", size: 5)]))
        XCTAssertThrowsError(try get([.init(id: 1, name: "../asset", size: 5)]))
        XCTAssertFalse(VerifiedUpdate.installed(URL(fileURLWithPath: "/Volumes/Harbor/Harbor.app")))
    }

    func testSignatureBindsVersionAndExactArchive() throws {
        let key = Curve25519.Signing.PrivateKey()
        let data = Data("fixture".utf8)
        let signature = try key.signature(for: Data("Harbor-update-v1\n0.1.1\n".utf8) + data)
        let pub = key.publicKey.rawRepresentation
        func verify(_ version: ReleaseVersion, _ bytes: Data, _ publicKey: Data) throws -> VerifiedUpdate {
            try VerifiedUpdate(version: version, archive: bytes, signature: signature, publicKey: publicKey)
        }
        XCTAssertEqual(try verify(next, data, pub).version, next)
        XCTAssertThrowsError(try verify(next, data + Data([0]), pub))
        XCTAssertThrowsError(try verify(old, data, pub))
        XCTAssertThrowsError(try verify(next, data, Curve25519.Signing.PrivateKey().publicKey.rawRepresentation))
    }

    // With HARBOR_TEST_DIST set, exercise an actual signed bundle in a disposable
    // folder. The optional GitHub check uses the published detached signature.
    func testPackagedUpgrade() async throws {
        let old = ReleaseVersion("0.2.0")!
        guard let path = ProcessInfo.processInfo.environment["HARBOR_TEST_DIST"] else {
            throw XCTSkip("Set HARBOR_TEST_DIST to a built dist directory")
        }
        let dist = URL(fileURLWithPath: path)
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: dir) }
        let app = dir.appendingPathComponent("Harbor.app")
        let zip = dist.appendingPathComponent("Harbor-macOS.zip")
        let unpack = try Process.run(URL(fileURLWithPath: "/usr/bin/ditto"), arguments: ["-x", "-k", zip.path, dir.path])
        unpack.waitUntilExit()
        XCTAssertEqual(unpack.terminationStatus, 0)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dir.path), ["Harbor.app"])
        let resources = app.appendingPathComponent("Contents/Resources")
        let license = try String(contentsOf: resources.appendingPathComponent("Harbor-LICENSE.txt"), encoding: .utf8)
        XCTAssertTrue(license.contains("https://github.com/Soporif1c/Harbor"))
        XCTAssertTrue(license.contains("prior written permission"))
        XCTAssertTrue(fm.fileExists(atPath: resources.appendingPathComponent("SwiftTerm-LICENSE.txt").path))
        let info = app.appendingPathComponent("Contents/Info.plist")
        var metadata = try XCTUnwrap(NSDictionary(contentsOf: info) as? [String: Any])
        let target = try XCTUnwrap(ReleaseVersion(try XCTUnwrap(metadata["CFBundleShortVersionString"] as? String)))
        let publicKey = try VerifiedUpdate.readKey(app)
        let update: VerifiedUpdate
        if ProcessInfo.processInfo.environment["HARBOR_TEST_RELEASE"] == "1" {
            let published = try await ReleaseClient.fetch(current: old, publicKey: publicKey)
            update = try XCTUnwrap(published)
            let repeated = try await ReleaseClient.fetch(current: target, publicKey: publicKey)
            XCTAssertNil(repeated)
        } else {
            let archive = try Data(contentsOf: zip)
            let key = Curve25519.Signing.PrivateKey()
            let signature = try key.signature(for: Data("Harbor-update-v1\n\(target.value)\n".utf8) + archive)
            update = try VerifiedUpdate(version: target, archive: archive, signature: signature,
                                        publicKey: key.publicKey.rawRepresentation)
        }
        XCTAssertEqual(target, update.version)
        XCTAssertThrowsError(try update.replace(app, current: target))
        XCTAssertThrowsError(try update.replace(app, current: old))
        metadata["CFBundleShortVersionString"] = old.value
        try PropertyListSerialization.data(fromPropertyList: metadata, format: .xml, options: 0).write(to: info)
        try update.replace(app, current: old)
        XCTAssertEqual(NSDictionary(contentsOf: info)?["CFBundleShortVersionString"] as? String, target.value)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dir.path), ["Harbor.app"])
    }
}
