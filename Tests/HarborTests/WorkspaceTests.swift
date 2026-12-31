import SwiftUI
import XCTest
@testable import Harbor

final class WorkspaceTests: XCTestCase {
    @MainActor private func workspace() throws -> Workspace {
        _ = NSApplication.shared
        let suite = "Harbor.WorkspaceTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        return Workspace(defaults: defaults)
    }

    func testDirectoryFormats() {
        XCTAssertEqual(RemoteDirectory.shellTitle("user@demo: /opt/app files"), "/opt/app files")
        XCTAssertEqual(RemoteDirectory.shellTitle("user@demo:~/a:b"), "~/a:b")
        XCTAssertEqual(RemoteDirectory.sftpPath("~/a:b"), "./a:b")
        XCTAssertEqual(RemoteDirectory.sftpPath("~"), ".")
        XCTAssertEqual(RemoteDirectory.osc7("file://demo/opt/a%20b"), "/opt/a b")
        XCTAssertEqual(RemoteDirectory.osc7("/tmp"), "/tmp")
        for text in ["file://demo/a%00b", "file://domain/a%0Ab", "http://demo/tmp", "file://u@demo/tmp", "relative"] {
            XCTAssertNil(RemoteDirectory.osc7(text))
        }
        for title in ["vim: /tmp", "user@demo: relative", "user@demo: /x\n", "a@b: /\u{202e}"] {
            XCTAssertNil(RemoteDirectory.shellTitle(title))
        }
    }

    @MainActor func testFileSettingsPersistAndSurviveReconnect() throws {
        _ = NSApplication.shared
        let suite = "Harbor.FileDefaults." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let ws = Workspace(defaults: defaults)
        ws.open(Host(address: "harbor.invalid"))
        let ssh = try XCTUnwrap(ws.current)
        XCTAssertTrue(ssh.showFiles && ssh.followTerminal && !ssh.dualFiles)
        ws.showRemoteFiles = false
        ws.followRemoteFolder = false
        let restored = Workspace(defaults: defaults)
        XCTAssertFalse(restored.showRemoteFiles || restored.followRemoteFolder)
        XCTAssertFalse(ssh.showFiles || ssh.followTerminal)
        ssh.showFiles = true
        ssh.stop()
        ws.reopen(ssh)
        let replacement = try XCTUnwrap(ws.current)
        XCTAssertTrue(replacement.showFiles && !replacement.followTerminal)
        ws.open()
        XCTAssertFalse(try XCTUnwrap(ws.current).showFiles)
    }

    @MainActor func testRepeatedSplitLayoutRetainsBothConsoles() async throws {
        let ws = try workspace()
        ws.open(Host(address: "harbor.invalid"))
        let ssh = try XCTUnwrap(ws.current)
        ws.open()
        let other = try XCTUnwrap(ws.current)
        for tab in ws.tabs {
            tab.started = true // no external processes
            tab.view.feed(text: "\u{1B}[92mvisible\u{1B}[0m")
        }
        let frame = NSRect(x: 0, y: 0, width: 1050, height: 700)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        let root = NSHostingView(rootView: PaneLayout().environmentObject(ws))
        root.frame = frame
        window.contentView = root
        defer { window.contentView = nil }
        ws.select(ssh)
        ws.divide(with: other, sideBySide: true)
        for i in 0..<12 {
            ws.divide(sideBySide: i.isMultiple(of: 2))
            try await Task.sleep(nanoseconds: 45_000_000)
            root.layoutSubtreeIfNeeded()
            for tab in ws.tabs {
                XCTAssertTrue(tab.view.window === window)
                XCTAssertGreaterThan(tab.view.frame.width, 100)
                XCTAssertGreaterThan(tab.view.frame.height, 60)
                XCTAssertTrue(String(decoding: tab.view.getTerminal().getBufferAsData(), as: UTF8.self).contains("visible"))
            }
        }
        ws.close(other, force: true)
        try await Task.sleep(nanoseconds: 80_000_000)
        root.layoutSubtreeIfNeeded()
        XCTAssertTrue(ssh.view.window === window)
        XCTAssertGreaterThan(ssh.view.frame.width, 800)
        XCTAssertTrue(ssh.showFiles)
        // Inspect the painted text area too. A healthy buffer can coexist with
        // a blank or detached AppKit view.
        let area = ssh.view.bounds
        let image = try XCTUnwrap(ssh.view.bitmapImageRepForCachingDisplay(in: area))
        ssh.view.cacheDisplay(in: area, to: image)
        var painted = 0
        for y in 0..<image.pixelsHigh {
            for x in 0..<min(image.pixelsWide, 165) where painted < 30 {
                if let pixel = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                   pixel.greenComponent > 0.6 && pixel.redComponent < 0.55 {
                    painted += 1
                }
            }
            if painted >= 30 { break }
        }
        XCTAssertGreaterThanOrEqual(painted, 30)
    }

