//
//  KittyHiddenAnimationTests.swift
//
import Foundation
import Testing

@testable import SwiftTerm

final class KittyHiddenAnimationTests {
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

    /// Sends an image with two 40 ms frames (red / green) and an infinite loop by default.
    private func addAnimatedImage(
        _ t: Terminal,
        id: UInt32 = 1,
        gapMs: UInt32 = 40,
        loopValue: UInt32 = 1
    ) {
        t.feed(text: "\u{1b}_Ga=t,f=24,s=1,v=1,i=\(id),q=2;/wAA\u{1b}\\")
        t.feed(text: "\u{1b}_Ga=f,f=24,s=1,v=1,i=\(id),z=\(gapMs),q=2;AP8A\u{1b}\\")
        t.feed(text: "\u{1b}_Ga=a,i=\(id),r=1,z=\(gapMs),s=3,v=\(loopValue),q=2\u{1b}\\")
    }

    private func makeTerminal(cols: Int = 20, rows: Int = 10) -> HeadlessTerminal {
        let h = HeadlessTerminal(
            queue: SwiftTermTestSupport.queue,
            options: TerminalOptions(cols: cols, rows: rows)
        ) { _ in }
        addAnimatedImage(h.terminal)
        return h
    }

    private func updatesInFourSeconds(_ t: Terminal, startingAt start: UInt64 = 1_000_000_000) -> Int {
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

    private func writePlaceholder(_ t: Terminal, imageId: UInt32 = 1, placementId: UInt32? = nil) {
        var sgr = "\u{1b}[38;5;\(imageId)m"
        if let placementId {
            sgr += "\u{1b}[58;5;\(placementId)m"
        }
        t.feed(text: "\(sgr)\u{10EEEE}\u{0305}\u{0305}\u{1b}[0m")
    }

    // 1. Scrolled into scrollback -> paused, frame/generation unchanged, 250 ms idle poll
    @Test func imageInScrollback() {
        let h = makeTerminal()
        let t = h.terminal!
        t.feed(text: "\u{1b}_Ga=p,i=1,c=1,r=1,q=2\u{1b}\\")
        for line in 0..<50 { t.feed(text: "\(line)\r\n") }

        let initialFrame = currentFrameIndex(t)
        let initialGen = contentGeneration(t)
        let deadline = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: 1_000_000_000)
        #expect(deadline == 1_000_000_000 + Terminal.kittyHiddenAnimationPollIntervalNanoseconds)
        #expect(updatesInFourSeconds(t) == 0)
        #expect(currentFrameIndex(t) == initialFrame)
        #expect(contentGeneration(t) == initialGen)
    }

    // 2. Scroll back to image -> resumes cleanly without burning finite loop count while hidden
    @Test func imageInScrollbackResumesWithoutBurningLoops() {
        let h = HeadlessTerminal(
            queue: SwiftTermTestSupport.queue,
            options: TerminalOptions(cols: 20, rows: 10)
        ) { _ in }
        let t = h.terminal!
        // v=3 => maxLoops = 2 (plays frames 0 -> 1 -> 0 -> 1, then stops)
        addAnimatedImage(t, id: 1, gapMs: 40, loopValue: 3)
        t.feed(text: "\u{1b}_Ga=p,i=1,c=1,r=1,q=2\u{1b}\\")
        let placementRow = t.kittyGraphicsState.placementsByKey.values.first!.row

        // Scroll image far into scrollback
        for line in 0..<50 { t.feed(text: "\(line)\r\n") }
        #expect(t.buffer.yDisp > placementRow)

        // Advance 4 seconds while hidden: no updates, no loop burned
        #expect(updatesInFourSeconds(t, startingAt: 1_000_000_000) == 0)
        #expect(currentFrameIndex(t) == 0)
        #expect(currentLoop(t) == 0)

        // Scroll back so placement is visible in viewport (yDisp, not yBase)
        t.setViewYDisp(placementRow)
        let t0: UInt64 = 10_000_000_000
        let firstDeadline = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t0)
        #expect(firstDeadline == t0 + 40_000_000)

        // Advance through both finite loops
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

