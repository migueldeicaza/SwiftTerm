import Testing
@testable import SwiftTerm

final class KittyPlacementResizeTests {
    /// Three full rows of one wrapped line, then a row with an image and the text "IMAGE".
    private func makeTerminal() -> HeadlessTerminal {
        let h = HeadlessTerminal(queue: SwiftTermTestSupport.queue,
                                 options: TerminalOptions(cols: 20, rows: 10)) { _ in }
        h.terminal.feed(text: String(repeating: "x", count: 60) + "\r\n")
        h.terminal.feed(text: "\u{1b}_Ga=T,f=24,s=1,v=1,c=1,r=1,i=1,C=1,q=2;/wAA\u{1b}\\IMAGE\r\n")
        return h
    }

    private func expectImageOnItsText(_ t: Terminal) {
        let textRow = (0..<t.buffer.lines.count).first {
            t.buffer.lines[$0].translateToString(trimRight: true) == "IMAGE"
        }
        #expect(textRow != nil)
        #expect(t.kittyGraphicsState.placementsByKey.values.first?.row == textRow)
    }

    @Test func narrower() {
        let h = makeTerminal()
        h.terminal.resize(cols: 10, rows: 10)
        expectImageOnItsText(h.terminal)
    }

    @Test func wider() {
        let h = makeTerminal()
        h.terminal.resize(cols: 60, rows: 10)
        expectImageOnItsText(h.terminal)
    }

    @Test func narrowerOnAlternateScreen() {
        let h = makeTerminal()
        h.terminal.feed(text: "\u{1b}[?1049h")
        h.terminal.resize(cols: 10, rows: 10)
        h.terminal.feed(text: "\u{1b}[?1049l")
        expectImageOnItsText(h.terminal)
    }

    /// The image is on a blank row below the cursor.
    @Test func shorter() {
        let h = HeadlessTerminal(queue: SwiftTermTestSupport.queue,
                                 options: TerminalOptions(cols: 20, rows: 10)) { _ in }
        let t = h.terminal!
        t.feed(text: "\u{1b}[9;1H\u{1b}_Ga=T,f=24,s=1,v=1,c=1,r=1,i=1,C=1,q=2;/wAA\u{1b}\\\u{1b}[1;1H")
        t.resize(cols: 20, rows: 5)
        for row in t.kittyGraphicsState.placementsByKey.values.map(\.row) {
            #expect(row < t.buffer.lines.count)
        }
    }

    /// After shrinking shorter and writing 20 more lines, the image must not end up on "new 8".
    @Test func shorterThenOutputDoesNotOverlayNewText() throws {
        let h = HeadlessTerminal(queue: SwiftTermTestSupport.queue,
                                 options: TerminalOptions(cols: 20, rows: 10)) { _ in }
        let t = h.terminal!
        t.feed(text: "\u{1b}[9;1H\u{1b}_Ga=T,f=24,s=1,v=1,c=1,r=1,i=1,C=1,q=2;/wAA\u{1b}\\\u{1b}[1;1H")
        t.resize(cols: 20, rows: 5)
        for i in 0..<20 {
            t.feed(text: "new \(i)\r\n")
        }
        let placement = try #require(t.kittyGraphicsState.placementsByKey.values.first)
        #expect(placement.row >= 0 && placement.row < t.buffer.lines.count)
        let lineText = t.buffer.lines[placement.row].translateToString(trimRight: true)
        #expect(lineText != "new 8")
    }

    /// Image placed on a continuation row must track both row and col across narrower and wider resizes.
    @Test func continuationRowNarrowerAndWider() throws {
        let h = HeadlessTerminal(queue: SwiftTermTestSupport.queue,
                                 options: TerminalOptions(cols: 20, rows: 10)) { _ in }
        let t = h.terminal!
        // 25 'a's wrap to row 1 col 5, then place image right at 'M' of "MARK"
        t.feed(text: String(repeating: "a", count: 25))
        t.feed(text: "\u{1b}_Ga=T,f=24,s=1,v=1,c=1,r=1,i=1,C=1,q=2;/wAA\u{1b}\\MARK\r\n")

        let before = try #require(t.kittyGraphicsState.placementsByKey.values.first)
        #expect(before.row == 1)
        #expect(before.col == 5)

        // Narrow to 10 cols: 25 'a's take 2 full rows (20) + 5 'a's on row 2 -> 'M' is at row 2, col 5.
        t.resize(cols: 10, rows: 10)
        let narrowed = try #require(t.kittyGraphicsState.placementsByKey.values.first)
        #expect(narrowed.row == 2)
        #expect(narrowed.col == 5)
        #expect(t.buffer.lines[narrowed.row][narrowed.col].getCharacter() == "M")

        // Widen to 40 cols: everything fits on row 0 -> 'M' is at row 0, col 25.
        t.resize(cols: 40, rows: 10)
        let widened = try #require(t.kittyGraphicsState.placementsByKey.values.first)
        #expect(widened.row == 0)
        #expect(widened.col == 25)
        #expect(t.buffer.lines[widened.row][widened.col].getCharacter() == "M")
    }

