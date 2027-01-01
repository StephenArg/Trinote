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
/// around it, not by itself. A pinch or a double tap zooms into it in place; until it is zoomed out again, a finger
/// moves the pages inside that same space, and the note scrolls along behind them.
struct InkPagesView: UIViewRepresentable {
    let scene: InkScene
    /// Changes when the scene's content does, so the view knows to redraw.
    let revision: Int
    /// Another note starts at the width of the screen; the same one keeps its zoom when it is drawn again.
    let noteId: String
    var onHeightChanged: (CGFloat) -> Void
    var onZoomedChanged: (Bool) -> Void = { _ in }

    func makeUIView(context: Context) -> FitWidthView {
        let view = FitWidthView()
        updateUIView(view, context: context)
        return view
    }

    func updateUIView(_ view: FitWidthView, context: Context) {
        view.onHeightChanged = onHeightChanged
        view.onZoomedChanged = onZoomedChanged
        view.show(scene, revision: revision, noteId: noteId)
    }

    final class FitWidthView: UIView, UIScrollViewDelegate {
        /// What a double tap zooms to, as a multiple of the width of the screen, as for pictures.
        static let doubleTapZoom: CGFloat = 2.5

        let scrollView = UIScrollView()
        /// What the scroll view zooms: the pages at the width of the screen.
        private let page = UIView()
        private let tiled = InkTiledView()
        private var world = CGRect.zero
        private var shownRevision: Int?
        private var shownNoteId: String?
        private var laidOutWorld = CGRect.zero
        private var laidOutSize = CGSize.zero
        private var reportedHeight: CGFloat = 0
        private var reportedZoomed = false
        private weak var noteScrollView: UIScrollView?
        private var lastOffsetY: CGFloat = 0
        private var isSharingScroll = false
        var onHeightChanged: ((CGFloat) -> Void)?
        var onZoomedChanged: ((Bool) -> Void)?

        var isZoomed: Bool { scrollView.zoomScale > 1.01 }

        override init(frame: CGRect) {
            super.init(frame: frame)
            clipsToBounds = true
            scrollView.delegate = self
            // Pages pulled smaller than the screen, or past their edge, would only show the note's background.
            scrollView.bounces = false
            scrollView.bouncesZoom = false
            // The note's own scroll view scrolls until this is zoomed.
            scrollView.isScrollEnabled = false
            scrollView.showsVerticalScrollIndicator = false
            scrollView.showsHorizontalScrollIndicator = false
            // With two scroll views that would, a tap on the status bar scrolls neither.
            scrollView.scrollsToTop = false
            scrollView.contentInsetAdjustmentBehavior = .never
            scrollView.backgroundColor = .clear
            addSubview(scrollView)
            scrollView.addSubview(page)
            page.addSubview(tiled)
            let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped))
            doubleTap.numberOfTapsRequired = 2
            scrollView.addGestureRecognizer(doubleTap)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        func show(_ scene: InkScene, revision: Int, noteId: String) {
            if noteId != shownNoteId {
                shownNoteId = noteId
                scrollView.zoomScale = 1
            }
            guard revision != shownRevision else { return }
            shownRevision = revision
            world = scene.worldRect()
            tiled.show(scene)
            setNeedsLayout()
        }

        /// How far the pages zoom in: as far as pictures do, or to twice their real size where a wide canvas is drawn
        /// very small, but not past what the tiles stay sharp at.
        static func maximumZoom(fitScale: CGFloat) -> CGFloat {
            max(2, min(max(6, 2 / fitScale), 8 / fitScale))
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard world.width > 0, bounds.width > 0 else { return }
            let scale = bounds.width / world.width
            let size = CGSize(width: bounds.width, height: (world.height * scale).rounded(.up))
            guard size != laidOutSize || world != laidOutWorld else { return }
            // Laid out unzoomed, then zoomed again by the scroll view, which owns the zoomed view's transform.
            let zoom = size.width == laidOutSize.width ? scrollView.zoomScale : 1
            let offset = scrollView.contentOffset
            scrollView.zoomScale = 1
            scrollView.frame = CGRect(origin: .zero, size: size)
            page.frame = CGRect(origin: .zero, size: size)
            scrollView.contentSize = size
            tiled.transform = .identity
            tiled.bounds = world
            tiled.center = CGPoint(x: size.width / 2, y: size.height / 2)
            tiled.transform = CGAffineTransform(scaleX: scale, y: scale)
            laidOutSize = size
            laidOutWorld = world
            scrollView.maximumZoomScale = Self.maximumZoom(fitScale: scale)
            scrollView.zoomScale = zoom
            scrollView.contentOffset = CGPoint(
                x: min(max(offset.x, 0), scrollView.contentSize.width - size.width),
                y: min(max(offset.y, 0), scrollView.contentSize.height - size.height)
            )
            fitHeight()
            zoomChanged()
        }

