import Foundation
import Observation

/// The Apps screen: the inventory from `mo uninstall --list` and the
/// removal plan from `mo uninstall --dry-run`. The uninstall itself runs in
/// Terminal, where Mole asks for confirmation; Mole refuses it without one.
@MainActor
@Observable
final class AppsModel {
    private(set) var apps: [InstalledApp] = []
    private(set) var error: String?
    private(set) var isLoading = false
    private(set) var loadedAt: Date?
    /// `mo uninstall --dry-run <names>`, streamed like a clean preview.
    let preview = CommandSession(command: "uninstall")
    /// The apps the last preview was for.
    private(set) var previewedNames: [String] = []

    @ObservationIgnored private var loadTask: Task<Void, Never>?

    var hasLoaded: Bool { loadedAt != nil || error != nil }

    func load(cli: MoleCLI) {
        loadTask?.cancel()
        loadTask = Task { await self.fetch(cli: cli) }
    }

    func cancel() {
        loadTask?.cancel()
        loadTask = nil
    }

    private func fetch(cli: MoleCLI) async {
        isLoading = true
        defer { isLoading = false }
        do {
            let result = try await cli.capture(["uninstall", "--list"])
            if Task.isCancelled { return }
            // A failed scan may print a warning on stdout before giving up.
            guard result.status == 0 else {
                error = result.stderr.isEmpty ? "mo uninstall --list exited with code \(result.status)." : result.stderr
                return
            }
            apps = try InstalledApp.decodeList(result.stdout)
            loadedAt = Date()
            error = nil
        } catch {
            if !Task.isCancelled {
                self.error = "Could not read the app list: \(error.localizedDescription)"
            }
        }
    }

    /// Previews removing the apps, with their personal data when asked.
    func startPreview(cli: MoleCLI, names: [String], withData: Bool) {
        guard !names.isEmpty, !preview.isRunning else { return }
        previewedNames = names
        preview.start(cli: cli, extraArguments: (withData ? ["--with-data"] : []) + names, preview: true)
    }

    #if DEBUG
    /// Snapshots only: a saved inventory instead of scanning this Mac.
    func showSample(_ apps: [InstalledApp]) {
        self.apps = apps
        loadedAt = Date()
        error = nil
    }

    func showSamplePreview(names: [String], lines: [String]) {
        previewedNames = names
        preview.showSample(lines, finished: true)
    }
    #endif
}

/// Settings > Touch ID: whether sudo accepts Touch ID, from
/// `mo touchid status`, which reads /etc/pam.d and needs no admin rights.
@MainActor
@Observable
final class TouchIDModel {
    private(set) var state: TouchIDState = .unknown
    private(set) var isLoading = false

    func refresh(cli: MoleCLI) async {
        isLoading = true
        defer { isLoading = false }
        do {
            let result = try await cli.capture(["touchid", "status"])
            let output = String(decoding: result.stdout, as: UTF8.self)
            state = result.status == 0 ? TouchIDState.parse(ANSI.strip(output)) : .failed(result.stderr.isEmpty ? output : result.stderr)
        } catch {
            state = .failed(error.localizedDescription)
        }
    }
}