    /// Image on a continuation row of the cursor's wrapped line (which reflow skips).
    @Test func cursorWrappedLineStaysAnchored() throws {
        let h = HeadlessTerminal(queue: SwiftTermTestSupport.queue,
                                 options: TerminalOptions(cols: 20, rows: 10)) { _ in }
        let t = h.terminal!
        // Cursor stays on row 1 (no trailing \r\n)
        t.feed(text: String(repeating: "a", count: 25))
        t.feed(text: "\u{1b}_Ga=T,f=24,s=1,v=1,c=1,r=1,i=1,C=1,q=2;/wAA\u{1b}\\MARK")

        t.resize(cols: 10, rows: 10)
        let placement = try #require(t.kittyGraphicsState.placementsByKey.values.first)
        #expect(placement.row == 1)
        #expect(placement.col == 5)
        #expect(t.buffer.lines[placement.row][placement.col].getCharacter() == "M")
    }

    /// Image in scrollback moves with its text when resized narrower and wider.
    @Test func imageInScrollbackNarrowerAndWider() throws {
        let h = HeadlessTerminal(queue: SwiftTermTestSupport.queue,
                                 options: TerminalOptions(cols: 20, rows: 5, scrollback: 50)) { _ in }
        let t = h.terminal!
        t.feed(text: String(repeating: "x", count: 40) + "\r\n")
        t.feed(text: "\u{1b}_Ga=T,f=24,s=1,v=1,c=1,r=1,i=1,C=1,q=2;/wAA\u{1b}\\SCROLLIMG\r\n")
        for i in 0..<10 {
            t.feed(text: "line \(i)\r\n")
        }
        #expect(t.buffer.yBase > 0)
        let initialPlacement = try #require(t.kittyGraphicsState.placementsByKey.values.first)
        #expect(initialPlacement.row < t.buffer.yBase)

        t.resize(cols: 10, rows: 5)
        let narrowTextRow = (0..<t.buffer.lines.count).first {
            t.buffer.lines[$0].translateToString(trimRight: true) == "SCROLLIMG"
        }
        #expect(narrowTextRow != nil)
        #expect(t.kittyGraphicsState.placementsByKey.values.first?.row == narrowTextRow)

        t.resize(cols: 40, rows: 5)
        let wideTextRow = (0..<t.buffer.lines.count).first {
            t.buffer.lines[$0].translateToString(trimRight: true) == "SCROLLIMG"
        }
        #expect(wideTextRow != nil)
        #expect(t.kittyGraphicsState.placementsByKey.values.first?.row == wideTextRow)
    }

    /// Full scrollback eviction during resize removes the evicted placement and its relative child.
    @Test func fullScrollbackEvictionRemovesPlacementAndRelativeChild() throws {
        let h = HeadlessTerminal(queue: SwiftTermTestSupport.queue,
                                 options: TerminalOptions(cols: 20, rows: 5, scrollback: 5)) { _ in }
        let t = h.terminal!
        // Place parent i=1,p=1 and relative child i=2,p=1 on row 0
        t.feed(text: "\u{1b}_Ga=T,f=24,s=1,v=1,c=1,r=1,i=1,p=1,C=1,q=2;/wAA\u{1b}\\")
        t.feed(text: "\u{1b}_Ga=T,f=24,s=1,v=1,c=1,r=1,i=2,p=1,P=1,Q=1,H=1,V=0,C=1,q=2;/wAA\u{1b}\\TOP\r\n")
        // Fill buffer up to capacity (10 lines total) with wrapped content below
        for i in 0..<4 {
            t.feed(text: String(repeating: "z", count: 20) + "\r\n")
            _ = i
        }
        t.feed(text: "\u{1b}_Ga=T,f=24,s=1,v=1,c=1,r=1,i=3,p=1,C=1,q=2;/wAA\u{1b}\\KEEP\r\n")
        for i in 0..<3 {
            t.feed(text: "tail \(i)\r\n")
        }
        #expect(t.kittyGraphicsState.placementsByKey.count == 3)

        // Narrowing expands the 20-char lines into 2 rows each, overflowing maxLength=10 and evicting row 0.
        t.resize(cols: 10, rows: 5)
        let remainingImageIds = Set(t.kittyGraphicsState.placementsByKey.values.map(\.imageId))
        #expect(!remainingImageIds.contains(1))
        #expect(!remainingImageIds.contains(2))
        #expect(remainingImageIds.contains(3))

        let keepRow = (0..<t.buffer.lines.count).first {
            t.buffer.lines[$0].translateToString(trimRight: true) == "KEEP"
        }
        let keepPlacement = try #require(t.kittyGraphicsState.placementsByKey.values.first { $0.imageId == 3 })
        #expect(keepPlacement.row == keepRow)
    }

