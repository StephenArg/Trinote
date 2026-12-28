import SwiftUI

/// The import options, as sections of a form: where a ZIP file comes from, and Trilium's switches behind Options.
struct NoteImportOptionsSections: View {
    @Binding var options: NoteImportOptions
    /// Names of the files to import; only options that matter to them are worth asking for up front.
    let fileNames: [String]
    let serverInfo: AppInfoResponse?

    @State private var showsOptions = false

    private var hasArchive: Bool { fileNames.contains { ($0 as NSString).pathExtension.lowercased() == "zip" } }

    var body: some View {
        // Trilium tells the exports of other apps apart since v0.108.
        if hasArchive, options.unpacksArchives, TriliumServerCompatibility.supportsHandwriting(serverInfo) {
            Section {
                Picker(String(localized: "ZIP File From", comment: "Import: which app made the ZIP file"), selection: $options.archiveSource) {
                    ForEach(NoteImportArchiveSource.allCases) { Text($0.title).tag($0) }
                }
            } footer: {
                Text(options.archiveSource.instructions)
            }
        }
        Section {
            DisclosureGroup(String(localized: "Options", comment: "Import: Trilium's import options"), isExpanded: $showsOptions) {
                toggle(
                    String(localized: "Safe Import", comment: "Import option"),
                    detail: String(localized: "Turns off scripts in Trilium exports. Turn this off only for a file whose scripts you trust.", comment: "Import option: Safe Import"),
                    isOn: $options.safeImport
                )
                toggle(
                    String(localized: "Unpack Archives", comment: "Import option"),
                    detail: String(localized: "Makes notes from what is inside ZIP, ENEX and OPML files. When off, each becomes one file note.", comment: "Import option: Unpack Archives"),
                    isOn: $options.unpacksArchives
                )
                toggle(
                    String(localized: "Compress Images", comment: "Import option"),
                    detail: String(localized: "Makes pictures smaller, which may slightly reduce their quality.", comment: "Import option: Compress Images"),
                    isOn: $options.compressesImages
                )
                toggle(String(localized: "HTML, Markdown and TXT as Text Notes", comment: "Import option"), isOn: $options.textAsTextNotes)
                toggle(String(localized: "Code Files as Code Notes", comment: "Import option"), isOn: $options.codeAsCodeNotes)
                if TriliumServerCompatibility.supportsHandwriting(serverInfo) {
                    toggle(String(localized: "CSV and Excel as Spreadsheets", comment: "Import option"), isOn: $options.spreadsheetsAsSpreadsheets)
                    toggle(String(localized: "RNote and Xournal++ as Handwriting", comment: "Import option"), isOn: $options.drawingsAsHandwriting)
                }
                toggle(String(localized: "Replace Underscores in Names with Spaces", comment: "Import option"), isOn: $options.replacesUnderscores)
            }
        }
    }

    private func toggle(_ title: String, detail: String? = nil, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let detail {
                    Text(detail).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// How far an import has got, in one line with a bar when there is something to measure.
struct NoteImportProgressRow: View {
    let progress: NoteImporter.Progress
    /// The file being imported, when there are several.
    var fileName: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Text(text).monospacedDigit()
                Spacer(minLength: 8)
                if share == nil { ProgressView() }
            }
            if let share { ProgressView(value: share) }
            if let fileName {
                Text(fileName).font(.footnote).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var share: Double? {
        switch progress {
        case .preparing: nil
        case .uploading(let share): share
        case .importing(let count, let total): total.map { min(1, Double(count) / Double($0)) }
        }
    }

    private var text: String {
        switch progress {
        case .preparing:
            String(localized: "Reading the file…", comment: "Import progress")
        case .uploading:
            String(localized: "Uploading…", comment: "Import progress")
        case .importing(let count, _) where count == 0:
            String(localized: "Importing…", comment: "Import progress")
        case .importing(let count, _):
            String(localized: "Imported \(count) notes", comment: "Import progress")
        }
    }
}
