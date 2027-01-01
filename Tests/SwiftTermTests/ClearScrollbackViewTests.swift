#if os(macOS) && !SWIFTTERM_EMBEDDED
import AppKit
import Testing
@testable import SwiftTerm

@MainActor
struct ClearScrollbackViewTests {
    private let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 400, height: 100))

    private func feedScrollback() {
        let lines = String(repeating: "filler\r\n", count: view.terminalDimensions.rows)
        view.feed(text: "old match\r\n" + lines + "live screen")
    }

    @Test func clearingHistoryResetsTheViewportSelectionAndSearch() throws {
        defer { view.updateUiClosed() }
        feedScrollback()
        try #require(view.canScroll)
        view.scrollTo(row: 0, notifyAccessibility: false)
        try #require(view.findNext("old match", scrollToResult: false))
        #expect(view.getSelection() == "old match")
        #expect(view.searchMatchSummary("old match").total == 1)
        #expect(view.userScrolling)

        view.clearScrollback()

        #expect(!view.canScroll)
        #expect(view.getSelection() == nil)
        #expect(view.searchMatchSummary("old match").total == 0)
        #expect(!view.userScrolling)
        let rows = 0..<view.terminalDimensions.rows
        #expect(view.visibleRowsText(rows).last?.hasPrefix("live screen") == true)
        let state = try #require(view.captureFrameViewState())
        let frame = try #require(view.prepareFrame(viewState: state))
        #expect(frame.mainEffects.notifyAccessibility)

        view.feed(text: "\r\nnew output")
        #expect(view.visibleRowsText(rows).last?.hasPrefix("new output") == true)
    }

    @Test func clearingHiddenHistoryPreservesTheAlternateScreenSelection() throws {
        defer { view.updateUiClosed() }
        feedScrollback()
        try #require(view.canScroll)
        view.feed(text: "\u{1b}[?1049halternate match")
        try #require(view.findNext("alternate match", scrollToResult: false))

        view.clearScrollback()

        #expect(view.getSelection() == "alternate match")
        view.feed(text: "\u{1b}[?1049l")
        #expect(!view.canScroll)
        let rows = 0..<view.terminalDimensions.rows
        #expect(view.visibleRowsText(rows).last?.hasPrefix("live screen") == true)
    }

    @Test func clearingWithoutHistoryPreservesTheSelection() throws {
        defer { view.updateUiClosed() }
        view.feed(text: "live match")
        try #require(!view.canScroll)
        try #require(view.findNext("live match", scrollToResult: false))

        view.clearScrollback()

        #expect(view.getSelection() == "live match")
    }
}
#endif
