import SwiftUI

/// Live health dashboard. While Live is on it streams `mo status --watch`
/// every two seconds, like the terminal dashboard; paused, it shows the last
/// snapshot and Refresh reads one more.
struct StatusView: View {
    let cli: MoleCLI
    @Environment(AppModel.self) private var model

    private struct TaskKey: Equatable {
        let cli: MoleCLI
        let live: Bool
    }

    /// While the window is closed, minimized or covered, the dashboard keeps
    /// the frame it showed and stops following updates, which would cost a
    /// full redraw every two seconds for nobody. It catches up as soon as it
    /// can be seen again; the stream itself keeps running.
    @State private var isWindowHidden = false
    @State private var hiddenFrame: StatusModel.Frame?

    var body: some View {
        @Bindable var status = model.status
        // Hidden, the live frame is not read at all, so updates do not
        // reach this view.
        let shown = isWindowHidden ? hiddenFrame : status.display
        Group {
            if let snapshot = shown?.snapshot {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        header(snapshot)
                        if let error = status.error {
                            Banner(style: .warning, text: error)
                        }
                        if let alert = alertText(snapshot) {
                            Banner(style: .warning, text: alert)
                        }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 280), spacing: 14, alignment: .top)], spacing: 14) {
                            cpuCard(snapshot)
                            memoryCard(snapshot)
                            diskCard(snapshot)
                            powerCard(snapshot)
                            networkCard(snapshot, frame: shown)
                            if let thermal = snapshot.thermal, hasThermalRows(thermal) { thermalCard(thermal) }
                            if let ports = snapshot.thermal?.ports, !ports.isEmpty, let thermal = snapshot.thermal {
                                portsCard(thermal)
                            }
                        }
                        processesCard(snapshot)
                    }
                    .padding(20)
                }
            } else if let error = status.error {
                ErrorView(message: error) {
                    Task { await status.refresh(cli: cli) }
                }
            } else {
                ProgressView("Reading system status…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(WindowVisibilityReader { visible in
            if visible {
                isWindowHidden = false
                hiddenFrame = nil
            } else {
                hiddenFrame = model.status.display
                isWindowHidden = true
            }
        })
        .navigationTitle("Status")
        .toolbar {
            ToolbarItemGroup {
                if let updated = shown?.updatedAt {
                    Text("Updated \(updated.formatted(date: .omitted, time: .standard))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Toggle(isOn: $status.autoRefresh) {
                    Label("Live", systemImage: status.autoRefresh ? "pause.circle" : "play.circle")
                }
                .help(status.autoRefresh ? "Pause live updates" : "Resume live updates")
                Button {
                    Task { await status.refresh(cli: cli) }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .help(status.autoRefresh && status.isStreaming ? "Live updates every 2 seconds" : "Read the status again")
                .disabled(status.isLoading || (status.autoRefresh && status.isStreaming))
            }
        }
        .task(id: TaskKey(cli: cli, live: status.autoRefresh)) {
            await status.run(cli: cli, live: status.autoRefresh)
        }
    }

    // MARK: Header

    private func header(_ s: StatusSnapshot) -> some View {
        HStack(alignment: .center, spacing: 18) {
            HealthRing(score: s.healthScore ?? 0)
            VStack(alignment: .leading, spacing: 4) {
                Text(s.healthScoreMsg ?? "Health")
                    .font(.title3.weight(.semibold))
                Text([s.hardware?.model, s.hardware?.cpuModel, s.hardware?.totalRam, s.hardware?.diskSize]
                    .compactMap { $0 }.joined(separator: " · "))
                    .foregroundStyle(.secondary)
                Text([s.hardware?.osVersion, s.host, s.uptime.map { "up \($0)" }, s.procs.map { "\(Format.number($0)) processes" }]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    /// The terminal's red alert bar: a process stuck above the CPU threshold.
    private func alertText(_ s: StatusSnapshot) -> String? {
        let active = s.activeProcessAlerts
        guard let first = active.first else { return nil }
        var text = "High CPU: \(first.name ?? "process")"
        if let pid = first.pid { text += " (\(pid))" }
        text += " at \(Format.percent(first.cpu, digits: 1))"
        if let window = first.window { text += " for \(window)" }
        if let threshold = first.threshold { text += " (threshold \(Format.percent(threshold)))" }
        if active.count > 1 { text += " · +\(active.count - 1) more" }
        return text
    }

    // MARK: CPU

    private func cpuCard(_ s: StatusSnapshot) -> some View {
        let usage = s.cpu?.usage ?? 0
        return Card(title: "CPU", systemImage: "cpu") {
            HStack(alignment: .firstTextBaseline) {
                Text(Format.percent(usage, digits: 1)).font(.system(size: 28, weight: .semibold)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.6)
                Spacer()
                if let temp = s.thermal?.cpuTemp, temp > 0 {
                    Text("\(Format.number(temp, digits: 1))°C").font(.title3).monospacedDigit()
                        .foregroundStyle(Self.tempTint(temp))
                }
            }
            UsageBar(fraction: usage / 100, tint: UsageBar.tint(for: usage / 100))
            ForEach(s.cpuClusters) { cluster in
                MeterRow(label: cluster.label, fraction: cluster.usage / 100,
                         tint: UsageBar.tint(for: cluster.usage / 100),
                         value: Format.percent(cluster.usage, digits: 1))
            }
            if s.cpu?.perCoreEstimated == true {
                Text("Per-core data unavailable, using averaged load")
                    .font(.caption).foregroundStyle(.secondary)
            } else if let cores = s.cpu?.perCore, !cores.isEmpty {
                CoreBars(values: cores, kinds: s.cpu?.coreTypes)
            }
            if let gpu = s.gpu?.first, let gpuUsage = gpu.usage, gpuUsage >= 0,
               (gpu.coreCount ?? 0) > 0 || (gpu.memoryUsed ?? 0) > 0 {
                let memory = (gpu.memoryUsed ?? 0) > 0 ? " · \(Format.bytes((gpu.memoryUsed ?? 0) * 1_048_576))" : ""
                MeterRow(label: "GPU", fraction: gpuUsage / 100, tint: UsageBar.tint(for: gpuUsage / 100),
                         value: Format.percent(gpuUsage, digits: 1) + memory)
            }
            KeyValueRow(key: "Load (1 · 5 · 15 min)", value: [s.cpu?.load1, s.cpu?.load5, s.cpu?.load15]
                .map { Format.number($0, digits: 2) }.joined(separator: " / "))
            if let p = s.cpu?.pCoreCount, let e = s.cpu?.eCoreCount, p > 0, e > 0 {
                KeyValueRow(key: "Cores", value: "\(Int(p)) performance · \(Int(e)) efficiency")
            } else if let logical = s.cpu?.logicalCpu ?? s.cpu?.coreCount, logical > 0 {
                KeyValueRow(key: "Cores", value: "\(Int(logical))")
            }
        }
    }

    // MARK: Memory

    private func memoryCard(_ s: StatusSnapshot) -> some View {
        let used = s.memory?.used ?? 0
        let total = s.memory?.total ?? 0
        let available = s.memory?.available ?? 0
        let usedPercent = s.memory?.usedPercent ?? (total > 0 ? used / total * 100 : 0)
        let freePercent = total > 0 ? available / total * 100 : 0
        let swapUsed = s.memory?.swapUsed ?? 0
        let swapTotal = s.memory?.swapTotal ?? 0
        let swapPercent = swapTotal > 0 ? swapUsed / swapTotal * 100 : 0
        return Card(title: "Memory", systemImage: "memorychip") {
            HStack(alignment: .firstTextBaseline) {
                Text(Format.bytes(used)).font(.system(size: 28, weight: .semibold)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.6)
                Text("of \(Format.bytes(total))").foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                if let pressure = s.memory?.pressure, !pressure.isEmpty {
                    PressureBadge(pressure: pressure)
                }
            }
            MeterRow(label: "Used", fraction: usedPercent / 100, tint: UsageBar.tint(for: usedPercent / 100),
                     value: Format.percent(usedPercent, digits: 1))
            MeterRow(label: "Free", fraction: freePercent / 100, tint: .green,
                     value: Format.percent(freePercent, digits: 1))
            if swapTotal > 0 || swapUsed > 0 {
                MeterRow(label: "Swap", fraction: swapPercent / 100, tint: UsageBar.tint(for: swapPercent / 100),
                         value: Format.percent(swapPercent, digits: 1))
            }
            KeyValueRow(key: "Available", value: Format.bytes(available))
            if swapTotal > 0 || swapUsed > 0 {
                KeyValueRow(key: "Swap used", value: "\(Format.bytes(swapUsed)) of \(Format.bytes(swapTotal))")
            }
            if let cached = s.memory?.cached, cached > 0 {
                KeyValueRow(key: "Cached", value: Format.bytes(cached))
            }
        }
    }

    // MARK: Disk

    private func diskCard(_ s: StatusSnapshot) -> some View {
        let disks = s.disks ?? []
        let internalDisks = disks.filter { $0.external != true }
        let external = disks.filter { $0.external == true }
        var labelled: [LabelledDisk] = []
        for (index, disk) in internalDisks.enumerated() {
            labelled.append(LabelledDisk(label: internalDisks.count > 1 ? "Internal \(index + 1)" : "Internal", disk: disk))
        }
        for disk in external {
            labelled.append(LabelledDisk(label: externalName(disk), disk: disk))
        }
        let failing = disks.filter { $0.smartStatus == "failing" }
        let io = s.diskIo
        return Card(title: "Disk", systemImage: "internaldrive") {
            if labelled.isEmpty {
                Text("Collecting…").foregroundStyle(.secondary)
            }
            ForEach(labelled) { item in
                diskRow(label: item.label, disk: item.disk)
            }
            if let purgeable = internalDisks.first?.purgeable, purgeable > 0 {
                KeyValueRow(key: "Purgeable", value: Format.bytes(purgeable))
            }
            if let trash = s.trashSize, trash > 0 {
                KeyValueRow(key: "Trash", value: Format.bytes(trash))
            }
            if !failing.isEmpty {
                Label("SMART reports a failing disk. Back up now.", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.red)
            }
            if let io, model.status.isStreaming || (io.readRate ?? 0) > 0 || (io.writeRate ?? 0) > 0 {
                KeyValueRow(key: "I/O", value: "Read \(Self.rate(io.readRate)) · Write \(Self.rate(io.writeRate))")
            }
        }
    }

    private struct LabelledDisk: Identifiable {
        let label: String
        let disk: StatusSnapshot.Disk
        var id: String { disk.id }
    }

    private func diskRow(label: String, disk: StatusSnapshot.Disk) -> some View {
        let used = disk.used ?? 0
        let total = disk.total ?? 0
        // Like the terminal: free means free now, purgeable space excluded.
        let free = max(0, total - used - (disk.purgeable ?? 0))
        let percent = disk.usedPercent ?? (total > 0 ? used / total * 100 : 0)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(label).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text(Format.percent(percent, digits: 1)).font(.callout).monospacedDigit()
                    .layoutPriority(1)
            }
            UsageBar(fraction: percent / 100, tint: UsageBar.tint(for: percent / 100))
            Text("\(Format.bytes(used)) used · \(Format.bytes(free)) free")
                .font(.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
        }
        .help([disk.mount, disk.device, disk.fstype?.uppercased(), Format.bytes(total)].compactMap { $0 }.joined(separator: " · "))
    }

    private func externalName(_ disk: StatusSnapshot.Disk) -> String {
        let name = (disk.mount ?? "").split(separator: "/").last.map(String.init) ?? ""
        return name.isEmpty ? "External" : "External · \(name)"
    }

    // MARK: Power

    private func powerCard(_ s: StatusSnapshot) -> some View {
        Card(title: "Power", systemImage: batterySymbol(s.batteries?.first)) {
            if let b = s.batteries?.first {
                let percent = b.percent ?? 0
                HStack(alignment: .firstTextBaseline) {
                    Text(Format.percent(percent)).font(.system(size: 28, weight: .semibold)).monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.6)
                    Text(statusText(b.status)).foregroundStyle(b.onAC ? .green : .secondary).lineLimit(1)
                    Spacer()
                    if let left = b.timeLeft, !left.isEmpty, left != "0:00" {
                        Text(left).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                UsageBar(fraction: percent / 100, tint: percent < 20 && !b.onAC ? .red : .green)
                if let capacity = b.capacity, capacity > 0 {
                    MeterRow(label: "Health", fraction: capacity / 100,
                             tint: capacity < 60 ? .red : capacity < 85 ? .orange : .green,
                             value: Format.percent(capacity))
                }
                if b.onAC, let input = inputRow(s.thermal) {
                    input
                }
                if let condition = b.condition {
                    KeyValueRow(key: "Condition", value: condition.label)
                        .foregroundStyle(condition.level == 2 ? .red : condition.level == 1 ? .orange : .primary)
                } else if let health = b.health, !health.isEmpty {
                    KeyValueRow(key: "Condition", value: health)
                }
                if let cycles = b.cycleCount, cycles > 0 {
                    KeyValueRow(key: "Cycles", value: Format.number(cycles))
                }
                if let temp = s.thermal?.batteryTemp, temp > 0 {
                    KeyValueRow(key: "Temperature", value: "\(Format.number(temp, digits: 1))°C")
                }
            } else if s.isPartial {
                Text("Collecting…").foregroundStyle(.secondary)
            } else {
                Text("No battery").foregroundStyle(.secondary)
                if let input = inputRow(s.thermal) { input }
            }
            if let power = s.thermal?.systemPower, power > 0 {
                KeyValueRow(key: "System draw", value: "\(Format.number(power, digits: 1)) W")
            }
        }
    }

    /// The terminal's Input row: live watts against the charger's negotiated
    /// maximum, or the adapter's rating when there is no live reading.
    private func inputRow(_ thermal: StatusSnapshot.Thermal?) -> MeterRow? {
        guard let thermal else { return nil }
        if let port = thermal.liveInputPort {
            let watts = port.power ?? 0
            let maximum = (port.maxPower ?? 0) > 0 ? port.maxPower ?? 0 : thermal.adapterPower ?? 0
            if maximum > 0 {
                return MeterRow(label: "Input", fraction: watts / maximum, tint: .green,
                                value: "\(Format.number(watts, digits: 1)) W / \(Format.number(maximum)) W")
            }
        }
        if let adapter = thermal.adapterPower, adapter > 0 {
            return MeterRow(label: "Input", fraction: 1, tint: .green, value: "\(Format.number(adapter)) W max")
        }
        return nil
    }

    private func statusText(_ status: String?) -> String {
        let trimmed = (status ?? "").trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return "Unknown" }
        if trimmed == "AC" { return "AC power" }
        return trimmed.prefix(1).uppercased() + trimmed.dropFirst()
    }

    private func batterySymbol(_ battery: StatusSnapshot.Battery?) -> String {
        guard let battery else { return "powerplug" }
        if battery.onAC { return "battery.100.bolt" }
        switch battery.percent ?? 0 {
        case ..<13: return "battery.0"
        case ..<38: return "battery.25"
        case ..<63: return "battery.50"
        case ..<88: return "battery.75"
        default: return "battery.100"
        }
    }

    // MARK: Thermal

    private func hasThermalRows(_ t: StatusSnapshot.Thermal) -> Bool {
        (t.cpuTemp ?? 0) > 0 || (t.cpuMaxTemp ?? 0) > 0 || (t.gpuTemp ?? 0) > 0
            || !(t.fans ?? []).isEmpty || (t.fanSpeed ?? 0) > 0
    }

    private func thermalCard(_ t: StatusSnapshot.Thermal) -> some View {
        Card(title: "Thermal", systemImage: "thermometer.medium") {
            if let cpu = t.cpuTemp, cpu > 0 {
                MeterRow(label: "CPU", fraction: cpu / 100, tint: Self.tempTint(cpu),
                         value: "\(Format.number(cpu, digits: 1))°C")
            }
            // The hottest core; the CPU row above is the average.
            if let core = t.cpuMaxTemp, core > 0 {
                MeterRow(label: "Core max", fraction: core / 100, tint: Self.tempTint(core),
                         value: "\(Format.number(core, digits: 1))°C")
            }
            if let gpu = t.gpuTemp, gpu > 0 {
                MeterRow(label: "GPU", fraction: gpu / 100, tint: Self.tempTint(gpu),
                         value: "\(Format.number(gpu, digits: 1))°C")
            }
            ForEach(t.fans ?? []) { fan in
                let rpm = fan.rpm ?? 0
                if let maximum = fan.maxRpm, maximum > 0 {
                    let fraction = rpm / maximum
                    MeterRow(label: fan.name ?? "Fan", fraction: fraction, tint: UsageBar.tint(for: fraction),
                             value: "\(Format.number(rpm)) rpm")
                } else {
                    KeyValueRow(key: fan.name ?? "Fan", value: "\(Format.number(rpm)) rpm")
                }
            }
            if (t.fans ?? []).isEmpty, let speed = t.fanSpeed, speed > 0 {
                KeyValueRow(key: "Fan", value: "\(Format.number(speed)) rpm")
            }
        }
    }

    // MARK: Ports

    private func portsCard(_ t: StatusSnapshot.Thermal) -> some View {
        Card(title: "Ports", systemImage: "cable.connector") {
            ForEach(t.connectedPorts) { port in
                PortRow(port: port)
            }
            if !t.freePorts.isEmpty {
                KeyValueRow(key: "Free", value: t.freePorts.joined(separator: ", "))
            }
        }
    }

    // MARK: Network

    private func networkCard(_ s: StatusSnapshot, frame: StatusModel.Frame?) -> some View {
        let totals = s.networkTotals
        let info = [s.proxyLabel, s.primaryIP].compactMap { $0 }
        return Card(title: "Network", systemImage: "network") {
            if (s.network ?? []).isEmpty {
                Text("Collecting…").foregroundStyle(.secondary)
            } else {
                rateRow(label: "Down", systemImage: "arrow.down", value: totals.rx,
                        history: frame?.rxHistory ?? [], tint: .blue)
                rateRow(label: "Up", systemImage: "arrow.up", value: totals.tx,
                        history: frame?.txHistory ?? [], tint: .purple)
                if !info.isEmpty {
                    Text(info.joined(separator: " · "))
                        .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                        .lineLimit(1).truncationMode(.middle)
                }
            }
        }
    }

    private func rateRow(label: String, systemImage: String, value: Double, history: [Double], tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Label(label, systemImage: systemImage).foregroundStyle(.secondary)
                Spacer()
                Text(Self.rate(value)).monospacedDigit()
            }
            .font(.callout)
            Sparkline(values: history, tint: tint)
        }
    }

    // MARK: Processes

    private func processesCard(_ s: StatusSnapshot) -> some View {
        let processes = Array((s.topProcesses ?? []).prefix(10))
        let swapApps = (s.memory?.swapApps ?? []).filter { ($0.compressed ?? 0) > 0 }
        let pressured = s.memory?.pressure == "warn" || s.memory?.pressure == "critical"
        return Card(title: "Top processes", systemImage: "list.number") {
            if processes.isEmpty {
                Text("Collecting…").foregroundStyle(.secondary)
            } else {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                    GridRow {
                        Text("Name"); Text("PID"); Text("CPU"); Text(""); Text("Memory")
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    Divider().gridCellUnsizedAxes(.horizontal)
                    ForEach(processes) { process in
                        let cpu = process.cpu ?? 0
                        GridRow {
                            Text(process.name ?? "?").lineLimit(1).truncationMode(.middle)
                            Text(String(process.pid)).foregroundStyle(.secondary)
                            Text(Format.percent(cpu, digits: 1)).gridColumnAlignment(.trailing)
                            UsageBar(fraction: min(cpu, 100) / 100, tint: UsageBar.tint(for: min(cpu, 100) / 100))
                                .frame(width: 90)
                            Text(process.memoryBytes.map { Format.bytes($0) } ?? Format.percent(process.memory, digits: 1))
                                .gridColumnAlignment(.trailing)
                        }
                        .font(.callout)
                        .monospacedDigit()
                    }
                }
            }
            // The apps whose memory went to swap: usually idle, so the CPU
            // ranking above never shows them.
            if !swapApps.isEmpty {
                Divider()
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Swapped out")
                        .foregroundStyle(pressured ? .orange : .secondary)
                    Text(swapApps.prefix(5).map { "\($0.name ?? "?") \(Format.bytes($0.compressed))" }
                        .joined(separator: " · "))
                        .monospacedDigit()
                        .lineLimit(2)
                }
                .font(.callout)
            }
        }
    }

    // MARK: Formatting

    /// MB/s the way `mo status` prints it.
    static func rate(_ megabytesPerSecond: Double?) -> String {
        guard let value = megabytesPerSecond, value.isFinite else { return "–" }
        if value < 0.01 { return "0 MB/s" }
        if value < 1 { return String(format: "%.2f MB/s", value) }
        if value < 10 { return String(format: "%.1f MB/s", value) }
        return String(format: "%.0f MB/s", value)
    }

    /// Mole's thermal thresholds: 65°C warm, 85°C hot.
    static func tempTint(_ celsius: Double) -> Color {
        celsius >= 85 ? .red : celsius >= 65 ? .orange : .green
    }
}

