#if DEBUG
import AppKit
import Foundation
import SwiftUI

/// Debug builds only: when SWEEPER_SNAPSHOT_DIR is set, walk every pane,
/// save a PNG of the window for each and quit. The app draws its own window,
/// so no Screen Recording permission is needed.
///
/// Clean and Optimize show saved sample output instead of starting mo: a
/// real preview reads Desktop, Documents and Downloads, which makes macOS ask
/// the user for access, and it adds a row to their Mole history. Analyze
/// scans SWEEPER_SNAPSHOT_ANALYZE, or /Applications, which needs no grant.
@MainActor
enum DebugSnapshots {
    /// The update passes need no mo, and should not touch what it reaches.
    static var skipsMole: Bool {
        let environment = ProcessInfo.processInfo.environment
        guard let dir = environment["SWEEPER_SNAPSHOT_DIR"], !dir.isEmpty else { return false }
        return ["update", "relaunched"].contains(environment["SWEEPER_SNAPSHOT_ONLY"] ?? "")
    }

    /// Starts the pass when SWEEPER_SNAPSHOT_DIR is set; true if it did.
    static func runIfRequested(model: AppModel) -> Bool {
        guard let dir = ProcessInfo.processInfo.environment["SWEEPER_SNAPSHOT_DIR"], !dir.isEmpty else { return false }
        let analyzePath = ProcessInfo.processInfo.environment["SWEEPER_SNAPSHOT_ANALYZE"] ?? "/Applications"
        Task { @MainActor in
            await run(model: model, dir: URL(fileURLWithPath: dir), analyzePath: analyzePath)
            NSApp.terminate(nil)
        }
        return true
    }

    private static func run(model: AppModel, dir: URL, analyzePath: String) async {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        switch ProcessInfo.processInfo.environment["SWEEPER_SNAPSHOT_ONLY"] {
        case "update":
            await runUpdate(model: model, dir: dir)
            return
        case "relaunched":
            await runRelaunched()
            return
        default:
            break
        }
        guard let cli = model.cli else {
            await pause(2)
            await capture("missing", dir: dir)
            return
        }

        // SWEEPER_SNAPSHOT_HEIGHT makes the window taller, to see a whole pane.
        if let height = ProcessInfo.processInfo.environment["SWEEPER_SNAPSHOT_HEIGHT"].flatMap(Double.init),
           let window = mainWindow {
            var frame = window.frame
            frame.origin.y += frame.height - height
            frame.size.height = height
            window.setFrame(frame, display: true)
        }

        if ProcessInfo.processInfo.environment["SWEEPER_SNAPSHOT_ONLY"] == "menubar" {
            await runMenuBar(model: model, dir: dir)
            return
        }
        if ProcessInfo.processInfo.environment["SWEEPER_SNAPSHOT_ONLY"] == "idle" {
            await runIdle(model: model, dir: dir)
            return
        }
        if ProcessInfo.processInfo.environment["SWEEPER_SNAPSHOT_ONLY"] == "tools" {
            await runTools(model: model, dir: dir)
            return
        }

        model.selectedPane = .status
        // A full collection (processes, sensors), then a few stream updates so
        // the network history and disk I/O have values.
        await waitUntil(timeout: 20) { model.status.snapshot.map { !$0.isPartial } ?? false }
        await waitUntil(timeout: 12) { (model.status.current?.rxHistory.count ?? 0) >= 5 }
        await pause(1)
        await capture("status", dir: dir)
        if scrollToBottom() { await capture("status-bottom", dir: dir) }
        if ProcessInfo.processInfo.environment["SWEEPER_SNAPSHOT_ONLY"] == "status" { return }

        model.selectedPane = .clean
        await pause(1)
        await capture("clean-idle", dir: dir)
        let clean = Samples.clean.components(separatedBy: "\n")
        model.clean.showSample(Array(clean.prefix(18)), finished: false)
        await capture("clean-running", dir: dir)
        model.clean.showSample(clean, finished: true)
        await capture("clean-preview", dir: dir)
        if ProcessInfo.processInfo.environment["SWEEPER_SNAPSHOT_ONLY"] == "clean" { return }

        model.selectedPane = .optimize
        model.optimize.showSample(Samples.optimize.components(separatedBy: "\n"), finished: true)
        await capture("optimize-preview", dir: dir)

        model.selectedPane = .analyze
        model.analyze.open(analyzePath, cli: cli)
        await pause(2)
        await capture("analyze-scanning", dir: dir)
        await waitUntil(timeout: 300) { !model.analyze.isScanning }
        await pause(1)
        await capture("analyze", dir: dir)
        log("analyze finished: error=\(model.analyze.error ?? "none") entries=\(model.analyze.result?.entries?.count ?? -1)")

        model.selectedPane = .history
        await waitUntil(timeout: 20) { model.history.response != nil }
        await pause(1)
        await capture("history", dir: dir)
    }