        /// The space the pages take: their height at the width of the screen, and while zoomed in as much more as they
        /// fill, up to the height of the screen. A wide canvas is a low strip otherwise, too low to look around in.
        private func fitHeight() {
            let height = Self.shownHeight(of: laidOutSize.height, zoom: scrollView.zoomScale, viewportHeight: viewportHeight)
            if scrollView.frame.height != height { scrollView.frame.size.height = height }
            guard abs(height - reportedHeight) > 0.5 else { return }
            reportedHeight = height
            let report = onHeightChanged
            DispatchQueue.main.async { report?(height) }
        }

        static func shownHeight(of height: CGFloat, zoom: CGFloat, viewportHeight: CGFloat) -> CGFloat {
            max(height, min((height * zoom).rounded(.up), viewportHeight.rounded(.down)))
        }

        /// The height of the note's part of the screen, between its bars.
        private var viewportHeight: CGFloat {
            guard let note = noteScrollView else { return 0 }
            return note.bounds.height - note.adjustedContentInset.top - note.adjustedContentInset.bottom
        }

        // MARK: Zooming

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { page }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            fitHeight()
            zoomChanged()
        }

        private func zoomChanged() {
            let zoomed = isZoomed
            if scrollView.isScrollEnabled != zoomed { scrollView.isScrollEnabled = zoomed }
            guard zoomed != reportedZoomed else { return }
            // Later, because layout runs inside a SwiftUI update, which must not change state itself; and only what it
            // is by then, because laying out a zoomed note takes the zoom away for a moment.
            DispatchQueue.main.async { [weak self] in
                guard let self, isZoomed != reportedZoomed else { return }
                reportedZoomed = isZoomed
                onZoomedChanged?(isZoomed)
            }
        }

        // MARK: Scrolling along

        override func didMoveToWindow() {
            super.didMoveToWindow()
            var ancestor = superview
            while let view = ancestor, !(view is UIScrollView) { ancestor = view.superview }
            noteScrollView = ancestor as? UIScrollView
        }

        /// Moves the note's own scroll view along with the zoomed pages, without what is on screen moving any further:
        /// one goes on by as much as the other goes back. The pages then end where the note does, and zooming out stays
        /// at the page being read.
        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard !isSharingScroll else { return }
            let moved = scrollView.contentOffset.y - lastOffsetY
            lastOffsetY = scrollView.contentOffset.y
            guard moved != 0, isZoomed, !scrollView.isZooming, scrollView.isDragging || scrollView.isDecelerating,
                  let note = noteScrollView else { return }
            let step = Self.noteScroll(
                moved: moved,
                offset: scrollView.contentOffset.y,
                visibleTop: note.contentOffset.y + note.adjustedContentInset.top - convert(CGPoint.zero, to: note).y,
                height: scrollView.frame.height,
                zoomedHeight: scrollView.contentSize.height,
                viewportHeight: viewportHeight
            )
            guard step != 0 else { return }
            isSharingScroll = true
            note.contentOffset.y += step
            scrollView.contentOffset.y -= step
            lastOffsetY = scrollView.contentOffset.y
            isSharingScroll = false
        }

        /// How much of what a finger just `moved` the zoomed pages by the note takes over. `offset` is how far the pages
        /// are scrolled, and `visibleTop` how far the note is into them: negative while its title still shows, which
        /// then goes off with the finger. The note never moves against the finger, nor faster than it.
        static func noteScroll(
            moved: CGFloat, offset: CGFloat, visibleTop: CGFloat,
            height: CGFloat, zoomedHeight: CGFloat, viewportHeight: CGFloat
        ) -> CGFloat {
            let position = offset + visibleTop
            let share = max(0, height - viewportHeight) / max(1, zoomedHeight - viewportHeight)
            let behind = (position > 0 ? position * share : position) - visibleTop
            return moved > 0 ? min(max(behind, 0), moved) : max(min(behind, 0), moved)
        }

        @objc private func doubleTapped(_ gesture: UITapGestureRecognizer) {
            toggleZoom(at: gesture.location(in: page), animated: true)
        }

        /// Zooms in around `point` (in the unzoomed pages), or all the way out.
        func toggleZoom(at point: CGPoint, animated: Bool) {
            guard !isZoomed else {
                scrollView.setZoomScale(1, animated: animated)
                return
            }
            let zoom = min(Self.doubleTapZoom, scrollView.maximumZoomScale)
            // The point stays where the finger is: this part of the pages then fills the space they have.
            let size = CGSize(width: laidOutSize.width / zoom, height: laidOutSize.height / zoom)
            scrollView.zoom(
                to: CGRect(origin: CGPoint(x: point.x - point.x / zoom, y: point.y - point.y / zoom), size: size),
                animated: animated
            )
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
    /// How far below the selection the handle that turns it is, in screen points.
    private static let turnHandleDistance: CGFloat = 32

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
        dragLayer.actions = ["position": NSNull(), "bounds": NSNull(), "contents": NSNull(), "hidden": NSNull(), "transform": NSNull()]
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
        if model.twoFingerUndo { model.undo() }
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
                onTextTap?(point, model.textBox(at: point)?.id)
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
    private var strokeStart: CGPoint?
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
        strokeStart = touch.preciseLocation(in: content)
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
        var points = snapped?.points ?? rawPoints
        let isShape = snapped != nil
        let pressure = strokeHasRealPressure
        if !cancelled, !isShape, pressure {
            if points.isEmpty, let start = strokeStart {
                // A touch too light to have a pressure is still a dot.
                points = [Double(start.x), Double(start.y), 0.3]
            } else {
                points = InkStrokeOutline.trimmingLiftOff(points)
            }
        }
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
                // The pen as it comes down or lifts, which draws nothing in Trilium either.
                if pressure == 0 { continue }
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

    private enum DragKind: Equatable {
        case move
        case corner(InkGeometry.Corner)
        case turn
        /// The handle of a text box or note box selected on its own.
        case boxSize
    }

    private struct Drag {
        let kind: DragKind
        let start: CGPoint
        let bounds: CGRect
        /// The selection is left out of the drawing and follows the touch as a picture.
        var hidesSelection = false
        var transform = InkGeometry.Transform()
        /// The size a box is dragged to.
        var boxSize: CGSize?
        /// The turn stopped at an eighth of a turn.
        var isSnapped = false
    }

    private var drag: Drag?
    private var lassoPoints: [Double] = []
    private var tapStart: CGPoint?

    private func beginSelecting(at point: CGPoint, screenPoint: CGPoint) {
        tapStart = screenPoint
        if let bounds = model.selectionBounds, let kind = dragKind(at: screenPoint, worldPoint: point, bounds: bounds) {
            drag = Drag(kind: kind, start: point, bounds: bounds)
            return
        }
        lassoPoints = [Double(point.x), Double(point.y)]
    }

    /// The handles of what is selected and where they are on screen: a corner each to resize it, one below to turn it,
    /// and for a text box or note box selected on its own one to give it another size, where the box ends as it is
    /// turned. A note box has only that one instead of the corners, as in Trilium.
    private func selectionHandles(bounds: CGRect) -> [(kind: DragKind, point: CGPoint)] {
        let screen = content.convert(bounds, to: self)
        var handles: [(kind: DragKind, point: CGPoint)] = []
        var hasCorners = true
        switch model.soleBox {
        case .text(let text):
            let shape = model.textBoxShape(text)
            let end = CGPoint(x: shape.rect.maxX, y: shape.rect.midY).applying(shape.transform)
            handles.append((.boxSize, content.convert(end, to: self)))
        case .note(let note):
            hasCorners = false
            let end = CGPoint(x: note.rect.maxX, y: note.rect.maxY).applying(note.shape.transform)
            handles.append((.boxSize, content.convert(end, to: self)))
        default:
            break
        }
        if hasCorners {
            handles += [
                (.corner(.topLeft), CGPoint(x: screen.minX, y: screen.minY)), (.corner(.topRight), CGPoint(x: screen.maxX, y: screen.minY)),
                (.corner(.bottomRight), CGPoint(x: screen.maxX, y: screen.maxY)), (.corner(.bottomLeft), CGPoint(x: screen.minX, y: screen.maxY)),
            ]
        }
        if model.canTurnSelection { handles.append((.turn, turnHandle(below: screen))) }
        return handles
    }

    /// Where the handle that turns the selection is: below it, or at the bottom of the view for a selection that goes on
    /// past it.
    private func turnHandle(below screen: CGRect) -> CGPoint {
        let lowest = max(screen.minY + Self.turnHandleDistance, self.bounds.maxY - Self.turnHandleDistance)
        return CGPoint(x: screen.midX, y: min(screen.maxY + Self.turnHandleDistance, lowest))
    }

    /// What a touch at `screenPoint` does to the selection: the nearest handle in reach, else the inside moves it, and
    /// elsewhere nothing.
    private func dragKind(at screenPoint: CGPoint, worldPoint: CGPoint, bounds: CGRect) -> DragKind? {
        let reached = selectionHandles(bounds: bounds)
            .map { (kind: $0.kind, distance: hypot($0.point.x - screenPoint.x, $0.point.y - screenPoint.y)) }
            .filter { $0.distance <= Self.handleReach }
            .min { $0.distance < $1.distance }
        if let reached { return reached.kind }
        return bounds.insetBy(dx: -4 / zoom, dy: -4 / zoom).contains(worldPoint) ? .move : nil
    }

    private func moveSelecting(to point: CGPoint, screenPoint: CGPoint) {
        // The selection follows the touch as a picture of itself, once it moves.
        if let drag, !drag.hidesSelection, drag.kind != .boxSize,
           let start = tapStart, hypot(screenPoint.x - start.x, screenPoint.y - start.y) >= Self.tapSlop {
            beginDragPreview(bounds: drag.bounds)
        }
        if var drag {
            let dx = Double(point.x - drag.start.x)
            let dy = Double(point.y - drag.start.y)
            switch drag.kind {
            case .move:
                drag.transform = .move(dx, dy)
            case .corner(let corner):
                drag.transform = InkGeometry.resizeTransform(drag.bounds, corner: corner, to: point)
            case .turn:
                let turned = InkGeometry.rotateTransform(drag.bounds, from: drag.start, to: point, base: model.selectionRotation)
                if turned.isSnapped, !drag.isSnapped { UISelectionFeedbackGenerator().selectionChanged() }
                drag.transform = turned.transform
                drag.isSnapped = turned.isSnapped
            case .boxSize:
                drag.boxSize = model.soleBoxSize(draggedBy: dx, dy)
            }
            self.drag = drag
            placeDragLayer(drag)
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
            // A drag that came back to where it began moved the selection too: it has to be drawn again.
            if drag.hidesSelection, cancelled || drag.transform.isIdentity { sceneChanged(dirty: drag.bounds) }
            if !cancelled {
                if isTap, !drag.hidesSelection {
                    // A tap picks what is under it, as anywhere else.
                    model.select(at: point, radius: InkEditorModel.hitRadius / zoom)
                } else if drag.kind == .boxSize {
                    if let size = drag.boxSize { model.resizeSoleBox(to: size) }
                } else {
                    model.transformSelection(drag.transform)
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
        dragLayer.setAffineTransform(.identity)
        dragLayer.frame = bounds
        dragLayer.isHidden = false
        drag?.hidesSelection = true
        sceneChanged(dirty: bounds)
    }

    private func placeDragLayer(_ drag: Drag) {
        guard !dragLayer.isHidden else { return }
        dragLayer.position = drag.transform.point(CGPoint(x: drag.bounds.midX, y: drag.bounds.midY))
        dragLayer.setAffineTransform(CGAffineTransform(rotationAngle: drag.transform.rotation * .pi / 180).scaledBy(x: drag.transform.scale, y: drag.transform.scale))
    }

    private func endDragPreview() {
        dragLayer.isHidden = true
        dragLayer.contents = nil
    }

    // MARK: The selection's outline

    private func updateOverlay() {
        guard tool == .select, let bounds = drag?.bounds ?? model.selectionBounds else {
            overlay.update(corners: [], handles: [], turnHandle: nil)
            return
        }
        if let drag {
            // The outline follows the touch without its handles, which a finger covers anyway.
            var corners = drag.transform.corners(drag.bounds)
            if drag.kind == .boxSize, let size = drag.boxSize {
                switch model.soleBox {
                case .text(var text):
                    text.width = size.width
                    corners = text.shape(height: size.height).corners
                case .note(var note):
                    note.rect.size = size
                    corners = note.shape.corners
                default:
                    break
                }
            }
            overlay.update(corners: corners.map { content.convert($0, to: self) }, handles: [], turnHandle: nil)
            return
        }
        let screen = content.convert(bounds, to: self)
        let handles = selectionHandles(bounds: bounds)
        overlay.update(
            corners: [
                CGPoint(x: screen.minX, y: screen.minY), CGPoint(x: screen.maxX, y: screen.minY),
                CGPoint(x: screen.maxX, y: screen.maxY), CGPoint(x: screen.minX, y: screen.maxY),
            ],
            handles: handles.filter { $0.kind != .turn }.map(\.point),
            turnHandle: handles.first { $0.kind == .turn }?.point
        )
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
    /// The outline's corners from the top left clockwise, turned with what is being turned; none for no selection.
    private var corners: [CGPoint] = []
    private var handles: [CGPoint] = []
    private var turnHandle: CGPoint?

    private static let turnSymbol = UIImage(
        systemName: "arrow.trianglehead.2.clockwise.rotate.90", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
    ) ?? UIImage(systemName: "arrow.clockwise", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold))

    func update(corners: [CGPoint], handles: [CGPoint], turnHandle: CGPoint?) {
        guard corners != self.corners || handles != self.handles || turnHandle != self.turnHandle else { return }
        self.corners = corners
        self.handles = handles
        self.turnHandle = turnHandle
        setNeedsDisplay()
    }

    /// `corners` moved `distance` outwards along both sides.
    static func outset(_ corners: [CGPoint], by distance: CGFloat) -> [CGPoint] {
        guard corners.count == 4 else { return corners }
        func unit(_ from: CGPoint, _ to: CGPoint) -> CGPoint {
            let length = hypot(to.x - from.x, to.y - from.y)
            return length > 0 ? CGPoint(x: (to.x - from.x) / length * distance, y: (to.y - from.y) / length * distance) : .zero
        }
        let across = unit(corners[0], corners[1])
        let down = unit(corners[0], corners[3])
        let signs: [(CGFloat, CGFloat)] = [(-1, -1), (1, -1), (1, 1), (-1, 1)]
        return zip(corners, signs).map { corner, sign in
            CGPoint(x: corner.x + sign.0 * across.x + sign.1 * down.x, y: corner.y + sign.0 * across.y + sign.1 * down.y)
        }
    }

    override func draw(_ dirty: CGRect) {
        guard corners.count == 4, let context = UIGraphicsGetCurrentContext() else { return }
        let outline = Self.outset(corners, by: 4)
        context.setStrokeColor(UIColor.tintColor.cgColor)
        context.setLineWidth(1.5)
        context.setLineDash(phase: 0, lengths: [5, 4])
        context.addLines(between: outline)
        context.closePath()
        context.strokePath()
        context.setLineDash(phase: 0, lengths: [])
        for handle in handles { drawHandle(at: handle, radius: 7, in: context) }
        if let turnHandle {
            drawHandle(at: turnHandle, radius: 11, in: context)
            if let symbol = Self.turnSymbol?.withTintColor(.tintColor, renderingMode: .alwaysOriginal) {
                symbol.draw(at: CGPoint(x: turnHandle.x - symbol.size.width / 2, y: turnHandle.y - symbol.size.height / 2))
            }
        }
    }

    private func drawHandle(at point: CGPoint, radius: CGFloat, in context: CGContext) {
        let circle = CGRect(x: point.x - radius, y: point.y - radius, width: 2 * radius, height: 2 * radius)
        context.setFillColor(UIColor.systemBackground.cgColor)
        context.fillEllipse(in: circle)
        context.setStrokeColor(UIColor.tintColor.cgColor)
        context.setLineWidth(2)
        context.strokeEllipse(in: circle)
    }
}
