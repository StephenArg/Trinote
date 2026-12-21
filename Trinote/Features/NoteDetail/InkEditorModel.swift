import CoreGraphics
import Foundation

/// What is being written on a handwriting note: the note, the tool in hand and its settings, what is selected, and
/// what can be undone. Everything Trilium v0.108's handwriting toolbar offers, by the same rules (its
/// `ink_surface.ts`, `InkRails.tsx`, `HandwritingToolbar.tsx`).
@MainActor
@Observable
final class InkEditorModel {
    enum Tool: String, CaseIterable, Identifiable {
        case pen, highlighter, eraser, select, text, pan
        var id: String { rawValue }
    }

    /// What the eraser takes: whole strokes, or only where it passes.
    enum EraserMode: String, CaseIterable, Identifiable {
        case stroke, partial
        var id: String { rawValue }
    }

    enum Selection: Equatable {
        case none
        /// Strokes and pictures, by id; Trilium selects these together.
        case objects(Set<String>)
        case textBox(String)
        case noteBox(String)

        var isEmpty: Bool { self == .none }
    }

    /// Trilium's ink colours (`DEFAULT_COLOR_PALETTE`); the pen also has the theme's text colour.
    static let palette = [
        "#e64d4d", "#e6994d", "#e5e64d", "#99e64d", "#4de64d", "#4de699", "#4de5e6", "#4d99e6", "#4d4de6", "#994de6", "#e64db3",
    ]
    /// Fine, medium and bold, as Trilium's presets; the middle one is where Reset goes.
    static let penSizes: [Double] = [1.5, 3, 6]
    static let highlighterSizes: [Double] = [2, 4, 8]
    static let minSize = 1.0
    static let maxSize = 12.0
    static let sizeStep = 0.5
    /// Trilium's pressure sensitivity presets: off, low, normal, high and maximum.
    static let sensitivityPresets = [0, 30, 60, 80, 100]
    /// How near the eraser comes to a stroke to take it, and a tap to pick one, in screen points.
    static let eraserRadius: CGFloat = 8
    static let hitRadius: CGFloat = 6
    /// How far a copy lies from what it copies.
    static let copyOffset = 24.0
    /// A new text box's width, and the narrowest one; a new note box's size, and the smallest.
    static let textBoxWidth = 320.0
    static let minTextBoxWidth = 80.0
    static let noteBoxSize = CGSize(width: 480, height: 320)
    static let minNoteBoxSize = CGSize(width: 120, height: 80)
    /// A new picture fills at most this share of the view on a canvas without bounds.
    static let viewFill = 0.8

    // Per-device settings, as Trilium keeps them (`handwriting…` options that don't sync).
    private static let sensitivityKey = "handwritingPressureSensitivity"
    private static let fingerDrawingKey = "handwritingFingerDrawing"
    private static let eraserModeKey = "handwritingEraserMode"

    var tool = Tool.pen {
        didSet { if tool != .select { selection = .none } }
    }
    /// `nil` is the theme's text colour.
    var penColor: String?
    var penSize = 3.0
    var highlighterColor = "#e5e64d"
    var highlighterSize = 4.0
    /// How much a pencil's pressure widens and narrows the pen, from 0 to 100.
    var sensitivity: Int {
        didSet { UserDefaults.standard.set(sensitivity, forKey: Self.sensitivityKey) }
    }
    /// One finger writes; otherwise only a pencil writes and a finger scrolls.
    var fingerDrawing: Bool {
        didSet { UserDefaults.standard.set(fingerDrawing, forKey: Self.fingerDrawingKey) }
    }
    var eraserMode: EraserMode {
        didSet { UserDefaults.standard.set(eraserMode.rawValue, forKey: Self.eraserModeKey) }
    }

