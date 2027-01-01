import UIKit
import XCTest
@testable import Trinote

/// Zooming a handwriting note in the reading view.
@MainActor
final class InkPagesViewTests: XCTestCase {
    private var reportedZoomed: [Bool] = []
    private var reportedHeights: [CGFloat] = []

    override func setUp() async throws {
        reportedZoomed = []
        reportedHeights = []
    }

    private func scene(strokeAtY y: Int = 1000) -> InkScene {
        let json = ##"{"version":2,"paper":"ruled","layout":"pages","objects":[{"id":"a","w":4,"p":[1000,\##(y),128,1000,0,0,1000,0,0]}]}"##
        return InkScene(document: InkDocument(content: json), assets: InkAssetStore(), appearance: InkAppearance(isDark: false))
    }

    private func view(_ scene: InkScene, width: CGFloat = 390) -> InkPagesView.FitWidthView {
        let view = InkPagesView.FitWidthView(frame: CGRect(x: 0, y: 0, width: width, height: 480))
        view.onZoomedChanged = { [weak self] in self?.reportedZoomed.append($0) }
        view.onHeightChanged = { [weak self] in self?.reportedHeights.append($0) }
        view.show(scene, revision: 1, noteId: "note1")
        view.layoutIfNeeded()
        return view
    }

    /// Reports come a moment later, outside the layout pass.
    private func reports() async {
        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
    }

    func testUnzoomedPagesFillTheWidthAndLeaveScrollingToTheNote() async throws {
        let scene = scene()
        let view = view(scene)
        await reports()
        let world = scene.worldRect()
        let height = (world.height * 390 / world.width).rounded(.up)
        XCTAssertEqual(reportedHeights, [height])
        XCTAssertEqual(view.scrollView.frame, CGRect(x: 0, y: 0, width: 390, height: height))
        XCTAssertEqual(view.scrollView.contentSize, view.scrollView.frame.size)
        XCTAssertEqual(view.scrollView.minimumZoomScale, 1)
        XCTAssertFalse(view.scrollView.isScrollEnabled)
        XCTAssertFalse(view.scrollView.scrollsToTop)
        XCTAssertEqual(reportedZoomed, [])
    }

    func testHowFarItZooms() {
        XCTAssertEqual(InkPagesView.FitWidthView.maximumZoom(fitScale: 0.5), 6, "a page on an iPhone")
        XCTAssertEqual(InkPagesView.FitWidthView.maximumZoom(fitScale: 0.05), 40, "a wide canvas, to twice its real size")
        XCTAssertEqual(InkPagesView.FitWidthView.maximumZoom(fitScale: 2), 4, "a narrow one, to where tiles are still sharp")
        XCTAssertEqual(InkPagesView.FitWidthView.maximumZoom(fitScale: 10), 2)
    }

    func testALowCanvasGetsMoreRoomWhileZoomed() async {
        typealias View = InkPagesView.FitWidthView
        XCTAssertEqual(View.shownHeight(of: 60, zoom: 1, viewportHeight: 640), 60)
        XCTAssertEqual(View.shownHeight(of: 60, zoom: 5, viewportHeight: 640), 300)
        XCTAssertEqual(View.shownHeight(of: 60, zoom: 30, viewportHeight: 640.4), 640, "no higher than the screen")
        XCTAssertEqual(View.shownHeight(of: 2000, zoom: 3, viewportHeight: 640), 2000, "a long note keeps its own height")

        let wide = ##"{"version":2,"layout":"infinite","objects":[{"id":"a","w":4,"p":[0,0,128,60000,8000,0]}]}"##
        let view = view(InkScene(document: InkDocument(content: wide), assets: InkAssetStore(), appearance: InkAppearance(isDark: false)))
        let note = UIScrollView(frame: CGRect(x: 0, y: 0, width: 390, height: 640))
        let window = UIWindow(frame: note.frame)
        window.addSubview(note)
        note.addSubview(view)
        await reports()
        let low = view.scrollView.frame.height
        XCTAssertLessThan(low, 100)
        view.scrollView.zoomScale = 4
        await reports()
        XCTAssertEqual(view.scrollView.frame.height, low * 4, accuracy: 1)
        view.scrollView.zoomScale = 1
        await reports()
        XCTAssertEqual(reportedHeights, [low, (low * 4).rounded(.up), low])
    }

    func testADoubleTapZoomsInWhereItIsAndOutAgain() async {
        let view = view(scene())
        view.toggleZoom(at: CGPoint(x: 100, y: 200), animated: false)
        await reports()
        XCTAssertEqual(view.scrollView.zoomScale, 2.5, accuracy: 0.001)
        XCTAssertEqual(view.scrollView.contentOffset.x, 150, accuracy: 0.5, "the point tapped stays under the finger")
        XCTAssertEqual(view.scrollView.contentOffset.y, 300, accuracy: 0.5)
        XCTAssertTrue(view.scrollView.isScrollEnabled, "a finger moves the pages now")
        XCTAssertEqual(reportedZoomed, [true])

        view.toggleZoom(at: .zero, animated: false)
        await reports()
        XCTAssertEqual(view.scrollView.zoomScale, 1)
        XCTAssertEqual(view.scrollView.contentOffset, .zero)
        XCTAssertFalse(view.scrollView.isScrollEnabled)
        XCTAssertEqual(reportedZoomed, [true, false])
    }

