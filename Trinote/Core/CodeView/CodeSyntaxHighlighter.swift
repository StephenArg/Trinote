import JavaScriptCore
import os
import UIKit

/// Colours code notes with the languages and themes of `vendor/code-view.js`, the same as code blocks in text notes.
enum CodeSyntaxHighlighter {
    static let fontSize: CGFloat = 17

    /// The code in the theme's text colour, shown until (or instead of) its colours.
    static func plain(_ code: String, theme: CodeTheme?) -> NSAttributedString {
        NSAttributedString(string: code, attributes: [.font: font([]), .foregroundColor: textColor(theme)])
    }

    /// The coloured code, when it was drawn before. Reopening a note then doesn't flash.
    @MainActor
    static func cached(_ code: String, mime: String, theme: CodeTheme?) -> NSAttributedString? {
        cache.object(forKey: key(code, mime: mime, theme: theme))
    }

    /// `nil` for plain text, an unknown language, or code its parser can't read. Runs off the main thread.
    @MainActor
    static func highlighted(_ code: String, mime: String, theme: CodeTheme?) async -> NSAttributedString? {
        guard let theme, !code.isEmpty else { return nil }
        guard let text = await CodeHighlightEngine.shared.highlight(code, mime: mime, theme: theme), !Task.isCancelled else { return nil }
        cache.setObject(text, forKey: key(code, mime: mime, theme: theme), cost: code.utf16.count)
        return text
    }

    @MainActor
    private static let cache: NSCache<NSString, NSAttributedString> = {
        let cache = NSCache<NSString, NSAttributedString>()
        cache.countLimit = 6
        cache.totalCostLimit = 600_000
        return cache
    }()

    private static func key(_ code: String, mime: String, theme: CodeTheme?) -> NSString {
        "\(theme?.id ?? "")\n\(mime)\n\(code)" as NSString
    }

    fileprivate static func textColor(_ theme: CodeTheme?) -> UIColor {
        theme.flatMap { UIColor(cssHex: $0.foreground) } ?? .label
    }

    fileprivate static func font(_ traits: UIFontDescriptor.SymbolicTraits, weight: UIFont.Weight = .regular) -> UIFont {
        let base = UIFont.monospacedSystemFont(ofSize: fontSize, weight: weight)
        guard !traits.isEmpty, let descriptor = base.fontDescriptor.withSymbolicTraits(base.fontDescriptor.symbolicTraits.union(traits)) else { return base }
        return UIFont(descriptor: descriptor, size: fontSize)
    }
}

/// `vendor/code-view.js` in a JavaScript context of its own, kept only while code is being read.
final class CodeHighlightEngine: @unchecked Sendable {
    static let shared = CodeHighlightEngine()

    /// What is coloured of one note; the rest stays in the text colour.
    private static let limits = "{ lines: 20000, characters: 300000, milliseconds: 1500 }"
    private static let idleSeconds = 45.0

    private struct Answer: Decodable {
        let styles: [String]
        /// Start, length and style number of each piece.
        let tokens: [Int]
    }

    /// Everything below is used on this queue only.
    private let queue = DispatchQueue(label: "trinote.code-highlight", qos: .userInitiated)
    private var context: JSContext?
    private var release: DispatchWorkItem?

