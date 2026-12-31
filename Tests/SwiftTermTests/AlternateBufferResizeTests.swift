import Testing
@testable import SwiftTerm

/// The alternate buffer is empty while the normal screen is shown. A resize to
/// fewer rows at that time must still shorten its ring to the new row count;
/// otherwise the next time a program enters the alternate screen it scrolls into
/// the spare ring slots, the alternate screen gets scrollback (`yBase > 0`), and
/// later resizes can leave visible rows past `lines.count` at an old width.
@Suite("Alternate buffer resize")
struct AlternateBufferResizeTests {
    @Test("Shrinking while the alternate buffer is hidden gives it no scrollback")
    func shrinkWhileHiddenLeavesNoScrollback() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 80, rows: 40, scrollback: 500)
        // Use the alternate screen once at the taller size, then leave it (it is cleared).
        terminal.feed(text: "\u{1b}[?1049h")
        terminal.feed(text: "\u{1b}[?1049l")

        terminal.resize(cols: 80, rows: 10)
        #expect(terminal.altBuffer.lines.maxLength == 10)

        terminal.feed(text: "\u{1b}[?1049h")
        terminal.feed(text: String(repeating: "\n", count: 30))

        #expect(terminal.isCurrentBufferAlternate)
        #expect(terminal.buffer.yBase == 0)
        #expect(terminal.buffer.lines.count == 10)
    }

    @Test("Printing a full row after alternate-screen resizes does not trap")
    func printAfterAlternateScreenResizes() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 64, rows: 42, scrollback: 500)
        terminal.feed(text: "\u{1b}[?1049h")
        terminal.resize(cols: 112, rows: 34)
        terminal.feed(text: "\u{1b}[?1049l")
        terminal.resize(cols: 35, rows: 7)
        terminal.feed(text: "\u{1b}[?1049h" + String(repeating: "\n", count: 10))
        // Without the ring-length fix, the line feeds above scroll into spare
        // ring slots and yBase is 4 here.
        #expect(terminal.buffer.yBase == 0)
        terminal.feed(text: "\u{1b}[H")
        terminal.resize(cols: 68, rows: 33)
        terminal.feed(text: "\u{1b}[30H")
        terminal.resize(cols: 79, rows: 48)

        // Read every visible row, as drawing does.
        let buffer = terminal.buffer
        for row in buffer.yBase..<(buffer.yBase + terminal.rows) {
            _ = buffer.lines[row]
        }

        terminal.resize(cols: 104, rows: 47)
        // This print must not trap. It failed the precondition in
        // CellStoragePage.setPackedAsciiRun when the alternate screen had
        // scrollback and resize did not widen the rows past `lines.count`.
        terminal.feed(text: "\u{1b}[46H" + String(repeating: "a", count: 104))

        let current = terminal.buffer
        #expect(current.yBase == 0)
        for row in current.yBase..<(current.yBase + terminal.rows) {
            #expect(current.lines[row].count == terminal.cols)
        }
    }
}
