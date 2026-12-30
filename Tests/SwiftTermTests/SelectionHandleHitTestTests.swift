//
//  SelectionHandleHitTestTests.swift
//
//  Which touch selection handle a drag picks up.
//

#if os(macOS) || os(iOS) || os(visionOS)
import Foundation
import CoreGraphics
import Testing

@testable import SwiftTerm

struct SelectionHandleHitTestTests {
    // A 12 point MesloLGS cell.
    private let cell = CGSize(width: 7.2, height: 16)

    private func handle(x: CGFloat, y: CGFloat, start: Position, end: Position) -> SelectionHandle? {
        SelectionService.selectionHandle(at: CGPoint(x: x, y: y), start: start, end: end, cellSize: cell)
    }

    @Test func aTouchOnEachKnobPicksThatHandle() {
        // Columns 10..<30 of row 5: the row spans y 80..<96.
        let start = Position(col: 10, row: 5), end = Position(col: 30, row: 5)

        // The start knob sits above the row, the end knob below it.
        #expect(handle(x: 72, y: 74, start: start, end: end) == .start)
        #expect(handle(x: 216, y: 102, start: start, end: end) == .end)
    }

    @Test func aTwoCharacterSelectionStillGivesEachHandleItsOwnSide() {
        // The handles are 14.4 points apart, both in reach of either touch.
        let start = Position(col: 10, row: 5), end = Position(col: 12, row: 5)

        #expect(handle(x: 72, y: 74, start: start, end: end) == .start)
        #expect(handle(x: 86.4, y: 102, start: start, end: end) == .end)
        // In the row itself, the nearer side wins.
        #expect(handle(x: 70, y: 88, start: start, end: end) == .start)
        #expect(handle(x: 89, y: 88, start: start, end: end) == .end)
    }

    @Test func aTouchBelowTheEndKnobStillPicksTheEndHandle() {
        let start = Position(col: 10, row: 5), end = Position(col: 30, row: 5)

        // 20 points below the row: two rows down, outside the old one-row box.
        #expect(handle(x: 216, y: 128, start: start, end: end) == .end)
        // Three columns to the right of the handle, outside the old two-column box.
        #expect(handle(x: 237.6, y: 100, start: start, end: end) == .end)
    }

    @Test func aTouchAwayFromBothHandlesPicksNeither() {
        let start = Position(col: 10, row: 5), end = Position(col: 30, row: 5)

        // The middle of the selection, and a row far below it.
        #expect(handle(x: 144, y: 88, start: start, end: end) == nil)
        #expect(handle(x: 216, y: 200, start: start, end: end) == nil)
    }

    @Test func theEndsMayBeGivenInEitherOrder() {
        let first = Position(col: 4, row: 2), last = Position(col: 20, row: 6)

        // Start knob above row 2 (y 32), end knob below row 6 (y 112).
        #expect(handle(x: 28.8, y: 26, start: last, end: first) == .start)
        #expect(handle(x: 144, y: 118, start: last, end: first) == .end)
    }

    @Test func aHandleStandsForTheMiddleOfItsCell() {
        let start = Position(col: 10, row: 5), end = Position(col: 30, row: 5)

        let startAnchor = SelectionService.selectionHandleAnchor(.start, start: end, end: start, cellSize: cell)
        let endAnchor = SelectionService.selectionHandleAnchor(.end, start: end, end: start, cellSize: cell)
        #expect(Int(startAnchor.x / cell.width) == 10 && Int(startAnchor.y / cell.height) == 5)
        #expect(Int(endAnchor.x / cell.width) == 30 && Int(endAnchor.y / cell.height) == 5)
        // Half a cell of travel either way is what moves the end.
        #expect(Int((endAnchor.x + 3.5) / cell.width) == 30)
        #expect(Int((endAnchor.x + 3.7) / cell.width) == 31)
        #expect(Int((endAnchor.x - 3.7) / cell.width) == 29)
    }

