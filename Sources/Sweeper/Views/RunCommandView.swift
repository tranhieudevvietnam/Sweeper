import AppKit
import SwiftUI

/// Preview-then-run screen for the commands that scan, list what they would
/// change, and change it only after you confirm: Clean, Optimize, External
/// Drives, Projects (purge), Installers and Slim.
struct RunCommandView: View {
    enum Kind {
        case clean, optimize, external, purge, installer, slim

        var title: String {
            switch self {
            case .clean: return "Clean"
            case .optimize: return "Optimize"
            case .external: return "External Drives"
            case .purge: return "Projects"
            case .installer: return "Installers"
            case .slim: return "Slim Apps"
            }
        }

        var summary: String {
            switch self {
            case .clean:
                return "Removes caches, logs, leftovers of uninstalled apps and other rebuildable files. Preview first: it lists everything Mole would remove without touching anything."
            case .optimize:
                return "Runs bounded maintenance: refreshes Finder, DNS and network caches, repairs broken preferences, tidies Spotlight and old system databases. Preview first to see what would change."
            case .external:
                return "Removes the hidden files macOS leaves on USB and Thunderbolt drives: .DS_Store, ._ files and .TemporaryItems. The drive's Trash and your own files are never touched."
            case .purge:
                return "Finds build and dependency folders in your projects, such as node_modules, target, build and .venv, that the next build or install brings back. Projects you worked on recently are left out."
            case .installer:
                return "Finds installer files you no longer need: disk images, packages and zipped installers. Preview lists them; you choose which to remove in Terminal."
            case .slim:
                return "Finds apps that still carry Intel code, which this Mac never runs, and shows how much removing it would save. Each app is slimmed on a copy that must pass code signing checks; the original goes to the Trash."
            }
        }

        var notes: [(Banner.Style, String)] {
            switch self {
            case .clean:
                return [
                    (.info, "System caches need admin rights, so this window skips them. Use Full Clean in Terminal to include them."),
                    (.warning, "Mole empties the whole Trash unless you protect it: Edit Whitelist, then tick Trash."),
                ]
            case .optimize:
                return [
                    (.info, "Some tasks need admin rights. When you run Optimize, macOS asks for your password; cancel that dialog to skip those tasks."),
                ]
            case .external:
                return [
                    (.info, "To keep .DS_Store and ._ files, open Edit Whitelist in Terminal and tick Finder metadata."),
                ]
            case .purge:
                return [
                    (.info, "Remove All removes every folder in the preview except iCloud-synced ones. To pick folders yourself, use Terminal. Folders… sets where Mole looks for projects."),
                ]
            case .installer, .slim:
                return []
            }
        }

        var emptyIcon: String {
            switch self {
            case .clean: return "sparkles"
            case .optimize: return "wrench.and.screwdriver"
            case .external: return "externaldrive"
            case .purge: return "hammer"
            case .installer: return "shippingbox"
            case .slim: return "scissors"
            }
        }

        /// Commands whose preview is a list of items rather than sections.
        var isList: Bool { self == .purge || self == .installer || self == .slim }

        /// The real run happens in Terminal, where Mole lets you choose
        /// what it changes; without a terminal it would refuse.
        var terminalRun: [String]? {
            switch self {
            case .installer: return ["installer"]
            case .slim: return ["slim"]
            default: return nil
            }
        }

        var runLabel: String {
            switch self {
            case .clean: return "Clean…"
            case .optimize: return "Optimize…"
            case .external: return "Clean Drive…"
            case .purge: return "Remove All…"
            case .installer: return "Choose in Terminal"
            case .slim: return "Choose in Terminal"
            }
        }

        var runIcon: String {
            switch self {
            case .optimize: return "bolt"
            case .installer, .slim: return "terminal"
            default: return "trash"
            }
        }

        var runningVerb: String {
            switch self {
            case .optimize: return "Optimizing"
            case .purge: return "Removing"
            default: return "Cleaning"
            }
        }

        /// What a list item is called in the totals.
        var itemNoun: (one: String, many: String) {
            switch self {
            case .purge: return ("folder", "folders")
            case .installer: return ("installer", "installers")
            case .slim: return ("app", "apps")
            default: return ("item", "items")
            }
        }

        /// Without a terminal `mo installer` draws one page of its menu,
        /// `tput lines` minus six rows and at most 50: a tall page shows all
        /// 50.
        var previewEnvironment: [String: String] {
            self == .installer ? ["TERM": "dumb", "LINES": "56"] : [:]
        }

