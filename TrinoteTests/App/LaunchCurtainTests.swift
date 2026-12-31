import AVFoundation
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

    /// 0.8 seconds, silent, and in the shape the cover expects.
    func testBundledVideo() async throws {
        let asset = AVURLAsset(url: try XCTUnwrap(LaunchCurtain.videoURL))
        let duration = try await asset.load(.duration)
        XCTAssertEqual(duration.seconds, 0.8, accuracy: 0.05)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertTrue(audio.isEmpty)
        let video = try await asset.loadTracks(withMediaType: .video)
        let size = try await XCTUnwrap(video.first).load(.naturalSize)
        XCTAssertEqual(size, CGSize(width: 1200, height: 1600))
    }

    /// The default audio session would stop another app's music, even for a muted video without a sound track.
    func testVideoLetsOtherAppsAudioKeepPlaying() throws {
        let session = AVAudioSession.sharedInstance()
        let (category, mode, options) = (session.category, session.mode, session.categoryOptions)
        defer { try? session.setCategory(category, mode: mode, options: options) }
        try session.setCategory(.soloAmbient)

        let view = LaunchVideoUIView(url: try XCTUnwrap(LaunchCurtain.videoURL))
        defer { view.tearDown() }
        XCTAssertEqual(session.category, .ambient)
        XCTAssertTrue(session.categoryOptions.contains(.mixWithOthers))
    }

    /// The finished logo pulses for a while before the loader replaces it, so a normal launch never changes screens.
    func testTheFinishedLogoStaysForAWhile() async {
        let curtain = LaunchCurtain(phase: .video)
        curtain.expect(.note("a"))
        curtain.videoDidEnd()
        await wait(700)
        XCTAssertEqual(curtain.phase, .video)
        curtain.noteShown("a")
        XCTAssertEqual(curtain.phase, .lifted)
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
