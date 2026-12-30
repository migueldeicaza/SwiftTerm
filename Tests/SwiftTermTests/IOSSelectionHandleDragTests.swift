#if os(iOS)
import UIKit
import Testing

@testable import SwiftTerm

/// Drags on the two touch selection handles, through the view's pan handler.
@Suite(.serialized)
@MainActor
struct IOSSelectionHandleDragTests {
    private final class Pan: TerminalSelectionPanGestureRecognizer {
        var point = CGPoint.zero
        var testTouchDown: CGPoint?
        var testTranslation = CGPoint.zero
        var testState: UIGestureRecognizer.State = .began
        override var state: UIGestureRecognizer.State {
            get { testState }
            set { testState = newValue }
        }
        override var touchDownLocation: CGPoint? { testTouchDown ?? point }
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
        pan.testTouchDown = from
        pan.point = from
        pan.testTranslation = .zero
        pan.testState = .began
        view.panSelectionHandler(pan)
        pan.point = CGPoint(x: from.x + by.width, y: from.y + by.height)
        pan.testState = .changed
        view.panSelectionHandler(pan)
    }

    @Test func handleFollowsRealTravelWhenTranslationDropsHysteresis() {
        let (view, pan) = fixture()
        let cell = view.cellDimension
        let down = knob(view, last, above: false)

        // UIKit removes ~10 points of pan hysteresis from translation at .began:
        // real travel is 13 points left, while reported translation is only 3 points.
        pan.testTouchDown = down
        pan.point = CGPoint(x: down.x - 13, y: down.y)
        pan.testTranslation = CGPoint(x: -3, y: 0)
        pan.testState = .began
        view.panSelectionHandler(pan)

        let expectedAtBegan = Int((13 + cell.width / 2) / cell.width)
        #expect(ends(view).start == first)
        #expect(ends(view).end == Position(col: last.col - expectedAtBegan, row: 2))

        // Continuing to 2 cells left from touch-down moves the end by 2 cells.
        pan.point = CGPoint(x: down.x - 2 * cell.width, y: down.y)
        pan.testState = .changed
        view.panSelectionHandler(pan)
        #expect(ends(view).start == first)
        #expect(ends(view).end == Position(col: last.col - 2, row: 2))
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

    @Test func aHandleCanDragBackPastTheLastColumnAfterLifting() {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        let cols = view.withTerminal { $0.cols }
        view.feed(text: String(repeating: " ", count: cols - 5) + "hello")
        view.withTerminal { terminal in
            view.selection.selectWordOrExpression(at: Position(col: cols - 2, row: 0), in: terminal.displayBuffer)
            view.selection.selectionMode = .character
        }
        let pan = Pan()
        view.addGestureRecognizer(pan)

        // Drag two cells left to "hel" and lift.
        let rightEdge = Position(col: cols, row: 0)
        drag(view, pan, from: knob(view, rightEdge, above: false), by: CGSize(width: -2 * view.cellDimension.width, height: 0))
        pan.testState = .ended
        view.panSelectionHandler(pan)
        #expect(ends(view).end == Position(col: cols - 2, row: 0))
        #expect(view.withTerminal { _ in view.selection.getSelectedText() } == "hel")

        // A new drag from cols - 2 back right must reach col == cols and restore "hello".
        let shrunkEnd = Position(col: cols - 2, row: 0)
        drag(view, pan, from: knob(view, shrunkEnd, above: false), by: CGSize(width: 2 * view.cellDimension.width, height: 0))
        #expect(ends(view).end == rightEdge)
        #expect(view.withTerminal { _ in view.selection.getSelectedText() } == "hello")
    }

    @Test func startHandleAtRightEdgeOfEarlierRowStaysOnLastColumn() {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        let cols = view.withTerminal { $0.cols }
        let row0 = String(repeating: "a", count: cols)
        view.feed(text: row0 + "\r\nsecond\r\n")
        let start = Position(col: 2, row: 0)
        let end = Position(col: 6, row: 1)
        view.withTerminal { _ in view.selection.setSelection(start: start, end: end) }
        let pan = Pan()
        view.addGestureRecognizer(pan)

        // Drag the start handle past the right edge of row 0: start must stop at
        // cols - 1 so row 0 keeps its last character instead of producing a leading "\n".
        let down = knob(view, start, above: true)
        drag(view, pan, from: down, by: CGSize(width: CGFloat(cols) * view.cellDimension.width, height: 0))
        #expect(ends(view).start == Position(col: cols - 1, row: 0))
        #expect(ends(view).end == end)
        #expect(view.withTerminal { _ in view.selection.getSelectedText() } == "a\nsecond")
    }

    @Test func disableSelectionPanGestureStopsAutoscrollTimer() {
        let (view, _) = fixture()
        view.enableSelectionPanGesture()
        view.startSelectionTimer {}
        #expect(view.panTask != nil)

        view.disableSelectionPanGesture()
        #expect(view.panTask == nil)
    }

    private func visualKnobs(_ view: TerminalView) -> (start: CGPoint, end: CGPoint) {
        let cell = view.cellDimension
        return view.withTerminal { terminal in
            let (first, last) = Position.compare(view.selection.start, view.selection.end) == .after
                ? (view.selection.end, view.selection.start)
                : (view.selection.start, view.selection.end)
            let cols = view.selectionHandleVisualColumnsLocked(terminal: terminal)
            let startKnob = CGPoint(x: CGFloat(cols.start) * cell.width,
                                    y: CGFloat(first.row) * cell.height - 6)
            let endKnob = CGPoint(x: CGFloat(cols.end) * cell.width,
                                  y: CGFloat(last.row + 1) * cell.height + 6)
            return (startKnob, endKnob)
        }
    }

    @Test func pickingAHandleUpInRightToLeftTextDoesNotMoveIt() {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        view.feed(text: "\u{5d0}\u{5d1}\u{5d2}\u{5d3}\u{5d4}\u{5d5}\u{5d6}\u{5d7}\u{5d8}\u{5d9} abc\r\n")
        let start = Position(col: 1, row: 0), end = Position(col: 7, row: 0)
        view.withTerminal { _ in view.selection.setSelection(start: start, end: end) }
        let pan = Pan()
        view.addGestureRecognizer(pan)
        let knobs = visualKnobs(view)

        // Handles sit on the visual RTL edges (right side of row), not raw logical columns.
        #expect(knobs.start.x > knobs.end.x)
        #expect(view.shouldTrackSelectionPanTouch(at: knobs.start))
        #expect(view.shouldTrackSelectionPanTouch(at: knobs.end))
        #expect(!view.shouldTrackSelectionPanTouch(at: knob(view, start, above: true)))

        drag(view, pan, from: knobs.end, by: .zero)
        #expect(ends(view).start == start)
        #expect(ends(view).end == end)

        drag(view, pan, from: knobs.start, by: .zero)
        #expect(ends(view).start == start)
        #expect(ends(view).end == end)
    }

    @Test func draggingHandlesInRightToLeftTextTracksVisualCellsWithoutJumping() {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        view.feed(text: "\u{5d0}\u{5d1}\u{5d2}\u{5d3}\u{5d4}\u{5d5}\u{5d6}\u{5d7}\u{5d8}\u{5d9} abc\r\n")
        let start = Position(col: 1, row: 0), end = Position(col: 7, row: 0)
        view.withTerminal { _ in view.selection.setSelection(start: start, end: end) }
        let pan = Pan()
        view.addGestureRecognizer(pan)
        let cell = view.cellDimension

        // Context menu region should sit over the visual Hebrew span, not raw logical cols 1..7.
        let menuRegion = view.makeContextMenuRegionForSelection()
        let initialKnobs = visualKnobs(view)
        #expect(abs(menuRegion.minX - initialKnobs.end.x) < 0.01)
        #expect(abs(menuRegion.maxX - initialKnobs.start.x) < 0.01)

        // End handle 1 cell left in RTL extends logical end from 7 to 8 (not jumping to col 35).
        drag(view, pan, from: initialKnobs.end, by: CGSize(width: -cell.width, height: 0))
        #expect(ends(view).start == start)
        #expect(ends(view).end == Position(col: 8, row: 0))

        // End handle 2 cells right from there shrinks logical end from 8 to 6.
        let knobsAfterExtend = visualKnobs(view)
        drag(view, pan, from: knobsAfterExtend.end, by: CGSize(width: 2 * cell.width, height: 0))
        #expect(ends(view).start == start)
        #expect(ends(view).end == Position(col: 6, row: 0))

        // Start handle 1 cell left shrinks logical start from 1 to 2; 2 cells right moves logical start to 0.
        let knobsBeforeStartDrag = visualKnobs(view)
        drag(view, pan, from: knobsBeforeStartDrag.start, by: CGSize(width: -cell.width, height: 0))
        #expect(ends(view).start == Position(col: 2, row: 0))
        #expect(ends(view).end == Position(col: 6, row: 0))

        let knobsAfterStartShrink = visualKnobs(view)
        drag(view, pan, from: knobsAfterStartShrink.start, by: CGSize(width: 2 * cell.width, height: 0))
        #expect(ends(view).start == Position(col: 0, row: 0))
        #expect(ends(view).end == Position(col: 6, row: 0))
    }

    @Test func draggingHandleBetweenLtrRowAndRtlRowMapsEachRowByItsOwnLayout() {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        let cols = view.withTerminal { $0.cols }
        view.feed(text: "hello world\r\n\u{5d0}\u{5d1}\u{5d2}\u{5d3}\u{5d4}\u{5d5}\r\n")
        let start = Position(col: 0, row: 0), end = Position(col: 5, row: 0)
        view.withTerminal { _ in view.selection.setSelection(start: start, end: end) }
        let pan = Pan()
        view.addGestureRecognizer(pan)
        let cell = view.cellDimension

        // Drag end handle from LTR row 0 down onto the RTL Hebrew word on row 1
        // (Hebrew logical 0..5 occupies visual cols (cols - 6)..<cols on row 1).
        let knobsRow0 = visualKnobs(view)
        let targetVisualX = CGFloat(cols - 3) * cell.width
        drag(view, pan, from: knobsRow0.end,
             by: CGSize(width: targetVisualX - knobsRow0.end.x, height: cell.height))
        #expect(ends(view).start == start)
        #expect(ends(view).end == Position(col: 3, row: 1))

        // Drag the end handle back up onto LTR row 0 (visual col 8 -> logical col 8).
        let knobsRow1 = visualKnobs(view)
        let backToLtrX = 8 * cell.width
        drag(view, pan, from: knobsRow1.end,
             by: CGSize(width: backToLtrX - knobsRow1.end.x, height: -cell.height))
        #expect(ends(view).start == start)
        #expect(ends(view).end == Position(col: 8, row: 0))
    }

    @Test func draggingEmbeddedLtrWordInsideRtlRowWorksInLtrDirection() {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        view.feed(text: "\u{5d0}\u{5d1}\u{5d2}\u{5d3}\u{5d4}\u{5d5}\u{5d6}\u{5d7}\u{5d8}\u{5d9} abc\r\n")
        // "abc" is at logical columns 11..<14 inside an RTL-base row.
        let start = Position(col: 11, row: 0), end = Position(col: 14, row: 0)
        view.withTerminal { _ in view.selection.setSelection(start: start, end: end) }
        let pan = Pan()
        view.addGestureRecognizer(pan)
        let cell = view.cellDimension
        let knobs = visualKnobs(view)

        // Embedded LTR run has start to the left of end.
        #expect(knobs.start.x < knobs.end.x)

        // Drag end handle 1 cell left: "abc" -> "ab" (end 14 -> 13).
        drag(view, pan, from: knobs.end, by: CGSize(width: -cell.width, height: 0))
        #expect(ends(view).start == start)
        #expect(ends(view).end == Position(col: 13, row: 0))
        #expect(view.withTerminal { _ in view.selection.getSelectedText() } == "ab")
    }

    @Test func theHandleIsFoundWhereTheFingerWentDown() {
        let (view, pan) = fixture()
        let cell = view.cellDimension

        // The pan is recognized 60 points to the right of the end knob,
        // too far to find the handle from there.
        let down = knob(view, last, above: false)
        pan.testTouchDown = down
        pan.point = CGPoint(x: down.x + 60, y: down.y)
        pan.testTranslation = CGPoint(x: 60, y: 0)
        pan.testState = .began
        view.panSelectionHandler(pan)

        #expect(ends(view).start == first)
        #expect(ends(view).end == Position(col: last.col + Int((60 + cell.width / 2) / cell.width), row: 2))
    }

    @Test func twoNearHandlesPickTheOneAtTheRecordedTouchDownPoint() {
        let (view, pan) = fixture()
        let cell = view.cellDimension
        let start = Position(col: 10, row: 2)
        let end = Position(col: 12, row: 2)
        view.withTerminal { _ in view.selection.setSelection(start: start, end: end) }

        // Finger went down on the start knob, then moved down-right by (14, cellHeight)
        // before recognition while UIKit reported translation (4, 0).
        // `location - translation` lands right next to the end handle, but the recorded
        // touch-down is on the start knob, so the start handle must be picked up
        // (leaving the original end as the fixed pivot).
        let down = knob(view, start, above: true)
        pan.testTouchDown = down
        pan.point = CGPoint(x: down.x + 14, y: down.y + cell.height)
        pan.testTranslation = CGPoint(x: 4, y: 0)
        pan.testState = .began
        view.panSelectionHandler(pan)

        #expect(ends(view).start == end)
        #expect(ends(view).end.row == 3)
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

    @Test func aMissedDragEndedLeavesSelectionAndDoesNotShowMenu() {
        let (view, pan) = fixture()
        let cell = view.cellDimension
        let before = ends(view)
        view.lastLongSelect = nil
        UIMenuController.shared.hideMenu()

        let middle = CGPoint(x: 12 * cell.width, y: 2.5 * cell.height)
        drag(view, pan, from: middle, by: CGSize(width: -3 * cell.width, height: cell.height))
        pan.testState = .ended
        view.panSelectionHandler(pan)

        #expect(view.selectionActive)
        #expect(ends(view).start == before.start)
        #expect(ends(view).end == before.end)
        #expect(view.lastLongSelect == nil)
        #expect(!UIMenuController.shared.isMenuVisible)
    }

    @Test func aMissedDragCancelledKeepsSelectionActive() {
        let (view, pan) = fixture()
        let cell = view.cellDimension
        let before = ends(view)

        let middle = CGPoint(x: 12 * cell.width, y: 2.5 * cell.height)
        drag(view, pan, from: middle, by: CGSize(width: -3 * cell.width, height: cell.height))
        pan.testState = .cancelled
        view.panSelectionHandler(pan)

        #expect(view.selectionActive)
        #expect(ends(view).start == before.start)
        #expect(ends(view).end == before.end)
    }

    @Test func aHandleDragCancelledClearsSelection() {
        let (view, pan) = fixture()
        let cell = view.cellDimension

        drag(view, pan, from: knob(view, last, above: false), by: CGSize(width: -2 * cell.width, height: 0))
        pan.testState = .cancelled
        view.panSelectionHandler(pan)

        #expect(!view.selectionActive)
    }

    @Test func selectionPanGestureUsesSingleTouchAndDefersMissedDragsToScrollView() {
        let (view, _) = fixture()
        let cell = view.cellDimension
        view.enableSelectionPanGesture()

        let gesture = view.panSelectionGesture
        #expect(gesture != nil)
        #expect(gesture?.maximumNumberOfTouches == 1)
        #expect(view.selectionPanShouldBeRequiredToFailBy(view.panGestureRecognizer))

        let onEndKnob = knob(view, last, above: false)
        let away = CGPoint(x: 12 * cell.width, y: 2.5 * cell.height)
        #expect(view.shouldTrackSelectionPanTouch(at: onEndKnob))
        #expect(!view.shouldTrackSelectionPanTouch(at: away))

        // When no selection is active, the pan recognizer stays enabled for the
        // non-selection path.
        view.withTerminal { _ in view.selection.selectNone() }
        #expect(view.shouldTrackSelectionPanTouch(at: away))
    }

    @Test func offScreenSelectionHandleIsNotPickedUpByTouchOrPan() {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        let rows = view.withTerminal { $0.rows }
        for i in 0..<(rows + 6) {
            view.feed(text: "line \(i) alpha beta gamma\r\n")
        }
        let yDisp = view.withTerminal { $0.displayBuffer.yDisp }
        #expect(yDisp >= 2)

        // Select text ending on the row immediately above the visible viewport.
        let offScreenStart = Position(col: 2, row: yDisp - 2)
        let offScreenEnd = Position(col: 10, row: yDisp - 1)
        view.withTerminal { _ in
            view.selection.setSelection(start: offScreenStart, end: offScreenEnd)
        }

        let cell = view.cellDimension
        // Touch inside the top visible row directly below the off-screen end handle
        // (well within the 12 pt knob + 24 pt reach).
        let touchInVisibleTopRow = CGPoint(x: 10 * cell.width, y: CGFloat(yDisp) * cell.height + 4)
        #expect(!view.shouldTrackSelectionPanTouch(at: touchInVisibleTopRow))

        let pan = Pan()
        view.addGestureRecognizer(pan)
        drag(view, pan, from: touchInVisibleTopRow, by: CGSize(width: 4 * cell.width, height: cell.height))
        pan.testState = .ended
        view.panSelectionHandler(pan)

        #expect(!view.panDragsSelectionHandle)
        #expect(ends(view).start == offScreenStart)
        #expect(ends(view).end == offScreenEnd)
    }
}
#endif
