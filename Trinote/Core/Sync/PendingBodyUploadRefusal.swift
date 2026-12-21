import Foundation

/// A queued note body the server answered "no" to, as opposed to one that couldn't reach it. A refusal comes back the
/// same at every try, so it mustn't hold up the bodies queued after it: they go up, and the refused one stays queued,
/// shown on its note with the server's reason (issue #48: a handwriting note's body never left the phone while its
/// picture did).
enum PendingBodyUploadRefusal {
    /// HTTP 413, the answer of a reverse proxy whose request size limit is below the body's size.
    static let tooLargeStatusCode = 413

    /// Whether `error` is the server's answer about this body. No connection, a timeout, a proxy answering for a
    /// Trilium that is down, a session to restore or a cancelled request say nothing about the body: the queue stops
    /// there and tries again later, as before.
    static func isRefusal(_ error: APIError) -> Bool {
        switch error {
        case .serverError(let code, _):
            return !APIError.gatewayStatusCodes.contains(code)
        case .rejected, .notFound, .encodingFailed:
            return true
        default:
            return false
        }
    }

    /// What the note shows about the refusal.
    static func message(for error: APIError) -> String {
        if case .serverError(let code, _) = error, code == tooLargeStatusCode {
            return String(
                localized: "The server refused this change because it is too large (HTTP 413). If Trilium is behind a reverse proxy, raise its request size limit (for nginx, client_max_body_size).",
                comment: "Queued note body refused by the server as too large"
            )
        }
        return error.localizedDescription
    }
}
