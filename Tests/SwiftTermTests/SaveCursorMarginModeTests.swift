import Testing
@testable import SwiftTerm

/// DECSC and DECRC do not include the left and right margin mode (DECLRMM),
/// as in xterm (`DECSC_FLAGS`) and Ghostty (`SavedCursor`).
struct SaveCursorMarginModeTests {
    @Test(arguments: [
        // Set after the save, or with no save: the restore keeps it on.
        ("\u{1b}7\u{1b}[?69h\u{1b}8", true),
        ("\u{1b}[?69h\u{1b}8", true),
        ("\u{1b}[?1048h\u{1b}[?69h\u{1b}[?1048l", true),
        ("\u{1b}[?1049h\u{1b}[?69h\u{1b}[?1049l", true),
        // Reset after the save: the restore keeps it off.
        ("\u{1b}[?69h\u{1b}7\u{1b}[?69l\u{1b}8", false),
        // DECSTR still resets it.
        ("\u{1b}[?69h\u{1b}7\u{1b}[!p\u{1b}8", false)
    ])
    func restoreCursorKeepsTheMarginMode(input: String, expected: Bool) {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 12, rows: 6)
        terminal.feed(text: input)
        #expect(terminal.marginMode == expected)
    }

    @Test func restoreCursorKeepsTheMargins() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 12, rows: 6)
        // Text after the restore wraps at the right margin, column 5.
        terminal.feed(text: "\u{1b}7\u{1b}[?69h\u{1b}[2;5s\u{1b}8abcdefg")
        #expect(TerminalTestHarness.lineText(buffer: terminal.buffer, row: 0) == "abcde")
        #expect(TerminalTestHarness.lineText(buffer: terminal.buffer, row: 1) == " fg")
    }
}
