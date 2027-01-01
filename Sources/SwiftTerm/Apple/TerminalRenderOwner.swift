//
//  TerminalRenderOwner.swift
//  SwiftTerm
//
//  Owns the mutable snapshot and Metal renderer used by one terminal view.
//

#if !SWIFTTERM_EMBEDDED
#if os(macOS) || os(iOS) || os(visionOS) || os(macCatalyst)
import Foundation
import CoreGraphics

/// The value inputs that one frame preparation consumes.
private struct FramePreparationRequest: Sendable {
    let viewState: FrameViewState
    let pendingSize: FrameTerminalSize?
    /// The size generation when the request took `pendingSize`.
    let sizeGeneration: UInt64
    let notifyAccessibility: Bool
#if os(macOS)
    let updateScroller: Bool
#endif
}

/// Publishes main-actor and parser frame inputs to the render thread.
///
/// This type stores values only. The render thread takes one value request,
/// releases `state`, and only then enters the render owner and terminal
/// locks. Callbacks running under `TerminalLock` (such as scroll and buffer
/// switches on macOS) may call `requestScrollerUpdate()`, so `state` must
/// never acquire `TerminalLock`, `session`, `renderState`, or
/// `RenderLoop.frameLock` — it nests only the leaf `sizeGeneration` lock,
/// keeping the lock order acyclic.
///
/// The size generation has a lock of its own. The frame reads it while it
/// holds the terminal lock, and nothing holds that lock while it takes
/// another one, so it adds no lock order.
final class TerminalRenderMailbox: Sendable {
    private struct State {
        var latestViewState: FrameViewState?
        var pendingSize: FrameTerminalSize?
        var suppressAccessibility = false
        var blinkRows: [Int] = []
#if os(macOS)
        var updateScroller = false
#endif
    }

    private let state = Locked(State())
    private let sizeGeneration = Locked<UInt64>(0)

    func publish (_ viewState: FrameViewState) {
        state.withLock { $0.latestViewState = viewState }
    }

    func queueSize (cols: Int, rows: Int) {
        state.withLock {
            $0.pendingSize = FrameTerminalSize(cols: cols, rows: rows)
        }
    }

    /// Drops the counts ``queueSize(cols:rows:)`` left for the next frame:
    /// a resize applied at once has measured the frame since, and the next
    /// frame would otherwise put the old counts back.
    ///
    /// A frame on the render loop can already have taken the counts. This
    /// also starts a new size generation, and that frame does not apply
    /// counts it took in an older one (``sizeGenerationIsCurrent(_:)``).
    func dropQueuedSize () {
        state.withLock { state in
            state.pendingSize = nil
            sizeGeneration.withLock { $0 &+= 1 }
        }
    }

    /// Whether no resize was applied at once after a request took its counts
    /// in `generation`. The frame calls this with the terminal lock held.
    func sizeGenerationIsCurrent (_ generation: UInt64) -> Bool {
        sizeGeneration.withLock { $0 == generation }
    }

    func setAccessibilityNotification (_ shouldNotify: Bool) {
        state.withLock { $0.suppressAccessibility = !shouldNotify }
    }

#if os(macOS)
    func requestScrollerUpdate () {
        state.withLock { $0.updateScroller = true }
    }
#endif

    func publishBlinkRows (_ rows: [Int]) {
        state.withLock { $0.blinkRows = rows }
    }

    func currentBlinkRows () -> [Int] {
        state.withLock { $0.blinkRows }
    }

    fileprivate func takeRequest (viewState explicitViewState: FrameViewState? = nil)
        -> FramePreparationRequest?
    {
        state.withLock { state in
            guard let viewState = explicitViewState ?? state.latestViewState else {
                return nil
            }
#if os(macOS)
            let request = FramePreparationRequest(
                viewState: viewState,
                pendingSize: state.pendingSize,
                sizeGeneration: sizeGeneration.withLock { $0 },
                notifyAccessibility: !state.suppressAccessibility,
                updateScroller: state.updateScroller)
#else
            let request = FramePreparationRequest(
                viewState: viewState,
                pendingSize: state.pendingSize,
                sizeGeneration: sizeGeneration.withLock { $0 },
                notifyAccessibility: !state.suppressAccessibility)
#endif
            state.pendingSize = nil
            state.suppressAccessibility = false
#if os(macOS)
            state.updateScroller = false
#endif
            return request
        }
    }
}

/// A copied inspection value used by tests and diagnostics.
struct TerminalRenderSnapshotInspection: Sendable {
    let rowTexts: [String]
    let rowRevisions: [UInt64]
    let cols: Int
    let selectionActive: Bool
    let selectedRows: [Int]
    /// The search match columns of each visible row.
    var searchMatchRows: [[Range<Int>]] = []
}

/// Retains one terminal session after the lifecycle lock is released.
///
/// The references are immutable. Their mutable terminal state is accessed only
/// while `terminalLock` is held. The session never leaves the owner API.
private final class TerminalRenderSession {
    let terminal: Terminal
    let selection: SelectionService
    let search: SearchService
    let snapshot = TerminalSnapshot()

    init(terminal: Terminal, selection: SelectionService, search: SearchService) {
        self.terminal = terminal
        self.selection = selection
        self.search = search
    }
}

