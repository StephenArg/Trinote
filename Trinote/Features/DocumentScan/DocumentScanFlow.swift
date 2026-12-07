import SwiftUI
import UIKit

/// Scan Document (the tree's ⋯ menu): Apple's scanner, then the note picker for the place, then a name, then a new
/// PDF file note there with the recognised text under each page. Made on the server when it answers, otherwise on
/// the device for the creation queue to upload, as shared files are.
enum DocumentScan {
    static let mime = "application/pdf"

    /// "Scan 7 Dec 2026 at 15:30", in the phone's own date and time format.
    static func defaultTitle(at date: Date = .now) -> String {
        let stamp = date.formatted(date: .abbreviated, time: .shortened)
        return String(
            format: String(localized: "Scan %@", comment: "Document scan: default name of the new PDF note; %@ is the date and time"),
            stamp
        )
    }

    /// Makes the PDF file note under `parentNoteId`.
    @MainActor
    static func createNote(
        pdf: Data,
        title: String,
        parentNoteId: String,
        appState: AppState
    ) async throws -> SharedImportImporter.Result {
        guard let profileId = appState.activeProfile?.id else { throw APIError.unauthorized }
        let content = SharedImportImporter.ContentNote(
            noteType: .file,
            mime: mime,
            filename: OfficeMimeTypes.filename(fromTitle: title, mime: mime),
            data: pdf
        )
        if appState.isOnline, let client = appState.client, !parentNoteId.isOfflineLocalNoteId {
            return try await SharedImportImporter.createContentNoteOnServer(
                content,
                title: title,
                parentNoteId: parentNoteId,
                client: client,
                persistence: PersistenceManager.shared,
                serverProfileId: profileId
            )
        }
        return try SharedImportImporter.queueContentNote(
            content,
            title: title,
            parentNoteId: parentNoteId,
            persistence: PersistenceManager.shared,
            serverProfileId: profileId
        )
    }
}

extension View {
    /// The Scan Document steps, started by setting `isScanning`. `onCreated` opens the new note.
    func documentScanFlow(isScanning: Binding<Bool>, onCreated: @escaping (NoteNavItem) -> Void) -> some View {
        modifier(DocumentScanFlowModifier(isScanning: isScanning, onCreated: onCreated))
    }
}

private struct DocumentScanFlowModifier: ViewModifier {
    @Binding var isScanning: Bool
    let onCreated: (NoteNavItem) -> Void

    @Environment(AppState.self) private var appState
    /// The PDF, built while the user picks a place and names it.
    @State private var pdfTask: Task<Data, Error>?
    @State private var showsPicker = false
    @State private var parent: (id: String, title: String)?
    @State private var showsNamePrompt = false
    @State private var name = ""
    @State private var isCreating = false
    @State private var errorMessage: String?

    func body(content: Content) -> some View {
        content
            .fullScreenCover(isPresented: $isScanning, onDismiss: scannerDismissed) {
                DocumentScannerView(
                    onFinish: { pages in
                        pdfTask = Task { try await ScannedPDFBuilder.makePDF(from: pages) }
                        name = DocumentScan.defaultTitle()
                        isScanning = false
                    },
                    onCancel: { isScanning = false },
                    onError: { error in
                        errorMessage = error.localizedDescription
                        isScanning = false
                    }
                )
                .ignoresSafeArea()
            }
            .sheet(isPresented: $showsPicker, onDismiss: pickerDismissed) {
                ParentPickerSheet(
                    navigationTitle: String(localized: "Scan Document", comment: "Document scan: place picker title"),
                    instruction: String(localized: "Choose where to put the scanned PDF.", comment: "Document scan: place picker instruction"),
                    topLevelButtonTitle: "",
                    showsTopLevelButton: false,
                    rootHeaderPlacementTitle: String(localized: "Add as root note", comment: "Share import: place note at top level"),
                    onPick: { parentNoteId, title, _ in
                        parent = (parentNoteId, title)
                        showsPicker = false
                    }
                )
                .environment(appState)
            }
            .alert(
                String(localized: "Name the PDF", comment: "Document scan: title of the prompt naming the new PDF note"),
                isPresented: $showsNamePrompt
            ) {
                TextField(String(localized: "Name", comment: "Document scan: placeholder of the PDF note's name field"), text: $name)
                Button(String(localized: "Cancel", comment: "Dismiss sheet"), role: .cancel) { reset() }
                Button(String(localized: "Create", comment: "Document scan: create the PDF note")) { create() }
            } message: {
                if let parent {
                    Text(String(
                        format: String(localized: "The PDF note goes in %@.", comment: "Document scan: name prompt message; %@ is the chosen parent note"),
                        parent.title
                    ))
                }
            }
            .alert(
                String(localized: "Couldn't Create PDF", comment: "Document scan: error alert title"),
                isPresented: Binding(get: { errorMessage != nil && !isScanning }, set: { if !$0 { errorMessage = nil } }),
                actions: { Button(String(localized: "OK", comment: "Dismiss alert"), role: .cancel) {} },
                message: { Text(errorMessage ?? "") }
            )
            .overlay {
                if isCreating { creatingHUD }
            }
    }

    private var creatingHUD: some View {
        ZStack {
            Color.black.opacity(0.15).ignoresSafeArea()
            VStack(spacing: 12) {
                ProgressView()
                Text(String(localized: "Creating PDF…", comment: "Document scan: shown while the PDF is built and uploaded"))
                    .font(.subheadline)
            }
            .padding(24)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    private func scannerDismissed() {
        EditorCameraCapture.endPortraitSession()
        if pdfTask != nil { showsPicker = true }
    }

    private func pickerDismissed() {
        if parent != nil { showsNamePrompt = true } else { reset() }
    }

    private func create() {
        guard let parent, let pdfTask else { return reset() }
        let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = typed.isEmpty ? DocumentScan.defaultTitle() : typed
        isCreating = true
        Task {
            defer {
                isCreating = false
                reset()
            }
            do {
                let pdf = try await pdfTask.value
                let result = try await DocumentScan.createNote(pdf: pdf, title: title, parentNoteId: parent.id, appState: appState)
                NotificationCenter.default.post(name: .trinoteTreeShouldRefresh, object: nil)
                appState.backgroundSyncPendingChanges()
                onCreated(NoteNavItem(noteId: result.noteId, title: result.title))
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func reset() {
        pdfTask?.cancel()
        pdfTask = nil
        parent = nil
        name = ""
    }
}
