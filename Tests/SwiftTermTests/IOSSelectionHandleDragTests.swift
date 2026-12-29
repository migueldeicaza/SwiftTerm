#if os(iOS)
import UIKit
import Testing

@testable import SwiftTerm

/// Drags on the two touch selection handles, through the view's pan handler.
@Suite(.serialized)
@MainActor
struct IOSSelectionHandleDragTests {
    private final class Pan: UIPanGestureRecognizer {
        var point = CGPoint.zero
        var testTranslation = CGPoint.zero
        var testState: UIGestureRecognizer.State = .began
        override var state: UIGestureRecognizer.State {
            get { testState }
            set { testState = newValue }
        }
        override func location(in view: UIView?) -> CGPoint { point }
        override func translation(in view: UIView?) -> CGPoint { testTranslation }
        override func setTranslation(_ translation: CGPoint, in view: UIView?) {
            testTranslation = translation
        }
    }

    private let first = Position(col: 5, row: 2)
    private let last = Position(col: 20, row: 2)

    private func fixture() -> (TerminalView, Pan) {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        view.feed(text: "0123456789012345678901234567890\r\n0123456789012345678901234567890\r\n0123456789012345678901234567890\r\n0123456789012345678901234567890\r\n")
        view.withTerminal { _ in view.selection.setSelection(start: first, end: last) }
        let pan = Pan()
        view.addGestureRecognizer(pan)
        return (view, pan)
    }

    private func ends(_ view: TerminalView) -> (start: Position, end: Position) {
        view.withTerminal { _ in (view.selection.start, view.selection.end) }
    }

    /// The middle of the knob on a handle: above the row for the start
    /// handle, below it for the end handle.
    private func knob(_ view: TerminalView, _ position: Position, above: Bool) -> CGPoint {
        let cell = view.cellDimension
        return CGPoint(x: CGFloat(position.col) * cell.width,
                       y: CGFloat(position.row + (above ? 0 : 1)) * cell.height + (above ? -6 : 6))
    }

    private func drag(_ view: TerminalView, _ pan: Pan, from: CGPoint, by: CGSize) {
        pan.point = from
        pan.testTranslation = .zero
        pan.testState = .began
        view.panSelectionHandler(pan)
        pan.point = CGPoint(x: from.x + by.width, y: from.y + by.height)
        pan.testState = .changed
        view.panSelectionHandler(pan)
    }

    @Test func pickingAHandleUpDoesNotMoveIt() {
        let (view, pan) = fixture()

        pan.point = knob(view, last, above: false)
        pan.testState = .began
        view.panSelectionHandler(pan)

        #expect(ends(view).start == first)
        #expect(ends(view).end == last)
    }

    @Test func aHandlePastTheLastColumnKeepsTheLastCharacter() {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        let cols = view.withTerminal { $0.cols }
        view.feed(text: String(repeating: " ", count: cols - 5) + "hello")
        view.withTerminal { terminal in
            view.selection.selectWordOrExpression(at: Position(col: cols - 2, row: 0), in: terminal.displayBuffer)
            view.selection.selectionMode = .character
        }
        let end = Position(col: cols, row: 0)
        #expect(ends(view).end == end)
        let pan = Pan()
        view.addGestureRecognizer(pan)

        let down = knob(view, end, above: false)
        drag(view, pan, from: down, by: .zero)
        #expect(ends(view).end == end)
        #expect(view.withTerminal { _ in view.selection.getSelectedText() } == "hello")

        // One cell left drops one character, and the way back restores it.
        pan.point.x = down.x - view.cellDimension.width
        view.panSelectionHandler(pan)
        #expect(view.withTerminal { _ in view.selection.getSelectedText() } == "hell")
        pan.point.x = down.x
        view.panSelectionHandler(pan)
        #expect(view.withTerminal { _ in view.selection.getSelectedText() } == "hello")
    }

    @Test func pickingAHandleUpInRightToLeftTextDoesNotMoveIt() {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        view.feed(text: "\u{5d0}\u{5d1}\u{5d2}\u{5d3}\u{5d4}\u{5d5}\u{5d6}\u{5d7}\u{5d8}\u{5d9} abc\r\n")
        let start = Position(col: 1, row: 0), end = Position(col: 7, row: 0)
        view.withTerminal { _ in view.selection.setSelection(start: start, end: end) }
        let pan = Pan()
        view.addGestureRecognizer(pan)

        drag(view, pan, from: knob(view, end, above: false), by: .zero)
        #expect(ends(view).start == start)
        #expect(ends(view).end == end)

        drag(view, pan, from: knob(view, start, above: true), by: .zero)
        #expect(ends(view).start == start)
        #expect(ends(view).end == end)
    }

    @Test func theHandleIsFoundWhereTheFingerWentDown() {
        let (view, pan) = fixture()
        let cell = view.cellDimension

        // The pan is recognized 60 points to the right of the end knob,
        // too far to find the handle from there.
        let down = knob(view, last, above: false)
        pan.point = CGPoint(x: down.x + 60, y: down.y)
        pan.testTranslation = CGPoint(x: 60, y: 0)
        pan.testState = .began
        view.panSelectionHandler(pan)

        #expect(ends(view).start == first)
        #expect(ends(view).end == Position(col: last.col + Int((60 + cell.width / 2) / cell.width), row: 2))
    }

    @Test func eachHandleMovesItsOwnEndAfterTheOtherWasDragged() {
        let (view, pan) = fixture()
        let cell = view.cellDimension

        // Start handle two cells left: the end stays.
        drag(view, pan, from: knob(view, first, above: true), by: CGSize(width: -2 * cell.width, height: 0))
        #expect(ends(view).start == Position(col: 3, row: 2))
        #expect(ends(view).end == last)

        // End handle, picked up 20 points to the right of its knob, four
        // cells left: the start stays.
        let offKnob = knob(view, last, above: false)
        drag(view, pan, from: CGPoint(x: offKnob.x + 20, y: offKnob.y), by: CGSize(width: -4 * cell.width, height: 0))
        #expect(ends(view).start == Position(col: 3, row: 2))
        #expect(ends(view).end == Position(col: 16, row: 2))
    }

    @Test func aDragAwayFromBothHandlesLeavesTheSelectionAlone() {
        let (view, pan) = fixture()
        let cell = view.cellDimension

        // Drag a handle first, so an earlier drag has left its state behind.
        drag(view, pan, from: knob(view, first, above: true), by: CGSize(width: -2 * cell.width, height: 0))
        let before = ends(view)

        let middle = CGPoint(x: 12 * cell.width, y: 2.5 * cell.height)
        drag(view, pan, from: middle, by: CGSize(width: -3 * cell.width, height: cell.height))

        #expect(ends(view).start == before.start)
        #expect(ends(view).end == before.end)
    }
}
#endif