/// State used only by the render domain. Parser and value APIs never take this
/// lock.
private struct TerminalRenderState {
#if canImport(MetalKit)
    var renderer: MetalTerminalRenderer?
#endif
}

#if canImport(MetalKit)
/// The installed renderer, for the uses that do not need the render domain.
///
/// The render domain is held for a whole frame, and on the detached path that
/// once included the wait in `nextDrawable()`, up to a second when drawables
/// are scarce (a full-screen window). Every use here touches only what the
/// renderer synchronizes itself: its counters (its own lock), the cursor blink
/// controller (main actor) and its immutable `Sendable` surface. So a
/// keystroke's blink reset or a diagnostics read never waits for a frame.
private struct InstalledMetalRenderer {
    let renderer: MetalTerminalRenderer
    let needsExternalDraw: Bool
}
#endif

private struct PendingSynchronizedOutputWatchdogUpdate: Sendable {
    let active: Bool
    let generation: UInt64
}

/// The single owner of mutable frame state for one terminal view.
///
/// The lifecycle lock publishes a stable session reference and is released
/// before parsing or rendering. Terminal mutation uses the fair
/// `TerminalLock`. Snapshot and renderer mutation belongs to the active render
/// executor. The lock order is:
///
/// `RenderLoop.frameLock -> render domain -> session lifecycle lock
/// -> TerminalLock`.
///
/// The installed-renderer lock is a leaf: it is taken alone or inside the
/// render domain, and nothing is taken while it is held. No drawable is waited
/// for inside the render domain on the render loop (``renderMetal(frame:)``).
final class TerminalRenderOwner: Sendable {
    let mailbox = TerminalRenderMailbox()
    let synchronizedOutputWatchdog = SynchronizedOutputWatchdog()
    private let session = Locked<TerminalRenderSession?>(nil)
    private let publishedVisibility = Locked(TerminalVisibility.potentiallyVisible)
    private let renderState = Locked(TerminalRenderState())
#if canImport(MetalKit)
    /// Written only inside the render domain, together with `renderState`.
    private let installedMetalRenderer = Locked<InstalledMetalRenderer?>(nil)
#endif
    // Geometry calls outside feed can leave an inactive update pending. If no
    // feed follows, the stale event is harmless because Terminal checks both
    // the active flag and generation before it clears the mode.
    private let pendingSynchronizedOutputWatchdogUpdate =
        Locked<PendingSynchronizedOutputWatchdogUpdate?>(nil)

    deinit {
        synchronizedOutputWatchdog.invalidate()
    }

    func synchronizedOutputWatchdogHandler()
        -> @Sendable (Bool, UInt64) -> Void
    {
        let pendingUpdate = pendingSynchronizedOutputWatchdogUpdate
        return { active, generation in
            pendingUpdate.withLock {
                $0 = PendingSynchronizedOutputWatchdogUpdate(
                    active: active, generation: generation)
            }
        }
    }

    func invalidateSynchronizedOutputWatchdog() {
        synchronizedOutputWatchdog.invalidate()
    }

    @MainActor
    func attach (terminal: Terminal, selection: SelectionService,
                 search: SearchService) {
        let next = TerminalRenderSession(
            terminal: terminal, selection: selection, search: search)
        let retired = session.withLock { current -> TerminalRenderSession? in
            let retired = current
            current = next
            return retired
        }
        if retired.map({ $0.terminal !== terminal }) ?? true {
            pendingSynchronizedOutputWatchdogUpdate.withLock { $0 = nil }
        }
        synchronizedOutputWatchdog.attach(terminal: terminal)
        let visibility = publishedVisibility.withLock { $0 }
        terminal.terminalLock.withLock {
            terminal.setTerminalVisibility(visibility)
        }
        // Release the old service graph after the lifecycle lock. A service
        // deinitializer can enter TerminalLock to unregister itself.
        withExtendedLifetime(retired) {}
    }

    private func currentSession() -> TerminalRenderSession? {
        session.withLock { $0 }
    }

    private func takePendingSynchronizedOutputWatchdogUpdate()
        -> PendingSynchronizedOutputWatchdogUpdate?
    {
        pendingSynchronizedOutputWatchdogUpdate.withLock {
            let update = $0
            $0 = nil
            return update
        }
    }

    private func applySynchronizedOutputWatchdogUpdate(
        _ update: PendingSynchronizedOutputWatchdogUpdate?,
        timeout: TimeInterval
    ) {
        guard let update else { return }
        synchronizedOutputWatchdog.update(
            active: update.active,
            generation: update.generation,
            timeout: timeout)
    }

    private func withRenderState<Result>(
        _ body: (inout TerminalRenderState) throws -> Result
    ) rethrows -> Result {
#if DEBUG
        if let terminal = currentSession()?.terminal {
            precondition(!terminal.terminalLock.isLockedByCurrentThread,
                         "The render domain cannot be entered under TerminalLock")
        }
#endif
        return try renderState.withLock(body)
    }

    /// Feeds one parser batch while this owner retains all mutable terminal
    /// services. The caller wraps this transaction in a frame-signal dirty
    /// hold without retaining a view.
    func feed (bytes: ArraySlice<UInt8>) -> Bool? {
        feedTransaction { terminal in
            terminal.feed(buffer: bytes)
        }
    }

