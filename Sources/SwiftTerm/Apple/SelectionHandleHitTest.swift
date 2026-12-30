//
//  SelectionHandleHitTest.swift
//
//  Decides where touch selection handles sit on LTR and BiDi rows, which
//  handle a drag picked up, and how a dragged handle maps back to a logical
//  column boundary.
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

    /// Returns the visual column boundary (`0...cols`) where a selection handle
    /// sits on its row.
    ///
    /// Both Core Graphics and Metal render a logical selection `[first, last)`
    /// at each cell's visual column, so mixed-direction ranges can be
    /// non-contiguous on screen. Each handle sits at the logical boundary it
    /// controls:
    /// - `.start`: the leading edge of `first` (left edge of an LTR cell,
    ///   right edge of an RTL cell).
    /// - `.end`: the trailing edge of the last selected cell `last - 1`
    ///   (right edge of an LTR cell, left edge of an RTL cell), or the leading
    ///   edge of `last` when `last.col == 0` or the selection is empty.
    ///
    /// On rows without a BiDi layout this returns `first.col` / `last.col`.
    static func selectionHandleVisualColumn (
        _ handle: SelectionHandle,
        start: Position,
        end: Position,
        cols: Int,
        rowLayout: BidiRowLayout?
    ) -> Int {
        let (first, last) = Position.compare (start, end) == .after ? (end, start) : (start, end)
        let position = handle == .start ? first : last
        guard let layout = rowLayout, cols > 0, !layout.logicalToVisualCol.isEmpty else {
            return position.col
        }
        let limit = min (cols, layout.logicalToVisualCol.count)

        func cellEdges (logicalCol: Int) -> (left: Int, right: Int, isRTL: Bool) {
            let clamped = max (0, min (logicalCol, limit - 1))
            let visual = layout.logicalToVisualCol [clamped]
            let left = visual < layout.visualCellOrigin.count ? layout.visualCellOrigin [visual] : visual
            let width = visual < layout.visualCellWidth.count ? layout.visualCellWidth [visual] : 1
            let isRTL = clamped < layout.logicalIsRTL.count
                ? layout.logicalIsRTL [clamped]
                : (layout.baseDirection == .rightToLeft)
            return (left, left + width, isRTL)
        }

        switch handle {
        case .start:
            if first.col >= limit {
                let edges = cellEdges (logicalCol: limit - 1)
                return edges.isRTL ? edges.left : edges.right
            }
            let edges = cellEdges (logicalCol: first.col)
            return edges.isRTL ? edges.right : edges.left
        case .end:
            let hasPrecedingSelectedCell = last.col > 0 && (last.row > first.row || last.col > first.col)
            if hasPrecedingSelectedCell {
                let edges = cellEdges (logicalCol: last.col - 1)
                return edges.isRTL ? edges.left : edges.right
            }
            let edges = cellEdges (logicalCol: last.col)
            return edges.isRTL ? edges.right : edges.left
        }
    }

    /// Returns the visual column span covering all highlighted cells on a
    /// single-row selection, or falls back to the handle boundaries when the
    /// selection is empty or the row has no BiDi layout.
    ///
    /// On mixed-direction rows a logical range can extend past the two handles
    /// visually (for example, `0..<5` in `abc אבג def` places handles at `0`
    /// and `6` while highlighting visual columns `0..<7`). Computing the union
    /// of selected cell spans keeps the context menu centered over the full
    /// highlight.
    static func selectionVisualColumnSpan (
        selectedColumns: Range<Int>?,
        startVisualCol: Int,
        endVisualCol: Int,
        cols: Int,
        rowLayout: BidiRowLayout?
    ) -> Range<Int> {
        guard let layout = rowLayout,
              let selectedColumns,
              !selectedColumns.isEmpty,
              cols > 0,
              !layout.logicalToVisualCol.isEmpty else {
            return min (startVisualCol, endVisualCol)..<max (startVisualCol, endVisualCol)
        }
        let limit = min (cols, layout.logicalToVisualCol.count)
        let lower = max (0, min (selectedColumns.lowerBound, limit))
        let upper = max (lower, min (selectedColumns.upperBound, limit))
        guard lower < upper else {
            return min (startVisualCol, endVisualCol)..<max (startVisualCol, endVisualCol)
        }
        var minVisual = Int.max
        var maxVisual = Int.min
        for logical in lower..<upper {
            let visual = layout.logicalToVisualCol [logical]
            let left = visual < layout.visualCellOrigin.count ? layout.visualCellOrigin [visual] : visual
            let width = visual < layout.visualCellWidth.count ? layout.visualCellWidth [visual] : 1
            if left < minVisual { minVisual = left }
            if left + width > maxVisual { maxVisual = left + width }
        }
        guard minVisual < maxVisual else {
            return min (startVisualCol, endVisualCol)..<max (startVisualCol, endVisualCol)
        }
        return minVisual..<maxVisual
    }

    /// Maps a dragged handle's visual bar x coordinate (in points) back to the
    /// logical column boundary (`0...cols`) on `rowLayout`.
    ///
    /// Finds the visual cell containing `barX` (clamped to `0..<cols`) and
    /// snaps to whichever edge of that cell is nearer, crossing at the cell's
    /// visual midpoint:
    /// - LTR cell: left half -> `logical`, right half -> `logical + width`.
    /// - RTL cell: left half -> `logical + width`, right half -> `logical`.
    ///
    /// Crossing the visual boundary between runs of opposite direction can
    /// jump the handle to the far side of the adjacent run; this is an expected
    /// consequence of logical selection.
    static func selectionBoundaryColumn (
        atVisualX barX: CGFloat,
        cellWidth: CGFloat,
        cols: Int,
        rowLayout: BidiRowLayout?
    ) -> Int {
        guard cols > 0, cellWidth.isFinite, cellWidth > 0 else { return 0 }
        guard let layout = rowLayout, !layout.visualToLogicalCol.isEmpty else {
            return terminalCellIndex (offset: barX + cellWidth * 0.5,
                                      cellSize: cellWidth,
                                      minIndex: 0, maxIndex: cols)
        }
        let limit = min (cols, layout.visualToLogicalCol.count)
        let visual = terminalCellIndex (offset: barX, cellSize: cellWidth,
                                        minIndex: 0, maxIndex: limit - 1)
        let cellLeft = visual < layout.visualCellOrigin.count ? layout.visualCellOrigin [visual] : visual
        let cellW = visual < layout.visualCellWidth.count ? layout.visualCellWidth [visual] : 1
        let cellMidX = (CGFloat (cellLeft) + CGFloat (cellW) * 0.5) * cellWidth
        let onRightHalf = barX >= cellMidX
        let logical = layout.visualToLogicalCol [visual]
        let isRTL = visual < layout.visualIsRTL.count
            ? layout.visualIsRTL [visual]
            : (layout.baseDirection == .rightToLeft)
        let boundary = isRTL
            ? (onRightHalf ? logical : logical + cellW)
            : (onRightHalf ? logical + cellW : logical)
        return max (0, min (boundary, cols))
    }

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
    ///   - startVisualCol: visual column boundary for the start handle (defaults
    ///     to the normalized start's logical column).
    ///   - endVisualCol: visual column boundary for the end handle (defaults to
    ///     the normalized end's logical column).
    ///   - visibleRows: when provided, handles whose row lies outside this range
    ///     (and are therefore not drawn) are ignored.
    static func selectionHandle (at point: CGPoint, start: Position, end: Position,
                                 cellSize: CGSize,
                                 startVisualCol: Int? = nil,
                                 endVisualCol: Int? = nil,
                                 visibleRows: Range<Int>? = nil,
                                 knobSize: CGFloat = selectionHandleKnobSize,
                                 reach: CGFloat = selectionHandleReach) -> SelectionHandle?
    {
        let (first, last) = Position.compare (start, end) == .after ? (end, start) : (start, end)

        // Each handle is a line across its row with a knob past one end: above
        // the row for the start handle, below it for the end handle.
        func distance (col: Int, row: Int, knobAbove: Bool) -> CGFloat {
            let x = CGFloat (col) * cellSize.width
            let top = CGFloat (row) * cellSize.height - (knobAbove ? knobSize : 0)
            let bottom = CGFloat (row + 1) * cellSize.height + (knobAbove ? 0 : knobSize)
            let dx = abs (point.x - x)
            let dy = max (0, max (top - point.y, point.y - bottom))
            return (dx * dx + dy * dy).squareRoot ()
        }

        let startVisible = visibleRows?.contains (first.row) ?? true
        let endVisible = visibleRows?.contains (last.row) ?? true
        let toStart = startVisible
            ? distance (col: startVisualCol ?? first.col, row: first.row, knobAbove: true)
            : .greatestFiniteMagnitude
        let toEnd = endVisible
            ? distance (col: endVisualCol ?? last.col, row: last.row, knobAbove: false)
            : .greatestFiniteMagnitude
        guard min (toStart, toEnd) <= reach else {
            return nil
        }
        return toStart < toEnd ? .start : .end
    }

    /// The point a handle stands for: the middle of the visual cell at its
    /// boundary column. A drag is measured from here, not from where the finger
    /// went down, so picking a handle up does not move it. The middle also
    /// makes the end move once the finger has travelled half a cell.
    static func selectionHandleAnchor (_ handle: SelectionHandle, start: Position, end: Position,
                                       cellSize: CGSize,
                                       visualCol: Int? = nil) -> CGPoint
    {
        let (first, last) = Position.compare (start, end) == .after ? (end, start) : (start, end)
        let position = handle == .start ? first : last
        let col = visualCol ?? position.col
        return CGPoint (x: (CGFloat (col) + 0.5) * cellSize.width,
                        y: (CGFloat (position.row) + 0.5) * cellSize.height)
    }
}
#endif
#endif