    private(set) var document: InkDocument
    private(set) var selection = Selection.none
    private(set) var canUndo = false
    private(set) var canRedo = false
    private(set) var hasChanges = false
    /// The sheet in the middle of the view, counted from zero, while the note is laid out in pages.
    var visiblePage = 0
    @ObservationIgnored let assets: InkAssetStore
    /// The title of a note a note box shows, when known.
    @ObservationIgnored var noteTitle: (String) -> String? = { _ in nil }
    /// The note changed: the part of the world to draw again, `nil` for all of it.
    @ObservationIgnored var onChange: ((_ dirty: CGRect?) -> Void)?
    /// What is selected changed.
    @ObservationIgnored var onSelectionChange: (() -> Void)?
    /// Where each text box lies, as last drawn: their height comes from their text.
    @ObservationIgnored var textBoxFrames: [String: CGRect] = [:]
    /// The part of the world on screen, which new pictures and boxes go into the middle of.
    @ObservationIgnored var visibleWorldRect: () -> CGRect = { CGRect(x: 0, y: 0, width: InkFormat.pageWidth, height: 600) }
    /// Shows a world point at the top of the view (a PDF's first page once added).
    @ObservationIgnored var scrollToWorldPoint: ((CGPoint) -> Void)?

    @ObservationIgnored private var undoStack: [InkDocument] = []
    @ObservationIgnored private var redoStack: [InkDocument] = []
    /// Whether this drag of the eraser has taken something yet: one drag is one step to undo.
    @ObservationIgnored private var erasingRecorded = false

    init(document: InkDocument, assets: InkAssetStore) {
        self.document = document
        self.assets = assets
        let defaults = UserDefaults.standard
        sensitivity = (defaults.object(forKey: Self.sensitivityKey) as? Int).map { min(100, max(0, $0)) } ?? InkFormat.defaultSensitivity
        // Trilium leaves fingers to scroll; here they write unless turned off, as a phone has no pencil.
        fingerDrawing = defaults.object(forKey: Self.fingerDrawingKey) as? Bool ?? true
        eraserMode = EraserMode(rawValue: defaults.string(forKey: Self.eraserModeKey) ?? "") ?? .stroke
    }

    func scene(appearance: InkAppearance, excluding: Set<String> = []) -> InkScene {
        InkScene(document: document, assets: assets, appearance: appearance, excluding: excluding, noteTitle: noteTitle)
    }

    /// Draws everything again: pictures have loaded into `assets`.
    func assetsChanged() {
        onChange?(nil)
    }

    /// How many sheets the note has, with the empty one after the last written on.
    var pageCount: Int { document.pageCount }

    /// The stroke the tool in hand would make, without its points.
    var strokeStyle: (isHighlighter: Bool, color: String?, size: Double, sensitivity: Int) {
        tool == .highlighter
            ? (true, highlighterColor, highlighterSize * InkFormat.highlighterWidthFactor, 0)
            : (false, penColor, penSize, sensitivity)
    }

    /// The thickness of the tool in hand, which the toolbar shows and steps.
    var currentSize: Double {
        get { tool == .highlighter ? highlighterSize : penSize }
        set {
            let size = min(Self.maxSize, max(Self.minSize, newValue))
            if tool == .highlighter { highlighterSize = size } else { penSize = size }
        }
    }

    // MARK: History

    /// Keeps the note as it is for undo, before a change.
    private func record() {
        undoStack.append(document)
        redoStack.removeAll()
        hasChanges = true
        canUndo = true
        canRedo = false
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(document)
        document = previous
        afterHistoryStep()
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(document)
        document = next
        afterHistoryStep()
    }

    private func afterHistoryStep() {
        hasChanges = true
        canUndo = !undoStack.isEmpty
        canRedo = !redoStack.isEmpty
        setSelection(.none)
        onChange?(nil)
    }

    private func setSelection(_ selection: Selection) {
        guard selection != self.selection else { return }
        self.selection = selection
        onSelectionChange?()
    }

    // MARK: Writing

