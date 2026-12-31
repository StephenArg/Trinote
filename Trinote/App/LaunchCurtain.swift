import AVFoundation
import SwiftUI
import UIKit

/// Where a cold launch lands, so the launch cover knows what it is waiting for.
enum LaunchDestination: Equatable {
    /// A screen that is ready as soon as it shows: sign-in, the database error.
    case screen
    /// The notes tree, once it shows its list (or its error) rather than "Loading note tree…".
    case tree
    /// The last open tab's note, once its content is drawn.
    case note(String)
    /// Whichever note opens first: a widget, Shortcut or link asked for one.
    case anyNote
}

/// The cover over the window at cold start: the launch video (Settings → Appearance → Launch Animation), whose
/// finished logo pulses while the app gets ready, then the app icon's loader if that takes long; lifted once the
/// screen the launch lands on is drawn. The tree, the push to the last open tab and the note's first layout all happen
/// underneath it.
@Observable
@MainActor
final class LaunchCurtain {
    enum Phase: Equatable {
        case video
        case loader
        case lifted
    }

    /// Settings → Appearance → Launch Animation, on by default.
    static let enabledKey = "launchAnimationEnabled"
    static let shared = LaunchCurtain()

    /// The bundled video (silent: its audio track was removed when it was added).
    static var videoURL: URL? { Bundle.main.url(forResource: "LaunchAnimation", withExtension: "mp4") }

    private(set) var phase: Phase
    private(set) var destination: LaunchDestination?
    /// The video ended or was skipped.
    private(set) var videoFinished = false
    private(set) var treeIsShown = false
    private(set) var shownNoteIds: Set<String> = []

    /// After the video, how long the finished logo pulses before the loader takes over. The video lasts 0.8 seconds, so
    /// most launches end here, without a change of screen in between.
    @ObservationIgnored private let holdAfterVideo: Duration
    /// The longest the loader stays before the cover lifts anyway, so a missed signal never traps anyone.
    @ObservationIgnored private let loaderCap: Duration
    @ObservationIgnored private var holdTask: Task<Void, Never>?
    @ObservationIgnored private var capTask: Task<Void, Never>?
    @ObservationIgnored private let startedAt = ContinuousClock.now

    init(phase: Phase, holdAfterVideo: Duration = .milliseconds(2500), loaderCap: Duration = .seconds(6)) {
        self.phase = phase
        self.holdAfterVideo = holdAfterVideo
        self.loaderCap = loaderCap
        if phase == .loader { startCap() }
    }

    private convenience init() {
        self.init(phase: Self.initialPhase(
            isTestHost: ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil,
            animationEnabled: UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true,
            reduceMotion: UIAccessibility.isReduceMotionEnabled,
            videoAvailable: Self.videoURL != nil
        ))
    }

    /// The video when it's on, motion isn't reduced and the file is there; the loader otherwise. Never as the unit
    /// tests' host.
    static func initialPhase(isTestHost: Bool, animationEnabled: Bool, reduceMotion: Bool, videoAvailable: Bool) -> Phase {
        if isTestHost { return .lifted }
        return animationEnabled && !reduceMotion && videoAvailable ? .video : .loader
    }

    var isUp: Bool { phase != .lifted }

    var isDestinationReady: Bool {
        switch destination {
        case nil: false
        case .screen: true
        case .tree: treeIsShown
        case .note(let noteId): shownNoteIds.contains(noteId)
        case .anyNote: !shownNoteIds.isEmpty
        }
    }

    // MARK: Signals from the screens underneath

    /// The screen the launch lands on. A later, more specific signal replaces an earlier one while the cover is up.
    func expect(_ destination: LaunchDestination) {
        guard isUp else { return }
        self.destination = destination
        evaluate()
    }

    /// For a launch no other signal described.
    func expectIfUnset(_ destination: LaunchDestination) {
        guard self.destination == nil else { return }
        expect(destination)
    }

    func treeShown() {
        guard isUp, !treeIsShown else { return }
        treeIsShown = true
        evaluate()
    }

    func noteShown(_ noteId: String) {
        guard isUp, !shownNoteIds.contains(noteId) else { return }
        shownNoteIds.insert(noteId)
        evaluate()
    }

    // MARK: The video

    func videoDidEnd() {
        guard phase == .video, !videoFinished else { return }
        videoFinished = true
        if isDestinationReady {
            lift()
            return
        }
        let hold = holdAfterVideo
        holdTask = Task { [weak self] in
            try? await Task.sleep(for: hold)
            guard !Task.isCancelled else { return }
            self?.showLoader()
        }
    }

