import SwiftUI

struct MacEntry: Identifiable {
    let url: URL
    let folder: Bool
    let size: Int
    var id: URL { url }
    static func list(_ url: URL) throws -> [MacEntry] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey,.isRegularFileKey,.fileSizeKey,.isSymbolicLinkKey]
        let urls = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: Array(keys))
        return urls.compactMap { file -> MacEntry? in
            guard let attrs = try? file.resourceValues(forKeys: keys), attrs.isSymbolicLink != true,
                  attrs.isDirectory == true || attrs.isRegularFile == true else { return nil }
            return MacEntry(url: file, folder: attrs.isDirectory == true, size: attrs.fileSize ?? 0)
        }.sorted {
            if $0.folder != $1.folder { return $0.folder }
            return $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending
        }
    }
}

final class MacFolder: ObservableObject {
    @Published var url = FileManager.default.homeDirectoryForCurrentUser
    @Published var entries = [MacEntry]()
    @Published var selected = Set<URL>()
    @Published var problem: String?
    @Published var loading = false
    @Published private(set) var loaded = false
    private var revision = UUID()

    func load(_ folder: URL? = nil) {
        let target = (folder ?? url).standardizedFileURL
        let request = UUID()
        revision = request
        loading = true
        selected = []
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try MacEntry.list(target) }
            DispatchQueue.main.async {
                guard request == self.revision else { return }
                self.loading = false
                switch result {
                case let .success(entries): self.url = target; self.entries = entries; self.loaded = true
                case let .failure(error): self.problem = error.localizedDescription
                }
            }
        }
    }
    func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = url
        panel.prompt = L("Open Folder", "Открыть папку")
        if panel.runModal() == .OK, let chosen = panel.url { load(chosen) }
    }
    static func destination(_ item: RemoteItem, in directory: URL) throws -> URL {
        let name = item.displayName.replacingOccurrences(of: ":", with: "_")
        guard item.regular, !name.isEmpty, ![".",".."].contains(name), !name.contains("/") else {
            throw Problem(L("Invalid download filename.", "Недопустимое имя для скачивания."))
        }
        let target = directory.appendingPathComponent(name, isDirectory: false)
        var info = stat()
        guard lstat(target.path, &info) != 0, errno == ENOENT else {
            throw Problem(L("A file with this name already exists on your Mac. Use “Download…” to choose another name.", "На Mac уже есть файл с таким именем. Используйте «Скачать…» для выбора другого имени."))
        }
        return target
    }
}

struct MacFilePane: View {
    @EnvironmentObject var ws: Workspace
    @ObservedObject var local: MacFolder
    @ObservedObject var remote: FileStore
    @State private var filter = ""
    @State private var hidden = false
    private var visible: [MacEntry] {
        local.entries.filter { item in
            let name = item.url.lastPathComponent
            return (hidden || !name.hasPrefix(".")) && (filter.isEmpty || name.localizedCaseInsensitiveContains(filter))
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                IconButton(icon: "arrow.up", hint: L("Up One Level", "На уровень выше")) { local.load(local.url.deletingLastPathComponent()) }
                    .disabled(local.url.path == "/")
                Button { local.choose() } label: {
                    HStack {
                        Image(systemName: "folder").foregroundStyle(Color.accent)
                        Text(local.url.path.shortPath).lineLimit(1).truncationMode(.middle).font(.caption.monospaced())
                        Spacer()
                        Image(systemName: "chevron.down").font(.caption2)
                    }.padding(6).background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
                }.buttonStyle(.plain).help(local.url.path)
                IconButton(icon: "arrow.clockwise", hint: L("Refresh", "Обновить")) { local.load() }
            }
            HStack(spacing: 4) {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(L("Filter", "Фильтр"), text: $filter).textFieldStyle(.plain)
                }.font(.caption).padding(5).background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
                IconButton(icon: "house", hint: L("Home Folder", "Домашняя папка")) { local.load(FileManager.default.homeDirectoryForCurrentUser) }
                IconButton(icon: hidden ? "eye" : "eye.slash", hint: L("Hidden Files", "Скрытые файлы")) { hidden.toggle() }
                IconButton(icon: "folder", hint: L("Open in Finder", "Открыть в Finder")) { NSWorkspace.shared.open(local.url) }
            }
            Divider()
            List(visible, selection: $local.selected) { item in
                let name = RemoteItem.display(item.url.lastPathComponent)
                if item.folder && !ws.features.enabled(.transfers) {
                    Button { filter = ""; local.load(item.url) } label: {
                        HStack {
                            Image(systemName: "folder.fill").foregroundStyle(Color.accent)
                            Text(name).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).help(name)
                } else {
                    HStack {
                        if item.folder {
                            Button { filter = ""; local.load(item.url) } label: {
                                Image(systemName: "folder.fill").foregroundStyle(Color.accent)
                            }.buttonStyle(.plain)
                        } else { Image(systemName: "doc").foregroundStyle(.secondary) }
                        Text(name).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: Int64(item.size), countStyle: .file)).font(.caption2).foregroundStyle(.secondary)
                    }.contentShape(Rectangle()).help(name)
                    .modifier(LocalDrag(enabled: ws.features.enabled(.drag), url: item.url))
                }
            }.listStyle(.plain).scrollContentBackground(.hidden)
                .modifier(HarborDrop(ws: ws, target: nil, local: local))
                .overlay {
                    if local.loading { ProgressView() }
                    else if visible.isEmpty { Text(L("No files", "Нет файлов")).foregroundStyle(.secondary) }
                }
            Divider()
            let chosen = visible.filter { (!$0.folder || ws.features.enabled(.transfers)) && local.selected.contains($0.url) }.map(\.url)
            HStack {
                Text(L("Selected: \(chosen.count)", "Выбрано \(chosen.count)")).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(L("Upload", "На сервер"), systemImage: "arrow.right") { remote.upload(urls: chosen, queued: ws.features.enabled(.transfers)) }
                    .disabled(chosen.isEmpty || remote.busy || !remote.loaded || local.loading)
            }
        }.padding(12)
        .onAppear { if !local.loaded { local.load() } }
        .alert(L("Files on Mac", "Файлы на Mac"), isPresented: Binding(get:{local.problem != nil}, set:{_ in local.problem = nil})) {} message: { Text(local.problem ?? "") }
    }
}

struct TransferView: View {
    @EnvironmentObject var ws: Workspace
    @ObservedObject var tab: Session
    @ObservedObject var store: FileStore
    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                HStack {
                    Label(L("This Mac", "Этот Mac"), systemImage: "laptopcomputer").fontWeight(.semibold)
                    Spacer()
                    Button(L("Show Terminal", "К терминалу"), systemImage: "terminal") { tab.dualFiles = false }
                }.padding(.horizontal, 14).frame(height: 40)
                Divider()
                MacFilePane(local: tab.localFiles, remote: store)
            }.frame(minWidth: 290, maxWidth: .infinity)
            VStack(spacing: 0) {
                HStack {
                    ProfileMark(icon: ws.library.icon(for: tab.destination), fallback: "server.rack")
                    Text(tab.title).fontWeight(.semibold).lineLimit(1)
                    Spacer()
                    Text(L("Double-click to download", "Двойной щелчок для скачивания")).lineLimit(1).font(.caption).foregroundStyle(.secondary)
                }.padding(.horizontal, 14).frame(height: 40)
                Divider()
                FilePane(store: store, followTerminal: $tab.followTerminal, local: tab.localFiles) { path in
                    tab.dualFiles = false
                    tab.insertEscapedPath(path)
                }
            }.frame(minWidth: 305, maxWidth: .infinity)
        }
    }
}
