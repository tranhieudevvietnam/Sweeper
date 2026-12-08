import AppKit
import SwiftUI

@main
struct SweeperApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model: AppModel

    init() {
        let model = AppModel()
        _model = State(initialValue: model)
        AppDelegate.model = model
    }

    var body: some Scene {
        Window("Sweeper", id: "main") {
            RootView()
                .environment(model)
                .frame(minWidth: 900, minHeight: 600)
        }
        .defaultSize(width: 1120, height: 760)
        // Without this the window follows the content's size: a report or
        // scan result can grow it past the screen, which leaves it blank.
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { model.checkForUpdates() }
                    .disabled(!model.updater.isConfigured)
            }
            CommandMenu("Tools") {
                Button("Uninstall Apps in Terminal") { model.openInTerminal(["uninstall"]) }
                Button("Purge Project Artifacts in Terminal") { model.openInTerminal(["purge"]) }
                Divider()
                Button("Full Clean with System Caches in Terminal") { model.openInTerminal(["clean"]) }
                Button("Edit Clean Whitelist in Terminal") { model.openInTerminal(["clean", "--whitelist"]) }
                Button("Edit Optimize Whitelist in Terminal") { model.openInTerminal(["optimize", "--whitelist"]) }
                // The copy inside the app updates with the app.
                if model.cli?.isBundled != true {
                    Divider()
                    Button("Update Mole in Terminal") { model.openInTerminal(["update"]) }
                }
            }
        }

        Settings {
            SettingsView()
                .environment(model)
        }

        // Removing the item from the menu bar (Command-drag) turns the
        // setting off as well.
        MenuBarExtra(isInserted: Binding(get: { model.showInMenuBar }, set: { model.showInMenuBar = $0 })) {
            MenuBarPanel()
                .environment(model)
        } label: {
            MenuBarLabel(model: model)
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor static var model: AppModel?

    @MainActor
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        observeWindows()
        #if DEBUG
        // A snapshot pass runs in the background: never take the user's focus.
        if let model = Self.model, DebugSnapshots.runIfRequested(model: model) { return }
        #endif
        NSApp.activate(ignoringOtherApps: true)
    }

    /// With the menu bar item on, closing the window leaves Sweeper running
    /// there; otherwise it quits like a single-window app.
    @MainActor
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !(Self.model?.showInMenuBar ?? false)
    }

    /// Opening Sweeper again from Finder, Spotlight or Launchpad while it
    /// lives in the menu bar brings its window back.
    @MainActor
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        // SwiftUI does not reopen a closed Window scene by itself.
        guard !hasVisibleWindows, let model = Self.model, model.openMainWindowAction != nil else { return true }
        model.showMainWindow()
        return false
    }

    /// Living in the menu bar, Sweeper hides its Dock icon while it has no
    /// window open, and shows it again when one opens.
    @MainActor
    private func observeWindows() {
        let center = NotificationCenter.default
        center.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { note in
            // Only the number: the window may be gone once this runs.
            let closing = (note.object as? NSWindow)?.windowNumber
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard Self.model?.showInMenuBar == true else { return }
                    let open = NSApp.windows.filter { $0.windowNumber != closing && Self.isAppWindow($0) && $0.isVisible }
                    if open.isEmpty { NSApp.setActivationPolicy(.accessory) }
                }
            }
        }
        center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { note in
            MainActor.assumeIsolated {
                guard let window = note.object as? NSWindow, Self.isAppWindow(window),
                      NSApp.activationPolicy() != .regular else { return }
                NSApp.setActivationPolicy(.regular)
            }
        }
    }

    /// The main and Settings windows, not the menu bar item or its panel.
    @MainActor
    private static func isAppWindow(_ window: NSWindow) -> Bool {
        !(window is NSPanel) && window.canBecomeMain
    }

    /// mo runs in its own process group, so it would outlive the app. Ask
    /// before quitting mid-run, and stop it the way Ctrl-C does.
    @MainActor
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model = Self.model else { return .terminateNow }
        if let busy = model.busyCommand {
            let alert = NSAlert()
            alert.messageText = "mo \(busy) is still running"
            alert.informativeText = "Quitting stops it after the item it is working on. Mole keeps everything it has not reached yet."
            alert.addButton(withTitle: "Stop and Quit")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        }
        model.stopEverything()
        guard model.busyCommand != nil else { return .terminateNow }
        // Give mo time to finish its interrupt handling and summary; quitting
        // at once would close its output pipe mid-cleanup.
        Task { @MainActor in
            let deadline = Date().addingTimeInterval(8)
            while model.busyCommand != nil && Date() < deadline {
                try? await Task.sleep(for: .milliseconds(200))
            }
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
