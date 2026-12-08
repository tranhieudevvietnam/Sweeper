import AppKit
import SwiftUI

enum Format {
    /// Sizes the way Mole prints them ("25.2 GB", binary units, one
    /// decimal), so the window and the terminal agree and the decimal mark
    /// does not change with the Mac's region.
    static func bytes(_ value: Double?) -> String {
        guard let value, value.isFinite, value >= 0 else { return "–" }
        let units: [(Double, String)] = [(1_099_511_627_776, "TB"), (1_073_741_824, "GB"), (1_048_576, "MB"), (1024, "KB")]
        for (size, unit) in units where value > size {
            return String(format: "%.1f %@", value / size, unit)
        }
        return "\(Int(value)) B"
    }

    static func percent(_ value: Double?, digits: Int = 0) -> String {
        guard let value, value.isFinite else { return "–" }
        return String(format: "%.\(digits)f%%", value)
    }

    static func number(_ value: Double?, digits: Int = 0) -> String {
        guard let value, value.isFinite else { return "–" }
        return String(format: "%.\(digits)f", value)
    }

    static func duration(from start: Date?, to end: Date?) -> String? {
        guard let start else { return nil }
        let seconds = Int((end ?? Date()).timeIntervalSince(start))
        if seconds < 60 { return "\(seconds)s" }
        return "\(seconds / 60)m \(seconds % 60)s"
    }

    static func shortPath(_ path: String) -> String {
        let home = NSHomeDirectory()
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }
}

enum Finder {
    static func reveal(_ path: String) {
        let expanded = (path as NSString).expandingTildeInPath
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: expanded)])
    }

    static func open(_ path: String) {
        NSWorkspace.shared.open(URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
    }

    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// A rounded panel used for every card in the app.
struct Card<Content: View>: View {
    var title: String?
    var systemImage: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title {
                Label(title, systemImage: systemImage ?? "circle")
                    .font(.headline)
                    .foregroundStyle(.secondary)
            }
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator.opacity(0.5)))
    }
}

/// A labelled horizontal usage bar.
struct UsageBar: View {
    var fraction: Double
    var tint: Color = .accentColor

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule()
                    .fill(tint.gradient)
                    .frame(width: max(0, min(1, fraction)) * proxy.size.width)
            }
        }
        .frame(height: 8)
        .accessibilityValue(Text(Format.percent(fraction * 100)))
    }

    static func tint(for fraction: Double) -> Color {
        switch fraction {
        case ..<0.7: return .green
        case ..<0.9: return .orange
        default: return .red
        }
    }
}

struct KeyValueRow: View {
    var key: String
    var value: String

    var body: some View {
        HStack {
            Text(key).foregroundStyle(.secondary)
            Spacer()
            Text(value).monospacedDigit()
        }
        .font(.callout)
    }
}

/// A notice with an icon, for explanations that matter before acting.
struct Banner: View {
    enum Style { case info, warning }

    var style: Style = .info
    var text: String

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: style == .info ? "info.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(style == .info ? Color.blue : Color.orange)
            Text(text)
                .font(.callout)
            Spacer(minLength: 0)
        }
        .padding(10)
        .background((style == .info ? Color.blue : Color.orange).opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }
}

struct ErrorView: View {
    var message: String
    var retry: (() -> Void)?

    var body: some View {
        ContentUnavailableView {
            Label("Something went wrong", systemImage: "exclamationmark.triangle")
        } description: {
            Text(message).textSelection(.enabled)
        } actions: {
            if let retry {
                Button("Try Again", action: retry)
            }
        }
    }
}
