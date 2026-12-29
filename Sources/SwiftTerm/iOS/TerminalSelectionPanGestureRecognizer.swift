//
//  TerminalSelectionPanGestureRecognizer.swift
//
//  Pan recognizer for dragging touch selection handles on iOS and visionOS.
//

#if !SWIFTTERM_EMBEDDED
#if os(iOS) || os(visionOS)
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// A single-finger pan recognizer that records where the first touch went down.
///
/// UIKit removes its pan-recognition hysteresis from `translation(in:)` at
/// `.began`, so subtracting translation from `location(in:)` misses the true
/// touch-down point by up to ~10 points on each axis. Recording the first
/// touch location in `touchesBegan` preserves the real touch-down point in
/// view coordinates.
class TerminalSelectionPanGestureRecognizer: UIPanGestureRecognizer {
    /// Optional predicate evaluated on the first touch in view coordinates.
    /// Returning `false` fails the recognizer immediately so a competing
    /// scroll view pan can claim the drag without delay.
    var shouldTrackTouch: ((CGPoint) -> Bool)?

    private var recordedTouchDownLocation: CGPoint?

    /// Location of the first touch in `view` coordinates, or nil before a touch
    /// begins or after `reset()`.
    var touchDownLocation: CGPoint? { recordedTouchDownLocation }

    private var trackedTouch: UITouch?

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        maximumNumberOfTouches = 1
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if let trackedTouch {
            // Ignore additional fingers so `location(in:)` stays anchored to
            // the first touch and `touchDownLocation` is not overwritten.
            for touch in touches where touch !== trackedTouch {
                ignore(touch, for: event)
            }
            let remaining = touches.filter { $0 === trackedTouch }
            if !remaining.isEmpty {
                super.touchesBegan(remaining, with: event)
            }
            return
        }

        super.touchesBegan(touches, with: event)

        guard touches.count == 1, let touch = touches.first else {
            if state == .possible {
                state = .failed
            }
            return
        }

        let point = touch.location(in: view)
        if let shouldTrackTouch, !shouldTrackTouch(point) {
            if state == .possible {
                state = .failed
            }
            return
        }

        trackedTouch = touch
        recordedTouchDownLocation = point
    }

    override func reset() {
        trackedTouch = nil
        recordedTouchDownLocation = nil
        super.reset()
    }
}
#endif
#endif // !SWIFTTERM_EMBEDDED
