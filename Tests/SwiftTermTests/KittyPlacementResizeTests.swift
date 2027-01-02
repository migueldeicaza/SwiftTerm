//
//  KittyPlacementResizeTests.swift
//
import Testing

@testable import SwiftTerm

#if os(macOS) || os(Linux)
/// A Kitty image stays on its text when the rows of the buffer change (issue 969). In these
/// tests, the text at the image starts with "@".
final class KittyPlacementResizeTests {
    private func makeTerminal(cols: Int = 20, rows: Int = 10, scrollback: Int = 500) -> HeadlessTerminal {
        HeadlessTerminal(queue: SwiftTermTestSupport.queue,
                         options: TerminalOptions(cols: cols, rows: rows, scrollback: scrollback)) { _ in }
    }

    /// Shows image 1 at the cursor and does not move the cursor.
    private func feedImage(_ t: Terminal, rows: Int = 1) {
        t.feed(text: "\u{1b}_Ga=T,f=24,s=1,v=1,c=1,r=\(rows),i=1,p=1,C=1,q=2;/wAA\u{1b}\\")
    }

    /// Three full rows of one wrapped line, then a row with an image.
    private func feedWrappedLineAndImage(_ t: Terminal) {
        t.feed(text: String(repeating: "x", count: 60) + "\r\n")
        feedImage(t)
        t.feed(text: "@ image\r\n")
    }

    private func placement(_ t: Terminal, image: UInt32 = 1) -> KittyPlacementRecord? {
        t.kittyGraphicsState.primary.placementsByKey.values.first { $0.imageId == image }
    }

    private func expectImageOnMark(_ t: Terminal, sourceLocation: SourceLocation = #_sourceLocation) {
        let buffer = t.normalBuffer
        var mark: [Int]?
        for row in 0..<buffer.lines.count {
            for col in 0..<buffer.cols where buffer.lines[row][col].getCharacter() == "@" {
                mark = [row, col]
            }
        }
        #expect(mark != nil, sourceLocation: sourceLocation)
        #expect(placement(t).map { [$0.row, $0.col] } == mark, sourceLocation: sourceLocation)
    }

    @Test func narrower() {
        let h = makeTerminal()
        feedWrappedLineAndImage(h.terminal)
        let generation = h.terminal.kittyGraphicsState.primary.generation
        h.terminal.resize(cols: 10, rows: 10)
        expectImageOnMark(h.terminal)
        #expect(placement(h.terminal)?.row == 6)
        #expect(h.terminal.kittyGraphicsState.primary.generation != generation)
    }

    @Test func wider() {
        let h = makeTerminal()
        feedWrappedLineAndImage(h.terminal)
        h.terminal.resize(cols: 60, rows: 10)
        expectImageOnMark(h.terminal)
        #expect(placement(h.terminal)?.row == 1)
    }

    /// The normal screen is resized only when the program leaves the alternate screen.
    @Test func narrowerOnAlternateScreen() {
        let h = makeTerminal()
        feedWrappedLineAndImage(h.terminal)
        h.terminal.feed(text: "\u{1b}[?1049h")
        h.terminal.resize(cols: 10, rows: 10)
        h.terminal.feed(text: "\u{1b}[?1049l")
        expectImageOnMark(h.terminal)
    }

    @Test func imageInScrollback() {
        let h = makeTerminal()
        feedWrappedLineAndImage(h.terminal)
        for line in 0..<30 { h.terminal.feed(text: "\(line)\r\n") }
        h.terminal.resize(cols: 7, rows: 6)
        expectImageOnMark(h.terminal)
        h.terminal.resize(cols: 50, rows: 12)
        expectImageOnMark(h.terminal)
    }

    /// The image is in the middle of a wrapped line, so its column changes too.
    @Test func imageOnContinuationRow() {
        let h = makeTerminal()
        let t = h.terminal!
        t.feed(text: String(repeating: "x", count: 45))
        feedImage(t)
        t.feed(text: "@yyyyyyyyyyyyyyyyyyyyyyyyyyyyyy\r\n")
        expectImageOnMark(t)
        for cols in [7, 33, 100, 20] {
            t.resize(cols: cols, rows: 10)
            expectImageOnMark(t)
        }
    }

    /// A wide character that does not fit leaves a blank cell at the end of its row.
    @Test func imageAfterWideCharacters() {
        let h = makeTerminal()
        let t = h.terminal!
        t.feed(text: String(repeating: "漢", count: 15))
        feedImage(t)
        t.feed(text: "@漢漢漢漢漢漢漢漢\r\n")
        for cols in [9, 13, 50, 7] {
            t.resize(cols: cols, rows: 10)
            expectImageOnMark(t)
        }
    }

    /// Reflow does not change the line with the cursor.
    @Test func imageOnCursorLine() {
        let h = makeTerminal()
        let t = h.terminal!
        t.feed(text: String(repeating: "x", count: 60) + "\r\n")
        feedImage(t)
        t.feed(text: "@ prompt")
        t.resize(cols: 12, rows: 10)
        expectImageOnMark(t)
        t.resize(cols: 40, rows: 10)
        expectImageOnMark(t)
    }

