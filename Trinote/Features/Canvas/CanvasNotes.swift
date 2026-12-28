import SwiftUI
import WebKit

/// What the canvas pages need from the app for the notes on a canvas: the cards' content, and where links lead.
@MainActor
struct CanvasNotes {
    let cards: ([String]) async -> [CanvasNoteCard]
    let imageBytes: TriliumImageSchemeHandler.ByteProvider
    let openNote: (String) -> Void

    /// The pictures inside the cards.
    func registerImages(in configuration: WKWebViewConfiguration) {
        configuration.setURLSchemeHandler(TriliumImageSchemeHandler(provider: imageBytes), forURLScheme: TriliumImageScheme.scheme)
    }

    /// `canvasNotesNeeded` and `canvasOpenLink`, which canvas-note-cards.js sends.
    func handle(_ message: WKScriptMessage, in webView: WKWebView?) {
        switch message.name {
        case "canvasNotesNeeded":
            guard let noteIds = message.body as? [String] else { return }
            Task { [weak webView] in
                // One at a time, so a slow note doesn't hold up the others.
                for noteId in noteIds {
                    let cards = await cards([noteId])
                    guard let webView else { return }
                    _ = try? await webView.callAsyncJavaScript(
                        "window.canvasNoteCards.show(cards, icons);",
                        arguments: ["cards": cards.map(\.javaScriptValue), "icons": CanvasNoteCard.iconStyles(for: cards)],
                        contentWorld: .page
                    )
                }
            }
        case "canvasOpenLink":
            guard let text = message.body as? String else { return }
            switch CanvasLink(text) {
            case .note(let noteId): openNote(noteId)
            case .other(let url): ExternalLink.open(url)
            case nil: break
            }
        default:
            break
        }
    }
}
