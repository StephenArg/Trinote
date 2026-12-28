import Foundation
import UIKit
import UniformTypeIdentifiers

/// Imports files into a note through the server, which makes the notes as Trilium's own import does.
@MainActor
struct NoteImporter {
    enum Problem: LocalizedError, Equatable {
        case parentNotUploaded, stillRunning, tooLarge
        /// The server's reason, in its words.
        case refused(String)

        var errorDescription: String? {
            switch self {
            case .parentNotUploaded:
                String(localized: "This note hasn't reached the server yet. Try again once it has synced.", comment: "Import into a note that was made offline")
            case .stillRunning:
                String(
                    localized: "The connection ended before the import was finished. The server may still be working on it, so check for the notes before you try again.",
                    comment: "Import: the file was sent, but no answer came"
                )
            case .tooLarge:
                String(localized: "The file is larger than your server accepts.", comment: "Import refused because of the file's size")
            case .refused(let reason):
                reason
            }
        }
    }

    enum Progress: Equatable {
        /// Reading the file, which may have to come from iCloud first.
        case preparing
        /// A share of the file, 0 to 1.
        case uploading(Double)
        /// Notes made so far, of all of them when the server knows.
        case importing(count: Int, total: Int?)
    }

    let appState: AppState

    /// Imports `file` under `parentNoteId` and returns the id of the note it became, or of the top note of an archive.
    func importFile(
        _ file: URL,
        name: String,
        into parentNoteId: String,
        options: NoteImportOptions,
        taskId: String = NoteImporter.newTaskId(),
        isLast: Bool = true,
        onProgress: @escaping @MainActor (Progress) -> Void = { _ in }
    ) async throws -> String {
        guard let client = appState.client, appState.isOnline else { throw APIError.networkUnavailable }
        let parentId = try await uploadedParentId(parentNoteId)

        // The app may go to the background while the server works.
        let backgroundTask = BackgroundTaskAssertion(name: "TrinoteNoteImport")
        defer { backgroundTask.end() }

        onProgress(.preparing)
        let folder = try Self.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let fileExtension = (name as NSString).pathExtension
        let fields = options.formFields(taskId: taskId, isLast: isLast, fileExtension: fileExtension)
        let mime = UTType(filenameExtension: fileExtension)?.preferredMIMEType ?? "application/octet-stream"
        let writing = Task.detached(priority: .userInitiated) {
            try MultipartFormFile.write(fields: fields, file: file, fileName: name, mime: mime, to: folder)
        }
        let form = try await withTaskCancellationHandler { try await writing.value } onCancel: { writing.cancel() }

        appState.trackServerTask(taskId) { onProgress(.importing(count: $0.progressCount, total: $0.totalCount)) }
        defer { appState.stopTrackingServerTask(taskId) }
        return try await client.importNotes(parentNoteId: parentId, form: form) { share in
            Task { @MainActor in onProgress(share < 1 ? .uploading(share) : .importing(count: 0, total: nil)) }
        }
    }

    /// Brings the imported notes into the cache and the tree, and returns the note to open.
    func fetchImportedNote(_ noteId: String) async -> NoteItem? {
        await appState.runIncrementalSync(maxWaitSeconds: 20)
        NotificationCenter.default.post(name: .trinoteTreeShouldRefresh, object: nil)
        guard let client = appState.client, let response = try? await client.getNote(noteId) else { return nil }
        return NoteItem(from: response)
    }

    static func message(for error: Error) -> String {
        if let problem = error as? Problem { return problem.localizedDescription }
        // A file that can't be read says so better itself.
        if (error as NSError).domain == NSCocoaErrorDomain { return error.localizedDescription }
        return APIError.from(error).localizedDescription
    }

    nonisolated static func newTaskId() -> String {
        String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(10))
    }

    private func uploadedParentId(_ noteId: String) async throws -> String {
        if appState.serverNoteId(for: noteId).isOfflineLocalNoteId {
            await appState.flushPendingLocalChangesIfPossible()
        }
        let serverId = appState.serverNoteId(for: noteId)
        if serverId.isOfflineLocalNoteId { throw Problem.parentNotUploaded }
        return serverId
    }

    private static func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("NoteImports", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}

/// Time to finish something while the app is in the background, given back once.
@MainActor
final class BackgroundTaskAssertion {
    private var identifier = UIBackgroundTaskIdentifier.invalid

    init(name: String) {
        identifier = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated { self?.end() }
        }
    }

    func end() {
        guard identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
        identifier = .invalid
    }
}