    /// A tap on the video.
    func skipVideo() {
        videoDidEnd()
    }

    /// The file couldn't be played: straight to the loader.
    func videoFailed() {
        guard phase == .video else { return }
        videoFinished = true
        showLoader()
    }

    // MARK: Phases

    private func evaluate() {
        switch phase {
        case .video:
            if videoFinished, isDestinationReady { lift() }
        case .loader:
            if isDestinationReady { lift() }
        case .lifted:
            break
        }
    }

    private func showLoader() {
        guard phase == .video else { return }
        holdTask?.cancel()
        holdTask = nil
        phase = .loader
        startCap()
        evaluate()
    }

    private func startCap() {
        let cap = loaderCap
        capTask = Task { [weak self] in
            try? await Task.sleep(for: cap)
            guard !Task.isCancelled, let self, self.isUp else { return }
            Log.ui.warning("Launch cover lifted by its time limit, still waiting for \(String(describing: self.destination), privacy: .public)")
            self.lift()
        }
    }

    private func lift() {
        guard isUp else { return }
        holdTask?.cancel()
        holdTask = nil
        capTask?.cancel()
        capTask = nil
        let from = phase
        phase = .lifted
        let elapsed = ContinuousClock.now - startedAt
        Log.ui.info("Launch cover lifted from \(String(describing: from), privacy: .public) after \(elapsed, privacy: .public)")
    }
}

// MARK: - The cover

/// Sits above the app's content in `TrinoteApp` (below the app lock) until `LaunchCurtain` lifts.
struct LaunchCurtainView: View {
    @Environment(\.scenePhase) private var scenePhase
    private let curtain = LaunchCurtain.shared

    var body: some View {
        ZStack {
            if curtain.phase == .video, let url = LaunchCurtain.videoURL {
                // The logo comes a little closer as it gives way to the app.
                videoCover(url)
                    .transition(.opacity.combined(with: .scale(scale: 1.06)))
            }
            if curtain.phase == .loader {
                loaderCover
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.18), value: curtain.phase)
    }

    private func videoCover(_ url: URL) -> some View {
        ZStack {
            Color("LaunchScreenBackground")
            LaunchVideoPlayerView(
                url: url,
                // Behind the app lock it waits at the start, and plays once unlocked.
                canPlay: scenePhase == .active && !AppLock.shared.isLocked && !curtain.videoFinished,
                rewinds: AppLock.shared.isLocked,
                pulses: curtain.videoFinished,
                onEnd: { curtain.videoDidEnd() },
                onFail: { curtain.videoFailed() }
            )
        }
        .ignoresSafeArea()
        // Fades as one picture. Otherwise the video and the background behind it fade separately, and the video's
        // rectangle shows for a moment.
        .compositingGroup()
        .contentShape(Rectangle())
        .onTapGesture { curtain.skipVideo() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Starting. Loading, please wait.", comment: "VoiceOver launch"))
        .accessibilityAddTraits(.updatesFrequently)
        .accessibilityAction { curtain.skipVideo() }
    }

    private var loaderCover: some View {
        ZStack {
            Color(.systemBackground)
                .ignoresSafeArea()
            AppLaunchLoadingPanel(
                message: String(localized: "Starting…", comment: "Launch loading"),
                accessibilityLabelText: String(localized: "Starting. Loading, please wait.", comment: "VoiceOver launch")
            )
        }
        // Takes every touch, so nothing underneath is tapped by accident.
        .contentShape(Rectangle())
    }
}

/// The launch video, muted, centered at its own proportions.
private struct LaunchVideoPlayerView: UIViewRepresentable {
    let url: URL
    let canPlay: Bool
    let rewinds: Bool
    /// The video is over and the app isn't ready: its last frame, the finished logo, pulses.
    let pulses: Bool
    let onEnd: () -> Void
    let onFail: () -> Void

    func makeUIView(context: Context) -> LaunchVideoUIView {
        let view = LaunchVideoUIView(url: url)
        view.onEnd = onEnd
        view.onFail = onFail
        view.update(canPlay: canPlay, rewinds: rewinds, pulses: pulses)
        return view
    }

    func updateUIView(_ uiView: LaunchVideoUIView, context: Context) {
        uiView.onEnd = onEnd
        uiView.onFail = onFail
        uiView.update(canPlay: canPlay, rewinds: rewinds, pulses: pulses)
    }

