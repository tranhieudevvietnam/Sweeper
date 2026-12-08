import Foundation
import Observation

/// One streamed `mo` run (clean or optimize): live lines, the parsed report
/// and how it ended. Lives in AppModel so it survives switching tabs.
@MainActor
@Observable
final class CommandSession {
    enum Phase: Equatable {
        case idle
        case running(preview: Bool)
        case stopping
        case finished(preview: Bool, status: Int32, interrupted: Bool)
        case failed(String)
    }

    let command: String
    /// How Sweeper names this run when another one has to wait for it
    /// ("clean --external" for the drive cleaner, which is also `clean`).
    let label: String
    private(set) var phase: Phase = .idle
    private(set) var lines: [String] = []
    private(set) var report = Report()
    private(set) var startedAt: Date?
    private(set) var endedAt: Date?

    private var handle: ProcessHandle?
    private var stopRequested = false

    init(command: String, label: String? = nil) {
        self.command = command
        self.label = label ?? command
    }

    var isRunning: Bool {
        switch phase {
        case .running, .stopping: return true
        default: return false
        }
    }

    /// The section currently being worked on, for the progress line.
    var currentSection: String? {
        guard isRunning else { return nil }
        return report.sections.last?.title
    }

    func start(cli: MoleCLI, extraArguments: [String], preview: Bool, environment extraEnvironment: [String: String] = [:]) {
        guard !isRunning else { return }
        lines = []
        report = Report()
        startedAt = Date()
        endedAt = nil
        stopRequested = false
        phase = .running(preview: preview)

        var arguments = [command] + extraArguments
        if preview { arguments.append("--dry-run") }

        let splitter = LineSplitter()
        let handle = ProcessHandle()
        self.handle = handle
        do {
            let process = try ProcessRunner.spawn(
                executable: cli.executable,
                arguments: arguments,
                environment: cli.environment.merging(extraEnvironment) { _, extra in extra },
                mergeStderr: true,
                // DispatchQueue.main keeps chunks in arrival order, and the
                // exit callback runs only after the output has drained.
                onStdout: { [weak self] data in
                    let newLines = splitter.append(data)
                    guard !newLines.isEmpty else { return }
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated { self?.append(newLines) }
                    }
                },
                onExit: { [weak self] status in
                    let rest = splitter.flush()
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            self?.append(rest)
                            self?.finish(preview: preview, status: status)
                        }
                    }
                }
            )
            handle.set(process)
        } catch {
            phase = .failed(error.localizedDescription)
            endedAt = Date()
        }
    }

    /// Sends Ctrl-C; Mole stops after the current item and prints its summary.
    func stop() {
        guard case .running = phase else { return }
        stopRequested = true
        phase = .stopping
        handle?.interrupt()
    }

    func forceStop() {
        handle?.forceStop()
    }

    func reset() {
        guard !isRunning else { return }
        phase = .idle
        lines = []
        report = Report()
        startedAt = nil
        endedAt = nil
    }

    private func append(_ newLines: [String]) {
        guard !newLines.isEmpty else { return }
        lines.append(contentsOf: newLines)
        report = ReportParser.parse(lines)
    }

    private func finish(preview: Bool, status: Int32) {
        endedAt = Date()
        handle = nil
        phase = .finished(preview: preview, status: status, interrupted: stopRequested || status == 130)
    }

    #if DEBUG
    /// Snapshots only: show saved output without starting mo, so a layout
    /// check never reads the user's folders or adds a history row.
    func showSample(_ sample: [String], finished: Bool) {
        lines = []
        report = Report()
        startedAt = Date().addingTimeInterval(-42)
        endedAt = nil
        stopRequested = false
        phase = .running(preview: true)
        append(sample)
        if finished { finish(preview: true, status: 0) }
    }
    #endif
}