    /// Adds a finished stroke. A pencil's has real pressure; a finger's gets its width from its speed; a shape made
    /// by resting at the end of a stroke has one pressure throughout.
    func addStroke(points: [Double], hasRealPressure: Bool, isShape: Bool = false) {
        guard points.count >= 3 else { return }
        let style = strokeStyle
        let stroke = InkStroke(
            id: InkFormat.newObjectId(), isHighlighter: style.isHighlighter, color: style.color, size: style.size,
            simulatePressure: !hasRealPressure && !isShape,
            // Trilium writes the pen's sensitivity only when it isn't the default, and never a highlighter's.
            sensitivity: style.isHighlighter || style.sensitivity == InkFormat.defaultSensitivity ? nil : style.sensitivity,
            group: nil, points: points
        )
        record()
        document.append(stroke, at: InkDocument.now())
        onChange?(stroke.bounds.rect)
    }

    // MARK: Erasing

    func beginErasing() { erasingRecorded = false }

    func endErasing() { erasingRecorded = false }

    private func recordErasing() {
        guard !erasingRecorded else { return }
        erasingRecorded = true
        record()
    }

    /// What the eraser does on its way from `from` to `to`: takes the strokes it touches, or with the partial eraser
    /// cuts them where it passes. The pieces of a highlighter cut in Trilium go together, as they are one stroke there.
    func erase(from: CGPoint, to: CGPoint, radius: CGFloat) {
        let strokes = document.strokes
        var hitKeys = Set<String>()
        for stroke in strokes {
            let reach = eraserMode == .partial && !stroke.isHighlighter
                ? radius + stroke.size * Double(stroke.sensitivity ?? InkFormat.defaultSensitivity) / 100 / 2
                : radius
            if InkStrokeOutline.strokeHitsSegment(stroke, from: from, to: to, radius: reach) {
                hitKeys.insert(stroke.groupKey ?? stroke.id)
            }
        }
        guard !hitKeys.isEmpty else { return }
        var dirty: CGRect?
        for key in hitKeys {
            let members = document.strokes.filter { ($0.groupKey ?? $0.id) == key }
            guard !members.isEmpty else { continue }
            let bounds = members.map(\.bounds.rect).reduce(members[0].bounds.rect) { $0.union($1) }
            switch eraserMode {
            case .stroke:
                recordErasing()
                document.remove(ids: Set(members.map(\.id)))
                dirty = dirty?.union(bounds) ?? bounds
            case .partial:
                guard let replacement = cut(members, from: from, to: to, radius: radius) else { continue }
                recordErasing()
                replace(members, with: replacement)
                dirty = dirty?.union(bounds) ?? bounds
            }
        }
        if let dirty { onChange?(dirty) }
    }

    /// What is left of one stroke (all the pieces of a cut highlighter) outside the eraser, or `nil` when the eraser
    /// misses its ink (Trilium's `splitStroke`). Pen pieces are strokes of their own; highlighter pieces stay one
    /// stroke, saved as pieces sharing a group. All keep the time the stroke was made.
    private func cut(_ members: [InkStroke], from: CGPoint, to: CGPoint, radius: CGFloat) -> [InkDocument.Entry]? {
        var pieces: [[Double]] = []
        var hit = false
        for member in members {
            let cut = InkGeometry.cutPiece(member, from: from, to: to, radius: radius)
            if cut != nil { hit = true }
            pieces += cut ?? [member.points]
        }
        guard hit, let first = members.first else { return nil }
        let at = document.entry(id: first.id).flatMap { InkDocument.field("at", of: $0.raw) }
        func entry(_ stroke: InkStroke) -> InkDocument.Entry {
            InkDocument.Entry(raw: InkDocument.serialize(stroke, at: at), kind: .stroke(stroke))
        }
        if !first.isHighlighter {
            return pieces.map { points in
                entry(InkStroke(
                    id: InkFormat.newObjectId(), color: first.color, size: first.size, simulatePressure: false,
                    sensitivity: first.sensitivity, group: nil, points: points
                ))
            }
        }
        let groupId = InkFormat.newObjectId()
        return pieces.enumerated().map { index, points in
            entry(InkStroke(
                id: index == 0 ? groupId : "\(groupId)-\(index)", isHighlighter: true, color: first.color, size: first.size,
                simulatePressure: false, sensitivity: nil, group: pieces.count > 1 ? groupId : nil, points: points
            ))
        }
    }

