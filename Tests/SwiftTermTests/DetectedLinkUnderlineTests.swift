#if os(macOS) && !SWIFTTERM_EMBEDDED
import AppKit
import Testing
@testable import SwiftTerm

@MainActor
@Suite("Detected link underline")
struct DetectedLinkUnderlineTests {
    private func makeView(cols: Int, mode: LinkHighlightMode = .always,
                          underline: Bool = true) -> TerminalView {
        let view = TerminalView(frame: .zero, font: nil,
                                options: TerminalOptions(cols: cols, rows: 4))
        view.frameDriver.invalidate()
        view.linkHighlightMode = mode
        view.underlineDetectedLinks = underline
        return view
    }

    private func refresh(_ snapshot: TerminalSnapshot, from view: TerminalView) {
        view.withTerminal { terminal in
            _ = snapshot.refresh(terminal: terminal, viewState: FrameViewState(view: view),
                                 selection: SnapshotSelectionState(selection: view.selection))
        }
    }

    /// The underlined columns of a row of ASCII text, as the shaped path
    /// and the plain path draw them.
    private func underlinedColumns(_ snapshot: TerminalSnapshot, row index: Int,
                                   view: TerminalView) throws -> (shaped: [Int], plain: [Int]) {
        let builder = SnapshotTextBuilder()
        let row = snapshot.rows[index]
        let absoluteRow = snapshot.firstRow + index
        let context = SnapshotRenderContext(viewState: FrameViewState(view: view), snapshot: snapshot)

        var shaped: [Int] = []
        var column = 0
        for segment in builder.buildAttributedString(row: row, absoluteRow: absoluteRow, context: context).segments {
            let string = segment.attributedString
            for offset in 0..<string.length {
                if string.attribute(.underlineStyle, at: offset, effectiveRange: nil) != nil {
                    shaped.append(column + offset)
                }
            }
            column += string.length
        }

        let plainRow = try #require(builder.plainRow(row: row, absoluteRow: absoluteRow, context: context))
        let plain = plainRow.runs.filter { $0.style.underline != nil }.flatMap { Array($0.start..<$0.end) }
        return (shaped, plain)
    }

    private func expectUnderline(_ expected: [[Range<Int>]], _ snapshot: TerminalSnapshot,
                                 view: TerminalView) throws {
        #expect(Array(snapshot.detectedLinkRows.prefix(expected.count)) == expected)
        for (index, ranges) in expected.enumerated() {
            let columns = ranges.flatMap { Array($0) }
            let drawn = try underlinedColumns(snapshot, row: index, view: view)
            #expect(drawn.shaped == columns)
            #expect(drawn.plain == columns)
        }
    }

    @Test func urlWrappedOverTwoRowsIsUnderlinedOnBoth() throws {
        let view = makeView(cols: 16)
        view.feed(text: "go https://example.com/a ok")
        let snapshot = TerminalSnapshot()
        refresh(snapshot, from: view)
        // "go https://examp" / "le.com/a ok"
        try expectUnderline([[3..<16], [0..<8]], snapshot, view: view)
    }

    @Test func urlWrappedOverThreeRowsIsUnderlinedOnAll() throws {
        let view = makeView(cols: 10)
        view.feed(text: "xx https://example.com/abc z")
        let snapshot = TerminalSnapshot()
        refresh(snapshot, from: view)
        // "xx https:/" / "/example.c" / "om/abc z"
        try expectUnderline([[3..<10], [0..<10], [0..<6]], snapshot, view: view)
    }

    @Test func editOfTheNextRowChangesTheLinkAbove() throws {
        let view = makeView(cols: 10)
        view.feed(text: "xx https://example.com")
        let snapshot = TerminalSnapshot()
        refresh(snapshot, from: view)
        let linked: [[Range<Int>]] = [[3..<10], [0..<10], [0..<2]]
        try expectUnderline(linked, snapshot, view: view)
        let firstRowRevision = snapshot.rows[0].revision

        // Break the URL on the second row. The first row keeps its cells.
        view.feed(text: "\u{1b}[2;1H ")
        refresh(snapshot, from: view)
        #expect(snapshot.rowsCopied == 1)
        try expectUnderline([[], [], []], snapshot, view: view)
        #expect(snapshot.detectedLinkChangedRows == 0...2)
        #expect(snapshot.highlightChangedRows == 0...2)
        #expect(snapshot.rows[0].revision != firstRowRevision)

        view.feed(text: "\u{1b}[2;1H/")
        refresh(snapshot, from: view)
        try expectUnderline(linked, snapshot, view: view)
        #expect(snapshot.detectedLinkChangedRows == 0...2)
    }

