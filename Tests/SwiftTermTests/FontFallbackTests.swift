//
//  FontFallbackTests.swift
//  SwiftTermTests
//
//  Covers ordered user-configured fallback fonts (`fallbackFonts`) across
//  FontSet cascade construction, style derivation, zoom round-tripping,
//  cache invalidation, ImmutableFontReference, PlainTextFont, and
//  multi-scalar shaping.
//

import Foundation
import Testing
@testable import SwiftTerm

#if os(macOS)
import AppKit
import CoreText
#if canImport(MetalKit)
import Metal
#endif

private final class RecordingResizeDelegate: TerminalViewDelegate {
    var sizeChangedCount = 0

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        sizeChangedCount += 1
    }

    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func send(source: TerminalView, data: ArraySlice<UInt8>) {}
    func scrolled(source: TerminalView, position: Double) {}
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
    func bell(source: TerminalView) {}
    func clipboardCopy(source: TerminalView, content: Data) {}
    func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}

@Suite("FontFallbacks")
@MainActor
struct FontFallbackTests {

    private func makeView(frame: CGRect = CGRect(x: 0, y: 0, width: 600, height: 300),
                          font: NSFont? = nil,
                          cols: Int = 40,
                          rows: Int = 12) -> TerminalView {
        TerminalView(frame: frame, font: font,
                     options: TerminalOptions(cols: cols, rows: rows, scrollback: 50))
    }

    private func postScriptName(of font: CTFont) -> String {
        CTFontCopyPostScriptName(font) as String
    }

    private func cascadeDescriptors(of font: NSFont) -> [CTFontDescriptor] {
        let descriptor = CTFontCopyFontDescriptor(font as CTFont)
        guard let raw = CTFontDescriptorCopyAttribute(descriptor, kCTFontCascadeListAttribute) else {
            return []
        }
        return (raw as? [CTFontDescriptor]) ?? []
    }

    private func cascadePostScriptNames(of font: NSFont) -> [String] {
        cascadeDescriptors(of: font).compactMap { desc in
            if let name = CTFontDescriptorCopyAttribute(desc, kCTFontNameAttribute) as? String {
                return name
            }
            let resolved = CTFontCreateWithFontDescriptor(desc, 0, nil)
            return CTFontCopyPostScriptName(resolved) as String
        }
    }

    private func shapedRunFonts(for text: String, using font: NSFont) -> [CTFont] {
        let attr = NSAttributedString(string: text, attributes: [.font: font])
        let line = CTLineCreateWithAttributedString(attr)
        guard let runs = CTLineGetGlyphRuns(line) as? [CTRun] else { return [] }
        return runs.compactMap { run in
            let attrs = CTRunGetAttributes(run) as NSDictionary
            guard let value = attrs[kCTFontAttributeName as String] else { return nil }
            return (value as! CTFont)
        }
    }

    private func fontHasScalar(_ font: NSFont, _ scalar: Unicode.Scalar) -> Bool {
        GlyphFallbackResolver.fontHasGlyph(font, scalar: scalar)
    }

    // MARK: 1. Ordered fallback priority