    /// Puts `replacement` where the first of `members` was, and takes the others out.
    private func replace(_ members: [InkStroke], with replacement: [InkDocument.Entry]) {
        let ids = members.map(\.id)
        guard let index = ids.compactMap({ document.index(ofEntry: $0) }).min() else { return }
        let firstId = InkDocument.id(of: document.entries[index]) ?? ""
        document.remove(ids: Set(ids).subtracting([firstId]))
        if let place = document.index(ofEntry: firstId) {
            document.replace(at: place, with: replacement)
        }
    }

    // MARK: Selecting

    /// Selects what lies under a tap: the topmost stroke within `radius`, else the topmost picture, text box or
    /// note box. A tap on what is already selected selects the next thing under it, so a picture written on can
    /// still be selected by itself. A tap on nothing clears the selection.
    func select(at point: CGPoint, radius: CGFloat) {
        let candidates = selections(at: point, radius: radius)
        guard !candidates.isEmpty else {
            setSelection(.none)
            return
        }
        if let current = candidates.firstIndex(of: selection) {
            setSelection(candidates[(current + 1) % candidates.count])
        } else {
            setSelection(candidates[0])
        }
    }

    /// What a tap at `point` can select, topmost first: strokes (with their groups), then pictures, text boxes and
    /// note boxes.
    private func selections(at point: CGPoint, radius: CGFloat) -> [Selection] {
        var found: [Selection] = []
        func add(_ selection: Selection) {
            if !found.contains(selection) { found.append(selection) }
        }
        for entry in document.entries.reversed() {
            if case .stroke(let stroke) = entry.kind,
               InkStrokeOutline.strokeHitsSegment(stroke, from: point, to: point, radius: radius) {
                add(.objects(withGroups([stroke.id])))
            }
        }
        for entry in document.entries.reversed() {
            switch entry.kind {
            case .text(let text) where (textBoxFrames[text.id] ?? textBoxRect(text)).contains(point):
                add(.textBox(text.id))
            case .note(let note) where note.rect.contains(point):
                add(.noteBox(note.id))
            case .image(let image) where image.rect.contains(point):
                add(.objects([image.id]))
            default:
                continue
            }
        }
        return found
    }

    /// Selects the strokes and pictures a lasso (flat `x, y` pairs) holds most of.
    func select(inLasso lasso: [Double]) {
        let bounds = InkGeometry.lassoBounds(lasso)
        var ids = Set<String>()
        for entry in document.entries {
            switch entry.kind {
            case .stroke(let stroke) where InkGeometry.isStrokeInLasso(stroke, lasso: lasso, bounds: bounds):
                ids.insert(stroke.id)
            case .image(let image) where InkGeometry.isRectInLasso(image.rect, lasso: lasso, bounds: bounds):
                ids.insert(image.id)
            default:
                break
            }
        }
        setSelection(ids.isEmpty ? .none : .objects(withGroups(ids)))
    }

    func selectAll() {
        tool = .select
        let ids = Set(document.entries.compactMap { entry -> String? in
            switch entry.kind {
            case .stroke(let stroke): return stroke.id
            case .image(let image): return image.id
            default: return nil
            }
        })
        setSelection(ids.isEmpty ? .none : .objects(ids))
    }

    func clearSelection() { setSelection(.none) }

    /// The ids with every piece of the cut highlighters among them, which move and change together.
    private func withGroups(_ ids: Set<String>) -> Set<String> {
        let strokes = document.strokes
        let keys = Set(strokes.filter { ids.contains($0.id) }.compactMap(\.groupKey))
        guard !keys.isEmpty else { return ids }
        return ids.union(strokes.filter { $0.groupKey.map(keys.contains) ?? false }.map(\.id))
    }

