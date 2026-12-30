#if os(macOS)
import AppKit
import Carbon.HIToolbox
import Testing
@testable import SwiftTerm

/// Option+Left and Option+Right move by word, unless the program enabled the
/// kitty keyboard protocol.
@MainActor
struct OptionArrowWordMovementTests {
    private final class Capture: TerminalViewDelegate {
        var sent: [UInt8] = []
        func send(source: TerminalView, data: ArraySlice<UInt8>) { sent += data }
        func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
        func setTerminalTitle(source: TerminalView, title: String) {}
        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
        func scrolled(source: TerminalView, position: Double) {}
        func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
        func bell(source: TerminalView) {}
        func clipboardCopy(source: TerminalView, content: Data) {}
        func clipboardRead(source: TerminalView) -> Data? { nil }
        func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
        func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    }

    @Test func optionLeftAndRightMoveByWord() throws {
        let cases: [(Int, String, NSEvent.ModifierFlags, String, String)] = [
            (kVK_LeftArrow, "\u{F702}", .option, "", "\u{1b}b"),
            (kVK_RightArrow, "\u{F703}", .option, "", "\u{1b}f"),
            (kVK_UpArrow, "\u{F700}", .option, "", "\u{1b}[1;3A"),
            (kVK_LeftArrow, "\u{F702}", [.option, .shift], "", "\u{1b}[1;4D"),
            (kVK_LeftArrow, "\u{F702}", [], "", "\u{1b}[D"),
            (kVK_LeftArrow, "\u{F702}", .option, "\u{1b}[>1u", "\u{1b}[1;3D")
        ]
        for (code, text, flags, setup, expected) in cases {
            let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 400, height: 200))
            let capture = Capture()
            view.terminalDelegate = capture
            view.feed(text: setup)
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags.union([.function, .numericPad]),
                timestamp: 0, windowNumber: 0, context: nil, characters: text,
                charactersIgnoringModifiers: text, isARepeat: false, keyCode: UInt16(code)))
            view.keyDown(with: event)
            #expect(String(decoding: capture.sent, as: UTF8.self) == expected)
        }
    }
}
#endif
