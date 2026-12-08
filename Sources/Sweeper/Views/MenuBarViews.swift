import AppKit
import SwiftUI

/// The menu bar item: CPU and memory use, stacked the way system monitors
/// draw them. Rendered to a template image so it follows the menu bar's
/// light and dark look like the system's own items.
struct MenuBarLabel: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        // Only the rounded numbers: reading the whole update would redraw
        // the item every two seconds, changed or not.
        let reading = model.status.menuBarReading
        let cpu = reading.cpu.map(Double.init)
        let memory = reading.memory.map(Double.init)
        Image(nsImage: Self.image(cpu: cpu, memory: memory))
            .accessibilityLabel("Sweeper: CPU \(Self.percent(cpu)), memory \(Self.percent(memory))")
            .onAppear {
                let openWindow = openWindow
                model.openMainWindowAction = { openWindow(id: "main") }
            }
    }

    static func percent(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "–" }
        return "\(Int(value.rounded()))%"
    }

    #if DEBUG
    /// For the idle snapshot pass: how often the item was drawn, and how long
    /// that took.
    @MainActor static var drawCount = 0
    @MainActor static var drawSeconds = 0.0
    #endif

    @MainActor
    static func image(cpu: Double?, memory: Double?) -> NSImage {
        #if DEBUG
        let started = Date()
        defer {
            drawCount += 1
            drawSeconds += Date().timeIntervalSince(started)
        }
        #endif
        let renderer = ImageRenderer(content: Content(cpu: cpu, memory: memory))
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        renderer.scale = scale
        guard let cgImage = renderer.cgImage else {
            return NSImage(systemSymbolName: "sparkles", accessibilityDescription: "Sweeper") ?? NSImage()
        }
        let size = NSSize(width: CGFloat(cgImage.width) / scale, height: CGFloat(cgImage.height) / scale)
        let image = NSImage(cgImage: cgImage, size: size)
        image.isTemplate = true
        return image
    }

    private struct Content: View {
        let cpu: Double?
        let memory: Double?

        var body: some View {
            HStack(spacing: 5) {
                Image(systemName: "sparkles")
                    .font(.system(size: 12, weight: .semibold))
                metric("CPU", cpu)
                metric("RAM", memory)
            }
            .foregroundStyle(.black)
            .frame(height: 20)
            .padding(.horizontal, 1)
        }

        private func metric(_ title: String, _ value: Double?) -> some View {
            VStack(alignment: .leading, spacing: -2) {
                Text(title).font(.system(size: 7.5, weight: .semibold))
                Text(MenuBarLabel.percent(value)).font(.system(size: 11, weight: .semibold)).monospacedDigit()
            }
            // A fixed width keeps the item from shifting as the digits change.
            .frame(width: 29, alignment: .leading)
        }
    }
}

