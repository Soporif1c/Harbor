import SwiftUI
import Charts

struct ServiceRecord: Identifiable, Equatable {
    let id: String
    let name: String
    let state: String
}

enum Operation: String, CaseIterable {
    case start, stop, restart
    var title: String {
        switch self {
        case .start: return L("Start", "Запустить")
        case .stop: return L("Stop", "Остановить")
        case .restart: return L("Restart", "Перезапустить")
        }
    }
}

enum ServerTool: String, Identifiable, CaseIterable {
    case charts, docker, services
    var id: String { rawValue }
    var feature: Feature {
        switch self {
        case .charts: return .charts
        case .docker: return .docker
        case .services: return .services
        }
    }

    static let linuxNetAwk = #"NR>2 {sub(/:/," "); if($1!="lo"){i+=$2;o+=$10}} END {printf "NET %.0f %.0f\n",i,o}"#
    static let darwinNetAwk = #"$3 ~ /Link/ && $1 !~ /^lo/ && NF>=10 {i+=$(NF-4);o+=$(NF-1)} END {printf "NET %.0f %.0f\n",i,o}"#

    var script: String {
        switch self {
        case .charts:
            return ServerStats.script + """
            if [ -r /proc/net/dev ]; then
              awk '\(Self.linuxNetAwk)' /proc/net/dev
              ps -eo pid,pcpu,pmem,comm --sort=-pcpu | head -21
            else
              netstat -ibn | awk '\(Self.darwinNetAwk)'
              ps -A -o pid,pcpu,pmem,comm -r | head -21
            fi
            """ + "\n"
        case .docker:
            return "docker ps -a --no-trunc --format '{{.ID}} {{.Names}} {{.State}}' 2>&1 && echo HARBOR_OK\n"
        case .services:
            return "LC_ALL=C systemctl list-units --type=service --all --no-pager --plain --no-legend 2>&1 && echo HARBOR_OK\n"
        }
    }