    /// Feeds one borrowed parser batch. The parse finishes before this method
    /// returns, so the caller can release the source storage after the call.
    func feed(borrowedBytes: Span<UInt8>) -> Bool? {
        feedTransaction { terminal in
            terminal.feedBorrowed(borrowedBytes)
        }
    }

    /// Text variant of ``feed(bytes:)``.
    func feed (text: String) -> Bool? {
        feedTransaction { terminal in
            terminal.feed(text: text)
        }
    }

    private func feedTransaction(_ body: (Terminal) -> Void) -> Bool? {
        guard let session = currentSession() else { return nil }
        let terminal = session.terminal
        let result = terminal.terminalLock.withLock {
            session.search.invalidate()
            let selectedContent = session.selection.captureSelectedContent()
            body(terminal)
            if let selectedContent {
                session.selection.clearIfSelectedContentChanged(from: selectedContent)
            }
            return (
                active: terminal.synchronizedOutputActive,
                timeout: terminal.synchronizedOutputTimeoutSeconds,
                update: takePendingSynchronizedOutputWatchdogUpdate())
        }
        applySynchronizedOutputWatchdogUpdate(result.update, timeout: result.timeout)
        return result.active
    }

    /// Registers user input under the same owner and terminal locks as feed.
    func registerUserInput(_ bytes: [UInt8]) {
        guard let terminal = currentSession()?.terminal else { return }
        precondition(!terminal.terminalLock.isLockedByCurrentThread,
                     "Input cannot be sent from a terminal callback")
        terminal.terminalLock.withLock {
            terminal.registerUserInput(bytes[...])
        }
    }

    func mouseEventBytes(button: Int, release: Bool, motion: Bool, shift: Bool, meta: Bool,
                         control: Bool, col: Int, row: Int,
                         pixelX: Int?, pixelY: Int?) -> [UInt8]? {
        switch button {
        case 0, 1, 2, 4, 5, 6, 7: break
        default: return nil
        }
        guard col >= 0, row >= 0, col <= Int.max - 33, row <= Int.max - 33,
              pixelX.map({ $0 >= 0 && $0 < Int.max }) ?? true,
              pixelY.map({ $0 >= 0 && $0 < Int.max }) ?? true,
              let session = currentSession() else { return nil }
        let terminal = session.terminal
        precondition(!terminal.terminalLock.isLockedByCurrentThread,
                     "Mouse input cannot be sent from a terminal callback")
        return terminal.terminalLock.withLock {
            let flags = terminal.encodeButton(button: button, release: release,
                                               shift: shift, meta: meta, control: control)
                + (motion && !release ? 32 : 0)
            return terminal.mouseEventBytes(buttonFlags: flags, x: col, y: row,
                                            pixelX: pixelX ?? col, pixelY: pixelY ?? row)
        }
    }

    func dimensions() -> TerminalDimensions {
        guard let terminal = currentSession()?.terminal else {
            return TerminalDimensions(cols: 0, rows: 0)
        }
        return terminal.terminalLock.withLock {
            TerminalDimensions(cols: terminal.cols, rows: terminal.rows)
        }
    }

    func inputStateSnapshot() -> TerminalInputStateSnapshot? {
        currentSession()?.terminal.inputStateSnapshot()
    }

    func contentSnapshot(region: TerminalContentRegion,
                         buffer: Terminal.BufferKind = .active) -> TerminalContentSnapshot? {
        currentSession()?.terminal.contentSnapshot(region: region, buffer: buffer)
    }

    func keyboardEnhancementFlags() -> KittyKeyboardFlags {
        guard let terminal = currentSession()?.terminal else {
            return []
        }
        return terminal.terminalLock.withLock {
            terminal.keyboardEnhancementFlags
        }
    }

    func visibleRowsText(_ rows: Range<Int>) -> [String] {
        guard let terminal = currentSession()?.terminal else { return [] }
        return terminal.terminalLock.withLock {
            let buffer = terminal.displayBuffer
            let screen = 0..<max(0, terminal.rows)
            return rows.clamped(to: screen).compactMap { row -> String? in
                let lineIndex = buffer.yDisp + row
                guard lineIndex >= 0, lineIndex < buffer.lines.count else { return nil }
                return terminal.displayText(
                    buffer: buffer, line: lineIndex, columns: terminal.cols)
            }
        }
    }

    func bufferData(kind: Terminal.BufferKind,
                    encoding: String.Encoding) -> Data {
        guard let terminal = currentSession()?.terminal else { return Data() }
        return terminal.terminalLock.withLock {
            terminal.getBufferAsData(kind: kind, encoding: encoding)
        }
    }

    func setCursorStyle(_ style: CursorStyle) {
        guard let terminal = currentSession()?.terminal else { return }
        terminal.terminalLock.withLock {
            terminal.setCursorStyle(style)
        }
    }

    func setDefaultCursorStyle(_ style: CursorStyle) {
        guard let terminal = currentSession()?.terminal else { return }
        terminal.terminalLock.withLock {
            terminal.setDefaultCursorStyle(style)
        }
    }