        var terminalItems: [(title: String, arguments: [String])] {
            switch self {
            case .clean:
                return [("Full Clean with System Caches in Terminal", ["clean"]),
                        ("Edit Whitelist in Terminal", ["clean", "--whitelist"])]
            case .optimize:
                return [("Optimize in Terminal", ["optimize"]),
                        ("Edit Whitelist in Terminal", ["optimize", "--whitelist"])]
            case .external:
                return [("Edit Whitelist in Terminal", ["clean", "--whitelist"])]
            case .purge:
                return [("Choose Folders to Remove in Terminal", ["purge"]),
                        ("Edit Project Folders in Terminal", ["purge", "--paths"])]
            case .installer:
                return [("Choose Installers to Remove in Terminal", ["installer"])]
            case .slim:
                return [("Choose Apps to Slim in Terminal", ["slim"])]
            }
        }

        var confirmTitle: String {
            switch self {
            case .clean: return "Clean your Mac now?"
            case .optimize: return "Run maintenance now?"
            case .external: return "Clean this drive now?"
            default: return "Remove these folders now?"
            }
        }

        var confirmButton: String {
            switch self {
            case .clean, .external: return "Clean"
            case .optimize: return "Optimize"
            default: return "Remove"
            }
        }

        func confirmMessage(preview: String?, volume: String?) -> String {
            let found = preview.map { "The last preview found \($0). " } ?? "You have not previewed yet. "
            switch self {
            case .clean:
                return found + "Mole removes the caches, logs and leftovers it finds; apps rebuild what they need. The Trash is emptied unless it is whitelisted. This cannot be undone."
            case .optimize:
                return "Mole runs every maintenance task in the preview. macOS will ask for your password for the tasks that need admin rights."
            case .external:
                let drive = volume.map { " from \($0)" } ?? ""
                return found + "Mole removes .DS_Store, ._ files and .TemporaryItems\(drive). They are deleted, not moved to the Trash."
            default:
                return found + "Mole deletes the build and dependency folders in the preview, except iCloud-synced ones; the next build or install brings them back. They are not moved to the Trash."
            }
        }
    }

    let cli: MoleCLI
    let session: CommandSession
    let kind: Kind

    @Environment(AppModel.self) private var model
    @State private var confirming = false
    @State private var showRaw = false
    @State private var hideEmpty = true
    @State private var showingList: CleanList?
    @State private var volumes: [ExternalVolume] = []
    @State private var showingFolders = false

    private var otherCommandBusy: Bool {
        model.busySession.map { $0 !== session } ?? false
    }

    /// The drive picked on the External Drives screen, if still mounted.
    private var selectedVolume: String? {
        guard let path = model.externalVolume, volumes.contains(where: { $0.path == path }) else { return nil }
        return path
    }

    /// nil when the command cannot run yet (no drive picked).
    private var commandArguments: [String]? {
        guard kind == .external else { return [] }
        return selectedVolume.map { ["--external", $0] }
    }

