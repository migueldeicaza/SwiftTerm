//
//  MarkedTextOverlayColorTests.swift
//
//  The IME / dictation marked-text overlay takes its colors from the cell under
//  the caret, so it blends into rows a TUI paints with an explicit background
//  (Codex's input line) instead of drawing a band of the default background
//  across them.
//
#if os(macOS)
import AppKit
import Testing
@testable import SwiftTerm

// Drives a TerminalView's input path, which must run on the main thread (F.4).
@MainActor
final class MarkedTextOverlayColorTests {

    private func foreground(of overlay: DictationOverlayTextView) -> NSColor? {
        overlay.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
    }

    /// The background the renderer fills the caret's cell with.
    private func renderedBackgroundAtCaret(in view: TerminalView) -> NSColor? {
        view.withTerminal { terminal in
            let buffer = terminal.displayBuffer
            let row = buffer.yBase + buffer.y
            let info = view.buildAttributedStringLocked(row: row, line: buffer.lines[row], cols: buffer.cols)
            guard let segment = info.segments.first(where: {
                $0.column <= buffer.x && buffer.x < $0.column + $0.columnWidth
            }) else { return nil }
            return segment.attributedString.attribute(.backgroundColor, at: 0, effectiveRange: nil) as? NSColor
        }
    }

    private func ansiColor(_ index: Int, in view: TerminalView) -> NSColor {
        view.withTerminal { NSColor.make(color: $0.ansiColors[index]) }
    }

    private func rgb(_ color: NSColor) -> [Int] {
        let c = color.usingColorSpace(.sRGB)!
        return [c.redComponent, c.greenComponent, c.blueComponent].map { Int(($0 * 255).rounded()) }
    }

    @Test func testOverlayUsesTheDefaultColorsOnAnUncoloredCell() throws {
        let view = TerminalView.makeForMarkedTextTests()
        view.setMarkedText("ce shi")
        let overlay = try #require(view.dictationOverlay)
        #expect(rgb(overlay.overlayBackgroundColor) == rgb(view.effectiveNativeBackgroundColor))
        #expect(rgb(try #require(foreground(of: overlay))) == rgb(view.effectiveNativeForegroundColor))
    }

    /// Codex fills its input line with an explicit background and parks the
    /// caret on it.
    @Test func testOverlayTakesTheBackgroundOfTheCellUnderTheCaret() throws {
        let view = TerminalView.makeForMarkedTextTests()
        view.feed(text: "\u{1b}[48;2;64;64;64m          \u{1b}[0m\r")
        view.setMarkedText("ce shi")
        let overlay = try #require(view.dictationOverlay)
        #expect(rgb(overlay.overlayBackgroundColor) == [64, 64, 64])
    }

    /// The cell under the caret of an empty prompt often holds a dimmed
    /// placeholder; adopting its foreground would dim the marked text too.
    @Test func testOverlayKeepsTheDefaultForegroundOverAColoredCell() throws {
        let view = TerminalView.makeForMarkedTextTests()
        view.feed(text: "\u{1b}[38;2;100;100;100;48;2;64;64;64mplaceholder\u{1b}[0m\r")
        view.setMarkedText("ce shi")
        let overlay = try #require(view.dictationOverlay)
        #expect(rgb(try #require(foreground(of: overlay))) == rgb(view.effectiveNativeForegroundColor))
    }

    /// Reverse video swaps the default pair; keeping the default foreground
    /// would paint the marked text in the overlay's own background color.
    @Test func testOverlaySwapsTheDefaultPairUnderReverseVideo() throws {
        let view = TerminalView.makeForMarkedTextTests()
        view.feed(text: "\u{1b}[7m          \u{1b}[0m\r")
        view.setMarkedText("ce shi")
        let overlay = try #require(view.dictationOverlay)
        #expect(rgb(overlay.overlayBackgroundColor) == rgb(view.effectiveNativeForegroundColor))
        #expect(rgb(try #require(foreground(of: overlay))) == rgb(view.effectiveNativeBackgroundColor))
    }

