import Darwin
import Foundation

/// A child process started in its own process group, so stopping it reaches
/// every helper it spawned, the same way Ctrl-C does in a terminal.
final class RunningProcess: @unchecked Sendable {
    let pid: pid_t

    init(pid: pid_t) {
        self.pid = pid
    }

    /// Ctrl-C semantics: Mole traps SIGINT, stops cleanly and prints a summary.
    func interrupt() {
        kill(-pid, SIGINT)
    }

    func forceStop() {
        kill(-pid, SIGKILL)
    }
}

enum ProcessRunnerError: LocalizedError {
    case pipeFailed
    case spawnFailed(Int32)

    var errorDescription: String? {
        switch self {
        case .pipeFailed:
            return "Could not create a pipe for the mo process."
        case let .spawnFailed(code):
            return "Could not start mo: \(String(cString: strerror(code)))"
        }
    }
}

enum ProcessRunner {
    /// Starts `executable` with stdin on /dev/null and no controlling terminal,
    /// which is what Mole treats as non-interactive mode.
    ///
    /// - `onStdout` / `onStderr` receive raw chunks on a background queue.
    ///   When `mergeStderr` is true, stderr goes to the stdout handler.
    /// - `onExit` runs once after the process exited and its output drained.
    static func spawn(
        executable: String,
        arguments: [String],
        environment: [String: String],
        mergeStderr: Bool,
        onStdout: @escaping @Sendable (Data) -> Void,
        onStderr: @escaping @Sendable (Data) -> Void = { _ in },
        onExit: @escaping @Sendable (Int32) -> Void
    ) throws -> RunningProcess {
        var outPipe: [Int32] = [-1, -1]
        guard pipe(&outPipe) == 0 else { throw ProcessRunnerError.pipeFailed }
        var errPipe: [Int32] = [-1, -1]
        if !mergeStderr {
            guard pipe(&errPipe) == 0 else {
                close(outPipe[0]); close(outPipe[1])
                throw ProcessRunnerError.pipeFailed
            }
        }

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, outPipe[1], 1)
        posix_spawn_file_actions_adddup2(&actions, mergeStderr ? outPipe[1] : errPipe[1], 2)

        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        // Own process group (pgid = pid) so interrupt() can signal the whole tree.
        posix_spawnattr_setpgroup(&attr, 0)
        // Reset signal dispositions and mask: a GUI app may ignore SIGPIPE,
        // and an ignored signal would otherwise be inherited by mo.
        var defaults = sigset_t()
        sigfillset(&defaults)
        sigdelset(&defaults, SIGKILL)
        sigdelset(&defaults, SIGSTOP)
        posix_spawnattr_setsigdefault(&attr, &defaults)
        var mask = sigset_t()
        sigemptyset(&mask)
        posix_spawnattr_setsigmask(&attr, &mask)
        // CLOEXEC_DEFAULT closes every descriptor the app holds except 0-2.
        let flags = POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_CLOEXEC_DEFAULT
        posix_spawnattr_setflags(&attr, Int16(flags))

