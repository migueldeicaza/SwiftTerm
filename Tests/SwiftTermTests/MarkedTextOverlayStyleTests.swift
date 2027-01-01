//
//  MarkedTextOverlayStyleTests.swift
//
#if os(macOS)
import AppKit
import Testing
@testable import SwiftTerm

@MainActor
final class MarkedTextOverlayStyleTests {
    @Test func testMarkedTextOverlayDoesNotUnderlineComposition() throws {
        let view = TerminalView.makeForMarkedTextTests()
        let markedText = NSAttributedString(
            string: "tieengs Vieetj",
            attributes: [
                .underlineStyle: NSUnderlineStyle.single.rawValue,
                .underlineColor: NSColor.systemBlue,
            ])

        view.setMarkedText(markedText,
                           selectedRange: NSRange(location: markedText.length, length: 0),
                           replacementRange: NSRange(location: NSNotFound, length: 0))

        let overlay = try #require(view.dictationOverlay)
        #expect(view.hasMarkedText())
        #expect(overlay.textStorage?.attribute(.underlineStyle, at: 0, effectiveRange: nil) == nil)
        #expect(overlay.textStorage?.attribute(.underlineColor, at: 0, effectiveRange: nil) == nil)
        #expect(overlay.string == markedText.string)

        view.insertText("tiếng Việt", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(!view.hasMarkedText())
        #expect(view.dictationOverlay == nil)
    }
}
#endif
