import AppKit
import SwiftUI

/// Apps: what `mo uninstall --list` finds, the removal plan for the apps
/// you pick (`mo uninstall --dry-run`), and the uninstall itself in
/// Terminal, where Mole asks before it removes anything.
struct AppsView: View {
    enum Sort: String, CaseIterable, Identifiable {
        case leastUsed = "Least Used"
        case largest = "Largest"
        case name = "Name"

        var id: String { rawValue }
    }

    let cli: MoleCLI

    @Environment(AppModel.self) private var model
    @State private var search = ""
    @State private var sort = Sort.leastUsed
    @State private var selection = Set<InstalledApp.ID>()
    @State private var withData = false
    @State private var showRaw = false

    private var apps: AppsModel { model.apps }
    private var session: CommandSession { model.apps.preview }

    private var otherCommandBusy: Bool {
        model.busySession.map { $0 !== session } ?? false
    }

    private var shown: [InstalledApp] {
        let filtered = search.isEmpty ? apps.apps : apps.apps.filter {
            $0.name.localizedCaseInsensitiveContains(search) || ($0.bundleId ?? "").localizedCaseInsensitiveContains(search)
        }
        switch sort {
        case .leastUsed: return filtered.sorted { $0.usageRank < $1.usageRank }
        case .largest: return filtered.sorted { $0.sortBytes > $1.sortBytes }
        case .name: return filtered.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }

    /// The selected apps in list order, as `mo uninstall` takes them.
    private var selectedNames: [String] {
        var seen = Set<String>()
        return shown.filter { selection.contains($0.id) }.map(\.uninstallName).filter { seen.insert($0).inserted }
    }

    var body: some View {
        VStack(spacing: 0) {
            controls
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .navigationTitle("Apps")
        .searchable(text: $search, placement: .toolbar, prompt: "Search apps")
        .toolbar {
            ToolbarItem {
                Button {
                    apps.load(cli: cli)
                } label: {
                    Label("Reload", systemImage: "arrow.clockwise")
                }
                .help("Read the app list again")
                .disabled(apps.isLoading)
            }
            ToolbarItem {
                Button {
                    model.openInTerminal(["uninstall"])
                } label: {
                    Label("Terminal", systemImage: "terminal")
                }
                .help("Open mo uninstall in Terminal to pick apps from its own list")
            }
        }
        .task {
            if !apps.hasLoaded, !apps.isLoading { apps.load(cli: cli) }
        }
    }

    // MARK: Controls

    private var controls: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Removes apps together with the caches, preferences, logs and launch items they leave behind. Mole only matches files by the app's exact bundle ID or name; anything less certain is listed for you to review, never removed.")
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Button {
                    apps.startPreview(cli: cli, names: selectedNames, withData: withData)
                } label: {
                    Label(selectedNames.isEmpty ? "Preview" : "Preview \(selectedNames.count)", systemImage: "eye")
                        .frame(minWidth: 90)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut("r", modifiers: .command)
                .disabled(selectedNames.isEmpty || session.isRunning || otherCommandBusy)
                .help("Lists every file Mole would remove for the selected apps, without changing anything")

                Button {
                    model.openInTerminal(["uninstall"] + (withData ? ["--with-data"] : []) + selectedNames)
                } label: {
                    Label("Uninstall in Terminal…", systemImage: "terminal")
                        .frame(minWidth: 90)
                }
                .controlSize(.large)
                .disabled(selectedNames.isEmpty || session.isRunning)
                .help("Opens mo uninstall for the selected apps in Terminal, where Mole shows the plan and asks before it removes anything")

                Toggle("Include personal data", isOn: $withData)
                    .toggleStyle(.checkbox)
                    .help("Also remove the documents and settings the apps keep in your Library (--with-data). Off, Mole keeps them.")

                Spacer()
                if otherCommandBusy, let busy = model.busyCommand {
                    Text("mo \(busy) is running")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            Text("Select apps with ⌘-click or ⇧-click. Removed apps go to the Trash.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        if let error = apps.error, apps.apps.isEmpty {
            ErrorView(message: error)
        } else if apps.isLoading, apps.apps.isEmpty {
            VStack(spacing: 10) {
                ProgressView()
                Text("Reading installed apps…").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if session.phase == .idle {
            appTable
        } else {
            VSplitView {
                appTable
                    .frame(minHeight: 180)
                planPanel
                    .frame(minHeight: 200, idealHeight: 340)
            }
        }
    }

    private var appTable: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Picker("Sort", selection: $sort) {
                    ForEach(Sort.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer()
                Text(countLine)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
            Table(shown, selection: $selection) {
                TableColumn("App") { app in
                    HStack(spacing: 8) {
                        AppIcon(path: app.path)
                        Text(app.name).lineLimit(1)
                    }
                    .help(app.path)
                }
                TableColumn("Size") { app in
                    Text(app.size ?? "—")
                        .monospacedDigit()
                        .foregroundStyle(app.bytes == nil ? .secondary : .primary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .width(min: 70, ideal: 90, max: 160)
                TableColumn("Source") { app in
                    Text(app.isHomebrew ? "Homebrew" : "App")
                        .foregroundStyle(.secondary)
                }
                .width(min: 60, ideal: 80, max: 110)
                TableColumn("Bundle ID") { app in
                    Text(app.bundleId ?? "")
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .contextMenu(forSelectionType: InstalledApp.ID.self) { ids in
                if let first = ids.first, ids.count == 1 {
                    Button("Show in Finder") { Finder.reveal(first) }
                }
            }
        }
    }

    private var countLine: String {
        let total = apps.apps.compactMap(\.bytes).reduce(0, +)
        let count = search.isEmpty ? "\(apps.apps.count) apps" : "\(shown.count) of \(apps.apps.count) apps"
        let picked = selection.isEmpty ? "" : " · \(selectedNames.count) selected"
        return "\(count) · \(MoleSize.format(total))\(picked)"
    }

    // MARK: Plan

    private var planPanel: some View {
        let plan = UninstallPlanParser.parse(session.lines)
        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                planHeader(plan)
                Spacer()
                Picker("View", selection: $showRaw) {
                    Text("Plan").tag(false)
                    Text("Output").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                if !session.isRunning {
                    Button {
                        session.reset()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.borderless)
                    .help("Close the preview")
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            Divider()
            if showRaw {
                RawOutputView(lines: session.lines)
            } else if case let .failed(message) = session.phase {
                ErrorView(message: message)
            } else {
                planList(plan)
            }
        }
        .background(.background)
    }

    @ViewBuilder
    private func planHeader(_ plan: UninstallPlan) -> some View {
        switch session.phase {
        case .running, .stopping:
            ProgressView().controlSize(.small)
            Text("Previewing \(apps.previewedNames.count == 1 ? "1 app" : "\(apps.previewedNames.count) apps")…")
                .font(.headline)
        case let .finished(_, status, interrupted):
            Image(systemName: interrupted || status != 0 ? "exclamationmark.circle.fill" : "eye.circle.fill")
                .font(.title2)
                .foregroundStyle(interrupted || status != 0 ? .orange : .blue)
            VStack(alignment: .leading, spacing: 2) {
                Text(planTitle(plan, status: status, interrupted: interrupted))
                    .font(.headline)
                Text("Preview only, nothing was removed.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        default:
            EmptyView()
        }
    }

    private func planTitle(_ plan: UninstallPlan, status: Int32, interrupted: Bool) -> String {
        if interrupted { return "Preview stopped" }
        if plan.apps.isEmpty { return status == 0 ? "No app to remove" : "mo uninstall exited with code \(status)" }
        let count = plan.apps.count == 1 ? "1 app" : "\(plan.apps.count) apps"
        guard let total = plan.totalBytes else { return "Would remove \(count)" }
        return "Would free \(MoleSize.format(total)) from \(count)"
    }

    private func planList(_ plan: UninstallPlan) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(Array(plan.messages.enumerated()), id: \.offset) { index, message in
                    ReportRowView(row: ReportParser.row(message, id: index))
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 420), spacing: 14, alignment: .top)], spacing: 14) {
                    ForEach(plan.apps) { app in
                        Card {
                            HStack(alignment: .firstTextBaseline) {
                                Text(app.name).font(.headline)
                                if app.isHomebrew {
                                    Text("Homebrew")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1)
                                        .background(.quaternary, in: Capsule())
                                }
                                Spacer()
                                Text(app.size).monospacedDigit().foregroundStyle(.secondary)
                            }
                            ForEach(app.rows) { row in
                                PlanRowView(row: row)
                            }
                        }
                    }
                }
                if !plan.personalDataRemoved.isEmpty {
                    Card(title: "Personal data to remove", systemImage: "person.crop.circle.badge.xmark") {
                        ForEach(plan.personalDataRemoved) { row in
                            PlanRowView(row: row)
                        }
                    }
                }
                if !plan.personalDataKept.isEmpty {
                    Card(title: "Personal data kept", systemImage: "person.crop.circle.badge.checkmark") {
                        Text("Turn on Include personal data to remove these too.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        ForEach(Array(plan.personalDataKept.enumerated()), id: \.offset) { _, path in
                            Text(path)
                                .font(.callout)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(path)
                                .textSelection(.enabled)
                        }
                    }
                }
            }
            .padding(20)
        }
    }
}

private struct PlanRowView: View {
    let row: UninstallPlan.Row

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .frame(width: 16)
            Text(row.kind == .review ? "Review only: \(row.text)" : row.text)
                .lineLimit(row.kind == .note ? nil : 1)
                .truncationMode(.middle)
                .help(row.text)
            Spacer(minLength: 8)
            if let size = row.size {
                Text(size).monospacedDigit().foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .textSelection(.enabled)
        .contextMenu {
            if row.kind != .note {
                Button("Show in Finder") { Finder.reveal(row.text) }
                Button("Copy Path") { Finder.copy(row.text) }
            }
        }
    }

    private var symbol: String {
        switch row.kind {
        case .remove: return "trash"
        case .review: return "eye.circle"
        case .note: return "info.circle"
        }
    }

    private var tint: Color {
        switch row.kind {
        case .remove: return .red
        case .review: return .purple
        case .note: return .secondary
        }
    }
}

/// The app's own icon, read once per row.
private struct AppIcon: View {
    let path: String
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable()
            } else {
                Image(systemName: "app.dashed").foregroundStyle(.secondary)
            }
        }
        .frame(width: 18, height: 18)
        .task(id: path) {
            #if DEBUG
            if DebugSnapshots.skipsMole { return }
            #endif
            image = NSWorkspace.shared.icon(forFile: path)
        }
    }
}
