//
//  File.swift
//  
//
//  Created by Miguel de Icaza on 4/29/20.
//

import Foundation
import Testing

#if os(macOS)
import AppKit
#elseif os(iOS) || os(visionOS)
import UIKit
#endif

@testable import SwiftTerm

@MainActor
final class SelectionTests: TerminalDelegate {
    nonisolated func send(source: Terminal, data: ArraySlice<UInt8>) {
        print ("here")
    }
    
    @Test func testDoesNotCrashWhenSelectingWordOrExpressionOutsideColumnRange() {
        let terminal = Terminal(delegate: self, options: TerminalOptions (cols: 10, rows: 10))
        let selection = SelectionService(terminal: terminal)
        terminal.feed (text: "1234567890")
        
        // depending on the size of terminal view, there might be a space near the margin where the user
        // clicks which might result in a col or row outside the bounds of terminal,
        selection.selectWordOrExpression(at: Position(col: -1, row: 0), in: terminal.buffer)
        selection.selectWordOrExpression(at: Position(col: 11, row: 0), in: terminal.buffer)
    }
    
    @Test func testDoesNotCrashWhenSelectingWordOrExpressionOutsideRowRange() {
        let terminal = Terminal(delegate: self, options: TerminalOptions (cols: 10, rows: 10))
        let selection = SelectionService(terminal: terminal)
        terminal.feed (text: "1234567890")

        // depending on the size of terminal view, there might be a space near the margin where the user
        // clicks which might result in a col or row outside the bounds of terminal,
        selection.selectWordOrExpression(at: Position (col: 0, row: -1), in: terminal.buffer)

    }

    @Test func testSelectWordOrExpressionSelectsWord() {
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 20, rows: 1))
        let selection = SelectionService(terminal: terminal)
        terminal.feed(text: "hello world")

        selection.selectWordOrExpression(at: Position(col: 1, row: 0), in: terminal.buffer)

        #expect(selection.getSelectedText() == "hello")
    }

    @Test func testExplicitRangeAfterRowSelectionCopiesOnlyTheRange() {
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 40, rows: 5))
        let selection = SelectionService(terminal: terminal)
        terminal.feed(text: "hello world trailing")
        selection.select(row: 0)

        selection.setSelection(start: Position(col: 6, row: 0), end: Position(col: 11, row: 0))

        #expect(selection.getSelectedText() == "world")
        selection.dragExtend(bufferPosition: Position(col: 12, row: 0))
        #expect(selection.start == Position(col: 6, row: 0))
        #expect(selection.end == Position(col: 12, row: 0))
    }

    @Test func testSelectWordOrExpressionSelectsBalancedParens() {
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 20, rows: 1))
        let selection = SelectionService(terminal: terminal)
        terminal.feed(text: "(abc) def")

        selection.selectWordOrExpression(at: Position(col: 0, row: 0), in: terminal.buffer)
        #expect(selection.getSelectedText() == "(abc)")

        selection.selectWordOrExpression(at: Position(col: 4, row: 0), in: terminal.buffer)
        #expect(selection.getSelectedText() == "(abc)")
    }

