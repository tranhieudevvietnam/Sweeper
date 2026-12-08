import Foundation

/// A release version such as 0.2.0, read from a tag ("v0.2.0") or from
/// CFBundleShortVersionString. A suffix ("0.2.0-beta.1") marks a pre-release,
/// which comes before the same numbers without one. Missing numbers count as
/// zero, so 1.2 and 1.2.0 are the same version.
struct AppVersion: Comparable, CustomStringConvertible, Sendable {
    let numbers: [Int]
    let suffix: String?

    init?(_ text: String) {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.first == "v" || text.first == "V" { text.removeFirst() }
        let parts = text.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard let core = parts.first, !core.isEmpty else { return nil }
        var numbers: [Int] = []
        for piece in core.split(separator: ".", omittingEmptySubsequences: false) {
            guard !piece.isEmpty, piece.allSatisfy({ $0.isASCII && $0.isNumber }), let number = Int(piece) else {
                return nil
            }
            numbers.append(number)
        }
        let suffix = parts.count > 1 ? String(parts[1]) : nil
        if suffix?.isEmpty == true { return nil }
        self.numbers = numbers
        self.suffix = suffix
    }

    var description: String {
        numbers.map(String.init).joined(separator: ".") + (suffix.map { "-\($0)" } ?? "")
    }

    private static func order(_ a: AppVersion, _ b: AppVersion) -> ComparisonResult {
        for index in 0 ..< max(a.numbers.count, b.numbers.count) {
            let x = index < a.numbers.count ? a.numbers[index] : 0
            let y = index < b.numbers.count ? b.numbers[index] : 0
            if x != y { return x < y ? .orderedAscending : .orderedDescending }
        }
        switch (a.suffix, b.suffix) {
        case (nil, nil): return .orderedSame
        case (nil, _?): return .orderedDescending
        case (_?, nil): return .orderedAscending
        case let (x?, y?): return x.compare(y, options: .numeric)
        }
    }

    static func < (a: AppVersion, b: AppVersion) -> Bool { order(a, b) == .orderedAscending }
    static func == (a: AppVersion, b: AppVersion) -> Bool { order(a, b) == .orderedSame }

    /// This copy of Sweeper.
    static var current: AppVersion? {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String).flatMap(AppVersion.init)
    }

    /// The build number, for display next to the version.
    static var currentBuild: String? {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
    }
}

/// A GitHub release, in the shape of the REST API's
/// `GET /repos/{owner}/{repo}/releases/latest`.
struct UpdateRelease: Decodable, Equatable, Sendable {
    struct Asset: Decodable, Equatable, Sendable {
        let name: String
        let size: Int64
        let browserDownloadUrl: URL
        /// "sha256:<hex>", which GitHub computes when the file is uploaded.
        let digest: String?

        /// The SHA-256 GitHub reported for the file, in lowercase hex.
        var sha256: String? {
            guard let digest, digest.hasPrefix("sha256:") else { return nil }
            let hex = digest.dropFirst("sha256:".count).lowercased()
            guard hex.count == 64, hex.allSatisfy(\.isHexDigit) else { return nil }
            return String(hex)
        }
    }

    let tagName: String
    let name: String?
    let body: String?
    let htmlUrl: URL
    let draft: Bool?
    let prerelease: Bool?
    let publishedAt: Date?
    let assets: [Asset]

    var version: AppVersion? { AppVersion(tagName) }

    /// The disk image to install from, named the way package-dmg.sh names it.
    var diskImage: Asset? {
        guard let version else { return nil }
        let name = "Sweeper-\(version).dmg"
        return assets.first { $0.name == name }
    }

    static func decode(_ data: Data) throws -> UpdateRelease {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(UpdateRelease.self, from: data)
    }
}

struct UpdateFailure: LocalizedError, Equatable {
    let message: String
    var errorDescription: String? { message }

    init(_ message: String) {
        self.message = message
    }
}

/// Where Sweeper asks for its newest release.
enum UpdateFeed {
    /// Info.plist key holding "owner/repo"; build-app.sh writes it from the
    /// project's GitHub remote. Without it Sweeper cannot check for updates.
    static let repositoryKey = "SweeperUpdateRepo"

