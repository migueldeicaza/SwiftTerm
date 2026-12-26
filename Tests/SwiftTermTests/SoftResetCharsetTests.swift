import Testing
@testable import SwiftTerm

/// DECSTR (`CSI ! p`) puts the character sets back to their initial state, as
/// xterm's `resetCharsets` does: G0 to G3 lose their designation, and G0 is
/// the active set.
struct SoftResetCharsetTests {
    @Test(arguments: [
        // The line-drawing set in G0, G1, G2 and G3, each active at the reset.
        "\u{1b}(0\u{1b}[!pqqx",
        "\u{1b})0\u{e}\u{1b}[!pqqx",
        "\u{1b}*0\u{1b}n\u{1b}[!pqqx",
        "\u{1b}+0\u{1b}o\u{1b}[!pqqx",
        // A shift after the reset does not bring the old designation back.
        "\u{1b})0\u{1b}[!p\u{e}qqx",
        "\u{1b}*0\u{1b}[!p\u{1b}nqqx",
        "\u{1b}+0\u{1b}[!p\u{1b}oqqx"
    ])
    func decstrResetsTheCharacterSets(input: String) {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 12, rows: 6)
        terminal.feed(text: input)
        #expect(TerminalTestHarness.lineText(buffer: terminal.buffer, row: 0) == "qqx")
    }

    @Test func characterSetsCanBeDesignatedAfterDecstr() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 12, rows: 6)
        terminal.feed(text: "\u{1b}(0\u{1b}[!pq\u{1b}(0qx")
        #expect(TerminalTestHarness.lineText(buffer: terminal.buffer, row: 0) == "q─│")
    }
}