    /// A text box as it was last drawn, or a line high before it has been.
    private func textBoxRect(_ text: InkTextBox) -> CGRect {
        CGRect(x: text.x, y: text.y, width: text.width, height: 32)
    }

    /// The selected ids, for whatever is selected.
    var selectedIds: Set<String> {
        switch selection {
        case .none: return []
        case .objects(let ids): return ids
        case .textBox(let id), .noteBox(let id): return [id]
        }
    }

    /// Where the selection lies in the world.
    var selectionBounds: CGRect? {
        var bounds: CGRect?
        for entry in document.entries {
            guard let id = InkDocument.id(of: entry), selectedIds.contains(id) else { continue }
            let rect: CGRect
            switch entry.kind {
            case .stroke(let stroke): rect = stroke.bounds.rect
            case .image(let image): rect = image.rect
            case .text(let text): rect = textBoxFrames[text.id] ?? textBoxRect(text)
            case .note(let note): rect = note.rect
            case .opaque: continue
            }
            bounds = bounds?.union(rect) ?? rect
        }
        return bounds
    }

    /// The selected strokes' colour and thickness when they all share one, for the toolbar to show.
    var selectionStyle: (isHighlighter: Bool, color: String??, size: Double?)? {
        guard case .objects(let ids) = selection else { return nil }
        let strokes = document.strokes.filter { ids.contains($0.id) }
        guard let first = strokes.first else { return nil }
        let isHighlighter = strokes.allSatisfy(\.isHighlighter)
        let color: String?? = strokes.allSatisfy({ $0.color == first.color }) ? .some(first.color) : .none
        let sizes = Set(strokes.map { $0.isHighlighter ? $0.size / InkFormat.highlighterWidthFactor : $0.size })
        return (isHighlighter, color, sizes.count == 1 ? sizes.first : nil)
    }

    func deleteSelection() {
        let ids = selectedIds
        guard !ids.isEmpty else { return }
        let dirty = selectionBounds
        record()
        document.remove(ids: ids)
        setSelection(.none)
        onChange?(dirty)
    }

    /// Adds a copy of the selected strokes and pictures beside them, on top, and selects it.
    func duplicateSelection() {
        guard case .objects(let ids) = selection else { return }
        record()
        let move = InkGeometry.Transform.move(Self.copyOffset, Self.copyOffset)
        let at = InkDocument.now()
        var groupIds: [String: String] = [:]
        var groupCounts: [String: Int] = [:]
        var copies = Set<String>()
        for entry in document.entries {
            switch entry.kind {
            case .stroke(let stroke) where ids.contains(stroke.id):
                var copy = Self.transformed(stroke, move)
                if let group = stroke.group {
                    let newGroup = groupIds[group] ?? InkFormat.newObjectId()
                    groupIds[group] = newGroup
                    let count = groupCounts[newGroup, default: 0]
                    groupCounts[newGroup] = count + 1
                    copy.id = count == 0 ? newGroup : "\(newGroup)-\(count)"
                    copy.group = newGroup
                } else {
                    copy.id = InkFormat.newObjectId()
                }
                document.append(copy, at: at)
                copies.insert(copy.id)
            case .image(let image) where ids.contains(image.id):
                var copy = image
                copy.id = InkFormat.newObjectId()
                copy.rect = move.rect(image.rect)
                document.insertImage(copy, at: at)
                copies.insert(copy.id)
            default:
                break
            }
        }
        setSelection(.objects(copies))
        onChange?(nil)
    }

    /// Gives the selected strokes a colour (`.some(nil)` is the theme's text colour, which a highlighter can't
    /// have) or a thickness, in one step to undo. A highlighter is drawn five times as wide as the thickness.
    func restyleSelection(color: String?? = nil, size: Double? = nil) {
        guard case .objects(let ids) = selection else { return }
        let targets = document.entries.indices.filter { index in
            if case .stroke(let stroke) = document.entries[index].kind { return ids.contains(stroke.id) }
            return false
        }
        guard !targets.isEmpty else { return }
        record()
        for index in targets {
            guard case .stroke(var stroke) = document.entries[index].kind else { continue }
            if let color, !(stroke.isHighlighter && color == nil) { stroke.color = color }
            if let size { stroke.size = min(InkFormat.maxStrokeSize, stroke.isHighlighter ? size * InkFormat.highlighterWidthFactor : size) }
            document.update(.stroke(stroke), at: index)
        }
        onChange?(nil)
    }