    @Test func onlyAChangedLogicalLineIsSearchedAgain() throws {
        let view = makeView(cols: 10)
        view.feed(text: "xx https://example.com\r\nplain")
        let snapshot = TerminalSnapshot()
        refresh(snapshot, from: view)
        // The wrapped line and the line of "plain".
        #expect(snapshot.detectedLinkLinesSearched == 2)

        refresh(snapshot, from: view)
        #expect(snapshot.detectedLinkLinesSearched == 0)
        #expect(snapshot.detectedLinkChangedRows == nil)

        view.feed(text: "!")
        refresh(snapshot, from: view)
        #expect(snapshot.detectedLinkLinesSearched == 1)
        #expect(snapshot.detectedLinkChangedRows == nil)
        try expectUnderline([[3..<10], [0..<10], [0..<2], []], snapshot, view: view)

        // The key has the width: the same rows at another width are other lines.
        view.resize(cols: 12, rows: 4)
        refresh(snapshot, from: view)
        #expect(snapshot.detectedLinkLinesSearched > 0)
    }

    @Test func thePropertyOffSearchesNothing() throws {
        let view = makeView(cols: 40, underline: false)
        view.feed(text: "https://example.com")
        let snapshot = TerminalSnapshot()
        refresh(snapshot, from: view)
        #expect(snapshot.detectedLinkLinesSearched == 0)
        #expect(snapshot.detectedLinkRows.isEmpty)
        #expect(try underlinedColumns(snapshot, row: 0, view: view).shaped.isEmpty)

        view.underlineDetectedLinks = true
        refresh(snapshot, from: view)
        #expect(snapshot.appearanceChanged)
        try expectUnderline([[0..<19]], snapshot, view: view)

        view.underlineDetectedLinks = false
        refresh(snapshot, from: view)
        #expect(snapshot.detectedLinkRows.isEmpty)
        #expect(snapshot.detectedLinkChangedRows == 0...0)
        #expect(try underlinedColumns(snapshot, row: 0, view: view).plain.isEmpty)
    }

    @Test(arguments: [LinkHighlightMode.hover, .hoverWithModifier])
    func hoverModesIgnoreTheProperty(_ mode: LinkHighlightMode) throws {
        let view = makeView(cols: 40, mode: mode)
        view.commandActive = true
        view.feed(text: "https://example.com")
        let snapshot = TerminalSnapshot()
        refresh(snapshot, from: view)
        #expect(snapshot.detectedLinkLinesSearched == 0)
        #expect(snapshot.detectedLinkRows.isEmpty)
        #expect(try underlinedColumns(snapshot, row: 0, view: view).shaped.isEmpty)
        #expect(view.linkForClick(at: Position(col: 2, row: 0), hasCommandModifier: true) == nil)
    }

    @Test func alwaysWithModifierUnderlinesOnlyWhileTheModifierIsPressed() throws {
        let view = makeView(cols: 40, mode: .alwaysWithModifier)
        view.feed(text: "https://example.com")
        let snapshot = TerminalSnapshot()
        refresh(snapshot, from: view)
        #expect(snapshot.detectedLinkLinesSearched == 0)
        #expect(snapshot.detectedLinkRows.isEmpty)

        view.commandActive = true
        refresh(snapshot, from: view)
        try expectUnderline([[0..<19]], snapshot, view: view)

        view.commandActive = false
        refresh(snapshot, from: view)
        #expect(snapshot.detectedLinkRows.isEmpty)
        #expect(try underlinedColumns(snapshot, row: 0, view: view).shaped.isEmpty)
    }

    @Test func aClickOpensUnderlinedTextOnly() throws {
        let text = "see https://example.com ./notes.txt"
        let url = Position(col: 6, row: 0)
        let path = Position(col: 26, row: 0)
        let view = makeView(cols: 40)
        view.feed(text: text)

        let link = try #require(view.linkForClick(at: url, hasCommandModifier: false))
        #expect(link.link == "https://example.com")
        #expect(!link.isExplicit)
        // The path is a detected link, but it is not underlined.
        #expect(view.withTerminal { $0.link(at: .buffer(path), mode: .explicitAndImplicit) } == "./notes.txt")
        #expect(view.linkForClick(at: path, hasCommandModifier: false) == nil)
        #expect(view.linkForClick(at: Position(col: 0, row: 0), hasCommandModifier: false) == nil)

        let snapshot = TerminalSnapshot()
        refresh(snapshot, from: view)
        try expectUnderline([[4..<23]], snapshot, view: view)

        view.underlineDetectedLinks = false
        #expect(view.linkForClick(at: url, hasCommandModifier: false) == nil)

        let modifierView = makeView(cols: 40, mode: .alwaysWithModifier)
        modifierView.feed(text: text)
        #expect(modifierView.linkForClick(at: url, hasCommandModifier: false) == nil)
        #expect(modifierView.linkForClick(at: url, hasCommandModifier: true)?.link == "https://example.com")
        #expect(modifierView.linkForClick(at: path, hasCommandModifier: true) == nil)
    }