    @Test func orderedFallbackPriorityAndReordering() throws {
        // Courier lacks CJK and Dingbats/Symbols; pick two built-in macOS fonts
        // where both cover a shared scalar G and only F2 covers H.
        let primary = try #require(NSFont(name: "Courier", size: 14))
        let f1 = try #require(
            NSFont(name: "Hiragino Sans", size: 12)
                ?? NSFont(name: "HiraginoSans-W3", size: 12)
                ?? NSFont(name: "PingFangSC-Regular", size: 12)
        )
        let f2 = try #require(
            NSFont(name: "Arial Unicode MS", size: 12)
                ?? NSFont(name: "STSongti-SC-Regular", size: 12)
                ?? NSFont(name: "PingFangSC-Regular", size: 12)
        )
        #expect(postScriptName(of: f1 as CTFont) != postScriptName(of: f2 as CTFont))

        // Shared glyph G: U+4E2D ('中') missing in Courier, present in both CJK fonts.
        let glyphG: Unicode.Scalar = "\u{4E2D}"
        try #require(!fontHasScalar(primary, glyphG))
        try #require(fontHasScalar(f1, glyphG))
        try #require(fontHasScalar(f2, glyphG))

        // Distinct glyph H: find a scalar missing in primary and f1, present in f2
        // (or use a third font F3 = Zapf Dingbats if f2 is pure CJK).
        let candidatesH: [Unicode.Scalar] = [
            "\u{0639}", // Arabic Ain
            "\u{05D0}", // Hebrew Alef
            "\u{0915}", // Devanagari Ka
            "\u{2702}", // Black Scissors
            "\u{2318}", // Place of Interest Sign
            "\u{0E01}", // Thai Ko Kai
        ]
        let f2ForH: NSFont
        let glyphH: Unicode.Scalar
        if let found = candidatesH.first(where: { !fontHasScalar(primary, $0) && !fontHasScalar(f1, $0) && fontHasScalar(f2, $0) }) {
            f2ForH = f2
            glyphH = found
        } else {
            let dingbats = try #require(NSFont(name: "Zapf Dingbats", size: 12) ?? NSFont(name: "Apple Symbols", size: 12))
            let found = try #require(candidatesH.first(where: { !fontHasScalar(primary, $0) && !fontHasScalar(f1, $0) && fontHasScalar(dingbats, $0) }))
            f2ForH = dingbats
            glyphH = found
        }

        // Test [f1, f2] (and f2ForH if distinct)
        let fallbacksForward = (f2ForH === f2) ? [f1, f2] : [f1, f2, f2ForH]
        let fontSetForward = TerminalView.FontSet(font: primary, fallbackFonts: fallbacksForward)

        let gRunForward = try #require(shapedRunFonts(for: String(glyphG), using: fontSetForward.normal).first)
        #expect(postScriptName(of: gRunForward) == postScriptName(of: f1 as CTFont))

        let hRunForward = try #require(shapedRunFonts(for: String(glyphH), using: fontSetForward.normal).first)
        #expect(postScriptName(of: hRunForward) == postScriptName(of: f2ForH as CTFont))

        // Swap F1 and F2 -> G must now resolve to F2
        let fontSetSwapped = TerminalView.FontSet(font: primary, fallbackFonts: [f2, f1])
        let gRunSwapped = try #require(shapedRunFonts(for: String(glyphG), using: fontSetSwapped.normal).first)
        #expect(postScriptName(of: gRunSwapped) == postScriptName(of: f2 as CTFont))
        #expect(fontSetForward.cascadeSignature != fontSetSwapped.cascadeSignature)
    }

    // MARK: 2. System default cascade still reachable

    @Test func systemDefaultCascadeRemainsReachable() throws {
        let primary = try #require(NSFont(name: "Menlo-Regular", size: 13))
        let latin1 = try #require(NSFont(name: "Helvetica", size: 13))
        let latin2 = try #require(NSFont(name: "Georgia", size: 13))
        let fontSet = TerminalView.FontSet(font: primary, fallbackFonts: [latin1, latin2])

        for sample in ["\u{4E2D}", "😀"] {
            let runs = shapedRunFonts(for: sample, using: fontSet.normal)
            #expect(!runs.isEmpty)
            for runFont in runs {
                let psName = postScriptName(of: runFont)
                #expect(!psName.localizedCaseInsensitiveContains("LastResort"))
            }
        }
    }

    // MARK: 3. Styled fallback propagation

    @Test func styledFallbackPropagationAndPrimaryPreference() throws {
        let primary = try #require(NSFont(name: "Courier", size: 14))
        // Georgia has distinct Bold, Italic, and BoldItalic faces and covers Greek/math glyphs Courier may lack,
        // while Apple Symbols is single-face (no bold/italic).
        let styledFallback = try #require(NSFont(name: "Georgia", size: 12))
        let singleFaceFallback = try #require(NSFont(name: "Apple Symbols", size: 12))

        let fontSet = TerminalView.FontSet(font: primary, fallbackFonts: [styledFallback, singleFaceFallback])

        let normalCascade = cascadePostScriptNames(of: fontSet.normal)
        let boldCascade = cascadePostScriptNames(of: fontSet.bold)
        let italicCascade = cascadePostScriptNames(of: fontSet.italic)
        let boldItalicCascade = cascadePostScriptNames(of: fontSet.boldItalic)

        let primaryRegularPS = postScriptName(of: fontSet.baseNormal as CTFont)
        let styledBoldPS = postScriptName(of: NSFontManager.shared.convert(styledFallback, toHaveTrait: [.boldFontMask]) as CTFont)
        let styledItalicPS = postScriptName(of: NSFontManager.shared.convert(styledFallback, toHaveTrait: [.italicFontMask]) as CTFont)
        let styledBoldItalicPS = postScriptName(of: NSFontManager.shared.convert(styledFallback, toHaveTrait: [.boldFontMask, .italicFontMask]) as CTFont)
        let styledRegularPS = postScriptName(of: styledFallback as CTFont)
        let singleFacePS = postScriptName(of: singleFaceFallback as CTFont)

        // All four faces carry cascade lists
        #expect(!normalCascade.isEmpty)
        #expect(!boldCascade.isEmpty)
        #expect(!italicCascade.isEmpty)
        #expect(!boldItalicCascade.isEmpty)

        // Primary regular precedes fallback fonts on bold/italic/boldItalic
        #expect(boldCascade.first == primaryRegularPS)
        #expect(italicCascade.first == primaryRegularPS)
        #expect(boldItalicCascade.contains(primaryRegularPS))
        let primaryIndexInBI = try #require(boldItalicCascade.firstIndex(of: primaryRegularPS))
        let styledIndexInBI = try #require(boldItalicCascade.firstIndex(of: styledBoldItalicPS))
        #expect(primaryIndexInBI < styledIndexInBI)

        // Bold prefers F1_bold then F1_normal, and deduplicates single-face F2
        let f1BoldIdx = try #require(boldCascade.firstIndex(of: styledBoldPS))
        let f1NormalInBoldIdx = try #require(boldCascade.firstIndex(of: styledRegularPS))
        #expect(f1BoldIdx < f1NormalInBoldIdx)
        #expect(boldCascade.filter { $0 == singleFacePS }.count == 1)

        // Italic prefers F1_italic then F1_normal
        let f1ItalicIdx = try #require(italicCascade.firstIndex(of: styledItalicPS))
        let f1NormalInItalicIdx = try #require(italicCascade.firstIndex(of: styledRegularPS))
        #expect(f1ItalicIdx < f1NormalInItalicIdx)
        #expect(italicCascade.filter { $0 == singleFacePS }.count == 1)

        // Shaping check: find a scalar missing in Courier (regular & bold) and present in Georgia Bold & Italic
        let styledBold = NSFontManager.shared.convert(styledFallback, toHaveTrait: [.boldFontMask])
        let styledItalic = NSFontManager.shared.convert(styledFallback, toHaveTrait: [.italicFontMask])
        let primaryBold = NSFontManager.shared.convert(primary, toHaveTrait: [.boldFontMask])
        let greekCandidates: [Unicode.Scalar] = ["\u{03A9}", "\u{03B1}", "\u{0416}", "\u{221E}", "\u{2248}"]
        let missingInPrimary = try #require(greekCandidates.first(where: {
            !fontHasScalar(fontSet.baseNormal, $0)
                && !fontHasScalar(primaryBold, $0)
                && fontHasScalar(styledBold, $0)
                && fontHasScalar(styledItalic, $0)
        }))
        let boldRun = try #require(shapedRunFonts(for: String(missingInPrimary), using: fontSet.bold).first)
        #expect(postScriptName(of: boldRun) == styledBoldPS)

        let italicRun = try #require(shapedRunFonts(for: String(missingInPrimary), using: fontSet.italic).first)
        #expect(postScriptName(of: italicRun) == styledItalicPS)
    }

    // MARK: 4. Zoom / font update preservation

    @Test func zoomAndFontUpdatesPreserveFallbackFontsAtNewSize() throws {
        let primary12 = try #require(NSFont(name: "Courier", size: 12))
        let cjk12 = try #require(
            NSFont(name: "Hiragino Sans", size: 12)
                ?? NSFont(name: "HiraginoSans-W3", size: 12)
                ?? NSFont(name: "PingFangSC-Regular", size: 12)
        )

        let view = makeView(font: primary12)
        view.fallbackFonts = [cjk12]

        // Getter stays clean (no leaked cascade list)
        #expect(cascadeDescriptors(of: view.font).isEmpty)
        #expect(view.font.pointSize == 12)
        let initialDescriptors = cascadeDescriptors(of: view.fontSet.normal)
        #expect(initialDescriptors.count == 1)

        // Round-trip zoom via view.font -> resize -> assign back
        let zoomed20 = NSFontManager.shared.convert(view.font, toSize: 20)
        view.font = zoomed20
        #expect(view.font.pointSize == 20)
        #expect(cascadeDescriptors(of: view.font).isEmpty)

        // Repeated zoom should not duplicate descriptors
        view.font = NSFontManager.shared.convert(view.font, toSize: 16)
        view.font = NSFontManager.shared.convert(view.font, toSize: 20)
        let zoomedDescriptors = cascadeDescriptors(of: view.fontSet.normal)
        #expect(zoomedDescriptors.count == 1)

        // Shaped fallback glyph must be at 20pt, not 12pt
        let runFont = try #require(shapedRunFonts(for: "\u{4E2D}", using: view.fontSet.normal).first)
        #expect(postScriptName(of: runFont) == postScriptName(of: cjk12 as CTFont))
        #expect(CTFontGetSize(runFont) == 20)

        // resetFontSize preserves fallbackFonts at default font size
        view.resetFontSize()
        #expect(view.fallbackFonts.count == 1)
        #expect(cascadeDescriptors(of: view.fontSet.normal).count == 1)
        let resetRunFont = try #require(shapedRunFonts(for: "\u{4E2D}", using: view.fontSet.normal).first)
        #expect(CTFontGetSize(resetRunFont) == TerminalView.FontSet.defaultFont.pointSize)
    }

    @Test func terminalRenderViewPreservesFallbackFontsAndDoesNotResize() throws {
        let primary = try #require(NSFont(name: "Courier", size: 13))
        let f1 = try #require(NSFont(name: "Helvetica", size: 12))
        let f2 = try #require(NSFont(name: "Georgia", size: 12))

        let renderView = TerminalRenderView(frame: CGRect(x: 0, y: 0, width: 400, height: 200), font: primary)
        let initialCellSize = renderView.cellSize
        let initialGrid = renderView.gridSize
        var gridChangeCount = 0
        renderView.onGridSizeChange = { _, _ in gridChangeCount += 1 }

        let initialFrameFonts = renderView.frameFonts()
        #expect(initialFrameFonts.cascadeSignature == 0)

        renderView.fallbackFonts = [f1, f2]
        #expect(renderView.cellSize == initialCellSize)
        #expect(renderView.gridSize == initialGrid)
        #expect(gridChangeCount == 0)

        let updatedFrameFonts = renderView.frameFonts()
        #expect(updatedFrameFonts.cascadeSignature != 0)
        #expect(cascadeDescriptors(of: updatedFrameFonts.normal).count == 2)

        renderView.fallbackFonts = [f2, f1]
        let reorderedFrameFonts = renderView.frameFonts()
        #expect(reorderedFrameFonts.cascadeSignature != updatedFrameFonts.cascadeSignature)

        // Updating font preserves fallbackFonts at new size
        renderView.font = NSFontManager.shared.convert(renderView.font, toSize: 18)
        #expect(renderView.font.pointSize == 18)
        #expect(cascadeDescriptors(of: renderView.font).isEmpty)
        #expect(cascadeDescriptors(of: renderView.fontSet.normal).count == 2)
    }

    // MARK: 5. Cache invalidation (no stale glyphs, no terminal resize)

    @Test func fallbackChangeInvalidatesCachesWithoutResizingTerminal() throws {
        let primary = try #require(NSFont(name: "Courier", size: 14))
        let f1 = try #require(NSFont(name: "Helvetica", size: 14))
        let f2 = try #require(NSFont(name: "Georgia", size: 14))

        let view = makeView(font: primary)
        let delegate = RecordingResizeDelegate()
        view.terminalDelegate = delegate
        // Feed BiDi Arabic text so SnapshotTextBuilder.fallbackFonts is populated
        view.feed(text: "\u{0645}\u{0631}\u{062D}\u{0628}\u{0627}\r\n")

        let initialCellDim = view.cellDimension!
        let initialGrid = view.withTerminal { ($0.cols, $0.rows) }

        // Warm caches with [f1, f2]
        view.fallbackFonts = [f1, f2]
        let state1 = FrameViewState(view: view)
#if DEBUG
        let rebuildsAfterFirst = view.frameCaptureCache.fontRebuildCount
#endif
        let snapshot1 = TerminalSnapshot()
        view.withTerminal { terminal in
            _ = snapshot1.refresh(terminal: terminal, viewState: state1,
                                  selection: SnapshotSelectionState(selection: view.selection),
                                  deferBidiTypesetting: false)
        }
        let context1 = SnapshotRenderContext(viewState: state1, snapshot: snapshot1)
        let row1 = try #require(snapshot1.rows.first)
        _ = view.textBuilder.buildAttributedString(row: row1, absoluteRow: snapshot1.firstRow, context: context1)
        #expect(view.textBuilder.fallbackFontCacheCount > 0)

        // Verify no resize happened
        #expect(view.cellDimension == initialCellDim)
        #expect(view.withTerminal { ($0.cols, $0.rows) } == initialGrid)
        #expect(delegate.sizeChangedCount == 0)

        // Reorder fallbackFonts -> [f2, f1] without changing view.font
        view.fallbackFonts = [f2, f1]
        #expect(view.cellDimension == initialCellDim)
        #expect(view.withTerminal { ($0.cols, $0.rows) } == initialGrid)
        #expect(delegate.sizeChangedCount == 0)

        // FrameCaptureCache must rebuild FrameFontSet
        let state2 = FrameViewState(view: view)
#if DEBUG
        #expect(view.frameCaptureCache.fontRebuildCount == rebuildsAfterFirst + 1)
#endif
        #expect(state2.fonts.cascadeSignature != state1.fonts.cascadeSignature)

        // SnapshotRenderContext.identity must change
        let snapshot2 = TerminalSnapshot()
        view.withTerminal { terminal in
            _ = snapshot2.refresh(terminal: terminal, viewState: state2,
                                  selection: SnapshotSelectionState(selection: view.selection),
                                  deferBidiTypesetting: false)
        }
        let context2 = SnapshotRenderContext(viewState: state2, snapshot: snapshot2)
        #expect(context2.identity != context1.identity)

        // SnapshotTextBuilder must clear its fallbackFonts cache on context identity change
        // Building an ASCII-only row triggers prepareAttributeCache without re-populating BiDi fallbackFonts.
        view.feed(text: "\u{1b}[2J\u{1b}[Hhello")
        let snapshot3 = TerminalSnapshot()
        view.withTerminal { terminal in
            _ = snapshot3.refresh(terminal: terminal, viewState: state2,
                                  selection: SnapshotSelectionState(selection: view.selection),
                                  deferBidiTypesetting: false)
        }
        let context3 = SnapshotRenderContext(viewState: state2, snapshot: snapshot3)
        let row3 = try #require(snapshot3.rows.first)
        _ = view.textBuilder.buildAttributedString(row: row3, absoluteRow: snapshot3.firstRow, context: context3)
        #expect(view.textBuilder.fallbackFontCacheCount == 0)
    }