    /// A multi-row placement that is partially evicted from scrollback survives until all its rows leave.
    @Test func partiallyEvictedMultiRowPlacementSurvivesUntilAllRowsGone() throws {
        let h = HeadlessTerminal(queue: SwiftTermTestSupport.queue,
                                 options: TerminalOptions(cols: 20, rows: 5, scrollback: 2)) { _ in }
        let t = h.terminal!
        // 3-row placement at row 0 (occupies rows 0, 1, 2)
        t.feed(text: "\u{1b}_Ga=T,f=24,s=1,v=1,c=1,r=3,i=1,p=1,C=1,q=2;/wAA\u{1b}\\")
        t.feed(text: "r0\r\nr1\r\nr2\r\n")
        // Write a 20-char line that will wrap into 2 rows on narrow, pushing 1 row off top
        t.feed(text: String(repeating: "w", count: 20) + "\r\n")
        t.feed(text: "r4\r\nr5\r\n")
        // Buffer has maxLength = 7 (rows=5, scrollback=2). 1 row already scrolled or at capacity.
        let before = try #require(t.kittyGraphicsState.placementsByKey.values.first)
        #expect(before.row + before.rows > 0)

        // Resize shorter from 5 to 4 (maxLength shrinks 7 -> 6, trimming 1 more row from top)
        t.resize(cols: 20, rows: 4)
        let afterPartial = try #require(t.kittyGraphicsState.placementsByKey.values.first)
        #expect(afterPartial.row < 0)
        #expect(afterPartial.row + afterPartial.rows > 0)

        // Now shrink further so all remaining rows of the 3-row image leave scrollback
        t.resize(cols: 20, rows: 1)
        #expect(t.kittyGraphicsState.placementsByKey.isEmpty)
    }

