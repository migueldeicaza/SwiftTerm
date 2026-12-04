#if os(iOS) || os(visionOS)
import UIKit
import Testing
@testable import SwiftTerm

@MainActor @Suite(.serialized)
final class IOSKoreanInputTests {
    private final class Mode: UITextInputMode {
        var language = "ko-KR"
        override var primaryLanguage: String? { language }
    }
    private final class View: TerminalView, TerminalViewDelegate {
        let mode = Mode()
        var output: [UInt8] = []
        override var textInputMode: UITextInputMode? { mode }
        func send(source: TerminalView, data: ArraySlice<UInt8>) { output += data }
        func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
        func setTerminalTitle(source: TerminalView, title: String) {}
        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
        func scrolled(source: TerminalView, position: Double) {}
        func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
        func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    }
    private final class Key: UIKey {
        var code = UIKeyboardHIDUsage.keyboardJ
        var text = ""
        var flags = UIKeyModifierFlags.control
        override var keyCode: UIKeyboardHIDUsage { code }
        override var characters: String { text }
        override var charactersIgnoringModifiers: String { text }
        override var modifierFlags: UIKeyModifierFlags { flags }
    }
    private final class Press: UIPress {
        var input: UIKey?
        override var key: UIKey? { input }
    }
    private final class Delegate: NSObject, UITextInputDelegate {
        var calls: [String] = []
        func selectionWillChange(_ textInput: (any UITextInput)?) { calls.append("selectionWill") }
        func selectionDidChange(_ textInput: (any UITextInput)?) { calls.append("selectionDid") }
        func textWillChange(_ textInput: (any UITextInput)?) { calls.append("textWill") }
        func textDidChange(_ textInput: (any UITextInput)?) { calls.append("textDid") }
        #if os(iOS) && !targetEnvironment(macCatalyst)
        @available(iOS 18.4, *)
        func conversationContext(_ context: UIConversationContext?, didChange textInput: (any UITextInput)?) {}
        #endif
    }
    private func fixture(_ kitty: Bool = false) -> View {
        let view = View(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        view.terminalDelegate = view
        view.inputAccessoryView = TerminalAccessory(frame: .zero, inputViewStyle: .keyboard, container: view)
        if kitty { view.withTerminal { $0.feed(text: "\u{1b}[>1u") } }
        return view
    }
    private func press(_ view: View, _ code: UIKeyboardHIDUsage, _ text: String = "", _ flags: UIKeyModifierFlags = .control) {
        let key = Key(); key.code = code; key.text = text; key.flags = flags
        let press = Press(); press.input = key
        view.pressesBegan([press], with: nil)
        view.pressesEnded([press], with: nil)
    }
    @Test func hardwareCtrl() {
        for kitty in [false, true] { for marked in [false, true] {
            for (code, jamo, byte, ascii) in [(UIKeyboardHIDUsage.keyboardJ, "ㅓ", 10, 106), (.keyboardC, "ㅊ", 3, 99), (.keyboardZ, "ㅋ", 26, 122)] {
                let view = fixture(kitty)
                if marked { view.setMarkedText("한", selectedRange: NSRange(location: 1, length: 0)) }
                press(view, code, jamo)
                let command = kitty ? Array("\u{1b}[\(ascii);5u".utf8) : [UInt8(byte)]
                #expect(view.output == (marked ? Array("한".utf8) : []) + command)
                #expect(view.textInputStorage.isEmpty && view.markedTextRange == nil)
            }
        } }
    }
    @Test func compositionRouting() {
        for (language, code, text) in [("ko-KR", UIKeyboardHIDUsage.keyboard1, "1"), ("ko-KR", .keyboardPeriod, "."), ("ja-JP", .keyboardJ, "j"), ("zh-Hans", .keyboardJ, "j"), ("ko-KR", .keyboardLeftControl, "")] {
            let view = fixture(); view.mode.language = language
            view.setMarkedText("한", selectedRange: NSRange(location: 1, length: 0))
            press(view, code, text)
            #expect(view.output.isEmpty && view.markedTextRange != nil)
            view.insertText("한")
            #expect(view.output == Array("한".utf8))
        }
    }
    @Test func kittyKoreanReplacementsKeepReporting() {
        let view = fixture(true)
        view.withTerminal { $0.feed(text: "\u{1b}[>27u") } // Events, all keys, associated text.
        view.insertText("하"); view.output = []
        let key = Key(); key.code = .keyboardT; key.text = "ㅅ"; key.flags = []
        let press = Press(); press.input = key
        view.pressesBegan([press], with: nil)
        view.insertText("ㅅ")
        view.pressesEnded([press], with: nil)
        #expect(view.output == Array("\u{1b}[127u\u{1b}[12613;;54635u\u{1b}[12613;1:3u".utf8))
        #expect(view.textInputStorage == "핫")
        for transaction in [false, true] {
            view.resetInputBuffer(); view.insertText("핫")
            if transaction {
                view.selectedTextRange = view.textRange(from: view.beginningOfDocument, to: view.endOfDocument)
                view.deleteBackward()
            }
            view.output = []; view.insertText(transaction ? "세" : "ㅔ")
            let deletion = transaction ? "" : "\u{1b}[127u"
            #expect(view.output == Array((deletion + "\u{1b}[0;;54616:49464u").utf8))
            #expect(view.textInputStorage == "하세")
        }
    }
    @Test func hardwareLayoutFallbacks() {
        let view = fixture()
        press(view, .keyboardC, "j"); press(view, .keyboardQ, "a")
        press(view, .keyboard6, "", [.control, .shift]); press(view, .keyboardHyphen, "", [.control, .shift])
        press(view, .keyboardSpacebar, " ")
        #expect(view.output == [10, 1, 30, 31, 0])
        let kitty = fixture(true); kitty.optionAsMetaKey = true
        press(kitty, .keyboardJ, "ㅓ", .alternate)
        #expect(kitty.output == Array("\u{1b}[106;3u".utf8))
    }
    @Test func toolbarCtrlAndFallback() throws {
        for kitty in [false, true] { for useAccessory in [false, true] {
            for (text, byte, ascii) in [("ㅓ", 10, 106), ("ㅊ", 3, 99), ("ㅋ", 26, 122), ("1", -1, 0), ("한", -1, 0), ("\n", -1, 0)] {
                let view = fixture(kitty), accessory = try #require(view.terminalAccessory)
                #expect(accessory.terminalView === view)
                if byte >= 0 { view.setMarkedText("한", selectedRange: NSRange(location: 1, length: 0)); view.metaModifier = true }
                if useAccessory { accessory.controlModifier = true } else { view.controlModifier = true }
                view.insertText(text)
                let command = kitty ? Array("\u{1b}[\(ascii);7u".utf8) : [27, UInt8(max(0, byte))]
                #expect(view.output == (byte >= 0 ? Array("한".utf8) + command : text == "\n" ? [13] : Array(text.utf8)))
                #expect(!view.controlModifier && !accessory.controlModifier)
            }
        } }
    }
    @Test func boundariesPreventComposition() {
        for kitty in [false, true] { for boundary in ["enter", "j", "c"] { for jamo in ["ㅏ", "ㅅ"] {
            let view = fixture(kitty); view.insertText("한")
            if boundary == "enter" { view.insertText("\n") }
            else { press(view, boundary == "j" ? .keyboardJ : .keyboardC, boundary == "j" ? "ㅓ" : "ㅊ") }
            view.output = []; view.insertText(jamo)
            #expect(view.output == Array(jamo.utf8) && view.textInputStorage == jamo)
        } } }
    }
    @Test func markedDeletionDoesNotSendDEL() {
        for kitty in [false, true] { for preedit in ["한", ""] {
            let view = fixture(kitty); view.insertText("앞")
            view.setMarkedText(preedit, selectedRange: NSRange(location: preedit.utf16.count, length: 0))
            view.output = []; view.deleteBackward()
            #expect(view.output.isEmpty && view.textInputStorage == "앞" && view.markedTextRange == nil)
        } }
    }
    @Test func commandKeysClearContext() throws {
        for kitty in [false, true] {
            for code: UIKeyboardHIDUsage in [.keyboardEscape, .keyboardTab, .keyboardLeftArrow, .keyboardHome, .keyboardEnd, .keyboardDeleteForward, .keyboardF1, .keyboardF12, .keyboardPageUp] {
                let view = fixture(kitty); view.insertText("하"); press(view, code, "", [])
                #expect(view.textInputStorage.isEmpty)
            }
        }
        let view = fixture(), accessory = try #require(view.terminalAccessory)
        view.insertText("하"); view.output = []; accessory.esc(NSObject())
        #expect(view.output == [27] && view.textInputStorage.isEmpty)
        let key = Key(); key.code = .keyboardC; key.text = "ㅊ"
        let press = Press(); press.input = key
        view.withTerminal { $0.feed(text: "\u{1b}[>3u") }
        view.pressesBegan([press], with: nil)
        view.insertText("새")
        view.pressesEnded([press], with: nil)
        #expect(view.textInputStorage == "새") // A reported release is not a second input boundary.
    }
    @Test func enterPreservesPreeditAndDefersBoundaryNotification() async {
        for kitty in [false, true] {
            let view = fixture(kitty), delegate = Delegate()
            view.setMarkedText("한", selectedRange: NSRange(location: 1, length: 0)); view.inputDelegate = delegate
            view.insertText("\n")
            #expect(view.output == Array("한".utf8) + [13] && view.textInputStorage.isEmpty)
            #expect(delegate.calls.isEmpty)
            await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
            #expect(delegate.calls == ["selectionWill", "textWill", "textDid", "selectionDid"])
            view.setMarkedText("\n", selectedRange: NSRange(location: 1, length: 0)); view.metaModifier = true
            view.output = []; view.unmarkText(); view.unmarkText()
            #expect(view.output == [10] && view.metaModifier)
            view.insertText("\n"); view.setMarkedText("새", selectedRange: NSRange(location: 1, length: 0))
            delegate.calls = []
            await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
            #expect(delegate.calls.isEmpty)
        }
    }
}
#endif
