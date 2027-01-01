#if os(macOS) && !SWIFTTERM_EMBEDDED
import AppKit
import Testing
@testable import SwiftTerm

/// A host widens the hover highlight past the link the view found, as for a
/// path a program wrapped onto its next line, and the click still opens it.
@MainActor
@Suite("Link highlight reach")
struct LinkHighlightReachTests {
    private func view() -> TerminalView {
        let view = TerminalView(frame: .zero, font: nil, options: TerminalOptions(cols: 40, rows: 4))
        view.frameDriver.invalidate()
        view.linkHighlightMode = .hover
        view.feed(text: "see https://example.test/a\r\nlong/rest here")
        return view
    }

    private func match(_ view: TerminalView) throws -> Terminal.LinkMatch {
        try #require(view.withTerminal {
            $0.linkMatch(at: .buffer(Position(col: 6, row: 0)), mode: .explicitAndImplicit)
        })
    }

    @Test func theViewKeepsItsOwnRangeWithoutAReach() throws {
        let view = view()
        let found = try match(view)
        view.updateHoverLink(at: Position(col: 6, row: 0))
        #expect(view.linkHighlightRange == found.rowRanges)
        #expect(view.linkVisibleForClick(match: found, hasCommandModifier: false))
    }

    @Test func aReachWidensTheHighlightAndTheClickStillPasses() throws {
        let view = view()
        let found = try match(view)
        var asked: (String, Int, Range<Int>)?
        view.linkHighlightReach = { text, row, columns in
            asked = (text, row, columns)
            return [(row, columns), (row + 1, 0..<9)]
        }
        view.updateHoverLink(at: Position(col: 6, row: 0))
        #expect(asked?.0 == found.text && asked?.1 == found.row && asked?.2 == found.range)
        #expect(view.linkHighlightRange == [
            .init(row: found.row, range: found.range), .init(row: found.row + 1, range: 0..<9),
        ])
        #expect(view.linkVisibleForClick(match: found, hasCommandModifier: false))

        // Taken away, the highlight takes the link's own ranges with it.
        view.linkHighlightRange = nil
        #expect(view.linkHighlightMatchRange == nil)
        #expect(!view.linkVisibleForClick(match: found, hasCommandModifier: false))
    }

    @Test func aReachThatDeclinesKeepsTheViewsRange() throws {
        let view = view()
        let found = try match(view)
        view.linkHighlightReach = { _, _, _ in nil }
        view.updateHoverLink(at: Position(col: 6, row: 0))
        #expect(view.linkHighlightRange == found.rowRanges)
    }
}
#endif
