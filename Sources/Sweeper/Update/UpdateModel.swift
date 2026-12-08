import AppKit
import Foundation
import Observation

/// Checks GitHub for a newer Sweeper and installs it when asked.
///
/// Automatic checks run once a day while Sweeper is open (the first one a few
/// seconds after launch) and stay silent unless they find a version the user
/// has not skipped. "Check for Updates…" always reports what it found.
@MainActor
@Observable
final class UpdateModel {
    enum Phase: Equatable {
        case idle
        case checking
        case upToDate
        case available
        case downloading(received: Int64, total: Int64)
        case installing
        case relaunching
        case failed(title: String, message: String)
    }

    private(set) var phase: Phase = .idle
    /// The newest release while it is newer than this copy.
    private(set) var release: UpdateRelease?
    private(set) var lastChecked: Date?
    private(set) var skippedVersion: String?

    /// Settings > Check for updates automatically. On by default.
    var automaticChecks: Bool {
        didSet {
            guard oldValue != automaticChecks else { return }
            save(automaticChecks, Keys.automatic)
            scheduleChecks()
        }
    }

    let currentVersion = AppVersion.current
    let feedURL = UpdateFeed.url

    /// Runs when an automatic check finds a version the user has not skipped.
    @ObservationIgnored var onFound: (() -> Void)?

    @ObservationIgnored private var scheduler: Task<Void, Never>?
    @ObservationIgnored private var installTask: Task<Void, Never>?
    /// Debug snapshot passes keep the user's settings as they are.
    @ObservationIgnored private let persists: Bool

    enum Keys {
        static let automatic = "checkForUpdatesAutomatically"
        static let lastChecked = "lastUpdateCheck"
        static let skipped = "skippedUpdateVersion"
    }

    static let interval: TimeInterval = 24 * 60 * 60

    init() {
        let defaults = UserDefaults.standard
        automaticChecks = defaults.object(forKey: Keys.automatic) as? Bool ?? true
        lastChecked = defaults.object(forKey: Keys.lastChecked) as? Date
        skippedVersion = defaults.string(forKey: Keys.skipped)
        #if DEBUG
        persists = ProcessInfo.processInfo.environment["SWEEPER_SNAPSHOT_DIR"] == nil
        #else
        persists = true
        #endif
    }

    /// False for a build without a repository to ask, or one not running as
    /// an app bundle (`swift run`).
    var isConfigured: Bool {
        feedURL != nil && currentVersion != nil && Bundle.main.bundleURL.pathExtension == "app"
    }

    /// Downloading or installing: the window cannot start anything else.
    var isWorking: Bool {
        switch phase {
        case .downloading, .installing, .relaunching: return true
        default: return false
        }
    }

    /// The newer version on offer, for the menu bar panel and the sidebar.
    var availableVersion: AppVersion? { release?.version }

    /// GitHub's page for this release, or for all releases.
    var releasePage: URL? {
        release?.htmlUrl ?? UpdateFeed.repository.flatMap { URL(string: "https://github.com/\($0)/releases") }
    }

    // MARK: Checking

