import SwiftUI

/// Hold, then drag, inside a scroll view: UIKit's recognizer lets a flick scroll and takes over once it is held, which a
/// long press followed by a SwiftUI drag doesn't.
struct LongPressDrag: UIGestureRecognizerRepresentable {
    enum Phase { case began, moved, ended, cancelled }

    var isEnabled = true
    /// The finger in the view's own coordinates.
    let onChange: (Phase, CGPoint) -> Void

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let recognizer = UILongPressGestureRecognizer()
        recognizer.minimumPressDuration = 0.35
        recognizer.isEnabled = isEnabled
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        if recognizer.isEnabled != isEnabled { recognizer.isEnabled = isEnabled }
    }

    func handleUIGestureRecognizerAction(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        let point = context.converter.localLocation
        switch recognizer.state {
        case .began: onChange(.began, point)
        case .changed: onChange(.moved, point)
        case .ended: onChange(.ended, point)
        case .cancelled, .failed: onChange(.cancelled, point)
        default: break
        }
    }
}
