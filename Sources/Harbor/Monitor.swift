import SwiftUI
import Darwin

struct ServerStats: Equatable {
    let cpu: Int
    let memory: Int
    let disk: Int
    let uptime: Int
    var duration: String {
        if uptime >= 86400 { return L("\(uptime / 86400)d \(uptime / 3600 % 24)h", "\(uptime / 86400) д \(uptime / 3600 % 24) ч") }
        return L("\(uptime / 3600)h \(uptime / 60 % 60)m", "\(uptime / 3600) ч \(uptime / 60 % 60) мин")
    }

    static func parse(_ output: String) throws -> Self {
        guard let line = output.split(whereSeparator: \.isNewline).last(where: { $0.hasPrefix("HBRSTAT ") }) else {
            throw Problem(L("No data. Monitoring requires Linux or macOS with access to sh.", "Нет данных. Нужен сервер Linux или macOS с доступом к sh."))
        }
        let fields = line.split(separator: " ")
        guard fields.count == 5, let cpu = Int(fields[1]), let ram = Int(fields[2]), let disk = Int(fields[3]),
              let up = Int(fields[4]), (0...100).contains(cpu), (0...100).contains(ram),
              (0...100).contains(disk), (0...3_155_760_000).contains(up) else {
            throw Problem(L("Incomplete server response", "Неполный ответ сервера"))
        }
        return Self(cpu: cpu, memory: ram, disk: disk, uptime: up)
    }

