#if !SWIFTTERM_EMBEDDED
#if os(iOS) || os(visionOS)
import UIKit

extension TerminalView {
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