    /// Moves and scales the selected strokes and pictures, in one step to undo.
    func transformSelection(_ transform: InkGeometry.Transform) {
        guard case .objects(let ids) = selection, !transform.isIdentity else { return }
        record()
        for index in document.entries.indices {
            switch document.entries[index].kind {
            case .stroke(let stroke) where ids.contains(stroke.id):
                document.update(.stroke(Self.transformed(stroke, transform)), at: index)
            case .image(var image) where ids.contains(image.id):
                image.rect = transform.rect(image.rect)
                document.update(.image(image), at: index)
            default:
                break
            }
        }
        onSelectionChange?()
        onChange?(nil)
    }

    /// A stroke moved and scaled, its width scaled too (Trilium's `transformStroke`).
    static func transformed(_ stroke: InkStroke, _ transform: InkGeometry.Transform) -> InkStroke {
        var copy = stroke
        var index = 0
        while index + 1 < copy.points.count {
            copy.points[index] = transform.x(copy.points[index])
            copy.points[index + 1] = transform.y(copy.points[index + 1])
            index += 3
        }
        copy.size = transform.size(stroke.size)
        return copy
    }

    /// Moves or resizes the selected text box or note box to `frame`. A text box keeps its height to its text, and
    /// both keep their smallest size.
    func setBoxFrame(_ frame: CGRect) {
        switch selection {
        case .textBox(let id):
            guard let index = document.index(ofEntry: id), case .text(var text) = document.entries[index].kind else { return }
            text.x = frame.minX
            text.y = frame.minY
            text.width = max(Self.minTextBoxWidth, frame.width)
            record()
            document.update(.text(text), at: index)
        case .noteBox(let id):
            guard let index = document.index(ofEntry: id), case .note(var note) = document.entries[index].kind else { return }
            note.rect = CGRect(
                x: frame.minX, y: frame.minY,
                width: max(Self.minNoteBoxSize.width, frame.width), height: max(Self.minNoteBoxSize.height, frame.height)
            )
            record()
            document.update(.note(note), at: index)
        default:
            return
        }
        onSelectionChange?()
        onChange?(nil)
    }

    // MARK: Text boxes and note boxes

    /// The text box with this id, for editing it.
    func textBox(id: String) -> InkTextBox? {
        guard let entry = document.entry(id: id), case .text(let text) = entry.kind else { return nil }
        return text
    }

    func noteBox(id: String) -> InkNoteBox? {
        guard let entry = document.entry(id: id), case .note(let note) = entry.kind else { return nil }
        return note
    }

    /// Adds a text box with its top-left corner at `point`.
    func addTextBox(at point: CGPoint, html: String, fontSize: Double?) {
        let text = InkTextBox(id: InkFormat.newObjectId(), x: point.x, y: point.y, width: Self.textBoxWidth, fontSize: fontSize, html: html)
        record()
        document.appendTextBox(text, at: InkDocument.now())
        onChange?(nil)
    }

    /// Changes a text box's text and size. Text left empty takes the box away, as in Trilium.
    func updateTextBox(id: String, html: String, fontSize: Double?) {
        guard let index = document.index(ofEntry: id), case .text(var text) = document.entries[index].kind else { return }
        record()
        if HandwritingText.isEmpty(html: html) {
            document.remove(ids: [id])
            if selectedIds.contains(id) { setSelection(.none) }
        } else {
            text.html = html
            text.fontSize = fontSize
            document.update(.text(text), at: index)
        }
        onSelectionChange?()
        onChange?(nil)
    }

