import SwiftUI

struct PanePair: Codable {
    var first: UUID
    var second: UUID
    var sideBySide: Bool
    func contains(_ id: UUID) -> Bool { id == first || id == second }
}

enum RetrySchedule {
    static func delay(code: Int32?, previouslyReady: Bool, attempt: Int) -> Int? {
        guard code == 255, previouslyReady || attempt > 0, (0..<3).contains(attempt) else { return nil }
        return [3, 10, 30][attempt]
    }
}

extension Workspace {
    func setReconnect(_ enabled: Bool, for session: Session) {
        guard !locked, let id = session.host?.id else { return }
        let index = library.hosts.firstIndex { $0.id == id }
        if let index, !readOnly { library.hosts[index].reconnect = enabled }
        for tab in tabs where tab === session || (index != nil && tab.host?.id == id) {
            tab.reconnectEnabled = enabled
            if !enabled { tab.cancelRetry() }
        }
    }

    func bind(_ session: Session) {
        session.view.onUserInput = { [weak self, weak session] data in
            guard let self, let session else { return }
            self.broadcastInput(from: session, data: data)
        }
        session.view.focused = { [weak self, weak session] in
            guard let self, let session, self.split?.contains(session.id) == true, !self.locked else { return }
            if self.page != .tab(session.id) { self.page = .tab(session.id) }
        }
        session.onExit = { [weak self, weak session] code in
            guard let self, let session else { return }
            self.refreshBroadcastState()
            guard session.reconnectEnabled, !self.locked,
                  let seconds = RetrySchedule.delay(code: code, previouslyReady: session.ready, attempt: session.attempts) else { return }
            self.broadcast = false
            session.retryDelay = seconds
            session.retryTask = Task { @MainActor [weak self, weak session] in
                for remaining in (1...seconds).reversed() {
                    guard !Task.isCancelled else { return }
                    session?.retryDelay = remaining
                    do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
                }
                guard let self, let session, !Task.isCancelled else { return }
                self.reopen(session, automatic: true)
            }
        }
    }

    func reopen(_ previous: Session, automatic: Bool = false) {
        previous.cancelRetry()
        guard !locked, previous.action == nil, !previous.live, !automatic || previous.reconnectEnabled, let i = tabs.firstIndex(where: { $0 === previous }) else { return }
        do {
            if let h = previous.host { _ = try h.validated() }
            let replacement = try Session(previous.job, id: previous.id)
            replacement.attempts = automatic ? previous.attempts + 1 : 0
            replacement.customTitle = previous.customTitle
            replacement.followTerminal = previous.followTerminal
            replacement.showFiles = previous.showFiles
            replacement.dualFiles = previous.dualFiles
            replacement.localFiles.url = previous.localFiles.url
            replacement.reconnectEnabled = previous.reconnectEnabled
            replacement.monitorEnabled = previous.monitorEnabled
            replacement.broadcastIncluded = !broadcast && !automatic
            bind(replacement)
            tabs[i] = replacement
            if closing?.id == previous.id { closing = replacement }
            // A background tab has no mounted view to launch its new process.
            if automatic { launchRetry(replacement) }
        } catch { self.error = error.localizedDescription }
    }

    func select(_ tab: Session) {
        page = .tab(tab.id)
        DispatchQueue.main.async { [weak self, weak tab] in
            guard let self, let tab, !self.locked, self.current === tab else { return }
            tab.view.window?.makeFirstResponder(tab.view)
        }
    }
    func divide(with other: Session? = nil, sideBySide: Bool) {
        guard !locked, let original = current else { return }
        var neighbor = other
        if neighbor == nil {
            if let pair = split, pair.contains(original.id) {
                split?.sideBySide = sideBySide
                return
            }
            open()
            neighbor = current
        }
        guard let neighbor, original !== neighbor else { return }
        for item in [original, neighbor] { item.dualFiles = false }
        split = PanePair(first: original.id, second: neighbor.id, sideBySide: sideBySide)
        select(neighbor)
    }
}

struct PaneLayout: View {
    @EnvironmentObject var ws: Workspace
    var body: some View {
        if let tab = ws.current {
            if let pair = ws.split, pair.contains(tab.id),
               let left = ws.tabs.first(where: { $0.id == pair.first }),
               let right = ws.tabs.first(where: { $0.id == pair.second }) {
                if pair.sideBySide {
                    HSplitView { pane(left); pane(right) }
                } else {
                    VSplitView { pane(left); pane(right) }
                }
            } else {
                ShellView(tab: tab).id(ObjectIdentifier(tab))
            }
        }
    }
    private func pane(_ tab: Session) -> some View {
        ShellView(tab: tab, paired: true)
            .id(ObjectIdentifier(tab))
            .frame(minWidth: 305, maxWidth: .infinity, minHeight: 200, maxHeight: .infinity)
            .overlay(Rectangle().strokeBorder(ws.current === tab ? Color.accent.opacity(0.85) : .clear, lineWidth: 1.5).allowsHitTesting(false))
    }
}

struct PaneMenu: View {
    @EnvironmentObject var ws: Workspace
    var body: some View {
        Menu {
            let isSplit = ws.current.flatMap { cur in ws.split?.contains(cur.id) } == true
            if let pair = ws.split, isSplit {
                Button(L("Maximize Active Pane", "Оставить активную панель")) { ws.split = nil }
                Button(pair.sideBySide ? L("Stack Vertically", "Расположить друг под другом") : L("Arrange Side by Side", "Расположить рядом")) { ws.split?.sideBySide.toggle() }
                Button(L("Swap Panes", "Поменять местами")) { ws.split = PanePair(first: pair.second, second: pair.first, sideBySide: pair.sideBySide) }
                Divider()
            } else {
                Button(L("Split Vertically", "Разделить по вертикали"), systemImage: "rectangle.split.2x1") { ws.divide(sideBySide: true) }
                Button(L("Split Horizontally", "Разделить по горизонтали"), systemImage: "rectangle.split.1x2") { ws.divide(sideBySide: false) }
            }
            if ws.tabs.count > 1 {
                Divider()
                ForEach(Array(ws.tabs.enumerated()), id: \.element.id) { i, other in
                    if other !== ws.current {
                        Menu("\(i+1) · \(other.title)") {
                            Button(L("Show on Right", "Показать справа")) { ws.divide(with: other, sideBySide: true) }
                            Button(L("Show Below", "Показать снизу")) { ws.divide(with: other, sideBySide: false) }
                        }
                    }
                }
            }
        } label: { Image(systemName: "rectangle.split.2x1").font(.title3).frame(width: 26, height: 26) }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help(L("Split Terminal  ⌘D", "Разделить терминал  ⌘D"))
    }
}
