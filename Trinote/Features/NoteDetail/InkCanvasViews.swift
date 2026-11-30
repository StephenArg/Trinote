import os
import SwiftUI
import UIKit

/// The drawn content of a handwriting note. Tiled, so a long note with a great deal of ink only draws what is on
/// screen, at the sharpness of the zoom it is shown at. Its coordinates are the note's world units: its bounds are
/// the part of the world it shows.
final class InkTiledView: UIView {
    private final class Layer: CATiledLayer {
        // Tiles appear at once: a fade would make every stroke written blink.
        override class func fadeDuration() -> CFTimeInterval { 0 }
    }

    override class var layerClass: AnyClass { Layer.self }

    private let sceneBox = OSAllocatedUnfairLock<InkScene?>(initialState: nil)
    private let screenScale = OSAllocatedUnfairLock<CGFloat>(initialState: 2)

    var scene: InkScene? {
        get { sceneBox.withLock { $0 } }
        set { sceneBox.withLock { $0 = newValue } }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        if let tiled = layer as? CATiledLayer {
            tiled.tileSize = CGSize(width: 512, height: 512)
            // Sharp from a sixteenth of the size (a canvas zoomed far out) to eight times.
            tiled.levelsOfDetail = 8
            tiled.levelsOfDetailBias = 3
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        let scale = window?.screen.scale ?? traitCollection.displayScale
        screenScale.withLock { $0 = max(scale, 1) }
    }

    /// Called on background threads, one tile at a time.
    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext(), let scene else { return }
        let pixelsPerUnit = max(abs(context.ctm.a), 0.0001)
        let hairline = screenScale.withLock { $0 } / pixelsPerUnit
        scene.draw(in: context, dirty: rect, hairline: hairline)
    }

    /// Shows `scene`, redrawing `dirty` (world units) or everything.
    func show(_ scene: InkScene, dirty: CGRect? = nil) {
        self.scene = scene
        if let dirty {
            setNeedsDisplay(dirty.insetBy(dx: -4, dy: -4))
        } else {
            layer.contents = nil
            setNeedsDisplay()
        }
    }
}

/// Every page of a handwriting note at the width of the screen, as tall as that makes it: it scrolls with the note
/// around it, not by itself.
struct InkPagesView: UIViewRepresentable {
    let scene: InkScene
    /// Changes when the scene's content does, so the view knows to redraw.
    let revision: Int
    var onHeightChanged: (CGFloat) -> Void

    func makeUIView(context: Context) -> FitWidthView {
        let view = FitWidthView()
        view.onHeightChanged = onHeightChanged
        view.show(scene, revision: revision)
        return view
    }

    func updateUIView(_ view: FitWidthView, context: Context) {
        view.onHeightChanged = onHeightChanged
        view.show(scene, revision: revision)
    }

    final class FitWidthView: UIView {
        private let tiled = InkTiledView()
        private var world = CGRect.zero
        private var shownRevision: Int?
        private var reportedHeight: CGFloat = 0
        var onHeightChanged: ((CGFloat) -> Void)?

        override init(frame: CGRect) {
            super.init(frame: frame)
            clipsToBounds = true
            addSubview(tiled)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        func show(_ scene: InkScene, revision: Int) {
            guard revision != shownRevision else { return }
            shownRevision = revision
            world = scene.worldRect()
            tiled.show(scene)
            setNeedsLayout()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard world.width > 0, bounds.width > 0 else { return }
            let scale = bounds.width / world.width
            let height = (world.height * scale).rounded(.up)
            tiled.transform = .identity
            tiled.bounds = world
            tiled.center = CGPoint(x: bounds.width / 2, y: height / 2)
            tiled.transform = CGAffineTransform(scaleX: scale, y: scale)
            if abs(height - reportedHeight) > 0.5 {
                reportedHeight = height
                let report = onHeightChanged
                DispatchQueue.main.async { report?(height) }
            }
        }
    }
}

// MARK: - Writing

/// The surface a handwriting note is written on: it scrolls and zooms with two fingers, and a pencil or one finger uses
/// the tool in hand. With finger drawing off, only a pencil writes and one finger scrolls, as in Trilium; the select
/// and text tools always take a finger.
struct InkEditorCanvas: UIViewRepresentable {
    let model: InkEditorModel
    /// Read by whoever shows this, so that a change reaches the surface.
    let tool: InkEditorModel.Tool
    let fingerDrawing: Bool
    /// A tap with the text tool: the world point, and the text box under it, if any.
    var onTextTap: (CGPoint, String?) -> Void
    /// Gives whoever shows the surface a way to ask where the view is, for saving it with the note.
    var onReady: (InkEditorSurface) -> Void = { _ in }
    @Environment(\.colorScheme) private var colorScheme

