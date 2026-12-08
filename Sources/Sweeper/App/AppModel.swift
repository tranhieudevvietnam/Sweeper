import AppKit
import Foundation
import Observation
import SwiftUI

/// App-wide state. Sessions live here so a running clean keeps going and
/// keeps its output while you look at another tab.
@MainActor
@Observable
final class AppModel {
    private(set) var cli: MoleCLI?
    private(set) var version: String?
    var alertMessage: String?
    var selectedPane: Pane? = .status

    let clean = CommandSession(command: "clean")
    let optimize = CommandSession(command: "optimize")
    let purge = CommandSession(command: "purge")
    let installer = CommandSession(command: "installer")
    let slim = CommandSession(command: "slim")
    /// `mo clean --external <drive>`.
    let external = CommandSession(command: "clean", label: "clean --external")
    let apps = AppsModel()
    let touchID = TouchIDModel()
    /// The drive the External Drives screen works on.
    var externalVolume: String?
    let status = StatusModel()
    let analyze = AnalyzeModel()
    let history = HistoryModel()
    let updater = UpdateModel()

    /// Settings > Show in menu bar. While on, the menu bar item holds the
    /// status stream and Sweeper keeps running after its window closes.
    var showInMenuBar: Bool = UserDefaults.standard.bool(forKey: AppModel.menuBarKey) {
        didSet {
            guard oldValue != showInMenuBar else { return }
            UserDefaults.standard.set(showInMenuBar, forKey: Self.menuBarKey)
            updateMenuBarFeed()
            // Without the menu bar item, a window-less Sweeper would be
            // invisible: bring the Dock icon back.
            if !showInMenuBar { NSApp.setActivationPolicy(.regular) }
        }
    }

    static let menuBarKey = "showInMenuBar"
    @ObservationIgnored private var menuBarFeed: Task<Void, Never>?

    /// SwiftUI's action that opens the main window, registered by the menu
    /// bar item. The item exists whenever the window can be closed without
    /// quitting, which is when this is needed.
    @ObservationIgnored var openMainWindowAction: (() -> Void)?

    /// Brings the window back, with the Dock icon, after it was closed while
    /// Sweeper lived in the menu bar.
    func showMainWindow() {
        NSApp.setActivationPolicy(.regular)
        openMainWindowAction?()
        NSApp.activate(ignoringOtherApps: true)
    }

    init() {
        #if DEBUG
        // The update test passes run on throwaway copies: they never look for
        // mo, whose path may lead into a folder macOS asks the user about.
        cli = DebugSnapshots.skipsMole ? nil : MoleCLI.locate()
        #else
        cli = MoleCLI.locate()
        #endif
        updateMenuBarFeed()
        updater.onFound = { [weak self] in self?.showUpdateWindow() }
        updater.scheduleChecks()
        // The copy an update replaced, or one an interrupted update left.
        let app = Bundle.main.bundleURL
        if let identifier = Bundle.main.bundleIdentifier {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) {
                UpdateInstaller.removeLeftovers(beside: app, bundleIdentifier: identifier)
            }
        }
    }

    // MARK: Updates

    @ObservationIgnored private(set) var updateWindow: NSWindow?

    /// Sweeper > Check for Updates…: shows the window and what the check finds.
    func checkForUpdates() {
        guard !updater.isWorking else {
            showUpdateWindow()
            return
        }
        Task { await updater.check(userInitiated: true) }
        showUpdateWindow()
    }

    /// An AppKit window rather than a SwiftUI scene, so it opens the same way
    /// from the menu bar item, with no main window, and is never restored at
    /// launch with a stale result.
    func showUpdateWindow(activate: Bool = true) {
        if updateWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 200),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "Software Update"
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: UpdateView().environment(self))
            window.center()
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window,
                                                   queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updater.dismiss() }
            }
            updateWindow = window
        }
        guard activate else {
            updateWindow?.orderFrontRegardless()
            return
        }
        NSApp.setActivationPolicy(.regular)
        updateWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func closeUpdateWindow() {
        updateWindow?.close()
    }

    private func updateMenuBarFeed() {
        menuBarFeed?.cancel()
        menuBarFeed = nil
        guard showInMenuBar, let cli else { return }
        menuBarFeed = Task { await status.hold(cli: cli) }
    }

    /// Every streamed run. Only one runs at a time: two Mole commands
    /// working on the same Mac at once would race each other.
    var sessions: [CommandSession] {
        [clean, optimize, purge, installer, slim, external, apps.preview]
    }

    /// The streamed run in progress, if any.
    var busySession: CommandSession? {
        sessions.first(where: \.isRunning)
    }

    /// The command currently running, if any, as "mo …" names it.
    var busyCommand: String? {
        busySession?.label
    }

    func refreshVersion() async {
        version = await cli?.version()
    }

    func relocate() {
        cli = MoleCLI.locate()
        version = nil
        updateMenuBarFeed()
        Task { await refreshVersion() }
    }

    func useCustomPath(_ url: URL) {
        UserDefaults.standard.set(url.path, forKey: MoleCLI.customPathKey)
        relocate()
        if cli == nil {
            alertMessage = "\(url.path) is not an executable mo command."
        }
    }

    func openInTerminal(_ arguments: [String]) {
        guard let cli else { return }
        do {
            try cli.openInTerminal(arguments)
        } catch {
            alertMessage = "Could not open Terminal: \(error.localizedDescription)"
        }
    }

    func stopEverything() {
        for session in sessions { session.stop() }
        apps.cancel()
        analyze.cancel()
        status.stop()
    }
}