    /// The drives the External Drives screen lists during the tools pass,
    /// instead of whatever is plugged in.
    static var sampleVolumes: [ExternalVolume]? {
        guard ProcessInfo.processInfo.environment["SWEEPER_SNAPSHOT_ONLY"] == "tools" else { return nil }
        return [ExternalVolume(path: "/Volumes/Backup Drive", name: "Backup Drive", capacity: 2_000_398_934_016),
                ExternalVolume(path: "/Volumes/CAMERA", name: "CAMERA", capacity: 63_864_569_856)]
    }

    /// Apps, Projects, Installers, Slim Apps and External Drives, from saved
    /// output only: a real uninstall list, purge or installer scan reads the
    /// user's folders and may make macOS ask for access.
    private static func runTools(model: AppModel, dir: URL) async {
        // Each capture also logs the window frame, which grows when a pane
        // asks for more width than the window has.
        func shot(_ name: String) async {
            await capture(name, dir: dir)
            if let window = mainWindow {
                log("\(name): window \(window.frame.integral), content fits \(window.contentView?.fittingSize ?? .zero)")
            }
        }
        do {
            model.apps.showSample(try InstalledApp.decodeList(Data(Samples.apps.utf8)))
        } catch {
            log("apps sample did not decode: \(error)")
        }
        model.selectedPane = .apps
        await pause(1.5)
        await shot("apps")
        model.apps.showSamplePreview(names: ["Retro Arcade", "markdown-pad"], lines: Samples.uninstallPlan.components(separatedBy: "\n"))
        await pause(1)
        await shot("apps-plan")

        model.selectedPane = .purge
        await pause(1)
        await shot("purge-idle")
        model.purge.showSample(Samples.purge.components(separatedBy: "\n"), finished: true)
        await pause(1)
        await shot("purge-preview")
        // Folders… reads the real ~/.config/mole/purge_paths; nothing is
        // saved, since no one presses Save.
        let folders = NSHostingView(rootView: ProjectFoldersSheet(session: model.purge))
        let foldersWindow = NSWindow(contentRect: NSRect(x: 160, y: 160, width: 540, height: 420),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        foldersWindow.isReleasedWhenClosed = false
        foldersWindow.contentView = folders
        foldersWindow.setContentSize(folders.fittingSize)
        await pause(0.5)
        await capture("project-folders", dir: dir, window: foldersWindow)
        foldersWindow.close()

        model.selectedPane = .installer
        model.installer.showSample(Samples.installer.components(separatedBy: "\n"), finished: true)
        await pause(1)
        await shot("installer-preview")

        model.selectedPane = .slim
        model.slim.showSample(Samples.slim.components(separatedBy: "\n"), finished: true)
        await pause(1)
        await shot("slim-preview")

        model.selectedPane = .external
        await pause(1)
        await shot("external-idle")
        model.external.showSample(Samples.external.components(separatedBy: "\n"), finished: true)
        await pause(1)
        await shot("external-preview")
    }

    /// Renders the window's layer tree. `cacheDisplay` misses SwiftUI content
    /// that lives in layer contents rather than in draw(_:). Vibrancy does not
    /// render this way, so the background is filled first.
    /// The menu bar item, its panel and Settings, then the window lifecycle:
    /// closing the window must leave Sweeper running without a Dock icon,
    /// and "Open Sweeper" must bring the window back. Run it with
    /// `--args -showInMenuBar YES`, which turns the item on for this launch
    /// only (nothing is saved).
    private static func runMenuBar(model: AppModel, dir: URL) async {
        await waitUntil(timeout: 20) { model.status.current.map { !$0.snapshot.isPartial } ?? false }
        await pause(1.5)
        for window in NSApp.windows {
            log("window \(type(of: window)) number=\(window.windowNumber) frame=\(window.frame.integral) id=\(window.identifier?.rawValue ?? "-") panel=\(window is NSPanel) canBecomeMain=\(window.canBecomeMain) visible=\(window.isVisible)")
        }

        let snapshot = model.status.current?.snapshot
        let label = MenuBarLabel.image(cpu: snapshot?.cpu?.usage, memory: snapshot?.memory?.usedPercent)
        writeLabel(label, name: "menubar-label-light", background: .white, ink: .black, dir: dir)
        writeLabel(label, name: "menubar-label-dark", background: NSColor(white: 0.17, alpha: 1), ink: .white, dir: dir)

        // macOS 27 draws menu bar items outside the app, so the item itself
        // cannot be captured here; the label image above is what it shows.
        for (name, view) in [("menubar-panel", AnyView(MenuBarPanel().environment(model))),
                             ("settings", AnyView(SettingsView().environment(model)))] {
            let host = NSHostingView(rootView: view)
            let window = NSWindow(contentRect: NSRect(x: 120, y: 120, width: 320, height: 300),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.setContentSize(host.fittingSize)
            await capture(name, dir: dir, window: window)
            window.close()
        }

        // Lifecycle: close the main window.
        mainWindow?.performClose(nil)
        await pause(2)
        log("after close: policy=\(NSApp.activationPolicy() == .accessory ? "accessory" : "regular") mainVisible=\(mainWindow?.isVisible ?? false) streaming=\(model.status.isStreaming)")

        // Opening Sweeper again (Finder, Spotlight) sends a reopen event.
        let reopen = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass),
                                            eventID: AEEventID(kAEReopenApplication),
                                            targetDescriptor: .currentProcess(),
                                            returnID: AEReturnID(kAutoGenerateReturnID),
                                            transactionID: AETransactionID(kAnyTransactionID))
        _ = try? reopen.sendEvent(options: .noReply, timeout: 5)
        await pause(2)
        log("after reopen: policy=\(NSApp.activationPolicy() == .regular ? "regular" : "accessory") mainVisible=\(mainWindow?.isVisible ?? false)")

        // Close again, then what "Open Sweeper" in the panel does.
        mainWindow?.performClose(nil)
        await pause(2)
        log("closed again: policy=\(NSApp.activationPolicy() == .accessory ? "accessory" : "regular") mainVisible=\(mainWindow?.isVisible ?? false)")
        model.showMainWindow()
        await pause(2)
        log("after Open Sweeper: policy=\(NSApp.activationPolicy() == .regular ? "regular" : "accessory") mainVisible=\(mainWindow?.isVisible ?? false)")
    }

