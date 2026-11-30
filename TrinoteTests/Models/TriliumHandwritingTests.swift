import XCTest
@testable import Trinote

/// Trilium v0.108 handwriting notes: `code` notes of one media type, shown as the picture Trilium saves and never
/// edited, searched or listed as code.
final class TriliumHandwritingTests: XCTestCase {
    private static let mime = "application/vnd.triliumnotes.handwriting+json"

    private func note(type: String, mime: String) -> NoteItem {
        NoteItem(from: TestFixtures.noteResponse(type: type, mime: mime))
    }

    private func attachment(_ id: String, title: String, mime: String = "image/svg+xml", role: String = "image") -> AttachmentItem {
        AttachmentItem(attachmentId: id, ownerId: "n1", role: role, mime: mime, title: title, position: 0, contentLength: 10)
    }

    func testOnlyACodeNoteOfTheHandwritingMimeIsHandwriting() {
        XCTAssertEqual(TriliumHandwriting.mime, Self.mime)
        XCTAssertTrue(TriliumHandwriting.isHandwriting(serverType: "code", mime: Self.mime))
        XCTAssertTrue(TriliumHandwriting.isHandwriting(serverType: "code", mime: " Application/vnd.triliumnotes.handwriting+JSON "))
        XCTAssertFalse(TriliumHandwriting.isHandwriting(serverType: "code", mime: "application/json"))
        XCTAssertFalse(TriliumHandwriting.isHandwriting(serverType: "file", mime: Self.mime))
        XCTAssertFalse(TriliumHandwriting.isHandwriting(serverType: "code", mime: nil))
        XCTAssertFalse(TriliumHandwriting.isHandwriting(serverType: nil, mime: Self.mime))
    }

    func testAHandwritingNoteIsNamedAndEditedInItsOwnEditor() {
        let handwriting = note(type: "code", mime: Self.mime)
        XCTAssertTrue(handwriting.isHandwriting)
        XCTAssertTrue(handwriting.isContentEditable, "the note's edit button shows, and opens the handwriting editor")
        XCTAssertFalse(handwriting.isMarkdown)
        XCTAssertEqual(handwriting.uiNoteTypeDisplayName, TriliumHandwriting.displayName)

        let code = note(type: "code", mime: "application/json")
        XCTAssertFalse(code.isHandwriting)
        XCTAssertTrue(code.isContentEditable)
        XCTAssertEqual(code.uiNoteTypeDisplayName, NoteType.code.displayName)

        XCTAssertTrue(note(type: "code", mime: "text/x-markdown").isMarkdown)
    }

    func testItIsItsOwnTypeEntryAndCanBeChangedFromAndTo() {
        XCTAssertEqual(NoteTypeChange.currentEntry(serverType: "code", mime: Self.mime), .handwriting)
        XCTAssertTrue(NoteTypeChange.canChange(serverType: "code", mime: Self.mime))
        XCTAssertEqual(NoteTypeChange.Entry.handwriting.target, NoteTypeChange.Target(serverType: "code", mime: Self.mime))
        XCTAssertTrue(NoteTypeChange.Entry.handwriting.isBeta)

        func info(_ version: String) -> AppInfoResponse {
            AppInfoResponse(appVersion: version, dbVersion: 242, syncVersion: 41, buildDate: nil, buildRevision: nil, dataDirectory: nil, clipperProtocolVersion: nil, utcDateTime: nil)
        }
        XCTAssertTrue(NoteTypeChange.entries(serverInfo: info("0.108.0")).contains(.handwriting))
        XCTAssertFalse(NoteTypeChange.entries(serverInfo: info("0.107.0")).contains(.handwriting), "an older Trilium has none")
    }

    func testChangingIntoOrOutOfHandwritingAsksFirst() {
        let toHandwriting = NoteTypeChange.Entry.handwriting.target
        let toCode = NoteTypeChange.Target(serverType: "code", mime: "text/plain")
        XCTAssertTrue(NoteTypeChange.changesKind(fromServerType: "code", fromMime: "text/plain", to: toHandwriting))
        XCTAssertTrue(NoteTypeChange.changesKind(fromServerType: "code", fromMime: Self.mime, to: toCode))
        XCTAssertFalse(NoteTypeChange.changesKind(fromServerType: "code", fromMime: "text/plain", to: NoteTypeChange.Target(serverType: "code", mime: "text/x-python")))

        XCTAssertTrue(NoteTypeChange.requiresConfirmation(fromServerType: "code", fromMime: Self.mime, to: toCode, content: Self.content, isShared: false))
        XCTAssertFalse(NoteTypeChange.requiresConfirmation(fromServerType: "code", fromMime: "text/plain", to: toHandwriting, content: " ", isShared: false))

        XCTAssertEqual(NoteTypeChange.contentOutcome(fromServerType: "code", fromMime: Self.mime, content: Self.content, to: toCode), .inkShownAsData)
        XCTAssertEqual(NoteTypeChange.contentOutcome(fromServerType: "code", fromMime: "text/plain", content: Self.content, to: toHandwriting), .kept)
        XCTAssertEqual(NoteTypeChange.contentOutcome(fromServerType: "text", content: "<p>Hi</p>", to: toHandwriting), .replacedOnEdit)
        let confirmation = NoteTypeChange.confirmation(
            fromServerType: "text", to: toHandwriting, targetTitle: "Handwriting", content: "<p>Hi</p>", isShared: false
        )
        XCTAssertEqual(confirmation?.replacesContent, true)
    }