    func updateColorScheme(_ colorScheme: TerminalColorScheme, notify: Bool) {
        guard let terminal = currentSession()?.terminal else { return }
        terminal.terminalLock.withLock {
            terminal.updateColorScheme(colorScheme, notify: notify)
        }
    }

    func notifyColorScheme() {
        guard let terminal = currentSession()?.terminal else { return }
        terminal.terminalLock.withLock {
            terminal.notifyColorScheme()
        }
    }

    func setTerminalVisibility(_ visibility: TerminalVisibility) {
        publishedVisibility.withLock { $0 = visibility }
        guard let terminal = currentSession()?.terminal else { return }
        terminal.terminalLock.withLock {
            terminal.setTerminalVisibility(visibility)
        }
    }

    func stateSnapshot() -> TerminalViewStateSnapshot {
        guard let terminal = currentSession()?.terminal else {
            return TerminalViewStateSnapshot(
                dimensions: TerminalDimensions(cols: 0, rows: 0),
                cursor: Position(col: 0, row: 0),
                viewportRow: 0,
                bracketedPasteMode: false,
                currentBidiState: .default,
                bidiArrowKeySwap: false,
                cursorStyle: .blinkBlock,
                ansi256PaletteStrategy: .base16Lab,
                visibleRows: [])
        }
        return terminal.terminalLock.withLock {
                let buffer = terminal.displayBuffer
                let visibleRows = (0..<terminal.rows).compactMap { row
                    -> TerminalVisibleRowSnapshot? in
                    let lineIndex = buffer.yDisp + row
                    guard lineIndex >= 0, lineIndex < buffer.lines.count else {
                        return nil
                    }
                    let line = buffer.lines[lineIndex]
                    let text = terminal.displayText(
                        buffer: buffer, line: lineIndex, columns: terminal.cols)
                    return TerminalVisibleRowSnapshot(
                        row: row,
                        text: text,
                        isWrapped: line.isWrapped,
                        bidiState: line.bidiState,
                        cellWidths: (0..<terminal.cols).map {
                            Int(line[$0].width)
                        })
                }
                return TerminalViewStateSnapshot(
                    dimensions: TerminalDimensions(
                        cols: terminal.cols, rows: terminal.rows),
                    cursor: Position(col: buffer.x, row: buffer.y),
                    viewportRow: buffer.yDisp,
                    bracketedPasteMode: terminal.bracketedPasteMode,
                    currentBidiState: terminal.currentBidiState,
                    bidiArrowKeySwap: terminal.bidiArrowKeySwap,
                    cursorStyle: terminal.options.cursorStyle,
                    ansi256PaletteStrategy: terminal.ansi256PaletteStrategy,
                    visibleRows: visibleRows)
        }
    }

    func semanticPromptRow(searchingUpward: Bool) -> Int? {
        guard let terminal = currentSession()?.terminal else { return nil }
        return terminal.terminalLock.withLock {
            guard !terminal.isCurrentBufferAlternate else { return nil }
            let buffer = terminal.buffer
            let start = buffer.yDisp
            if searchingUpward {
                guard start > 0 else { return nil }
                for row in stride(from: start - 1, through: 0, by: -1) {
                    if buffer.semanticRowOpensPrompt(row) {
                        return row
                    }
                }
            } else if start + 1 < buffer.lines.count {
                for row in (start + 1)..<buffer.lines.count {
                    if buffer.semanticRowOpensPrompt(row) {
                        return row
                    }
                }
            }
            return nil
        }
    }

    func semanticCommandOutputRows(forPromptAt promptRow: Int?) -> ClosedRange<Int>? {
        guard let terminal = currentSession()?.terminal else { return nil }
        return terminal.terminalLock.withLock {
            guard !terminal.isCurrentBufferAlternate else { return nil }
            return terminal.buffer.semanticCommandOutputRows(forPromptAt: promptRow)
        }
    }

    func ansi256PaletteStrategy() -> Ansi256PaletteStrategy {
        guard let terminal = currentSession()?.terminal else { return .base16Lab }
        return terminal.terminalLock.withLock {
            terminal.ansi256PaletteStrategy
        }
    }

    func setAnsi256PaletteStrategy(_ strategy: Ansi256PaletteStrategy) {
        guard let terminal = currentSession()?.terminal else { return }
        terminal.terminalLock.withLock {
            terminal.ansi256PaletteStrategy = strategy
            terminal.updateFullScreen()
        }
    }

    func maximumBidiParagraphRows() -> Int {
        guard let terminal = currentSession()?.terminal else { return 1 }
        return terminal.terminalLock.withLock {
            terminal.options.maximumBidiParagraphRows
        }
    }

    func setMaximumBidiParagraphRows(_ rows: Int) {
        guard let terminal = currentSession()?.terminal else { return }
        terminal.terminalLock.withLock {
            terminal.options.maximumBidiParagraphRows = max(1, rows)
            terminal.updateFullScreen()
        }
    }

    /// Prepares and draws one detached-surface frame. Only the checked main
    /// effects value leaves the render owner.
    func renderPublishedFrame () -> MainFrameEffects? {
        guard let request = mailbox.takeRequest() else { return nil }
        guard let prepared = prepareFrame(request) else { return nil }
#if canImport(MetalKit)
        if prepared.needsMetalDisplay && metalNeedsExternalDraw {
            renderMetal()
        }
#endif
        return prepared.mainEffects
    }

