#if os(iOS)
import UIKit
import Testing
@testable import SwiftTerm

/// Keys pressed with Option that reach the legacy switch in `pressesBegan`.
@Suite(.serialized)
@MainActor
struct IOSFunctionKeyFallbackTests {
    private final class Capture: TerminalViewDelegate {
        var sent: [UInt8] = []
        func send(source: TerminalView, data: ArraySlice<UInt8>) { sent += data }
        func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
        func setTerminalTitle(source: TerminalView, title: String) {}
        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
        func scrolled(source: TerminalView, position: Double) {}
        func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
        func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
        func bell(source: TerminalView) {}
        func clipboardCopy(source: TerminalView, content: Data) {}
        func clipboardRead(source: TerminalView) -> Data? { nil }
        func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
    }

    private final class MockKey: UIKey {
        private let code: UIKeyboardHIDUsage
        private let text: String
        private let flags: UIKeyModifierFlags
        init(_ code: UIKeyboardHIDUsage, _ text: String, _ flags: UIKeyModifierFlags) {
            self.code = code
            self.text = text
            self.flags = flags
            super.init()
        }
        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }
        override var characters: String { text }
        override var charactersIgnoringModifiers: String { text }
        override var modifierFlags: UIKeyModifierFlags { flags }
        override var keyCode: UIKeyboardHIDUsage { code }
    }

    private final class MockPress: UIPress {
        private let mockKey: UIKey
        init(_ key: UIKey) {
            mockKey = key
            super.init()
        }
        override var key: UIKey? { mockKey }
    }

    /// UIKit supplies U+0008 for Backspace, which is not the byte to send (#948).
    @Test func metaBackspaceSendsDelete() {
        func send(_ code: UIKeyboardHIDUsage, _ text: String, _ flags: UIKeyModifierFlags = .alternate,
                  controlH: Bool = false, meta: Bool = false) -> String {
            let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
            let capture = Capture()
            view.terminalDelegate = capture
            view.backspaceSendsControlH = controlH
            view.metaModifier = meta
            let press = MockPress(MockKey(code, text, flags))
            view.pressesBegan([press], with: nil)
            view.pressesEnded([press], with: nil)
            return String(decoding: capture.sent, as: UTF8.self)
        }
        #expect(send(.keyboardDeleteOrBackspace, "\u{8}") == "\u{1b}\u{7f}")
        #expect(send(.keyboardDeleteOrBackspace, "\u{8}", [], meta: true) == "\u{1b}\u{7f}")
        #expect(send(.keyboardDeleteOrBackspace, "\u{8}", controlH: true) == "\u{1b}\u{8}")
        #expect(send(.keyboardDeleteOrBackspace, "\u{8}", [.alternate, .control]) == "\u{1b}\u{8}")
        #expect(send(.keyboardReturnOrEnter, "\r") == "\u{1b}\r")
        #expect(send(.keyboardB, "b") == "\u{1b}b")
    }

    @Test func optionLeftAndRightMoveByWord() {
        let cases: [(UIKeyboardHIDUsage, UIKeyModifierFlags, String, String)] = [
            (.keyboardLeftArrow, .alternate, "", "\u{1b}b"),
            (.keyboardRightArrow, .alternate, "", "\u{1b}f"),
            (.keyboardUpArrow, .alternate, "", "\u{1b}[1;3A"),
            (.keyboardLeftArrow, [.alternate, .shift], "", "\u{1b}[1;4D"),
            (.keyboardLeftArrow, [], "", "\u{1b}[D"),
            (.keyboardLeftArrow, .alternate, "\u{1b}[>1u", "\u{1b}[1;3D")
        ]
        for (code, flags, setup, expected) in cases {
            let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
            let capture = Capture()
            view.terminalDelegate = capture
            view.feed(text: setup)
            let press = MockPress(MockKey(code, "", flags))
            view.pressesBegan([press], with: nil)
            view.pressesEnded([press], with: nil)
            #expect(String(decoding: capture.sent, as: UTF8.self) == expected)
        }
    }

    @Test func optionFunctionKeysSendTheirOwnSequence() {
        let keys: [(UIKeyboardHIDUsage, String)] = [
            (.keyboardF1, "\u{1b}OP"), (.keyboardF2, "\u{1b}OQ"),
            (.keyboardF3, "\u{1b}OR"), (.keyboardF4, "\u{1b}OS"),
            (.keyboardF5, "\u{1b}[15~"), (.keyboardF6, "\u{1b}[17~"),
            (.keyboardF7, "\u{1b}[18~"), (.keyboardF8, "\u{1b}[19~"),
            (.keyboardF9, "\u{1b}[20~"), (.keyboardF10, "\u{1b}[21~"),
            (.keyboardF11, "\u{1b}[23~"), (.keyboardF12, "\u{1b}[24~")
        ]
        for (code, expected) in keys {
            let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
            let capture = Capture()
            view.terminalDelegate = capture
            view.optionAsMetaKey = false
            let press = MockPress(MockKey(code, "", .alternate))
            view.pressesBegan([press], with: nil)
            view.pressesEnded([press], with: nil)
            #expect(String(decoding: capture.sent, as: UTF8.self) == expected)
        }
    }
}
#endif
