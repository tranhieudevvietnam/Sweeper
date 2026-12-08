import Foundation

/// Sizes as Mole's text commands print them: `bytes_to_human`, which counts
/// in thousands ("4.7MB", "1.23GB", "303KB", "0B").
enum MoleSize {
    /// A size anywhere in a line.
    static let pattern = #"\d+(?:\.\d+)?(?:TB|GB|MB|KB|B)"#

    static func bytes(_ text: String) -> Int64? {
        let text = text.trimmingCharacters(in: .whitespaces)
        for (unit, factor) in [("TB", 1e12), ("GB", 1e9), ("MB", 1e6), ("KB", 1e3), ("B", 1.0)] where text.hasSuffix(unit) {
            guard let value = Double(text.dropLast(unit.count)), value >= 0 else { return nil }
            return Int64(value * factor)
        }
        return nil
    }

    /// The same text `bytes_to_human` prints for a total Sweeper adds up.
    static func format(_ bytes: Int64) -> String {
        if bytes >= 1_000_000_000 {
            let scaled = (bytes * 100 + 500_000_000) / 1_000_000_000
            return String(format: "%lld.%02lldGB", scaled / 100, scaled % 100)
        }
        if bytes >= 1_000_000 {
            let scaled = (bytes * 10 + 500_000) / 1_000_000
            return String(format: "%lld.%lldMB", scaled / 10, scaled % 10)
        }
        if bytes >= 1000 { return "\((bytes + 500) / 1000)KB" }
        return "\(bytes)B"
    }
}

// MARK: - Apps (`mo uninstall --list`)

/// One row of `mo uninstall --list`, which prints JSON when its output is
/// not a terminal.
struct InstalledApp: Decodable, Identifiable, Hashable {
    let name: String
    let bundleId: String?
    /// "App", or "Homebrew" when a cask owns the app.
    let source: String?
    /// The word `mo uninstall` takes for this app: the cask token or the name.
    let uninstallName: String
    let path: String
    /// Mole's size text: "968.3MB", "N/A", "N/A (Steam-managed)" or "--".
    let size: String?
    /// Mole lists the apps used longest ago first; 0 is the first row.
    var usageRank = 0

    var id: String { path }
    var isHomebrew: Bool { source == "Homebrew" }
    var bytes: Int64? { size.flatMap(MoleSize.bytes) }
    /// For sorting: an unknown size sorts as the smallest.
    var sortBytes: Int64 { bytes ?? -1 }

    private enum CodingKeys: String, CodingKey {
        case name, bundleId, source, uninstallName, path, size
    }

    static func decodeList(_ data: Data) throws -> [InstalledApp] {
        // Mole escapes only quotes and backslashes; any other control byte
        // in a name would make the JSON invalid. Between rows only line
        // breaks appear, so the rest can become spaces.
        let cleaned = Data(data.map { $0 < 0x20 && $0 != 0x0A ? 0x20 : $0 })
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        var apps = try decoder.decode([InstalledApp].self, from: cleaned)
        for index in apps.indices { apps[index].usageRank = index }
        return apps
    }
}

/// What `mo uninstall --dry-run <name…>` prints: per app the files it would
/// move to the Trash, files only listed for review, and the personal data
/// it keeps. Without a terminal Mole prints no total, so Sweeper adds the
/// apps' sizes.
struct UninstallPlan: Equatable {
    struct App: Identifiable, Equatable {
        let id: Int
        var name: String
        var isHomebrew: Bool
        var size: String
        var rows: [Row] = []
    }

    struct Row: Identifiable, Equatable {
        enum Kind: Equatable {
            /// Moved to the Trash.
            case remove
            /// Listed only; Mole never removes it.
            case review
            /// Mole's note about this app, such as leftovers it keeps.
            case note
        }

        let id: Int
        var kind: Kind
        var text: String
        var size: String?
    }

    var apps: [App] = []
    var personalDataRemoved: [Row] = []
    var personalDataKept: [String] = []
    /// Lines Mole printed about the request itself: names it could not
    /// match, apps it will not remove, errors.
    var messages: [String] = []
    var isComplete = false

    var totalBytes: Int64? {
        let sizes = apps.compactMap { MoleSize.bytes($0.size) }
        return sizes.isEmpty ? nil : sizes.reduce(0, +)
    }
}

enum UninstallPlanParser {
    private enum Part { case intro, files, personalRemoved, personalKept }

