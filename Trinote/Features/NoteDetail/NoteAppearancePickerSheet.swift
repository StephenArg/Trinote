import SwiftUI

private enum NoteAppearanceTab: String, CaseIterable, Identifiable {
    case icon
    case color

    var id: String { rawValue }

    var title: String {
        switch self {
        case .icon:
            return String(localized: "Icon", comment: "Note appearance tab")
        case .color:
            return String(localized: "Color", comment: "Note appearance tab")
        }
    }
}

/// Tabbed sheet for choosing a note’s Trilium `#iconClass` and `#color` labels.
struct NoteAppearancePickerSheet: View {
    /// Shown instead of "Appearance" (e.g. the Kanban column being styled).
    var title: String? = nil
    let currentIconClass: String?
    let currentColorLabel: String?
    let onSelectIcon: (String?) -> Void
    let onSelectColor: (String?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var tab: NoteAppearanceTab = .icon

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker(String(localized: "Appearance", comment: "Note appearance tab picker"), selection: $tab) {
                    ForEach(NoteAppearanceTab.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.top, 8)
                .padding(.bottom, 4)

                switch tab {
                case .icon:
                    NoteIconPickerContent(currentIconClass: currentIconClass) { iconClass in
                        onSelectIcon(iconClass)
                        dismiss()
                    }
                    // Room between the Icon/Color tabs and the filter chips.
                    .padding(.top, 6)
                case .color:
                    NoteColorPickerContent(currentColorLabel: currentColorLabel) { colorLabel in
                        onSelectColor(colorLabel)
                        dismiss()
                    }
                }
            }
            .navigationTitle(title ?? String(localized: "Appearance", comment: "Note appearance picker title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel", comment: "Appearance picker")) { dismiss() }
                }
                ToolbarItem(placement: .destructiveAction) {
                    Button(String(localized: "Clear", comment: "Appearance picker clear")) {
                        switch tab {
                        case .icon:
                            onSelectIcon(nil)
                        case .color:
                            onSelectColor(nil)
                        }
                        dismiss()
                    }
                }
            }
        }
    }
}

/// Picks an icon (Boxicons or one of the server's packs) to insert in text as a Trilium inline icon.
struct InlineIconPickerSheet: View {
    let onPick: (String) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            NoteIconPickerContent(currentIconClass: nil) { iconClass in
                if let iconClass { onPick(iconClass) }
                dismiss()
            }
            .navigationTitle(String(localized: "Insert Icon", comment: "Editor inline icon picker title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel", comment: "Inline icon picker")) { dismiss() }
                }
            }
        }
    }
}

// MARK: - Icon tab

/// What the icon picker shows: every icon, one Boxicons style, or one of the server's icon packs.
private enum IconPickerFilter: Hashable {
    case all
    case outline
    case solid
    case brands
    case pack(String)

    func matches(_ icon: PickerIcon) -> Bool {
        switch self {
        case .all: return true
        case .outline: return icon.prefix == IconPackBootstrapParser.bundledPrefix && icon.key.hasPrefix("bx-")
        case .solid: return icon.prefix == IconPackBootstrapParser.bundledPrefix && icon.key.hasPrefix("bxs-")
        case .brands: return icon.prefix == IconPackBootstrapParser.bundledPrefix && icon.key.hasPrefix("bxl-")
        case let .pack(prefix): return icon.prefix == prefix
        }
    }
}

/// An icon the picker offers.
struct PickerIcon: Identifiable, Equatable {
    let prefix: String
    let key: String
    /// The name shown to VoiceOver: a pack icon's first search term, a Boxicons key.
    let name: String
    let packTitle: String
    /// Lowercased: the key and every search term.
    let searchTerms: [String]

    var iconClass: String { "\(prefix) \(key)" }
    var id: String { iconClass }
}

/// Every icon the picker offers (Boxicons, then the server's packs), made once per change of the packs.
@MainActor
enum IconPickerCatalog {
    private static var cache: (revision: Int, icons: [PickerIcon])?

    static func icons(revision: Int) -> [PickerIcon] {
        if let cache, cache.revision == revision { return cache.icons }
        let boxiconsTitle = "Boxicons"
        var icons = BoxiconsCatalog.allIconClasses.map { key in
            PickerIcon(prefix: IconPackBootstrapParser.bundledPrefix, key: key, name: key, packTitle: boxiconsTitle,
                       searchTerms: [key.lowercased()])
        }
        for pack in IconPackRegistry.shared.pickablePacks {
            icons += pack.icons.map { icon in
                PickerIcon(prefix: pack.prefix, key: icon.key, name: icon.name, packTitle: pack.title,
                           searchTerms: [icon.key.lowercased()] + icon.terms.map { $0.lowercased() })
            }
        }
        cache = (revision, icons)
        return icons
    }
}

struct NoteIconPickerContent: View {
    private static let iconsPerRow = 5
    private static let iconCellSize: CGFloat = 58
    private static let gridSpacing: CGFloat = 10
    /// How old the server's packs may be when the picker opens before they are read again.
    private static let packRefreshAge: TimeInterval = 60 * 60

    let currentIconClass: String?
    let onSelect: (String?) -> Void

    @State private var search = ""
    @State private var filter: IconPickerFilter = .all

    private var packStore: IconPackStore { IconPackStore.shared }

    private var selectedClass: String? {
        IconClassResolver.usableIconClass(from: currentIconClass)
    }

