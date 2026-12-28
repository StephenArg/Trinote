import SwiftUI
import UIKit

/// Which note the Export sheet is about.
struct NoteExportRequest: Identifiable {
    let note: NoteItem
    /// The place in the tree the export starts at; `nil` for the note's first one.
    var branchId: String?
    var id: String { note.noteId }
}

/// Export…: picks a format, makes the file and hands it to the share sheet.
struct NoteExportSheet: View {
    let request: NoteExportRequest

    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @State private var running: NoteExportFormat?
    @State private var isPreparingPrint = false
    @State private var exportedNotes = 0
    @State private var task: Task<Void, Never>?
    @State private var shareItem: ShareSheetItem?
    @State private var errorMessage: String?

    private var note: NoteItem { request.note }
    private var isLocked: Bool { note.isProtected && !appState.protectedSessionActive }
    private var isBusy: Bool { running != nil || isPreparingPrint }

    var body: some View {
        let formats = NoteExportFormat.formats(for: note, serverInfo: appState.serverAppInfo)
        NavigationStack {
            List {
                let subtree = formats.filter(\.isSubtree)
                if !subtree.isEmpty {
                    Section {
                        ForEach(subtree) { row($0) }
                    } header: {
                        Text(String(localized: "This Note and Its Sub-Notes", comment: "Export sheet: formats that hold the whole subtree"))
                    } footer: {
                        Text(subtreeFooter)
                    }
                }
                let single = formats.filter { !$0.isSubtree }
                if !single.isEmpty {
                    Section {
                        ForEach(single) { row($0) }
                        if note.isHandwriting { printRow }
                    } header: {
                        if !subtree.isEmpty {
                            Text(String(localized: "Only This Note", comment: "Export sheet: formats that hold one note"))
                        }
                    } footer: {
                        if !appState.isOnline {
                            Text(String(localized: "Connect to the server to export.", comment: "Export sheet: the server makes most formats"))
                        } else if isLocked {
                            Text(NoteExporter.Problem.locked.localizedDescription)
                        }
                    }
                }
            }
            .navigationTitle(String(localized: "Export", comment: "Export sheet title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Done", comment: "Dismiss sheet")) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .sheet(item: $shareItem) { item in
            ShareSheet(items: item.items)
                .presentationDetents([.medium, .large])
        }
        .onChange(of: shareItem?.id) { old, new in
            // The share sheet has handed the file over, or was closed.
            if old != nil, new == nil { ExportFolder.removeAll() }
        }
        .alert(
            String(localized: "Couldn't Export", comment: "Alert title: an export failed"),
            isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
        ) {
            Button(String(localized: "OK", comment: "Dismiss alert"), role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .onDisappear {
            task?.cancel()
            ExportFolder.removeAll()
        }
        .onReceive(NotificationCenter.default.publisher(for: .trinoteWillSwitchServerProfile)) { _ in dismiss() }
    }

    private var subtreeFooter: String {
        appState.protectedSessionActive
            ? String(localized: "Protected notes are exported readable while they are unlocked.", comment: "Export sheet: what happens to protected notes in a subtree export")
            : String(localized: "Protected notes are left out while they are locked.", comment: "Export sheet: what happens to protected notes in a subtree export")
    }

    private func row(_ format: NoteExportFormat) -> some View {
        Button { export(format) } label: {
            HStack(spacing: 12) {
                Image(systemName: format.systemImage)
                    .frame(width: 26)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(format.title)
                        .foregroundStyle(.primary)
                    if running == format, exportedNotes > 0 {
                        Text("Exported \(exportedNotes) notes", comment: "Export sheet: progress of a subtree export")
                            .font(.footnote.monospacedDigit())
                            .foregroundStyle(.secondary)
                    } else if let detail = format.detail {
                        Text(detail)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                if running == format {
                    ProgressView()
                } else if let fileExtension = format.fileExtension {
                    Text(".\(fileExtension)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isBusy || isLocked || (!appState.isOnline && !format.isMadeOnDevice(for: note)))
    }

    private var printRow: some View {
        Button { printNote() } label: {
            HStack(spacing: 12) {
                Image(systemName: "printer")
                    .frame(width: 26)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(String(localized: "Print…", comment: "Export sheet: print a handwriting note"))
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                if isPreparingPrint { ProgressView() }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isBusy || isLocked)
    }

    private func export(_ format: NoteExportFormat) {
        guard !isBusy else { return }
        running = format
        exportedNotes = 0
        task = Task {
            defer { running = nil }
            do {
                let url = try await NoteExporter(appState: appState).export(note, branchId: request.branchId, format: format) { exportedNotes = $0 }
                guard !Task.isCancelled else { return }
                shareItem = ShareSheetItem(items: [url])
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = Self.message(for: error)
            }
        }
    }

    private func printNote() {
        guard !isBusy else { return }
        isPreparingPrint = true
        task = Task {
            defer { isPreparingPrint = false }
            do {
                guard let pdf = try await NoteExporter(appState: appState).handwriting(note).pdf(title: note.title) else {
                    throw NoteExporter.Problem.noPicture
                }
                guard !Task.isCancelled else { return }
                let info = UIPrintInfo(dictionary: nil)
                info.jobName = note.title
                info.outputType = .general
                let controller = UIPrintInteractionController.shared
                controller.printInfo = info
                controller.printingItem = pdf
                controller.present(animated: true)
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = Self.message(for: error)
            }
        }
    }

    private static func message(for error: Error) -> String {
        (error as? NoteExporter.Problem)?.localizedDescription ?? APIError.from(error).localizedDescription
    }
}

extension NoteExportFormat {
    static var menuTitle: String {
        String(localized: "Export…", comment: "Note menu: export this note, or it and its sub-notes, as a file")
    }

    static let menuSystemImage = "square.and.arrow.up.on.square"
}