    func makeUIView(context: Context) -> InkEditorSurface {
        let surface = InkEditorSurface(model: model)
        surface.onTextTap = onTextTap
        surface.apply(appearance: InkAppearance(isDark: colorScheme == .dark), tool: tool, fingerDrawing: fingerDrawing)
        onReady(surface)
        return surface
    }

    func updateUIView(_ surface: InkEditorSurface, context: Context) {
        surface.onTextTap = onTextTap
        surface.apply(appearance: InkAppearance(isDark: colorScheme == .dark), tool: tool, fingerDrawing: fingerDrawing)
    }
}

final class InkEditorSurface: UIView, UIScrollViewDelegate, UIPencilInteractionDelegate {
    private let model: InkEditorModel
    private let scrollView = UIScrollView()
    let content = ContentView()
    let tiled = InkTiledView()
    private let liveLayer = CAShapeLayer()
    private let lassoLayer = CAShapeLayer()
    private let dragLayer = CALayer()
    private let overlay = SelectionOverlay()
    private var appearance = InkAppearance(isDark: false)
    private var tool = InkEditorModel.Tool.pen
    private var fingerDrawing = true
    private var world = CGRect.zero
    private var hasFittedOnce = false
    private var currentScene: InkScene?
    var onTextTap: ((CGPoint, String?) -> Void)?

    /// The furthest a note in pages zooms out (Trilium's `MIN_ZOOM`), and a canvas without bounds, which goes much
    /// further, so a large drawing fits on a phone.
    private static let pagesMinZoom: CGFloat = 0.25
    private static let canvasMinZoom: CGFloat = 0.05
    /// The least room to write around a canvas without bounds.
    private static let minCanvasMargin: CGFloat = 600
    private var shownCanvasMargin: CGFloat = 0
    /// A finger near a pencil is a palm: touches within this long of the pencil don't write.
    private static let palmWindow: TimeInterval = 0.5
    /// Resting this long within this far (screen points) at the end of a stroke makes a shape of it.
    private static let holdTime: TimeInterval = 0.5
    private static let holdSlop: CGFloat = 5
    /// The shortest line or side of a shape a hold makes, in screen points.
    private static let minShapeSize: CGFloat = 20
    /// How far a touch moves before it is a drag, not a tap, in screen points.
    private static let tapSlop: CGFloat = 6
    /// How near a selection's handle a touch picks it, in screen points.
    private static let handleReach: CGFloat = 24

