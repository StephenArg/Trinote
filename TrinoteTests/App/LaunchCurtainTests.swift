import XCTest
@testable import Trinote

/// The launch cover's rules: video, then the loader until the screen underneath is drawn, never stuck.
@MainActor
final class LaunchCurtainTests: XCTestCase {
    private func makeCurtain(_ phase: LaunchCurtain.Phase, cap: Duration = .seconds(30)) -> LaunchCurtain {
        LaunchCurtain(phase: phase, holdAfterVideo: .milliseconds(60), loaderCap: cap)
    }

    private func wait(_ milliseconds: Int) async {
        try? await Task.sleep(for: .milliseconds(milliseconds))
    }

    func testInitialPhase() {
        XCTAssertEqual(LaunchCurtain.initialPhase(isTestHost: false, animationEnabled: true, reduceMotion: false, videoAvailable: true), .video)
        XCTAssertEqual(LaunchCurtain.initialPhase(isTestHost: false, animationEnabled: false, reduceMotion: false, videoAvailable: true), .loader)
        XCTAssertEqual(LaunchCurtain.initialPhase(isTestHost: false, animationEnabled: true, reduceMotion: true, videoAvailable: true), .loader)
        XCTAssertEqual(LaunchCurtain.initialPhase(isTestHost: false, animationEnabled: true, reduceMotion: false, videoAvailable: false), .loader)
        XCTAssertEqual(LaunchCurtain.initialPhase(isTestHost: true, animationEnabled: true, reduceMotion: false, videoAvailable: true), .lifted)
    }

    func testBundledVideoIsPresent() {
        XCTAssertNotNil(LaunchCurtain.videoURL)
    }

    func testVideoPlaysToTheEndEvenWhenTheAppIsReady() {
        let curtain = makeCurtain(.video)
        curtain.expect(.screen)
        XCTAssertEqual(curtain.phase, .video)
        curtain.videoDidEnd()
        XCTAssertEqual(curtain.phase, .lifted)
    }

    func testVideoEndingBeforeTheNoteHoldsThenShowsTheLoader() async {
        let curtain = makeCurtain(.video)
        curtain.expect(.note("a"))
        curtain.videoDidEnd()
        XCTAssertEqual(curtain.phase, .video, "the last frame holds for a moment")
        await wait(200)
        XCTAssertEqual(curtain.phase, .loader)
        curtain.noteShown("a")
        XCTAssertEqual(curtain.phase, .lifted)
    }

    func testNoteReadyDuringTheHoldLiftsWithoutTheLoader() async {
        let curtain = makeCurtain(.video)
        curtain.expect(.note("a"))
        curtain.videoDidEnd()
        curtain.noteShown("a")
        XCTAssertEqual(curtain.phase, .lifted)
        await wait(200)
        XCTAssertEqual(curtain.phase, .lifted)
    }

    func testOnlyTheExpectedNoteCounts() {
        let curtain = makeCurtain(.loader)
        curtain.expect(.note("a"))
        curtain.noteShown("b")
        XCTAssertEqual(curtain.phase, .loader)
        curtain.noteShown("a")
        XCTAssertEqual(curtain.phase, .lifted)
    }

    func testAnyNoteCountsForAnOutsideOpen() {
        let curtain = makeCurtain(.loader)
        curtain.expect(.anyNote)
        XCTAssertEqual(curtain.phase, .loader)
        curtain.noteShown("x")
        XCTAssertEqual(curtain.phase, .lifted)
    }

    func testTreeShownBeforeOrAfterTheDestination() {
        let after = makeCurtain(.loader)
        after.expect(.tree)
        XCTAssertEqual(after.phase, .loader)
        after.treeShown()
        XCTAssertEqual(after.phase, .lifted)

        let before = makeCurtain(.loader)
        before.treeShown()
        XCTAssertEqual(before.phase, .loader, "no destination yet")
        before.expect(.tree)
        XCTAssertEqual(before.phase, .lifted)
    }

    func testTreeShownDoesNotLiftWhileANoteIsExpected() {
        let curtain = makeCurtain(.loader)
        curtain.expect(.note("a"))
        curtain.treeShown()
        XCTAssertEqual(curtain.phase, .loader)
    }

    func testTapSkipsTheVideo() {
        let curtain = makeCurtain(.video)
        curtain.expect(.screen)
        curtain.skipVideo()
        XCTAssertEqual(curtain.phase, .lifted)
    }

    func testFailedVideoGoesStraightToTheLoader() {
        let curtain = makeCurtain(.video)
        curtain.videoFailed()
        XCTAssertEqual(curtain.phase, .loader)
    }

    func testLoaderLiftsByItsTimeLimit() async {
        let curtain = makeCurtain(.loader, cap: .milliseconds(80))
        curtain.expect(.note("never"))
        await wait(300)
        XCTAssertEqual(curtain.phase, .lifted)
    }

    func testTimeLimitStartsWithTheLoaderNotTheVideo() async {
        let curtain = makeCurtain(.video, cap: .milliseconds(80))
        await wait(300)
        XCTAssertEqual(curtain.phase, .video, "the video isn't cut short")
    }

    func testExpectIfUnsetKeepsTheFirstDestination() {
        let curtain = makeCurtain(.loader)
        curtain.expect(.note("a"))
        curtain.expectIfUnset(.tree)
        curtain.treeShown()
        XCTAssertEqual(curtain.phase, .loader)
        XCTAssertEqual(curtain.destination, .note("a"))
    }

    func testSignalsAfterLiftingAreIgnored() {
        let curtain = makeCurtain(.loader)
        curtain.expect(.screen)
        XCTAssertEqual(curtain.phase, .lifted)
        curtain.expect(.note("a"))
        curtain.videoFailed()
        XCTAssertEqual(curtain.phase, .lifted)
        XCTAssertEqual(curtain.destination, .screen)
    }
}
