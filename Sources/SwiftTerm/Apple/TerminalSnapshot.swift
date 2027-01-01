//
//  TerminalSnapshot.swift
//  SwiftTerm
//
//  Immutable renderer input copied while Terminal.terminalLock is held.
//

#if !SWIFTTERM_EMBEDDED
#if os(macOS) || os(iOS) || os(visionOS) || os(macCatalyst)
import Foundation
import CoreGraphics

final class SnapshotImage: TerminalImage {
    let cgImage: CGImage?
    let externalImage: TTImage?
    /// Display size on screen, in points.
    let size: CGSize
    var col: Int

    var pixelWidth: Int { cgImage?.width ?? max(1, Int(size.width.rounded(.up))) }
    var pixelHeight: Int { cgImage?.height ?? max(1, Int(size.height.rounded(.up))) }

    init (_ source: TerminalView.AppleImage) {
        cgImage = source.image
        externalImage = nil
        size = source.size
        col = source.col
    }

    init (external source: TerminalExternalImage) {
        externalImage = source.image
        cgImage = source.cgImage
        size = source.size
        col = source.column
    }

    func hasSameValue (as other: SnapshotImage) -> Bool {
        guard size == other.size, col == other.col else { return false }
        if externalImage != nil || other.externalImage != nil {
            return externalImage === other.externalImage
        }
        return cgImage === other.cgImage
    }
}

struct SnapshotStyle {
    var selectionActive: Bool
    var selectionStart: Position
    var selectionEnd: Position
    var selectionIsBlock: Bool = false
    var selectionExclusiveEnd: Bool = false
    var linkHighlightRange: [Terminal.LinkMatch.RowRange]?
    var linkHighlightMode: LinkHighlightMode
    var commandActive: Bool
    var textBlinkVisible: Bool
    var enableOsc8Hyperlinks: Bool = true
    var underlineDetectedLinks: Bool = false

    static let empty = SnapshotStyle(selectionActive: false,
                                     selectionStart: Position(col: 0, row: 0),
                                     selectionEnd: Position(col: 0, row: 0),
                                     linkHighlightRange: nil,
                                     linkHighlightMode: .hover,
                                     commandActive: false,
                                     textBlinkVisible: true)

    func hasSameValue (as other: SnapshotStyle) -> Bool {
        selectionActive == other.selectionActive &&
            selectionStart == other.selectionStart && selectionEnd == other.selectionEnd &&
            selectionIsBlock == other.selectionIsBlock &&
            selectionExclusiveEnd == other.selectionExclusiveEnd &&
            linkHighlightRange == other.linkHighlightRange &&
            linkHighlightMode.tag == other.linkHighlightMode.tag &&
            commandActive == other.commandActive && textBlinkVisible == other.textBlinkVisible &&
            enableOsc8Hyperlinks == other.enableOsc8Hyperlinks &&
            underlineDetectedLinks == other.underlineDetectedLinks
    }
}

/// The selection values captured while `TerminalLock` is held.
///
/// `SelectionService` is mutable terminal state. It must not be read while the
/// main actor captures view geometry because the parser can adjust it at the
/// same time. The render owner creates this value inside its terminal-lock
/// transaction and gives only the value to the snapshot.
struct SnapshotSelectionState: Equatable, Sendable {
    let active: Bool
    let start: Position
    let end: Position
    let isBlock: Bool
    let exclusiveEnd: Bool

    static let empty = SnapshotSelectionState(
        active: false,
        start: Position(col: 0, row: 0),
        end: Position(col: 0, row: 0),
        isBlock: false,
        exclusiveEnd: false)

    init (selection: SelectionService?) {
        selection?.terminal.terminalLock.preconditionLocked()
        active = selection?.active == true
        start = selection?.start ?? Position(col: 0, row: 0)
        end = selection?.end ?? Position(col: 0, row: 0)
        isBlock = selection?.isBlock == true
        exclusiveEnd = selection?.usesExclusiveEnd == true
    }

    private init (active: Bool, start: Position, end: Position, isBlock: Bool, exclusiveEnd: Bool) {
        self.active = active
        self.start = start
        self.end = end
        self.isBlock = isBlock
        self.exclusiveEnd = exclusiveEnd
    }
}

private extension LinkHighlightMode {
    var tag: Int {
        switch self {
        case .hover: return 0
        case .hoverWithModifier: return 1
        case .always: return 2
        case .alwaysWithModifier: return 3
        }
    }
}

struct SnapshotKitty {
    var renderSnapshot = KittyGraphicsRenderSnapshot(
        storageGeneration: 0,
        imagesById: [:],
        placements: [])
}

struct CaretRenderData {
    let code: Int32
    let width: Int8
    let cellAttribute: Attribute
    let character: Character
    let attributes: [NSAttributedString.Key: Any]
    let cursorColor: TTColor
    let textColor: TTColor
    let textBlinkVisible: Bool
    let customBlockGlyphs: Bool
    let normalFont: TTFont
}

struct SnapshotCursor {
    var absoluteRow: Int
    var screenRow: Int
    var logicalCol: Int
    var visualCol: Int
    var columnWidth: Int
    var renderMode: BufferLine.RenderLineMode
    var hidden: Bool
    var renderData: CaretRenderData

    var character: Character { renderData.character }
}

final class TerminalSnapshot {
    enum RefreshResult: Equatable {
        case refreshed
        case frozen
    }