    @Test func theHandleThatWasNotPickedUpStaysPut() {
        final class Delegate: TerminalDelegate {
            func send(source: Terminal, data: ArraySlice<UInt8>) {}
        }
        let delegate = Delegate()
        let terminal = Terminal(delegate: delegate, options: TerminalOptions(cols: 40, rows: 10))
        let selection = SelectionService(terminal: terminal)
        selection.setSelection(start: Position(col: 10, row: 5), end: Position(col: 30, row: 5))

        // Move the start handle first, as the view does: the end stays.
        selection.pivot = selection.end
        selection.pivotExtend(bufferPosition: Position(col: 6, row: 5))
        #expect(selection.start == Position(col: 6, row: 5))
        #expect(selection.end == Position(col: 30, row: 5))

        // Then pick up the end handle and drag it left: the start stays.
        let picked = SelectionService.selectionHandle(
            at: CGPoint(x: 216, y: 102), start: selection.start, end: selection.end, cellSize: cell)
        #expect(picked == .end)
        selection.pivot = selection.start
        selection.pivotExtend(bufferPosition: Position(col: 20, row: 5))
        #expect(selection.start == Position(col: 6, row: 5))
        #expect(selection.end == Position(col: 20, row: 5))
    }

    @Test func bidiHandleVisualColumnsMatchRunDirections() {
        // Synthetic 10-col RTL-base row:
        // visual 0..2 = logical 7..9 (LTR "abc")
        // visual 3    = logical 6    (RTL " ")
        // visual 4..9 = logical 5..0 (RTL Hebrew)
        let visualToLogical = [7, 8, 9, 6, 5, 4, 3, 2, 1, 0]
        var logicalToVisual = [Int](repeating: 0, count: 10)
        for (v, l) in visualToLogical.enumerated() { logicalToVisual[l] = v }
        let visualIsRTL = [false, false, false, true, true, true, true, true, true, true]
        var logicalIsRTL = [Bool](repeating: true, count: 10)
        for (v, l) in visualToLogical.enumerated() { logicalIsRTL[l] = visualIsRTL[v] }
        let layout = BidiRowLayout(
            visualCells: visualToLogical.map { BidiCell(logicalCol: $0, width: 1, display: nil) },
            logicalToVisualCol: logicalToVisual,
            visualToLogicalCol: visualToLogical,
            logicalIsRTL: logicalIsRTL,
            visualIsRTL: visualIsRTL,
            visualCellOrigin: Array(0..<10),
            visualCellWidth: [Int](repeating: 1, count: 10),
            baseDirection: .rightToLeft,
            paragraphRevision: 1
        )

        // Pure RTL selection: logical 1..<5 occupies visual 5..<9 (cells 8, 7, 6, 5).
        // Start handle sits at right edge of logical 1 (visual 8 -> boundary 9);
        // End handle sits at left edge of logical 4 (visual 5 -> boundary 5).
        let rtlStart = Position(col: 1, row: 0), rtlEnd = Position(col: 5, row: 0)
        #expect(SelectionService.selectionHandleVisualColumn(.start, start: rtlStart, end: rtlEnd, cols: 10, rowLayout: layout) == 9)
        #expect(SelectionService.selectionHandleVisualColumn(.end, start: rtlStart, end: rtlEnd, cols: 10, rowLayout: layout) == 5)

        // Embedded LTR selection "abc": logical 7..<10 occupies visual 0..<3.
        // Start handle sits at left edge of logical 7 (visual 0 -> boundary 0);
        // End handle sits at right edge of logical 9 (visual 2 -> boundary 3).
        let ltrStart = Position(col: 7, row: 0), ltrEnd = Position(col: 10, row: 0)
        #expect(SelectionService.selectionHandleVisualColumn(.start, start: ltrStart, end: ltrEnd, cols: 10, rowLayout: layout) == 0)
        #expect(SelectionService.selectionHandleVisualColumn(.end, start: ltrStart, end: ltrEnd, cols: 10, rowLayout: layout) == 3)

        // Mixed non-contiguous selection: logical 1..<9 (Hebrew 1..5 + space 6 + "ab" 7..8).
        // Start sits at leading (right) edge of logical 1 (boundary 9);
        // End sits at trailing (right) edge of logical 8 (visual 1 -> boundary 2).
        let mixStart = Position(col: 1, row: 0), mixEnd = Position(col: 9, row: 0)
        #expect(SelectionService.selectionHandleVisualColumn(.start, start: mixStart, end: mixEnd, cols: 10, rowLayout: layout) == 9)
        #expect(SelectionService.selectionHandleVisualColumn(.end, start: mixStart, end: mixEnd, cols: 10, rowLayout: layout) == 2)

        // Inverse mapping: dragging the RTL end handle from visual 5 right to 6
        // shrinks logical end from 5 to 4; dragging left to 4 extends it to 6.
        let w: CGFloat = 10
        #expect(SelectionService.selectionBoundaryColumn(atVisualX: 50, cellWidth: w, cols: 10, rowLayout: layout) == 5)
        #expect(SelectionService.selectionBoundaryColumn(atVisualX: 56, cellWidth: w, cols: 10, rowLayout: layout) == 4)
        #expect(SelectionService.selectionBoundaryColumn(atVisualX: 44, cellWidth: w, cols: 10, rowLayout: layout) == 6)
        // Rightmost edge of RTL row (visual 10) maps to logical 0.
        #expect(SelectionService.selectionBoundaryColumn(atVisualX: 100, cellWidth: w, cols: 10, rowLayout: layout) == 0)
        // Embedded LTR cell at visual 1 (logical 8): left half -> 8, right half -> 9.
        #expect(SelectionService.selectionBoundaryColumn(atVisualX: 14, cellWidth: w, cols: 10, rowLayout: layout) == 8)
        #expect(SelectionService.selectionBoundaryColumn(atVisualX: 16, cellWidth: w, cols: 10, rowLayout: layout) == 9)
    }

