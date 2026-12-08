import CryptoKit
import Darwin
import Foundation
import Security

/// Downloads a release's disk image, checks it and puts its Sweeper in place
/// of this one. Nothing on disk changes until every check has passed, and the
/// swap itself is one atomic rename.
///
/// What is checked, in order:
/// 1. the download's size and SHA-256 equal what GitHub reported for the file;
/// 2. the disk image holds an app with this app's bundle identifier, whose
///    version is the release's version and newer than this one;
/// 3. its code signature is intact (every architecture and nested tool), and,
///    when this copy is signed with a Developer ID, by the same team.
struct UpdateInstaller: Sendable {
    /// The Sweeper.app that is running.
    let currentApp: URL
    let bundleIdentifier: String
    let currentVersion: AppVersion

    static let leftoverPrefix = ".Sweeper-update-"

    // MARK: Where Sweeper can replace itself

    /// Why this copy cannot replace itself, or nil when it can.
    static func blocker(for app: URL) -> String? {
        guard app.pathExtension == "app" else {
            return "This copy of Sweeper is not an app bundle, so it cannot replace itself."
        }
        if app.path.contains("/AppTranslocation/") {
            return "macOS is running Sweeper from a temporary read-only copy. Move Sweeper to the Applications folder and open it from there."
        }
        let folder = app.deletingLastPathComponent()
        if !FileManager.default.isWritableFile(atPath: folder.path) {
            return "Sweeper cannot change the folder it is in (\(folder.path)). Install the update from its disk image instead."
        }
        return nil
    }

    // MARK: Download

    /// Downloads the asset into `directory` and checks it against GitHub's
    /// size and SHA-256. `progress` gets bytes received and expected.
    func download(_ asset: UpdateRelease.Asset, into directory: URL,
                  progress: @escaping @Sendable (Int64, Int64) -> Void) async throws -> URL {
        guard let expected = asset.sha256 else {
            throw UpdateFailure("GitHub reports no checksum for \(asset.name), so the download cannot be checked. Download it from the release page instead.")
        }
        guard asset.name == (asset.name as NSString).lastPathComponent, !asset.name.hasPrefix(".") else {
            throw UpdateFailure("The release's file name is not usable: \(asset.name)")
        }
        let destination = directory.appendingPathComponent(asset.name)
        try await Downloader.download(asset.browserDownloadUrl, to: destination, expectedSize: asset.size, progress: progress)

        let size = (try? FileManager.default.attributesOfItem(atPath: destination.path)[.size] as? Int64) ?? -1
        guard size == asset.size else {
            throw UpdateFailure("The download is \(size) bytes, but GitHub lists \(asset.size). Try again.")
        }
        let actual = try Self.sha256(of: destination)
        guard actual == expected else {
            throw UpdateFailure("The download does not match the checksum GitHub reported for \(asset.name), so it was not installed. Try again later.")
        }
        return destination
    }

    static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Install

    /// Mounts the disk image, checks the Sweeper inside and swaps it in.
    /// Returns where the new copy now is (the same path as before). The old
    /// copy is left under a hidden name next to it, which the new copy
    /// removes when it starts (`removeLeftovers`).
    func install(diskImage: URL, version: AppVersion, workDirectory: URL) async throws -> URL {
        let mountPoint = try await Self.attach(diskImage, under: workDirectory)
        let result: Result<URL, Error>
        do {
            result = .success(try await install(from: mountPoint, version: version))
        } catch {
            result = .failure(error)
        }
        await Self.detach(mountPoint)
        return try result.get()
    }