    final class Row {
        let line: BufferLine
        /// Retains only the source's immutable identity token. This prevents
        /// ABA address reuse without carrying the mutable terminal line into
        /// the render owner.
        private var sourceIdentityToken: BufferLine.RenderIdentity?
        var sourceIdentity: ObjectIdentifier? {
            sourceIdentityToken.map { ObjectIdentifier($0) }
        }
        var sourceGeneration: UInt64
        var bidiParagraphRevision: Int
        var bidiLayout: BidiRowLayout?
        var resolvedCharacters: [Int: Character]
        var resolvedText: [Int: String]
        var images: [SnapshotImage]
        var revision: UInt64

        init (source: BufferLine, borrowing: Bool = false,
              snapshotArena: CellArena? = nil) {
            if borrowing {
                line = source
            } else {
                let arena = snapshotArena ?? source.cellArena.snapshotCopy()
                line = BufferLine(cols: source.count, arena: arena)
            }
            sourceIdentityToken = nil
            sourceGeneration = UInt64.max
            bidiParagraphRevision = Int.min
            bidiLayout = nil
            resolvedCharacters = [:]
            resolvedText = [:]
            images = []
            revision = 0
        }

        func recordSource(_ source: BufferLine) {
            sourceIdentityToken = source.renderIdentity
            sourceGeneration = source.generation
        }

        func character (at column: Int, cell: PackedCellView) -> Character {
            let code = cell.code
            if code == 0 {
                return " "
            }
            if let resolved = resolvedCharacters[column] {
                return resolved
            }
            guard let scalar = UnicodeScalar(UInt32(bitPattern: code)) else {
                return "\u{fffd}"
            }
            return Character(scalar)
        }

        func text(at column: Int, cell: PackedCellView) -> String {
            if cell.code == 0 {
                return " "
            }
            if let resolved = resolvedText[column] {
                return resolved
            }
            return String(character(at: column, cell: cell))
        }
    }

    private(set) var rows: [Row] = []
    private var rowPool: [Row] = []
    /// Bidi paragraphs gathered during `refresh` whose typesetting has not run
    /// yet. Completed by `completePendingBidi()` after the terminal lock is
    /// released — the CoreText work is about 70 % of a refresh on RTL-bearing
    /// paragraphs and needs no terminal state. See Docs/ninth-batch.md.
    private var pendingBidi: [(rowIndex: Int, absoluteRow: Int,
                               deferred: TerminalBidi.DeferredParagraph)] = []

    /// A private decoder copy for packed snapshot cells. It is replaced only
    /// while `refresh` owns the snapshot and the terminal lock is held.
    private var cellArenaSnapshot: CellArena?

    private struct NativeColorCache {
        let appearance: FrameAppearance
        let ansiColors: [Color]
        let nativeColors: SnapshotNativeColors
    }
    private var nativeColorCache: NativeColorCache?

#if DEBUG
    private(set) var nativeColorRebuildCount = 0
#endif

    /// Materializes platform colors once for each appearance or palette.
    /// This method is called only while the render owner has exclusive access
    /// to this snapshot.
    func nativeColors (for appearance: FrameAppearance) -> SnapshotNativeColors {
        if let nativeColorCache,
           nativeColorCache.appearance == appearance,
           nativeColorCache.ansiColors == ansiColors {
            return nativeColorCache.nativeColors
        }

        let result = SnapshotNativeColors(
            effectiveForegroundColor: appearance.effectiveForegroundColor.nativeColor,
            effectiveBackgroundColor: appearance.effectiveBackgroundColor.nativeColor,
            selectedTextBackgroundColor: appearance.selectedTextBackgroundColor.nativeColor,
            selectedTextForegroundColor: appearance.selectedTextForegroundColor.nativeColor,
            caretColor: appearance.caretColor.nativeColor,
            caretTextColor: appearance.caretTextColor.nativeColor,
            linkColor: appearance.linkColor?.nativeColor,
            linkUnderlineColor: appearance.linkUnderlineColor?.nativeColor,
            ansiColors: ansiColors.map(TTColor.make(color:)),
            searchMatchBackgroundColor: appearance.searchMatchBackgroundColor?.nativeColor,
            searchMatchForegroundColor: appearance.searchMatchForegroundColor?.nativeColor)
        nativeColorCache = NativeColorCache(
            appearance: appearance, ansiColors: ansiColors, nativeColors: result)
#if DEBUG
        nativeColorRebuildCount += 1
#endif
        return result
    }

    /// Finishes the bidi paragraphs gathered by the last `refresh`.
    ///
    /// Must be called after the terminal lock is released and before the frame
    /// is drawn. Touches no terminal state: the paragraph cells were captured
    /// under the lock and each row's own copy is in `Row.line`.
    func completePendingBidi () {
        guard !pendingBidi.isEmpty else { return }
        TerminalBidi.finish(pendingBidi.map { $0.deferred })
        for entry in pendingBidi {
            guard entry.rowIndex < rows.count else { continue }
            let destination = rows[entry.rowIndex]
            let layout = TerminalBidi.rowLayout(entry.deferred, row: entry.absoluteRow)
            destination.bidiLayout = layout
        }
        // The cursor's visual column is the one thing `refresh` derives from a
        // row layout while still holding the lock. Correct it here if the
        // cursor's row was one of the deferred ones.
        if var moved = cursor,
           pendingBidi.contains(where: { $0.absoluteRow == moved.absoluteRow }) {
            if let layout = row(atAbsolute: moved.absoluteRow)?.bidiLayout,
               moved.logicalCol < layout.logicalToVisualCol.count {
                moved.visualCol = layout.logicalToVisualCol[moved.logicalCol]
            } else {
                moved.visualCol = moved.logicalCol
            }
            cursor = moved
        }
        pendingBidi.removeAll(keepingCapacity: true)
    }