    /// The start of the wrapped line leaves the full scrollback, but the image does not.
    @Test func wrappedLineLosesItsStart() {
        let h = makeTerminal(cols: 40, rows: 4, scrollback: 4)
        let t = h.terminal!
        t.feed(text: String(repeating: "x", count: 100))
        feedImage(t)
        t.feed(text: "@" + String(repeating: "y", count: 10) + "\r\n1\r\n2\r\n")
        t.resize(cols: 20, rows: 4)
        t.resize(cols: 14, rows: 4)
        #expect(t.buffer.lines[0].isWrapped)
        expectImageOnMark(t)
    }

    /// The image goes away with its text, and so do its relative placements.
    @Test func textLeavesTheScrollback() {
        let h = makeTerminal(scrollback: 5)
        let t = h.terminal!
        feedImage(t)
        t.feed(text: "\u{1b}_Ga=T,f=24,s=1,v=1,i=2,p=1,P=1,Q=1,H=2,c=1,r=1,C=1,q=2;/wAA\u{1b}\\")
        t.feed(text: "@ image\r\n")
        for _ in 0..<4 { t.feed(text: String(repeating: "x", count: 60) + "\r\n") }
        #expect(t.kittyGraphicsState.placementsByKey.count == 2)
        t.resize(cols: 10, rows: 10)
        #expect(t.kittyGraphicsState.placementsByKey.isEmpty)
        #expect(!t.hasKittyPlacements)
    }

    /// The first rows of an image leave the scrollback, but its last row does not.
    @Test func imageStartsAboveTheBuffer() {
        let h = makeTerminal(scrollback: 20)
        let t = h.terminal!
        feedImage(t, rows: 4)
        for line in 0..<25 { t.feed(text: "\(line)\r\n") }
        #expect(t.buffer.lines[5].translateToString(trimRight: true) == "5")
        t.changeScrollback(13)
        #expect(t.buffer.lines[0].translateToString(trimRight: true) == "3")
        #expect(placement(t)?.row == -3)
        t.changeScrollback(12)
        #expect(placement(t) == nil)
    }

    /// The resize removes the rows below the cursor, and the image on them.
    @Test func shorterRemovesImageBelowCursor() {
        let h = makeTerminal()
        let t = h.terminal!
        t.feed(text: "\u{1b}[9;1H")
        feedImage(t)
        t.feed(text: "\u{1b}[1;1H")
        t.resize(cols: 20, rows: 5)
        #expect(t.kittyGraphicsState.placementsByKey.isEmpty)
    }

    /// The alternate screen has no scrollback, so its rows move up.
    @Test func shorterAlternateScreen() {
        let h = makeTerminal()
        let t = h.terminal!
        t.feed(text: "\u{1b}[?1049h\u{1b}[8;3H")
        feedImage(t)
        t.feed(text: "@ image\u{1b}[10;1H")
        t.resize(cols: 20, rows: 6)
        #expect(t.buffer.lines[3].translateToString(trimRight: true).hasSuffix("@ image"))
        #expect(t.kittyGraphicsState.alternate.placementsByKey.values.map(\.row) == [3])
    }

    @Test func clearScrollback() {
        let h = makeTerminal()
        let t = h.terminal!
        for line in 0..<30 { t.feed(text: "\(line)\r\n") }
        feedWrappedLineAndImage(t)
        #expect(t.buffer.yBase > 0)
        t.clearScrollback()
        #expect(t.buffer.yBase == 0)
        expectImageOnMark(t)
    }

    /// A relative placement gets its position from the visible placeholder cell of its virtual parent.
    @Test func childOfVirtualPlacement() {
        let h = makeTerminal()
        let t = h.terminal!
        let placeholder = "\u{1b}[38;5;1m\u{10EEEE}\u{0305}\u{0305}\u{1b}[39m"
        t.feed(text: String(repeating: "x", count: 60) + "\r\n")
        t.feed(text: "\u{1b}_Ga=t,f=24,s=1,v=1,i=1,q=2;/wAA\u{1b}\\")
        t.feed(text: "\u{1b}_Ga=p,U=1,i=1,p=1,c=2,r=1,q=2\u{1b}\\")
        t.feed(text: "\u{1b}_Ga=T,f=24,s=1,v=1,i=2,p=1,P=1,Q=1,H=2,c=1,r=1,C=1,q=2;/wAA\u{1b}\\")
        t.feed(text: placeholder + "@ image\r\n")
        t.resize(cols: 10, rows: 10)
        let child = t.kittyGraphicsRenderSnapshot().placements.first { $0.imageId == 2 }
        #expect(child?.geometry.row == 6 - t.buffer.yDisp)
        #expect(child?.geometry.column == 2)
    }

    // MARK: Cells that reflow moves