#if os(macOS)
    @Test func testSearchAfterRowSelectionCopiesOnlyTheMatch() {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 400, height: 200))
        view.feed(text: "hello world trailing")
        view.withTerminal { _ in view.selection.select(row: 0) }

        #expect(view.findNext("world", scrollToResult: false))
        #expect(view.getSelection() == "world")
    }

    // Test only on macOS due to differences in how frames are handled on mac and iOS
    @Test func testMouseHitCorrectWhenScrolled() {
        let view = TerminalView(frame: CGRect(origin: .zero, size: .init(width: 10, height: 10)))

        for _ in 0..<100 {
            view.feed (text: "12345")
        }

        // Scroll all the way down, check the bottom-left corner
        view.scrollTo(row: 100)
        #expect(view.calculateMouseHit(at: CGPoint(x: 0, y: 0)).grid.row == 100)

        // Scroll all the way back up, check the top-left corner
        view.scrollTo(row: 1)
        #expect(view.calculateMouseHit(at: CGPoint(x: 0, y: 10)).grid.row == 1)
    }

    @Test func testScrollToMarksTerminalAsUserScrolling() {
        let view = TerminalView(frame: CGRect(origin: .zero, size: .init(width: 400, height: 100)))

        for i in 0..<30 {
            view.feed(text: "line \(i)\r\n")
        }

        let bottom = view.withTerminal { $0.displayBuffer.yDisp }
        let target = max(0, bottom - 3)
        view.scrollTo(row: target)

        #expect(view.withTerminal { $0.userScrolling })
        view.feed(text: "incoming\r\n")
        #expect(view.withTerminal { $0.displayBuffer.yDisp } == target)

        let yBase = view.withTerminal { $0.displayBuffer.yBase }
        view.scrollTo(row: yBase)
        #expect(!view.withTerminal { $0.userScrolling })
    }

    @Test func testPastedTextScrollsToCaretLikeTypedText() {
        let view = TerminalView(frame: CGRect(origin: .zero, size: .init(width: 400, height: 100)))

        for i in 0..<30 {
            view.feed(text: "line \(i)\r\n")
        }

        view.scrollTo(row: 0)
        view.insertText("x", replacementRange: NSRange(location: 0, length: 0))
        let typedTextPosition = view.withTerminal { $0.displayBuffer.yDisp }

        view.scrollTo(row: 0)
        view.insertText(
            "pasted text",
            replacementRange: NSRange(location: 0, length: 0),
            isPaste: true)

        #expect(view.withTerminal { $0.displayBuffer.yDisp } == typedTextPosition)
        #expect(!view.withTerminal { $0.userScrolling })
    }

    @Test func testZeroSizedResizeDoesNotChangeTerminalDimensions() {
        let view = TerminalView(frame: CGRect(origin: .zero, size: .init(width: 320, height: 160)))
        let (originalCols, originalRows) = view.withTerminal { ($0.cols, $0.rows) }

        let changed = view.processSizeChange(newSize: .zero)

        #expect(!changed)
        #expect(view.withTerminal { $0.cols } == originalCols)
        #expect(view.withTerminal { $0.rows } == originalRows)
    }

    @Test func testSelectionColorsOverrideCellAndDecorationColors() {
        let view = TerminalView(frame: CGRect(origin: .zero, size: .init(width: 320, height: 160)))
        let selectionBackground = NSColor(srgbRed: 0, green: 166.0 / 255.0, blue: 178.0 / 255.0, alpha: 1.0)
        let selectionForeground = NSColor.black

        func matchesSRGB(_ value: Any?, _ expected: NSColor) -> Bool {
            guard let actual = value as? NSColor,
                  let actual = actual.usingColorSpace(.sRGB),
                  let expected = expected.usingColorSpace(.sRGB) else {
                return false
            }
            return abs(actual.redComponent - expected.redComponent) < 0.000_001
                && abs(actual.greenComponent - expected.greenComponent) < 0.000_001
                && abs(actual.blueComponent - expected.blueComponent) < 0.000_001
                && abs(actual.alphaComponent - expected.alphaComponent) < 0.000_001
        }

        #expect(view.selectedTextBackgroundColor.isEqual(selectionBackground))
        #expect(view.selectedTextForegroundColor?.isEqual(selectionForeground) == true)

        view.feed(text: "\u{001B}[31;44;4;9mX")
        view.withTerminal { _ in
            view.selection.setSelection(start: Position(col: 0, row: 0), end: Position(col: 1, row: 0))
        }

        let renderedLine = view.withTerminal { terminal in
            view.buildAttributedStringLocked(
                row: 0,
                line: terminal.displayBuffer.lines[0],
                cols: terminal.cols
            )
        }
        let attributes = renderedLine.segments[0].attributedString.attributes(at: 0, effectiveRange: nil)

        #expect((attributes[.selectionBackgroundColor] as? NSColor)?.isEqual(selectionBackground) == true)
        #expect(matchesSRGB(attributes[.foregroundColor], selectionForeground))
        #expect(matchesSRGB(attributes[.underlineColor], selectionForeground))
        #expect(matchesSRGB(attributes[.strikethroughColor], selectionForeground))
    }

    @Test func testNilSelectionForegroundKeepsCellColors() throws {
        let view = TerminalView(frame: CGRect(origin: .zero, size: .init(width: 320, height: 160)))
        view.selectedTextForegroundColor = nil
        #expect(view.selectedTextForegroundColor == nil)

        // A red "R" and a green, underlined "G", both selected.
        view.feed(text: "\u{001B}[31mR\u{001B}[32;4mG\u{001B}[0m")
        let unselected = view.withTerminal { terminal in
            view.buildAttributedStringLocked(row: 0, line: terminal.displayBuffer.lines[0], cols: terminal.cols)
        }
        view.withTerminal { _ in
            view.selection.setSelection(start: Position(col: 0, row: 0), end: Position(col: 2, row: 0))
        }
        let selected = view.withTerminal { terminal in
            view.buildAttributedStringLocked(row: 0, line: terminal.displayBuffer.lines[0], cols: terminal.cols)
        }

        func attributes(_ info: ViewLineInfo, at index: Int) -> [NSAttributedString.Key: Any] {
            let joined = NSMutableAttributedString()
            for segment in info.segments {
                joined.append(segment.attributedString)
            }
            return joined.attributes(at: index, effectiveRange: nil)
        }

        for column in 0..<2 {
            let before = attributes(unselected, at: column)
            let after = attributes(selected, at: column)
            // The selection still paints its fill...
            #expect((after[.selectionBackgroundColor] as? NSColor)?.isEqual(view.selectedTextBackgroundColor) == true)
            // ...but each cell keeps its own text and underline colors.
            let beforeColor = try #require(before[.foregroundColor] as? NSColor)
            let afterColor = try #require(after[.foregroundColor] as? NSColor)
            #expect(afterColor.isEqual(beforeColor))
            #expect((after[.underlineColor] as? NSColor) == (before[.underlineColor] as? NSColor))
        }
        let red = try #require(attributes(selected, at: 0)[.foregroundColor] as? NSColor)
        let green = try #require(attributes(selected, at: 1)[.foregroundColor] as? NSColor)
        #expect(!red.isEqual(green))

        // Setting a color again overrides the cells.
        view.selectedTextForegroundColor = .blue
        let overridden = view.withTerminal { terminal in
            view.buildAttributedStringLocked(row: 0, line: terminal.displayBuffer.lines[0], cols: terminal.cols)
        }
        #expect((attributes(overridden, at: 0)[.foregroundColor] as? NSColor)?.isEqual(NSColor.blue) == true)
        #expect((attributes(overridden, at: 1)[.foregroundColor] as? NSColor)?.isEqual(NSColor.blue) == true)
    }

    @Test func testNilSelectionForegroundReachesTheRenderContext() {
        let view = TerminalView(frame: CGRect(origin: .zero, size: .init(width: 320, height: 160)))
        let withColor = SnapshotRenderContext(viewState: FrameViewState(view: view), style: .empty,
                                              ansiColors: view.withTerminal { $0.ansiColors }, cols: 40, rows: 25)
        #expect(withColor.highlightColors(.selection)?.foreground != nil)

        view.selectedTextForegroundColor = nil
        let withoutColor = SnapshotRenderContext(viewState: FrameViewState(view: view), style: .empty,
                                                 ansiColors: view.withTerminal { $0.ansiColors }, cols: 40, rows: 25)
        let colors = withoutColor.highlightColors(.selection)
        #expect(colors != nil)
        #expect(colors?.foreground == nil)
        // The cached appearance and the renderer cache identity both follow the change.
        #expect(withColor.identity != withoutColor.identity)
    }
