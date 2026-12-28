import SwiftUI

/// Whether the menus of notes offer Export… and Import into Note…; off until turned on in Settings.
enum ImportExportMenus {
    static let enabledKey = "showsImportExportInNoteMenus"
    static let enabledDefault = false
}

/// Settings → Import and Export.
struct ImportExportSettingsSection: View {
    @AppStorage(ImportExportMenus.enabledKey) private var showsImportExport = ImportExportMenus.enabledDefault

    var body: some View {
        Section {
            Toggle(
                String(localized: "Show in Note Menus", comment: "Settings toggle in the section Import and Export: the menus of notes offer Export and Import into Note"),
                isOn: $showsImportExport
            )
        } header: {
            Text(String(localized: "Import and Export", comment: "Settings section header: saving notes as files, and making notes from files"))
        } footer: {
            Text(String(
                localized: "Adds Export to a note's ⋯ menu, and Export and Import into Note to the menu that opens when you touch and hold a note in the tree.",
                comment: "Settings footer: Show in Note Menus (Import and Export)"
            ))
        }
    }
}
