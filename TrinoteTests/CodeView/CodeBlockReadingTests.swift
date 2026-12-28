import WebKit
import XCTest
@testable import Trinote

/// Code blocks in the reading view: `vendor/code-view.js` with the page it is injected into.
@MainActor
final class CodeBlockReadingTests: XCTestCase {
    private final class Page: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var continuation: CheckedContinuation<Void, Never>?
        var copied: [String] = []
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            continuation?.resume()
            continuation = nil
        }
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            if let text = message.body as? String { copied.append(text) }
        }
    }

    private var window: UIWindow?
    private let page = Page()

    override func tearDown() async throws {
        window?.isHidden = true
        window = nil
    }

    private static let theme = HTMLThemeColors(lightText: "#1c1c1e", darkText: "#aaaaaa", lightLink: "#007aff", darkLink: "#0a84ff")

    private func load(_ body: String, config: CodeDisplayConfig = CodeDisplayConfig(), width: CGFloat = 390) async throws -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(page, name: CodeBlockHTML.copyHandlerName)
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: width, height: 900), configuration: configuration)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.addSubview(webView)
        window.isHidden = false
        self.window = window
        webView.navigationDelegate = page
        await withCheckedContinuation { continuation in
            page.continuation = continuation
            webView.loadHTMLString(
                HTMLNoteWebView.wrapHTML(body, theme: Self.theme, codeDisplay: config), baseURL: Bundle.main.bundleURL
            )
        }
        return webView
    }

    private func waitUntil(_ script: String, in webView: WKWebView) async throws {
        for _ in 0..<100 {
            if try await webView.evaluateJavaScript(script) as? Bool == true { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("Never became true: \(script)")
    }

    private static let python = """
    import os

    def greet(name):
        message = "Hello, " + name
        if name:
            print(message)

        return message

    greet("you")
    """

    func testPagesWithoutCodeStayWithoutTheScript() {
        XCTAssertFalse(HTMLNoteWebView.wrapHTML("<p>Text with <code>code</code></p>", theme: Self.theme).contains("code-view.js"))
        XCTAssertTrue(HTMLNoteWebView.wrapHTML("<pre><code>x</code></pre>", theme: Self.theme).contains("code-view.js"))
    }

    func testBlocksAreColouredNumberedAndKeepTheirText() async throws {
        let body = "<pre data-code-line-numbers=\"true\" data-code-tab-width=\"2\"><code class=\"language-text-x-python\">"
            + "\(Self.python.replacingOccurrences(of: "\"", with: "&quot;"))</code></pre>"
            + "<pre data-code-wrap-lines=\"true\"><code class=\"language-text-x-trilium-auto\">SELECT name FROM notes WHERE id = 1;</code></pre>"
            + "<pre><code class=\"language-text-plain\">a &lt;b&gt;</code></pre>"
        let webView = try await load(body)
        try await waitUntil("document.querySelectorAll('.trinote-code')[1].querySelector('code span[class]') !== null", in: webView)

        let texts = try await webView.evaluateJavaScript("Array.from(document.querySelectorAll('pre > code')).map(c => c.textContent)") as? [String]
        XCTAssertEqual(texts, [Self.python, "SELECT name FROM notes WHERE id = 1;", "a <b>"])
        let numbers = try await webView.evaluateJavaScript("Array.from(document.querySelectorAll('.trinote-code__line')).map(l => l.dataset.line).join(' ')") as? String
        XCTAssertEqual(numbers, "1 2 3 4 5 6 7 8 9 10")
        let classes = try await webView.evaluateJavaScript("Array.from(document.querySelectorAll('.trinote-code')).map(b => b.className)") as? [String]
        XCTAssertEqual(classes, [
            "trinote-code trinote-code--numbers trinote-code--folds trinote-code--copy",
            "trinote-code trinote-code--wrap trinote-code--copy",
            "trinote-code trinote-code--copy",
        ])
        let tab = try await webView.evaluateJavaScript("getComputedStyle(document.querySelector('pre')).tabSize") as? String
        XCTAssertEqual(tab, "2")
        // `def` is a keyword in the theme's colour, not the text's.
        let differs = try await webView.evaluateJavaScript("""
        (function() {
          var word = Array.from(document.querySelectorAll('code span')).find(s => s.textContent === 'def');
          return !!word && getComputedStyle(word).color !== getComputedStyle(word.closest('code')).color;
        })()
        """) as? Bool
        XCTAssertEqual(differs, true)
    }

    func testBlocksFollowTheSyncedOptionsUnlessTheyHaveTheirOwn() async throws {
        let options = CodeBlockOptions(values: ["codeBlockWordWrap": "true", "codeBlockLineNumbers": "true", "codeBlockTabWidth": "8"])
        let webView = try await load(
            "<pre><code class=\"language-text-x-csrc\">int a;</code></pre>"
                + "<pre data-code-wrap-lines=\"false\" data-code-line-numbers=\"false\"><code class=\"language-text-x-csrc\">int b;</code></pre>",
            config: CodeDisplayConfig(options: options)
        )
        let classes = try await webView.evaluateJavaScript("Array.from(document.querySelectorAll('.trinote-code')).map(b => b.className + ' ' + getComputedStyle(b.querySelector('pre')).tabSize)") as? [String]
        XCTAssertEqual(classes, [
            "trinote-code trinote-code--wrap trinote-code--numbers trinote-code--copy 8", "trinote-code trinote-code--copy 8",
        ])
    }

    func testFoldingHidesLinesAndASearchOpensThem() async throws {
        let webView = try await load("<pre><code class=\"language-text-x-python\">\(Self.python.replacingOccurrences(of: "\"", with: "&quot;"))</code></pre>")
        try await waitUntil("document.querySelector('code span[class^=l]') !== null", in: webView)
        let height = "document.querySelector('pre').getBoundingClientRect().height"
        let full = try await webView.evaluateJavaScript(height) as? Double ?? 0
        // The arrows are beside `def` and `if`.
        let count = try await webView.evaluateJavaScript("document.querySelectorAll('.trinote-code__line--fold').length") as? Int
        XCTAssertEqual(count, 2)
        _ = try await webView.evaluateJavaScript("document.querySelector('.trinote-code__line--fold').click(); 1")
        let folded = try await webView.evaluateJavaScript(height) as? Double ?? 0
        XCTAssertEqual(full - folded, 5 * 21, accuracy: 1)
        let text = "document.querySelector('pre > code').textContent"
        let ellipsis = try await webView.evaluateJavaScript("getComputedStyle(document.querySelector('.trinote-code__ellipsis'), '::before').content") as? String
        XCTAssertEqual(ellipsis, "\"…\"")
        let whileFolded = try await webView.evaluateJavaScript(text) as? String
        XCTAssertEqual(whileFolded, Self.python)

        // `"Hello, " + name` runs over coloured pieces, in the folded part.
        _ = try await webView.evaluateJavaScript("window.__trinoteFind.search('\"Hello, \" + name'); 1")
        let found = try await webView.evaluateJavaScript("[window.__trinoteFind.matchCount(), document.querySelectorAll('.trinote-code__folded').length]") as? [Int]
        XCTAssertEqual(found, [1, 0])
        let marked = try await webView.evaluateJavaScript("Array.from(document.querySelectorAll('mark')).map(m => m.textContent).join('')") as? String
        XCTAssertEqual(marked, "\"Hello, \" + name")
        _ = try await webView.evaluateJavaScript("window.__trinoteFind.clear(); 1")
        let after = try await webView.evaluateJavaScript(text) as? String
        XCTAssertEqual(after, Self.python)
        let opened = try await webView.evaluateJavaScript(height) as? Double
        XCTAssertEqual(opened ?? 0, full, accuracy: 1)
    }

    func testCopySendsTheCodeAndLinksInsideStay() async throws {
        let webView = try await load("<pre><code class=\"language-text-javascript\">let a = <a class=\"reference-link\" href=\"#root/abc\">note</a>;<br>let b = 2;</code></pre>")
        try await waitUntil("document.querySelector('code span[class^=l]') !== null", in: webView)
        _ = try await webView.evaluateJavaScript("document.querySelector('.trinote-code__copy').click(); 1")
        for _ in 0..<40 where page.copied.isEmpty { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertEqual(page.copied, ["let a = note;\nlet b = 2;"])
        let link = try await webView.evaluateJavaScript("document.querySelector('code a.reference-link').innerHTML") as? String
        XCTAssertEqual(link, "note")
    }

    func testFixedSizeAndPosition() async throws {
        let long = (1...80).map { "line \($0)" }.joined(separator: "\n")
        let body = "<pre data-box-size=\"resizable\" data-position=\"wrap-right\" style=\"--include-note-width:50%;--include-note-height:10em\">"
            + "<code class=\"language-text-plain\">\(long)</code></pre><p>Beside it</p>"
        let read = "(function() { var b = document.querySelector('.trinote-code'); var r = b.getBoundingClientRect(); return [getComputedStyle(b).cssFloat, r.height, r.width / (document.body.clientWidth - 32)]; })()"
        let wide = try await load(body, width: 1000)
        let onPad = try await wide.evaluateJavaScript(read) as? [Any]
        XCTAssertEqual(onPad?.first as? String, "right")
        XCTAssertEqual(onPad?[1] as? Double ?? 0, 140, accuracy: 45)
        XCTAssertEqual(onPad?[2] as? Double ?? 0, 0.5, accuracy: 0.01)
        // On a phone it takes the full width, as in Trilium's mobile layout.
        let narrow = try await load(body)
        let onPhone = try await narrow.evaluateJavaScript(read) as? [Any]
        XCTAssertEqual(onPhone?.first as? String, "none")
        XCTAssertEqual(onPhone?[2] as? Double ?? 0, 1, accuracy: 0.01)
    }

    func testOptionsAreRememberedPerServer() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "CodeBlockReadingTests"))
        defer { defaults.removePersistentDomain(forName: "CodeBlockReadingTests") }
        let options = CodeBlockOptions(values: ["codeBlockLineNumbers": "true", "codeBlockTabWidth": "2"])
        CodeDisplaySettings.options.save(options, profileId: "one", defaults: defaults)
        XCTAssertEqual(CodeDisplaySettings.config(optionsText: defaults.string(forKey: CodeDisplaySettings.optionsKey) ?? "", lightTheme: "a", darkTheme: "b").options, options)
        CodeDisplaySettings.options.activate(profileId: "two", defaults: defaults)
        XCTAssertNil(defaults.string(forKey: CodeDisplaySettings.optionsKey))
        CodeDisplaySettings.options.activate(profileId: "one", defaults: defaults)
        XCTAssertNotNil(defaults.string(forKey: CodeDisplaySettings.optionsKey))
    }

    func testThemesAreListed() {
        XCTAssertEqual(CodeTheme.all.count, 35)
        XCTAssertEqual(CodeTheme.theme(id: CodeTheme.defaultLightID)?.variant, .light)
        XCTAssertEqual(CodeTheme.theme(id: CodeTheme.defaultDarkID)?.variant, .dark)
    }
}