    /// Swipes over a note of `height` points with a title above it, zoomed three times, on a screen of 700.
    private func swipe(_ steps: [CGFloat], offset: inout CGFloat, visibleTop: inout CGFloat, height: CGFloat) {
        for moved in steps {
            let from = offset
            offset = min(max(offset + moved, 0), height * 2)
            guard offset != from else { continue }
            let before = offset + visibleTop
            let step = InkPagesView.FitWidthView.noteScroll(
                moved: offset - from, offset: offset, visibleTop: visibleTop,
                height: height, zoomedHeight: height * 3, viewportHeight: 700
            )
            offset -= step
            visibleTop += step
            XCTAssertEqual(offset + visibleTop, before, accuracy: 0.001, "nothing on screen moves twice")
            XCTAssertGreaterThanOrEqual(offset, 0)
        }
    }

    func testTheNoteScrollsAlongWithTheZoomedPages() {
        var offset: CGFloat = 400, visibleTop: CGFloat = -120
        swipe([50], offset: &offset, visibleTop: &visibleTop, height: 6000)
        XCTAssertEqual(visibleTop, -70, "the title goes off with the finger")
        XCTAssertEqual(offset, 400)

        swipe(Array(repeating: 30, count: 200), offset: &offset, visibleTop: &visibleTop, height: 6000)
        XCTAssertEqual(visibleTop, (offset + visibleTop) * 5300 / 17300, accuracy: 1, "zoomed out, it is at the same page")

        swipe(Array(repeating: 30, count: 600), offset: &offset, visibleTop: &visibleTop, height: 6000)
        XCTAssertEqual(visibleTop, 5300, accuracy: 1, "both end at the note's end")
        XCTAssertEqual(offset, 12000, accuracy: 1)

        swipe(Array(repeating: -30, count: 700), offset: &offset, visibleTop: &visibleTop, height: 6000)
        XCTAssertEqual(visibleTop, 0, accuracy: 1, "and at its beginning")
        XCTAssertEqual(offset, 0, accuracy: 1)
    }

    func testAShortNoteDoesNotScrollBehindItsZoomedPages() {
        var offset: CGFloat = 0, visibleTop: CGFloat = 0
        swipe(Array(repeating: 30, count: 50), offset: &offset, visibleTop: &visibleTop, height: 500)
        XCTAssertEqual(visibleTop, 0)
        XCTAssertEqual(offset, 1000)
    }

    func testTheZoomStaysWhenTheNoteIsDrawnAgain() async {
        let view = view(scene())
        view.toggleZoom(at: CGPoint(x: 100, y: 200), animated: false)
        // Written on: a page more.
        view.show(scene(strokeAtY: 20000), revision: 2, noteId: "note1")
        view.layoutIfNeeded()
        await reports()
        XCTAssertEqual(reportedHeights.count, 2)
        XCTAssertGreaterThan(reportedHeights.last ?? 0, reportedHeights.first ?? 0)
        XCTAssertEqual(view.scrollView.zoomScale, 2.5, accuracy: 0.001)
        XCTAssertEqual(view.scrollView.contentOffset.x, 150, accuracy: 0.5)
        XCTAssertEqual(view.scrollView.contentOffset.y, 300, accuracy: 0.5)
        XCTAssertEqual(view.scrollView.contentSize.height, (reportedHeights.last ?? 0) * 2.5, accuracy: 1)
        XCTAssertEqual(reportedZoomed, [true])
    }

    func testANewWidthOrAnotherNoteStartsUnzoomed() async {
        let view = view(scene())
        view.toggleZoom(at: CGPoint(x: 100, y: 200), animated: false)
        await reports()
        view.frame.size.width = 800
        view.layoutIfNeeded()
        await reports()
        XCTAssertEqual(reportedZoomed, [true, false])
        XCTAssertEqual(view.scrollView.zoomScale, 1)
        XCTAssertEqual(view.scrollView.contentSize.width, 800, accuracy: 0.5)
        XCTAssertFalse(view.scrollView.isScrollEnabled)

        view.toggleZoom(at: CGPoint(x: 100, y: 200), animated: false)
        await reports()
        view.show(scene(), revision: 2, noteId: "note2")
        view.layoutIfNeeded()
        await reports()
        XCTAssertEqual(view.scrollView.zoomScale, 1)
        XCTAssertEqual(view.scrollView.contentOffset, .zero)
        XCTAssertEqual(reportedZoomed, [true, false, true, false])
    }
}
