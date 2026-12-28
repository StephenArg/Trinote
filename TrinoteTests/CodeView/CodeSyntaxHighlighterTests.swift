import XCTest
@testable import Trinote

/// Code notes, coloured natively by `vendor/code-view.js`.
@MainActor
final class CodeSyntaxHighlighterTests: XCTestCase {
    private let light = CodeTheme.theme(id: CodeTheme.defaultLightID)

    private func colour(of word: String, in text: NSAttributedString) -> UIColor? {
        let range = (text.string as NSString).range(of: word)
        return range.location == NSNotFound ? nil : text.attribute(.foregroundColor, at: range.location, effectiveRange: nil) as? UIColor
    }

    func testEveryLanguageIsKnownToTheBundle() async throws {
        let theme = try XCTUnwrap(light)
        // Something every language has a colour for.
        let sample = #"""
        if x == 1 then print("a") end // c
        # d
        -- e
        <a b="c">1</a> <% if (x) { "a"; 12 } %> <%= "b" %>
        { "k": 12 } {{ x | upper }} {% if y %} {if $z}
        \section{Title} $a^2$ % f
        [abc]+(d|e)*
        From a@example.org Thu Jan  1 00:00:00 2026
        Subject: b
        * Thu Jan 01 2026 A <a@b.c>
        .TH NAME 1
        %p.name text
        node "arg" key=1
        **bold** ``code``
        12:00:00.000 ERROR failed
        #book note.title = "x" AND orderBy
        lw $t0, 4($sp)

        """#
        var missing: [String] = []
        for language in CodeNoteLanguage.defaults where language.mime != "text/plain" {
            let text = await CodeHighlightEngine.shared.highlight(sample, mime: language.mime, theme: theme)
            if text == nil { missing.append(language.mime) } else { XCTAssertEqual(text?.string, sample, language.mime) }
        }
        // Plain in Trilium too, except for its own log and search syntax.
        let plain: Set = [
            "application/vnd.kdl", "application/x-aspx", "application/x-ejs", "application/x-erb", "application/x-jsp", "text/x-asm-mips",
            "text/x-haml", "text/x-rst", "text/x-slim", "text/x-soy", "text/x-trilium-log", "text/x-trilium-search",
        ]
        XCTAssertEqual(Set(missing), plain)
        for mime in ["text/x-swift", "text/x-python", "application/javascript;env=backend", "application/javascript;env=frontend", "application/json",
                     "text/x-sqlite;schema=trilium", "text/x-c++src", "text/x-sh", "text/x-markdown", "text/x-gdscript", "text/x-abap"] {
            XCTAssertFalse(missing.contains(mime), mime)
        }
    }

    func testColoursAndTextStyles() async throws {
        let code = "// é 👩‍👩‍👧 hello\nfunc hello() {\n  print(\"hi\")\n}"
        let drawn = await CodeSyntaxHighlighter.highlighted(code, mime: "text/x-swift", theme: light)
        let text = try XCTUnwrap(drawn)
        XCTAssertEqual(text.string, code)
        let keyword = try XCTUnwrap(colour(of: "func", in: text)), string = try XCTUnwrap(colour(of: "\"hi\"", in: text))
        XCTAssertNotEqual(keyword, string)
        XCTAssertEqual(colour(of: "é", in: text), colour(of: "hello\n", in: text), "one comment")
        // Reading it again needs no work.
        XCTAssertTrue(CodeSyntaxHighlighter.cached(code, mime: "text/x-swift", theme: light) === text)
        XCTAssertNil(CodeSyntaxHighlighter.cached(code, mime: "text/x-swift", theme: CodeTheme.theme(id: "dracula")))
    }

    func testPlainAndUnknownCodeStaysPlain() async {
        for mime in ["text/plain", "text/x-no-such-language", ""] {
            let text = await CodeSyntaxHighlighter.highlighted("hello world", mime: mime, theme: light)
            XCTAssertNil(text, mime)
        }
        XCTAssertEqual(CodeSyntaxHighlighter.plain("hello", theme: light).string, "hello")
    }

    func testAttributesOfAThemesDeclarations() throws {
        let attributes = CodeHighlightEngine.attributes("color:#0080ff;font-weight:bold;font-style:italic;text-decoration:underline")
        XCTAssertEqual(attributes[.foregroundColor] as? UIColor, UIColor(red: 0, green: 128 / 255, blue: 1, alpha: 1))
        let traits = try XCTUnwrap(attributes[.font] as? UIFont).fontDescriptor.symbolicTraits
        XCTAssertTrue(traits.contains(.traitBold) && traits.contains(.traitItalic) && traits.contains(.traitMonoSpace))
        XCTAssertNotNil(attributes[.underlineStyle])
        XCTAssertEqual(UIColor(cssHex: "#fff"), UIColor(red: 1, green: 1, blue: 1, alpha: 1))
        XCTAssertNil(UIColor(cssHex: "red"))
    }

    func testEveryThemeCanBeDrawn() {
        XCTAssertEqual(CodeTheme.all.count, 35)
        for theme in CodeTheme.all {
            XCTAssertNotNil(UIColor(cssHex: theme.background), theme.id)
            XCTAssertNotNil(UIColor(cssHex: theme.foreground), theme.id)
        }
        XCTAssertEqual(CodeTheme.chosen(light: "nord", dark: "gone", isDark: false)?.id, "nord")
        XCTAssertEqual(CodeTheme.chosen(light: "nord", dark: "gone", isDark: true)?.id, CodeTheme.defaultDarkID)
    }

    func testALongNoteIsColouredInTime() async throws {
        let line = "    let value = compute(\"text\", 42) // note\n"
        let code = String(repeating: line, count: 5000)
        let start = Date()
        let text = await CodeHighlightEngine.shared.highlight(code, mime: "text/x-swift", theme: try XCTUnwrap(light))
        XCTAssertEqual(text?.length, code.utf16.count)
        print("LONG NOTE \(code.utf16.count) characters in \(Date().timeIntervalSince(start)) s")
        XCTAssertLessThan(Date().timeIntervalSince(start), 8)
    }
}