    /// `afterTakingRequest` runs between the moment the frame takes its
    /// inputs and the moment it takes the terminal lock. Tests use it to put
    /// main-thread work in that gap, where the render loop can be preempted.
    @MainActor
    func prepareFrame (viewState: FrameViewState,
                       afterTakingRequest: (() -> Void)? = nil)
        -> TerminalView.PreparedFrame?
    {
        guard let request = mailbox.takeRequest(viewState: viewState) else { return nil }
        afterTakingRequest?()
        return prepareFrame(request)
    }

#if os(macOS)
    /// The view rectangle that Core Graphics draws again for the screen
    /// rows `rows`. It includes one more row below, or the bottom margin
    /// when `rows` ends at the last row.
    private static func dirtyRegion (rows: ClosedRange<Int>, terminalRows: Int,
                                     viewState: FrameViewState) -> CGRect {
        let cellHeight = viewState.cellDimension.height
        let width = viewState.viewBounds.width
        let dirtyRegion = CGRect(
            x: 0,
            y: viewState.viewFrameHeight -
                (cellHeight + CGFloat(rows.upperBound) * cellHeight),
            width: width,
            height: CGFloat(rows.count) * cellHeight)
        if rows.upperBound == terminalRows - 1 {
            return CGRect(
                x: 0, y: 0, width: width,
                height: dirtyRegion.height + dirtyRegion.origin.y)
        }
        let newY = max(0, dirtyRegion.origin.y - cellHeight)
        return CGRect(
            x: 0, y: newY, width: width,
            height: dirtyRegion.maxY - newY)
    }
#endif

    private func prepareFrame (_ request: FramePreparationRequest)
        -> TerminalView.PreparedFrame?
    {
        withRenderState { renderState in
        guard let session = currentSession() else { return nil }
        let terminal = session.terminal
#if canImport(MetalKit)
        let renderer = renderState.renderer
        let metalActive = renderer != nil
#else
        let metalActive = false
#endif

        var update: TerminalView.PreparedFrame? = terminal.terminalLock.withLock {
            // A resize applied at once after this request took its counts
            // measured a newer frame. Do not put the old counts back.
            let pendingSize = mailbox.sizeGenerationIsCurrent(request.sizeGeneration)
                ? request.pendingSize
                : nil
            let resizedTo = applyPendingSize(
                pendingSize,
                cellPixelWidth: request.viewState.cellPixelWidth,
                cellPixelHeight: request.viewState.cellPixelHeight,
                terminal: terminal,
                selection: session.selection, search: session.search)
            let capturedScrollPosition = Self.scrollPosition(terminal)
#if os(macOS)
            let scrollerState = (request.updateScroller || resizedTo != nil)
                ? Self.scrollerState(terminal)
                : nil
#endif
            let selectionState = SnapshotSelectionState(selection: session.selection)
            guard session.snapshot.refresh(
                terminal: terminal,
                viewState: request.viewState,
                selection: selectionState,
                search: session.search,
                deferBidiTypesetting: true) == .refreshed else {
                guard let resizedTo else { return nil }
                var frozen = TerminalView.PreparedFrame(
                    region: nil,
                    rangeChanged: nil,
                    notifyAccessibility: false,
                    needsMetalDisplay: metalActive,
                    cursor: session.snapshot.cursor,
                    cursorRowCount: session.snapshot.rowCount,
                    scrollPosition: capturedScrollPosition)
                frozen.resizedTo = (cols: resizedTo.cols, rows: resizedTo.rows)
#if os(macOS)
                frozen.scroller = scrollerState
                frozen.mainEffects.selection = selectionState
#endif
                return frozen
            }

            let buffer = terminal.displayBuffer
            var result: TerminalView.PreparedFrame
            if let (rowStart, rowEnd) = terminal.getUpdateRange() {
                terminal.clearUpdateRange()
                let changed = request.viewState.notifyUpdateChanges
                    ? (start: rowStart, end: rowEnd)
                    : nil
                let region: CGRect

#if os(macOS)
                var redrawStart = rowStart
                var redrawEnd = rowEnd
                if !buffer.lines.isEmpty, rowStart >= 0, rowEnd >= rowStart,
                   rowEnd < terminal.rows {
                    let maxRow = buffer.lines.count - 1
                    let absoluteStart = max(0, min(buffer.yDisp + rowStart, maxRow))
                    let absoluteEnd = max(
                        absoluteStart,
                        min(buffer.yDisp + rowEnd, maxRow))
                    let dependencies = TerminalBidi.renderingDependencyRange(
                        rows: absoluteStart...absoluteEnd,
                        buffer: buffer,
                        maximumRows: terminal.options.maximumBidiParagraphRows)
                    redrawStart = max(0, dependencies.lowerBound - buffer.yDisp)
                    redrawEnd = min(
                        terminal.rows - 1,
                        dependencies.upperBound - buffer.yDisp)
                }

                // A change of search highlights or of detected links can be
                // on rows that have no new content. The update range reports
                // only content, so the region gets these rows but
                // `rangeChanged` does not.
                if let matchRows = session.snapshot.highlightChangedRows {
                    redrawStart = min(redrawStart, matchRows.lowerBound)
                    redrawEnd = max(redrawEnd, matchRows.upperBound)
                }

                if buffer.yDisp != buffer.yBase {
                    region = request.viewState.viewBounds
                } else {
                    region = Self.dirtyRegion(
                        rows: redrawStart...max(redrawStart, redrawEnd),
                        terminalRows: terminal.rows, viewState: request.viewState)
                }
#else
                region = request.viewState.viewBounds
#endif
                session.snapshot.cgRegion = region
                session.snapshot.rangeChanged = changed
                result = TerminalView.PreparedFrame(
                    region: region,
                    rangeChanged: changed,
                    notifyAccessibility: request.notifyAccessibility,
                    needsMetalDisplay: metalActive,
                    cursor: session.snapshot.cursor,
                    cursorRowCount: session.snapshot.rowCount,
                    scrollPosition: capturedScrollPosition)
            } else if session.snapshot.appearanceChanged ||
                        session.snapshot.highlightChangedRows != nil {
#if os(macOS)
                let region: CGRect
                if !session.snapshot.appearanceChanged, buffer.yDisp == buffer.yBase,
                   let matchRows = session.snapshot.highlightChangedRows {
                    region = Self.dirtyRegion(rows: matchRows, terminalRows: terminal.rows,
                                              viewState: request.viewState)
                } else {
                    region = request.viewState.viewBounds
                }
#else
                let region = request.viewState.viewBounds
#endif
                session.snapshot.cgRegion = region
                session.snapshot.rangeChanged = nil
                result = TerminalView.PreparedFrame(
                    region: region,
                    rangeChanged: nil,
                    notifyAccessibility: false,
                    needsMetalDisplay: metalActive,
                    cursor: session.snapshot.cursor,
                    cursorRowCount: session.snapshot.rowCount,
                    scrollPosition: capturedScrollPosition)
            } else {
                let changed = request.viewState.notifyUpdateChanges
                    ? (start: buffer.yDisp + buffer.y, end: buffer.yDisp + buffer.y)
                    : nil
                session.snapshot.cgRegion = nil
                session.snapshot.rangeChanged = changed
                result = TerminalView.PreparedFrame(
                    region: nil,
                    rangeChanged: changed,
                    notifyAccessibility: false,
                    needsMetalDisplay: metalActive,
                    cursor: session.snapshot.cursor,
                    cursorRowCount: session.snapshot.rowCount,
                    scrollPosition: capturedScrollPosition)
            }
            result.resizedTo = resizedTo.map { (cols: $0.cols, rows: $0.rows) }
            // A small margin puts the frame after the retry time.
            result.mainEffects.searchRetryDelay = session.snapshot.takeSearchRetryDelay().map {
                TimeInterval($0) / 1_000_000_000 + 0.02
            }
#if os(macOS)
            result.scroller = scrollerState
            result.mainEffects.selection = selectionState
#endif
            return result
        }

        guard update != nil else { return nil }
        session.snapshot.completePendingBidi()
        update?.cursor = session.snapshot.cursor
        let blinkRows = Self.blinkRows(in: session.snapshot)
        mailbox.publishBlinkRows(blinkRows)
        update?.blinkRows = blinkRows
#if canImport(MetalKit)
        prepareMetalSnapshot(renderer: renderer, snapshot: session.snapshot)
#endif
        return update
        }
    }

