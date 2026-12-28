import SwiftUI

/// Excalidraw's public libraries, each added to the canvas's library with a tap. libraries.excalidraw.com is
/// contacted only while this is open.
struct CanvasLibraryBrowserView: View {
    /// Adds a library file (its JSON) to the canvas.
    let onAdd: (String) async -> Bool

    private enum Phase {
        case loading, failed
        case loaded(PublicCanvasLibrary.Catalog)
    }

    @Environment(\.dismiss) private var dismiss
    @State private var phase = Phase.loading
    @State private var search = ""
    @State private var added: Set<String> = []
    @State private var adding: Set<String> = []
    @State private var failed: Set<String> = []

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(String(localized: "Libraries", comment: "Canvas editor: browser of Excalidraw's public libraries"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(String(localized: "Done", comment: "Close a screen")) { dismiss() }
                    }
                }
        }
        .task { await load() }
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .loading:
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed:
            ContentUnavailableView {
                Label(String(localized: "Couldn’t Load the Libraries", comment: "Canvas library browser: error title"), systemImage: "exclamationmark.triangle")
            } description: {
                Text(String(localized: "Check the connection to libraries.excalidraw.com, then try again.", comment: "Canvas library browser: error"))
            } actions: {
                Button(String(localized: "Try Again", comment: "Retry after an error")) { Task { await load() } }
            }
        case .loaded(let catalog):
            let shown = PublicCanvasLibrary.matching(search, in: catalog.libraries)
            List {
                Section {
                    ForEach(shown) { row($0, downloads: catalog.downloads[$0.statsKey]) }
                } footer: {
                    Text(String(localized: "From libraries.excalidraw.com, where libraries are shared and published.", comment: "Canvas library browser: where the list comes from"))
                }
            }
            .overlay { if shown.isEmpty { ContentUnavailableView.search(text: search) } }
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: Text(String(localized: "Search Libraries", comment: "Canvas library browser: search field")))
        }
    }

    private func row(_ library: PublicCanvasLibrary, downloads: Int?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            AsyncImage(url: library.previewURL) { image in
                image.resizable().aspectRatio(contentMode: .fit)
            } placeholder: {
                Color.clear
            }
            .frame(maxWidth: .infinity)
            .frame(height: 130)
            .padding(8)
            // The previews are drawn for white paper.
            .background(Color.white, in: RoundedRectangle(cornerRadius: 8))
            .accessibilityHidden(true)

            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(library.name).font(.headline)
                    details(library, downloads: downloads).font(.caption).foregroundStyle(.secondary)
                    if let description = library.description, !description.isEmpty {
                        Text(description).font(.subheadline).foregroundStyle(.secondary).lineLimit(4)
                    }
                    if failed.contains(library.id) {
                        Text(String(localized: "The library couldn’t be added.", comment: "Canvas library browser: error for one library"))
                            .font(.caption).foregroundStyle(.red)
                    }
                }
                Spacer(minLength: 0)
                addButton(library)
            }
        }
        .padding(.vertical, 4)
    }

    private func details(_ library: PublicCanvasLibrary, downloads: Int?) -> Text {
        var parts = [(library.authors ?? []).map(\.name).joined(separator: ", ")].filter { !$0.isEmpty }
        if let downloads {
            parts.append(String(localized: "\(downloads) downloads", comment: "Canvas library browser: how often a library was downloaded"))
        }
        return Text(parts.joined(separator: " · "))
    }

    @ViewBuilder
    private func addButton(_ library: PublicCanvasLibrary) -> some View {
        if added.contains(library.id) {
            Label(String(localized: "Added", comment: "Canvas library browser: the library was added"), systemImage: "checkmark")
                .font(.subheadline).foregroundStyle(.secondary)
        } else if adding.contains(library.id) {
            ProgressView()
        } else {
            Button(String(localized: "Add", comment: "Canvas library browser: add this library to the canvas")) { Task { await add(library) } }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(.primary)
        }
    }

    private func load() async {
        if case .loaded = phase { return }
        phase = .loading
        do {
            phase = .loaded(try await PublicCanvasLibrary.loadCatalog())
        } catch {
            if !Task.isCancelled { phase = .failed }
        }
    }

    private func add(_ library: PublicCanvasLibrary) async {
        adding.insert(library.id)
        failed.remove(library.id)
        defer { adding.remove(library.id) }
        guard let file = try? await library.download(), await onAdd(file) else {
            failed.insert(library.id)
            return
        }
        added.insert(library.id)
    }
}