    private func install(from mountPoint: URL, version: AppVersion) async throws -> URL {
        let candidate = try findApp(in: mountPoint)
        try check(candidate, version: version)

        // Copy next to this app, so the swap is a rename on one volume.
        let folder = currentApp.deletingLastPathComponent()
        let staged = folder.appendingPathComponent("\(Self.leftoverPrefix)\(UUID().uuidString).app")
        var swapped = false
        defer {
            // SAFE: only the copy this function made, before it took the app's place.
            if !swapped { try? FileManager.default.removeItem(at: staged) }
        }
        let copy = try await ProcessRunner.capture(
            executable: "/usr/bin/ditto",
            arguments: [candidate.path, staged.path],
            environment: Self.toolEnvironment
        )
        guard copy.status == 0 else {
            throw UpdateFailure("Could not copy the new Sweeper next to this one: \(copy.stderr.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        try check(staged, version: version)

        try Self.swap(staged, with: currentApp)
        swapped = true
        return currentApp
    }

    /// Exchanges the two folders in one step, so there is never a moment
    /// without a Sweeper.app. Afterwards the old copy sits under a hidden
    /// leftover name (normally `staged`'s).
    static func swap(_ staged: URL, with app: URL) throws {
        if renamex_np(staged.path, app.path, UInt32(RENAME_SWAP)) == 0 { return }
        let code = errno
        guard code == ENOTSUP || code == EINVAL else {
            throw UpdateFailure("Could not put the new Sweeper in place: \(String(cString: strerror(code)))")
        }
        // A volume without atomic swaps: two renames, undone if the second fails.
        let old = app.deletingLastPathComponent().appendingPathComponent("\(leftoverPrefix)\(UUID().uuidString).app")
        guard rename(app.path, old.path) == 0 else {
            throw UpdateFailure("Could not move the old Sweeper aside: \(String(cString: strerror(errno)))")
        }
        guard rename(staged.path, app.path) == 0 else {
            let reason = String(cString: strerror(errno))
            _ = rename(old.path, app.path)
            throw UpdateFailure("Could not put the new Sweeper in place: \(reason)")
        }
        // The old copy now has a hidden name of its own, which
        // removeLeftovers finds the same way.
    }

    private func findApp(in mountPoint: URL) throws -> URL {
        let items = (try? FileManager.default.contentsOfDirectory(
            at: mountPoint, includingPropertiesForKeys: [.isSymbolicLinkKey], options: [.skipsHiddenFiles]
        )) ?? []
        for item in items where item.pathExtension == "app" {
            let isLink = (try? item.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) ?? true
            if !isLink, Self.info(of: item)?["CFBundleIdentifier"] as? String == bundleIdentifier {
                return item
            }
        }
        throw UpdateFailure("The disk image does not contain Sweeper.")
    }

    /// The checks a copy must pass before it may replace this one.
    func check(_ app: URL, version: AppVersion) throws {
        guard let info = Self.info(of: app), info["CFBundleIdentifier"] as? String == bundleIdentifier else {
            throw UpdateFailure("The app in the disk image is not Sweeper.")
        }
        guard let found = (info["CFBundleShortVersionString"] as? String).flatMap(AppVersion.init) else {
            throw UpdateFailure("The Sweeper in the disk image has no version number.")
        }
        guard found == version else {
            throw UpdateFailure("The disk image holds Sweeper \(found), but the release is \(version).")
        }
        guard found > currentVersion else {
            throw UpdateFailure("The disk image holds Sweeper \(found), which is not newer than this copy (\(currentVersion)).")
        }
        try CodeSignature.check(app, sameTeamAs: CodeSignature.runningDeveloperIDTeam())
    }

    static func info(of app: URL) -> [String: Any]? {
        let plist = app.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plist) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }

    // MARK: Disk image

    private static let toolEnvironment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "en_US.UTF-8"]

