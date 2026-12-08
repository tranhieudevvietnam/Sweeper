import AppKit
import Foundation

/// The installed `mo` command and the environment the app runs it with.
struct MoleCLI: Sendable, Equatable {
    static let customPathKey = "customMoPath"

    let executable: String

    // MARK: Locating mo

    /// Apps started from Finder get a minimal PATH, so look in the places the
    /// installer and Homebrew use before asking the login shell.
    /// The order: a file the user picked, the copy shipped inside the app
    /// (so everyone who gets the app runs the Mole it was tested with), then
    /// an installed `mo`.
    static func locate() -> MoleCLI? {
        let fm = FileManager.default
        if let custom = UserDefaults.standard.string(forKey: customPathKey),
           fm.isExecutableFile(atPath: custom) {
            return MoleCLI(executable: custom)
        }
        if let bundled = bundledExecutable {
            return MoleCLI(executable: bundled)
        }
        let home = NSHomeDirectory()
        let candidates = [
            "\(home)/.local/bin/mo",
            "/opt/homebrew/bin/mo",
            "/usr/local/bin/mo",
            "\(home)/bin/mo",
        ]
        for path in candidates where fm.isExecutableFile(atPath: path) {
            return MoleCLI(executable: path)
        }
        if let path = loginShellLookup(), fm.isExecutableFile(atPath: path) {
            return MoleCLI(executable: path)
        }
        return nil
    }

    /// `Contents/Resources/mole/mole`, present in builds made by
    /// scripts/package-dmg.sh.
    static var bundledExecutable: String? {
        guard let path = Bundle.main.resourceURL?.appendingPathComponent("mole/mole").path,
              FileManager.default.isExecutableFile(atPath: path) else { return nil }
        return path
    }

    /// True for the copy inside the app. It updates with the app: `mo update`
    /// would rewrite files inside the signed bundle.
    var isBundled: Bool {
        guard let resources = Bundle.main.resourceURL?.path else { return false }
        return executable.hasPrefix(resources + "/")
    }