#endif

    // MARK: - Selection Tests Ported from Ghostty

    /// Test that selection start and end are properly ordered
    /// From Ghostty: "Selection: order, standard"
    @Test func testSelectionOrdering() {
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 10, rows: 10))
        let selection = SelectionService(terminal: terminal)
        terminal.feed(text: "ABCDE\nFGHIJ\nKLMNO")

        // Set selection from higher position to lower position
        selection.setSelection(
            start: Position(col: 5, row: 2),
            end: Position(col: 2, row: 0)
        )

        // Selection service should keep start before end internally
        // or the getSelectedText should work regardless of order
        let text = selection.getSelectedText()
        #expect(text.contains("ABCDE") || text.contains("CDE"))
    }

    /// Test selecting entire line
    /// From Ghostty: row selection
    @Test func testSelectRow() {
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 10, rows: 5))
        let selection = SelectionService(terminal: terminal)
        terminal.feed(text: "line1\nline2\nline3")

        selection.select(row: 1)

        #expect(selection.active)
        #expect(selection.start.row == 1)
        #expect(selection.end.row == 1)
        #expect(selection.start.col == 0)
        #expect(selection.end.col == terminal.cols - 1)
    }

    @Test func rowDragExtendsToCompleteRows() {
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 10, rows: 5))
        let selection = SelectionService(terminal: terminal)

        selection.select(row: 1)
        selection.dragExtend(bufferPosition: Position(col: 4, row: 3))

        #expect(selection.start == Position(col: 0, row: 1))
        #expect(selection.end == Position(col: 9, row: 3))
        #expect(selection.selectionMode == .row)
    }

    @Test func rowDragKeepsItsAnchorWhenDirectionChanges() {
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 10, rows: 5))
        let selection = SelectionService(terminal: terminal)

        selection.select(row: 2)
        selection.dragExtend(bufferPosition: Position(col: 4, row: 0))
        #expect(selection.start == Position(col: 0, row: 0))
        #expect(selection.end == Position(col: 9, row: 2))

        selection.dragExtend(bufferPosition: Position(col: 4, row: 4))
        #expect(selection.start == Position(col: 0, row: 2))
        #expect(selection.end == Position(col: 9, row: 4))
    }

    @Test func rowShiftExtendUsesCompleteRows() {
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 10, rows: 5))
        let selection = SelectionService(terminal: terminal)

        selection.select(row: 2)
        selection.shiftExtend(bufferPosition: Position(col: 4, row: 0))

        #expect(selection.start == Position(col: 0, row: 0))
        #expect(selection.end == Position(col: 9, row: 2))
    }

    @Test func rowPivotExtendUsesCompleteRows() {
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 10, rows: 5))
        let selection = SelectionService(terminal: terminal)

        selection.select(row: 2)
        selection.pivot = selection.end
        selection.pivotExtend(bufferPosition: Position(col: 4, row: 0))

        #expect(selection.start == Position(col: 0, row: 0))
        #expect(selection.end == Position(col: 9, row: 2))
    }

    /// Test select all
    /// From Ghostty: selection of entire buffer
    @Test func testSelectAll() {
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 10, rows: 5))
        let selection = SelectionService(terminal: terminal)
        terminal.feed(text: "line1\nline2\nline3")

        selection.selectAll()

        #expect(selection.active)
        #expect(selection.start.col == 0)
        #expect(selection.start.row == 0)
    }

    /// Test drag extend moves end position
    /// From Ghostty: selection adjustment
    @Test func testDragExtendMovesEnd() {
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 10, rows: 5))
        let selection = SelectionService(terminal: terminal)
        terminal.feed(text: "ABCDEFGHIJ")

        // Start selection at position 2
        selection.startSelection(row: 0, col: 2)

        // Drag to position 7
        selection.dragExtend(row: 0, col: 7)

        #expect(selection.end.col == 7)
        #expect(selection.end.row == 0)
    }

    /// Test drag extend across multiple lines
    /// From Ghostty: multi-line selection
    @Test func testDragExtendMultiLine() {
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 10, rows: 5))
        let selection = SelectionService(terminal: terminal)
        terminal.feed(text: "line1\nline2\nline3")

        // Start selection on line 0
        selection.startSelection(row: 0, col: 2)

        // Drag to line 2
        selection.dragExtend(row: 2, col: 3)

        #expect(selection.isMultiLine)
        #expect(selection.end.row == 2)
    }

    /// Test shift extend can swap start and end
    /// From Ghostty: "Selection: adjust left/right"
    @Test func testShiftExtendSwapsWhenNeeded() {
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 10, rows: 5))
        let selection = SelectionService(terminal: terminal)
        terminal.feed(text: "ABCDEFGHIJ")

        // Start selection at position 5
        selection.startSelection(row: 0, col: 5)
        selection.dragExtend(row: 0, col: 7)

        // Now shift extend to position 2 (before start)
        selection.shiftExtend(row: 0, col: 2)

        // Selection should now include position 2
        let text = selection.getSelectedText()
        #expect(text.contains("C") || selection.start.col <= 2)
    }

    /// Test selection with empty line
    @Test func testSelectionWithEmptyContent() {
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 10, rows: 5))
        let selection = SelectionService(terminal: terminal)

        // Don't feed any text - buffer should be empty/spaces
        selection.startSelection(row: 0, col: 0)
        selection.dragExtend(row: 0, col: 5)

        // Should not crash, text may be empty or spaces
        let text = selection.getSelectedText()
        #expect(text.count >= 0)
    }

    /// Test selection active state
    /// From Ghostty: selection state management
    @Test func testSelectionActiveState() {
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 10, rows: 5))
        let selection = SelectionService(terminal: terminal)
        terminal.feed(text: "test content")

        #expect(!selection.active)

        selection.startSelection(row: 0, col: 0)
        #expect(selection.active)

        selection.active = false
        #expect(!selection.active)
    }

    /// Test hasSelectionRange
    @Test func testHasSelectionRange() {
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 10, rows: 5))
        let selection = SelectionService(terminal: terminal)
        terminal.feed(text: "test content")

        // Initially no range
        #expect(!selection.hasSelectionRange)

        // Start selection - still no range (start == end)
        selection.startSelection(row: 0, col: 5)
        #expect(!selection.hasSelectionRange)

        // Extend - now has range
        selection.dragExtend(row: 0, col: 8)
        #expect(selection.hasSelectionRange)
    }

    /// Test selection text extraction with newlines
    /// From Ghostty: formatter tests for selection
    @Test func testSelectionTextWithNewlines() {
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 10, rows: 5))
        let selection = SelectionService(terminal: terminal)
        terminal.feed(text: "AAA\r\nBBB\r\nCCC")

        // Use selectAll to get everything
        selection.selectAll()

        let text = selection.getSelectedText()
        // Should contain content from multiple lines
        #expect(text.contains("AAA"))
        #expect(text.contains("BBB"))
        #expect(text.contains("CCC"))
    }

    @Test func testSelectedColumnsRangeRejectsRowsOutsideMultiRowSelection() {
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 10, rows: 5))
        let selection = SelectionService(terminal: terminal)
        selection.setSelection(
            start: Position(col: 2, row: 1),
            end: Position(col: 4, row: 3))

        #expect(selection.selectedColumnsRange(row: 0, cols: 10) == nil)
        #expect(selection.selectedColumnsRange(row: 4, cols: 10) == nil)
        #expect(selection.selectedColumnsRange(row: 2, cols: 10) == 0..<10)
    }

    /// Test word selection at word boundaries
    /// From Ghostty: word boundary selection
    @Test func testWordSelectionAtBoundary() {
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 20, rows: 1))
        let selection = SelectionService(terminal: terminal)
        terminal.feed(text: "hello world test")

        // Select word at start of "world"
        selection.selectWordOrExpression(at: Position(col: 6, row: 0), in: terminal.buffer)
        #expect(selection.getSelectedText() == "world")

        // Select word at end of "world"
        selection.selectWordOrExpression(at: Position(col: 10, row: 0), in: terminal.buffer)
        #expect(selection.getSelectedText() == "world")
    }

    /// Test balanced expression selection with nested brackets
    @Test func testBalancedExpressionNested() {
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 30, rows: 1))
        let selection = SelectionService(terminal: terminal)
        terminal.feed(text: "foo(bar[baz])end")

        // Click on opening paren - should select balanced expression
        selection.selectWordOrExpression(at: Position(col: 3, row: 0), in: terminal.buffer)
        let text = selection.getSelectedText()

        // Should include the full balanced expression
        #expect(text == "(bar[baz])")
    }

    /// Test balanced expression with braces
    @Test func testBalancedExpressionBraces() {
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 20, rows: 1))
        let selection = SelectionService(terminal: terminal)
        terminal.feed(text: "x{a{b}c}y")

        selection.selectWordOrExpression(at: Position(col: 1, row: 0), in: terminal.buffer)
        let text = selection.getSelectedText()

        #expect(text == "{a{b}c}")
    }

    /// Test selection mode persists during extension
    @Test func testSelectionModePersistence() {
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 20, rows: 1))
        let selection = SelectionService(terminal: terminal)
        terminal.feed(text: "hello world test")

        // Start character selection
        selection.startSelection(row: 0, col: 5)
        #expect(selection.selectionMode == .character)

        // Select row
        selection.select(row: 0)
        #expect(selection.selectionMode == .row)
    }

    /// Test soft start doesn't activate selection visually
    @Test func testSoftStartBehavior() {
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 10, rows: 5))
        let selection = SelectionService(terminal: terminal)
        terminal.feed(text: "test")

        // Soft start should set position but selection should still be active
        // (in SwiftTerm, setSoftStart calls setActiveAndNotify)
        selection.setSoftStart(row: 0, col: 3)

        // The position should be set
        #expect(selection.start.col == 3)
        #expect(selection.end.col == 3)
    }

    /// After a double-click word selection, dragging *backwards* (to the left)
    /// must keep the seed word in the selection. Regression test: previously the
    /// drag pinned `start` to the seed word's start and dropped the seed word,
    /// so dragging from "bbb" onto "aaa" selected only "aaa ".
    @Test func testWordDragExtendBackwardIncludesSeedWord() {
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 20, rows: 1))
        let selection = SelectionService(terminal: terminal)
        terminal.feed(text: "aaa bbb ccc")

        // Double-click "bbb"
        selection.selectWordOrExpression(at: Position(col: 5, row: 0), in: terminal.buffer)
        #expect(selection.getSelectedText() == "bbb")

        // Drag left into "aaa"
        selection.dragExtend(row: 0, col: 1)
        #expect(selection.getSelectedText() == "aaa bbb")
    }

    /// After a double-click word selection, dragging forwards extends the
    /// selection by whole words (this already worked and must keep working).
    @Test func testWordDragExtendForwardExtendsByWords() {
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 20, rows: 1))
        let selection = SelectionService(terminal: terminal)
        terminal.feed(text: "aaa bbb ccc")

        // Double-click "bbb"
        selection.selectWordOrExpression(at: Position(col: 5, row: 0), in: terminal.buffer)

        // Drag right into "ccc"
        selection.dragExtend(row: 0, col: 9)
        #expect(selection.getSelectedText() == "bbb ccc")
    }

    @Test func testInclusiveEndCharacterSelectionAtLastColumnHighlightsAndCopiesConsistently() {
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 10, rows: 2))
        let selection = SelectionService(terminal: terminal)
        terminal.feed(text: "0123456789\r\nabcdefghij")

        // Forward character drag ending in the last column (col 9 == cols - 1).
        selection.setSelection(start: Position(col: 5, row: 0), end: Position(col: 9, row: 0))
        #expect(selection.selectedColumnsRange(row: 0, cols: 10) == 5..<10)
        #expect(selection.getSelectedText() == "56789")

        // Reversed single-row character drag starting at the last column (col 9 -> col 5).
        selection.setSelection(start: Position(col: 9, row: 0), end: Position(col: 5, row: 0))
        #expect(selection.selectedColumnsRange(row: 0, cols: 10) == 5..<10)
        #expect(selection.getSelectedText() == "56789")

        // selectAll() on a full last row includes the final column in both highlight and copy.
        selection.selectAll()
        #expect(selection.selectedColumnsRange(row: 1, cols: 10) == 0..<10)
        #expect(selection.getSelectedText() == "0123456789\nabcdefghij")

        // Empty selection at the last column neither highlights nor copies it.
        selection.setSelection(start: Position(col: 9, row: 0), end: Position(col: 9, row: 0))
        #expect(selection.selectedColumnsRange(row: 0, cols: 10) == nil)
        #expect(selection.getSelectedText() == "")
    }

    @Test func testWordSelectionEndingBeforeLastColumnDoesNotHighlightLastColumn() {
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 6, rows: 1))
        let selection = SelectionService(terminal: terminal)
        terminal.feed(text: "hello!")

        // Double-clicking "hello" produces an exclusive end at col 5 == cols - 1.
        // The trailing "!" at column 5 must not be highlighted or copied.
        selection.selectWordOrExpression(at: Position(col: 2, row: 0), in: terminal.displayBuffer)
        #expect(selection.start == Position(col: 0, row: 0))
        #expect(selection.end == Position(col: 5, row: 0))
        #expect(selection.usesExclusiveEnd)
        #expect(selection.selectedColumnsRange(row: 0, cols: 6) == 0..<5)
        #expect(selection.getSelectedText() == "hello")
    }

    @Test func testExclusiveEndSelectionDistinguishesColsMinusOneFromCols() {
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 10, rows: 1))
        let selection = SelectionService(terminal: terminal, exclusiveEnd: true)
        terminal.feed(text: "     hello")

        // end.col == cols - 1 selects "hell" (4 chars) in both highlight and copy.
        selection.setSelection(start: Position(col: 5, row: 0), end: Position(col: 9, row: 0))
        #expect(selection.selectedColumnsRange(row: 0, cols: 10) == 5..<9)
        #expect(selection.getSelectedText() == "hell")

        // end.col == cols selects "hello" (5 chars) in both highlight and copy.
        selection.setSelection(start: Position(col: 5, row: 0), end: Position(col: 10, row: 0))
        #expect(selection.selectedColumnsRange(row: 0, cols: 10) == 5..<10)
        #expect(selection.getSelectedText() == "hello")
    }

