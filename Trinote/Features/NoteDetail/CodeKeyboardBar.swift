import SwiftUI
import UIKit

// MARK: - Indentation

/// What the code keyboard bar's Indent and Outdent keys do to the text. Works in UTF-16 offsets, as `UITextView` does.
enum CodeIndentation {
    /// One edit to the text: `range` becomes `replacement`, then `selection` is selected.
    struct Edit: Equatable {
        let range: NSRange
        let replacement: String
        let selection: NSRange
    }

    /// The note's own indent: a tab when a line starts with one, else the smallest run of leading spaces (2 to 8), else
    /// 4 spaces. Python refuses a file that mixes the two, so the keys follow what's already there.
    static func unit(for text: String) -> String {
        var smallest: Int?
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            guard let first = line.first else { continue }
            if first == "\t" { return "\t" }
            guard first == " " else { continue }
            let count = line.prefix { $0 == " " }.count
            // A line of only spaces says nothing about the indent.
            guard count < line.count else { continue }
            smallest = min(smallest ?? count, count)
        }
        guard let smallest, (2...8).contains(smallest) else { return "    " }
        return String(repeating: " ", count: smallest)
    }

    /// Indent. With nothing selected it indents at the cursor (in a line's leading spaces, up to the next indent stop);
    /// with a selection, every line the selection touches moves in by one level.
    static func indent(_ text: String, selection: NSRange, unit: String) -> Edit {
        let ns = text as NSString
        guard selection.length > 0 else {
            let lineStart = ns.lineRange(for: NSRange(location: selection.location, length: 0)).location
            let before = ns.substring(with: NSRange(location: lineStart, length: selection.location - lineStart))
            var insert = unit
            if unit.first == " ", before.allSatisfy({ $0 == " " }) {
                let width = unit.count
                insert = String(repeating: " ", count: width - before.count % width)
            }
            let length = (insert as NSString).length
            return Edit(
                range: NSRange(location: selection.location, length: 0),
                replacement: insert,
                selection: NSRange(location: selection.location + length, length: 0)
            )
        }
        let block = lineBlock(in: ns, selection: selection)
        let lines = ns.substring(with: block).components(separatedBy: "\n")
        let replacement = lines.map { $0.isEmpty ? $0 : unit + $0 }.joined(separator: "\n")
        return Edit(range: block, replacement: replacement, selection: NSRange(location: block.location, length: (replacement as NSString).length))
    }

    /// Outdent: the cursor's line, or every line the selection touches, loses one level (a tab, or up to an indent's
    /// width of spaces). Nil when no line has anything to lose.
    static func outdent(_ text: String, selection: NSRange, unit: String) -> Edit? {
        let ns = text as NSString
        let block = lineBlock(in: ns, selection: selection)
        let width = unit == "\t" ? 4 : max(unit.count, 1)
        var removedFromFirst = 0
        var changed = false
        let lines = ns.substring(with: block).components(separatedBy: "\n")
        let outdented = lines.enumerated().map { index, line -> String in
            let drop: Int
            if line.hasPrefix("\t") {
                drop = 1
            } else {
                drop = min(line.prefix { $0 == " " }.count, width)
            }
            if drop > 0 { changed = true }
            if index == 0 { removedFromFirst = drop }
            return String(line.dropFirst(drop))
        }
        guard changed else { return nil }
        let replacement = outdented.joined(separator: "\n")
        if selection.length == 0 {
            // The cursor keeps its place in the line's text; inside the removed indent, it lands at the line's start.
            let column = selection.location - block.location
            let cursor = block.location + max(0, column - removedFromFirst)
            return Edit(range: block, replacement: replacement, selection: NSRange(location: cursor, length: 0))
        }
        return Edit(range: block, replacement: replacement, selection: NSRange(location: block.location, length: (replacement as NSString).length))
    }

    /// The whole lines the selection touches, without the last line's line break. A selection ending right at the start
    /// of a line doesn't take that line in.
    private static func lineBlock(in text: NSString, selection: NSRange) -> NSRange {
        var last = selection.location + selection.length
        if selection.length > 0, last > selection.location, last <= text.length, text.character(at: last - 1) == 10 {
            last -= 1
        }
        let first = text.lineRange(for: NSRange(location: selection.location, length: 0)).location
        let lastLine = text.lineRange(for: NSRange(location: min(last, text.length), length: 0))
        var end = lastLine.location + lastLine.length
        if end > lastLine.location, end <= text.length, text.character(at: end - 1) == 10 { end -= 1 }
        return NSRange(location: first, length: max(end, first) - first)
    }
}

