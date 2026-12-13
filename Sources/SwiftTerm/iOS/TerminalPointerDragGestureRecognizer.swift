//
//  TerminalPointerDragGestureRecognizer.swift
//  SwiftTerm
//
//  Tracks primary-button press, held drag, and release for indirect pointers
//  (mouse or trackpad) on iOS and visionOS when an application enables mouse
//  reporting.
//

#if !SWIFTTERM_EMBEDDED
#if os(iOS) || os(visionOS)
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Recognizes a primary-button pointer hold or drag without stealing quick taps.
///
/// Quick clicks fail on lift so single/double/triple-tap handling (click
/// forwarding, word/line selection, link activation) remains unchanged. Once
/// the pointer moves past `dragThreshold` or stays held for `holdDuration`, the
/// gesture transitions to `.began` and reports press, drag motion, and release.
///
/// On iOS/iPadOS, host apps must enable `UIApplicationSupportsIndirectInputEvents`
/// in their `Info.plist` for UIKit to deliver pointer clicks as `.indirectPointer`
/// touches rather than emulated `.direct` touches.
class TerminalPointerDragGestureRecognizer: UIGestureRecognizer {
    var dragThreshold: CGFloat = 3.0
    var holdDuration: TimeInterval = 0.20
    var shouldTrackPress: ((CGPoint, UIKeyModifierFlags) -> Bool)?

    private(set) var pressLocation: CGPoint = .zero
    private(set) var currentLocation: CGPoint = .zero
    private(set) var currentModifiers: UIKeyModifierFlags = []

    private var trackedTouch: UITouch?
    private var holdWorkItem: DispatchWorkItem?

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        // Leave allowedTouchTypes at its default so direct, pencil, and
        // visionOS indirect touches still enter touchesBegan and fail
        // immediately rather than leaving failure-dependent recognizers
        // (such as UIScrollView.panGestureRecognizer) waiting on a recognizer
        // that never receives the touch.
        cancelsTouchesInView = true
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    private func cancelHoldTimer() {
        holdWorkItem?.cancel()
        holdWorkItem = nil
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        guard trackedTouch == nil,
              touches.count == 1,
              let touch = touches.first,
              touch.type == .indirectPointer else {
            if state == .possible {
                state = .failed
            }
            return
        }

        let buttonMask = event.buttonMask
        guard buttonMask.isEmpty || buttonMask.contains(.primary) else {
            state = .failed
            return
        }

        let point = touch.location(in: view)
        let modifiers = event.modifierFlags
        if let shouldTrackPress, !shouldTrackPress(point, modifiers) {
            state = .failed
            return
        }

        trackedTouch = touch
        pressLocation = point
        currentLocation = point
        currentModifiers = modifiers

        let work = DispatchWorkItem { [weak self] in
            guard let self, self.state == .possible, self.trackedTouch != nil else { return }
            self.state = .began
        }
        holdWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + holdDuration, execute: work)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesMoved(touches, with: event)
        guard let touch = trackedTouch, touches.contains(touch) else { return }
        currentLocation = touch.location(in: view)
        currentModifiers = event.modifierFlags

        if state == .possible {
            let dx = currentLocation.x - pressLocation.x
            let dy = currentLocation.y - pressLocation.y
            if hypot(dx, dy) >= dragThreshold {
                cancelHoldTimer()
                state = .began
            }
        } else if state == .began || state == .changed {
            state = .changed
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesEnded(touches, with: event)
        guard let touch = trackedTouch, touches.contains(touch) else { return }
        cancelHoldTimer()
        currentLocation = touch.location(in: view)
        currentModifiers = event.modifierFlags

        if state == .began || state == .changed {
            state = .ended
        } else {
            state = .failed
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesCancelled(touches, with: event)
        guard let touch = trackedTouch, touches.contains(touch) else { return }
        cancelHoldTimer()
        if state == .began || state == .changed {
            state = .cancelled
        } else {
            state = .failed
        }
    }

    override func reset() {
        cancelHoldTimer()
        trackedTouch = nil
        pressLocation = .zero
        currentLocation = .zero
        currentModifiers = []
        super.reset()
    }
}
#endif
#endif // !SWIFTTERM_EMBEDDED
