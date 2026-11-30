import PDFKit
import SwiftUI

/// A heading of a file's table of contents: an entry of a PDF's outline, or a heading of a Word, OpenDocument or EPUB
/// file as Trilium's table of contents lists it (v0.108+).
struct FileOutlineEntry: Identifiable, Equatable {
    enum Destination: Equatable {
        /// A page of a PDF, counted from 1.
        case page(Int)
        /// A heading of a document preview, by the id Trilium's table of contents gives it.
        case heading(String)
    }

    let id: Int
    let title: String
    /// 1 for the top level.
    let level: Int
    let destination: Destination
}

enum FileOutline {
    /// The entries of a PDF's own outline that lead to a page, in reading order.
    static func entries(of document: PDFDocument) -> [FileOutlineEntry] {
        NoteLinkTargets.pdf(document)
            .filter { $0.group == .outline }
            .enumerated()
            .compactMap { index, target in
                guard case .page(let page) = target.source else { return nil }
                return FileOutlineEntry(id: index, title: target.text, level: target.headingLevel ?? 1, destination: .page(page))
            }
    }

    /// The headings of a Word, OpenDocument or EPUB file as the server lists them, without the ones no link can
    /// reach (an EPUB entry that doesn't show in the preview has no `params`).
    static func entries(of toc: FileTocResponse) -> [FileOutlineEntry] {
        (toc.headings ?? []).filter { $0.params != nil }.enumerated().map { index, heading in
            FileOutlineEntry(id: index, title: heading.title, level: max(heading.level, 1), destination: .heading(heading.id))
        }
    }

    /// The entries whose title holds every word of `filter`, whatever the case or accents. An empty filter keeps all.
    static func filtering(_ entries: [FileOutlineEntry], by filter: String) -> [FileOutlineEntry] {
        let words = NotePlainText.fold(filter).split(separator: " ")
        guard !words.isEmpty else { return entries }
        return entries.filter { entry in
            let title = NotePlainText.fold(entry.title)
            return words.allSatisfy { title.contains($0) }
        }
    }
}

/// The table of contents of a file note (Trilium's Outline tab): its headings, indented by depth, with a filter.
/// Tapping one goes there.
struct FileOutlineSheet: View {
    let entries: [FileOutlineEntry]
    let onPick: (FileOutlineEntry) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var filter = ""

    private var shown: [FileOutlineEntry] { FileOutline.filtering(entries, by: filter) }
    private var topLevel: Int { entries.map(\.level).min() ?? 1 }

    var body: some View {
        NavigationStack {
            Group {
                if shown.isEmpty {
                    ContentUnavailableView.search(text: filter)
                } else {
                    List(shown) { entry in
                        Button {
                            onPick(entry)
                            dismiss()
                        } label: {
                            HStack(spacing: 8) {
                                Text(entry.title)
                                    .font(entry.level == topLevel ? .subheadline.weight(.semibold) : .subheadline)
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                Spacer(minLength: 8)
                                if case .page(let page) = entry.destination {
                                    Text(verbatim: "\(page)")
                                        .font(.caption)
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                }
                            }
                            // While filtering, the entries around a match are gone, so its depth says nothing.
                            .padding(.leading, filter.isEmpty ? CGFloat(entry.level - topLevel) * 14 : 0)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle(String(localized: "Outline", comment: "Link to Block: the headings of a PDF or Markdown note"))
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $filter, placement: .navigationBarDrawer(displayMode: .always), prompt: Text(String(localized: "Filter", comment: "File outline: filter field")))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Done", comment: "Close the file outline")) { dismiss() }
                }
            }
        }
    }
}