#if os(macOS) || os(iOS) || os(visionOS)
    @Test func testSnapshotSelectionResolverHonorsExclusiveEnd() {
        let exclusiveStyle = SnapshotStyle(
            selectionActive: true,
            selectionStart: Position(col: 5, row: 0),
            selectionEnd: Position(col: 9, row: 0),
            selectionIsBlock: false,
            selectionExclusiveEnd: true,
            linkHighlightRange: nil,
            linkHighlightMode: .hover,
            commandActive: false,
            textBlinkVisible: true)
        let exclusiveResolver = SnapshotSelectionResolver(style: exclusiveStyle, cols: 10)
        #expect(exclusiveResolver.columns(forRow: 0) == 5..<9)

        var inclusiveStyle = exclusiveStyle
        inclusiveStyle.selectionExclusiveEnd = false
        let inclusiveResolver = SnapshotSelectionResolver(style: inclusiveStyle, cols: 10)
        #expect(inclusiveResolver.columns(forRow: 0) == 5..<10)
    }
#endif

#if os(macOS) || os(iOS)
    @MainActor
    @Test func testFindEndingBeforeLastColumnCopiesOnlyTheMatch() {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        let cols = view.withTerminal { $0.cols }
        view.feed(text: String(repeating: " ", count: cols - 6) + "hello!")

        #expect(view.findNext("hello", scrollToResult: false))
        view.withTerminal { _ in
            #expect(view.selection.usesExclusiveEnd)
            #expect(view.selection.selectedColumnsRange(row: 0, cols: cols) == (cols - 6)..<(cols - 1))
        }
        #expect(view.getSelection() == "hello")
    }

    @MainActor
    @Test func testShiftClickBackwardAfterFindDoesNotIncludeTrailingColumn() {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        let cols = view.withTerminal { $0.cols }
        let prefix = cols - 8
        view.feed(text: String(repeating: " ", count: prefix) + "a hello!")

        #expect(view.findNext("hello", scrollToResult: false))
        #expect(view.getSelection() == "hello")

        // Shift-clicking before the match swaps the exclusive end into `start`;
        // the trailing "!" at cols - 1 must remain excluded.
        view.withTerminal { _ in
            view.selection.shiftExtend(bufferPosition: Position(col: prefix, row: 0))
            #expect(view.selection.selectedColumnsRange(row: 0, cols: cols) == prefix..<(cols - 1))
        }
        #expect(view.getSelection() == "a hello")

        // A second backward Shift-click keeps the same preserved exclusive end.
        view.withTerminal { _ in
            view.selection.shiftExtend(bufferPosition: Position(col: prefix + 1, row: 0))
            #expect(view.selection.selectedColumnsRange(row: 0, cols: cols) == (prefix + 1)..<(cols - 1))
        }
        #expect(view.getSelection() == " hello")

        // Keeping the mouse button down and dragging further left (`dragExtend`)
        // must also preserve the exclusive end at cols - 1.
        view.withTerminal { _ in
            view.selection.dragExtend(bufferPosition: Position(col: prefix, row: 0))
            #expect(view.selection.selectedColumnsRange(row: 0, cols: cols) == prefix..<(cols - 1))
        }
        #expect(view.getSelection() == "a hello")
    }

    @MainActor
    @Test func testSetSelectionRangeIncludesLastColumnAcrossPlatforms() {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        let cols = view.withTerminal { $0.cols }
        view.feed(text: String(repeating: " ", count: cols - 5) + "hello")

        // Forward range ending at cols - 1 includes the last column.
        view.setSelectionRange(start: Position(col: cols - 5, row: 0),
                               end: Position(col: cols - 1, row: 0))
        view.withTerminal { _ in
            #expect(view.selection.selectedColumnsRange(row: 0, cols: cols) == (cols - 5)..<cols)
        }
        #expect(view.getSelection() == "hello")

        // Reversed range starting at cols - 1 also includes the last column.
        view.setSelectionRange(start: Position(col: cols - 1, row: 0),
                               end: Position(col: cols - 5, row: 0))
        view.withTerminal { _ in
            #expect(view.selection.selectedColumnsRange(row: 0, cols: cols) == (cols - 5)..<cols)
        }
        #expect(view.getSelection() == "hello")

        // Empty range at the last column stays empty.
        view.setSelectionRange(start: Position(col: cols - 1, row: 0),
                               end: Position(col: cols - 1, row: 0))
        view.withTerminal { _ in
            #expect(view.selection.selectedColumnsRange(row: 0, cols: cols) == nil)
        }
        #expect(view.getSelection() == "")
    }
