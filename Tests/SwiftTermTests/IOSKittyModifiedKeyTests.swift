#if os(iOS)
import UIKit
import Testing
@testable import SwiftTerm

@Suite(.serialized)
@MainActor
struct IOSKittyModifiedKeyTests {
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

    private final class MockUIKey: UIKey {
        private let _characters: String
        private let _charactersIgnoringModifiers: String
        private let _modifierFlags: UIKeyModifierFlags
        private let _keyCode: UIKeyboardHIDUsage

        init(keyCode: UIKeyboardHIDUsage,
             characters: String,
             charactersIgnoringModifiers: String? = nil,
             modifierFlags: UIKeyModifierFlags = []) {
            self._keyCode = keyCode
            self._characters = characters
            self._charactersIgnoringModifiers = charactersIgnoringModifiers ?? characters
            self._modifierFlags = modifierFlags
            super.init()
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override var characters: String { _characters }
        override var charactersIgnoringModifiers: String { _charactersIgnoringModifiers }
        override var modifierFlags: UIKeyModifierFlags { _modifierFlags }
        override var keyCode: UIKeyboardHIDUsage { _keyCode }
    }

    private final class MockUIPress: UIPress {
        private let _key: UIKey
        init(key: UIKey) {
            self._key = key
            super.init()
        }
        override var key: UIKey? { _key }
    }

    /// Captures presses that `TerminalView.pressesBegan` did not handle so the
    /// test can deliver the matching `UITextInput` fallback (`insertText` or
    /// `deleteBackward`), mirroring UIKit hardware keyboard dispatch.
    private final class HostView: UIView {
        var unhandledPresses: [UIPress] = []
        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            unhandledPresses.append(contentsOf: presses)
        }
    }

    private func makeView(kittyFlags: Int) -> (HostView, TerminalView, Capture) {
        let host = HostView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        let view = TerminalView(frame: host.bounds)
        let capture = Capture()
        view.terminalDelegate = capture
        host.addSubview(view)
        view.feed(text: "\u{1b}[>\(kittyFlags)u")
        return (host, view, capture)
    }

