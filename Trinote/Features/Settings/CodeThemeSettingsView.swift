import SwiftUI

/// The code themes of this device, one for each appearance, from Trilium's list.
struct CodeThemeSettingsView: View {
    @AppStorage(CodeDisplaySettings.lightThemeKey) private var light = CodeTheme.defaultLightID
    @AppStorage(CodeDisplaySettings.darkThemeKey) private var dark = CodeTheme.defaultDarkID
    @Environment(\.colorScheme) private var colorScheme
    @State private var choosesDark: Bool?
    @State private var sample: NSAttributedString?

    private static let sampleCode = """
    // Say hello
    function greet(name) {
      const count = 3;
      return `Hello ${name}`.repeat(count);
    }
    """

    private var isDark: Bool { choosesDark ?? (colorScheme == .dark) }
    private var chosenID: String { isDark ? dark : light }

    var body: some View {
        List {
            Section {
                Picker(String(localized: "Mode", comment: "Appearance mode picker"), selection: Binding(get: { isDark }, set: { choosesDark = $0 })) {
                    Text(String(localized: "Light", comment: "Appearance")).tag(false)
                    Text(String(localized: "Dark", comment: "Appearance")).tag(true)
                }
                .pickerStyle(.segmented)
                .listRowSeparator(.hidden)
                preview
            } footer: {
                Text(String(localized: "Used for code notes and code blocks on this device.", comment: "Settings footer: Code Theme"))
            }
            themeSection(String(localized: "Light Themes", comment: "Settings: group of code themes"), .light)
            themeSection(String(localized: "Dark Themes", comment: "Settings: group of code themes"), .dark)
        }
        .navigationTitle(String(localized: "Code Theme", comment: "Settings: colours of code notes and code blocks"))
        .navigationBarTitleDisplayMode(.inline)
        .task(id: chosenID) {
            guard let theme = CodeTheme.theme(id: chosenID) else { return }
            sample = await CodeSyntaxHighlighter.highlighted(Self.sampleCode, mime: "application/javascript", theme: theme)
        }
    }

    private var preview: some View {
        let theme = CodeTheme.theme(id: chosenID)
        return Text(sample.flatMap { try? AttributedString($0, including: \.uiKit) } ?? AttributedString(Self.sampleCode))
            .font(.system(size: 13, design: .monospaced))
            .foregroundStyle(theme?.foregroundColor ?? .primary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .environment(\.layoutDirection, .leftToRight)
            .padding(12)
            .background(theme?.backgroundColor ?? .clear, in: .rect(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.quaternary) }
            .accessibilityHidden(true)
    }

    private func themeSection(_ title: String, _ variant: CodeTheme.Variant) -> some View {
        Section(title) {
            ForEach(CodeTheme.all.filter { $0.variant == variant }) { theme in
                Button {
                    if isDark { dark = theme.id } else { light = theme.id }
                } label: {
                    HStack(spacing: 12) {
                        Text(verbatim: "Aa")
                            .font(.system(size: 13, weight: .medium, design: .monospaced))
                            .foregroundStyle(theme.foregroundColor)
                            .frame(width: 34, height: 26)
                            .background(theme.backgroundColor, in: .rect(cornerRadius: 6))
                            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary) }
                            .accessibilityHidden(true)
                        Text(verbatim: theme.name).foregroundStyle(Color.primary)
                        Spacer()
                        if theme.id == chosenID {
                            Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                        }
                    }
                }
                .accessibilityAddTraits(theme.id == chosenID ? .isSelected : [])
            }
        }
    }
}