    /// Adds boxes that show other notes in the middle of the view, each a little below and right of the last.
    func addNoteBoxes(noteIds: [String]) {
        guard !noteIds.isEmpty else { return }
        let view = visibleWorldRect()
        record()
        let at = InkDocument.now()
        var last: String?
        for (index, noteId) in noteIds.enumerated() {
            let note = InkNoteBox(
                id: InkFormat.newObjectId(), noteId: noteId,
                rect: CGRect(
                    x: view.midX - Self.noteBoxSize.width / 2 + Double(index) * Self.copyOffset,
                    y: view.midY - Self.noteBoxSize.height / 2 + Double(index) * Self.copyOffset,
                    width: Self.noteBoxSize.width, height: Self.noteBoxSize.height
                )
            )
            document.appendNoteBox(note, at: at)
            last = note.id
        }
        tool = .select
        if let last { setSelection(.noteBox(last)) }
        onChange?(nil)
    }

    // MARK: Pictures and PDFs

    /// Adds a picture in the middle of the view at its own size, made smaller to fit the sheet under the middle
    /// of the view (or most of the view on a canvas without bounds), and selects it (Trilium's `placeImage`).
    func addImage(url: String, attachmentId: String, naturalSize: CGSize) {
        guard naturalSize.width > 0, naturalSize.height > 0 else { return }
        let view = visibleWorldRect()
        let sheet = document.layout == .pages ? document.pages.sheetRect(document.pages.index(at: view.midY)) : nil
        let maxWidth = sheet?.width ?? view.width * Self.viewFill
        let maxHeight = sheet?.height ?? view.height * Self.viewFill
        let scale = min(1, maxWidth / naturalSize.width, maxHeight / naturalSize.height)
        let width = naturalSize.width * scale
        let height = naturalSize.height * scale
        var x = view.midX - width / 2
        var y = view.midY - height / 2
        if let sheet {
            x = min(sheet.maxX - width, max(sheet.minX, x))
            y = min(sheet.maxY - height, max(sheet.minY, y))
        }
        let image = InkImage(id: InkFormat.newObjectId(), url: url, attachmentId: attachmentId, rect: CGRect(x: x, y: y, width: width, height: height))
        record()
        document.insertImage(image, at: InkDocument.now())
        tool = .select
        setSelection(.objects([image.id]))
        onChange?(nil)
    }

    /// The picture with this id, as it is now.
    func image(id: String) -> InkImage? {
        guard case .image(let image)? = document.entry(id: id)?.kind else { return nil }
        return image
    }

    /// The picture selected on its own, which can be cropped and turned.
    var selectedImage: InkImage? {
        guard case .objects(let ids) = selection, ids.count == 1, let id = ids.first else { return nil }
        return image(id: id)
    }

    /// Puts the picture with `edit` (uploaded as the attachment `attachmentId` at `url`) in place of the picture `id`,
    /// in one step to undo. It keeps its id, its place among the others and when it was made, as Trilium keeps them
    /// for a moved picture, and lies where `edit` puts the picture as it is now. Nothing happens when the picture is
    /// gone.
    func replaceImage(id: String, with edit: InkPictureEdit, url: String, attachmentId: String) {
        guard let index = document.index(ofEntry: id), case .image(var image) = document.entries[index].kind else { return }
        let dirty = image.rect
        record()
        image.url = url
        image.attachmentId = attachmentId
        image.rect = edit.worldRect(from: image.rect)
        document.update(.image(image), at: index)
        onSelectionChange?()
        onChange?(dirty.union(image.rect))
    }

    /// The PDFs whose pages lie on the note's sheets.
    var pdfAttachmentIds: [String] {
        var ids: [String] = []
        for sheet in document.sheets {
            if let id = sheet.pdf?.attachmentId, !ids.contains(id) { ids.append(id) }
        }
        return ids
    }

