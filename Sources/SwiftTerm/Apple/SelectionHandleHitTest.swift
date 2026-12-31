//
//  SelectionHandleHitTest.swift
//
//  Decides which of the two touch selection handles a drag picked up.
//

#if !SWIFTTERM_EMBEDDED
#if os(macOS) || os(iOS) || os(visionOS)
import Foundation
import CoreGraphics

/// One of the two handles drawn at the ends of a touch selection.
enum SelectionHandle: Equatable {
    /// The handle at the first selected cell. Its knob sits above the row.
    case start
    /// The handle after the last selected cell. Its knob sits below the row.
    case end
}

extension SelectionService {
    /// The side of the knob drawn on each selection handle, in points.
    static let selectionHandleKnobSize: CGFloat = 12

    /// How far from a handle a touch may land and still pick it up, in points.
    /// A finger covers far more than the handle, so this is half the 44 point
    /// touch target plus the slack a fingertip needs.
    static let selectionHandleReach: CGFloat = 24

    /// Returns the handle a touch picked up, or nil when the touch is not
    /// within `reach` of either one. When both are in reach the nearer wins,
    /// so a short selection still gives each handle its own side.
    ///
    /// - Parameters:
    ///   - point: where the finger went down, in the view's coordinates, with
    ///     row 0 at the top and `y` growing downwards.
    ///   - start: one end of the selection, buffer-relative.
    ///   - end: the other end of the selection, buffer-relative.
    ///   - cellSize: the size of one cell in points.
    static func selectionHandle (at point: CGPoint, start: Position, end: Position,
                                 cellSize: CGSize,
                                 knobSize: CGFloat = selectionHandleKnobSize,
                                 reach: CGFloat = selectionHandleReach) -> SelectionHandle?
    {
        let (first, last) = Position.compare (start, end) == .after ? (end, start) : (start, end)

        // Each handle is a line across its row with a knob past one end: above
        // the row for the start handle, below it for the end handle.
        func distance (to position: Position, knobAbove: Bool) -> CGFloat {
            let x = CGFloat (position.col) * cellSize.width
            let top = CGFloat (position.row) * cellSize.height - (knobAbove ? knobSize : 0)
            let bottom = CGFloat (position.row + 1) * cellSize.height + (knobAbove ? 0 : knobSize)
            let dx = abs (point.x - x)
            let dy = max (0, max (top - point.y, point.y - bottom))
            return (dx * dx + dy * dy).squareRoot ()
        }

        let toStart = distance (to: first, knobAbove: true)
        let toEnd = distance (to: last, knobAbove: false)
        guard min (toStart, toEnd) <= reach else {
            return nil
        }
        return toStart < toEnd ? .start : .end
    }

    /// The point a handle stands for: the middle of the cell its selection
    /// end is in. A drag is measured from here, not from where the finger
    /// went down, so picking a handle up does not move it. The middle also
    /// makes the end move once the finger has travelled half a cell.
    static func selectionHandleAnchor (_ handle: SelectionHandle, start: Position, end: Position,
                                       cellSize: CGSize) -> CGPoint
    {
        let (first, last) = Position.compare (start, end) == .after ? (end, start) : (start, end)
        let position = handle == .start ? first : last
        return CGPoint (x: (CGFloat (position.col) + 0.5) * cellSize.width,
                        y: (CGFloat (position.row) + 0.5) * cellSize.height)
    }
}
#endif
#endif
