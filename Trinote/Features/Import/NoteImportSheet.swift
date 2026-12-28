import SwiftUI
import UniformTypeIdentifiers

/// Which note the Import sheet puts the new notes under.
struct NoteImportRequest: Identifiable {
    let parent: NoteItem
    var id: String { parent.noteId }

    static var menuTitle: String {
        String(localized: "Import into Note…", comment: "Tree menu: make sub-notes of this note from files")
    }

    static let menuSystemImage = "square.and.arrow.down.on.square"
}

/// Import into Note…: picks files, asks for Trilium's options and shows how far the server has got.
struct NoteImportSheet: View {
    let request: NoteImportRequest
    /// The last note made, once the import is done and the sheet is closing.
    let onImported: (NoteItem) -> Void

    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @State private var files: [PickedFile] = []
    @State private var options = NoteImportOptions()
    @State private var showsFilePicker = false
    @State private var progress: NoteImporter.Progress?
    @State private var runningFile: PickedFile?
    @State private var task: Task<Void, Never>?
    @State private var failure: Failure?

    private struct PickedFile: Identifiable, Equatable {
        let url: URL
        let size: Int?
        var id: URL { url }
        var name: String { url.lastPathComponent }
    }

    private struct Failure {
        let fileName: String?
        let reason: String
    }

    private var isRunning: Bool { progress != nil }

    var body: some View {
        NavigationStack {
            Form {
                if let progress {
                    Section {
                        NoteImportProgressRow(progress: progress, fileName: runningFile?.name)
                    }
                } else {
                    filesSection
                    if !files.isEmpty {
                        NoteImportOptionsSections(options: $options, fileNames: files.map(\.name), serverInfo: appState.serverAppInfo)
                    }
                }
            }
            .navigationTitle(String(localized: "Import", comment: "Import sheet title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel", comment: "Dismiss sheet")) {
                        task?.cancel()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Import", comment: "Import sheet: start the import")) { runImport() }
                        .disabled(files.isEmpty || isRunning || !appState.isOnline)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled(isRunning)
        .fileImporter(isPresented: $showsFilePicker, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): add(urls)
            case .failure(let error): failure = Failure(fileName: nil, reason: error.localizedDescription)
            }
        }
        .alert(
            String(localized: "Couldn’t Import", comment: "Share import failure title"),
            isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } }),
            presenting: failure
        ) { _ in
            Button(String(localized: "OK", comment: "Dismiss alert"), role: .cancel) {}
        } message: { failure in
            Text(verbatim: [failure.fileName, failure.reason].compactMap { $0 }.joined(separator: "\n"))
        }
        .onDisappear { task?.cancel() }
        .onReceive(NotificationCenter.default.publisher(for: .trinoteWillSwitchServerProfile)) { _ in dismiss() }
    }

    private var filesSection: some View {
        Section {
            ForEach(files) { file in
                HStack {
                    Text(file.name).lineLimit(2).truncationMode(.middle)
                    Spacer(minLength: 8)
                    if let size = file.size {
                        Text(Int64(size), format: .byteCount(style: .file)).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            .onDelete { files.remove(atOffsets: $0) }
            Button { showsFilePicker = true } label: {
                Label(
                    files.isEmpty
                        ? String(localized: "Choose Files…", comment: "Import sheet: open the file picker")
                        : String(localized: "Add Files…", comment: "Import sheet: open the file picker again"),
                    systemImage: "folder"
                )
            }
        } header: {
            Text(request.parent.uiTitle(forProtectedSessionActive: appState.protectedSessionActive))
        } footer: {
            Text(footer)
        }
    }

    private var footer: String {
        guard appState.isOnline else {
            return String(localized: "Connect to the server to import.", comment: "Import sheet: the server makes the notes")
        }
        var lines: [String] = []
        if files.isEmpty {
            lines.append(TriliumServerCompatibility.usesV0109(appState.serverAppInfo)
                ? String(
                    localized: "Trilium exports, ZIP, Markdown, HTML, Evernote (ENEX), OPML, Samsung Notes, Excel, CSV, pictures and other files.",
                    comment: "Import sheet: what can be imported"
                )
                : String(
                    localized: "Trilium exports, ZIP, Markdown, HTML, Evernote (ENEX), OPML, Excel, CSV, pictures and other files.",
                    comment: "Import sheet: what can be imported"
                ))
        }
        if request.parent.isProtected, !appState.protectedSessionActive {
            lines.append(String(
                localized: "Protected notes are locked, so the imported notes will not be protected.",
                comment: "Import sheet: importing into a protected note while protected notes are locked"
            ))
        }
        return lines.joined(separator: "\n\n")
    }

    private func add(_ urls: [URL]) {
        for url in urls where !files.contains(where: { $0.url == url }) {
            let isScoped = url.startAccessingSecurityScopedResource()
            defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
            files.append(PickedFile(url: url, size: try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize))
        }
    }

    /// The files go up one after the other, as Trilium's page sends them. Each leaves the list once it is in, so that
    /// after a failure Import goes on with the rest.
    private func runImport() {
        guard !isRunning, !files.isEmpty else { return }
        progress = .preparing
        task = Task {
            let importer = NoteImporter(appState: appState)
            let taskId = NoteImporter.newTaskId()
            var importedId: String?
            var problem: Failure?
            while let file = files.first {
                runningFile = file
                do {
                    importedId = try await importer.importFile(
                        file.url, name: file.name, into: request.parent.noteId, options: options,
                        taskId: taskId, isLast: files.count == 1
                    ) { if !Task.isCancelled { progress = $0 } }
                } catch {
                    if !Task.isCancelled { problem = Failure(fileName: file.name, reason: NoteImporter.message(for: error)) }
                    break
                }
                if Task.isCancelled { break }
                files.removeFirst()
            }
            let note: NoteItem? = if let importedId { await importer.fetchImportedNote(importedId) } else { nil }
            progress = nil
            runningFile = nil
            guard !Task.isCancelled else { return }
            if let problem {
                failure = problem
            } else {
                dismiss()
                if let note { onImported(note) }
            }
        }
    }
}
