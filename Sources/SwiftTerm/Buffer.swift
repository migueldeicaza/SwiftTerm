//
//  Buffer.swift
//  SwiftTerm
//
//  Created by Miguel de Icaza on 3/26/19.
//  Copyright © 2019 Miguel de Icaza. All rights reserved.
//

#if !SWIFTTERM_EMBEDDED
import Foundation
#endif

/**
 * The buffer represents the contents shown to the user.
 *
 * The buffer object contains both the lines that are shwon the user (including the scorllback) as well
 * as attributes like the cursor (x, y) position, the defined scroll region, the tab stops, the left and right margins and the scrolling delta.
 *
 * Some of the saved state information is also tracked here.
 */
/// A one-field box that lets other objects reach a ``Buffer`` without forming a
/// `weak` reference to it.
///
/// `weak` is what moves an object onto the Swift runtime's side-table refcount
/// path, and that transition is one-way: from then on every retain and release
/// of the buffer costs roughly 9x what an inline refcount does. `Buffer` is
/// retained and released continuously by the parse loop, so the tax is paid in
/// the hottest place we have. Routing the back-references through a box keeps
/// the buffer itself on the fast path — nothing points at it weakly, and the
/// box, which is what the weak-style lifetime question is really about, is
/// never touched in a hot path.
///
/// Both the buffer and its lines hold the box strongly. ``Buffer/deinit``
/// clears ``buffer``, so a reader that outlives the buffer sees nil rather than
/// a dangling pointer.
final class BufferRef {
#if SWIFTTERM_EMBEDDED
    var buffer: Buffer?
#else
    unowned(unsafe) var buffer: Buffer?
#endif
    init (_ buffer: Buffer) { self.buffer = buffer }
}

public final class Buffer {
    private let _lines: CircularBufferLineList
    /// Identifier space shared by every packed cell in this buffer.
    private(set) var cellArena: CellArena

    func collectStyleIdentifiers(into identifiers: inout Set<UInt16>) {
        for index in 0..<_lines.count {
            _lines[index].collectStyleIdentifiers(into: &identifiers)
        }
    }

    func adoptArena(_ arena: CellArena) {
        _lines.discardUnusedLines()
        cellArena = arena
        for index in 0..<_lines.count {
            _lines[index].adoptArena(arena)
        }
    }

    /// The box handed to lines and to the line list so they can reach back here.
    /// Implicitly unwrapped because it can only be built once `self` exists.
    private(set) var selfRef: BufferRef! = nil
    var xDisp, _yDisp, xBase: Int
    private var _x, _y, _yBase: Int
    private var _linesWithImagesCount: Int = 0
    
    // this keeps incrementing even as we run out of space in _lines and trim out
    // old lines.
    var linesTop: Int

    /// Monotonic count of lines that have been trimmed off the top of the
    /// scrollback since this buffer was created or reset. Increments by one
    /// each time output pushes a line out of a full scrollback buffer
    /// (`Terminal.scroll`); resets to zero on hard reset (RIS) and buffer
    /// (re)construction. Embedders can use this to anchor a scrolled-up
    /// viewport by absolute buffer line rather than pixel offset: at the
    /// scrollback cap the content height stays constant while rows shift,
    /// so a pixel-based anchor drifts by one row per trimmed line.
    public var totalLinesTrimmed: Int { linesTop }


    /// This is the index into the `lines` array that corresponds to the top row of displayed
    /// content in the terminal when the scroll is zero.   So the terminal contents that the application
    /// has access to are `lines [yBase..(yBase+rows)]`
    var yBase: Int {
        get { _yBase }
        set {
            if newValue > _lines.count {
//                #if DEBUG
//                abort ()
//                #else
//                return
//                #endif
            }
            _yBase = newValue
        }
    }
    /// This property tracks the first row in the `lines` array that will be displayed as the top row
    /// when scrolling takes place, this variable is updated to move the window of visible content
    public var yDisp: Int {
        get { return _yDisp }
        set {
            if _yDisp < 0 {
                #if DEBUG
                fatalError("yDisp must not be negative")
                #else
                return
                #endif
            }
            _yDisp = newValue
        }
    }
    /**
     * The cursor column, 0-based. It is always a valid column: `0 ..< cols`.
     *
     * After a write to the last column of the line (or of the right margin),
     * the cursor stays on that column and the next printed character wraps
     * first. That state is not visible in `x`; the terminal keeps it in an
     * internal pending-wrap flag, as xterm (`do_wrap`) does.
     *
     * Setting `x` moves the cursor, and a cursor move cancels a pending wrap.
     */
    public var x: Int {
        get { return _x }
        set(newValue) {
            if newValue < 0 {
                #if DEBUG
                fatalError("x must not be negative")
                #else
                return
                #endif
            }
            #if DEBUG
            if newValue >= _cols {
                fatalError("x must be less than cols")
            }
            #endif
            _x = newValue
            pendingWrap = false
        }
    }
    
    /**
     * This is the cursor row 0-based. Setting it moves the cursor, and a
     * cursor move cancels a pending wrap (see ``x``).
     */
    public var y: Int {
        get { return _y }
        set(newValue) {
            if newValue < 0 {
                #if DEBUG
                fatalError("y must not be negative")
                #else
                return
                #endif
            }
            _y = newValue
            pendingWrap = false
        }
    }

    /// The cursor column with a pending wrap counted as one more column: the
    /// number of cells before the cursor on its row. Code that measures text
    /// up to the cursor uses it; code that addresses a cell uses ``x``.
    var columnsBeforeCursor: Int { pendingWrap ? _x + 1 : _x }
    
    private var _scrollBottom: Int
    /**
     * This sets the bottom of the scrolling region in the buffer when Origin Mode is turned on
     */
    public var scrollBottom: Int {
        get { _scrollBottom }
        set {
            if newValue < 0 {
                #if DEBUG
                fatalError("scrollBottom must not be negative")
                #else
                return
                #endif
            }
            _scrollBottom = newValue
        }
    }
    
    var _scrollTop: Int

    /**
     * This sets the top scrolling region in the buffer when Origin Mode is turned on
     */
    public var scrollTop: Int {
        set(newValue) {
            if newValue >= 0 {
                _scrollTop = newValue
            }
        }
        get {
            return _scrollTop
        }
    }
    var tabStops: [Bool]
    
    /**
     * This records the saved X position
     */
    public var savedX: Int
    
    /**
     * This records the saved Y position
     */
    public var savedY: Int

    /// Saved state for the origin mode
    var savedOriginMode: Bool = false
    /// The DECSCA or SPA protection saved by DECSC.
    var savedCharacterProtection: Bool = false
    /// The pending-wrap flag saved by DECSC (xterm `wrap_flag`). This field
    /// uses padding after the previous one, so no other field moves.
    var savedPendingWrap: Bool = false

    /// The active set (GL) that DECSC saved: an index into `savedGCharsets`.
    var savedGLevel: UInt8 = 0

    /**
     * The left margin, 0-indexed, used when marginMode is turned on
     */
    public var marginLeft: Int {
        get {
            _marginLeft
        }
        set {
            _marginLeft = newValue
        }
    }
    private var _marginLeft: Int = 0

    /**
     * The right margin, 0-indexed, used when marginMode is turned on
     */
    public var marginRight: Int {
        get {
            _marginRight
        }
        set {
            _marginRight = newValue
        }
    }
    private var _marginRight: Int = 0
    
    /**
     * This represents the saved attributed
     */
    public var savedAttr = CharData.defaultAttr
    
    /// The G0 to G3 designations that DECSC saved.
    var savedGCharsets: [[UInt8:String]?] = [CharSets.defaultCharset, nil, nil, nil]

    /**
     * The saved charset that DECRC makes active: the saved designation of the saved active set.
     */
    public var savedCharset: [UInt8:String]? {
        get { savedGCharsets[Int(savedGLevel)] }
        set { savedGCharsets[Int(savedGLevel)] = newValue }
    }
    
    var hasScrollback : Bool
    var cols: Int {
        get { _cols }
        set { _cols = newValue }
    }
    var rows: Int {
        get { _rows }
        set { _rows = newValue }
    }
    private var _cols: Int
    private var _rows: Int
    
    var scrollback: Int?
    
    /// Yields the line list without creating an owned result. Hot scroll paths
    /// borrow the list for the duration of one operation.
    var lines : CircularBufferLineList {
        _read { yield _lines }
    }

    /// Returns true if any lines in this buffer have images attached
    public var hasAnyImages: Bool {
        return _linesWithImagesCount > 0
    }

    /// Attaches an image to the line at the given index, tracking the count of lines with images
    func attachImage(_ image: TerminalImage, toLineAt index: Int) {
        let line = lines[index]
        let hadImages = line.images != nil
        line.attach(image: image)
        if !hadImages {
            _linesWithImagesCount += 1
        }
    }

    /// Clears images from the line at the given index, tracking the count of lines with images
    func clearImagesFromLine(at index: Int) {
        let line = lines[index]
        if line.images != nil {
            _linesWithImagesCount -= 1
            line.images = nil
        }
    }

    /// Removes inline images that normal terminal output replaces.
    /// Kitty placements are stored independently in the terminal core.
    func clearTextOverwrittenImagesFromLine(_ line: BufferLine) {
        guard line.images != nil else { return }
        _linesWithImagesCount -= 1
        line.images = nil
    }

    /// Recalculates the count of lines with images (used after reflow operations)
    func recalculateLinesWithImagesCount() {
        var count = 0
        for i in 0..<lines.count {
            if lines[i].images != nil {
                count += 1
            }
        }
        _linesWithImagesCount = count
    }

    /// Points the line list back at this buffer. Replaces the four closures the
    /// list used to hold; see ``CircularBufferLineList/owner`` for why.
    private func setupLinesCallbacks() {
        _lines.owner = self
        _lines.isLive = true
    }

    /// A line is about to be recycled; `hadImages` reports whether it carried any.
    func lineWillRecycle (hadImages: Bool) {
        if hadImages {
            _linesWithImagesCount -= 1
        }
    }

    /// A line was pushed onto the list; `hasImages` reports whether it carries any.
    func lineDidPush (hasImages: Bool) {
        if hasImages {
            _linesWithImagesCount += 1
        }
    }

    /// Stamp the owner at attach time (B.3): a clone never inherits a
    /// cross-buffer template's owner, so it is assigned here, when the line
    /// actually becomes a member of this buffer.
    func lineAttached (_ line: BufferLine) {
        line.adoptArena(cellArena)
        line.owningBufferRef = selfRef
    }
    
    private var insertMode: Bool = false
    /// Whether new cells are protected (DECSCA 1 or SPA).
    private var characterProtection: Bool = false
    /// `insertMode || characterProtection`, kept by the setters so that the
    /// bulk-insert guard reads one field.
    private var bulkInsertBlocked: Bool = false
    private var marginMode: Bool = false
    private var wraparound: Bool = false

    // OSC 133 state belongs to a buffer so switching to the alternate screen
    // cannot leak an in-progress shell prompt into the normal screen.

    /// The classification new cells receive as they are written, as most
    /// recently declared by the shell.
    var semanticContent: SemanticContent = .none
    /// The input lifetime state machine (R4).
    var semanticInput: SemanticInputState = .idle
    var semanticClickMode: SemanticPromptClickMode = .none
    var semanticUsesSpecialCursorKeys = false

    /// Set when a write fills the last column of the line or of the right
    /// margin: the cursor stays on that column (`x`) and the next printed
    /// character wraps first (with DECAWM set) or overwrites it (with DECAWM
    /// reset). This is xterm's `do_wrap` and Ghostty's `pending_wrap`.
    ///
    /// The print functions set it; a cursor move through ``x`` or ``y``
    /// clears it. Operations that clear it without a cursor move (erase,
    /// insert, delete) clear it explicitly. It is not public.
    ///
    /// It uses padding after the previous field, so no other field of this
    /// hot class moves (see the layout note in the pending-wrap work order).
    var pendingWrap: Bool = false

    // The origin is the line object carrying the active group's primary
    // mark, plus a cached row index. No scroll, splice, margin, trim, or
    // reflow path knows this cache exists: the read path revalidates with
    // one pointer compare and rescans outward when the line moved.
    private var semanticPromptStartLine: BufferLine?
    private var semanticPromptStartRowCache = 0
    private(set) var semanticPromptRowScanCount = 0
#if DEBUG
    /// Row visits during prompt checks, including backward chain traversal.
    /// Access under the terminal lock, as with the buffer state.
    private(set) var testingSemanticPromptRowVisits = 0
#endif

