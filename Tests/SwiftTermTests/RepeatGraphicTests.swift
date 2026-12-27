import Testing
@testable import SwiftTerm

struct RepeatGraphicTests {
    // Positions are zero based. A control inside CSI can move the cursor
    // without changing which graphic REP repeats.
    @Test(arguments: [
        ("Q\u{1b}[2b", "QQQ", 3),
        ("Q\r\u{1b}[2b", "Q", 0),
        ("AB\u{8}\u{1b}[2b", "AB", 1),
        ("Q\u{1b}[2\rb", "QQ", 2),
        ("AB\u{1b}[2\u{8}b", "ABB", 3),
        ("Q\u{1b}[\r2b", "QQ", 2),
        ("AB\r\u{200b}\u{1b}[3b", "AB", 0),
        ("A\u{200b}\u{1b}[2b", "A", 1),
        ("Q\u{1b}[2b\u{1b}[3b", "QQQ", 3),
        ("Q\u{1b}[0m\u{1b}[2b", "Q", 1),
        ("\u{1b}[5b", "", 0),
        ("\u{1b}(0q\u{1b}[2\rb", "──", 2),
        ("éø\u{1b}[2\u{8}b", "éøø", 3),
        ("中\u{1b}[2\rb", "中中", 4),
        ("aé\u{1b}[2\u{8}b", "aéé", 3),
        ("e\u{301}\u{1b}[2\rb", "éé", 2)
    ])
    func repeatAcrossFeeds(input: String, expected: String, column: Int) {
        let bytes = Array(input.utf8)
        // A split at zero tests the whole sequence in one feed.
        for split in bytes.indices {
            let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 10, rows: 2)
            if split > 0 { terminal.feed(buffer: bytes[..<split]) }
            terminal.feed(buffer: bytes[split...])
            let row = TerminalTestHarness.lineText(buffer: terminal.buffer, row: 0)
            #expect(row == expected, "Split at byte \(split)")
            #expect(terminal.buffer.x == column, "Split at byte \(split)")
            #expect(terminal.buffer.y == 0)
        }
    }

    @Test(arguments: ["\n", "\u{b}", "\u{c}"], [false, true])
    func lineFeedEndsRepeatOnlyInGround(control: String, insideCSI: Bool) {
        let input = insideCSI ? "ab\u{1b}[2\(control)b" : "ab\(control)\u{1b}[2b"
        let bytes = Array(input.utf8)
        for split in bytes.indices {
            let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 10, rows: 2)
            if split > 0 { terminal.feed(buffer: bytes[..<split]) }
            terminal.feed(buffer: bytes[split...])
            let first = TerminalTestHarness.lineText(buffer: terminal.buffer, row: 0)
            let second = TerminalTestHarness.lineText(buffer: terminal.buffer, row: 1)
            #expect(first == "ab", "Split at byte \(split)")
            #expect(second == (insideCSI ? "  bb" : ""), "Split at byte \(split)")
            #expect(terminal.buffer.x == (insideCSI ? 4 : 2), "Split at byte \(split)")
            #expect(terminal.buffer.y == 1, "Split at byte \(split)")
        }
    }

    @Test func repeatAfterScrollUsesTheOriginalGraphic() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 10, rows: 1)
        terminal.feed(text: "Q\u{1b}[2\n")
        terminal.feed(text: "b")
        TerminalTestHarness.assertLineText(terminal.buffer, row: 0, equals: " QQ")
        TerminalTestHarness.assertCursor(terminal.buffer, col: 3, row: 0)
    }

    @Test func resetClearsRepeatSource() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 10, rows: 2)
        terminal.feed(text: "Q\u{1b}c")
        terminal.feed(text: "\u{1b}[2b")
        TerminalTestHarness.assertLineText(terminal.buffer, row: 0, equals: "")
        TerminalTestHarness.assertCursor(terminal.buffer, col: 0, row: 0)
    }
}
