#if os(iOS)
import UIKit
import Testing
@testable import SwiftTerm

/// `optionAsMetaKeyForFunctionalKeys` on a hardware keyboard.
@Suite(.serialized)
@MainActor
struct IOSOptionMetaFunctionalKeysTests {
    private final class Capture: TerminalViewDelegate {
        var sent: [UInt8] = []
        func send(source: TerminalView, data: ArraySlice<UInt8>) { sent += data }
        func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
        func setTerminalTitle(source: TerminalView, title: String) {}
        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
        func scrolled(source: TerminalView, position: Double) {}
        func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
        func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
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

    private func send(_ code: UIKeyboardHIDUsage, _ text: String = "",
                      _ flags: UIKeyModifierFlags = .alternate,
                      functionalMeta: Bool = true, optionAsMeta: Bool = false,
                      kittyFlags: Int = 0, controlH: Bool = false,
                      accessoryMeta: Bool = false, setup: String = "") -> String {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        let capture = Capture()
        view.terminalDelegate = capture
        view.optionAsMetaKey = optionAsMeta
        view.optionAsMetaKeyForFunctionalKeys = functionalMeta
        view.backspaceSendsControlH = controlH
        view.metaModifier = accessoryMeta
        view.feed(text: setup)
        if kittyFlags != 0 {
            view.feed(text: "\u{1b}[>\(kittyFlags)u")
        }
        let press = MockPress(MockKey(code, text, flags))
        view.pressesBegan([press], with: nil)
        view.pressesEnded([press], with: nil)
        return String(decoding: capture.sent, as: UTF8.self)
    }

    @Test func offByDefaultAndFunctionKeysKeepTheirPlainSequence() {
        #expect(!TerminalView(frame: .zero).optionAsMetaKeyForFunctionalKeys)
        let keys: [(UIKeyboardHIDUsage, String)] = [
            (.keyboardF1, "\u{1b}OP"), (.keyboardF2, "\u{1b}OQ"),
            (.keyboardF3, "\u{1b}OR"), (.keyboardF4, "\u{1b}OS"),
            (.keyboardF5, "\u{1b}[15~"), (.keyboardF6, "\u{1b}[17~"),
            (.keyboardF7, "\u{1b}[18~"), (.keyboardF8, "\u{1b}[19~"),
            (.keyboardF9, "\u{1b}[20~"), (.keyboardF10, "\u{1b}[21~"),
            (.keyboardF11, "\u{1b}[23~"), (.keyboardF12, "\u{1b}[24~")
        ]
        for (code, expected) in keys {
            #expect(send(code, functionalMeta: false) == expected)
        }
        #expect(send(.keyboardInsert, functionalMeta: false) == "")
        #expect(send(.keyboardReturnOrEnter, "\r", functionalMeta: false) == "")
        #expect(send(.keyboardDeleteOrBackspace, "\u{8}", functionalMeta: false) == "")
    }

    @Test func functionalKeysReportOption() {
        #expect(send(.keyboardF5) == "\u{1b}[15;3~")
        #expect(send(.keyboardF12) == "\u{1b}[24;3~")
        #expect(send(.keyboardF5, "", [.alternate, .shift]) == "\u{1b}[15;4~")
        #expect(send(.keyboardPageUp) == "\u{1b}[5;3~")
        #expect(send(.keyboardInsert) == "\u{1b}[2;3~")
        #expect(!send(.keyboardF13).isEmpty)
    }