    /// The filter in use; a pack that went away shows everything again.
    private var activeFilter: IconPickerFilter {
        if case let .pack(prefix) = filter, !packStore.pickablePacks.contains(where: { $0.prefix == prefix }) {
            return .all
        }
        return filter
    }

    private var filteredIcons: [PickerIcon] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filter = activeFilter
        return IconPickerCatalog.icons(revision: packStore.revision).filter { icon in
            guard filter.matches(icon) else { return false }
            if query.isEmpty { return true }
            return icon.searchTerms.contains { $0.contains(query) }
        }
    }

    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: Self.gridSpacing), count: Self.iconsPerRow)
    }

    var body: some View {
        VStack(spacing: 0) {
            filterChips
                .padding(.bottom, 8)

            ScrollView {
                let icons = filteredIcons
                if icons.isEmpty {
                    ContentUnavailableView(
                        String(localized: "No Icons", comment: "Icon picker empty"),
                        systemImage: "magnifyingglass",
                        description: Text(String(localized: "Try a different search or filter.", comment: "Icon picker empty hint"))
                    )
                    .padding(.top, 40)
                } else {
                    LazyVGrid(columns: columns, spacing: Self.gridSpacing) {
                        ForEach(icons) { icon in
                            iconCell(icon)
                        }
                    }
                    .padding()
                }
            }
        }
        .searchable(text: $search, prompt: String(localized: "Search icons", comment: "Icon picker search"))
        .task {
            // Quietly picks up packs added on the server since they were last read.
            await AppState.current?.refreshIconPacks(maxAge: Self.packRefreshAge)
        }
    }

    private var filterChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                IconFilterChip(title: String(localized: "All", comment: "Icon picker filter"), isSelected: activeFilter == .all) {
                    filter = .all
                }
                IconFilterChip(title: String(localized: "Outlined", comment: "Icon picker filter: Boxicons drawn as outlines (not the file outline of headings)"), isSelected: activeFilter == .outline) {
                    filter = .outline
                }
                IconFilterChip(title: String(localized: "Solid", comment: "Icon picker filter"), isSelected: activeFilter == .solid) {
                    filter = .solid
                }
                IconFilterChip(title: String(localized: "Brands", comment: "Icon picker filter"), isSelected: activeFilter == .brands) {
                    filter = .brands
                }
                ForEach(packStore.pickablePacks, id: \.prefix) { pack in
                    IconFilterChip(title: pack.title, iconClass: pack.definition.iconClass, isSelected: activeFilter == .pack(pack.prefix)) {
                        filter = .pack(pack.prefix)
                    }
                }
            }
            .padding(.horizontal)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(String(localized: "Icon pack", comment: "Icon picker filter"))
    }

    private func iconCell(_ icon: PickerIcon) -> some View {
        let isSelected = selectedClass == icon.iconClass
        return Button {
            onSelect(icon.iconClass)
        } label: {
            NoteIconView(
                iconClass: icon.iconClass,
                fallbackNoteType: .text,
                size: .picker,
                foregroundStyle: isSelected ? Color.accentColor : Color.primary
            )
            .frame(width: Self.iconCellSize, height: Self.iconCellSize)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(isSelected ? Color.accentColor.opacity(0.15) : Color.clear)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(icon.prefix == IconPackBootstrapParser.bundledPrefix ? icon.name : "\(icon.name), \(icon.packTitle)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// One choice in the icon picker's filter row: a quiet capsule, filled in gray when chosen.
private struct IconFilterChip: View {
    let title: String
    var iconClass: String?
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let iconClass, NoteIconView.isRenderable(iconClass) {
                    NoteIconView(iconClass: iconClass, fallbackNoteType: .text, size: .compact,
                                 foregroundStyle: isSelected ? .primary : .secondary)
                        .accessibilityHidden(true)
                }
                Text(title)
                    .font(.subheadline.weight(isSelected ? .semibold : .regular))
                    .lineLimit(1)
            }
            .foregroundStyle(isSelected ? Color.primary : Color.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Capsule().fill(isSelected ? Color(.secondarySystemFill) : Color.clear))
            .overlay(Capsule().strokeBorder(Color(.separator), lineWidth: isSelected ? 0 : 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Color tab

struct NoteColorPickerContent: View {
    let currentColorLabel: String?
    let onSelect: (String?) -> Void

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: 48, maximum: 64), spacing: 10)]
    }

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 12) {
                ForEach(TriliumNoteColorMapper.pickerPalette, id: \.self) { name in
                    colorButton(name: name)
                }
            }
            .padding()
        }
    }

    @ViewBuilder
    private func colorButton(name: String) -> some View {
        let isSelected = TriliumNoteColorMapper.colorLabelsMatch(current: currentColorLabel, option: name)
        let swatch = TriliumNoteColorMapper.swiftUIColor(for: name) ?? .secondary
        let displayName = TriliumNoteColorMapper.pickerDisplayName(for: name)

        Button {
            onSelect(name)
        } label: {
            VStack(spacing: 6) {
                Circle()
                    .fill(swatch)
                    .frame(width: 36, height: 36)
                    .overlay {
                        Circle()
                            .strokeBorder(isSelected ? Color.accentColor : Color.secondary.opacity(0.35), lineWidth: isSelected ? 3 : 1)
                    }
                Text(displayName)
                    .font(.caption2)
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(isSelected ? Color.accentColor.opacity(0.12) : Color.clear)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(displayName)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
