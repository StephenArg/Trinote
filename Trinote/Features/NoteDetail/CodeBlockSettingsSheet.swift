import SwiftUI
import UIKit

/// A code block whose ⋯ button was tapped in the text editor.
struct CodeBlockSheetRequest: Identifiable {
    let id = UUID()
    let pos: Int
    /// Trilium's name for the language on a code block (`text-x-python`), empty when it has none.
    let language: String
    let text: String
    let settings: CodeBlockSettings
}

/// Language, display and size of one code block. Every change is made in the editor at once.
struct CodeBlockSettingsSheet: View {
    let request: CodeBlockSheetRequest
    /// Whether the server keeps a block's own display settings (Trilium v0.109).
    let supportsDisplaySettings: Bool
    let onLanguage: (String) -> Void
    let onSettings: (CodeBlockSettings) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var language: String
    @State private var settings: CodeBlockSettings
    @State private var choosesLanguage = false

    init(
        request: CodeBlockSheetRequest,
        supportsDisplaySettings: Bool,
        onLanguage: @escaping (String) -> Void,
        onSettings: @escaping (CodeBlockSettings) -> Void
    ) {
        self.request = request
        self.supportsDisplaySettings = supportsDisplaySettings
        self.onLanguage = onLanguage
        self.onSettings = onSettings
        _language = State(initialValue: request.language)
        _settings = State(initialValue: request.settings)
    }

    private var isAutomatic: Bool { language.isEmpty || language == CodeNoteLanguage.automaticCodeBlockLanguage }

    private var chosenLanguage: CodeNoteLanguage? {
        CodeNoteLanguage.defaults.first { CodeNoteLanguage.codeBlockLanguage(forMime: $0.mime) == language }
    }

    private var languageTitle: String {
        isAutomatic ? CodeBlockSettings.automaticLanguageTitle : chosenLanguage?.title ?? language
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button { choosesLanguage = true } label: {
                        LabeledContent(String(localized: "Language", comment: "Code note language picker title")) {
                            HStack(spacing: 6) {
                                Text(languageTitle)
                                Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                            }
                        }
                    }
                    .tint(.primary)
                    Button {
                        UIPasteboard.general.string = request.text
                        dismiss()
                    } label: {
                        Label(String(localized: "Copy Code", comment: "Accessibility: button on a code block"), systemImage: "doc.on.doc")
                    }
                }
                if supportsDisplaySettings {
                    displaySection
                    sizeSection
                }
            }
            .navigationTitle(String(localized: "Code Block Options", comment: "Title of the sheet with a code block's language, wrapping and size; also its button's accessibility label"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Done")) { dismiss() }
                }
            }
            .navigationDestination(isPresented: $choosesLanguage) { languageList }
        }
        .presentationDetents([.medium, .large])
        .onChange(of: settings) { _, changed in onSettings(changed) }
    }

    private var languageList: some View {
        CodeNoteLanguageList(
            currentMime: isAutomatic ? "" : chosenLanguage?.mime ?? "",
            automaticTitle: CodeBlockSettings.automaticLanguageTitle,
            isAutomatic: isAutomatic
        ) { mime in
            let name = mime.isEmpty ? CodeNoteLanguage.automaticCodeBlockLanguage : CodeNoteLanguage.codeBlockLanguage(forMime: mime)
            language = name
            onLanguage(name)
            choosesLanguage = false
        }
    }

    private var displaySection: some View {
        Section {
            flagPicker(String(localized: "Word Wrap", comment: "Code block option: long lines continue on the next line"), $settings.wrapsLines)
            flagPicker(String(localized: "Line Numbers", comment: "Code block option"), $settings.showsLineNumbers)
            Picker(String(localized: "Tab Width", comment: "Code block option: how many spaces wide a tab is drawn"), selection: $settings.tabWidth) {
                Text(String(localized: "Default")).tag(Int?.none)
                ForEach(tabWidths, id: \.self) { Text($0, format: .number).tag(Int?.some($0)) }
            }
        } footer: {
            Text(String(localized: "Default follows the code block options in Trilium.", comment: "Footer under a code block's Word Wrap, Line Numbers and Tab Width"))
        }
    }

    /// The block's own width stays in the list, whatever Trilium allowed.
    private var tabWidths: [Int] {
        guard let own = settings.tabWidth, !CodeBlockSettings.tabWidths.contains(own) else { return CodeBlockSettings.tabWidths }
        return (CodeBlockSettings.tabWidths + [own]).sorted()
    }

    private func flagPicker(_ title: String, _ selection: Binding<Bool?>) -> some View {
        Picker(title, selection: selection) {
            Text(String(localized: "Default")).tag(Bool?.none)
            Text(String(localized: "On", comment: "Choice of an option that is Default, On or Off")).tag(Bool?.some(true))
            Text(String(localized: "Off")).tag(Bool?.some(false))
        }
    }

    private var sizeSection: some View {
        Section {
            Toggle(String(localized: "Fixed Size", comment: "Code block option: the block has a height of its own and scrolls inside"), isOn: $settings.isFixedSize.animation())
            if settings.isFixedSize {
                slider(
                    String(localized: "Height", comment: "Code block option: height in lines"),
                    value: Binding(get: { settings.height }, set: { settings.setHeight($0) }),
                    in: CodeBlockSettings.heights,
                    text: settings.height.formatted(.number.precision(.fractionLength(0)))
                )
                slider(
                    String(localized: "Width", comment: "Code block option: width as part of the text's width"),
                    value: Binding(get: { settings.width ?? 100 }, set: { settings.setWidth($0) }),
                    in: CodeBlockSettings.widths,
                    text: ((settings.width ?? 100) / 100).formatted(.percent.precision(.fractionLength(0)))
                )
                Picker(
                    String(localized: "Position"),
                    selection: Binding(get: { settings.position }, set: { settings.setPosition($0) })
                ) {
                    ForEach(CodeBlockSettings.Position.allCases) { Text($0.title).tag($0) }
                }
            }
        } footer: {
            if settings.isFixedSize {
                Text(String(localized: "Width and position apply where the screen is wide enough, as on an iPad or a computer.", comment: "Footer under a code block's Fixed Size options"))
            }
        }
    }

    private func slider(_ title: String, value: Binding<Double>, in range: ClosedRange<Double>, text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent(title) { Text(text).monospacedDigit() }
            Slider(value: Binding(get: { min(max(value.wrappedValue, range.lowerBound), range.upperBound) }, set: { value.wrappedValue = $0 }), in: range, step: 1)
                .accessibilityLabel(title)
                .accessibilityValue(text)
        }
    }
}

private extension CodeBlockSettings.Position {
    var title: String {
        switch self {
        case .center: String(localized: "Align Center", comment: "Included note position")
        case .left: String(localized: "Align Left", comment: "Included note position")
        case .right: String(localized: "Align Right", comment: "Included note position")
        case .wrapLeft: String(localized: "Left, Text Wraps", comment: "Position of a code block: at the left with the note's text beside it")
        case .wrapRight: String(localized: "Right, Text Wraps", comment: "Position of a code block: at the right with the note's text beside it")
        }
    }
}