    /// The image is to the right of the text, on a cell that the narrow screen does not have.
    @Test func imageRightOfTextComesBack() {
        let h = makeTerminal(cols: 40)
        let t = h.terminal!
        t.feed(text: "abcdefghijkl\u{1b}[31G")
        feedImage(t)
        t.feed(text: "\r\nnext\r\n")
        for cols in [10, 7, 25, 40] {
            t.resize(cols: cols, rows: 10)
        }
        #expect(placement(t).map { [$0.row, $0.col] } == [0, 30])
    }

    /// The image covers the rows of a wrapped line, and only its first rows leave the buffer.
    @Test func tallImageOnWrappedLineLosesItsStart() {
        let h = makeTerminal(scrollback: 20)
        let t = h.terminal!
        feedImage(t, rows: 4)
        t.feed(text: String(repeating: "x", count: 75) + "\r\n")
        for line in 0..<25 { t.feed(text: "\(line)\r\n") }
        #expect(t.buffer.lines.count == 30)
        #expect(t.buffer.lines[3].isWrapped)
        t.changeScrollback(18)
        #expect(placement(t)?.row == -2)
    }

    /// The same as above, but a change of only the height removes the rows.
    @Test func tallImageOnWrappedLineInShorterScreen() {
        let h = makeTerminal(scrollback: 20)
        let t = h.terminal!
        feedImage(t, rows: 4)
        t.feed(text: String(repeating: "x", count: 75) + "\r\n")
        for line in 0..<25 { t.feed(text: "\(line)\r\n") }
        t.resize(cols: 20, rows: 8)
        #expect(placement(t)?.row == -2)
    }

    /// The shorter screen removes the last row of a wrapped line, and the image on it. The
    /// start of the line stays.
    @Test func shorterRemovesEndOfWrappedLine() {
        let h = makeTerminal()
        let t = h.terminal!
        t.feed(text: "\u{1b}[7;1H" + String(repeating: "x", count: 50))
        t.feed(text: "\u{1b}[9;5H")
        feedImage(t)
        t.feed(text: "\u{1b}[1;1H")
        #expect(placement(t)?.row == 8)
        t.resize(cols: 25, rows: 7)
        #expect(t.buffer.lines[6].getTrimmedLength() > 0)
        #expect(placement(t) == nil)
    }

    /// Without scrollback, the narrower resize removes the first row of the image's line, but
    /// not the row that it made for the rest of that line.
    @Test func narrowerRemovesStartOfLineBelowCursor() {
        let h = makeTerminal(rows: 4, scrollback: 0)
        let t = h.terminal!
        t.feed(text: "\u{1b}[3;1H" + String(repeating: "x", count: 15))
        feedImage(t)
        t.feed(text: "@zzz\u{1b}[4;1H" + String(repeating: "y", count: 15) + "\u{1b}[1;1H")
        t.resize(cols: 10, rows: 4)
        expectImageOnMark(t)
    }

    /// A child of a virtual placement follows its visible placeholder in full scrollback
    /// and stays at the placeholder's row when the screen becomes shorter.
    @Test func childOfVirtualPlacementInFullScrollback() {
        let h = makeTerminal(scrollback: 20)
        let t = h.terminal!
        let placeholder = "\u{1b}[38;5;1m\u{10EEEE}\u{0305}\u{0305}\u{1b}[39m"
        t.feed(text: "\u{1b}_Ga=t,f=24,s=1,v=1,i=1,q=2;/wAA\u{1b}\\")
        for line in 0..<40 { t.feed(text: "\(line)\r\n") }
        t.feed(text: "\u{1b}_Ga=p,U=1,i=1,p=1,c=2,r=1,q=2\u{1b}\\")
        t.feed(text: "\u{1b}_Ga=T,f=24,s=1,v=1,i=2,p=1,P=1,Q=1,H=2,c=1,r=1,C=1,q=2;/wAA\u{1b}\\")
        t.feed(text: placeholder + "@ image\r\n")
        for line in 0..<5 { t.feed(text: "\(line)\r\n") }
        let before = t.kittyGraphicsRenderSnapshot().placements.first { $0.imageId == 2 }
        #expect(before?.geometry.row == 3)
        #expect(before?.geometry.column == 2)
        t.feed(text: "\u{1b}[1;1H")
        t.resize(cols: 20, rows: 7)
        let after = t.kittyGraphicsRenderSnapshot().placements.first { $0.imageId == 2 }
        #expect(after?.geometry.row == 3)
        #expect(after?.geometry.column == 2)
    }

