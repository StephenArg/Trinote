import Foundation
import UIKit

/// Exports a note to a file in a temporary folder, for the share sheet. Most formats are the server's; a handwriting
/// note is drawn here.
@MainActor
struct NoteExporter {
    enum Problem: LocalizedError {
        case changesNotUploaded, locked, noPicture

        var errorDescription: String? {
            switch self {
            case .changesNotUploaded:
                String(
                    localized: "Your latest changes haven't reached the server yet, so the export would miss them. Try again once they've synced.",
                    comment: "Export while a save is still queued"
                )
            case .locked:
                String(localized: "Unlock protected notes to export this note.", comment: "Export of a protected note while protected notes are locked")
            case .noPicture:
                String(localized: "This note has no picture to export.", comment: "Export as PNG or SVG of a note Trilium keeps no picture of")
            }
        }
    }

    let appState: AppState

    /// `branchId` is the place of the note the export starts at; without one, the note's first place.
    func export(_ note: NoteItem, branchId: String?, format: NoteExportFormat, onProgress: @escaping @MainActor (Int) -> Void = { _ in }) async throws -> URL {
        if note.isProtected, !appState.protectedSessionActive { throw Problem.locked }
        if format.isMadeOnDevice(for: note) { return try await drawHandwriting(note, format: format) }

        guard let client = appState.client, appState.isOnline else { throw APIError.networkUnavailable }
        let noteId = try await uploadedNoteId(note, withSubtree: format.isSubtree)
        switch format {
        case .xlsx:
            return try ExportFolder.write(try await client.exportSpreadsheetXlsx(noteId: noteId), title: note.title, fileExtension: "xlsx")
        case .png, .svg:
            guard let title = TriliumNotePicture.attachmentTitle(serverType: note.serverTypeName, mime: note.mime),
                  let attachmentId = await TriliumInlineImageCaching.notePictureAttachmentId(noteId: noteId, title: title, client: client)
            else { throw Problem.noPicture }
            let svg = try await client.getAttachmentContent(attachmentId)
            if format == .svg { return try ExportFolder.write(svg, title: note.title, fileExtension: "svg") }
            guard let picture = await InkSVGRasterizer.rasterize(svg, maxSide: 4096),
                  let png = UIImage(cgImage: picture).pngData()
            else { throw Problem.noPicture }
            return try ExportFolder.write(png, title: note.title, fileExtension: "png")
        case .original:
            return try await client.downloadExport(path: "/api/notes/\(noteId)/download", to: ExportFolder.make(), fallbackName: ExportFolder.fileName(forTitle: note.title, fileExtension: nil))
        default:
            guard let route = format.serverRoute else { throw APIError.invalidResponse }
            let branch = try await exportBranchId(noteId: noteId, branchId: branchId, client: client)
            let taskId = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(10)
            appState.trackServerTask(String(taskId)) { onProgress($0.progressCount) }
            defer { appState.stopTrackingServerTask(String(taskId)) }
            return try await client.downloadExport(
                path: "/api/branches/\(branch)/export/\(route.type)/\(route.format)/\(taskId)",
                to: ExportFolder.make(),
                fallbackName: ExportFolder.fileName(forTitle: note.title, fileExtension: format.fileExtension)
            )
        }
    }

    /// The server exports what it holds: changes still queued here go up first.
    private func uploadedNoteId(_ note: NoteItem, withSubtree: Bool) async throws -> String {
        guard let profileId = appState.activeProfile?.id else { throw APIError.noToken }
        let persistence = PersistenceManager.shared
        if withSubtree || note.noteId.isOfflineLocalNoteId || persistence.hasPendingNoteBodyUpload(noteId: note.noteId, serverProfileId: profileId) {
            await appState.flushPendingLocalChangesIfPossible()
        }
        let noteId = appState.serverNoteId(for: note.noteId)
        if noteId.isOfflineLocalNoteId || persistence.hasPendingNoteBodyUpload(noteId: noteId, serverProfileId: profileId) {
            throw Problem.changesNotUploaded
        }
        return noteId
    }