    private func applyPendingSize (
        _ pending: FrameTerminalSize?,
        cellPixelWidth: Int,
        cellPixelHeight: Int,
        terminal: Terminal,
        selection: SelectionService?,
        search: SearchService?
    ) -> FrameTerminalSize? {
        guard let pending else {
            terminal.updatePixelGeometry(
                cellWidth: cellPixelWidth,
                cellHeight: cellPixelHeight)
            return nil
        }
        guard pending.cols != terminal.cols || pending.rows != terminal.rows else {
            terminal.updatePixelGeometry(
                cellWidth: cellPixelWidth,
                cellHeight: cellPixelHeight)
            return nil
        }
        let interval = Profiling.begin(.frameResize)
        defer { interval.end("cols=%d", pending.cols) }
        selection?.active = false
        terminal.resize(
            cols: pending.cols,
            rows: pending.rows,
            cellWidth: cellPixelWidth,
            cellHeight: cellPixelHeight)
        search?.invalidate()
        return pending
    }

    private static func scrollPosition (_ terminal: Terminal) -> Double {
        let buffer = terminal.displayBuffer
        if terminal.isDisplayBufferAlternate || buffer.yDisp <= 0 {
            return 0
        }
        let maximum = buffer.lines.count - buffer.rows
        if buffer.yDisp >= maximum {
            return 1
        }
        return Double(buffer.yDisp) / Double(maximum)
    }

#if os(macOS)
    static func scrollerState (_ terminal: Terminal)
        -> TerminalView.ScrollerState
    {
        let buffer = terminal.displayBuffer
        let canScroll = !terminal.isDisplayBufferAlternate &&
            buffer.hasScrollback && buffer.lines.count > buffer.rows
        let thumb: CGFloat
        if terminal.isDisplayBufferAlternate {
            thumb = 0
        } else if buffer.lines.isEmpty {
            thumb = 1
        } else {
            thumb = max(CGFloat(buffer.rows) / CGFloat(buffer.lines.count), 0.01)
        }
        return TerminalView.ScrollerState(
            isEnabled: canScroll,
            doubleValue: scrollPosition(terminal),
            knobProportion: thumb)
    }
#endif