    /// When a virtual parent's last placeholder leaves the full scrollback, its relative child
    /// is pruned so hidden children do not accumulate without limit. The virtual parent stays.
    @Test func virtualPlacementLeavesTheScrollback() {
        let h = makeTerminal(scrollback: 5)
        let t = h.terminal!
        let placeholder = "\u{1b}[38;5;1m\u{10EEEE}\u{0305}\u{0305}\u{1b}[39m"
        t.feed(text: "\u{1b}_Ga=t,f=24,s=1,v=1,i=1,q=2;/wAA\u{1b}\\")
        t.feed(text: "\u{1b}_Ga=p,U=1,i=1,p=1,c=2,r=1,q=2\u{1b}\\")
        t.feed(text: "\u{1b}_Ga=T,f=24,s=1,v=1,i=2,p=1,P=1,Q=1,H=2,c=1,r=1,C=1,q=2;/wAA\u{1b}\\")
        t.feed(text: placeholder)
        for line in 0..<14 { t.feed(text: "\(line)\r\n") }
        #expect(placement(t, image: 2) != nil)
        t.feed(text: "\r\n")
        #expect(placement(t, image: 2) == nil)
        #expect(placement(t) != nil)
    }

    /// Programs can leave many virtual placements behind. A line that the full scrollback drops
    /// must not change their records or the generation that clears the caches of the renderer.
    @Test func droppedRowsDoNotChangeVirtualPlacements() {
        let h = makeTerminal(scrollback: 5)
        let t = h.terminal!
        t.feed(text: "\u{1b}_Ga=t,f=24,s=1,v=1,i=1,q=2;/wAA\u{1b}\\")
        for line in 0..<30 { t.feed(text: "\(line)\r\n") }
        t.feed(text: "\u{1b}_Ga=p,U=1,i=1,p=1,c=2,r=1,q=2\u{1b}\\")
        let store = t.kittyGraphicsState.primary
        let recordRow = placement(t)?.row
        let generation = store.generation
        for line in 0..<3 { t.feed(text: "\(line)\r\n") }
        #expect(placement(t)?.row == recordRow)
        #expect(store.generation == generation)
    }

    /// A child added after its virtual parent's creation cell left the scrollback stays stored
    /// without bumping generation on subsequent dropped rows, and appears when a placeholder is written.
    @Test func childAddedAfterVirtualPlacementLeft() {
        let h = makeTerminal(scrollback: 5)
        let t = h.terminal!
        let placeholder = "\u{1b}[38;5;1m\u{10EEEE}\u{0305}\u{0305}\u{1b}[39m"
        t.feed(text: "\u{1b}_Ga=t,f=24,s=1,v=1,i=1,q=2;/wAA\u{1b}\\")
        t.feed(text: "\u{1b}_Ga=p,U=1,i=1,p=1,c=2,r=1,q=2\u{1b}\\")
        for line in 0..<30 { t.feed(text: "\(line)\r\n") }
        t.feed(text: "\u{1b}_Ga=T,f=24,s=1,v=1,i=2,p=1,P=1,Q=1,H=2,c=1,r=1,C=1,q=2;/wAA\u{1b}\\")
        #expect(placement(t, image: 2) != nil)
        let generation = t.kittyGraphicsState.primary.generation
        for line in 0..<5 { t.feed(text: "\(line)\r\n") }
        #expect(placement(t, image: 2) != nil)
        #expect(t.kittyGraphicsState.primary.generation == generation)
        t.feed(text: "\u{1b}[2;1H" + placeholder)
        let child = t.kittyGraphicsRenderSnapshot().placements.first { $0.imageId == 2 }
        #expect(child?.geometry.row == 1)
        #expect(child?.geometry.column == 2)
    }

    // MARK: Preserving occupied rows when the terminal gets shorter (#974)

    /// Worked example from #974: prompt and cursor on row 4, one-cell image on row 8,
    /// row 9 blank. Shrinking from 10 to 6 discards row 9, moves rows 0-2 into scrollback,
    /// keeps the cursor on buffer row 4 (screen row 1), and keeps the image on screen row 5.
    @Test func shorterPreservesImageRowAndCursorForNextWrite() {
        let h = makeTerminal(cols: 20, rows: 10, scrollback: 500)
        let t = h.terminal!
        t.feed(text: "\u{1b}[5;1Hprompt ")
        t.feed(text: "\u{1b}[9;1H")
        feedImage(t)
        t.feed(text: "\u{1b}[5;8H")

        t.resize(cols: 20, rows: 6)

        #expect(t.buffer.yBase == 3)
        #expect(t.buffer.yDisp == 3)
        #expect(t.buffer.y == 1)
        #expect(t.buffer.x == 7)
        #expect(placement(t)?.row == 8)
        let snap = t.kittyGraphicsRenderSnapshot().placements.first { $0.imageId == 1 }
        #expect(snap?.geometry.row == 5)

        t.feed(text: "X")
        #expect(t.buffer.lines[4].translateToString(trimRight: true) == "prompt X")
        #expect(t.buffer.yBase + t.buffer.y == 4)
    }