#if canImport(MetalKit)
    @Test func metalCacheSignatureChangesWhenFallbackFontsChange() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { return }
        let primary = try #require(NSFont(name: "Menlo-Regular", size: 13))
        let f1 = try #require(NSFont(name: "Helvetica", size: 13))
        let f2 = try #require(NSFont(name: "Georgia", size: 13))

        let view = makeView(font: primary)
        view.feed(text: "hello \u{4E2D}")

        view.fallbackFonts = [f1, f2]
        let state1 = FrameViewState(view: view)
        let snapshot = TerminalSnapshot()
        view.withTerminal { terminal in
            _ = snapshot.refresh(terminal: terminal, viewState: state1,
                                  selection: SnapshotSelectionState(selection: view.selection),
                                  deferBidiTypesetting: false)
        }
        let context1 = SnapshotRenderContext(viewState: state1, snapshot: snapshot)

        view.fallbackFonts = [f2, f1]
        let state2 = FrameViewState(view: view)
        let context2 = SnapshotRenderContext(viewState: state2, snapshot: snapshot)

        // MetalTerminalRenderer builds CacheSignature with attributeContextIdentity: context.identity.
        #expect(context1.fonts.normal.fontName == context2.fonts.normal.fontName)
        #expect(context1.fonts.normal.pointSize == context2.fonts.normal.pointSize)
        #expect(context1.identity != context2.identity)
    }
