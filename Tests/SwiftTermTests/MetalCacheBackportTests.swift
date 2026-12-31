#if os(macOS)
import AppKit
import CoreText
import Testing

@testable import SwiftTerm

@MainActor
struct MetalCacheBackportTests {
    @Test func zeroInkIsDistinctFromABitmap() throws {
        let font = CTFontCreateWithName("Menlo" as CFString, 14, nil)
        let rasterizer = CoreTextGlyphRasterizer()
        let space = try glyph(for: 0x20, in: font)
        let letter = try glyph(for: 0x41, in: font)

        guard case .empty = rasterizer.rasterize(font: font, glyph: space) else {
            Issue.record("Menlo space should have stable zero ink bounds")
            return
        }
        guard case let .bitmap(bitmap) = rasterizer.rasterize(font: font, glyph: letter) else {
            Issue.record("Menlo A should remain drawable after measuring a space")
            return
        }
        #expect(bitmap.width > 0)
        #expect(bitmap.height > 0)
        // A temporary CGContext failure and the renderer's private negative-cache
        // entries cannot be forced or observed through the current test interface.
    }

    @Test func sameLineRedrawReusesOnlyUnchangedText() throws {
        let view = makeView()
        let terminal = view.getTerminal()
        terminal.feed(text: "abc")
        let line = terminal.buffer.lines[0]
        let data = RowDrawData(
            backgroundCells: [], powerlineJoinCells: [], glyphCellsGray: [], glyphCellsColor: [],
            decorationCells: [], underImageDraws: [], placeholderImageDraws: [],
            overImageDraws: [], otherImageDraws: []
        )
        var entry = RowCacheEntry(
            lineRef: line, generation: line.generation, bidiParagraphRevision: 0,
            data: data, buffers: nil, textRow: try row(in: view, 0)
        )
        terminal.feed(text: "\rabc")
        #expect(line === terminal.buffer.lines[0])
        #expect(line.generation != entry.generation)
        let captured = line.generation
        let updated = try row(in: view, 0)
        // Simulate a feed between building the text and committing the cache hit.
        terminal.feed(text: "\rxyz")
        #expect(line.generation != captured)
        let hit = entry.reuseText(updated, for: line, generation: captured, bidiRevision: 1)
        #expect(hit)
        #expect(entry.generation == captured)
        #expect(entry.generation != line.generation)
        #expect(entry.bidiParagraphRevision == 1)
        let other = terminal.buffer.lines[1]
        let moved = entry.reuseText(updated, for: other, generation: other.generation, bidiRevision: 2)
        #expect(!moved)
        let edited = entry.reuseText(try row(in: view, 0), for: line, generation: line.generation, bidiRevision: 3)
        #expect(!edited)
        #expect(entry.generation != line.generation)
        #expect(entry.bidiParagraphRevision == 1)
    }

    @Test func identicalResolvedRowsMatchAndTerminalEditsInvalidate() throws {
        let view = makeView()
        let terminal = view.getTerminal()
        terminal.feed(text: "abc\r\nabc")
        let first = try row(in: view, 0)
        let second = try row(in: view, 1)
        #expect(terminal.buffer.lines[0] !== terminal.buffer.lines[1])
        #expect(first == second)

        terminal.feed(text: "\u{1B}[2;1Hxyz")
        let changedText = try row(in: view, 1)
        #expect(first != changedText)
        terminal.feed(text: "\u{1B}[2;1H\u{1B}[31mabc\u{1B}[0m")
        let changedSGR = try row(in: view, 1)
        #expect(first.segments.map(\.attributedString.string) == changedSGR.segments.map(\.attributedString.string))
        #expect(first != changedSGR)
    }

    @Test func textKeyIncludesTheSegmentFontAndDefaultColors() throws {
        let view = makeView()
        let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        let otherFont = NSFont.monospacedSystemFont(ofSize: 13, weight: .bold)
        let base = try resolved(segment("A", font: font), in: view)
        let sameFont = try resolved(segment("A", font: font), in: view)
        let changedFont = try resolved(segment("A", font: otherFont), in: view)
        #expect(base == sameFont)
        #expect(base != changedFont)

        let original = signature(offset: 0, view: view)
        view.nativeForegroundColor = .red
        let changedForeground = signature(offset: 0, view: view)
        #expect(original != changedForeground)
        view.nativeBackgroundColor = .blue
        #expect(changedForeground != signature(offset: 0, view: view))
        view.fontSmoothing.toggle()
        let changedSmoothing = try resolved(segment("A", font: font), in: view)
        #expect(base != changedSmoothing)
    }

    @Test func segmentOffsetWidthAndUTF16CellMappingChangeTheKey() throws {
        let view = makeView()
        let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        let text = "e\u{301}"
        let base = try resolved(segment(text, font: font), in: view)
        let offset = try resolved(segment(text, font: font, column: 1), in: view)
        let wide = try resolved(segment(text, font: font, width: 2), in: view)
        let differentUTF16 = try resolved(segment("\u{00E9}", font: font, mapping: [0]), in: view)
        // Compare equal text and equal cell counts while moving only the UTF-16 cell boundary.
        let units = "e\u{301}\u{302}"
        let leftMapping = try resolved(segment(units, font: font, cells: 2, mapping: [0, 0, 1]), in: view)
        let rightMapping = try resolved(segment(units, font: font, cells: 2, mapping: [0, 1, 1]), in: view)
        #expect(base != offset)
        #expect(base != wide)
        #expect(leftMapping != rightMapping)
        #expect(base != differentUTF16)
    }