// MARK: - Status

@MainActor
@Observable
final class StatusModel {
    /// One update as the dashboard draws it: the snapshot, when it arrived,
    /// and the network history up to it.
    struct Frame {
        var snapshot: StatusSnapshot
        var updatedAt: Date
        /// Download and upload totals (MB/s), oldest first, one per update.
        var rxHistory: [Double]
        var txHistory: [Double]
    }

    /// What the menu bar item shows: CPU and memory use in whole percents.
    struct MenuBarReading: Equatable {
        var cpu: Int?
        var memory: Int?

        init(cpu: Int? = nil, memory: Int? = nil) {
            self.cpu = cpu
            self.memory = memory
        }

        init(_ snapshot: StatusSnapshot) {
            self.init(cpu: Self.whole(snapshot.cpu?.usage), memory: Self.whole(snapshot.memory?.usedPercent))
        }

        static func whole(_ value: Double?) -> Int? {
            guard let value, value.isFinite else { return nil }
            return Int(value.rounded())
        }
    }

    /// The newest update.
    private(set) var current: Frame?
    /// `current` for views that are out of sight: reading it does not
    /// subscribe them to updates, so they are not redrawn every two seconds.
    @ObservationIgnored private(set) var latestFrame: Frame?
    /// Changes only when a number the menu bar item shows changes, so the
    /// item is not redrawn on every update.
    private(set) var menuBarReading = MenuBarReading()
    private(set) var error: String?
    private(set) var isLoading = false
    /// True while a `mo status --watch` stream is feeding updates.
    private(set) var isStreaming = false
    /// The Status pane's Live switch. Pausing freezes the pane on the frame
    /// it showed; the menu bar item keeps updating.
    var autoRefresh = true {
        didSet {
            guard oldValue != autoRefresh else { return }
            pausedFrame = autoRefresh ? nil : current
        }
    }

    private var pausedFrame: Frame?
    private var rxHistory: [Double] = []
    private var txHistory: [Double] = []

    /// What the Status pane draws.
    var display: Frame? { autoRefresh ? current : (pausedFrame ?? current) }
    var snapshot: StatusSnapshot? { current?.snapshot }

    /// The interval `mo status` itself uses in the terminal.
    static let watchInterval = "2s"
    static let pollInterval: Duration = .seconds(3)
    static let historyLength = 60

    /// Set once this mo turned out to have no `--watch` (Mole before
    /// mid-2026); updates then poll `--json` instead.
    private var watchUnsupported = false
    private var streamTask: Task<Void, Never>?
    private var streamCLI: MoleCLI?
    private var holders = 0

