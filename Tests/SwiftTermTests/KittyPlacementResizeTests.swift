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

    /// A relative placement gets its position from the cell of its virtual parent.
    @Test func childOfVirtualPlacement() {
        let h = makeTerminal()
        let t = h.terminal!
        t.feed(text: String(repeating: "x", count: 60) + "\r\n")
        t.feed(text: "\u{1b}_Ga=t,f=24,s=1,v=1,i=1,q=2;/wAA\u{1b}\\")
        t.feed(text: "\u{1b}_Ga=p,U=1,i=1,p=1,c=2,r=1,q=2\u{1b}\\")
        t.feed(text: "\u{1b}_Ga=T,f=24,s=1,v=1,i=2,p=1,P=1,Q=1,H=2,c=1,r=1,C=1,q=2;/wAA\u{1b}\\")
        t.feed(text: "@ image\r\n")
        t.resize(cols: 10, rows: 10)
        expectImageOnMark(t)
        let child = t.kittyGraphicsRenderSnapshot().placements.first { $0.imageId == 2 }
        #expect(child?.geometry.row == 6 - t.buffer.yDisp)
        #expect(child?.geometry.column == 2)
    }
}
#endif
