import Foundation

/// The plain-text report `mo clean` and `mo optimize` print, turned into
/// sections and rows. The raw lines stay available, so anything the parser
/// does not recognise is still visible in the log view.
struct Report: Equatable {
    var notes: [ReportRow] = []
    var sections: [ReportSection] = []
    var summary: [String] = []

    /// The summary lines that carry the amount, and whether it was removed
    /// or only could be: clean and optimize print "Potential space: 16.20GB
    /// · 209 items" or "Removed: 3.1GB · 40 items"; purge prints "Would free
    /// approximately: 4.7MB | Items: 2 | Free: 346.18GB" or "Estimated space
    /// freed: …".
    static let amountPrefixes: [(prefix: String, removed: Bool)] = [
        ("Potential space:", false), ("Would free approximately:", false),
        ("Removed:", true), ("Estimated space freed:", true),
    ]

    var headlineAmount: (label: String, value: String)? {
        for line in summary {
            for (prefix, removed) in Self.amountPrefixes where line.hasPrefix(prefix) {
                var value = line.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
                // Purge's "| Items: 2 | Free: …" reads better with Mole's usual dot.
                value = value.replacingOccurrences(of: " | ", with: " · ")
                return (removed ? "Removed" : "Potential", value)
            }
        }
        return nil
    }

    /// The file `mo clean --dry-run` writes with every path it would remove.
    var detailedListPath: String? {
        for line in summary where line.hasPrefix("Detailed file list:") {
            return line.dropFirst("Detailed file list:".count).trimmingCharacters(in: .whitespaces)
        }
        return nil
    }

    static func == (lhs: Report, rhs: Report) -> Bool {
        lhs.notes == rhs.notes && lhs.sections == rhs.sections && lhs.summary == rhs.summary
    }
}

struct ReportSection: Identifiable, Equatable {
    let id: Int
    var title: String
    var rows: [ReportRow] = []

    var isEmptyResult: Bool {
        rows.count == 1 && rows[0].kind == .success && rows[0].label.hasPrefix("Nothing to")
    }
}

struct ReportRow: Identifiable, Equatable {
    enum Kind: Equatable {
        case pending   // ○  planned or done quietly
        case success   // ✓
        case warning   // ◎
        case review    // ⊙  listed for you to review, never removed
        case error     // ☻ ✗
        case skipped   // -
        case info      // ⚙ • ↳ ●
    }

    let id: Int
    var kind: Kind
    var label: String
    var detail: String?
    var extra: [String] = []
}

enum ReportParser {
    private static let icons: [Character: ReportRow.Kind] = [
        "○": .pending, "✓": .success, "◎": .warning, "⊙": .review,
        "☻": .error, "✗": .error, "-": .skipped,
        "⚙": .info, "•": .info, "↳": .info, "●": .info,
    ]

    /// Lines Mole prints as a banner rather than as a section.
    private static let titleLines: Set<String> = ["Clean Your Mac", "Optimize", "Clean External Volume"]

    static func parse(_ lines: [String]) -> Report {
        var report = Report()
        var nextID = 0
        var inSummary = false
        var pendingTitle: String?

        func makeID() -> Int {
            nextID += 1
            return nextID
        }

        func openSection(_ title: String) {
            report.sections.append(ReportSection(id: makeID(), title: title))
        }

        // A plain line becomes a section only once a row follows it;
        // otherwise it is a note such as "Dry Run Mode, Preview only".
        func settlePendingTitle(hasRow: Bool) {
            guard let title = pendingTitle else { return }
            pendingTitle = nil
            if hasRow {
                openSection(title)
            } else {
                report.notes.append(ReportRow(id: makeID(), kind: .info, label: title))
            }
        }

        func appendRow(_ row: ReportRow) {
            if report.sections.isEmpty {
                report.notes.append(row)
            } else {
                report.sections[report.sections.count - 1].rows.append(row)
            }
        }

        func appendExtra(_ text: String) {
            if !report.sections.isEmpty, !report.sections[report.sections.count - 1].rows.isEmpty {
                let s = report.sections.count - 1
                report.sections[s].rows[report.sections[s].rows.count - 1].extra.append(text)
            } else if !report.notes.isEmpty {
                report.notes[report.notes.count - 1].extra.append(text)
            } else {
                report.notes.append(ReportRow(id: makeID(), kind: .info, label: text))
            }
        }

        for rawLine in lines {
            let line = rawLine.replacingOccurrences(of: "\t", with: "    ")
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }

            if trimmed.hasPrefix("=====") {
                settlePendingTitle(hasRow: false)
                inSummary.toggle()
                continue
            }
            if inSummary {
                report.summary.append(trimmed)
                continue
            }

            let indented = line.first == " "

            if trimmed.hasPrefix("➤") {
                settlePendingTitle(hasRow: false)
                openSection(trimmed.dropFirst().trimmingCharacters(in: .whitespaces))
                continue
            }

            if let first = trimmed.first, let kind = icons[first],
               trimmed.count > 1, trimmed.dropFirst().first == " " {
                settlePendingTitle(hasRow: indented)
                let text = trimmed.dropFirst().trimmingCharacters(in: .whitespaces)
                appendRow(makeRow(id: makeID(), kind: kind, text: text))
                continue
            }

            if !indented {
                settlePendingTitle(hasRow: false)
                if titleLines.contains(trimmed) { continue }
                pendingTitle = trimmed
                continue
            }

            settlePendingTitle(hasRow: true)
            appendExtra(trimmed)
        }
        settlePendingTitle(hasRow: false)
        return report
    }

    /// One line as a row: Mole's leading icon gives the kind, and a line
    /// without one is information.
    static func row(_ trimmed: String, id: Int) -> ReportRow {
        if let first = trimmed.first, let kind = icons[first], trimmed.count > 1, trimmed.dropFirst().first == " " {
            return makeRow(id: id, kind: kind, text: trimmed.dropFirst().trimmingCharacters(in: .whitespaces))
        }
        return ReportRow(id: id, kind: .info, label: trimmed)
    }

    private static func makeRow(id: Int, kind: ReportRow.Kind, text: String) -> ReportRow {
        if let range = text.range(of: " · ") {
            return ReportRow(
                id: id,
                kind: kind,
                label: String(text[..<range.lowerBound]),
                detail: String(text[range.upperBound...])
            )
        }
        return ReportRow(id: id, kind: kind, label: text)
    }
}
