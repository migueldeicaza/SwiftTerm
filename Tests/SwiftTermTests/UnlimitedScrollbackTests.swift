import Testing
@testable import SwiftTerm

struct UnlimitedScrollbackTests {
    @Test(arguments: [-2, Int.min]) func invalidLimitsKeepTheViewport(limit: Int) {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 20, rows: 4, scrollback: limit)
        let lines = terminal.normalBuffer.lines
        #expect(lines.maxLength == 4)
        terminal.resize(cols: 20, rows: 6)
        #expect(lines.maxLength == 6)

        terminal.changeScrollback(-1)
        terminal.feed(text: String(repeating: "line\r\n", count: 10) + "visible")
        terminal.changeScrollback(limit)
        #expect(lines.maxLength == 6)
        #expect(lines.count == 6)
        #expect(terminal.normalBuffer.yBase == 0)
        #expect(terminal.getCharacter(col: 0, row: 5) == "v")
    }

    @Test func onlyRegionsThatAddHistoryGrowTheRing() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 20, rows: 4, scrollback: -1)
        let lines = terminal.normalBuffer.lines
        let first = lines[0]
        terminal.feed(text: "\u{1b}[2;4r\u{1b}[4;1H\n")
        #expect(lines.maxLength == 4)
        #expect(lines.count == 4)

        terminal.feed(text: "\u{1b}[1;3r\u{1b}[3;1H\n")
        #expect(lines.count == 5)
        #expect(lines[0] === first)
        #expect(terminal.normalBuffer.yBase == 1)
    }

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