    @Test func optionArrowsKeepTheirLegacyBindings() {
        for functionalMeta in [false, true] {
            #expect(send(.keyboardLeftArrow, functionalMeta: functionalMeta) == "\u{1b}b")
            #expect(send(.keyboardRightArrow, functionalMeta: functionalMeta) == "\u{1b}f")
            #expect(send(.keyboardUpArrow, functionalMeta: functionalMeta) == "\u{1b}[A")
            #expect(send(.keyboardDownArrow, functionalMeta: functionalMeta) == "\u{1b}[B")
        }
        // With `optionAsMetaKey`, Left and Right still move by word (#949).
        #expect(send(.keyboardLeftArrow, optionAsMeta: true) == "\u{1b}b")
        #expect(send(.keyboardRightArrow, optionAsMeta: true) == "\u{1b}f")
        #expect(send(.keyboardUpArrow, optionAsMeta: true) == "\u{1b}[1;3A")
        #expect(send(.keyboardDownArrow, optionAsMeta: true) == "\u{1b}[1;3B")
        #expect(send(.keyboardLeftArrow, "", [.alternate, .shift], optionAsMeta: true) == "\u{1b}[1;4D")
        #expect(send(.keyboardLeftArrow, optionAsMeta: true, kittyFlags: 1) == "\u{1b}[1;3D")
        // More modifiers and the kitty protocol report Option.
        #expect(send(.keyboardLeftArrow, "", [.alternate, .shift]) == "\u{1b}[1;4D")
        #expect(send(.keyboardLeftArrow, kittyFlags: 1) == "\u{1b}[1;3D")
    }

    @Test func textlessKeysGetTheMetaPrefix() {
        #expect(send(.keyboardEscape, "\u{1b}") == "\u{1b}\u{1b}")
        #expect(send(.keyboardTab, "\t") == "\u{1b}\t")
        #expect(send(.keyboardReturnOrEnter, "\r") == "\u{1b}\r")
        #expect(send(.keyboardDeleteOrBackspace, "\u{8}") == "\u{1b}\u{7f}")
        #expect(send(.keyboardDeleteOrBackspace, "\u{8}", controlH: true) == "\u{1b}\u{8}")
    }

    /// UIKit supplies U+0008 for Backspace, which is not the byte to send (#948).
    @Test func metaBackspaceAndEnterWithOptionAsMetaKey() {
        for flags: UIKeyModifierFlags in [.alternate, [.alternate, .shift], [.alternate, .alphaShift]] {
            #expect(send(.keyboardDeleteOrBackspace, "\u{8}", flags, functionalMeta: false,
                         optionAsMeta: true) == "\u{1b}\u{7f}")
            #expect(send(.keyboardReturnOrEnter, "\r", flags, functionalMeta: false,
                         optionAsMeta: true) == "\u{1b}\r")
        }
        #expect(send(.keyboardDeleteOrBackspace, "\u{8}", functionalMeta: false,
                     optionAsMeta: true, controlH: true) == "\u{1b}\u{8}")
        #expect(send(.keyboardDeleteOrBackspace, "\u{8}", functionalMeta: false,
                     optionAsMeta: true, setup: "\u{1b}[?67h") == "\u{1b}\u{8}")
        // The Meta modifier of the host, without Option.
        #expect(send(.keyboardDeleteOrBackspace, "\u{8}", [], functionalMeta: false,
                     accessoryMeta: true) == "\u{1b}\u{7f}")
        // Without Meta, the key goes to the text input system.
        #expect(send(.keyboardDeleteOrBackspace, "\u{8}", [], functionalMeta: false,
                     optionAsMeta: true) == "")
    }

    @Test func enhancedKeyboardReportsOptionOnPressAndRelease() {
        #expect(send(.keyboardF5, kittyFlags: 3) == "\u{1b}[15;3~\u{1b}[15;3:3~")
        #expect(send(.keyboardReturnOrEnter, "\r", kittyFlags: 1) == "\u{1b}[13;3u")
        #expect(send(.keyboardF5, functionalMeta: false, kittyFlags: 1) == "\u{1b}[15~")
    }

    @Test func otherKeysAreUnchanged() {
        // Option+Q goes to the layout; without Option the property has no effect.
        #expect(send(.keyboardQ, "q") == "")
        #expect(send(.keyboardReturnOrEnter, "\r", []) == "")
        #expect(send(.keyboardF5, "", []) == "\u{1b}[15~")
        for code: UIKeyboardHIDUsage in [.keyboardF5, .keyboardLeftArrow, .keyboardTab] {
            #expect(send(code, optionAsMeta: true) == send(code, functionalMeta: false, optionAsMeta: true))
        }
    }
}
#endif
