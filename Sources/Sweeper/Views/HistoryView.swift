import SwiftUI

/// What Mole changed and when, from `mo history --json`.
struct HistoryView: View {
    let cli: MoleCLI
    @Environment(AppModel.self) private var model
    @State private var tab = 0
    @State private var query = ""

    private var history: HistoryModel { model.history }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("", selection: $tab) {
                    Text("Sessions").tag(0)
                    Text("Removed Items").tag(1)
                }
                .pickerStyle(.segmented)
                .fixedSize()
                Spacer()
                if tab == 1 {
                    TextField("Filter paths", text: $query)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 220)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            Divider()
            content
            if let logs = history.response?.logs {
                Divider()
                HStack(spacing: 16) {
                    if let operations = logs.operations {
                        Button("Reveal operations.log") { Finder.reveal(operations) }
                            .buttonStyle(.link)
                    }
                    if let deletions = logs.deletions {
                        Button("Reveal deletions.log") { Finder.reveal(deletions) }
                            .buttonStyle(.link)
                    }
                    Spacer()
                    Text("Latest \(history.limit) entries")
                        .foregroundStyle(.secondary)
                }
                .font(.callout)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
        }
        .navigationTitle("History")
        .toolbar {
            ToolbarItem {
                Button {
                    Task { await history.load(cli: cli) }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .disabled(history.isLoading)
            }
        }
        .task(id: cli) { await history.load(cli: cli) }
        .onChange(of: model.busyCommand) { _, busy in
            // A clean or optimize just finished: show its session.
            if busy == nil { Task { await history.load(cli: cli) } }
        }
    }

    @ViewBuilder
    private var content: some View {
        if let response = history.response {
            if tab == 0 {
                sessionsTable(response.sessions ?? [])
            } else {
                deletionsTable(response.deletions ?? [])
            }
        } else if let error = history.error {
            ErrorView(message: error) { Task { await history.load(cli: cli) } }
        } else {
            ProgressView("Reading history…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func sessionsTable(_ sessions: [HistoryResponse.Session]) -> some View {
        Table(sessions) {
            TableColumn("Command") { session in
                let (base, preview) = Self.split(session.command)
                Label {
                    HStack(spacing: 4) {
                        Text(base)
                        if preview {
                            Text("· preview").foregroundStyle(.secondary)
                        }
                    }
                } icon: {
                    Image(systemName: symbol(for: base))
                }
            }
            .width(min: 110, ideal: 130)
            TableColumn("Started") { session in
                Text(session.startedAt ?? "").monospacedDigit()
            }
            .width(min: 140, ideal: 160)
            TableColumn("Items") { session in
                Text(session.items.map(String.init) ?? "").monospacedDigit()
            }
            .width(min: 50, ideal: 60)
            TableColumn("Size") { session in
                Text(session.size ?? "").monospacedDigit()
            }
            .width(min: 70, ideal: 80)
            TableColumn("Actions") { session in
                HStack {
                    Text(session.actionSummary).foregroundStyle(.secondary)
                    if let failed = session.failedTasks, failed > 0 {
                        Text("\(failed) failed").foregroundStyle(.red)
                    }
                }
            }
        }
        .overlay {
            if sessions.isEmpty {
                ContentUnavailableView("No sessions yet", systemImage: "clock",
                                       description: Text("Mole records every clean, optimize and uninstall run here."))
            }
        }
    }

    private func deletionsTable(_ deletions: [HistoryResponse.Deletion]) -> some View {
        let rows = query.isEmpty ? deletions : deletions.filter { ($0.path ?? "").localizedCaseInsensitiveContains(query) }
        return Table(rows) {
            TableColumn("Time") { item in
                Text(time(item.timestamp)).monospacedDigit()
            }
            .width(min: 130, ideal: 150)
            TableColumn("How") { item in
                Text(item.mode == "trash" ? "Moved to Trash" : (item.mode ?? "").capitalized)
                    .foregroundStyle(item.mode == "trash" ? .blue : .primary)
            }
            .width(min: 90, ideal: 110)
            TableColumn("Result") { item in
                Text(item.status ?? "")
                    .foregroundStyle(item.status == "ok" ? Color.green : Color.orange)
            }
            .width(min: 50, ideal: 60)
            TableColumn("Size") { item in
                Text(item.sizeKb.map { Format.bytes($0 * 1024) } ?? "").monospacedDigit()
            }
            .width(min: 70, ideal: 80)
            TableColumn("Path") { item in
                Text(Format.shortPath(item.path ?? ""))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(item.path ?? "")
                    .contextMenu {
                        if let path = item.path {
                            Button("Reveal in Finder") { Finder.reveal(path) }
                            Button("Copy Path") { Finder.copy(path) }
                        }
                    }
            }
        }
        .overlay {
            if rows.isEmpty {
                ContentUnavailableView("Nothing removed yet", systemImage: "trash.slash")
            }
        }
    }

    /// Mole names a dry-run session `<command>-dry-run`.
    private static func split(_ command: String?) -> (String, Bool) {
        let name = command ?? "?"
        if name.hasSuffix("-dry-run") {
            return (String(name.dropLast("-dry-run".count)), true)
        }
        return (name, false)
    }

    private func symbol(for command: String) -> String {
        switch command {
        case "clean": return "sparkles"
        case "optimize": return "wrench.and.screwdriver"
        case "uninstall": return "xmark.bin"
        case "purge": return "folder.badge.minus"
        case "analyze": return "chart.pie"
        default: return "terminal"
        }
    }

    private func time(_ value: String?) -> String {
        guard let value else { return "" }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        if let date = formatter.date(from: value) ?? Self.compactOffset(value) {
            return date.formatted(date: .abbreviated, time: .shortened)
        }
        return value
    }

    /// deletions.log writes `+0700` rather than `+07:00`.
    private static func compactOffset(_ value: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ssZ"
        return formatter.date(from: value)
    }
}
