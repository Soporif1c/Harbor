import SwiftUI
import LocalAuthentication

extension Workspace {
    func lockWorkspace() {
        authContext?.invalidate()
        authContext = nil
        authenticating = false
        authMessage = ""
        guard !locked else { return }
        if let modal = NSApp.modalWindow {
            if let savePanel = modal as? NSSavePanel {
                savePanel.cancel(nil)
            } else {
                NSApp.abortModal()
            }
        }
        broadcast = false
        tabs.forEach { $0.cancelRetry() }
        closing = nil
        error = nil
        panel = nil
        NSApp.keyWindow?.makeFirstResponder(nil)
        locked = true
    }

    func authenticate(enable: Bool? = nil) {
        guard !authenticating else { return }
        let context = LAContext()
        authContext = context
        context.localizedCancelTitle = L("Cancel", "Отмена")
        var issue: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &issue) else {
            authMessage = issue?.localizedDescription ?? L("Mac authentication is unavailable.", "Проверка владельца Mac недоступна.")
            authContext = nil
            return
        }
        let reason = enable == nil ? L("Unlock your Harbor workspace", "Разблокируйте рабочее пространство Harbor") :
            (enable == true ? L("Enable Harbor lock", "Включите блокировку Harbor") : L("Disable Harbor lock", "Отключите блокировку Harbor"))
        authenticating = true
        authMessage = ""
        let token = UUID()
        authToken = token
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { [weak self] ok, _ in
            Task { @MainActor in
                guard let self, self.authContext != nil, self.authToken == token else { return }
                self.authContext = nil
                self.authenticating = false
                guard ok else { self.authMessage = L("Authentication was canceled or failed.", "Подтверждение отменено или не удалось."); return }
                if let enable { self.lockEnabled = enable }
                else { self.locked = false }
            }
        }
    }

    func autoLock() {
        if lockEnabled { lockWorkspace() }
    }
}

struct WorkspaceGate: View {
    @EnvironmentObject var ws: Workspace
    var body: some View {
        Group {
            if ws.locked {
                VStack(spacing: 18) {
                    BadgeIcon(icon: "touchid", size: 78)
                    Text(L("Harbor is locked", "Harbor заблокирован")).font(.title.bold())
                    Text(L("Use Touch ID or your Mac password to continue.", "Подтвердите вход с помощью Touch ID или пароля Mac.")).foregroundStyle(.secondary)
                    Button(ws.authenticating ? L("Checking…", "Проверка…") : L("Unlock", "Разблокировать")) { ws.authenticate() }
                        .buttonStyle(Primary()).keyboardShortcut(.defaultAction).disabled(ws.authenticating)
                    if !ws.authMessage.isEmpty { Text(ws.authMessage).foregroundStyle(.secondary) }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.regularMaterial)
            } else {
                Root()
            }
        }
        .frame(minWidth: 940, minHeight: 636)
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in ws.autoLock() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.screensDidSleepNotification)) { _ in ws.autoLock() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.sessionDidResignActiveNotification)) { _ in ws.autoLock() }
        .onReceive(DistributedNotificationCenter.default().publisher(for: Notification.Name("com.apple.screenIsLocked"))) { _ in ws.autoLock() }
        .onReceive(Timer.publish(every: 10, on: .main, in: .common).autoconnect()) { _ in
            guard ws.lockEnabled, !ws.locked, ws.idleMinutes > 0 else { return }
            if let anyInput = CGEventType(rawValue: ~0),
               CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput) >= Double(ws.idleMinutes) * 60 {
                ws.lockWorkspace()
            }
        }
    }
}
