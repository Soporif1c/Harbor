import SwiftUI
import UniformTypeIdentifiers

struct LocalDrag: ViewModifier {
    let enabled: Bool
    let url: URL
    @ViewBuilder func body(content: Content) -> some View {
        if enabled { content.draggable(url) } else { content }
    }
}

extension FileStore {
    func confirmDrop(_ urls: [URL], queued: Bool) {
        let directory = path
        guard urls.allSatisfy(\.isFileURL), !urls.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = L("Upload to \(host)?", "Отправить на \(host)?")
        let sample = urls.prefix(5).map { RemoteItem.display($0.path) }.joined(separator: "\n")
        alert.informativeText = "\(sample)\n→ \(RemoteItem.display(directory))\n" +
            L("\(urls.count) selected. Folders include hidden files.", "Выбрано \(urls.count). Папки включают скрытые файлы.")
        alert.addButton(withTitle: L("Cancel", "Отмена"))
        alert.addButton(withTitle: L("Upload", "Отправить"))
        if alert.runModal() == .alertSecondButtonReturn, stillIn(directory) { upload(urls: urls, queued: queued, confirmedDrop: true) }
    }
}

// A drop carries a short-lived random identifier, never connection information.
// The receiver resolves it only to an offer made in this Harbor process.
final class FileOffer: NSObject, NSFilePromiseProviderDelegate {
    static let type = NSPasteboard.PasteboardType("local.harbor.ssh.transfer")
    @MainActor static var active: FileOffer?
    let token = UUID().uuidString
    let item: RemoteItem
    let origin: String
    let created = ProcessInfo.processInfo.systemUptime
    weak var owner: FileStore?
    weak var workspace: Workspace?
    var name: String { item.displayName.replacingOccurrences(of: ":", with: "_") }

    init(store: FileStore, item: RemoteItem, workspace: Workspace) {
        self.owner = store
        self.workspace = workspace
        self.item = item
        origin = store.child(item.name)
    }
    @MainActor func source(_ ws: Workspace) -> FileStore? {
        guard workspace === ws, !ws.locked, ws.features.enabled(.drag), item.regular,
              ProcessInfo.processInfo.systemUptime - created < 120, let owner,
              ws.tabs.contains(where: { $0.live && $0.ready && $0.files === owner }) else { return nil }
        return owner
    }
    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String { name }
    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, writePromiseTo url: URL,
                             completionHandler: @escaping (Error?) -> Void) {
        DispatchQueue.main.async {
            guard let ws = self.workspace, let source = self.source(ws), url.isFileURL,
                  (try? TransferWorker.leaf(self.name)) != nil else { completionHandler(SFTPCancelled()); return }
            source.enqueue("↓ " + self.name, completion: completionHandler) { [origin = self.origin] worker in
                try worker.download(origin, to: url)
            }
        }
    }

    @MainActor func deliver(ws: Workspace, target: Session?, local: MacFolder?) {
        guard let source = source(ws), (try? TransferWorker.leaf(name)) != nil else { return }
        if let local {
            let path = local.url.appendingPathComponent(name)
            source.enqueue("↓ " + name, local: local) { [origin] in try $0.download(origin, to: path) }
            return
        }
        guard let target, target.live, target.ready, let dest = target.files, dest !== source else { return }
        let path = dest.child(item.name)
        let alert = NSAlert()
        alert.messageText = L("Copy between servers?", "Скопировать между серверами?")
        alert.informativeText = "\(source.host)  \(RemoteItem.display(origin))\n→ \(target.host?.endpoint ?? dest.host)  \(RemoteItem.display(path))"
        alert.addButton(withTitle: L("Cancel", "Отмена"))
        alert.addButton(withTitle: L("Copy", "Скопировать"))
        guard alert.runModal() == .alertSecondButtonReturn, self.source(ws) != nil,
              target.live, ws.tabs.contains(where: { $0 === target }) else { return }
        ws.select(target)
        target.showFiles = true
        let host = source.host, socket = source.socket
        dest.enqueue("→ " + name) { [origin] worker in
            let client = try SFTP(host: host, socket: socket)
            worker.gate.attach(client)
            defer { client.stop() }
            try client.start()
            try client.forward(origin, to: worker.client, path: path, progress: worker.progress)
        }
    }
}

final class HarborFilePromise: NSFilePromiseProvider {
    override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        [FileOffer.type] + super.writableTypes(for: pasteboard)
    }
    override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        if type == FileOffer.type { return (userInfo as? FileOffer)?.token.data(using: .utf8) }
        return super.pasteboardPropertyList(forType: type)
    }
}

struct DragGrip: NSViewRepresentable {
    @EnvironmentObject var ws: Workspace
    let store: FileStore
    let item: RemoteItem
    final class Grip: NSImageView, NSDraggingSource {
        fileprivate var offer: (() -> FileOffer?)?
        override func mouseDown(with event: NSEvent) {}
        override func mouseDragged(with event: NSEvent) {
            guard let file = offer?() else { return }
            FileOffer.active = file
            let provider = HarborFilePromise(fileType: UTType.data.identifier, delegate: file)
            provider.userInfo = file
            let drag = NSDraggingItem(pasteboardWriter: provider)
            drag.setDraggingFrame(NSRect(origin: .zero, size: NSSize(width: 32, height: 32)),
                                  contents: NSWorkspace.shared.icon(for: .data))
            beginDraggingSession(with: [drag], event: event, source: self)
        }
        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            let original = FileOffer.active
            DispatchQueue.main.asyncAfter(deadline: .now()+3) {
                if FileOffer.active === original { FileOffer.active = nil }
            }
        }
    }
    func makeNSView(context: Context) -> Grip {
        let view = Grip()
        view.image = NSImage(systemSymbolName: "line.3.horizontal", accessibilityDescription: L("Drag file", "Перетащить файл"))
        view.contentTintColor = .secondaryLabelColor
        return view
    }
    func updateNSView(_ view: Grip, context: Context) {
        view.offer = { [weak ws, weak store] in
            guard let ws, let store, !ws.locked, ws.features.enabled(.drag), store.items.contains(item), !store.busy else { return nil }
            return FileOffer(store: store, item: item, workspace: ws)
        }
    }
}

struct HarborDrop: ViewModifier {
    @ObservedObject var ws: Workspace
    let target: Session?
    let local: MacFolder?
    @State private var hovering = false
    @ViewBuilder func body(content: Content) -> some View {
        if ws.features.enabled(.drag), target?.host != nil || local != nil {
            content.overlay(RoundedRectangle(cornerRadius: 6).stroke(hovering ? Color.accent : .clear, lineWidth: 2).allowsHitTesting(false))
                .onDrop(of: [FileOffer.type.rawValue], isTargeted: $hovering) { providers in
                    guard let file = FileOffer.active, let provider = providers.first, file.source(ws) != nil else { return false }
                    provider.loadDataRepresentation(forTypeIdentifier: FileOffer.type.rawValue) { data, _ in
                        guard data == Data(file.token.utf8) else { return }
                        DispatchQueue.main.async { file.deliver(ws: ws, target: target, local: local) }
                    }
                    return true
                }
        } else { content }
    }
}