#endif

    // MARK: 6. ImmutableFontReference round-trip

    @Test func immutableFontReferencePreservesCascadeList() throws {
        let primary = try #require(NSFont(name: "Courier", size: 14))
        let f1 = try #require(NSFont(name: "Helvetica", size: 14))
        let f2 = try #require(NSFont(name: "Georgia", size: 14))
        let fontSet = TerminalView.FontSet(font: primary, fallbackFonts: [f1, f2])

        let ref = ImmutableFontReference(fontSet.normal)
        let originalNames = cascadePostScriptNames(of: fontSet.normal)
        let copiedNames = cascadePostScriptNames(of: ref.value)
        #expect(originalNames.count == 2)
        #expect(copiedNames == originalNames)
    }

    // MARK: 7. PlainTextFont & isPrimaryFont / FrameFontSet.contains

    @Test func plainTextFontAndPrimaryFontMembershipWithFallbacks() throws {
        let primary = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        let cjk = try #require(
            NSFont(name: "Hiragino Sans", size: 13)
                ?? NSFont(name: "HiraginoSans-W3", size: 13)
                ?? NSFont(name: "PingFangSC-Regular", size: 13)
        )

        let view = makeView(font: primary)
        view.fallbackFonts = [cjk]

        // Qualifying monospace primary font still passes PlainTextFont.analyze
        let plainAnalysis = try #require(PlainTextFont.analyze(view.fontSet.normal as CTFont))
        #expect(CFEqual(plainAnalysis.shapedFont, view.fontSet.normal as CTFont))

        let frameFonts = FrameFontSet(view.fontSet)

        // ASCII run is shaped from primary font -> contains == true, isPrimaryFont == true
        let asciiRunFont = try #require(shapedRunFonts(for: "Hello 123", using: frameFonts.normal).first)
        #expect(frameFonts.contains(asciiRunFont))
        #expect(view.isPrimaryFont(asciiRunFont))

        // Fallback CJK run is shaped from fallback font -> contains == false, isPrimaryFont == false
        let fallbackRunFont = try #require(shapedRunFonts(for: "\u{4E2D}", using: frameFonts.normal).first)
        #expect(postScriptName(of: fallbackRunFont) == postScriptName(of: cjk as CTFont))
        #expect(!frameFonts.contains(fallbackRunFont))
        #expect(!view.isPrimaryFont(fallbackRunFont))

        // Re-feeding a cascaded system font into FontSet replaces rather than accumulates descriptors
        let rebuilt = TerminalView.FontSet(font: view.fontSet.normal, fallbackFonts: [cjk])
        #expect(cascadeDescriptors(of: rebuilt.normal).count == 1)
        #expect(PlainTextFont.analyze(rebuilt.normal as CTFont) != nil)
    }

    // MARK: 8. Multi-scalar clusters

    @Test func multiScalarClustersShapeCleanlyWithFallbackFonts() throws {
        let primary = try #require(NSFont(name: "Menlo-Regular", size: 13))
        let fallback = try #require(NSFont(name: "Helvetica", size: 13))

        let view = makeView(font: primary)
        view.fallbackFonts = [fallback]
        // Combining sequence + ZWJ emoji sequence
        view.feed(text: "e\u{0301} \u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}\u{200D}\u{1F466}")

        let state = FrameViewState(view: view)
        let snapshot = TerminalSnapshot()
        view.withTerminal { terminal in
            _ = snapshot.refresh(terminal: terminal, viewState: state,
                                  selection: SnapshotSelectionState(selection: view.selection),
                                  deferBidiTypesetting: false)
        }
        let context = SnapshotRenderContext(viewState: state, snapshot: snapshot)
        let row = try #require(snapshot.rows.first)
        let lineInfo = view.textBuilder.buildAttributedString(row: row, absoluteRow: snapshot.firstRow, context: context)
        #expect(!lineInfo.segments.isEmpty)

        for segment in lineInfo.segments {
            let line = CTLineCreateWithAttributedString(segment.attributedString)
            #expect(CTLineGetGlyphCount(line) > 0)
        }
    }

    // MARK: 9. Empty fallbackFonts preserves backwards compatibility & caller cascade lists

    @Test func emptyFallbackFontsLeavesBehaviorUnchangedAndRestoresCallerCascade() throws {
        let primary = try #require(NSFont(name: "Menlo-Regular", size: 13))
        let plainFontSet = TerminalView.FontSet(font: primary, fallbackFonts: [])
        #expect(plainFontSet.cascadeSignature == 0)
        #expect(plainFontSet.normal === primary)

        let customCascadeA = try #require(NSFont(name: "Georgia", size: 13))
        let customCascadeB = try #require(NSFont(name: "Helvetica", size: 13))
        let preCascadedA = CTFontCreateCopyWithAttributes(
            primary as CTFont, 0, nil,
            CTFontDescriptorCreateWithAttributes([
                kCTFontCascadeListAttribute: [CTFontCopyFontDescriptor(customCascadeA as CTFont)] as CFArray
            ] as CFDictionary)) as NSFont
        let preCascadedB = CTFontCreateCopyWithAttributes(
            primary as CTFont, 0, nil,
            CTFontDescriptorCreateWithAttributes([
                kCTFontCascadeListAttribute: [CTFontCopyFontDescriptor(customCascadeB as CTFont)] as CFArray
            ] as CFDictionary)) as NSFont

        // Setting a caller-cascaded font preserves the exact object and original cascade list
        let view = makeView(font: preCascadedA)
        #expect(view.font === preCascadedA)
        #expect(view.fontSet.normal === preCascadedA)
        #expect(cascadePostScriptNames(of: view.fontSet.normal) == [postScriptName(of: customCascadeA as CTFont)])
        #expect(view.fontSet.cascadeSignature != 0)

        // Applying fallbackFonts prepends the user fallbacks ahead of the
        // caller's cascade while keeping view.font intact; clearing
        // fallbackFonts restores the caller's exact font object and cascade.
        view.fallbackFonts = [customCascadeB]
        #expect(view.font === preCascadedA)
        #expect(cascadePostScriptNames(of: view.fontSet.normal) == [
            postScriptName(of: customCascadeB as CTFont),
            postScriptName(of: customCascadeA as CTFont),
        ])
        // Styled faces also keep the caller's cascade after user fallbacks.
        #expect(cascadePostScriptNames(of: view.fontSet.bold).last == postScriptName(of: customCascadeA as CTFont))

        view.fallbackFonts = []
        #expect(view.font === preCascadedA)
        #expect(view.fontSet.normal === preCascadedA)
        #expect(cascadePostScriptNames(of: view.fontSet.normal) == [postScriptName(of: customCascadeA as CTFont)])

        // Switching between two caller-supplied cascade lists on the same face changes
        // cascadeSignature and SnapshotRenderContext.identity even when fallbackFonts is empty.
        let stateA = FrameViewState(view: view)
        let snapshot = TerminalSnapshot()
        view.withTerminal { terminal in
            _ = snapshot.refresh(terminal: terminal, viewState: stateA,
                                 selection: SnapshotSelectionState(selection: view.selection),
                                 deferBidiTypesetting: false)
        }
        let contextA = SnapshotRenderContext(viewState: stateA, snapshot: snapshot)

        view.font = preCascadedB
        let stateB = FrameViewState(view: view)
        let contextB = SnapshotRenderContext(viewState: stateB, snapshot: snapshot)
        #expect(stateA.fonts.cascadeSignature != stateB.fonts.cascadeSignature)
        #expect(contextA.identity != contextB.identity)
    }

    // MARK: 10. Metal ShaperCache invalidates when cascade changes