    /// A TUI that draws its own cursor reverses only the cell under the caret;
    /// the overlay should match the row, not that cursor.
    @Test func testOverlayIgnoresACursorDrawnInReverseVideo() throws {
        let view = TerminalView.makeForMarkedTextTests()
        view.feed(text: "\u{1b}[?25l> \u{1b}[7m \u{1b}[0m          \r\u{1b}[2C")
        view.setMarkedText("ce shi")
        let overlay = try #require(view.dictationOverlay)
        #expect(rgb(overlay.overlayBackgroundColor) == rgb(view.effectiveNativeBackgroundColor))
        #expect(rgb(try #require(foreground(of: overlay))) == rgb(view.effectiveNativeForegroundColor))
    }

    /// A drawn cursor over a wide character reverses both of its columns.
    @Test func testOverlayIgnoresADrawnCursorOverAWideCharacter() throws {
        let view = TerminalView.makeForMarkedTextTests()
        view.feed(text: "\u{1b}[?25l> \u{1b}[7m\u{304B}\u{1b}[0m          \r\u{1b}[2C")
        view.setMarkedText("ce shi")
        let overlay = try #require(view.dictationOverlay)
        #expect(rgb(overlay.overlayBackgroundColor) == rgb(view.effectiveNativeBackgroundColor))
        #expect(rgb(try #require(foreground(of: overlay))) == rgb(view.effectiveNativeForegroundColor))
    }

    /// The same drawn cursor on a row painted with an explicit background.
    @Test func testOverlayTakesTheRowBackgroundAroundADrawnCursor() throws {
        let view = TerminalView.makeForMarkedTextTests()
        view.feed(text: "\u{1b}[?25l\u{1b}[48;2;64;64;64m> \u{1b}[7m \u{1b}[27m          \u{1b}[0m\r\u{1b}[2C")
        view.setMarkedText("ce shi")
        let overlay = try #require(view.dictationOverlay)
        #expect(rgb(overlay.overlayBackgroundColor) == [64, 64, 64])
        #expect(rgb(try #require(foreground(of: overlay))) == rgb(view.effectiveNativeForegroundColor))
    }

    /// A reversed run of more than one character that ends at the caret is
    /// not a drawn cursor, so the overlay keeps the reversed colors.
    @Test func testOverlayKeepsReverseVideoForARunEndingAtTheCaret() throws {
        let view = TerminalView.makeForMarkedTextTests()
        view.feed(text: "\u{1b}[?25l> \u{1b}[7mabc\u{1b}[0m     \r\u{1b}[4C")
        view.setMarkedText("ce shi")
        let overlay = try #require(view.dictationOverlay)
        #expect(rgb(overlay.overlayBackgroundColor) == rgb(view.effectiveNativeForegroundColor))
        #expect(rgb(try #require(foreground(of: overlay))) == rgb(view.effectiveNativeBackgroundColor))
    }

    /// While the hardware cursor is visible, a single reversed cell under the
    /// caret is content, not a drawn cursor.
    @Test func testOverlayKeepsReverseVideoUnderAVisibleCursor() throws {
        let view = TerminalView.makeForMarkedTextTests()
        view.feed(text: "> \u{1b}[7m \u{1b}[0m          \r\u{1b}[2C")
        view.setMarkedText("ce shi")
        let overlay = try #require(view.dictationOverlay)
        #expect(rgb(overlay.overlayBackgroundColor) == rgb(view.effectiveNativeForegroundColor))
        #expect(rgb(try #require(foreground(of: overlay))) == rgb(view.effectiveNativeBackgroundColor))
    }

    /// A TUI that draws its row in reverse video may draw its cursor as the
    /// one cell that is not reversed; the overlay should match the row.
    @Test func testOverlayIgnoresAPlainCursorInAReversedRow() throws {
        let view = TerminalView.makeForMarkedTextTests()
        view.feed(text: "\u{1b}[?25l\u{1b}[7m> \u{1b}[27m \u{1b}[7m          \u{1b}[0m\r\u{1b}[2C")
        view.setMarkedText("ce shi")
        let overlay = try #require(view.dictationOverlay)
        #expect(rgb(overlay.overlayBackgroundColor) == rgb(view.effectiveNativeForegroundColor))
        #expect(rgb(try #require(foreground(of: overlay))) == rgb(view.effectiveNativeBackgroundColor))
    }

