import SwiftUI

struct RemoteAction: Identifiable {
    let id = UUID()
    let host: Host
    let title: String
    let command: String

    static func update(_ host: Host) -> Self {
        let prefix = host.login == "root" ? "" : "sudo "
        return Self(host: host, title: L("Update Ubuntu", "Обновить Ubuntu"),
                    command: "\(prefix)apt update && \(prefix)apt upgrade -y")
    }

    static func reboot(_ host: Host) -> Self {
        Self(host: host, title: L("Reboot Server", "Перезагрузить сервер"),
             command: host.login == "root" ? "reboot" : "sudo reboot")
    }

    var valid: Bool {
        command.utf8.count <= Snippet.commandLimit && !command.clean.isEmpty &&
        PastePolicy.permitted(command) && !command.contains("\r")
    }
}

extension Workspace {
    func runConfirmed(_ action: RemoteAction) {
        guard !locked, case .command(let pending) = panel, pending.id == action.id else { return }
        panel = nil
        do {
            guard action.valid, library.hosts.contains(action.host), try action.host.validated() == action.host else {
                throw Problem(L("Check the server profile and command.", "Проверьте профиль сервера и команду."))
            }
            let tab = try Session(.command(action))
            bind(tab)
            tabs.append(tab)
            page = .tab(tab.id)
            tab.start()
        } catch { self.error = error.localizedDescription }
    }
}

struct ConfirmCommand: View {
    @EnvironmentObject var ws: Workspace
    let action: RemoteAction

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(RemoteItem.display(action.title), systemImage: "terminal").font(.title2.bold()).lineLimit(2)
            Text(verbatim: action.host.endpoint).font(.headline.monospaced()).textSelection(.enabled)
            if action.valid {
                ScrollView {
                    Text(verbatim: action.command).font(.body.monospaced()).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                }.frame(height: 110).padding(12).background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                Text(L("Runs once in a new SSH tab. Services or connections may be interrupted.",
                       "Команда выполнится один раз в новой вкладке SSH. Возможны остановка служб и разрыв соединения."))
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text(L("Check for control characters, empty commands or more than 65,536 bytes.",
                       "Проверьте, что команда не пустая, без управляющих символов и не длиннее 65 536 байт."))
            }
            HStack {
                Spacer()
                Button(L("Cancel", "Отмена"), role: .cancel) { ws.panel = nil }.keyboardShortcut(.cancelAction)
                Button(L("Run on Server", "Выполнить на сервере"), role: .destructive) {
                    ws.runConfirmed(action)
                }.disabled(!action.valid)
            }
        }.padding(24).frame(width: 520)
    }
}