/// A label, a bar and a value on one line, like the terminal's meter rows.
struct MeterRow: View {
    var label: String
    var fraction: Double
    var tint: Color
    var value: String

    var body: some View {
        HStack(spacing: 10) {
            Text(label)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(width: 66, alignment: .leading)
            UsageBar(fraction: fraction, tint: tint)
            Text(value)
                .monospacedDigit()
                .lineLimit(1)
                .layoutPriority(1)
        }
        .font(.callout)
    }
}

private struct PortRow: View {
    var port: StatusSnapshot.Port

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(port.name ?? "Port").font(.callout.weight(.medium))
                badge
                Spacer()
                Text(watts).font(.callout).monospacedDigit()
            }
            if let electrical {
                Text(electrical).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
        }
    }

    @ViewBuilder private var badge: some View {
        let (text, tint): (String, Color) = switch port.direction {
        case "in": ("In", .green)
        case "out": ("Out", .blue)
        default: ("Connected", .secondary)
        }
        Text(text)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(tint.opacity(0.15), in: Capsule())
            .foregroundStyle(tint)
    }

    private var watts: String {
        let power = port.power ?? 0
        let maximum = port.maxPower ?? 0
        switch port.direction {
        case "in" where power > 0, "out":
            return maximum > 0
                ? "\(Format.number(power, digits: 1)) W / \(Format.number(maximum)) W"
                : "\(Format.number(power, digits: 1)) W"
        case "in":
            return maximum > 0 ? "max \(Format.number(maximum)) W" : ""
        default:
            return ""
        }
    }

    private var electrical: String? {
        switch port.direction {
        case "in" where (port.power ?? 0) > 0, "out":
            // Mole leaves out a reading of zero, as the terminal shows it.
            return "\(Format.number(port.voltage ?? 0, digits: 1)) V · \(Format.number(port.current ?? 0, digits: 2)) A"
        case "in":
            return (port.contractVoltage ?? 0) > 0 ? "\(Format.number(port.contractVoltage, digits: 1)) V" : nil
        default:
            return nil
        }
    }
}