    /// What Sweeper itself spends while it lives in the menu bar with no
    /// window open: its CPU time over SWEEPER_IDLE_SECONDS (default 60), the
    /// status updates in that time and how much went to drawing the item,
    /// written to snapshot.log, then reopens the window and captures it.
    /// Run it with `--args -showInMenuBar YES`.
    /// The mo behind the stream is a separate process and is not counted.
    private static func runIdle(model: AppModel, dir: URL) async {
        await waitUntil(timeout: 20) { model.status.current.map { !$0.snapshot.isPartial } ?? false }
        mainWindow?.performClose(nil)
        // Let the closed window's views go away before measuring.
        await pause(5)
        let seconds = ProcessInfo.processInfo.environment["SWEEPER_IDLE_SECONDS"].flatMap(Double.init) ?? 60
        let startCPU = processCPUSeconds()
        let startDraws = MenuBarLabel.drawCount
        let startDrawSeconds = MenuBarLabel.drawSeconds
        var updates = 0
        var last = model.status.current?.updatedAt
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            await pause(0.5)
            if let at = model.status.current?.updatedAt, at != last {
                updates += 1
                last = at
            }
        }
        let cpu = processCPUSeconds() - startCPU
        let draws = MenuBarLabel.drawCount - startDraws
        let drawMilliseconds = (MenuBarLabel.drawSeconds - startDrawSeconds) * 1000
        log(String(format: "idle %.0fs: cpu %.2fs (%.1f%%), %d status updates, %.1f ms cpu per update, %d icon draws taking %.0f ms",
                   seconds, cpu, cpu / seconds * 100, updates, updates > 0 ? cpu / Double(updates) * 1000 : 0, draws, drawMilliseconds))
        // The dashboard stopped following updates while the window was
        // closed; opened again it must show the newest one, which the
        // capture's "Updated" time shows.
        model.showMainWindow()
        await pause(4)
        let time = Date.FormatStyle(date: .omitted, time: .standard)
        log("reopened: newest update \(model.status.current.map { $0.updatedAt.formatted(time) } ?? "none"), now \(Date().formatted(time))")
        await capture("idle-reopened", dir: dir)
    }

    /// User and system CPU time this process has used, in seconds.
    private static func processCPUSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func seconds(_ time: timeval) -> Double { Double(time.tv_sec) + Double(time.tv_usec) / 1_000_000 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }

    /// The update window against SWEEPER_UPDATE_FEED (a saved feed, often a
    /// file:// URL) or, without it, the build's GitHub repository. Also draws
    /// the offer in the menu bar panel and Settings. With
    /// SWEEPER_UPDATE_STATES=1 it draws every state of the window, and with
    /// SWEEPER_UPDATE_INSTALL=1 it installs what it found: Sweeper quits, and
    /// the new copy opens in the background in the `relaunched` pass, which
    /// logs its version to snapshot.log. Run it on copies outside
    /// Applications built with their own SWEEPER_BUNDLE_ID: the copy it
    /// updates is replaced, and a copy sharing the real app's identifier
    /// would share its settings and privacy grants.
    private static func runUpdate(model: AppModel, dir: URL) async {
        let updater = model.updater
        let environment = ProcessInfo.processInfo.environment
        log("update: version=\(updater.currentVersion?.description ?? "-") build=\(AppVersion.currentBuild ?? "-") feed=\(updater.feedURL?.absoluteString ?? "none") blocker=\(UpdateInstaller.blocker(for: Bundle.main.bundleURL) ?? "none")")
        model.showUpdateWindow(activate: false)
        await updater.check(userInitiated: true)
        await pause(1)
        log("update: phase=\(updater.phase) offered=\(updater.release?.tagName ?? "-")")
        await capture("update-window", dir: dir, window: model.updateWindow)

        for (name, view) in [("update-menubar-panel", AnyView(MenuBarPanel().environment(model))),
                             ("update-settings", AnyView(SettingsView().environment(model)))] {
            let host = NSHostingView(rootView: view)
            let window = NSWindow(contentRect: NSRect(x: 120, y: 120, width: 320, height: 300),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.setContentSize(host.fittingSize)
            await capture(name, dir: dir, window: window)
            window.close()
        }

        if environment["SWEEPER_UPDATE_STATES"] == "1" {
            let found = updater.phase
            let release = updater.release
            let states: [(String, UpdateModel.Phase)] = [
                ("checking", .checking),
                ("up-to-date", .upToDate),
                ("downloading", .downloading(received: 8_493_465, total: 19_152_072)),
                ("installing", .installing),
                ("failed", .failed(title: "The update could not be installed",
                                   message: "The download does not match the checksum GitHub reported for Sweeper-0.2.0.dmg, so it was not installed. Try again later.")),
            ]
            for (name, phase) in states {
                updater.debugShow(phase, release: release)
                await capture("update-state-\(name)", dir: dir, window: model.updateWindow)
            }
            updater.debugShow(found, release: release)
        }

        guard environment["SWEEPER_UPDATE_INSTALL"] == "1", updater.phase == .available else { return }
        updater.install(app: model, relaunchArguments: [
            "-g", "--env", "SWEEPER_SNAPSHOT_DIR=\(dir.path)", "--env", "SWEEPER_SNAPSHOT_ONLY=relaunched",
        ])
        await waitUntil(timeout: 180) {
            switch updater.phase {
            case .failed, .relaunching: return true
            default: return false
            }
        }
        // A successful install quits Sweeper before this point.
        log("update: install ended in \(updater.phase)")
        await capture("update-failed", dir: dir, window: model.updateWindow)
    }

    /// The copy an update opened: logs what it is and whether the replaced
    /// copy is gone (the cleanup runs two seconds after launch).
    private static func runRelaunched() async {
        await pause(4)
        let folder = Bundle.main.bundleURL.deletingLastPathComponent()
        let leftovers = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { $0.hasPrefix(UpdateInstaller.leftoverPrefix) }
        log("relaunched: version=\(AppVersion.current?.description ?? "-") build=\(AppVersion.currentBuild ?? "-") app=\(Bundle.main.bundleURL.lastPathComponent) leftovers=\(leftovers)")
    }

    private static func writeLabel(_ label: NSImage, name: String, background: NSColor, ink: NSColor, dir: URL) {
        let size = NSSize(width: label.size.width + 16, height: 24)
        let image = NSImage(size: size, flipped: false) { rect in
            background.setFill()
            rect.fill()
            let inked = NSImage(size: label.size, flipped: false) { inner in
                label.draw(in: inner)
                ink.set()
                inner.fill(using: .sourceAtop)
                return true
            }
            inked.draw(in: NSRect(x: 8, y: (size.height - label.size.height) / 2,
                                  width: label.size.width, height: label.size.height))
            return true
        }
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let cg = rep.cgImage else { return }
        write(cg, name: name, dir: dir, method: "label")
    }

    /// Scrolls the pane's tallest scroll view to its end, for a second look
    /// at a pane longer than the screen. False when nothing scrolls.
    private static func scrollToBottom() -> Bool {
        guard let root = mainWindow?.contentView else { return false }
        var best: NSScrollView?
        var queue: [NSView] = [root]
        while !queue.isEmpty {
            let view = queue.removeFirst()
            if let scroll = view as? NSScrollView, let doc = scroll.documentView,
               doc.frame.height > scroll.contentView.bounds.height + 1,
               doc.frame.height > (best?.documentView?.frame.height ?? 0) {
                best = scroll
            }
            queue.append(contentsOf: view.subviews)
        }
        guard let scroll = best, let doc = scroll.documentView else { return false }
        let y = doc.isFlipped ? doc.frame.height - scroll.contentView.bounds.height : 0
        scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
        return true
    }

    private static func capture(_ name: String, dir: URL, window: NSWindow? = nil) async {
        guard let window = window ?? mainWindow,
              let frameView = window.contentView?.superview else {
            log("capture \(name): no window")
            return
        }
        // A covered window may not redraw its layers, so bring it forward
        // without activating the app: keystrokes keep going where they were.
        window.orderFrontRegardless()
        frameView.needsDisplay = true
        await pause(0.8)
        frameView.layoutSubtreeIfNeeded()
        frameView.displayIfNeeded()
        CATransaction.flush()
        if ProcessInfo.processInfo.environment["SWEEPER_SNAPSHOT_DUMP"] != nil {
            var usage = rusage()
            getrusage(RUSAGE_SELF, &usage)
            log("cpu at \(name): \(Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1e6)s")
            dump(frameView, depth: 0)
        }

        // First choice: ask the window server for this window's pixels, which
        // is what is really on screen. An app may read its own windows.
        // Menu bar item windows carry numbers that are not window server ids.
        if let create = windowImage, let windowID = CGWindowID(exactly: window.windowNumber),
           let unmanaged = create(
               .null,
               CGWindowListOption.optionIncludingWindow.rawValue,
               windowID,
               CGWindowImageOption([.boundsIgnoreFraming, .bestResolution]).rawValue
           ) {
            let image = unmanaged.takeRetainedValue()
            if image.width > 1 {
                write(image, name: name, dir: dir, method: "window server")
                return
            }
        }

        // Fallback: render the layer tree (misses some SwiftUI layers).
        guard let layer = frameView.layer else {
            log("capture \(name): window has no layer")
            return
        }
        let scale = window.backingScaleFactor
        let size = frameView.bounds.size
        guard let context = CGContext(
            data: nil,
            width: Int(size.width * scale),
            height: Int(size.height * scale),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return }
        context.scaleBy(x: scale, y: scale)
        context.setFillColor(window.effectiveAppearance.name == .darkAqua
            ? CGColor(gray: 0.16, alpha: 1) : CGColor(gray: 0.96, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        layer.render(in: context)
        guard let image = context.makeImage() else { return }
        write(image, name: name, dir: dir, method: "layer render")
    }

    private static func dump(_ view: NSView, depth: Int) {
        guard depth < 14 else { return }
        let name = String(describing: type(of: view))
        log(String(repeating: "  ", count: depth) + "\(name.prefix(70)) \(view.frame.integral) hidden=\(view.isHidden) alpha=\(view.alphaValue)")
        for sub in view.subviews { dump(sub, depth: depth + 1) }
    }

    private static func write(_ image: CGImage, name: String, dir: URL, method: String) {
        let rep = NSBitmapImageRep(cgImage: image)
        if let data = rep.representation(using: .png, properties: [:]) {
            try? data.write(to: dir.appendingPathComponent("\(name).png"))
            log("capture \(name): ok (\(method))")
        }
    }

    /// CGWindowListCreateImage is unavailable to Swift in the current SDK,
    /// so it is looked up at run time. Debug builds only.
    private typealias CreateWindowImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
    private static let windowImage: CreateWindowImage? = {
        guard let handle = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_NOW),
              let symbol = dlsym(handle, "CGWindowListCreateImage") else { return nil }
        return unsafeBitCast(symbol, to: CreateWindowImage.self)
    }()

    /// The Sweeper window: not the menu bar item, its panel or Settings.
    private static var mainWindow: NSWindow? {
        NSApp.windows.first { $0.contentView != nil && !($0 is NSPanel) && $0.canBecomeMain && $0.identifier?.rawValue.hasPrefix("main") == true }
            ?? NSApp.windows.first { $0.contentView != nil && !($0 is NSPanel) && $0.canBecomeMain }
    }

    /// To stderr and to snapshot.log in the snapshot folder, which is where a
    /// copy opened by an update (with no terminal) leaves its lines.
    private static func log(_ message: String) {
        let line = Data("[snapshot] \(message)\n".utf8)
        FileHandle.standardError.write(line)
        guard let dir = ProcessInfo.processInfo.environment["SWEEPER_SNAPSHOT_DIR"], !dir.isEmpty else { return }
        let file = URL(fileURLWithPath: dir).appendingPathComponent("snapshot.log")
        if let handle = try? FileHandle(forWritingTo: file) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: line)
            try? handle.close()
        } else {
            try? line.write(to: file)
        }
    }

    private static func pause(_ seconds: Double) async {
        try? await Task.sleep(for: .seconds(seconds))
    }

    private static func waitUntil(timeout: Double, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            await pause(0.5)
        }
    }
}

