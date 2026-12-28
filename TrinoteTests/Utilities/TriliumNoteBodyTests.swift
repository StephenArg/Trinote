import XCTest
@testable import Trinote

final class TriliumNoteBodyTests: XCTestCase {
    /// Values of a Trilium v0.109.0 server.
    func testBlobIdsAreTriliums() {
        XCTAssertEqual(TriliumBlobId.of(Data()), "z4PhNX7vuL3xVChQ1m2A")
        XCTAssertEqual(TriliumBlobId.of(Data("<p>x</p>".utf8)).count, 20)
    }

    private func isTidied(_ tidied: String, of body: String) -> Bool {
        TriliumBodyTidying.isTidied(Data(tidied.utf8), of: Data(body.utf8))
    }

    func testAPictureThatBecameAnAttachment() {
        XCTAssertTrue(isTidied(
            #"<p>a</p><img src="api/attachments/abcDEF123456/image/a.png" alt="A">"#,
            of: #"<p>a</p><img src="https://example.com/a.png" srcset="https://example.com/b.png 2x" alt="A">"#
        ))
    }

    func testAnAttachmentThatWasCopiedAndAnAddressMadeRelative() {
        XCTAssertTrue(isTidied(
            ##"<a class="reference-link" href="#root/n?viewMode=attachments&attachmentId=new">f</a><img src="api/images/x/y.png">"##,
            of: ##"<a href="data:text/plain;base64,QQ==">f</a><img src="https://trilium.example/api/images/x/y.png">"##
        ))
        XCTAssertTrue(isTidied(
            #"<figure class="include-note" data-attachment-id="abcDEF123456"></figure>"#,
            of: #"<figure class="include-note" data-attachment-id="zzzDEF123456"></figure>"#
        ))
    }

    func testOtherChangesAreOnesOfAPerson() {
        XCTAssertFalse(isTidied("<p>b</p>", of: "<p>a</p>"))
        XCTAssertFalse(isTidied(
            #"<input type="checkbox" checked="checked"><img src="api/attachments/a/image/a.png">"#,
            of: #"<input type="checkbox"><img src="https://example.com/a.png">"#
        ))
        XCTAssertFalse(isTidied(#"<a href="https://other.example">f</a>"#, of: #"<a href="https://example.com">f</a>"#))
        XCTAssertFalse(isTidied(#"<img src="api/attachments/a/image/a.png">"#, of: "<p></p>"))
    }
}
