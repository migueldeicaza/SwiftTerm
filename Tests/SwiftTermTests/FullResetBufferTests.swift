import Testing
@testable import SwiftTerm

/// Verifies that a full reset (RIS, `ESC c`, and `resetToInitialState()`)
/// resets both normal and alternate buffers cleanly without copying stale
/// cursor, pending-wrap, saved-cursor, or tab-stop state across screens.
@Suite("Full reset buffer and alternate screen state")
struct FullResetBufferTests {
    @Test(
        "RIS homes the cursor and cancels pending wrap regardless of prior alternate screen use",
        arguments: [
            "\u{1b}[?1049h\u{1b}[4;8Hvim",
            "\u{1b}[?1047h\u{1b}[4;8Hvim",
            "\u{1b}[?47h\u{1b}[4;8Hvim",
            "\u{1b}[?1049h\u{1b}[4;1H0123456789AB",
            "\u{1b}[?47h\u{1b}[4;1H0123456789AB",
            "\u{1b}[?47h\u{1b}[4;8Hvim\u{1b}[?47l",
            "\u{1b}[?47h\u{1b}[4;8Hvim\u{1b}[?47l\u{1b}[H",
            "\u{1b}[?47h\u{1b}[4;1H0123456789AB\u{1b}[?47l",
        ]
    )
    func risHomesCursorAndCancelsPendingWrap(before: String) {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 12, rows: 6)

        terminal.feed(text: before + "\u{1b}c")

        #expect(!terminal.isCurrentBufferAlternate)
        #expect(terminal.buffer === terminal.normalBuffer)
        #expect(terminal.getCursorLocation() == (x: 0, y: 0))
        #expect(!terminal.buffer.pendingWrap)
        #expect(terminal.altBuffer.x == 0)
        #expect(terminal.altBuffer.y == 0)
        #expect(!terminal.altBuffer.pendingWrap)

