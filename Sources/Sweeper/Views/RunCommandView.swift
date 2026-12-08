import SwiftUI

/// Preview-then-run screen shared by Clean and Optimize.
struct RunCommandView: View {
    enum Kind {
        case clean, optimize

        var title: String { self == .clean ? "Clean" : "Optimize" }

        var summary: String {
            switch self {
            case .clean:
                return "Removes caches, logs, leftovers of uninstalled apps and other rebuildable files. Preview first: it lists everything Mole would remove without touching anything."
            case .optimize:
                return "Runs bounded maintenance: refreshes Finder, DNS and network caches, repairs broken preferences, tidies Spotlight and old system databases. Preview first to see what would change."
            }
        }

        var runLabel: String { self == .clean ? "Clean…" : "Optimize…" }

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
            }
        }

        var confirmTitle: String { self == .clean ? "Clean your Mac now?" : "Run maintenance now?" }

        func confirmMessage(preview: String?) -> String {
            switch self {
            case .clean:
                let found = preview.map { "The last preview found \($0). " } ?? "You have not previewed yet. "
                return found + "Mole removes the caches, logs and leftovers it finds; apps rebuild what they need. The Trash is emptied unless it is whitelisted. This cannot be undone."
            case .optimize:
                return "Mole runs every maintenance task in the preview. macOS will ask for your password for the tasks that need admin rights."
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

    private var otherCommandBusy: Bool {
        if let busy = model.busyCommand { return busy != session.command }
        return false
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
                    Text("Report").tag(false)
                    Text("Output").tag(true)
                }
                .pickerStyle(.segmented)
                .disabled(session.lines.isEmpty)
            }
            ToolbarItem {
                Menu {
                    if kind == .clean {
                        Button("Full Clean with System Caches in Terminal") { model.openInTerminal(["clean"]) }
                    } else {
                        Button("Optimize in Terminal") { model.openInTerminal(["optimize"]) }
                    }
                    Button("Edit Whitelist in Terminal") { model.openInTerminal([session.command, "--whitelist"]) }
                } label: {
                    Label("Terminal", systemImage: "terminal")
                }
                .help("Run the interactive parts of mo \(session.command) in Terminal")
            }
        }
        .confirmationDialog(kind.confirmTitle, isPresented: $confirming) {
            Button(kind == .clean ? "Clean" : "Optimize", role: .destructive) {
                session.start(cli: cli, extraArguments: [], preview: false)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(kind.confirmMessage(preview: lastPreviewAmount))
        }
        .sheet(item: $showingList) { list in
            CleanListView(list: list)
        }
    }

    /// The amount from the last finished preview, for the confirmation.
    private var lastPreviewAmount: String? {
        guard case .finished(preview: true, _, _) = session.phase else { return nil }
        return session.report.headlineAmount?.value
    }

    // MARK: Controls

    private var controls: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(kind.summary)
                .foregroundStyle(.secondary)
            ForEach(Array(kind.notes.enumerated()), id: \.offset) { _, note in
                Banner(style: note.0, text: note.1)
            }
            HStack(spacing: 10) {
                Button {
                    session.start(cli: cli, extraArguments: [], preview: true)
                } label: {
                    Label("Preview", systemImage: "eye")
                        .frame(minWidth: 90)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut("r", modifiers: .command)
                .disabled(session.isRunning || otherCommandBusy)

                Button(role: .destructive) {
                    confirming = true
                } label: {
                    Label(kind.runLabel, systemImage: kind == .clean ? "trash" : "bolt")
                        .frame(minWidth: 90)
                }
                .controlSize(.large)
                .disabled(session.isRunning || otherCommandBusy)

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

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        switch session.phase {
        case .idle:
            ContentUnavailableView(
                "Nothing previewed yet",
                systemImage: kind == .clean ? "sparkles" : "wrench.and.screwdriver",
                description: Text("Press Preview to see what mo \(session.command) would do. Nothing changes until you confirm \(kind.title).")
            )
        case let .failed(message):
            ErrorView(message: message)
        default:
            if showRaw {
                RawOutputView(lines: session.lines)
            } else {
                reportView
            }
        }
    }

    private var reportView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                statusHeader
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

    private var visibleSections: [ReportSection] {
        hideEmpty ? session.report.sections.filter { !$0.isEmptyResult } : session.report.sections
    }

    private var hiddenCount: Int {
        session.report.sections.count - visibleSections.count
    }

    @ViewBuilder
    private var statusHeader: some View {
        switch session.phase {
        case let .running(preview):
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(preview ? "Previewing" : (kind == .clean ? "Cleaning" : "Optimizing"))
                    .font(.headline)
                if let section = session.currentSection {
                    Text(section).foregroundStyle(.secondary)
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

private struct SummaryCard: View {
    let report: Report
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
                    if let amount = report.headlineAmount {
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

    private var headline: String {
        if interrupted { return preview ? "Preview stopped" : "Stopped" }
        // Mole's own first summary line, e.g. "Dry run complete - no changes made".
        if let first = report.summary.first, !first.hasPrefix("Potential"), !first.hasPrefix("Removed") {
            return first
        }
        return preview ? "Preview complete, nothing changed" : "Done"
    }

    private var extraLines: [String] {
        report.summary.filter { line in
            line != headline
                && !line.hasPrefix("Potential space:")
                && !line.hasPrefix("Removed:")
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