/// The shape `mo clean --dry-run` and `mo optimize --dry-run` print without
/// a terminal (Mole 1.70.0). Sizes and names are made up.
private enum Samples {
    static let clean = """

    Clean Your Mac

    Dry Run Mode, Preview only, no deletions

    ◎ System caches need sudo, run sudo -v && mo clean --dry-run for full preview

    ⚙ Apple Silicon | Free space: 362.27GB

    ➤ User essentials
      ○ User app cache · 27 items, 729.6MB dry
      ○ User app logs · 12 items, 48.2MB dry
      ◎ Trash · skipped, grant Full Disk Access to your terminal

    ➤ Browsers
      ○ Chrome cache · 3 items, 1.1GB dry
      ○ Safari cache · 2 items, 214.0MB dry

    ➤ Cloud & Office
      ✓ Nothing to clean

    ➤ Developer tools
      ○ Xcode DerivedData · 14 items, 6.4GB dry
      ○ npm cache · 1 item, 812.5MB dry
      ○ Homebrew cache · 9 items, 640.0MB dry

    ➤ Applications
      ○ Slack cache · 4 items, 380.2MB dry
      ✓ Nothing else to clean

    ➤ Large files
      ⊙ Gradle caches · 14.27GB · ~/.gradle/caches
        Review it yourself; Mole does not remove it automatically


    ======================================================================
    Dry run complete - no changes made
    Potential space: 16.20GB · 209 items
    Detailed file list: /Users/me/.config/mole/clean-list.txt
    ======================================================================

    """