// MARK: - Keys

enum CodeKeyboardKey: Hashable {
    case indent
    case outdent
    case text(String)
    case hideKeyboard

    /// The symbols, Python's and JavaScript's most used first; the row scrolls for the rest.
    static let symbols: [String] = [
        "(", ")", "[", "]", "{", "}", "\"", "'", ":", "=", "_", "#",
        "<", ">", "+", "-", "*", "/", "\\", "|", "&", "!", "?", "%", ";", ",", ".", "`", "~", "^", "@", "$",
    ]
}

/// The bar above the keyboard while editing a code note: Indent, Outdent, the symbols code needs, and Hide Keyboard.
struct CodeKeyboardBar: View {
    let press: (CodeKeyboardKey) -> Void

    var body: some View {
        HStack(spacing: 6) {
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    key(.indent) {
                        Image(systemName: "arrow.right.to.line")
                    }
                    .accessibilityLabel(String(localized: "Indent", comment: "Code keyboard bar: indent key"))
                    key(.outdent) {
                        Image(systemName: "arrow.left.to.line")
                    }
                    .accessibilityLabel(String(localized: "Outdent", comment: "Code keyboard bar: outdent key"))
                    ForEach(CodeKeyboardKey.symbols, id: \.self) { symbol in
                        key(.text(symbol)) {
                            Text(verbatim: symbol)
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
            }
            .scrollIndicators(.hidden)
            key(.hideKeyboard) {
                Image(systemName: "keyboard.chevron.compact.down")
            }
            .accessibilityLabel(String(localized: "Hide Keyboard", comment: "Button that lowers the on-screen keyboard while typing sideways"))
            .padding(.trailing, 8)
        }
        .frame(height: CodeKeyboardAccessoryView.height)
    }

    private func key(_ key: CodeKeyboardKey, @ViewBuilder label: () -> some View) -> some View {
        Button { press(key) } label: {
            label()
                .font(.system(size: 18, weight: .regular, design: .monospaced))
                .frame(minWidth: 36, minHeight: 36)
                .padding(.horizontal, 2)
                .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(CodeKeyStyle())
    }
}

private struct CodeKeyStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        configuration.label
            .foregroundStyle(.primary)
            .background(.regularMaterial, in: shape)
            .overlay {
                shape.fill(Color.primary.opacity(configuration.isPressed ? 0.14 : 0))
            }
            .overlay(shape.strokeBorder(Color.primary.opacity(0.08)))
            .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
    }
}

// MARK: - Accessory view

/// The bar as the text view's `inputAccessoryView`. Keys type through the text view, so the editor's text, its undo
/// and the keyboard all see them as typing.
final class CodeKeyboardAccessoryView: UIView, UIInputViewAudioFeedback {
    static let height: CGFloat = 48

    weak var textView: UITextView?
    private var host: UIHostingController<CodeKeyboardBar>?

    var enableInputClicksWhenVisible: Bool { true }

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 320, height: Self.height))
        autoresizingMask = .flexibleWidth
        backgroundColor = .clear
        let host = UIHostingController(rootView: CodeKeyboardBar { [weak self] key in self?.press(key) })
        host.view.backgroundColor = .clear
        host.safeAreaRegions = []
        host.view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: trailingAnchor),
            host.view.topAnchor.constraint(equalTo: topAnchor),
            host.view.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        self.host = host
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: Self.height)
    }

    func press(_ key: CodeKeyboardKey) {
        guard let textView else { return }
        UIDevice.current.playInputClick()
        switch key {
        case .text(let symbol):
            textView.insertText(symbol)
        case .indent:
            let edit = CodeIndentation.indent(textView.text, selection: textView.selectedRange, unit: CodeIndentation.unit(for: textView.text))
            apply(edit, to: textView)
        case .outdent:
            guard let edit = CodeIndentation.outdent(textView.text, selection: textView.selectedRange, unit: CodeIndentation.unit(for: textView.text)) else { return }
            apply(edit, to: textView)
        case .hideKeyboard:
            textView.resignFirstResponder()
        }
    }

    private func apply(_ edit: CodeIndentation.Edit, to textView: UITextView) {
        if edit.range.length == 0, edit.selection.length == 0 {
            textView.selectedRange = edit.range
            textView.insertText(edit.replacement)
            return
        }
        guard let start = textView.position(from: textView.beginningOfDocument, offset: edit.range.location),
              let end = textView.position(from: start, offset: edit.range.length),
              let range = textView.textRange(from: start, to: end) else { return }
        textView.replace(range, withText: edit.replacement)
        textView.selectedRange = edit.selection
    }
}

