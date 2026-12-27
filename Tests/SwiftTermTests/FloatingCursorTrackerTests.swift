import Testing
@testable import SwiftTerm

struct FloatingCursorTrackerTests {
    @Test func horizontalScrubPauseDriftDoesNotTriggerVerticalInNormalBuffer() {
        var tracker = FloatingCursorTracker()
        tracker.begin(x: 100, y: 100)

        var totalHorizontal = 0
        var totalVertical = 0
        var x = 100.0
        var y = 100.0

        // Scrub left 5 steps (40 pt).
        for _ in 0..<5 {
            x -= 8.0
            let steps = tracker.update(
                x: x, y: y,
                horizontalStep: 8, verticalStep: 16,
                requireVerticalDominance: true)
            totalHorizontal += steps.horizontal
            totalVertical += steps.vertical
        }

        // Pause while thumb drifts up a full verticalStep (16 pt).
        for _ in 0..<4 {
            y -= 4.0
            let steps = tracker.update(
                x: x, y: y,
                horizontalStep: 8, verticalStep: 16,
                requireVerticalDominance: true)
            totalHorizontal += steps.horizontal
            totalVertical += steps.vertical
        }

        // Continue scrubbing left.
        x -= 8.0
        let finalStep = tracker.update(
            x: x, y: y,
            horizontalStep: 8, verticalStep: 16,
            requireVerticalDominance: true)
        totalHorizontal += finalStep.horizontal
        totalVertical += finalStep.vertical

        #expect(totalHorizontal == -6)
        #expect(totalVertical == 0)
        #expect(!tracker.movedVertically)
    }

    @Test func horizontalStepClearsVerticalDrift() {
        var tracker = FloatingCursorTracker()
        tracker.begin(x: 100, y: 100)

        var totalHorizontal = 0
        var totalVertical = 0
        var x = 100.0
        var y = 100.0
        for _ in 0..<10 {
            x += 6.0
            y -= 4.0
            let steps = tracker.update(
                x: x, y: y,
                horizontalStep: 6, verticalStep: 14,
                requireVerticalDominance: true)
            totalHorizontal += steps.horizontal
            totalVertical += steps.vertical
        }

        #expect(totalHorizontal == 10)
        #expect(totalVertical == 0)
        #expect(!tracker.movedVertically)
    }

    @Test func slowVerticalDragWithAlternatingHorizontalJitterSendsUpKeys() {
        var tracker = FloatingCursorTracker()
        tracker.begin(x: 100, y: 100)

        var totalHorizontal = 0
        var totalVertical = 0
        var x = 100.0
        var y = 100.0
        for i in 0..<40 {
            x += (i % 2 == 0) ? 1.0 : -1.0
            y -= 1.5 // 60 pt total upward drag with 40 samples of ±1 pt X jitter
            let steps = tracker.update(
                x: x, y: y,
                horizontalStep: 8, verticalStep: 16,
                requireVerticalDominance: true)
            totalHorizontal += steps.horizontal
            totalVertical += steps.vertical
        }

        #expect(totalHorizontal == 0)
        #expect(totalVertical == -3)
        #expect(tracker.movedVertically)
    }

    @Test func backAndForthHorizontalScrubPauseDriftStillBlocksVertical() {
        var tracker = FloatingCursorTracker()
        tracker.begin(x: 100, y: 100)

        var totalVertical = 0
        var x = 100.0
        var y = 100.0
        // Scrub left 40 pt, then back right 40 pt (netX returns to 0).
        for _ in 0..<5 {
            x -= 8.0
            totalVertical += tracker.update(x: x, y: y, horizontalStep: 8, verticalStep: 16).vertical
        }
        for _ in 0..<5 {
            x += 8.0
            totalVertical += tracker.update(x: x, y: y, horizontalStep: 8, verticalStep: 16).vertical
        }
        // Pause and drift up 16 pt.
        for _ in 0..<4 {
            y -= 4.0
            totalVertical += tracker.update(x: x, y: y, horizontalStep: 8, verticalStep: 16).vertical
        }

        #expect(totalVertical == 0)
        #expect(!tracker.movedVertically)
    }

    @Test func verticalDragInNormalBufferThenHorizontalAdjustmentWorks() {
        var tracker = FloatingCursorTracker()
        tracker.begin(x: 100, y: 100)

        // Deliberate upward drag with slight horizontal wobble.
        let up = tracker.update(
            x: 102, y: 84,
            horizontalStep: 8, verticalStep: 16,
            requireVerticalDominance: true)
        #expect(up == .init(horizontal: 0, vertical: -1))
        #expect(tracker.movedVertically)

        // Once vertical mode is engaged, horizontal and further vertical steps work freely.
        let left = tracker.update(
            x: 94, y: 84,
            horizontalStep: 8, verticalStep: 16,
            requireVerticalDominance: true)
        #expect(left == .init(horizontal: -1, vertical: 0))

        let down = tracker.update(
            x: 94, y: 100,
            horizontalStep: 8, verticalStep: 16,
            requireVerticalDominance: true)
        #expect(down == .init(horizontal: 0, vertical: 1))
    }