    /// Worked example shrink/grow cycle: shrinking 10 -> 6 and growing back to 10 without
    /// intervening output restores the prompt to screen row 4 and the image to screen row 8.
    @Test func shorterThenTallerRestoresPromptAndImage() {
        let h = makeTerminal(cols: 20, rows: 10, scrollback: 500)
        let t = h.terminal!
        t.feed(text: "\u{1b}[5;1Hprompt")
        t.feed(text: "\u{1b}[9;1H")
        feedImage(t)
        t.feed(text: "\u{1b}[5;7H")

        t.resize(cols: 20, rows: 6)
        #expect(t.buffer.yBase == 3)
        #expect(t.buffer.y == 1)
        #expect(placement(t)?.row == 8)

        t.resize(cols: 20, rows: 10)
        #expect(t.buffer.yBase == 0)
        #expect(t.buffer.yDisp == 0)
        #expect(t.buffer.y == 4)
        #expect(t.buffer.lines[4].translateToString(trimRight: true) == "prompt")
        #expect(placement(t)?.row == 8)
        let snap = t.kittyGraphicsRenderSnapshot().placements.first { $0.imageId == 1 }
        #expect(snap?.geometry.row == 8)
    }

    /// Image on row 5 with cursor on row 4: shrinking 10 -> 6 removes four trailing unused
    /// rows without moving anything into scrollback.
    @Test func shorterRemovesTrailingUnusedRowsWithoutAddingHistory() {
        let h = makeTerminal(cols: 20, rows: 10, scrollback: 500)
        let t = h.terminal!
        t.feed(text: "\u{1b}[5;1Hprompt")
        t.feed(text: "\u{1b}[6;1H")
        feedImage(t)
        t.feed(text: "\u{1b}[5;7H")

        t.resize(cols: 20, rows: 6)

        #expect(t.buffer.yBase == 0)
        #expect(t.buffer.yDisp == 0)
        #expect(t.buffer.y == 4)
        #expect(t.buffer.lines.count == 6)
        #expect(placement(t)?.row == 5)
    }

    /// Regression case from #972: cursor on row 0, image on row 8, shrink to 5 rows.
    /// Cursor priority discards the image at resize and subsequent output never resurrects it.
    @Test func cursorPriorityDiscardsImageThatCannotFitWithCursor() {
        let h = makeTerminal(cols: 20, rows: 10, scrollback: 500)
        let t = h.terminal!
        t.feed(text: "\u{1b}[9;1H")
        feedImage(t)
        t.feed(text: "\u{1b}[1;1H")

        t.resize(cols: 20, rows: 5)

        #expect(t.buffer.yBase == 0)
        #expect(t.buffer.y == 0)
        #expect(placement(t) == nil)
        #expect(t.kittyGraphicsState.placementsByKey.isEmpty)

        for i in 0..<20 {
            t.feed(text: "new \(i)\r\n")
        }
        #expect(placement(t) == nil)
        #expect(t.kittyGraphicsState.placementsByKey.isEmpty)
    }

    /// Exact cursor-priority boundary: cursor on row 4 and image on row 8 span 5 rows,
    /// so shrinking to 5 preserves both, and shrinking one more row to 4 discards the image
    /// while keeping the cursor on its original buffer row.
    @Test func cursorPriorityExactBoundary() {
        let h = makeTerminal(cols: 20, rows: 10, scrollback: 500)
        let t = h.terminal!
        t.feed(text: "\u{1b}[5;1Hprompt")
        t.feed(text: "\u{1b}[9;1H")
        feedImage(t)
        t.feed(text: "\u{1b}[5;7H")

        t.resize(cols: 20, rows: 5)
        #expect(t.buffer.yBase == 4)
        #expect(t.buffer.y == 0)
        #expect(t.buffer.lines[4].translateToString(trimRight: true) == "prompt")
        #expect(placement(t)?.row == 8)

        t.resize(cols: 20, rows: 4)
        #expect(t.buffer.yBase == 4)
        #expect(t.buffer.y == 0)
        #expect(t.buffer.lines[4].translateToString(trimRight: true) == "prompt")
        #expect(placement(t) == nil)
    }

    /// Worked example with text on row 8 instead of an image (no Kitty placements):
    /// preserves the text row and keeps the cursor on its buffer line.
    @Test func shorterPreservesTextRowBelowCursorWithoutImages() {
        let h = makeTerminal(cols: 20, rows: 10, scrollback: 500)
        let t = h.terminal!
        t.feed(text: "\u{1b}[5;1Hprompt ")
        t.feed(text: "\u{1b}[9;1Hfooter")
        t.feed(text: "\u{1b}[5;8H")
        #expect(!t.hasKittyPlacements)

        t.resize(cols: 20, rows: 6)

        #expect(t.buffer.yBase == 3)
        #expect(t.buffer.yDisp == 3)
        #expect(t.buffer.y == 1)
        #expect(t.buffer.lines[4].translateToString(trimRight: true) == "prompt ")
        #expect(t.buffer.lines[8].translateToString(trimRight: true) == "footer")
        t.feed(text: "!")
        #expect(t.buffer.lines[4].translateToString(trimRight: true) == "prompt !")
    }