    @MainActor func testOutgoingHostCannotTakeBackConsole() throws {
        _ = NSApplication.shared
        let tab = try Session(.local)
        let frame = NSRect(x: 0, y: 0, width: 650, height: 350)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        let old = TerminalHostView(frame: frame)
        let new = TerminalHostView(frame: .zero)
        window.contentView?.addSubview(old)
        window.contentView?.addSubview(new)
        old.mount(tab.view)
        new.mount(tab.view)
        old.mount(tab.view)
        old.unmount()
        XCTAssertTrue(tab.view.superview === new)
        XCTAssertEqual(tab.view.frame, frame)
        new.frame.size = NSSize(width: 520, height: 220)
        new.layoutSubtreeIfNeeded()
        XCTAssertEqual(tab.view.frame.size, new.bounds.size)
    }

    @MainActor func testFileClickSelectsAndOnlyDoubleClickTransfers() async throws {
        _ = NSApplication.shared
        let store = FileStore(host: "harbor.invalid", socket: "")
        let item = RemoteItem(name: "report.log", size: 12, mode: 0o100600)
        store.items = [item]
        let selection = Binding(get: { store.selectedName }, set: { store.selectedName = $0 })
        var transfers = 0
        let window = NSWindow(contentRect: NSRect(x: -2000, y: -2000, width: 290, height: 32),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let row = NSHostingView(rootView: RemoteFileRow(item: item, selection: selection) { transfers += 1 })
        window.contentView = row
        window.orderFrontRegardless()
        defer { window.orderOut(nil); window.contentView = nil }
        row.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        try await waitUntil { window.isVisible && row.window === window && !row.bounds.isEmpty }
        try await Task.sleep(nanoseconds: 350_000_000)
        func click(_ count: Int) throws {
            let center = NSPoint(x: row.bounds.midX, y: row.bounds.midY)
            XCTAssertNotNil(row.hitTest(center))
            let point = row.convert(center, to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: type, location: point,
                                               modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: window.windowNumber, context: nil,
                                               eventNumber: count, clickCount: count, pressure: 1)
                window.sendEvent(try XCTUnwrap(event))
            }
        }
        try click(1)
        try await Task.sleep(nanoseconds: UInt64((NSEvent.doubleClickInterval + 0.2) * 1_000_000_000))
        XCTAssertEqual(store.selectedName, item.name)
        XCTAssertEqual(transfers, 0)
        try click(1)
        try await Task.sleep(nanoseconds: 70_000_000)
        try click(2)
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(transfers, 1)
        store.path = "/opt"
        XCTAssertNil(store.selectedName)
        store.selectedName = item.name
        store.items = []
        XCTAssertNil(store.selectedName)
    }

    @MainActor func testStaleFileActionIsBlocked() {
        let store = FileStore(host: "harbor.invalid", socket: "")
        store.path = "/opt"
        XCTAssertTrue(store.stillIn("/opt"))
        store.busy = true
        XCTAssertFalse(store.stillIn("/opt"))
        store.path = "/tmp"
        store.busy = false
        XCTAssertFalse(store.stillIn("/opt"))
        XCTAssertNotNil(store.problem)
    }

