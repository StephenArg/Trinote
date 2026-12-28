import SwiftUI
import UIKit

/// Drives a `UIContextMenuInteraction` so the Share / Sharing toggle can use `keepsMenuPresented` and
/// `updateVisibleMenu` — SwiftUI's `.contextMenu` snapshots content and cannot refresh while open.
struct TreeListRowContextMenuModel {
    var note: NoteItem
    var vm: TreeViewModel
    var isFavorite: Bool
    var isRootRow: Bool
    var client: (any TriliumClientProtocol)?
    var onNewNote: () -> Void
    /// Duplicates at once, or first opens the Duplicate Note dialog when the note has sub-notes.
    var onDuplicate: () -> Void
    var onFavoriteToggle: () -> Void
    var onDelete: () -> Void
    var onPresentShareSheet: (URL) -> Void
    var onSharingError: (String) -> Void
    var onShareLocally: () -> Void
    var onCopyToAnotherInstance: () -> Void
    var showsCopyToAnotherInstance: Bool
    var onMove: () -> Void
    /// iPad split layout with tabs on: Trilium's "Open in a new tab". `nil` hides the item.
    var onOpenInNewTab: (() -> Void)? = nil
    /// Trilium's "Hoist note": the tree (and pickers, journal, inbox, templates, search) start at this note.
    /// `nil` hides the item (search notes, the hoisted note's own row).
    var onHoist: (() -> Void)? = nil
    /// The hoisted note's top row: no Duplicate, Move or Delete (as Trilium blocks them on the hoisted note), and
    /// Show All Notes instead.
    var isHoistedTopRow: Bool = false
    var onShowAllNotes: (() -> Void)? = nil
    /// Behind the lifted row while the menu is open: the row's own background, so the list behind doesn't show
    /// through its clear background and blur into the title.
    var previewBackgroundColor: UIColor = .systemBackground
    /// Protect/Unprotect Subtree (as in the note ⋯ menu); nil hides it (root, system notes, notes not uploaded yet).
    var subtreeProtection: SubtreeProtectionMenuState? = nil
    var onChangeSubtreeProtection: () -> Void = {}
    /// Trilium's Set reminder…; nil hides it (servers without reminders, system notes). Needs the server.
    var onSetReminder: (() -> Void)? = nil
    var canSetReminder = true
    /// Archive/Unarchive; nil hides it (root, system notes, notes not uploaded yet). Needs the server.
    var onSetArchived: ((Bool) -> Void)? = nil
    var canSetArchived = true
    /// Export…; nil hides it (a note without anything to export).
    var onExport: (() -> Void)? = nil
    /// Import into Note…; nil hides it (a note that can't have sub-notes of its own).
    var onImport: (() -> Void)? = nil
}

/// The tree menu's Protect/Unprotect Subtree item.
enum SubtreeProtectionMenuState: Equatable {
    /// Offered: `protect` true protects the note and its subtree, false unprotects them.
    case available(protect: Bool)
    /// Shown disabled: the server is needed.
    case needsConnection
}

