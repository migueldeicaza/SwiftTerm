//
//  KittyHiddenAnimationTests.swift
//
import Foundation
import Testing

@testable import SwiftTerm

struct KittyHiddenAnimationTests {
    private final class TrackingDelegate: TerminalDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private var _frameChangedCount = 0

        var frameChangedCount: Int {
            lock.withLock { _frameChangedCount }
        }

        func send(source: Terminal, data: ArraySlice<UInt8>) {}

        func kittyGraphicsAnimationFrameChanged(source: Terminal) {
            lock.withLock { _frameChangedCount += 1 }
        }
    }

    /// Sends a 1x1 image with two frames (red / green) and starts animation.
    private func addAnimatedImage(
        _ t: Terminal,
        id: UInt32 = 1,
        gapMs: UInt32 = 40,
        loopValue: UInt32 = 1,
        playbackState: Int = 3
    ) {
        t.feed(text: "\u{1b}_Ga=t,f=24,s=1,v=1,i=\(id),q=2;/wAA\u{1b}\\")
        t.feed(text: "\u{1b}_Ga=f,f=24,s=1,v=1,i=\(id),z=\(gapMs),q=2;AP8A\u{1b}\\")
        t.feed(text: "\u{1b}_Ga=a,i=\(id),r=1,z=\(gapMs),s=\(playbackState),v=\(loopValue),q=2\u{1b}\\")
    }

    private func withLockedTerminal(
        cols: Int = 20,
        rows: Int = 10,
        scrollback: Int = 500,
        imageIdsToStop: [UInt32] = [1],
        _ body: (Terminal) -> Void
    ) {
        let (t, _) = TerminalTestHarness.makeTerminal(
            cols: cols,
            rows: rows,
            scrollback: scrollback)
        t.terminalLock.withLock {
            defer {
                for id in imageIdsToStop {
                    t.feed(text: "\u{1b}_Ga=a,i=\(id),s=1,q=2\u{1b}\\")
                }
            }
            body(t)
        }
    }

    private func updatesInFourSeconds(
        _ t: Terminal,
        startingAt start: UInt64 = 1_000_000_000
    ) -> Int {
        var now = start
        var updates = 0
        t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: now)
        for _ in 0..<100 {
            now += 40_000_000
            t.clearUpdateRange()
            t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: now)
            if t.getUpdateRange() != nil { updates += 1 }
        }
        return updates
    }

    private func currentFrameIndex(_ t: Terminal, imageId: UInt32 = 1) -> Int? {
        t.kittyGraphicsState.imagesById[imageId]?.animation?.currentIndex
    }

    private func currentLoop(_ t: Terminal, imageId: UInt32 = 1) -> UInt32? {
        t.kittyGraphicsState.imagesById[imageId]?.animation?.currentLoop
    }

    private func contentGeneration(_ t: Terminal, imageId: UInt32 = 1) -> UInt64? {
        t.kittyGraphicsState.imagesById[imageId]?.contentGeneration
    }

    private func writePlaceholder(
        _ t: Terminal,
        imageId: UInt32 = 1,
        placementId: UInt32? = nil,
        diacritics: String = "\u{0305}\u{0305}"
    ) {
        var sgr = "\u{1b}[38;5;\(imageId)m"
        if let placementId {
            sgr += "\u{1b}[58;5;\(placementId)m"
        }
        t.feed(text: "\(sgr)\u{10EEEE}\(diacritics)\u{1b}[0m")
    }

    // 1. Scrolled into scrollback -> paused, frame/generation unchanged, short first retry then 250 ms poll
    @Test func imageInScrollback() {
        withLockedTerminal { t in
            addAnimatedImage(t)
            t.feed(text: "\u{1b}_Ga=p,i=1,c=1,r=1,q=2\u{1b}\\")
            for line in 0..<50 { t.feed(text: "\(line)\r\n") }

            let initialFrame = currentFrameIndex(t)
            let initialGen = contentGeneration(t)
            let firstDeadline = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: 1_000_000_000)
            #expect(firstDeadline == 1_000_000_000 + Terminal.kittyHiddenAnimationFirstRetryIntervalNanoseconds)
            let secondDeadline = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: 1_040_000_000)
            #expect(secondDeadline == 1_040_000_000 + Terminal.kittyHiddenAnimationPollIntervalNanoseconds)
            #expect(updatesInFourSeconds(t) == 0)
            #expect(currentFrameIndex(t) == initialFrame)
            #expect(contentGeneration(t) == initialGen)
        }
    }

    // 2. Scroll back to image -> resumes without burning finite loops; stays finished after maxLoops
    @Test func imageInScrollbackResumesWithoutBurningLoops() {
        withLockedTerminal { t in
            // v=3 => maxLoops = 2 (plays frames 0 -> 1 -> 0 -> 1, then stops)
            addAnimatedImage(t, id: 1, gapMs: 40, loopValue: 3)
            t.feed(text: "\u{1b}_Ga=p,i=1,c=1,r=1,q=2\u{1b}\\")
            let placementRow = t.kittyGraphicsState.placementsByKey.values.first!.row

            for line in 0..<50 { t.feed(text: "\(line)\r\n") }
            #expect(t.buffer.yDisp > placementRow)

            #expect(updatesInFourSeconds(t, startingAt: 1_000_000_000) == 0)
            #expect(currentFrameIndex(t) == 0)
            #expect(currentLoop(t) == 0)

            // Scroll back via yDisp (not yBase)
            t.setViewYDisp(placementRow)
            let t0: UInt64 = 10_000_000_000
            #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t0) == t0 + 40_000_000)

            t.clearUpdateRange()
            _ = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t0 + 40_000_000)
            #expect(t.getUpdateRange() != nil)
            #expect(currentFrameIndex(t) == 1)
            #expect(currentLoop(t) == 0)

            t.clearUpdateRange()
            _ = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t0 + 80_000_000)
            #expect(t.getUpdateRange() != nil)
            #expect(currentFrameIndex(t) == 0)
            #expect(currentLoop(t) == 1)

            t.clearUpdateRange()
            _ = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t0 + 120_000_000)
            #expect(t.getUpdateRange() != nil)
            #expect(currentFrameIndex(t) == 1)
            #expect(currentLoop(t) == 1)

            // Next wrap completes maxLoops == 2 and stops scheduling.
            t.clearUpdateRange()
            let doneDeadline = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t0 + 160_000_000)
            #expect(t.getUpdateRange() == nil)
            #expect(doneDeadline == nil)
            #expect(currentLoop(t) == 2)

            // Appending another frame after completion must keep the animation finished.
            t.feed(text: "\u{1b}_Ga=f,f=24,s=1,v=1,i=1,z=40,q=2;AAD/\u{1b}\\")
            #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t0 + 200_000_000) == nil)
            #expect(currentFrameIndex(t) == 1)
        }
    }

    // 3. Final frame of a finite loop scrolls offscreen before its deadline -> completes cleanly without redraw
    @Test func finalFrameGoesOffscreenBeforeItsDeadline() {
        withLockedTerminal(cols: 20, rows: 10, scrollback: 10) { t in
            t.updatePixelGeometry(cellWidth: 10, cellHeight: 20)
            addAnimatedImage(t, id: 1, gapMs: 40, loopValue: 2) // maxLoops = 1
            t.feed(text: "\u{1b}_Ga=p,i=1,c=1,r=1,C=1,q=2\u{1b}\\")
            let start: UInt64 = 1_000_000_000
            _ = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: start)
            _ = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: start + 40_000_000)
            #expect(currentFrameIndex(t) == 1)

            // Scroll offscreen during final frame.
            t.feed(text: String(repeating: "\r\n", count: 10))
            #expect(t.buffer.yDisp == 1)
            t.clearUpdateRange()

            // Before final frame expires, schedules exact completion deadline (not 250 ms poll).
            #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: start + 60_000_000)
                == start + 80_000_000)
            #expect(t.getUpdateRange() == nil)
            #expect(currentLoop(t) == 0)

            // At final frame deadline while still hidden: persists completion without redraw and stops.
            let end = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: start + 80_000_000)
            #expect(end == nil)
            #expect(t.getUpdateRange() == nil)
            #expect(currentLoop(t) == 1)

            // Scrolling back and appending a frame keeps the completed animation finished.
            t.setViewYDisp(0)
            t.feed(text: "\u{1b}_Ga=f,f=24,s=1,v=1,i=1,z=40,q=2;AAD/\u{1b}\\")
            #expect(t.kittyGraphicsState.imagesById[1]?.animation?.frames.count == 3)
            #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: start + 120_000_000) == nil)
            #expect(currentFrameIndex(t) == 1)
        }
    }

    // 4. Virtual placement with placeholder erased via CSI H CSI J and CSI 2 J
    @Test func erasedPlaceholder() {
        withLockedTerminal { t in
            addAnimatedImage(t)
            t.feed(text: "\u{1b}_Ga=p,U=1,i=1,c=1,r=1,q=2\u{1b}\\")
            writePlaceholder(t, imageId: 1)
            // Observe it while visible, then erase placeholders.
            _ = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: 500_000_000)
            t.feed(text: "\u{1b}[H\u{1b}[J")

            let initialFrame = currentFrameIndex(t)
            let firstDeadline = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: 1_000_000_000)
            #expect(firstDeadline == 1_000_000_000 + Terminal.kittyHiddenAnimationFirstRetryIntervalNanoseconds)
            let secondDeadline = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: 1_040_000_000)
            #expect(secondDeadline == 1_040_000_000 + Terminal.kittyHiddenAnimationPollIntervalNanoseconds)
            #expect(updatesInFourSeconds(t) == 0)
            #expect(currentFrameIndex(t) == initialFrame)
        }
    }

    @Test func erasedPlaceholderViaED2() {
        withLockedTerminal { t in
            addAnimatedImage(t)
            t.feed(text: "\u{1b}_Ga=p,U=1,i=1,c=1,r=1,q=2\u{1b}\\")
            writePlaceholder(t, imageId: 1)
            _ = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: 500_000_000)
            t.feed(text: "\u{1b}[2J")

            // After #925, ED 2 retains virtual placements; animation must pause while hidden.
            #expect(!t.kittyGraphicsState.placementsByKey.isEmpty)
            let firstDeadline = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: 1_000_000_000)
            #expect(firstDeadline == 1_000_000_000 + Terminal.kittyHiddenAnimationFirstRetryIntervalNanoseconds)
            let secondDeadline = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: 1_040_000_000)
            #expect(secondDeadline == 1_040_000_000 + Terminal.kittyHiddenAnimationPollIntervalNanoseconds)
            #expect(updatesInFourSeconds(t) == 0)
        }
    }

    // 5. Rewriting placeholders resumes animation (explicit placement ID & bare U+10EEEE)
    @Test func rewrittenPlaceholderResumesAnimation() {
        withLockedTerminal { t in
            addAnimatedImage(t)
            t.feed(text: "\u{1b}_Ga=p,U=1,i=1,p=7,c=2,r=1,q=2\u{1b}\\")
            writePlaceholder(t, imageId: 1, placementId: 7)
            t.feed(text: "\u{1b}[H\u{1b}[J")
            #expect(updatesInFourSeconds(t, startingAt: 1_000_000_000) == 0)

            // Wrong placement ID keeps animation paused.
            writePlaceholder(t, imageId: 1, placementId: 8)
            #expect(updatesInFourSeconds(t, startingAt: 10_000_000_000) == 0)

            // Matching placement ID resumes animation.
            t.feed(text: "\u{1b}[H\u{1b}[J")
            writePlaceholder(t, imageId: 1, placementId: 7)
            let t0: UInt64 = 20_000_000_000
            #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t0) == t0 + 40_000_000)
            t.clearUpdateRange()
            _ = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t0 + 40_000_000)
            #expect(t.getUpdateRange() != nil)
            #expect(currentFrameIndex(t) == 1)

            // Bare U+10EEEE (no diacritics, no underline placement ID) also resumes.
            // Because `frameShownAtNanoseconds` stayed at t0 + 40 ms while hidden,
            // `t1` immediately advances frame 1 -> 0, and `t1 + 40 ms` advances 0 -> 1.
            t.feed(text: "\u{1b}[H\u{1b}[J")
            #expect(updatesInFourSeconds(t, startingAt: 30_000_000_000) == 0)
            writePlaceholder(t, imageId: 1, placementId: nil, diacritics: "")
            let t1: UInt64 = 40_000_000_000
            t.clearUpdateRange()
            #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t1) == t1 + 40_000_000)
            #expect(t.getUpdateRange() != nil)
            #expect(currentFrameIndex(t) == 0)
            t.clearUpdateRange()
            _ = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t1 + 40_000_000)
            #expect(t.getUpdateRange() != nil)
            #expect(currentFrameIndex(t) == 1)
        }
    }

    // 6. Overwriting an adjacent placeholder with ASCII drops coordinate inheritance and resumes
    @Test func asciiOverwriteBreakingPlaceholderInheritanceResumesAnimation() {
        withLockedTerminal { t in
            t.updatePixelGeometry(cellWidth: 10, cellHeight: 20)
            addAnimatedImage(t)
            t.feed(text: "\u{1b}_Ga=p,U=1,i=1,c=1,r=1,q=2\u{1b}\\")
            // First placeholder has row=0, col=1 (diacritics 0x0305, 0x030D -> out of bounds for c=1).
            // Second bare placeholder inherits (row=0, col=2 -> also out of bounds).
            t.feed(text: "\u{1b}[38;5;1m\u{10EEEE}\u{0305}\u{030D}\u{10EEEE}\u{1b}[0m")
            #expect(updatesInFourSeconds(t, startingAt: 1_000_000_000) == 0)

            // Overwrite column 0 with ordinary ASCII 'X': column 1 drops inheritance -> (0, 0) valid!
            t.feed(text: "\rX")
            let t0: UInt64 = 10_000_000_000
            #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t0) == t0 + 40_000_000)
            t.clearUpdateRange()
            _ = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t0 + 40_000_000)
            #expect(t.getUpdateRange() != nil)
            #expect(currentFrameIndex(t) == 1)
        }
    }

    // 7. Virtual placeholder in empty aspect-fit margin does not animate
    @Test func virtualPlaceholderEmptyMarginDoesNotAnimate() {
        withLockedTerminal { t in
            t.updatePixelGeometry(cellWidth: 10, cellHeight: 20)
            addAnimatedImage(t)
            // 1x1 image in a 10x1 virtual placement (100x20 px -> 20x20 centered at x=[40, 60], cols 4..5).
            t.feed(text: "\u{1b}_Ga=p,U=1,i=1,c=10,r=1,q=2\u{1b}\\")
            // Column 0 placeholder (row=0, col=0) falls in the empty left margin.
            writePlaceholder(t, imageId: 1, diacritics: "\u{0305}\u{0305}")
            #expect(t.visibleKittyPlaceholderPlacements(
                snapshot: t.kittyGraphicsRenderSnapshot(), cellWidth: 10, cellHeight: 20
            ).isEmpty)
            let t0: UInt64 = 1_000_000_000
            #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t0)
                == t0 + Terminal.kittyHiddenAnimationPollIntervalNanoseconds)
            #expect(updatesInFourSeconds(t, startingAt: t0) == 0)

            // Column 4 placeholder (row=0, col=4 -> diacritic index 4 is U+0312) intersects the image.
            t.feed(text: "\u{1b}[H\u{1b}[J")
            writePlaceholder(t, imageId: 1, diacritics: "\u{0305}\u{0312}")
            #expect(t.visibleKittyPlaceholderPlacements(
                snapshot: t.kittyGraphicsRenderSnapshot(), cellWidth: 10, cellHeight: 20
            ).count == 1)
            let t1: UInt64 = 10_000_000_000
            #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t1) == t1 + 40_000_000)
            t.clearUpdateRange()
            _ = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t1 + 40_000_000)
            #expect(t.getUpdateRange() != nil)
            #expect(currentFrameIndex(t) == 1)
        }
    }

    // 8. Multiple virtual placements: select first matching in render order before clipping
    @Test func chooseFirstMatchingVirtualPlacementBeforeClipping() {
        withLockedTerminal(cols: 20, rows: 10, scrollback: 10) { t in
            t.updatePixelGeometry(cellWidth: 10, cellHeight: 20)
            t.feed(text: "\u{1b}_Ga=t,f=24,s=1,v=1,i=1,q=2;/wAA\u{1b}\\")
            t.feed(text: "\u{1b}_Ga=f,f=24,s=1,v=1,i=1,z=40,q=2;AP8A\u{1b}\\")
            // Lower z-index wins even though that placement was added last.
            t.feed(text: "\u{1b}_Ga=p,i=1,p=2,U=1,c=1,r=1,z=2,q=2\u{1b}\\")
            t.feed(text: "\u{1b}_Ga=p,i=1,p=1,U=1,c=10,r=1,z=1,q=2\u{1b}\\")
            writePlaceholder(t, imageId: 1)
            t.feed(text: "\u{1b}_Ga=a,i=1,r=1,z=40,s=3,v=1,q=2\u{1b}\\")
            func drawn() -> Int {
                t.visibleKittyPlaceholderPlacements(
                    snapshot: t.kittyGraphicsRenderSnapshot(), cellWidth: 10, cellHeight: 20
                ).count
            }
            #expect(t.kittyGraphicsRenderSnapshot().placements.map(\.placementId) == [1, 2])
            #expect(drawn() == 0)
            let start: UInt64 = 1_000_000_000
            let deadline = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: start)
            #expect(deadline == start + Terminal.kittyHiddenAnimationPollIntervalNanoseconds)
            t.clearUpdateRange()
            _ = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: start + 250_000_000)
            #expect(t.getUpdateRange() == nil)
            // Specify placement 2: its first cell contains image pixels.
            t.feed(text: "\r")
            writePlaceholder(t, imageId: 1, placementId: 2)
            #expect(drawn() == 1)
            let resumed = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: start + 500_000_000)
            #expect(resumed == start + 540_000_000)
        }
    }

    // 9. Virtual placement snapshot row preserves PR #973's store.row(of:) after scrollback drop
    @Test func virtualSnapshotRowAfterScrollbackDropsOneRow() {
        withLockedTerminal(cols: 20, rows: 10, scrollback: 10) { t in
            t.updatePixelGeometry(cellWidth: 10, cellHeight: 20)
            t.feed(text: "\u{1b}_Ga=t,f=24,s=1,v=1,i=1,q=2;/wAA\u{1b}\\")
            t.feed(text: "\u{1b}_Ga=p,U=1,i=1,p=1,c=1,r=1,q=2\u{1b}\\")
            t.feed(text: String(repeating: "\r\n", count: 20))
            #expect(t.kittyGraphicsState.active.droppedRows == 1)
            #expect(t.buffer.yDisp == 10)
            #expect(t.kittyGraphicsRenderSnapshot().placements.first?.geometry.row == -11)
        }
    }

    // 10. Virtual placement placeholder scrolled into scrollback -> paused; scrolled back -> resumes
    @Test func virtualPlaceholderScrollbackPauseAndResume() {
        withLockedTerminal { t in
            addAnimatedImage(t)
            t.feed(text: "\u{1b}_Ga=p,U=1,i=1,c=1,r=1,q=2\u{1b}\\")
            let placeholderRow = t.buffer.y + t.buffer.yBase
            writePlaceholder(t, imageId: 1)

            for line in 0..<50 { t.feed(text: "\(line)\r\n") }
            #expect(updatesInFourSeconds(t, startingAt: 1_000_000_000) == 0)
            #expect(currentFrameIndex(t) == 0)

            t.setViewYDisp(placeholderRow)
            let t0: UInt64 = 10_000_000_000
            #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t0) == t0 + 40_000_000)
            t.clearUpdateRange()
            _ = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t0 + 40_000_000)
            #expect(t.getUpdateRange() != nil)
            #expect(currentFrameIndex(t) == 1)
        }
    }

    // 11. Multi-row placement partially overlapping top or bottom of viewport
    @Test func multiRowPlacementPartialOverlap() {
        let rows = 10
        withLockedTerminal(cols: 20, rows: rows) { t in
            addAnimatedImage(t)
            for line in 0..<25 { t.feed(text: "\(line)\r\n") }
            t.feed(text: "\u{1b}[1;1H")
            t.feed(text: "\u{1b}_Ga=p,i=1,c=1,r=3,C=1,q=2\u{1b}\\")
            let placementRow = t.kittyGraphicsState.placementsByKey.values.first!.row
            #expect(placementRow >= rows)
            t.feed(text: "\u{1b}[\(rows);1H")
            for line in 0..<5 { t.feed(text: "after-\(line)\r\n") }

            // Placement occupies placementRow ..< placementRow + 3.
            // yDisp = placementRow + 2 overlaps row placementRow + 2 -> visible.
            t.setViewYDisp(placementRow + 2)
            let now: UInt64 = 1_000_000_000
            #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: now) == now + 40_000_000)

            // yDisp = placementRow + 3 -> fully above viewport -> paused (short first retry, preserved until it fires, then 250 ms).
            t.setViewYDisp(placementRow + 3)
            let retry1 = now + 40_000_000 + Terminal.kittyHiddenAnimationFirstRetryIntervalNanoseconds
            #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: now + 40_000_000) == retry1)
            #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: now + 60_000_000) == retry1)
            #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: retry1)
                == retry1 + Terminal.kittyHiddenAnimationPollIntervalNanoseconds)
            #expect(currentFrameIndex(t) == 0)

            // yDisp = placementRow - (rows - 1) overlaps placementRow (bottom edge) -> visible.
            t.setViewYDisp(placementRow - (rows - 1))
            #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: now + 80_000_000)
                == now + 80_000_000 + 40_000_000)
            #expect(currentFrameIndex(t) == 1)

            // yDisp = placementRow - rows -> fully below viewport -> paused (short first retry, then 250 ms after it fires).
            t.setViewYDisp(placementRow - rows)
            t.clearUpdateRange()
            let retry2 = now + 160_000_000 + Terminal.kittyHiddenAnimationFirstRetryIntervalNanoseconds
            #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: now + 160_000_000) == retry2)
            #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: now + 200_000_000)
                == now + 200_000_000 + Terminal.kittyHiddenAnimationPollIntervalNanoseconds)
            #expect(t.getUpdateRange() == nil)
            #expect(currentFrameIndex(t) == 1)
        }
    }

    // 12. Relative placement visibility: resolved position, pinned-at-bottom scroll, static parent move
    @Test func relativePlacementVisibilityFollowsResolvedPosition() {
        withLockedTerminal(cols: 20, rows: 10, scrollback: 500, imageIdsToStop: [2]) { t in
            // Static parent image 1 at row 0.
            t.feed(text: "\u{1b}_Ga=T,f=24,s=1,v=1,i=1,p=1,c=1,r=1,C=1,q=2;/wAA\u{1b}\\")
            // Animated child image 2 placed relative to parent with V=15 (below viewport [0, 10)).
            addAnimatedImage(t, id: 2, gapMs: 40)
            t.feed(text: "\u{1b}_Ga=p,i=2,p=1,P=1,Q=1,V=15,c=1,r=1,C=1,q=2\u{1b}\\")

            // Initially offscreen below viewport -> paused.
            #expect(updatesInFourSeconds(t, startingAt: 1_000_000_000) == 0)
            #expect(currentFrameIndex(t, imageId: 2) == 0)

            // Ordinary pinned-at-bottom output scrolls yDisp/yBase to 6 -> child reaches screen row 9 -> visible!
            t.feed(text: String(repeating: "\r\n", count: 15))
            #expect(t.buffer.yDisp == 6)
            let t0: UInt64 = 10_000_000_000
            #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t0) == t0 + 40_000_000)
            t.clearUpdateRange()
            _ = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t0 + 40_000_000)
            #expect(t.getUpdateRange() != nil)
            #expect(currentFrameIndex(t, imageId: 2) == 1)

            // Moving a static parent via `a=p` brings an offscreen animated child into view.
            // Place child 3 relative to parent 1 at V=-5 (parent at row 0 => child at row -5, offscreen).
            t.setViewYDisp(0)
            addAnimatedImage(t, id: 3, gapMs: 40)
            t.feed(text: "\u{1b}_Ga=p,i=3,p=1,P=1,Q=1,V=-5,c=1,r=1,C=1,q=2\u{1b}\\")
            // Both image 2 (row 15) and image 3 (row -5) are outside viewport [0, 10).
            #expect(updatesInFourSeconds(t, startingAt: 20_000_000_000) == 0)
            #expect(currentFrameIndex(t, imageId: 3) == 0)

            // Replace static parent (i=1, p=1) at cursor row (yBase == 6): child 3 moves to row 1 (in [0, 10))!
            t.feed(text: "\u{1b}[1;1H")
            t.feed(text: "\u{1b}_Ga=p,i=1,p=1,c=1,r=1,C=1,q=2\u{1b}\\")
            t.setViewYDisp(0)
            let t1: UInt64 = 30_000_000_000
            #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t1) == t1 + 40_000_000)
            t.clearUpdateRange()
            _ = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t1 + 40_000_000)
            #expect(t.getUpdateRange() != nil)
            #expect(currentFrameIndex(t, imageId: 3) == 1)
            t.feed(text: "\u{1b}_Ga=d,d=I,i=3,q=2\u{1b}\\")

            // Adding a visible normal placement while relative placement is offscreen keeps it visible.
            t.setViewYDisp(0)
            #expect(updatesInFourSeconds(t, startingAt: 40_000_000_000) == 0)
            t.feed(text: "\u{1b}_Ga=p,i=2,p=2,c=1,r=1,C=1,q=2\u{1b}\\")
            t.setViewYDisp(t.buffer.yBase)
            let t2: UInt64 = 50_000_000_000
            #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t2) == t2 + 40_000_000)
        }
    }

    // 13. .runningWait (s=2) at its last playable frame stops polling both visible and hidden
    @Test func runningWaitAtLastFrameStopsPolling() {
        withLockedTerminal { t in
            addAnimatedImage(t, id: 1, gapMs: 40, loopValue: 1, playbackState: 2)
            t.feed(text: "\u{1b}_Ga=p,i=1,c=1,r=1,C=1,q=2\u{1b}\\")

            let t0: UInt64 = 1_000_000_000
            #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t0) == t0 + 40_000_000)
            // Advance to last frame (frame 1): no next frame available under s=2 -> returns nil immediately.
            let atLast = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t0 + 40_000_000)
            #expect(currentFrameIndex(t) == 1)
            #expect(atLast == nil)

            // Even after scrolling offscreen, must NOT poll at 250 ms while waiting for frames.
            for line in 0..<50 { t.feed(text: "\(line)\r\n") }
            #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t0 + 80_000_000) == nil)

            // Scroll back and append frame 3 -> resumes cleanly.
            t.setViewYDisp(0)
            t.feed(text: "\u{1b}_Ga=f,f=24,s=1,v=1,i=1,z=40,q=2;AAD/\u{1b}\\")
            let resumed = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t0 + 200_000_000)
            #expect(resumed == nil) // frame 1 already showed >40ms ago so advances to frame 2 (new last frame)
            #expect(currentFrameIndex(t) == 2)
        }
    }

    // 14. Single playable frame (root gap == 0, frame 2 gap == 40) does not redraw repeatedly
    @Test func singlePlayableFrameDoesNotRedrawRepeatedly() {
        withLockedTerminal { t in
            // Infinite loop: root gap stays 0 (default), frame 2 has gap 40.
            t.feed(text: "\u{1b}_Ga=t,f=24,s=1,v=1,i=1,q=2;/wAA\u{1b}\\")
            t.feed(text: "\u{1b}_Ga=f,f=24,s=1,v=1,i=1,z=40,q=2;AP8A\u{1b}\\")
            t.feed(text: "\u{1b}_Ga=p,i=1,c=1,r=1,C=1,q=2\u{1b}\\")
            t.feed(text: "\u{1b}_Ga=a,i=1,s=3,v=1,q=2\u{1b}\\")

            // Frame 0 has gap 0, so it immediately advances to frame 1 (1 redraw), then stops.
            t.clearUpdateRange()
            let t0: UInt64 = 1_000_000_000
            let deadline = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t0)
            #expect(currentFrameIndex(t) == 1)
            #expect(deadline == nil)

            // Subsequent steps produce 0 full-screen redraws.
            #expect(updatesInFourSeconds(t, startingAt: t0 + 40_000_000) == 0)

            // Giving root frame a positive gap resumes normal cycling.
            t.feed(text: "\u{1b}_Ga=a,i=1,r=1,z=40,q=2\u{1b}\\")
            let t1: UInt64 = 10_000_000_000
            #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t1) == t1 + 40_000_000)
            t.clearUpdateRange()
            _ = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t1 + 40_000_000)
            #expect(t.getUpdateRange() != nil)
            #expect(currentFrameIndex(t) == 0)
        }
    }

    // 15. Zero-duration frames do not consume the only loop of a finite animation
    @Test func zeroDurationFramesDoNotConsumeTheOnlyLoop() {
        withLockedTerminal(cols: 20, rows: 10, scrollback: 10) { t in
            t.feed(text: "\u{1b}_Ga=T,f=24,s=1,v=1,i=1,c=1,r=1,C=1,q=2;/wAA\u{1b}\\")
            t.feed(text: "\u{1b}_Ga=f,f=24,s=1,v=1,i=1,z=-1,q=2;AP8A\u{1b}\\")
            t.feed(text: "\u{1b}_Ga=a,i=1,s=3,v=2,q=2\u{1b}\\")
            func state() -> KittyGraphicsAnimation? { t.kittyGraphicsState.imagesById[1]?.animation }
            #expect(state()?.frames.map(\.gapMilliseconds) == [0, 0])
            let deadline = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: 1_000_000_000)
            #expect(deadline == nil)
            #expect(state()?.currentLoop == 0)
            // Set both gaps without restarting playback.
            t.feed(text: "\u{1b}_Ga=a,i=1,r=1,z=40,q=2\u{1b}\\")
            t.feed(text: "\u{1b}_Ga=a,i=1,r=2,z=40,q=2\u{1b}\\")
            let start = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: 2_000_000_000)
            #expect(start == 2_040_000_000)
            _ = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: 2_040_000_000)
            #expect(state()?.currentIndex == 1)
        }
    }

    // 16. Stored placement with an empty source crop neither animates nor triggers 250 ms polling
    @Test func emptySourceCropDoesNotAnimate() {
        withLockedTerminal { t in
            addAnimatedImage(t)
            // Register directly because `a=p` rejects out-of-bounds crops at ingress.
            t.registerKittyPlacement(
                imageId: 1,
                placementId: 1,
                parentImageId: nil,
                parentPlacementId: nil,
                parentOffsetH: 0,
                parentOffsetV: 0,
                pixelOffsetX: 0,
                pixelOffsetY: 0,
                col: 0,
                row: 0,
                cols: 1,
                rows: 1,
                zIndex: 0,
                isVirtual: false,
                sourceX: 10,
                sourceY: 0,
                sourceWidth: 1,
                sourceHeight: 1)
            #expect(!t.kittyGraphicsState.placementsByKey.isEmpty)
            #expect(t.kittyGraphicsRenderSnapshot().placements.isEmpty)
            let t0: UInt64 = 1_000_000_000
            #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t0) == nil)
            #expect(updatesInFourSeconds(t, startingAt: t0) == 0)
        }
    }

    // 17. Alternate screen switch pauses normal-screen animations and resumes on return
    @Test func alternateScreenPausesAndResumes() {
        withLockedTerminal { t in
            addAnimatedImage(t)
            t.feed(text: "\u{1b}_Ga=p,i=1,c=1,r=1,q=2\u{1b}\\")

            t.feed(text: "\u{1b}[?1049h")
            let altNow: UInt64 = 1_000_000_000
            t.clearUpdateRange()
            #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: altNow) == nil)
            #expect(t.getUpdateRange() == nil)
            #expect(t.kittyGraphicsState.primary.imagesById[1]?.animation?.currentIndex == 0)

            t.feed(text: "\u{1b}[?1049l")
            let primNow: UInt64 = 5_000_000_000
            #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: primNow) == primNow + 40_000_000)
            t.clearUpdateRange()
            _ = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: primNow + 40_000_000)
            #expect(t.getUpdateRange() != nil)
            #expect(currentFrameIndex(t) == 1)
        }
    }

    // 18. Mixed visible + hidden animated images
    @Test func mixedVisibleAndHiddenAnimations() {
        withLockedTerminal(imageIdsToStop: [1, 2, 3]) { t in
            // Hidden image 1 (fast 40 ms) scrolled into scrollback.
            addAnimatedImage(t, id: 1, gapMs: 40)
            t.feed(text: "\u{1b}_Ga=p,i=1,c=1,r=1,q=2\u{1b}\\")
            for line in 0..<50 { t.feed(text: "\(line)\r\n") }

            // Visible image 2 (fast 40 ms) on current screen.
            addAnimatedImage(t, id: 2, gapMs: 40)
            t.feed(text: "\u{1b}_Ga=p,i=2,c=1,r=1,C=1,q=2\u{1b}\\")

            let t0: UInt64 = 1_000_000_000
            #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t0) == t0 + 40_000_000)
            t.clearUpdateRange()
            #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t0 + 40_000_000) == t0 + 80_000_000)
            #expect(t.getUpdateRange() != nil)
            #expect(currentFrameIndex(t, imageId: 1) == 0)
            #expect(currentFrameIndex(t, imageId: 2) == 1)

            // Slow visible image 3 (5000 ms) + hidden image 1 -> caps poll deadline at 250 ms.
            t.feed(text: "\u{1b}_Ga=d,d=I,i=2,q=2\u{1b}\\")
            addAnimatedImage(t, id: 3, gapMs: 5000)
            t.feed(text: "\u{1b}_Ga=p,i=3,c=1,r=1,C=1,q=2\u{1b}\\")
            let t1: UInt64 = 2_000_000_000
            #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t1)
                == t1 + Terminal.kittyHiddenAnimationPollIntervalNanoseconds)
            #expect(currentFrameIndex(t, imageId: 1) == 0)
            #expect(currentFrameIndex(t, imageId: 3) == 0)
        }
    }

    // 19. Deleting placement (a=d,d=i) or image (a=d,d=I) stops 250 ms polling even when static placements remain
    @Test func deletedPlacementAndImageStopIdlePolling() {
        withLockedTerminal { t in
            // Keep a second static placement alive so `placementsByKey` stays non-empty.
            t.feed(text: "\u{1b}_Ga=T,f=24,s=1,v=1,i=99,c=1,r=1,C=1,q=2;/wAA\u{1b}\\")

            addAnimatedImage(t, id: 1, gapMs: 40)
            t.feed(text: "\u{1b}_Ga=p,i=1,c=1,r=1,q=2\u{1b}\\")
            for line in 0..<50 { t.feed(text: "\(line)\r\n") }
            #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: 1_000_000_000)
                == 1_000_000_000 + Terminal.kittyHiddenAnimationFirstRetryIntervalNanoseconds)
            #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: 1_040_000_000)
                == 1_040_000_000 + Terminal.kittyHiddenAnimationPollIntervalNanoseconds)

            // Delete only the placement (keeps image 1 in store, static image 99 still placed).
            t.feed(text: "\u{1b}_Ga=d,d=i,i=1,q=2\u{1b}\\")
            #expect(t.kittyGraphicsState.imagesById[1] != nil)
            #expect(!t.kittyGraphicsState.placementsByKey.isEmpty)
            #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: 2_000_000_000) == nil)

            // Re-place offscreen, confirm polling resumes, then delete the image itself.
            t.feed(text: "\u{1b}_Ga=p,i=1,c=1,r=1,q=2\u{1b}\\")
            for line in 0..<50 { t.feed(text: "\(line)\r\n") }
            #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: 3_000_000_000)
                == 3_000_000_000 + Terminal.kittyHiddenAnimationFirstRetryIntervalNanoseconds)
            #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: 3_040_000_000)
                == 3_040_000_000 + Terminal.kittyHiddenAnimationPollIntervalNanoseconds)

            t.feed(text: "\u{1b}_Ga=d,d=I,i=1,q=2\u{1b}\\")
            #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: 4_000_000_000) == nil)
        }
    }

    // 20. Live timer callback skips delegate notifications while hidden and notifies once visible again
    @Test func fireKittyAnimationTimerSkipsDelegateWhenHidden() {
        let delegate = TrackingDelegate()
        let terminal = Terminal(
            delegate: delegate,
            options: TerminalOptions(cols: 20, rows: 10, scrollback: 500))
        defer {
            terminal.terminalLock.withLock {
                terminal.feed(text: "\u{1b}_Ga=a,i=1,s=1,q=2\u{1b}\\")
            }
        }
        // Use 60,000 ms frame gaps so the background timer cannot race during test setup.
        let serialHidden: UInt64 = terminal.terminalLock.withLock {
            addAnimatedImage(terminal, id: 1, gapMs: 60_000)
            terminal.feed(text: "\u{1b}_Ga=p,i=1,c=1,r=1,q=2\u{1b}\\")
            for line in 0..<50 { terminal.feed(text: "\(line)\r\n") }
            terminal.clearUpdateRange()
            return terminal.kittyAnimationTimerSerial
        }
        let anchor = TerminalEventTime.now().uptimeNanoseconds
        // Firing at anchor + 120 s (future relative to wall clock) arms the 250 ms poll in the future,
        // preventing any background wakeup from stealing the serial before the next manual call.
        terminal.fireKittyAnimationTimer(
            serial: serialHidden,
            monotonicNanoseconds: anchor + 120_000_000_000)
        #expect(delegate.frameChangedCount == 0)
        #expect(terminal.terminalLock.withLock { terminal.getUpdateRange() } == nil)

        // Scroll back into view and re-arm under the lock to read a guaranteed-current serial.
        let serialVisible: UInt64 = terminal.terminalLock.withLock {
            let placementRow = terminal.kittyGraphicsState.placementsByKey.values.first!.row
            terminal.setViewYDisp(placementRow)
            terminal.feed(text: "\u{1b}_Ga=a,i=1,s=3,v=1,q=2\u{1b}\\")
            terminal.clearUpdateRange()
            return terminal.kittyAnimationTimerSerial
        }
        terminal.fireKittyAnimationTimer(
            serial: serialVisible,
            monotonicNanoseconds: anchor + 180_000_000_000)
        #expect(delegate.frameChangedCount == 1)

        let serialAfterResume: UInt64 = terminal.terminalLock.withLock {
            terminal.kittyAnimationTimerSerial
        }
        terminal.fireKittyAnimationTimer(
            serial: serialAfterResume,
            monotonicNanoseconds: anchor + 240_000_000_000)
        #expect(delegate.frameChangedCount == 2)
    }

    private final class CellSizeCountingDelegate: TerminalDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private var _cellSizeCallCount = 0
        var cellSize: (width: Int, height: Int)? = (10, 20)

        var cellSizeCallCount: Int {
            lock.withLock { _cellSizeCallCount }
        }

        func resetCellSizeCallCount() {
            lock.withLock { _cellSizeCallCount = 0 }
        }

        func send(source: Terminal, data: ArraySlice<UInt8>) {}

        func cellSizeInPixels(source: Terminal) -> (width: Int, height: Int)? {
            lock.withLock { _cellSizeCallCount += 1 }
            return cellSize
        }
    }

    // 21. Animation timer path must not call delegate.cellSizeInPixels while holding terminalLock
    @Test func timerPathUsesCachedCellSizeWithoutCallingDelegate() {
        let delegate = CellSizeCountingDelegate()
        let terminal = Terminal(
            delegate: delegate,
            options: TerminalOptions(cols: 20, rows: 10, scrollback: 100))
        defer {
            terminal.terminalLock.withLock {
                terminal.feed(text: "\u{1b}_Ga=a,i=1,s=1,q=2\u{1b}\\")
            }
        }
        let serial: UInt64 = terminal.terminalLock.withLock {
            addAnimatedImage(terminal, id: 1, gapMs: 60_000)
            // `a=p` queries cellSizeInPixels once on the ingress path and caches (10, 20).
            terminal.feed(text: "\u{1b}_Ga=p,U=1,i=1,c=10,r=1,q=2\u{1b}\\")
            writePlaceholder(terminal, imageId: 1, diacritics: "\u{0305}\u{0305}")
            delegate.resetCellSizeCallCount()

            // Empty left margin stays hidden using cached (10, 20) without calling delegate.
            let t0: UInt64 = 1_000_000_000
            #expect(terminal.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t0)
                == t0 + Terminal.kittyHiddenAnimationPollIntervalNanoseconds)
            #expect(delegate.cellSizeCallCount == 0)

            // Center column placeholder (col 4 -> U+0312) becomes visible using cached (10, 20).
            terminal.feed(text: "\u{1b}[H\u{1b}[J")
            writePlaceholder(terminal, imageId: 1, diacritics: "\u{0305}\u{0312}")
            #expect(terminal.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t0 + 1_000_000)
                == t0 + 1_000_000 + 60_000_000_000)
            #expect(delegate.cellSizeCallCount == 0)
            return terminal.kittyAnimationTimerSerial
        }

        // Live timer callback must also avoid invoking cellSizeInPixels.
        let anchor = TerminalEventTime.now().uptimeNanoseconds
        terminal.fireKittyAnimationTimer(
            serial: serial,
            monotonicNanoseconds: anchor + 120_000_000_000)
        #expect(delegate.cellSizeCallCount == 0)
    }

    // 22. Relative child animation keeps polling while parent image is mid-chunked retransmission
    @Test func relativeAnimationStaysPollingWhileParentRetransmitsInChunks() {
        withLockedTerminal(cols: 20, rows: 10, scrollback: 100, imageIdsToStop: [2]) { t in
            // Static parent image 1 at row 0, animated child image 2 at V=1 (row 1).
            t.feed(text: "\u{1b}_Ga=T,f=24,s=1,v=1,i=1,p=1,c=1,r=1,C=1,q=2;/wAA\u{1b}\\")
            addAnimatedImage(t, id: 2, gapMs: 40)
            t.feed(text: "\u{1b}_Ga=p,i=2,p=1,P=1,Q=1,V=1,c=1,r=1,C=1,q=2\u{1b}\\")

            let t0: UInt64 = 1_000_000_000
            #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t0) == t0 + 40_000_000)

            // Begin chunked retransmission of parent image 1 (m=1 invalidates old parent & placement).
            t.feed(text: "\u{1b}_Ga=t,f=24,s=1,v=2,i=1,m=1,q=2;/wAA\u{1b}\\")
            #expect(t.kittyGraphicsRenderSnapshot().placements.isEmpty)

            // Child 2 has an unresolved position -> treated as hidden (short first retry, then 250 ms poll, NOT nil).
            t.clearUpdateRange()
            let retryDeadline = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t0 + 40_000_000)
            #expect(retryDeadline == t0 + 40_000_000 + Terminal.kittyHiddenAnimationFirstRetryIntervalNanoseconds)
            #expect(t.getUpdateRange() == nil)
            let pollDeadline = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t0 + 80_000_000)
            #expect(pollDeadline == t0 + 80_000_000 + Terminal.kittyHiddenAnimationPollIntervalNanoseconds)
            #expect(t.getUpdateRange() == nil)
            #expect(currentFrameIndex(t, imageId: 2) == 0)

            // Complete parent retransmission and re-place static parent -> child 2 resumes immediately.
            t.feed(text: "\u{1b}_Gm=0,q=2;AP8A\u{1b}\\")
            t.feed(text: "\u{1b}_Ga=p,i=1,p=1,c=1,r=1,C=1,q=2\u{1b}\\")
            t.clearUpdateRange()
            let resumed = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t0 + 400_000_000)
            #expect(resumed == t0 + 440_000_000)
            #expect(t.getUpdateRange() != nil)
            #expect(currentFrameIndex(t, imageId: 2) == 1)
        }
    }

    // 23. Synchronized output preserves placeholder visibility mid-repaint and re-checks on end
    @Test func placeholderAnimationSurvivesSynchronizedOutputRepaint() {
        withLockedTerminal { t in
            addAnimatedImage(t, id: 1, gapMs: 40)
            t.feed(text: "\u{1b}_Ga=p,U=1,i=1,c=1,r=1,q=2\u{1b}\\")
            writePlaceholder(t, imageId: 1)

            let t0: UInt64 = 1_000_000_000
            #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t0) == t0 + 40_000_000)

            // Begin synchronized output (?2026h), erase placeholders, and tick before rewrite.
            t.feed(text: "\u{1b}[?2026h\u{1b}[H\u{1b}[J")
            #expect(t.synchronizedOutputActive)
            t.clearUpdateRange()
            let syncDeadline = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t0 + 40_000_000)
            // Must keep advancing during synchronized output rather than stalling for 250 ms.
            #expect(syncDeadline == t0 + 80_000_000)
            #expect(currentFrameIndex(t) == 1)

            // Rewrite placeholders and end synchronized output (?2026l): continues smoothly.
            writePlaceholder(t, imageId: 1)
            let serialBeforeEnd = t.kittyAnimationTimerSerial
            t.feed(text: "\u{1b}[?2026l")
            #expect(!t.synchronizedOutputActive)
            #expect(t.kittyAnimationTimerSerial > serialBeforeEnd)
            let afterEnd = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t0 + 80_000_000)
            #expect(afterEnd == t0 + 120_000_000)

            // Begin synchronized output, erase without rewriting, tick during sync, then end sync:
            // endSynchronizedOutput re-checks and transitions to hidden cleanly.
            t.feed(text: "\u{1b}[?2026h\u{1b}[H\u{1b}[J")
            _ = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t0 + 120_000_000)
            t.feed(text: "\u{1b}[?2026l")
            t.clearUpdateRange()
            let hiddenDeadline = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t0 + 200_000_000)
            #expect(hiddenDeadline == t0 + 200_000_000 + Terminal.kittyHiddenAnimationPollIntervalNanoseconds)
            #expect(t.getUpdateRange() == nil)
        }
    }

    // 24. Waiting (.runningWait / s=2) visible animations anchor frameShownAtNanoseconds so new frames aren't late
    @Test func runningWaitAnchorsFrameShownAtWhileVisible() {
        withLockedTerminal { t in
            // 1-frame animation started in s=2 (.runningWait) while visible.
            t.feed(text: "\u{1b}_Ga=T,f=24,s=1,v=1,i=1,c=1,r=1,C=1,q=2;/wAA\u{1b}\\")
            t.feed(text: "\u{1b}_Ga=a,i=1,r=1,z=40,s=2,q=2\u{1b}\\")

            // Visible waiting animation anchored frameShownAtNanoseconds immediately on start.
            #expect(t.kittyGraphicsState.imagesById[1]?.animation?.frameShownAtNanoseconds != nil)

            let t0: UInt64 = 1_000_000_000
            // Returns nil (no timer while waiting), and re-anchors frameShownAtNanoseconds to t0.
            #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t0) == nil)
            #expect(t.kittyGraphicsState.imagesById[1]?.animation?.frameShownAtNanoseconds == t0)

            // Frame 2 arrives after the 40 ms gap has already elapsed: because frameShownAtNanoseconds
            // was anchored when frame 1 was shown (not nil), a=f advances immediately to frame 2
            // instead of waiting another full 40 ms gap.
            t.clearUpdateRange()
            t.feed(text: "\u{1b}_Ga=f,f=24,s=1,v=1,i=1,z=40,q=2;AP8A\u{1b}\\")
            #expect(t.getUpdateRange() != nil)
            #expect(currentFrameIndex(t) == 1)
            #expect(t.kittyGraphicsState.imagesById[1]?.animation?.frameShownAtNanoseconds != nil)

            // Scroll offscreen and clear shown timestamp via explicit frame jump: hidden waiting image must NOT anchor.
            for line in 0..<50 { t.feed(text: "\(line)\r\n") }
            t.feed(text: "\u{1b}_Ga=a,i=1,c=2,q=2\u{1b}\\")
            #expect(t.kittyGraphicsState.imagesById[1]?.animation?.frameShownAtNanoseconds == nil)
            #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t0 + 100_000_000) == nil)
            #expect(t.kittyGraphicsState.imagesById[1]?.animation?.frameShownAtNanoseconds == nil)
        }
    }

    // 25. Single-feed `a=p,U=1` followed by placeholders starts immediately without a 250 ms delay
    @Test func singleFeedPlaceThenPlaceholderStartsImmediately() {
        withLockedTerminal { t in
            addAnimatedImage(t, id: 1, gapMs: 40)
            // Send virtual placement and its placeholder in one feed.
            t.feed(text: "\u{1b}_Ga=p,U=1,i=1,p=1,c=1,r=1,q=2\u{1b}\\\u{1b}[H\u{1b}[38;5;1m\u{10EEEE}\u{0305}\u{0305}\u{1b}[39m")

            // Post-parse re-check must have recognized the placeholder immediately.
            #expect(t.kittyGraphicsState.active.lastVisibleAnimatedImageIds.contains(1))
            #expect(t.kittyGraphicsState.active.pendingHiddenPollDeadline == nil)
            #expect(t.kittyGraphicsState.imagesById[1]?.animation?.frameShownAtNanoseconds != nil)

            let t0: UInt64 = 1_000_000_000
            #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t0) == t0 + 40_000_000)
            t.clearUpdateRange()
            _ = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t0 + 40_000_000)
            #expect(t.getUpdateRange() != nil)
            #expect(currentFrameIndex(t) == 1)
        }
    }

    // 26. Unsynchronized repaints that clear screen and resend `a=p,U=1` + placeholders do not freeze animations
    @Test func unsynchronizedRepaintResendingVirtualPlacementDoesNotFreeze() {
        withLockedTerminal(imageIdsToStop: [1, 2]) { t in
            t.updatePixelGeometry(cellWidth: 10, cellHeight: 20)
            addAnimatedImage(t, id: 1, gapMs: 40)
            addAnimatedImage(t, id: 2, gapMs: 40)
            let pl = "\u{1b}_Ga=p,U=1,i=1,p=1,c=1,r=1,q=2\u{1b}\\\u{1b}_Ga=p,U=1,i=2,p=1,c=1,r=1,q=2\u{1b}\\"
            let ho = "\u{1b}[38;5;1m\u{10EEEE}\u{0305}\u{0305}\u{1b}[39m\u{1b}[38;5;2m\u{10EEEE}\u{0305}\u{0305}\u{1b}[39m"

            t.feed(text: pl + "\u{1b}[H" + ho)
            #expect(t.kittyGraphicsState.active.lastVisibleAnimatedImageIds == [1, 2])

            var now: UInt64 = 1_000_000_000
            _ = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: now)
            var frameChanges1 = 0
            var frameChanges2 = 0
            var last1 = currentFrameIndex(t, imageId: 1)
            var last2 = currentFrameIndex(t, imageId: 2)
            for _ in 0..<10 {
                // Full unsynchronized clear + resend a=p + placeholders in one feed.
                t.feed(text: "\u{1b}[H\u{1b}[2J" + pl + "\u{1b}[H" + ho)
                #expect(t.kittyGraphicsState.active.lastVisibleAnimatedImageIds == [1, 2])
                now += 40_000_000
                let next = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: now)
                #expect(next == now + 40_000_000)
                if currentFrameIndex(t, imageId: 1) != last1 {
                    last1 = currentFrameIndex(t, imageId: 1)
                    frameChanges1 += 1
                }
                if currentFrameIndex(t, imageId: 2) != last2 {
                    last2 = currentFrameIndex(t, imageId: 2)
                    frameChanges2 += 1
                }
            }
            #expect(frameChanges1 == 10)
            #expect(frameChanges2 == 10)
        }
    }

    // 27. Newly placed virtual image without placeholders yet uses short 32 ms first retry, then preserves deadline
    @Test func repeatedHiddenCommandsDoNotDelayPendingHiddenCheck() {
        withLockedTerminal { t in
            addAnimatedImage(t, id: 1, gapMs: 40)
            let beforePlace = TerminalEventTime.now().uptimeNanoseconds
            t.feed(text: "\u{1b}_Ga=p,U=1,i=1,p=1,c=1,r=1,q=2\u{1b}\\")
            let afterPlace = TerminalEventTime.now().uptimeNanoseconds
            // Newly placed virtual image without placeholders gets the 32 ms first retry (not 250 ms).
            let placedDeadline = t.kittyGraphicsState.active.pendingHiddenPollDeadline
            #expect(placedDeadline != nil)
            if let placedDeadline {
                #expect(placedDeadline >= beforePlace + Terminal.kittyHiddenAnimationFirstRetryIntervalNanoseconds)
                #expect(placedDeadline <= afterPlace + Terminal.kittyHiddenAnimationFirstRetryIntervalNanoseconds)
            }

            let t0: UInt64 = 1_000_000_000
            let expectedDeadline = t0 + Terminal.kittyHiddenAnimationPollIntervalNanoseconds
            #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t0) == expectedDeadline)

            // Re-checking before the pending deadline (e.g. from another command 100 ms later)
            // must preserve `expectedDeadline` instead of pushing it forward to t0 + 350 ms.
            #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t0 + 100_000_000) == expectedDeadline)
            #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t0 + 200_000_000) == expectedDeadline)

            // Once the deadline arrives, a fresh 250 ms poll window starts.
            #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: expectedDeadline)
                == expectedDeadline + Terminal.kittyHiddenAnimationPollIntervalNanoseconds)
        }
    }

    // 28. Placement index invariants hold under bulk deletion and randomized insert/delete sequences
    @Test func virtualPlacementIndexMatchesPlacementsByKey() {
        withLockedTerminal(cols: 40, rows: 10, scrollback: 50, imageIdsToStop: []) { t in
            // Bulk add and delete of many virtual placements.
            t.feed(text: "\u{1b}_Ga=t,f=24,s=1,v=1,i=1,q=2;/wAA\u{1b}\\")
            let bulkAdds = String(repeating: "\u{1b}_Ga=p,U=1,i=1,c=2,r=2,q=2\u{1b}\\", count: 1000)
            t.feed(text: bulkAdds)
            #expect(t.kittyGraphicsState.placementsByKey.count == 1000)
            #expect(t.kittyGraphicsState.active.virtualPlacementsByImage[1]?.count == 1000)
            #expect(t.kittyGraphicsState.active.nonVirtualPlacementCount == 0)
            t.feed(text: "\u{1b}_Ga=d,d=i,i=1,q=2\u{1b}\\")
            #expect(t.kittyGraphicsState.placementsByKey.isEmpty)
            #expect(t.kittyGraphicsState.active.virtualPlacementsByImage.isEmpty)
            #expect(t.kittyGraphicsState.active.nonVirtualPlacementCount == 0)

            // Seeded fuzz check across mixed virtual & normal placements with varying z-indices.
            var state: UInt64 = 0x5EED_CAFE_1234_5678
            func nextRand() -> UInt64 {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                return state >> 32
            }
            for id in 1...4 {
                t.feed(text: "\u{1b}_Ga=t,f=24,s=1,v=1,i=\(id),q=2;/wAA\u{1b}\\")
            }
            for _ in 0..<400 {
                let op = nextRand() % 10
                let img = Int(nextRand() % 4) + 1
                let pid = Int(nextRand() % 12) + 1
                let z = Int(Int64(nextRand() % 7) - 3)
                if op < 5 {
                    t.feed(text: "\u{1b}_Ga=p,U=1,i=\(img),p=\(pid),c=1,r=1,z=\(z),q=2\u{1b}\\")
                } else if op < 7 {
                    t.feed(text: "\u{1b}_Ga=p,i=\(img),p=\(pid),c=1,r=1,z=\(z),C=1,q=2\u{1b}\\")
                } else if op < 9 {
                    t.feed(text: "\u{1b}_Ga=d,d=i,i=\(img),p=\(pid),q=2\u{1b}\\")
                } else {
                    t.feed(text: "\u{1b}_Ga=d,d=i,i=\(img),q=2\u{1b}\\")
                }
                let store = t.kittyGraphicsState.active
                let expectedNonVirtual = store.placementsByKey.values.count(where: { !$0.isVirtual })
                #expect(store.nonVirtualPlacementCount == expectedNonVirtual)
                var expectedVirtual: [UInt32: [KittyPlacementKey]] = [:]
                for (key, record) in store.placementsByKey where record.isVirtual {
                    expectedVirtual[record.imageId, default: []].append(key)
                }
                for (imageId, keys) in expectedVirtual {
                    expectedVirtual[imageId] = keys.sorted { lhs, rhs in
                        let l = store.placementsByKey[lhs]!
                        let r = store.placementsByKey[rhs]!
                        let lz = Int32(clamping: l.zIndex)
                        let rz = Int32(clamping: r.zIndex)
                        if lz != rz { return lz < rz }
                        return l.insertionOrder < r.insertionOrder
                    }
                }
                #expect(store.virtualPlacementsByImage.mapValues { $0.map(\.key) } == expectedVirtual)
            }
        }
    }
}