    @MainActor func testOneShotActions() throws {
        let ws = try workspace()
        var host = Host(address: "harbor.invalid", login: "root")
        XCTAssertEqual(RemoteAction.update(host).command, "apt update && apt upgrade -y")
        XCTAssertEqual(RemoteAction.reboot(host).command, "reboot")
        host.login = "demo"
        host.localPort = "1234"
        host.remotePort = "4444"
        host.forwardAgent = true
        XCTAssertEqual(RemoteAction.update(host).command, "sudo apt update && sudo apt upgrade -y")
        XCTAssertEqual(RemoteAction.reboot(host).command, "sudo reboot")
        let args = host.sshArgs(socket: "", commandOnly: true)
        XCTAssertEqual(args.suffix(2), ["--", "harbor.invalid"])
        XCTAssertTrue(args.contains("ClearAllForwardings=yes"))
        XCTAssertFalse(args.contains("-L") || args.contains("-M") || args.contains("ForwardAgent=yes"))
        let action = RemoteAction(host: host, title: "Test", command: "printf harbor-preset")
        ws.panel = .command(action)
        ws.runConfirmed(action) // stale profile
        XCTAssertTrue(ws.tabs.isEmpty)
        let tab = try Session(.command(action))
        ws.tabs = [tab]
        XCTAssertEqual(ws.liveTabCount, 0)
        XCTAssertFalse(tab.broadcastIncluded || tab.reconnectEnabled || tab.monitorEnabled)
        tab.stop()
        ws.reopen(tab)
        XCTAssertTrue(ws.current == nil && ws.tabs.first === tab)
        XCTAssertThrowsError(try Session(.command(.init(host: host, title: "Bad", command: "x\u{0}"))))
    }

    @MainActor private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<150 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTFail("Timeout waiting for the local fixture")
    }

    @MainActor func testLiveFollowAndCommand() async throws {
        guard let socket = ProcessInfo.processInfo.environment["HARBOR_TEST_SOCKET"] else { throw XCTSkip("Local SSH fixture") }
        _ = NSApplication.shared
        let host = Host(address: "harbor.invalid", login: "demo")
        let tab = try Session(.ssh(host))
        let files = FileStore(host: host.address, socket: socket)
        tab.files = files
        tab.showFiles = true
        tab.ready = true
        tab.view.feed(text: "\u{1B}]0;demo@demo: /opt\u{7}")
        try await waitUntil { files.path == "/opt" }
        files.busy = true
        tab.view.feed(text: "\u{1B}]7;file://demo/tmp\u{7}\u{1B}]7;file://demo/a%20b\u{7}")
        try await waitUntil { tab.remoteDirectory == "/a b" }
        files.busy = false
        try await waitUntil { files.path == "/a b" }
        tab.followTerminal = false
        tab.view.feed(text: "\u{1B}]7;file://demo/etc\u{7}")
        try await waitUntil { tab.remoteDirectory == "/etc" }
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(files.path, "/a b")
        tab.followTerminal = true
        try await waitUntil { files.path == "/etc" }
        let command = try Session(.command(.init(host: host, title: "Test", command: "printf harbor-preset")))
        command.start(sshOptions: ["-F", "/dev/null", "-S", socket, "-o", "ProxyCommand=/usr/bin/false"])
        try await waitUntil { !command.live }
        XCTAssertTrue(command.success)
        let tool = try Session(.command(.init(host: host, title: "Test", command: "printf harbor-preset")))
        tool.start(master: socket)
        try await waitUntil { !tool.live }
        XCTAssertTrue(tool.success)
        XCTAssertTrue(String(decoding: tool.view.getTerminal().getBufferAsData(), as: UTF8.self).contains("preset-ok"))
        XCTAssertTrue(String(decoding: command.view.getTerminal().getBufferAsData(), as: UTF8.self).contains("preset-ok"))
    }
}