struct TreeListRowUIKitContextMenu<Content: View>: UIViewRepresentable {
    var model: TreeListRowContextMenuModel
    @ViewBuilder var content: () -> Content

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> UIView {
        let coordinator = context.coordinator
        coordinator.model = model
        let host = UIHostingController(rootView: AnyView(content()))
        host.view.backgroundColor = .clear
        host.view.clipsToBounds = true
        host.view.translatesAutoresizingMaskIntoConstraints = false
        coordinator.hostingController = host

        let box = UIView()
        box.backgroundColor = .clear
        box.clipsToBounds = true
        box.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: box.topAnchor),
            host.view.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            host.view.bottomAnchor.constraint(equalTo: box.bottomAnchor),
        ])

        // Attach interaction to the container that lives in UIKit's hierarchy.
        // Attaching to `host.view` makes UIKit resolve the detached `UIHostingController`
        // as presenter, which triggers "presenting from detached view controller".
        let interaction = UIContextMenuInteraction(delegate: coordinator)
        box.addInteraction(interaction)
        coordinator.menuInteraction = interaction

        return box
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.model = model
        context.coordinator.hostingController?.rootView = AnyView(content())
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIView, context: Context) -> CGSize? {
        guard let host = context.coordinator.hostingController else { return nil }
        let w = proposal.width ?? UIView.layoutFittingExpandedSize.width
        let target = CGSize(width: w, height: UIView.layoutFittingCompressedSize.height)
        let fitted = host.sizeThatFits(in: target)
        return CGSize(width: w, height: ceil(max(fitted.height, 44)))
    }

    final class Coordinator: NSObject, UIContextMenuInteractionDelegate {
        var model: TreeListRowContextMenuModel!
        var hostingController: UIHostingController<AnyView>?
        weak var menuInteraction: UIContextMenuInteraction?
        private var shareToggleInFlightNoteId: String?

        func contextMenuInteraction(
            _ interaction: UIContextMenuInteraction,
            configuration: UIContextMenuConfiguration,
            highlightPreviewForItemWithIdentifier identifier: any NSCopying
        ) -> UITargetedPreview? {
            opaquePreview(for: interaction)
        }

        func contextMenuInteraction(
            _ interaction: UIContextMenuInteraction,
            configuration: UIContextMenuConfiguration,
            dismissalPreviewForItemWithIdentifier identifier: any NSCopying
        ) -> UITargetedPreview? {
            opaquePreview(for: interaction)
        }

        /// The lifted row on an opaque, rounded background (the system default keeps the row's clear background).
        private func opaquePreview(for interaction: UIContextMenuInteraction) -> UITargetedPreview? {
            guard let view = interaction.view, view.window != nil else { return nil }
            let parameters = UIPreviewParameters()
            parameters.backgroundColor = model.previewBackgroundColor
            parameters.visiblePath = UIBezierPath(roundedRect: view.bounds, cornerRadius: 12)
            return UITargetedPreview(view: view, parameters: parameters)
        }

        func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
            menuInteraction = interaction
            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
                guard let self else { return nil }
                return UIMenu(title: "", children: self.buildMenuChildren())
            }
        }

        /// Sibling `UIMenu` sections (each `.displayInline`) get system separators between groups — unlike a flat list of actions.
        private func buildMenuChildren() -> [UIMenuElement] {
            let newNote = UIAction(
                title: String(localized: "New Note"),
                image: UIImage(systemName: "plus")
            ) { [weak self] _ in
                guard let self else { return }
                DispatchQueue.main.async {
                    self.model.onNewNote()
                }
            }

            var sections: [UIMenuElement] = []
            var openItems: [UIMenuElement] = []
            if let onOpenInNewTab = model.onOpenInNewTab, !model.isRootRow {
                openItems.append(UIAction(
                    title: String(localized: "Open in New Tab", comment: "Tree context menu (iPad): open the note in a new open-note tab"),
                    image: UIImage(systemName: "plus.square.on.square")
                ) { _ in
                    DispatchQueue.main.async { onOpenInNewTab() }
                })
            }
            if let onHoist = model.onHoist, !model.isRootRow, !model.isHoistedTopRow {
                openItems.append(UIAction(
                    title: String(localized: "Hoist Note", comment: "Tree context menu: show only this note and its sub-notes (Trilium's Hoist note)"),
                    image: UIImage(systemName: "chevron.up.2")
                ) { _ in
                    DispatchQueue.main.async { onHoist() }
                })
            }
            if !openItems.isEmpty {
                sections.append(UIMenu(title: "", options: .displayInline, children: openItems))
            }
            sections.append(UIMenu(title: "", options: .displayInline, children: [newNote]))

            guard !model.isRootRow else {
                return sections + [UIMenu(title: "", options: .displayInline, children: [exportElement(), importElement()].compactMap { $0 })]
            }

            if model.isHoistedTopRow {
                return sections + hoistedTopRowSections()
            }

            var duplicateMove: [UIMenuElement] = []
            if !model.note.isProtected {
                // One item; a note with sub-notes asks in a centered dialog whether to copy them.
                duplicateMove.append(UIAction(
                    title: String(localized: "Duplicate Note"),
                    image: UIImage(systemName: "doc.on.doc")
                ) { [weak self] _ in
                    guard let self else { return }
                    DispatchQueue.main.async {
                        self.model.onDuplicate()
                    }
                })
            }
            if !model.note.isProtected, model.client != nil {
                duplicateMove.append(UIAction(
                    title: String(localized: "Move", comment: "Tree context menu: move note under another parent"),
                    image: UIImage(systemName: "arrow.forward.folder")
                ) { [weak self] _ in
                    guard let self else { return }
                    DispatchQueue.main.async {
                        self.model.onMove()
                    }
                })
            }
            if !duplicateMove.isEmpty {
                sections.append(UIMenu(title: "", options: .displayInline, children: duplicateMove))
            }

            let noteActions = [reminderElement(), archiveElement(), subtreeProtectionMenuElement()].compactMap { $0 }
            if !noteActions.isEmpty {
                sections.append(UIMenu(title: "", options: .displayInline, children: noteActions))
            }

            let share = [copyLinkElement(), exportElement(), importElement()].compactMap { $0 } + shareMenuElements()
            if !share.isEmpty {
                sections.append(UIMenu(title: "", options: .displayInline, children: share))
            }

            let favorite = UIAction(
                title: model.isFavorite
                    ? String(localized: "Remove from Favorites")
                    : String(localized: "Add to Favorites"),
                image: UIImage(systemName: model.isFavorite ? "star.slash" : "star")
            ) { [weak self] _ in
                guard let self else { return }
                DispatchQueue.main.async {
                    self.model.onFavoriteToggle()
                }
            }
            let delete = UIAction(
                title: String(localized: "Delete Note"),
                image: UIImage(systemName: "trash"),
                attributes: .destructive
            ) { [weak self] _ in
                guard let self else { return }
                DispatchQueue.main.async {
                    self.model.onDelete()
                }
            }
            sections.append(UIMenu(title: "", options: .displayInline, children: [favorite, delete]))

            return sections
        }

        private func reminderElement() -> UIMenuElement? {
            guard let onSetReminder = model.onSetReminder else { return nil }
            return UIAction(
                title: String(localized: "Set Reminder…", comment: "Note menu: add or change the note's reminders (Trilium's wording)"),
                image: UIImage(systemName: "alarm"),
                attributes: model.canSetReminder ? [] : .disabled
            ) { _ in
                DispatchQueue.main.async { onSetReminder() }
            }
        }

        private func archiveElement() -> UIMenuElement? {
            guard let onSetArchived = model.onSetArchived else { return nil }
            let isArchived = model.note.hasOwnArchivedLabel
            return UIAction(
                title: NoteArchiving.menuTitle(isArchived: isArchived),
                image: UIImage(systemName: NoteArchiving.menuSystemImage(isArchived: isArchived)),
                attributes: model.canSetArchived ? [] : .disabled
            ) { _ in
                DispatchQueue.main.async { onSetArchived(!isArchived) }
            }
        }

        /// Protect/Unprotect Subtree, or its disabled offline row.
        private func subtreeProtectionMenuElement() -> UIMenuElement? {
            switch model.subtreeProtection {
            case .available(let protect):
                return UIAction(
                    title: SubtreeProtection.menuTitle(protect: protect),
                    image: UIImage(systemName: SubtreeProtection.menuSystemImage(protect: protect))
                ) { [weak self] _ in
                    guard let self else { return }
                    DispatchQueue.main.async {
                        self.model.onChangeSubtreeProtection()
                    }
                }
            case .needsConnection:
                return UIAction(
                    title: SubtreeProtection.needsConnectionTitle,
                    image: UIImage(systemName: "wifi.slash"),
                    attributes: .disabled
                ) { _ in }
            case nil:
                return nil
            }
        }

        private func exportElement() -> UIMenuElement? {
            guard let onExport = model.onExport else { return nil }
            return UIAction(title: NoteExportFormat.menuTitle, image: UIImage(systemName: NoteExportFormat.menuSystemImage)) { _ in
                DispatchQueue.main.async { onExport() }
            }
        }

        private func importElement() -> UIMenuElement? {
            guard let onImport = model.onImport else { return nil }
            return UIAction(title: NoteImportRequest.menuTitle, image: UIImage(systemName: NoteImportRequest.menuSystemImage)) { _ in
                DispatchQueue.main.async { onImport() }
            }
        }

        /// Copy Link to Note: a `trilium://` link, which Trinote and Trilium's desktop app open.
        private func copyLinkElement() -> UIMenuElement? {
            guard let link = TriliumAppLink.link(toNote: model.note.noteId) else { return nil }
            return UIAction(title: TriliumAppLink.copyTitle, image: UIImage(systemName: "link")) { _ in
                UIPasteboard.general.string = link
            }
        }

        /// The hoisted note's own row: protection, sharing, favorites and Show All Notes.
        private func hoistedTopRowSections() -> [UIMenuElement] {
            var sections: [UIMenuElement] = []
            let noteActions = [reminderElement(), archiveElement(), subtreeProtectionMenuElement()].compactMap { $0 }
            if !noteActions.isEmpty {
                sections.append(UIMenu(title: "", options: .displayInline, children: noteActions))
            }
            let share = [copyLinkElement(), exportElement(), importElement()].compactMap { $0 } + shareMenuElements()
            if !share.isEmpty {
                sections.append(UIMenu(title: "", options: .displayInline, children: share))
            }
            let favorite = UIAction(
                title: model.isFavorite
                    ? String(localized: "Remove from Favorites")
                    : String(localized: "Add to Favorites"),
                image: UIImage(systemName: model.isFavorite ? "star.slash" : "star")
            ) { [weak self] _ in
                guard let self else { return }
                DispatchQueue.main.async {
                    self.model.onFavoriteToggle()
                }
            }
            sections.append(UIMenu(title: "", options: .displayInline, children: [favorite]))
            if let onShowAllNotes = model.onShowAllNotes {
                sections.append(UIMenu(title: "", options: .displayInline, children: [
                    UIAction(
                        title: String(localized: "Show All Notes", comment: "Tree context menu on the hoisted note: unhoist"),
                        image: UIImage(systemName: "chevron.left")
                    ) { _ in
                        DispatchQueue.main.async { onShowAllNotes() }
                    },
                ]))
            }
            return sections
        }

        private func shareMenuElements() -> [UIMenuElement] {
            let note = model.note
            let forbidden =
                note.noteId.hasPrefix("_options")
                || [TriliumSharing.shareRootNoteId, "_hidden"].contains(note.noteId)
            if forbidden {
                return []
            }
            if note.isProtected {
                var disabled: [UIMenuElement] = [
                    UIAction(
                        title: String(localized: "Share locally unavailable (protected note)", comment: "Local share disabled"),
                        image: UIImage(systemName: "lock.fill"),
                        attributes: .disabled
                    ) { _ in },
                ]
                if model.showsCopyToAnotherInstance {
                    disabled.append(
                        UIAction(
                            title: String(localized: "Copy to Instance unavailable (protected note)", comment: "Copy to instance disabled"),
                            image: UIImage(systemName: "lock.fill"),
                            attributes: .disabled
                        ) { _ in }
                    )
                }
                disabled.append(
                    UIAction(
                        title: String(localized: "Sharing unavailable (protected note)", comment: "Share menu disabled"),
                        image: UIImage(systemName: "lock.fill"),
                        attributes: .disabled
                    ) { _ in }
                )
                return disabled
            }

            var elements: [UIMenuElement] = [
                UIAction(
                    title: String(localized: "Share locally", comment: "Note overflow: nearby device transfer"),
                    image: UIImage(systemName: "square.and.arrow.up")
                ) { [weak self] _ in
                    guard let self else { return }
                    DispatchQueue.main.async {
                        self.model.onShareLocally()
                    }
                },
            ]
            if model.showsCopyToAnotherInstance {
                elements.append(
                    UIAction(
                        title: String(localized: "Copy to Instance…", comment: "Tree context menu: copy note to another signed-in instance"),
                        image: UIImage(systemName: "square.on.square")
                    ) { [weak self] _ in
                        guard let self else { return }
                        DispatchQueue.main.async {
                            self.model.onCopyToAnotherInstance()
                        }
                    }
                )
            }
            if model.client == nil {
                return elements + [
                    UIAction(
                        title: String(localized: "Sharing requires connection", comment: "Share menu offline"),
                        image: UIImage(systemName: "wifi.slash"),
                        attributes: .disabled
                    ) { _ in },
                ]
            }

            elements.append(makeShareToggleAction())
            if appearsShared(note) {
                elements.append(UIAction(
                    title: String(localized: "Copy share link", comment: "Copy public Trilium URL"),
                    image: UIImage(systemName: "doc.on.doc")
                ) { [weak self] _ in
                    guard let self else { return }
                    Task { @MainActor in
                        await self.copyShareLink()
                    }
                })
                elements.append(UIAction(
                    title: String(localized: "Share link…", comment: "System share sheet for URL"),
                    image: UIImage(systemName: "square.and.arrow.up")
                ) { [weak self] _ in
                    guard let self else { return }
                    Task { @MainActor in
                        await self.presentShareSheet()
                    }
                })
            }
            return elements
        }

        private func appearsShared(_ note: NoteItem) -> Bool {
            TriliumSharing.isPublishedUnderShareRoot(note: note) || note.showsSharingBadge
        }

        private func makeShareToggleAction() -> UIAction {
            let note = model.note
            let appears = appearsShared(note)
            let title = appears
                ? String(localized: "Sharing ✓", comment: "Note overflow: public link when enabled")
                : String(localized: "Share", comment: "Note overflow: public link when disabled")
            let busy = shareToggleInFlightNoteId == note.noteId
            var attrs: UIMenuElement.Attributes = [.keepsMenuPresented]
            if busy {
                attrs.insert(.disabled)
            }
            return UIAction(
                title: title,
                image: UIImage(systemName: "scale.3d"),
                attributes: attrs
            ) { [weak self] _ in
                guard let self else { return }
                Task { @MainActor in
                    await self.handleShareToggle()
                }
            }
        }

        @MainActor
        private func refreshMenu() {
            menuInteraction?.updateVisibleMenu { [weak self] _ in
                guard let self else { return UIMenu(title: "", children: []) }
                return UIMenu(title: "", children: self.buildMenuChildren())
            }
        }

        @MainActor
        private func handleShareToggle() async {
            let noteId = model.note.noteId
            shareToggleInFlightNoteId = noteId
            refreshMenu()
            defer {
                shareToggleInFlightNoteId = nil
                refreshMenu()
            }
            guard let client = model.client else {
                model.onSharingError(String(localized: "Cannot change sharing while offline.", comment: "Share toggle without client"))
                return
            }
            do {
                let patched = try await model.vm.performPublicShareToggle(noteId: noteId, client: client)
                model.note = model.vm.noteItem(for: noteId) ?? patched
                refreshMenu()
            } catch let pe as TriliumSharing.PublicSharingMutationError {
                model.onSharingError(pe.localizedDescription)
            } catch {
                model.onSharingError(APIError.from(error).localizedDescription)
            }
        }

        /// Share links use the External URL even while the app is on the Internal one (issue #6).
        private static func externalBaseURL(of client: any TriliumClientProtocol) async -> URL {
            if let triliumClient = client as? TriliumClient { return triliumClient.externalBaseURL }
            return await client.baseURL
        }

        @MainActor
        private func copyShareLink() async {
            guard let client = model.client else { return }
            let base = await Self.externalBaseURL(of: client)
            guard let u = TriliumSharing.publicShareURL(baseURL: base, note: model.note) else { return }
            UIPasteboard.general.string = u.absoluteString
        }

        @MainActor
        private func presentShareSheet() async {
            guard let client = model.client else { return }
            let base = await Self.externalBaseURL(of: client)
            guard let u = TriliumSharing.publicShareURL(baseURL: base, note: model.note) else { return }
            model.onPresentShareSheet(u)
        }
    }
}
