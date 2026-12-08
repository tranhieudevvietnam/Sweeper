import AppKit
import SwiftUI

enum Pane: String, CaseIterable, Identifiable {
    case status, clean, optimize, analyze, history
    case apps, purge, installer, slim, external

    var id: String { rawValue }

    /// The sidebar's sections: the everyday screens, then the commands that
    /// free space one kind of file at a time.
    static let main: [Pane] = [.status, .clean, .optimize, .analyze, .history]
    static let freeUpSpace: [Pane] = [.apps, .purge, .installer, .slim, .external]

    var title: String {
        switch self {
        case .status: return "Status"
        case .clean: return "Clean"
        case .optimize: return "Optimize"
        case .analyze: return "Analyze"
        case .history: return "History"
        case .apps: return "Apps"
        case .purge: return "Projects"
        case .installer: return "Installers"
        case .slim: return "Slim Apps"
        case .external: return "External Drives"
        }
    }

    var systemImage: String {
        switch self {
        case .status: return "gauge.with.dots.needle.67percent"
        case .clean: return "sparkles"
        case .optimize: return "wrench.and.screwdriver"
        case .analyze: return "chart.pie"
        case .history: return "clock.arrow.circlepath"
        case .apps: return "square.grid.2x2"
        case .purge: return "hammer"
        case .installer: return "shippingbox"
        case .slim: return "scissors"
        case .external: return "externaldrive"
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if let cli = model.cli {
                NavigationSplitView {
                    sidebar(cli: cli)
                } detail: {
                    detail(cli: cli)
                }
                .task(id: cli) { await model.refreshVersion() }
            } else {
                MissingMoleView()
            }
        }
        .alert(
            "Sweeper",
            isPresented: Binding(
                get: { model.alertMessage != nil },
                set: { if !$0 { model.alertMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.alertMessage ?? "")
        }
    }

    private func sidebar(cli: MoleCLI) -> some View {
        List(selection: Binding(get: { model.selectedPane }, set: { model.selectedPane = $0 })) {
            Section("Sweeper") {
                ForEach(Pane.main) { item in
                    Label(item.title, systemImage: item.systemImage)
                        .badge(badge(for: item))
                        .tag(item)
                }
            }
            Section("Free Up Space") {
                ForEach(Pane.freeUpSpace) { item in
                    Label(item.title, systemImage: item.systemImage)
                        .badge(badge(for: item))
                        .tag(item)
                }
            }
        }
        .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 260)
        .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                if let version = model.updater.availableVersion {
                    Button {
                        model.showUpdateWindow()
                    } label: {
                        Label("Sweeper \(version.description) is available", systemImage: "arrow.down.circle.fill")
                    }
                    .buttonStyle(.link)
                    .font(.caption.weight(.semibold))
                    .padding(.bottom, 6)
                }
                if let version = AppVersion.current {
                    Text("Sweeper \(version.description)")
                        .font(.caption.weight(.semibold))
                        .help(AppVersion.currentBuild.map { "Version \(version.description), build \($0)" } ?? "")
                        .padding(.bottom, 4)
                }
                Text(model.version.map { "mo \($0)" } ?? "mo")
                    .font(.caption.weight(.semibold))
                Text(cli.isBundled ? "Included with Sweeper" : Format.shortPath(cli.executable))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(cli.executable)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
        }
    }

    private func badge(for item: Pane) -> Text? {
        switch item {
        case .analyze where model.analyze.isScanning: return Text("Scanning")
        case .apps where model.apps.isLoading: return Text("Scanning")
        default:
            return session(for: item)?.isRunning == true ? Text("Running") : nil
        }
    }

    private func session(for item: Pane) -> CommandSession? {
        switch item {
        case .clean: return model.clean
        case .optimize: return model.optimize
        case .apps: return model.apps.preview
        case .purge: return model.purge
        case .installer: return model.installer
        case .slim: return model.slim
        case .external: return model.external
        case .status, .analyze, .history: return nil
        }
    }

    @ViewBuilder
    private func detail(cli: MoleCLI) -> some View {
        switch model.selectedPane ?? .status {
        case .status:
            StatusView(cli: cli)
        case .clean:
            RunCommandView(cli: cli, session: model.clean, kind: .clean)
        case .optimize:
            RunCommandView(cli: cli, session: model.optimize, kind: .optimize)
        case .analyze:
            AnalyzeView(cli: cli)
        case .history:
            HistoryView(cli: cli)
        case .apps:
            AppsView(cli: cli)
        case .purge:
            RunCommandView(cli: cli, session: model.purge, kind: .purge)
        case .installer:
            RunCommandView(cli: cli, session: model.installer, kind: .installer)
        case .slim:
            RunCommandView(cli: cli, session: model.slim, kind: .slim)
        case .external:
            RunCommandView(cli: cli, session: model.external, kind: .external)
        }
    }
}

/// Shown when the app cannot find the `mo` command.
struct MissingMoleView: View {
    @Environment(AppModel.self) private var model

    private let installCommands = [
        "brew install mole",
        "curl -fsSL https://raw.githubusercontent.com/tw93/mole/main/install.sh | bash",
    ]

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "terminal")
                .font(.system(size: 44))
                .foregroundStyle(.secondary)
            Text("The mo command was not found")
                .font(.title2.weight(.semibold))
            Text("This app is a window onto the Mole CLI. Install it with one of these commands in Terminal, then check again.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 460)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(installCommands, id: \.self) { command in
                    HStack {
                        Text(command)
                            .font(.system(.callout, design: .monospaced))
                            .textSelection(.enabled)
                        Spacer()
                        Button {
                            Finder.copy(command)
                        } label: {
                            Image(systemName: "doc.on.doc")
                        }
                        .buttonStyle(.borderless)
                        .help("Copy")
                    }
                    .padding(10)
                    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
                }
            }
            .frame(maxWidth: 620)
            HStack {
                Button("Check Again") { model.relocate() }
                    .keyboardShortcut(.defaultAction)
                Button("Choose mo…") { choose() }
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.message = "Select the mo command"
        if panel.runModal() == .OK, let url = panel.url {
            model.useCustomPath(url)
        }
    }
}
