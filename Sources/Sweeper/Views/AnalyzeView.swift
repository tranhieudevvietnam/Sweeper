import AppKit
import SwiftUI

/// Disk explorer on `mo analyze --json`. Read-only: it shows where space
/// goes and opens Finder; removing anything stays with Mole's own commands.
struct AnalyzeView: View {
    let cli: MoleCLI
    @Environment(AppModel.self) private var model
    @State private var tab = 0
    @State private var selection: String?

    private var analyze: AnalyzeModel { model.analyze }

    var body: some View {
        VStack(spacing: 0) {
            pathBar
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            Divider()
            content
        }
        .navigationTitle("Analyze")
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button {
                    analyze.goBack(cli: cli)
                } label: {
                    Label("Back", systemImage: "chevron.left")
                }
                .disabled(analyze.backStack.isEmpty)
                .keyboardShortcut("[", modifiers: .command)

                Button {
                    analyze.goUp(cli: cli)
                } label: {
                    Label("Enclosing Folder", systemImage: "arrow.up")
                }
                .disabled(analyze.path == nil || analyze.path == "/")
                .keyboardShortcut(.upArrow, modifiers: .command)
            }
            ToolbarItemGroup {
                Button {
                    analyze.open(nil, cli: cli)
                } label: {
                    Label("Overview", systemImage: "macbook")
                }
                .help("Machine-wide overview")
                Button {
                    analyze.open(NSHomeDirectory(), cli: cli)
                } label: {
                    Label("Home", systemImage: "house")
                }
                Button {
                    chooseFolder()
                } label: {
                    Label("Choose Folder", systemImage: "folder.badge.questionmark")
                }
                if analyze.isScanning {
                    Button {
                        analyze.cancel()
                    } label: {
                        Label("Stop", systemImage: "stop.fill")
                    }
                } else {
                    Button {
                        analyze.rescan(cli: cli)
                    } label: {
                        Label("Rescan", systemImage: "arrow.clockwise")
                    }
                    .disabled(!analyze.hasLoaded)
                }
            }
        }
    }

    // MARK: Path bar

    private var pathBar: some View {
        HStack(spacing: 10) {
            Image(systemName: analyze.path == nil ? "macbook" : "folder")
                .foregroundStyle(.secondary)
            Text(analyze.path.map(Format.shortPath) ?? "Overview of this Mac")
                .font(.headline)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            if let result = analyze.result {
                if result.scanStatus == "partial" {
                    Label("Partial", systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .help("Some folders could not be read completely, often because of privacy protection. Sizes may be lower than the real total.")
                }
                Text(Format.bytes(result.totalSize))
                    .font(.headline)
                    .monospacedDigit()
                if let files = result.totalFiles, files > 0 {
                    Text("\(Format.number(files)) files")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            Picker("", selection: $tab) {
                Text("Contents").tag(0)
                Text("Large Files").tag(1)
            }
            .pickerStyle(.segmented)
            .fixedSize()
            .disabled(analyze.result?.largeFiles?.isEmpty ?? true)
        }
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        if analyze.isScanning {
            VStack(spacing: 12) {
                ProgressView()
                Text("Scanning \(analyze.scanningPath.map(Format.shortPath) ?? "this Mac")…")
                    .font(.headline)
                Text(analyze.scanningPath == nil
                    ? "The overview reads every major folder and usually takes under a minute."
                    : "Large folders can take a while.")
                    .foregroundStyle(.secondary)
                Button("Stop") { analyze.cancel() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let error = analyze.error {
            ErrorView(message: error) { analyze.rescan(cli: cli) }
        } else if let result = analyze.result {
            if tab == 1, let large = result.largeFiles, !large.isEmpty {
                largeFilesTable(large)
            } else {
                entriesTable(result)
            }
        } else {
            ContentUnavailableView {
                Label("See what takes up space", systemImage: "chart.pie")
            } description: {
                Text("Start with an overview of this Mac, or pick a folder. Double-click a folder to look inside.")
            } actions: {
                HStack {
                    Button("Scan Overview") { analyze.open(nil, cli: cli) }
                        .buttonStyle(.borderedProminent)
                    Button("Scan Home Folder") { analyze.open(NSHomeDirectory(), cli: cli) }
                    Button("Choose Folder…") { chooseFolder() }
                }
            }
        }
    }

    private func entriesTable(_ result: AnalyzeResult) -> some View {
        let entries = (result.entries ?? []).sorted { ($0.size ?? 0) > ($1.size ?? 0) }
        let largest = entries.first?.size ?? 1
        return Table(entries, selection: $selection) {
            TableColumn("Name") { entry in
                HStack(spacing: 6) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: entry.path))
                        .resizable()
                        .frame(width: 18, height: 18)
                    Text(entry.name).lineLimit(1)
                    if entry.cleanable == true {
                        Tag(text: "Cleanable", tint: .green)
                    } else if entry.insight == true {
                        Tag(text: "Insight", tint: .purple)
                    }
                    if entry.scanStatus == "partial" {
                        Image(systemName: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                            .help("Not every item here could be read")
                    }
                }
                .help(entry.path)
            }
            .width(min: 220, ideal: 360)
            TableColumn("Size") { entry in
                HStack(spacing: 8) {
                    UsageBar(fraction: largest > 0 ? (entry.size ?? 0) / largest : 0, tint: .accentColor)
                        .frame(width: 120)
                    Text(Format.bytes(entry.size))
                        .monospacedDigit()
                        .frame(minWidth: 70, alignment: .trailing)
                }
            }
            .width(min: 200, ideal: 220)
            TableColumn("Last opened") { entry in
                Text(lastAccess(entry.lastAccess))
                    .foregroundStyle(.secondary)
            }
            .width(min: 90, ideal: 120)
        }
        .contextMenu(forSelectionType: String.self) { paths in
            if let path = paths.first, let entry = entries.first(where: { $0.path == path }) {
                if entry.isDir == true {
                    Button("Look Inside") { analyze.open(entry.path, cli: cli) }
                }
                Button("Reveal in Finder") { Finder.reveal(entry.path) }
                Button("Copy Path") { Finder.copy(entry.path) }
            }
        } primaryAction: { paths in
            guard let path = paths.first, let entry = entries.first(where: { $0.path == path }) else { return }
            if entry.isDir == true {
                analyze.open(entry.path, cli: cli)
            } else {
                Finder.reveal(entry.path)
            }
        }
    }

    private func largeFilesTable(_ files: [AnalyzeResult.LargeFile]) -> some View {
        Table(files.sorted { ($0.size ?? 0) > ($1.size ?? 0) }, selection: $selection) {
            TableColumn("Name") { file in
                HStack(spacing: 6) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: file.path))
                        .resizable()
                        .frame(width: 18, height: 18)
                    Text(file.name).lineLimit(1)
                }
            }
            .width(min: 200, ideal: 280)
            TableColumn("Location") { file in
                Text(Format.shortPath((file.path as NSString).deletingLastPathComponent))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(file.path)
            }
            TableColumn("Size") { file in
                Text(Format.bytes(file.size)).monospacedDigit()
            }
            .width(min: 80, ideal: 100)
        }
        .contextMenu(forSelectionType: String.self) { paths in
            if let path = paths.first {
                Button("Reveal in Finder") { Finder.reveal(path) }
                Button("Copy Path") { Finder.copy(path) }
            }
        } primaryAction: { paths in
            if let path = paths.first { Finder.reveal(path) }
        }
    }

    private func lastAccess(_ value: String?) -> String {
        guard let value else { return "" }
        let formatter = ISO8601DateFormatter()
        guard let date = formatter.date(from: value) else { return value }
        return date.formatted(.relative(presentation: .named))
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: analyze.path ?? NSHomeDirectory())
        panel.prompt = "Scan"
        if panel.runModal() == .OK, let url = panel.url {
            analyze.open(url.path, cli: cli)
        }
    }
}

private struct Tag: View {
    let text: String
    let tint: Color

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(tint.opacity(0.15), in: Capsule())
            .foregroundStyle(tint)
    }
}