    private static func blinkRows (in snapshot: TerminalSnapshot) -> [Int] {
        var result: [Int] = []
        for (index, row) in snapshot.rows.enumerated() {
            let limit = min(snapshot.cols, row.line.count)
            if (0..<limit).contains(where: {
                row.line.packedAttribute(at: $0).style.contains(.blink)
            }) {
                result.append(snapshot.firstRow + index)
            }
        }
        return result
    }

    @MainActor
    func withSnapshotForDrawing (
        viewState: FrameViewState,
        _ body: (TerminalSnapshot, SnapshotRenderContext) -> Void
    ) {
        withRenderState { _ in
            guard let snapshot = currentSession()?.snapshot else { return }
            let context = snapshot.renderContext ??
                SnapshotRenderContext(viewState: viewState, snapshot: snapshot)
            body(snapshot, context)
        }
    }

    @MainActor
    func withUpdatedCursor (
        viewState: FrameViewState,
        _ body: (SnapshotCursor?, Int) -> Void
    ) {
        withRenderState { _ in
            guard let session = currentSession() else {
                body(nil, 0)
                return
            }
            let terminal = session.terminal
            _ = terminal.terminalLock.withLock {
                session.snapshot.refresh(
                    terminal: terminal,
                    viewState: viewState,
                    selection: SnapshotSelectionState(selection: session.selection),
                    search: session.search)
            }
            body(session.snapshot.cursor, session.snapshot.rowCount)
        }
    }

    /// The visual column of a logical column on an absolute row, from the
    /// BiDi layout of the last snapshot. Returns `nil` when the snapshot has
    /// no BiDi layout for that row. It does not refresh the snapshot.
    func snapshotVisualColumn (absoluteRow: Int, logicalColumn: Int) -> Int? {
        withRenderState { _ in
            guard let layout = currentSession()?.snapshot.row(atAbsolute: absoluteRow)?.bidiLayout,
                  logicalColumn >= 0, logicalColumn < layout.logicalToVisualCol.count else {
                return nil
            }
            return layout.logicalToVisualCol[logicalColumn]
        }
    }

    func inspection () -> TerminalRenderSnapshotInspection {
        withRenderState { _ in
            guard let snapshot = currentSession()?.snapshot else {
                return TerminalRenderSnapshotInspection(
                    rowTexts: [], rowRevisions: [], cols: 0,
                    selectionActive: false, selectedRows: [])
            }
            let texts = snapshot.rows.map { row in
                var result = ""
                var column = 0
                while column < min(snapshot.cols, row.line.count) {
                    let cell = row.line.packedView(at: column)
                    result.append(contentsOf: row.text(at: column, cell: cell))
                    column += max(1, Int(cell.width))
                }
                return result
            }
            let selectedRows: [Int]
            if let context = snapshot.renderContext {
                selectedRows = (snapshot.firstRow..<(snapshot.firstRow + snapshot.rowCount))
                    .filter { context.selection.columns(forRow: $0) != nil }
            } else {
                selectedRows = []
            }
            return TerminalRenderSnapshotInspection(
                rowTexts: texts,
                rowRevisions: snapshot.rows.map(\.revision),
                cols: snapshot.cols,
                selectionActive: snapshot.style.selectionActive,
                selectedRows: selectedRows,
                searchMatchRows: snapshot.searchMatchRows)
        }
    }

#if canImport(MetalKit)
    @MainActor
    func installMetalRenderer (_ renderer: MetalTerminalRenderer,
                               needsExternalDraw: Bool) {
        withRenderState { state in
            precondition(state.renderer == nil,
                         "Install a Metal renderer only after removing the old renderer")
            setMetalRenderer(renderer, needsExternalDraw: needsExternalDraw, in: &state)
        }
    }

    @MainActor
    func replaceMetalRenderer (_ renderer: MetalTerminalRenderer,
                               needsExternalDraw: Bool) -> Bool {
        precondition(currentSession()?.terminal.terminalLock.isLockedByCurrentThread != true,
                     "Metal replacement cannot wait while the terminal lock is held")
        return withRenderState { state in
            guard state.renderer?.waitForIdle() != false else { return false }
            setMetalRenderer(renderer, needsExternalDraw: needsExternalDraw, in: &state)
            return true
        }
    }

    /// Changes the renderer inside the render domain and publishes it to the
    /// uses that do not take that domain.
    private func setMetalRenderer (_ renderer: MetalTerminalRenderer?,
                                   needsExternalDraw: Bool,
                                   in state: inout TerminalRenderState) {
        state.renderer = renderer
        installedMetalRenderer.withLock {
            $0 = renderer.map {
                InstalledMetalRenderer(renderer: $0, needsExternalDraw: needsExternalDraw)
            }
        }
    }

    private var installed: InstalledMetalRenderer? {
        installedMetalRenderer.withLock { $0 }
    }