    var body: some View {
        VStack(spacing: 0) {
            controls
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
            Divider()
            // Fill the detail column so the window never takes its size
            // from whatever the report happens to hold.
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .navigationTitle(kind.title)
        .toolbar {
            ToolbarItem {
                Picker("View", selection: $showRaw) {
                    Text(kind.isList ? "List" : "Report").tag(false)
                    Text("Output").tag(true)
                }
                .pickerStyle(.segmented)
                .disabled(session.lines.isEmpty)
            }
            ToolbarItem {
                Menu {
                    ForEach(kind.terminalItems, id: \.title) { item in
                        Button(item.title) { model.openInTerminal(item.arguments) }
                    }
                } label: {
                    Label("Terminal", systemImage: "terminal")
                }
                .help("Run the interactive parts of mo \(session.command) in Terminal")
            }
        }
        .confirmationDialog(kind.confirmTitle, isPresented: $confirming) {
            Button(kind.confirmButton, role: .destructive) {
                guard let arguments = commandArguments else { return }
                session.start(cli: cli, extraArguments: arguments + (kind == .purge ? ["--yes"] : []), preview: false)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(kind.confirmMessage(preview: lastPreviewAmount, volume: selectedVolume))
        }
        .sheet(isPresented: $showingFolders) {
            ProjectFoldersSheet(session: session)
        }
        .sheet(item: $showingList) { list in
            CleanListView(list: list)
        }
        .onAppear { if kind == .external { refreshVolumes() } }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in
            if kind == .external { refreshVolumes() }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in
            if kind == .external { refreshVolumes() }
        }
    }

    private func refreshVolumes() {
        #if DEBUG
        if let sample = DebugSnapshots.sampleVolumes {
            volumes = sample
            if model.externalVolume == nil { model.externalVolume = sample.first?.path }
            return
        }
        #endif
        volumes = ExternalVolume.mounted()
        if selectedVolume == nil { model.externalVolume = volumes.first?.path }
    }

    /// The amount from the last finished preview, for the confirmation.
    private var lastPreviewAmount: String? {
        guard case .finished(preview: true, _, _) = session.phase else { return nil }
        return amount(listPreview: kind.isList ? listPreview : nil)?.value
    }

    // MARK: Controls

    private var controls: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(kind.summary)
                .foregroundStyle(.secondary)
            ForEach(Array(kind.notes.enumerated()), id: \.offset) { _, note in
                Banner(style: note.0, text: note.1)
            }
            if kind == .external { volumePicker }
            HStack(spacing: 10) {
                Button {
                    guard let arguments = commandArguments else { return }
                    session.start(cli: cli, extraArguments: arguments, preview: true, environment: kind.previewEnvironment)
                } label: {
                    Label("Preview", systemImage: "eye")
                        .frame(minWidth: 90)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut("r", modifiers: .command)
                .disabled(session.isRunning || otherCommandBusy || commandArguments == nil)

                if let terminalRun = kind.terminalRun {
                    Button {
                        model.openInTerminal(terminalRun)
                    } label: {
                        Label(kind.runLabel, systemImage: kind.runIcon)
                            .frame(minWidth: 90)
                    }
                    .controlSize(.large)
                    .disabled(session.isRunning || otherCommandBusy)
                    .help("Opens mo \(terminalRun.joined(separator: " ")) in Terminal, where you choose and confirm")
                } else {
                    Button(role: .destructive) {
                        confirming = true
                    } label: {
                        Label(kind.runLabel, systemImage: kind.runIcon)
                            .frame(minWidth: 90)
                    }
                    .controlSize(.large)
                    .disabled(session.isRunning || otherCommandBusy || commandArguments == nil)
                }

                if kind == .purge {
                    Button {
                        showingFolders = true
                    } label: {
                        Label("Folders…", systemImage: "folder.badge.gearshape")
                    }
                    .controlSize(.large)
                    .help("Choose the folders Mole looks in for projects")
                }

                if session.isRunning {
                    Button {
                        if session.phase == .stopping {
                            session.forceStop()
                        } else {
                            session.stop()
                        }
                    } label: {
                        Label(session.phase == .stopping ? "Force Stop" : "Stop", systemImage: "stop.fill")
                    }
                    .controlSize(.large)
                    .help("Stops after the item Mole is working on, like Ctrl-C")
                }
                Spacer()
                if otherCommandBusy, let busy = model.busyCommand {
                    Text("mo \(busy) is running")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private var volumePicker: some View {
        if volumes.isEmpty {
            Banner(style: .warning, text: "No external drive is connected. Connect a USB or Thunderbolt drive; network shares and internal disks are not supported.")
        } else {
            Picker("Drive", selection: Binding(get: { selectedVolume ?? "" }, set: { model.externalVolume = $0 })) {
                ForEach(volumes) { volume in
                    Text(volume.capacity.map { "\(volume.name) · \(MoleSize.format($0))" } ?? volume.name)
                        .tag(volume.path)
                }
            }
            .frame(maxWidth: 360)
            .disabled(session.isRunning)
        }
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        switch session.phase {
        case .idle:
            ContentUnavailableView(
                "Nothing previewed yet",
                systemImage: kind.emptyIcon,
                description: Text(idleDescription)
            )
        case let .failed(message):
            ErrorView(message: message)
        default:
            if showRaw {
                RawOutputView(lines: session.lines)
            } else if kind.isList {
                listView
            } else {
                reportView
            }
        }
    }

    private var idleDescription: String {
        if kind.terminalRun != nil {
            return "Press Preview to see what mo \(session.command) would find. Nothing changes here; removal runs in Terminal."
        }
        return "Press Preview to see what mo \(session.command) would do. Nothing changes until you confirm."
    }

    private var reportView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                statusHeader(listPreview: nil)
                ForEach(session.report.notes) { note in
                    ReportRowView(row: note)
                }
                Toggle("Hide sections with nothing to do", isOn: $hideEmpty)
                    .toggleStyle(.checkbox)
                    .font(.callout)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 380), spacing: 14, alignment: .top)], spacing: 14) {
                    ForEach(visibleSections) { section in
                        Card(title: section.title, systemImage: "folder") {
                            ForEach(section.rows) { row in
                                ReportRowView(row: row)
                            }
                        }
                    }
                }
                if hideEmpty, hiddenCount > 0 {
                    Text("\(hiddenCount) section\(hiddenCount == 1 ? "" : "s") had nothing to do.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(20)
        }
    }