    func scheduleChecks() {
        scheduler?.cancel()
        scheduler = nil
        guard automaticChecks, isConfigured, persists else { return }
        scheduler = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            while !Task.isCancelled {
                guard let self else { return }
                if self.isDue { await self.check(userInitiated: false) }
                try? await Task.sleep(for: .seconds(60 * 60))
            }
        }
    }

    private var isDue: Bool {
        guard let lastChecked else { return true }
        let age = Date().timeIntervalSince(lastChecked)
        // A negative age means the clock was set back: check now.
        return age >= Self.interval || age < 0
    }

    /// Asks GitHub for the newest release. A check the user started always
    /// ends in a phase the window can show; an automatic one changes the
    /// phase only when it finds a version to offer.
    func check(userInitiated: Bool) async {
        guard !isWorking else { return }
        guard let feedURL, let currentVersion else {
            if userInitiated {
                phase = .failed(title: "Updates are not set up",
                                message: "This copy of Sweeper was built without a GitHub repository to check.")
            }
            return
        }
        if userInitiated { phase = .checking }
        do {
            let latest = try await UpdateFeed.fetchLatest(from: feedURL)
            lastChecked = Date()
            save(lastChecked, Keys.lastChecked)
            guard !isWorking else { return }
            guard let version = latest.version, version > currentVersion else {
                release = nil
                if userInitiated { phase = .upToDate }
                return
            }
            if userInitiated {
                release = latest
                phase = .available
            } else if skippedVersion != version.description {
                release = latest
                if phase != .available {
                    phase = .available
                    onFound?()
                }
            }
        } catch is CancellationError {
            if userInitiated { phase = .idle }
        } catch {
            // An automatic check that failed tries again within the hour.
            if userInitiated {
                phase = .failed(title: "Sweeper could not check for updates", message: error.localizedDescription)
            }
        }
    }

    // MARK: Choices

    func skip() {
        if let version = release?.version {
            skippedVersion = version.description
            save(skippedVersion, Keys.skipped)
        }
        release = nil
        phase = .idle
    }

    /// The window closed. The offer stays in the menu bar and sidebar.
    func dismiss() {
        switch phase {
        case .downloading:
            installTask?.cancel()
        case .installing, .relaunching:
            break
        default:
            phase = .idle
        }
    }

    func cancelDownload() {
        installTask?.cancel()
    }

    /// Why Install cannot run now, shown in its place.
    func installBlocker(busyCommand: String?) -> String? {
        if let reason = UpdateInstaller.blocker(for: Bundle.main.bundleURL) { return reason }
        if let busyCommand { return "mo \(busyCommand) is running. Install when it has finished." }
        return nil
    }

    // MARK: Installing

    /// Downloads and installs the offered release, then quits and opens the
    /// new copy. `relaunchArguments` go to `open` (debug passes use them).
    func install(app: AppModel, relaunchArguments: [String] = []) {
        guard !isWorking, let release, let version = release.version, let currentVersion,
              installBlocker(busyCommand: app.busyCommand) == nil else { return }
        guard let asset = release.diskImage else {
            phase = .failed(title: "The update could not be installed",
                            message: "Release \(release.tagName) has no Sweeper-\(version).dmg to install from.")
            return
        }
        guard let bundleIdentifier = Bundle.main.bundleIdentifier else { return }
        let installer = UpdateInstaller(currentApp: Bundle.main.bundleURL,
                                        bundleIdentifier: bundleIdentifier,
                                        currentVersion: currentVersion)
        phase = .downloading(received: 0, total: asset.size)
        // The model lives as long as the app, so the task holds it strongly.
        installTask = Task {
            var work: URL?
            do {
                let directory = try UpdateInstaller.makeWorkDirectory()
                work = directory
                let image = try await installer.download(asset, into: directory) { received, total in
                    Task { @MainActor in self.showProgress(received: received, total: total) }
                }
                try Task.checkCancellation()
                // A run started during the download would keep Sweeper from quitting.
                if let busy = app.busyCommand {
                    throw UpdateFailure("mo \(busy) started during the download. Install again when it has finished.")
                }
                phase = .installing
                let installed = try await installer.install(diskImage: image, version: version, workDirectory: directory)
                try UpdateInstaller.relaunch(installed, openArguments: relaunchArguments)
                phase = .relaunching
                UpdateInstaller.removeWorkDirectory(directory)
                NSApp.terminate(nil)
                return
            } catch is CancellationError {
                phase = .available
            } catch {
                phase = .failed(title: "The update could not be installed", message: error.localizedDescription)
            }
            if let work { UpdateInstaller.removeWorkDirectory(work) }
        }
    }

    private func showProgress(received: Int64, total: Int64) {
        guard case .downloading = phase else { return }
        phase = .downloading(received: received, total: total)
    }

    #if DEBUG
    /// Debug snapshot passes draw the window in each state.
    func debugShow(_ phase: Phase, release: UpdateRelease?) {
        self.phase = phase
        self.release = release
    }
    #endif

    private func save(_ value: Any?, _ key: String) {
        guard persists else { return }
        UserDefaults.standard.set(value, forKey: key)
    }
}