    /// Reads one snapshot now, for Refresh. While paused the pane moves to
    /// it; if a stream is already running, its newest update is used.
    func refresh(cli: MoleCLI) async {
        if !isStreaming { await fetch(cli: cli) }
        if !autoRefresh { pausedFrame = current }
    }

    /// For the Status pane, while it is on screen; SwiftUI cancels it when
    /// the pane goes away or Live changes. Live keeps the stream running;
    /// paused reads one snapshot if there is none yet.
    func run(cli: MoleCLI, live: Bool) async {
        guard live else {
            if current == nil { await refresh(cli: cli) }
            return
        }
        await hold(cli: cli)
    }

    /// Keeps `mo status --watch` running until the calling task is
    /// cancelled. The Status pane and the menu bar item each hold it, and
    /// one stream serves both; it stops when nothing holds it.
    func hold(cli: MoleCLI) async {
        holders += 1
        startStream(cli: cli)
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(3600))
        }
        holders -= 1
        if holders == 0 { stop() }
    }

    /// Stops the stream (and the mo behind it): nothing holds it, or the app
    /// is quitting.
    func stop() {
        streamTask?.cancel()
        streamTask = nil
        streamCLI = nil
        isStreaming = false
    }

    private func startStream(cli: MoleCLI) {
        if streamTask != nil, streamCLI == cli { return }
        stop()
        streamCLI = cli
        streamTask = Task { await self.streamLoop(cli: cli) }
    }

    /// One `mo status --json` snapshot. Rates that need two samples (disk I/O)
    /// read 0 in it, so the live stream is preferred.
    private func fetch(cli: MoleCLI) async {
        isLoading = true
        defer { isLoading = false }
        do {
            let result = try await cli.capture(["status", "--json"])
            if Task.isCancelled { return }
            guard result.status == 0 else {
                error = result.stderr.isEmpty ? "mo status exited with code \(result.status)." : result.stderr
                return
            }
            apply(try StatusSnapshot.decode(result.stdout))
        } catch {
            if !Task.isCancelled {
                self.error = "Could not read mo status: \(error.localizedDescription)"
            }
        }
    }

    private func streamLoop(cli: MoleCLI) async {
        while !Task.isCancelled {
            if watchUnsupported {
                await fetch(cli: cli)
                try? await Task.sleep(for: Self.pollInterval)
                continue
            }
            let received = await consumeWatch(cli: cli)
            // A replaced stream leaves the flag to its successor.
            if Task.isCancelled { return }
            isStreaming = false
            if !received {
                watchUnsupported = true
                continue
            }
            // mo stopped after streaming for a while: start it again.
            try? await Task.sleep(for: .seconds(2))
        }
    }

    /// Reads `mo status --watch` until it ends or the task is cancelled.
    /// Returns whether any snapshot arrived. A mo that prints none within
    /// 20 seconds is stopped and reported as having none.
    private func consumeWatch(cli: MoleCLI) async -> Bool {
        let stream = cli.lines(["status", "--watch", "--interval", Self.watchInterval])
        let reader = Task { [weak self] () -> (Bool, String?) in
            var received = false
            do {
                for try await line in stream {
                    guard line.hasPrefix("{"),
                          let next = try? StatusSnapshot.decode(Data(line.utf8)) else { continue }
                    guard let self else { break }
                    // The first line of a stream is a fast collection without
                    // processes or sensors; keep a fuller snapshot over it.
                    if !received, next.isPartial, let current = self.current, !current.snapshot.isPartial {
                        received = true
                        continue
                    }
                    received = true
                    // Set only on a change: every set notifies the views.
                    if !self.isStreaming { self.isStreaming = true }
                    self.apply(next)
                }
                return (received, nil)
            } catch {
                return (received, error.localizedDescription)
            }
        }
        let watchdog = Task {
            try? await Task.sleep(for: .seconds(20))
            if !Task.isCancelled, !self.isStreaming { reader.cancel() }
        }
        let (received, failure) = await withTaskCancellationHandler {
            await reader.value
        } onCancel: {
            reader.cancel()
        }
        watchdog.cancel()
        if received, let failure, !Task.isCancelled {
            error = "mo status stopped: \(failure)"
        }
        return received
    }

    private func apply(_ next: StatusSnapshot) {
        let totals = next.networkTotals
        rxHistory.append(totals.rx)
        txHistory.append(totals.tx)
        if rxHistory.count > Self.historyLength { rxHistory.removeFirst(rxHistory.count - Self.historyLength) }
        if txHistory.count > Self.historyLength { txHistory.removeFirst(txHistory.count - Self.historyLength) }
        let frame = Frame(snapshot: next, updatedAt: Date(), rxHistory: rxHistory, txHistory: txHistory)
        latestFrame = frame
        current = frame
        let reading = MenuBarReading(next)
        if reading != menuBarReading { menuBarReading = reading }
        if error != nil { error = nil }
    }
}