#if canImport(MetalKit)
    @Test func metalShaperCacheDistinguishesCascadeChanges() throws {
        let primary = try #require(NSFont(name: "Courier", size: 14))
        let f1 = try #require(
            NSFont(name: "Hiragino Sans", size: 14)
                ?? NSFont(name: "HiraginoSans-W3", size: 14)
        )
        let f2 = try #require(
            NSFont(name: "PingFangSC-Regular", size: 14)
                ?? NSFont(name: "STSongti-SC-Regular", size: 14)
                ?? NSFont(name: "Arial Unicode MS", size: 14)
        )
        try #require(postScriptName(of: f1 as CTFont) != postScriptName(of: f2 as CTFont))
        try #require(!fontHasScalar(primary, "\u{4E2D}"))
        try #require(fontHasScalar(f1, "\u{4E2D}"))
        try #require(fontHasScalar(f2, "\u{4E2D}"))

        let set1 = TerminalView.FontSet(font: primary, fallbackFonts: [f1])
        let set2 = TerminalView.FontSet(font: primary, fallbackFonts: [f2])
        #expect(set1.cascadeSignature != set2.cascadeSignature)

        let shaper = MetalTerminalRenderer.ShaperCache(maxEntries: 64)
        let run1 = try #require(shaper.shape(text: "\u{4E2D}", font: set1.normal as CTFont,
                                             cascadeSignature: set1.cascadeSignature))
        let run2 = try #require(shaper.shape(text: "\u{4E2D}", font: set2.normal as CTFont,
                                             cascadeSignature: set2.cascadeSignature))
        let shapedFont1 = try #require(run1.glyphRuns.first?.font)
        let shapedFont2 = try #require(run2.glyphRuns.first?.font)
        #expect(postScriptName(of: shapedFont1) == postScriptName(of: f1 as CTFont))
        #expect(postScriptName(of: shapedFont2) == postScriptName(of: f2 as CTFont))

        shaper.removeAll()
        let runAfterClear = try #require(shaper.shape(text: "\u{4E2D}", font: set2.normal as CTFont,
                                                      cascadeSignature: set2.cascadeSignature))
        let shapedAfterClear = try #require(runAfterClear.glyphRuns.first?.font)
        #expect(postScriptName(of: shapedAfterClear) == postScriptName(of: f2 as CTFont))
    }
