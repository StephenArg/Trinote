import Foundation

/// Hands `api.log()` lines of backend scripts, which Trilium sends over the WebSocket (`api-log-messages`), to the
/// run sheet of the note that ran them. Lines for a note no one is listening to are dropped.
@MainActor
final class ScriptLogCenter {
    static let shared = ScriptLogCenter()

    private var listeners: [UUID: (noteId: String, receive: ([String]) -> Void)] = [:]

    /// Starts passing `noteId`'s lines to `receive` until `stopListening` with the returned token.
    func listen(noteId: String, receive: @escaping ([String]) -> Void) -> UUID {
        let token = UUID()
        listeners[token] = (noteId, receive)
        return token
    }

    func stopListening(_ token: UUID) {
        listeners.removeValue(forKey: token)
    }

    func deliver(noteId: String, lines: [String]) {
        for listener in listeners.values where listener.noteId == noteId {
            listener.receive(lines)
        }
    }
}