    /// Computes the match columns of the visible rows.
    ///
    /// The search runs only when its inputs changed: the pattern, the first
    /// row, the size, or the content of a visible row. Output that changes no
    /// visible row starts no search. The exception is a logical line that
    /// continues out of the visible rows (`lineCrossesEdge`): its hidden rows
    /// can change a visible match, so the search generation is then an input
    /// too. The rows whose ranges changed go in `searchMatchChangedRows` and
    /// get a new revision. With `search` nil or no pattern, this is one test.
    ///
    /// A search that goes past its time limit shows no highlights, and the
    /// next search waits for `searchRetryWait`. `searchRetryDelay` makes
    /// the view ask for a frame at that time, so the highlights come back
    /// also on a screen with no new output. The wait starts at
    /// `searchRetryInterval` and doubles after each late search for the same
    /// pattern, to a maximum of `searchRetryMaximum`: a pattern that is
    /// always slow then wakes an idle terminal much less often. A search
    /// that is in time, or a different pattern, sets the wait back; a
    /// different pattern is also searched at once.
    private func refreshSearchMatches (search: SearchService?, visibleCount: Int,
                                       contentChanged: Bool, lineCrossesEdge: Bool) {
        searchMatchChangedRows = nil
        guard let search, let pattern = search.activePattern else {
            resetSearchRetry()
            guard searchMatchKey != nil else { return }
            searchMatchKey = nil
            applySearchMatchRows([])
            return
        }
        if let late = lateSearchPattern, late.term != pattern.term || late.options != pattern.options {
            resetSearchRetry()
        }
        let key = SearchMatchKey(firstRow: firstRow, cols: cols, rowCount: visibleCount,
                                 term: pattern.term, options: pattern.options,
                                 hiddenRowsGeneration: lineCrossesEdge ? search.generation : nil)
        guard key != searchMatchKey || contentChanged else { return }
        searchMatchKey = key
        let now = DispatchTime.now().uptimeNanoseconds
        if now < searchRetryTime {
            // The last search was too slow. Until the time to try again,
            // show no highlights; the nil key starts a search at that time.
            searchMatchKey = nil
            applySearchMatchRows([])
            return
        }
        if let found = search.visibleMatches(term: pattern.term, options: pattern.options,
                                             firstRow: firstRow, rowCount: visibleCount) {
            resetSearchRetry()
            applySearchMatchRows(found)
        } else {
            searchMatchKey = nil
            lateSearchPattern = pattern
            searchRetryTime = now &+ searchRetryWait
            searchRetryDelay = searchRetryWait
            searchRetryWait = min(searchRetryWait &* 2, Self.searchRetryMaximum)
            applySearchMatchRows([])
        }
    }

    /// Sets the retry wait back to its first value and permits a search now.
    private func resetSearchRetry () {
        lateSearchPattern = nil
        searchRetryTime = 0
        searchRetryWait = Self.searchRetryInterval
    }

    private func applySearchMatchRows (_ newRows: [[Range<Int>]]) {
        let oldRows = searchMatchRows
        searchMatchRows = newRows
        for index in rows.indices {
            let old = index < oldRows.count ? oldRows[index] : []
            let new = index < newRows.count ? newRows[index] : []
            if old != new {
                rows[index].revision &+= 1
                searchMatchChangedRows = (searchMatchChangedRows?.lowerBound ?? index)...index
            }
        }
    }

    /// Computes the columns of the detected URLs of the visible rows, for
    /// `underlineDetectedLinks`.
    ///
    /// The search works on logical lines, because a URL can continue on the
    /// next row. The result for a line is kept while the line has the same
    /// rows with the same contents and the terminal has the same width, so
    /// only a line with a changed row is searched again. A change of one row
    /// can thus change the ranges of the other rows of its line: these rows
    /// go in `detectedLinkChangedRows` and get a new revision. When the
    /// highlight mode does not show detected links, this is one test.
    private func refreshDetectedLinks (terminal: Terminal, buffer: Buffer, visibleCount: Int) {
        detectedLinkChangedRows = nil
#if DEBUG
        detectedLinkLinesSearched = 0
#endif
        let active: Bool
        switch style.linkHighlightMode {
        case .always:
            active = style.underlineDetectedLinks
        case .alwaysWithModifier:
            active = style.underlineDetectedLinks && style.commandActive
        case .hover, .hoverWithModifier:
            active = false
        }
        guard active else {
            guard !detectedLinkLines.isEmpty || !detectedLinkRows.isEmpty else { return }
            detectedLinkLines.removeAll()
            applyDetectedLinkRows([])
            return
        }

        var newLines: [ObjectIdentifier: DetectedLinkLine] = [:]
        var newRows = [[Range<Int>]](repeating: [], count: visibleCount)
        var row = firstRow
        while row < firstRow + visibleCount {
            guard let lineRows = terminal.implicitURLLineRows(containing: row, in: buffer) else {
                // A line this long has no underlined URLs. Pass over its
                // visible rows with one test for each, not one scan for each.
                repeat {
                    row += 1
                } while row < firstRow + visibleCount && terminal.implicitLinkLineContinues(after: row - 1, in: buffer)
                continue
            }
            let identity = ObjectIdentifier(buffer.lines[lineRows.lowerBound].renderIdentity)
            let line: DetectedLinkLine
            if let known = detectedLinkLines[identity], known.matches(lineRows, in: buffer, cols: cols) {
                line = known
            } else {
                line = DetectedLinkLine(
                    rows: lineRows.map { (buffer.lines[$0].renderIdentity, buffer.lines[$0].generation) },
                    cols: cols,
                    ranges: terminal.implicitURLRowRanges(inLogicalLine: lineRows, in: buffer).map {
                        .init(row: $0.row - lineRows.lowerBound, range: $0.range)
                    })
#if DEBUG
                detectedLinkLinesSearched += 1
#endif
            }
            for item in line.ranges {
                let index = lineRows.lowerBound + item.row - firstRow
                if index >= 0 && index < visibleCount {
                    newRows[index].append(item.range)
                }
            }
            newLines[identity] = line
            row = lineRows.upperBound + 1
        }
        detectedLinkLines = newLines
        applyDetectedLinkRows(newRows)
    }

