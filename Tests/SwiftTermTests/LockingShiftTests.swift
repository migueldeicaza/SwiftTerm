import Testing
@testable import SwiftTerm

/// LS2 and LS3 select GL, the set that ASCII text uses. LS1R, LS2R and LS3R
/// select GR, which SwiftTerm does not implement, so they change nothing.
struct LockingShiftTests {
    @Test(arguments: [
        ("\u{1b})0\u{1b}~qqx", "qqx"),
        ("\u{1b}*0\u{1b}}qqx", "qqx"),
        ("\u{1b}+0\u{1b}|qqx", "qqx"),
        // The active left set stays active.
        ("\u{1b})0\u{e}\u{1b}}qqx", "──│"),
        ("\u{1b}(0\u{1b}~qqx", "──│"),
        // The left shifts still work.
        ("\u{1b})0\u{e}qqx", "──│"),
        ("\u{1b}*0\u{1b}nqqx", "──│"),
        ("\u{1b}+0\u{1b}oqqx", "──│")
    ])
    func onlyLeftShiftsChangeTheTextSet(input: String, expected: String) {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 12, rows: 6)
        terminal.feed(text: input)
        #expect(TerminalTestHarness.lineText(buffer: terminal.buffer, row: 0) == expected)
    }
}