    // A monotonic prompt-group counter. `beginSemanticPromptGroup` advances it;
    // the group-opening mark and every hard-continuation line of the group are
    // stamped with the current value, and R5 derivation follows a hard link
    // only when the epochs agree — that is what isolates a new prompt from an
    // old group's stranded continuation rows.
    private var semanticGroupCounter: UInt64 = 0
    private(set) var activeSemanticGroupID: UInt64 = 0

    var semanticPromptStartRow: Int? {
        guard let startLine = semanticPromptStartLine else { return nil }
        if semanticPromptStartRowCache >= 0, semanticPromptStartRowCache < lines.count,
           lines[semanticPromptStartRowCache] === startLine,
           lineCarriesOriginMark(startLine) {
            return semanticPromptStartRowCache
        }
        semanticPromptRowScanCount += 1
        let near = semanticPromptStartRowCache
        if let row = findRow(near: near, where: { $0 === startLine }),
           lineCarriesOriginMark(startLine) {
            semanticPromptStartRowCache = row
            return row
        }
        // A margin copy can move the mark away from its line object. Re-bind
        // to the most recent group opening at or above the cursor. The
        // below-cursor fallback only covers transient scroll states.
        if let row = findSemanticPromptRebindRow() {
            semanticPromptStartLine = lines[row]
            semanticPromptStartRowCache = row
            return row
        }
        semanticPromptStartLine = nil
        return nil
    }

    // R3: re-bind to the most recent group-opening mark at or above the
    // cursor. The scan is row-major (nearest row wins, either kind) so a
    // dead group deeper in the history never beats a nearer live one — a
    // kind-major scan would let an `initial` in scrollback outrank a closer
    // secondary-anchored group. The below-cursor fallback only covers the
    // transient window mid-scroll before the cursor catches up.
    private func findSemanticPromptRebindRow() -> Int? {
        guard !lines.isEmpty else { return nil }
        let cursorRow = min(max(yBase + y, 0), lines.count - 1)

        for row in stride(from: cursorRow, through: 0, by: -1)
        where rowHasGroupOpeningMark(row) {
            return row
        }

        guard cursorRow + 1 < lines.count else { return nil }
        for row in stride(from: cursorRow + 1, through: lines.count - 1, by: 1)
        where rowHasGroupOpeningMark(row) {
            return row
        }
        return nil
    }

    // E.1 single authority: the rebind only accepts the ACTIVE group's opening
    // mark, so it can never attach the origin to a dead group's mark. If the
    // live origin's line is gone and no active-group opening mark remains, the
    // origin resolves to nil and clicks are refused rather than routed against
    // a dead prompt.
    private func rowHasGroupOpeningMark(_ row: Int) -> Bool {
        lines[row].semanticMarks.contains {
            ($0.kind == .initial || $0.kind == .secondary) && $0.group == activeSemanticGroupID
        }
    }

    private func lineCarriesOriginMark(_ line: BufferLine) -> Bool {
        line.semanticMarks.contains { $0.kind == .initial || $0.kind == .secondary }
    }

    /// Scans for a line, radiating outward from `near`: scrolls move the
    /// origin by small deltas, so the match is usually adjacent.
    private func findRow(near: Int, where predicate: (BufferLine) -> Bool) -> Int? {
        let count = lines.count
        guard count > 0 else { return nil }
        let anchor = min(max(near, 0), count - 1)
        var below = anchor
        var above = anchor + 1
        while below >= 0 || above < count {
            if below >= 0 {
                if predicate(lines[below]) {
                    return below
                }
                below -= 1
            }
            if above < count {
                if predicate(lines[above]) {
                    return above
                }
                above += 1
            }
        }
        return nil
    }

    var hasSemanticPromptGroup: Bool {
        semanticPromptStartRow != nil
    }

    func beginSemanticPromptGroup(originRow row: Int) {
        guard row >= 0, row < lines.count else { return }
        semanticGroupCounter &+= 1
        if semanticGroupCounter == 0 { semanticGroupCounter = 1 }
        activeSemanticGroupID = semanticGroupCounter
        semanticPromptStartLine = lines[row]
        semanticPromptStartRowCache = row
    }

    /// R2 reuse rule for `A`/`P;k=i`: reuse the active group only when the
    /// interaction state is prompt or armed, the target row is the resolved
    /// origin **line object** (identity, never the numeric row), and that line
    /// carries the active group's opening mark. Otherwise a new group must be
    /// allocated (a repaint reuses; `D A`, `N B`, and a recycled row do not).
    func canReuseSemanticGroup(atRow row: Int) -> Bool {
        guard semanticInput == .prompt || semanticInput == .armed else { return false }
        guard row >= 0, row < lines.count else { return false }
        guard let originRow = semanticPromptStartRow,
              lines[originRow] === lines[row] else {
            return false
        }
        // F.1: the same opening-mark predicate the rebind uses, so reuse and
        // rebind-refusal can never desynchronize.
        return rowHasGroupOpeningMark(row)
    }

    func clearSemanticPromptGroup() {
        semanticPromptStartLine = nil
    }

    /// The live origin as (line, kind, column), read directly from the
    /// tracked origin line without triggering a rebind. `copyFrom` calls this
    /// mid-scroll, so it must not scan or mutate.
    func rawSemanticOrigin() -> (line: BufferLine, kind: SemanticPromptKind, column: Int)? {
        guard let line = semanticPromptStartLine else { return nil }
        if let mark = line.semanticMarks.first(where: { $0.kind == .initial }) {
            return (line, .initial, mark.column)
        }
        if let mark = line.semanticMarks.first(where: { $0.kind == .secondary }) {
            return (line, .secondary, mark.column)
        }
        return nil
    }

    /// Follows the origin's cells to the line they were copied onto. The row
    /// cache is left to re-resolve lazily on the next read.
    func reassignSemanticOrigin(to line: BufferLine) {
        semanticPromptStartLine = line
    }

    /// Drops `.input`/`.prompt` cell tags from a line being absorbed into a
    /// different (active) group, so a dead group's leftover cells cannot skew
    /// the active group's offset walk (E.4).
    func clearStaleSemanticCells(on line: BufferLine) {
        for col in 0..<line.count {
            let cell = line.packedCell(at: col)
            if cell.semanticContentCode >= 1 && cell.semanticContentCode <= 5 {
                line.setPackedCell(cell.replacingSemanticContentCode(0), at: col)
            }
        }
    }

    /// The current absolute row of a line, by identity, or nil if it has
    /// been trimmed or recycled away. Hosts can use this to re-resolve a
    /// stored target after scrollback has shifted row indexes. Reuses the one
    /// identity-scan implementation, hinted near the origin cache (E.5).
    func absoluteRow(of line: BufferLine) -> Int? {
        findRow(near: semanticPromptStartRowCache, where: { $0 === line })
    }

    /// The single entry point through which the OSC 133 handler stores a
    /// shell-authored mark (R2). Same-kind re-marks replace.
    func setSemanticMark(kind: SemanticPromptKind, row: Int, column: Int) {
        guard row >= 0, row < lines.count else { return }
        let line = lines[row]
        guard line.count > 0 else { return }
        // Every mark written while a group is active carries that group's ID;
        // the group-opener's ID is what derivation compares a line's epoch to.
        line.setSemanticMark(kind: kind, column: min(max(column, 0), line.count - 1),
                             group: activeSemanticGroupID)
    }

    /// Shell-authored marks stored on a buffer row.
    func semanticPromptMarks(at row: Int) -> [SemanticPromptAnchor] {
        guard row >= 0, row < lines.count, lines[row].count > 0 else { return [] }
        let line = lines[row]
        return line.semanticMarks.map {
            let column = min(max($0.column, 0), line.count - 1)
            return SemanticPromptAnchor(position: Position(col: column, row: row), kind: $0.kind)
        }
    }

    var activeSemanticPromptOrigin: Position? {
        // D.3: resolve the row here, but take the mark selection from
        // `rawSemanticOrigin` so the initial-wins-else-secondary rule lives in
        // one place — click-time resolution and `copyFrom`'s liveness dedup
        // cannot disagree about which mark is the origin.
        guard let row = semanticPromptStartRow, lines[row].count > 0,
              let origin = rawSemanticOrigin() else {
            return nil
        }
        return Position(col: min(max(origin.column, 0), lines[row].count - 1), row: row)
    }

    /// The derived classification of a row (R5): `initial` for a row whose
    /// line carries a group-opening mark; `continuation` for a row reachable
    /// from such a row through the `isWrapped` chain, or through
    /// hard-continuation lines whose epoch matches the origin mark's group ID;
    /// nil otherwise. The group-ID match is what keeps an old group's stranded
    /// continuation rows from joining a new prompt.
    ///
    /// A non-origin row's answer walks back up its chain, so a scan for
    /// prompts asks `semanticRowOpensPrompt` instead: asking this of every
    /// row over a long wrapped output is quadratic.
    func semanticRowKind(at row: Int) -> SemanticPromptKind? {
#if DEBUG
        testingSemanticPromptRowVisits &+= 1
#endif
        guard row >= 0, row < lines.count else { return nil }
        let activeOrigin = semanticPromptStartRow
        if originMarkGroup(at: row, activeOrigin: activeOrigin) != nil {
            return .initial
        }
        // F.1: classification is group-agnostic — a joining mark chains to its
        // OWN group, matching how a hard-continuation epoch already does, so a
        // completed PS2/right row derives `.continuation` even after a new
        // group allocates (and the invariant checker no longer false-positives
        // on finished multi-line commands).
        if joiningMarkGroup(at: row) != nil {
            return .continuation
        }
        var current = row
        var epoch: UInt64? = nil
        while current > 0 {
#if DEBUG
            testingSemanticPromptRowVisits &+= 1
#endif
            let line = lines[current]
            if line.isWrapped {
                // soft wrap: same physical write, same group inherently
            } else if let g = line.semanticHardContinuationGroup {
                if let e = epoch, e != g {
                    return nil        // crossed into a different group's epoch
                }
                epoch = g
            } else {
                return nil            // chain broken
            }
            current -= 1
            if let originGroup = originMarkGroup(at: current, activeOrigin: activeOrigin) {
                // A hard chain must land on its own group's origin; a pure
                // soft-wrap chain (epoch == nil) accepts any origin.
                if let e = epoch {
                    return originGroup == e ? .continuation : nil
                }
                return .continuation
            }
            if let joinGroup = joiningMarkGroup(at: current) {
                if let e = epoch {
                    return joinGroup == e ? .continuation : nil
                }
                return .continuation
            }
        }
        return nil
    }

    /// Whether `semanticRowKind(at: row)` is `initial`, read from the row's
    /// own marks.
    func semanticRowOpensPrompt(_ row: Int) -> Bool {
#if DEBUG
        testingSemanticPromptRowVisits &+= 1
#endif
        return row >= 0 && row < lines.count && originMarkGroup(at: row, activeOrigin: semanticPromptStartRow) != nil
    }

    /// The rows that hold the output of one OSC 133 command.
    ///
    /// The output starts at the first row after the prompt that has an
    /// `.output` cell, and ends at the last such row before the next prompt.
    /// Blank lines between the two are part of the output: only written
    /// characters carry a tag. The command's own input rows (PS2 rows
    /// included) come before the first output cell, and trailing blank lines
    /// come after the last one, so neither is part of the range. `A` always
    /// starts a fresh row, so a row with output never also opens the next
    /// prompt.
    ///
    /// - Parameter promptRow: A row that opens a primary prompt. When nil,
    ///   the newest prompt whose command has output.
    /// - Returns: nil when `promptRow` does not open a prompt, or when the
    ///   command has no output.
    ///
    /// The caller holds the terminal lock. The cost is proportional to the
    /// cells of the commands the search visits, not to the whole buffer.
    func semanticCommandOutputRows(forPromptAt promptRow: Int?) -> ClosedRange<Int>? {
        if let promptRow {
            guard semanticRowOpensPrompt(promptRow) else { return nil }
            var end = promptRow + 1
            while end < lines.count && !semanticRowOpensPrompt(end) {
                end += 1
            }
            return semanticOutputRows(after: promptRow, before: end)
        }
        var end = lines.count
        var row = lines.count - 1
        while row >= 0 {
            if semanticRowOpensPrompt(row) {
                if let range = semanticOutputRows(after: row, before: end) {
                    return range
                }
                end = row
            }
            row -= 1
        }
        return nil
    }

    /// The first through the last row in `prompt + 1 ..< end` that has an
    /// `.output` cell, or nil when no row has one.
    private func semanticOutputRows(after prompt: Int, before end: Int) -> ClosedRange<Int>? {
        let first = prompt + 1
        guard first < end else { return nil }
        guard let start = (first..<end).first(where: rowHasSemanticOutput) else {
            return nil
        }
        var last = end - 1
        while last > start && !rowHasSemanticOutput(last) {
            last -= 1
        }
        return start...last
    }

