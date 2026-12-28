import SwiftUI

/// The code theme chosen for the current appearance.
@propertyWrapper
struct ChosenCodeTheme: DynamicProperty {
    @AppStorage(CodeDisplaySettings.lightThemeKey) private var light = CodeTheme.defaultLightID
    @AppStorage(CodeDisplaySettings.darkThemeKey) private var dark = CodeTheme.defaultDarkID
    @Environment(\.colorScheme) private var colorScheme

    var wrappedValue: CodeTheme? { CodeTheme.chosen(light: light, dark: dark, isDark: colorScheme == .dark) }
}

/// The chosen code theme's background, behind code.
struct CodeThemeBackground: View {
    @ChosenCodeTheme() private var theme

    var body: some View {
        theme?.backgroundColor ?? Color(.secondarySystemGroupedBackground)
    }
}

/// Text in the chosen code theme's colour.
struct CodeThemeForeground: ViewModifier {
    @ChosenCodeTheme() private var theme

    func body(content: Content) -> some View {
        content.foregroundStyle(theme?.foregroundColor ?? .primary)
    }
}

extension CodeTheme {
    static func chosen(light: String, dark: String, isDark: Bool) -> CodeTheme? {
        theme(id: isDark ? dark : light) ?? theme(id: isDark ? defaultDarkID : defaultLightID)
    }

    var backgroundColor: Color { UIColor(cssHex: background).map(Color.init(uiColor:)) ?? Color(.secondarySystemGroupedBackground) }
    var foregroundColor: Color { UIColor(cssHex: foreground).map(Color.init(uiColor:)) ?? .primary }
}
