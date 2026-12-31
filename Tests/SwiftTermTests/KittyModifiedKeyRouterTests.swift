#if os(macOS)
import AppKit
import Testing
@testable import SwiftTerm

@MainActor
struct KittyModifiedKeyRouterTests {
    private final class Capture: TerminalViewDelegate {
        var sent: [UInt8] = []
        func send(source: TerminalView, data: ArraySlice<UInt8>) { sent += data }
        func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
        func setTerminalTitle(source: TerminalView, title: String) {}
        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
        func scrolled(source: TerminalView, position: Double) {}
        func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    }

    private func makeView(kittyFlags: Int) -> (TerminalView, Capture) {
        let view = TerminalView(frame: NSRect(x: 0, y: 0, width: 480, height: 200))
        let capture = Capture()
        view.terminalDelegate = capture
        view.feed(text: "\u{1b}[>\(kittyFlags)u")
        return (view, capture)
    }

    private func keyEvent(_ type: NSEvent.EventType,
                          text: String,
                          ignoringModifiers: String? = nil,
                          code: UInt16,
                          modifiers: NSEvent.ModifierFlags,
                          isARepeat: Bool = false) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers,
                                      timestamp: 0, windowNumber: 0, context: nil, characters: text,
                                      charactersIgnoringModifiers: ignoringModifiers ?? text,
                                      isARepeat: isARepeat, keyCode: code))
    }

    private func pressAndRelease(_ text: String, ignoringModifiers: String? = nil,
                                 code: UInt16, modifiers: NSEvent.ModifierFlags,
                                 kittyFlags: Int) throws -> String {
        let (view, capture) = makeView(kittyFlags: kittyFlags)
        view.keyDown(with: try keyEvent(.keyDown, text: text, ignoringModifiers: ignoringModifiers,
                                        code: code, modifiers: modifiers))
        view.keyUp(with: try keyEvent(.keyUp, text: text, ignoringModifiers: ignoringModifiers,
                                      code: code, modifiers: modifiers))
        return String(decoding: capture.sent, as: UTF8.self)
    }

    private func pressRepeatAndRelease(_ text: String, ignoringModifiers: String? = nil,
                                       code: UInt16, modifiers: NSEvent.ModifierFlags,
                                       kittyFlags: Int) throws -> String {
        let (view, capture) = makeView(kittyFlags: kittyFlags)
        view.keyDown(with: try keyEvent(.keyDown, text: text, ignoringModifiers: ignoringModifiers,
                                        code: code, modifiers: modifiers, isARepeat: false))
        view.keyDown(with: try keyEvent(.keyDown, text: text, ignoringModifiers: ignoringModifiers,
                                        code: code, modifiers: modifiers, isARepeat: true))
        view.keyUp(with: try keyEvent(.keyUp, text: text, ignoringModifiers: ignoringModifiers,
                                      code: code, modifiers: modifiers, isARepeat: false))
        return String(decoding: capture.sent, as: UTF8.self)
    }

    // T5
    @Test func shiftEscapePressAndReleaseMatch() throws {
        #expect(try pressAndRelease("\u{1b}", code: 53, modifiers: .shift, kittyFlags: 2)
                == "\u{1b}[27;2u\u{1b}[27;2:3u")
    }

    // T6
    @Test func capsLockReturnStaysLegacy() throws {
        for flags in 1...3 {
            #expect(try pressAndRelease("\r", code: 36, modifiers: .capsLock, kittyFlags: flags) == "\r")
        }
    }

    // Router finding 1: Control with Escape, Enter, Tab and Backspace
    @Test func controlSpecialKeysSendFunctionalKeyInKittyMode() throws {
        for flags in [2, 3] {
            #expect(try pressAndRelease("\u{1b}", code: 53, modifiers: .control, kittyFlags: flags)
                    == "\u{1b}[27;5u\u{1b}[27;5:3u")
            #expect(try pressAndRelease("\r", code: 36, modifiers: .control, kittyFlags: flags)
                    == "\u{1b}[13;5u")
            #expect(try pressAndRelease("\t", code: 48, modifiers: .control, kittyFlags: flags)
                    == "\u{1b}[9;5u")
            #expect(try pressAndRelease("\u{08}", ignoringModifiers: "\u{08}", code: 51,
                                        modifiers: .control, kittyFlags: flags)
                    == "\u{1b}[127;5u")
        }
    }

    // Router finding 2: held (repeat) keys via doCommand report repeat event type
    @Test func heldModifiedSpecialKeysAndPlainEscapeReportRepeats() throws {
        for flags in [2, 3] {
            #expect(try pressRepeatAndRelease("\r", code: 36, modifiers: .shift, kittyFlags: flags)
                    == "\u{1b}[13;2u\u{1b}[13;2:2u")
            #expect(try pressRepeatAndRelease("\u{19}", code: 48, modifiers: .shift, kittyFlags: flags)
                    == "\u{1b}[9;2u\u{1b}[9;2:2u")
            #expect(try pressRepeatAndRelease("\u{7f}", code: 51, modifiers: .shift, kittyFlags: flags)
                    == "\u{1b}[127;2u\u{1b}[127;2:2u")
            #expect(try pressRepeatAndRelease("\u{1b}", code: 53, modifiers: .shift, kittyFlags: flags)
                    == "\u{1b}[27;2u\u{1b}[27;2:2u\u{1b}[27;2:3u")
            #expect(try pressRepeatAndRelease("\u{1b}", code: 53, modifiers: .control, kittyFlags: flags)
                    == "\u{1b}[27;5u\u{1b}[27;5:2u\u{1b}[27;5:3u")
            #expect(try pressRepeatAndRelease("\r", code: 36, modifiers: [], kittyFlags: flags)
                    == "\r\r")
        }

        // Plain Escape under flag 2: legacy press, CSI u repeat and release
        #expect(try pressRepeatAndRelease("\u{1b}", code: 53, modifiers: [], kittyFlags: 2)
                == "\u{1b}\u{1b}[27;1:2u\u{1b}[27;1:3u")
        // Plain Escape under flags 1+2: CSI u press, repeat and release
        #expect(try pressRepeatAndRelease("\u{1b}", code: 53, modifiers: [], kittyFlags: 3)
                == "\u{1b}[27u\u{1b}[27;1:2u\u{1b}[27;1:3u")
    }

    // Router finding 3: Shift+Tab and Ctrl+Backspace releases use functional key
    @Test func shiftTabAndControlBackspaceReleasesRespectReportAllKeys() throws {
        for flags in [2, 3] {
            #expect(try pressAndRelease("\u{19}", code: 48, modifiers: .shift, kittyFlags: flags)
                    == "\u{1b}[9;2u")
            #expect(try pressAndRelease("\u{08}", ignoringModifiers: "\u{08}", code: 51,
                                        modifiers: .control, kittyFlags: flags)
                    == "\u{1b}[127;5u")
        }

        // With reportAllKeys + reportEvents (flag 10), releases use the real keycode (9 / 127), not 25 / 8.
        #expect(try pressAndRelease("\u{19}", code: 48, modifiers: .shift, kittyFlags: 10)
                == "\u{1b}[9;2u\u{1b}[9;2:3u")
        #expect(try pressAndRelease("\u{08}", ignoringModifiers: "\u{08}", code: 51,
                                    modifiers: .control, kittyFlags: 10)
                == "\u{1b}[127;5u\u{1b}[127;5:3u")
    }

    // Flag 4 alone (reportAlternates): Command+Enter sends CR, as kitty does.
    @Test func commandEnterWithAlternatesAloneSendsCarriageReturn() throws {
        #expect(try pressAndRelease("\r", code: 36, modifiers: .command, kittyFlags: 4) == "\r")
    }
}
#endif