    private func rowHasSemanticOutput(_ row: Int) -> Bool {
        let outputCode = CellArena.semanticContentCode(for: .output)
        let line = lines[row]
        for column in 0..<line.count where line.packedView(at: column).packed.semanticContentCode == outputCode {
            return true
        }
        return false
    }

    /// The group ID of a row's group-opening mark, or nil if the row is not an
    /// origin. An `initial` mark is always an origin; a `secondary` mark counts
    /// only on the tracked active origin row (an `A;k=s` group with no primary).
    private func originMarkGroup(at row: Int, activeOrigin: Int?) -> UInt64? {
        let line = lines[row]
        if let mark = line.semanticMarks.first(where: { $0.kind == .initial }) {
            return mark.group
        }
        if activeOrigin == row,
           let mark = line.semanticMarks.first(where: { $0.kind == .secondary }) {
            return mark.group
        }
        return nil
    }

    /// The group ID of a group-joining mark (secondary, continuation, or right)
    /// on a row — a PS2 or right-prompt row that is part of that mark's group.
    /// The single membership predicate used by both classification (any group)
    /// and click geometry (restricted to the active group).
    private func joiningMarkGroup(at row: Int) -> UInt64? {
        lines[row].semanticMarks.first {
            ($0.kind == .secondary || $0.kind == .continuation || $0.kind == .right)
                && $0.group != 0
        }?.group
    }

    /// Whether a row continues the active group across a hard boundary: its
    /// epoch matches the active group, or it carries an active group-joining
    /// mark (PS2/right). The click geometry uses this to walk the group.
    func rowContinuesActiveGroupHard(_ row: Int) -> Bool {
        guard row >= 0, row < lines.count, activeSemanticGroupID != 0 else { return false }
        return lines[row].semanticHardContinuationGroup == activeSemanticGroupID
            || joiningMarkGroup(at: row) == activeSemanticGroupID
    }

    func semanticPromptRelativeOrigin(for position: Position) -> Position? {
        guard let primary = activeSemanticPromptOrigin else { return nil }
        guard position.row >= primary.row else { return primary }
        var relative = primary
        for row in primary.row...min(position.row, lines.count - 1) {
            // C.1: only the active group's own secondaries count — a stale
            // secondary from a dead group surviving on a cleared screen must
            // not skew the relative report.
            for mark in lines[row].semanticMarks
            where mark.kind == .secondary && mark.group == activeSemanticGroupID {
                if row < position.row || mark.column <= position.col {
                    relative = Position(col: mark.column, row: row)
                }
            }
        }
        return relative
    }
    var defaultBidiState: BidiPresentationState

    /// The terminal that owns this buffer, set right after construction.
    ///
    /// This replaces a `scroll: (Bool) -> ()` closure that every owner
    /// installed as `{ [weak self] wrapped in self?.scroll(isWrapped: wrapped) }`.
    /// That `weak` capture was enough to move `Terminal` onto the runtime's
    /// side-table refcount path permanently — about 9x on every retain and
    /// release of the terminal — and it also paid a weak load per scrolled
    /// line, in the single hottest path the parser has. A back-pointer plus a
    /// direct call removes both, and the closure indirection with them.
    ///
    /// `unowned(unsafe)` is sound because a buffer is a stored property of its
    /// terminal and cannot outlive it. See `Docs/io-cpu-profile.md` §3.1.
#if SWIFTTERM_EMBEDDED
    var terminal: Terminal? = nil
#else
    unowned(unsafe) var terminal: Terminal! = nil
#endif

    /// Scrolls the terminal that owns this buffer.
    @inline(__always)
    func scroll (_ wrapCause: BufferLine.WrapCause) {
#if SWIFTTERM_EMBEDDED
        // Embedded uses a breakable optional back-reference so `Terminal.close()`
        // can release its object graph.
        terminal?.scroll (wrapCause: wrapCause)
#else
        // This is a row-level hot path. Keep the normal-build back-reference
        // direct: using the Embedded optional dispatch here caused a measurable
        // scrolling regression. The buffer is owned by its terminal, so the
        // `unowned(unsafe)` reference above is valid for this build.
        terminal.scroll (wrapCause: wrapCause)
#endif
    }


    func setInsertMode(_ value: Bool) {
        self.insertMode = value
        bulkInsertBlocked = insertMode || characterProtection
    }

    func setCharacterProtection(_ value: Bool) {
        self.characterProtection = value
        bulkInsertBlocked = insertMode || characterProtection
    }

    func setMarginMode(_ value: Bool) {
        self.marginMode = value
    }

    func setWraparound(_ value: Bool) {
        self.wraparound = value
    }

    public convenience init (cols: Int, rows: Int, tabStopWidth: Int, scrollback: Int?,
                             bidiState: BidiPresentationState = .default) {
        self.init(cols: cols, rows: rows, tabStopWidth: tabStopWidth,
                  scrollback: scrollback, bidiState: bidiState, arena: CellArena())
    }

    init (cols: Int, rows: Int, tabStopWidth: Int, scrollback: Int?,
          bidiState: BidiPresentationState = .default, arena: CellArena) {
        cellArena = arena
        self.hasScrollback = scrollback != nil
        _yDisp = 0
        xDisp = 0
        _yBase = 0
        tabStops = [Bool]()
        savedX = 0
        savedY = 0
        xBase = 0
        _scrollTop = 0
        _scrollBottom = rows - 1
        _marginLeft = 0
        _marginRight = cols - 1
        linesTop = 0
        _x = 0
        _y = 0
        self._cols = cols
        self._rows = rows
        self.scrollback = scrollback
        self.defaultBidiState = bidiState
        
        let len = hasScrollback ? (scrollback ?? 0) + rows : rows
        _lines = CircularBufferLineList (maxLength: len)
        // Must precede setupLinesCallbacks: attaching a line stamps `selfRef`.
        selfRef = BufferRef (self)
        setupLinesCallbacks()
        setupTabStops (tabStopWidth: tabStopWidth)
    }

    deinit {
        // Anything still holding the box — a line that outlived this buffer —
        // now reads nil instead of a dangling pointer.
        selfRef?.buffer = nil
    }

#if SWIFTTERM_EMBEDDED
    func releaseEmbeddedReferences() {
        terminal = nil
        _lines.owner = nil
        _lines.isLive = false
        selfRef?.buffer = nil
        for line in _lines.getArray() {
            line?.owningBufferRef = nil
        }
    }
#endif


    public func getCorrectBufferLength (_ rows: Int) -> Int
    {
        if hasScrollback {
            let correct = rows + (scrollback ?? 0)
            return correct > Int32.max ? Int (Int32.max) : correct
        } else {
            return rows
        }
    }
    
    public func getNullCell (attribute: Attribute? = nil) -> CharData
    {
        let fgbg = attribute == nil ? Attribute.empty : attribute!.justColor ()
        return CharData(attribute: fgbg, scalar: UnicodeScalar(32)!, size: 1)
    }

    func getPackedNullCell(attribute: Attribute? = nil) -> PackedCell {
        let color = attribute?.justColor() ?? Attribute.empty
        return cellArena.pack(attribute: color, scalar: 32, widthState: .narrow)!
    }

    func getPackedBlankCell(attribute: Attribute) -> PackedCell {
        cellArena.pack(attribute: attribute, scalar: 0, widthState: .narrow)!
    }
    
    public func getBlankLine (attribute: Attribute, isWrapped: Bool = false) -> BufferLine
    {
        makeBlankLine(cols: cols, packedBlank: getPackedBlankCell(attribute: attribute),
                      isWrapped: isWrapped)
    }

    /// Creates a blank row without converting an arena-owned cell back through
    /// `Attribute`.
    func getBlankLine(packedBlank: PackedCell, isWrapped: Bool = false) -> BufferLine {
        makeBlankLine(cols: cols, packedBlank: packedBlank, isWrapped: isWrapped)
    }

    func getBlankLine(packedBlank: PackedCell, isWrapped: Bool,
                      bidiState: BidiPresentationState) -> BufferLine {
        makeBlankLine(cols: cols, packedBlank: packedBlank,
                      isWrapped: isWrapped, bidiState: bidiState)
    }

    private func makeBlankLine(cols: Int, packedBlank: PackedCell,
                               isWrapped: Bool = false,
                               bidiState: BidiPresentationState? = nil) -> BufferLine
    {
        let line = BufferLine(cols: cols, packedFill: packedBlank,
                              blankTailCell: packedBlank,
                              isWrapped: isWrapped,
                              bidiState: bidiState ?? defaultBidiState,
                              arena: cellArena)
        line.owningBuffer = self
        return line
    }
    
    func makeEmptyLine (_ line: Int) -> BufferLine
    {
        getBlankLine(packedBlank: PackedCell(), isWrapped: false)
    }
    
    /**
     * Returns the CharData at the specified position, the screen coordinate is what the user
     * sees.
     */
    public func getChar (at: Position) -> CharData
    {
        let bufferRow = lines [at.row+_yDisp]
        let col = at.col
        if col >= bufferRow.count || col < 0 {
            return CharData.Null
        }
        return bufferRow [at.col]
    }

    public func getChar (atBufferRelative: Position) -> CharData
    {
        let bufferRow = lines [atBufferRelative.row]
        let col = atBufferRelative.col
        if col >= bufferRow.count || col < 0 {
            return CharData.Null
        }
        return bufferRow [atBufferRelative.col]
    }

    public func clear ()
    {
        cutCursorLine = nil
        yDisp = 0
        yBase = 0
        xBase = 0
        linesTop = 0
        x = 0
        y = 0

        // Reset in place: `_lines` is a `let` so the hot ring accesses can
        // borrow it without ARC traffic. Owner and liveness survive the reset,
        // and the live list reports every dropped line with images, so
        // `_linesWithImagesCount` is already back to zero afterwards.
        _lines.reset(maxLength: getCorrectBufferLength(rows))
        scrollTop = 0
        scrollBottom = rows - 1
        marginLeft = 0
        marginRight = cols - 1
        semanticContent = .none
        semanticInput = .idle
        semanticClickMode = .none
        semanticUsesSpecialCursorKeys = false
        semanticPromptStartLine = nil
        semanticGroupCounter = 0
        activeSemanticGroupID = 0

        // Figure out how to do this elegantly
        // SetupTabStops ()
    }
    
    public func softReset ()
    {
        savedAttr = CharData.defaultAttr
        savedY = 0
        savedX = 0
        savedGCharsets = [CharSets.defaultCharset, nil, nil, nil]
        savedGLevel = 0
        marginRight = cols-1
        marginLeft = 0
        savedOriginMode = false
        savedCharacterProtection = false
        savedPendingWrap = false
    }
    
    public var isCursorInViewPort : Bool {
        get {
            let absoluteY = yBase + yDisp
            let relativeY = absoluteY + yDisp
            return relativeY >= 0 && relativeY < rows
        }
    }
    
    public func fillViewportRows (attribute : Attribute? = nil)
    {
        // TODO: limitation in original, this does not cope with partial fills, it is either zero or nothing
        if _lines.count != 0 {
            return
        }
        let attr = attribute != nil ? attribute! : CharData.defaultAttr
        let packedBlank = getPackedBlankCell(attribute: attr)
        for _ in 0..<rows {
            _lines.push(getBlankLine(packedBlank: packedBlank))
        }
    }
    
    public var isReflowEnabled: Bool {
        return hasScrollback
    }

    /// True for a normal screen buffer configured with scrollback history, where
    /// shrinking discards only trailing unused rows and preserves occupied rows
    /// (text and Kitty image placements) while keeping cursor priority.
    var preservesOccupiedRowsOnResize: Bool {
        hasScrollback && (scrollback ?? 0) > 0
    }
    
    public func resize (newCols : Int, newRows : Int)
    {
        resize (newCols: newCols, newRows: newRows, tracker: nil)
    }