    private var listPreview: ToolPreview {
        switch kind {
        case .purge: return ToolPreviewParser.purge(session.lines)
        case .installer: return ToolPreviewParser.installer(session.lines)
        default: return ToolPreviewParser.slim(session.lines)
        }
    }

    private var listView: some View {
        let preview = listPreview
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                statusHeader(listPreview: preview)
                ForEach(preview.messages) { message in
                    ReportRowView(row: message)
                }
                if kind == .installer, preview.items.count >= 50 {
                    Banner(style: .info, text: "Mole lists at most 50 installers here. Choose in Terminal to see all of them.")
                }
            }
            .padding(20)
            if !preview.items.isEmpty {
                ToolItemsTable(items: preview.items, kind: kind)
            }
        }
    }

    private var visibleSections: [ReportSection] {
        hideEmpty ? session.report.sections.filter { !$0.isEmptyResult } : session.report.sections
    }

    private var hiddenCount: Int {
        session.report.sections.count - visibleSections.count
    }

    /// The total for the summary card: Mole's own when it prints one,
    /// otherwise the listed items added up.
    private func amount(listPreview: ToolPreview?) -> (label: String, value: String)? {
        if let amount = session.report.headlineAmount { return amount }
        guard let listPreview, !listPreview.items.isEmpty else { return nil }
        let count = listPreview.items.count
        let noun = count == 1 ? kind.itemNoun.one : kind.itemNoun.many
        return ("Potential", "\(MoleSize.format(listPreview.totalBytes)) · \(count) \(noun)")
    }

    @ViewBuilder
    private func statusHeader(listPreview: ToolPreview?) -> some View {
        switch session.phase {
        case let .running(preview):
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(preview ? "Previewing" : kind.runningVerb)
                    .font(.headline)
                if let section = session.currentSection {
                    Text(section).foregroundStyle(.secondary)
                } else if let listPreview, !listPreview.items.isEmpty {
                    Text("\(listPreview.items.count) found").foregroundStyle(.secondary)
                }
                Spacer()
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    Text(Format.duration(from: session.startedAt, to: nil) ?? "")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
        case .stopping:
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Stopping after the current item…").font(.headline)
            }
        case let .finished(preview, status, interrupted):
            SummaryCard(
                report: session.report,
                amount: amount(listPreview: listPreview),
                preview: preview,
                status: status,
                interrupted: interrupted,
                duration: Format.duration(from: session.startedAt, to: session.endedAt),
                onShowList: { path in
                    if let list = CleanList.load(path: path) {
                        showingList = list
                    } else {
                        model.alertMessage = "Could not read \(path)."
                    }
                }
            )
        default:
            EmptyView()
        }
    }
}

/// The items of a purge, installer or slim preview, largest first.
private struct ToolItemsTable: View {
    let items: [ToolPreview.Item]
    let kind: RunCommandView.Kind

    @State private var sortOrder = [KeyPathComparator(\ToolPreview.Item.sortBytes, order: .reverse)]
    @State private var selection = Set<ToolPreview.Item.ID>()