    private func applyDetectedLinkRows (_ newRows: [[Range<Int>]]) {
        let oldRows = detectedLinkRows
        detectedLinkRows = newRows
        for index in rows.indices {
            let old = index < oldRows.count ? oldRows[index] : []
            let new = index < newRows.count ? newRows[index] : []
            if old != new {
                rows[index].revision &+= 1
                detectedLinkChangedRows = (detectedLinkChangedRows?.lowerBound ?? index)...index
            }
        }
    }

    private var previousStyle: SnapshotStyle?
    private var previousAnsiColors: [Color] = []
    private var previousBidiHostPolicy: BidiHostPolicy?
    private var previousBidiFont: ObjectIdentifier?
    private var previousFontCascadeSignature: UInt64 = 0

    /// What the stored search match rows were computed from.
    private struct SearchMatchKey: Equatable {
        let firstRow: Int
        let cols: Int
        let rowCount: Int
        let term: String
        let options: SearchOptions
        /// `SearchService.generation`, or nil when the matches depend only
        /// on the visible rows.
        let hiddenRowsGeneration: Int?
    }
    private var searchMatchKey: SearchMatchKey?

    /// The detected URLs of one logical line, and what they were computed
    /// from: the rows of the line, the content generation of each row, and
    /// the width of the terminal.
    private struct DetectedLinkLine {
        /// The identity tokens are retained to prevent ABA address reuse.
        let rows: [(identity: BufferLine.RenderIdentity, generation: UInt64)]
        let cols: Int
        /// The rows count from the first row of the line: the number of a
        /// row in the buffer changes when the scrollback drops lines.
        let ranges: [Terminal.LinkMatch.RowRange]

        func matches (_ lineRows: ClosedRange<Int>, in buffer: Buffer, cols: Int) -> Bool {
            guard self.cols == cols, rows.count == lineRows.count else { return false }
            for (offset, row) in rows.enumerated() {
                let source = buffer.lines[lineRows.lowerBound + offset]
                if row.identity !== source.renderIdentity || row.generation != source.generation {
                    return false
                }
            }
            return true
        }
    }
    /// The lines of the last refresh, by the identity of their first row.
    private var detectedLinkLines: [ObjectIdentifier: DetectedLinkLine] = [:]
    /// After a search that used too much time, no search starts before this
    /// time (uptime nanoseconds). This keeps a slow pattern from using the
    /// full time limit, with the terminal lock held, on each frame.
    /// Not private: a test sets it to 0 to go past the wait.
    var searchRetryTime: UInt64 = 0
    /// The wait after the first late search, and the maximum wait.
    static let searchRetryInterval: UInt64 = 500_000_000
    static let searchRetryMaximum: UInt64 = 3_000_000_000
    /// The wait that the next late search gives.
    private var searchRetryWait: UInt64 = TerminalSnapshot.searchRetryInterval
    /// The pattern of the last late search, nil after a search in time.
    private var lateSearchPattern: (term: String, options: SearchOptions)?
    /// Not nil when a search was too slow: the view must ask for a frame
    /// after this time (nanoseconds). Without that frame, an idle screen
    /// keeps its highlights off. The value stays until a frame takes it,
    /// because not all callers of `refresh` can send it to the view.
    private var searchRetryDelay: UInt64?

    func takeSearchRetryDelay () -> UInt64? {
        defer { searchRetryDelay = nil }
        return searchRetryDelay
    }

    var firstRow = 0
    var yDisp = 0
    var yBase = 0
    var x = 0
    var y = 0
    var cols = 0
    var rowCount = 0
    var linesCount = 0
    var linesTop = 0
    var totalLinesTrimmed = 0
    var hasAnyImages = false
    var isAltBuffer = false
    var cursorHidden = false
    var cursorStyle: CursorStyle = .blinkBlock
    var maximumBidiParagraphRows = 1
    var cursor: SnapshotCursor?
    var style: SnapshotStyle = .empty
    var kitty = SnapshotKitty()
    var ansiColors: [Color] = []
    var cgRegion: CGRect?
    var rangeChanged: (start: Int, end: Int)?
    /// The columns of the search matches, by screen row from `firstRow`, for
    /// "highlight all matches". Empty when the option is off or there is no
    /// pattern. This is the one copy; the render context reads it from here.
    private(set) var searchMatchRows: [[Range<Int>]] = []
    /// The screen rows whose search match columns changed in the last
    /// refresh, or nil. Core Graphics draws these rows again.
    private(set) var searchMatchChangedRows: ClosedRange<Int>?
    /// The columns of the detected URLs, by screen row from `firstRow`, for
    /// `underlineDetectedLinks`. Empty when the highlight mode does not show
    /// them.
    private(set) var detectedLinkRows: [[Range<Int>]] = []
    /// The screen rows whose detected URL columns changed in the last
    /// refresh, or nil. Core Graphics draws these rows again.
    private(set) var detectedLinkChangedRows: ClosedRange<Int>?
    /// The screen rows whose search match or detected URL columns changed in
    /// the last refresh, or nil.
    var highlightChangedRows: ClosedRange<Int>? {
        guard let search = searchMatchChangedRows else { return detectedLinkChangedRows }
        guard let links = detectedLinkChangedRows else { return search }
        return min(search.lowerBound, links.lowerBound)...max(search.upperBound, links.upperBound)
    }
    /// True when view-dependent appearance changed without a cell-content
    /// change. Core Graphics uses this to invalidate the visible surface.
    private(set) var appearanceChanged = false
    /// The context that goes with this snapshot's contents, built by `refresh`
    /// from the view state it was handed. Nil until the first refresh.
    private(set) var renderContext: SnapshotRenderContext?

#if DEBUG
    private(set) var rowsCopied = 0
    private(set) var rowsSkipped = 0
    /// The logical lines that the last refresh searched for URLs.
    private(set) var detectedLinkLinesSearched = 0
#endif