    private func pressAndRelease(keyCode: UIKeyboardHIDUsage,
                                 characters: String,
                                 ignoringModifiers: String? = nil,
                                 modifiers: UIKeyModifierFlags = [],
                                 kittyFlags: Int,
                                 holdForRepeat: Bool = false) -> String {
        let (host, view, capture) = makeView(kittyFlags: kittyFlags)
        let key = MockUIKey(keyCode: keyCode,
                            characters: characters,
                            charactersIgnoringModifiers: ignoringModifiers,
                            modifierFlags: modifiers)
        let press = MockUIPress(key: key)
        view.pressesBegan([press], with: nil)
        if !host.unhandledPresses.isEmpty {
            switch keyCode {
            case .keyboardReturnOrEnter:
                view.insertText("\n")
            case .keyboardDeleteOrBackspace:
                view.deleteBackward()
            default:
                break
            }
        }
        if holdForRepeat {
            // Hardware key repeat timer starts after 0.4s with a 0.1s interval.
            let initialCount = capture.sent.count
            let deadline = Date(timeIntervalSinceNow: 0.65)
            while capture.sent.count == initialCount, Date() < deadline {
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02))
            }
        }
        view.pressesEnded([press], with: nil)
        return String(decoding: capture.sent, as: UTF8.self)
    }

    @Test func escapePressAndReleaseWithModifiers() {
        for (modifier, value): (UIKeyModifierFlags, Int) in [
            (.shift, 2), (.alternate, 3), (.control, 5), (.alphaShift, 65)
        ] {
            #expect(pressAndRelease(keyCode: .keyboardEscape, characters: "\u{1b}",
                                    modifiers: modifier, kittyFlags: 2)
                    == "\u{1b}[27;\(value)u\u{1b}[27;\(value):3u")
        }
        // Plain Escape under flag 2: legacy press, CSI u release
        #expect(pressAndRelease(keyCode: .keyboardEscape, characters: "\u{1b}",
                                modifiers: [], kittyFlags: 2)
                == "\u{1b}\u{1b}[27;1:3u")
    }

    @Test func tabPressAndReleaseWithModifiers() {
        for flags in [2, 3] {
            for (modifier, value): (UIKeyModifierFlags, Int) in [(.shift, 2), (.alternate, 3), (.control, 5)] {
                #expect(pressAndRelease(keyCode: .keyboardTab, characters: "\t",
                                        modifiers: modifier, kittyFlags: flags)
                        == "\u{1b}[9;\(value)u")
            }
            for modifier: UIKeyModifierFlags in [[], .alphaShift] {
                #expect(pressAndRelease(keyCode: .keyboardTab, characters: "\t",
                                        modifiers: modifier, kittyFlags: flags)
                        == "\t")
            }
        }
        #expect(pressAndRelease(keyCode: .keyboardTab, characters: "\t",
                                modifiers: .shift, kittyFlags: 10)
                == "\u{1b}[9;2u\u{1b}[9;2:3u")
    }

    @Test func returnPressAndReleaseWithModifiers() {
        for flags in [1, 2, 3] {
            for (modifier, value): (UIKeyModifierFlags, Int) in [(.shift, 2), (.alternate, 3), (.control, 5)] {
                #expect(pressAndRelease(keyCode: .keyboardReturnOrEnter, characters: "\r",
                                        modifiers: modifier, kittyFlags: flags)
                        == "\u{1b}[13;\(value)u")
            }
            for modifier: UIKeyModifierFlags in [[], .alphaShift] {
                #expect(pressAndRelease(keyCode: .keyboardReturnOrEnter, characters: "\r",
                                        modifiers: modifier, kittyFlags: flags)
                        == "\r")
            }
        }

        // Report all keys + report events (flag 10): releases are reported with real modifiers.
        #expect(pressAndRelease(keyCode: .keyboardReturnOrEnter, characters: "\r",
                                modifiers: [], kittyFlags: 10)
                == "\u{1b}[13u\u{1b}[13;1:3u")
        #expect(pressAndRelease(keyCode: .keyboardReturnOrEnter, characters: "\r",
                                modifiers: .alphaShift, kittyFlags: 10)
                == "\u{1b}[13;65u\u{1b}[13;65:3u")
        #expect(pressAndRelease(keyCode: .keyboardReturnOrEnter, characters: "\r",
                                modifiers: .shift, kittyFlags: 10)
                == "\u{1b}[13;2u\u{1b}[13;2:3u")
        #expect(pressAndRelease(keyCode: .keyboardReturnOrEnter, characters: "\r",
                                modifiers: .control, kittyFlags: 10)
                == "\u{1b}[13;5u\u{1b}[13;5:3u")
    }

    @Test func backspacePressAndReleaseWithModifiers() {
        for flags in [1, 2, 3] {
            for (modifier, value): (UIKeyModifierFlags, Int) in [(.shift, 2), (.alternate, 3), (.control, 5)] {
                #expect(pressAndRelease(keyCode: .keyboardDeleteOrBackspace, characters: "\u{08}",
                                        ignoringModifiers: "\u{08}", modifiers: modifier, kittyFlags: flags)
                        == "\u{1b}[127;\(value)u")
            }
            for modifier: UIKeyModifierFlags in [[], .alphaShift] {
                #expect(pressAndRelease(keyCode: .keyboardDeleteOrBackspace, characters: "\u{7f}",
                                        modifiers: modifier, kittyFlags: flags)
                        == "\u{7f}")
            }
        }

        // Report all keys + report events (flag 10): releases use 127, not 8.
        #expect(pressAndRelease(keyCode: .keyboardDeleteOrBackspace, characters: "\u{7f}",
                                modifiers: [], kittyFlags: 10)
                == "\u{1b}[127u\u{1b}[127;1:3u")
        #expect(pressAndRelease(keyCode: .keyboardDeleteOrBackspace, characters: "\u{7f}",
                                modifiers: .alphaShift, kittyFlags: 10)
                == "\u{1b}[127;65u\u{1b}[127;65:3u")
        #expect(pressAndRelease(keyCode: .keyboardDeleteOrBackspace, characters: "\u{7f}",
                                modifiers: .shift, kittyFlags: 10)
                == "\u{1b}[127;2u\u{1b}[127;2:3u")
        #expect(pressAndRelease(keyCode: .keyboardDeleteOrBackspace, characters: "\u{08}",
                                ignoringModifiers: "\u{08}", modifiers: .control, kittyFlags: 10)
                == "\u{1b}[127;5u\u{1b}[127;5:3u")
    }

    @Test func heldModifiedReturnAndBackspaceReportRepeats() {
        #expect(pressAndRelease(keyCode: .keyboardReturnOrEnter, characters: "\r",
                                modifiers: .shift, kittyFlags: 2, holdForRepeat: true)
                .hasPrefix("\u{1b}[13;2u\u{1b}[13;2:2u"))
        #expect(pressAndRelease(keyCode: .keyboardDeleteOrBackspace, characters: "\u{7f}",
                                modifiers: .shift, kittyFlags: 2, holdForRepeat: true)
                .hasPrefix("\u{1b}[127;2u\u{1b}[127;2:2u"))
    }

    @Test func heldPlainReturnAndBackspaceReportRepeatsWithReportAllAndEvents() {
        let returnOut = pressAndRelease(keyCode: .keyboardReturnOrEnter, characters: "\r",
                                        modifiers: [], kittyFlags: 10, holdForRepeat: true)
        #expect(returnOut.hasPrefix("\u{1b}[13u\u{1b}[13;1:2u"))
        #expect(returnOut.hasSuffix("\u{1b}[13;1:3u"))

        let backspaceOut = pressAndRelease(keyCode: .keyboardDeleteOrBackspace, characters: "\u{7f}",
                                           modifiers: [], kittyFlags: 10, holdForRepeat: true)
        #expect(backspaceOut.hasPrefix("\u{1b}[127u\u{1b}[127;1:2u"))
        #expect(backspaceOut.hasSuffix("\u{1b}[127;1:3u"))
    }

    @Test func softAccessoryModifiersWithBackspace() throws {
        // Legacy mode (flags 0)
        do {
            let (_, view, capture) = makeView(kittyFlags: 0)
            let accessory = try #require(view.terminalAccessory)
            view.insertText("ab")
            capture.sent.removeAll()
            accessory.controlModifier = true
            view.deleteBackward()
            #expect(capture.sent == [0x08])
            #expect(!accessory.controlModifier)
            #expect(view.textInputStorage.isEmpty)

            view.insertText("cd")
            capture.sent.removeAll()
            view.metaModifier = true
            view.deleteBackward()
            #expect(capture.sent == [0x1b, 0x7f])
            #expect(!view.metaModifier)
            #expect(view.textInputStorage.isEmpty)
        }

        // Kitty modes (flags 1, 2, 3, 10)
        for flags in [1, 2, 3, 10] {
            let (_, view, capture) = makeView(kittyFlags: flags)
            let accessory = try #require(view.terminalAccessory)
            view.insertText("ab")
            capture.sent.removeAll()
            accessory.controlModifier = true
            view.deleteBackward()
            #expect(String(decoding: capture.sent, as: UTF8.self) == "\u{1b}[127;5u")
            #expect(!accessory.controlModifier)
            #expect(view.textInputStorage.isEmpty)

            view.insertText("cd")
            capture.sent.removeAll()
            view.metaModifier = true
            view.deleteBackward()
            #expect(String(decoding: capture.sent, as: UTF8.self) == "\u{1b}[127;3u")
            #expect(!view.metaModifier)
            #expect(view.textInputStorage.isEmpty)
        }

        // Flag 4 only (reportAlternates): keeps legacy BS / ESC DEL
        do {
            let (_, view, capture) = makeView(kittyFlags: 4)
            let accessory = try #require(view.terminalAccessory)
            accessory.controlModifier = true
            view.deleteBackward()
            #expect(capture.sent == [0x08])

            capture.sent.removeAll()
            view.metaModifier = true
            view.deleteBackward()
            #expect(capture.sent == [0x1b, 0x7f])
        }
    }

    @Test func softAccessoryModifiedBackspaceSeedsPlaceholderForRepeat() throws {
        for useMeta in [false, true] {
            let (_, view, capture) = makeView(kittyFlags: 1)
            view.feed(text: "$ /compact")
            capture.sent.removeAll()
            if useMeta {
                view.metaModifier = true
            } else {
                let accessory = try #require(view.terminalAccessory)
                accessory.controlModifier = true
            }

            view.deleteBackward()

            let expected = useMeta ? "\u{1b}[127;3u" : "\u{1b}[127;5u"
            #expect(String(decoding: capture.sent, as: UTF8.self) == expected)
            #expect(view.hasText)
            #expect(view.textInputStorageIsPlaceholder)
        }
    }

    private final class KoreanTextInputMode: UITextInputMode {
        override var primaryLanguage: String? { "ko-KR" }
    }

    private final class KoreanTerminalView: TerminalView {
        private let koreanMode = KoreanTextInputMode()
        override var textInputMode: UITextInputMode? { koreanMode }
    }

    @Test func koreanHardwareBackspaceFallsThroughToTextInputWithFlag10() {
        let host = HostView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        let view = KoreanTerminalView(frame: host.bounds)
        let capture = Capture()
        view.terminalDelegate = capture
        host.addSubview(view)
        view.feed(text: "\u{1b}[>10u")
        view.insertText("한")
        #expect(view.textInputStorage == "한")
        capture.sent.removeAll()

        let key = MockUIKey(keyCode: .keyboardDeleteOrBackspace, characters: "\u{7f}")
        let press = MockUIPress(key: key)
        view.pressesBegan([press], with: nil)

        #expect(host.unhandledPresses.count == 1)
        #expect(capture.sent.isEmpty)
        #expect(view.textInputStorage == "한")
    }

    @Test func softAccessoryModifiersWithReturnInKittyMode() throws {
        for flags in [1, 2, 3] {
            let (_, view, capture) = makeView(kittyFlags: flags)
            let accessory = try #require(view.terminalAccessory)
            accessory.controlModifier = true
            view.insertText("\n")
            #expect(String(decoding: capture.sent, as: UTF8.self) == "\u{1b}[13;5u")
            #expect(!accessory.controlModifier)

            capture.sent.removeAll()
            view.metaModifier = true
            view.insertText("\n")
            #expect(String(decoding: capture.sent, as: UTF8.self) == "\u{1b}[13;3u")
            #expect(!view.metaModifier)
        }
    }

    @Test func commandReturnAndBackspaceUseSuperModifier() {
        for flags in [1, 2, 3] {
            #expect(pressAndRelease(keyCode: .keyboardReturnOrEnter, characters: "\r",
                                    modifiers: .command, kittyFlags: flags)
                    == "\u{1b}[13;9u")
            #expect(pressAndRelease(keyCode: .keyboardDeleteOrBackspace, characters: "\u{7f}",
                                    modifiers: .command, kittyFlags: flags)
                    == "\u{1b}[127;9u")
        }
        #expect(pressAndRelease(keyCode: .keyboardReturnOrEnter, characters: "\r",
                                modifiers: .command, kittyFlags: 10)
                == "\u{1b}[13;9u\u{1b}[13;9:3u")
        #expect(pressAndRelease(keyCode: .keyboardDeleteOrBackspace, characters: "\u{7f}",
                                modifiers: .command, kittyFlags: 10)
                == "\u{1b}[127;9u\u{1b}[127;9:3u")
    }

    @Test func modifiedBackspaceResetsTextInputBuffer() {
        for flags in [1, 2] {
            for modifier: UIKeyModifierFlags in [.shift, .command] {
                let (_, view, capture) = makeView(kittyFlags: flags)
                view.insertText("ab")
                #expect(view.textInputStorage == "ab")
                capture.sent.removeAll()

                let key = MockUIKey(keyCode: .keyboardDeleteOrBackspace,
                                    characters: "\u{7f}",
                                    modifierFlags: modifier)
                let press = MockUIPress(key: key)
                view.pressesBegan([press], with: nil)
                view.pressesEnded([press], with: nil)

                let expectedMod = modifier == .shift ? 2 : 9
                #expect(String(decoding: capture.sent, as: UTF8.self) == "\u{1b}[127;\(expectedMod)u")
                #expect(view.textInputStorage.isEmpty)
            }
        }
    }

    @Test func alternatesAlonePreservesCustomReturnByteSequence() {
        for modifier: UIKeyModifierFlags in [.shift, .command] {
            let (host, view, capture) = makeView(kittyFlags: 4)
            view.returnByteSequence = [13, 10]
            let key = MockUIKey(keyCode: .keyboardReturnOrEnter,
                                characters: "\r",
                                modifierFlags: modifier)
            let press = MockUIPress(key: key)
            view.pressesBegan([press], with: nil)
            if !host.unhandledPresses.isEmpty {
                view.insertText("\n")
            }
            view.pressesEnded([press], with: nil)
            #expect(capture.sent == [13, 10])
        }
    }

    @Test func alternatesAloneKeepsLegacyBytes() {
        #expect(pressAndRelease(keyCode: .keyboardEscape, characters: "\u{1b}",
                                modifiers: .shift, kittyFlags: 4) == "\u{1b}")
        #expect(pressAndRelease(keyCode: .keyboardReturnOrEnter, characters: "\r",
                                modifiers: .shift, kittyFlags: 4) == "\r")
        #expect(pressAndRelease(keyCode: .keyboardTab, characters: "\t",
                                modifiers: .shift, kittyFlags: 4) == "\u{1b}[Z")
        #expect(pressAndRelease(keyCode: .keyboardDeleteOrBackspace, characters: "\u{08}",
                                ignoringModifiers: "\u{08}", modifiers: .control, kittyFlags: 4) == "\u{08}")
    }
}
#endif