// MARK: - Analyze

@MainActor
@Observable
final class AnalyzeModel {
    /// nil means the machine-wide overview.
    private(set) var path: String?
    private(set) var result: AnalyzeResult?
    private(set) var isScanning = false
    private(set) var scanningPath: String?
    private(set) var error: String?
    private(set) var backStack: [String?] = []

    private var cache: [String: AnalyzeResult] = [:]
    private var task: Task<Void, Never>?
    /// Bumped on every load or cancel, so a superseded scan never writes back.
    private var generation = 0

    private static let overviewKey = "\u{0}overview"

    var hasLoaded: Bool { result != nil || error != nil }

    func open(_ newPath: String?, cli: MoleCLI, force: Bool = false) {
        if newPath != path, result != nil || error != nil || isScanning {
            backStack.append(path)
        }
        load(newPath, cli: cli, force: force)
    }

    func goBack(cli: MoleCLI) {
        guard let previous = backStack.popLast() else { return }
        load(previous, cli: cli, force: false)
    }

    func goUp(cli: MoleCLI) {
        guard let current = path, current != "/" else { return }
        let parent = (current as NSString).deletingLastPathComponent
        open(parent.isEmpty ? "/" : parent, cli: cli)
    }

    func rescan(cli: MoleCLI) {
        load(path, cli: cli, force: true)
    }

    func cancel() {
        guard isScanning else { return }
        task?.cancel()
        task = nil
        generation += 1
        isScanning = false
        if result == nil {
            error = "Scan stopped."
        }
    }

    private func load(_ newPath: String?, cli: MoleCLI, force: Bool) {
        task?.cancel()
        generation += 1
        let current = generation
        path = newPath
        error = nil
        let key = newPath ?? Self.overviewKey
        if !force, let cached = cache[key] {
            result = cached
            isScanning = false
            return
        }
        result = nil
        isScanning = true
        scanningPath = newPath
        let arguments = ["analyze", "--json"] + (newPath.map { [$0] } ?? [])
        task = Task { [weak self] in
            do {
                let capture = try await cli.capture(arguments)
                guard let self, current == self.generation else { return }
                guard capture.status == 0 else {
                    self.fail(capture.stderr.isEmpty ? "mo analyze exited with code \(capture.status)." : capture.stderr)
                    return
                }
                let decoded = try AnalyzeResult.decode(capture.stdout)
                self.cache[key] = decoded
                self.result = decoded
                self.isScanning = false
            } catch {
                guard let self, current == self.generation else { return }
                self.fail("Could not read the analysis: \(error.localizedDescription)")
            }
        }
    }

    private func fail(_ message: String) {
        error = message
        isScanning = false
    }
}

// MARK: - History

@MainActor
@Observable
final class HistoryModel {
    private(set) var response: HistoryResponse?
    private(set) var error: String?
    private(set) var isLoading = false
    var limit = 100

    func load(cli: MoleCLI) async {
        isLoading = true
        defer { isLoading = false }
        do {
            let result = try await cli.capture(["history", "--json", "--limit", String(limit)])
            guard result.status == 0 else {
                error = result.stderr.isEmpty ? "mo history exited with code \(result.status)." : result.stderr
                return
            }
            response = try HistoryResponse.decode(result.stdout)
            error = nil
        } catch {
            self.error = "Could not read history: \(error.localizedDescription)"
        }
    }
}