    func row (atAbsolute absoluteRow: Int) -> Row? {
        let index = absoluteRow - firstRow
        guard index >= 0, index < rows.count else { return nil }
        return rows[index]
    }

    @discardableResult
    /// - Parameter deferBidiTypesetting: when true, the CoreText half of the
    ///   bidi paragraph layout is left for `completePendingBidi()`. Only pass
    ///   true from a caller that releases the terminal lock and calls it before
    ///   the frame is drawn; everyone else gets the fully resolved snapshot.
    /// - Parameter search: the source of the "highlight all matches" ranges.
    ///   It is read only when `viewState.highlightsAllSearchMatches` is true.
    func refresh (terminal: Terminal, viewState: FrameViewState,
                  selection: SnapshotSelectionState,
                  search: SearchService? = nil,
                  deferBidiTypesetting: Bool = false) -> RefreshResult {
        terminal.terminalLock.preconditionLocked()
        guard !terminal.synchronizedOutputActive else {
            return .frozen
        }

        // This interval is the target of io-gaps.md G2: everything it covers
        // runs with the terminal lock held, and the plan moves the derived
        // work (bidi, kitty virtual map, cursor presentation) out of it. The
        // signpost is what proves that landed.
        let refreshInterval = Profiling.begin(.frameRefresh)
        defer { refreshInterval.end("rows=%d", rows.count) }

        // A frame that was frozen or abandoned must not leave work that would
        // be applied to different rows next time.
        pendingBidi.removeAll(keepingCapacity: true)

#if DEBUG
        rowsCopied = 0
        rowsSkipped = 0
#endif

        let buffer = terminal.displayBuffer
        let sourceArena = buffer.cellArena
        if cellArenaSnapshot?.synchronizeSnapshotPrefix(from: sourceArena) != true {
            cellArenaSnapshot = sourceArena.snapshotCopy()
        }
        let snapshotArena = cellArenaSnapshot!
        let linkHighlightRange: [Terminal.LinkMatch.RowRange]?
        if terminal.enableOsc8Hyperlinks {
            linkHighlightRange = viewState.linkHighlightRange
        } else if let first = viewState.linkHighlightRange?.first,
                  !first.range.isEmpty,
                  first.row >= 0, first.row < buffer.lines.count,
                  first.range.lowerBound >= 0,
                  first.range.lowerBound < min(terminal.cols, buffer.lines[first.row].count) {
            // A host can change the terminal option without the view setter.
            // Check the old range again to keep only an implicit link.
            linkHighlightRange = terminal.linkMatch(
                at: .buffer(Position(col: first.range.lowerBound, row: first.row)),
                mode: .explicitAndImplicit)?.rowRanges
        } else {
            linkHighlightRange = nil
        }
        let newStyle = SnapshotStyle(
            selectionActive: selection.active,
            selectionStart: selection.start,
            selectionEnd: selection.end,
            selectionIsBlock: selection.isBlock,
            selectionExclusiveEnd: selection.exclusiveEnd,
            linkHighlightRange: linkHighlightRange,
            linkHighlightMode: viewState.linkHighlightMode,
            commandActive: viewState.commandActive,
            textBlinkVisible: viewState.textBlinkVisible,
            enableOsc8Hyperlinks: terminal.enableOsc8Hyperlinks,
            underlineDetectedLinks: viewState.underlineDetectedLinks)
        let styleChanged = previousStyle?.hasSameValue(as: newStyle) != true ||
            previousAnsiColors != terminal.ansiColors
        appearanceChanged = styleChanged
        let bidiFont = ObjectIdentifier(viewState.fonts.normal)
        let bidiInputsChanged = previousBidiHostPolicy != viewState.bidiHostPolicy ||
            previousBidiFont != bidiFont ||
            previousFontCascadeSignature != viewState.fonts.cascadeSignature

        firstRow = buffer.yDisp
        yDisp = buffer.yDisp
        yBase = buffer.yBase
        x = buffer.x
        y = buffer.y
        cols = buffer.cols
        rowCount = buffer.rows
        linesCount = buffer.lines.count
        linesTop = buffer.linesTop
        totalLinesTrimmed = buffer.totalLinesTrimmed
        hasAnyImages = buffer.hasAnyImages
        isAltBuffer = terminal.isCurrentBufferAlternate
        cursorHidden = terminal.cursorHidden
        cursorStyle = terminal.options.cursorStyle
        maximumBidiParagraphRows = terminal.options.maximumBidiParagraphRows
        style = newStyle
        ansiColors = terminal.ansiColors
        var anyContentChanged = false

        let visibleCount = max(0, min(buffer.rows, buffer.lines.count - firstRow))
        while rows.count > visibleCount {
            rowPool.append(rows.removeLast())
        }
        while rows.count < visibleCount {
            let source = buffer.lines[firstRow + rows.count]
            rows.append(rowPool.popLast() ?? Row(source: source,
                                                  snapshotArena: snapshotArena))
        }

        for index in 0..<visibleCount {
            let absoluteRow = firstRow + index
            let source = buffer.lines[absoluteRow]
            let destination = rows[index]
            let contentChanged = destination.sourceIdentity !=
                ObjectIdentifier(source.renderIdentity) ||
                destination.sourceGeneration != source.generation
            let bidiRevision = TerminalBidi.layoutRevision(
                row: absoluteRow, buffer: buffer,
                maximumRows: maximumBidiParagraphRows)
            let bidiChanged = contentChanged || bidiInputsChanged ||
                destination.bidiParagraphRevision != bidiRevision

            if contentChanged {
                anyContentChanged = true
                destination.line.copyForSnapshot(from: source, arena: snapshotArena)
                destination.recordSource(source)
                destination.resolvedCharacters.removeAll(keepingCapacity: true)
                destination.resolvedText.removeAll(keepingCapacity: true)
                var col = 0
                let limit = min(cols, source.count)
                while col < limit {
                    let cell = source.packedView(at: col)
                    if !cell.isSimpleRune {
                        let text = cell.getText()
                        destination.resolvedCharacters[col] = text.first
                        destination.resolvedText[col] = text
                    }
                    col += max(1, Int(cell.width))
                }
#if DEBUG
                rowsCopied += 1
#endif
            } else {
#if DEBUG
                rowsSkipped += 1
#endif
            }

            if bidiChanged {
                destination.bidiParagraphRevision = bidiRevision
                // Rows of one paragraph share a job. Without this the cell
                // extraction — O(paragraph) — would run once per visible row
                // instead of once per paragraph, which is what the old code
                // got for free by seeding the paragraph cache on the first row.
                let shared = pendingBidi.first {
                    $0.deferred.firstRow <= absoluteRow &&
                    absoluteRow <= $0.deferred.lastRow
                }?.deferred
                if let shared {
                    pendingBidi.append((rowIndex: index, absoluteRow: absoluteRow,
                                        deferred: shared))
                } else {
                    switch TerminalBidi.collectLayout(
                        row: absoluteRow, buffer: buffer, cols: cols,
                        terminal: terminal, font: viewState.fonts.normal,
                        hostPolicy: viewState.bidiHostPolicy) {
                    case .resolved(let layout):
                        destination.bidiLayout = layout
                    case .pending(let deferred):
                        // Finished in `completePendingBidi()` once the lock is
                        // released. `destination.line` already holds this
                        // frame's copy, so the follow-up needs no live state.
                        pendingBidi.append((rowIndex: index, absoluteRow: absoluteRow,
                                            deferred: deferred))
                    }
                }
            }

            let newImages = (source.images ?? []).compactMap { image in
                (image as? TerminalView.AppleImage).map(SnapshotImage.init)
            }
            let imagesChanged = newImages.count != destination.images.count ||
                zip(newImages, destination.images).contains { !$0.hasSameValue(as: $1) }
            if imagesChanged {
                destination.images = newImages
            }
            if contentChanged || bidiChanged || styleChanged || imagesChanged {
                destination.revision &+= 1
            }
        }

        // A logical line that continues above or below the visible rows
        // makes the matches depend on rows that this snapshot does not copy.
        let lineCrossesEdge = visibleCount > 0 &&
            (buffer.lines[firstRow].isWrapped ||
             (firstRow + visibleCount < buffer.lines.count &&
              buffer.lines[firstRow + visibleCount].isWrapped))
        refreshSearchMatches(search: viewState.highlightsAllSearchMatches ? search : nil,
                             visibleCount: visibleCount, contentChanged: anyContentChanged,
                             lineCrossesEdge: lineCrossesEdge)
        refreshDetectedLinks(terminal: terminal, buffer: buffer, visibleCount: visibleCount)

        kitty = SnapshotKitty(renderSnapshot: terminal.kittyGraphicsRenderSnapshot())

        // Built here rather than by the caller: the caret's attributes need it,
        // and everything it reads — style, palette, cols — is final by this
        // point. One context per refresh, reused by whoever draws the frame.
        let context = SnapshotRenderContext(viewState: viewState, snapshot: self)
        renderContext = context

        let absoluteCursorRow = buffer.yBase + buffer.y
        if absoluteCursorRow >= 0, absoluteCursorRow < buffer.lines.count,
           buffer.lines[absoluteCursorRow].count > 0 {
            let cursorLine = buffer.lines[absoluteCursorRow]
            let cursorCol = max(0, min(buffer.x, cursorLine.count - 1))
            let cell = cursorLine.packedView(at: cursorCol)
            let character = cell.code == 0 ? " " : cell.getCharacter()
            let cursorColor = context.caretColor
            let textColor = context.caretTextColor
            var attributes = attributedValue(for: cell.attribute,
                                             usingFg: cursorColor,
                                             andBg: textColor,
                                             context: context)
            // Same host glyph fallback the row builder applies, so the caret
            // draws the icon the cell under it shows. One cell per refresh, so
            // the uncached resolver is fine here.
            let caretStyleFont = (attributes[.font] as? TTFont) ?? context.fonts.normal
            if let fallback = GlyphFallbackResolver.selection(for: character,
                                                              styleFont: caretStyleFont,
                                                              context: context) {
                attributes[.font] = fallback.font
                attributes[SwiftTermGlyphPolicyKey] = fallback.policy
            }
            var visualCol = cursorCol
            if let layout = row(atAbsolute: absoluteCursorRow)?.bidiLayout,
               cursorCol < layout.logicalToVisualCol.count {
                visualCol = layout.logicalToVisualCol[cursorCol]
            }
            cursor = SnapshotCursor(
                absoluteRow: absoluteCursorRow,
                screenRow: absoluteCursorRow - buffer.yDisp,
                logicalCol: cursorCol,
                visualCol: visualCol,
                columnWidth: max(1, Int(cell.width)),
                renderMode: cursorLine.renderMode,
                hidden: terminal.cursorHidden,
                renderData: CaretRenderData(code: cell.code,
                                            width: cell.width,
                                            cellAttribute: cell.attribute,
                                            character: character,
                                            attributes: attributes,
                                            cursorColor: cursorColor,
                                            textColor: textColor,
                                            textBlinkVisible: newStyle.textBlinkVisible,
                                            customBlockGlyphs: viewState.customBlockGlyphs,
                                            normalFont: viewState.fonts.normal))
        } else {
            cursor = nil
        }

        if !deferBidiTypesetting {
            completePendingBidi()
        }

        previousStyle = newStyle
        previousAnsiColors = terminal.ansiColors
        previousBidiHostPolicy = viewState.bidiHostPolicy
        previousBidiFont = bidiFont
        previousFontCascadeSignature = viewState.fonts.cascadeSignature
        return .refreshed
    }
}

