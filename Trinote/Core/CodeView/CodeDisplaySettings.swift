import Foundation

/// How code is drawn in the note web views: Trilium's options for code blocks, and the themes chosen on this device.
struct CodeDisplayConfig: Equatable {
    var options = CodeBlockOptions()
    var lightTheme = CodeTheme.defaultLightID
    var darkTheme = CodeTheme.defaultDarkID

    /// The `renderBlocks(…)` options for `vendor/code-view.js`, without the functions the page adds.
    var json: String {
        let payload: [String: Any] = [
            "wrap": options.wrapsLines,
            "lineNumbers": options.showsLineNumbers,
            "tabWidth": options.tabWidth,
            "light": lightTheme,
            "dark": darkTheme,
            "labels": [
                "copy": String(localized: "Copy Code", comment: "Accessibility: button on a code block"),
                "copied": String(localized: "Copied", comment: "Accessibility: a code block's Copy button after a tap"),
                "fold": String(localized: "Fold Lines", comment: "Accessibility: arrow beside a line of code that hides the lines under it"),
                "unfold": String(localized: "Unfold Lines", comment: "Accessibility: arrow beside a line of code that shows the lines under it again"),
            ],
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8)
        else { return "{}" }
        // Safe inside an inline <script>.
        return text.replacingOccurrences(of: "</", with: "<\\/")
    }

    /// The text editor's `setCodeDisplay(…)` argument (`code-blocks.js`).
    var editorJSON: String {
        let payload: [String: Any] = [
            "wrap": options.wrapsLines,
            "lineNumbers": options.showsLineNumbers,
            "tabWidth": options.tabWidth,
            "light": lightTheme,
            "dark": darkTheme,
            "names": Self.languageTitles,
            "labels": [
                "auto": CodeBlockSettings.automaticLanguageTitle,
                "options": String(localized: "Code Block Options", comment: "Title of the sheet with a code block's language, wrapping and size; also its button's accessibility label"),
            ],
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8)
        else { return "{}" }
        return text
    }

    private static let languageTitles: [String: String] = {
        var titles: [String: String] = [:]
        for language in CodeNoteLanguage.defaults {
            titles[CodeNoteLanguage.codeBlockLanguage(forMime: language.mime)] = language.title
        }
        return titles
    }()
}

/// Trilium's synced options for the code blocks of text notes, which blocks without settings of their own follow.
struct CodeBlockOptions: Codable, Equatable {
    var wrapsLines = false
    var showsLineNumbers = false
    var tabWidth = 4

    init() {}

    init(values: [String: String]) {
        wrapsLines = values["codeBlockWordWrap"] == "true"
        showsLineNumbers = values["codeBlockLineNumbers"] == "true"
        if let width = values["codeBlockTabWidth"].flatMap(Int.init), (1...16).contains(width) { tabWidth = width }
    }
}

/// Where the settings live: the options per server, the themes on the device.
enum CodeDisplaySettings {
    static let options = ServerOptionsCache<CodeBlockOptions>(name: "codeBlockOptions")
    static let optionsKey = options.activeKey
    static let lightThemeKey = "codeThemeLight"
    static let darkThemeKey = "codeThemeDark"

    static func config(optionsText: String, lightTheme: String, darkTheme: String) -> CodeDisplayConfig {
        CodeDisplayConfig(options: options.value(from: optionsText) ?? CodeBlockOptions(), lightTheme: lightTheme, darkTheme: darkTheme)
    }
}

/// A colour theme for code, as Trilium offers them. The list is written by `Resources/code-view-build`.
struct CodeTheme: Decodable, Identifiable, Equatable {
    enum Variant: String, Decodable { case light, dark }

    let id: String
    let name: String
    let variant: Variant
    let background: String
    let foreground: String

    static let defaultLightID = "vs-code-light"
    static let defaultDarkID = "vs-code-dark"

    static let all: [CodeTheme] = {
        guard let url = Bundle.main.url(forResource: "code-themes", withExtension: "json", subdirectory: "vendor"),
              let data = try? Data(contentsOf: url),
              let themes = try? JSONDecoder().decode([CodeTheme].self, from: data)
        else { return [] }
        return themes
    }()

    static func theme(id: String) -> CodeTheme? { all.first { $0.id == id } }
}

/// The scripts that draw code blocks in a reading view.
enum CodeBlockHTML {
    static let copyHandlerName = "codeCopy"

    /// Diagrams are code blocks too, but `content-blocks.js` has replaced them by the time this runs.
    static func bodyHasCodeBlocks(_ body: String) -> Bool {
        guard body.containsASCII("<pre") else { return false }
        return body.containsASCII("<code")
    }

    static let scriptIsBundled =
        Bundle.main.url(forResource: "code-view", withExtension: "js", subdirectory: "vendor") != nil

    static func isUsed(in body: String) -> Bool { bodyHasCodeBlocks(body) && scriptIsBundled }

    static func readingViewSnippet(body: String, config: CodeDisplayConfig) -> String {
        guard isUsed(in: body) else { return "" }
        return """
        <script src="vendor/code-view.js"></script>
        <script>
        (function() {
          if (!window.TrinoteCode) return;
          var options = \(config.json);
          options.copy = function(text) {
            try { window.webkit.messageHandlers.\(copyHandlerName).postMessage(text); } catch (e) {}
          };
          options.changed = function() { try { reportHeight(); } catch (e) {} };
          TrinoteCode.renderBlocks(document, options).catch(function(e) { trinoteSendDebug('[CODE] ' + e); });
        })();
        </script>
        """
    }
}