#endif

    @Test func testPointerDragOnDefaultSelectionServiceDoesNotIncludeTrailingColumn() {
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 6, rows: 1))
        let selection = SelectionService(terminal: terminal)
        terminal.feed(text: "hello!")

        #expect(terminal.updateSelection(selection, action: 0, column: 0, row: 0))
        #expect(terminal.updateSelection(selection, action: 1, column: 4, row: 0))
        #expect(!selection.exclusiveEnd)
        #expect(selection.selectedColumnsRange(row: 0, cols: 6) == 0..<5)
        #expect(terminal.selectionText(selection) == "hello")

        #expect(terminal.updateSelection(selection, action: 1, column: 5, row: 0))
        #expect(selection.selectedColumnsRange(row: 0, cols: 6) == 0..<6)
        #expect(terminal.selectionText(selection) == "hello!")
    }

    @Test func testWordDragIncludesPunctuationAndEmojiInLastColumn() {
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 8, rows: 1))
        let selection = SelectionService(terminal: terminal)
        terminal.feed(text: "foo bar!")

        selection.selectWordOrExpression(at: Position(col: 1, row: 0), in: terminal.displayBuffer)
        selection.dragExtend(bufferPosition: Position(col: 7, row: 0))
        #expect(selection.selectedColumnsRange(row: 0, cols: 8) == 0..<8)
        #expect(selection.getSelectedText() == "foo bar!")

        selection.selectWordOrExpression(at: Position(col: 1, row: 0), in: terminal.displayBuffer)
        selection.shiftExtend(bufferPosition: Position(col: 7, row: 0))
        #expect(selection.selectedColumnsRange(row: 0, cols: 8) == 0..<8)
        #expect(selection.getSelectedText() == "foo bar!")

        let emojiTerminal = Terminal(delegate: self, options: TerminalOptions(cols: 9, rows: 1))
        let emojiSelection = SelectionService(terminal: emojiTerminal)
        emojiTerminal.feed(text: "foo bar😀")

        emojiSelection.selectWordOrExpression(at: Position(col: 1, row: 0), in: emojiTerminal.displayBuffer)
        emojiSelection.dragExtend(bufferPosition: Position(col: 7, row: 0))
        #expect(emojiSelection.selectedColumnsRange(row: 0, cols: 9) == 0..<9)
        #expect(emojiSelection.getSelectedText() == "foo bar😀")

        // Punctuation immediately after the seed word sits at `anchor.end` (exclusive).
        let adjacentTerminal = Terminal(delegate: self, options: TerminalOptions(cols: 4, rows: 1))
        let adjacentSelection = SelectionService(terminal: adjacentTerminal)
        adjacentTerminal.feed(text: "bar!")

        adjacentSelection.selectWordOrExpression(at: Position(col: 1, row: 0), in: adjacentTerminal.displayBuffer)
        #expect(adjacentSelection.getSelectedText() == "bar")
        adjacentSelection.dragExtend(bufferPosition: Position(col: 3, row: 0))
        #expect(adjacentSelection.selectedColumnsRange(row: 0, cols: 4) == 0..<4)
        #expect(adjacentSelection.getSelectedText() == "bar!")
    }

    @Test func testWordAndRowSelectionsClearStalePivotBeforeInPlaceScroll() {
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 12, rows: 5))
        let selection = SelectionService(terminal: terminal, exclusiveEnd: true)
        terminal.feed(text: "row0\r\nrow1\r\nrow2 alpha\r\nrow3 beta\r\nrow4")

        selection.pivot = Position(col: 0, row: 0)
        selection.selectWordOrExpression(at: Position(col: 6, row: 2), in: terminal.displayBuffer)
        #expect(selection.pivot == nil)
        selection.adjustForInPlaceScroll(top: 0, bottom: 4, lines: 1)
        #expect(selection.active)
        #expect(selection.start.row == 1)
        #expect(selection.end.row == 1)

        selection.pivot = Position(col: 0, row: 0)
        selection.select(row: 2)
        #expect(selection.pivot == nil)
        selection.adjustForInPlaceScroll(top: 0, bottom: 4, lines: 1)
        #expect(selection.active)
        #expect(selection.start.row == 1)
        #expect(selection.end.row == 1)

        selection.pivot = Position(col: 0, row: 0)
        selection.select(rows: 2...3)
        #expect(selection.pivot == nil)
        selection.adjustForInPlaceScroll(top: 0, bottom: 4, lines: 1)
        #expect(selection.active)
        #expect(selection.start.row == 1)
        #expect(selection.end.row == 2)
    }