    /// Resizes the buffer. The cells of `tracker` stay with their text.
    func resize (newCols: Int, newRows: Int, tracker: BufferCellTracker?)
    {
        let defaultBlank = PackedCell()
        // A pending wrap counts as the column after the cursor. If the new
        // width has room for that column, the cursor goes there and the wrap
        // is cancelled; if not, the cursor stays on the last column and the
        // wrap stays pending, as in xterm and Ghostty.
        var cursorColumns = columnsBeforeCursor
        var savedColumns = savedPendingWrap ? savedX + 1 : savedX
        // Whether the saved cursor is on the cursor's line, taken before any
        // row change or reflow (they move y and savedY by different amounts).
        let savedOnCursorLine = savedY == y
        // This resize cuts or puts back the line (and sets the saved cursor).
        let changesCut = cols != newCols
        // Before any line is resized: is the cut-off end of the cursor's
        // line (see keepCursorLineTail) still good to put back? Its saved
        // cursor comes back too only if nothing saved the cursor since.
        // A DECSC since the last resize replaced the saved cursor: the cut
        // forgets the old one, so that no later resize puts it back and it
        // no longer keeps the copy alive (see cutsOff).
        if changesCut, let cut = cutCursorLine, cut.savedColumns != nil,
           !savedOnCursorLine || cut.savedXAfterCut != savedX
            || cut.savedPendingWrapAfterCut != savedPendingWrap {
            cutCursorLine?.savedColumns = nil
        }
        let restorable = cols < newCols ? restorableCut () : nil
        let restoresSaved = restorable.map {
            savedOnCursorLine && $0.savedColumns != nil
        } ?? false
        if cols > newCols, let cut = cutCursorLine, !isUntouched (cut) {
            cutCursorLine = nil
        }
        marginLeft = 0
        marginRight = newCols - 1
        let newMaxLength = getCorrectBufferLength(newRows)
        // An empty buffer (the alternate buffer while it is not shown) takes the new
        // length now: the shrink below only runs for a buffer that has lines.
        if newMaxLength > lines.maxLength || lines.count == 0 {
            lines.maxLength = newMaxLength
        }
        if lines.count > 0 {
            if preservesOccupiedRowsOnResize {
                resizePreservingOccupiedRows(
                    newCols: newCols,
                    newRows: newRows,
                    newMaxLength: newMaxLength,
                    defaultBlank: defaultBlank,
                    cursorColumns: &cursorColumns,
                    savedColumns: &savedColumns,
                    savedOnCursorLine: savedOnCursorLine,
                    restorable: restorable,
                    restoresSaved: restoresSaved,
                    tracker: tracker)
            } else {
                // Deal with columns increasing (reducing needs to happen after reflow)
                if cols < newCols {
                    // Widen every line the ring holds, not only the counted ones:
                    // a row below `lines.count` that a program wrote to was created
                    // at the width of that time and is not counted, and a later
                    // print into it at the new width ran past its cells (a trap in
                    // insertAsciiRun). Empty slots stay empty (touching them through
                    // the subscript would create a BufferLine per slot, making
                    // resize O(scrollback capacity)); they are created on demand at
                    // the buffer's current cols.
                    lines.forEachHeldLine { line in
                        line.resize(cols: newCols, fill: defaultBlank)
                    }
                }

                // Resize rows in both directions as needed
                var addToY = 0
                if rows < newRows {
                    for _ in rows..<newRows {
                        if lines.count < newRows + yBase {
                            if yBase > 0 && lines.count <= yBase + self.y + addToY + 1 {
                                // There is room above the buffer and there are no empty elements below the line,
                                // scroll up
                                yBase -= 1
                                addToY += 1
                                if yDisp > 0 {
                                    // Viewport is at the top of the buffer, must increase downwards
                                    yDisp -= 1
                                }
                            } else {
                                // Add a blank line if there is no buffer left at the top to scroll to, or if there
                                // are blank lines after the cursor
                                lines.push(makeBlankLine(cols: newCols,
                                                         packedBlank: defaultBlank))
                            }
                        }
                    }
                } else { // (this._rows >= newRows)
                    for _ in (newRows..<rows).reversed () {
                        if lines.count > newRows + yBase {
                            if lines.count > yBase + self.y + 1 {
                                // The line is a blank line below the cursor, remove it
                                let removed = lines.pop ()
                                tracker?.lineRemovedAtBottom (removed)
                            } else {
                                // The line is the cursor, scroll down
                                yBase += 1
                                yDisp += 1
                            }
                        }
                    }
                }

                // Reduce max length if needed after adjustments, this is done after as it
                // would otherwise cut data from the bottom of the buffer.
                if newMaxLength < lines.maxLength {
                    // Trim from the top of the buffer and adjust ybase and ydisp.
                    let amountToTrim = lines.count - newMaxLength
                    if amountToTrim > 0 {
                        lines.trimStart(count: amountToTrim)
                        yBase = max (yBase - amountToTrim, 0)
                        yDisp = max (yDisp - amountToTrim, 0)
                        savedY = max (savedY - amountToTrim, 0)
                    }

                    lines.maxLength = newMaxLength
                }

                // Make sure that the cursor stays on screen
                y = min (y, newRows - 1)
                if addToY != 0 {
                    y += addToY
                }

                scrollTop = 0
            }
        }
        scrollBottom = newRows - 1
        if tabStops.count > newCols {
            tabStops.removeSubrange (newCols..<tabStops.count-1)
        } else {
            let n = newCols - tabStops.count
            for _ in 0..<n {
                tabStops.append (false)
            }
        }
        
        if isReflowEnabled && !(preservesOccupiedRowsOnResize && lines.count > 0) {
            reflow (newCols, newRows, tracker: tracker)
            // The cursor's line isn't reflowed (the program redraws it): if the
            // trim below cuts its end off, the end is kept, to be put back if
            // the terminal widens again before anything writes to that line.
            if cols > newCols {
                keepCursorLineTail (newCols: newCols, cursorColumns: cursorColumns,
                                    savedColumns: savedOnCursorLine ? savedColumns : nil)
                // Trim the end of the line off if cols shrunk
                // lines.count, not lines.maxLength (see the widen loop above).
                for i in 0..<lines.count {
                    lines[i].resize(cols: newCols,
                                    fill: defaultBlank)
                }
                // From here on, any write to the line drops what was kept.
                if let line = cutCursorLine?.line {
                    cutCursorLine?.generation = line.generation
                }
            } else if cols < newCols, let cut = restorable {
                cursorColumns = restoreCursorLineTail (cut, newCols: newCols)
                if restoresSaved, let saved = cut.savedColumns {
                    savedColumns = saved
                }
            }
        }
        
        // A row created while this method ran (reflow reads rows through the
        // subscript, which fills an empty slot) took the old `cols`, which
        // changes only below. Bring those to the new width as well.
        if cols < newCols {
            lines.forEachHeldLine { line in
                if line.count < newCols {
                    line.resize(cols: newCols, fill: defaultBlank)
                }
            }
        }

        // DEBUG: Post-condition
        if lines.count > 0 {
            // lines.count, not lines.maxLength: checking every capacity slot would
            // materialize blank lines for the whole scrollback on every resize and,
            // worse, they would be created at the old `cols` (updated below) and
            // trip the abort() when widening.
            for i in 0..<lines.count {
                let line = lines [i]
                if line.count < newCols {
                    print ("stop here newCols=\(newCols) but the element has: \(line.count)")
                    fatalError("A resized line is shorter than the buffer width")
                }
            }
        }
        rows = newRows
        cols = newCols
        if lines.count > 0 {
            // After reflow: it moves rows, which clears the flag.
            _x = min (cursorColumns, newCols - 1)
            pendingWrap = cursorColumns >= newCols
            savedX = min (savedColumns, newCols - 1)
            savedPendingWrap = savedColumns >= newCols
            // A later DECSC changes these: then the saved cursor isn't put back.
            if changesCut {
                cutCursorLine?.savedXAfterCut = savedX
                cutCursorLine?.savedPendingWrapAfterCut = savedPendingWrap
            }
        }
    }
    
    /// Finds `target` in `lines`, scanning backward from the bottom because the
    /// live screen (cursor and viewport top) sits near the end of the ring.
    private func findLineIndex (_ target: BufferLine) -> Int?
    {
        for row in stride (from: lines.count - 1, through: 0, by: -1) {
            if lines [row] === target {
                return row
            }
        }
        return nil
    }

    /// Resizes a normal buffer with scrollback using post-reflow rows, trimming
    /// only trailing unused rows from the bottom while protecting the cursor,
    /// text, inline images, and Kitty placement coverage, with cursor priority
    /// when the cursor and lowest occupied row cannot fit together.
    private func resizePreservingOccupiedRows (
        newCols: Int,
        newRows: Int,
        newMaxLength: Int,
        defaultBlank: PackedCell,
        cursorColumns: inout Int,
        savedColumns: inout Int,
        savedOnCursorLine: Bool,
        restorable: CutCursorLine?,
        restoresSaved: Bool,
        tracker: BufferCellTracker?
    ) {
        let wasAtBottom = (yDisp == yBase)
        let cursorRowBefore = min (max (yBase + y, 0), lines.count - 1)
        let cursorLine = lines [cursorRowBefore]
        let oldYBase = min (max (yBase, 0), cursorRowBefore)
        let oldYDisp = min (max (yDisp, 0), oldYBase)
        let screenTopLine = lines [oldYBase]
        let scrolledTopLine: BufferLine? = wasAtBottom ? nil : lines [oldYDisp]

        if cols < newCols {
            lines.forEachHeldLine { line in
                line.resize (cols: newCols, fill: defaultBlank)
            }
        }

        var screenTop = oldYBase
        var scrolledTopAbsRow: Int? = wasAtBottom ? nil : oldYDisp

        if cols != newCols {
            if newCols > cols {
                let removed = reflowWider (cols, rows, newCols, newRows,
                                           tracker: tracker, adjustViewport: false)
                screenTop = max (0, oldYBase - Buffer.countRemoved (in: removed, before: oldYBase))
                if !wasAtBottom {
                    scrolledTopAbsRow = max (0, oldYDisp - Buffer.countRemoved (in: removed, before: oldYDisp))
                }
            } else {
                reflowNarrower (cols, rows, newCols, newRows,
                                tracker: tracker, adjustViewport: false)
                screenTop = findLineIndex (screenTopLine) ?? 0
                if let scrolledTopLine {
                    scrolledTopAbsRow = findLineIndex (scrolledTopLine) ?? 0
                }
            }
            recalculateLinesWithImagesCount ()
        }

        let foundCursorRow = findLineIndex (cursorLine)
        var cursorAbsRow = foundCursorRow ?? 0

        if cols > newCols {
            if let foundCursorRow {
                keepCursorLineTail (at: foundCursorRow, newCols: newCols, cursorColumns: cursorColumns,
                                    savedColumns: savedOnCursorLine ? savedColumns : nil)
            }
            for i in 0..<lines.count {
                lines [i].resize (cols: newCols, fill: defaultBlank)
            }
            if let line = cutCursorLine?.line {
                cutCursorLine?.generation = line.generation
            }
        } else if cols < newCols, let cut = restorable {
            cursorColumns = restoreCursorLineTail (cut, newCols: newCols)
            if restoresSaved, let saved = cut.savedColumns {
                savedColumns = saved
            }
        }

        screenTop = min (max (screenTop, 0), cursorAbsRow)

        // Identify the lowest occupied row at or below the cursor: cursor row,
        // text/inline-image rows, or rows covered by Kitty placements.
        var lastOccupiedRow = cursorAbsRow
        if lines.count - 1 > cursorAbsRow {
            for row in stride (from: lines.count - 1, through: cursorAbsRow + 1, by: -1) {
                let line = lines [row]
                if line.getTrimmedLength () > 0 || line.images != nil {
                    lastOccupiedRow = row
                    break
                }
            }
        }
        if lastOccupiedRow < lines.count - 1,
           let imageRow = tracker?.maxProtectedRow (in: self, minRow: lastOccupiedRow + 1) {
            lastOccupiedRow = max (lastOccupiedRow, min (imageRow, lines.count - 1))
        }

        let currentScreenRows = lines.count - screenTop
        if currentScreenRows > newRows {
            let excess = currentScreenRows - newRows
            let trailingUnused = max (0, (lines.count - 1) - lastOccupiedRow)
            let popUnused = min (excess, trailingUnused)
            for _ in 0..<popUnused {
                let removed = lines.pop ()
                tracker?.lineRemovedAtBottom (removed)
            }
            var remaining = excess - popUnused

            // Cursor priority: move at most the rows above the cursor into history
            // so the cursor remains on its original buffer line.
            let pushToHistory = min (remaining, cursorAbsRow - screenTop)
            screenTop += pushToHistory
            remaining -= pushToHistory

            // If the cursor and lowest occupied row cannot fit together, discard
            // any remaining excess from the bottom of the screen.
            for _ in 0..<remaining {
                let removed = lines.pop ()
                tracker?.lineRemovedAtBottom (removed)
            }
        } else if currentScreenRows < newRows {
            var deficit = newRows - currentScreenRows
            let trailingUnused = max (0, (lines.count - 1) - lastOccupiedRow)
            if trailingUnused == 0 && screenTop > 0 {
                let recover = min (deficit, screenTop)
                screenTop -= recover
                deficit -= recover
            }
            for _ in 0..<deficit {
                lines.push (makeBlankLine (cols: newCols, packedBlank: defaultBlank))
            }
        }

        if lines.count > newMaxLength {
            let amountToTrim = lines.count - newMaxLength
            lines.trimStart (count: amountToTrim)
            screenTop = max (screenTop - amountToTrim, 0)
            cursorAbsRow = max (cursorAbsRow - amountToTrim, 0)
            if let top = scrolledTopAbsRow {
                scrolledTopAbsRow = max (top - amountToTrim, 0)
            }
        }
        if lines.maxLength != newMaxLength {
            lines.maxLength = newMaxLength
        }

        yBase = screenTop
        y = min (max (cursorAbsRow - screenTop, 0), newRows - 1)
        savedY = min (max (savedY, 0), newRows - 1)
        if wasAtBottom {
            yDisp = yBase
        } else {
            yDisp = min (max (scrolledTopAbsRow ?? 0, 0), yBase)
        }
        scrollTop = 0
    }