    /// Protects the full vertical extent of a 3-row image, a relative child extending below
    /// its parent, and a virtual placement's placeholders and relative child, while ignoring
    /// an unused virtual placement's stored row.
    @Test func shorterProtectsTallImageRelativeChildAndVirtualPlacements() {
        // 1. Three-row image starting on row 6 (covers rows 6-8), cursor on row 4.
        do {
            let h = makeTerminal(cols: 20, rows: 10, scrollback: 500)
            let t = h.terminal!
            t.feed(text: "\u{1b}[5;1Hprompt")
            t.feed(text: "\u{1b}[7;1H")
            feedImage(t, rows: 3)
            t.feed(text: "\u{1b}[5;7H")

            t.resize(cols: 20, rows: 6)
            #expect(t.buffer.yBase == 3)
            #expect(t.buffer.y == 1)
            #expect(placement(t)?.row == 6)
            let snap = t.kittyGraphicsRenderSnapshot().placements.first { $0.imageId == 1 }
            #expect(snap?.geometry.row == 3)
            #expect(snap?.geometry.rows == 3)
        }

        // 2. Relative child extending below its parent (parent row 5, child V=3 -> row 8).
        do {
            let h = makeTerminal(cols: 20, rows: 10, scrollback: 500)
            let t = h.terminal!
            t.feed(text: "\u{1b}[5;1Hprompt")
            t.feed(text: "\u{1b}[6;1H")
            feedImage(t)
            t.feed(text: "\u{1b}_Ga=T,f=24,s=1,v=1,i=2,p=1,P=1,Q=1,V=3,c=1,r=1,C=1,q=2;/wAA\u{1b}\\")
            t.feed(text: "\u{1b}[5;7H")

            t.resize(cols: 20, rows: 6)
            #expect(t.buffer.yBase == 3)
            #expect(t.buffer.y == 1)
            let child = t.kittyGraphicsRenderSnapshot().placements.first { $0.imageId == 2 }
            #expect(child?.geometry.row == 5)
        }

        // 3. Virtual placement (U=1) alone does NOT occupy its stored row, and stays reusable.
        do {
            let h = makeTerminal(cols: 20, rows: 10, scrollback: 500)
            let t = h.terminal!
            t.feed(text: "\u{1b}[5;1Hprompt")
            t.feed(text: "\u{1b}[9;1H")
            t.feed(text: "\u{1b}_Ga=t,f=24,s=1,v=1,i=1,q=2;/wAA\u{1b}\\")
            t.feed(text: "\u{1b}_Ga=p,U=1,i=1,p=1,c=1,r=1,q=2\u{1b}\\")
            t.feed(text: "\u{1b}[5;7H")

            t.resize(cols: 20, rows: 6)
            #expect(t.buffer.yBase == 0)
            #expect(t.buffer.y == 4)
            #expect(placement(t, image: 1) != nil)
        }

        // 4. Virtual placement with placeholder on row 6 and relative child at V=2 (row 8).
        do {
            let h = makeTerminal(cols: 20, rows: 10, scrollback: 500)
            let t = h.terminal!
            let placeholder = "\u{1b}[38;5;1m\u{10EEEE}\u{0305}\u{0305}\u{1b}[39m"
            t.feed(text: "\u{1b}[5;1Hprompt")
            t.feed(text: "\u{1b}[7;1H")
            t.feed(text: "\u{1b}_Ga=t,f=24,s=1,v=1,i=1,q=2;/wAA\u{1b}\\")
            t.feed(text: "\u{1b}_Ga=p,U=1,i=1,p=1,c=1,r=1,q=2\u{1b}\\")
            t.feed(text: "\u{1b}_Ga=T,f=24,s=1,v=1,i=2,p=1,P=1,Q=1,V=2,c=1,r=1,C=1,q=2;/wAA\u{1b}\\")
            t.feed(text: placeholder)
            t.feed(text: "\u{1b}[5;7H")

            t.resize(cols: 20, rows: 6)
            #expect(t.buffer.yBase == 3)
            #expect(t.buffer.y == 1)
            let child = t.kittyGraphicsRenderSnapshot().placements.first { $0.imageId == 2 }
            #expect(child?.geometry.row == 5)
        }
    }