    /// At the end of the row there is no cell after the cursor, so the cell
    /// before the wide character decides, not the character's own first column.
    @Test func testOverlayIgnoresADrawnCursorOverAWideCharacterAtTheRowEnd() throws {
        let view = TerminalView.makeForMarkedTextTests()
        let cols = view.withTerminal { $0.cols }
        view.feed(text: "\u{1b}[?25l> \u{1b}[\(cols - 1)G\u{1b}[7m\u{304B}\u{1b}[0m\r\u{1b}[\(cols)G")
        #expect(view.withTerminal { $0.displayBuffer.x } == cols - 1)
        view.setMarkedText("ce shi")
        let overlay = try #require(view.dictationOverlay)
        #expect(rgb(overlay.overlayBackgroundColor) == rgb(view.effectiveNativeBackgroundColor))
        #expect(rgb(try #require(foreground(of: overlay))) == rgb(view.effectiveNativeForegroundColor))
    }

    /// A TUI may color only the cursor cell and reset right after it, so the
    /// cells after the cursor have the default background.
    @Test func testOverlayKeepsTheBackgroundUnderADrawnCursorBeforeDefaultCells() throws {
        let view = TerminalView.makeForMarkedTextTests()
        view.feed(text: "\u{1b}[?25l\u{1b}[48;2;64;64;64m> \u{1b}[7m \u{1b}[0m          \r\u{1b}[2C")
        view.setMarkedText("ce shi")
        let overlay = try #require(view.dictationOverlay)
        #expect(rgb(overlay.overlayBackgroundColor) == [64, 64, 64])
        #expect(rgb(try #require(foreground(of: overlay))) == rgb(view.effectiveNativeForegroundColor))
    }

    /// Bold brightens a cell's foreground but never its background.
    @Test func testOverlayIgnoresBoldOnAnAnsiBackground() throws {
        let view = TerminalView.makeForMarkedTextTests()
        view.feed(text: "\u{1b}[1;41m          \u{1b}[0m\r")
        view.setMarkedText("ce shi")
        let overlay = try #require(view.dictationOverlay)
        #expect(rgb(overlay.overlayBackgroundColor) == rgb(try #require(renderedBackgroundAtCaret(in: view))))
        #expect(rgb(overlay.overlayBackgroundColor) == rgb(ansiColor(1, in: view)))
    }

    /// Under reverse video the background comes from the cell's foreground
    /// color, which bold still must not brighten.
    @Test func testOverlayIgnoresBoldUnderReverseVideo() throws {
        let view = TerminalView.makeForMarkedTextTests()
        view.feed(text: "\u{1b}[1;7;31m          \u{1b}[0m\r")
        view.setMarkedText("ce shi")
        let overlay = try #require(view.dictationOverlay)
        #expect(rgb(overlay.overlayBackgroundColor) == rgb(try #require(renderedBackgroundAtCaret(in: view))))
        #expect(rgb(overlay.overlayBackgroundColor) == rgb(ansiColor(1, in: view)))
    }

    /// With bright colors disabled the renderer collapses a bright background
    /// to its base color; the overlay has to follow it.
    @Test func testOverlayFollowsTheRendererWithBrightColorsDisabled() throws {
        let view = TerminalView.makeForMarkedTextTests()
        view.useBrightColors = false
        view.feed(text: "\u{1b}[101m          \u{1b}[0m\r")
        view.setMarkedText("ce shi")
        let overlay = try #require(view.dictationOverlay)
        #expect(rgb(overlay.overlayBackgroundColor) == rgb(try #require(renderedBackgroundAtCaret(in: view))))
    }
}
#endif