    /// Counts how many row indices strictly less than `index` appear in a
    /// `(start, count)` removal list returned by `getLinesToRemove`.
    private static func countRemoved (in toRemove: [Int], before index: Int) -> Int
    {
        var total = 0
        var k = 0
        while k + 1 < toRemove.count {
            let start = toRemove [k]
            let count = toRemove [k + 1]
            if start >= index {
                break
            }
            total += min (count, index - start)
            k += 2
        }
        return total
    }

    /// The end of the cursor's line that a narrowing cut off, kept to put
    /// back if the terminal widens again before anything writes to the line.
    ///
    /// Set when the copy is made (`keepCursorLineTail`): `line`, `recycled`,
    /// `full`, `fullLength`, `marks`, `cursorColumns` and `savedColumns`.
    /// Set by each resize that changes the columns: `width` and `copied`
    /// (in `keepCursorLineTail` and `restoreCursorLineTail`), `generation`
    /// (after the trim or the restore, so that only later writes move it),
    /// and `savedXAfterCut` / `savedPendingWrapAfterCut` (at the end of
    /// `resize`, so that a later DECSC can be seen).
    private struct CutCursorLine {
        /// The line, and which use of it (lines are recycled).
        let line: BufferLine
        let recycled: UInt64
        /// The line's change counter after the last resize.
        var generation: UInt64
        /// The buffer width now: the cursor was clamped to it.
        var width: Int
        /// The columns of `line` that hold the cells of `full`: the rest
        /// comes from `full` when there is space again.
        var copied: Int
        /// A copy of the line before the cut, without images.
        let full: BufferLine
        /// The columns of `full` to put back: the cells with text, and also
        /// blank cells with a colour (an erase with a background colour).
        let fullLength: Int
        /// Its OSC 133 marks before the cut (the trim clamps them to the cut).
        let marks: [SemanticMark]
        /// The cursor (and saved cursor, if on the line) before the cut.
        let cursorColumns: Int
        /// Set to nil by a resize after a DECSC replaced the saved cursor.
        var savedColumns: Int?
        /// The saved cursor as the last resize left it.
        var savedXAfterCut = -1
        var savedPendingWrapAfterCut = false

        /// True when a width of `cols` cuts something off: cells, the
        /// cursor or the saved cursor.
        func cutsOff (_ cols: Int) -> Bool
        {
            fullLength > cols || cursorColumns > cols || (savedColumns ?? 0) > cols
        }
    }
    private var cutCursorLine: CutCursorLine? = nil

    /// Nothing wrote to the cut line since (its counter, recorded after the
    /// cut, is the same; the line wasn't recycled for another), the cursor
    /// is on it where the cut left it (pending wrap included), and the line
    /// after it isn't a continuation of it.
    ///
    /// The cursor is not followed between resizes: a cursor that goes to a
    /// different line and comes back to the same place, with no write, does
    /// not drop the copy.
    private func isUntouched (_ cut: CutCursorLine) -> Bool
    {
        let index = yBase + y
        guard index >= 0, index < lines.count, lines [index] === cut.line,
              cut.line.recycleGeneration == cut.recycled, cut.line.generation == cut.generation,
              columnsBeforeCursor == min (cut.cursorColumns, cut.width) else {
            return false
        }
        return index + 1 >= lines.count || !lines [index + 1].isWrapped
    }

    private func restorableCut () -> CutCursorLine?
    {
        guard let cut = cutCursorLine else {
            return nil
        }
        guard isUntouched (cut) else {
            cutCursorLine = nil
            return nil
        }
        return cut
    }

    /// The uncut copy of the cursor line kept by a narrowing resize, while it is
    /// still untouched and eligible to be restored on a later widening.
    var restorableCursorLine: BufferLine? {
        guard let cut = cutCursorLine, isUntouched (cut) else {
            return nil
        }
        return cut.full
    }

    /// The columns of `line` up to its last cell that is not the default
    /// blank: text, and also blank cells with a colour.
    private static func paintedLength (_ line: BufferLine) -> Int
    {
        let blank = PackedCell ()
        var end = line.count
        while end > 0 && line.packedCell (at: end - 1) == blank {
            end -= 1
        }
        return end
    }

    /// Before a narrowing trims the lines: if the cursor's line (on its own,
    /// not wrapped) has cells past `newCols`, or the cursor (or the saved
    /// cursor on that line) is past `newCols`, a copy of the line is kept.
    /// A program that redraws its line after the resize writes to it, and
    /// the copy is then dropped. Narrower again with nothing written since:
    /// the copy already kept still holds the whole line.
    private func keepCursorLineTail (at index: Int? = nil, newCols: Int, cursorColumns: Int, savedColumns: Int?)
    {
        if let cut = cutCursorLine {
            cutCursorLine?.width = min (cut.width, newCols)
            cutCursorLine?.copied = min (cut.copied, newCols)
            return
        }
        let index = index ?? (yBase + y)
        guard index >= 0, index < lines.count else {
            return
        }
        let line = lines [index]
        let next = index + 1 < lines.count ? lines [index + 1] : nil
        guard !line.isWrapped, next?.isWrapped != true else {
            return
        }
        let length = Buffer.paintedLength (line)
        guard length > newCols || cursorColumns > newCols || (savedColumns ?? 0) > newCols else {
            return
        }
        // Only the cells are put back: the copy holds no images.
        let full = BufferLine (from: line)
        full.images = nil
        cutCursorLine = CutCursorLine (line: line, recycled: line.recycleGeneration, generation: 0,
                                       width: newCols, copied: min (length, newCols),
                                       full: full, fullLength: length,
                                       marks: line.semanticMarks, cursorColumns: cursorColumns, savedColumns: savedColumns)
    }

    /// After a widening (its lines already widened): the cut line gets its
    /// end back, as much as now fits. A wide character that does not fit
    /// whole stays out. Returns the cursor's columns then.
    private func restoreCursorLineTail (_ cut: CutCursorLine, newCols: Int) -> Int
    {
        var end = min (cut.fullLength, newCols)
        if end < cut.fullLength && end > cut.copied && cut.full [end - 1].width > 1 {
            end -= 1
        }
        if end > cut.copied {
            cut.line.copyFrom (cut.full, srcCol: cut.copied, dstCol: cut.copied, len: end - cut.copied)
        }
        cut.line.restoreSemanticMarks (cut.marks, width: newCols)
        if end >= cut.fullLength && !cut.cutsOff (newCols) {
            cutCursorLine = nil
        } else {
            cutCursorLine?.width = newCols
            cutCursorLine?.copied = max (cut.copied, end)
            cutCursorLine?.generation = cut.line.generation
        }
        return cut.cursorColumns
    }

    /// Removes the scrollback history (the lines above the visible screen)
    /// without touching the visible screen contents or the buffer's capacity
    public func clearScrollback ()
    {
        cutCursorLine = nil
        guard yBase > 0 else {
            return
        }
        let amountToTrim = yBase
        lines.trimStart (count: amountToTrim)
        yBase = 0
        yDisp = 0
        // savedY is relative to the screen, which doesn't move here.
    }

    public func changeHistorySize (_ newScrollback: Int?)
    {
        cutCursorLine = nil
        self.scrollback = newScrollback
        self.hasScrollback = newScrollback != nil
        
        let newMaxLength = getCorrectBufferLength(rows)
        let oldMaxLength = lines.maxLength
        
        if newMaxLength != oldMaxLength {
            if newMaxLength > oldMaxLength {
                // Increase buffer size - just update maxLength
                lines.maxLength = newMaxLength
            } else {
                // Decrease buffer size - need to trim and adjust
                let amountToTrim = lines.count - newMaxLength
                if amountToTrim > 0 {
                    lines.trimStart(count: amountToTrim)
                    yBase = max(yBase - amountToTrim, 0)
                    yDisp = max(yDisp - amountToTrim, 0)
                    savedY = max(savedY - amountToTrim, 0)
                }
                lines.maxLength = newMaxLength
            }
        }
    }

    /// R7: the structural invariants of the stored-marks model. Behavioral
    /// tests assert observable output; this asserts the storage rules.
    func semanticPromptInvariantsHold() -> Bool {
        let activeOrigin = semanticPromptStartRow
        for row in 0..<lines.count {
            let line = lines[row]
            var seenKinds: [SemanticPromptKind] = []
            for mark in line.semanticMarks {
                // Continuation is a derived row kind; storing it is a bug
                // by definition.
                if mark.kind == .continuation {
                    return false
                }
                // No two marks of the same kind on one line.
                if seenKinds.contains(mark.kind) {
                    return false
                }
                seenKinds.append(mark.kind)
                // Every mark column is inside the line's content width.
                if mark.column < 0 || mark.column >= line.count {
                    return false
                }
                // No mark records a group beyond the counter that issues them.
                if mark.group > semanticGroupCounter {
                    return false
                }
            }
            // D.2: no continuation epoch exceeds the group counter.
            if let epoch = line.semanticHardContinuationGroup, epoch > semanticGroupCounter {
                return false
            }
            // B.3: an attached line's owner is this buffer (never leaks a
            // cross-buffer owner). Marks require an owner for liveness dedup.
            if line.owningBuffer !== nil && line.owningBuffer !== self {
                return false
            }
            // D.2: no `.prompt`-tagged cell on a row whose derived kind is nil.
            if semanticRowKind(at: row) == nil {
                for column in 0..<line.count {
                    if case .prompt = line.packedView(at: column).semanticContent {
                        return false
                    }
                }
            }
        }
        // The origin resolves to a line carrying a group-opening mark, and
        // that row derives as `initial`.
        if let row = activeOrigin {
            guard originMarkGroup(at: row, activeOrigin: row) != nil,
                  semanticRowKind(at: row) == .initial else {
                return false
            }
        }
        // The one-pass prompt scan agrees with the row-by-row derivation.
        for row in 0..<lines.count where semanticRowOpensPrompt(row) != (semanticRowKind(at: row) == .initial) {
            return false
        }
        return true
    }
    
    func translateBufferLineToString (lineIndex: Int, trimRight: Bool, startCol: Int = 0, endCol: Int = -1, skipNullCellsFollowingWide: Bool = false, characterProvider: ((CharData) -> Character)? = nil, textProvider: ((CharData) -> String)? = nil) -> String
    {
        let line = _lines [lineIndex]
        return line.translateToString(trimRight: trimRight, startCol: startCol, endCol: endCol, skipNullCellsFollowingWide: skipNullCellsFollowingWide, characterProvider: characterProvider, textProvider: textProvider)
    }
    
    func setupTabStops (index: Int = -1, tabStopWidth: Int)
    {
        var idx = index
        
        if idx != -1 {
            if tabStops.count > cols {
                tabStops.removeSubrange(cols...)
            } else {
                for _ in cols..<tabStops.count {
                    tabStops.append(false)
                }
            }
            let from = min (index, cols - 1)
            if !tabStops [from] {
                idx = previousTabStop (from)
            }
        } else {
            tabStops = Array.init (repeating: false, count: cols)
            idx = 0
        }
        for i in stride(from: idx, to: cols, by: tabStopWidth) {
            tabStops [i] = true
        }
    }
    
    func tabSet (pos : Int)
    {
        if pos < tabStops.count {
            tabStops [pos] = true
        }
    }
    
    func tabClear (pos : Int)
    {
        if pos < tabStops.count {
            tabStops [pos] = false
        }
    }
    
    func clearTabStops ()
    {
        tabStops = Array.init (repeating: false, count: tabStops.count)
    }
    
    func previousTabStop (_ index : Int = -1) -> Int
    {
        var idx = index == -1 ? x : index
        while idx > 0 && !tabStops [idx-1] {
            idx = idx - 1
        }
        if idx > 0 {
            idx -= 1
        }
        return idx >= cols ? cols - 1 : idx
    }
    