    @Test func bidiVisualSpanCoversFullMixedDirectionHighlight() {
        // LTR-base 11-col row "abc אבג def":
        // logical 0..3 ("abc ") -> visual 0..3 (LTR)
        // logical 4..6 ("אבג")  -> visual 6, 5, 4 (RTL)
        // logical 7..10 (" def") -> visual 7..10 (LTR)
        let visualToLogical = [0, 1, 2, 3, 6, 5, 4, 7, 8, 9, 10]
        var logicalToVisual = [Int](repeating: 0, count: 11)
        for (v, l) in visualToLogical.enumerated() { logicalToVisual[l] = v }
        let visualIsRTL = [false, false, false, false, true, true, true, false, false, false, false]
        var logicalIsRTL = [Bool](repeating: false, count: 11)
        for (v, l) in visualToLogical.enumerated() { logicalIsRTL[l] = visualIsRTL[v] }
        let layout = BidiRowLayout(
            visualCells: visualToLogical.map { BidiCell(logicalCol: $0, width: 1, display: nil) },
            logicalToVisualCol: logicalToVisual,
            visualToLogicalCol: visualToLogical,
            logicalIsRTL: logicalIsRTL,
            visualIsRTL: visualIsRTL,
            visualCellOrigin: Array(0..<11),
            visualCellWidth: [Int](repeating: 1, count: 11),
            baseDirection: .leftToRight,
            paragraphRevision: 1
        )

        // Logical range 0..<5 selects "abc א" -> visual cells 0, 1, 2, 3, and 6.
        // Handles sit at 0 (start of 'a') and 6 (left edge of 'א'), while the
        // visual highlight extends through column 7 (right edge of 'א').
        let start = Position(col: 0, row: 0), end = Position(col: 5, row: 0)
        let startCol = SelectionService.selectionHandleVisualColumn(.start, start: start, end: end, cols: 11, rowLayout: layout)
        let endCol = SelectionService.selectionHandleVisualColumn(.end, start: start, end: end, cols: 11, rowLayout: layout)
        #expect(startCol == 0)
        #expect(endCol == 6)

        let span = SelectionService.selectionVisualColumnSpan(
            selectedColumns: 0..<5,
            startVisualCol: startCol,
            endVisualCol: endCol,
            cols: 11,
            rowLayout: layout
        )
        #expect(span == 0..<7)
    }