    private static func loginShellLookup() -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", "command -v mo"]
        process.standardInput = FileHandle.nullDevice
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let deadline = Date().addingTimeInterval(5)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if process.isRunning {
            process.terminate()
            return nil
        }
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return text.split(separator: "\n").last.map { String($0).trimmingCharacters(in: .whitespaces) }
    }

    // MARK: Environment

    /// The user's PATH first (system tools win for a Finder launch), then the
    /// usual install folders. NO_COLOR keeps the report plain text, and no
    /// TERM plus no stdin puts Mole in its non-interactive mode.
    var environment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        let home = NSHomeDirectory()
        let moDir = (executable as NSString).deletingLastPathComponent
        var parts = [moDir]
        parts += (env["PATH"] ?? "").split(separator: ":").map(String.init)
        parts += ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        var seen = Set<String>()
        env["PATH"] = parts.filter { !$0.isEmpty && seen.insert($0).inserted }.joined(separator: ":")
        env["NO_COLOR"] = "1"
        env.removeValue(forKey: "TERM")
        return env
    }

    // MARK: Running

    struct Capture: Sendable {
        let stdout: Data
        let stderr: String
        let status: Int32
    }

    /// Runs mo to completion and returns its output. Cancelling the Task
    /// interrupts mo the way Ctrl-C would.
    func capture(_ arguments: [String]) async throws -> Capture {
        let output = CaptureBuffer()
        let handle = ProcessHandle()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Capture, Error>) in
                do {
                    let process = try ProcessRunner.spawn(
                        executable: executable,
                        arguments: arguments,
                        environment: environment,
                        mergeStderr: false,
                        onStdout: { output.appendOut($0) },
                        onStderr: { output.appendErr($0) },
                        onExit: { status in
                            continuation.resume(returning: output.result(status: status))
                        }
                    )
                    handle.set(process)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            handle.interrupt()
        }
    }

    struct ExitError: LocalizedError {
        let status: Int32
        let stderr: String

        var errorDescription: String? {
            stderr.isEmpty ? "mo exited with code \(status)." : stderr
        }
    }

    /// Runs a long-lived mo (such as `status --watch`) and yields its output
    /// line by line. Ending the iteration, or cancelling the Task that reads
    /// it, interrupts mo. A nonzero exit finishes the stream with `ExitError`.
    func lines(_ arguments: [String]) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let splitter = LineSplitter()
            let errors = CaptureBuffer()
            let handle = ProcessHandle()
            continuation.onTermination = { _ in handle.interrupt() }
            do {
                let process = try ProcessRunner.spawn(
                    executable: executable,
                    arguments: arguments,
                    environment: environment,
                    mergeStderr: false,
                    onStdout: { data in
                        for line in splitter.append(data) { continuation.yield(line) }
                    },
                    onStderr: { errors.appendErr($0) },
                    onExit: { status in
                        handle.markExited()
                        for line in splitter.flush() { continuation.yield(line) }
                        if status == 0 {
                            continuation.finish()
                        } else {
                            let stderr = errors.result(status: status).stderr
                                .trimmingCharacters(in: .whitespacesAndNewlines)
                            continuation.finish(throwing: ExitError(status: status, stderr: stderr))
                        }
                    }
                )
                handle.set(process)
            } catch {
                continuation.finish(throwing: error)
            }
        }
    }

    func version() async -> String? {
        guard let result = try? await capture(["--version"]) else { return nil }
        let text = String(decoding: result.stdout, as: UTF8.self)
        guard let range = text.range(of: #"version\s+([0-9][0-9A-Za-z.\-]*)"#, options: .regularExpression) else {
            return nil
        }
        return text[range].split(separator: " ").last.map(String.init)
    }

    // MARK: Terminal hand-off

    /// Opens Terminal running `mo <arguments>` for the interactive parts of
    /// Mole (admin prompts, whitelist editors, uninstall menus).
    func openInTerminal(_ arguments: [String]) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Sweeper", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let name = (["mo"] + arguments.map { $0.replacingOccurrences(of: "-", with: "") }).joined(separator: "-")
        let file = dir.appendingPathComponent("\(name).command")
        let command = ([executable] + arguments).map(Self.shellQuote).joined(separator: " ")
        let script = "#!/bin/zsh\n\(command)\n"
        try script.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        NSWorkspace.shared.open(file)
    }

    static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

/// Thread-safe accumulation for `capture`.
private final class CaptureBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var out = Data()
    private var err = Data()

    func appendOut(_ data: Data) {
        lock.lock(); out.append(data); lock.unlock()
    }

    func appendErr(_ data: Data) {
        lock.lock(); err.append(data); lock.unlock()
    }

    func result(status: Int32) -> MoleCLI.Capture {
        lock.lock(); defer { lock.unlock() }
        return MoleCLI.Capture(
            stdout: out,
            stderr: ANSI.strip(String(decoding: err, as: UTF8.self)),
            status: status
        )
    }
}

/// Holds a process that may be cancelled before it has finished starting.
final class ProcessHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var process: RunningProcess?
    private var interrupted = false
    private var exited = false

    func set(_ process: RunningProcess) {
        lock.lock()
        if exited {
            lock.unlock()
            return
        }
        self.process = process
        let alreadyInterrupted = interrupted
        lock.unlock()
        if alreadyInterrupted { process.interrupt() }
    }

    /// After mo has exited its process group id may be reused: signal nothing.
    func markExited() {
        lock.lock()
        exited = true
        process = nil
        lock.unlock()
    }

    func interrupt() {
        lock.lock()
        interrupted = true
        let current = process
        lock.unlock()
        current?.interrupt()
    }

    func forceStop() {
        lock.lock()
        let current = process
        lock.unlock()
        current?.forceStop()
    }
}