    var body: some View {
        // A column inside `if` needs macOS 14.4, so Slim, which has no
        // folder to show, gets its own table.
        Group {
            if kind == .slim {
                Table(sorted, selection: $selection, sortOrder: $sortOrder) {
                    TableColumn(nameTitle, value: \.name) { nameCell($0) }
                    TableColumn("Size", value: \.sortBytes) { sizeCell($0) }
                        .width(min: 70, ideal: 90, max: 120)
                }
            } else {
                Table(sorted, selection: $selection, sortOrder: $sortOrder) {
                    TableColumn(nameTitle, value: \.name) { nameCell($0) }
                    TableColumn("Size", value: \.sortBytes) { sizeCell($0) }
                        .width(min: 70, ideal: 90, max: 120)
                    TableColumn(kind == .purge ? "Note" : "Where") { item in
                        Text(item.tag ?? "")
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .width(min: 60, ideal: 120, max: 220)
                }
            }
        }
        .contextMenu(forSelectionType: ToolPreview.Item.ID.self) { ids in
            if kind == .purge, !ids.isEmpty {
                Button("Show in Finder") { reveal(ids) }
            }
            if !ids.isEmpty {
                Button("Copy") { Finder.copy(names(ids).joined(separator: "\n")) }
            }
        }
    }

    private func nameCell(_ item: ToolPreview.Item) -> some View {
        Text(item.name)
            .lineLimit(1)
            .truncationMode(.middle)
            .help(item.name)
    }

    private func sizeCell(_ item: ToolPreview.Item) -> some View {
        Text(item.size ?? "—")
            .monospacedDigit()
            .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var nameTitle: String {
        switch kind {
        case .purge: return "Folder"
        case .slim: return "App"
        default: return "File"
        }
    }

    private var sorted: [ToolPreview.Item] {
        items.sorted(using: sortOrder)
    }

    private func names(_ ids: Set<ToolPreview.Item.ID>) -> [String] {
        sorted.filter { ids.contains($0.id) }.map(\.name)
    }

    private func reveal(_ ids: Set<ToolPreview.Item.ID>) {
        let urls = names(ids).map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }
}

private struct SummaryCard: View {
    let report: Report
    let amount: (label: String, value: String)?
    let preview: Bool
    let status: Int32
    let interrupted: Bool
    let duration: String?
    let onShowList: (String) -> Void

    var body: some View {
        Card {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: icon)
                    .font(.system(size: 30))
                    .foregroundStyle(tint)
                VStack(alignment: .leading, spacing: 6) {
                    Text(headline).font(.title3.weight(.semibold))
                    if let amount {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(amount.label == "Removed" ? "Removed" : "Can free")
                                .foregroundStyle(.secondary)
                            Text(amount.value)
                                .font(.system(size: 24, weight: .bold))
                                .monospacedDigit()
                        }
                    }
                    ForEach(extraLines, id: \.self) { line in
                        Text(line).foregroundStyle(.secondary)
                    }
                    if !interrupted, status != 0 {
                        Text("mo exited with code \(status). Check the Output tab for details.")
                            .font(.callout)
                            .foregroundStyle(.orange)
                    }
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 8) {
                    if let duration {
                        Text(duration).monospacedDigit().foregroundStyle(.secondary)
                    }
                    if let path = report.detailedListPath {
                        Button("Show Files…") { onShowList(path) }
                    }
                }
            }
        }
    }

    private static func isAmountLine(_ line: String) -> Bool {
        Report.amountPrefixes.contains { line.hasPrefix($0.prefix) }
    }

    private var headline: String {
        if interrupted { return preview ? "Preview stopped" : "Stopped" }
        // Mole's own first summary line, e.g. "Dry run complete - no changes made".
        if let first = report.summary.first, !Self.isAmountLine(first) {
            return first
        }
        return preview ? "Preview complete, nothing changed" : "Done"
    }

    private var extraLines: [String] {
        report.summary.filter { line in
            line != headline
                && !Self.isAmountLine(line)
                && !line.hasPrefix("Detailed file list:")
                && !line.hasPrefix("Run without --dry-run")
        }
    }

    private var icon: String {
        if interrupted { return "stop.circle.fill" }
        if status != 0 { return "exclamationmark.circle.fill" }
        return preview ? "eye.circle.fill" : "checkmark.circle.fill"
    }

    private var tint: Color {
        if interrupted || status != 0 { return .orange }
        return preview ? .blue : .green
    }
}

struct ReportRowView: View {
    let row: ReportRow

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(row.label)
                    Spacer(minLength: 8)
                    if let detail = row.detail {
                        Text(detail)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                    }
                }
                ForEach(Array(row.extra.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .font(.callout)
        .textSelection(.enabled)
    }

    private var symbol: String {
        switch row.kind {
        case .pending: return "circle"
        case .success: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.circle"
        case .review: return "eye.circle"
        case .error: return "xmark.octagon.fill"
        case .skipped: return "minus.circle"
        case .info: return "info.circle"
        }
    }

    private var tint: Color {
        switch row.kind {
        case .pending: return .blue
        case .success: return .green
        case .warning: return .orange
        case .review: return .purple
        case .error: return .red
        case .skipped: return .secondary
        case .info: return .secondary
        }
    }
}

/// The exact text mo printed, for anything the report view does not show.
struct RawOutputView: View {
    let lines: [String]

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView([.vertical, .horizontal]) {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                        Text(line.isEmpty ? " " : line)
                            .font(.system(.callout, design: .monospaced))
                            .id(index)
                    }
                }
                .textSelection(.enabled)
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: lines.count) { _, count in
                proxy.scrollTo(count - 1, anchor: .bottom)
            }
            .onAppear {
                proxy.scrollTo(lines.count - 1, anchor: .bottom)
            }
        }
    }
}