    static let optimize = """
    Optimize
    ○ DRY RUN MODE, No files will be modified

    ⚙ System  26/32 GB RAM | 562/926 GB Disk | Uptime 0d

    Performance diagnosis
      ◎ Memory pressure: swap 2.92GB of 3.22GB used (90%), 36% free
        dart                        4.33GB
        java                        845.0MB

    ➤ DNS cache
      ○ Would flush DNS cache

    ➤ LaunchServices
      ○ Would rebuild LaunchServices database

    ➤ Shared File Lists
      - Shared file lists not readable (check directory permissions and Full Disk Access)

    ➤ Login Items
      ◎ Failed to inspect login items

    ======================================================================
    Dry Run Complete, No Changes Made
    Would apply 2 optimizations
    Run without --dry-run to apply these changes
    ======================================================================
    """

    /// `mo uninstall --list` without a terminal; made-up apps.
    static let apps = """
    [
      {"name": "Retro Arcade", "bundle_id": "com.example.retroarcade", "source": "App", "uninstall_name": "Retro Arcade", "path": "/Applications/Retro Arcade.app", "size": "1.24GB"},
      {"name": "Photo Slicer", "bundle_id": "com.example.photoslicer", "source": "App", "uninstall_name": "Photo Slicer", "path": "/Applications/Photo Slicer.app", "size": "412.6MB"},
      {"name": "Markdown Pad", "bundle_id": "com.example.markdownpad", "source": "Homebrew", "uninstall_name": "markdown-pad", "path": "/Applications/Markdown Pad.app", "size": "182.5MB"},
      {"name": "Weather Dock", "bundle_id": "com.example.weatherdock", "source": "App", "uninstall_name": "Weather Dock", "path": "/Applications/Weather Dock.app", "size": "36.8MB"},
      {"name": "Steam Game", "bundle_id": "com.example.steamgame", "source": "App", "uninstall_name": "Steam Game", "path": "/Users/me/Applications/Steam Game.app", "size": "N/A (Steam-managed)"},
      {"name": "Code Editor", "bundle_id": "com.example.codeeditor", "source": "Homebrew", "uninstall_name": "code-editor", "path": "/Applications/Code Editor.app", "size": "968.3MB"},
      {"name": "Clipboard Kit", "bundle_id": "com.example.clipboardkit", "source": "App", "uninstall_name": "Clipboard Kit", "path": "/Applications/Clipboard Kit.app", "size": "18.1MB"}
    ]
    """