    /// Adds a sheet for each page of a PDF (`pageSizes` in world units) after the last sheet in use, and shows the
    /// first. The note is then laid out in pages (Trilium's `addPdf`).
    func addPDF(attachmentId: String, pageSizes: [CGSize]) {
        var sheets = document.sheets
        let first = max(sheets.count, document.pageCount - 1)
        guard first < InkFormat.maxSheets, !pageSizes.isEmpty else { return }
        while sheets.count < first {
            sheets.append(InkSheetSpec(width: InkFormat.pageWidth, height: InkFormat.pageHeight))
        }
        for (page, size) in pageSizes.prefix(InkFormat.maxSheets - first).enumerated() {
            sheets.append(InkSheetSpec(
                width: size.width, height: size.height,
                pdf: InkSheetSpec.PDFSource(attachmentId: attachmentId, page: page)
            ))
        }
        record()
        document.setSheets(sheets)
        document.setLayout(.pages)
        onChange?(nil)
        scrollToWorldPoint?(document.pages.sheetRect(first).origin)
    }

    /// Takes a PDF's pages off their sheets, which stay with what is written on them.
    func removePDF(attachmentId: String) {
        guard pdfAttachmentIds.contains(attachmentId) else { return }
        record()
        document.setSheets(document.sheets.map { sheet in
            sheet.pdf?.attachmentId == attachmentId ? InkSheetSpec(width: sheet.width, height: sheet.height) : sheet
        })
        onChange?(nil)
    }

    /// A PDF page's size as a sheet: points at 96 dpi, rounded to a tenth and kept within what a sheet can be
    /// (Trilium's `toSheetSize`).
    static func sheetSize(ofPagePoints size: CGSize) -> CGSize {
        let unitsPerPoint = 96.0 / 72.0
        let scale = unitsPerPoint * min(1, InkFormat.maxSheetSide / (max(size.width, size.height) * unitsPerPoint))
        func fit(_ side: Double) -> Double {
            min(InkFormat.maxSheetSide, max(InkFormat.minSheetSide, (side * scale * 10).rounded() / 10))
        }
        return CGSize(width: fit(size.width), height: fit(size.height))
    }

    // MARK: Paper and layout

    func setPaper(_ paper: InkDocument.Paper) {
        guard paper != document.paper else { return }
        record()
        document.setPaper(paper)
        onChange?(nil)
    }

    func setLayout(_ layout: InkDocument.Layout) {
        guard layout != document.layout else { return }
        record()
        document.setLayout(layout)
        onChange?(nil)
    }

    /// The note as it is saved, with where it is being looked at, which Trilium opens it at next.
    func savedJSON(view: InkDocument.View?) -> String {
        var saved = document
        if let view { saved.setView(view) }
        return saved.serialized()
    }
}

/// The text of a handwriting note's text boxes, which Trilium keeps as the HTML of its text editor.
enum HandwritingText {
    /// Whether a box holds no text at all.
    static func isEmpty(html: String) -> Bool {
        NotePlainText.fromHTML(html).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Plain text as a text box's HTML: a paragraph for each run of lines between blank ones, a line break between
    /// the lines inside one.
    static func html(fromPlainText text: String) -> String {
        let paragraphs = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .newlines) }
            .filter { !$0.isEmpty }
        return paragraphs.map { paragraph in
            "<p>" + paragraph.components(separatedBy: "\n").map(escape).joined(separator: "<br>") + "</p>"
        }.joined()
    }

    /// A box's text to edit as plain text.
    static func plainText(fromHTML html: String) -> String {
        NotePlainText.fromHTML(html.replacingOccurrences(of: "<br>", with: "\n", options: .caseInsensitive))
    }

    /// Whether the HTML holds more than paragraphs and line breaks (bold, lists, formulas, links…), which plain text
    /// would lose.
    static func hasFormatting(html: String) -> Bool {
        let tags = html.matches(of: /<\s*\/?\s*([a-zA-Z][a-zA-Z0-9]*)/).map { $0.output.1.lowercased() }
        return tags.contains { $0 != "p" && $0 != "br" }
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}
