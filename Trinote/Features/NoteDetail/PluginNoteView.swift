import SwiftUI

/// A note a Trilium plugin draws (`plugin`, v0.109): the picture its plugin saved of it, to look at. The plugin itself
/// runs only in Trilium.
struct PluginNoteView: View {
    let note: NoteItem
    let attachments: [AttachmentItem]
    /// Whether `attachments` is the full list, so "none" means none rather than "not loaded yet".
    let attachmentsLoaded: Bool
    let serverURL: String?
    let loadPicture: (_ attachmentId: String) async -> Data?

    @State private var picture: Data?
    @State private var isLoading = true
    @State private var contentHeight: CGFloat = 300

    private var pictureAttachmentId: String? {
        let title = TriliumNotePicture.attachmentTitle(serverType: note.serverTypeName, mime: note.mime)
        return attachments.first { $0.title == title }?.attachmentId
    }

    var body: some View {
        VStack(spacing: 0) {
            if let picture {
                CanvasSVGWebView(svgData: picture, onHeightChanged: { contentHeight = $0 })
                    .frame(height: contentHeight)
                    .accessibilityLabel(note.title)
                PluginNoteFooter(kind: PluginNotes.kind(mime: note.mime), noteId: note.noteId, serverURL: serverURL)
            } else if isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 40)
            } else {
                UnsupportedNoteView(note: note, serverURL: serverURL)
            }
        }
        .task(id: "\(pictureAttachmentId ?? "")-\(attachmentsLoaded)-\(note.dateModified)") {
            if let id = pictureAttachmentId {
                if let data = await loadPicture(id) { picture = data }
                isLoading = false
            } else if attachmentsLoaded {
                picture = nil
                isLoading = false
            }
        }
    }
}

private struct PluginNoteFooter: View {
    let kind: PluginNotes.Kind?
    let noteId: String
    let serverURL: String?

    var body: some View {
        VStack(spacing: 10) {
            Text(text)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if let serverURL, let url = URL(string: "\(serverURL)/#/\(noteId)") {
                Link(destination: url) {
                    Label(String(localized: "Open in Web Browser", comment: "Opens note in Trilium web UI"), systemImage: "safari")
                }
                .font(.footnote.weight(.medium))
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal)
        .padding(.vertical, 16)
    }

    private var text: String {
        guard let kind else {
            return String(localized: "A Trilium plugin draws this note. Edit it in Trilium.", comment: "Under the picture of a note of a Trilium plugin whose name isn't known")
        }
        return String(
            localized: "The Trilium plugin “\(kind.pluginName)” draws this note. Edit it in Trilium.",
            comment: "Under the picture of a note of a Trilium plugin; the placeholder is the plugin's name"
        )
    }
}