    func testANewHandwritingNoteIsACodeNoteOfItsMime() {
        XCTAssertEqual(NoteType.handwriting.triliumStorageType, "code")
        XCTAssertEqual(NoteType.handwriting.creationMime, Self.mime)
        XCTAssertEqual(NoteType.handwriting.creationInitialContent, "", "Trilium reads an empty note as an empty ruled one")
        XCTAssertEqual(NewNoteKind.title(of: .handwriting), TriliumHandwriting.displayName)
        XCTAssertTrue(TriliumHandwriting.isHandwriting(type: .handwriting, mime: Self.mime))
        XCTAssertTrue(InkDocument(content: "").entries.isEmpty)
    }

    // MARK: Pictures and attachments

    func testEachTypeHasItsPictureTitle() {
        XCTAssertEqual(TriliumNotePicture.attachmentTitle(serverType: "code", mime: Self.mime), "handwriting-export.svg")
        XCTAssertEqual(TriliumNotePicture.attachmentTitle(serverType: "canvas", mime: "application/json"), "canvas-export.svg")
        XCTAssertEqual(TriliumNotePicture.attachmentTitle(serverType: "mindMap", mime: "application/json"), "mindmap-export.svg")
        XCTAssertEqual(TriliumNotePicture.attachmentTitle(serverType: "spreadsheet", mime: "application/json"), "spreadsheet-export.png")
        XCTAssertEqual(TriliumNotePicture.attachmentTitle(serverType: "mermaid", mime: "text/mermaid"), "mermaid-export.svg")
        XCTAssertNil(TriliumNotePicture.attachmentTitle(serverType: "code", mime: "text/plain"))
        XCTAssertNil(TriliumNotePicture.attachmentTitle(serverType: "text", mime: "text/html"))
    }

    func testTheViewFindsTheNotesPicture() {
        let list = [
            attachment("a1", title: "photo.png", mime: "image/png"),
            attachment("a2", title: "handwriting-export.svg"),
        ]
        XCTAssertEqual(HandwritingNoteView.pictureAttachment(in: list)?.attachmentId, "a2")
        XCTAssertNil(HandwritingNoteView.pictureAttachment(in: [list[0]]))
    }