    private static let header = try! NSRegularExpression(pattern: #"^◎ (.+?)( \[Brew\])? , (.+)$"#)
    private static let pathRow = try! NSRegularExpression(pattern: #"^\s+✓ (.+?)(?: , (\S+))?$"#)

    static func parse(_ lines: [String]) -> UninstallPlan {
        var plan = UninstallPlan()
        var part = Part.intro
        var nextID = 0
        func makeID() -> Int {
            nextID += 1
            return nextID
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            let indented = line.first == " "

            switch trimmed {
            case "Files to be removed:":
                part = .files
                continue
            case "Personal data to remove:":
                part = .personalRemoved
                continue
            case "Personal data kept:":
                part = .personalKept
                continue
            case "D choose personal data":
                continue
            default:
                break
            }
            if trimmed.hasPrefix("○ DRY RUN MODE") || trimmed.hasPrefix("◎ Matched ") { continue }
            if trimmed.hasPrefix("Dry run complete") {
                plan.isComplete = true
                continue
            }
            // The numbered list of matched apps repeats what the plan shows.
            if part == .intro, trimmed.range(of: #"^\d+\. .+\|  Last: "#, options: .regularExpression) != nil { continue }

            switch part {
            case .files where !indented:
                if let match = groups(header, trimmed) {
                    plan.apps.append(UninstallPlan.App(id: makeID(), name: match[0] ?? trimmed,
                                                       isHomebrew: match[1] != nil, size: match[2] ?? ""))
                } else {
                    plan.messages.append(trimmed)
                }
            case .files:
                guard !plan.apps.isEmpty else {
                    plan.messages.append(trimmed)
                    continue
                }
                plan.apps[plan.apps.count - 1].rows.append(row(line, trimmed: trimmed, id: makeID()))
            case .personalRemoved where indented:
                plan.personalDataRemoved.append(row(line, trimmed: trimmed, id: makeID()))
            case .personalKept where indented:
                plan.personalDataKept.append(trimmed.hasPrefix("⊙ ") ? String(trimmed.dropFirst(2)) : trimmed)
            default:
                plan.messages.append(trimmed)
            }
        }
        return plan
    }

    private static func row(_ line: String, trimmed: String, id: Int) -> UninstallPlan.Row {
        if let match = groups(pathRow, line) {
            return UninstallPlan.Row(id: id, kind: .remove, text: match[0] ?? trimmed, size: match[1])
        }
        if trimmed.hasPrefix("◎ Review only: ") {
            return UninstallPlan.Row(id: id, kind: .review, text: String(trimmed.dropFirst("◎ Review only: ".count)))
        }
        let text = trimmed.hasPrefix("◎ ") ? String(trimmed.dropFirst(2)) : trimmed
        return UninstallPlan.Row(id: id, kind: .note, text: text)
    }
}

// MARK: - Purge, installer and slim previews

/// A preview whose result is a list: project build folders (`mo purge`),
/// installer files (`mo installer`) or apps with Intel code (`mo slim`).
struct ToolPreview: Equatable {
    struct Item: Identifiable, Equatable {
        let id: Int
        var name: String
        var size: String?
        /// Where it is or what it is: the installer's folder, "iCloud" for a
        /// cloud-synced project folder.
        var tag: String?

        var bytes: Int64? { size.flatMap(MoleSize.bytes) }
        var sortBytes: Int64 { bytes ?? -1 }
    }

    var items: [Item] = []
    /// Mole's own lines that are not items: skipped paths, "nothing to do".
    var messages: [ReportRow] = []
    /// Mole's total when it prints one ("2 apps, 258.4MB of Intel code").
    var totalLine: String?

    var totalBytes: Int64 { items.compactMap(\.bytes).reduce(0, +) }
}

enum ToolPreviewParser {
    private static let purgeItem = try! NSRegularExpression(pattern: #"^✓ \[DRY RUN\] (\[cloud\] )?(.+), (\S+)$"#)
    private static let installerItem = try! NSRegularExpression(
        pattern: #"^(?:➤|\s)\s\S\s(.+?)\s+("# + MoleSize.pattern + #")\s\|\s*(.*?)\s*$"#
    )
    private static let slimItem = try! NSRegularExpression(pattern: #"^  (\S.*?)\s+("# + MoleSize.pattern + #")$"#)
    private static let slimTotal = try! NSRegularExpression(pattern: #"^\d+ apps?, .+ of Intel code$"#)

    /// `mo purge --dry-run`: one `✓ [DRY RUN] path, size` line per build or
    /// dependency folder it would remove. A real run (`--yes`) without a
    /// terminal prints only the summary.
    static func purge(_ lines: [String]) -> ToolPreview {
        var preview = ToolPreview()
        var inSummary = false
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            if trimmed.hasPrefix("=====") {
                inSummary.toggle()
                continue
            }
            if inSummary || trimmed.hasPrefix("○ DRY RUN MODE") || trimmed == "Purge Project Artifacts" { continue }
            if let match = groups(purgeItem, trimmed) {
                preview.items.append(ToolPreview.Item(id: preview.items.count + 1, name: match[1] ?? trimmed,
                                                      size: match[2], tag: match[0] == nil ? nil : "Cloud"))
                continue
            }
            preview.messages.append(ReportParser.row(trimmed, id: 1000 + preview.messages.count))
        }
        return preview
    }

    /// `mo installer --dry-run`: without a terminal Mole draws one page of
    /// its selection menu, `➤ ○ name  size | folder` per file, and stops.
    static func installer(_ lines: [String]) -> ToolPreview {
        var preview = ToolPreview()
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("○ DRY RUN MODE") || trimmed.hasPrefix("Select Installers")
                || trimmed.hasPrefix("↑↓") { continue }
            if let match = groups(installerItem, line) {
                preview.items.append(ToolPreview.Item(id: preview.items.count + 1, name: match[0] ?? trimmed,
                                                      size: match[1], tag: match[2].flatMap { $0.isEmpty ? nil : $0 }))
                continue
            }
            // Mole prints "No installer files to clean" twice.
            if preview.messages.contains(where: { $0.label == ReportParser.row(trimmed, id: 0).label }) { continue }
            preview.messages.append(ReportParser.row(trimmed, id: 1000 + preview.messages.count))
        }
        return preview
    }

    /// `mo slim --dry-run`: `  App name   232.8MB` per app with Intel code,
    /// then "N apps, X of Intel code".
    static func slim(_ lines: [String]) -> ToolPreview {
        var preview = ToolPreview()
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("○ DRY RUN MODE") { continue }
            if groups(slimTotal, trimmed) != nil {
                preview.totalLine = trimmed
                continue
            }
            if let match = groups(slimItem, line) {
                preview.items.append(ToolPreview.Item(id: preview.items.count + 1, name: match[0] ?? trimmed, size: match[1]))
                continue
            }
            preview.messages.append(ReportParser.row(trimmed, id: 1000 + preview.messages.count))
        }
        return preview
    }
}

/// The capture groups of the first match of `regex` in `text`, nil for a
/// group that did not take part; nil when nothing matched.
private func groups(_ regex: NSRegularExpression, _ text: String) -> [String?]? {
    let range = NSRange(text.startIndex..., in: text)
    guard let match = regex.firstMatch(in: text, range: range) else { return nil }
    return (1 ..< match.numberOfRanges).map { index in
        Range(match.range(at: index), in: text).map { String(text[$0]) }
    }
}

// MARK: - Touch ID (`mo touchid status`)

enum TouchIDState: Equatable {
    case unknown
    case enabled
    case disabled
    case failed(String)

    static func parse(_ output: String) -> TouchIDState {
        if output.contains("Touch ID is enabled for sudo") { return .enabled }
        if output.contains("Touch ID is not configured for sudo") { return .disabled }
        let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return .failed(text.isEmpty ? "mo touchid printed nothing." : text)
    }
}

// MARK: - External drives (`mo clean --external`)

/// A drive mounted directly under /Volumes that is neither internal nor a
/// network share: what `mo clean --external` accepts. Mole checks again
/// with diskutil before it touches anything.
struct ExternalVolume: Identifiable, Hashable {
    let path: String
    let name: String
    let capacity: Int64?

    var id: String { path }

    static func mounted() -> [ExternalVolume] {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeIsInternalKey, .volumeIsLocalKey,
                                      .volumeTotalCapacityKey, .isSymbolicLinkKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        return urls.compactMap { url in
            guard url.deletingLastPathComponent().path == "/Volumes",
                  let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.volumeIsLocal == true, values.volumeIsInternal == false,
                  values.isSymbolicLink != true else { return nil }
            return ExternalVolume(path: url.path, name: values.volumeName ?? url.lastPathComponent,
                                  capacity: values.volumeTotalCapacity.map(Int64.init))
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
