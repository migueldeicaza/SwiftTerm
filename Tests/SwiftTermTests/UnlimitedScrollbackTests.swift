import Testing
@testable import SwiftTerm

struct UnlimitedScrollbackTests {
    @Test func switchingLimitsPreservesRecentHistory() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 20, rows: 4, scrollback: 2)
        terminal.feed(text: String(repeating: "line\r\n", count: 8))
        let lines = terminal.normalBuffer.lines
        let first = lines[0]
        terminal.changeScrollback(-1)
        terminal.feed(text: String(repeating: "more\r\n", count: 2_100))
        #expect(lines.count == 2_106)
        #expect(lines[0] === first)
        let retained = lines[lines.count - 6]
        terminal.changeScrollback(2)
        #expect(lines.count == 6)
        #expect(lines[0] === retained)
        #expect(terminal.normalBuffer.yBase == 2)
    }

    @Test(arguments: [false, true]) func clearingHistoryReleasesRows(eraseSavedLines: Bool) {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 20, rows: 4, scrollback: -1)
        terminal.feed(text: String(repeating: "history\r\n", count: 2_000) + "visible")
        let buffer = terminal.normalBuffer
        weak var oldestRow = buffer.lines[0]
        #expect(buffer.lines.count > terminal.rows)
        #expect(oldestRow != nil)

        if eraseSavedLines {
            terminal.feed(text: "\u{1b}[3J")
        } else {
            terminal.clearScrollback()
        }

        #expect(buffer.lines.count == terminal.rows)
        #expect(buffer.lines.maxLength == terminal.rows)
        #expect(oldestRow == nil)
        #expect(terminal.getCharacter(col: 0, row: terminal.rows - 1) == "v")

        terminal.feed(text: "\r\nregrown")
        #expect(buffer.yBase == 1)
        #expect(buffer.scrollback == -1)
    }
}