    func testAPictureOfNothingIsAnEmptyNote() {
        XCTAssertTrue(HandwritingNoteView.isEmptyPicture(Data(#"<svg xmlns="http://www.w3.org/2000/svg" width="0" height="0"></svg>"#.utf8)))
        XCTAssertFalse(HandwritingNoteView.isEmptyPicture(Data(#"<svg xmlns="http://www.w3.org/2000/svg" width="600" height="849" viewBox="0 0 600 849"><image href="data:image/png;base64,AAAA" width="600" height="849"/></svg>"#.utf8)))
    }

    func testAttachmentListsLeaveOutWhatTriliumKeepsForItself() {
        let list = [
            attachment("pic", title: "handwriting-export.svg"),
            attachment("photo", title: "exercise.png", mime: "image/png"),
            attachment("pdf", title: "slides.pdf", mime: "application/pdf", role: "file"),
            attachment("toc", title: "toc.json", mime: "application/json", role: "tocCache"),
        ]
        XCTAssertEqual(list.userVisible(onNoteOfServerType: "code", mime: Self.mime).map(\.attachmentId), ["photo", "pdf"])
        // On another type of note, an attachment that only shares the title is the user's.
        XCTAssertEqual(list.userVisible(onNoteOfServerType: "text", mime: "text/html").map(\.attachmentId), ["pic", "photo", "pdf"])
        XCTAssertEqual(list.userVisible.map(\.attachmentId), ["pic", "photo", "pdf"], "a table of contents cache is never listed")

        let canvas = [attachment("c", title: "canvas-export.svg"), attachment("x", title: "sketch.svg")]
        XCTAssertEqual(canvas.userVisible(onNoteOfServerType: "canvas", mime: "application/json").map(\.attachmentId), ["x"])
    }

    func testRemoveAllLeavesThePictureAndTheTableOfContents() {
        let list = [
            attachment("pic", title: "handwriting-export.svg"),
            attachment("photo", title: "exercise.png", mime: "image/png"),
            attachment("toc", title: "toc.json", mime: "application/json", role: "tocCache"),
        ]
        XCTAssertEqual(list.removableByUser(onNoteOfServerType: "code", mime: Self.mime).map(\.attachmentId), ["photo"])
    }

    func testWhatTriliumMakesForItselfIsFoldedAway() {
        let list = [
            attachment("photo", title: "photo.png", mime: "image/png"),
            attachment("fav", title: "example.com.png", mime: "image/png", role: "favicon"),
            attachment("cover", title: "cover.jpeg", mime: "image/jpeg", role: "coverImage"),
            attachment("view", title: "board.json", mime: "application/json", role: "viewConfig"),
            attachment("mine", title: "notes.txt", mime: "text/plain", role: "aRoleFromAScript"),
        ]
        XCTAssertEqual(list.userVisible(onNoteOfServerType: "text", mime: "text/html").map(\.attachmentId), ["photo", "mine"])
        XCTAssertEqual(list.madeByTrilium(onNoteOfServerType: "text", mime: "text/html").map(\.attachmentId), ["fav", "cover", "view"])
        XCTAssertEqual(list.removableByUser(onNoteOfServerType: "text", mime: "text/html").map(\.attachmentId), ["photo", "mine"])
    }

    func testRemoveAllTakesADrawingsPictureWithIt() {
        let list = [
            attachment("d1", title: "Canvas.excalidraw", mime: "application/vnd.excalidraw+json", role: "file"),
            attachment("p1", title: "d1.svg"),
            attachment("h1", title: "pdfHistory.json", mime: "application/json", role: "viewConfig"),
        ]
        XCTAssertEqual(list.userVisible(onNoteOfServerType: "text", mime: "text/html").map(\.attachmentId), ["d1"])
        XCTAssertEqual(list.madeByTrilium(onNoteOfServerType: "text", mime: "text/html").map(\.attachmentId), ["p1", "h1"])
        XCTAssertEqual(list.removableByUser(onNoteOfServerType: "text", mime: "text/html").map(\.attachmentId), ["d1", "p1"])
    }

    // MARK: Search

    private static let content = """
    {"version":2,"paper":"ruled","objects":[\
    {"id":"s1","w":2,"p":[10,10,128,5,5,0,5,5,0]},\
    {"o":"image","id":"i1","url":"api/attachments/abc/image/photo.png","x":0,"y":0,"w":100,"h":50},\
    {"o":"text","id":"t1","x":10,"y":20,"w":200,"html":"<p>Exercise <strong>four</strong></p><p>second line</p>"},\
    {"o":"text","id":"t2","x":10,"y":90,"w":200,"html":"<p>Caf&eacute; &amp; notes</p>"},\
    {"o":"note","id":"n1","noteId":"abc123"}]}
    """

    func testOnlyTheTextBoxesAreText() {
        let text = TriliumHandwriting.textBoxPlainText(json: Self.content)
        XCTAssertTrue(text.contains("Exercise four"), text)
        XCTAssertTrue(text.contains("second line"), text)
        XCTAssertTrue(text.contains("& notes"), text)
        XCTAssertFalse(text.contains("api/attachments"), text)
        XCTAssertFalse(text.contains("128"), text)
        XCTAssertEqual(TriliumHandwriting.textBoxPlainText(json: "not json"), "")
        XCTAssertEqual(TriliumHandwriting.textBoxPlainText(json: #"{"objects":"nope"}"#), "")
    }

    func testTheSearchIndexNeverTakesThePenStrokes() throws {
        let data = Data(Self.content.utf8)
        let indexed = try XCTUnwrap(NotePlainText.searchableText(noteType: "code", mime: Self.mime, data: data))
        XCTAssertTrue(indexed.contains("Exercise four"), indexed)
        XCTAssertFalse(indexed.contains("objects"), indexed)
        XCTAssertFalse(indexed.contains("\"p\""), indexed)
        // The same bytes as an ordinary code note are its source.
        XCTAssertEqual(NotePlainText.searchableText(noteType: "code", mime: "application/json", data: data), Self.content)
    }

    func testAMarkdownNotesMarkersAreNotSearched() throws {
        let source = "# Title <a data-trilium-block-id=\"h1\"></a>\n\nBody"
        let indexed = try XCTUnwrap(NotePlainText.searchableText(noteType: "code", mime: "text/x-markdown", data: Data(source.utf8)))
        XCTAssertEqual(indexed, "# Title\n\nBody")
        XCTAssertEqual(NotePlainText.searchableText(noteType: "code", mime: "text/plain", data: Data(source.utf8)), source)
    }
}
