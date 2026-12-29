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
}
#endif
