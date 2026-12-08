import AppKit
import SwiftUI

/// Projects > Folders…: the folders Mole looks in for projects, the same
/// list `mo purge --paths` edits in Terminal.
struct ProjectFoldersSheet: View {
    /// The Projects run; the list stays as it is while it runs.
    let session: CommandSession

    @Environment(\.dismiss) private var dismiss
    @State private var original = ProjectFolderList()
    @State private var list = ProjectFolderList()
    @State private var selection: Int?
    @State private var loadError: String?
    @State private var saveError: String?
    @State private var note: String?

    private let home = NSHomeDirectory()

    private var isLocked: Bool { session.isRunning || loadError != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Project Folders")
                .font(.title3.weight(.semibold))
            Text("Mole looks for build and dependency folders in the projects inside these folders. Clean uses the same list for project caches.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let loadError {
                Banner(style: .warning, text: loadError)
            } else if session.isRunning {
                Banner(style: .info, text: "mo purge is running. Change the folders when it has finished.")
            }

            List(selection: $selection) {
                ForEach(Array(list.paths.enumerated()), id: \.offset) { index, path in
                    row(path).tag(index)
                }
            }
            .listStyle(.bordered(alternatesRowBackgrounds: true))
            .frame(height: 220)
            .overlay {
                if list.paths.isEmpty, loadError == nil {
                    Text("No folders. On its next scan Mole finds the folders that hold projects on its own and saves them here.")
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                        .padding(30)
                }
            }

            HStack(spacing: 6) {
                Button {
                    add()
                } label: {
                    Image(systemName: "plus").frame(width: 14)
                }
                .help("Add folders")
                Button {
                    if let selection { list.removePath(at: selection) }
                    selection = nil
                    note = nil
                } label: {
                    Image(systemName: "minus").frame(width: 14)
                }
                .disabled(selection == nil)
                .help("Remove the selected folder from the list; nothing on disk changes")
                if let note {
                    Text(note)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                Button("Use Mole's Defaults") {
                    list.removeAllPaths()
                    selection = nil
                    note = nil
                }
                .disabled(list.paths.isEmpty)
                .help("Empty the list, so Mole finds project folders on its own again")
            }
            .disabled(isLocked)

            Text("Saved in ~/.config/mole/purge_paths, the file mo purge --paths edits.")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(isLocked || list == original)
            }
        }
        .padding(20)
        .frame(width: 540)
        .onAppear(perform: load)
        .alert("Could not save the folders", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(saveError ?? "")
        }
    }

    private func row(_ written: String) -> some View {
        let path = ProjectFolderList.expand(written, home: home)
        return HStack(spacing: 8) {
            Image(systemName: "folder")
                .foregroundStyle(.secondary)
            Text(written)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            if ProjectFolderFile.exists(path, home: home) == false {
                Text("Not found")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .help("Mole skips a folder that does not exist")
            }
        }
        .help(path)
        .contextMenu {
            Button("Show in Finder") { Finder.reveal(path) }
        }
    }

    private func load() {
        do {
            let loaded = try ProjectFolderFile.load() ?? ProjectFolderList()
            original = loaded
            list = loaded
            loadError = nil
        } catch {
            loadError = "Could not read ~/.config/mole/purge_paths (\(error.localizedDescription)). It stays as it is; fix it with Edit Project Folders in Terminal."
        }
    }

    private func add() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = false
        panel.prompt = "Add"
        panel.message = "Choose folders that hold your projects"
        panel.directoryURL = URL(fileURLWithPath: home)
        guard panel.runModal() == .OK else { return }
        var skipped: [String] = []
        for url in panel.urls {
            let path = url.standardizedFileURL.path
            if !list.add(path, home: home) {
                skipped.append(ProjectFolderList.written(path, home: home))
            }
        }
        note = skipped.isEmpty ? nil : "Already listed: \(skipped.joined(separator: ", "))"
        selection = nil
    }

    private func save() {
        do {
            try ProjectFolderFile.save(list)
            dismiss()
        } catch {
            saveError = error.localizedDescription
        }
    }
}
