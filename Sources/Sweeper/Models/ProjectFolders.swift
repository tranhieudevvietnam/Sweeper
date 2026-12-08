import Foundation

/// Mole's list of folders to look for projects in: `mo purge` scans them,
/// and `mo clean` uses them for project caches. It is the file
/// ~/.config/mole/purge_paths, which `mo purge --paths` also edits: one
/// path per line, `#` comments, `~` for the home folder. With no path in
/// it, Mole finds project folders on its own and writes them back.
struct ProjectFolderList: Equatable {
    enum Line: Equatable {
        /// A comment or blank line, kept exactly as written.
        case other(String)
        /// A folder, as written ("~/code", "/Volumes/Work/dev").
        case path(String)
    }

    var lines: [Line] = []

    /// What Sweeper writes above the folders in a file it creates.
    static let header: [Line] = [
        .other("# Mole Purge Paths - project directories"),
        .other("# Edit this file to customize, or run: mo purge --paths"),
        .other("# Add one path per line (supports ~ for home directory)"),
        .other(""),
    ]

    var paths: [String] {
        lines.compactMap { line in
            if case let .path(path) = line { return path }
            return nil
        }
    }

    /// Reads the file the way Mole does: each line trimmed, blank lines and
    /// lines starting with `#` skipped. A last line without a line break
    /// still counts.
    static func parse(_ text: String) -> ProjectFolderList {
        var rows = text.components(separatedBy: "\n")
        if rows.last == "" { rows.removeLast() }
        var list = ProjectFolderList()
        for row in rows {
            let trimmed = row.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.hasPrefix("#") {
                list.lines.append(.other(row))
            } else {
                list.lines.append(.path(trimmed))
            }
        }
        return list
    }

    func render() -> String {
        lines.map { line in
            switch line {
            case let .other(text): return text
            case let .path(path): return path
            }
        }
        .joined(separator: "\n") + "\n"
    }

    /// The absolute path Mole reads from a line: a leading `~` becomes the
    /// home folder.
    static func expand(_ written: String, home: String) -> String {
        written.hasPrefix("~") ? home + written.dropFirst() : written
    }

    /// A path as it is written in the file: under the home folder with `~`.
    static func written(_ path: String, home: String) -> String {
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }

    /// Whether the folder is already listed, however it is spelled. The
    /// Mac's disk ignores case, and so does Mole when it reads the list.
    func contains(_ path: String, home: String) -> Bool {
        let key = Self.key(path, home: home)
        return paths.contains { Self.key($0, home: home) == key }
    }

    /// Adds a folder at the end; false when it is already listed.
    @discardableResult
    mutating func add(_ path: String, home: String) -> Bool {
        guard !contains(path, home: home) else { return false }
        if lines.isEmpty { lines = Self.header }
        lines.append(.path(Self.written(path, home: home)))
        return true
    }

    /// Removes the folder at this position in `paths`.
    mutating func removePath(at index: Int) {
        var seen = -1
        guard let position = lines.firstIndex(where: { line in
            if case .path = line { seen += 1 }
            return seen == index
        }) else { return }
        lines.remove(at: position)
    }

    /// No folders: Mole goes back to finding them on its own. Comments stay.
    mutating func removeAllPaths() {
        lines.removeAll { line in
            if case .path = line { return true }
            return false
        }
    }

    private static func key(_ path: String, home: String) -> String {
        var expanded = (expand(path, home: home) as NSString).standardizingPath
        while expanded.count > 1, expanded.hasSuffix("/") { expanded.removeLast() }
        return expanded.lowercased()
    }
}

enum ProjectFolderFile {
    static var url: URL {
        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".config/mole/purge_paths")
    }

    /// nil when there is no file yet: Mole then finds folders on its own.
    /// Any other failure throws, so Sweeper never replaces a file it could
    /// not read.
    static func load(from url: URL = url) throws -> ProjectFolderList? {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadInapplicableStringEncoding)
        }
        return ProjectFolderList.parse(text)
    }

    /// Writes the whole file at once. A link to the file (a dotfiles
    /// checkout, say) is written through, so it stays a link; the file keeps
    /// its permissions, and a new one is readable only by you, as Mole
    /// makes it.
    static func save(_ list: ProjectFolderList, to url: URL = url) throws {
        let target = url.resolvingSymlinksInPath()
        let manager = FileManager.default
        try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let permissions = (try? manager.attributesOfItem(atPath: target.path)[.posixPermissions] as? NSNumber)?.intValue ?? 0o600
        try Data(list.render().utf8).write(to: target, options: .atomic)
        try manager.setAttributes([.posixPermissions: permissions], ofItemAtPath: target.path)
    }

    /// Whether a listed folder exists, without looking inside the folders
    /// macOS guards (Desktop, Documents, Downloads, iCloud, cloud drives,
    /// other disks): checking those would make macOS ask you for access.
    static func exists(_ path: String, home: String) -> Bool? {
        let guarded = ["Desktop", "Documents", "Downloads", "Library/Mobile Documents", "Library/CloudStorage"]
            .map { home + "/" + $0 }
        if path.hasPrefix("/Volumes/") || guarded.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) {
            return nil
        }
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }
}