    /// Full scrollback eviction and scrolled-up viewport preservation when shrinking.
    @Test func shorterWithFullScrollbackAndScrolledUpViewport() {
        // 1. Scrolled-up viewport keeps the same first visible line while it survives.
        do {
            let h = makeTerminal(cols: 20, rows: 10, scrollback: 50)
            let t = h.terminal!
            for i in 0..<15 {
                t.feed(text: "line \(i)\r\n")
            }
            // yBase = 6, screen rows 0..9 = buffer rows 6..15.
            t.feed(text: "\u{1b}[5;1Hprompt ")
            t.feed(text: "\u{1b}[9;1H")
            feedImage(t)
            t.feed(text: "\u{1b}[5;8H")

            // Scroll up to buffer row 2 ("line 2").
            t.buffer.yDisp = 2
            let firstVisibleBefore = t.buffer.lines[t.buffer.yDisp].translateToString(trimRight: true)
            #expect(firstVisibleBefore == "line 2")

            t.resize(cols: 20, rows: 6)
            #expect(t.buffer.lines[t.buffer.yDisp].translateToString(trimRight: true) == firstVisibleBefore)
            #expect(t.buffer.y == 1)
            t.feed(text: "Z")
            #expect(t.buffer.lines[t.buffer.yBase + t.buffer.y].translateToString(trimRight: true) == "prompt Z")
        }

        // 2. Full scrollback enforces limit, adjusts partially evicted multi-row image,
        //    removes fully evicted placements + children, and retains virtual definitions.
        do {
            let h = makeTerminal(cols: 20, rows: 10, scrollback: 5)
            let t = h.terminal!
            // Image 1 (1 row) + child (image 2) at buffer row 0 (will be fully evicted).
            t.feed(text: "\u{1b}_Ga=T,f=24,s=1,v=1,c=1,r=1,i=1,p=1,C=1,q=2;/wAA\u{1b}\\")
            t.feed(text: "\u{1b}_Ga=T,f=24,s=1,v=1,c=1,r=1,i=2,p=1,P=1,Q=1,H=1,C=1,q=2;/wAA\u{1b}\\")
            // Image 3 (4 rows) at buffer row 1 (partially evicted, bottom survives).
            t.feed(text: "\r\n\u{1b}_Ga=T,f=24,s=1,v=1,c=1,r=4,i=3,p=1,C=1,q=2;/wAA\u{1b}\\")
            // Virtual definition (image 4) stays reusable.
            t.feed(text: "\u{1b}_Ga=t,f=24,s=1,v=1,i=4,q=2;/wAA\u{1b}\\")
            t.feed(text: "\u{1b}_Ga=p,U=1,i=4,p=1,c=1,r=1,q=2\u{1b}\\")
            for i in 0..<13 {
                t.feed(text: "row \(i)\r\n")
            }
            // Buffer is full (15 lines, yBase = 5). Put prompt on screen row 4, image 5 on screen row 8.
            t.feed(text: "\u{1b}[5;1Hprompt")
            t.feed(text: "\u{1b}[9;1H")
            t.feed(text: "\u{1b}_Ga=T,f=24,s=1,v=1,c=1,r=1,i=5,p=1,C=1,q=2;/wAA\u{1b}\\")
            t.feed(text: "\u{1b}[5;7H")

            t.resize(cols: 20, rows: 6)

            // maxLength = 5 + 6 = 11; 3 rows evicted from top (14 -> 11).
            #expect(t.buffer.lines.count == 11)
            #expect(t.buffer.yBase == 5)
            #expect(t.buffer.y == 1)
            #expect(placement(t, image: 1) == nil)
            #expect(placement(t, image: 2) == nil)
            #expect(placement(t, image: 3)?.row == -2)
            #expect(placement(t, image: 4) != nil)
            #expect(placement(t, image: 5)?.row == 10)
        }
    }

    /// Simultaneous width and height shrink, then widen: image stays on its marked cell
    /// on a wrapped line and is not discarded by narrower reflow.
    @Test func shrinkBothDimensionsThenWidenKeepsImageOnWrappedMark() {
        let h = makeTerminal(cols: 20, rows: 10, scrollback: 500)
        let t = h.terminal!
        t.feed(text: "\u{1b}[4;1Hprompt")
        t.feed(text: "\u{1b}[6;1H" + String(repeating: "x", count: 12))
        feedImage(t)
        t.feed(text: "@tail")
        t.feed(text: "\u{1b}[4;7H")

        t.resize(cols: 10, rows: 6)
        expectImageOnMark(t)
        #expect(t.buffer.lines[t.buffer.yBase + t.buffer.y].translateToString(trimRight: true) == "prompt")

        t.resize(cols: 20, rows: 10)
        expectImageOnMark(t)
        #expect(t.buffer.lines[t.buffer.yBase + t.buffer.y].translateToString(trimRight: true) == "prompt")
        #expect(t.buffer.yBase == 0)
        #expect(t.buffer.y == 3)
    }

    /// Narrower reflow with scrollback protects an occupied image row at the bottom of the
    /// screen by moving top rows into scrollback instead of popping the image row.
    @Test func narrowerReflowProtectsOccupiedImageRowAtBottom() {
        let h = makeTerminal(cols: 20, rows: 6, scrollback: 500)
        let t = h.terminal!
        t.feed(text: "\u{1b}[2;1H" + String(repeating: "a", count: 16))
        t.feed(text: "\u{1b}[4;1Hprompt")
        t.feed(text: "\u{1b}[6;1H")
        feedImage(t)
        t.feed(text: "\u{1b}[4;7H")

        t.resize(cols: 10, rows: 6)

        #expect(t.buffer.yBase == 1)
        #expect(t.buffer.y == 3)
        #expect(t.buffer.lines[t.buffer.yBase + t.buffer.y].translateToString(trimRight: true) == "prompt")
        #expect(placement(t)?.row == 6)
        let snap = t.kittyGraphicsRenderSnapshot().placements.first { $0.imageId == 1 }
        #expect(snap?.geometry.row == 5)
    }