// MARK: - Editor setup

extension View {
    /// Sets a code editor's `TextEditor` up for code: no curly quotes, long dashes, autocorrection, capitals or spell
    /// check, and the code keyboard bar above the keyboard. Apply it to the `TextEditor` itself.
    func codeEditorKeyboard(_ enabled: Bool) -> some View {
        modifier(CodeEditorKeyboardModifier(enabled: enabled))
    }
}

private struct CodeEditorKeyboardModifier: ViewModifier {
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content
                .autocorrectionDisabled(true)
                .textInputAutocapitalization(.never)
                .background(CodeEditorTextViewProbe())
        } else {
            content
        }
    }
}

/// Finds the `UITextView` behind a SwiftUI `TextEditor` (it sits behind it, the same size) and sets it up for code.
/// SwiftUI has no setting for smart quotes or an accessory view, so they're set on the text view itself.
private struct CodeEditorTextViewProbe: UIViewRepresentable {
    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ uiView: ProbeView, context: Context) {
        uiView.scheduleSearch()
    }

    static func dismantleUIView(_ uiView: ProbeView, coordinator: ()) {
        uiView.release()
    }

    final class ProbeView: UIView {
        private weak var textView: UITextView?
        private var accessory: CodeKeyboardAccessoryView?
        private var beginObserver: NSObjectProtocol?
        private var searchScheduled = false

        override func didMoveToWindow() {
            super.didMoveToWindow()
            scheduleSearch()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            scheduleSearch()
        }

        func scheduleSearch() {
            guard !searchScheduled, textView == nil else { return }
            searchScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.searchScheduled = false
                guard self.textView == nil, let found = CoveringScrollView.find(for: self) as? UITextView else { return }
                self.attach(found)
            }
        }

        private func attach(_ textView: UITextView) {
            self.textView = textView
            let accessory = self.accessory ?? CodeKeyboardAccessoryView()
            accessory.textView = textView
            self.accessory = accessory
            configure(textView)
            // SwiftUI could set the text view up again on a later update; its next editing session puts things back.
            beginObserver = NotificationCenter.default.addObserver(
                forName: UITextView.textDidBeginEditingNotification, object: textView, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let textView = self.textView else { return }
                    self.configure(textView)
                }
            }
        }

        private func configure(_ textView: UITextView) {
            var changed = false
            if textView.smartQuotesType != .no || textView.smartDashesType != .no || textView.smartInsertDeleteType != .no
                || textView.autocorrectionType != .no || textView.autocapitalizationType != .none
                || textView.spellCheckingType != .no || textView.inlinePredictionType != .no {
                textView.smartQuotesType = .no
                textView.smartDashesType = .no
                textView.smartInsertDeleteType = .no
                textView.autocorrectionType = .no
                textView.autocapitalizationType = .none
                textView.spellCheckingType = .no
                textView.inlinePredictionType = .no
                changed = true
            }
            if textView.inputAccessoryView !== accessory {
                textView.inputAccessoryView = accessory
                changed = true
            }
            if changed, textView.isFirstResponder { textView.reloadInputViews() }
        }

        /// The editor turned into another kind (Markdown, say) or went away: the text view goes back to normal.
        func release() {
            if let beginObserver { NotificationCenter.default.removeObserver(beginObserver) }
            beginObserver = nil
            guard let textView else { return }
            if textView.inputAccessoryView === accessory { textView.inputAccessoryView = nil }
            textView.smartQuotesType = .default
            textView.smartDashesType = .default
            textView.smartInsertDeleteType = .default
            textView.spellCheckingType = .default
            textView.inlinePredictionType = .default
            if textView.isFirstResponder { textView.reloadInputViews() }
            self.textView = nil
        }
    }
}
