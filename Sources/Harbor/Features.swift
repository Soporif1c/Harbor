import SwiftUI

enum Feature: String, CaseIterable {
    case folders, transfers, preview, tags, charts, docker, services, editor, restore, drag
    var title: String {
        switch self {
        case .folders: return L("Favorite server directories", "Избранные папки сервера")
        case .transfers: return L("Transfer queue and folders", "Очередь и передача папок")
        case .preview: return L("Quick preview with Space", "Быстрый просмотр по пробелу")
        case .tags: return L("Server colors", "Цвета серверов")
        case .charts: return L("Charts and processes", "Графики и процессы")
        case .docker: return "Docker"
        case .services: return L("System services", "Службы systemd")
        case .editor: return L("Code editor and backups", "Редактор кода и резервные копии")
        case .restore: return L("Restore tabs and splits on launch", "Восстанавливать вкладки и панели")
        case .drag: return L("File drag and drop", "Перетаскивание файлов")
        }
    }
    var icon: String {
        switch self {
        case .folders: return "folder.badge.star"
        case .transfers: return "arrow.up.arrow.down"
        case .preview: return "eye"
        case .tags: return "tag"
        case .charts: return "chart.xyaxis.line"
        case .docker: return "shippingbox"
        case .services: return "gearshape.2"
        case .editor: return "chevron.left.forwardslash.chevron.right"
        case .restore: return "rectangle.split.2x1"
        case .drag: return "hand.draw"
        }
    }
}

enum ServerColor: String, Codable, CaseIterable {
    case red, orange, green, blue, purple
    var color: Color {
        switch self {
        case .red: return .red
        case .orange: return .orange
        case .green: return .green
        case .blue: return .blue
        case .purple: return .purple
        }
    }
    var title: String {
        switch self {
        case .red: return L("Red", "Красный")
        case .orange: return L("Orange", "Оранжевый")
        case .green: return L("Green", "Зелёный")
        case .blue: return L("Blue", "Синий")
        case .purple: return L("Purple", "Фиолетовый")
        }
    }
}

struct Features: Codable {
    var disabled: Set<String> = [Feature.restore.rawValue]
    var directories: [UUID: [String]] = [:]
    var colors: [UUID: ServerColor] = [:]
    func enabled(_ f: Feature) -> Bool { !disabled.contains(f.rawValue) }
    mutating func set(_ f: Feature, _ value: Bool) {
        if value { disabled.remove(f.rawValue) } else { disabled.insert(f.rawValue) }
    }
    func color(_ id: UUID?) -> Color? {
        guard enabled(.tags), let id else { return nil }
        return colors[id]?.color
    }
    mutating func toggle(_ directory: String, host: UUID) {
        guard RemoteDirectory.valid(directory) != nil else { return }
        var values = directories[host] ?? []
        if let i = values.firstIndex(of: directory) { values.remove(at: i) }
        else { values.insert(directory, at: 0) }
        directories[host] = Array(values.prefix(64))
    }
    mutating func prune(keeping validHosts: Set<UUID>) {
        directories = directories.filter { validHosts.contains($0.key) }
        colors = colors.filter { validHosts.contains($0.key) }
    }
}

struct FeatureSettings: View {
    @EnvironmentObject var ws: Workspace
    @Environment(\.dismiss) var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("Workspace features", "Возможности Harbor")).font(.title2.bold())
            ForEach(Feature.allCases, id: \.self) { f in
                Toggle(isOn: Binding(get: { ws.features.enabled(f) }, set: { ws.features.set(f, $0) })) {
                    Label(f.title, systemImage: f.icon)
                }.toggleStyle(.switch).controlSize(.small)
            }
            Divider()
            Text(L("Server tools only collect data when opened. Restoring tabs can reconnect saved servers. Commands are never replayed.",
                   "Инструменты запрашивают данные при открытии. При восстановлении вкладок Harbor может повторно подключиться к сохранённым серверам. Команды не повторяются."))
                .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(L("Disable All", "Отключить всё")) {
                    for f in Feature.allCases { ws.features.set(f, false) }
                }
                Spacer()
                Button(L("Done", "Готово")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 455)
    }
}

struct EnableFeature: View {
    @EnvironmentObject var ws: Workspace
    let feature: Feature
    var body: some View {
        Button(L("Enable “\(feature.title)”", "Включить «\(feature.title)»"), systemImage: feature.icon) {
            ws.features.set(feature, true)
        }
    }
}

struct FolderStars: View {
    @EnvironmentObject var ws: Workspace
    @ObservedObject var store: FileStore
    let id: UUID
    var body: some View {
        let paths = ws.features.directories[id] ?? []
        let saved = ws.features.enabled(.folders) && paths.contains(store.path)
        Menu {
            if ws.features.enabled(.folders) {
                Button(saved ? L("Remove from Favorites", "Убрать из избранного") : L("Add Current Directory", "Добавить текущую папку")) {
                    ws.features.toggle(store.path, host: id)
                }.disabled(!store.loaded)
                Divider()
                ForEach(paths, id: \.self) { path in
                    Button(RemoteItem.display(path)) { store.load(path) }
                }
            } else { EnableFeature(feature: .folders) }
        } label: { Image(systemName: saved ? "star.fill" : "star").foregroundStyle(ws.features.enabled(.folders) ? Color.orange : Color.secondary) }
        .menuIndicator(.hidden).menuStyle(.borderlessButton).fixedSize().help(Feature.folders.title)
    }
}

private struct SavedLayout: Codable {
    struct Entry: Codable {
        let id: UUID
        let host: UUID?
    }
    let entries: [Entry]
    let active: UUID?
    let split: PanePair?
}

extension Workspace {
    func rememberLayout() {
        guard features.enabled(.restore), !readOnly, didRestore else { return }
        let entries = tabs.compactMap { tab -> SavedLayout.Entry? in
            guard tab.live || tab.retryDelay != nil else { return nil }
            switch tab.job {
            case .local: return .init(id: tab.id, host: nil)
            case .ssh(let host) where library.hosts.contains(where: { $0.id == host.id && $0.endpoint == host.endpoint }):
                return .init(id: tab.id, host: host.id)
            default: return nil
            }
        }
        let layout = SavedLayout(entries: entries, active: current?.id, split: split)
        defaults.set(try? JSONEncoder().encode(layout), forKey: "layout.v1")
    }

    func restoreLayout() {
        guard !didRestore, !locked, !readOnly else { return }
        didRestore = true
        guard tabs.isEmpty, features.enabled(.restore), let data = defaults.data(forKey: "layout.v1"),
              let layout = try? JSONDecoder().decode(SavedLayout.self, from: data) else { return }
        // Opening a restored tab is lazy. Only mounted terminals start a process.
        for saved in layout.entries.prefix(64) where !tabs.contains(where: { $0.id == saved.id }) {
            do {
                let tab: Session
                if let id = saved.host {
                    guard let host = library.hosts.first(where: { $0.id == id }) else { continue }
                    tab = try Session(.ssh(try host.validated()), id: saved.id)
                    tab.showFiles = showRemoteFiles
                    tab.followTerminal = followRemoteFolder
                } else { tab = try Session(.local, id: saved.id) }
                bind(tab)
                tabs.append(tab)
            } catch { self.error = error.localizedDescription }
        }
        if let pair = layout.split, pair.first != pair.second,
           tabs.contains(where: { $0.id == pair.first }), tabs.contains(where: { $0.id == pair.second }) {
            split = pair
        }
        if let id = layout.active, tabs.contains(where: { $0.id == id }) { page = .tab(id) }
    }
}