    func highlight(_ code: String, mime: String, theme: CodeTheme) async -> NSAttributedString? {
        let isCancelled = OSAllocatedUnfairLock(initialState: false)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.async {
                    let text = isCancelled.withLock { $0 } ? nil : self.draw(code, mime: mime, theme: theme)
                    continuation.resume(returning: text)
                }
            }
        } onCancel: {
            isCancelled.withLock { $0 = true }
        }
    }

    private func draw(_ code: String, mime: String, theme: CodeTheme) -> NSAttributedString? {
        guard let answer = tokens(code, mime: mime, themeID: theme.id), !answer.tokens.isEmpty else { return nil }
        let text = NSMutableAttributedString(attributedString: CodeSyntaxHighlighter.plain(code, theme: theme))
        let styles = answer.styles.map(Self.attributes)
        text.beginEditing()
        for index in stride(from: 0, to: answer.tokens.count - 2, by: 3) {
            let range = NSRange(location: answer.tokens[index], length: answer.tokens[index + 1])
            guard styles.indices.contains(answer.tokens[index + 2]), NSMaxRange(range) <= text.length else { continue }
            text.addAttributes(styles[answer.tokens[index + 2]], range: range)
        }
        text.endEditing()
        return text
    }

    private func tokens(_ code: String, mime: String, themeID: String) -> Answer? {
        guard let context = readyContext() else { return nil }
        context.exception = nil
        // A language loads through promises, which are settled by the time the call returns.
        _ = context.evaluateScript("(function(name, code) { TrinoteCode.prepare(name, code); })")?.call(withArguments: [mime, code])
        let json = context.evaluateScript("(function(code, name, theme) { return TrinoteCode.nativeTokens(code, name, theme, \(Self.limits)); })")?
            .call(withArguments: [code, mime, themeID])?.toString()
        if let exception = context.exception { Log.ui.error("Code highlighting failed: \(exception)") }
        guard let json, let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(Answer.self, from: data)
    }

    private func readyContext() -> JSContext? {
        release?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.context = nil }
        release = item
        queue.asyncAfter(deadline: .now() + Self.idleSeconds, execute: item)
        if let context { return context }
        guard let url = Bundle.main.url(forResource: "code-view", withExtension: "js", subdirectory: "vendor"),
              let script = try? String(contentsOf: url, encoding: .utf8),
              let fresh = JSContext()
        else { return nil }
        fresh.evaluateScript(script, withSourceURL: url)
        guard fresh.objectForKeyedSubscript("TrinoteCode")?.isObject == true else {
            Log.ui.error("code-view.js didn't start: \(fresh.exception?.toString() ?? "no reason given")")
            return nil
        }
        context = fresh
        return fresh
    }

    /// A theme's declarations (`color:#0000ff;font-weight:bold`) as text attributes.
    static func attributes(_ declarations: String) -> [NSAttributedString.Key: Any] {
        var attributes: [NSAttributedString.Key: Any] = [:]
        var traits: UIFontDescriptor.SymbolicTraits = []
        var weight = UIFont.Weight.regular
        for declaration in declarations.split(separator: ";") {
            let parts = declaration.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { continue }
            switch (parts[0], parts[1]) {
            case ("color", let value): attributes[.foregroundColor] = UIColor(cssHex: value)
            case ("font-weight", "bold"): traits.insert(.traitBold)
            case ("font-weight", let value): weight = (Int(value) ?? 400) >= 600 ? .bold : (Int(value) ?? 400) >= 500 ? .medium : .regular
            case ("font-style", "italic"): traits.insert(.traitItalic)
            case ("text-decoration", "underline"): attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
            case ("text-decoration", "line-through"): attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            default: break
            }
        }
        if !traits.isEmpty || weight != .regular { attributes[.font] = CodeSyntaxHighlighter.font(traits, weight: weight) }
        return attributes
    }
}

extension UIColor {
    /// `#rgb`, `#rrggbb` or `#rrggbbaa`.
    convenience init?(cssHex text: String) {
        guard text.hasPrefix("#"), let value = UInt64(text.dropFirst(), radix: 16) else { return nil }
        func part(_ shift: UInt64) -> CGFloat { CGFloat((value >> shift) & 0xFF) / 255 }
        switch text.count - 1 {
        case 3:
            func digit(_ shift: UInt64) -> CGFloat { CGFloat((value >> shift) & 0xF) / 15 }
            self.init(red: digit(8), green: digit(4), blue: digit(0), alpha: 1)
        case 6: self.init(red: part(16), green: part(8), blue: part(0), alpha: 1)
        case 8: self.init(red: part(24), green: part(16), blue: part(8), alpha: part(0))
        default: return nil
        }
    }
}
