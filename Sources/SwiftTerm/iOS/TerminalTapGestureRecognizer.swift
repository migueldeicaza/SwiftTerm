//
//  TerminalTapGestureRecognizer.swift
//
//  Tap recognizer for the iOS and visionOS TerminalView.
//

#if !SWIFTTERM_EMBEDDED
#if os(iOS) || os(visionOS)
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// How a touch on a link activates it. See ``TerminalView/touchLinkActivation``.
public enum TouchLinkActivation: Sendable {
    /// A tap on a link calls ``TerminalViewDelegate/requestOpenLink(source:request:)``.
    case tap
    /// A touch never activates a link. A tap on a link focuses the view or
    /// shows the menu, as a tap on other text does. Use
    /// ``TerminalView/linkRequest(at:)`` to find links for your own gesture or menu.
    case none
}

/// A tap recognizer that identifies the first touch in its tap sequence.
class TerminalTapGestureRecognizer: UITapGestureRecognizer {
    /// The type of the touch of the current tap, or nil before the first touch.
    var touchType: UITouch.TouchType?

    /// Matches recognizers tracking the same UIKit tap sequence without a second timeout.
    private(set) var firstTouchTimestamp: TimeInterval?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        touchType = touches.first?.type
        if firstTouchTimestamp == nil {
            firstTouchTimestamp = touches.first?.timestamp
        }
        super.touchesBegan(touches, with: event)
    }

    override func reset() {
        super.reset()
        firstTouchTimestamp = nil
    }
}
#endif
#endif // !SWIFTTERM_EMBEDDED
