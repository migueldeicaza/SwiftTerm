import Testing

@testable import SwiftTerm

/// `Buffer.totalLinesTrimmed` counts each line that leaves the top of the
/// scrollback, and it does not go back before a full reset.
@Suite final class TotalLinesTrimmedTests {
    private func makeTerminal(scrollback: Int = 50) -> Terminal {
        let terminal = TerminalTestHarness.makeTerminal(cols: 20, rows: 5, scrollback: scrollback).terminal
        terminal.feed(text: (0..<30).map { "line \($0)\r\n" }.joined())
        return terminal
    }

    /// The text of a scroll-invariant row.
    private func text(_ terminal: Terminal, _ row: Int) -> String? {
        terminal.getScrollInvariantLine(row: row)?.translateToString(trimRight: true)
    }

    @Test func outputCountsTheLinesItPushesOut() {
        let terminal = makeTerminal(scrollback: 10)
        // 31 rows, and 15 of them stay.
        #expect(terminal.buffer.totalLinesTrimmed == 16)
        #expect(text(terminal, 20) == "line 20")
    }

    @Test func eraseScrollbackCountsItsLines() {
        let terminal = makeTerminal(scrollback: 10)
        terminal.feed(text: "\u{1b}[3J")
        #expect(terminal.buffer.totalLinesTrimmed == 26)
        #expect(text(terminal, 25) == nil)
        #expect(text(terminal, 28) == "line 28")
        terminal.feed(text: "\u{1b}[3J")
        #expect(terminal.buffer.totalLinesTrimmed == 26)
    }

    @Test func clearScrollbackCountsItsLines() {
        let terminal = makeTerminal()
        terminal.clearScrollback()
        #expect(terminal.buffer.totalLinesTrimmed == 26)
        #expect(text(terminal, 28) == "line 28")
    }

    @Test func aSmallerScrollbackCountsTheLinesItDrops() {
        let terminal = makeTerminal()
        terminal.changeScrollback(10)
        #expect(terminal.buffer.totalLinesTrimmed == 16)
        #expect(text(terminal, 20) == "line 20")
        terminal.changeScrollback(nil)
        #expect(terminal.buffer.totalLinesTrimmed == 26)
    }

    @Test func aShorterScreenCountsTheLinesItDrops() {
        let terminal = makeTerminal(scrollback: 10)
        terminal.resize(cols: 20, rows: 3)
        #expect(terminal.buffer.totalLinesTrimmed == 18)
        #expect(text(terminal, 20) == "line 20")
        #expect(terminal.altBuffer.totalLinesTrimmed == 0)
    }

    @Test func aNarrowerScreenCountsTheRowsItDrops() {
        let terminal = TerminalTestHarness.makeTerminal(cols: 20, rows: 5, scrollback: 10).terminal
        // 15 rows: the buffer is full and nothing left it yet.
        terminal.feed(text: (0..<14).map { "line \($0) is long\r\n" }.joined())
        #expect(terminal.buffer.totalLinesTrimmed == 0)
        let count = terminal.buffer.lines.count
        terminal.resize(cols: 10, rows: 5)
        // Each of the 14 lines needs one more row.
        #expect(terminal.buffer.totalLinesTrimmed == count + 14 - terminal.buffer.lines.count)
        #expect(terminal.buffer.totalLinesTrimmed > 0)
    }

    @Test func aFullResetStartsAgain() {
        let terminal = makeTerminal(scrollback: 10)
        terminal.feed(text: "\u{1b}c")
        #expect(terminal.buffer.totalLinesTrimmed == 0)
    }
}