        let argv: [UnsafeMutablePointer<CChar>?] = ([executable] + arguments).map { strdup($0) } + [nil]
        let envp: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }

        var pid: pid_t = 0
        let rc = posix_spawn(&pid, executable, &actions, &attr, argv, envp)

        // The parent keeps only the read ends.
        close(outPipe[1])
        if !mergeStderr { close(errPipe[1]) }

        guard rc == 0 else {
            close(outPipe[0])
            if !mergeStderr { close(errPipe[0]) }
            throw ProcessRunnerError.spawnFailed(rc)
        }

        let drained = DispatchGroup()
        drain(fd: outPipe[0], group: drained, handler: onStdout)
        if !mergeStderr {
            drain(fd: errPipe[0], group: drained, handler: onStderr)
        }

        let thread = Thread {
            var status: Int32 = 0
            while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
            let code: Int32
            if status & 0x7f == 0 {
                code = (status >> 8) & 0xff
            } else {
                code = 128 + (status & 0x7f)
            }
            // A background helper that outlives mo could hold the pipe open;
            // do not wait for it forever.
            _ = drained.wait(timeout: .now() + 2)
            onExit(code)
        }
        thread.name = "mo-wait-\(pid)"
        thread.start()

        return RunningProcess(pid: pid)
    }

    private static func drain(fd: Int32, group: DispatchGroup, handler: @escaping @Sendable (Data) -> Void) {
        group.enter()
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        // The handler captures `handle` on purpose: that reference is what
        // keeps the read end open until EOF. Without it the handle is freed
        // when this function returns, the descriptor closes, and mo dies of
        // SIGPIPE (exit 141) on its first write. Clearing the handler at EOF
        // breaks the cycle and closes the descriptor.
        handle.readabilityHandler = { _ in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                group.leave()
            } else {
                handler(data)
            }
        }
    }
}

extension ProcessRunner {
    struct Capture: Sendable {
        let stdout: Data
        let stderr: String
        let status: Int32
    }

    /// Runs a command to completion and returns its output. Cancelling the
    /// Task interrupts it the way Ctrl-C would.
    static func capture(executable: String, arguments: [String], environment: [String: String]) async throws -> Capture {
        let output = CaptureBuffer()
        let handle = ProcessHandle()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Capture, Error>) in
                do {
                    let process = try spawn(
                        executable: executable,
                        arguments: arguments,
                        environment: environment,
                        mergeStderr: false,
                        onStdout: { output.appendOut($0) },
                        onStderr: { output.appendErr($0) },
                        onExit: { status in
                            handle.markExited()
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
}

/// Thread-safe accumulation of a command's output.
final class CaptureBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var out = Data()
    private var err = Data()

    func appendOut(_ data: Data) {
        lock.lock(); out.append(data); lock.unlock()
    }

    func appendErr(_ data: Data) {
        lock.lock(); err.append(data); lock.unlock()
    }

    func result(status: Int32) -> ProcessRunner.Capture {
        lock.lock(); defer { lock.unlock() }
        return ProcessRunner.Capture(
            stdout: out,
            stderr: ANSI.strip(String(decoding: err, as: UTF8.self)),
            status: status
        )
    }
}

/// Splits a byte stream into text lines, tolerating partial UTF-8 sequences
/// and carriage-return progress updates.
final class LineSplitter: @unchecked Sendable {
    private var buffer = Data()
    private let lock = NSLock()

    func append(_ data: Data) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        buffer.append(data)
        var lines: [String] = []
        while let index = buffer.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
            let lineData = buffer[buffer.startIndex ..< index]
            buffer.removeSubrange(buffer.startIndex ... index)
            lines.append(Self.decode(lineData))
        }
        return lines
    }

    func flush() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        guard !buffer.isEmpty else { return [] }
        let line = Self.decode(buffer)
        buffer.removeAll()
        return [line]
    }

    private static func decode(_ data: Data) -> String {
        let text = String(decoding: data, as: UTF8.self)
        return ANSI.strip(text)
    }
}

enum ANSI {
    private static let pattern = try! NSRegularExpression(
        pattern: "\u{1B}(?:\\[[0-9;?]*[ -/]*[@-~]|\\][^\u{07}\u{1B}]*(?:\u{07}|\u{1B}\\\\)|[@-Z\\\\-_])"
    )

    /// Removes colour codes and OSC 8 hyperlinks. Mole already prints no
    /// colour under NO_COLOR, this only guards against stray sequences.
    static func strip(_ text: String) -> String {
        guard text.contains("\u{1B}") else { return text }
        let range = NSRange(text.startIndex..., in: text)
        return pattern.stringByReplacingMatches(in: text, range: range, withTemplate: "")
    }
}