    static func dismantleUIView(_ uiView: LaunchVideoUIView, coordinator: ()) {
        uiView.tearDown()
    }
}

final class LaunchVideoUIView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }

    var onEnd: (() -> Void)?
    var onFail: (() -> Void)?

    private var player: AVPlayer?
    private var observers: [NSObjectProtocol] = []
    private var statusObservation: NSKeyValueObservation?
    private var isPlaying = false

    private var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }

    init(url: URL) {
        super.init(frame: .zero)
        backgroundColor = .clear
        isUserInteractionEnabled = false
        Self.letOtherAudioKeepPlaying()
        let item = AVPlayerItem(url: url)
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        player.allowsExternalPlayback = false
        player.preventsDisplaySleepDuringVideoPlayback = false
        player.actionAtItemEnd = .pause
        self.player = player
        playerLayer.player = player
        playerLayer.videoGravity = .resizeAspect

        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.onEnd?() }
        })
        observers.append(center.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.onFail?() }
        })
        statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            guard item.status == .failed else { return }
            let reason = String(describing: item.error)
            Task { @MainActor in
                Log.ui.warning("Launch video failed to load: \(reason, privacy: .public)")
                self?.onFail?()
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Playing any video starts the app's audio session, even a muted video without a sound track, and the default
    /// session stops other apps' music. The ambient one mixes with it. Trinote plays no sound of its own, so it stays.
    static func letOtherAudioKeepPlaying() {
        do {
            try AVAudioSession.sharedInstance().setCategory(.ambient, mode: .default, options: .mixWithOthers)
        } catch {
            Log.ui.warning("Launch video couldn't set the ambient audio session: \(String(describing: error), privacy: .public)")
        }
    }

    func update(canPlay: Bool, rewinds: Bool, pulses: Bool) {
        setPulsing(pulses)
        guard let player else { return }
        if canPlay {
            guard !isPlaying else { return }
            isPlaying = true
            player.play()
        } else {
            if isPlaying {
                isPlaying = false
                player.pause()
            }
            if rewinds, player.currentTime() != .zero {
                player.seek(to: .zero)
            }
        }
    }

    /// Fades toward the cover's own color behind the video, which is the video's background, so only the logo changes.
    /// Core Animation runs it, so it keeps moving while the main thread is busy starting the app.
    private func setPulsing(_ pulses: Bool) {
        let key = "pulse"
        guard pulses else {
            layer.removeAnimation(forKey: key)
            return
        }
        guard layer.animation(forKey: key) == nil else { return }
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 1
        pulse.toValue = 0.55
        pulse.duration = 0.75
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        // The logo rests for a moment first; an app that is ready by then never shows a pulse.
        pulse.beginTime = CACurrentMediaTime() + 0.25
        pulse.isRemovedOnCompletion = false
        layer.add(pulse, forKey: key)
    }

    func tearDown() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        statusObservation?.invalidate()
        statusObservation = nil
        player?.pause()
        playerLayer.player = nil
        player = nil
        onEnd = nil
        onFail = nil
    }
}

// MARK: - Note screens reporting in

/// Placed behind a note screen while the launch cover is up: reports the note once its content is drawn, checked a
/// few times in a row so a web view about to be created is counted, and none of its web views is still loading.
struct LaunchCurtainNoteProbe: UIViewRepresentable {
    let noteId: String
    /// The note screen has its note and content, and its saved scroll position is back.
    let isContentReady: Bool

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.noteId = noteId
        view.isContentReady = isContentReady
        return view
    }

    func updateUIView(_ uiView: ProbeView, context: Context) {
        uiView.noteId = noteId
        uiView.isContentReady = isContentReady
    }

    static func dismantleUIView(_ uiView: ProbeView, coordinator: ()) {
        uiView.stop()
    }

    final class ProbeView: UIView {
        var noteId = ""
        var isContentReady = false
        private var timer: Timer?
        private var passes = 0
        private static let passesNeeded = 3

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .clear
            isUserInteractionEnabled = false
            isAccessibilityElement = false
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil {
                stop()
            } else if timer == nil {
                let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.check() }
                }
                RunLoop.main.add(timer, forMode: .common)
                self.timer = timer
            }
        }

        func stop() {
            timer?.invalidate()
            timer = nil
        }

        private func check() {
            guard LaunchCurtain.shared.isUp else {
                stop()
                return
            }
            guard isContentReady, !(screenView?.containsLoadingWebView ?? false) else {
                passes = 0
                return
            }
            passes += 1
            guard passes >= Self.passesNeeded else { return }
            stop()
            LaunchCurtain.shared.noteShown(noteId)
        }

        /// The note screen's own controller view (each pushed screen has one), so web views elsewhere don't count.
        private var screenView: UIView? {
            var responder: UIResponder? = self
            while let current = responder {
                if let controller = current as? UIViewController { return controller.view }
                responder = current.next
            }
            return superview
        }
    }
}