    @Test func alternateBufferAllowsVerticalAfterHorizontalScrub() {
        var tracker = FloatingCursorTracker()
        tracker.begin(x: 100, y: 100)

        let left = tracker.update(
            x: 68, y: 100,
            horizontalStep: 8, verticalStep: 16,
            requireVerticalDominance: false)
        #expect(left == .init(horizontal: -4, vertical: 0))

        let up = tracker.update(
            x: 68, y: 84,
            horizontalStep: 8, verticalStep: 16,
            requireVerticalDominance: false)
        #expect(up == .init(horizontal: 0, vertical: -1))
    }

    @Test func horizontalDragSuppressesMinorVerticalWobble() {
        var tracker = FloatingCursorTracker()
        tracker.begin(x: 0, y: 100)

        var totalHorizontal = 0
        var totalVertical = 0
        var x = 0.0
        var y = 100.0
        for _ in 0..<25 {
            x += 6.0
            y -= 1.0 // 25pt total drift, but minor wobble per horizontal sample
            let steps = tracker.update(x: x, y: y, horizontalStep: 6, verticalStep: 14)
            totalHorizontal += steps.horizontal
            totalVertical += steps.vertical
        }

        #expect(totalHorizontal == 25)
        #expect(totalVertical == 0)
        #expect(!tracker.movedVertically)
    }

    @Test func verticalDragSuppressesMinorHorizontalWobble() {
        var tracker = FloatingCursorTracker()
        tracker.begin(x: 100, y: 100)

        var totalHorizontal = 0
        var totalVertical = 0
        var x = 100.0
        var y = 100.0
        for _ in 0..<10 {
            x += 0.5
            y += 7.0
            let steps = tracker.update(x: x, y: y, horizontalStep: 6, verticalStep: 14)
            totalHorizontal += steps.horizontal
            totalVertical += steps.vertical
        }

        #expect(totalHorizontal == 0)
        #expect(totalVertical == 5)
        #expect(tracker.movedVertically)
    }

    @Test func directionReversalClearsOppositeRemainder() {
        var tracker = FloatingCursorTracker()
        tracker.begin(x: 50, y: 50)

        // Move almost a full step down (+12 of 14), then reverse up by -14.
        let initial = tracker.update(x: 50, y: 62, horizontalStep: 6, verticalStep: 14)
        #expect(initial == .zero)
        let reversed = tracker.update(x: 50, y: 48, horizontalStep: 6, verticalStep: 14)
        #expect(reversed == .init(horizontal: 0, vertical: -1))
    }

    @Test func capsStepsPerUpdateAndIgnoresNonFiniteInput() {
        var tracker = FloatingCursorTracker()
        tracker.begin(x: 0, y: 0)

        let huge = tracker.update(x: 0, y: -1000, horizontalStep: 6, verticalStep: 14)
        #expect(huge == .init(horizontal: 0, vertical: -FloatingCursorTracker.maxStepsPerUpdate))

        let nanSteps = tracker.update(x: .nan, y: 10)
        #expect(nanSteps == .zero)
        let infSteps = tracker.update(x: 10, y: .infinity)
        #expect(infSteps == .zero)

        tracker.end()
        #expect(!tracker.isActive)
        #expect(!tracker.movedVertically)
        let afterEnd = tracker.update(x: 100, y: 100)
        #expect(afterEnd == .zero)
    }

    @Test func pointerDragMotionFilterDeduplicatesByCellOrPixel() {
        var filter = PointerDragMotionFilter()
        filter.recordPress(cell: Position(col: 2, row: 3), pixels: Position(col: 20, row: 30))

        // Same cell, different pixel: ignored in cell mode, reported in pixel mode.
        let sameCellMode = filter.shouldReportMove(cell: Position(col: 2, row: 3), pixels: Position(col: 21, row: 30), isPixelProtocol: false)
        #expect(!sameCellMode)
        let sameCellPixel = filter.shouldReportMove(cell: Position(col: 2, row: 3), pixels: Position(col: 21, row: 30), isPixelProtocol: true)
        #expect(sameCellPixel)
        let samePixelAgain = filter.shouldReportMove(cell: Position(col: 2, row: 3), pixels: Position(col: 21, row: 30), isPixelProtocol: true)
        #expect(!samePixelAgain)

        // Moving to a new cell reports once.
        let movedCell = filter.shouldReportMove(cell: Position(col: 2, row: 4), pixels: Position(col: 21, row: 45), isPixelProtocol: false)
        #expect(movedCell)
        let movedSameCell = filter.shouldReportMove(cell: Position(col: 2, row: 4), pixels: Position(col: 22, row: 46), isPixelProtocol: false)
        #expect(!movedSameCell)

        filter.reset()
        #expect(filter.lastCell == nil)
        #expect(filter.lastPixels == nil)
    }
}
