import Testing
@testable import SwiftTerm

/// DECSC and DECRC save and restore G0 to G3 and the active set, as xterm and
/// Ghostty do, not only the mapping that is active at the save.
struct SaveCursorCharsetTests {
    @Test(arguments: [
        // A designation made after the save is dropped by the restore.
        ("\u{1b}7\u{1b})0\u{1b}8\u{e}qqx", "qqx"),
        ("\u{1b}7\u{1b}*0\u{1b}8\u{1b}nqqx", "qqx"),
        ("\u{1b}7\u{1b}+0\u{1b}8\u{1b}oqqx", "qqx"),
        // An inactive designation comes back.
        ("\u{1b})0\u{1b}7\u{1b})B\u{1b}8\u{e}qqx", "──│"),
        // The active set comes back: G1 is active, so G0 has no effect.
        ("\u{1b})0\u{e}\u{1b}7\u{f}\u{1b}8\u{1b}(Bqqx", "──│"),
        ("\u{1b})0\u{e}\u{1b}7\u{f}\u{1b}8\u{1b})Bqqx", "qqx"),
        // SI after the restore selects the saved G0.
        ("\u{1b}(0\u{1b}7\u{1b}(B\u{1b}8q\u{e}q\u{f}x", "─q│"),
        // A restore with no save selects the default sets.
        ("\u{1b})0\u{e}\u{1b}8q\u{e}qx", "qqx"),
        // DECSTR clears the saved sets.
        ("\u{1b})0\u{e}\u{1b}7\u{1b}[!p\u{1b}8q\u{e}qx", "qqx"),
        // CSI s / CSI u, and private mode 1048.
        ("\u{1b}[s\u{1b})0\u{1b}[u\u{e}qqx", "qqx"),
        ("\u{1b}[?1048h\u{1b})0\u{1b}[?1048l\u{e}qqx", "qqx"),
        // Leaving the alternate screen restores the sets saved on entry.
        ("\u{1b}[?1049h\u{1b})0\u{e}\u{1b}[?1049lq\u{e}qx", "qqx"),
        ("\u{1b})0\u{1b}[?1049h\u{1b})B\u{1b}[?1049l\u{e}qqx", "──│")
    ])
    func restoreCursorRestoresTheCharacterSets(input: String, expected: String) {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 12, rows: 6)
        terminal.feed(text: input)
        #expect(TerminalTestHarness.lineText(buffer: terminal.buffer, row: 0) == expected)
    }
}
