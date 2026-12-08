import SwiftUI

/// Every path the last `mo clean --dry-run` would remove, grouped by section.
struct CleanListView: View {
    let list: CleanList
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private var filtered: [CleanList.Section] {
        guard !query.isEmpty else { return list.sections }
        return list.sections.compactMap { section in
            let items = section.items.filter { $0.path.localizedCaseInsensitiveContains(query) }
            return items.isEmpty ? nil : CleanList.Section(id: section.id, title: section.title, items: items)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Files the preview would remove").font(.headline)
                    Text("\(list.itemCount) paths\(list.generated.map { " · previewed \($0)" } ?? "")")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                TextField("Filter paths", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 220)
            }
            .padding(16)
            Divider()
            List {
                ForEach(filtered) { section in
                    Section {
                        ForEach(section.items) { item in
                            HStack {
                                Text(Format.shortPath(item.path))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .help(item.path)
                                Spacer()
                                Text(item.size ?? "")
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                            .contextMenu {
                                Button("Reveal in Finder") { Finder.reveal(item.path) }
                                Button("Copy Path") { Finder.copy(item.path) }
                            }
                        }
                    } header: {
                        Text("\(section.title) (\(section.items.count))")
                    }
                }
            }
            Divider()
            HStack {
                Text("To keep something, add it with Edit Whitelist in Terminal.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(minWidth: 720, minHeight: 520)
    }
}
