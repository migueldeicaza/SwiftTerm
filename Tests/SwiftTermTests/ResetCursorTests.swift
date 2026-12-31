import Foundation
import Testing
@testable import SwiftTerm

@Suite("Full reset cursor")
struct ResetCursorTests {
    private final class CursorDelegate: TerminalDelegate {
        var visibility: [Bool] = []
        var styles: [CursorStyle] = []
        var events: [String] = []

        func send(source: Terminal, data: ArraySlice<UInt8>) {}
        func hideCursor(source: Terminal) {
            visibility.append(false)
            events.append("hideCursor")
        }
        func showCursor(source: Terminal) {
            visibility.append(true)
            events.append("showCursor")
        }
        func cursorStyleChanged(source: Terminal, newStyle: CursorStyle) {
            styles.append(newStyle)
            events.append("cursorStyleChanged")
        }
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
        // showCursor must precede cursorStyleChanged so hosts that fold
        // visibility into cursorStyleChanged (e.g. WasmTerminalHost) observe
        // visible: true on the reset event.
        #expect(delegate.events == ["hideCursor", "cursorStyleChanged", "showCursor", "cursorStyleChanged"])
    }

    @Test(arguments: [false, true])
    func setDefaultCursorStyleUpdatesRISAndDecscusrZeroWithoutChangingCurrent(useParser: Bool) {
        let delegate = CursorDelegate()
        let terminal = Terminal(delegate: delegate, options: TerminalOptions(cursorStyle: .blinkBlock))

        terminal.setDefaultCursorStyle(.steadyBar)

        // Changing the default must not change the current cursor style or emit a change.
        let beforeReset = terminal.makeRenderSnapshot(scope: .full).cursor
        #expect(beforeReset.style == .blinkBlock)
        #expect(beforeReset.blink)
        #expect(delegate.styles.isEmpty)

        // RIS restores the updated default.
        if useParser {
            terminal.feed(text: "\u{1b}c")
        } else {
            terminal.resetToInitialState()
        }
        let afterRIS = terminal.makeRenderSnapshot(scope: .full).cursor
        #expect(afterRIS.style == .steadyBar)
        #expect(!afterRIS.blink)
        #expect(delegate.styles == [.steadyBar])

        // CSI 0 SP q also restores the updated default after a program changes the cursor style.
        terminal.feed(text: "\u{1b}[2 q")
        #expect(terminal.makeRenderSnapshot(scope: .full).cursor.style == .steadyBlock)
        terminal.feed(text: "\u{1b}[0 q")
        let afterDecscusrZero = terminal.makeRenderSnapshot(scope: .full).cursor
        #expect(afterDecscusrZero.style == .steadyBar)
        #expect(!afterDecscusrZero.blink)

        // DECSTR also restores the updated default after a program changes the cursor style.
        terminal.feed(text: "\u{1b}[2 q")
        #expect(terminal.makeRenderSnapshot(scope: .full).cursor.style == .steadyBlock)
        if useParser {
            terminal.feed(text: "\u{1b}[!p")
        } else {
            terminal.softReset()
        }
        let afterDECSTR = terminal.makeRenderSnapshot(scope: .full).cursor
        #expect(afterDECSTR.style == .steadyBar)
        #expect(!afterDECSTR.blink)
        #expect(delegate.styles == [.steadyBar, .steadyBlock, .steadyBar, .steadyBlock, .steadyBar])
    }

    @Test(arguments: [false, true], [false, true])
    func softResetRestoresCursor(useParser: Bool, defaultBlinks: Bool) {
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
            terminal.feed(text: "\u{1b}[!p")
        } else {
            terminal.softReset()
        }

        let cursor = terminal.makeRenderSnapshot(scope: .full).cursor
        #expect(!cursor.hidden)
        #expect(cursor.blink == defaultBlinks)
        #expect(cursor.style == defaultStyle)
        #expect(delegate.visibility == [false, true])
        #expect(delegate.styles == [overriddenCursor.style, defaultStyle])
        // showCursor must precede cursorStyleChanged so hosts that fold
        // visibility into cursorStyleChanged (e.g. WasmTerminalHost) observe
        // visible: true on the reset event.
        #expect(delegate.events == ["hideCursor", "cursorStyleChanged", "showCursor", "cursorStyleChanged"])
    }

    @Test(arguments: [false, true])
    func softResetDisablesInsertModeOnBuffer(useParser: Bool) {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 12, rows: 4)
        terminal.feed(text: "abcdef\r\u{1b}[4h")
        if useParser {
            terminal.feed(text: "\u{1b}[!p")
        } else {
            terminal.softReset()
        }
        // Bulk ASCII write must overwrite "ab" instead of shifting "abcdef" right.
        terminal.feed(text: "XY")
        TerminalTestHarness.assertLineText(terminal.buffer, row: 0, equals: "XYcdef")
    }

#if os(macOS) || os(iOS)
    @MainActor
    @Test func terminalViewSetDefaultCursorStyleUpdatesRISAndDecscusrZero() {
        let view = TerminalView(frame: .zero, options: TerminalOptions(cursorStyle: .blinkBlock))

        view.setDefaultCursorStyle(.steadyBar)
        #expect(view.terminalStateSnapshot().cursorStyle == .blinkBlock)

        view.feed(text: "\u{1b}c")
        #expect(view.terminalStateSnapshot().cursorStyle == .steadyBar)

        view.feed(text: "\u{1b}[2 q")
        #expect(view.terminalStateSnapshot().cursorStyle == .steadyBlock)

        view.feed(text: "\u{1b}[0 q")
        #expect(view.terminalStateSnapshot().cursorStyle == .steadyBar)

        view.feed(text: "\u{1b}[2 q")
        #expect(view.terminalStateSnapshot().cursorStyle == .steadyBlock)

        view.feed(text: "\u{1b}[!p")
        #expect(view.terminalStateSnapshot().cursorStyle == .steadyBar)
    }

    @MainActor
    @Test func terminalViewResizePreservesCursorStyleAndBlinkAndDrawsAFrame() async {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 400, height: 240),
                                options: TerminalOptions(cursorStyle: .steadyBlock))
        view.frameDriver.invalidate()
        let source = ManualTickSource()
        let driver = FrameDriver(tickSource: source)
        driver.onTick = { [weak view] in view?.frameTick() }
        view.frameDriver = driver
        defer { driver.invalidate() }

        func drainMain() async {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
        }

        // Override both cursor shape and ?12h blink, then flush initial frames.
        view.feed(text: "\u{1b}[6 q\u{1b}[?12hhello")
        await drainMain(); source.tick(); await drainMain()
        for _ in 0..<FrameDriver.idleTickLimit { source.tick() }
        await drainMain()

        let beforeResize = view.terminal.makeRenderSnapshot(scope: .full).cursor
        #expect(beforeResize.style == .steadyBar)
        #expect(beforeResize.blink)
        let framesBefore = driver.currentCounters.frames

        view.resize(cols: 40, rows: 12)
        await drainMain(); source.tick(); await drainMain()

        let afterResize = view.terminal.makeRenderSnapshot(scope: .full).cursor
        #expect(afterResize.style == .steadyBar)
        #expect(afterResize.blink)
        #expect(driver.currentCounters.frames > framesBefore)
    }
#endif
}