    var hasMetalRenderer: Bool {
        installed != nil
    }

    var metalNeedsExternalDraw: Bool {
        installed?.needsExternalDraw == true
    }

    /// Called for every keystroke: it must never wait for a frame.
    @MainActor
    func resetMetalCursorBlinkAfterInput() {
        installed?.renderer.resetCursorBlinkAfterInput()
    }

    var metalHasPreparedSnapshot: Bool {
        withRenderState { $0.renderer?.hasPreparedSnapshot == true }
    }

    func refreshMetalSnapshot (viewState: FrameViewState) -> Bool {
        withRenderState { state in
            guard let session = currentSession(),
                  let renderer = state.renderer else { return false }
            let terminal = session.terminal
            _ = terminal.terminalLock.withLock {
                session.snapshot.refresh(
                    terminal: terminal,
                    viewState: viewState,
                    selection: SnapshotSelectionState(selection: session.selection),
                    search: session.search)
            }
            prepareMetalSnapshot(renderer: renderer, snapshot: session.snapshot)
            return session.snapshot.renderContext != nil
        }
    }

    /// Refreshes and completes one off-screen render while retaining exclusive
    /// ownership of the snapshot. Drawable acquisition happens after the
    /// terminal-lock transaction but before the owner releases its state.
    @MainActor
    func renderMetalSnapshot (viewState: FrameViewState,
                              renderer: MetalTerminalRenderer,
                              target: any MetalRenderTarget) -> Bool {
        withRenderState { _ in
            guard let session = currentSession() else { return false }
            let terminal = session.terminal
            _ = terminal.terminalLock.withLock {
                session.snapshot.refresh(
                    terminal: terminal,
                    viewState: viewState,
                    selection: SnapshotSelectionState(selection: session.selection),
                    search: session.search)
            }
            guard let context = session.snapshot.renderContext else { return false }
            renderer.prepareSnapshotForImmediateDraw(
                snapshot: session.snapshot,
                context: context)
            if target.needsExternalDrawCall {
                renderer.render()
            } else {
                guard let frame = target.acquireDrawableFrame() else {
                    renderer.discardPreparedSnapshot()
                    return false
                }
                renderer.render(frame: frame)
            }
            renderer.discardPreparedSnapshot()
            return true
        }
    }

    private func prepareMetalSnapshot (renderer: MetalTerminalRenderer?,
                                       snapshot: TerminalSnapshot) {
        guard let context = snapshot.renderContext else { return }
        renderer?.prepareSnapshotForImmediateDraw(
            snapshot: snapshot,
            context: context)
    }

    /// Draws the prepared snapshot. With no `frame`, a detached surface's
    /// drawable is acquired first, outside the render domain: `nextDrawable()`
    /// can block up to a second when drawables are scarce, and the main
    /// actor's own uses of the render domain must not wait behind it.
    func renderMetal (frame: MetalDrawableFrame? = nil) {
        if let frame {
            withRenderState { $0.renderer?.render(frame: frame) }
            return
        }
        guard let installed, let surface = installed.renderer.detachedSurface else {
            withRenderState { $0.renderer?.render() }
            return
        }
        // Do not wait for a drawable that the frame would discard: with no
        // prepared snapshot, or with a frame still in flight, there is
        // nothing to draw into it.
        let ready = withRenderState { state in
            guard let renderer = currentRenderer(installed.renderer, in: state) else {
                return false
            }
            return renderer.readyForDrawable()
        }
        guard ready else { return }
        let acquired = surface.acquireDrawableFrame()
        withRenderState { state in
            currentRenderer(installed.renderer, in: state)?.render(acquiredFrame: acquired)
        }
    }

    /// Returns `expected` if it is still the installed renderer. If the
    /// renderer changed while this frame was outside the render domain, the
    /// frame is dropped (its drawable belongs to the old surface) and the new
    /// renderer is asked for a frame, so the change that started this one is
    /// not lost.
    private func currentRenderer (_ expected: MetalTerminalRenderer,
                                  in state: TerminalRenderState) -> MetalTerminalRenderer? {
        if let renderer = state.renderer, renderer === expected {
            return renderer
        }
        state.renderer?.requestRedraw?()
        return nil
    }

    func discardPreparedMetalSnapshot () {
        withRenderState { $0.renderer?.discardPreparedSnapshot() }
    }

    @discardableResult
    func waitForMetalIdle () -> Bool {
        withRenderState { $0.renderer?.waitForIdle() ?? true }
    }

    @MainActor
    func removeMetalRenderer () -> Bool {
        precondition(currentSession()?.terminal.terminalLock.isLockedByCurrentThread != true,
                     "Metal teardown cannot wait while the terminal lock is held")
        return withRenderState { state in
            guard state.renderer?.waitForIdle() != false else { return false }
            setMetalRenderer(nil, needsExternalDraw: false, in: &state)
            return true
        }
    }

    var completedMetalRenders: Int {
        installed?.renderer.completedRenders ?? 0
    }

    var metalProfileCounters: MetalProfileCounters? {
        installed?.renderer.profileCounters
    }

    func resetMetalCounters () {
        installed?.renderer.resetRenderCounter()
    }
#endif
}
#endif

#endif // !SWIFTTERM_EMBEDDED