    static var repository: String? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: repositoryKey) as? String,
              isRepository(value) else { return nil }
        return value
    }

    static func isRepository(_ value: String) -> Bool {
        let parts = value.split(separator: "/", omittingEmptySubsequences: false)
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        return parts.count == 2 && parts.allSatisfy { part in
            !part.isEmpty && part != "." && part != ".."
                && part.unicodeScalars.allSatisfy { $0.isASCII && allowed.contains($0) }
        }
    }

    static func latestReleaseURL(repository: String) -> URL? {
        URL(string: "https://api.github.com/repos/\(repository)/releases/latest")
    }

    /// The URL to check, or nil when this build has no repository.
    static var url: URL? {
        #if DEBUG
        // Debug builds can read a saved feed (a file:// URL) to test updates
        // without publishing a release.
        if let override = ProcessInfo.processInfo.environment["SWEEPER_UPDATE_FEED"], let url = URL(string: override) {
            return url
        }
        #endif
        return repository.flatMap(latestReleaseURL)
    }

    /// No cache and no cookies: every check asks GitHub again.
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30
        return URLSession(configuration: configuration)
    }()

    static func fetchLatest(from url: URL) async throws -> UpdateRelease {
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw UpdateFailure("Could not reach GitHub: \(error.localizedDescription)")
        }
        if let http = response as? HTTPURLResponse {
            switch http.statusCode {
            case 200:
                break
            case 404:
                throw UpdateFailure("No release has been published yet.")
            case 403, 429:
                throw UpdateFailure("GitHub is limiting how often it can be asked. Try again in an hour.")
            default:
                throw UpdateFailure("GitHub answered with status \(http.statusCode).")
            }
        }
        let release: UpdateRelease
        do {
            release = try UpdateRelease.decode(data)
        } catch {
            throw UpdateFailure("GitHub's answer could not be read.")
        }
        guard release.version != nil else {
            throw UpdateFailure("The newest release, \(release.tagName), has no version number Sweeper understands.")
        }
        return release
    }
}

/// GitHub release notes, split into the few Markdown blocks they use. Inline
/// styling (bold, code, links) is left to `AttributedString(markdown:)`.
enum ReleaseNotes {
    enum Block: Hashable {
        case heading(String)
        case bullet(marker: String, text: String)
        case code(String)
        case paragraph(String)
    }

    static func blocks(_ markdown: String) -> [Block] {
        var blocks: [Block] = []
        var paragraph: [String] = []
        var code: [String]?

        func endParagraph() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: " "))) }
            paragraph = []
        }

        for raw in markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") {
                if let lines = code {
                    blocks.append(.code(lines.joined(separator: "\n")))
                    code = nil
                } else {
                    endParagraph()
                    code = []
                }
                continue
            }
            if code != nil {
                code?.append(line)
                continue
            }
            if line.isEmpty {
                endParagraph()
            } else if let heading = headingText(line) {
                endParagraph()
                blocks.append(.heading(heading))
            } else if let (marker, text) = listItem(line) {
                endParagraph()
                blocks.append(.bullet(marker: marker, text: text))
            } else if raw.hasPrefix("  "), case let .bullet(marker, text)? = blocks.last, paragraph.isEmpty {
                // A wrapped list item continues on an indented line.
                blocks[blocks.count - 1] = .bullet(marker: marker, text: text + " " + line)
            } else {
                paragraph.append(line)
            }
        }
        if let lines = code { blocks.append(.code(lines.joined(separator: "\n"))) }
        endParagraph()
        return blocks
    }

    private static func headingText(_ line: String) -> String? {
        let hashes = line.prefix { $0 == "#" }
        guard (1 ... 6).contains(hashes.count), line.dropFirst(hashes.count).first == " " else { return nil }
        return line.dropFirst(hashes.count).trimmingCharacters(in: .whitespaces)
    }

    private static func listItem(_ line: String) -> (String, String)? {
        for marker in ["- ", "* ", "+ "] where line.hasPrefix(marker) {
            return ("•", String(line.dropFirst(2)))
        }
        let digits = line.prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty, digits.count <= 3 else { return nil }
        let rest = line.dropFirst(digits.count)
        guard rest.hasPrefix(". ") || rest.hasPrefix(") ") else { return nil }
        return ("\(digits).", String(rest.dropFirst(2)))
    }

    /// Bold, code spans and links; plain text when the Markdown is odd.
    static func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}
