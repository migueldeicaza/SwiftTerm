import Testing
@testable import SwiftTerm

@Suite("Full reset cursor")
struct ResetCursorTests {
    private final class CursorDelegate: TerminalDelegate {
        var visibility: [Bool] = []
        var styles: [CursorStyle] = []

        func send(source: Terminal, data: ArraySlice<UInt8>) {}
        func hideCursor(source: Terminal) { visibility.append(false) }
        func showCursor(source: Terminal) { visibility.append(true) }
        func cursorStyleChanged(source: Terminal, newStyle: CursorStyle) { styles.append(newStyle) }
    }

    @Test(arguments: [false, true], [false, true])
    func fullResetRestoresCursor(useParser: Bool, defaultBlinks: Bool) {
        let delegate = CursorDelegate()
        let defaultStyle: CursorStyle = defaultBlinks ? .blinkUnderline : .steadyUnderline
        let terminal = Terminal(delegate: delegate, options: TerminalOptions(cursorStyle: defaultStyle))
        terminal.feed(text: "\u{1b}[?25l")
        if defaultBlinks {
            terminal.feed(text: "\u{1b}[6 q")
        } else {
            terminal.feed(text: "\u{1b}[?12h\u{1b}[5 q")
        }
        let overriddenCursor = terminal.makeRenderSnapshot(scope: .full).cursor
        #expect(overriddenCursor.hidden)
        #expect(overriddenCursor.blink == !defaultBlinks)

        if useParser {
            terminal.feed(text: "\u{1b}c")
        } else {
            terminal.resetToInitialState()
        }

        let cursor = terminal.makeRenderSnapshot(scope: .full).cursor
        #expect(!cursor.hidden)
        #expect(cursor.blink == defaultBlinks)
        #expect(cursor.style == defaultStyle)
        #expect(delegate.visibility == [false, true])
        #expect(delegate.styles == [overriddenCursor.style, defaultStyle])
    }
}