    @Test func viewportOffsetInvalidatesRowPlacement() {
        #expect(signature(offset: 4) == signature(offset: 4))
        #expect(signature(offset: 4) != signature(offset: 5))
    }

    @Test func dynamicColorsInvalidateTheFrameAcrossAppearances() throws {
        let view = makeView()
        let aqua = try #require(NSAppearance(named: .aqua))
        let dark = try #require(NSAppearance(named: .darkAqua))
        for channel in 0..<4 {
            view.nativeForegroundColor = channel == 0 ? .textColor : .black
            view.nativeBackgroundColor = channel == 1 ? .textBackgroundColor : .white
            view.selectedTextForegroundColor = channel == 2 ? .labelColor : .black
            view.selectedTextBackgroundColor = channel == 3 ? .textBackgroundColor : .white
            var lightFrame: CacheSignature?
            var darkFrame: CacheSignature?
            aqua.performAsCurrentDrawingAppearance { lightFrame = signature(offset: 0, view: view) }
            dark.performAsCurrentDrawingAppearance { darkFrame = signature(offset: 0, view: view) }
            let first = try #require(lightFrame)
            let second = try #require(darkFrame)
            #expect(first != second)
        }
    }

    @Test func faintTextAndLinksAreResolvedAgainAfterAnAppearanceChange() throws {
        let view = makeView()
        view.nativeForegroundColor = .textColor
        view.nativeBackgroundColor = .textBackgroundColor
        let aqua = try #require(NSAppearance(named: .aqua))
        let dark = try #require(NSAppearance(named: .darkAqua))
        let faint = Attribute(fg: .ansi256(code: 1), bg: .defaultColor, style: .dim)
        func foreground(link: Bool) -> CGColor? {
            (view.getAttributes(faint, withUrl: link)?[.foregroundColor] as? NSColor)?.cgColor
        }
        var previous: MetalFrameColors?
        var lightForeground: CGColor?
        aqua.performAsCurrentDrawingAppearance {
            previous = MetalFrameColors(view)
            lightForeground = foreground(link: false)
            #expect(foreground(link: true) == lightForeground)
        }
        let light = try #require(lightForeground)
        let before = try #require(previous)
        dark.performAsCurrentDrawingAppearance {
            let current = MetalFrameColors(view)
            current.invalidateAttributes(in: view, replacing: before)
            let plain = foreground(link: false)
            #expect(plain != nil && plain != light)
            #expect(foreground(link: true) == plain)
        }
    }

    @Test func doubleWidthRowsDoNotEnterTheTextReusePath() {
        let view = makeView()
        let terminal = view.getTerminal()
        terminal.feed(text: "abc")
        let line = terminal.buffer.lines[0]
        line.renderMode = .doubleWidth
        let info = view.buildAttributedString(row: 0, line: line, cols: terminal.cols)
        #expect(MetalTextRow(info, line: line, view: view) == nil)
    }

    private func makeView() -> TerminalView {
        let view = TerminalView(frame: NSRect(x: 0, y: 0, width: 480, height: 200))
        view.nativeForegroundColor = .white
        view.nativeBackgroundColor = .black
        return view
    }

    private func row(in view: TerminalView, _ index: Int) throws -> MetalTextRow {
        let terminal = view.getTerminal()
        let line = terminal.buffer.lines[index]
        let info = view.buildAttributedString(row: index, line: line, cols: terminal.cols)
        return try #require(MetalTextRow(info, line: line, view: view))
    }

    private func segment(
        _ text: String, font: NSFont, column: Int = 0, width: Int = 1, cells: Int = 1, mapping: [Int]? = nil
    ) -> ViewLineSegment {
        ViewLineSegment(
            column: column, columnWidth: width, characterCount: cells,
            attributedString: NSAttributedString(string: text, attributes: [.font: font]),
            utf16ToCellOrdinal: mapping ?? text.utf16.map { _ in 0 },
            utf16IsCellIdentity: text.utf16.count == 1
        )
    }

    private func resolved(_ segment: ViewLineSegment, in view: TerminalView) throws -> MetalTextRow {
        let info = ViewLineInfo(segments: [segment], images: nil, kittyPlaceholders: [],
                                blockElements: [], boxDrawings: [], powerlineGlyphs: [])
        return try #require(MetalTextRow(info, line: BufferLine(cols: 8), view: view))
    }

    private func glyph(for codeUnit: UniChar, in font: CTFont) throws -> CGGlyph {
        var character = codeUnit
        var glyph: CGGlyph = 0
        let present = CTFontGetGlyphsForCharacters(font, &character, &glyph, 1)
        try #require(present)
        return glyph
    }

    private func signature(offset: Int, view: TerminalView? = nil) -> CacheSignature {
        CacheSignature(
            scale: 2, cellWidth: 8, cellHeight: 16, viewWidth: 640, viewHeight: 320,
            yDisp: offset, rows: 20, cols: 80, fontName: "Menlo-Regular", fontSize: 13,
            isAltBuffer: false, kittyStamp: KittyCacheStamp(
                imagesCount: 0, placementsCount: 0, nextImageId: 1, nextPlacementId: 1
            ), bidiHostPolicy: .legacyLeftToRight, colors: MetalFrameColors(view ?? makeView())
        )
    }
}
#endif