    private static func attach(_ image: URL, under directory: URL) async throws -> URL {
        let root = directory.appendingPathComponent("mount", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        // Not shown in Finder, read-only; the checksum was already verified.
        let result = try await ProcessRunner.capture(
            executable: "/usr/bin/hdiutil",
            arguments: ["attach", image.path, "-nobrowse", "-readonly", "-noautoopen", "-noverify",
                        "-mountrandom", root.path, "-plist"],
            environment: toolEnvironment
        )
        guard result.status == 0 else {
            throw UpdateFailure("Could not open the disk image: \(result.stderr.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        guard let plist = try? PropertyListSerialization.propertyList(from: result.stdout, format: nil) as? [String: Any],
              let entities = plist["system-entities"] as? [[String: Any]],
              let path = entities.compactMap({ $0["mount-point"] as? String }).first else {
            throw UpdateFailure("The disk image opened, but macOS did not say where.")
        }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    private static func detach(_ mountPoint: URL) async {
        let tool = "/usr/bin/hdiutil"
        let done = try? await ProcessRunner.capture(executable: tool, arguments: ["detach", mountPoint.path, "-quiet"],
                                                    environment: toolEnvironment)
        if done?.status != 0 {
            _ = try? await ProcessRunner.capture(executable: tool, arguments: ["detach", mountPoint.path, "-force", "-quiet"],
                                                 environment: toolEnvironment)
        }
    }

    // MARK: Relaunch

    /// Starts a helper that waits for this process to quit, then opens `app`.
    /// It gives up waiting after 30 seconds and opens it anyway.
    static func relaunch(_ app: URL, openArguments: [String] = []) throws {
        let script = #"""
        pid=$1; app=$2; shift 2; i=0
        while kill -0 "$pid" 2>/dev/null && [ "$i" -lt 300 ]; do sleep 0.1; i=$((i + 1)); done
        exec /usr/bin/open "$@" "$app" >/dev/null 2>&1
        """#
        _ = try ProcessRunner.spawn(
            executable: "/bin/sh",
            arguments: ["-c", script, "sh", String(getpid()), app.path] + openArguments,
            environment: toolEnvironment,
            mergeStderr: true,
            onStdout: { _ in },
            onExit: { _ in }
        )
    }

    // MARK: Leftovers

    /// Removes what an update left next to this app: the replaced copy, or a
    /// copy an interrupted update did not finish. Only hidden folders named
    /// by `install` that hold this app's bundle identifier are touched.
    static func removeLeftovers(beside app: URL, bundleIdentifier: String) {
        guard app.pathExtension == "app" else { return }
        let folder = app.deletingLastPathComponent()
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return }
        for name in names where name.hasPrefix(leftoverPrefix) && name.hasSuffix(".app") {
            let item = folder.appendingPathComponent(name)
            guard item.standardizedFileURL != app.standardizedFileURL,
                  (try? item.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
                  info(of: item)?["CFBundleIdentifier"] as? String == bundleIdentifier else { continue }
            // SAFE: a hidden copy of this app that an update made and replaced.
            try? FileManager.default.removeItem(at: item)
        }
    }

    /// Removes an update attempt's folder: the downloaded image and the empty
    /// folders it was mounted under. Never recursive, so a disk image that
    /// failed to detach is left alone rather than reached into.
    static func removeWorkDirectory(_ directory: URL) {
        let fileManager = FileManager.default
        let mountRoot = directory.appendingPathComponent("mount", isDirectory: true)
        for name in (try? fileManager.contentsOfDirectory(atPath: mountRoot.path)) ?? [] {
            rmdir(mountRoot.appendingPathComponent(name).path)
        }
        rmdir(mountRoot.path)
        for name in (try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? [] where name.hasSuffix(".dmg") {
            unlink(directory.appendingPathComponent(name).path)
        }
        rmdir(directory.path)
    }

    /// A private folder for one update attempt, removed afterwards.
    static func makeWorkDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("Sweeper-update-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        return directory
    }
}

// MARK: - Code signature

enum CodeSignature {
    private static let flags = SecCSFlags(rawValue: UInt32(kSecCSCheckAllArchitectures)
        | UInt32(kSecCSCheckNestedCode) | UInt32(kSecCSStrictValidate))
    private static let developerID = "anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"

    /// The team of the running app when a Developer ID signs it; nil for an
    /// ad-hoc or development signature, which name no team to hold an update to.
    static func runningDeveloperIDTeam() -> String? {
        var running: SecCode?
        var code: SecStaticCode?
        var requirement: SecRequirement?
        guard SecCodeCopySelf([], &running) == errSecSuccess, let running,
              SecCodeCopyStaticCode(running, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(developerID as CFString, [], &requirement) == errSecSuccess,
              SecStaticCodeCheckValidity(code, [], requirement) == errSecSuccess else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: UInt32(kSecCSSigningInformation)), &info) == errSecSuccess,
              let team = (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String else { return nil }
        return team
    }

    /// Throws unless the app's signature is intact and, when `team` is set,
    /// made with that team's Developer ID.
    static func check(_ app: URL, sameTeamAs team: String?) throws {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else {
            throw UpdateFailure("The new Sweeper's signature could not be read.")
        }
        var requirement: SecRequirement?
        if let team {
            guard team.count == 10, team.allSatisfy({ $0.isASCII && ($0.isUppercase || $0.isNumber) }),
                  SecRequirementCreateWithString("\(developerID) and certificate leaf[subject.OU] = \"\(team)\"" as CFString,
                                                 [], &requirement) == errSecSuccess else {
                throw UpdateFailure("This copy's signing team could not be read.")
            }
        }
        let status = SecStaticCodeCheckValidity(code, flags, requirement)
        guard status == errSecSuccess else {
            if status == errSecCSReqFailed {
                throw UpdateFailure("The new Sweeper is not signed by the same developer as this one, so it was not installed.")
            }
            // Such as "a sealed resource is missing or invalid".
            let reason = (SecCopyErrorMessageString(status, nil) as String?) ?? "error \(status)"
            throw UpdateFailure("The new Sweeper's signature is not valid (\(reason)), so it was not installed.")
        }
    }
}

// MARK: - Download with progress

private final class Downloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destination: URL
    private let expectedSize: Int64
    private let progress: @Sendable (Int64, Int64) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    private var failure: Error?
    private var lastReport = Date.distantPast

    private init(destination: URL, expectedSize: Int64, progress: @escaping @Sendable (Int64, Int64) -> Void) {
        self.destination = destination
        self.expectedSize = expectedSize
        self.progress = progress
    }

    static func download(_ url: URL, to destination: URL, expectedSize: Int64,
                         progress: @escaping @Sendable (Int64, Int64) -> Void) async throws {
        let delegate = Downloader(destination: destination, expectedSize: expectedSize, progress: progress)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 60
        // The session keeps its delegate until it is invalidated.
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.downloadTask(with: url)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                delegate.lock.lock()
                delegate.continuation = continuation
                delegate.lock.unlock()
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(_: URLSession, downloadTask _: URLSessionDownloadTask, didWriteData _: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let now = Date()
        lock.lock()
        let due = now.timeIntervalSince(lastReport) >= 0.1
        if due { lastReport = now }
        lock.unlock()
        if due {
            progress(totalBytesWritten, totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : expectedSize)
        }
    }

    func urlSession(_: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The file at `location` is gone once this returns: move it now.
        var error: Error?
        if let http = downloadTask.response as? HTTPURLResponse, !(200 ..< 300).contains(http.statusCode) {
            error = UpdateFailure("The download failed: GitHub answered with status \(http.statusCode).")
        } else {
            do {
                if FileManager.default.fileExists(atPath: destination.path) {
                    // SAFE: a file in this update's private work folder.
                    try FileManager.default.removeItem(at: destination)
                }
                try FileManager.default.moveItem(at: location, to: destination)
                progress(expectedSize, expectedSize)
            } catch let moveError {
                error = moveError
            }
        }
        lock.lock()
        failure = error
        lock.unlock()
    }

    func urlSession(_: URLSession, task _: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let continuation = continuation
        self.continuation = nil
        let failure = failure
        lock.unlock()
        if let error = error as? URLError, error.code == .cancelled {
            continuation?.resume(throwing: CancellationError())
        } else if let error {
            continuation?.resume(throwing: UpdateFailure("The download failed: \(error.localizedDescription)"))
        } else if let failure {
            continuation?.resume(throwing: failure)
        } else {
            continuation?.resume()
        }
    }
}
