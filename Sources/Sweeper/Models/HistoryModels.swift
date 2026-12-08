import Foundation

/// `mo history --json`.
struct HistoryResponse: Decodable {
    struct Logs: Decodable {
        let operations: String?
        let deletions: String?
    }

    struct Actions: Decodable {
        let removed: Int?
        let trashed: Int?
        let skipped: Int?
        let failed: Int?
        let rebuilt: Int?
        let other: Int?
    }

    struct Session: Decodable, Identifiable {
        let command: String?
        let runId: String?
        let attribution: String?
        let startedAt: String?
        let endedAt: String?
        let items: Int?
        let size: String?
        let operationCount: Int?
        let failedTasks: Int?
        let actions: Actions?

        var id: String { runId ?? "\(startedAt ?? "")-\(command ?? "")" }

        var actionSummary: String {
            guard let a = actions else { return "" }
            let parts: [(String, Int?)] = [
                ("removed", a.removed), ("trashed", a.trashed), ("rebuilt", a.rebuilt),
                ("skipped", a.skipped), ("failed", a.failed), ("other", a.other),
            ]
            return parts.compactMap { name, value in
                guard let value, value > 0 else { return nil }
                return "\(value) \(name)"
            }.joined(separator: ", ")
        }
    }

    struct Deletion: Decodable, Identifiable {
        let timestamp: String?
        let mode: String?
        let status: String?
        let sizeKb: Double?
        let path: String?

        var id: String { "\(timestamp ?? "")|\(path ?? "")|\(mode ?? "")" }
    }

    let logs: Logs?
    let limit: Int?
    let sessions: [Session]?
    let deletions: [Deletion]?

    static func decode(_ data: Data) throws -> HistoryResponse {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(HistoryResponse.self, from: data)
    }
}