    @Test func bidiHandlesRespectWideCellsInRtlRow() {
        // Real TerminalBidi layout on "אב 漢字 גד" (10 cols, RTL base):
        // logical 0..1 ("אב"), 2 (" "), 3..4 ("漢"), 5..6 ("字"), 7 (" "), 8..9 ("גד")
        final class Delegate: TerminalDelegate {
            func send(source: Terminal, data: ArraySlice<UInt8>) {}
        }
        let delegate = Delegate()
        let terminal = Terminal(delegate: delegate, options: TerminalOptions(cols: 10, rows: 2))
        terminal.feed(text: "\u{5d0}\u{5d1} \u{6f22}\u{5b57} \u{5d2}\u{5d3}")
        let font = TTFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        guard let layout = TerminalBidi.layout(row: 0, buffer: terminal.displayBuffer,
                                               cols: 10, terminal: terminal,
                                               font: font, hostPolicy: .respectTerminal) else {
            Issue.record("Expected BiDi layout for Hebrew + CJK row")
            return
        }

        // Verify the two wide CJK cells (logical 3..4 and 5..6) report width 2
        // and share their cell origin across both halves.
        let hanVisual = layout.logicalToVisualCol[3]
        let hanOrigin = layout.visualCellOrigin[hanVisual]
        #expect(layout.visualCellWidth[hanOrigin] == 2)
        #expect(layout.visualCellOrigin[hanOrigin + 1] == hanOrigin)

        // Selecting just "漢" (logical 3..<5): handles span both columns of "漢".
        let start = Position(col: 3, row: 0), end = Position(col: 5, row: 0)
        let sCol = SelectionService.selectionHandleVisualColumn(.start, start: start, end: end, cols: 10, rowLayout: layout)
        let eCol = SelectionService.selectionHandleVisualColumn(.end, start: start, end: end, cols: 10, rowLayout: layout)
        #expect(min(sCol, eCol) == hanOrigin)
        #expect(max(sCol, eCol) == hanOrigin + 2)

        // Dragging inside the wide cell snaps cleanly to 3 or 5 (never splitting at 4).
        let w: CGFloat = 10
        let leftHalf = SelectionService.selectionBoundaryColumn(
            atVisualX: CGFloat(hanOrigin) * w + 4, cellWidth: w, cols: 10, rowLayout: layout)
        let rightHalf = SelectionService.selectionBoundaryColumn(
            atVisualX: CGFloat(hanOrigin) * w + 16, cellWidth: w, cols: 10, rowLayout: layout)
        #expect(Set([leftHalf, rightHalf]) == Set([3, 5]))
    }

    @Test func offScreenHandlesAreIgnoredWhenVisibleRowsAreProvided() {
        let visibleRows = 5..<15

        // End row 4 is immediately above the viewport; its 12 pt knob + 24 pt reach
        // would extend into row 5 if not filtered by visibleRows.
        let aboveStart = Position(col: 4, row: 2), aboveEnd = Position(col: 10, row: 4)
        let topOfViewport = CGPoint(x: 10 * cell.width, y: 5 * cell.height + 4)
        #expect(SelectionService.selectionHandle(
            at: topOfViewport, start: aboveStart, end: aboveEnd, cellSize: cell) == .end)
        #expect(SelectionService.selectionHandle(
            at: topOfViewport, start: aboveStart, end: aboveEnd, cellSize: cell,
            visibleRows: visibleRows) == nil)

        // Start row 15 is immediately below the viewport; touching row 14 near it is ignored.
        let belowStart = Position(col: 4, row: 15), belowEnd = Position(col: 10, row: 16)
        let bottomOfViewport = CGPoint(x: 4 * cell.width, y: 14 * cell.height + cell.height - 4)
        #expect(SelectionService.selectionHandle(
            at: bottomOfViewport, start: belowStart, end: belowEnd, cellSize: cell) == .start)
        #expect(SelectionService.selectionHandle(
            at: bottomOfViewport, start: belowStart, end: belowEnd, cellSize: cell,
            visibleRows: visibleRows) == nil)

        // When only the end handle is visible, touching it still picks .end.
        let spanningStart = Position(col: 4, row: 2), spanningEnd = Position(col: 10, row: 6)
        let onVisibleEnd = CGPoint(x: 10 * cell.width, y: 6.5 * cell.height)
        #expect(SelectionService.selectionHandle(
            at: onVisibleEnd, start: spanningStart, end: spanningEnd, cellSize: cell,
            visibleRows: visibleRows) == .end)
    }
}
#endif