    /// A place of the note the server knows: the one asked for, unless it is only in Trinote's tree (a search result,
    /// a note made offline).
    private func exportBranchId(noteId: String, branchId: String?, client: any TriliumClientProtocol) async throws -> String {
        if noteId == "root" { return "none_root" }
        let known = try await client.getNote(noteId).parentBranchIds
        if let branchId, known.contains(branchId) { return branchId }
        guard let first = known.first else { throw APIError.notFound(noteId) }
        return first
    }

    // MARK: Handwriting

    /// The note drawn as Trilium exports it, with its pictures loaded.
    func handwriting(_ note: NoteItem) async throws -> InkExport {
        let persistence = PersistenceManager.shared
        let profileId = appState.activeProfile?.id ?? ""
        let client = appState.isOnline ? appState.client : nil
        var content = (try? persistence.fetchCachedNote(id: note.noteId, serverProfileId: profileId))?.readableContent
        if content == nil, let client {
            content = try await client.getNoteContent(appState.serverNoteId(for: note.noteId))
        }
        guard let content else { throw APIError.networkUnavailable }
        let document = InkDocument(content: String(decoding: content, as: UTF8.self))
        let assets = InkAssetStore()
        _ = await HandwritingAssetLoader.load(
            for: document,
            into: assets,
            imageData: { attachmentId in
                await TriliumInlineImageCaching.loadImageData(
                    routeType: "attachments", entityId: attachmentId, client: client, persistence: persistence,
                    serverProfileId: profileId, sourceNoteId: note.noteId, parentNoteIds: note.parentNoteIds
                )
            },
            fileData: { attachmentId in try? await client?.getAttachmentContent(attachmentId) }
        )
        return InkExport(document: document, assets: assets)
    }

    private func drawHandwriting(_ note: NoteItem, format: NoteExportFormat) async throws -> URL {
        let drawing = try await handwriting(note)
        let data: Data? = switch format {
        case .pdf: drawing.pdf(title: note.title)
        case .png: drawing.png()
        default: drawing.svg().map { Data($0.utf8) }
        }
        guard let data else { throw Problem.noPicture }
        return try ExportFolder.write(data, title: note.title, fileExtension: format.fileExtension)
    }
}

/// The temporary folder of exported files. One export is there at a time, until its share sheet is done with it.
enum ExportFolder {
    private static var root: URL { FileManager.default.temporaryDirectory.appendingPathComponent("NoteExports", isDirectory: true) }

    static func removeAll() { try? FileManager.default.removeItem(at: root) }

    /// A new, empty folder; what earlier exports left behind goes.
    static func make() throws -> URL {
        removeAll()
        let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        // Exports can hold protected notes in plain text.
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
        return folder
    }

    static func write(_ data: Data, title: String, fileExtension: String?) throws -> URL {
        let url = try make().appendingPathComponent(fileName(forTitle: title, fileExtension: fileExtension))
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        return url
    }

    /// A title as a file name: no path or reserved characters, no leading dot, and not too long.
    static func fileName(forTitle title: String, fileExtension: String?, untitled: String? = nil) -> String {
        let base = cleaned(title).nilIfEmpty
            ?? untitled ?? String(localized: "Note", comment: "File name of an exported note without a title")
        return fileExtension.map { "\(base.prefix(120)).\($0)" } ?? String(base.prefix(120))
    }

    /// The name the server gave its file, made safe; `fallback` when it gave none.
    static func fileName(suggested: String?, fallback: String) -> String {
        guard let name = suggested.map(cleaned)?.nilIfEmpty else { return fallback }
        guard name.count > 160 else { return name }
        let dot = name.lastIndex(of: ".").flatMap { name.distance(from: $0, to: name.endIndex) <= 10 ? $0 : nil }
        return String(name.prefix(140)) + (dot.map { String(name[$0...]) } ?? "")
    }

    private static func cleaned(_ name: String) -> String {
        let unsafe = CharacterSet(charactersIn: "/\\:?%*|\"<>").union(.controlCharacters).union(.newlines)
        return name.components(separatedBy: unsafe).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ".")))
    }
}