        // Writing immediately must start at (0, 0) without wrapping to row 1.
        terminal.feed(text: "$ ls")
        TerminalTestHarness.assertLineText(terminal.buffer, row: 0, equals: "$ ls")
        TerminalTestHarness.assertLineText(terminal.buffer, row: 1, equals: "")
        TerminalTestHarness.assertLineText(terminal.buffer, row: 3, equals: "")
        #expect(terminal.getCursorLocation() == (x: 4, y: 0))
    }

    @Test("RIS clears an inactive alternate screen left populated by mode 47")
    func risClearsInactiveAlternateScreen() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 12, rows: 4)

        terminal.feed(text: "main\u{1b}[?47h\u{1b}[2;3Halt\u{1b}[?47l\u{1b}c")
        #expect(!terminal.isCurrentBufferAlternate)
        TerminalTestHarness.assertLineText(terminal.buffer, row: 0, equals: "")
        #expect(terminal.getCursorLocation() == (x: 0, y: 0))

        terminal.feed(text: "\u{1b}[?47h")
        #expect(terminal.isCurrentBufferAlternate)
        #expect(terminal.getCursorLocation() == (x: 0, y: 0))
        for row in 0..<4 {
            TerminalTestHarness.assertLineText(terminal.buffer, row: row, equals: "")
        }
    }

    @Test("RIS resets tab stops on both the normal and alternate buffers")
    func risResetsTabStopsOnBothBuffers() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 20, rows: 4)

        // Replace default tab stops with custom ones on both buffers.
        terminal.feed(text: "\u{1b}[3g\u{1b}[1;5H\u{1b}H")
        terminal.feed(text: "\u{1b}[?47h\u{1b}[3g\u{1b}[1;4H\u{1b}H")
        terminal.feed(text: "\u{1b}c")

        // Normal screen must be back to 8-column default tab stops.
        terminal.feed(text: "\t")
        #expect(terminal.getCursorLocation() == (x: 8, y: 0))

        // Alternate screen must also have 8-column default tab stops.
        terminal.feed(text: "\u{1b}[?47h\u{1b}[1;1H\t")
        #expect(terminal.isCurrentBufferAlternate)
        #expect(terminal.getCursorLocation() == (x: 8, y: 0))
    }

    @Test("RIS resets DECSC saved cursor state on both buffers")
    func risResetsSavedCursorOnBothBuffers() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 12, rows: 6)

        // Save non-default cursor, style, and pending wrap on both screens.
        terminal.feed(text: "\u{1b}[4;5H\u{1b}[31m\u{1b}7")
        terminal.feed(text: "\u{1b}[?47h\u{1b}[3;1H\u{1b}[32m0123456789AB\u{1b}7")
        terminal.feed(text: "\u{1b}c")

        // DECRC on normal screen must restore (0, 0) with default attributes and no pending wrap.
        terminal.feed(text: "\u{1b}[2;3H\u{1b}8")
        #expect(terminal.getCursorLocation() == (x: 0, y: 0))
        #expect(!terminal.buffer.pendingWrap)
        terminal.feed(text: "N")
        #expect(terminal.getCharData(col: 0, row: 0)?.attribute == CharData.defaultAttr)

        // DECRC on alternate screen must also restore (0, 0) with default attributes and no pending wrap.
        terminal.feed(text: "\u{1b}[?47h\u{1b}[2;3H\u{1b}8")
        #expect(terminal.isCurrentBufferAlternate)
        #expect(terminal.getCursorLocation() == (x: 0, y: 0))
        #expect(!terminal.buffer.pendingWrap)
        terminal.feed(text: "A")
        #expect(terminal.getCharData(col: 0, row: 0)?.attribute == CharData.defaultAttr)
    }

    @Test("RIS after resizing while on the alternate screen resets both buffers to the current grid")
    func risAfterDeferredResizeOnAlternateScreen() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 20, rows: 8, scrollback: 100)

        terminal.feed(text: "line 1\r\nline 2\r\n")
        terminal.feed(text: "\u{1b}[?1049h")
        // Resizing on the alternate screen defers normalBuffer reflow.
        terminal.resize(cols: 12, rows: 5)
        terminal.feed(text: "\u{1b}[5;10Hhi\u{1b}c")

        #expect(!terminal.isCurrentBufferAlternate)
        #expect(terminal.normalBuffer.cols == 12)
        #expect(terminal.normalBuffer.rows == 5)
        #expect(terminal.altBuffer.cols == 12)
        #expect(terminal.altBuffer.rows == 5)
        #expect(terminal.getCursorLocation() == (x: 0, y: 0))
        #expect(!terminal.buffer.pendingWrap)

        // Re-entering the alternate screen works cleanly at the new dimensions.
        terminal.feed(text: "\u{1b}[?1049hOK")
        #expect(terminal.isCurrentBufferAlternate)
        TerminalTestHarness.assertLineText(terminal.buffer, row: 0, equals: "OK")
        #expect(terminal.getCursorLocation() == (x: 2, y: 0))
    }

    @Test("Direct resetToInitialState shares cellArena and resets both buffers")
    func directResetToInitialStateResetsBothBuffers() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 12, rows: 6)

        terminal.feed(text: "\u{1b}[?1049h\u{1b}[4;1H0123456789AB\u{1b}7")
        terminal.resetToInitialState()

        #expect(!terminal.isCurrentBufferAlternate)
        #expect(terminal.buffer === terminal.normalBuffer)
        #expect(terminal.normalBuffer.cellArena === terminal.altBuffer.cellArena)
        #expect(terminal.getCursorLocation() == (x: 0, y: 0))
        #expect(!terminal.buffer.pendingWrap)

        terminal.feed(text: "\u{1b}[?47h\u{1b}[3;3H\u{1b}8")
        #expect(terminal.getCursorLocation() == (x: 0, y: 0))
        #expect(!terminal.buffer.pendingWrap)
    }

    @Test("Normal DECRST 47, 1047, and 1049 switches still preserve their cursor semantics")
    func normalScreenSwitchesPreserveCursorSemantics() {
        // Mode 47 keeps the alt screen's cursor and pending wrap when returning to normal.
        do {
            let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 12, rows: 6)
            terminal.feed(text: "\u{1b}[?47h\u{1b}[4;1H0123456789AB\u{1b}[?47l")
            #expect(!terminal.isCurrentBufferAlternate)
            #expect(terminal.getCursorLocation() == (x: 11, y: 3))
            #expect(terminal.buffer.pendingWrap)
        }

        // Mode 1047 also copies the alt screen's cursor while clearing the alt buffer.
        do {
            let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 12, rows: 6)
            terminal.feed(text: "\u{1b}[?1047h\u{1b}[3;5Hxy\u{1b}[?1047l")
            #expect(!terminal.isCurrentBufferAlternate)
            #expect(terminal.getCursorLocation() == (x: 6, y: 2))
        }

        // Mode 1049 restores the primary screen's saved cursor.
        do {
            let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 12, rows: 6)
            terminal.feed(text: "\u{1b}[2;4H\u{1b}[?1049h\u{1b}[5;8Hvim\u{1b}[?1049l")
            #expect(!terminal.isCurrentBufferAlternate)
            #expect(terminal.getCursorLocation() == (x: 3, y: 1))
        }
    }
}
