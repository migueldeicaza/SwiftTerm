#if !SWIFTTERM_EMBEDDED
#if os(iOS) || os(visionOS)
import UIKit

extension TerminalView {
    var usesHoverForLinks: Bool { linkHighlightMode == .hover || linkHighlightMode == .hoverWithModifier }

    // Resolve a pointer click without moving a newer highlight back to the clicked cell.
    func hoverLink(at point: CGPoint, gesture: UIGestureRecognizer, hovering: Bool) -> TerminalLinkRequest? {
        guard hovering, !shouldCapturePointerDrag(modifiers: gesture.modifierFlags) else {
            return linkRequestForTap(at: point, touchType: .indirectPointer)
        }
        return pointerLink(at: point, command: commandActive || gesture.modifierFlags.contains(.command))
    }

    func pointerLink(at point: CGPoint, command: Bool) -> TerminalLinkRequest? {
        guard linkHighlightMode == .hover || command else { return nil }
        return linkRequest(at: point)
    }

    /// The link that a single tap activates, or nil.
    func linkRequestForTap(at point: CGPoint, touchType: UITouch.TouchType?) -> TerminalLinkRequest?
    {
        let hit = calculateTapHit(point: point).grid
        if let result = linkForClick(at: hit, hasCommandModifier: commandActive) {
            return TerminalLinkRequest(link: result.link, params: result.params, isExplicit: result.isExplicit)
        }
        guard TerminalTapPolicy.touchActivatesLink(
            tapActivates: touchLinkActivation == .tap, isPointer: touchType == .indirectPointer) else {
            return nil
        }
        return linkRequest(at: point)
    }
}
#endif
#endif // !SWIFTTERM_EMBEDDED