// MARK: - External sources

extension TerminalSnapshot {
    /// Refreshes the snapshot from a frame that does not come from a local
    /// `Terminal` (see `TerminalRenderView`).
    ///
    /// The rows are copied exactly as `refresh(terminal:)` copies them, and
    /// bidi layout uses the same paragraph code, so the renderers draw them
    /// the same way. Bidi typesetting runs here, synchronously: an external
    /// frame has no terminal lock to release first.
    ///
    /// - Parameters:
    ///   - line: returns the line for a line number, or nil to draw a blank row.
    ///   - blank: an empty line from `store`, used for missing rows.
    ///
    /// `line` may build lines on demand (and so intern new styles): every line
    /// is looked up before the snapshot copies the store's tables. That
    /// includes the lines of each visible row's soft-wrapped paragraph that
    /// lie outside the visible rows.
    @discardableResult
    func refresh (external frame: TerminalExternalFrame, store: TerminalRowStore,
                  line lookup: (Int) -> BufferLine?, blank: BufferLine,
                  viewState: FrameViewState) -> RefreshResult {
        pendingBidi.removeAll(keepingCapacity: true)
        let sourceArena = store.arena
        let columns = max(1, frame.columns)
        let rowTotal = max(0, frame.rows)
        let maximumParagraphRows = max(1, frame.maximumBidiParagraphRows)
        let respectBidi = viewState.bidiHostPolicy == .respectTerminal

        // Look up every line before the arena copy is synchronized: a source
        // may build lines lazily, and building interns new styles.
        var known: [Int: BufferLine] = [:]
        func lookUp (_ lineNumber: Int) -> BufferLine? {
            if let line = known[lineNumber] { return line }
            guard let line = lookup(lineNumber), line.cellArena === sourceArena else { return nil }
            known[lineNumber] = line
            return line
        }
        let sources = (0..<rowTotal).map { lookUp(frame.topLine + $0) ?? blank }
        if respectBidi && rowTotal > 0 {
            // The paragraph above the first row, while rows continue it.
            var lineNumber = frame.topLine
            var steps = 0
            while steps < maximumParagraphRows, let line = known[lineNumber], line.isWrapped,
                  lookUp(lineNumber - 1) != nil {
                lineNumber -= 1
                steps += 1
            }
            // The rows below the last row that continue its paragraph.
            lineNumber = frame.topLine + rowTotal - 1
            steps = 0
            while steps < maximumParagraphRows, let next = lookUp(lineNumber + 1), next.isWrapped {
                lineNumber += 1
                steps += 1
            }
        }
        let paragraphLines = LookupBidiLines(identity: ObjectIdentifier(sourceArena), lines: known)
        let screenRow = frame.cursorLine - frame.topLine
        let cursorSource = screenRow >= 0 && screenRow < rowTotal ? sources[screenRow] : nil

        if cellArenaSnapshot?.synchronizeSnapshotPrefix(from: sourceArena) != true {
            cellArenaSnapshot = sourceArena.snapshotCopy()
        }
        let snapshotArena = cellArenaSnapshot!
        let origin = Position(col: 0, row: 0)
        let newStyle = SnapshotStyle(
            selectionActive: frame.selection != nil,
            selectionStart: frame.selection?.start ?? origin,
            selectionEnd: frame.selection?.end ?? origin,
            linkHighlightRange: viewState.linkHighlightRange,
            linkHighlightMode: viewState.linkHighlightMode,
            commandActive: viewState.commandActive,
            textBlinkVisible: viewState.textBlinkVisible)
        let styleChanged = previousStyle?.hasSameValue(as: newStyle) != true ||
            previousAnsiColors != frame.palette
        appearanceChanged = styleChanged
        let bidiFont = ObjectIdentifier(viewState.fonts.normal)
        let bidiInputsChanged = previousBidiHostPolicy != viewState.bidiHostPolicy ||
            previousBidiFont != bidiFont ||
            previousFontCascadeSignature != viewState.fonts.cascadeSignature || maximumBidiParagraphRows != maximumParagraphRows

        firstRow = frame.topLine
        yDisp = frame.topLine
        yBase = frame.topLine
        x = frame.cursorColumn
        y = frame.cursorLine - frame.topLine
        cols = columns
        rowCount = rowTotal
        linesCount = frame.topLine + rowTotal
        linesTop = 0
        totalLinesTrimmed = 0
        hasAnyImages = !frame.images.isEmpty || frame.kitty?.placements.isEmpty == false
        isAltBuffer = frame.isAlternateBuffer
        cursorHidden = !frame.cursorVisible
        cursorStyle = frame.cursorStyle
        maximumBidiParagraphRows = maximumParagraphRows
        style = newStyle
        ansiColors = frame.palette

        while rows.count > rowTotal {
            rowPool.append(rows.removeLast())
        }
        while rows.count < rowTotal {
            rows.append(rowPool.popLast() ?? Row(source: blank, snapshotArena: snapshotArena))
        }

        for index in 0..<rowTotal {
            let lineNumber = frame.topLine + index
            let source = sources[index]
            let destination = rows[index]
            let contentChanged = destination.sourceIdentity !=
                ObjectIdentifier(source.renderIdentity) ||
                destination.sourceGeneration != source.generation
            if contentChanged {
                destination.line.copyForSnapshot(from: source, arena: snapshotArena)
                destination.recordSource(source)
                destination.resolvedCharacters.removeAll(keepingCapacity: true)
                destination.resolvedText.removeAll(keepingCapacity: true)
                var col = 0
                let limit = min(columns, source.count)
                while col < limit {
                    let cell = source.packedView(at: col)
                    if !cell.isSimpleRune {
                        let text = cell.getText()
                        destination.resolvedCharacters[col] = text.first
                        destination.resolvedText[col] = text
                    }
                    col += max(1, Int(cell.width))
                }
            }

            // Bidi, as in `refresh(terminal:)`. A missing row has no layout.
            let bidiRevision = respectBidi && known[lineNumber] != nil
                ? TerminalBidi.layoutRevision(row: lineNumber, lines: paragraphLines,
                                              maximumRows: maximumParagraphRows)
                : Int.min
            let bidiChanged = contentChanged || bidiInputsChanged ||
                destination.bidiParagraphRevision != bidiRevision
            if bidiChanged {
                destination.bidiParagraphRevision = bidiRevision
                destination.bidiLayout = nil
                if respectBidi && known[lineNumber] != nil {
                    let shared = pendingBidi.first {
                        $0.deferred.firstRow <= lineNumber && lineNumber <= $0.deferred.lastRow
                    }?.deferred
                    if let shared {
                        pendingBidi.append((rowIndex: index, absoluteRow: lineNumber, deferred: shared))
                    } else {
                        switch TerminalBidi.collectLayout(
                            row: lineNumber, lines: paragraphLines, cols: columns,
                            maximumRows: maximumParagraphRows, font: viewState.fonts.normal,
                            hostPolicy: viewState.bidiHostPolicy) {
                        case .resolved(let layout):
                            destination.bidiLayout = layout
                        case .pending(let deferred):
                            pendingBidi.append((rowIndex: index, absoluteRow: lineNumber,
                                                deferred: deferred))
                        }
                    }
                }
            }

            let newImages = (frame.images[lineNumber] ?? []).map(SnapshotImage.init(external:))
            let imagesChanged = newImages.count != destination.images.count ||
                zip(newImages, destination.images).contains { !$0.hasSameValue(as: $1) }
            if imagesChanged {
                // Keep the old objects otherwise: renderers cache by identity.
                destination.images = newImages
            }
            if contentChanged || styleChanged || bidiChanged || imagesChanged {
                destination.revision &+= 1
            }
        }
        // There is no lock to release: finish the paragraphs now.
        if !pendingBidi.isEmpty {
            TerminalBidi.finish(pendingBidi.map { $0.deferred })
            for entry in pendingBidi where entry.rowIndex < rows.count {
                rows[entry.rowIndex].bidiLayout = TerminalBidi.rowLayout(entry.deferred,
                                                                         row: entry.absoluteRow)
            }
            pendingBidi.removeAll(keepingCapacity: true)
        }

        kitty = frame.kitty.map { SnapshotKitty(renderSnapshot: $0) } ?? SnapshotKitty()
        let context = SnapshotRenderContext(viewState: viewState, snapshot: self)
        renderContext = context

        if let cursorLine = cursorSource {
            let cursorCol = max(0, min(frame.cursorColumn, cursorLine.count - 1))
            let cell = cursorLine.packedView(at: cursorCol)
            let character = cell.code == 0 ? " " : cell.getCharacter()
            let cursorColor = context.caretColor
            let textColor = context.caretTextColor
            var attributes = attributedValue(for: cell.attribute,
                                             usingFg: cursorColor,
                                             andBg: textColor,
                                             context: context)
            let caretStyleFont = (attributes[.font] as? TTFont) ?? context.fonts.normal
            if let fallback = GlyphFallbackResolver.selection(for: character,
                                                              styleFont: caretStyleFont,
                                                              context: context) {
                attributes[.font] = fallback.font
                attributes[SwiftTermGlyphPolicyKey] = fallback.policy
            }
            var visualCol = cursorCol
            if let layout = row(atAbsolute: frame.cursorLine)?.bidiLayout,
               cursorCol < layout.logicalToVisualCol.count {
                visualCol = layout.logicalToVisualCol[cursorCol]
            }
            cursor = SnapshotCursor(
                absoluteRow: frame.cursorLine,
                screenRow: screenRow,
                logicalCol: cursorCol,
                visualCol: visualCol,
                columnWidth: max(1, Int(cell.width)),
                renderMode: cursorLine.renderMode,
                hidden: !frame.cursorVisible,
                renderData: CaretRenderData(code: cell.code,
                                            width: cell.width,
                                            cellAttribute: cell.attribute,
                                            character: character,
                                            attributes: attributes,
                                            cursorColor: cursorColor,
                                            textColor: textColor,
                                            textBlinkVisible: newStyle.textBlinkVisible,
                                            customBlockGlyphs: viewState.customBlockGlyphs,
                                            normalFont: viewState.fonts.normal))
        } else {
            cursor = nil
        }

        previousStyle = newStyle
        previousAnsiColors = frame.palette
        previousBidiHostPolicy = viewState.bidiHostPolicy
        previousBidiFont = bidiFont
        previousFontCascadeSignature = viewState.fonts.cascadeSignature
        return .refreshed
    }
}
#endif

#endif // !SWIFTTERM_EMBEDDED