    @Test func aRoleChangeInsideTheLineEndsTheLink() throws {
        let view = makeView(cols: 40)
        // The prompt ends inside the text of the URL.
        view.feed(text: "\u{1b}]133;A\u{07}https://exa\u{1b}]133;B\u{07}mple.com/x")
        let snapshot = TerminalSnapshot()
        refresh(snapshot, from: view)
        try expectUnderline([[0..<11]], snapshot, view: view)
        #expect(view.linkForClick(at: Position(col: 2, row: 0), hasCommandModifier: false)?.link == "https://exa")
        #expect(view.linkForClick(at: Position(col: 14, row: 0), hasCommandModifier: false) == nil)
    }

    /// Checks that a cell is underlined exactly when a click on it opens a
    /// detected URL. Returns the number of underlined cells.
    private func expectUnderlinedCellsOpen(_ view: TerminalView, cols: Int, _ comment: String = "") -> Int {
        let snapshot = TerminalSnapshot()
        refresh(snapshot, from: view)
        var underlined = 0
        for (index, ranges) in snapshot.detectedLinkRows.enumerated() {
            for col in 0..<cols {
                let position = Position(col: col, row: snapshot.firstRow + index)
                let isUnderlined = ranges.contains { $0.contains(col) }
                let opens = view.linkForClick(at: position, hasCommandModifier: false) != nil
                #expect(isUnderlined == opens, "row \(index) col \(col) \(comment)")
                underlined += isUnderlined ? 1 : 0
            }
        }
        return underlined
    }

    @Test func underlinedCellsAreTheCellsThatAClickOpens() throws {
        let view = makeView(cols: 24)
        view.feed(text: [
            "a https://a.io/1 ./x.txt https://b.io/2, (https://c.io/d) $HOME/x",
            "日本 mailto:me@example.com src/main.swift:12",
            "\u{1b}]133;A\u{07}$ \u{1b}]133;B\u{07}open ssh://host/p\u{1b}]133;C\u{07}",
        ].joined(separator: "\r\n"))
        view.withTerminal { $0.buffer.yDisp = 0 }
        #expect(expectUnderlinedCellsOpen(view, cols: 24) > 0)
    }

    /// The same check on random output that has scalars that join the next
    /// character, combining marks, wide characters and wrapped lines.
    @Test func underlinedCellsAreTheCellsThatAClickOpensInRandomOutput() throws {
        let pieces = ["https://a.io/x", "mailto:me@b.io", "ssh://host/p", " ", "$", ",", "abc", "./x.txt",
                      "\u{0600}", "\u{110BD}", "e\u{301}", "日本", "\r\n"]
        var state: UInt64 = 1
        var underlined = 0
        for round in 0..<200 {
            let text = (0..<12).map { _ -> String in
                state = state &* 6364136223846793005 &+ 1442695040888963407
                return pieces[Int(state >> 33) % pieces.count]
            }.joined()
            let view = makeView(cols: 24)
            view.feed(text: text)
            underlined += expectUnderlinedCellsOpen(view, cols: 24, "round \(round)")
        }
        #expect(underlined > 0)
    }

    /// The long line starts above the screen. The line after it is searched.
    @Test func aLineOverTheCellLimitIsNotUnderlinedAndTheNextLineIs() throws {
        let cols = 64
        let view = makeView(cols: cols)
        view.feed(text: "https://example.com/" + String(repeating: "a", count: Terminal.implicitURLMaximumCells)
            + "\r\nhttps://a.io/x")
        let snapshot = TerminalSnapshot()
        refresh(snapshot, from: view)

        #expect(snapshot.detectedLinkRows == [[], [], [], [0..<14]])
        #expect(view.linkForClick(at: Position(col: 2, row: snapshot.firstRow + 2), hasCommandModifier: false) == nil)
        #expect(view.linkForClick(at: Position(col: 2, row: snapshot.firstRow + 3), hasCommandModifier: false)?.link
            == "https://a.io/x")
        #expect(expectUnderlinedCellsOpen(view, cols: cols) == 14)
    }