    func nextTabStop (marginMode: Bool, _ index : Int = -1) -> Int
    {
        // Users marginMode because apparently for tabs, there is no need to have originMode set
        let limit = marginMode ? marginRight : (cols-1)
        var idx = index == -1 ? x : index
        
        repeat {
            idx = idx + 1
            if idx > limit {
                break
            }
            if tabStops [idx] {
                break
            }
        } while idx < limit
        return idx >= limit ? limit : idx
    }
    
    func getWrappedLineTrimmedLength (_ lines: CircularBufferLineList, _ row: Int, _ cols: Int) -> Int
    {
        return getWrappedLineTrimmedLength (lines [row], row == lines.count - 1 ? nil : lines [row + 1], cols)
    }

    func getWrappedLineTrimmedLength (_ lines: [BufferLine], _ row: Int, _ cols: Int) -> Int
    {
        return getWrappedLineTrimmedLength (lines [row], row == lines.count - 1 ? nil : lines [row+1], cols)
    }

    func getWrappedLineTrimmedLength (_ line: BufferLine, _ nextLine: BufferLine?, _ cols: Int) -> Int
    {
        // If this is the last row in the wrapped line, get the actual trimmed length
        if nextLine == nil {
            return min (line.getTrimmedLength (), line.count)
        }
        // A line can be shorter than the old width; do not count cells that
        // are not there.
        let cols = min (cols, line.count)
        if cols <= 0 {
            return 0
        }

        // Detect whether the following line starts with a wide character and the end of the current line
        // is null, if so then we can be pretty sure the null character should be excluded from the line
        // length]
        let endsInNull = !(line.hasContent (index: cols - 1)) && line.getWidth (index: cols - 1) == 1
        let followingLineStartsWithWide = nextLine?.getWidth (index: 0) == 2

        if endsInNull && followingLineStartsWithWide {
            return cols - 1
        }

        return cols
    }

    /// Returns the cell offsets, in the text of a logical line, of the
    /// wraps that are not recorded full-width wraps (an internal right
    /// margin, or a host that set `isWrapped`). `rows` holds the first row
    /// of the logical line and its continuation rows, before reflow moves
    /// their cells. The result is empty for almost all logical lines.
    func softSeamOffsets (of rows: [BufferLine], cols: Int) -> [Int]
    {
        var offsets: [Int] = []
        var offset = 0
        for i in 1..<max (rows.count, 1) {
            offset += getWrappedLineTrimmedLength (rows, i - 1, cols)
            if !rows [i].isScreenEdgeWrapped {
                offsets.append (offset)
            }
        }
        return offsets
    }

    /// Gives a wrap cause to each continuation row of a logical line that
    /// reflow laid out again with the row lengths `lengths`.
    ///
    /// Reflow puts the rows at the full width of the screen, so a wrap that
    /// it makes is a full-width wrap. The exception is the row that gets
    /// the cell at the offset of a seam in `softSeams`: that seam was not
    /// text continuity before reflow. The row can start with the blank
    /// cells that preceded the seam, or at the seam, so link lookup must
    /// not join it to the row before it. The other rows keep their links.
    static func setReflowedWrapCauses (_ rows: [BufferLine], lengths: [Int], softSeams: [Int])
    {
        var start = 0
        for i in 1..<max (rows.count, 1) where rows [i].isWrapped {
            guard i < lengths.count else {
                // A row that reflow left without cells.
                rows [i].wrapCause = .soft
                continue
            }
            start += lengths [i - 1]
            let end = start + lengths [i]
            let hasSeam = softSeams.contains { $0 >= start && $0 < end }
            rows [i].wrapCause = hasSeam ? .soft : .screenEdge
        }
    }

    /// Removes the full-width mark of each reflowed row whose preceding row
    /// ends with blank cells. Such cells are a gap in the text (a tab or a
    /// cursor movement skipped them), and link lookup does not read the
    /// blank cells at the end of a row, so the mark would join the two
    /// sides of the gap. One blank cell before a wide character is the cell
    /// that the character did not fit in, and is not a gap.
    static func clearReflowedWrapsAfterGaps (_ rows: [BufferLine], cols: Int)
    {
        for i in 1..<max (rows.count, 1) where rows [i].isScreenEdgeWrapped {
            let length = rows [i - 1].getTrimmedLength (limit: cols)
            if length >= cols {
                continue
            }
            if length == cols - 1 && rows [i].count > 0 && rows [i].getWidth (index: 0) == 2 {
                continue
            }
            rows [i].clearScreenEdgeWrap ()
        }
    }

    /// True when the text of the cursor row reaches the cell before the
    /// last column. A wide character that does not fit on the last column
    /// then continues that text on the next row. When blank cells precede
    /// the last column, the cursor skipped them and the wide character
    /// starts new text.
    @inline(never)
    func cursorRowTextReachesLastColumn () -> Bool
    {
        let cols = _cols
        return _lines.withLine (_y + _yBase) { $0.textReachesCellBeforeLast (cols: cols) }
    }

    func getLinesToRemove (oldCols: Int, newCols: Int, bufferAbsoluteY: Int,
                           nullCell: PackedCell, tracker: BufferCellTracker? = nil) -> [Int]
    {
        // Gather all BufferLines that need to be removed from the Buffer here so that they can be
        // batched up and only committed once
        var toRemove : [Int] = []

        var y = 0
        while y < lines.count-1 {
            defer { y = y + 1}
            // Check if this row is wrapped
            var i = y
            i = i + 1
            var nextLine = lines [i]
            if !nextLine.isWrapped {
                continue
            }

            // Check how many lines it's wrapped for
            var wrappedLines : [BufferLine] = []
            wrappedLines.append (lines [y])
            while i < lines.count && nextLine.isWrapped {
                wrappedLines.append (nextLine)
                i += 1
                nextLine = lines [i]
            }

            // If these lines contain the cursor don't touch them, the program will handle fixing up wrapped
            // lines with the cursor
            if bufferAbsoluteY >= y && bufferAbsoluteY < i {
                y += wrappedLines.count - 1
                continue
            }
            // Compute the new causes and the tracked cells before the copy changes the rows.
            let softSeams = softSeamOffsets (of: wrappedLines, cols: oldCols)
            let trackedOffsets = tracker?.textOffsets (in: wrappedLines) {
                getWrappedLineTrimmedLength (wrappedLines, $0, oldCols)
            } ?? []
            let newLengths = softSeams.isEmpty && trackedOffsets.isEmpty
                ? [Int] (repeating: 0, count: wrappedLines.count)
                : getNewLineLengths (wrappedLines: wrappedLines, oldCols: oldCols, newCols: newCols)
            Buffer.setReflowedWrapCauses (wrappedLines, lengths: newLengths, softSeams: softSeams)

            // Copy buffer data to new locations
            var destLineIndex = 0
            var destCol = getWrappedLineTrimmedLength (wrappedLines, destLineIndex, oldCols)
            var srcLineIndex = 1
            var srcCol = 0
            while srcLineIndex < wrappedLines.count {
                let srcTrimmedTineLength = getWrappedLineTrimmedLength (wrappedLines, srcLineIndex, oldCols)
                let srcRemainingCells = srcTrimmedTineLength - srcCol
                let destRemainingCells = newCols - destCol
                let cellsToCopy = min (srcRemainingCells, destRemainingCells)

                if destLineIndex < wrappedLines.count {
                    wrappedLines [destLineIndex].copyFrom (wrappedLines [srcLineIndex], srcCol: srcCol,
                                                           dstCol: destCol, len: cellsToCopy)
                }

                destCol += cellsToCopy;
                if destCol == newCols {
                    destLineIndex += 1
                    destCol = 0;
                }

                srcCol += cellsToCopy;
                if srcCol == srcTrimmedTineLength {
                    srcLineIndex += 1
                    srcCol = 0;
                }

                // Make sure the last cell isn't wide, if it is copy it to the current dest
                if destCol == 0 && destLineIndex != 0 {
                    if wrappedLines [destLineIndex - 1].getWidth(index: newCols - 1) == 2 {
                        wrappedLines [destLineIndex].copyFrom (wrappedLines [destLineIndex - 1], srcCol: newCols - 1, dstCol: destCol, len: 1)
                        destCol += 1
                        // Null out the end of the last row
                        wrappedLines[destLineIndex - 1].replacePackedCells(
                            start: newCols - 1, end: newCols, fill: nullCell)
                    }
                }
            }

            // Clear out remaining cells or fragments could remain;
            wrappedLines[destLineIndex].replacePackedCells(
                start: destCol, end: newCols, fill: nullCell)
            Buffer.clearReflowedWrapsAfterGaps (Array (wrappedLines [0...destLineIndex]), cols: newCols)

            // Work backwards and remove any rows at the end that only contain null cells
            var countToRemove = 0
            var ix = wrappedLines.count-1
            
            while ix > 0 {
                defer { ix = ix - 1 }
                if ix > destLineIndex || wrappedLines [ix].getTrimmedLength () == 0 {
                    countToRemove += 1
                } else {
                    break
                }
            }

            if countToRemove > 0 {
                toRemove.append (y + wrappedLines.count - countToRemove) // index
                toRemove.append (countToRemove)
            }
            if !trackedOffsets.isEmpty {
                tracker?.move (trackedOffsets, to: wrappedLines.dropLast (countToRemove),
                               lengths: newLengths)
            }

            y += wrappedLines.count - 1
        }

        return toRemove
    }
    
    @discardableResult
    func reflowWider (_ oldCols: Int, _ oldRows: Int, _ newCols: Int, _ newRows: Int,
                      tracker: BufferCellTracker? = nil, adjustViewport: Bool = true) -> [Int]
    {
        let toRemove = getLinesToRemove(
            oldCols: oldCols, newCols: newCols, bufferAbsoluteY: yBase + y,
            nullCell: PackedCell(), tracker: tracker)
        
        //print ("Lines to remove: \(toRemove) \(toRemove.count)")
        if toRemove.count > 0 {
            // Create new layout
            let layout = CircularList<Int> (maxLength: lines.count)
            layout.makeEmpty = { line in 0 }

            // First iterate through the list and get the actual indexes to use for rows
            var nextToRemoveIndex = 0
            var nextToRemoveStart = toRemove [nextToRemoveIndex]
            var countRemovedSoFar = 0

            var i = 0
            while i < lines.count {
                if nextToRemoveStart == i {
                    nextToRemoveIndex += 1
                    let countToRemove = toRemove [nextToRemoveIndex]

                    i += countToRemove - 1
                    countRemovedSoFar += countToRemove

                    nextToRemoveStart = Int.max
                    if nextToRemoveIndex < toRemove.count - 1 {
                        nextToRemoveIndex += 1
                        nextToRemoveStart = toRemove [nextToRemoveIndex]
                    }
                } else {
                    layout.push (i)
                }
                i += 1
            }

            // Apply the new layout
            let newLayoutLines = CircularBufferLineList (maxLength: lines.count)
            newLayoutLines.owner = self
            for i in 0..<layout.count {
                  newLayoutLines.push (lines [layout [i]])
            }
                  
            // Rearrange the list
            for i in 0..<newLayoutLines.count {
                  lines [i] = newLayoutLines [i]
            }
            lines.count = layout.count
            
            if adjustViewport {
                // adjust viewport
                var viewportAdjustments = countRemovedSoFar
                while viewportAdjustments > 0 {
                    viewportAdjustments -= 1
                    if yBase == 0 {
                        if y > 0 {
                            y -= 1
                        }
        
                        if lines.count < newRows {
                            // Add an extra row at the bottom of the viewport
                            lines.push(makeBlankLine(cols: newCols,
                                                     packedBlank: PackedCell()))
                        }
                    } else {
                        if yDisp == yBase {
                            yDisp -= 1
                        }
                        yBase -= 1
                    }
                }
                savedY = max (savedY - countRemovedSoFar, 0)
            }
        }
        return toRemove
    }
    