    static let uninstallPlan = """

    ○ DRY RUN MODE, preview only, no deletions
    ◎ Matched 2 apps
    1. Retro Arcade  |  Last: 2 years ago
    2. Markdown Pad  |  Last: 8 months ago

    Files to be removed:

    ◎ Retro Arcade , 1.24GB
      ✓ /Applications/Retro Arcade.app , 1.20GB
      ✓ ~/Library/Caches/com.example.retroarcade , 38.2MB
      ✓ ~/Library/Preferences/com.example.retroarcade.plist , 4KB
      ✓ ~/Library/Saved Application State/com.example.retroarcade.savedState , 12KB
      ◎ Review only: ~/Library/Application Support/Arcade Shared

    ◎ Markdown Pad [Brew] , 182.5MB
      ✓ /Applications/Markdown Pad.app , 180.1MB
      ✓ ~/Library/Logs/Markdown Pad , 2.4MB

    Personal data kept:
      ⊙ ~/Library/Application Support/Retro Arcade
      ⊙ ~/Library/Containers/com.example.markdownpad

    Dry run complete, no changes made
    """

    static let purge = """

    Purge Project Artifacts

    ○ DRY RUN MODE, preview only, no deletions

    ✓ [DRY RUN] ~/Projects/rust-cli/target, 1.84GB
    ✓ [DRY RUN] ~/Projects/web-shop/node_modules, 612.4MB
    ✓ [DRY RUN] ~/Projects/ml-sandbox/.venv, 488.9MB
    ✓ [DRY RUN] [cloud] ~/Library/Mobile Documents/com~apple~CloudDocs/notes-app/node_modules, 214.0MB
    ✓ [DRY RUN] ~/Projects/old-site/dist, 12.3MB

    ======================================================================
    Dry run complete - no changes made
    Would free approximately: 3.17GB | Items: 5 | Free: 346.18GB
    ======================================================================

    """

    /// One page of the installer menu, as Mole draws it without a terminal.
    static let installer = """
    ○ DRY RUN MODE, preview only, no deletions
    Select Installers to Remove - 4 found
    ➤ ○ Retro-Arcade-2.3.dmg                     1.24GB | Downloads
      ○ PhotoSlicer_4.1.zip                      310.2MB | Desktop
      ○ MarkdownPad-Setup.pkg                    96.4MB | Downloads
      ○ printer-driver-2025.pkg                  42.0MB | Downloads
    ↑↓ Navigate  |  Space Select  |  Enter Confirm  |  Q Quit
    """

    static let slim = """

    ○ DRY RUN MODE, preview only, no deletions

      Code Editor                 232.8MB
      Photo Slicer                 98.1MB
      Clipboard Kit                 6.4MB

    3 apps, 337.3MB of Intel code
    """

    static let external = """

    Clean External Volume
    /Volumes/Backup Drive

    Dry Run Mode, Preview only, no deletions

    ➤ External volume
      ○ External volume cleanup · Backup Drive, 9.6MB dry

    ======================================================================
    Dry run complete - no changes made
    Potential space: 9.6MB · 1204 items
    ======================================================================

    """
}
#endif