    // The monitor and server tools use read-only queries over the existing SSH master.
    static let script = #"""
    export LC_ALL=C
    PATH=/usr/bin:/bin:/usr/sbin:/sbin
    export PATH
    case "$(uname -s)" in
      Linux)
        cpu_sample() { awk '/^cpu /{for(i=2;i<=9;i++) t+=$i; printf "%.0f %.0f\n",t,$5+$6;exit}' /proc/stat; }
        a=$(cpu_sample)
        sleep 1
        b=$(cpu_sample)
        cpu=$(awk -v a="$a" -v b="$b" 'BEGIN{split(a,x);split(b,y);d=y[1]-x[1];if(d>0){v=int(100*(1-(y[2]-x[2])/d)+0.5);if(v<0)v=0;if(v>100)v=100;printf "%d",v}}')
        ram=$(awk '/^MemTotal:/{t=$2}/^MemAvailable:/{a=$2;has=1}/^MemFree:/{f=$2}/^Buffers:/{b=$2}/^Cached:/{c=$2}END{u=has?a:(f+b+c);if(t>0){v=int(100*(1-u/t)+0.5);if(v<0)v=0;if(v>100)v=100;printf "%d",v}}' /proc/meminfo)
        up=$(awk '{printf "%.0f",$1}' /proc/uptime)
        ;;
      Darwin)
        cpu=$(top -l 2 -s 1 -n 0 | awk '/^CPU usage:/{u=$3+$5;ok=1} END{if(ok){v=int(u+0.5);if(v<0)v=0;if(v>100)v=100;printf "%d",v}}')
        ram=$(vm_stat | awk -v t="$(sysctl -n hw.memsize)" '/page size of/{s=$8}/Pages free:|Pages inactive:|Pages speculative:/{a+=$NF}END{if(t&&s){v=int(100*(1-a*s/t)+0.5);if(v<0)v=0;if(v>100)v=100;printf "%d",v}}')
        up=$(sysctl -n kern.boottime | awk -v now="$(date +%s)" '{gsub(/[^0-9]/,"",$4); print int(now-$4)}')
        ;;
      *) exit 1 ;;
    esac
    disk=$(df -Pk / | awk 'NR==2 {v=$(NF-1);gsub(/%/,"",v);print v}')
    printf 'HBRSTAT %s %s %s %s\n' "$cpu" "$ram" "$disk" "$up"
    """# + "\n"

    static func sample(host: String, socket: String) throws -> Self {
        try parse(read(host: host, socket: socket, query: script))
    }

    static func read(host: String, socket: String, query: String) throws -> String {
        guard query.utf8.count <= 8192, Host.validHost(host), FileManager.default.fileExists(atPath: socket) else { throw Problem(L("SSH session ended", "SSH завершён")) }
        let p = Process(), input = Pipe(), output = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        p.arguments = ["-F","/dev/null","-S",socket,"-o","BatchMode=yes","-o","ProxyCommand=/usr/bin/false","-T","--",host,"sh -s"]
        p.standardInput = input
        p.standardOutput = output
        p.standardError = FileHandle.nullDevice
        try p.run()
        // Close unused child-side pipe ends in parent immediately so EOF propagates properly.
        try? input.fileHandleForReading.close()
        try? output.fileHandleForWriting.close()
        let writer = input.fileHandleForWriting
        let reader = output.fileHandleForReading
        var writerClosed = false
        defer {
            if !writerClosed { try? writer.close() }
            try? reader.close()
            if p.isRunning { p.terminate() }
            if p.processIdentifier > 0 { p.waitUntilExit() }
        }
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        try writer.write(contentsOf: Data(query.utf8))
        try writer.close()
        writerClosed = true
        var result = Data()
        let until = ProcessInfo.processInfo.systemUptime + 7
        while ProcessInfo.processInfo.systemUptime < until {
            try Task.checkCancellation()
            var fd = pollfd(fd: reader.fileDescriptor, events: Int16(POLLIN), revents: 0)
            let n = poll(&fd, 1, 250)
            if n == 0 || (n < 0 && errno == EINTR) { continue }
            guard n > 0 else { break }
            if fd.revents & Int16(POLLERR | POLLNVAL) != 0 {
                return String(decoding: result, as: UTF8.self)
            }
            guard let part = try reader.read(upToCount: 4096), !part.isEmpty else {
                return String(decoding: result, as: UTF8.self)
            }
            result.append(part)
            if result.count > 262144 { throw Problem(L("Response too large", "Превышен размер ответа")) }
        }
        throw Problem(L("Timed out waiting for data", "Истекло время ожидания данных"))
    }
}

struct MonitorStrip: View {
    let host: String
    let socket: String
    @State private var stats: ServerStats?
    @State private var status = L("Loading metrics…", "Получение показателей…")
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 17) {
                if let s = stats {
                    gauge("CPU", s.cpu, icon: "cpu")
                    gauge("RAM", s.memory, icon: "memorychip")
                    gauge(L("Disk /", "Диск /"), s.disk, icon: "internaldrive")
                    Label(s.duration, systemImage: "clock").help(L("Server uptime", "Время с момента запуска сервера"))
                } else {
                    Label(status, systemImage: "waveform.path.ecg").foregroundStyle(.secondary)
                }
            }.font(.system(size: 11, weight: .medium)).monospacedDigit().padding(.horizontal, 15).frame(height: 32)
        }.background(Color.accent.opacity(0.055))
        .task(id: socket) {
            while !Task.isCancelled {
                let work = Task.detached(priority: .utility) { try ServerStats.sample(host: host, socket: socket) }
                do {
                    let result = try await withTaskCancellationHandler(operation: { try await work.value }, onCancel: { work.cancel() })
                    try Task.checkCancellation()
                    stats = result
                } catch {
                    if Task.isCancelled { return }
                    stats = nil
                    status = error.localizedDescription
                }
                try? await Task.sleep(nanoseconds: 10_000_000_000)
            }
        }
    }

    private func gauge(_ label: String, _ value: Int, icon: String) -> some View {
        HStack(spacing: 6) {
            Label(label, systemImage: icon)
            ProgressView(value: Double(value), total: 100).progressViewStyle(.linear)
                .tint(value >= 90 ? .orange : Color.accent).frame(width: 42)
            Text("\(value)%")
        }
    }
}