    // Gets the new line lengths for a given wrapped line. The purpose of this function it to pre-
    // compute the wrapping points since wide characters may need to be wrapped onto the following line.
    // This function will return an array of numbers of where each line wraps to, the resulting array
    // will only contain the values `newCols` (when the line does not end with a wide character) and
    // `newCols - 1` (when the line does end with a wide character), except for the last value which
    // will contain the remaining items to fill the line.
    // Calling this with a `newCols` value of `1` will lock up.
    func getNewLineLengths (wrappedLines: [BufferLine] , oldCols: Int, newCols: Int) -> [Int]
    {
        var newLineLengths : [Int] = []

        var cellsNeeded = 0
        for i in 0..<wrappedLines.count {
               cellsNeeded += getWrappedLineTrimmedLength (wrappedLines, i, oldCols)
        }

        // Use srcCol and srcLine to find the new wrapping point, use that to get the cellsAvailable and
        // linesNeeded
        var srcCol = 0;
        var srcLine = 0;
        var cellsAvailable = 0;
        while cellsAvailable < cellsNeeded {
               if cellsNeeded - cellsAvailable < newCols {
                       // Add the final line and exit the loop
                       newLineLengths.append (cellsNeeded - cellsAvailable)
                       break;
               }

               srcCol += newCols
               // A new row can take the rest of more than one old row: the
               // widening reflow uses these lengths for the wrap causes.
               while srcLine < wrappedLines.count {
                       let oldTrimmedLength = getWrappedLineTrimmedLength (wrappedLines, srcLine, oldCols)
                       if srcCol <= oldTrimmedLength {
                               break
                       }
                       srcCol -= oldTrimmedLength
                       srcLine += 1
               }

               let endsWithWide = srcLine < wrappedLines.count &&
                                  wrappedLines [srcLine].getWidth(index: srcCol - 1) == 2
               if endsWithWide {
                       srcCol -= 1
               }

               let lineLength = endsWithWide ? newCols - 1 : newCols
               newLineLengths.append (lineLength)
               cellsAvailable += lineLength
        }

        return newLineLengths
    }

    struct InsertionSet {
        var lines: [BufferLine]
        var start: Int
        var isNull: Bool
        public static func Null () -> InsertionSet { InsertionSet (lines: [], start: 0, isNull: true) }
    }
    
    func reflowNarrower (_ oldCols: Int, _ oldRows: Int, _ newCols: Int, _ newRows: Int,
                         tracker: BufferCellTracker? = nil, adjustViewport: Bool = true)
    {
        // Gather all BufferLines that need to be inserted into the Buffer here so that they can be
        // batched up and only committed once
        var toInsert : [InsertionSet] = []
        var countToInsert = 0

        // Go backwards as many lines may be trimmed and this will avoid considering them
        var y = lines.count-1
        while y >= 0 {
            defer { y -= 1 }
            // Check whether this line is a problem or not, if not skip it
            var nextLine = lines [y]
            let lineLength = nextLine.getTrimmedLength ()
            if !nextLine.isWrapped && lineLength <= newCols {
                continue
            }

            // Gather wrapped lines and adjust y to be the starting line
            var wrappedLines : [BufferLine] = []
            wrappedLines.append (nextLine)
            while nextLine.isWrapped && y > 0 {
                y -= 1
                nextLine = lines [y]
                wrappedLines.insert (nextLine, at: 0)
            }

            // If these lines contain the cursor don't touch them, the program will handle fixing up
            // wrapped lines with the cursor
            let absoluteY = yBase + self.y

            if absoluteY >= y && absoluteY < y + wrappedLines.count {
                // These rows keep their cells, and the resize then cuts
                // them. A row that loses text does not continue on the next
                // row for link lookup.
                for i in 1..<max (wrappedLines.count, 1)
                    where wrappedLines [i - 1].getTrimmedLength () > newCols {
                    wrappedLines [i].clearScreenEdgeWrap ()
                }
                continue
            }

            let softSeams = softSeamOffsets (of: wrappedLines, cols: oldCols)
            let lastLineLength = wrappedLines [wrappedLines.count - 1].getTrimmedLength ()
            let destLineLengths = getNewLineLengths (wrappedLines: wrappedLines, oldCols: oldCols, newCols: newCols)
            if destLineLengths.count == 0 {
                continue
            }
            let trackedOffsets = tracker?.textOffsets (in: wrappedLines) {
                getWrappedLineTrimmedLength (wrappedLines, $0, oldCols)
            } ?? []
            let linesToAdd = destLineLengths.count - wrappedLines.count

            var trimmedLines: Int
            if yBase == 0 && self.y != lines.count - 1 {
                // If the top section of the buffer is not yet filled
                trimmedLines = max (0, self.y - lines.maxLength + linesToAdd)
            } else {
                trimmedLines = max (0, lines.count - lines.maxLength + linesToAdd)
            }

            // Add the new lines
            var newLines : [BufferLine] = []
            let paragraphBidiState = wrappedLines[0].bidiState
            if linesToAdd > 0 {
                for _ in 0..<linesToAdd {
                    let newLine = getBlankLine(packedBlank: PackedCell(), isWrapped: true)
                    newLine.bidiState = paragraphBidiState
                    newLines.append (newLine)
                }
            }

            if newLines.count > 0 {
                toInsert.append (InsertionSet (lines: newLines, start: y + wrappedLines.count + countToInsert, isNull: false))
                
                countToInsert += newLines.count
            }
            for l in newLines {
                wrappedLines.append (l)
            }
            Buffer.setReflowedWrapCauses (wrappedLines, lengths: destLineLengths, softSeams: softSeams)
            for line in wrappedLines {
                line.bidiState = paragraphBidiState
            }

            // Copy buffer data to new locations, this needs to happen backwards to do in-place
            var destLineIndex = destLineLengths.count - 1 // Math.floor(cellsNeeded / newCols)
            var destCol = destLineLengths [destLineIndex] // cellsNeeded % newCols;
            if destCol == 0 {
                destLineIndex -= 1
                destCol = destLineLengths [destLineIndex]
            }

            var srcLineIndex = wrappedLines.count - linesToAdd - 1
            var srcCol = lastLineLength
            // The lengths come from the line contents. Keep each copy inside
            // both lines, and stop when there is no destination line.
            while srcLineIndex >= 0 && destLineIndex >= 0 {
                srcCol = min (srcCol, wrappedLines [srcLineIndex].count)
                destCol = min (destCol, wrappedLines [destLineIndex].count)
                let cellsToCopy = min (srcCol, destCol)
                wrappedLines [destLineIndex].copyFrom (wrappedLines [srcLineIndex], srcCol: srcCol - cellsToCopy, dstCol: destCol - cellsToCopy, len: cellsToCopy)
                destCol -= cellsToCopy
                if destCol == 0 {
                    destLineIndex -= 1
                    if destLineIndex >= 0 {
                        destCol = destLineLengths [destLineIndex]
                    }
                }

                srcCol -= cellsToCopy
                if srcCol == 0 {
                    srcLineIndex -= 1
                    let wrappedLinesIndex = max (srcLineIndex, 0)
                    srcCol = getWrappedLineTrimmedLength (wrappedLines, wrappedLinesIndex, oldCols)
                }
            }

            // Null out the end of the line ends if a wide character wrapped to the following line
            for i in 0..<min (wrappedLines.count, destLineLengths.count) {
                if destLineLengths [i] < newCols && destLineLengths [i] < wrappedLines[i].count {
                    wrappedLines[i].setPackedCell(
                        PackedCell(),
                        at: destLineLengths[i])
                }
            }
            Buffer.clearReflowedWrapsAfterGaps (wrappedLines, cols: newCols)
            if !trackedOffsets.isEmpty {
                tracker?.move (trackedOffsets, to: wrappedLines, lengths: destLineLengths)
            }

            if adjustViewport {
                // Adjust viewport as needed
                var viewportAdjustments = linesToAdd - trimmedLines
                while viewportAdjustments > 0 {
                    viewportAdjustments -= 1
                    if yBase == 0 {
                        if self.y < newRows - 1 {
                            self.y += 1
                            let removed = lines.pop ()
                            tracker?.lineRemovedAtBottom (removed)
                        } else if yBase < lines.maxLength - newRows {
                            yBase += 1
                            yDisp += 1
                        }
                    } else {
                        // Ensure ybase does not exceed its maximum value
                        if yBase < min (lines.maxLength, lines.count + countToInsert) - newRows {
                            if yBase == yDisp {
                                yDisp += 1
                            }

                            yBase += 1
                        }
                    }
                }

                savedY = min (savedY + linesToAdd, yBase + newRows - 1)
            }
        }

        if !adjustViewport && countToInsert > 0 {
            // Keep all reflowed rows intact until `resizePreservingOccupiedRows` pops
            // trailing unused rows and applies cursor-priority bottom trimming before
            // enforcing the final scrollback limit.
            let needed = lines.count + countToInsert
            if needed > lines.maxLength {
                lines.maxLength = needed
            }
        }
        rearrange (toInsert, countToInsert)
    }

    func rearrange (_ toInsert: [InsertionSet], _ countToInsert: Int)
    {
        // Rearrange lines in the buffer if there are any insertions, this is done at the end rather
        // than earlier so that it's a single O(n) pass through the buffer, instead of O(n^2) from many
        // costly calls to CircularList.splice.
        if toInsert.count > 0 {
            // Record buffer insert events and then play them back backwards so that the indexes are
            // correct
            // let insertEvents : [Int] = []

            // Record original lines so they don't get overridden when we rearrange the list
            let originalLines = CircularBufferLineList (maxLength: lines.maxLength)
            originalLines.owner = self
            for i in 0..<lines.count {
                originalLines.push (lines [i])
            }

            let originalLinesLength = lines.count

            var originalLineIndex = originalLinesLength - 1
            var nextToInsertIndex = 0
            var nextToInsert = toInsert [nextToInsertIndex]
            lines.count = min (lines.maxLength, lines.count + countToInsert)
        
            var countInsertedSoFar = 0
            var i = min (lines.maxLength - 1, originalLinesLength + countToInsert - 1)
            while i >= 0 {
                defer { i = i-1 }
                if !nextToInsert.isNull && nextToInsert.start > originalLineIndex + countInsertedSoFar {
                        // Insert extra lines here, adjusting i as needed
                    for nexti in (0..<nextToInsert.lines.count).reversed() {
                        if i < 0 {
                            // if we reflow and the content has to be scrolled back past the beginning
                            // of the buffer then we end up loosing those lines
                            break
                        }
                        lines [i] = nextToInsert.lines [nexti]
                        i -= 1
                    }

                    i += 1

                    countInsertedSoFar += nextToInsert.lines.count
                    if nextToInsertIndex < toInsert.count - 1 {
                        nextToInsertIndex += 1
                       nextToInsert = toInsert [nextToInsertIndex]
                    } else {
                        nextToInsert = InsertionSet.Null ()
                    }
                } else {
                    lines [i] = originalLines [originalLineIndex]
                    originalLineIndex -= 1
                }
            }
        }
    }
    
    func reflow (_ newCols: Int, _ newRows: Int, tracker: BufferCellTracker? = nil)
    {
        if cols == newCols {
            return
        }
        // iterate through rows, ignore the last one as it cannot be wrapped

        if newCols > cols {
            reflowWider (cols, rows, newCols, newRows, tracker: tracker)
        } else {
            reflowNarrower (cols, rows, newCols, newRows, tracker: tracker)
        }
        recalculateLinesWithImagesCount()
    }
    
#if !SWIFTTERM_EMBEDDED
    private static let dumpSequence = Locked(0)

    func dump ()
    {
        let sequence = Buffer.dumpSequence.withLock { sequence in
            defer { sequence += 1 }
            return sequence
        }
        var str = ""
        str += "xDisp=\(xDisp), yDisp=\(yDisp), xBase=\(xBase), yBase=\(yBase)\n"
        str += "scrollTop=\(scrollTop) scrollBottom=\(scrollBottom)\n"
        str += "count=\(lines.count) maxLength=\(lines.maxLength)\n"
        for i in 0..<_lines.getArray().count {
            var txt: String
            if let r = _lines.getArray()[i] {
                txt = r.debugDescription.replacingOccurrences(of: "\u{0}", with: " ")
            } else {
                txt = "<empty>"
            }
            let flag = i >= yDisp ? ">>" : "  "
            let istr = String(i).leftPadding(toLength: 3, withPad: "0")
            let cstr = String(_lines.debugGetCyclicIndex(i)).leftPadding(toLength: 3, withPad: "0")
            str += "[\(istr):\(cstr)]\(flag)\(txt)\n"
        }
        let file = "/Users/miguel/Downloads/Logs/dump-\(sequence)"
        do {
            try str.write(to: URL.init (fileURLWithPath: file), atomically: false, encoding: .utf8)

        } catch {
            print ("Could not log the dump() contents to \(file)")
        }
    }
#endif
    
    @inline(__always)
    var allowsBulkInsert: Bool { !bulkInsertBlocked }

