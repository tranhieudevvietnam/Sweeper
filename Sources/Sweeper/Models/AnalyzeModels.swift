import Foundation

/// `mo analyze --json [PATH]`.
struct AnalyzeResult: Decodable {
    struct Entry: Decodable, Identifiable {
        let scanStatus: String?
        let name: String
        let path: String
        let size: Double?
        let isDir: Bool?
        let lastAccess: String?
        /// Overview rows Mole calls out (simulators, DerivedData, old downloads).
        let insight: Bool?
        /// Rebuildable data that `mo clean` or `mo purge` can reclaim.
        let cleanable: Bool?

        var id: String { path }
    }

    struct LargeFile: Decodable, Identifiable {
        let name: String
        let path: String
        let size: Double?

        var id: String { path }
    }

    let scanStatus: String?
    let path: String?
    let overview: Bool?
    let entries: [Entry]?
    let largeFiles: [LargeFile]?
    let totalSize: Double?
    let totalFiles: Double?

    static func decode(_ data: Data) throws -> AnalyzeResult {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(AnalyzeResult.self, from: data)
    }
}

/// `~/.config/mole/clean-list.txt`, written by `mo clean --dry-run`:
/// `=== Section ===` headers followed by `path  # size` lines.
struct CleanList: Identifiable {
    let id = UUID()

    struct Section: Identifiable {
        let id: Int
        let title: String
        var items: [Item]
    }

    struct Item: Identifiable {
        let id: Int
        let path: String
        let size: String?
    }

    var generated: String?
    var sections: [Section] = []

    var itemCount: Int { sections.reduce(0) { $0 + $1.items.count } }

    static func load(path: String) -> CleanList? {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        return parse(text)
    }

    static func parse(_ text: String) -> CleanList {
        var list = CleanList()
        var nextID = 0
        for raw in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("# Mole Cleanup Preview - ") {
                list.generated = String(line.dropFirst("# Mole Cleanup Preview - ".count))
                continue
            }
            if line.hasPrefix("#") { continue }
            if line.hasPrefix("===") && line.hasSuffix("===") {
                let title = line.trimmingCharacters(in: CharacterSet(charactersIn: "= "))
                nextID += 1
                list.sections.append(Section(id: nextID, title: title, items: []))
                continue
            }
            nextID += 1
            var path = line
            var size: String?
            if let marker = line.range(of: "  # ", options: .backwards) {
                path = String(line[..<marker.lowerBound])
                size = String(line[marker.upperBound...])
            }
            let item = Item(id: nextID, path: path, size: size)
            if list.sections.isEmpty {
                list.sections.append(Section(id: 0, title: "Other", items: []))
            }
            list.sections[list.sections.count - 1].items.append(item)
        }
        return list
    }
}