#endif

    // MARK: 11. Variable font instances use full descriptor for signature & dedup

    @Test func variableFontInstancesDifferInSignatureAndAreNotDeduplicated() throws {
        // Locate a system variable font (e.g. Skia or system UI font).
        let candidateFonts: [NSFont] = [
            NSFont(name: "Skia", size: 14),
            NSFont.systemFont(ofSize: 14),
            NSFont.monospacedSystemFont(ofSize: 14, weight: .regular),
        ].compactMap { $0 }

        var variableBase: CTFont?
        var axisTag: CFNumber?
        var minValue: Double = 0
        var maxValue: Double = 0
        for candidate in candidateFonts {
            let ct = candidate as CTFont
            guard let axes = CTFontCopyVariationAxes(ct) as? [[CFString: Any]] else { continue }
            for axis in axes {
                if let tag = axis[kCTFontVariationAxisIdentifierKey] as? NSNumber,
                   let lo = axis[kCTFontVariationAxisMinimumValueKey] as? NSNumber,
                   let hi = axis[kCTFontVariationAxisMaximumValueKey] as? NSNumber,
                   hi.doubleValue > lo.doubleValue {
                    variableBase = ct
                    axisTag = tag as CFNumber
                    minValue = lo.doubleValue
                    maxValue = hi.doubleValue
                    break
                }
            }
            if variableBase != nil { break }
        }

        let base = try #require(variableBase)
        let tag = try #require(axisTag)
        let valueA = minValue + (maxValue - minValue) * 0.37
        let valueB = minValue + (maxValue - minValue) * 0.63
        let instanceA = CTFontCreateCopyWithAttributes(
            base, 0, nil,
            CTFontDescriptorCreateWithAttributes([
                kCTFontVariationAttribute: [tag: NSNumber(value: valueA)] as CFDictionary
            ] as CFDictionary)) as NSFont
        let instanceB = CTFontCreateCopyWithAttributes(
            base, 0, nil,
            CTFontDescriptorCreateWithAttributes([
                kCTFontVariationAttribute: [tag: NSNumber(value: valueB)] as CFDictionary
            ] as CFDictionary)) as NSFont

        let primary = try #require(NSFont(name: "Courier", size: 14))
        let setA = TerminalView.FontSet(font: primary, fallbackFonts: [instanceA])
        let setB = TerminalView.FontSet(font: primary, fallbackFonts: [instanceB])
        #expect(setA.cascadeSignature != setB.cascadeSignature)

        let setBoth = TerminalView.FontSet(font: primary, fallbackFonts: [instanceA, instanceB])
        #expect(cascadeDescriptors(of: setBoth.normal).count == 2)

        // Two instances with the exact same PostScript name differing only in
        // descriptor attributes (feature settings) must also produce distinct
        // signatures and not be deduplicated away. Test both an OpenType font
        // (HelveticaNeue) and an AAT font (Menlo-Regular) whose descriptor
        // attributes dictionary omits feature settings.
        for featureFontName in ["HelveticaNeue", "Menlo-Regular"] {
            let featureFont = try #require(NSFont(name: featureFontName, size: 14))
            let featOff = CTFontCreateCopyWithAttributes(
                featureFont as CTFont, 0, nil,
                CTFontDescriptorCreateWithAttributes([
                    kCTFontFeatureSettingsAttribute as String: [
                        [kCTFontOpenTypeFeatureTag as String: "liga", kCTFontOpenTypeFeatureValue as String: 0]
                    ]
                ] as CFDictionary)) as NSFont
            let featOn = CTFontCreateCopyWithAttributes(
                featureFont as CTFont, 0, nil,
                CTFontDescriptorCreateWithAttributes([
                    kCTFontFeatureSettingsAttribute as String: [
                        [kCTFontOpenTypeFeatureTag as String: "liga", kCTFontOpenTypeFeatureValue as String: 1]
                    ]
                ] as CFDictionary)) as NSFont
            #expect(postScriptName(of: featOff as CTFont) == postScriptName(of: featOn as CTFont))

            let featSetOff = TerminalView.FontSet(font: primary, fallbackFonts: [featOff])
            let featSetOn = TerminalView.FontSet(font: primary, fallbackFonts: [featOn])
            #expect(featSetOff.cascadeSignature != featSetOn.cascadeSignature)

            let featSetBoth = TerminalView.FontSet(font: primary, fallbackFonts: [featOff, featOn])
            #expect(cascadeDescriptors(of: featSetBoth.normal).count == 2)
        }
    }

    // MARK: 12. Unregistered in-memory font is not substituted when stripping cascade

    @Test func unregisteredInMemoryFontPreservesFaceWhenStrippingCascade() throws {
        // Load a real single-face TTF/OTF font file's bytes into an unregistered CGFont -> CTFont.
        let candidates = ["Georgia", "Arial", "Verdana", "Times New Roman", "Courier New", "Andale Mono", "Apple Symbols"]
        var loadedCGFont: CGFont?
        for name in candidates {
            guard let candidate = NSFont(name: name, size: 14),
                  let fontURL = CTFontDescriptorCopyAttribute(CTFontCopyFontDescriptor(candidate as CTFont), kCTFontURLAttribute) as? URL,
                  let fontData = try? Data(contentsOf: fontURL),
                  let provider = CGDataProvider(data: fontData as CFData),
                  let cgFont = CGFont(provider) else {
                continue
            }
            loadedCGFont = cgFont
            break
        }
        let cgFont = try #require(loadedCGFont)
        let unregistered = CTFontCreateWithGraphicsFont(cgFont, 14, nil, nil)
        let expectedPS = postScriptName(of: unregistered)

        let priorFallback = try #require(
            [NSFont(name: "Courier", size: 14), NSFont(name: "Apple Symbols", size: 14)]
                .compactMap { $0 }
                .first { postScriptName(of: $0 as CTFont) != expectedPS }
        )
        let newFallback = try #require(NSFont(name: "Helvetica", size: 14))
        let withPriorCascade = CTFontCreateCopyWithAttributes(
            unregistered, 0, nil,
            CTFontDescriptorCreateWithAttributes([
                kCTFontCascadeListAttribute: [CTFontCopyFontDescriptor(priorFallback as CTFont)] as CFArray
            ] as CFDictionary)) as NSFont

        let fontSet = TerminalView.FontSet(font: withPriorCascade, fallbackFonts: [newFallback])
        #expect(postScriptName(of: fontSet.normal as CTFont) == expectedPS)
        #expect(cascadePostScriptNames(of: fontSet.normal) == [
            postScriptName(of: newFallback as CTFont),
            postScriptName(of: priorFallback as CTFont),
        ])
    }

    // MARK: 13. Styled run resolving to primary regular face is still primary

    @Test func styledRunResolvedToPrimaryRegularFaceIsRecognizedAsPrimary() throws {
        let primary = try #require(NSFont(name: "Courier", size: 14))
        let fallback = try #require(NSFont(name: "Georgia", size: 14))
        let view = makeView(font: primary)
        view.fallbackFonts = [fallback]

        let frameFonts = FrameFontSet(view.fontSet)
        // Shape a glyph directly with the un-cascaded primary regular face (the exact
        // font CoreText returns when bold/italic cascades to primaryNormal).
        let primaryRegularRun = try #require(shapedRunFonts(for: "A", using: primary).first)
        #expect(frameFonts.contains(primaryRegularRun))
        #expect(view.isPrimaryFont(primaryRegularRun))

        // Also verify with a caller-cascaded primary font whose cascade was stripped
        let priorCascade = CTFontCreateCopyWithAttributes(
            primary as CTFont, 0, nil,
            CTFontDescriptorCreateWithAttributes([
                kCTFontCascadeListAttribute: [CTFontCopyFontDescriptor(fallback as CTFont)] as CFArray
            ] as CFDictionary)) as NSFont
        view.font = priorCascade
        let frameFontsAfterStrip = FrameFontSet(view.fontSet)
        #expect(frameFontsAfterStrip.contains(primaryRegularRun))
        #expect(view.isPrimaryFont(primaryRegularRun))

        // Meanwhile a real fallback run is still reported as non-primary
        let cjk = try #require(
            NSFont(name: "Hiragino Sans", size: 14)
                ?? NSFont(name: "HiraginoSans-W3", size: 14)
                ?? NSFont(name: "PingFangSC-Regular", size: 14)
        )
        view.fallbackFonts = [cjk]
        let frameFontsCJK = FrameFontSet(view.fontSet)
        let fallbackRun = try #require(shapedRunFonts(for: "\u{4E2D}", using: frameFontsCJK.bold).first)
        #expect(!frameFontsCJK.contains(fallbackRun))
        #expect(!view.isPrimaryFont(fallbackRun))
    }

    // MARK: 14. Caller cascade list combines after fallbackFonts on all styles

    @Test func callerCascadeListAppendsAfterFallbackFontsAcrossAllStyles() throws {
        let primary = try #require(NSFont(name: "Courier", size: 14))
        let userFallback = try #require(NSFont(name: "Georgia", size: 14))
        let callerCjk = try #require(
            NSFont(name: "Hiragino Sans", size: 14)
                ?? NSFont(name: "HiraginoSans-W3", size: 14)
                ?? NSFont(name: "PingFangSC-Regular", size: 14)
        )
        let callerSymbols = try #require(NSFont(name: "Apple Symbols", size: 14))

        let userPS = postScriptName(of: userFallback as CTFont)
        let callerCjkPS = postScriptName(of: callerCjk as CTFont)
        let callerSymbolsPS = postScriptName(of: callerSymbols as CTFont)

        let callerCascadedPrimary = CTFontCreateCopyWithAttributes(
            primary as CTFont, 0, nil,
            CTFontDescriptorCreateWithAttributes([
                kCTFontCascadeListAttribute: [
                    CTFontCopyFontDescriptor(callerCjk as CTFont),
                    CTFontCopyFontDescriptor(callerSymbols as CTFont),
                ] as CFArray
            ] as CFDictionary)) as NSFont

        let view = makeView(font: callerCascadedPrimary)
        view.fallbackFonts = [userFallback]

        // Normal: user fallback first, then caller's cascade in original order.
        #expect(cascadePostScriptNames(of: view.fontSet.normal) == [
            userPS,
            callerCjkPS,
            callerSymbolsPS,
        ])

        // Bold, italic, and boldItalic all inherit the caller cascade after
        // the user fallback entries.
        for styledFace in [view.fontSet.bold, view.fontSet.italic, view.fontSet.boldItalic] {
            let names = cascadePostScriptNames(of: styledFace)
            let userIdx = try #require(names.firstIndex(of: userPS))
            let callerCjkIdx = try #require(names.firstIndex(of: callerCjkPS))
            let callerSymbolsIdx = try #require(names.firstIndex(of: callerSymbolsPS))
            #expect(userIdx < callerCjkIdx)
            #expect(callerCjkIdx < callerSymbolsIdx)
            #expect(names.suffix(2) == [callerCjkPS, callerSymbolsPS])
        }

        // Actual CoreText shaping: CJK glyph absent in Courier & Georgia resolves
        // to the caller's cascade font (`callerCjk`) rather than being dropped.
        try #require(!fontHasScalar(primary, "\u{4E2D}"))
        try #require(!fontHasScalar(userFallback, "\u{4E2D}"))
        try #require(fontHasScalar(callerCjk, "\u{4E2D}"))
        let shapedCjk = try #require(shapedRunFonts(for: "\u{4E2D}", using: view.fontSet.normal).first)
        #expect(postScriptName(of: shapedCjk) == callerCjkPS)
        let shapedBoldCjk = try #require(shapedRunFonts(for: "\u{4E2D}", using: view.fontSet.bold).first)
        #expect(postScriptName(of: shapedBoldCjk) == callerCjkPS)

        // Overlap between fallbackFonts and caller cascade promotes the user
        // fallback ahead of the rest of the caller cascade without duplicating it.
        view.fallbackFonts = [callerSymbols]
        #expect(cascadePostScriptNames(of: view.fontSet.normal) == [
            callerSymbolsPS,
            callerCjkPS,
        ])
    }
}
#endif