    /// With tiny scrollback (scrollback = 1), narrowing lines below a row-0 cursor must not
    /// push the cursor line off the top of the buffer; excess lines below the cursor are
    /// discarded from the bottom under cursor priority.
    @Test func smallScrollbackNarrowingBelowCursorPreservesCursorLine() {
        let h = makeTerminal(cols: 20, rows: 5, scrollback: 1)
        let t = h.terminal!
        t.feed(text: "\u{1b}[1;1Hkeep-cursor")
        t.feed(text: "\u{1b}[3;1H" + String(repeating: "x", count: 20))
        t.feed(text: "\u{1b}[4;1H" + String(repeating: "y", count: 20))
        t.feed(text: "\u{1b}[5;1H")
        feedImage(t)
        t.feed(text: "\u{1b}[1;5H")

        t.resize(cols: 5, rows: 4)

        #expect(t.buffer.yBase == 0)
        #expect(t.buffer.y == 0)
        #expect(t.buffer.lines[0].translateToString(trimRight: true) == "keep-")
        #expect(placement(t) == nil)
    }

    /// Simultaneous narrower + taller and wider + shorter resizes preserve cursor and image
    /// placement geometry cleanly.
    @Test func mixedWidthAndHeightChangesPreserveImage() {
        // Wider + shorter: a wrapped line below the cursor unwraps to fewer rows and fits.
        do {
            let h = makeTerminal(cols: 20, rows: 10, scrollback: 500)
            let t = h.terminal!
            t.feed(text: "\u{1b}[1;1Hprompt")
            t.feed(text: "\u{1b}[6;1H" + String(repeating: "x", count: 30))
            feedImage(t)
            t.feed(text: "@end\u{1b}[1;7H")

            t.resize(cols: 40, rows: 7)
            expectImageOnMark(t)
            #expect(t.buffer.yBase == 0)
            #expect(t.buffer.y == 0)
            #expect(placement(t)?.row == 5)
        }

        // Narrower + taller: keeps the wrapped image on its mark and recovers rows cleanly.
        do {
            let h = makeTerminal(cols: 20, rows: 6, scrollback: 500)
            let t = h.terminal!
            for i in 0..<4 { t.feed(text: "hist \(i)\r\n") }
            t.feed(text: "prompt\r\n" + String(repeating: "x", count: 12))
            feedImage(t)
            t.feed(text: "@mark\r\n")

            t.resize(cols: 10, rows: 10)
            expectImageOnMark(t)
        }
    }

    /// Resizing while the alternate screen is active applies the same preservation to the
    /// normal screen on return, while keeping the two screens' placements independent.
    @Test func resizeWhileAlternateScreenActivePreservesNormalScreenImageOnReturn() {
        let h = makeTerminal(cols: 20, rows: 10, scrollback: 500)
        let t = h.terminal!
        t.feed(text: "\u{1b}[5;1Hprompt")
        t.feed(text: "\u{1b}[9;1H")
        feedImage(t)
        t.feed(text: "\u{1b}[5;7H")

        t.feed(text: "\u{1b}[?1049h")
        let normalGenBefore = t.kittyGraphicsState.primary.generation
        t.feed(text: "\u{1b}[2;1H")
        t.feed(text: "\u{1b}_Ga=T,f=24,s=1,v=1,c=1,r=1,i=9,p=1,C=1,q=2;/wAA\u{1b}\\")

        t.resize(cols: 20, rows: 6)
        // Normal screen has not been resized yet; its placements and generation stay untouched.
        #expect(t.kittyGraphicsState.primary.generation == normalGenBefore)
        #expect(t.kittyGraphicsState.alternate.placementsByKey.values.first { $0.imageId == 9 } != nil)

        t.feed(text: "\u{1b}[?1049l")
        #expect(t.buffer.yBase == 3)
        #expect(t.buffer.y == 1)
        #expect(t.buffer.lines[4].translateToString(trimRight: true) == "prompt")
        #expect(placement(t, image: 1)?.row == 8)
        let snap = t.kittyGraphicsRenderSnapshot().placements.first { $0.imageId == 1 }
        #expect(snap?.geometry.row == 5)
    }

    /// Explicit erase removes applicable images, and growing the screen afterward does not
    /// recreate discarded placements.
    @Test func eraseDisplayRemovesImageAndGrowDoesNotBringItBack() {
        let h = makeTerminal(cols: 20, rows: 10, scrollback: 500)
        let t = h.terminal!
        t.feed(text: "\u{1b}[5;1Hprompt")
        t.feed(text: "\u{1b}[9;1H")
        feedImage(t)
        t.feed(text: "\u{1b}[5;7H")

        t.resize(cols: 20, rows: 6)
        #expect(placement(t) != nil)

        t.feed(text: "\u{1b}[2J")
        #expect(placement(t) == nil)
        #expect(t.kittyGraphicsState.placementsByKey.isEmpty)

        t.resize(cols: 20, rows: 10)
        #expect(placement(t) == nil)
        #expect(t.kittyGraphicsState.placementsByKey.isEmpty)
    }
}
#endif