/// What opens from the menu bar item: a one-screen summary and the way back
/// to the window.
struct MenuBarPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    /// SwiftUI keeps the panel's views alive while it is closed, sometimes
    /// before they are in any window. Until the panel is on screen they show
    /// the newest update without following the feed, so opening it shows
    /// current numbers and a closed panel costs nothing.
    @State private var isPanelVisible = false

    var body: some View {
        let shown = isPanelVisible ? model.status.current : model.status.latestFrame
        VStack(alignment: .leading, spacing: 10) {
            if let frame = shown {
                summary(frame)
            } else if model.cli == nil {
                Text("Sweeper could not find mo. Open Sweeper to choose it.")
                    .foregroundStyle(.secondary)
            } else if let error = model.status.error {
                Text(error).foregroundStyle(.secondary)
            } else {
                ProgressView("Reading system status…")
                    .frame(maxWidth: .infinity)
            }
            if let version = model.updater.availableVersion {
                Button {
                    model.showUpdateWindow()
                } label: {
                    Label("Sweeper \(version.description) is available", systemImage: "arrow.down.circle.fill")
                }
                .buttonStyle(.link)
            }
            Divider()
            HStack {
                Button("Open Sweeper") {
                    NSApp.setActivationPolicy(.regular)
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                }
                .keyboardShortcut("o")
                Spacer()
                Button {
                    openSettings()
                    NSApp.activate(ignoringOtherApps: true)
                } label: {
                    Image(systemName: "gearshape")
                }
                .help("Settings")
                Button("Quit") { NSApp.terminate(nil) }
                    .keyboardShortcut("q")
            }
        }
        .padding(14)
        .frame(width: 310)
        .background(WindowVisibilityReader { isPanelVisible = $0 })
    }

    @ViewBuilder
    private func summary(_ frame: StatusModel.Frame) -> some View {
        let s = frame.snapshot
        HStack(spacing: 12) {
            ScoreBadge(score: s.healthScore ?? 0)
            VStack(alignment: .leading, spacing: 2) {
                Text(s.healthScoreMsg ?? "Health")
                    .font(.headline)
                    .lineLimit(2)
                Text("Updated \(frame.updatedAt.formatted(date: .omitted, time: .standard))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }

        if let alert = s.activeProcessAlerts.first {
            Label("\(alert.name ?? "A process") at \(Format.percent(alert.cpu)) CPU for \(alert.window ?? "a while")",
                  systemImage: "exclamationmark.triangle.fill")
                .font(.callout)
                .foregroundStyle(.orange)
        }

        VStack(alignment: .leading, spacing: 7) {
            let cpu = s.cpu?.usage ?? 0
            let temp = s.thermal?.cpuTemp ?? 0
            MeterRow(label: "CPU", fraction: cpu / 100, tint: UsageBar.tint(for: cpu / 100),
                     value: Format.percent(cpu) + (temp > 0 ? " · \(Format.number(temp))°C" : ""))

            let memory = s.memory?.usedPercent ?? 0
            let pressure = s.memory?.pressure ?? ""
            MeterRow(label: "Memory", fraction: memory / 100, tint: UsageBar.tint(for: memory / 100),
                     value: Format.percent(memory) + (pressure.isEmpty || pressure == "normal" ? "" : " · \(pressure)"))

            if let disk = (s.disks ?? []).first(where: { $0.external != true }) {
                let used = disk.usedPercent ?? 0
                let free = max(0, (disk.total ?? 0) - (disk.used ?? 0) - (disk.purgeable ?? 0))
                MeterRow(label: "Disk", fraction: used / 100, tint: UsageBar.tint(for: used / 100),
                         value: "\(Format.bytes(free)) free")
            }

            if let battery = s.batteries?.first {
                let level = battery.percent ?? 0
                let input = s.thermal?.liveInputPort?.power ?? 0
                let detail = battery.onAC
                    ? (input > 0 ? " · \(Format.number(input, digits: 1)) W in" : " · AC")
                    : ((battery.timeLeft ?? "").isEmpty ? "" : " · \(battery.timeLeft ?? "")")
                MeterRow(label: "Battery", fraction: level / 100,
                         tint: level < 20 && !battery.onAC ? .red : .green,
                         value: Format.percent(level) + detail)
            }

            let totals = s.networkTotals
            KeyValueRow(key: "Network", value: "↓ \(StatusView.rate(totals.rx))  ↑ \(StatusView.rate(totals.tx))")
        }

        let processes = Array((s.topProcesses ?? []).prefix(3))
        if !processes.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("Top processes").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(processes) { process in
                    HStack {
                        Text(process.name ?? "?").lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(Format.percent(process.cpu, digits: 1)).monospacedDigit()
                    }
                    .font(.callout)
                }
            }
        }
    }
}

private struct ScoreBadge: View {
    var score: Double

    var body: some View {
        let tint: Color = score < 50 ? .red : score < 75 ? .orange : .green
        ZStack {
            Circle().stroke(.quaternary, lineWidth: 4)
            Circle()
                .trim(from: 0, to: max(0, min(1, score / 100)))
                .stroke(tint, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text(Format.number(score)).font(.callout.weight(.bold)).monospacedDigit()
        }
        .frame(width: 40, height: 40)
        .accessibilityLabel("Health \(Format.number(score))")
    }
}

/// Sweeper > Settings.
struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                Toggle("Show in menu bar", isOn: $model.showInMenuBar)
            } header: {
                Text("Menu bar")
            } footer: {
                Text("Shows CPU and memory use in the menu bar; click it for a summary. Sweeper then keeps running after you close its window, so quit it from the menu bar item. Reading the status costs Mole about 1% of one CPU core.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            TouchIDSettingsSection()
            UpdateSettingsSection()
        }
        .formStyle(.grouped)
        .frame(width: 460)
    }
}

/// Settings > Touch ID: `mo touchid status`, and turning it on or off in
/// Terminal, since that edits /etc/pam.d with your password.
private struct TouchIDSettingsSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let touchID = model.touchID
        Section {
            LabeledContent("Touch ID for sudo") {
                switch touchID.state {
                case .unknown:
                    if touchID.isLoading { ProgressView().controlSize(.small) } else { Text("Unknown") }
                case .enabled:
                    Label("On", systemImage: "touchid").foregroundStyle(.green)
                case .disabled:
                    Text("Off").foregroundStyle(.secondary)
                case let .failed(message):
                    Text(message)
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                        .help(message)
                }
            }
            HStack {
                Spacer()
                Button("Check Again") { refresh() }
                    .disabled(model.cli == nil || touchID.isLoading)
                Button(touchID.state == .enabled ? "Turn Off in Terminal…" : "Turn On in Terminal…") {
                    model.openInTerminal(["touchid", touchID.state == .enabled ? "disable" : "enable"])
                }
                .disabled(model.cli == nil || touchID.state == .unknown)
            }
        } header: {
            Text("Touch ID")
        } footer: {
            Text("Lets sudo in Terminal, including Mole's admin steps, accept your fingerprint instead of your password. Turning it on or off changes /etc/pam.d, so it runs in Terminal and asks for your password once.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task { refresh() }
        // Coming back from Terminal: show what the change did.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
        }
    }

    private func refresh() {
        #if DEBUG
        if DebugSnapshots.skipsMole { return }
        #endif
        guard let cli = model.cli, !model.touchID.isLoading else { return }
        Task { await model.touchID.refresh(cli: cli) }
    }
}