#if os(iOS)
    @MainActor
    private final class SimulatedHandlePanRecognizer: UIPanGestureRecognizer {
        var simulatedState: UIGestureRecognizer.State = .possible
        var simulatedLocation: CGPoint = .zero
        var simulatedTranslation: CGPoint = .zero

        override var state: UIGestureRecognizer.State {
            get { simulatedState }
            set { simulatedState = newValue }
        }

        override func location(in view: UIView?) -> CGPoint {
            simulatedLocation
        }

        override func translation(in view: UIView?) -> CGPoint {
            simulatedTranslation
        }

        override func setTranslation(_ translation: CGPoint, in view: UIView?) {
            simulatedTranslation = translation
        }
    }

    @MainActor
    @Test func testIOSHandleDragFromInsideRowIncludesLastColumnAtRightEdge() {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        view.layoutIfNeeded()
        let cols = view.withTerminal { $0.cols }
        let cellSize = CGSize(width: view.cellDimension.width, height: view.cellDimension.height)
        view.feed(text: String(repeating: " ", count: cols - 5) + "hello\r\nsecond")

        // Start with "he" selected inside row 0.
        let initialStart = Position(col: cols - 5, row: 0)
        let initialEnd = Position(col: cols - 3, row: 0)
        view.withTerminal { _ in
            view.selection.setSelection(start: initialStart, end: initialEnd)
        }

        let endAnchor = SelectionService.selectionHandleAnchor(
            .end, start: initialStart, end: initialEnd, cellSize: cellSize)
        let pan = SimulatedHandlePanRecognizer()
        pan.simulatedLocation = endAnchor
        pan.simulatedTranslation = .zero
        pan.simulatedState = .began
        view.panSelectionHandler(pan)

        // Drag the end handle to the right edge of row 0.
        let rightEdgePoint = CGPoint(x: CGFloat(cols) * cellSize.width + cellSize.width, y: endAnchor.y)
        pan.simulatedTranslation = CGPoint(x: rightEdgePoint.x - endAnchor.x, y: 0)
        pan.simulatedLocation = rightEdgePoint
        pan.simulatedState = .changed
        view.panSelectionHandler(pan)

        pan.simulatedState = .ended
        view.panSelectionHandler(pan)

        view.withTerminal { _ in
            #expect(view.selection.start == initialStart)
            #expect(view.selection.end == Position(col: cols, row: 0))
            #expect(view.selection.selectedColumnsRange(row: 0, cols: cols) == (cols - 5)..<cols)
        }
        #expect(view.getSelection() == "hello")

        // Dragging the start handle of a multi-row selection to the right edge of row 0
        // must stop at cols - 1 rather than producing (cols, 0) with a leading newline.
        let multiStart = Position(col: 0, row: 0)
        let multiEnd = Position(col: 6, row: 1)
        view.withTerminal { _ in
            view.selection.setSelection(start: multiStart, end: multiEnd)
        }
        let startAnchor = SelectionService.selectionHandleAnchor(
            .start, start: multiStart, end: multiEnd, cellSize: cellSize)
        let startPan = SimulatedHandlePanRecognizer()
        startPan.simulatedLocation = startAnchor
        startPan.simulatedTranslation = .zero
        startPan.simulatedState = .began
        view.panSelectionHandler(startPan)

        let row0Right = CGPoint(x: CGFloat(cols) * cellSize.width + cellSize.width, y: startAnchor.y)
        startPan.simulatedTranslation = CGPoint(x: row0Right.x - startAnchor.x, y: 0)
        startPan.simulatedLocation = row0Right
        startPan.simulatedState = .changed
        view.panSelectionHandler(startPan)

        startPan.simulatedState = .ended
        view.panSelectionHandler(startPan)

        view.withTerminal { _ in
            #expect(view.selection.start == Position(col: cols - 1, row: 0))
            #expect(view.selection.end == multiEnd)
        }
        #expect(view.getSelection() == "o\nsecond")
    }

    @MainActor
    @Test func testIOSTerminalViewUsesExclusiveEndSelection() {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        let cols = view.withTerminal { $0.cols }
        view.feed(text: String(repeating: " ", count: cols - 5) + "hello")

        view.withTerminal { _ in
            #expect(view.selection.exclusiveEnd)
            view.selection.setSelection(start: Position(col: cols - 5, row: 0),
                                        end: Position(col: cols - 1, row: 0))
            #expect(view.selection.selectedColumnsRange(row: 0, cols: cols) == (cols - 5)..<(cols - 1))
            #expect(view.selection.getSelectedText() == "hell")

            view.selection.setSelection(start: Position(col: cols - 5, row: 0),
                                        end: Position(col: cols, row: 0))
            #expect(view.selection.selectedColumnsRange(row: 0, cols: cols) == (cols - 5)..<cols)
            #expect(view.selection.getSelectedText() == "hello")

            view.selection.select(row: 0)
            #expect(view.selection.end.col == cols)
            #expect(view.selection.getSelectedText().hasSuffix("hello"))

            view.selection.selectAll()
            #expect(view.selection.end.col == cols)
        }
    }
#endif
}
