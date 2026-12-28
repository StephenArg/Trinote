import WebKit
import XCTest
@testable import Trinote

/// The real spreadsheet page with the bundled Univer.
@MainActor
final class SpreadsheetEditorPageTests: XCTestCase {
    private final class Recorder: NSObject, WKScriptMessageHandler {
        var ready = false
        var changes = 0

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            if message.name == "univerReady" { ready = true }
            if message.name == "workbookChanged" { changes += 1 }
        }
    }

    /// Trilium's AI tools and scripts write formulas without their results, which only the page can work out.
    func testFormulasWithoutAStoredResultAreCalculated() async throws {
        let recorder = Recorder()
        let controller = WKUserContentController()
        for name in ["univerReady", "workbookChanged", "univerLog", "trinoteImageRequest", "cellSelection"] { controller.add(recorder, name: name) }
        defer { controller.removeAllScriptMessageHandlers() }
        let config = WKWebViewConfiguration()
        config.userContentController = controller
        let web = WKWebView(frame: CGRect(x: 0, y: 100, width: 390, height: 600), configuration: config)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.addSubview(web)
        window.isHidden = false
        defer { window.isHidden = true }
        let url = try XCTUnwrap(Bundle.main.url(forResource: "univer-editor", withExtension: "html"))
        web.loadFileURL(url, allowingReadAccessTo: Bundle.main.bundleURL)
        let deadline = Date().addingTimeInterval(40)
        while !recorder.ready, Date() < deadline { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertTrue(recorder.ready)

        let workbook = #"{"version":1,"workbook":{"sheetOrder":["s1"],"sheets":{"s1":{"id":"s1","name":"Sheet1","rowCount":20,"columnCount":8,"cellData":{"0":{"0":{"v":2},"1":{"v":3},"2":{"f":"=A1+B1"}},"1":{"2":{"f":"=C1*10"}}}}}}}"#
        _ = try await web.callAsyncJavaScript("await univerBridge.loadWorkbook(json);", arguments: ["json": workbook], contentWorld: .page)
        var values: [Double?] = []
        while Date() < deadline {
            let result = try await web.callAsyncJavaScript("return await univerBridge.getWorkbook();", contentWorld: .page)
            let saved = try JSONSerialization.jsonObject(with: Data(XCTUnwrap(result as? String).utf8)) as? [String: Any]
            let sheets = (saved?["workbook"] as? [String: Any])?["sheets"] as? [String: Any]
            let rows = (sheets?["s1"] as? [String: Any])?["cellData"] as? [String: [String: [String: Any]]]
            values = [rows?["0"]?["2"]?["v"] as? Double, rows?["1"]?["2"]?["v"] as? Double]
            if values == [5, 50] { break }
            try await Task.sleep(for: .milliseconds(200))
        }
        XCTAssertEqual(values, [5, 50])
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(recorder.changes, 0, "a result isn't an edit")
    }
}
