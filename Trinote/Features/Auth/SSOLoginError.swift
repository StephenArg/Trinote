import Foundation

enum SSOLoginError: LocalizedError, Equatable {
    case cancelled
    case sessionProbeFailed
    case staleSafariSession
    /// The server has no note with the handoff label.
    case handlerMissing
    /// The server doesn't run backend scripts (Trilium's default on servers since v0.104).
    case backendScriptingOff
    /// The handoff note's script threw an error; the server's text about it.
    case handlerFailed(String)
    /// The server works but its handoff page never answers: the note isn't a backend script.
    case handlerNeverAnswers
    case redirectLoop
    case invalidURL

    var errorDescription: String? {
        switch self {
        case .cancelled:
            return String(
                localized: "Sign-in was cancelled.",
                comment: "SSO login cancelled"
            )
        case .sessionProbeFailed:
            return String(
                localized: "Could not import your Trilium session. Finish signing in in Safari, then return here and tap Continue. If Safari says the handoff page is missing, add the Trilium custom request handler from the sign-in screen.",
                comment: "SSO session probe failed"
            )
        case .staleSafariSession:
            return String(
                localized: "Safari still had an old Trilium sign-in cookie. Tap Continue to open Safari again and sign in fresh.",
                comment: "SSO stale Safari session"
            )
        case .handlerMissing:
            return String(
                localized: "Your Trilium server has no SSO handoff note yet. In Trilium, create a JS Backend note, add #customRequestHandler=trinote-sso-handoff, paste the handler script, then try again.",
                comment: "SSO custom handler missing"
            ) + "\n\n" + String(
                localized: "If you made the note in another Trilium, such as the desktop app, let it sync to this server first.",
                comment: "SSO custom handler missing: a note made on another device may not have reached the server"
            )
        case .backendScriptingOff:
            return ScriptRunSession.backendScriptingOffMessage
        case .handlerFailed(let message):
            let text = String(
                localized: "The SSO handoff script failed on your Trilium server. In Trilium, replace the note’s content with the handler script, then try again.",
                comment: "SSO custom handler threw an error; the server's own text follows"
            )
            return message.isEmpty ? text : text + "\n\n" + message
        case .handlerNeverAnswers:
            return String(
                localized: "Your Trilium server works, but its SSO handoff note doesn’t answer. In Trilium, set the note’s type to JS Backend, then try again.",
                comment: "SSO custom handler note has the wrong type"
            )
        case .redirectLoop:
            return String(
                localized: "The server redirected too many times. If the site is behind Cloudflare Access, add the Client ID and Client Secret under Advanced, then try SSO again.",
                comment: "SSO redirect loop"
            )
        case .invalidURL:
            return String(
                localized: "Invalid server URL.",
                comment: "SSO invalid URL"
            )
        }
    }
}