    /// Bulk-inserts ASCII characters (all width-1, non-combining).
    /// Returns number of bytes consumed. Returns 0 if insert mode or
    /// character protection is active.
    func insertAsciiRun(_ bytes: ArraySlice<UInt8>, styleID: UInt16,
                        payloadCode: UInt16) -> Int {
        guard allowsBulkInsert else { return 0 }
        let semanticCode = CellArena.semanticContentCode(for: semanticContent)
        // `&-`: cols is at least 1, and the overflow check costs
        // instructions on each call.
        let marginRight = marginMode ? _marginRight : _cols &- 1
        // As xterm: a cursor right of the right margin writes to the last
        // column of the line. After a wrap the cursor is inside the margins.
        var right = _x > marginRight ? _cols &- 1 : marginRight
        if pendingWrap {
            // With DECAWM reset, the scalar path overwrites the last cell.
            guard wraparound else { return 0 }
            pendingWrap = false
            let screenEdge = _x == _cols &- 1
            right = marginRight
            wrapCursorToNextLine(screenEdge: screenEdge)
        }
        var idx = bytes.startIndex
        while true {
            let available = right - _x + 1
            let runLen = min(available, bytes.endIndex - idx)
            let row = _lines[_y + _yBase]
            clearTextOverwrittenImagesFromLine(row)
            row.setPackedAsciiRun(bytes, sourceStart: idx, count: runLen, at: _x,
                                  styleID: styleID, payloadCode: payloadCode,
                                  semanticContentCode: semanticCode)
            idx += runLen
            if runLen < available {
                _x += runLen
                break
            }
            // The run fills the line. See the Span version.
            if idx == bytes.endIndex || !wraparound {
                _x = right
                pendingWrap = true
                break
            }
            let screenEdge = right == _cols &- 1
            right = marginRight
            wrapCursorToNextLine(screenEdge: screenEdge)
        }
        return idx - bytes.startIndex
    }

    /// Bulk-inserts borrowed ASCII characters (all width-1, non-combining).
    /// Returns the number of bytes consumed. Returns 0 if insert mode or
    /// character protection is active.
    func insertAsciiRun(_ bytes: Span<UInt8>, styleID: UInt16,
                        payloadCode: UInt16) -> Int {
        guard allowsBulkInsert else { return 0 }
        let semanticCode = CellArena.semanticContentCode(for: semanticContent)
        // `&-`: cols is at least 1, and the overflow check costs
        // instructions on each call.
        let marginRight = marginMode ? _marginRight : _cols &- 1
        // As xterm: a cursor right of the right margin writes to the last
        // column of the line. After a wrap the cursor is inside the margins.
        var right = _x > marginRight ? _cols &- 1 : marginRight
        if pendingWrap {
            // With DECAWM reset, the scalar path overwrites the last cell.
            guard wraparound else { return 0 }
            pendingWrap = false
            let screenEdge = _x == _cols &- 1
            right = marginRight
            wrapCursorToNextLine(screenEdge: screenEdge)
        }
        var consumed = 0
        while true {
            let available = right - _x + 1
            let runLength = min(available, bytes.count - consumed)
            // Borrow the line from its slot. The subscript copies the line
            // and costs a retain and a release for each run.
            let x = _x
            _lines.withLine(_y + _yBase) { row in
                clearTextOverwrittenImagesFromLine(row)
                row.setPackedAsciiRun(bytes, sourceStart: consumed, count: runLength,
                                      at: x, styleID: styleID, payloadCode: payloadCode,
                                      semanticContentCode: semanticCode)
            }
            consumed += runLength
            if runLength < available {
                _x += runLength
                break
            }
            // The run fills the line. When more bytes follow, wrap now and
            // do not store the flag: two more stores after the row fill
            // stall on the full store buffer.
            if consumed == bytes.count || !wraparound {
                _x = right
                pendingWrap = true
                break
            }
            let screenEdge = right == _cols &- 1
            right = marginRight
            wrapCursorToNextLine(screenEdge: screenEdge)
        }
        return consumed
    }

    /// Moves the cursor to the left margin of the next line for an
    /// autowrap: scrolls at the bottom of the scroll region, else marks the
    /// next line as wrapped. The caller clears ``pendingWrap``.
    ///
    /// `screenEdge` is true when the cursor was on the last column of the
    /// screen. As in Ghostty's `printWrap`, only that wrap can be recorded as
    /// a full-width wrap. A wrap at an internal right margin is not one. A
    /// wrap to a left margin after column 0 is also not one: the cells left
    /// of the margin are not part of the text.
    @inline(__always)
    func wrapCursorToNextLine(screenEdge: Bool) {
        var cause: BufferLine.WrapCause = screenEdge ? .screenEdge : .soft
        if marginMode {
            _x = _marginLeft
            if _x != 0 { cause = .soft }
        } else {
            _x = 0
        }
        if _y >= _scrollBottom {
            // Below the scroll region the cursor stays on its line, and the
            // new line of the region does not continue it.
            if _y != _scrollBottom { cause = .soft }
            scroll(cause)
        } else {
            let paragraphBidiState = _lines[_y + _yBase].bidiState
            _y += 1
            _lines.withLine(_y + _yBase) { line in
                line.wrapCause = cause
                line.bidiState = paragraphBidiState
            }
        }
    }

    /// Ends the full-width wrap from `row` (an index into `lines`) to the
    /// row after it. This is Ghostty's `cursorResetWrap`: each command that
    /// changes the end of a row calls it (EL, ED, ECH, ICH, DCH, and a
    /// character printed in insert mode), because the text of the row then
    /// does not continue on the next row. `isWrapped` does not change, so
    /// reflow keeps the paragraph.
    @inline(__always)
    func resetScreenEdgeWrap(after row: Int) {
        let next = row + 1
        if next < _lines.count {
            _lines.withLine(next) { $0.clearScreenEdgeWrap() }
        }
    }

    /// `resetScreenEdgeWrap(after:)` for the row that contains the cursor.
    @inline(__always)
    func resetScreenEdgeWrapAfterCursorRow() {
        resetScreenEdgeWrap(after: _y + _yBase)
    }

    /// Inserts scalars of width 1 or 2 (`widths`) and wraps as
    /// `insertCharacter` does. `columns` is the sum of `widths`. Returns how
    /// many scalars it inserted; the caller inserts the rest with the scalar
    /// path.
    func insertScalarRun(_ scalars: UnsafeBufferPointer<UInt32>, widths: UnsafeBufferPointer<UInt8>,
                         columns: Int, styleID: UInt16, payloadCode: UInt16) -> Int {
        guard allowsBulkInsert else { return 0 }
        precondition(widths.count == scalars.count)
        var remainingColumns = columns
        let semanticCode = CellArena.semanticContentCode(for: semanticContent)
        let left = marginMode ? _marginLeft : 0
        let marginRight = marginMode ? _marginRight : _cols - 1
        var consumed = 0

        while consumed < scalars.count {
            let width = Int(widths[consumed])
            precondition(width == 1 || width == 2)
            // As xterm: a cursor right of the right margin writes to the
            // last column of the line.
            var right = _x > marginRight ? _cols - 1 : marginRight
            // The scalar fallback owns the behavior when the complete region
            // cannot hold one glyph. Do not change the cursor before the fallback.
            guard right - left + 1 >= width else { break }
            // A pending wrap, or a wide glyph on the last column.
            if pendingWrap || _x + width - 1 > right {
                guard wraparound else { break }
                let screenEdge = _x == _cols - 1 && (pendingWrap || cursorRowTextReachesLastColumn())
                pendingWrap = false
                right = marginRight
                wrapCursorToNextLine(screenEdge: screenEdge)
            }
            // The scalars that fit on this row from the cursor. A remainder of
            // one width needs no pass over `widths`.
            let remaining = scalars.count - consumed
            var end: Int
            var column: Int
            if remainingColumns == remaining || remainingColumns == remaining * 2 {
                let fit = min(remaining, (right - _x + 1) / width)
                end = consumed + fit
                column = _x + fit * width
            } else {
                end = consumed
                column = _x
                while end < scalars.count && column + Int(widths[end]) - 1 <= right {
                    column += Int(widths[end])
                    end += 1
                }
            }
            guard end > consumed else { break }
            remainingColumns -= column - _x
            let row = _lines[_y + _yBase]
            clearTextOverwrittenImagesFromLine(row)
            row.setPackedScalarRun(
                scalars, widths: widths, sourceStart: consumed, count: end - consumed,
                columns: column - _x, at: _x, styleID: styleID,
                payloadCode: payloadCode, semanticContentCode: semanticCode)
            // A run that fills the line keeps the cursor on its last cell,
            // with a wrap pending.
            if column > right {
                _x = right
                pendingWrap = true
            } else {
                _x = column
            }
            consumed = end
        }
        return consumed
    }

    /// Returns false when it dropped the character and wrote no cell.
    @discardableResult
    func insertCharacter(_ inputCell: PackedCell) -> Bool {
        // D.1: stamp the OSC 133 role once, here at the insertion funnel, from
        // the buffer's own classification. No caller can forget to stamp, and
        // during ordinary output `semanticContent` is `.none` (a no-op).
        var cell = inputCell.replacingSemanticContentCode(
            CellArena.semanticContentCode(for: semanticContent))
        if characterProtection {
            cell = cell.replacingProtection(true)
        }
        var chWidth = Int(cellArena.width(for: cell))
        
        let marginRight = marginMode ? _marginRight : _cols - 1
        // As xterm: a cursor right of the right margin writes to the last
        // column of the line.
        var right = _x > marginRight ? _cols - 1 : marginRight
        // A pending wrap goes first. With DECAWM reset it is only cancelled,
        // and the character overwrites the last cell (xterm `dotext`).
        // A wide character that does not fit on the last column wraps with
        // DECAWM set, and is dropped with DECAWM reset (as xterm and Ghostty).
        // TODO: needs a global min terminal width of 2
        if pendingWrap || _x + chWidth - 1 > right {
            let wasPending = pendingWrap
            pendingWrap = false
            if wraparound {
                let screenEdge = _x == _cols - 1 && (wasPending || cursorRowTextReachesLastColumn())
                right = marginRight
                // Scrolls, or marks the existing line (for example in the
                // initial viewport) as a wrapped line.
                wrapCursorToNextLine(screenEdge: screenEdge)
                // row changed, get it again
            } else if _x + chWidth - 1 > right {
                return false
            }
        }
        // A wide glyph in a region of one column on the last column has no
        // cell for its tail, also after the wrap. Drop it, as with DECAWM
        // reset: a head without a tail makes the line seem one cell longer
        // than it is, and reflow then reads past the line.
        if _x + chWidth > _cols {
            return false
        }
        let bufferRow = _lines[_y+_yBase]

        // insert mode: move characters to right
        if insertMode {
            resetScreenEdgeWrapAfterCursorRow()
            let empty = cellArena.pack(styleID: cell.styleID, scalar: 0,
                                       widthState: .narrow)!
            // right shift cells according to the width
            bufferRow.insertPackedCells(pos: _x, n: chWidth,
                                        rightMargin: marginMode ? _marginRight : _cols - 1,
                                        fill: empty)
        }

        // Write current char to buffer and advance cursor.
        clearTextOverwrittenImagesFromLine(bufferRow)
        bufferRow.repairSeamsForWrite(at: _x, width: chWidth)
        bufferRow.setPackedCell(cell, at: _x)
        var last = _x

        // fullwidth char - also set next cell to placeholder stub and advance cursor
        // for graphemes bigger than fullwidth we can simply loop to zero
        // we already made sure above, that buffer.x + chWidth will not overflow right
        if chWidth > 1 {
            let packedWideEmpty = cellArena.pack(
                styleID: cell.styleID, scalar: 0, widthState: .spacerTail,
                payloadCode: cell.payloadCode,
                semanticContentCode: cell.semanticContentCode,
                isProtected: characterProtection)!
            chWidth -= 1
            while chWidth != 0 && last + 1 < _cols {
                last += 1
                bufferRow.setPackedCell(packedWideEmpty, at: last)
                chWidth -= 1
            }
        }
        // A write that reaches the last column keeps the cursor on it, with
        // a wrap pending (also with DECAWM reset, as xterm). A wide glyph in a
        // region of one column puts its tail past the margin; the cursor then
        // goes after the tail, as before the flag existed.
        if last == right || last + 1 >= _cols {
            _x = last
            pendingWrap = true
        } else {
            _x = last + 1
        }
        return true
    }
    
#if !SWIFTTERM_EMBEDDED
    func dumpConsole ()
    {
        let debugBuffer = self
        for y in 0..<debugBuffer._lines.maxLength {
            let flag = y == debugBuffer.yDisp ? "D" : " "
            let yb   = y == debugBuffer.yBase ? "B" : " "
            let istr = String(y).leftPadding(toLength: 3, withPad: "0")
            let cstr = String(debugBuffer._lines.debugGetCyclicIndex(y)).leftPadding(toLength: 3, withPad: "0")
        
            print ("[\(istr):\(cstr)]\(flag)\(yb) \(debugBuffer._lines.getArray() [y].debugDescription)")
        }
    }    
#endif

    /// OSC 22 state is separate for the normal and alternate screens. Keep cold
    /// state last so it does not move the fields read by the parse/render paths.
    var mousePointerShapes: [MousePointerShape?] = []
}