    func valid(_ value: String) -> Bool {
        guard value.utf8.count <= 255 else { return false }
        switch self {
        case .charts: return false
        case .docker: return value.matches(#"\A[0-9a-f]{64}\z"#)
        case .services: return value.matches(#"\A[A-Za-z0-9_][A-Za-z0-9_.@:-]*\.service\z"#)
        }
    }

    func list(_ output: String) throws -> [ServiceRecord] {
        let lines = output.split(whereSeparator: \.isNewline)
        guard lines.last == "HARBOR_OK" else {
            throw Problem(L("Check availability and permissions.", "Проверьте доступность и права.") + "\n" +
                          RemoteItem.display(String(output.prefix(280))))
        }
        var seen = Set<String>()
        return lines.dropLast().compactMap { line in
            let words = line.split(whereSeparator: \.isWhitespace)
            guard words.count >= 3 else { return nil }
            let key = String(words[0])
            guard valid(key), seen.insert(key).inserted else { return nil }
            let name = self == .docker ? String(words[1]) : key
            guard name.matches(#"\A[A-Za-z0-9_][A-Za-z0-9_.@:-]{0,254}\z"#) else { return nil }
            return ServiceRecord(id: key, name: name, state: RemoteItem.display(String(words[2].prefix(40))))
        }
    }

    func command(for id: String, operation: Operation?, root: Bool) throws -> String {
        guard valid(id) else { throw Problem(L("Invalid resource name", "Неверное имя объекта")) }
        if let operation {
            let prefix = self == .docker ? "docker" : (root ? "systemctl" : "sudo systemctl")
            return "\(prefix) \(operation.rawValue) -- \(id)"
        }
        let log = self == .docker ? "docker logs --tail 150 -- \(id)" : "journalctl --no-pager -n 150 -u \(id)"
        return log + " 2>&1 | tail -c 131072\n"
    }
}

struct SamplePoint: Identifiable {
    let id = UUID()
    let time: Date
    let stats: ServerStats
    let counters: [UInt64]
    let processes: String
    init(_ raw: String, time: Date = Date()) throws {
        self.time = time
        stats = try ServerStats.parse(raw)
        let lines = raw.components(separatedBy: "\n")
        if let at = lines.lastIndex(where: { $0.hasPrefix("NET ") }) {
            counters = lines[at].split(separator: " ").dropFirst().compactMap { UInt64($0) }
            processes = lines.dropFirst(at + 1).prefix(21).map { RemoteItem.display(String($0.prefix(180))) }.joined(separator: "\n")
        } else { counters = []; processes = "" }
    }
    func rates(after old: Self) -> [Double] {
        let dt = time.timeIntervalSince(old.time)
        guard dt > 0, counters.count == 2, old.counters.count == 2 else { return [] }
        return zip(counters, old.counters).map { Double($0 >= $1 ? $0 - $1 : 0) / dt / 1024 }
    }
}

struct ServerMenu: View {
    @ObservedObject var tab: Session
    @EnvironmentObject var ws: Workspace
    @State private var tool: ServerTool?
    @State private var preferences = false
    var body: some View {
        Menu {
            ForEach(ServerTool.allCases) { t in
                let enabled = ws.features.enabled(t.feature)
                Button(enabled ? t.feature.title : t.feature.title + L(" · Off…", " · Выключено…"), systemImage: t.feature.icon) {
                    if enabled { tool = t } else { preferences = true }
                }.disabled(enabled && !(tab.ready && tab.live))
            }
            Divider()
            Button(L("Features…", "Возможности…"), systemImage: "switch.2") { preferences = true }
        } label: { Image(systemName: "wrench.and.screwdriver") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help(L("Server tools", "Инструменты сервера"))
            .sheet(item: $tool) { selected in Inspector(tab: tab, tool: selected) }
            .sheet(isPresented: $preferences) { FeatureSettings() }
    }
}

struct Inspector: View {
    @ObservedObject var tab: Session
    @EnvironmentObject private var ws: Workspace
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    let tool: ServerTool
    @State private var history: [SamplePoint] = []
    @State private var rows: [ServiceRecord] = []
    @State private var problem: String?
    @State private var loadingID: UUID?
    private var loading: Bool { loadingID != nil }
    @State private var filter = ""
    @State private var refresh = UUID()
    @State private var logs: ServiceRecord?
    @State private var logText = ""
    @State private var confirmation: RemoteAction?
    private var active: Bool { tab.live && tab.ready && !ws.locked && ws.features.enabled(tool.feature) }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(tool.feature.title, systemImage: tool.feature.icon).font(.title2.bold())
                Text(tab.host?.endpoint ?? "").lineLimit(1).foregroundStyle(.secondary)
                Spacer()
                if loading { ProgressView().controlSize(.small) }
                if logs != nil {
                    Button(L("Back", "Назад")) { logs = nil; logText = ""; refresh = UUID() }
                }
                Button { refresh = UUID() } label: { Image(systemName: "arrow.clockwise") }.disabled(loading)
                Button(L("Done", "Готово")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if let problem { Text(problem).foregroundStyle(.orange).textSelection(.enabled) }
            if tool == .charts {
                HistoryView(points: history)
            } else if let logs {
                Text(logs.name).font(.headline)
                ScrollView {
                    Text(verbatim: logText).font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                TextField(L("Filter by name or state", "Поиск по имени или состоянию"), text: $filter)
                List(rows.filter { filter.isEmpty || $0.name.localizedCaseInsensitiveContains(filter) ||
                    $0.state.localizedCaseInsensitiveContains(filter) }) { row in
                    HStack {
                        Circle().fill(["running","active"].contains(row.state) ? Color.mint : Color.secondary).frame(width: 8)
                        Text(row.name).font(.body.monospaced()).lineLimit(1).truncationMode(.middle).help(row.name)
                        Spacer()
                        Text(row.state).foregroundStyle(.secondary)
                        Button(L("Logs", "Журнал")) { logs = row; refresh = UUID() }
                        Menu {
                            ForEach(Operation.allCases, id: \.self) { op in
                                Button(op.title + "…") {
                                    guard let host = tab.host,
                                          let cmd = try? tool.command(for: row.id, operation: op, root: host.login == "root") else { return }
                                    confirmation = RemoteAction(host: host, title: op.title + " · " + row.name, command: cmd)
                                }
                            }
                        } label: { Image(systemName: "ellipsis.circle") }
                            .menuStyle(.borderlessButton).fixedSize()
                    }.padding(.vertical, 4)
                }.listStyle(.inset).overlay {
                    if !loading && rows.isEmpty && problem == nil { Text(L("No entries", "Нет записей")) }
                }
            }
        }
        .padding(22).frame(width: 716, height: 525)
        .onAppear { if tool == .charts { tab.inspectingCharts = true } }
        .onDisappear { if tool == .charts { tab.inspectingCharts = false } }
        .onChange(of: active) { _, value in if !value { dismiss() } }
        .alert(confirmation?.title ?? "", isPresented: Binding(get: { confirmation != nil },
            set: { if !$0 { confirmation = nil } }), presenting: confirmation) { action in
            Button(L("Cancel", "Отмена"), role: .cancel) {}
            Button(L("Run on Server", "Выполнить на сервере"), role: .destructive) {
                guard active, ws.tabs.contains(where: { $0 === tab }), tab.host == action.host else { return }
                dismiss()
                do {
                    let result = try Session(.command(action))
                    ws.bind(result)
                    ws.tabs.append(result)
                    ws.page = .tab(result.id)
                    result.start(master: tab.socket)
                } catch { ws.error = error.localizedDescription }
            }
        } message: { action in Text(verbatim: action.host.endpoint + "\n\n" + action.command) }
        .task(id: "\(refresh)-\(active)-\(phase == .background)") {
            guard active, phase != .background, let host = tab.host else { return }
            let socket = tab.socket
            repeat {
                let request = UUID()
                loadingID = request
                do {
                    let query = try logs.map { try tool.command(for: $0.id, operation: nil, root: false) } ?? tool.script
                    let worker = Task.detached(priority: .utility) {
                        try ServerStats.read(host: host.address, socket: socket, query: query)
                    }
                    let raw = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
                    try Task.checkCancellation()
                    problem = nil
                    if tool == .charts {
                        history = Array((history + [try SamplePoint(raw)]).suffix(60))
                    } else if logs != nil {
                        logText = raw.split(separator: "\n", omittingEmptySubsequences: false)
                            .map { RemoteItem.display(String($0)) }.joined(separator: "\n")
                    } else { rows = try tool.list(raw) }
                } catch {
                    if Task.isCancelled {
                        if loadingID == request { loadingID = nil }
                        return
                    }
                    problem = error.localizedDescription
                    rows = []
                }
                if loadingID == request { loadingID = nil }
                if tool != .charts || problem != nil { break }
                try? await Task.sleep(nanoseconds: 10_000_000_000)
            } while !Task.isCancelled
        }
    }
}

struct HistoryView: View {
    let points: [SamplePoint]
    var body: some View {
        VStack(alignment: .leading) {
            if let point = points.last {
                Text("CPU \(point.stats.cpu)%  ·  RAM \(point.stats.memory)%").font(.headline)
                Chart(points) { sample in
                    LineMark(x: .value("Time", sample.time), y: .value("%", sample.stats.cpu))
                        .foregroundStyle(by: .value("Metric", "CPU")).symbol(.circle)
                    LineMark(x: .value("Time", sample.time), y: .value("%", sample.stats.memory))
                        .foregroundStyle(by: .value("Metric", "RAM")).symbol(.square)
                }.chartYScale(domain: 0...100).frame(height: 110)
                Text(L("Network · KiB/s", "Сеть · КиБ/с")).font(.headline)
                if points.count < 2 { Text(L("Waiting for second sample…", "Ожидание второго замера…")).foregroundStyle(.secondary) }
                else {
                    Chart {
                        ForEach(1..<points.count, id: \.self) { i in
                            let rates = points[i].rates(after: points[i-1])
                            if rates.count == 2 {
                                LineMark(x: .value("Time", points[i].time), y: .value("KiB/s", rates[0]))
                                    .foregroundStyle(by: .value("Network", "↓")).symbol(.circle)
                                LineMark(x: .value("Time", points[i].time), y: .value("KiB/s", rates[1]))
                                    .foregroundStyle(by: .value("Network", "↑")).symbol(.square)
                            }
                        }
                    }.frame(height: 100)
                }
                Text(L("Processes · top CPU", "Процессы по загрузке CPU")).font(.headline)
                ScrollView {
                    Text(verbatim: point.processes).font(.system(.caption, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                }
            }
            Spacer(minLength: 0)
        }
    }
}