        // Next wrap hits maxLoops == 2 and stops returning a timer deadline
        t.clearUpdateRange()
        let doneDeadline = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t0 + 160_000_000)
        #expect(t.getUpdateRange() == nil)
        #expect(doneDeadline == nil)
    }

    // 3. Virtual placement with placeholder erased via CSI H CSI J and CSI 2 J
    @Test func erasedPlaceholder() {
        let h = makeTerminal()
        let t = h.terminal!
        t.feed(text: "\u{1b}_Ga=p,U=1,i=1,c=1,r=1,q=2\u{1b}\\")
        writePlaceholder(t, imageId: 1)
        t.feed(text: "\u{1b}[H\u{1b}[J")

        let initialFrame = currentFrameIndex(t)
        let deadline = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: 1_000_000_000)
        #expect(deadline == 1_000_000_000 + Terminal.kittyHiddenAnimationPollIntervalNanoseconds)
        #expect(updatesInFourSeconds(t) == 0)
        #expect(currentFrameIndex(t) == initialFrame)
    }

    @Test func erasedPlaceholderViaED2() {
        let h = makeTerminal()
        let t = h.terminal!
        t.feed(text: "\u{1b}_Ga=p,U=1,i=1,c=1,r=1,q=2\u{1b}\\")
        writePlaceholder(t, imageId: 1)
        t.feed(text: "\u{1b}[2J")

        // After #925, ED 2 retains virtual placements; animation must pause while hidden.
        #expect(!t.kittyGraphicsState.placementsByKey.isEmpty)
        let deadline = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: 1_000_000_000)
        #expect(deadline == 1_000_000_000 + Terminal.kittyHiddenAnimationPollIntervalNanoseconds)
        #expect(updatesInFourSeconds(t) == 0)
    }

    // 4. Rewriting placeholder cells resumes animation (and checks placement ID matching)
    @Test func rewrittenPlaceholderResumesAnimation() {
        let h = makeTerminal()
        let t = h.terminal!
        t.feed(text: "\u{1b}_Ga=p,U=1,i=1,p=7,c=2,r=1,q=2\u{1b}\\")
        writePlaceholder(t, imageId: 1, placementId: 7)
        t.feed(text: "\u{1b}[H\u{1b}[J")
        #expect(updatesInFourSeconds(t, startingAt: 1_000_000_000) == 0)

        // Wrong placement ID must keep the animation paused.
        writePlaceholder(t, imageId: 1, placementId: 8)
        #expect(updatesInFourSeconds(t, startingAt: 10_000_000_000) == 0)

        // Matching placement ID resumes animation immediately.
        t.feed(text: "\u{1b}[H\u{1b}[J")
        writePlaceholder(t, imageId: 1, placementId: 7)
        let t0: UInt64 = 20_000_000_000
        #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t0) == t0 + 40_000_000)
        t.clearUpdateRange()
        _ = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t0 + 40_000_000)
        #expect(t.getUpdateRange() != nil)
        #expect(currentFrameIndex(t) == 1)
    }

    // 5. Virtual placement placeholder scrolled into scrollback -> paused; scrolled back -> resumes
    @Test func virtualPlaceholderScrollbackPauseAndResume() {
        let h = makeTerminal()
        let t = h.terminal!
        t.feed(text: "\u{1b}_Ga=p,U=1,i=1,c=1,r=1,q=2\u{1b}\\")
        let placeholderRow = t.buffer.y + t.buffer.yBase
        writePlaceholder(t, imageId: 1)

        // Scroll placeholder into scrollback
        for line in 0..<50 { t.feed(text: "\(line)\r\n") }
        #expect(updatesInFourSeconds(t, startingAt: 1_000_000_000) == 0)
        #expect(currentFrameIndex(t) == 0)

        // Scroll back to placeholder row -> resumes
        t.setViewYDisp(placeholderRow)
        let t0: UInt64 = 10_000_000_000
        #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t0) == t0 + 40_000_000)
        t.clearUpdateRange()
        _ = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t0 + 40_000_000)
        #expect(t.getUpdateRange() != nil)
        #expect(currentFrameIndex(t) == 1)
    }

    // 6. Multi-row placement partially overlapping top or bottom of viewport
    @Test func multiRowPlacementPartialOverlap() {
        let rows = 10
        let h2 = makeTerminal(cols: 20, rows: rows)
        let t2 = h2.terminal!
        for line in 0..<25 { t2.feed(text: "\(line)\r\n") }
        // Place cursor at top row of current screen and draw a 3-row placement.
        t2.feed(text: "\u{1b}[1;1H")
        t2.feed(text: "\u{1b}_Ga=p,i=1,c=1,r=3,C=1,q=2\u{1b}\\")
        let placementRow = t2.kittyGraphicsState.placementsByKey.values.first!.row
        #expect(placementRow >= rows)
        // Push placement down into scrollback so we can view above and below it.
        t2.feed(text: "\u{1b}[\(rows);1H")
        for line in 0..<5 { t2.feed(text: "after-\(line)\r\n") }

        // Placement occupies abs rows placementRow..<(placementRow + 3).
        // yDisp = placementRow + 2 => viewport overlaps row (placementRow + 2) -> visible
        t2.setViewYDisp(placementRow + 2)
        let now: UInt64 = 1_000_000_000
        #expect(t2.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: now) == now + 40_000_000)

        // yDisp = placementRow + 3 => fully above viewport -> paused
        t2.setViewYDisp(placementRow + 3)
        #expect(t2.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: now + 40_000_000)
            == now + 40_000_000 + Terminal.kittyHiddenAnimationPollIntervalNanoseconds)
        #expect(currentFrameIndex(t2) == 0)

        // yDisp = placementRow - (rows - 1) => viewport overlaps placementRow (bottom edge) -> visible
        t2.setViewYDisp(placementRow - (rows - 1))
        #expect(t2.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: now + 80_000_000)
            == now + 80_000_000 + 40_000_000)
        #expect(currentFrameIndex(t2) == 1)

        // yDisp = placementRow - rows => fully below viewport -> paused
        t2.setViewYDisp(placementRow - rows)
        t2.clearUpdateRange()
        #expect(t2.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: now + 160_000_000)
            == now + 160_000_000 + Terminal.kittyHiddenAnimationPollIntervalNanoseconds)
        #expect(t2.getUpdateRange() == nil)
        #expect(currentFrameIndex(t2) == 1)
    }

    // 7. Relative placement visibility reflects resolved viewport overlap (and normal + relative combo)
    @Test func relativePlacementVisibilityFollowsResolvedPosition() {
        let h = HeadlessTerminal(
            queue: SwiftTermTestSupport.queue,
            options: TerminalOptions(cols: 20, rows: 10)
        ) { _ in }
        let t = h.terminal!
        // Static parent image 1 at row 0
        t.feed(text: "\u{1b}_Ga=T,f=24,s=1,v=1,i=1,p=1,c=1,r=1,C=1,q=2;/wAA\u{1b}\\")
        // Animated child image 2 placed relative to parent with V=15 (off-screen below viewport [0, 10))
        addAnimatedImage(t, id: 2, gapMs: 40)
        t.feed(text: "\u{1b}_Ga=p,i=2,p=1,P=1,Q=1,V=15,c=1,r=1,C=1,q=2\u{1b}\\")

        // Ensure scrollback reaches row 15 so we can scroll viewport to it.
        for line in 0..<30 { t.feed(text: "\(line)\r\n") }
        // At yDisp = 0, parent (row 0) is visible but child (row 15) is off-screen -> paused!
        t.setViewYDisp(0)
        #expect(updatesInFourSeconds(t, startingAt: 1_000_000_000) == 0)
        #expect(currentFrameIndex(t, imageId: 2) == 0)

        // Scroll to yDisp = 10 -> parent (row 0) is off-screen but child (row 15) is visible -> animates!
        t.setViewYDisp(10)
        let t0: UInt64 = 10_000_000_000
        #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t0) == t0 + 40_000_000)
        t.clearUpdateRange()
        _ = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t0 + 40_000_000)
        #expect(t.getUpdateRange() != nil)
        #expect(currentFrameIndex(t, imageId: 2) == 1)

        // Adding a visible normal placement for image 2 while relative placement is off-screen keeps it visible.
        t.setViewYDisp(0)
        #expect(updatesInFourSeconds(t, startingAt: 20_000_000_000) == 0)
        t.feed(text: "\u{1b}_Ga=p,i=2,p=2,c=1,r=1,C=1,q=2\u{1b}\\")
        // Placement p=2 is at buffer.y + yBase (scrolls to bottom), so jump yDisp to yBase.
        t.setViewYDisp(t.buffer.yBase)
        let t1: UInt64 = 30_000_000_000
        #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t1) == t1 + 40_000_000)
        t.clearUpdateRange()
        _ = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t1 + 40_000_000)
        #expect(t.getUpdateRange() != nil)
    }

    // 8. Alternate screen switch pauses normal-screen animations and resumes on return
    @Test func alternateScreenPausesAndResumes() {
        let h = makeTerminal()
        let t = h.terminal!
        t.feed(text: "\u{1b}_Ga=p,i=1,c=1,r=1,q=2\u{1b}\\")

        // Enter alternate screen: normal-screen animated image is not on the active screen.
        t.feed(text: "\u{1b}[?1049h")
        let altNow: UInt64 = 1_000_000_000
        t.clearUpdateRange()
        let altDeadline = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: altNow)
        #expect(altDeadline == nil)
        #expect(t.getUpdateRange() == nil)
        #expect(t.kittyGraphicsState.primary.imagesById[1]?.animation?.currentIndex == 0)

        // Leave alternate screen: resumes animating.
        t.feed(text: "\u{1b}[?1049l")
        let primNow: UInt64 = 5_000_000_000
        #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: primNow) == primNow + 40_000_000)
        t.clearUpdateRange()
        _ = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: primNow + 40_000_000)
        #expect(t.getUpdateRange() != nil)
        #expect(currentFrameIndex(t, imageId: 1) == 1)
    }

    // 9. Mixed visible + hidden animated images
    @Test func mixedVisibleAndHiddenAnimations() {
        let h = HeadlessTerminal(
            queue: SwiftTermTestSupport.queue,
            options: TerminalOptions(cols: 20, rows: 10)
        ) { _ in }
        let t = h.terminal!

        // Hidden image 1 (fast 40 ms) scrolled into scrollback
        addAnimatedImage(t, id: 1, gapMs: 40)
        t.feed(text: "\u{1b}_Ga=p,i=1,c=1,r=1,q=2\u{1b}\\")
        for line in 0..<50 { t.feed(text: "\(line)\r\n") }

        // Visible image 2 (fast 40 ms) on current screen
        addAnimatedImage(t, id: 2, gapMs: 40)
        t.feed(text: "\u{1b}_Ga=p,i=2,c=1,r=1,C=1,q=2\u{1b}\\")

        let t0: UInt64 = 1_000_000_000
        // Earliest deadline is the visible 40 ms animation, not the 250 ms idle poll.
        #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t0) == t0 + 40_000_000)
        t.clearUpdateRange()
        #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t0 + 40_000_000) == t0 + 80_000_000)
        #expect(t.getUpdateRange() != nil)
        #expect(currentFrameIndex(t, imageId: 1) == 0)
        #expect(currentFrameIndex(t, imageId: 2) == 1)

        // With a slow visible image 3 (5000 ms) and hidden image 1, poll deadline caps at 250 ms.
        t.feed(text: "\u{1b}_Ga=d,d=I,i=2,q=2\u{1b}\\")
        addAnimatedImage(t, id: 3, gapMs: 5000)
        t.feed(text: "\u{1b}_Ga=p,i=3,c=1,r=1,C=1,q=2\u{1b}\\")
        let t1: UInt64 = 2_000_000_000
        #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: t1)
            == t1 + Terminal.kittyHiddenAnimationPollIntervalNanoseconds)
        #expect(currentFrameIndex(t, imageId: 1) == 0)
        #expect(currentFrameIndex(t, imageId: 3) == 0)
    }

    // 10. No running animations / deleted image -> nil (no 250 ms idle poll)
    @Test func deletedImageStopsIdlePolling() {
        let h = makeTerminal()
        let t = h.terminal!
        t.feed(text: "\u{1b}_Ga=p,i=1,c=1,r=1,q=2\u{1b}\\")
        for line in 0..<50 { t.feed(text: "\(line)\r\n") }
        #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: 1_000_000_000)
            == 1_000_000_000 + Terminal.kittyHiddenAnimationPollIntervalNanoseconds)

        // Delete image -> no running animation remains, timer stops completely.
        t.feed(text: "\u{1b}_Ga=d,d=I,i=1,q=2\u{1b}\\")
        #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: 2_000_000_000) == nil)
    }

    // Live timer callback must not notify delegate while hidden, and notifies once visible again.
    @Test func fireKittyAnimationTimerSkipsDelegateWhenHidden() {
        let delegate = TrackingDelegate()
        let terminal = Terminal(delegate: delegate, options: TerminalOptions(cols: 20, rows: 10))
        let serialHidden: UInt64 = terminal.terminalLock.withLock {
            addAnimatedImage(terminal, id: 1, gapMs: 40)
            terminal.feed(text: "\u{1b}_Ga=p,i=1,c=1,r=1,q=2\u{1b}\\")
            for line in 0..<50 { terminal.feed(text: "\(line)\r\n") }
            terminal.clearUpdateRange()
            return terminal.kittyAnimationTimerSerial
        }
        let anchor = TerminalEventTime.now().uptimeNanoseconds
        terminal.fireKittyAnimationTimer(serial: serialHidden, monotonicNanoseconds: anchor + 10_000_000_000)
        #expect(delegate.frameChangedCount == 0)
        #expect(terminal.terminalLock.withLock { terminal.getUpdateRange() } == nil)

        // Scroll back into view and verify the live timer resumes notifying the delegate.
        let serialVisible: UInt64 = terminal.terminalLock.withLock {
            let placementRow = terminal.kittyGraphicsState.placementsByKey.values.first!.row
            terminal.setViewYDisp(placementRow)
            return terminal.kittyAnimationTimerSerial
        }
        // First fire after a long hidden pause advances one frame immediately.
        terminal.fireKittyAnimationTimer(serial: serialVisible, monotonicNanoseconds: anchor + 20_000_000_000)
        #expect(delegate.frameChangedCount == 1)
        let serialAfterResume: UInt64 = terminal.terminalLock.withLock { terminal.kittyAnimationTimerSerial }
        terminal.fireKittyAnimationTimer(serial: serialAfterResume, monotonicNanoseconds: anchor + 20_040_000_000)
        #expect(delegate.frameChangedCount == 2)
    }
}
