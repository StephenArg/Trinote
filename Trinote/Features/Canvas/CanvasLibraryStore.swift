import Foundation

/// Keeps a canvas's library in step with the attachments Trilium has it in, while the canvas is edited.
@MainActor
final class CanvasLibraryStore: ObservableObject {
    /// Why a change to the library isn't on the server.
    @Published var problem: String?

    private var noteId = ""
    private var client: () -> (any TriliumClientProtocol)? = { nil }
    /// `nil` until the library was read. Nothing is written before that: what isn't known could be taken as removed.
    private var saved: [CanvasLibrary.Saved]?
    private var loading: Task<Void, Never>?
    private var waiting: [CanvasLibrary.Item]?
    private var saving: Task<Void, Never>?
    private var hasWarned = false

    nonisolated init() {}

    /// - Parameter client: The server, or `nil` while it is out of reach.
    func connect(noteId: String, client: @escaping () -> (any TriliumClientProtocol)?) {
        self.noteId = noteId
        self.client = client
        saved = nil
        loading = nil
        hasWarned = false
    }

    /// The items' JSON, in the note's order.
    func load() async -> [String] {
        let task = loading ?? Task { await read() }
        loading = task
        await task.value
        return (saved ?? []).map(\.json)
    }

    private func read() async {
        guard let client = client(), !noteId.isOfflineLocalNoteId else { return }
        do {
            let attachments = try await client.getNoteAttachments(noteId)
                .filter { $0.role == CanvasLibrary.role }
                .sorted { $0.position < $1.position }
            saved = try await Self.contents(of: attachments.map(\.attachmentId), client: client)
        } catch {
            Log.api.error("Couldn't read the canvas library: \(error)")
        }
    }

    private static func contents(of ids: [String], client: any TriliumClientProtocol) async throws -> [CanvasLibrary.Saved] {
        try await withThrowingTaskGroup(of: (Int, CanvasLibrary.Saved?).self) { group in
            var items: [Int: CanvasLibrary.Saved] = [:]
            var next = 0
            func startNext() {
                guard next < ids.count else { return }
                let index = next
                next += 1
                group.addTask {
                    (index, CanvasLibrary.Saved(attachmentId: ids[index], content: try await client.getAttachmentContent(ids[index])))
                }
            }
            for _ in 0..<min(6, ids.count) { startNext() }
            for try await (index, item) in group {
                items[index] = item
                startNext()
            }
            return ids.indices.compactMap { items[$0] }
        }
    }

    /// Writes the library as the editor now has it. Changes that come quickly one after another go together.
    func save(_ items: [CanvasLibrary.Item]) {
        waiting = items
        guard saving == nil else { return }
        saving = Task {
            while waiting != nil {
                try? await Task.sleep(for: .milliseconds(600))
                guard let items = waiting else { break }
                waiting = nil
                await write(items)
            }
            saving = nil
        }
    }

    private func write(_ items: [CanvasLibrary.Item]) async {
        await loading?.value
        if saved == nil, client() != nil { await read() }
        guard let client = client(), let known = saved else {
            warn(String(localized: "Connect to the server to save changes to the library of this canvas.", comment: "Canvas editor: the library can't be saved offline"))
            return
        }
        let changes = CanvasLibrary.changes(from: known, to: items)
        do {
            // Added first, so a failure never leaves a renamed item without either.
            var position = 10 * (known.count + 1)
            for item in changes.added {
                let attachment = try await client.createAttachment(CreateAttachmentRequest(
                    ownerId: noteId, role: CanvasLibrary.role, mime: "application/json", title: item.title, content: item.json, position: position
                ))
                saved?.append(CanvasLibrary.Saved(attachmentId: attachment.attachmentId, item: item))
                position += 10
            }
            for id in changes.removedAttachmentIds {
                do {
                    try await client.deleteAttachment(id)
                } catch {
                    guard case .notFound = APIError.from(error) else { throw error }
                }
                saved?.removeAll { $0.attachmentId == id }
            }
        } catch {
            Log.api.error("Couldn't save the canvas library: \(error)")
            warn(String(localized: "Changes to the library of this canvas couldn’t be saved. They are tried again with the next change.", comment: "Canvas editor: saving the library failed"))
        }
    }

    /// Once per editor: the drawing itself is saved as always.
    private func warn(_ message: String) {
        guard !hasWarned else { return }
        hasWarned = true
        problem = message
    }
}