#if DEBUG
    /// The pointer looks up the link under it on each move. On a line over
    /// the cell limit, that lookup must not search the line.
    @Test func aLookupOnALineOverTheCellLimitDoesNotSearchIt() throws {
        let cols = 80
        let view = makeView(cols: cols)
        var text = ""
        while text.count <= Terminal.implicitURLMaximumCells * 2 {
            text += "https://example.com/a "
        }
        view.feed(text: text)
        let row = view.withTerminal { $0.buffer.yDisp } + 2
        let before = view.withTerminal { $0.testingImplicitLinkCandidates }
        #expect(view.linkForClick(at: Position(col: 2, row: row), hasCommandModifier: false) == nil)
        #expect(view.withTerminal { $0.testingImplicitLinkCandidates } == before)

        // A line under the limit is still searched.
        let shortView = makeView(cols: cols)
        shortView.feed(text: "https://example.com/a ")
        #expect(shortView.linkForClick(at: Position(col: 2, row: 0), hasCommandModifier: false)?.link
            == "https://example.com/a")
    }
#endif

    @Test func urlAfterAPrependingScalarIsUnderlined() throws {
        let view = makeView(cols: 40)
        view.feed(text: "\u{0600}https://a.io/x")
        #expect(expectUnderlinedCellsOpen(view, cols: 40) > 0)
    }

    @Test func linkColorsApplyToDetectedLinks() throws {
        let view = makeView(cols: 40)
        view.linkColor = NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
        view.linkUnderlineColor = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
        view.feed(text: "https://example.com x")
        let snapshot = TerminalSnapshot()
        refresh(snapshot, from: view)
        let context = SnapshotRenderContext(viewState: FrameViewState(view: view), snapshot: snapshot)
        let text = SnapshotTextBuilder().buildAttributedString(row: snapshot.rows[0], absoluteRow: snapshot.firstRow,
                                                               context: context)
        let string = try #require(text.segments.first?.attributedString)
        func components(_ key: NSAttributedString.Key, at index: Int) -> [CGFloat]? {
            guard let color = (string.attribute(key, at: index, effectiveRange: nil) as? NSColor)?
                .usingColorSpace(.sRGB) else { return nil }
            return [color.redComponent, color.greenComponent, color.blueComponent]
        }
        #expect(components(.foregroundColor, at: 0) == [0, 0, 1])
        #expect(components(.underlineColor, at: 0) == [1, 0, 0])
        #expect(components(.foregroundColor, at: 20) != [0, 0, 1])
    }

#if canImport(MetalKit) && DEBUG
    @Test(.enabled(if: MetalPlainTextTests.metalIsUsable))
    func metalRowsFollowTheDetectedLinks() async throws {
        for mode in [MetalBufferingMode.perRowPersistent, .perFrameAggregated] {
            let harness = try #require(MetalPlainTextTests.Harness())
            harness.view.metalBufferingMode = mode
            harness.view.linkHighlightMode = .always
            // The URL starts on the first row and ends on the second.
            let cols = harness.view.terminal.cols
            harness.view.feed(text: String(repeating: "x", count: cols - 8) + " https://example.com/path")
            for side in [harness.plain, harness.shaped] {
                func decorations() throws -> Int {
                    let data = try #require(side.renderer.lastDrawData)
                    return data.frame?.decorationCells.count ?? data.rows.reduce(0) { $0 + $1.decorationCount }
                }
                harness.view.underlineDetectedLinks = false
                harness.view.feed(text: "\u{1b}[2;1H/")
                _ = try #require(await harness.frame(side))
                let off = try #require(await harness.frame(side))
                #expect(try decorations() == 0)

                harness.view.underlineDetectedLinks = true
                let on = try #require(await harness.frame(side))
                #expect(try decorations() > 0)
                #expect(on.pixels != off.pixels)
                _ = try #require(await harness.frame(side))

                // Break the URL on the second row: the first row has no new
                // cells, and it must lose its underline.
                harness.view.feed(text: "\u{1b}[2;1H ")
                _ = try #require(await harness.frame(side))
                #expect(try decorations() == 0)
                #expect(side.renderer.debugRowCacheCounts.rebuilt >= 2)

                harness.view.feed(text: "\u{1b}[2;1H/")
                let restored = try #require(await harness.frame(side))
                #expect(restored.pixels == on.pixels)
            }
        }
    }
#endif
}
#endif
