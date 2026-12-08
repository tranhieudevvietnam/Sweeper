import AppKit
import SwiftUI

/// The Software Update window: what a check found, the release notes, and
/// the download and install progress.
struct UpdateView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let updater = model.updater
        HStack(alignment: .top, spacing: 16) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 64, height: 64)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 12) {
                content(updater)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(20)
        .frame(width: 560)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func content(_ updater: UpdateModel) -> some View {
        let current = updater.currentVersion?.description ?? "?"
        let offered = updater.availableVersion?.description ?? "?"
        switch updater.phase {
        case .idle, .checking:
            title("Checking for updates…")
            ProgressView().progressViewStyle(.linear)
            buttons {
                Spacer()
                Button("Cancel") { model.closeUpdateWindow() }
                    .keyboardShortcut(.cancelAction)
            }

        case .upToDate:
            title("Sweeper is up to date")
            Text("Version \(current) is the newest release.")
                .foregroundStyle(.secondary)
            buttons {
                Spacer()
                Button("OK") { model.closeUpdateWindow() }
                    .keyboardShortcut(.defaultAction)
            }

        case let .failed(heading, message):
            title(heading)
            Text(message)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            buttons {
                if let page = updater.releasePage {
                    Button("Open Release Page") { NSWorkspace.shared.open(page) }
                }
                Spacer()
                Button("Try Again") { Task { await updater.check(userInitiated: true) } }
                    .disabled(!updater.isConfigured)
                Button("OK") { model.closeUpdateWindow() }
                    .keyboardShortcut(.defaultAction)
            }

        case .available:
            if let release = updater.release {
                available(release, updater: updater, current: current, offered: offered)
            }

        case let .downloading(received, total):
            title("Downloading Sweeper \(offered)…")
            ProgressView(value: Double(received), total: Double(max(total, 1)))
                .progressViewStyle(.linear)
            Text("\(Format.bytes(Double(received))) of \(Format.bytes(Double(total)))")
                .font(.callout)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            buttons {
                Spacer()
                Button("Cancel") { updater.cancelDownload() }
                    .keyboardShortcut(.cancelAction)
            }

        case .installing:
            title("Installing Sweeper \(offered)…")
            ProgressView().progressViewStyle(.linear)
            Text("Checking the download and its signature, then putting it in place of this copy.")
                .font(.callout)
                .foregroundStyle(.secondary)

        case .relaunching:
            title("Relaunching Sweeper…")
            ProgressView().progressViewStyle(.linear)
        }
    }

    @ViewBuilder
    private func available(_ release: UpdateRelease, updater: UpdateModel, current: String, offered: String) -> some View {
        title("Sweeper \(offered) is available")
        Text(subtitle(release, current: current))
            .foregroundStyle(.secondary)
        if let notes = release.body, !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            ReleaseNotesView(markdown: notes)
        }
        let blocker = updater.installBlocker(busyCommand: model.busyCommand)
        if let blocker {
            Label(blocker, systemImage: "exclamationmark.triangle.fill")
                .font(.callout)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Text("Sweeper quits, installs the new version in its place and opens it again.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        buttons {
            Button("Skip This Version") {
                updater.skip()
                model.closeUpdateWindow()
            }
            Spacer()
            Button("Later") { model.closeUpdateWindow() }
                .keyboardShortcut(.cancelAction)
            if UpdateInstaller.blocker(for: Bundle.main.bundleURL) != nil {
                // This copy cannot replace itself: the disk image is the way.
                Button("Open Release Page") { NSWorkspace.shared.open(release.htmlUrl) }
                    .keyboardShortcut(.defaultAction)
            } else {
                Button("Install and Relaunch") { updater.install(app: model) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(blocker != nil)
            }
        }
    }

    private func subtitle(_ release: UpdateRelease, current: String) -> String {
        var text = "You have \(current)."
        if let date = release.publishedAt {
            text += " Released \(date.formatted(date: .abbreviated, time: .omitted))."
        }
        return text
    }

    private func title(_ text: String) -> some View {
        Text(text).font(.title3.weight(.semibold))
    }

    /// A row of buttons; a Spacer inside decides what sits on the left.
    private func buttons<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack {
            content()
        }
        .padding(.top, 4)
    }
}

/// A release's Markdown notes, drawn with the few blocks GitHub notes use.
/// The box fits short notes and scrolls long ones.
struct ReleaseNotesView: View {
    let markdown: String
    @State private var contentHeight: CGFloat = 120

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(ReleaseNotes.blocks(markdown).enumerated()), id: \.offset) { _, block in
                    view(for: block)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(GeometryReader { proxy in
                Color.clear.preference(key: ContentHeight.self, value: proxy.size.height)
            })
        }
        .onPreferenceChange(ContentHeight.self) { contentHeight = $0 }
        .frame(height: min(max(contentHeight, 44), 260))
        .background(.background, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
    }

    private struct ContentHeight: PreferenceKey {
        static let defaultValue: CGFloat = 0
        static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
            value = max(value, nextValue())
        }
    }

    @ViewBuilder
    private func view(for block: ReleaseNotes.Block) -> some View {
        switch block {
        case let .heading(text):
            Text(ReleaseNotes.inline(text))
                .font(.headline)
                .padding(.top, 2)
        case let .bullet(marker, text):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(marker).monospacedDigit()
                Text(ReleaseNotes.inline(text))
                    .fixedSize(horizontal: false, vertical: true)
            }
        case let .code(text):
            Text(text)
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
        case let .paragraph(text):
            Text(ReleaseNotes.inline(text))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Settings > Updates.
struct UpdateSettingsSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var updater = model.updater
        Section {
            Toggle("Check for updates automatically", isOn: $updater.automaticChecks)
                .disabled(!updater.isConfigured)
            LabeledContent("Version") {
                Text(versionText).monospacedDigit()
            }
            LabeledContent("Last checked") {
                Text(updater.lastChecked.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "Never")
            }
            HStack {
                if let version = updater.availableVersion {
                    Button("Sweeper \(version.description) is available") { model.showUpdateWindow() }
                        .buttonStyle(.link)
                }
                Spacer()
                Button("Check Now") { model.checkForUpdates() }
                    .disabled(!updater.isConfigured || updater.isWorking)
            }
        } header: {
            Text("Updates")
        } footer: {
            Text(footer(updater))
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var versionText: String {
        let version = AppVersion.current?.description ?? "?"
        return AppVersion.currentBuild.map { "\(version) (\($0))" } ?? version
    }

    private func footer(_ updater: UpdateModel) -> String {
        guard updater.isConfigured, let repository = UpdateFeed.repository else {
            return "This copy of Sweeper was built without a GitHub repository, so it cannot check for updates."
        }
        return "Once a day, Sweeper asks GitHub whether \(repository) has a newer release. Nothing is downloaded until you click Install, and an update is installed only if it matches GitHub's checksum and its signature is intact."
    }
}
