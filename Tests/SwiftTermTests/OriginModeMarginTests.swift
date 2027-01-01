import Testing
@testable import SwiftTerm

/// Cursor commands with origin mode and margins, as xterm does them.
final class OriginModeMarginTests {

    private func cursor(_ terminal: Terminal) -> (x: Int, y: Int) {
        (terminal.buffer.x, terminal.buffer.y)
    }

    @Test func hpaAndVpaAreRelativeToTheMarginsInOriginMode() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 20, rows: 12)
        terminal.feed(text: "\u{1b}[6;11r\u{1b}[?69h\u{1b}[5;10s\u{1b}[?6h")
        terminal.feed(text: "\u{1b}[2`")
        #expect(terminal.buffer.x == 5)
        terminal.feed(text: "\u{1b}[2d")
        #expect(terminal.buffer.y == 6)

        // They stop at the right and bottom margins.
        terminal.feed(text: "\u{1b}[99`\u{1b}[99d")
        #expect(cursor(terminal) == (9, 10))
    }

    /// As xterm, both setting and resetting DECOM home the cursor, also when
    /// the mode does not change.
    @Test(arguments: [
        // Set: the top of the scroll region.
        ("\u{1b}[2;4r\u{1b}[3;3H\u{1b}[?6h", 0, 1),
        ("\u{1b}[2;4r\u{1b}[?6h\u{1b}[2;3H\u{1b}[?6h", 0, 1),
        // Set from a pending wrap.
        ("\u{1b}[2;4r\u{1b}[3;1H123456789012\u{1b}[?6h", 0, 1),
        // Reset: the top left of the screen.
        ("\u{1b}[2;4r\u{1b}[?6h\u{1b}[2;3H\u{1b}[?6l", 0, 0),
        ("\u{1b}[2;4r\u{1b}[3;3H\u{1b}[?6l", 0, 0),
        // With DECLRMM, set also goes to the left margin.
        ("\u{1b}[2;4r\u{1b}[?69h\u{1b}[3;8s\u{1b}[4;5H\u{1b}[?6h", 2, 1),
        ("\u{1b}[2;4r\u{1b}[?69h\u{1b}[3;8s\u{1b}[?6h\u{1b}[2;2H\u{1b}[?6l", 0, 0),
        ("\u{1b}[2;4r\u{1b}[?69h\u{1b}[3;8s\u{1b}[?69l\u{1b}[3;3H\u{1b}[?6h", 0, 1),
    ])
    func originModeHomesTheCursor(input: String, x: Int, y: Int) {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 12, rows: 6)
        terminal.feed(text: input)
        #expect(cursor(terminal) == (x, y))
        terminal.feed(text: "x")
        #expect(terminal.getCharacter(col: x, row: y) == "x")
    }

    @Test func hpaAndVpaAreAbsoluteWithoutOriginMode() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 20, rows: 12)
        terminal.feed(text: "\u{1b}[6;11r\u{1b}[?69h\u{1b}[5;10s")
        terminal.feed(text: "\u{1b}[2`\u{1b}[2d")
        #expect(cursor(terminal) == (1, 1))
        terminal.feed(text: "\u{1b}[99`\u{1b}[99d")
        #expect(cursor(terminal) == (19, 11))
    }

    @Test func indexBelowTheScrollRegionStopsAtTheLastRowWithoutScrolling() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 20, rows: 12)
        terminal.feed(text: "\u{1b}[4;5r\u{1b}[4;1Hkeep\u{1b}[6;1Hx")
        for _ in 0..<20 {
            terminal.feed(text: "\u{1b}D")
        }
        #expect(terminal.buffer.y == 11)
        #expect(terminal.getLine(row: 3)?.translateToString(trimRight: true) == "keep")
    }

    @Test func autowrapBelowTheScrollRegionMovesDownWithoutScrolling() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 8, rows: 6)
        terminal.feed(text: "\u{1b}[1;3r\u{1b}[1;1Hkeep\u{1b}[5;1Hhttps://a.b/c")
        #expect(cursor(terminal) == (5, 5))
        #expect(terminal.getLine(row: 0)?.translateToString(trimRight: true) == "keep")
        #expect(terminal.getLine(row: 4)?.translateToString(trimRight: true) == "https://")
        #expect(terminal.getLine(row: 5)?.translateToString(trimRight: true) == "a.b/c")

        // On the last row of the screen the cursor stays, and the region
        // does not scroll.
        terminal.feed(text: "\u{1b}[6;1Hlastline9")
        #expect(cursor(terminal) == (1, 5))
        #expect(terminal.getLine(row: 0)?.translateToString(trimRight: true) == "keep")
        #expect(terminal.getLine(row: 5)?.translateToString(trimRight: true) == "9astline")
    }

    @Test func nextLineOutsideTheLeftRightMarginsDoesNotScroll() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 20, rows: 12)
        terminal.feed(text: "\u{1b}[2;5r\u{1b}[?69h\u{1b}[2;5s\u{1b}[5;3Hx")
        terminal.feed(text: "\u{1b}[5;6H\u{1b}E")
        // The cursor goes to the left margin, and the region does not scroll.
        #expect(cursor(terminal) == (1, 4))
        #expect(terminal.getCharacter(col: 2, row: 4) == "x")
    }

    @Test func screenAlignmentResetsTheMargins() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 20, rows: 12)
        terminal.feed(text: "\u{1b}[?69h\u{1b}[2;3s\u{1b}[4;5r\u{1b}#8")
        #expect(terminal.buffer.scrollTop == 0)
        #expect(terminal.buffer.scrollBottom == 11)
        #expect(terminal.buffer.marginLeft == 0)
        #expect(terminal.buffer.marginRight == 19)
    }

    @Test func resettingLeftRightMarginModeResetsTheMargins() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 20, rows: 12)
        terminal.feed(text: "\u{1b}[?69h\u{1b}[5;7s\u{1b}[?69l")
        #expect(terminal.buffer.marginLeft == 0)
        #expect(terminal.buffer.marginRight == 19)
    }
}