    /// Relative placement resolves relative to its reflowed parent's new position.
    @Test func relativePlacementFollowsReflowedParent() throws {
        let h = HeadlessTerminal(queue: SwiftTermTestSupport.queue,
                                 options: TerminalOptions(cols: 20, rows: 10)) { _ in }
        let t = h.terminal!
        t.feed(text: String(repeating: "x", count: 60) + "\r\n")
        t.feed(text: "\u{1b}_Ga=T,f=24,s=1,v=1,c=1,r=1,i=1,p=1,C=1,q=2;/wAA\u{1b}\\")
        t.feed(text: "\u{1b}_Ga=T,f=24,s=1,v=1,c=1,r=1,i=2,p=1,P=1,Q=1,H=2,V=1,C=1,q=2;/wAA\u{1b}\\PARENT\r\n")

        t.resize(cols: 10, rows: 10)
        let textRow = try #require((0..<t.buffer.lines.count).first {
            t.buffer.lines[$0].translateToString(trimRight: true) == "PARENT"
        })
        let snapshot = t.kittyGraphicsRenderSnapshot()
        let parent = try #require(snapshot.placements.first { $0.imageId == 1 })
        let child = try #require(snapshot.placements.first { $0.imageId == 2 })
        #expect(parent.geometry.row == textRow)
        #expect(child.geometry.row == textRow + 1)
        #expect(child.geometry.column == 2)
    }

    /// Virtual placement (U=1) updates its stored row so relative children move with reflow.
    @Test func virtualPlacementMovesForRelativeChild() throws {
        let h = HeadlessTerminal(queue: SwiftTermTestSupport.queue,
                                 options: TerminalOptions(cols: 20, rows: 10)) { _ in }
        let t = h.terminal!
        t.feed(text: String(repeating: "x", count: 60) + "\r\n")
        t.feed(text: "\u{1b}_Ga=T,f=24,s=1,v=1,c=1,r=1,i=1,p=1,U=1,C=1,q=2;/wAA\u{1b}\\")
        t.feed(text: "\u{1b}_Ga=T,f=24,s=1,v=1,c=1,r=1,i=2,p=1,P=1,Q=1,H=3,V=1,C=1,q=2;/wAA\u{1b}\\VIRT\r\n")

        t.resize(cols: 10, rows: 10)
        let textRow = try #require((0..<t.buffer.lines.count).first {
            t.buffer.lines[$0].translateToString(trimRight: true) == "VIRT"
        })
        let virtRecord = try #require(t.kittyGraphicsState.placementsByKey.values.first { $0.imageId == 1 })
        #expect(virtRecord.isVirtual)
        #expect(virtRecord.row == textRow)

        let snapshot = t.kittyGraphicsRenderSnapshot()
        let child = try #require(snapshot.placements.first { $0.imageId == 2 })
        #expect(child.geometry.row == textRow + 1)
        #expect(child.geometry.column == 3)
    }

    /// Resizing on alternate screen updates alt-screen placements without disturbing primary placements until exit,
    /// preserves top rows of the alternate screen, keeps in-bounds alt placements, and removes off-screen ones.
    @Test func alternateScreenIsolation() throws {
        let h = makeTerminal()
        let t = h.terminal!
        let primaryRowBefore = try #require(t.kittyGraphicsState.primary.placementsByKey.values.first?.row)
        let primaryGenBefore = t.kittyGraphicsState.primary.generation

        // Enter alternate screen: write text on row 0, place an in-bounds image at row 2 (1-based row 3),
        // and place an off-screen image at row 8 (1-based row 9), then move cursor back to row 0.
        t.feed(text: "\u{1b}[?1049h")
        t.feed(text: "\u{1b}[1;1HALT_TOP")
        t.feed(text: "\u{1b}[3;1H\u{1b}_Ga=T,f=24,s=1,v=1,c=1,r=1,i=10,p=1,C=1,q=2;/wAA\u{1b}\\")
        t.feed(text: "\u{1b}[9;1H\u{1b}_Ga=T,f=24,s=1,v=1,c=1,r=1,i=11,p=1,C=1,q=2;/wAA\u{1b}\\\u{1b}[1;1H")
        let altGenBefore = t.kittyGraphicsState.alternate.generation

        // Resize narrower & shorter on alternate screen (10 -> 5 rows)
        t.resize(cols: 10, rows: 5)

        // Primary screen was NOT resized yet; its placement and generation are unchanged.
        #expect(t.kittyGraphicsState.primary.placementsByKey.values.first?.row == primaryRowBefore)
        #expect(t.kittyGraphicsState.primary.generation == primaryGenBefore)

        // Top row text on alternate screen survives the shrink.
        #expect(t.buffer.lines[0].translateToString(trimRight: true) == "ALT_TOP")

        // In-bounds alt placement (i=10) survives at row 2; off-screen alt placement (i=11, row 8) is removed.
        let altPlacements = Array(t.kittyGraphicsState.alternate.placementsByKey.values)
        #expect(altPlacements.count == 1)
        let keptAlt = try #require(altPlacements.first)
        #expect(keptAlt.imageId == 10)
        #expect(keptAlt.row == 2)
        #expect(altPlacements.allSatisfy { $0.row >= 0 && $0.row < t.buffer.lines.count })
        #expect(t.kittyGraphicsState.alternate.generation != altGenBefore)

        // Leave alternate screen -> deferred normal buffer resize updates primary placement & generation.
        t.feed(text: "\u{1b}[?1049l")
        expectImageOnItsText(t)
        #expect(t.kittyGraphicsState.primary.generation != primaryGenBefore)
    }

    /// Generation increments when a placement moves, and does not increment when resize leaves placements unchanged.
    @Test func generationUpdatesOnlyOnPlacementChange() {
        let h = makeTerminal()
        let t = h.terminal!
        let genAfterPlace = t.kittyGraphicsState.primary.generation

        // Growing taller does not move row 3 -> generation must not change.
        t.resize(cols: 20, rows: 12)
        #expect(t.kittyGraphicsState.primary.generation == genAfterPlace)

        // Narrowing moves row 3 to row 6 -> generation must increment.
        t.resize(cols: 10, rows: 12)
        #expect(t.kittyGraphicsState.primary.generation != genAfterPlace)
    }
}
