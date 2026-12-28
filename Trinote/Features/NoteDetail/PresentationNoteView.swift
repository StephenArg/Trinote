import SwiftUI
import WebKit

/// Native swipeable presentation viewer for Trilium `#viewType=presentation` collections.
struct PresentationNoteView: View {
    @Environment(AppState.self) private var appState
    @Bindable var viewModel: NoteDetailViewModel
    let note: NoteItem
    var onOpenSlide: (String) -> Void

    @State private var slides: [PresentationModels.Slide] = []
    @State private var theme: String = PresentationModels.defaultTheme
    @State private var isLoading = true
    @State private var isMutating = false
    @State private var currentIndex: Int = 0

    @State private var showAddSlide = false
    @State private var newSlideTitle = ""
    @State private var showThemePicker = false
    @State private var showReorderSheet = false
    @State private var showBackgroundEditor = false
    @State private var backgroundDraft = ""
    @State private var slideToDelete: PresentationModels.Slide?
    @State private var showDeleteConfirm = false
    /// A delete waiting for protected notes to be unlocked (issue #44).
    @State private var protectedDeleteRequest: ProtectedDeleteUnlockRequest?

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            if isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if slides.isEmpty {
                ContentUnavailableView {
                    Label(
                        String(localized: "No Slides", comment: "Presentation empty title"),
                        systemImage: "rectangle.on.rectangle"
                    )
                } description: {
                    Text(String(localized: "Add a slide to start the presentation.", comment: "Presentation empty description"))
                } actions: {
                    Button(String(localized: "Add Slide", comment: "Presentation add slide")) {
                        showAddSlide = true
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else {
                TabView(selection: $currentIndex) {
                    ForEach(Array(slides.enumerated()), id: \.element.id) { index, slide in
                        slidePage(slide)
                            .tag(index)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .automatic))
                // Dots on a backing, so they stay visible on light themes as well as dark ones.
                .indexViewStyle(.page(backgroundDisplayMode: .always))
                .background(themeBackdrop(PresentationModels.style(for: theme)))
            }
        }
        .disabled(isMutating)
        .overlay {
            if isMutating {
                ProgressView()
                    .padding()
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .task(id: note.noteId) {
            await reload()
        }
        .alert(
            String(localized: "Add Slide", comment: "Presentation add slide"),
            isPresented: $showAddSlide
        ) {
            TextField(String(localized: "Slide title", comment: "Presentation slide title"), text: $newSlideTitle)
            Button(String(localized: "Cancel", comment: "Cancel")) { newSlideTitle = "" }
            Button(String(localized: "Add", comment: "Add")) {
                Task { await addSlide() }
            }
        }
        .confirmationDialog(
            String(localized: "Delete Slide?", comment: "Presentation delete slide"),
            isPresented: $showDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button(String(localized: "Delete", comment: "Delete"), role: .destructive) {
                Task { await deleteCurrentSlide() }
            }
            Button(String(localized: "Cancel", comment: "Cancel"), role: .cancel) {}
        } message: {
            if let slide = slideToDelete {
                Text(slide.title)
            }
        }
        .protectedDeleteUnlockPrompt($protectedDeleteRequest)
        .sheet(isPresented: $showThemePicker) {
            themePickerSheet
        }
        .sheet(isPresented: $showReorderSheet) {
            reorderSheet
        }
        .alert(
            String(localized: "Slide Background", comment: "Presentation slide background"),
            isPresented: $showBackgroundEditor
        ) {
            TextField(
                String(localized: "Hex color or CSS gradient", comment: "Presentation background field"),
                text: $backgroundDraft
            )
            Button(String(localized: "Cancel", comment: "Cancel")) {}
            Button(String(localized: "Save", comment: "Save")) {
                Task { await saveBackground() }
            }
            Button(String(localized: "Clear", comment: "Clear background"), role: .destructive) {
                Task {
                    backgroundDraft = ""
                    await saveBackground()
                }
            }
        }
    }

    /// The theme's background color, with the radial gradient reveal.js paints over it for some themes.
    @ViewBuilder
    private func themeBackdrop(_ style: PresentationModels.ThemeStyle) -> some View {
        if let stops = style.radialGradient {
            GeometryReader { geo in
                RadialGradient(
                    colors: stops.map { Color(hex: $0) },
                    center: .center,
                    startRadius: 0,
                    endRadius: max(geo.size.width, geo.size.height) * 0.75
                )
            }
        } else {
            Color(hex: style.background)
        }
    }

    @ViewBuilder
    private var toolbar: some View {
        HStack(spacing: 10) {
            if !slides.isEmpty {
                Text("\(currentIndex + 1) / \(slides.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                showAddSlide = true
            } label: {
                Image(systemName: "plus.rectangle.on.folder")
            }
            .accessibilityLabel(String(localized: "Add Slide", comment: "Presentation add slide"))

            Menu {
                Button {
                    showThemePicker = true
                } label: {
                    Label(String(localized: "Theme", comment: "Presentation theme"), systemImage: "paintpalette")
                }
                Button {
                    showReorderSheet = true
                } label: {
                    Label(String(localized: "Reorder Slides", comment: "Presentation reorder"), systemImage: "arrow.up.arrow.down")
                }
                if let slide = currentSlide {
                    Button {
                        onOpenSlide(slide.noteId)
                    } label: {
                        Label(String(localized: "Edit Slide", comment: "Presentation edit slide"), systemImage: "pencil")
                    }
                    Button {
                        backgroundDraft = slide.background ?? ""
                        showBackgroundEditor = true
                    } label: {
                        Label(String(localized: "Background…", comment: "Presentation slide background menu"), systemImage: "paintbrush")
                    }
                    Button(role: .destructive) {
                        ProtectedDeleteGuard.requestDelete(
                            noteIds: [slide.noteId],
                            appState: appState,
                            request: $protectedDeleteRequest
                        ) {
                            slideToDelete = slide
                            showDeleteConfirm = true
                        }
                    } label: {
                        Label(String(localized: "Delete Slide", comment: "Presentation delete slide"), systemImage: "trash")
                    }
                }
                Button {
                    Task { await reload() }
                } label: {
                    Label(String(localized: "Refresh", comment: "Refresh"), systemImage: "arrow.clockwise")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private var currentSlide: PresentationModels.Slide? {
        guard currentIndex >= 0, currentIndex < slides.count else { return nil }
        return slides[currentIndex]
    }

    @ViewBuilder
    private func slidePage(_ slide: PresentationModels.Slide) -> some View {
        let style = PresentationModels.style(for: theme)
        Group {
            if slide.verticalSlides.isEmpty {
                slideContent(slide, style: style)
            } else {
                TabView {
                    slideContent(slide, style: style)
                    ForEach(slide.verticalSlides) { vertical in
                        slideContent(vertical, style: style)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .automatic))
                .indexViewStyle(.page(backgroundDisplayMode: .always))
            }
        }
    }

    @ViewBuilder
    private func slideContent(
        _ slide: PresentationModels.Slide,
        style: PresentationModels.ThemeStyle
    ) -> some View {
        switch slide.kind {
        case .content:
            bodySlide(slide, style: style)
        case .webPage(let url):
            if let url {
                SlideWebPageView(url: url)
            } else {
                slideUnavailable(style: style)
            }
        case .board, .table:
            PresentationCollectionSlide(noteId: slide.noteId, kind: slide.kind, onOpenNote: onOpenSlide) {
                slideUnavailable(style: style)
            }
        }
    }

    private func slideUnavailable(style: PresentationModels.ThemeStyle) -> some View {
        Text(String(localized: "This slide can’t be shown.", comment: "Presentation: a web page, board or table slide that can't be drawn"))
            .foregroundStyle(Color(hex: style.text).opacity(0.6))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func bodySlide(
        _ slide: PresentationModels.Slide,
        style: PresentationModels.ThemeStyle
    ) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(slide.title)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(Color(hex: style.heading))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.top, 16)

                if slide.html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(String(localized: "Empty slide — tap Edit to add content.", comment: "Presentation empty slide body"))
                        .foregroundStyle(Color(hex: style.text).opacity(0.6))
                        .padding(.horizontal, 16)
                } else {
                    HTMLNoteView(
                        html: slide.html,
                        baseURL: viewModel.serverBaseURL,
                        onNoteLinkTapped: { noteId in
                            onOpenSlide(noteId)
                        },
                        imageBytes: { routeType, entityId in
                            await viewModel.loadImageBytes(routeType: routeType, entityId: entityId)
                        },
                        allowCollapsibleReorder: false,
                        themeOverride: HTMLThemeColors(
                            lightText: style.text,
                            darkText: style.text,
                            lightLink: style.link,
                            darkLink: style.link,
                            headingColor: style.heading
                        )
                    )
                    .environment(\.colorScheme, style.isDark ? .dark : .light)
                    .padding(.horizontal, 8)
                }
            }
            .padding(.bottom, 24)
        }
        .background(slideBackground(slide, style: style))
        .onTapGesture(count: 2) {
            onOpenSlide(slide.noteId)
        }
    }

    @ViewBuilder
    private func slideBackground(_ slide: PresentationModels.Slide, style: PresentationModels.ThemeStyle) -> some View {
        if let bg = slide.background?.trimmingCharacters(in: .whitespacesAndNewlines), !bg.isEmpty,
           !PresentationModels.isGradientBackground(bg), let color = Color(hexOrCSS: bg) {
            color
        } else {
            themeBackdrop(style)
        }
    }

    private var themePickerSheet: some View {
        NavigationStack {
            List {
                ForEach(viewModel.availablePresentationThemes, id: \.self) { name in
                    Button {
                        Task {
                            showThemePicker = false
                            await setTheme(name)
                        }
                    } label: {
                        HStack {
                            Text(PresentationModels.displayName(for: name))
                            Spacer()
                            if PresentationModels.normalizedTheme(theme) == name {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            }
            .navigationTitle(String(localized: "Theme", comment: "Presentation theme"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Done", comment: "Done")) { showThemePicker = false }
                }
            }
        }
        .presentationDetents([.medium])
    }

    private var reorderSheet: some View {
        NavigationStack {
            List {
                ForEach(slides) { slide in
                    Text(slide.title)
                }
                .onMove { source, destination in
                    slides.move(fromOffsets: source, toOffset: destination)
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle(String(localized: "Reorder Slides", comment: "Presentation reorder"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel", comment: "Cancel")) {
                        showReorderSheet = false
                        Task { await reload() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Save", comment: "Save")) {
                        Task { await saveReorder() }
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func reload() async {
        isLoading = true
        defer { isLoading = false }
        let result = await viewModel.loadPresentationSlides(for: note)
        var rewritten: [PresentationModels.Slide] = []
        rewritten.reserveCapacity(result.slides.count)
        for slide in result.slides {
            let html = await viewModel.htmlForReadOnlyDisplay(slide.html)
            var vertical: [PresentationModels.Slide] = []
            vertical.reserveCapacity(slide.verticalSlides.count)
            for nested in slide.verticalSlides {
                vertical.append(
                    PresentationModels.Slide(
                        noteId: nested.noteId,
                        branchId: nested.branchId,
                        title: nested.title,
                        html: await viewModel.htmlForReadOnlyDisplay(nested.html),
                        background: nested.background,
                        verticalSlides: [],
                        kind: nested.kind
                    )
                )
            }
            rewritten.append(
                PresentationModels.Slide(
                    noteId: slide.noteId,
                    branchId: slide.branchId,
                    title: slide.title,
                    html: html,
                    background: slide.background,
                    verticalSlides: vertical,
                    kind: slide.kind
                )
            )
        }
        slides = rewritten
        theme = result.theme
        if currentIndex >= slides.count {
            currentIndex = max(0, slides.count - 1)
        }
    }

    private func addSlide() async {
        let title = newSlideTitle
        newSlideTitle = ""
        isMutating = true
        defer { isMutating = false }
        if let id = await viewModel.createPresentationSlide(title: title) {
            await reload()
            if let idx = slides.firstIndex(where: { $0.noteId == id }) {
                currentIndex = idx
            } else if !slides.isEmpty {
                currentIndex = slides.count - 1
            }
        }
    }

    private func deleteCurrentSlide() async {
        guard let slide = slideToDelete else { return }
        slideToDelete = nil
        isMutating = true
        defer { isMutating = false }
        if await viewModel.deleteChildNote(noteId: slide.noteId) {
            await reload()
        }
    }

    private func setTheme(_ name: String) async {
        isMutating = true
        defer { isMutating = false }
        if await viewModel.setNoteLabel(noteId: note.noteId, name: "presentation:theme", value: name) {
            theme = name
        }
    }

    private func saveBackground() async {
        guard let slide = currentSlide else { return }
        isMutating = true
        defer { isMutating = false }
        let value = backgroundDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty {
            // Clear: delete existing label by setting empty then deleting via get+delete would be cleaner;
            // use set with empty then reload — Trilium treats empty as absent for display.
            if await viewModel.setNoteLabel(noteId: slide.noteId, name: "slide:background", value: "") {
                await reload()
            }
        } else if await viewModel.setNoteLabel(noteId: slide.noteId, name: "slide:background", value: value) {
            await reload()
        }
    }

    private func saveReorder() async {
        let branchIds = slides.map(\.branchId).filter { !$0.isEmpty }
        guard branchIds.count == slides.count, let first = branchIds.first else {
            showReorderSheet = false
            return
        }
        isMutating = true
        defer { isMutating = false }
        // placeBranchInSiblingOrder places one branch relative to neighbors; walk the desired order.
        var ok = true
        for branchId in branchIds {
            let placed = await viewModel.reorderPresentationSlide(
                branchId: branchId,
                orderedSiblingBranchIds: branchIds
            )
            if !placed {
                ok = false
                break
            }
        }
        _ = first
        showReorderSheet = false
        if ok {
            await reload()
        }
    }
}

// MARK: - Color helpers

private extension Color {
    /// Parses `#RRGGBB`, `#RGB`, or `rgb(...)` loosely for slide backgrounds.
    init?(hexOrCSS: String) {
        var s = hexOrCSS.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") {
            s.removeFirst()
            if s.count == 3 {
                s = s.map { "\($0)\($0)" }.joined()
            }
            guard s.count == 6, let value = UInt32(s, radix: 16) else { return nil }
            let r = Double((value >> 16) & 0xFF) / 255
            let g = Double((value >> 8) & 0xFF) / 255
            let b = Double(value & 0xFF) / 255
            self = Color(red: r, green: g, blue: b)
            return
        }
        return nil
    }
}

/// A web view note's page across a slide. Its cookies stay out of the app's other web views.
private struct SlideWebPageView: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}
}

/// A board or table across a slide, in the same view the note has by itself.
private struct PresentationCollectionSlide<Unavailable: View>: View {
    let noteId: String
    let kind: PresentationModels.SlideKind
    let onOpenNote: (String) -> Void
    @ViewBuilder let unavailable: () -> Unavailable

    @Environment(AppState.self) private var appState
    @State private var slideViewModel: NoteDetailViewModel?
    @State private var isLoading = true

    var body: some View {
        Group {
            if isLoading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let slideViewModel, let note = slideViewModel.note {
                if kind == .board {
                    KanbanBoardView(viewModel: slideViewModel, note: note, onOpenCard: onOpenNote)
                } else {
                    ScrollView {
                        CollectionNoteView(viewModel: slideViewModel, note: note, view: .table, onOpenNote: onOpenNote)
                    }
                }
            } else {
                unavailable()
            }
        }
        .task(id: noteId) {
            let model = NoteDetailViewModel(noteId: noteId, appState: appState)
            await model.loadForSlide()
            slideViewModel = model
            isLoading = false
        }
    }
}