/// Recent values as bars, newest on the right, scaled to the busiest moment.
private struct Sparkline: View {
    var values: [Double]
    var tint: Color
    var slots = 40

    var body: some View {
        let recent = Array(values.suffix(slots))
        let peak = max(recent.max() ?? 0, 0.01)
        let padding = slots - recent.count
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(0 ..< slots, id: \.self) { slot in
                let index = slot - padding
                let value = index >= 0 ? recent[index] : 0
                RoundedRectangle(cornerRadius: 1)
                    .fill(index >= 0 ? AnyShapeStyle(tint.gradient) : AnyShapeStyle(.quaternary))
                    .frame(height: max(2, 24 * value / peak))
                    .frame(maxWidth: .infinity, maxHeight: 24, alignment: .bottom)
            }
        }
        .frame(height: 24)
        .accessibilityHidden(true)
    }
}

private struct HealthRing: View {
    var score: Double

    private var tint: Color {
        switch score {
        case ..<50: return .red
        case ..<75: return .orange
        default: return .green
        }
    }

    var body: some View {
        ZStack {
            Circle().stroke(.quaternary, lineWidth: 8)
            Circle()
                .trim(from: 0, to: max(0, min(1, score / 100)))
                .stroke(tint.gradient, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                .rotationEffect(.degrees(-90))
            VStack(spacing: 0) {
                Text(Format.number(score)).font(.title.weight(.bold)).monospacedDigit()
                Text("health").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .frame(width: 84, height: 84)
        .accessibilityElement(children: .combine)
    }
}

private struct PressureBadge: View {
    var pressure: String

    var body: some View {
        let tint: Color = switch pressure {
        case "normal": .green
        case "warn": .orange
        default: .red
        }
        Text(pressure.capitalized)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(tint.opacity(0.15), in: Capsule())
            .foregroundStyle(tint)
    }
}

/// One bar per core; efficiency cores are drawn narrower and dimmer, as they
/// are on Apple silicon.
private struct CoreBars: View {
    var values: [Double]
    var kinds: [String]?

    var body: some View {
        let known = kinds?.count == values.count ? kinds : nil
        HStack(alignment: .bottom, spacing: 3) {
            ForEach(Array(values.enumerated()), id: \.offset) { index, value in
                let efficiency = known?[index] == "E"
                RoundedRectangle(cornerRadius: 2)
                    .fill(UsageBar.tint(for: value / 100).gradient.opacity(efficiency ? 0.7 : 1))
                    .frame(height: max(2, 30 * value / 100))
                    .frame(maxWidth: .infinity, maxHeight: 30, alignment: .bottom)
                    .help("\(efficiency ? "Efficiency" : known == nil ? "Core" : "Performance") core \(index + 1): \(Format.percent(value))")
            }
        }
        .frame(height: 30)
        .accessibilityLabel("Per-core usage")
    }
}