    init(model: InkEditorModel) {
        self.model = model
        super.init(frame: .zero)
        scrollView.delegate = self
        scrollView.minimumZoomScale = Self.pagesMinZoom
        scrollView.maximumZoomScale = 8
        scrollView.bouncesZoom = true
        scrollView.delaysContentTouches = false
        scrollView.contentInsetAdjustmentBehavior = .never
        addSubview(scrollView)
        scrollView.addSubview(content)
        content.addSubview(tiled)
        for layer in [liveLayer, lassoLayer] {
            layer.anchorPoint = .zero
            layer.actions = ["path": NSNull(), "fillColor": NSNull(), "opacity": NSNull(), "strokeColor": NSNull()]
            content.layer.addSublayer(layer)
        }
        liveLayer.fillRule = .nonZero
        lassoLayer.fillColor = UIColor.tintColor.withAlphaComponent(0.06).cgColor
        lassoLayer.strokeColor = UIColor.tintColor.cgColor
        lassoLayer.lineDashPattern = [4, 4]
        dragLayer.actions = ["position": NSNull(), "bounds": NSNull(), "contents": NSNull(), "hidden": NSNull()]
        dragLayer.isHidden = true
        content.layer.addSublayer(dragLayer)
        overlay.isUserInteractionEnabled = false
        overlay.backgroundColor = .clear
        addSubview(overlay)
        content.surface = self

        // A two-finger tap undoes, as in Trilium.
        let twoFingerTap = UITapGestureRecognizer(target: self, action: #selector(twoFingerTapped))
        twoFingerTap.numberOfTouchesRequired = 2
        scrollView.addGestureRecognizer(twoFingerTap)
        // A double tap on Apple Pencil switches to the eraser and back, as the system setting asks.
        addInteraction(UIPencilInteraction(delegate: self))

        model.onChange = { [weak self] dirty in self?.sceneChanged(dirty: dirty) }
        model.onSelectionChange = { [weak self] in self?.updateOverlay() }
        model.visibleWorldRect = { [weak self] in self?.visibleWorldRect() ?? .zero }
        model.scrollToWorldPoint = { [weak self] point in self?.scroll(toShowTopOf: point) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func apply(appearance: InkAppearance, tool: InkEditorModel.Tool, fingerDrawing: Bool) {
        if appearance != self.appearance || tiled.scene == nil {
            self.appearance = appearance
            backgroundColor = UIColor(cgColor: appearance.paper)
            sceneChanged(dirty: nil)
        }
        if tool != self.tool {
            cancelGesture()
            self.tool = tool
            updateOverlay()
        }
        self.fingerDrawing = fingerDrawing
        // One finger scrolls with the hand tool, and with finger drawing off for the tools that write; otherwise it
        // uses the tool and scrolling takes two. A pencil never scrolls but with the hand tool.
        let oneFingerScrolls = tool == .pan || (!fingerDrawing && Self.writes(tool))
        scrollView.panGestureRecognizer.minimumNumberOfTouches = oneFingerScrolls ? 1 : 2
        scrollView.panGestureRecognizer.allowedTouchTypes = tool == .pan
            ? [NSNumber(value: UITouch.TouchType.direct.rawValue), NSNumber(value: UITouch.TouchType.pencil.rawValue)]
            : [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        content.isUserInteractionEnabled = tool != .pan
    }

    private static func writes(_ tool: InkEditorModel.Tool) -> Bool {
        tool == .pen || tool == .highlighter || tool == .eraser
    }

    // MARK: Scene

    /// Room around a canvas without bounds: enough that, zoomed all the way out, it still fills the view.
    private var canvasMargin: CGFloat {
        max(Self.minCanvasMargin, (max(bounds.width, bounds.height) / Self.canvasMinZoom / 2).rounded(.up))
    }

    private func sceneChanged(dirty: CGRect?) {
        let scene = model.scene(appearance: appearance, excluding: drag?.hidesSelection == true ? model.selectedIds : [])
        currentScene = scene
        model.textBoxFrames = scene.textBoxFrames
        let minZoom = scene.layout == .infinite ? Self.canvasMinZoom : Self.pagesMinZoom
        if scrollView.minimumZoomScale != minZoom { scrollView.minimumZoomScale = minZoom }
        shownCanvasMargin = canvasMargin
        let newWorld = scene.worldRect(canvasMargin: shownCanvasMargin)
        if newWorld != world {
            // The note grew (a new page, or ink near a canvas's edge): keep what is on screen where it is.
            let zoom = max(minZoom, scrollView.zoomScale)
            let offset = scrollView.contentOffset
            let shift = CGPoint(x: (world.minX - newWorld.minX) * zoom, y: (world.minY - newWorld.minY) * zoom)
            let hadWorld = world != .zero
            world = newWorld
            // Laid out unzoomed, then zoomed again by the scroll view, which owns the zoomed view's transform.
            scrollView.zoomScale = 1
            content.frame = CGRect(origin: .zero, size: newWorld.size)
            content.bounds = newWorld
            // The drawing's own coordinates are the world's too, so a stroke lands where the finger wrote it.
            tiled.bounds = newWorld
            tiled.center = CGPoint(x: newWorld.midX, y: newWorld.midY)
            scrollView.contentSize = newWorld.size
            scrollView.zoomScale = zoom
            centerContent()
            if hadWorld {
                scrollView.contentOffset = clamped(CGPoint(x: offset.x + shift.x, y: offset.y + shift.y))
            }
            tiled.show(scene)
        } else {
            tiled.show(scene, dirty: dirty)
        }
        updateOverlay()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        scrollView.frame = bounds
        overlay.frame = bounds
        // A canvas's room around it follows the size of the view.
        if model.document.layout == .infinite, bounds.width > 0, canvasMargin != shownCanvasMargin {
            sceneChanged(dirty: nil)
        }
        centerContent()
        guard !hasFittedOnce, bounds.width > 0, world.width > 0 else { return }
        hasFittedOnce = true
        // As Trilium opens a note: the first sheet across the view with a margin, at most twice its size.
        let document = model.document
        let fitWidth: CGFloat = document.layout == .pages
            ? document.pages.sheetRect(0).width + 64
            : min(world.width, CGFloat(InkFormat.pageWidth) + 64)
        let zoom = min(2, max(scrollView.minimumZoomScale, bounds.width / fitWidth))
        scrollView.zoomScale = zoom
        // Where the note was last looked at, else its first sheet or the start of its content.
        let focus: CGPoint
        if let view = document.view {
            focus = CGPoint(x: view.x, y: view.y - bounds.height / 2 / zoom + 16 / zoom)
        } else if document.layout == .pages {
            focus = CGPoint(x: document.pages.sheetRect(0).midX, y: document.pages.sheetRect(0).minY)
        } else {
            let start = (currentScene?.contentBounds ?? CGRect(x: 0, y: 0, width: InkFormat.pageWidth, height: 600))
                .insetBy(dx: -32, dy: -32)
            focus = CGPoint(x: start.midX, y: start.minY)
        }
        centerContent()
        let x = (focus.x - world.minX) * zoom - bounds.width / 2
        let y = (focus.y - world.minY) * zoom - 16
        scrollView.contentOffset = clamped(CGPoint(x: x, y: y))
        updateLiveLayerScale()
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { content }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centerContent()
        updateOverlay()
    }

    /// Keeps the note in the middle of the view while it is smaller than the view (zoomed far out).
    private func centerContent() {
        let size = scrollView.contentSize
        let horizontal = max(0, (bounds.width - size.width) / 2)
        let vertical = max(0, (bounds.height - size.height) / 2)
        let inset = UIEdgeInsets(top: vertical, left: horizontal, bottom: vertical, right: horizontal)
        if scrollView.contentInset != inset { scrollView.contentInset = inset }
    }

    /// `offset` kept within what the view can scroll to.
    private func clamped(_ offset: CGPoint) -> CGPoint {
        let inset = scrollView.contentInset
        let size = scrollView.contentSize
        let maxX = max(-inset.left, size.width - bounds.width + inset.right)
        let maxY = max(-inset.top, size.height - bounds.height + inset.bottom)
        return CGPoint(x: min(max(offset.x, -inset.left), maxX), y: min(max(offset.y, -inset.top), maxY))
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        updateOverlay()
        updateVisiblePage()
    }

    private func updateVisiblePage() {
        guard model.document.layout == .pages, world.width > 0 else { return }
        let page = model.document.pages.index(at: visibleWorldRect().midY)
        if page != model.visiblePage { model.visiblePage = page }
    }

    /// Shows the whole width of the sheet in the middle of the view, or all that is written on a canvas.
    func zoomToFit() {
        guard bounds.width > 0, world.width > 0 else { return }
        let document = model.document
        let isPages = document.layout == .pages
        let target: CGRect
        if isPages {
            target = document.pages.sheetRect(document.pages.index(at: visibleWorldRect().midY)).insetBy(dx: -32, dy: -16)
        } else if let content = currentScene?.contentBounds, !content.isEmpty {
            target = content.insetBy(dx: -32, dy: -32)
        } else {
            target = CGRect(x: 0, y: 0, width: InkFormat.pageWidth, height: InkFormat.pageHeight)
        }
        // A sheet fills the width, as when the note opens; a canvas's content fits whole.
        let fit = isPages ? bounds.width / target.width : min(bounds.width / target.width, bounds.height / target.height)
        let zoom = min(scrollView.maximumZoomScale, max(scrollView.minimumZoomScale, fit))
        let zoomed = CGRect(
            x: (target.minX - world.minX) * zoom, y: (target.minY - world.minY) * zoom,
            width: target.width * zoom, height: target.height * zoom
        )
        UIView.animate(withDuration: 0.25) {
            self.scrollView.zoomScale = zoom
            self.centerContent()
            self.scrollView.contentOffset = self.clamped(CGPoint(
                x: zoomed.midX - self.bounds.width / 2,
                y: isPages ? zoomed.minY : zoomed.midY - self.bounds.height / 2
            ))
        } completion: { _ in
            self.updateLiveLayerScale()
        }
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        updateLiveLayerScale()
    }

    private func updateLiveLayerScale() {
        let scale = (window?.screen.scale ?? 2) * scrollView.zoomScale
        liveLayer.contentsScale = scale
        lassoLayer.contentsScale = scale
        lassoLayer.lineWidth = 1.5 / scrollView.zoomScale
        lassoLayer.lineDashPattern = [NSNumber(value: Double(4 / scrollView.zoomScale)), NSNumber(value: Double(4 / scrollView.zoomScale))]
    }

    /// The part of the world on screen.
    func visibleWorldRect() -> CGRect {
        content.convert(scrollView.bounds, from: scrollView)
    }

    /// Where the view is: the world point in its middle, and the zoom. Saved with the note, as Trilium does.
    func currentView() -> InkDocument.View {
        let visible = visibleWorldRect()
        return InkDocument.View(x: visible.midX, y: visible.midY, zoom: scrollView.zoomScale)
    }

    private func scroll(toShowTopOf point: CGPoint) {
        let zoom = scrollView.zoomScale
        let y = (point.y - world.minY) * zoom - 16
        scrollView.setContentOffset(clamped(CGPoint(x: scrollView.contentOffset.x, y: y)), animated: true)
    }

    @objc private func twoFingerTapped() {
        model.undo()
    }

    // MARK: Apple Pencil

    private var toolBeforePencilSwitch: InkEditorModel.Tool?

    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
        switch UIPencilInteraction.preferredTapAction {
        case .switchEraser:
            if model.tool == .eraser {
                model.tool = toolBeforePencilSwitch ?? .pen
            } else {
                toolBeforePencilSwitch = model.tool
                model.tool = .eraser
            }
        case .switchPrevious:
            let previous = toolBeforePencilSwitch ?? .pen
            toolBeforePencilSwitch = model.tool
            model.tool = previous
        default:
            break
        }
    }

    // MARK: Touches

    private var zoom: CGFloat { scrollView.zoomScale }
    private var lastPencilTime: TimeInterval = 0
    private var pencilIsDown = false

    /// Whether a touch may use the tool in hand: a finger doesn't write while finger drawing is off, nor near a pencil.
    fileprivate func accepts(_ touch: UITouch) -> Bool {
        if touch.type == .pencil {
            pencilIsDown = true
            lastPencilTime = touch.timestamp
            return true
        }
        guard Self.writes(tool) else { return true }
        if !fingerDrawing { return false }
        return !pencilIsDown && touch.timestamp - lastPencilTime > Self.palmWindow
    }

    fileprivate func touchBegan(_ touch: UITouch) {
        let point = touch.preciseLocation(in: content)
        switch tool {
        case .pen, .highlighter:
            beginStroke(touch)
        case .eraser:
            model.beginErasing()
            lastEraserPoint = point
            model.erase(from: point, to: point, radius: InkEditorModel.eraserRadius / zoom)
        case .select:
            beginSelecting(at: point, screenPoint: touch.location(in: self))
        case .text:
            tapStart = touch.location(in: self)
        case .pan:
            break
        }
    }

    fileprivate func touchMoved(_ touch: UITouch, coalesced: [UITouch]) {
        if touch.type == .pencil { lastPencilTime = touch.timestamp }
        let point = touch.preciseLocation(in: content)
        switch tool {
        case .pen, .highlighter:
            moveStroke(touch, coalesced: coalesced)
        case .eraser:
            if let last = lastEraserPoint {
                model.erase(from: last, to: point, radius: InkEditorModel.eraserRadius / zoom)
            }
            lastEraserPoint = point
        case .select:
            moveSelecting(to: point, screenPoint: touch.location(in: self))
        case .text, .pan:
            break
        }
    }

    fileprivate func touchEnded(_ touch: UITouch, cancelled: Bool) {
        if touch.type == .pencil {
            pencilIsDown = false
            lastPencilTime = touch.timestamp
        }
        let point = touch.preciseLocation(in: content)
        switch tool {
        case .pen, .highlighter:
            endStroke(cancelled: cancelled)
        case .eraser:
            model.endErasing()
            lastEraserPoint = nil
        case .select:
            endSelecting(at: point, screenPoint: touch.location(in: self), cancelled: cancelled)
        case .text:
            if !cancelled, let start = tapStart, hypot(touch.location(in: self).x - start.x, touch.location(in: self).y - start.y) < Self.tapSlop {
                let box = currentScene?.textBoxFrames.first { $0.value.contains(point) }?.key
                onTextTap?(point, box)
            }
            tapStart = nil
        case .pan:
            break
        }
    }

    private func cancelGesture() {
        rawPoints = []
        builder = nil
        snapped = nil
        holdTimer?.invalidate()
        holdTimer = nil
        liveLayer.path = nil
        lassoPoints = []
        lassoLayer.path = nil
        endDragPreview()
        drag = nil
    }

    // MARK: Strokes

    private var rawPoints: [Double] = []
    private var builder: InkStrokeOutline.Builder?
    private var strokeHasRealPressure = false
    private var lastEraserPoint: CGPoint?
    private var holdTimer: Timer?
    private var holdOrigin: CGPoint = .zero
    /// A shape the stroke became by resting at its end: its points, and for a straight line its start and pressure,
    /// as the line's end then follows the touch.
    private var snapped: (points: [Double], line: (fromX: Double, fromY: Double, pressure: Double)?)?

    private func beginStroke(_ touch: UITouch) {
        let style = model.strokeStyle
        strokeHasRealPressure = touch.type == .pencil
        rawPoints = []
        snapped = nil
        builder = InkStrokeOutline.Builder(size: style.size, simulatePressure: !strokeHasRealPressure)
        var color = appearance.text
        if let saved = style.color { color = InkColor.cgColor(InkColor.adapted(saved, isDark: appearance.isDark)) ?? color }
        liveLayer.fillColor = color
        liveLayer.opacity = style.isHighlighter ? Float(InkFormat.highlighterAlpha) : 1
        addPoints([touch])
        watchHold(touch)
    }

    private func moveStroke(_ touch: UITouch, coalesced: [UITouch]) {
        if let line = snapped?.line {
            let point = touch.preciseLocation(in: content)
            let points = InkGeometry.lineToPoints(
                InkGeometry.Line(fromX: line.fromX, fromY: line.fromY, toX: point.x, toY: point.y), pressure: line.pressure
            )
            snapped = (points, line)
            drawSnapped()
            return
        }
        guard snapped == nil else { return }
        addPoints(coalesced.isEmpty ? [touch] : coalesced)
        watchHold(touch)
    }

    private func endStroke(cancelled: Bool) {
        holdTimer?.invalidate()
        holdTimer = nil
        let points = snapped?.points ?? rawPoints
        let isShape = snapped != nil
        let pressure = strokeHasRealPressure
        rawPoints = []
        builder = nil
        snapped = nil
        liveLayer.path = nil
        // A second finger landing means a scroll or a pinch was meant: what was drawn on the way is dropped.
        if !cancelled { model.addStroke(points: points, hasRealPressure: pressure, isShape: isShape) }
    }

    /// Records points no closer than half a screen point to the last, as Trilium does, and redraws the stroke so far.
    private func addPoints(_ touches: [UITouch]) {
        guard var builder else { return }
        let minDistance = 0.5 / Double(zoom)
        for touch in touches {
            let point = touch.preciseLocation(in: content)
            let count = rawPoints.count
            if count >= 3, hypot(Double(point.x) - rawPoints[count - 3], Double(point.y) - rawPoints[count - 2]) < minDistance { continue }
            var pressure = 0.5
            if strokeHasRealPressure, touch.maximumPossibleForce > 0 {
                pressure = Double(min(1, max(0, touch.force / touch.maximumPossibleForce)))
            }
            rawPoints.append(contentsOf: [Double(point.x), Double(point.y), pressure])
            builder.add(x: Double(point.x), y: Double(point.y), pressure: pressure)
        }
        self.builder = builder
        let style = model.strokeStyle
        let thinning = style.isHighlighter ? 0 : Double(style.sensitivity) / 100
        let path = CGMutablePath()
        InkStrokeOutline.add(InkStrokeOutline.outline(of: builder.points, size: style.size, thinning: thinning, simulatePressure: false), to: path)
        liveLayer.path = path
    }

    /// Waits for a hold again once the touch has left the place where the last wait started.
    private func watchHold(_ touch: UITouch) {
        let location = touch.location(in: self)
        if holdTimer != nil, hypot(location.x - holdOrigin.x, location.y - holdOrigin.y) <= Self.holdSlop { return }
        holdOrigin = location
        holdTimer?.invalidate()
        let timer = Timer(timeInterval: Self.holdTime, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.snap() }
        }
        // Also while the run loop tracks touches.
        RunLoop.main.add(timer, forMode: .common)
        holdTimer = timer
    }

    /// Makes a straight line or another shape of the stroke when it was drawn as one (Trilium's hold to shape). The
    /// shape has one width, from the stroke's mean pressure; a line's end then follows the touch.
    private func snap() {
        holdTimer = nil
        guard snapped == nil, builder != nil, rawPoints.count >= 6 else { return }
        let minSize = Double(Self.minShapeSize / zoom)
        let strokePoints = builder?.points ?? []
        let pressure = strokePoints.isEmpty ? 0.5 : strokePoints.reduce(0) { $0 + $1.pressure } / Double(strokePoints.count)
        let line = InkGeometry.recognizeLine(rawPoints, minLength: minSize)
        guard let points = line.map({ InkGeometry.lineToPoints($0, pressure: pressure) })
            ?? InkGeometry.shapeToPoints(rawPoints, minSize: minSize, pressure: pressure) else { return }
        snapped = (points, line.map { ($0.fromX, $0.fromY, pressure) })
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        drawSnapped()
    }

    private func drawSnapped() {
        guard let snapped else { return }
        let style = model.strokeStyle
        let path = CGMutablePath()
        InkStrokeOutline.add(
            InkStrokeOutline.outline(
                points: snapped.points, size: style.size, isHighlighter: style.isHighlighter, simulatePressure: false,
                sensitivity: style.isHighlighter ? nil : style.sensitivity
            ),
            to: path
        )
        liveLayer.path = path
    }

    // MARK: Selecting

    private enum DragKind {
        case move
        case corner(InkGeometry.Corner)
        case textWidth
        case noteSize
    }

    private struct Drag {
        let kind: DragKind
        let start: CGPoint
        let bounds: CGRect
        /// The selection is left out of the drawing and follows the touch as a picture.
        let hidesSelection: Bool
        var transform = InkGeometry.Transform()
        var frame: CGRect
    }

    private var drag: Drag?
    private var lassoPoints: [Double] = []
    private var tapStart: CGPoint?

    private func beginSelecting(at point: CGPoint, screenPoint: CGPoint) {
        tapStart = screenPoint
        if let bounds = model.selectionBounds, let kind = dragKind(at: screenPoint, worldPoint: point, bounds: bounds) {
            drag = Drag(kind: kind, start: point, bounds: bounds, hidesSelection: false, frame: bounds)
            return
        }
        lassoPoints = [Double(point.x), Double(point.y)]
    }

    /// What a touch at `screenPoint` does to the selection: a handle resizes, the inside moves, elsewhere nothing.
    private func dragKind(at screenPoint: CGPoint, worldPoint: CGPoint, bounds: CGRect) -> DragKind? {
        let screen = content.convert(bounds, to: self)
        func near(_ handle: CGPoint) -> Bool { hypot(handle.x - screenPoint.x, handle.y - screenPoint.y) <= Self.handleReach }
        switch model.selection {
        case .objects:
            let corners: [(InkGeometry.Corner, CGPoint)] = [
                (.topLeft, CGPoint(x: screen.minX, y: screen.minY)), (.topRight, CGPoint(x: screen.maxX, y: screen.minY)),
                (.bottomRight, CGPoint(x: screen.maxX, y: screen.maxY)), (.bottomLeft, CGPoint(x: screen.minX, y: screen.maxY)),
            ]
            if let corner = corners.first(where: { near($0.1) }) { return .corner(corner.0) }
        case .textBox:
            if near(CGPoint(x: screen.maxX, y: screen.midY)) { return .textWidth }
        case .noteBox:
            if near(CGPoint(x: screen.maxX, y: screen.maxY)) { return .noteSize }
        case .none:
            return nil
        }
        return bounds.insetBy(dx: -4 / zoom, dy: -4 / zoom).contains(worldPoint) ? .move : nil
    }

    private func moveSelecting(to point: CGPoint, screenPoint: CGPoint) {
        // Strokes and pictures follow the touch as a picture of them, once it moves.
        if let drag, !drag.hidesSelection, case .objects = model.selection,
           let start = tapStart, hypot(screenPoint.x - start.x, screenPoint.y - start.y) >= Self.tapSlop {
            beginDragPreview(bounds: drag.bounds)
        }
        if var drag {
            let dx = Double(point.x - drag.start.x)
            let dy = Double(point.y - drag.start.y)
            switch drag.kind {
            case .move:
                drag.transform = .move(dx, dy)
                drag.frame = drag.bounds.offsetBy(dx: dx, dy: dy)
            case .corner(let corner):
                drag.transform = InkGeometry.resizeTransform(drag.bounds, corner: corner, to: point)
                drag.frame = drag.transform.rect(drag.bounds)
            case .textWidth:
                drag.frame = CGRect(
                    x: drag.bounds.minX, y: drag.bounds.minY,
                    width: max(InkEditorModel.minTextBoxWidth, point.x - drag.bounds.minX), height: drag.bounds.height
                )
            case .noteSize:
                drag.frame = CGRect(
                    x: drag.bounds.minX, y: drag.bounds.minY,
                    width: max(InkEditorModel.minNoteBoxSize.width, point.x - drag.bounds.minX),
                    height: max(InkEditorModel.minNoteBoxSize.height, point.y - drag.bounds.minY)
                )
            }
            self.drag = drag
            if !dragLayer.isHidden { dragLayer.frame = drag.frame }
            updateOverlay()
            return
        }
        guard !lassoPoints.isEmpty else { return }
        lassoPoints += [Double(point.x), Double(point.y)]
        let path = CGMutablePath()
        path.move(to: CGPoint(x: lassoPoints[0], y: lassoPoints[1]))
        var index = 2
        while index + 1 < lassoPoints.count {
            path.addLine(to: CGPoint(x: lassoPoints[index], y: lassoPoints[index + 1]))
            index += 2
        }
        path.closeSubpath()
        lassoLayer.path = path
    }

    private func endSelecting(at point: CGPoint, screenPoint: CGPoint, cancelled: Bool) {
        let isTap = tapStart.map { hypot(screenPoint.x - $0.x, screenPoint.y - $0.y) < Self.tapSlop } ?? false
        tapStart = nil
        if let drag {
            self.drag = nil
            endDragPreview()
            if cancelled || isTap {
                if drag.hidesSelection { sceneChanged(dirty: drag.bounds) }
                // A tap picks what is under it, as anywhere else.
                if isTap, !cancelled { model.select(at: point, radius: InkEditorModel.hitRadius / zoom) }
            } else {
                switch drag.kind {
                case .move, .corner:
                    if case .objects = model.selection {
                        model.transformSelection(drag.transform)
                    } else {
                        model.setBoxFrame(drag.frame)
                    }
                case .textWidth, .noteSize:
                    model.setBoxFrame(drag.frame)
                }
            }
            updateOverlay()
            return
        }
        let lasso = lassoPoints
        lassoPoints = []
        lassoLayer.path = nil
        guard !cancelled else { return }
        if isTap || lasso.count < 6 {
            model.select(at: point, radius: InkEditorModel.hitRadius / zoom)
        } else {
            model.select(inLasso: lasso)
        }
    }

    /// Leaves the selection out of the drawing and shows it as a picture that follows the touch.
    private func beginDragPreview(bounds: CGRect) {
        let ids = model.selectedIds
        let others = Set(model.document.entries.compactMap { InkDocument.id(of: $0) }).subtracting(ids)
        let selectionOnly = model.scene(appearance: appearance, excluding: others)
        let scale = min(zoom * (window?.screen.scale ?? 2), 4096 / max(bounds.width, bounds.height, 1))
        guard let picture = selectionOnly.image(of: bounds, scale: scale, options: InkScene.Options(drawsPaper: false, adaptsColors: true))?.cgImage else { return }
        dragLayer.contents = picture
        dragLayer.frame = bounds
        dragLayer.isHidden = false
        drag = Drag(kind: drag?.kind ?? .move, start: drag?.start ?? .zero, bounds: bounds, hidesSelection: true, frame: bounds)
        sceneChanged(dirty: bounds)
    }

    private func endDragPreview() {
        dragLayer.isHidden = true
        dragLayer.contents = nil
    }

    // MARK: The selection's outline

    private func updateOverlay() {
        guard tool == .select, let bounds = drag?.frame ?? model.selectionBounds else {
            overlay.update(rect: nil, handles: [])
            return
        }
        let screen = content.convert(bounds, to: self)
        let handles: [CGPoint]
        switch model.selection {
        case .objects:
            handles = [
                CGPoint(x: screen.minX, y: screen.minY), CGPoint(x: screen.maxX, y: screen.minY),
                CGPoint(x: screen.maxX, y: screen.maxY), CGPoint(x: screen.minX, y: screen.maxY),
            ]
        case .textBox:
            handles = [CGPoint(x: screen.maxX, y: screen.midY)]
        case .noteBox:
            handles = [CGPoint(x: screen.maxX, y: screen.maxY)]
        case .none:
            handles = []
        }
        overlay.update(rect: screen, handles: handles)
    }

    /// Takes the touches of one finger or a pencil. A second finger is the scroll view's, which then cancels these.
    final class ContentView: UIView {
        fileprivate weak var surface: InkEditorSurface?
        private var tracked: UITouch?

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let surface else { return }
            // A pencil takes over from a finger that was writing: that finger was a palm, and what it drew goes.
            if let pencil = touches.first(where: { $0.type == .pencil }) {
                if let finger = tracked {
                    guard finger.type != .pencil else { return }
                    surface.touchEnded(finger, cancelled: true)
                }
                _ = surface.accepts(pencil)
                tracked = pencil
                surface.touchBegan(pencil)
                return
            }
            guard tracked == nil, let touch = touches.first, surface.accepts(touch) else { return }
            tracked = touch
            surface.touchBegan(touch)
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let touch = tracked, touches.contains(touch) else { return }
            surface?.touchMoved(touch, coalesced: event?.coalescedTouches(for: touch) ?? [])
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let touch = tracked, touches.contains(touch) else { return }
            tracked = nil
            surface?.touchEnded(touch, cancelled: false)
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let touch = tracked, touches.contains(touch) else { return }
            tracked = nil
            surface?.touchEnded(touch, cancelled: true)
        }
    }
}

/// The dashed outline of what is selected, and its handles, drawn over the note at a constant size.
final class SelectionOverlay: UIView {
    private var rect: CGRect?
    private var handles: [CGPoint] = []

    func update(rect: CGRect?, handles: [CGPoint]) {
        guard rect != self.rect || handles != self.handles else { return }
        self.rect = rect
        self.handles = handles
        setNeedsDisplay()
    }

    override func draw(_ dirty: CGRect) {
        guard let rect, let context = UIGraphicsGetCurrentContext() else { return }
        let outline = rect.insetBy(dx: -4, dy: -4)
        context.setStrokeColor(UIColor.tintColor.cgColor)
        context.setLineWidth(1.5)
        context.setLineDash(phase: 0, lengths: [5, 4])
        context.stroke(outline)
        context.setLineDash(phase: 0, lengths: [])
        for handle in handles {
            let circle = CGRect(x: handle.x - 7, y: handle.y - 7, width: 14, height: 14)
            context.setFillColor(UIColor.systemBackground.cgColor)
            context.fillEllipse(in: circle)
            context.setStrokeColor(UIColor.tintColor.cgColor)
            context.setLineWidth(2)
            context.strokeEllipse(in: circle)
        }
    }
}
