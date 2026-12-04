//
//  Terminal.swift
//  SwiftTerm
//
//  Created by Miguel de Icaza on 3/27/19.
//  Copyright © 2019 Miguel de Icaza. All rights reserved.
//
// TODO: review every place that sets cursor to use setCursor
// TODO: audit every location to use restrictCursor

#if !SWIFTTERM_EMBEDDED
import Foundation
#endif

#if SWIFTTERM_EMBEDDED
public typealias TerminalData = [UInt8]
#else
public typealias TerminalData = Data
#endif

/// The light/dark preference represented by the terminal's current color palette.
///
/// This is reported to applications through the color-scheme notification protocol:
/// https://github.com/contour-terminal/contour/blob/master/docs/vt-extensions/color-palette-update-notifications.md
public enum TerminalColorScheme: Equatable {
    case dark
    case light
}

/**
 * The terminal delegate is a protocol that must be implemented by a class
 * that would provide a user interface for the terminal, and it is used by the
 * `Terminal` to notify of important changes on the underlying terminal
 */
public protocol TerminalDelegate: AnyObject {
    /**
     * Invoked to request that the cursor be shown
     */
    func showCursor (source: Terminal)

    /**
     * Invoked to request that the cursor be shown
     */
    func hideCursor (source: Terminal)

    /**
     * This method is invoked when the terminal needs to set the title for the window,
     * a UI toolkit would react by setting the terminal title in the window or any other
     * user visible element.
     *
     * The default implementation does nothing.
     */
    func setTerminalTitle (source: Terminal, title: String)

    /**
     * This method is invoked when the terminal needs to set the title for the minimized icon,
     * a UI toolkit would react by setting the terminal title in the icon or any other
     * user visible element
     *
     * The default implementation does nothing.
     */
    func setTerminalIconTitle (source: Terminal, title: String)

    /**
     * These are various commands that are sent by the client.  They are rare,
     * and if you do not know what to return, just return nil, the terminal
     * will return a suitable value.
     *
     * The response string needs to be suitable for the Xterm CSI Ps ; Ps ; Ps t command
     * see the WindowManipulationCommand enumeration for those that need to return values
     *
     * The default implementation does nothing.
     */
    @discardableResult
    func windowCommand (source: Terminal, command: Terminal.WindowManipulationCommand) -> [UInt8]?
    
    /**
     * This method is invoked when the terminal dimensions have changed in response
     * to an escape sequence that triggers a terminal resize, the user interface toolkit
     * should attempt to accomodate the new window size
     *
     * TODO: This is not wired up
     *
     * The default implementation does nothing.
     */
    func sizeChanged (source: Terminal)
    
    /**
     * Sends the byte data to the client connected to the terminal (in terminal emulation
     * documentation, this is the "host")
     */
    func send (source: Terminal, data: ArraySlice<UInt8>)
    
    // callbacks
    
    /// This method is invoked when the buffer changes from Normal to Alternate, or Alternate to Normal
    /// The default implementation does nothing.
    func bufferActivated (source: Terminal)

    /// Invoked when synchronized output mode is toggled on or off.
    /// The default implementation does nothing.
    func synchronizedOutputChanged (source: Terminal, active: Bool)

    func scheduleSynchronizedOutputTimeout (source: Terminal, afterMilliseconds: UInt32)
    
    /// Should raise the bell
    /// The default implementation does nothing.
    func bell (source: Terminal)
    
    /**
     * This is invoked when the selection has changed, or has been turned on.   The status is
     * available in `terminal.selection.active`, and the range relative to the buffer is
     * in `terminal.selection.start` and `terminal.selection.end`
     *
     * The default implementation does nothing.
     */
    func selectionChanged (source: Terminal)
    
    /**
     * This method should return `true` if operations that can read the buffer back should be allowed,
     * otherwise, return false.   This is useful to run some applications that attempt to checksum the
     * contents of the screen (unit tests)
     *
     * The default implementation returns `true`
     */
    func isProcessTrusted (source: Terminal) -> Bool

    /**
     * Returns the cell size in pixels, if known.
     *
     * The default implementation returns nil.
     */
    func cellSizeInPixels (source: Terminal) -> (width: Int, height: Int)?
    
    /**
     * This method is invoked when the `mouseMode` or `mouseShiftCapture` property has changed,
     * and gives the UI a chance to update any tracking capabilities that are required in the
     * toolkit or no longer required to provide the events, and the pointer it shows.
     *
     * The default implementation ignores the mouse change
     */
    func mouseModeChanged (source: Terminal)

    /// Whether the host can show `shape`. The default is false.
    /// Called on the terminal's processing thread with `terminalLock` held.
    /// It must not touch UI state.
    func supportsMousePointerShape(source: Terminal, shape: MousePointerShape) -> Bool

    /// The active screen's native pointer shape changed. The default does nothing.
    /// Copy `mousePointerShape` here and apply UI changes on the host's UI thread.
    func mousePointerShapeChanged(source: Terminal)
    
    /**
     * This method is invoked when a request to change the cursor style has been issued
     * by client application.
     */
    func cursorStyleChanged (source: Terminal, newStyle: CursorStyle)
    
    /**
     * This method is invoked when the client application has issued a command to report
     * its current working directory (this is done with the OSC 7 command).   The value can be
     * read by accessing the `hostCurrentDirectory` property.
     *
     * The default implementaiton does nothing.
     */
    func hostCurrentDirectoryUpdated (source: Terminal)
    
    /**
     * This method is invoked when the client application has issued a command to report
     * its current document (this is done with the OSC 6 command).   The value can be
     * read by accessing the `hostCurrentDocument` property.
     *
     * The default implementaiton does nothing.
     */
    func hostCurrentDocumentUpdated (source: Terminal)
    
    /**
     * This method is invoked when a color in the 0..255 palette has been redefined, if the
     * front-end keeps a cache or uses indexed rendering, it should update the color
     * with the new values.   If the value of idx is nil, this means all the ansi colors changed
     */
    func colorChanged (source: Terminal, idx: Int?)
    
    /**
     * The view should try to set the foreground color to the provided color
     */
    func setForegroundColor (source: Terminal, color: Color)
    
    /**
     * The view should try to set the background color to the provided color
     */
    func setBackgroundColor (source: Terminal, color: Color)
    
    /**
     * The view should try to set the cursor color to the provided color.   If color is nil, the view can use a default.
     */
    func setCursorColor (source: Terminal, color: Color?)
    
    /**
     * This should return the current foreground and background colors to
     * report.
     */
    func getColors (source: Terminal) -> (foreground: Color, background: Color)
    
    /**
     * This method is invoked when the client application (iTerm2) has issued a OSC 1337 and
     * SwiftTerm did not handle a handler for it.
     *
     * The default implementaiton does nothing.
     */
    func iTermContent (source: Terminal, content: ArraySlice<UInt8>)
    
    /**
     * This method is invoked when the client application has issued a OSC 52
     * to put data on the clipboard.
     *
     * - Parameters:
     *  - source: identifies the instance of the terminal that sent this request
     *  - content: the data to place on the clipboard
     * The default implementation does nothing.
     */
    func clipboardCopy(source: Terminal, content: TerminalData)
    
    /**
     * This method is invoked when the client application has issued an OSC 52
     * query to read the clipboard contents.
     *
     * Returning the clipboard data allows the terminal application to read it;
     * returning `nil` denies the request.  The host may use this callback to
     * prompt the user for confirmation before providing clipboard data.
     *
     * The default implementation returns `nil` (denying the request for security).
     *
     * - Parameter source: identifies the instance of the terminal that sent this request
     * - Returns: the current clipboard contents, or `nil` to deny the request
     */
    func clipboardRead(source: Terminal) -> TerminalData?

    /// Accept an asynchronous OSC 52 read. Return false to use clipboardRead.
    /// Complete an accepted read on the terminal host executor.
    /// The default preserves the synchronous delegate used by existing hosts.
    func clipboardReadRequest(source: Terminal, selection: String) -> Bool

    /**
     * Returns the active terminal-driver special bytes that must become spaces
     * during a text paste.
     *
     * SwiftTerm adds ``TerminalPasteControls/fixedDisallowedBytes`` separately.
     * Return only enabled `termios.c_cc` values in the C0 or DEL range. This
     * callback can run while `terminalLock` is held, so it must return quickly
     * and must not call back into the terminal.
     *
     * The default returns
     * ``TerminalPasteControls/approximateTerminalControlBytes``.
     */
    func terminalControlBytesForPaste(source: Terminal) -> Set<UInt8>

#if !SWIFTTERM_EMBEDDED
    /// Returns the OSC 5522 services that this host can serve completely.
    func kittyClipboardCapabilities(source: Terminal) -> KittyClipboardCapabilities

    /// Delivers one terminal-generated Kitty paste event.
    func kittyClipboardSendPasteEvent(source: Terminal, data: ArraySlice<UInt8>) -> Bool

    /// Requests the MIME types at one clipboard location.
    @discardableResult
    func kittyClipboardAvailableMimeTypes(
        source: Terminal,
        location: KittyClipboardLocation,
        completion: @escaping @Sendable ([String]?) -> Void
    ) -> Bool

    /// Reads one selected MIME representation on demand.
    ///
    /// The result distinguishes data, unavailable, denied, and busy. Empty
    /// data is a valid representation.
    @discardableResult
    func kittyClipboardRead(
        source: Terminal,
        location: KittyClipboardLocation,
        mimeType: String,
        completion: @escaping @Sendable (KittyClipboardReadResult) -> Void
    ) -> Bool

    /// Publishes every representation and alias of one write as one atomic
    /// clipboard update. The host must publish all of it or none of it.
    @discardableResult
    func kittyClipboardWrite(
        source: Terminal,
        location: KittyClipboardLocation,
        content: KittyClipboardWriteContent,
        completion: @escaping @Sendable (KittyClipboardWriteResult) -> Void
    ) -> Bool

    /// Requests user permission for a clipboard operation.
    @discardableResult
    func kittyClipboardRequestPermission(
        source: Terminal,
        request: KittyClipboardPermissionRequest,
        completion: @escaping @Sendable (KittyClipboardPermissionResult) -> Void
    ) -> Bool
#endif
    
    /**
     * Invoked when client application issues OSC 777 to show notification.
     *
     * The default implementation does nothing.
     * - Parameters:
     *  - source: identifies the instance of the terminal that sent this request
     *  - title: the title to show for the notification
     *  - body: the body of the notification
     */
    func notify(source: Terminal, title: String, body: String)

    /**
     * Invoked when the client application issues OSC 9;4 to report progress.
     *
     * The default implementation does nothing.
     * - Parameters:
     *  - source: identifies the instance of the terminal that sent this request
     *  - report: the parsed progress report
     */
    func progressReport(source: Terminal, report: Terminal.ProgressReport)

    /// Receives the current OSC 7501 records after a report or removal.
    /// The default implementation does nothing. The terminal lock is held
    /// when a host feeds or changes the terminal under that lock.
    func programStatusChanged(source: Terminal, records: [TerminalProgramStatus])
    
    /**
     * Invoked to create an image from an RGBA buffer at the current cursor position
     *
     * The default implementation does nothing.
     * - Parameters:
     *  - source: identifies the instance of the terminal that sent this request
     *  - bytes: Image buffer in RGBA format, using 8 bits per channel.
     *  - width: the width in pixels of the image
     *  - height: the height in pixels of the image
     */
    func createImageFromBitmap (source: Terminal, bytes: inout [UInt8], width: Int, height: Int)
    
    /**
     * Invoked to create an image from a byte blob that might be encoded in one of the various
     * compressed file formats (unlike the other option that gets an RGBA buffer already decoded).
     * It also included requests for the desired dimensions.
     * - Parameters:
     *  - source: identifies the instance of the terminal that sent this request
     *  - data: Binary blob containing the image data, which is typically encoded as a PNG or JPEG file
     *  - widthRequest: the width requested, it contains an enumeration describing what the request was
     *  - height: the height requested, it contains an enumeration describing what the request was
     *  - preserveAspectRatio: if set, one of the dimensions will track the hardcoded setting set for the other.
     */
    func createImage (source: Terminal, data: TerminalData, width: ImageSizeRequest, height: ImageSizeRequest, preserveAspectRatio: Bool)
}

/// Enumeration passed to the TerminalDelegate.createImage to configure
/// the desired values for width and height.
public enum ImageSizeRequest: Sendable {
    /// Make the best decision based on the image data
    case auto
    /// Occupy exactly the number of cells
    case cells(Int)
    /// Occupy exactly the pixels listed
    case pixels(Int)
    /// Occupy a percentange size relative to the dimension of the visible region
    case percent(Int)
}

public protocol TerminalImage {
    /// The width of the image in pixels
    var pixelWidth: Int { get }
    /// The height of the image in pixels
    var pixelHeight: Int { get }
    
    /// Column where the image was attached
    var col: Int { get set }
}

struct SynchronizedOutputWatchdogCounters {
    var armed = 0
    var rearmed = 0
    var cancelled = 0
    var fired = 0
}

/**
 * The `Terminal` class provides the terminal emulation engine, and can be used to feed data to the
 * terminal emulator.   Typically users will intereact with a higher-level implementation that provides a
 * UI toolkit-specific rendering and connects the input to the UI toolkit.
 *
 * A front-end would draw the contents of the terminal, and take input from the user, which is in turn
 * either mapped to one of the public APIs here, or if it is user input is passed to the `feed`  methods here.
 *
 * The terminal is also connected to a backend that is conneted to the client, and data from this
 * client is fed into the emulator by calling the `sendResponse method`
 *
 * The behavior of the terminal is configured by implementing the `TerminalDelegate` protocol
 * that is provided in the constructor call.
 */
open class Terminal {
    var programStatusStore = TerminalProgramStatusStore()
    public enum ProgressReportState: Int, Sendable {
        case remove = 0
        case set = 1
        case error = 2
        case indeterminate = 3
        case pause = 4
    }

    public struct ProgressReport: Equatable, Sendable {
        public let state: ProgressReportState
        public let progress: UInt8?

        public init(state: ProgressReportState, progress: UInt8?) {
            self.state = state
            self.progress = progress
        }
    }

    let MINIMUM_COLS = 2
    let MINIMUM_ROWS = 1

    /// Guards all mutable terminal state. Most `Terminal` methods do not
    /// acquire this lock themselves; callers that feed, render, or query the
    /// terminal synchronize through this object. Methods whose documentation
    /// says they copy state under one terminal lock acquire it themselves and
    /// must not be called while it is already held.
    public let terminalLock = TerminalLock()
    
    /// The current terminal columns (counting from 1)
    public var cols: Int { _cols }
    private(set) var _cols: Int = 80
    
    /// The current terminal rows (counting from 1)
    public var rows: Int { _rows }
    private(set) var _rows: Int = 25
    var tabStopWidth : Int = 8
    
    /// Terminal configuration options.
    /// Setup(isReset:) method should be called to apply changes
    public var options: TerminalOptions {
        get { _options }
        set { _options = newValue }
    }
    private var _options: TerminalOptions
    private let defaultCursorStyle: CursorStyle

    /// Accept OSC 8 hyperlinks. Changes take effect without a terminal reset.
    /// Implicit URL and path detection remain available when this is false.
    public var enableOsc8Hyperlinks: Bool {
        get { _options.enableOsc8Hyperlinks }
        set {
            guard _options.enableOsc8Hyperlinks != newValue else { return }
            _options.enableOsc8Hyperlinks = newValue
            if !newValue {
                activeHyperlink = nil
            }
            updateFullScreen()
        }
    }
    
    /// Answer DECRQCRA requests with the real checksum of the screen contents.
    /// Changes take effect at the next request.
    ///
    /// An application can use DECRQCRA to screen-scrape the terminal, so this is
    /// off in release builds by default. See
    /// ``TerminalOptions/enableRectangularAreaChecksum`` for the details.
    public var enableRectangularAreaChecksum: Bool {
        get { _options.enableRectangularAreaChecksum }
        set { _options.enableRectangularAreaChecksum = newValue }
    }

    // Selection services attached to this terminal.  The views own them; a
    // `SelectionService` owns its terminal, so this side must not retain, or the
    // two would form a cycle.
    //
    // This used to be an array of `weak` boxes, which was the single most
    // expensive weak reference left in the parser: on the profiled flood it cost
    // 1 155 ms of the parse thread — 551 ms `swift_weakLoadStrong`, 540 ms
    // `swift_weakCopyInit` (iterating copied each box) and 64 ms destroying
    // them — to notify a selection that was almost always inactive and returned
    // immediately. See Docs/io-cpu-profile.md §3.2(b) and §8.
    //
    // Two changes replace it. The registry no longer holds `weak`: entries are
    // `unowned(unsafe)` and `SelectionService.deinit` removes its own, so a slot
    // can never outlive its service. And `activeSelectionCount` lets the scroll
    // path skip the registry entirely in the overwhelmingly common case where
    // nothing is selected.
    private struct SelectionSlot {
#if SWIFTTERM_EMBEDDED
        let value: SelectionService
#else
        unowned(unsafe) let value: SelectionService
#endif
    }
    private var selections: [SelectionSlot] = []

    /// Number of attached selections currently reporting `active`. Maintained by
    /// ``SelectionService`` as its `_active` flag flips, and consulted before the
    /// scroll path touches ``selections`` at all.
    private var activeSelectionCount = 0

    /// Runs `body` under the terminal lock, unless this thread already holds it.
    ///
    /// Registration happens inside a `withLock` block (`AppleTerminalView` builds
    /// its `SelectionService` there), and that same assignment releases the
    /// previous service — so a `deinit` that unconditionally took the lock would
    /// deadlock on re-setup. The lock is a ticket lock and is not re-entrant.
    private func withSelectionRegistry (_ body: () -> Void)
    {
        if terminalLock.isLockedByCurrentThread {
            body ()
        } else {
            terminalLock.withLock (body)
        }
    }

    func register (selection: SelectionService)
    {
        withSelectionRegistry {
            guard !self.selections.contains (where: { $0.value === selection }) else {
                return
            }
            self.selections.append (SelectionSlot (value: selection))
            if selection._active {
                self.activeSelectionCount += 1
            }
        }
    }

    /// Removes a selection from the registry. Called from `SelectionService.deinit`,
    /// which is what makes the `unowned(unsafe)` slots safe: no slot survives its
    /// service.
    func unregister (selection: SelectionService)
    {
        withSelectionRegistry {
            guard let idx = self.selections.firstIndex (where: { $0.value === selection }) else {
                return
            }
            self.selections.remove (at: idx)
            if selection._active {
                self.activeSelectionCount -= 1
            }
        }
    }

    /// Called by ``SelectionService`` when its active state flips, so the scroll
    /// path can decide whether the registry is worth walking.
    func selectionActiveDidChange (nowActive: Bool)
    {
        activeSelectionCount += nowActive ? 1 : -1
    }

    /// Registry size, for tests. A slot outliving its service would be a
    /// use-after-free, so this is worth asserting on.
    var testingSelectionCount: Int { selections.count }

    /// Active-selection count, for tests. Drift here silently stops selections
    /// from tracking in-place scrolls.
    var testingActiveSelectionCount: Int { activeSelectionCount }

#if DEBUG
    /// Actual loop work for regression tests. Access under the terminal lock.
    private(set) var testingInsertLineIterations = 0
    private(set) var testingImplicitLinkCandidates = 0
#endif

    /// Notifies attached selections that `lines` rows were shifted up in place
    /// within the absolute row range `top...bottom`.
    func selectionsAdjustForInPlaceScroll (top: Int, bottom: Int, lines: Int)
    {
        // Hot path: every scrolled line lands here. An inactive selection would
        // return immediately from `adjustForInPlaceScroll` anyway, so the whole
        // walk is skippable when nothing is selected.
        guard activeSelectionCount > 0, lines != 0 else {
            return
        }
        let currentSelections = selections
        for entry in currentSelections {
            entry.value.adjustForInPlaceScroll (top: top, bottom: bottom, lines: lines)
        }
    }

    /// Notifies attached selections that rows `top...bottom` were shifted only
    /// within the columns `left...right` (margin mode).
    func selectionsInvalidateForColumnRestrictedScroll (top: Int, bottom: Int, left: Int, right: Int)
    {
        guard activeSelectionCount > 0 else {
            return
        }
        let currentSelections = selections
        for entry in currentSelections {
            entry.value.invalidateForColumnRestrictedScroll (top: top, bottom: bottom,
                                                              left: left, right: right)
        }
    }

    private func repairWideCellsForColumnRestrictedShift (row: Int)
    {
        let line = buffer.lines [row]
        line.repairWideSeam(at: buffer.marginLeft)
        line.repairWideSeam(at: buffer.marginRight + 1)
    }

    // The current buffers
    private var cellArena: CellArena
    // When the live buffers still pin the table, avoid rescanning them on
    // every input batch. Explicit history removal can lift the delay early.
    private(set) var styleReclamationRetryBytes = 0
    var normalBuffer, altBuffer: Buffer
    /**
     * Returns the active buffer (either the normal buffer or the alternative buffer)
     */
    public var buffer: Buffer { _buffer }
    private(set) var _buffer: Buffer

    /// Controls whether primary pointer clicks are routed to an active OSC 133
    /// semantic prompt. Views use this when deciding whether a click should
    /// take precedence over local selection, links, or ordinary mouse reports.
    public var semanticPromptClickBehavior: SemanticPromptClickBehavior = .enabled

    /// The click mode most recently advertised by the active buffer's OSC 133 shell.
    public var semanticPromptClickMode: SemanticPromptClickMode {
        buffer.semanticClickMode
    }

    /// How long DECSET 2026 may hold the display before the valve opens.
    ///
    /// Settable for tests only: one needs it short enough to observe inside a
    /// blocked main queue, another needs it long enough not to fire in the
    /// middle of an unrelated assertion. Both were timing-fragile against a
    /// fixed 1 s.
    var synchronizedOutputTimeoutSeconds: Double = 1.0
    public private(set) var synchronizedOutputActive: Bool = false
    private(set) var synchronizedOutputGeneration: UInt64 = 0
    private var synchronizedOutputWatchdogDirty = false
#if !SWIFTTERM_EMBEDDED
    private var synchronizedOutputTimeoutItem: TerminalEventWorkItem?
#if os(WASI)
    let hostEventQueue = TerminalCallbackQueue(label: "terminal-host-events")
#endif
#endif
    private(set) var synchronizedOutputWatchdogCounters = SynchronizedOutputWatchdogCounters()

    var displayBuffer: Buffer {
        buffer
    }

    var isDisplayBufferAlternate: Bool {
        isCurrentBufferAlternate
    }
    
    public var isCurrentBufferAlternate: Bool {
        buffer === altBuffer
    }
    
    // Whether the terminal is operating in application keypad mode
    var applicationKeypad : Bool = false
    
    // Whether the terminal is operating in application cursor mode
    public var applicationCursor : Bool = false

    /// Whether DEC reverse-screen mode (DECSCNM) is active.
    private(set) var reverseColors: Bool = false

    private struct KeyboardModeState: Sendable {
        var flags: KittyKeyboardFlags = []
        var stack: [KittyKeyboardFlags] = []
    }

    private static let keyboardModeStackLimit = 16
    private var keyboardModeNormal = KeyboardModeState()
    private var keyboardModeAlt = KeyboardModeState()

    public var keyboardEnhancementFlags: KittyKeyboardFlags {
        let mode = isCurrentBufferAlternate ? keyboardModeAlt : keyboardModeNormal
        return mode.flags
    }
    
    // You can ignore most of the defaults set here, the function
    // reset() will do that again
    var sendFocus: Bool = false

    /// BiDi state that new paragraphs receive.
    public var currentBidiState: BidiPresentationState { _currentBidiState }
    private(set) var _currentBidiState: BidiPresentationState = .default

    /// True when left and right cursor keys follow the resolved paragraph
    /// direction. Hosts can change this while the terminal is running. A reset
    /// restores `options.initialBidiArrowKeySwap`.
    public var bidiArrowKeySwap: Bool = false

    // These properties keep source compatibility with the first BiDi patch.
    public var bidiSupportEnabled: Bool { currentBidiState.supportMode == .implicit }
    public var bidiAutodetectDirection: Bool { currentBidiState.autodetectDirection }
    public var bidiRTLPreference: Bool { currentBidiState.fallbackDirection == .rightToLeft }
    public var bidiBoxMirroring: Bool { currentBidiState.boxMirroring }

    private var savedPrivateModes: [Int: Bool] = [:]
    var cursorHidden : Bool = false
    
    /// Controls the origin mode (DECOM), when set, the screen is limited to the top and bottom margins
    var originMode: Bool = false
    
    /// Controls whether it is possible to set left and right margin modes
    var marginMode: Bool = false
    
    var insertMode: Bool = false

    /// KAM (ANSI mode 2). SwiftTerm keeps and reports the mode, but does not
    /// lock the keyboard: an application must not be able to take the
    /// keyboard away from the user.
    var keyboardActionMode: Bool = false

    /// SRM (ANSI mode 12). When it is reset, the terminal echoes typed text
    /// locally. SwiftTerm keeps and reports the mode, but never echoes.
    var sendReceiveMode: Bool = true

    /// Backarrow Key Mode (DECBKM, private mode 67). When the application sets
    /// it, the backspace key sends BS (^H) instead of DEL.
    public private(set) var backarrowKeyMode: Bool = false
    
    /// The kind of protection that was selected last, as xterm's `protected_mode`.
    /// DECSCA selects `.dec` and SPA selects `.iso`.
    enum CharacterProtectionMode {
        case off, dec, iso
    }

    var characterProtectionMode: CharacterProtectionMode = .off

    /// Whether new characters are protected (DECSCA 1, or SPA up to EPA).
    var characterProtection: Bool = false

    var wraparound: Bool = false

    func setMarginMode(_ value: Bool) {
        marginMode = value
        normalBuffer.setMarginMode(value)
        altBuffer.setMarginMode(value)
    }

    func setInsertMode(_ value: Bool) {
        insertMode = value
        normalBuffer.setInsertMode(value)
        altBuffer.setInsertMode(value)
    }

    func setWraparound(_ value: Bool) {
        wraparound = value
        normalBuffer.setWraparound(value)
        altBuffer.setWraparound(value)
    }

    func setCharacterProtection(_ value: Bool) {
        characterProtection = value
        normalBuffer.setCharacterProtection(value)
        altBuffer.setCharacterProtection(value)
    }

    /// Indicates that the application has toggled bracketed paste mode, which means that when content is pasted into
    /// the terminal, the content will be wrapped in "ESC [ 200 ~" to start, and "ESC [ 201 ~" to end.
    public private(set) var bracketedPasteMode: Bool = false

    /// Tracks DECSET/DECRST private mode 1007 (Alternate Scroll Mode, xterm's "alternateScroll" resource).
    /// When true and the alternate screen buffer is active without an application mouse-tracking mode enabled,
    /// hosts are expected to translate scroll wheel input into cursor up/down key sequences instead of scrolling,
    /// so that full-screen apps that do not read the mouse (e.g. `less`, `vim` without `mouse=a`) still respond
    /// to the scroll wheel. SwiftTerm only tracks the mode's state here; translating wheel events is left to the
    /// host view, which can read this property to decide how to route them.
    /// xterm's own default for this resource is false; we default to true here to match modern terminals
    /// (e.g. Ghostty) that enable it out of the box.
    public private(set) var alternateScrollMode: Bool = true
    /// Whether the running application subscribed to unsolicited color-scheme updates with `CSI ? 2031 h`.
    public private(set) var colorSchemeUpdatesEnabled: Bool = false

    /// The light/dark preference represented by the current terminal palette, as reported to applications that
    /// query it (`CSI ? 996 n`). Defaults to `.dark`; hosts should call `updateColorScheme(_:)` once the initial
    /// palette is installed so a light terminal never reports the wrong preference.
    public private(set) var colorScheme: TerminalColorScheme = .dark
    
    private var charset: [UInt8:String]? = nil
    private var gCharsets: [[UInt8:String]?] = [CharSets.defaultCharset, nil, nil, nil]
    var gcharset: Int = 0
    /// Private mode 45. Since xterm 383, backspace and CUB wrap back only
    /// across rows that wrapped.
    var reverseWraparound: Bool = false
    /// Private mode 1045, which keeps the original mode 45: backspace and CUB
    /// wrap across any row, and from the top margin to the bottom margin.
    var reverseWraparoundExtended: Bool = false
#if SWIFTTERM_EMBEDDED
    var tdel: TerminalDelegate?
#else
    weak var tdel: TerminalDelegate?
#endif
    private var curAttr: Attribute = CharData.defaultAttr
    /// Arena identifier for `curAttr`. It changes only when SGR state changes.
    private var curStyleID: UInt16 = 0
    /// Erase state derived from `curAttr`, cached at the same boundary.
    private var currentEraseAttribute: Attribute = CharData.defaultAttr
    private var currentEraseBlankCell = PackedCell()
    private var currentEraseSpaceCell = PackedCell(rawValue: UInt64(32) << PackedCell.contentShift)
    var gLevel: UInt8 = 0
    var cursorBlink: Bool = false
    
    /// Whether DECCOLM (`CSI ? 3 h` / `CSI ? 3 l`) may resize the terminal to
    /// 132 or 80 columns. Off by default, matching xterm's `allowC132`
    /// resource: xterm's own `rs2` reset string contains `CSI ? 3 ; 4 l`, so
    /// honouring DECCOLM means anything that resets the terminal — `reset`,
    /// `tput init`, an ssh or tmux session tearing down — silently snaps the
    /// buffer to 80 columns and leaves the rest of the view unused. Worse,
    /// running `reset` to recover re-sends the very sequence that causes it.
    /// An application that genuinely wants the mode can still ask for it with
    /// `CSI ? 40 h`.
    var allow80To132 = false

    /// DECNCSM: Keep page data when DECCOLM changes the column count.
    var noClearOnColumnChange = false
    
    /// The escape sequence parser driving this terminal.
    ///
    /// Deliberately not public. The parser does not store a reference to the
    /// terminal. The terminal passes itself to each parse operation so parser
    /// dispatch can call terminal methods directly.
    ///
    /// To register a custom OSC handler, use ``registerOscHandler(code:handler:)``.
    private var parser: EscapeSequenceParser

    /// The DCS handler that the parser has active, if a DCS sequence is open.
    ///
    /// This exists for tests that check which handler a DCS form selects.
    var activeDcsHandlerForTesting: DcsHandler? {
        parser.activeDcsHandler
    }

    /// Drops any sequence that the parser has only partly read.
    ///
    /// This exists for tests that check that an unfinished sequence releases
    /// its storage without any of its side effects.
    func resetParserForTesting() {
        parser.reset(self)
    }

    /// Owns copied OSC observations independently of parser storage.
    private let oscEventDispatcher = TerminalOscEventDispatcher()

    /// The current parser nesting depth. Scroll notifications are delivered
    /// when the outer parse operation finishes.
    private var parseDepth = 0

    /// Whether the current parse operation produced a scroll. Multiple
    /// scrolled lines need only one delegate notification.
    private var hasPendingScrollNotification = false
    var kittyGraphicsState = KittyGraphicsState()
    /// True while either screen holds at least one placement.
    ///
    /// The scrolling paths below run per scrolled line and would otherwise
    /// pay for the placement-store accessor, a dictionary iteration and a
    /// `Set` allocation on every line of every session, image or not. This is
    /// a plain field so the guard is one load. It covers both screens, so it
    /// stays correct when `scroll()` runs while the state points at the other
    /// screen; `updateHasKittyPlacements()` refreshes it after every
    /// insertion or removal in `placementsByKey`.
    var hasKittyPlacements = false
    var kittyAnimationTimerSerial: UInt64 = 0
    
    private var portableRenderMetadata: PortableRenderMetadata?
    private var portableRenderCursor: RenderSnapshotCursor?
    private var portableRenderCells: [PortableRenderCellCache?] = []

    var refreshStart = Int.max
    var refreshEnd = -1
    var scrollInvariantRefreshStart = Int.max
    var scrollInvariantRefreshEnd = -1
    var userScrolling = false
    var lineFeedMode = false
    
    // We do not implement smooth scrolling here, dubious value, but
    // makes a test bass
    var smoothScroll = false
    
    // Installed colors are the 16 values that can be changed dynamically by the host
    var installedColors: [Color]
    // The blueprint for the colors, computed based on the installed colors
    var defaultAnsiColors: [Color]
    // The active set of colors (based on the blueprint)
    var ansiColors: [Color]
    
    // Control codes provides an API to send either 8bit sequences or 7bit sequences for C0 and C1 depending on the terminal state
    var cc: CC
    
    /// This variable if set, contains an URI representing the host and directory of the process running in the terminal
    /// it is often used by applciations to track the working directory.   It might be nil, or might not be correct, the
    /// contents are entirely under the control of the remote application, and require the terminal to be trusted
    /// (see the `isProcessTrusted` method in the `TerminalDelegate`).  When this is set the
    /// `hostCurrentDirectoryUpdated` method on the delegate is invoked.
    public private(set) var hostCurrentDirectory: String? = nil
    
    /// This variable if set, contains an URI representing the host and current document of the process
    /// running in the terminal.   It might be nil, or might not be correct, the
    /// contents are entirely under the control of the remote application, and require the terminal to be trusted
    /// (see the `isProcessTrusted` method in the `TerminalDelegate`).  When this is set the
    /// `hostCurrentDocumentUpdated` method on the delegate is invoked.
    public private(set) var hostCurrentDocument: String? = nil
    
    /// The current attribute used by the terminal by default
    public var currentAttribute: Attribute {
        get { return curAttr }
    }

    /// Updates the public attribute value and its internal packed forms once.
    /// Print and scroll paths consume the identifiers directly.
    @inline(__always)
    private func setCurrentAttribute(_ attribute: Attribute) {
        guard attribute != curAttr else { return }

        var arenaChanged = false
        var styleID = cellArena.intern(attribute: attribute)
        if styleID == nil && styleReclamationRetryBytes == 0 {
            arenaChanged = reclaimStyles(for: attribute)
            styleID = cellArena.intern(attribute: attribute)
        }
        let effectiveAttribute = styleID == nil ? CharData.defaultAttr : attribute
        let effectiveStyleID = styleID ?? 0
        let backgroundChanged = effectiveAttribute.bg != curAttr.bg || arenaChanged
        curAttr = effectiveAttribute
        curStyleID = effectiveStyleID

        // Erase cells depend only on the background color. Keep the cached
        // cells when another attribute field changes.
        guard backgroundChanged else { return }

        let eraseAttribute = Attribute(fg: CharData.defaultAttr.fg,
                                       bg: effectiveAttribute.bg,
                                       style: CharData.defaultAttr.style)
        let eraseStyleID = eraseAttribute == effectiveAttribute
            ? effectiveStyleID : (cellArena.intern(attribute: eraseAttribute) ?? 0)
        guard let eraseBlank = cellArena.pack(styleID: eraseStyleID, scalar: 0,
                                              widthState: .narrow),
              let eraseSpace = cellArena.pack(styleID: eraseStyleID, scalar: 32,
                                              widthState: .narrow) else {
            preconditionFailure("The terminal created an invalid erase cell")
        }
        currentEraseAttribute = eraseAttribute
        currentEraseBlankCell = eraseBlank
        currentEraseSpaceCell = eraseSpace
    }

    /// Styles that left the screen and scrollback must not consume their
    /// 16-bit identifiers for the rest of the terminal's lifetime. Re-home
    /// retained cells in a fresh arena, leaving old snapshot arenas immutable.
    private func reclaimStyles(for attribute: Attribute) -> Bool {
        var referenced: Set<UInt16> = [0]
        normalBuffer.collectStyleIdentifiers(into: &referenced)
        altBuffer.collectStyleIdentifiers(into: &referenced)
        // Leave enough space between remaps to amortize copying both buffers.
        // The default style occupies a permanent slot. The second condition
        // applies only to very small capacities: it reserves the requested
        // style and its erase background.
        let capacity = cellArena.attributeLimit
        let liveStyles = referenced.count - 1
        guard liveStyles <= capacity * 3 / 4, liveStyles + 2 <= capacity else {
            let normalCells = saturatingProduct(normalBuffer.lines.count, normalBuffer.cols)
            let alternateCells = saturatingProduct(altBuffer.lines.count, altBuffer.cols)
            styleReclamationRetryBytes = min(1_048_576, max(65_536, normalCells, alternateCells))
            return false
        }

        let arena = CellArena(styleCapacity: cellArena.attributeLimit,
                              graphemeCapacity: cellArena.graphemeLimit)
        _ = arena.intern(attribute: attribute)
        _ = arena.intern(attribute: Attribute(fg: CharData.defaultAttr.fg,
                                             bg: attribute.bg,
                                             style: CharData.defaultAttr.style))
        normalBuffer.adoptArena(arena)
        altBuffer.adoptArena(arena)
        cellArena = arena
        refresh(startRow: 0, endRow: rows - 1)
        return true
    }
    // The requested conformance from DECSCL command
    enum TerminalConformance: Sendable {
        case vt100
        case vt200
        case vt300
        case vt400
        case vt500
    }
    
    // The mouse coordinates can be encoded in a number of ways, and obey to historical
    // upgrades to the protocol, but also attempts at fixing limitations of the different
    // encodings.
    enum MouseProtocolEncoding: Sendable {
        // The default x10 mode is limited to coordinates up to 223.
        // (255-32).   The other modes solve this limitaion
        case x10
        
        // Extends the range of a coordinate to 2015 by using UTF-8 encoding of the
        // coordinate value.   This encoding is troublesome for applications that
        // do not support utf8 input.
        case utf8
        
        // The response uses CSI < ButtonValue ; Px ; Py [Mm]
        case sgr

        // Different response style, with possible ambiguities, not recommended
        case urxvt
        
        // SGR with pixel precision
        case sgrPixel
    }
    
    // The protocol encoding for the terminal
    private var mouseProtocol: MouseProtocolEncoding = .x10

    // This is used to track if we are setting the colors, to prevent a
    // recursive invocation (nativeForegroundColor sets the terminal
    // color, which in turn broadcasts the request for a change)
    var settingFgColor = false, settingBgColor = false, settingCursorColor = false

    /// This tracks the current foreground color for the application.
    public var foregroundColor: Color = Color.defaultForeground {
        didSet {
            if settingFgColor {
                return
            }
            settingFgColor = true
            tdel?.setForegroundColor(source: self, color: foregroundColor)
            settingFgColor = false

            if options.ansi256PaletteStrategy != .xterm {
                rebuildAnsiPalette(notifyDelegate: true)
            }
        }
    }
    /// This tracks the current background color for the application.
    public var backgroundColor: Color = Color.defaultBackground {
        didSet {
            if settingBgColor {
                return
            }
            settingBgColor = true
            tdel?.setBackgroundColor(source: self, color: backgroundColor)
            settingBgColor = false

            if options.ansi256PaletteStrategy != .xterm {
                rebuildAnsiPalette(notifyDelegate: true)
            }
        }
    }

    /// Strategy used to derive the extended 256-color palette (indices 16...255).
    ///
    /// Changing this value rebuilds the active palette immediately and refreshes the UI.
    public var ansi256PaletteStrategy: Ansi256PaletteStrategy {
        get {
            options.ansi256PaletteStrategy
        }
        set {
            if options.ansi256PaletteStrategy == newValue {
                return
            }
            options.ansi256PaletteStrategy = newValue
            rebuildAnsiPalette(notifyDelegate: true)
        }
    }
    
    // This tracks the requested cursor color or nil to use a view-default
    public var cursorColor: Color? = nil {
        didSet {
            if settingCursorColor {
                return
            }
            settingCursorColor = true
            tdel?.setCursorColor(source: self, color: cursorColor)
            settingCursorColor = false
        }
    }
    
    /// Tracks the host view's focus so that enabling focus reporting (DECSET
    /// 1004) can immediately tell the application the current state, the way
    /// xterm does. Defaults to focused.
    var reportedFocusState: Bool = true

    /// Invoke this command when the terminal receives and loses focus
    public func setTerminalFocus(_ focused: Bool) {
        reportedFocusState = focused
        if sendFocus {
            sendFocusReport()
        }
    }

    func sendFocusReport() {
        let data: [UInt8] = cc.CSI + [reportedFocusState ? 0x49 : 0x4f]
        tdel?.send(source: self, data: data[0...])
    }

    /// Records the terminal's effective visibility and reports a change to subscribed applications.
    public func setTerminalVisibility(_ visibility: TerminalVisibility) {
        let changed = reportedVisibility != visibility
        reportedVisibility = visibility
        if changed && visibilityReportsEnabled {
            reportTerminalVisibility()
        }
    }

    private func reportTerminalVisibility() {
        sendResponse(cc.CSI, "?999;\(reportedVisibility.rawValue)n")
    }
    
    ///
    /// Represents the mouse operation mode that the terminal is currently using and higher level
    /// implementations should use the functions in this enumeration to determine what events to
    /// send
    public enum MouseMode: Sendable, Equatable {
        /// No mouse events are reported
        case off
        
        /// X10 Compatibility mode - only sends events in button press
        case x10
        
        /// VT200, also known as Normal Tracking Mode - sends both press and release events
        case vt200
        
        /// ButtonEventTracking - In addition to sending button press and release events, it sends motion events when the button is pressed
        case buttonEventTracking
        
        /// Sends button presses, button releases, and motion events regardless of the button state
        case anyEvent
        
        // Unsupported modes:
        // - vt200Highlight, this can deadlock the terminal
        // - declocator, rarely used
        
        /// Returns true if you should send a button press event (separate from release)
        public func sendButtonPress () -> Bool
        {
            self != .off
        }
        
        /// Returns true if you should send the button release event
        public func sendButtonRelease () -> Bool
        {
            self == .vt200 || self == .buttonEventTracking || self == .anyEvent
        }
        
        /// Returns true if you should send a motion event when a button is pressed
        public func sendButtonTracking () -> Bool
        {
            self == .buttonEventTracking || self == .anyEvent
        }
        
        /// Returns true if you should send a motion event, regardless of button state
        public func sendMotionEvent () -> Bool
        {
            self == .anyEvent
        }
        
        /// Returns true if the modifiers should be encoded
        public func sendsModifiers() -> Bool {
            self == .vt200 || self == .buttonEventTracking || self == .anyEvent
        }
    }
    
    public private(set) var mouseMode: MouseMode = .off {
        didSet {
            if !mouseModeChangesDeferred {
                tdel?.mouseModeChanged (source: self)
            }
        }
    }

    /// Set while ``setup(isReset:)`` clears the mouse mode and the Shift
    /// capture, so the delegate hears about both once, after the reset.
    private var mouseModeChangesDeferred = false

    /// The latest pressure data from the pointer device. Callers must hold
    /// ``terminalLock`` when they read or change this state.
    private(set) var pressureStage = 0
    private(set) var pressure: Float = 0
    private(set) var primaryPointerPressLocation: Position?

    func beginPrimaryPointerPress(at location: Position) {
        terminalLock.preconditionLocked()
        primaryPointerPressLocation = location
    }

    func endPrimaryPointerPress() {
        terminalLock.preconditionLocked()
        primaryPointerPressLocation = nil
    }

    /// Stores one pressure event and returns the press location at deep
    /// pressure (stage 2).
    func updatePressure(stage: Int, pressure: Float) -> Position? {
        terminalLock.preconditionLocked()
        pressureStage = stage
        self.pressure = pressure
        guard stage == 2 else { return nil }
        return primaryPointerPressLocation
    }

    /// Whether the running application has requested shift capture via XTSHIFTESCAPE (`CSI > 1 s`).
    /// When `true`, shift+click is forwarded to the app instead of triggering local text selection.
    /// A change notifies ``TerminalDelegate/mouseModeChanged(source:)``.
    public private(set) var mouseShiftCapture: Bool = false {
        didSet {
            if mouseShiftCapture != oldValue && !mouseModeChangesDeferred {
                tdel?.mouseModeChanged (source: self)
            }
        }
    }

    // The next four variables determine whether setting/querying should be done using utf8 or latin1
    // and whether the values should be set or queried using hex digits, rather than actual byte streams
    var xtermTitleSetUtf = false
    var xtermTitleSetHex = false
    var xtermTitleQueryUtf = false
    var xtermTitleQueryHex = false
    
    var conformance: TerminalConformance = .vt500
    
    /**
     * Returns true if we should respect the left/right margins, which is based on the originMode and marginMode setting
     */
    func usingMargins() ->Bool
    {
        return originMode && marginMode
    }
    
    /// Returns the terminal dimensions 1-based values
    public func getDims () -> (cols: Int,rows: Int)
    {
        return (cols, rows)
    }
    
    public init (delegate: TerminalDelegate, options: TerminalOptions = TerminalOptions.default)
    {
        let cellArena = CellArena()
        self.cellArena = cellArena
        installedColors = Color.terminalAppColors
        defaultAnsiColors = Color.setupDefaultAnsiColors(initialColors: installedColors,
                                                         strategy: options.ansi256PaletteStrategy,
                                                         backgroundColor: Color.defaultBackground,
                                                         foregroundColor: Color.defaultForeground)
        ansiColors = defaultAnsiColors
        tdel = delegate
        self._options = options
        defaultCursorStyle = options.cursorStyle
        _currentBidiState = options.initialBidiState
        bidiArrowKeySwap = options.initialBidiArrowKeySwap
        // This duplicates the setup above, but
        parser = EscapeSequenceParser (maximumOscBytes: options.maximumOscBytes)
        normalBuffer = Buffer(cols: _cols, rows: _rows, tabStopWidth: tabStopWidth,
                              scrollback: options.scrollback, bidiState: options.initialBidiState,
                              arena: cellArena)
        normalBuffer.fillViewportRows()

        // The alt buffer should never have scrollback.
        // See http://invisible-island.net/xterm/ctlseqs/ctlseqs.html#h2-The-Alternate-Screen-Buffer
        altBuffer = Buffer (cols: _cols, rows: _rows, tabStopWidth: tabStopWidth,
                            scrollback: nil, bidiState: options.initialBidiState, arena: cellArena)
        _buffer = normalBuffer

        cc = CC(send8bit: false)
        
        normalBuffer.terminal = self
        altBuffer.terminal = self

        setupTabStops()

        setup()
        lineChanges.record(_buffer, rows: _rows)
    }

    deinit {
#if os(WASI) && !SWIFTTERM_EMBEDDED
        hostEventQueue.clear()
        oscEventDispatcher.clearHostEvents()
#endif
#if !SWIFTTERM_EMBEDDED
        kittyClipboardProtocol?.terminalDestroyed()
#endif
        TinyAtom.release(codes: payloads.releaseAll())
    }

#if SWIFTTERM_EMBEDDED
    /// Breaks strong reference cycles used in the portable object graph.
    public func close() {
        parser.activeDcsHandler = nil
        parser.oscHandlers.removeAll()
        oscEventDispatcher.clearEmbeddedOscObservers()
        normalBuffer.releaseEmbeddedReferences()
        altBuffer.releaseEmbeddedReferences()
        selections.removeAll()
        tdel = nil
        activeHyperlink = nil
        TinyAtom.release(codes: payloads.releaseAll())
    }
#endif

    /// Installs the new colors as the default colors and recomputes the
    /// current and ansi palette.   This will not change the UI layer, for that it is better
    /// to call the `installColors` method on `TerminalView`, which will
    /// both call this method, and update the display appropriately.
    ///
    /// - Parameter colors: this should be an array of 16 values that correspond to the 16 ANSI colors,
    /// if the array does not contain 16 elements, it will not do anything
    public func installPalette (colors: [Color])
    {
        if colors.count != 16 {
            return
        }
        installedColors = colors
        rebuildAnsiPalette(notifyDelegate: false)
    }

    private func rebuildAnsiPalette(notifyDelegate: Bool) {
        defaultAnsiColors = Color.setupDefaultAnsiColors(initialColors: installedColors,
                                                         strategy: options.ansi256PaletteStrategy,
                                                         backgroundColor: backgroundColor,
                                                         foregroundColor: foregroundColor)
        ansiColors = defaultAnsiColors
        if notifyDelegate {
            tdel?.colorChanged(source: self, idx: nil)
        }
    }
    
    /// Returns the CharData at the specified column and row from the visible portion of the buffer, these are zero-based
    ///
    /// - Parameter col: column to retrieve, starts at 0
    /// - Parameter row: row to retrieve, starts at 0
    /// - Returns: nil if the col or row are out of bounds, or the CharData contained in that cell otherwise
    ///
    public func getCharData (col: Int, row: Int) -> CharData?
    {
        if col < 0 || col >= cols {
            return nil
        }
        if let l = getLine (row: row) {
            return l [col]
        }
        return nil
    }

    /// Returns the contents of a line as a BufferLine, or nil if the requested line is out of range
    ///
    /// The line is counted  from start of scroll back, not what the terminal has visible right now.
    /// - Parameter row: the row to retrieve, relative to the scroll buffer, not the visible display
    /// - Returns: nil if the col or row are out of bounds, or the BufferLine  otherwise
    public func getLine (row: Int) -> BufferLine? {
        if row < 0 || row >= rows {
            return nil
        }
        return buffer.lines [row + buffer.yDisp]
    }

    /// Returns the contents of a line as a BufferLine counting from the begging of the scroll buffer.
    ///
    /// The line is counted  from start of scroll back, not what the terminal has visible right now.
    /// - Parameter row: the row to retrieve, relative to the scroll buffer, not the visible display
    /// - Returns: nil if the col or row are out of bounds, or the BufferLine  otherwise
    public func getScrollInvariantLine (row: Int) -> BufferLine? {
        if row < buffer.linesTop || row >= buffer.lines.count + buffer.linesTop {
            return nil
        }
        return buffer.lines [row-buffer.linesTop]
    }

    /// Returns the character at the specified column and row, these are zero-based
    /// - Parameter col: column to retrieve, starts at 0
    /// - Parameter row: row to retrieve, starts at 0
    /// - Returns: nil if the col or row are out of bounds, or the Character contained in that cell otherwise
    
    public func getCharacter (col: Int, row: Int) -> Character?
    {
        guard let charData = getCharData(col: col, row: row) else {
            return nil
        }
        return getCharacter(for: charData)
    }

    /// Returns all text in one cell, including a grapheme that the host Swift
    /// runtime segments into multiple Characters.
    public func getText(col: Int, row: Int) -> String?
    {
        getCharData(col: col, row: row)?.getText()
    }
    
    public func resetNormalBuffer() {
        normalBuffer = Buffer(cols: cols, rows: rows, tabStopWidth: tabStopWidth,
                              scrollback: options.scrollback, bidiState: currentBidiState,
                              arena: cellArena)
        normalBuffer.terminal = self

        normalBuffer.fillViewportRows()
        normalBuffer.setupTabStops(tabStopWidth: tabStopWidth)
    }
    
    private func activateNormalBuffer(clearAlt: Bool) {
        if buffer === normalBuffer {
            return
        }
        let previousPointerShape = mousePointerShape
        semanticNoteAlternateScreenSwitch()

        // A full-screen program can sit over thousands of normal-buffer scrollback lines. While
        // that alternate screen is active, window resizes update only what is visible and leave
        // this buffer at its prior grid; otherwise every drag tick reflows hidden history. Pay
        // that cost once, at the final grid, only when the normal buffer becomes visible again.
        resizeNormalBufferToCurrentGridIfNeeded()
        normalBuffer.x = altBuffer.x
        normalBuffer.y = altBuffer.y
        // xterm keeps one pending-wrap flag for both screens.
        normalBuffer.pendingWrap = altBuffer.pendingWrap
        
        // The alt buffer should always be cleared when we switch to the normal
        // buffer. This frees up memory since the alt buffer should always be new
        // when activated.
        
        if clearAlt {
            clearKittyImages(in: altBuffer, isAlternateBuffer: true)
            altBuffer.clear ()
            altBuffer.mousePointerShapes.removeAll()
        }
        _buffer = normalBuffer
        kittyGraphicsState.activeIsAlternate = false
        kittyGraphicsDidActivateScreen()
        if mousePointerShape != previousPointerShape { tdel?.mousePointerShapeChanged(source: self) }
    }
    
    private func activateAltBuffer(fillAttr: Attribute?, clearAltPointerShapes: Bool = false) {
        if buffer === altBuffer {
            return
        }
        let previousPointerShape = mousePointerShape
        if clearAltPointerShapes {
            altBuffer.mousePointerShapes.removeAll()
        }
        semanticNoteAlternateScreenSwitch()
        altBuffer.x = normalBuffer.x
        altBuffer.y = normalBuffer.y
        // xterm keeps one pending-wrap flag for both screens.
        altBuffer.pendingWrap = normalBuffer.pendingWrap
        
        // Since the alt buffer is always cleared when the normal buffer is
        // activated, we want to fill it when switching to it.
        
        altBuffer.fillViewportRows(attribute: fillAttr)
        _buffer = altBuffer
        kittyGraphicsState.activeIsAlternate = true
        clearKittyImages(in: altBuffer, isAlternateBuffer: true)
        kittyGraphicsDidActivateScreen()
        if mousePointerShape != previousPointerShape { tdel?.mousePointerShapeChanged(source: self) }
    }

    private func resizeNormalBufferToCurrentGridIfNeeded() {
        guard normalBuffer.cols != cols || normalBuffer.rows != rows else { return }

        let oldCols = normalBuffer.cols
        let dy = normalBuffer.savedY - normalBuffer.y
        normalBuffer.resize(newCols: cols, newRows: rows)
        normalBuffer.savedY = normalBuffer.y + dy
        normalBuffer.setupTabStops(index: oldCols, tabStopWidth: tabStopWidth)
    }
    
    func setupTabStops (index: Int = -1)
    {
        normalBuffer.setupTabStops(index: index, tabStopWidth: tabStopWidth)
        altBuffer.setupTabStops(index: index, tabStopWidth: tabStopWidth)
    }
    
    func resizeBuffers(newColumns: Int, newRows: Int) {
        if buffer !== altBuffer {
            // Correct the savedY cursor to follow changes to y. When the alternate buffer is
            // active, defer this potentially large normal-buffer reflow until it is visible.
            let dy = normalBuffer.savedY - normalBuffer.y
            normalBuffer.resize(newCols: newColumns, newRows: newRows)
            normalBuffer.savedY = normalBuffer.y + dy
        }
        altBuffer.resize (newCols: newColumns, newRows: newRows)
    }
    public func setup (isReset: Bool = false)
    {
        styleReclamationRetryBytes = 0
        // Sadly a duplicate of much of what lives in init() due to Swift not allowing me to
        // call this
        _cols = max (options.cols, MINIMUM_COLS)
        _rows = max (options.rows, MINIMUM_ROWS)
        
        if isReset {
            clearProgramStatus()
            resetMousePointerShapes()
            resetNormalBuffer()
            activateNormalBuffer(clearAlt: false)
            // A full reset also clears the alternate screen, even when it is not
            // active, so that a later switch to it shows a blank page.
            clearKittyImages(in: altBuffer, isAlternateBuffer: true)
            altBuffer.clear ()
            resetSemanticPromptState(clearingScreenMarks: true)
        } else {
            normalBuffer.resize(newCols: cols, newRows: rows)
            altBuffer.resize(newCols: cols, newRows: rows)
        }
        cursorHidden = false
        
        // modes
        applicationKeypad = false
        applicationCursor = false
        keyboardActionMode = false
        sendReceiveMode = true
        backarrowKeyMode = false
        setReverseColors(false)
        originMode = false
        
        setMarginMode(false)
        setInsertMode(false)
        characterProtectionMode = .off
        setCharacterProtection(false)
        setWraparound(true)
        _ = applyDECPrivateMode(SpecialDECPrivateMode.bracketedPaste.rawValue, value: false)
        alternateScrollMode = true
        _ = applyDECPrivateMode(SpecialDECPrivateMode.synchronizedOutput.rawValue, value: false)
        _ = applyDECPrivateMode(SpecialDECPrivateMode.colorSchemeReports.rawValue, value: false)
        _ = applyDECPrivateMode(SpecialDECPrivateMode.visibilityReports.rawValue, value: false)
        _ = applyDECPrivateMode(SpecialDECPrivateMode.inBandSizeReports.rawValue, value: false)
        _ = applyDECPrivateMode(SpecialDECPrivateMode.kittyPasteEvents.rawValue, value: false)
        reportedOnly.decModes.removeAll()
        reportedOnly.attributeChangeExtent = 0
        cold.moreFix = false
        if isReset {
            savedPrivateModes.removeAll()
#if !SWIFTTERM_EMBEDDED
            kittyClipboardProtocol?.clear()
#endif
        }

        keyboardModeNormal = KeyboardModeState()
        keyboardModeAlt = KeyboardModeState()
        
        // charset'
        gCharsets = [CharSets.defaultCharset, nil, nil, nil]
        charset = gCharsets[0]
        gcharset = 0
        gLevel = 0
        setCurrentAttribute(CharData.defaultAttr)
        
        mouseModeChangesDeferred = true
        mouseMode = .off
        mouseShiftCapture = false
        mouseModeChangesDeferred = false
        tdel?.mouseModeChanged (source: self)

        buffer.scrollTop = 0
        buffer.scrollBottom = rows-1
        buffer.marginLeft = 0
        buffer.marginRight = cols-1
        
        cc.send8bit = false
        conformance = .vt500
        
        allow80To132 = false
        noClearOnColumnChange = false
        
        xtermTitleSetUtf = false
        xtermTitleQueryUtf = false
        
        xtermTitleSetHex = false
        xtermTitleQueryHex = false
        
        activeHyperlink = nil
        cursorBlink = false
        hostCurrentDirectory = nil
        lineFeedMode = options.convertEol
    }

    private func updateKeyboardModeState(_ update: (inout KeyboardModeState) -> Void) {
        if isCurrentBufferAlternate {
            update(&keyboardModeAlt)
        } else {
            update(&keyboardModeNormal)
        }
    }

    private func handleKittyKeyboardProtocol(pars: CsiParameters, collect: cstring) -> Bool {
        guard collect.count == 1, let prefix = collect.first else {
            return false
        }
        switch prefix {
        case UInt8(ascii: "?"):
            sendResponse(cc.CSI, "?\(keyboardEnhancementFlags.rawValue)u")
            return true
        case UInt8(ascii: "="):
            let rawFlags = pars.first ?? 0
            let mode = pars.count > 1 ? pars[1] : 1
            let newFlags = KittyKeyboardFlags(rawValue: rawFlags & KittyKeyboardFlags.knownMask)

            // Per kitty keyboard protocol, only modes 1/2/3 are valid.
            // Ignore invalid modes instead of mutating state.
            guard mode == 1 || mode == 2 || mode == 3 else {
                return true
            }
            updateKeyboardModeState { modeState in
                switch mode {
                case 1:
                    modeState.flags = newFlags
                case 2:
                    modeState.flags.formUnion(newFlags)
                case 3:
                    modeState.flags.subtract(newFlags)
                default:
                    break
                }
            }
            return true
        case UInt8(ascii: ">"):
            let rawFlags = pars.first ?? 0
            let newFlags = KittyKeyboardFlags(rawValue: rawFlags & KittyKeyboardFlags.knownMask)
            updateKeyboardModeState { modeState in
                if modeState.stack.count >= Terminal.keyboardModeStackLimit {
                    modeState.stack.removeFirst()
                }
                modeState.stack.append(modeState.flags)
                modeState.flags = newFlags
            }
            return true
        case UInt8(ascii: "<"):
            let count = max(pars.first ?? 1, 1)
            updateKeyboardModeState { modeState in
                if count > modeState.stack.count {
                    modeState.stack.removeAll()
                    modeState.flags = []
                    return
                }
                for _ in 0..<count {
                    modeState.flags = modeState.stack.removeLast()
                }
            }
            return true
        default:
            return false
        }
    }

    func cmdCsiU(_ pars: CsiParameters, _ collect: cstring) {
        if handleKittyKeyboardProtocol(pars: pars, collect: collect) {
            return
        }

        // Only plain CSI u restores cursor. Unknown CSI ... u forms should be ignored.
        if collect.isEmpty {
            cmdRestoreCursor(pars, collect)
        }
    }
    
    /// Collects the payload of one DCS request, up to a fixed size.
    ///
    /// When the payload is more than the limit, the accumulator discards all
    /// of it. It never truncates the payload, so a handler cannot answer a
    /// request from a prefix of it.
    struct BoundedDcsPayload {
        /// Largest payload that the accumulator keeps.
        let limit: Int

        /// The collected bytes, or `nil` when the payload is more than ``limit``.
        private(set) var bytes: [UInt8]? = []

        init (limit: Int)
        {
            self.limit = limit
        }

        /// Starts a new, empty payload.
        mutating func reset ()
        {
            bytes = []
        }

        mutating func append (_ data: ArraySlice<UInt8>)
        {
            guard let count = bytes?.count else {
                return
            }
            if count + data.count > limit {
                bytes = nil
                return
            }
            bytes?.append (contentsOf: data)
        }

        /// Returns the payload, or `nil` when it was discarded, and starts a
        /// new, empty payload.
        mutating func take () -> [UInt8]?
        {
            defer { bytes = [] }
            return bytes
        }

        mutating func restore(_ restoredBytes: [UInt8]?) {
            if let restoredBytes, restoredBytes.count <= limit {
                bytes = restoredBytes
            } else {
                bytes = nil
            }
        }
    }

    // DCS + q Pt ST
    // XTGETTCAP - request terminfo capabilities.
    //   The payload is a list of semicolon-separated, hex-encoded capability
    //   names. Each known name gets its own reply; unknown and malformed names
    //   get none, which is what xterm and Ghostty do.
    // Response: DCS 1 + r <hex-name> [= <hex-value>] ST
    class XTGETTCAP: DcsHandler {
        /// Largest payload kept for one request. This limit matches Ghostty.
        static let maximumRequestBytes = 1024 * 1024

        /// The hex encoding of `TN`, the key that names the terminfo entry.
        static let terminalNameKey = "544E"

        /// Longest `TERM` value that receives a `TN` reply. This limit matches Ghostty.
        static let maximumTerminalNameBytes = 128

        /// The request payload. A payload that is more than
        /// ``maximumRequestBytes`` is dropped and receives no reply.
        private(set) var payload = BoundedDcsPayload (limit: maximumRequestBytes)

        // Nested lifetime: this handler is created per XTGETTCAP sequence and
        // held in the parser's `activeDcsHandler` for the duration of that one
        // sequence, well inside the terminal's life.
#if SWIFTTERM_EMBEDDED
        var terminal: Terminal
#else
        unowned(unsafe) var terminal: Terminal
#endif

        public init (terminal: Terminal)
        {
            self.terminal = terminal
        }

        func hook (collect: cstring, parameters: CsiParameters, flag: UInt8)
        {
            payload.reset ()
        }

        func put (data: ArraySlice<UInt8>)
        {
            payload.append (data)
        }

        func restorePayload(_ bytes: [UInt8]?) {
            payload.restore(bytes)
        }

        func unhook ()
        {
            guard let payload = payload.take () else {
                return
            }

            var start = payload.startIndex
            while start <= payload.endIndex {
                let end = payload[start...].firstIndex (of: UInt8 (ascii: ";")) ?? payload.endIndex
                reply (to: payload [start..<end])
                if end == payload.endIndex {
                    break
                }
                start = payload.index (after: end)
            }
        }

        /// Answers one request key, and stays silent for an unknown one.
        private func reply (to token: ArraySlice<UInt8>)
        {
            guard let key = Self.normalizedKey (token) else {
                return
            }
            if key == Self.terminalNameKey {
                replyWithTerminalName ()
                return
            }
            if let response = SwiftTermTerminfo.xtgettcapReplies [key] {
                terminal.sendResponse (text: response)
            }
        }

        /// The uppercase form of a request key, or `nil` when the key cannot
        /// name a capability.
        ///
        /// An empty key, a key with an odd byte count, and a key with a
        /// nonhexadecimal byte are all unknown. Only the key bytes are used, so
        /// an unknown key is never copied into a reply.
        static func normalizedKey (_ token: ArraySlice<UInt8>) -> String?
        {
            guard !token.isEmpty, token.count % 2 == 0 else {
                return nil
            }
            var key: [UInt8] = []
            key.reserveCapacity (token.count)
            for byte in token {
                switch byte {
                case UInt8 (ascii: "0")...UInt8 (ascii: "9"),
                     UInt8 (ascii: "A")...UInt8 (ascii: "F"):
                    key.append (byte)
                case UInt8 (ascii: "a")...UInt8 (ascii: "f"):
                    key.append (byte - 0x20)
                default:
                    return nil
                }
            }
            return String (decoding: key, as: UTF8.self)
        }

        /// Answers `TN` from the current terminal name.
        ///
        /// Only the host knows this value, so it is not in the static table. An
        /// empty or over-long name gets no reply, which is what Ghostty does.
        private func replyWithTerminalName ()
        {
            let name = Array (terminal.options.termName.utf8)
            guard !name.isEmpty, name.count <= Self.maximumTerminalNameBytes else {
                return
            }

            var response = "\u{1b}P1+r\(Self.terminalNameKey)="
            response.reserveCapacity (response.count + name.count * 2 + 2)
            let digits = Array ("0123456789ABCDEF")
            for byte in name {
                response.append (digits [Int (byte >> 4)])
                response.append (digits [Int (byte & 0x0f)])
            }
            response += "\u{1b}\\"
            terminal.sendResponse (text: response)
        }
    }

    // DCS $ q Pt ST
    // DECRQSS (https://vt100.net/docs/vt510-rm/DECRQSS.html)
    //   Request Status String (DECRQSS), VT420 and up.
    // Response: DECRPSS (https://vt100.net/docs/vt510-rm/DECRPSS.html)
    class DECRQSS : DcsHandler {
        /// The requests that receive a valid reply. Each one has a case in
        /// the switch in ``unhook()``.
        static let knownRequests = ["\"q", "\"p", "r", "m", "s", " q", "*x", "t", "*|", "$~", "$}"]

        /// Largest payload kept for one request. This is the length of the
        /// longest item in ``knownRequests``, and a test makes sure that the two
        /// values agree.
        ///
        /// A payload that is more than this limit receives the invalid reply
        /// `DCS 0 $ r ST`, as xterm sends for an unknown request. Ghostty
        /// also keeps 2 bytes, but it sends no reply for a longer payload.
        static let maximumRequestBytes = 2

        /// The request payload.
        private(set) var payload = BoundedDcsPayload (limit: maximumRequestBytes)

        // Nested lifetime: this handler is created per DECRQSS sequence and
        // held in the parser's `activeDcsHandler` for the duration of that one
        // sequence, well inside the terminal's life.
#if SWIFTTERM_EMBEDDED
        var terminal: Terminal
#else
        unowned(unsafe) var terminal: Terminal
#endif

        public init (terminal: Terminal)
        {
            self.terminal = terminal
        }

        func hook (collect: cstring, parameters: CsiParameters,  flag: UInt8)
        {
            payload.reset ()
        }
        
        func put (data : ArraySlice<UInt8>)
        {
            payload.append (data)
        }

        func restorePayload(_ bytes: [UInt8]?) {
            payload.restore(bytes)
        }
        
        func unhook ()
        {
            guard let payload = payload.take () else {
                // Do not report the payload, see the comment in the default case below.
                terminal.log ("DECRQSS request is more than \(Self.maximumRequestBytes) bytes")
                terminal.sendResponse (terminal.cc.DCS, "0$r", terminal.cc.ST)
                return
            }
            let newData = terminalStringASCII(payload[...])
            var ok = 1 // As in xterm, 1 means a valid request and 0 means an invalid request. The VT510 manual uses the opposite values.
            var result: String
            switch (newData) {
            case "\"q": // DECSCA - Select Character Protection Attribute
                result = "\(terminal.characterProtection ? 1 : 0)\"q"
            case "\"p": // DECSCL - conformance level
                result = "65;1\"p"
            case "r": // DECSTBM - the top and bottom margins
                result = "\(terminal.buffer.scrollTop + 1);\(terminal.buffer.scrollBottom + 1)r"
            case "m": // SGR - the set graphic rendition
                // TODO: report real settings instead of 0m
                result = terminal.curAttr.toSgr ()
            case "s": // DECSLRM - the current left and right margins
                result = "\(terminal.buffer.marginLeft+1);\(terminal.buffer.marginRight+1)s"
            case " q": // DECSCUSR - the set cursor style
                result = "\(terminal.options.cursorStyle.decscusrParameter) q"
            case "*x": // DECSACE - attribute change extent
                result = "\(terminal.reportedOnly.attributeChangeExtent)*x"
            case "t": // DECSLPP - lines per page
                result = "\(terminal.rows)t"
            case "*|": // DECSNLS - lines per screen
                result = "\(terminal.rows)*|"
            case "$~": // DECSSDT - SwiftTerm has no status line
                result = "0$~"
            case "$}": // DECSASD - output always goes to the main display
                result = "0$}"
            default:
                assert (!Self.knownRequests.contains (newData ?? ""), "DECRQSS.knownRequests has a request with no case")
                ok = 0 // this means the request is not valid, report that to the host.
                // invalid: DCS 0 $ r Pt ST (xterm)
                terminal.log ("Unknown DCS + \(newData ?? "")")
                // Do not report 'newData', because it can be exploited
                // see https://bugs.debian.org/cgi-bin/bugreport.cgi?bug=510030
                result = ""

            }
            terminal.sendResponse (terminal.cc.DCS, "\(ok)$r\(result)", terminal.cc.ST)
        }
    }

    /// Registers a synchronous override for one OSC code.
    ///
    /// The override runs before the built-in handler and suppresses that
    /// handler. It runs during parser dispatch while the caller holds
    /// ``terminalLock``. The payload slice is borrowed and is valid only until
    /// the override returns. Copy the bytes if they must outlive the call.
    /// - Parameters:
    ///  - code: the code for the OSC handler to register, no checks are made that this overrides an existing handler
    ///  - handler: the code to invoke when the OSC handler is received.
    public func registerOscHandler (code: Int, handler: @escaping (ArraySlice<UInt8>) -> ())
    {
        parser.oscHandlers [code] = handler
    }

    /// Observes copied OSC events without changing built-in or override behavior.
    ///
    /// Events are delivered asynchronously on a private serial queue in parser
    /// encounter order. This includes OSC codes that a synchronous override
    /// handles. Retain the returned token for the required observation
    /// lifetime. The token cancels the observation when it is deinitialized.
    /// A delivery that already passed its cancellation check can finish after
    /// cancellation. An observer does not receive events encountered before
    /// its registration.
    ///
    /// - Parameters:
    ///   - codes: The OSC codes to observe, or nil for every code. The
    ///     terminal copies the payloads of these codes only, so a filter
    ///     keeps large payloads of other codes (for example images) cheap.
    ///   - handler: A callback that receives an owned, sendable event.
    /// - Returns: A token that controls the observation lifetime.
    public func observeOscEvents(
        codes: Set<Int>? = nil,
        _ handler: @escaping @Sendable (TerminalOscEvent) -> Void
    ) -> TerminalOscObservation {
        oscEventDispatcher.observe(codes: codes, handler)
    }

    /// Enqueues one copied event before synchronous parser dispatch continues.
    func publishOscEvent(code: Int, payload: ArraySlice<UInt8>) {
        oscEventDispatcher.publish(
            code: code,
            payload: payload,
            cursor: Position(col: buffer.x, row: buffer.y)
        )
    }
    
    func cmdSet8BitControls ()
    {
        cc.send8bit = true
    }

    func cmdSet7BitControls ()
    {
        cc.send8bit = false
    }

    func emitScroll (_ x: Int)
    {
        // In the original code, it is mediocre accessibility, so likely will remove this
    }
    
    func emitChar (_ ch: Character)
    {
        // In the original code, it is mediocre accessibility, so likely will remove this
    }

    //
    // A partial UTF-8 sequence must remain available for the next feed. The
    // current feed stays in the synchronous print method and is not stored.
    //
    private struct ReadingBuffer: Sendable {
        var putbackBuffer: [UInt8] = []
        
        mutating func reset ()
        {
            putbackBuffer.removeAll (keepingCapacity: true)
        }
    }
    
#if DEBUG
    private var readingBuffer = ReadingBuffer ()
#else
    @exclusivity(unchecked) private var readingBuffer = ReadingBuffer ()
#endif
    
    final func printStateReset ()
    {
        if !readingBuffer.putbackBuffer.isEmpty {
            readingBuffer.reset ()
        }
    }
    
    // TODO: was this unused
    var lastBufferCol: Int = 0

    // An explicit cursor move starts a new spacing character. Zero-width
    // marks can still attach to the cell before the new cursor position.
    private var cursorStartsNewGrapheme = false

    /// Finds the glyph that owns the terminal cell immediately before the cursor.
    /// A wide glyph has one or more width-zero trailing cells, so walk back to
    /// its leading cell before attempting to extend its grapheme cluster.
    /// With a pending wrap, the cell under the cursor is the last one written.
    private func combiningTarget(in buffer: Buffer) -> (y: Int, x: Int)?
    {
        let y = buffer.y + buffer.yBase
        var x = buffer.pendingWrap ? buffer.x : buffer.x - 1
        guard x >= 0 else { return nil }

        let line = buffer.lines[y]
        while x > 0 && line.packedWidth(at: x) == 0 {
            x -= 1
        }

        let cell = line.packedView(at: x)
        guard cell.width > 0 && cell.code != 0 else { return nil }
        return (y, x)
    }

    /// Returns the combined terminal grapheme when the incoming scalar
    /// continues the content stored in `cell`.
    private func combinedGraphemeScalars(_ cell: PackedCellView,
                                         appending scalar: Unicode.Scalar) -> [UInt32]?
    {
        let existingText = cell.getText()
        var candidate = existingText
        candidate.unicodeScalars.append(scalar)
        if candidate.count == 1 {
            return candidate.unicodeScalars.map { $0.value }
        }

        let incomingBreak = UnicodeUtil.indicConjunctBreak(scalar.value)
        if existingText.count > 1,
           incomingBreak == .extend || incomingBreak == .linker {
            return candidate.unicodeScalars.map { $0.value }
        }
        guard incomingBreak == .consonant else {
            return nil
        }
        var foundLinker = false
        for value in cell.getScalarValues().reversed() {
            switch UnicodeUtil.indicConjunctBreak(value) {
            case .extend:
                continue
            case .linker:
                foundLinker = true
            case .consonant:
                guard foundLinker else { return nil }
                return candidate.unicodeScalars.map { $0.value }
            case .none:
                return nil
            }
        }
        return nil
    }
    
    final func handlePrint (_ data: ArraySlice<UInt8>)
    {
        let buffer = self.buffer
        var pending = data
        var previousScalar: UInt32?

        // Fast path: the leading ASCII run, when there is no charset remapping
        // and no pending partial UTF-8. Only the prefix up to the first high
        // byte goes through the run inserter — an all-or-nothing test would give
        // up the fast path for the whole slice over a single accented letter,
        // which costs about 3x on otherwise-ASCII text.
        if charset == nil && readingBuffer.putbackBuffer.isEmpty {
            let end = ByteRunScanner.firstNonASCIIByte(in: pending, from: pending.startIndex)
            if end > pending.startIndex {
                // No updateRange call: getUpdateRange finds the row from
                // its line generation.
                let consumed = buffer.insertAsciiRun(pending[pending.startIndex..<end],
                                                     styleID: curStyleID,
                                                     payloadCode: resolveActiveHyperlinkPayloadCode())
                if consumed > 0 {
                    cursorStartsNewGrapheme = false
                    previousScalar = UnicodeUtil.graphemeNeutralScalar
                }
                // A short consume means insertMode or character protection is
                // active; the per-character path picks up the rest.
                pending = pending[(pending.startIndex + consumed)...]
                if pending.isEmpty {
                    return
                }
            }
        }

        handlePrintSlow(pending.span, from: 0, previousScalar: previousScalar)
    }

    /// Processes a borrowed printable run without making an owned batch copy.
    final func handlePrintBorrowed(_ data: Span<UInt8>)
    {
        handlePrintBorrowed(data, buffer: _buffer)
    }

    /// Prints with the parser's local copy of the active buffer.
    ///
    /// A load of the stored `_buffer` property costs a retain for each call,
    /// because the callee could replace it. The parser keeps one reference for
    /// the whole parse call and lends it here. The identity check picks up a
    /// buffer switch from an earlier sequence.
    @inline(__always)
    final func handlePrintBorrowed(_ data: Span<UInt8>, activeBuffer: inout Buffer)
    {
        if _buffer !== activeBuffer { activeBuffer = _buffer }
        handlePrintBorrowed(data, buffer: activeBuffer)
    }

    private func handlePrintBorrowed(_ data: Span<UInt8>, buffer: borrowing Buffer)
    {
        var pendingStart = 0
        var previousScalar: UInt32?

        if charset == nil && readingBuffer.putbackBuffer.isEmpty {
            let end = ByteRunScanner.firstNonASCIIByte(in: data, from: pendingStart)
            if end > pendingStart {
                // See handlePrint: no updateRange call.
                let consumed = buffer.insertAsciiRun(
                    data.extracting(pendingStart..<end), styleID: curStyleID,
                    payloadCode: resolveActiveHyperlinkPayloadCode())
                if consumed > 0 {
                    cursorStartsNewGrapheme = false
                    previousScalar = UnicodeUtil.graphemeNeutralScalar
                }
                pendingStart += consumed
                if pendingStart == data.count {
                    return
                }
            }
        }

        handlePrintRemainder(data, from: pendingStart, buffer: buffer, previousScalar: previousScalar)
    }

    /// The part of a print run that the ASCII inserter left: a single plain
    /// scalar goes straight into its cell (`insertPlainScalar`), anything else
    /// to `handlePrintSlow`. Out of line, so the ASCII runs that return before
    /// it keep `handlePrintBorrowed` as lean as it was.
    @inline(never)
    private func handlePrintRemainder(_ data: Span<UInt8>, from start: Int, buffer: borrowing Buffer,
                                      previousScalar: UInt32?)
    {
        if start < data.count && data[start] >= 0x80 &&
            charset == nil && readingBuffer.putbackBuffer.isEmpty,
           insertPlainScalar(data, from: start, buffer: buffer, previousScalar: previousScalar) {
            return
        }
        handlePrintSlow(data, from: start, previousScalar: previousScalar)
    }

    /// Inserts a print run that is one plain scalar — well-formed UTF-8, one
    /// or two columns wide, with no grapheme-break property — straight into
    /// its cell. Output that changes color around every character, such as
    /// a block-element image or a box drawing in several colors, sends runs
    /// like this; `handlePrintSlow` would set up its closures and decoder for
    /// each. A run of several scalars keeps the batch path there.
    ///
    /// A scalar with no break property, at least one column wide and not a
    /// regional indicator breaks from whatever precedes it unless that is a
    /// Prepend scalar or a zero-width joiner (`graphemeJoinNonEmojiModifier`),
    /// so only the cell before it needs checking. The cell is inserted as the
    /// scalar path inserts one. Returns false, changing nothing, for any
    /// other run. Call it only with no charset and no putback.
    private func insertPlainScalar(_ data: Span<UInt8>, from start: Int, buffer: borrowing Buffer,
                                   previousScalar: UInt32?) -> Bool
    {
        let first = data[start]
        let size = UnicodeUtil.expectedSizeFromFirstByte(first)
        guard size > 1, start + size == data.count else { return false }
        var value = UInt32(first) & (0x7F >> UInt32(size))
        for offset in 1..<size {
            let next = data[start + offset]
            guard next & 0xC0 == 0x80 else { return false }
            value = (value << 6) | (UInt32(next) & 0x3F)
        }
        let minimum: UInt32 = size == 2 ? 0x80 : (size == 3 ? 0x800 : 0x10000)
        guard value >= minimum, let scalar = Unicode.Scalar(value),
              UnicodeUtil.graphemeProperties(value) == 0,
              !UnicodeUtil.isRegionalIndicator(scalar),
              !UnicodeUtil.isEmojiModifier(value) else { return false }
        let width = UnicodeUtil.columnWidth(rune: scalar)
        guard width == 1 || width == 2 else { return false }
        let previous: UInt32
        if let known = previousScalar {
            previous = known
        } else if let target = combiningTarget(in: buffer) {
            previous = buffer.lines[target.y].packedView(at: target.x).lastScalarValue() ?? 0
        } else {
            previous = 0
        }
        guard previous != 0x200D, !UnicodeUtil.isGraphemePrepend(previous) else { return false }
        updateRange(borrowing: buffer, buffer.y)
        buffer.insertCharacter(makePackedCell(styleID: curStyleID, scalar: scalar, width: Int8(width),
                                              payloadCode: resolveActiveHyperlinkPayloadCode()))
        updateRange(borrowing: buffer, buffer.y)
        return true
    }

    /// Processes the non-bulk part of a print run: the bytes of `data` from
    /// `start`. It reads the span directly; a byte-accessor closure here cost
    /// an indirect call for each byte, about a quarter of UTF-8 print time.
    private func handlePrintSlow(
        _ data: Span<UInt8>,
        from start: Int,
        previousScalar initialPreviousScalar: UInt32?
    )
    {
        let byteCount = data.count - start
        let buffer = self.buffer
        let putback = readingBuffer.putbackBuffer
        let putbackCount = putback.count
        let totalCount = putbackCount + byteCount
        var inputIndex = 0
        // The last scalar of the cell that a combining scalar would attach to.
        // `nil` means "not resolved yet" and zero means "no such cell", which
        // no stored cell can be: `combiningTarget` rejects an empty cell.
        var previousScalar = initialPreviousScalar
        let hyperlinkPayloadCode = resolveActiveHyperlinkPayloadCode()
        var batchingEnabled = true

        @inline(__always)
        func hasNext() -> Bool {
            inputIndex < totalCount
        }

        @inline(__always)
        func bytesLeft() -> Int {
            totalCount - inputIndex
        }

        @inline(__always)
        func getNext() -> UInt8 {
            let result: UInt8
            if inputIndex < putbackCount {
                result = putback[inputIndex]
            } else {
                result = data[start + inputIndex - putbackCount]
            }
            inputIndex += 1
            return result
        }

        @inline(__always)
        func byte(at index: Int) -> UInt8 {
            if index < putbackCount {
                return putback[index]
            }
            return data[start + index - putbackCount]
        }

        /// Returns the last scalar of the cell that a combining scalar would
        /// attach to, or zero when there is none. Every path that writes a
        /// cell updates `previousScalar`, so this walks the buffer only once
        /// per print run.
        func resolvePreviousScalar() -> UInt32 {
            if let previousScalar {
                return previousScalar
            }
            var resolved: UInt32 = 0
            if let target = combiningTarget(in: buffer) {
                resolved = buffer.lines[target.y]
                    .packedView(at: target.x).lastScalarValue() ?? 0
            }
            previousScalar = resolved
            return resolved
        }

        /// Classifies the boundary between the cell before the cursor and an
        /// incoming scalar. Only `.undecided` needs segmentation.
        @inline(__always)
        func joinWithPrevious(_ value: UInt32, properties: UInt8,
                              width: Int) -> UnicodeUtil.GraphemeJoin {
            if cursorStartsNewGrapheme && width > 0 { return .breaks }
            let previous = resolvePreviousScalar()
            guard previous != 0 else { return .breaks }
            // Batchable scalars exclude emoji modifiers, so the emoji-modifier
            // tailoring in `graphemeJoin` stays on the scalar path. The batch
            // call sites use `graphemeJoinNonEmojiModifier`, which stays small
            // enough to inline into both of them.
            return UnicodeUtil.graphemeJoin(
                previous: previous, incoming: value,
                incomingProperties: properties, incomingWidth: width)
        }

        @inline(__always)
        func batchableScalar(at index: Int)
            -> (value: UInt32, size: Int, width: UInt8, properties: UInt8)? {
            let firstByte = byte(at: index)
            let size = UnicodeUtil.expectedSizeFromFirstByte(firstByte)
            var value: UInt32
            if size == 1 {
                guard charset == nil else { return nil }
                value = UInt32(firstByte)
            } else {
                guard size > 1, index + size <= totalCount else { return nil }
                // Straight-line decode: a `for` loop over `1..<size` here
                // compiles to generic iterator calls.
                let second = byte(at: index + 1)
                // Each continuation byte is 10xxxxxx: bit 7 set in the AND of
                // all of them, bit 6 clear in the OR.
                var andBits = second
                var orBits = second
                value = (UInt32(firstByte) & (0x7F >> UInt32(size))) << 6
                    | (UInt32(second) & 0x3F)
                if size > 2 {
                    let third = byte(at: index + 2)
                    andBits &= third
                    orBits |= third
                    value = (value << 6) | (UInt32(third) & 0x3F)
                    if size > 3 {
                        let fourth = byte(at: index + 3)
                        andBits &= fourth
                        orBits |= fourth
                        value = (value << 6) | (UInt32(fourth) & 0x3F)
                    }
                }
                let minimum: UInt32 = size == 2 ? 0x80 :
                    (size == 3 ? 0x800 : 0x10000)
                guard andBits & 0x80 != 0, orBits & 0x40 == 0,
                      value >= minimum, value <= 0x10FFFF,
                      value & 0xFFFFF800 != 0xD800 else { return nil }
            }
            let width = value >= 0x20 && value < 0x7F ? 1 : UnicodeWidthData.columnWidth(value)
            // The emoji-modifier exclusion is also the precondition for the
            // `graphemeJoinNonEmojiModifier` calls in `insertScalarBatch`.
            guard width == 1 || width == 2,
                  value != 0x200D,
                  !UnicodeUtil.isRegionalIndicator(value),
                  !UnicodeUtil.isVariationSelector(value),
                  !UnicodeUtil.isEmojiModifier(value) else {
                return nil
            }
            // Hangul jamo, Indic consonants and Prepend scalars stay eligible.
            // The batch loop breaks a run wherever two neighbours can join, so
            // every batched scalar still starts its own cluster. Printable
            // ASCII carries no break property, so it skips the second table.
            let properties = value < 0x80 ? 0
                : UnicodeUtil.graphemeProperties(value)
            return (value, size, UInt8(width), properties)
        }

        func widenCombinedCell(lineIndex: Int, x: Int, cell: PackedCellView,
                               scalars: [UInt32]) -> Bool {
            let right = marginMode ? buffer.marginRight : cols - 1
            guard let updated = cellArena.replacingContent(
                of: cell.packed, with: scalars, widthState: .wide) else {
                return false
            }

            if x + 1 <= right && x + 1 < cols {
                let line = buffer.lines[lineIndex]
                if insertMode {
                    buffer.resetScreenEdgeWrap(after: lineIndex)
                    line.insertPackedCells(
                        pos: x + 1, n: 1, rightMargin: right,
                        fill: cell.packed.demotedToNarrowBlank())
                }
                line.repairWideSeam(at: x + 2)
                line.setPackedCell(updated, at: x)
                let tail = cellArena.pack(
                    attribute: cell.attribute, scalar: 0,
                    widthState: .spacerTail,
                    payloadCode: cell.packed.payloadCode,
                    semanticContentCode: cell.packed.semanticContentCode)!
                line.setPackedCell(tail, at: x + 1)
                // The cursor goes after the tail. A tail on the right margin
                // keeps the cursor on it, with a wrap pending.
                if x + 1 == right {
                    buffer.x = right
                    buffer.pendingWrap = true
                } else {
                    buffer.x = x + 2
                }
                return true
            }

            guard wraparound, x == right,
                  lineIndex == buffer.y + buffer.yBase else {
                return false
            }
            let line = buffer.lines[lineIndex]
            line.setPackedCell(cell.packed.demotedToNarrowBlank(), at: x)
            buffer.x = x
            buffer.insertCharacter(updated)
            updateRange(borrowing: buffer, lineIndex)
            updateRange(borrowing: buffer, buffer.y)
            return true
        }

        /// Inserts a prefix of batchable scalars, narrow and wide mixed, with
        /// one call. Difficult scalars stay on the existing path below.
        func insertScalarBatch() -> Bool {
            guard batchingEnabled, hasNext(), buffer.allowsBulkInsert else { return false }
            guard let first = batchableScalar(at: inputIndex) else { return false }
            guard joinWithPrevious(first.value, properties: first.properties,
                                   width: Int(first.width)) == .breaks else {
                return false
            }
            // One batchable scalar does not pay for the scratch buffers: the
            // scalar path below inserts it without any allocation. Requiring a
            // second one keeps base+combining-mark text (NFD Latin, Hebrew,
            // Devanagari) off the bulk path, where every base character would
            // otherwise set up a batch of one.
            let secondIndex = inputIndex + first.size
            guard secondIndex < totalCount,
                  let second = batchableScalar(at: secondIndex),
                  first.properties | second.properties == 0 ||
                  UnicodeUtil.graphemeJoinNonEmojiModifier(
                    previous: first.value, previousProperties: first.properties,
                    incoming: second.value,
                    incomingProperties: second.properties,
                    incomingWidth: Int(second.width)) == .breaks else {
                return false
            }

            let batchStart = inputIndex
            let capacity = min(256, bytesLeft())
            return withUnsafeTemporaryAllocation(of: UInt32.self, capacity: capacity) { scalars in
                withUnsafeTemporaryAllocation(of: UInt8.self, capacity: capacity) { sizes in
                    withUnsafeTemporaryAllocation(of: UInt8.self, capacity: capacity) { widths in
                        scalars.baseAddress!.initialize(to: first.value)
                        sizes.baseAddress!.initialize(to: UInt8(first.size))
                        widths.baseAddress!.initialize(to: first.width)
                        scalars.baseAddress!.advanced(by: 1).initialize(to: second.value)
                        sizes.baseAddress!.advanced(by: 1).initialize(to: UInt8(second.size))
                        widths.baseAddress!.advanced(by: 1).initialize(to: second.width)
                        var scan = batchStart + first.size + second.size
                        var count = 2
                        var columns = Int(first.width) + Int(second.width)
                        var previousValue = second.value
                        var previousProperties = second.properties
                        while scan < totalCount && count < capacity {
                            guard let next = batchableScalar(at: scan) else { break }
                            // Every batched scalar is one or two columns wide
                            // and is not a regional indicator or emoji modifier,
                            // so a pair with no break property on either side
                            // always breaks.
                            if previousProperties | next.properties != 0,
                               UnicodeUtil.graphemeJoinNonEmojiModifier(
                                previous: previousValue,
                                previousProperties: previousProperties,
                                incoming: next.value,
                                incomingProperties: next.properties,
                                incomingWidth: Int(next.width)) != .breaks {
                                break
                            }
                            previousValue = next.value
                            previousProperties = next.properties
                            scalars.baseAddress!.advanced(by: count).initialize(to: next.value)
                            sizes.baseAddress!.advanced(by: count).initialize(to: UInt8(next.size))
                            widths.baseAddress!.advanced(by: count).initialize(to: next.width)
                            columns += Int(next.width)
                            count += 1
                            scan += next.size
                        }
                        defer {
                            scalars.baseAddress!.deinitialize(count: count)
                            sizes.baseAddress!.deinitialize(count: count)
                            widths.baseAddress!.deinitialize(count: count)
                        }
                        let inserted = buffer.insertScalarRun(
                            UnsafeBufferPointer(start: scalars.baseAddress!, count: count),
                            widths: UnsafeBufferPointer(start: widths.baseAddress!, count: count),
                            columns: columns, styleID: curStyleID, payloadCode: hyperlinkPayloadCode)
                        if inserted > 0 {
                            var consumedBytes = 0
                            var index = 0
                            while index < inserted {
                                consumedBytes += Int(sizes[index])
                                index += 1
                            }
                            inputIndex = batchStart + consumedBytes
                            cursorStartsNewGrapheme = false
                            previousScalar = scalars[inserted - 1]
                        }
                        if inserted < count {
                            // The scalar path must process the suffix. This
                            // preserves no-wrap repeated-overwrite behavior.
                            batchingEnabled = false
                        }
                        return inserted > 0
                    }
                }
            }
        }

        func putBack(_ code: UInt8) {
            var pending = [code]
            pending.reserveCapacity(bytesLeft() + 1)
            while hasNext() {
                pending.append(getNext())
            }
            readingBuffer.putbackBuffer = pending
        }

        updateRange(borrowing: buffer, buffer.y)
        while hasNext() {
            if insertScalarBatch() {
                continue
            }
            var chWidth: Int = 0
            // The decoded scalar. Charset mappings, the only multi-scalar
            // characters, insert and continue before it is read.
            var decoded = Unicode.Scalar(UInt8(0))
            let code = getNext()
            
            let n = UnicodeUtil.expectedSizeFromFirstByte(code)

            if n == -1 || n == 1 {
                // n == -1 means an Invalid UTF-8 sequence, client sent us some junk, happens if we run
                // with the wrong locale set for example if LANG=en, still we handle it here

                // get charset replacement character
                // charset are only defined for ASCII, therefore we only
                // search for an replacement char if code < 127
                if code < 127 && charset != nil {
                    
                    // Notice that the charset mapping can contain the dutch unicode sequence for "ij",
                    // so it is not a simple byte, it is a Character
                    if let str = charset! [UInt8 (code)] {
                        let ch = str.first!
                        
                        // Every single mapping in the charset only takes one slot
                        chWidth = 1
                        buffer.insertCharacter(makePackedCell(styleID: curStyleID,
                                                              character: ch,
                                                              width: Int8(chWidth),
                                                              payloadCode: hyperlinkPayloadCode))
                        previousScalar = ch.unicodeScalars.last?.value ?? 0
                        cursorStartsNewGrapheme = false
                        continue
                    }
                }
                
                let rune = UnicodeScalar (code)
                chWidth = UnicodeUtil.columnWidth(rune: rune)
                if chWidth > 0 {
                    buffer.insertCharacter(makePackedCell(styleID: curStyleID,
                                                          scalar: rune,
                                                          width: Int8(chWidth),
                                                          payloadCode: hyperlinkPayloadCode))
                    previousScalar = UInt32(code)
                    cursorStartsNewGrapheme = false
                }
                continue
            } else if bytesLeft() >= (n-1) {
                // Decode the sequence in place; a temporary [UInt8] fed to
                // UTF8.decode costs a heap allocation per character. On
                // malformed input all n expected bytes stay consumed, even
                // when the offending byte could start a new sequence — the
                // same policy as the UTF8.decode call this replaces.
                var value = UInt32(code) & (0x7F >> UInt32(n))
                var wellFormed = true
                for _ in 1..<n {
                    let byte = getNext()
                    if byte & 0xC0 != 0x80 {
                        wellFormed = false
                    }
                    value = (value << 6) | (UInt32(byte) & 0x3F)
                }
                // Unicode.Scalar.init rejects surrogates and values above
                // 0x10FFFF; the minimum rejects overlong encodings.
                let minimum: UInt32 = n == 2 ? 0x80 : (n == 3 ? 0x800 : 0x10000)
                if wellFormed, value >= minimum, let scalar = Unicode.Scalar(value) {
                    decoded = scalar
                } else {
                    // Invalid UTF-8 sequence, fall back to interpreting the first byte
                    let rune = UnicodeScalar(code)
                    chWidth = UnicodeUtil.columnWidth(rune: rune)
                    if chWidth > 0 {
                        buffer.insertCharacter(makePackedCell(styleID: curStyleID,
                                                              scalar: rune,
                                                              width: Int8(chWidth),
                                                              payloadCode: hyperlinkPayloadCode))
                        previousScalar = UInt32(code)
                        cursorStartsNewGrapheme = false
                    }
                    continue
                }

                chWidth = UnicodeUtil.columnWidth(rune: decoded)
            } else {
                putBack(code)
                return
            }

            if chWidth < 0 {
                continue
            }

            // UnicodeUtil.columnWidth(of:regionalIndicatorWidth:) repeats the
            // width rules below for a whole grapheme, so the macOS marked-text
            // overlay can lay out text before it is inserted. Keep the two in
            // step; GraphemeColumnWidthTests compares them.
            //
            // When regionalIndicatorWidth is .narrow, override individual RI width to 1.
            // The combining logic below will widen the pair to 2 when they form a flag.
            let narrowRI = options.regionalIndicatorWidth == .narrow
            if narrowRI, chWidth == 2, UnicodeUtil.isRegionalIndicator(decoded) {
                chWidth = 1
            }

            // Each path that reaches this point starts with one valid multi-byte
            // scalar. ASCII and malformed input continue above, incomplete input
            // returns, and charset mappings continue after inserting their
            // possibly multi-scalar Character. The decoder's scalar serves the
            // width, regional-indicator, combining and insertion checks, so an
            // ordinary codepoint never becomes a String-backed Character.
            do {
                let firstScalar = decoded
                // Check if we should try to combine this character with the previous one.
                // This applies to:
                // 1. Unicode combining characters (diacritics, etc.)
                // 2. Emoji skin tone modifiers (e.g., 🖐 + 🏾 = 🖐🏾)
                // 3. Zero Width Joiner (ZWJ) for emoji sequences (e.g., 👩 + ZWJ + 👩 + ZWJ + 👦 = 👩‍👩‍👦)
                // 4. Variation selectors (e.g., U+FE0F for emoji presentation of ❤️)
                // 5. Any character following a ZWJ (to complete the sequence)
                // All range tests, no stdlib property getters: materializing
                // Unicode.Scalar.Properties allocates a runtime-sized value,
                // whose stack probes would run on every call even when the
                // test itself is skipped. A combining-class test is not
                // needed either: every scalar with a nonzero canonical
                // combining class has column width 0 (enforced by
                // testCombiningScalarsAreZeroWidth), so the chWidth test
                // already covers UnicodeUtil.isCombining(firstScalarValue).
                let firstScalarValue = firstScalar.value
                let graphemeProperties = UnicodeUtil.graphemeProperties(firstScalarValue)
                // Two table lookups rule out every pair that UAX #29 breaks
                // unconditionally. Only a pair that survives them pays for
                // combinedGraphemeScalars, which builds a String and asks the
                // stdlib to segment it.
                var target: (y: Int, x: Int)?
                var combinedScalars: [UInt32]?
                let join = joinWithPrevious(firstScalarValue,
                                            properties: graphemeProperties,
                                            width: chWidth)
                if chWidth > 0 {
                    cursorStartsNewGrapheme = false
                }
                if join != .breaks {
                    target = combiningTarget(in: buffer)
                    if let target {
                        let lastCell = buffer.lines[target.y]
                            .packedView(at: target.x)
                        previousScalar = lastCell.lastScalarValue() ?? 0
                        if join == .joins {
                            combinedScalars = lastCell.getScalarValues(
                                appending: firstScalarValue)
                        } else {
                            combinedScalars = combinedGraphemeScalars(
                                lastCell, appending: firstScalar)
                        }
                    } else {
                        previousScalar = 0
                    }
                }

                if let target, let newScalars = combinedScalars {
                    // Fetch the glyph before the cursor, and attempt to combine it.
                    let existingLine = buffer.lines[target.y]
                    let lastx = target.x
                    let cell = existingLine.packedView(at: lastx)

                    let oldSize = cell.width
                    let isVs16 = firstScalar.value == 0xFE0F
                    let isVs15 = firstScalar.value == 0xFE0E
                    let needsEmojiVariationCheck = isVs16 || isVs15
                    if needsEmojiVariationCheck {
                        let baseScalar = cell.lastScalarValue().flatMap(Unicode.Scalar.init)
                        if baseScalar == nil || !UnicodeUtil.isEmojiVs16Base(rune: baseScalar!) {
                            continue
                        }
                    }
                    if isVs16 {
                        if oldSize == 2 {
                            let updated = cellArena.replacingContent(
                                of: cell.packed, with: newScalars, widthState: .wide)!
                            existingLine.setPackedCell(updated, at: lastx)
                        } else if !widenCombinedCell(
                                lineIndex: target.y, x: lastx, cell: cell,
                                scalars: newScalars) {
                            let updated = cellArena.replacingContent(
                                of: cell.packed, with: newScalars, widthState: .narrow)!
                            existingLine.setPackedCell(updated, at: lastx)
                        }
                    } else if isVs15 {
                        let updated = cellArena.replacingContent(
                            of: cell.packed, with: newScalars, widthState: .narrow)!
                        existingLine.setPackedCell(updated, at: lastx)
                        if oldSize == 2 {
                            let tail = existingLine.packedCell(at: lastx + 1)
                            existingLine.setPackedCell(tail.demotedToNarrowBlank(), at: lastx + 1)
                        }
                        if oldSize == 2 {
                            // The cursor goes after the narrowed glyph. With a
                            // pending wrap it is on the old tail, which is that
                            // column.
                            if buffer.pendingWrap {
                                buffer.pendingWrap = false
                            } else if buffer.x > 0 {
                                buffer.x -= 1
                            }
                        }
                    } else if narrowRI && UnicodeUtil.isRegionalIndicator(firstScalar) &&
                              oldSize == 1 {
                        // In narrow mode, two width-1 RIs combine into a width-2 flag.
                        if !widenCombinedCell(
                            lineIndex: target.y, x: lastx, cell: cell,
                            scalars: newScalars) {
                            let updated = cellArena.replacingContent(
                                of: cell.packed, with: newScalars,
                                widthState: .narrow)!
                            existingLine.setPackedCell(updated, at: lastx)
                        }
                    } else if UnicodeUtil.widensJoinedCell(
                                incoming: firstScalarValue,
                                properties: graphemeProperties,
                                width: chWidth) &&
                              oldSize != 2 {
                        if !widenCombinedCell(
                            lineIndex: target.y, x: lastx, cell: cell,
                            scalars: newScalars) {
                            let updated = cellArena.replacingContent(
                                of: cell.packed, with: newScalars,
                                widthState: .narrow)!
                            existingLine.setPackedCell(updated, at: lastx)
                        }
                    } else {
                        let state: PackedCell.WidthState = oldSize == 2 ? .wide : .narrow
                        let updated = cellArena.replacingContent(
                            of: cell.packed, with: newScalars, widthState: state)!
                        existingLine.setPackedCell(updated, at: lastx)
                    }
                    previousScalar = newScalars.last ?? 0
                    updateRange(borrowing: buffer, target.y)
                    continue
                }
                if chWidth == 0 {
                    continue
                }
                // The accessibility stack might not need this
                //let screenReaderMode = options.screenReaderMode
                //if screenReaderMode {
                //    emitChar (ch)
                //}
                buffer.insertCharacter(makePackedCell(styleID: curStyleID,
                                                      scalar: firstScalar,
                                                      width: Int8(chWidth),
                                                      payloadCode: hyperlinkPayloadCode))
                previousScalar = firstScalarValue
            }
        }
        updateRange(borrowing: buffer, buffer.y)
        readingBuffer.putbackBuffer.removeAll(keepingCapacity: true)
    }

    public func getCharacter (for charData: CharData) -> Character
    {
        charData.getCharacter()
    }

    public func getText(for charData: CharData) -> String
    {
        charData.getText()
    }

    public func makeCharData (attribute: Attribute, code: Int32, size: Int8 = 1) -> CharData
    {
        return CharData (attribute: attribute, code: code, size: size)
    }

    @inline(__always)
    private func makePackedCell(styleID: UInt16, scalar: UnicodeScalar,
                                width: Int8, payloadCode: UInt16 = 0) -> PackedCell
    {
        let widthState: PackedCell.WidthState = width == 2 ? .wide :
            (width == 0 ? .spacerTail : .narrow)
        guard let cell = cellArena.pack(styleID: styleID, scalar: scalar.value,
                                        widthState: widthState,
                                        payloadCode: payloadCode) else {
            preconditionFailure("The terminal cell arena is full")
        }
        return cell
    }

    @inline(__always)
    private func makePackedCell(styleID: UInt16, character: Character,
                                width: Int8, payloadCode: UInt16 = 0) -> PackedCell
    {
        let widthState: PackedCell.WidthState = width == 2 ? .wide :
            (width == 0 ? .spacerTail : .narrow)
        guard let cell = cellArena.pack(styleID: styleID, character: character,
                                        widthState: widthState,
                                        payloadCode: payloadCode) else {
            preconditionFailure("The terminal cell arena is full")
        }
        return cell
    }

    // These helpers do not reclaim styles. Only `setCurrentAttribute` does
    // that. When the table is full, these cells use the default style.
    @inline(__always)
    private func makePackedCell(attribute: Attribute, scalar: UnicodeScalar,
                                width: Int8) -> PackedCell
    {
        let styleID = cellArena.intern(attribute: attribute) ?? 0
        return makePackedCell(styleID: styleID, scalar: scalar, width: width)
    }

    @inline(__always)
    private func makePackedCell(attribute: Attribute, character: Character,
                                width: Int8) -> PackedCell
    {
        let styleID = cellArena.intern(attribute: attribute) ?? 0
        return makePackedCell(styleID: styleID, character: character, width: width)
    }

    public func makeCharData (attribute: Attribute, char: Character, size: Int8 = 1) -> CharData
    {
        var result = CharData(attribute: attribute, code: 0, size: size)
        result.setCharacter(char, size: Int32(size))
        return result
    }

    public func makeCharData (attribute: Attribute, scalar: UnicodeScalar, size: Int8 = 1) -> CharData
    {
        return makeCharData (attribute: attribute, code: Int32 (scalar.value), size: size)
    }

    public func updateCharData (_ charData: inout CharData, char: Character, size: Int32)
    {
        charData.setCharacter(char, size: size)
    }

    public func updateCharData (_ charData: inout CharData, code: Int32, size: Int32)
    {
        charData.setValue (code: code, size: size)
    }
    
//    func insertCharacter2(_ charData: CharData) {
//        let buffer = self.buffer
//        var chWidth = Int (charData.width)
//
//        let right = marginMode ? buffer.marginRight : cols - 1
//        // goto next line if ch would overflow
//        // TODO: needs a global min terminal width of 2
//        // FIXME: additionally ensure chWidth fits into a line
//        //   -->  maybe forbid cols<xy at higher level as it would
//        //        introduce a bad runtime penalty here
//        if buffer.x + chWidth - 1 > right {
//            // autowrap - DECAWM
//            // automatically wraps to the beginning of the next line
//            if wraparound {
//                buffer.x = marginMode ? buffer.marginLeft : 0
//
//                if buffer.y >= buffer.scrollBottom {
//                    scroll (isWrapped: true)
//                } else {
//                    // The line already exists (eg. the initial viewport), mark it as a
//                    // wrapped line
//                    buffer.y += 1
//                    buffer.lines [buffer.y].isWrapped = true
//                }
//                // row changed, get it again
//            } else {
//                if (chWidth == 2) {
//                    // FIXME: check for xterm behavior
//                    // What to do here? We got a wide char that does not fit into last cell
//                    return
//                }
//                // FIXME: Do we have to set buffer.x to cols - 1, if not wrapping?
//                buffer.x = right
//            }
//        } 
//        let bufferRow = buffer.lines [buffer.y + buffer.yBase]
//
//        var empty = CharData.Null
//        empty.attribute = curAttr
//        // insert mode: move characters to right
//        if insertMode {
//            // right shift cells according to the width
//            bufferRow.insertCells (pos: buffer.x, n: chWidth, rightMargin: marginMode ? buffer.marginRight : cols-1, fillData: empty)
//            // test last cell - since the last cell has only room for
//            // a halfwidth char any fullwidth shifted there is lost
//            // and will be set to eraseChar
//            let lastCell = bufferRow [cols - 1]
//            if lastCell.width == 2 {
//                bufferRow [cols - 1] = empty
//            }
//        }
//
//        // write current char to buffer and advance cursor
//        if buffer.x >= cols {
//            buffer.x = cols-1
//        }
//        bufferRow [buffer.x] = charData
//        buffer.x += 1
//
//        // fullwidth char - also set next cell to placeholder stub and advance cursor
//        // for graphemes bigger than fullwidth we can simply loop to zero
//        // we already made sure above, that buffer.x + chWidth will not overflow right
//        if chWidth > 0 {
//            chWidth -= 1
//            while chWidth != 0 && buffer.x < buffer.cols {
//                bufferRow [buffer.x] = empty
//                buffer.x += 1
//                chWidth -= 1
//            }
//        }
//    }

    final func cmdLineFeed ()
    {
        cmdLineFeedBasic ()
    }
    
    final func cmdLineFeedBasic ()
    {
        // Start the borrow from the stored property. The public `buffer`
        // getter returns an owned reference and adds ARC work to each line feed.
        cmdLineFeedBasic(buffer: _buffer)
    }

    /// Line feed with the parser's local copy of the active buffer. See
    /// `handlePrintBorrowed(_:activeBuffer:)`.
    @inline(__always)
    final func cmdLineFeedBasic (activeBuffer: inout Buffer)
    {
        if _buffer !== activeBuffer { activeBuffer = _buffer }
        cmdLineFeedBasic(buffer: activeBuffer)
    }

    private func cmdLineFeedBasic (buffer: borrowing Buffer)
    {
        cursorStartsNewGrapheme = true
        let by = buffer.y
        var movedToNextLine = false
        
        let canScroll = !marginMode || (buffer.x >= buffer.marginLeft && buffer.x <= buffer.marginRight)
        if by == buffer.scrollBottom {
            if canScroll {
                scroll(buffer: buffer, wrapCause: .none)
                movedToNextLine = true
            }
        } else if by == _rows - 1 {
        } else {
            buffer.y = by + 1
            movedToNextLine = true
            // An explicit line feed into an existing row ends any soft wrap
            // that row carried, as in xterm.js. Programs that repaint in place
            // (Claude Code and other Ink apps redraw the screen with CR LF after
            // a SIGWINCH) write new lines over rows that a narrowing reflow
            // marked as continuations; a surviving flag makes the next widening
            // reflow join those unrelated lines onto the ones above them. The
            // scrolling branch above needs nothing: it brings in an unwrapped row.
            let line = buffer.lines[buffer.yBase + buffer.y]
            if line.isWrapped {
                // Splitting a wrapped paragraph can change letter shapes
                // on both sides. Request a redraw for both paragraphs.
                line.isWrapped = false
                updateRange(borrowing: buffer, startLine: by, endLine: buffer.y)
            }
            line.bidiState = _currentBidiState
        }
        
        // A line feed cancels a pending wrap, also when the cursor does not
        // move. Test first: a store on each line feed costs cycles.
        if buffer.pendingWrap {
            buffer.pendingWrap = false
        }

        finishSemanticLineAdvance(buffer: buffer, movedToNextLine: movedToNextLine)

        // Do not notify the delegate for each line feed. Built-in owners use
        // range changes and the combined scroll notification. A callback here
        // also loads the weak delegate for each line, which is a large cost for
        // scrolling workloads.
        
        if lineFeedMode {
            buffer.x = usingMargins() ? buffer.marginLeft : 0
        }
    }

    /// The only writer of the continuation epoch (R1). It runs after
    /// `scroll()` has resolved which line object the cursor landed on, so the
    /// push, splice, and recycle scroll branches cannot disagree; the epoch
    /// then travels with the line object.
    ///
    /// Stamping is gated on the interaction state (A.2): it stamps the active
    /// group's ID only while a prompt or its input is being written, never
    /// after submission. The user's submission (R4) normally precedes the
    /// pty's echoed CRLF, so echoed-Enter and pre-`C` output rows (PS0, DEBUG
    /// traps) land in the `.submitted` state and are never stamped.
    ///
    /// Each line feed calls this. Keep the two guards inline: as one function,
    /// the compiler saves six register pairs before the first guard, and the
    /// common case returns without work.
    @inline(__always)
    private func finishSemanticLineAdvance(buffer: borrowing Buffer, movedToNextLine: Bool) {
        guard movedToNextLine else { return }
        // E.4 / R1: stamp only, never write nil. An LF while submitted must not
        // clear a dead group's epoch (that is a destruction path outside R1's
        // list), so a non-stamping advance leaves the row untouched. This is
        // the common case, so test it before any row lookup.
        switch buffer.semanticInput {
        case .prompt, .armed: break
        case .idle, .submitted: return
        }
        stampSemanticContinuation(buffer: buffer)
    }

    @inline(never)
    private func stampSemanticContinuation(buffer: borrowing Buffer) {
        let row = buffer.yBase + buffer.y
        guard row >= 0, row < buffer.lines.count else { return }
        let line = buffer.lines[row]
        let active = buffer.activeSemanticGroupID
        if let existing = line.semanticHardContinuationGroup, existing != active {
            // Absorbing a row that a now-dead group stamped: drop its stale
            // prompt/input cell tags so leftover cells cannot inflate the
            // active group's offset walk.
            buffer.clearStaleSemanticCells(on: line)
        }
        line.semanticHardContinuationGroup = active
    }

    /// A narrow backstop: `C`/`D` clears the epoch from the row the cursor
    /// occupies when input ends, for the rare case where the pty's echoed
    /// CRLF preceded the user's submission and the landing row was stamped.
    /// With A.2's armed-gated stamping this is usually a no-op.
    private func clearEchoedEnterContinuationBeforeOutput() {
        let row = buffer.yBase + buffer.y
        guard row >= 0, row < buffer.lines.count else { return }
        buffer.lines[row].semanticHardContinuationGroup = nil
    }

    //
    // Backspace handler (Control-h)
    //
    func cmdBackspace ()
    {
        cursorStartsNewGrapheme = true
        let buffer = self.buffer
        if reverseWrapActive {
            reverseWrapBackward (count: 1)
            return
        }
        restrictCursor()

        let left = marginMode ? buffer.marginLeft : 0

        if buffer.x > left {
            buffer.x -= 1
        } else {
            if buffer.x < left && buffer.x > 0 {
                // This compensates for the scenario where backspace is supposed to move one step
                // backwards if the "x" position is behind the left margin.
                // Test BS_MovesLeftWhenLeftOfLeftMargin
                buffer.x -= 1
            } else if buffer.x > left {
                // If we have not reached the limit, we can go back, otherwise stop at the margin
                // Test BS_StopsAtLeftMargin
                buffer.x -= 1
            
            }
        }
    }
    
    func cmdCarriageReturn ()
    {
        cursorStartsNewGrapheme = true
        let buffer = self.buffer
        if marginMode {
            if buffer.x < buffer.marginLeft {
                buffer.x = 0
            } else {
                buffer.x = buffer.marginLeft
            }
        } else {
            buffer.x = 0
        }
    }
    
    //
    // Horizontal tab (control-i)
    //
    func cmdTab ()
    {
        cursorStartsNewGrapheme = true
        let buffer = self.buffer
        // As xterm, TAB keeps a pending wrap, so the next character goes to
        // the next line. With DECSET 41 (more(1) fix) and DECAWM, TAB wraps
        // first and then moves to the tab stop.
        if buffer.pendingWrap {
            guard cold.moreFix && wraparound else {
                return
            }
            tabWrapForMoreFix()
        }
        buffer.x = buffer.nextTabStop (marginMode: marginMode)
    }

    // SO
    // ShiftOut (Control-N) Switch to alternate character set.  This invokes the G1 character set
    func cmdShiftOut ()
    {
        setgLevel (1)
    }
    
    // SI
    // ShiftIn (Control-O) Switch to standard character set.  This invokes the G0 character set
    func cmdShiftIn ()
    {
        setgLevel(0)
    }
    
    // Operating System Commands (OSC)

    // MARK: - OSC 133 semantic prompts
    //
    // Store only what the shell said, derive everything else: the buffer
    // stores shell-authored marks and one hard-continuation bit per line;
    // row classification, click eligibility, and logical offsets are all
    // computed on demand from that stored state.

    /// Returns the OSC 133 semantic role for a cell addressed relative to the
    /// start of the active buffer (including scrollback).
    public func semanticContent(at position: Position) -> SemanticContent? {
        guard position.col >= 0, position.col < cols,
              position.row >= 0, position.row < buffer.lines.count else {
            return nil
        }
        return buffer.lines[position.row].packedView(at: position.col).semanticContent
    }

    /// Returns the shell-authored OSC 133 marks stored on a buffer row.
    public func semanticPromptMarks(at row: Int) -> [SemanticPromptAnchor] {
        buffer.semanticPromptMarks(at: row)
    }

    /// The current buffer-absolute row of a line captured earlier, or nil if
    /// scrollback trimming or recycling has since destroyed it. Hosts that
    /// defer an action can use the line identity and `recycleGeneration` to
    /// check that the line still holds the same content.
    public func semanticRow(forLineIdentity line: BufferLine,
                            recycleGeneration: UInt64) -> Int? {
        guard line.recycleGeneration == recycleGeneration else { return nil }
        return buffer.absoluteRow(of: line)
    }

    /// The `BufferLine` at a buffer-absolute row.
    public func bufferLine(atRow row: Int) -> BufferLine? {
        guard row >= 0, row < buffer.lines.count else { return nil }
        return buffer.lines[row]
    }

    /// Returns the derived classification of a buffer row: `initial` for a
    /// row carrying a group-opening mark, `continuation` for a row reachable
    /// from one through soft wraps or hard continuations, nil otherwise.
    /// Hosts use this for gutter marks and prompt navigation.
    public func semanticRowKind(at row: Int) -> SemanticPromptKind? {
        buffer.semanticRowKind(at: row)
    }

    /// The primary marker for the active OSC 133 prompt group.
    public var activeSemanticPromptOrigin: Position? {
        buffer.activeSemanticPromptOrigin
    }

    /// Sends user input through the terminal so semantic interaction state and
    /// transport cannot diverge. Hosts should use this path for keyboard,
    /// paste, and programmatic input.
    public func sendUserInput(_ data: ArraySlice<UInt8>) {
        registerUserInput(data)
        tdel?.send(source: self, data: data)
    }

    /// Updates semantic interaction state for input delivered by a view.
    ///
    /// Thread contract: this mutates the incremental scanner state and the
    /// buffer's interaction state, so it must run on the terminal's processing
    /// thread — the same thread that calls `feed`. GUI views send on that
    /// thread; `HeadlessTerminal.send` marshals onto its effective queue
    /// (`dispatchQueue ?? .main`) so this still runs, serialized with `feed`,
    /// for hosts that forward pointer clicks (do not delete that hop as dead
    /// code — it is the submission heuristic that keeps clicks from injecting
    /// into a running program).
    func registerUserInput(_ data: ArraySlice<UInt8>) {
        // A wrong suspension costs one dead click; a wrong arm injects bytes
        // into a child process. Heuristics only ever move toward `submitted`,
        // never toward `armed`; the next OSC 133 `B` re-arms.
        if scanUserInputForSubmission(data), buffer.semanticInput == .armed {
            buffer.semanticInput = .submitted
        }
    }

    // An incremental, byte-at-a-time scanner for submission heuristics. It
    // holds no cross-call buffer: a bracketed paste, or any escape sequence,
    // may split across `sendUserInput` calls and the state simply carries
    // over. A malformed CSI whose "terminator" is the ESC of the next
    // sequence never swallows that ESC — an ESC seen mid-CSI abandons the
    // truncated one and starts a fresh escape.
    private enum SemanticScanState: Sendable {
        case ground
        case escape   // saw ESC
        case csi      // saw ESC [
        case ss3      // saw ESC O (SS3; keypad keys under DECKPAM)
    }
    private var semanticScanState: SemanticScanState = .ground
    private var semanticScanInPaste = false
    // Parameter/intermediate bytes of the CSI in progress, bounded so a
    // pathological run cannot grow it without limit.
    private var semanticScanParams: [UInt8] = []

    private func resetUserInputScanner() {
        semanticScanState = .ground
        semanticScanInPaste = false
        semanticScanParams.removeAll(keepingCapacity: true)
    }

    private func scanUserInputForSubmission(_ data: ArraySlice<UInt8>) -> Bool {
        var submission = false
        for byte in data {
            // A newline is never a valid byte inside an escape/CSI/SS3
            // sequence, so it aborts any in-progress one and, outside a
            // bracketed paste, is a submission. Handling it uniformly here is
            // what makes `ESC` then `Enter` (vi-mode) register instead of
            // being swallowed by a mid-sequence state reset.
            if byte == 0x0d || byte == 0x0a {
                if !semanticScanInPaste { submission = true }
                semanticScanState = .ground
                continue
            }
            switch semanticScanState {
            case .ground:
                if byte == 0x1b {
                    semanticScanState = .escape
                }
            case .escape:
                if byte == 0x5b {           // '['
                    semanticScanState = .csi
                    semanticScanParams.removeAll(keepingCapacity: true)
                } else if byte == 0x4f {    // 'O'
                    semanticScanState = .ss3
                } else if byte == 0x1b {
                    semanticScanState = .escape
                } else {
                    semanticScanState = .ground
                }
            case .csi:
                if (0x20...0x3f).contains(byte) {   // parameter and intermediate bytes
                    if semanticScanParams.count < 32 {
                        semanticScanParams.append(byte)
                    }
                    continue
                }
                if (0x40...0x7e).contains(byte) {   // final byte
                    if interpretSemanticCSI(final: byte) {
                        submission = true
                    }
                    semanticScanState = .ground
                } else if byte == 0x1b {
                    // Not a terminator: a new escape sequence begins here.
                    semanticScanState = .escape
                } else {
                    semanticScanState = .ground
                }
            case .ss3:
                // ESC O M is the keypad Enter under DECKPAM, which carries no
                // raw CR byte. Treat it as a submission (the safe side).
                if byte == 0x4d {   // 'M'
                    submission = true
                }
                semanticScanState = .ground
            }
        }
        return submission
    }

    /// Interprets a completed CSI while scanning outgoing input. Returns true
    /// when the sequence is a submission (the kitty Enter key report).
    private func interpretSemanticCSI(final: UInt8) -> Bool {
        let parameters = String(decoding: semanticScanParams, as: UTF8.self)
        switch final {
        case 0x7e: // '~' — bracketed paste markers
            if parameters == "200" {
                semanticScanInPaste = true
            } else if parameters == "201" {
                semanticScanInPaste = false
            }
            return false
        case 0x75: // 'u' — kitty keyboard protocol key report
            let fields = parameters.split(separator: ";", omittingEmptySubsequences: false)
            let keyCode = fields.first?.split(separator: ":", omittingEmptySubsequences: false).first
            guard keyCode == "13" else { return false }
            let modifierParts = fields.count > 1
                ? fields[1].split(separator: ":", omittingEmptySubsequences: false)
                : []
            let isRelease = modifierParts.count > 1 && modifierParts[1] == "3"
            return !isRelease
        default:
            return false
        }
    }

    /// R4: an alternate-screen switch, in either direction, ends the input
    /// region on both buffers and stops `.input` tagging on both.
    private func semanticNoteAlternateScreenSwitch() {
        for screenBuffer in [normalBuffer, altBuffer] {
            screenBuffer.semanticInput = .submitted
            // F.2b: reset both `.input` and `.prompt`, so a prompt hook that
            // launches a full-screen tool between `A` and `B` does not leave the
            // tool's output tagged as prompt.
            switch screenBuffer.semanticContent {
            case .input, .prompt:
                screenBuffer.semanticContent = .output
            case .none, .output:
                break
            }
        }
    }

    /// RIS / DECSTR return both buffers to `idle` and drop the semantic
    /// prompt state; DECSTR additionally clears the marks on the screen rows
    /// (a full reset is one of the three mark-destruction causes).
    private func resetSemanticPromptState(clearingScreenMarks: Bool) {
        for screenBuffer in [normalBuffer, altBuffer] {
            screenBuffer.semanticInput = .idle
            screenBuffer.semanticContent = .none
            screenBuffer.semanticClickMode = .none
            screenBuffer.semanticUsesSpecialCursorKeys = false
            screenBuffer.clearSemanticPromptGroup()
            if clearingScreenMarks {
                let top = screenBuffer.yBase
                let bottom = min(screenBuffer.yBase + rows, screenBuffer.lines.count)
                for row in top..<bottom {
                    screenBuffer.lines[row].destroySemanticState()
                }
            }
        }
        resetUserInputScanner()
    }

    private func semanticPromptModifiersAllow(_ modifiers: SemanticPromptClickModifiers) -> Bool {
        switch semanticPromptClickBehavior {
        case .disabled:
            return false
        case .enabled:
            // Any modifier the views use for their own gestures keeps the
            // click out of the semantic route under the default policy.
            return modifiers.isEmpty
        case .requireModifier(let required):
            return modifiers == required
        }
    }

    // MARK: OSC 133 click translation (R5)

    /// The logical geometry of the active prompt group, built once per click:
    /// the group's rows, and for each row the logical offset at its start,
    /// its logical (hard) line index, and the offset at that line's start.
    private struct SemanticGroupGeometry: Sendable {
        var rows: [Int] = []
        var rowStartOffset: [Int] = []
        var rowLine: [Int] = []
        var rowLineStartOffset: [Int] = []
        var totalOffset = 0
        var hasInput = false
    }

    /// Walks the active group's rows in order: the origin row, then every
    /// row reachable through the `isWrapped` chain or hard continuations.
    /// Soft-wrapped rows join with nothing; each hard boundary counts as one
    /// newline in the offset sequence (consumed by `cl=m`).
    private func semanticGroupGeometry() -> SemanticGroupGeometry? {
        guard let originRow = buffer.semanticPromptStartRow else {
            return nil
        }
        var geometry = SemanticGroupGeometry()
        var offset = 0
        var line = 0
        var lineStart = 0
        var row = originRow
        while true {
            geometry.rows.append(row)
            geometry.rowStartOffset.append(offset)
            geometry.rowLine.append(line)
            geometry.rowLineStartOffset.append(lineStart)
            offset += semanticInputCellCount(in: row, before: cols)
            if offset > geometry.rowStartOffset[geometry.rows.count - 1] {
                geometry.hasInput = true
            }
            let next = row + 1
            guard next < buffer.lines.count else { break }
            let nextLine = buffer.lines[next]
            if nextLine.isWrapped {
                row = next
            } else if buffer.rowContinuesActiveGroupHard(next) {
                // Follow a hard link (epoch or PS2/right group-joining mark) of
                // the active group only, so a dead group's stranded rows never
                // enter the geometry.
                offset += 1
                line += 1
                lineStart = offset
                row = next
            } else {
                break
            }
        }
        geometry.totalOffset = offset
        return geometry
    }

    /// Counts the input cells on a row strictly before `column`. A wide
    /// glyph counts once at its lead column; zero-width cells count zero.
    private func semanticInputCellCount(in row: Int, before column: Int) -> Int {
        let line = buffer.lines[row]
        let limit = min(column, min(cols, line.count))
        var count = 0
        for col in 0..<limit {
            let cell = line.packedView(at: col)
            if cell.semanticContent == .input, cell.width != 0 {
                count += 1
            }
        }
        return count
    }

    /// The logical offset of a position over the group's offset sequence:
    /// the number of input cells (and hard-boundary newlines) strictly
    /// before it. The column can be `cols`: for the cursor, a pending wrap
    /// (`Buffer.columnsBeforeCursor`) contributes the full row.
    private func semanticOffset(of position: Position, in geometry: SemanticGroupGeometry)
        -> (offset: Int, line: Int, offsetInLine: Int)? {
        guard let index = geometry.rows.firstIndex(of: position.row) else {
            return nil
        }
        let offset = geometry.rowStartOffset[index]
            + semanticInputCellCount(in: position.row, before: position.col)
        return (offset, geometry.rowLine[index], offset - geometry.rowLineStartOffset[index])
    }

    /// Normalizes a click on a wide glyph's trailing cell to its lead column.
    private func normalizeSemanticClickTarget(_ position: Position) -> Position {
        let line = buffer.lines[position.row]
        guard position.col < line.count else { return position }
        var column = position.col
        while column > 0,
              line.packedWidth(at: column) == 0,
              line.packedView(at: column).semanticContent == .input {
            column -= 1
        }
        return Position(col: column, row: position.row)
    }

    private func appendRepeatedSemanticSequence(_ sequence: [UInt8], count: Int,
                                                to data: inout [UInt8]) {
        guard count > 0 else { return }
        data.reserveCapacity(data.count + sequence.count * count)
        for _ in 0..<count {
            data.append(contentsOf: sequence)
        }
    }

    private func appendSemanticCursorMovement(right: Bool, count: Int, to data: inout [UInt8]) {
        guard count > 0 else { return }
        let sequence: [UInt8]
        if buffer.semanticUsesSpecialCursorKeys {
            // special_key=1 selects the CSI-u encodings the shell asked for.
            sequence = right
                ? [0x1b, 0x5b, 0x31, 0x75]
                : [0x1b, 0x5b, 0x31, 0x3b, 0x31, 0x75]
        } else if right {
            sequence = applicationCursor ? EscapeSequences.moveRightApp : EscapeSequences.moveRightNormal
        } else {
            sequence = applicationCursor ? EscapeSequences.moveLeftApp : EscapeSequences.moveLeftNormal
        }
        appendRepeatedSemanticSequence(sequence, count: count, to: &data)
    }

    private func appendSemanticVerticalMovement(down: Bool, count: Int, to data: inout [UInt8]) {
        guard count > 0 else { return }
        let sequence: [UInt8]
        if down {
            sequence = applicationCursor ? EscapeSequences.moveDownApp : EscapeSequences.moveDownNormal
        } else {
            sequence = applicationCursor ? EscapeSequences.moveUpApp : EscapeSequences.moveUpNormal
        }
        appendRepeatedSemanticSequence(sequence, count: count, to: &data)
    }

    /// Every strategy is a pure function of the cursor's and the click's
    /// logical offsets over the same sequence; they differ only in how the
    /// delta is emitted.
    private func semanticCursorMovementData(strategy: SemanticPromptCursorClickMode,
                                            cursor: Position, click: Position,
                                            geometry: SemanticGroupGeometry) -> [UInt8]? {
        guard let cursorInfo = semanticOffset(of: cursor, in: geometry),
              let clickInfo = semanticOffset(of: click, in: geometry) else {
            return nil
        }
        // `cl=line` rejects a click outside the cursor's logical line (not
        // its visual row: soft-wrapped rows are the same line).
        if strategy == .line, cursorInfo.line != clickInfo.line {
            return nil
        }
        let delta = clickInfo.offset - cursorInfo.offset
        if delta == 0 {
            return nil
        }
        var data: [UInt8] = []
        // The shell only defines special forward and backward keys, so with
        // special_key=1 vertical movement is emitted as horizontal steps
        // over the same sequence (hard boundaries cost one step each).
        let crossesLines = cursorInfo.line != clickInfo.line
        if crossesLines, !buffer.semanticUsesSpecialCursorKeys,
           strategy == .conservativeVertical || strategy == .smartVertical {
            appendSemanticCursorMovement(right: false, count: cursorInfo.offsetInLine, to: &data)
            appendSemanticVerticalMovement(down: clickInfo.line > cursorInfo.line,
                                           count: abs(clickInfo.line - cursorInfo.line), to: &data)
            appendSemanticCursorMovement(right: true, count: clickInfo.offsetInLine, to: &data)
        } else {
            appendSemanticCursorMovement(right: delta > 0, count: abs(delta), to: &data)
        }
        return data.isEmpty ? nil : data
    }

    /// R6: the shared arbiter entry point for the views. A fresh single click
    /// can clear an old selection and route if no selection remains at release.
    /// A drag, an active selection at release, and multi-clicks cannot route.
    @discardableResult
    public func handleSemanticPromptClick(at position: Position,
                                          modifiers: SemanticPromptClickModifiers,
                                          snapshot: SemanticPromptPointerSnapshot) -> Bool {
        guard snapshot.pressWasSemanticEligible,
              snapshot.clickCount == 1, !snapshot.didDrag,
              !snapshot.selectionIsActiveAtRelease else {
            return false
        }
        return handleSemanticPromptClick(at: position, modifiers: modifiers)
    }

    /// A cheap pre-check (no geometry, no routing) of whether a completed
    /// primary click could possibly route to the semantic prompt: the press
    /// was semantic-eligible and single, no drag or active selection at
    /// release, the modifier policy allows it, we are on the normal buffer,
    /// the buffer is armed, and a click mode is set.
    public func mightRouteSemanticPromptClick(modifiers: SemanticPromptClickModifiers,
                                              snapshot: SemanticPromptPointerSnapshot) -> Bool {
        guard snapshot.pressWasSemanticEligible,
              snapshot.clickCount == 1,
              !snapshot.didDrag,
              !snapshot.selectionIsActiveAtRelease,
              semanticPromptModifiersAllow(modifiers),
              !isCurrentBufferAlternate,
              buffer.semanticInput == .armed,
              buffer.semanticClickMode != .none else {
            return false
        }
        return true
    }

    /// Routes an eligible primary click to the active OSC 133 prompt.
    /// `position` is addressed relative to the start of the active buffer,
    /// matching the positions supplied by the Apple terminal views.
    /// Eligibility is re-derived at click time: the buffer must be armed,
    /// the clicked row must belong to the active group, and the target must
    /// resolve onto input cells.
    ///
    /// Thread contract: call this on the terminal's processing thread — the
    /// same thread that runs `feed` and `registerUserInput` — since it reads
    /// interaction state those paths mutate. Hosts that forward pointer events
    /// from another thread must marshal them onto that thread.
    @discardableResult
    public func handleSemanticPromptClick(at position: Position,
                                          modifiers: SemanticPromptClickModifiers = []) -> Bool {
        guard semanticPromptModifiersAllow(modifiers),
              !isCurrentBufferAlternate,
              buffer.semanticInput == .armed,
              position.col >= 0, position.col < cols,
              position.row >= 0, position.row < buffer.lines.count,
              let geometry = semanticGroupGeometry(),
              geometry.rows.contains(position.row),
              geometry.hasInput else {
            return false
        }

        switch buffer.semanticClickMode {
        case .none:
            return false
        case .clickEventsAbsolute, .clickEventsRelative:
            let x = position.col + 1
            let y: Int
            if buffer.semanticClickMode == .clickEventsRelative {
                guard let relativeOrigin = buffer.semanticPromptRelativeOrigin(for: position),
                      position.row >= relativeOrigin.row else {
                    return false
                }
                y = position.row - relativeOrigin.row
            } else {
                // Absolute rows are reported clamped to the viewport.
                y = min(max(position.row - buffer.yBase + 1, 1), rows)
            }
            sendResponse("\u{1b}[<0;\(x);\(y)M")
            return true
        case .cursorKeys(let strategy):
            // A pending wrap counts as the column after the cursor, so the
            // cursor's offset includes the full row.
            let cursor = Position(col: buffer.columnsBeforeCursor, row: buffer.yBase + buffer.y)
            guard geometry.rows.contains(cursor.row) else { return false }
            let target = normalizeSemanticClickTarget(position)
            guard let data = semanticCursorMovementData(strategy: strategy,
                                                        cursor: cursor,
                                                        click: target,
                                                        geometry: geometry) else {
                return false
            }
            // One concatenated write per click.
            sendRepeatedSemanticSequence(data)
            return true
        }
    }

    private func sendRepeatedSemanticSequence(_ data: [UInt8]) {
        tdel?.send(source: self, data: data[...])
    }

    // MARK: OSC 133 stream handling (R2, R4)

    private struct SemanticPromptOptions: Sendable {
        var kind = SemanticPromptKind.initial
        var clickEvents: SemanticPromptClickMode?
        var cursorKeys: SemanticPromptClickMode?
        var specialKeys = false

        var clickMode: SemanticPromptClickMode {
            clickEvents ?? cursorKeys ?? .none
        }
    }

    /// Parses the option fields of an OSC 133 action. Unknown option names
    /// (newer protocol extensions) are skipped; a known option with an
    /// unknown or malformed value poisons the whole sequence (returns nil)
    /// so it is ignored entirely: no cursor movement, no state change.
    private func parseSemanticPromptOptions(_ options: [Substring]) -> SemanticPromptOptions? {
        var result = SemanticPromptOptions()
        for option in options {
            guard let separator = option.firstIndex(of: "=") else { continue }
            let value = option[option.index(after: separator)...]
            switch option[..<separator] {
            case "k":
                switch value {
                case "i": result.kind = .initial
                case "r": result.kind = .right
                case "c": result.kind = .continuation
                case "s": result.kind = .secondary
                default: return nil
                }
            case "cl":
                switch value {
                case "line": result.cursorKeys = .cursorKeys(.line)
                case "m": result.cursorKeys = .cursorKeys(.multiple)
                case "v": result.cursorKeys = .cursorKeys(.conservativeVertical)
                case "w": result.cursorKeys = .cursorKeys(.smartVertical)
                default: return nil
                }
            case "click_events":
                switch value {
                case "0": result.clickEvents = nil
                case "1": result.clickEvents = .clickEventsAbsolute
                case "2": result.clickEvents = .clickEventsRelative
                default: return nil
                }
            case "special_key":
                switch value {
                case "0": result.specialKeys = false
                case "1": result.specialKeys = true
                default: return nil
                }
            default:
                continue
            }
        }
        return result
    }

    /// `A` and `N` perform a fresh-line: CR+LF unless already at the left
    /// margin. `k=r` is exempt and never reaches this.
    private func freshSemanticPromptLine() {
        let left = marginMode ? buffer.marginLeft : 0
        guard buffer.x != left || buffer.pendingWrap else { return }
        cmdCarriageReturn()
        cmdLineFeedBasic()
    }

    // OSC 133 — semantic prompts. Unknown actions, and options with unknown
    // or malformed values, are ignored entirely.
    func oscSemanticPrompt(_ data: ArraySlice<UInt8>) {
        guard !isCurrentBufferAlternate,
              let text = terminalStringUTF8(data),
              !text.isEmpty else { return }
        let fields = text.split(separator: ";", omittingEmptySubsequences: false)
        guard let actionField = fields.first, actionField.count == 1,
              let action = actionField.first else { return }
        guard let options = parseSemanticPromptOptions(Array(fields.dropFirst())) else { return }

        switch action {
        case "A", "N":
            let kind = options.kind
            if kind == .right {
                // R4: `k=r` is mark-only — no fresh-line, no origin change, and
                // no interaction-state transition (disarming clicks and
                // re-tagging echo as `.prompt` was a defect). It joins the
                // current group.
                markCurrentSemanticPrompt(kind: .right)
                return
            }
            freshSemanticPromptLine()
            if kind == .continuation {
                // A continuation prompt joins the current group and stores no
                // mark (continuation is a derived-only kind).
                buffer.semanticContent = .prompt(.continuation)
                buffer.semanticInput = .prompt
                return
            }
            // R2 group allocation. `N` always allocates. `A;k=i` reuses the
            // active group only per the identity reuse rule. `A;k=s` joins an
            // open group and anchors a new one only when none is open.
            let originRow = buffer.yBase + buffer.y
            let allocates: Bool
            if action == "N" {
                allocates = true
            } else if kind == .secondary {
                allocates = !buffer.hasSemanticPromptGroup
            } else {
                allocates = !buffer.canReuseSemanticGroup(atRow: originRow)
            }
            if allocates {
                // Repaint, right, and continuation markers do not start a
                // new shell prompt and must preserve live program status.
                if action == "A" { programStatusProcessExited() }
                buffer.beginSemanticPromptGroup(originRow: originRow)
                // F.2a: `freshSemanticPromptLine`'s LF stamped this landing row
                // with the OUTGOING group's epoch before we allocated. Clear it
                // so the new origin row is not later absorbed against its own
                // group's cells (E.4), wiping its prompt/input tags.
                if originRow >= 0, originRow < buffer.lines.count {
                    buffer.lines[originRow].semanticHardContinuationGroup = nil
                }
            }
            // F.2c: a primary prompt (a repaint `A;k=i` reuse, or any fresh
            // allocation) reconfigures the click options; a secondary join
            // (`A;k=s`) carries none and must not wipe the group's config.
            if kind == .initial || allocates {
                buffer.semanticClickMode = options.clickMode
                buffer.semanticUsesSpecialCursorKeys = options.specialKeys
            }
            markCurrentSemanticPrompt(kind: kind)
            buffer.semanticContent = .prompt(kind)
            buffer.semanticInput = .prompt
        case "P":
            // A mark action: it classifies the cells that follow but does not
            // move the cursor. `k=s`/`k=c`/`k=r` join the current group;
            // `k=i` follows the same reuse rule as `A`.
            let kind = options.kind
            if kind == .initial {
                if !buffer.canReuseSemanticGroup(atRow: buffer.yBase + buffer.y) {
                    buffer.beginSemanticPromptGroup(originRow: buffer.yBase + buffer.y)
                }
                // F.2c: options on both the allocate and reuse paths.
                buffer.semanticClickMode = options.clickMode
                buffer.semanticUsesSpecialCursorKeys = options.specialKeys
            }
            markCurrentSemanticPrompt(kind: kind)
            buffer.semanticContent = .prompt(kind)
        case "B", "I":
            buffer.semanticContent = .input
            buffer.semanticInput = .armed
        case "C", "D":
            buffer.semanticContent = .output
            buffer.semanticInput = .submitted
            clearEchoedEnterContinuationBeforeOutput()
        case "L":
            // A fresh-line with no classification change.
            freshSemanticPromptLine()
        default:
            return
        }
    }

    private func markCurrentSemanticPrompt(kind: SemanticPromptKind) {
        // Continuation is a derived row kind (R5); the row will classify as
        // a continuation through the hard-continuation chain, so storing a
        // mark for it is a bug by definition (R7).
        guard kind != .continuation else { return }
        let row = buffer.yBase + buffer.y
        buffer.setSemanticMark(kind: kind, row: row, column: buffer.x)
        refresh(startRow: buffer.y, endRow: buffer.y)
    }

    func resetAllColors ()
    {
        ansiColors = defaultAnsiColors
        tdel?.colorChanged (source: self, idx: nil)
    }
    
    func resetColor (_ number: Int)
    {
        guard ansiColors.indices.contains(number), defaultAnsiColors.indices.contains(number) else {
            return
        }
        ansiColors [number] = defaultAnsiColors [number]
        tdel?.colorChanged(source: self, idx: number)
    }
    
    func oscResetColor (_ data: ArraySlice<UInt8>)
    {
        if data == [] {
            resetAllColors()
        } else {
            if let param = terminalStringASCII(data) {
                let colors = param.split(separator: ";")
                for color in colors {
                    guard let n = Int (color) else { continue }
                    resetColor (n)
                }
            }
        }
    }
    
    // Implements OSC 7 ; URL which records the current working directory
    func oscSetCurrentDirectory (_ data: ArraySlice<UInt8>)
    {
        if !(tdel?.isProcessTrusted(source: self) ?? false) {
            return
        }
        var s = terminalStringUTF8(data)
        if s == nil {
            s = terminalStringASCII(data)
        }
        if let txt = s {
            hostCurrentDirectory = txt
            tdel?.hostCurrentDirectoryUpdated (source: self)
        }
    }
    
    // Implements OSC 6 ; URL which records the current document
    func oscSetCurrentDocument (_ data: ArraySlice<UInt8>)
    {
        if !(tdel?.isProcessTrusted(source: self) ?? false) {
            return
        }
        var s = terminalStringUTF8(data)
        if s == nil {
            s = terminalStringASCII(data)
        }
        if let txt = s {
            hostCurrentDocument = txt
            tdel?.hostCurrentDocumentUpdated (source: self)
        }
    }

    private enum ActiveHyperlink {
        case pending(String)
        case resolved(TinyAtom)
        case unavailable
    }

    private var activeHyperlink: ActiveHyperlink? = nil
    /// The payload codes this terminal holds, and the hyperlink atoms it can reuse. This is
    /// one reference, the same size as the `Set` it replaced, so the hot fields declared after
    /// it keep their offsets.
    private final class PayloadState {
        /// One bit for each 16-bit atom code this terminal holds.
        private var held = [UInt64](repeating: 0, count: 1 << 10)
        private(set) var count = 0
        /// The atom already made for a hyperlink payload this terminal still holds, so that a
        /// program that redraws a link, or a multiplexer such as tmux that re-sends it on
        /// every redraw, reuses one atom instead of spending a new one each time. Each payload
        /// has one slot: a collision costs one more atom, which the collector then frees.
        private var linkPayloads: [String?] = []
        private var linkCodes: [UInt16] = []
        private static let linkSlots = 1024
        /// Once this terminal holds this many payloads it collects on its own: twice what it
        /// held after the last collection, so the scan's cost is spread over the links it frees.
        var collectAtCount = 1024
        /// After a collection on exhaustion freed nothing, the distinct new links to pass before
        /// trying again, rather than scanning both buffers for every one.
        var linksUntilCollectRetry = 0

        func insert(_ code: UInt16) {
            let word = Int(code &>> 6), bit = UInt64(1) &<< UInt64(code & 63)
            if held[word] & bit == 0 {
                held[word] |= bit
                count += 1
            }
        }

        /// The held codes that `used` does not mark, removed from this state.
        func release(unused used: [UInt64]) -> [UInt16] {
            var released: [UInt16] = []
            for word in 0..<held.count {
                var free = held[word] & ~used[word]
                if free == 0 { continue }
                held[word] &= ~free
                while free != 0 {
                    released.append(UInt16(word &<< 6 | free.trailingZeroBitCount))
                    free &= free &- 1
                }
            }
            count -= released.count
            if !released.isEmpty {
                for slot in 0..<linkCodes.count where linkCodes[slot] != 0 {
                    let code = linkCodes[slot]
                    if used[Int(code &>> 6)] & (1 &<< UInt64(code & 63)) == 0 {
                        linkCodes[slot] = 0
                        linkPayloads[slot] = nil
                    }
                }
            }
            return released
        }

        /// Removes and returns every held code.
        func releaseAll() -> [UInt16] {
            release(unused: [UInt64](repeating: 0, count: 1 << 10))
        }

        /// The cache slot for `payload`: an FNV-1a hash of its UTF-8 bytes.
        static func slot(for payload: String) -> Int {
            var payload = payload
            let hash = payload.withUTF8 { bytes in
                var hash: UInt32 = 2_166_136_261
                for byte in bytes {
                    hash = (hash ^ UInt32(byte)) &* 16_777_619
                }
                return hash
            }
            return Int((hash ^ (hash &>> 16)) & UInt32(linkSlots - 1))
        }

        func linkCode(for payload: String, slot: Int) -> UInt16? {
            if linkCodes.isEmpty { return nil }
            let code = linkCodes[slot]
            return code != 0 && linkPayloads[slot] == payload ? code : nil
        }

        func setLinkCode(_ code: UInt16, for payload: String, slot: Int) {
            if linkCodes.isEmpty {
                linkCodes = [UInt16](repeating: 0, count: Self.linkSlots)
                linkPayloads = [String?](repeating: nil, count: Self.linkSlots)
            }
            linkCodes[slot] = code
            linkPayloads[slot] = payload
        }
    }
    private let payloads = PayloadState()

    /// State that SwiftTerm keeps only so that DECRQM and DECRQSS can report it.
    private final class ReportedOnlyState {
        /// The set DEC private modes in `reportedOnlyDECModes`.
        var decModes: Set<Int> = []
        /// DECSACE: 0 or 1 is stream, 2 is rectangle. SwiftTerm has no DECCARA or
        /// DECRARA, so the value changes nothing.
        var attributeChangeExtent = 0
    }

    /// DECPFF (18), DECPEX (19), DECHEBM (35) and DECNRCM (42). SwiftTerm has no
    /// printer, Hebrew keyboard or national replacement sets, so these modes
    /// only keep their state.
    static let reportedOnlyDECModes: Set<Int> = [18, 19, 35, 42]

    // This is a single reference after the hot fields, so that cold state does
    // not move their offsets. Only cold fields come after it.
    private let reportedOnly = ReportedOnlyState()

    /// Cold state for xterm features that are not only reported.
    final class ColdState {
        /// DECSET 41, xterm's fix for more(1): a TAB in the pending-wrap
        /// position wraps to the next line before it moves to the tab stop.
        var moreFix = false
        /// The color that the host set, and the color that OSC 10 set over it.
        /// OSC 110 restores the host color.
        var foregroundOverride: (host: Color, osc: Color)? = nil
        /// As `foregroundOverride`, for OSC 11 and OSC 111.
        var backgroundOverride: (host: Color, osc: Color)? = nil
    }

    // As `reportedOnly`, this is after the hot fields. Internal, so that
    // TerminalRarePaths.swift can use it.
    let cold = ColdState()

    @inline(never)
    private func resolveActiveHyperlink() -> TinyAtom? {
        guard let activeHyperlink else {
            return nil
        }

        switch activeHyperlink {
        case .pending(let payload):
            let slot = PayloadState.slot(for: payload)
            if let code = payloads.linkCode(for: payload, slot: slot) {
                let atom = TinyAtom.stored(code: code)
                self.activeHyperlink = .resolved(atom)
                return atom
            }
            if payloads.count >= payloads.collectAtCount {
                garbageCollectPayload()
            }
            var made = makePayload(value: payload)
            if made == nil {
                // The codes ran out: release what this terminal no longer holds in either
                // buffer, scrollback included, and try once more.
                if payloads.linksUntilCollectRetry == 0 {
                    garbageCollectPayload()
                    made = makePayload(value: payload)
                    if made == nil {
                        payloads.linksUntilCollectRetry = 256
                    }
                } else {
                    payloads.linksUntilCollectRetry -= 1
                }
            }
            guard let atom = made else {
                self.activeHyperlink = .unavailable
                return nil
            }
            payloads.setLinkCode(atom.code, for: payload, slot: slot)
            self.activeHyperlink = .resolved(atom)
            return atom
        case .resolved(let atom):
            return atom
        case .unavailable:
            return nil
        }
    }

    /// The print path calls this for each run: keep the no-link case inline and the rest out of line.
    @inline(__always)
    private func resolveActiveHyperlinkPayloadCode() -> UInt16 {
        guard activeHyperlink != nil else {
            return 0
        }
        return resolveActiveHyperlink()?.code ?? 0
    }

    /// Creates a payload atom whose lifetime is managed by this terminal.
    ///
    /// ``garbageCollectPayload()`` releases the atom after it is no longer present in
    /// either terminal buffer. The terminal also releases its remaining atoms when it
    /// is deinitialized. The terminal collects on its own while it processes input, so
    /// write the atom into a buffer cell before feeding more data, or it may be released
    /// and its code reissued.
#if SWIFTTERM_EMBEDDED
    public func makePayload(value: String) -> TinyAtom? {
        guard let atom = TinyAtom.lookup(value: value) else { return nil }
        payloads.insert(atom.code)
        return atom
    }
#else
    public func makePayload<Value: Sendable>(value: Value) -> TinyAtom? {
        guard let atom = TinyAtom.lookup(value: value) else {
            return nil
        }
        payloads.insert(atom.code)
        return atom
    }
#endif

    func oscHyperlink (_ data: ArraySlice<UInt8>)
    {
        guard enableOsc8Hyperlinks else {
            activeHyperlink = nil
            return
        }
        // The form is "params;URI". An empty URI ends the link, also when
        // params are present ("id=x;"). A payload without the separator is
        // malformed and also ends the link.
        guard let separator = data.firstIndex(of: UInt8 (ascii: ";")),
              data.index(after: separator) < data.endIndex else {
            activeHyperlink = nil
            return
        }
        let payload = terminalStringUTF8(data) ?? terminalStringASCII(data) ?? ""
        activeHyperlink = .pending(payload)
    }
    
    // OSC 52 – clipboard access
    //    Write:  ESC ] 52 ; <sel> ; <base64-data> ST
    //    Query:  ESC ] 52 ; <sel> ; ?            ST
    //
    // <sel> is one or more characters from {c, p, q, s, 0-7} that identify
    // the selection/clipboard buffer.  On Apple platforms every selection maps
    // to the system clipboard, so we accept any value.  An empty <sel> is
    // treated as "c" (system clipboard).
    func oscClipboard (_ data: ArraySlice<UInt8>) {
        // Find the semicolon that separates the selection identifier from the payload.
        guard let sepIdx = data.firstIndex(of: UInt8(ascii: ";")) else {
            return
        }

        let selectionSlice = data[data.startIndex..<sepIdx]
        let selectionChars = selectionSlice.isEmpty
            ? "c"
            : (terminalStringASCII(selectionSlice) ?? "c")

        let payload = data[(sepIdx + 1)...]

        if payload.count == 1 && payload[payload.startIndex] == UInt8(ascii: "?") {
            if tdel?.clipboardReadRequest(source: self, selection: selectionChars) == true { return }
            // Read / query – ask the delegate for clipboard contents.
            guard let content = tdel?.clipboardRead(source: self) else {
                return
            }
            let base64 = terminalBase64Encode(content)
            sendResponse(cc.OSC, "52;\(selectionChars);\(base64)", cc.ST)
        } else {
            // Write – decode the base64 payload and hand it to the delegate.
            guard let content = terminalBase64Decode(payload) else {
                return
            }
            tdel?.clipboardCopy(source: self, content: content)
        }
    }

#if !SWIFTTERM_EMBEDDED
    /// Delivers a clipboard paste event or a text paste according to modes 5522 and 2004.
    @discardableResult
    public func paste(
        _ request: TerminalPasteRequest,
        allowUnsafe: Bool = false
    ) -> TerminalPasteResult {
        getKittyClipboardProtocol().paste(request, allowUnsafe: allowUnsafe)
    }

    /// Re-reads the host's OSC 5522 capability set.
    ///
    /// A host that changes its clipboard services must call this. Loss of the
    /// complete standard-clipboard service resets mode 5522, revokes every
    /// grant and paste token, and aborts an active write with `ENOSYS`.
    public func refreshKittyClipboardCapabilities() {
        getKittyClipboardProtocol().refreshCapabilities()
    }

    /// Whether a user paste at `location` sends a mode 5522 event.
    ///
    /// A host can skip building a clipboard snapshot when this is `false`.
    func kittyPasteEventPossible(location: KittyClipboardLocation) -> Bool {
        getKittyClipboardProtocol().canSendPasteEvent(location: location)
    }

    /// Clears mode 5522 after the host lost its clipboard services.
    func clearKittyPasteEvents() {
        _ = applyDECPrivateMode(SpecialDECPrivateMode.kittyPasteEvents.rawValue, value: false)
        // XTRESTORE must not bring the mode back.
        savedPrivateModes.removeValue(forKey: SpecialDECPrivateMode.kittyPasteEvents.rawValue)
    }

    func oscKittyClipboard(_ data: ArraySlice<UInt8>) {
        getKittyClipboardProtocol().handle(data)
    }

    private func getKittyClipboardProtocol() -> KittyClipboardProtocol {
        if let kittyClipboardProtocol {
            return kittyClipboardProtocol
        }
        let value = KittyClipboardProtocol(terminal: self)
        kittyClipboardProtocol = value
        return value
    }
#endif
    
#if SWIFTTERM_EMBEDDED
    func oscKittyClipboard(_ data: ArraySlice<UInt8>) {}
#endif

    // Notifications:
    //    ESC ] 777 ; notify ; [title] ; [body] \a
    func oscNotification(_ data: ArraySlice<UInt8>) {
        guard let text = terminalStringUTF8(data) else {
            return
        }
        
        let parts = text.split(separator: ";", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 3,
              parts[0] == "notify" else {
            return
        }
        
        let title = parts[1]
        let body = parts[2...].joined(separator: ";")
        tdel?.notify(source: self, title: title, body: body)
    }

    // iTerm2's notification form, which many tools write:
    //    ESC ] 9 ; [body] \a
    // ConEmu numbers its own OSC 9 commands (9;1 sleep, 9;9 working directory,
    // ...). Those are not notifications, so a body made of a number, alone or
    // before a semicolon, is dropped.
    func oscNotificationITerm2(_ data: ArraySlice<UInt8>) {
        guard let body = terminalStringUTF8(data), !body.isEmpty else {
            return
        }
        let number = body.prefix { $0.isASCII && $0.isNumber }
        if !number.isEmpty, number.endIndex == body.endIndex || body[number.endIndex] == ";" {
            log("SwiftTerm: Unknown OSC 9 command: \(number)")
            return
        }
        tdel?.notify(source: self, title: "", body: body)
    }

    @discardableResult
    func oscProgressReport(_ data: ArraySlice<UInt8>) -> Bool {
        guard let report = parseProgressReport(data) else {
            return false
        }

        tdel?.progressReport(source: self, report: report)
        return true
    }

    private func parseProgressReport(_ data: ArraySlice<UInt8>) -> ProgressReport? {
        // Most OSC 9 messages are notifications. Reject them before making a
        // String and splitting it into fields.
        guard data.count >= 2,
              data[data.startIndex] == UInt8(ascii: "4"),
              data[data.startIndex + 1] == UInt8(ascii: ";") else {
            return nil
        }
        guard let text = terminalStringASCII(data) else {
            return nil
        }

        let parts = text.split(separator: ";", omittingEmptySubsequences: false)
        guard parts.count >= 2, parts[0] == "4" else {
            return nil
        }

        let statePart = parts[1]
        guard statePart.count == 1,
              let stateValue = Int(statePart),
              let state = ProgressReportState(rawValue: stateValue) else {
            return nil
        }

        var progress: UInt8?
        if parts.count >= 3, !parts[2].isEmpty {
            guard let rawProgress = Int(parts[2]) else {
                return nil
            }
            let clamped = max(0, min(rawProgress, 100))
            progress = UInt8(clamped)
        } else if state == .set {
            progress = 0
        }

        if state == .remove {
            progress = nil
        }

        return ProgressReport(state: state, progress: progress)
    }

    // OSC 1337 is used by iTerm2 for imgcat and other things:
    //  https://iterm2.com/documentation-images.html
    // ESC ] 1337 ; key = value ^G
    //
    // Options
    // ESC ] 1337 ; File = [arguments] : base-64 encoded file contents ^G
    //
    func osciTerm2 (_ data: ArraySlice<UInt8>) {
        if data.elementsEqual("Capabilities".utf8) {
            guard let featureReport = options.featureReport,
                  featureReport.utf8.allSatisfy({ byte in
                      (byte >= 0x30 && byte <= 0x39) ||
                      (byte >= 0x41 && byte <= 0x5a) ||
                      (byte >= 0x61 && byte <= 0x7a)
                  }) else {
                return
            }
            sendResponse(cc.OSC, "1337;Capabilities=\(featureReport)", cc.ST)
            return
        }

        // Parses the key-value pairs separated by ";"
        func parseKeyValues (_ data: ArraySlice<UInt8>) -> [String:String] {
            var kv: [String:String] = [:]
            var current = data.startIndex
            repeat {
                let next = data [current..<data.endIndex].firstIndex(where: { b in b == UInt8 (ascii: ";")}) ?? data.endIndex
                guard let equalIdx = data [current..<next].firstIndex(where: { b in b == UInt8 (ascii: "=")}) else {
                    break
                }
                guard let key = terminalStringUTF8(data[current..<equalIdx]) else {
                    break
                }
                guard let value = terminalStringUTF8(data[equalIdx+1..<next]) else {
                    break
                }
                kv [key] = value
                current = next == data.endIndex ? next : next+1
            } while current < data.endIndex
            return kv
        }
        
        /// Parses the dimension specification ("auto", "N%", "Npx" or "N") and returns the enum value for it
        /// puts some artificial limits, to prevent bloat or attacks
        func parseDimension(_ kv: [String:String], key: String) -> ImageSizeRequest {
            let artificialDimensionSizeLimit = options.inlineImages.maximumDisplayDimension
            let artificialColumnLimit = options.inlineImages.maximumExplicitColumns
            
            guard let v = kv [key] else {
                return .auto
            }
            if v == "auto" { return .auto }
            if v.hasSuffix ("%") {
                if let n = Int (v.dropLast(1)), n > 0, n <= 100 { return .percent (n) }
                return .auto
            }
            if v.hasSuffix("px") {
                if let n = Int (v.dropLast(2)), n > 0, n <= artificialDimensionSizeLimit { return .pixels (n) }
                return .auto
            }
            if let n = Int (v), n > 0, n <= artificialColumnLimit { return .cells(n) }
            return .auto
        }
        
        guard let equalIdx = data.firstIndex (where: { b in b == UInt8(ascii: "=") }) else {
            return
        }
        
        guard let key = terminalStringUTF8(data[data.startIndex..<equalIdx]) else {
            return
        }
        switch key {
        case "File":
            guard let colonIdx = data [equalIdx...].firstIndex(where: { b in b == UInt8 (ascii: ":")}) else {
                return
            }
            let kv = parseKeyValues (data [equalIdx+1..<colonIdx])
            // inline == 1 means to display the image inline, the option == 0 downloads the provided file
            // into the file system.   In that case, we let the
            // user of the library handle this via the iTermContent
            // delegate
            if kv["inline"] != "1" {
                break
            }
            
            guard let imgData = terminalBase64Decode(data [colonIdx+1..<data.endIndex]) else {
                return
            }
            let width = parseDimension (kv, key: "width")
            let height = parseDimension (kv, key: "height")

            tdel?.createImage(source: self, data: imgData, width: width, height: height, preserveAspectRatio: (kv ["preserveAspectRatio"] ?? "1" ) == "1")
            return
        default:
            break
        }
        
        tdel?.iTermContent(source: self, content: data)
    }
    
    // OSC 4
    func oscChangeOrQueryColorIndex (_ data: ArraySlice<UInt8>)
    {
        var parsePos = data.startIndex
        while parsePos <= data.endIndex {
            guard let p = data [parsePos...].firstIndex(of: UInt8 (ascii: ";")) else {
                return
            }
            guard let color = EscapeSequenceParser.parseDecimal(data [parsePos..<p]),
                  color < 256 else {
                return
            }
        
            // If the request is a query, reply with the current color definition
            if p+1 < data.endIndex && data [p+1] == UInt8 (ascii: "?") {
                sendResponse (cc.OSC, "4;\(color);\(ansiColors [color].formatAsXcolor())", cc.ST)
                parsePos = p+2
                if parsePos < data.endIndex && data [parsePos] == UInt8(ascii: ";"){
                    parsePos += 1
                }
                continue
            }
    
            //let str = String (bytes:data, encoding: .ascii) ?? ""
            //print ("Parsing color definition \(str)")

            parsePos = p + 1
        
            let end = data [parsePos...].firstIndex(of: UInt8(ascii: ";")) ?? data.endIndex
            
            if let newColor = Color.parseColor (data [parsePos..<end]) {
                ansiColors [color] = newColor
                tdel?.colorChanged (source: self, idx: color)
            }
            parsePos = end+1
        }
        
        //log ("Attempt to set the text Foreground color \(str)")
    }
    
    func reportColor (oscCode: Int, color: Color) {
        sendResponse(cc.OSC, "\(oscCode);\(color.formatAsXcolor ())", cc.ST)
    }

    private func reportColorScheme () {
        let value = colorScheme == .dark ? 1 : 2
        sendResponse(cc.CSI, "?997;\(value)n")
    }

    /// Updates the palette's light/dark preference and, when `notify` is set, notifies the running application if
    /// it subscribed with `CSI ? 2031 h`. Call this after installing the new colors so an application can immediately
    /// re-query OSC 10/11 and receive the updated foreground and background values.
    ///
    /// Pass `notify: false` to record the preference without announcing it: queries (`CSI ? 996 n`, `DECRQM 2031`)
    /// then answer with the new value right away while the host defers the notification with `notifyColorScheme()`.
    public func updateColorScheme (_ colorScheme: TerminalColorScheme, notify: Bool = true) {
        self.colorScheme = colorScheme
        if notify {
            notifyColorScheme()
        }
    }

    /// Sends the current light/dark preference to the running application if it subscribed with `CSI ? 2031 h`.
    /// Safe to repeat: applications treat the notification as a cue to re-query OSC 10/11, so a second one only
    /// costs a round trip and rescues a query that timed out the first time.
    public func notifyColorScheme () {
        if colorSchemeUpdatesEnabled {
            reportColorScheme()
        }
    }
    
    // This handles both setting the foreground, but spill into background and cursor color
    // if more parameters are provided (ie, sending OSC 10 with #ffffff,#000000,#ff0000
    // sets the foreground to #ffffff, background to #000000 and cursor to ff0000
    //
    // - Parameter startAt: describes which of the colors is the first to try,
    // startAt = 0 is foreground, startAt = 1 is background, startAt = 2 is
    // the cursor Color
    func oscSetColors (_ data: ArraySlice<UInt8>, startAt: Int)
    {
        let groups = data.split(separator: UInt8 (ascii: ";"))
        guard !groups.isEmpty else {
            return
        }
        let reportedColors = tdel?.getColors(source: self)
        let queryForeground = reportedColors?.foreground ?? foregroundColor
        let queryBackground = reportedColors?.background ?? backgroundColor
        for (offset, text) in groups.enumerated() {
            let target = startAt + offset
            
            if text.first == UInt8 (ascii: "?") {
                switch target {
                case 0:
                    reportColor (oscCode: 10, color: queryForeground)
                case 1:
                    reportColor (oscCode: 11, color: queryBackground)
                case 2:
                    reportColor (oscCode: 12, color: cursorColor ?? queryForeground)
                default:
                    break
                }
                
                continue
            }

            guard let color = Color.parseColor(text) else {
                continue
            }
            switch target {
            case 0:
                cold.foregroundOverride = Terminal.dynamicColorOverride(cold.foregroundOverride, current: foregroundColor, new: color)
                foregroundColor = color
                tdel?.setForegroundColor(source: self, color: color)
            case 1:
                cold.backgroundOverride = Terminal.dynamicColorOverride(cold.backgroundOverride, current: backgroundColor, new: color)
                backgroundColor = color
                tdel?.setBackgroundColor(source: self, color: color)
            case 2:
                cursorColor = color
            default:
                break
            }
        }
    }

    func oscSetTextBackground (_ data: ArraySlice<UInt8>)
    {
        if data.first == UInt8 (ascii: "?") {
            let reportedColors = tdel?.getColors(source: self)
            let queryBackground = reportedColors?.background ?? backgroundColor
            reportColor (oscCode: 11, color: queryBackground)
            return
        }

        if let background = Color.parseColor(data) {
            backgroundColor = background
            tdel?.setBackgroundColor(source: self, color: background)
        }
    }

    func oscSetCursorColor (_ data: ArraySlice<UInt8>)
    {
        if let cursorColor = Color.parseColor(data) {
            self.cursorColor = cursorColor
        }
    }

    //
    // ESC E
    // C1.NEL
    //   DEC mnemonic: NEL (https://vt100.net/docs/vt510-rm/NEL)
    //   Moves cursor to first position on next line.
    //
    func cmdNextLine ()
    {
        cursorStartsNewGrapheme = true
        // As xterm, index first: the column decides whether the region scrolls.
        cmdIndex ()
        cmdCarriageReturn ()
    }

    /**
     * ESC H
     * C1.HTS
     *   DEC mnemonic: HTS (https://vt100.net/docs/vt510-rm/HTS.html)
     *   Sets a horizontal tab stop at the column position indicated by
     *   the value of the active column when the terminal receives an HTS.
     *
     * @vt: #Y   C1    HTS   "Horizontal Tabulation Set" "\x88"    "Places a tab stop at the current cursor position."
     * @vt: #Y   ESC   HTS   "Horizontal Tabulation Set" "ESC H"   "Places a tab stop at the current cursor position."
     */
    func cmdTabSet ()
    {
        buffer.tabSet (pos: buffer.x)
    }
    
    //
    // CSI Ps @
    // Insert Ps (Blank) Character(s) (default = 1) (ICH).
    //
    func cmdInsertChars (_ pars: CsiParameters, _ collect: cstring)
    {
        // Do nothing if we are outside the margin
        if marginMode && (buffer.x < buffer.marginLeft || buffer.x > buffer.marginRight) {
            return
        }
        let buffer = self.buffer
        buffer.pendingWrap = false
        buffer.resetScreenEdgeWrapAfterCursorRow()
        
        buffer.lines[buffer.y + buffer.yBase].insertPackedCells(
            pos: buffer.x, n: pars.count > 0 ? max(pars[0], 1) : 1,
            rightMargin: marginMode ? buffer.marginRight : cols - 1,
            fill: currentEraseBlankCell)

        updateRange (buffer.y)
    }
    
    //
    // CSI Ps A
    // Cursor Up Ps Times (default = 1) (CUU).
    //
    func cmdCursorUp (_ pars: CsiParameters, _ collect: cstring)
    {
        cursorStartsNewGrapheme = true
        let param = max (pars.count > 0 ? pars [0] : 1, 1)
        let buffer = self.buffer
        var top = buffer.scrollTop
        
        if buffer.y < top {
            top = 0
        }
        if (buffer.y - param < top) {
            buffer.y = top
        } else {
            buffer.y -= param
        }
    }
    
    //
    // CSI Ps B
    // Cursor Down Ps Times (default = 1) (CUD).
    //
    func cmdCursorDown (_ pars: CsiParameters, _ collect: cstring)
    {
        cursorStartsNewGrapheme = true
        let buffer = self.buffer
        let param = max (pars.count > 0 ? pars [0] : 1, 1)
        
        var bottom = buffer.scrollBottom
        // When the cursor starts below the scroll region, CUD moves it down to the
        // bottom of the screen.
        if buffer.y > bottom {
            bottom = buffer.rows-1
        }
        let newY = buffer.y + param

        // Setting y also cancels a pending wrap.
        if newY >= bottom {
                buffer.y = bottom
        } else {
                buffer.y = newY
        }
    }
    
    //
    // CSI Ps B
    // Cursor Forward Ps Times (default = 1) (CUF).
    //
    func cmdCursorForward (_ pars: CsiParameters, _ collect: cstring)
    {
        cursorForward(count: pars.count > 0 ? pars [0] : 1)
    }
    
    func cursorForward (count: Int)
    {
        cursorStartsNewGrapheme = true
        var right = marginMode ? buffer.marginRight : cols-1
        
        // When the cursor starts after the right margin, CUF moves to the full width
        if buffer.x > right {
            right = buffer.cols - 1
        }
        buffer.x = min (buffer.x + max (count, 1), right)
    }

    //
    // CSI Ps D
    // Cursor Backward Ps Times (default = 1) (CUB).
    //
    func cmdCursorBackward (_ pars: CsiParameters, _ collect: cstring)
    {
        let count = pars.count > 0 ? pars [0] : 1
        if reverseWrapActive {
            reverseWrapBackward (count: max (1, count))
        } else {
            cursorBackward(count: count)
        }
    }

    /// Whether backspace and CUB wrap back to the previous row. As xterm,
    /// this needs DECAWM when the cursor moves, not when the mode is set.
    var reverseWrapActive: Bool {
        wraparound && (reverseWraparound || reverseWraparoundExtended)
    }

    /// Moves the cursor back `count` cells with reverse wraparound, as
    /// xterm's CursorBack. From the left margin the cursor goes to the right
    /// margin of the previous row. Mode 1045 goes to any previous row, and from
    /// the top margin to the bottom margin. Mode 45 goes only to the row that
    /// the current row wrapped from.
    func reverseWrapBackward (count: Int)
    {
        let buffer = self.buffer
        let wasPendingWrap = buffer.pendingWrap
        restrictCursor()
        var left = marginMode ? buffer.marginLeft : 0
        let right = marginMode ? buffer.marginRight : cols - 1
        var n = count

        // After a write to the last column a wrap is pending. The first step
        // only cancels it (restrictCursor did that). As Ghostty; xterm 411
        // CursorBack moves one cell less than this for counts above 1.
        if wasPendingWrap {
            n -= 1
        }
        // If the cursor is already left of the left margin, let it go to the edge.
        if buffer.x < left {
            left = 0
        }
        while n > 0 {
            if buffer.x - n >= left {
                buffer.x -= n
                break
            }
            // Go to the left margin, and use one more step to wrap.
            n -= buffer.x - left + 1
            let y = buffer.y
            if reverseWraparoundExtended {
                if y == buffer.scrollTop {
                    buffer.y = buffer.scrollBottom
                } else if y > 0 {
                    buffer.y = y - 1
                } else {
                    buffer.x = left
                    break
                }
            } else {
                guard y > 0, y != buffer.scrollTop,
                      buffer.lines [y + buffer.yBase].isWrapped else {
                    buffer.x = left
                    break
                }
                buffer.y = y - 1
            }
            buffer.x = right
        }
        updateRange (buffer.y)
    }
    
    func cursorBackward (count: Int)
    {
        cursorStartsNewGrapheme = true
        let buffer = self.buffer
        
        // What is our left margin - depending on the settings.
        var left = marginMode ? buffer.marginLeft : 0
        
        // If the cursor is positioned before the margin, we can go backwards to the first column
        if buffer.x < left {
            left = 0
        }
        let newX = buffer.x - max (1, count)
        if newX < left {
            buffer.x = left
        } else {
            buffer.x = newX
        }
    }

    //
    // CSI Ps I
    //   Cursor Forward Tabulation Ps tab stops (default = 1) (CHT).
    //
    func cmdCursorForwardTab (_ pars: CsiParameters, _ collect: cstring)
    {
        cursorStartsNewGrapheme = true
        let param = min (cols-1, max (pars.count > 0 ? pars [0] : 1, 1))
        for _ in 0..<param {
            buffer.x = buffer.nextTabStop (marginMode: marginMode)
        }
    }
    
    /**
     * Restrict cursor to viewport size / scroll margin (origin mode).
     * It sets the cursor, so it also cancels a pending wrap.
     */
    func restrictCursor()
    {
        let buffer = self.buffer
        buffer.x = min (cols - 1, max (0, buffer.x))
        buffer.y = originMode
            ? min (buffer.scrollBottom, max (buffer.scrollTop, buffer.y))
            : min (rows - 1, max (0, buffer.y))

        updateRange(borrowing: buffer, buffer.y)
    }

    //
    // CSI Ps ; Ps H
    // Cursor Position [row;column] (default = [1,1]) (CUP).
    //
    func cmdCursorPosition (_ pars: CsiParameters, _ collect: cstring)
    {
        setCursor (col: pars.count >= 2 ? (max (1, pars [1])-1) : 0, row: pars.count >= 1 ? (max (1, pars [0]) - 1) : 0)
    }
    
    func setCursor (col: Int, row: Int)
    {
        cursorStartsNewGrapheme = true
        let buffer = self.buffer
        updateRange(borrowing: buffer, buffer.y)
        // Clamp first and set each coordinate once, as restrictCursor would.
        let x: Int
        let y: Int
        if originMode {
            x = col + (usingMargins () ? buffer.marginLeft : 0)
            y = min (buffer.scrollBottom, max (buffer.scrollTop, buffer.scrollTop + row))
        } else {
            x = col
            y = min (rows - 1, max (0, row))
        }
        buffer.x = min (cols - 1, max (0, x))
        buffer.y = y
        updateRange(borrowing: buffer, y)
    }

    //
    // CSI Ps E
    // Cursor Next Line Ps Times (default = 1) (CNL).
    // same as CSI Ps B?
    //
    func cmdCursorNextLine (_ pars: CsiParameters, _ collect: cstring)
    {
        cmdCursorDown(pars, collect)
        buffer.x = buffer.marginLeft

        //return
        //let buffer = self.buffer
        //let param = max (pars.count > 0 ? pars [0] : 1, 1)
        //
        //var bottom = buffer.scrollBottom
        //// When the cursor starts below the scroll region, CUD moves it down to the
        //// bottom of the screen.
        //if buffer.y > bottom {
        //    bottom = buffer.rows-1
        //}
        //let newY = buffer.y + param
        //
        //if newY >= bottom {
        //        buffer.y = bottom
        //} else {
        //        buffer.y = newY
        //}
        //// If the end of the line is hit, prevent this action from wrapping around to the next line.
        //if buffer.x >= cols {
        //        buffer.x -= 1
        //}
        //buffer.x = buffer.marginLeft
    }

    //
    // CSI Ps F
    // Cursor Preceding Line Ps Times (default = 1) (CPL).
    // reuse CSI Ps A ?
    //
    func cmdCursorPrecedingLine (_ pars: CsiParameters, _ collect: cstring)
    {
        cmdCursorUp(pars, collect)
        buffer.x = buffer.marginLeft
        
        //let param = max (pars.count > 0 ? pars [0] : 1, 1)
        //let buffer = self.buffer
        //var top = buffer.scrollTop
        //
        //if buffer.y < top {
        //    top = 0
        //}
        //if (buffer.y - param < top) {
        //    buffer.y = top
        //} else {
        //    buffer.y -= param
        //}
        //buffer.x = buffer.marginLeft
    }

    //
    // CSI Ps G
    // Cursor Character Absolute  [column] (default = [row,1]) (CHA).
    //
    func cmdCursorCharAbsolute (_ pars: CsiParameters, _ collect: cstring)
    {
        cursorStartsNewGrapheme = true
        let buffer = self.buffer
        let param = max (pars.count > 0 ? pars [0] : 1, 1)

        // As xterm CursorSet, and as HPA: in origin mode the column stops at
        // the right margin.
        let left = usingMargins() ? buffer.marginLeft : 0
        let right = usingMargins() ? buffer.marginRight : cols - 1
        buffer.x = min (left + param - 1, right)
    }

    //
    // CSI Ps K  Erase in Line (EL).
    //     Ps = 0  -> Erase to Right (default).
    //     Ps = 1  -> Erase to Left.
    //     Ps = 2  -> Erase All.
    // CSI ? Ps K
    //   Erase in Line (DECSEL).
    //     Ps = 0  -> Selective Erase to Right (default).
    //     Ps = 1  -> Selective Erase to Left.
    //     Ps = 2  -> Selective Erase All.
    //
    func cmdEraseInLine (_ pars: CsiParameters, _ collect: cstring)
    {
        let p = pars.count == 0 ? 0 : pars [0]
        // EL and DECSEL cancel a pending wrap, as xterm and Ghostty.
        buffer.pendingWrap = false

        // DECSEL always keeps protected cells. EL keeps them only for ISO protection.
        if characterProtectionMode == .iso || (collect.count == 1 && collect [0] == UInt8 (ascii: "?")) {
            switch p {
            case 0:
                eraseUnprotectedInBufferLine (y: buffer.y, start: buffer.x, end: cols)
            case 1:
                eraseUnprotectedInBufferLine (y: buffer.y, start: 0, end: buffer.x + 1)
            case 2:
                eraseUnprotectedInBufferLine (y: buffer.y, start: 0, end: cols)
            default:
                break
            }
            return
        }

        switch p {
        case 0:
            eraseInBufferLine (y: buffer.y, start: buffer.x, end: cols)
        case 1:
            eraseInBufferLine (y: buffer.y, start: 0, end: buffer.x + 1)
        case 2:
            eraseInBufferLine (y: buffer.y, start: 0, end: cols)
        default:
            break
        }
        updateRange (buffer.y)
    }

    //
    // CSI Ps J  Erase in Display (ED).
    //     Ps = 0  -> Erase Below (default).
    //     Ps = 1  -> Erase Above.
    //     Ps = 2  -> Erase All.
    //     Ps = 3  -> Erase Saved Lines (xterm).
    // CSI ? Ps J
    //   Erase in Display (DECSED).
    //     Ps = 0  -> Selective Erase Below (default).
    //     Ps = 1  -> Selective Erase Above.
    //     Ps = 2  -> Selective Erase All.
    //
    func cmdEraseInDisplay (_ pars: CsiParameters, _ collect: cstring)
    {
        let p = pars.count == 0 ? 0 : pars [0]
        // ED and DECSED cancel a pending wrap, as xterm and Ghostty.
        buffer.pendingWrap = false
        var j: Int

        // DECSED always keeps protected cells. ED keeps them only for ISO protection.
        if p <= 2 && (characterProtectionMode == .iso || (collect.count == 1 && collect [0] == UInt8 (ascii: "?"))) {
            let y = buffer.y
            switch p {
            case 0:
                eraseUnprotectedInBufferLine (y: y, start: buffer.x, end: cols)
                for row in (y + 1)..<max (rows, y + 1) {
                    eraseUnprotectedInBufferLine (y: row, start: 0, end: cols)
                }
            case 1:
                for row in 0..<y {
                    eraseUnprotectedInBufferLine (y: row, start: 0, end: cols)
                }
                eraseUnprotectedInBufferLine (y: y, start: 0, end: buffer.x + 1)
            default:
                for row in 0..<rows {
                    eraseUnprotectedInBufferLine (y: row, start: 0, end: cols)
                }
            }
            return
        }

        switch p {
        case 0:
            j = buffer.y
            updateRange (j)
            eraseInBufferLine (y: j, start: buffer.x, end: cols, clearWrap: buffer.x == 0)
            j += 1
            while j < rows {
                resetBufferLine (y: j, bidiState: currentBidiState)
                j += 1
            }
            updateRange (j - 1)
            
        case 1:
            j = buffer.y
            updateRange (j)
            // Deleted front part of line and everything before. This line will no longer be wrapped.
            eraseInBufferLine (y: j, start: 0, end: buffer.x + 1, clearWrap: true)
            if buffer.x + 1 >= cols && j + 1 < rows {
                // Deleted entire previous line. This next line can no longer be wrapped.
                buffer.lines [buffer.yBase + j + 1].isWrapped = false
            }
            while (j != 0) {
                j -= 1
                resetBufferLine (y: j, bidiState: currentBidiState)
            }
            updateRange (0)
        case 2:
            eraseEntireDisplay ()
            clearAllKittyImages()
        case 3:
            // Clear scrollback (everything not in viewport)
            let scrollBackSize = buffer.lines.count - rows
            if scrollBackSize > 0 {
                styleReclamationRetryBytes = 0
                buffer.lines.trimStart (count: scrollBackSize)
                buffer.linesTop = 0
                buffer.yBase = max (buffer.yBase - scrollBackSize, 0)
                buffer.yDisp = max (buffer.yDisp - scrollBackSize, 0)
            }
            break;
        default:
            break
        }
    }

    // Erases all rows of the page and their inline images (ED 2 and DECCOLM).
    func eraseEntireDisplay ()
    {
        var j = rows
        updateRange (j - 1)
        while (j != 0) {
            j -= 1
            resetBufferLine (y: j, bidiState: currentBidiState)
        }
        updateRange (0)
    }

    //
    // Helper method to erase cells in a terminal row.
    // The cell gets replaced with the eraseChar of the terminal.
    // - Parameter y: row index
    // - Parameter start: first cell index to be erased
    // - Parameter end:   end - 1 is last erased cell
    //
    func eraseInBufferLine (y: Int, start: Int, end: Int, clearWrap: Bool = false, clearRenderMode: Bool = false)
    {
        let line = buffer.lines [buffer.yBase + y]
        buffer.clearTextOverwrittenImagesFromLine(line)
        line.repairWideSeam(at: start)
        line.repairWideSeam(at: end)
        line.replacePackedCells(start: start, end: end,
                                fill: currentEraseBlankCell)
        if clearWrap {
            line.isWrapped = false
        }
        // As Ghostty's `cursorResetWrap` for EL: text that ends in erased
        // cells does not continue on the next row. The mark of this row
        // stays: zsh and less send CR and EL on a continuation row before
        // they write its text.
        if end >= cols {
            buffer.resetScreenEdgeWrap(after: buffer.yBase + y)
        }
        if clearRenderMode {
            line.renderMode = .single
        }
    }

    //
    // Erases the cells in a terminal row that are not protected, for the
    // erase commands that respect DECSCA or SPA protection.
    // - Parameter y: row index
    // - Parameter start: first cell index to be erased
    // - Parameter end:   end - 1 is last erased cell
    //
    func eraseUnprotectedInBufferLine (y: Int, start: Int, end: Int)
    {
        let line = buffer.lines [buffer.yBase + y]
        let end = min (end, cols)
        var col = max (start, 0)
        while col < end {
            if line.packedCell(at: col).isProtected {
                col += 1
                continue
            }
            var runEnd = col + 1
            while runEnd < end && !line.packedCell(at: runEnd).isProtected {
                runEnd += 1
            }
            eraseInBufferLine (y: y, start: col, end: runEnd)
            col = runEnd
        }
        updateRange (y)
    }

    //
    // CSI Ps L
    // Insert Ps Line(s) (default = 1) (IL).
    //
    func cmdInsertLines (_ pars: CsiParameters, _ collect: cstring)
    {
        let buffer = self.buffer
        if buffer.y < buffer.scrollTop || buffer.y > buffer.scrollBottom {
            return
        }
        // As xterm InsertLine and Ghostty.
        buffer.pendingWrap = false
        // Past the rows from the cursor to the region's bottom, each line
        // inserted only blanks the region again, so a huge count would loop
        // under the terminal lock for nothing.
        var p = min (buffer.scrollBottom - buffer.y + 1, max (pars.count == 0 ? 1 : pars [0], 1))
        let row = buffer.y + buffer.yBase
        
        let scrollBottomRowsOffset = rows - 1 - buffer.scrollBottom
        let scrollBottomAbsolute = rows - 1 + buffer.yBase - scrollBottomRowsOffset + 1
        
        let eraseBlank = currentEraseBlankCell
        if marginMode {
            if buffer.x >= buffer.marginLeft && buffer.x <= buffer.marginRight {
                let columnCount = buffer.marginRight-buffer.marginLeft+1
                // Rows between the cursor and the bottom of the scroll region.
                // The shift below starts at the cursor row, not at scrollTop,
                // so using the region's full height here walks past the last
                // line of the buffer.
                let rowCount = buffer.scrollBottom-buffer.y
                for i in 0...rowCount {
                    repairWideCellsForColumnRestrictedShift(row: row + i)
                }
                for _ in 0..<p {
#if DEBUG
                    testingInsertLineIterations &+= 1
#endif
                    for i in (0..<rowCount).reversed() {
                        let src = buffer.lines [row+i]
                        let dst = buffer.lines [row+i+1]
                        
                        dst.copyFrom(src, srcCol: buffer.marginLeft, dstCol: buffer.marginLeft, len: columnCount)
                    }
                    
                    let last = buffer.lines [row]
                    last.fill(with: eraseBlank,
                              atCol: buffer.marginLeft, len: columnCount)
                }

                selectionsInvalidateForColumnRestrictedScroll (top: row, bottom: row + rowCount, left: buffer.marginLeft, right: buffer.marginRight)
            }
        } else {
            let inserted = p
            for _ in 0..<p {
#if DEBUG
                testingInsertLineIterations &+= 1
#endif
                p -= 1
                // test: echo -e '\e[44m\e[1L\e[0m'
                // blankLine(true) - xterm/linux behavior
                buffer.lines.splice (start: scrollBottomAbsolute - 1, deleteCount: 1, items: [],
                                     change: { line in updateRange (line) })
                let newLine = buffer.getBlankLine(packedBlank: eraseBlank)
                buffer.lines.splice (start: row, deleteCount: 0, items: [newLine], change: { line in updateRange (line) })
            }

            // Rows below the cursor moved down in place.
            selectionsAdjustForInPlaceScroll (top: row, bottom: scrollBottomAbsolute - 1, lines: -inserted)
            let firstMovedRow = row + inserted < scrollBottomAbsolute
                ? row + inserted : nil
            hardenBidiLineShiftBoundaries(firstChangedRow: row,
                                           firstMovedRow: firstMovedRow,
                                           lastChangedRow: scrollBottomAbsolute - 1)
        }
        // this.maxRange();
        updateRange (startLine: buffer.y, endLine: buffer.scrollBottom)
        // A restricted region leaves stale pixels / a bottom-edge ghost outside
        // [y, scrollBottom] on the CG renderer (as in scroll()); the range above
        // already covers full-screen, so widen to the whole viewport only when the
        // region is restricted.
        refreshScrolledRegion(top: buffer.scrollTop, bottom: buffer.scrollBottom, canBlit: true)
    }
    
    //
    // ESC ( C
    //   Designate G0 Character Set, VT100, ISO 2022.
    // ESC ) C
    //   Designate G1 Character Set (ISO 2022, VT100).
    // ESC * C
    //   Designate G2 Character Set (ISO 2022, VT220).
    // ESC + C
    //   Designate G3 Character Set (ISO 2022, VT220).
    // ESC - C
    //   Designate G1 Character Set (VT300).
    // ESC . C
    //   Designate G2 Character Set (VT300).
    // ESC / C
    //   Designate G3 Character Set (VT300). C = A  -> ISO Latin-1 Supplemental. - Supported?
    //
    func selectCharset (_ p: ArraySlice<UInt8>)
    {
        if p.count == 2 {
            // print ("Settin charset to \(p[1])")
        }
        
        if (p.count != 2) {
            cmdSelectDefaultCharset ()
            return
        }
        var ch: UInt8
        var charset: [UInt8:String]?
        
        // An empty mapping table (the US-ASCII set, `ESC ( B`) is the identity
        // transform. Store it as `nil` so the printable fast paths, which are
        // disabled whenever a charset is designated, stay available: `ESC ( B`
        // is emitted constantly by full-screen applications.
        if let mappedCharset = CharSets.all[p[1]], !mappedCharset.isEmpty {
            charset = mappedCharset
        } else {
            charset = nil
        }
        
        switch p [0] {
        case UInt8 (ascii: "("):
            ch = 0
        case UInt8 (ascii: ")"):
            ch = 1
        case UInt8 (ascii: "-"):
            ch = 1
        case UInt8 (ascii: "*"):
            ch = 2
        case UInt8 (ascii: "."):
            ch = 2
        case UInt8 (ascii: "+"):
            ch = 3
        case UInt8 (ascii: "/"):
            ch = 3
        default:
            return;
        }
        setgCharset (ch, charset: charset)
    }

    func setLineRenderMode (to: BufferLine.RenderLineMode) {
        buffer.lines [buffer.y + buffer.yBase].renderMode = to
        updateRange (buffer.y)
    }
    
    //
    // ESC #6
    //
    func cmdDoubleWidthSingleHeight ()
    {
        setLineRenderMode(to: .doubleWidth)
    }
    
    //
    // dhtop
    //
    func cmdSetDoubleHeightTop ()
    {
        setLineRenderMode(to: .doubledTop)
    }
    
    // dhbot
    func cmdSetDoubleHeightBottom ()
    {
        setLineRenderMode(to: .doubledDown)
    }
    
    //
    // swsh
    //
    func cmdSingleWidthSingleHeight ()
    {
        setLineRenderMode(to: .single)
    }
    
    // ESC # 8
    func cmdScreenAlignmentPattern ()
    {
        let cell = makePackedCell(attribute: curAttr.justColor(),
                                  character: "E", width: 1)

        // As xterm, DECALN also resets the margins.
        buffer.scrollTop = 0
        buffer.scrollBottom = rows - 1
        buffer.marginLeft = 0
        buffer.marginRight = cols - 1
        setCursor (col: 0, row: 0)
        for yOffset in 0..<rows {
            let rowN = buffer.y + buffer.yBase + yOffset
            buffer.lines [rowN].fill(with: cell)
            buffer.lines [rowN].isWrapped = false
        }
        updateFullScreen()
        setCursor(col: 0, row: 0)
    }

    func cmdRestoreCursor (_ pars: CsiParameters, _ collect: cstring)
    {
        // CSI u (no intermediates) = DECRC (Restore Cursor)
        // CSI > Ps u / CSI < u / CSI = Ps u = Kitty keyboard protocol (not cursor commands)
        guard collect.isEmpty else { return }
        cursorStartsNewGrapheme = true

        // Clamp savedX and savedY to valid ranges to prevent abort() in Debug builds.
        // Saved values can become invalid after resize/scroll operations.
        buffer.x = min(max(0, buffer.savedX), cols - 1)
        buffer.y = min(max(0, buffer.savedY), rows - 1)
        // After the moves above, which cancel it (xterm CursorRestore).
        buffer.pendingWrap = buffer.savedPendingWrap
        setCurrentAttribute(buffer.savedAttr)
        charset = buffer.savedCharset
        originMode = buffer.savedOriginMode
        setMarginMode(buffer.savedMarginMode)
        setCharacterProtection(buffer.savedCharacterProtection)
    }

    //
    // Validates optional arguments for top, left, bottom, right sent by various
    // escape sequences and returns validated top, left, bottom, right in our 0-based
    // internal coordinates
    //
    final func getRectangleFromRequest<Parameters: RandomAccessCollection>(_ pars: Parameters)
        -> (top: Int, left: Int, bottom: Int, right: Int)?
        where Parameters.Element == Int, Parameters.Index == Int
    {
        let buffer = self.buffer
        let b = pars.startIndex
        var top = max (1, pars.count > 0 ? pars [b] : 1)
        var left = max (pars.count > 1 ? pars [b+1] : 1, 1)
        var bottom = pars.count > 2 ? pars [b+2] : -1
        var right = pars.count > 3 ? pars [b+3] : -1

        if bottom < 0 {
            bottom = rows
        }
        if right < 0 {
            right = cols
        }
        if right > cols {
            right = cols
        }
        if bottom > rows {
            bottom = rows
        }
        if originMode {
            top += buffer.scrollTop
            bottom += buffer.scrollTop
            left += buffer.marginLeft
            right += buffer.marginLeft
        }
        if top > bottom || left > right {
            return nil
        }
        //top = min (top, bottom)
        //left = min (left, right)
        let rowBound = rows-1
        let colBound = cols-1
        return (min (rowBound, top-1), min (colBound, left-1), min (rowBound, bottom-1), min (colBound, right-1))
    }
    
    //
    // Copy Rectangular Area (DECCRA), VT400 and up.
    // CSI Pts ; Pls ; Pbs ; Prs ; Pps ; Ptd ; Pld ; Ppd $ v
    //  Pts ; Pls ; Pbs ; Prs denotes the source rectangle.
    //  Pps denotes the source page.
    //  Ptd ; Pld denotes the target location.
    //  Ppd denotes the target page.
    func csiCopyRectangularArea (_ ipars: CsiParameters, _ collect: cstring)
    {
        if collect.count > 0 && collect == [36] {
            var pars: [Int] = []
            pars.append (ipars.count > 1 && ipars [0] != 0 ? ipars [0] : 1) // Pts default 1
            pars.append (ipars.count > 2 && ipars [1] != 0 ? ipars [1]: 1) // Pls default 1
            pars.append (ipars.count > 3 && ipars [2] != 0 ? ipars [2]: rows-1) // Pbs default to last line of page
            pars.append (ipars.count > 4 && ipars [3] != 0 ? ipars [3]: cols-1) // Prs defaults to last column
            pars.append (ipars.count > 5 && ipars [4] != 0 ? ipars [4]: 1) // Pps page source = 1
            pars.append (ipars.count > 6 && ipars [5] != 0 ? ipars [5]: 1) // Ptd default is 1
            pars.append (ipars.count > 7 && ipars [6] != 0 ? ipars [6]: 1) // Pld default is 1
            pars.append (ipars.count > 8 && ipars [7] != 0 ? ipars [7]: 1) // Ppd default is 1
            
            // We only support copying on the same page, and the page being 1
            if pars [4] == pars [7] && pars [4] == 1 {
                if let (top, left, bottom, right) = getRectangleFromRequest(pars [0...3]) {
                    // In origin mode the destination is relative to the margins, as the source is.
                    let rowTarget = min (rows-1, pars [5]-1 + (originMode ? buffer.scrollTop : 0))
                    let colTarget = min (cols-1, pars [6]-1 + (originMode ? buffer.marginLeft : 0))
                    
                    // Block size
                    let columns = right - left + 1
                    let copyCount = min(columns, cols - colTarget)
                    guard copyCount > 0 else { return }
                    let sourceRight = left + copyCount - 1
                    
                    var lines: [[PackedCell]] = []
                    for row in top...bottom {
                        let line = buffer.lines [row+buffer.yBase]
                        var lineCopy: [PackedCell] = []
                        for col in left...sourceRight {
                            lineCopy.append(line.packedCell(at: col))
                        }
                        lines.append(lineCopy)
                    }
                    
                    for row in 0...(bottom-top) {
                        if row+rowTarget >= buffer.rows {
                            break
                        }
                        let line = buffer.lines [row+rowTarget+buffer.yBase]
                        let lr = lines [row]
                        for col in lr.indices {
                            if col >= buffer.cols {
                                break
                            }
                            line.setPackedCell(lr[col], at: colTarget + col)
                        }
                    }
                }
            }
        }
    }

    // CSI Ps x  Request Terminal Parameters (DECREQTPARM).
    // CSI Ps * x Select Attribute Change Extent (DECSACE), VT420 and up.
    // CSI Pc ; Pt ; Pl ; Pb ; Pr $ x Fill Rectangular Area (DECFRA), VT420 and up.
    func csiX (_ pars: CsiParameters, _ collect: cstring)
    {
        if collect.count > 0 && collect == [UInt8 (ascii: "$")] {
            // DECFRA
            if let (top, left, bottom, right) = getRectangleFromRequest(pars [1...]) {
                let scalar = UnicodeScalar (pars [0]) ?? UnicodeScalar (32)!
                let fillData = makePackedCell(styleID: curStyleID, scalar: scalar, width: 1)
                for row in top...bottom {
                    let line = buffer.lines [row+buffer.yBase]
                    for col in left...right {
                        line.setPackedCell(fillData, at: col)
                    }
                }
            }
        } else if collect == [UInt8 (ascii: "*")] {
            // DECSACE
            let extent = pars.count > 0 ? pars [0] : 0
            if extent >= 0 && extent <= 2 {
                reportedOnly.attributeChangeExtent = extent
            }
        } else {
            log ("Not implemented CSI x with collect: collect=\(collect) and pars=\(pars)")
        }
    }

    //
    // CSI # }   Pop video attributes from stack (XTPOPSGR), xterm.  Popping
    //           restores the video-attributes which were saved using XTPUSHSGR
    //           to their previous state.
    //
    // CSI Pm ' }
    //           Insert Ps Column(s) (default = 1) (DECIC), VT420 and up.
    //
    func csiCloseBrace (_ pars: CsiParameters, _ collect: cstring)
    {
        if collect.count > 0 && collect == [39 /* ' */] {
             // DECIC - Insert Column
            let n = pars.count > 0 ? max (pars [0],1) : 1
            columnScroll (count: n, toLeft: false, at: buffer.x)
            return
        } else {
            log ("CSI # } not implemented- XTPOPSGR with \(pars)")
        }
    }
    
    // Required by the test suite
    // CSI Pi ; Pg ; Pt ; Pl ; Pb ; Pr * y
    // Request Checksum of Rectangular Area (DECRQCRA), VT420 and up.
    // Response is
    // DCS Pi ! ~ x x x x ST
    //   Pi is the request id.
    //   Pg is the page number.
    //   Pt ; Pl ; Pb ; Pr denotes the rectangle.
    //   The x's are hexadecimal digits 0-9 and A-F.
    //
    // A program can use this to read back the screen one cell at a time, so the
    // checksum is computed only when the host enables it with
    // `enableRectangularAreaChecksum`. Otherwise the answer is always 0000, so
    // that programs that wait for a response do not stop.
    func cmdDECRQCRA (_ pars: CsiParameters, _ collect: cstring)
    {
        var checksum: UInt32 = 0
        let rid = pars.count > 0 ? pars [0] : 1
        let _ = pars.count > 1 ? pars [1] : 0
        var result = "0000"
        if enableRectangularAreaChecksum && (tdel?.isProcessTrusted(source: self) ?? false) && pars.count > 2 {
            if let (top, left, bottom, right) = getRectangleFromRequest(pars [2...]) {
                for row in top...bottom {
                    let line = buffer.lines [row+buffer.yBase]
                    for col in left...right {
                        let cell = line.packedView(at: col)
                        let text = cell.code == 0 ? " " : cell.getText()
                        
                        for scalar in text.unicodeScalars {
                            checksum += scalar.value
                        }
                    }
                }
            }
            result = String(checksum, radix: 16).leftPadding(toLength: 4, withPad: "0")
        }
        sendResponse (cc.DCS, "\(rid)!~\(result)", cc.ST)
    }

    // Dispatcher for CSI .* z commands
    func csiZ (_ pars: CsiParameters, _ collect: cstring)
    {
        switch collect {
        case [UInt8 (ascii: "$")]:
            cmdDECERA (pars)
        case [UInt8 (ascii: "'")]:
            // Enable Locator Reporting (DECELR).
            // Valid values for the first parameter:
            //   Ps = 0  ⇒  Locator disabled (default).
            //   Ps = 1  ⇒  Locator enabled.
            //   Ps = 2  ⇒  Locator enabled for one report, then disabled.
            // The second parameter specifies the coordinate unit for locator
            // reports.
            // Valid values for the second parameter:
            //   Pu = 0  or omitted ⇒  default to character cells.
            //   Pu = 1  ⇐  device physical pixels.
            //   Pu = 2  ⇐  character cells.
            print ("TODO: Enable Locator Reporting (DECELR)")
        default:
            break
        }
    }
    
    // DECERA - Erase Rectangular Area
    // CSI Pt ; Pl ; Pb ; Pr ; $ z
    func cmdDECERA (_ pars: CsiParameters)
    {
        if let (top, left, bottom, right) = getRectangleFromRequest(pars [0...]) {
            let fillData = makePackedCell(styleID: curStyleID, character: " ", width: 1)
            for row in top...bottom {
                let line = buffer.lines [row+buffer.yBase]
                for col in left...right {
                    line.setPackedCell(fillData, at: col)
                }
            }
        }
    }

    // Dispatches to DECSERA or XTPUSHSGR
    func csiOpenBrace (_ pars: CsiParameters, _ collect: cstring)
    {
        if collect.count > 0 && collect == [UInt8 (ascii: "$")] {
            cmdSelectiveEraseRectangularArea (pars)
        } else {
            log ("CSI # { not implemented - XTPUSHSGR with \(pars)")
        }
    }
    
    // Push video attributes onto stack (XTPUSHSGR), xterm.
    func cmdPushSg (_ pars: CsiParameters)
    {
        
    }
    
    // DECSERA - Selective Erase Rectangular Area
    // CSI Pt ; Pl ; Pb ; Pr ; $ {
    func cmdSelectiveEraseRectangularArea (_ pars: CsiParameters)
    {
        if let (top, left, bottom, right) = getRectangleFromRequest(pars [0...]) {
            for row in top...bottom {
                let line = buffer.lines [row+buffer.yBase]
                for col in left...right {
                    let cell = line.packedCell(at: col)
                    // DECSERA keeps DECSCA protection, but not ISO protection.
                    guard !cell.isProtected || characterProtectionMode == .iso,
                          let erased = cellArena.replacingContent(
                            of: cell, with: " ", widthState: .narrow) else {
                        continue
                    }
                    line.setPackedCell(erased, at: col)
                }
            }
        }
    }
    /**
     * Commands send to the `windowCommand` delegate for the front-end to implement capabilities
     * on behalf of the client.  The expected return strings in some of these enumeration values is documented
     * below.   Returns are only expected for the enum values that start with the prefix `report`
     */
    public enum WindowManipulationCommand: Sendable {
        /// Raised when the backend should deiconify a window, no return expected
        case deiconifyWindow
        /// Raised when the backend should iconify  a window, no return expected
        case iconifyWindow
        /// Raised when the client would like the window to be moved to the x,y position int he screen, not return expected
        case moveWindowTo(x: Int, y: Int)
        /// Raised when the client would like the window to be resized to the specified widht and heigh in pixels, not return expected
        case resizeWindowTo(width: Int, height: Int)
        /// Raised to bring the terminal to the front
        case bringToFront
        /// Send the terminal to the back if possible
        case sendToBack
        /// Trigger a terminal refresh
        case refreshWindow
        /// Request that the size of the terminal be changed to the specified cols and rows
        case resizeTo(cols: Int, rows: Int)
        /// Request that the size of the terminal be changed to the specified cols and rows.
        /// Prefer this over `resizeTo(cols:rows:)` which cannot be disambiguated from
        /// `resizeTo(lines:)` in switch statements due to a Swift compiler limitation.
        case resizeTerminal(cols: Int, rows: Int)
        case restoreMaximizedWindow
        /// Attempt to maximize the window
        case maximizeWindow
        /// Attempt to maximize the window vertically
        case maximizeWindowVertically
        /// Attempt to maximize the window horizontally
        case maximizeWindowHorizontally
        case undoFullScreen
        case switchToFullScreen
        case toggleFullScreen
        case reportTerminalState
        case reportTerminalPosition
        case reportTextAreaPosition
        // CSI 14 t
        case reportTextAreaPixelDimension
        // CSI 14; 2 t
        case reportTerminalWindowPixelDimension
        // CSI 15 t
        case reportSizeOfScreenInPixels
        // CSI 16 t
        case reportCellSizeInPixels
        // CSI 18 t
        case reportTextAreaCharacters
        // CSI 19 t
        case reportScreenSizeCharacters
        case reportIconLabel
        case reportWindowTitle
        case resizeTo (lines: Int)
    }

    // Dispatches to
    func csit (_ pars: CsiParameters, _ collect: cstring)
    {
        switch collect {
        case []:
            cmdWindowOptions(pars)
        case [UInt8 (ascii: ">")]:
            cmdXtermTitleModeSet(pars)
        default:
            log ("Unhandled csiT \(collect)")
        }
    }
    
    func cmdXtermTitleModeSet (_ pars: CsiParameters)
    {
        // Use the windowTextEncoding type
        for par in pars {
            switch par {
            case 0:
                // Set window/icon labels using hexadecimal.
                xtermTitleSetHex = true
                break
            case 1:
                // Query window/icon labels using hexadecimal.
                xtermTitleQueryHex = true
                break
            case 2:
                // Set window/icon labels using UTF-8.
                xtermTitleSetUtf = true
                break
            case 3:
                // Query window/icon labels using UTF-8.
                xtermTitleQueryUtf = true
                break
            default:
                break
            }
        }
    }
    
    func cmdXtermTitleModeReset (_ pars: CsiParameters)
    {
        // Use the windowTextEncoding type
        for par in pars {
            switch par {
            case 0:
                // Do not set window/icon labels using hexadecimal.
                xtermTitleSetHex = false
                break
            case 1:
                // Do not query window/icon labels using hexadecimal
                xtermTitleQueryHex = false
                break
            case 2:
                // Do not set window/icon labels using UTF-8.
                xtermTitleSetUtf = false
                break
            case 3:
                // Do not query window/icon labels using UTF-8.
                xtermTitleQueryUtf = false
                break
            default:
                break
            }
        }
    }

    // CSI Ps * | Set Number of Lines per Screen (DECSNLS), VT420 and up.
    // As DECSLPP, the host decides whether to resize.
    func cmdSetLinesPerScreen (_ pars: CsiParameters)
    {
        guard let tdel = self.tdel, pars.count > 0, pars [0] > 0 else {
            return
        }
        tdel.windowCommand(source: self, command: .resizeTerminal(cols: cols, rows: pars [0]))
    }

    //
    // CSI Ps ; Ps ; Ps t - Various window manipulations and reports (xterm)
    // See https://invisible-island.net/xterm/ctlseqs/ctlseqs.html for a full
    // list of commans for this escape sequence
    func cmdWindowOptions (_ pars: CsiParameters)
    {
        guard let tdel = self.tdel else {
            return
        }
        switch pars {
        case [1]:
            tdel.windowCommand(source: self, command: .deiconifyWindow)
        case [2]:
            tdel.windowCommand(source: self, command: .iconifyWindow)
        case _ where pars.count == 3 && pars.first == 3:
            tdel.windowCommand(source: self, command: .moveWindowTo(x: pars [1], y: pars[2]))
        case _ where pars.count == 3 && pars.first == 4:
            tdel.windowCommand(source: self, command: .moveWindowTo(x: pars [1], y: pars[2]))
        case [5]:
            tdel.windowCommand(source: self, command: .bringToFront)
        case [6]:
            tdel.windowCommand(source: self, command: .sendToBack)
        case [7]:
            tdel.windowCommand(source: self, command: .refreshWindow)
        case _ where pars.count == 1 && pars [0] >= 24:
            // DECSLPP: as CSI 8 t, the host decides whether to resize.
            tdel.windowCommand(source: self, command: .resizeTerminal(cols: cols, rows: pars [0]))
        case _ where pars.count == 3 && pars.first == 8:
            tdel.windowCommand(source: self, command: .resizeTerminal(cols: pars [2], rows: pars [1]))
        case [9, 0]:
            tdel.windowCommand(source: self, command: .restoreMaximizedWindow)
        case [9, 1]:
            tdel.windowCommand(source: self, command: .maximizeWindow)
        case [9, 2]:
            tdel.windowCommand(source: self, command: .maximizeWindowVertically)
        case [9, 3]:
            tdel.windowCommand(source: self, command: .maximizeWindowHorizontally)
        case [10, 0]:
            tdel.windowCommand(source: self, command: .undoFullScreen)
        case [10, 1]:
            tdel.windowCommand(source: self, command: .switchToFullScreen)
        case [10, 2]:
            tdel.windowCommand(source: self, command: .toggleFullScreen)
        case [14]:
            if let r = tdel.windowCommand(source: self, command: .reportTextAreaPixelDimension) {
                sendResponse(r)
            } else {
                let cellSize = windowReportCellSize(delegate: tdel)
                sendResponse(cc.CSI, "4;\(rows * cellSize.height);\(cols * cellSize.width)t")
            }
        case [14, 2]:
            if let r = tdel.windowCommand(source: self, command: .reportTerminalWindowPixelDimension) {
                sendResponse(r)
            } else {
                let cellSize = windowReportCellSize(delegate: tdel)
                sendResponse(cc.CSI, "4;\(rows * cellSize.height);\(cols * cellSize.width)t")
            }
        case [15]: // Report size in pixels
            if let r = tdel.windowCommand(source: self, command: .reportSizeOfScreenInPixels) {
                sendResponse(r)
            } else {
                let cellSize = tdel.cellSizeInPixels(source: self) ?? (width: 10, height: 16)
                sendResponse(cc.CSI, "5;\(rows * cellSize.height);\(cols * cellSize.width)t")
            }
        case [16]: // Report cell size in pixels
            // If no value is returned send 16x10
            // TODO: should surface that to the UI, should not do this here
            if let r = tdel.windowCommand(source: self, command: .reportCellSizeInPixels) {
                sendResponse(r)
            } else {
                let cellSize = windowReportCellSize(delegate: tdel)
                sendResponse(cc.CSI, "6;\(cellSize.height);\(cellSize.width)t")
            }
        case [18]:
            if let r = tdel.windowCommand(source: self, command: .reportTextAreaCharacters) {
                sendResponse(r)
            } else {
                sendResponse(cc.CSI, "8;\(rows);\(cols)t")
            }
        case [19]:
            if let r = tdel.windowCommand(source: self, command: .reportScreenSizeCharacters) {
                sendResponse(r)
            } else {
                sendResponse(cc.CSI, "9;\(rows);\(cols)t")
            }
        case [20]:
            // Do not report the actual title back, as it can be exploited,
            // https://marc.info/?l=bugtraq&m=104612710031920&w=2
            sendResponse (cc.OSC, "L", cc.ST)
        case [21]:
            // Do not report the actual content of the title back, as it can be exploited,
            // https://marc.info/?l=bugtraq&m=104612710031920&w=2
            sendResponse (cc.OSC, "l", cc.ST)
        case [22, 0], [22, 0, 0]:
            Self.pushTitleStack(&terminalTitleStack, value: terminalTitle)
            Self.pushTitleStack(&terminalIconStack, value: iconTitle)
        case [22, 1]:
            Self.pushTitleStack(&terminalIconStack, value: iconTitle)
        case [22, 2]:
            Self.pushTitleStack(&terminalTitleStack, value: terminalTitle)
        case [23, 0], [23, 0, 0]:
            if let nt = terminalTitleStack.popLast() {
                setTitle(text: nt)
            }
            if let nt = terminalIconStack.popLast() {
                setIconTitle(text: nt)
            }
        case [23, 1]:
            if let nt = terminalIconStack.popLast() {
                setIconTitle(text: nt)
            }
        case [23, 2]:
            if let nt = terminalTitleStack.popLast() {
                setTitle(text: nt)
            }

        default:
            log ("Unhandled Window command: \(pars)")
            break
        }
    }

    private func windowReportCellSize(
        delegate: TerminalDelegate
    ) -> (width: Int, height: Int) {
        if let pixelGeometry {
            return (pixelGeometry.cellWidth, pixelGeometry.cellHeight)
        }
        return delegate.cellSizeInPixels(source: self) ?? (width: 10, height: 16)
    }

    func cmdSetMargins (_ pars: CsiParameters, _ collect: cstring)
    {
        guard collect.isEmpty else { return }

        // As xterm and Ghostty: a region must have two columns or more. A
        // request with left >= right (after right is clamped to the screen)
        // is ignored. A region of one column cannot hold a wide character.
        let left = max (1, pars.count > 0 ? pars [0] : 1)
        let rightParameter = pars.count > 1 ? pars [1] : 0
        let right = min (cols, rightParameter == 0 ? cols : rightParameter)
        guard left < right else { return }

        buffer.marginLeft = left - 1
        buffer.marginRight = right - 1
    }
    
    //
    //  CSI s (sometimes, if the margin mode is false)
    //  ESC 7
    //   Save cursor (ANSI.SYS).
    //
    func cmdSaveCursor (_ pars: CsiParameters, _ collect: cstring)
    {
        // CSI s (no intermediates) = ANSI Save Cursor
        // Sequences with intermediates (e.g. CSI > s) are not cursor commands
        guard collect.isEmpty else { return }

        buffer.savedX = buffer.x
        buffer.savedY = buffer.y
        buffer.savedPendingWrap = buffer.pendingWrap
        buffer.savedAttr = curAttr
        buffer.savedCharset = charset
        buffer.savedOriginMode = originMode
        buffer.savedMarginMode = marginMode
        buffer.savedCharacterProtection = characterProtection
    }

    //
    // CSI Ps ; Ps r
    //   Set Scrolling Region [top;bottom] (default = full size of window) (DECSTBM).
    // CSI ? Pm r
    //
    func cmdSetScrollRegion (_ pars: CsiParameters, _ collect: cstring)
    {
        if collect != [] {
            return
        }
        let buffer = self.buffer
        let top = pars.count > 0 ? max (pars [0] - 1, 0) : 0
        var bottom = rows
        if pars.count > 1 {
            // bottom = 0 means "bottom of the screen"
            let p = pars [1]
            if p != 0 {
                bottom = min (pars [1], rows)
            }
        }
        // normalize
        bottom -= 1
        
        // only set the scroll region if top < bottom
        if top < bottom {
            buffer.scrollBottom = bottom
            buffer.scrollTop = top
        }
        setCursor(col: 0, row: 0)
    }

    public func setCursorStyle (_ style: CursorStyle)
    {
        if options.cursorStyle != style {
            options.cursorStyle = style
            tdel?.cursorStyleChanged(source: self, newStyle: style)
        }
    }
    
    //
    // CSI Ps SP q  Set cursor style (DECSCUSR, VT520).
    //   Ps = 0  -> blinking block.
    //   Ps = 1  -> blinking block (default).
    //   Ps = 2  -> steady block.
    //   Ps = 3  -> blinking underline.
    //   Ps = 4  -> steady underline.
    //   Ps = 5  -> blinking bar (xterm).
    //   Ps = 6  -> steady bar (xterm).
    //
    //
    // CSI Ps " q
    //   Select character protection attribute (DECSCA).
    //     Ps = 0, 2 -> DECSED and DECSEL can erase (default).
    //     Ps = 1 -> DECSED and DECSEL cannot erase.
    //
    func cmdSelectCharacterProtection (_ pars: CsiParameters)
    {
        let p = pars.count == 0 ? 0 : pars [0]
        guard p <= 2 else { return }
        characterProtectionMode = .dec
        setCharacterProtection(p == 1)
    }

    //
    // ESC V (SPA) starts an ISO protected area, ESC W (EPA) ends it.
    //
    func cmdProtectedArea (start: Bool)
    {
        characterProtectionMode = .iso
        setCharacterProtection(start)
    }

    func cmdSetCursorStyle (_ pars: CsiParameters, _ collect: cstring)
    {
        if collect.count == 0 || collect != [32] { /* space */
            return
        }
        let p = pars.count == 0 ? 0 : pars [0]
        switch (p) {
        case 0:
            setCursorStyle(defaultCursorStyle)
        case 1:
            setCursorStyle (.blinkBlock)
        case 2:
            setCursorStyle (.steadyBlock)
        case 3:
            setCursorStyle (.blinkUnderline)
        case 4:
            setCursorStyle (.steadyUnderline)
        case 5:
            setCursorStyle (.blinkBar)
        case 6:
            setCursorStyle (.steadyBar)
        default:
            break;
        }
    }

    func cmdXTVERSION(_ pars: CsiParameters, _ collect: cstring) {
        guard collect == [UInt8(ascii: ">")], pars == [0] else { return }
        let identity = Terminal.xtVersionIdentity(tag: SwiftTermBuildInfo.tag,
                                                  branch: SwiftTermBuildInfo.branch,
                                                  version: SwiftTermBuildInfo.version)
        sendResponse([ControlCodes.ESC, UInt8(ascii: "P")], ">|\(identity)",
                     [ControlCodes.ESC, UInt8(ascii: "\\")])
    }

    static func xtVersionIdentity(tag: String?, branch: String?,
                                  version: String?) -> String {
        func printableASCII(_ value: String?) -> String? {
            guard let value else { return nil }
            let bytes = value.utf8.filter { $0 >= 0x20 && $0 <= 0x7e }
            guard !bytes.isEmpty else { return nil }
            return String(decoding: bytes, as: UTF8.self)
        }

        var identity = "SwiftTerm"
        if var tag = printableASCII(tag) {
            if tag.first == "v" {
                tag.removeFirst()
            }
            if !tag.isEmpty {
                identity += " \(tag)"
            }
        }
        if let branch = printableASCII(branch) {
            identity += "-\(branch)"
        }
        if let version = printableASCII(version), version != "unknown" {
            identity += "+\(version)"
        }
        identity += ":"

        if identity.utf8.count > 256 {
            identity = String(identity.prefix(255)) + ":"
        }
        return identity
    }

    private func setReverseColors(_ enabled: Bool) {
        guard reverseColors != enabled else { return }
        reverseColors = enabled
        updateFullScreen()
        // This existing callback also invalidates color-dependent renderer caches.
        tdel?.colorChanged(source: self, idx: nil)
    }

    private enum BidiStateProperty: Hashable {
        case supportMode
        case autodetectDirection
        case fallbackDirection
        case boxMirroring
    }

    private static let allBidiStateProperties: Set<BidiStateProperty> = [
        .supportMode, .autodetectDirection, .fallbackDirection, .boxMirroring,
    ]

    private func setCurrentBidiState(
        _ state: BidiPresentationState,
        applying properties: Set<BidiStateProperty> = Terminal.allBidiStateProperties
    ) {
        _currentBidiState = state
        normalBuffer.defaultBidiState = state
        altBuffer.defaultBidiState = state
        applyCurrentBidiStateAtParagraphStart(properties: properties)
        updateFullScreen()
    }

    private func updateCurrentBidiState(
        property: BidiStateProperty,
        _ update: (inout BidiPresentationState) -> Void
    ) {
        var state = currentBidiState
        update(&state)
        setCurrentBidiState(state, applying: [property])
    }

    /// A mode change applies to existing text only at the first logical
    /// position of the current paragraph.
    private func applyCurrentBidiStateAtParagraphStart(properties: Set<BidiStateProperty>) {
        let row = buffer.yBase + buffer.y
        guard buffer.x == 0, row >= 0, row < buffer.lines.count else {
            return
        }
        var first = row
        while first > 0 && buffer.lines[first].isWrapped {
            first -= 1
        }
        guard first == row else {
            return
        }
        var last = row
        while last + 1 < buffer.lines.count && buffer.lines[last + 1].isWrapped {
            last += 1
        }
        var paragraphState = buffer.lines[first].bidiState
        if properties.contains(.supportMode) {
            paragraphState.supportMode = currentBidiState.supportMode
        }
        if properties.contains(.autodetectDirection) {
            paragraphState.autodetectDirection = currentBidiState.autodetectDirection
        }
        if properties.contains(.fallbackDirection) {
            paragraphState.fallbackDirection = currentBidiState.fallbackDirection
        }
        if properties.contains(.boxMirroring) {
            paragraphState.boxMirroring = currentBidiState.boxMirroring
        }
        for index in first...last {
            buffer.lines[index].bidiState = paragraphState
        }
    }

    // SCP - Select Character Path: CSI Ps SP k. Ps 1 selects LTR, Ps 2
    // selects RTL, and Ps 0 selects the configured default.
    func cmdSelectCharacterPath(_ pars: CsiParameters, _ collect: cstring) {
        let direction: BidiDirection
        switch pars.first ?? 0 {
        case 0:
            direction = options.initialBidiState.fallbackDirection
        case 1:
            direction = .leftToRight
        case 2:
            direction = .rightToLeft
        default:
            return
        }
        updateCurrentBidiState(property: .fallbackDirection) {
            $0.fallbackDirection = direction
        }
    }

    // SPD is accepted as a compatibility alias for the original patch.
    // CSI 0 SP S selects LTR and CSI 3 SP S selects RTL.
    func cmdSelectPresentationDirection (_ pars: CsiParameters, _ collect: cstring)
    {
        let direction: BidiDirection
        switch pars.first ?? 0 {
        case 0:
            direction = .leftToRight
        case 3:
            direction = .rightToLeft
        default:
            return
        }
        updateCurrentBidiState(property: .fallbackDirection) {
            $0.fallbackDirection = direction
        }
    }

    func cmdSavePrivateModes(_ pars: CsiParameters) {
        for mode in pars {
            if let value = readDECPrivateMode(mode) {
                savedPrivateModes[mode] = value
            }
        }
    }

    func cmdRestorePrivateModes(_ pars: CsiParameters) {
        for mode in pars {
            guard let initialValue = defaultDECPrivateModeValue(mode) else { continue }
            _ = applyDECPrivateMode(
                mode,
                value: savedPrivateModes[mode] ?? initialValue)
        }
    }

    private func readDECPrivateMode(_ mode: Int) -> Bool? {
        switch mode {
        case 7:
            return wraparound
        case 41:
            return cold.moreFix
        case 67:
            return backarrowKeyMode
        case _ where Terminal.reportedOnlyDECModes.contains(mode):
            return reportedOnly.decModes.contains(mode)
        case SpecialDECPrivateMode.bracketedPaste.rawValue:
            return bracketedPasteMode
        case SpecialDECPrivateMode.synchronizedOutput.rawValue:
            return synchronizedOutputActive
        case SpecialDECPrivateMode.colorSchemeReports.rawValue:
            return colorSchemeUpdatesEnabled
        case SpecialDECPrivateMode.visibilityReports.rawValue:
            return visibilityReportsEnabled
        case SpecialDECPrivateMode.inBandSizeReports.rawValue:
            return inBandSizeReportsEnabled
        case SpecialDECPrivateMode.kittyPasteEvents.rawValue:
            return kittyPasteEventsEnabled
        case 1243:
            return bidiArrowKeySwap
        case 2500:
            return currentBidiState.boxMirroring
        case 2501:
            return currentBidiState.autodetectDirection
        default:
            return nil
        }
    }

    private func defaultDECPrivateModeValue(_ mode: Int) -> Bool? {
        switch mode {
        case 7:
            return true
        case 41, 67:
            return false
        case _ where Terminal.reportedOnlyDECModes.contains(mode):
            return false
        case SpecialDECPrivateMode.bracketedPaste.rawValue,
             SpecialDECPrivateMode.synchronizedOutput.rawValue,
             SpecialDECPrivateMode.colorSchemeReports.rawValue,
             SpecialDECPrivateMode.visibilityReports.rawValue,
             SpecialDECPrivateMode.inBandSizeReports.rawValue,
             SpecialDECPrivateMode.kittyPasteEvents.rawValue:
            return false
        case 1243:
            return options.initialBidiArrowKeySwap
        case 2500:
            return options.initialBidiState.boxMirroring
        case 2501:
            return options.initialBidiState.autodetectDirection
        default:
            return nil
        }
    }

    @discardableResult
    private func applyDECPrivateMode(_ mode: Int, value: Bool) -> Bool {
        switch mode {
        case 7: // DECAWM - Wraparound Mode
            setWraparound(value)
        case 41: // more(1) fix
            cold.moreFix = value
        case 67: // DECBKM
            backarrowKeyMode = value
        case _ where Terminal.reportedOnlyDECModes.contains(mode):
            if value {
                reportedOnly.decModes.insert(mode)
            } else {
                reportedOnly.decModes.remove(mode)
            }
        case 117, 60:
            break
        case SpecialDECPrivateMode.bracketedPaste.rawValue:
            bracketedPasteMode = value
        case SpecialDECPrivateMode.synchronizedOutput.rawValue:
            if value {
                beginSynchronizedOutput()
            } else {
                endSynchronizedOutput()
            }
        case SpecialDECPrivateMode.graphemeClustering.rawValue:
            // SwiftTerm always uses grapheme handling. DECSET and DECRST are
            // no-ops.
            break
        case SpecialDECPrivateMode.colorSchemeReports.rawValue:
            colorSchemeUpdatesEnabled = value
        case SpecialDECPrivateMode.visibilityReports.rawValue:
            visibilityReportsEnabled = value
            if value {
                reportTerminalVisibility()
            }
        case SpecialDECPrivateMode.inBandSizeReports.rawValue:
            inBandSizeReportsEnabled = value
            if value {
                reportInBandSizeIfAvailable()
            }
        case SpecialDECPrivateMode.kittyPasteEvents.rawValue:
#if !SWIFTTERM_EMBEDDED
            if value {
                // Observe any host capability change first, so that the stored
                // bit describes the support state at DECSET time. This also
                // creates the protocol object, which from then on detects a
                // later loss of support and resets the mode. The object is not
                // created before it is needed: its weak reference moves the
                // terminal onto the side-table refcount path.
                getKittyClipboardProtocol().refreshCapabilities()
            }
            kittyPasteEventsEnabled = value
#endif
        case 1243:
            bidiArrowKeySwap = value
        case 2500:
            updateCurrentBidiState(property: .boxMirroring) { $0.boxMirroring = value }
        case 2501:
            updateCurrentBidiState(property: .autodetectDirection) { $0.autodetectDirection = value }
        default:
            return false
        }
        return true
    }

    private func decPrivateModeReportState(_ mode: Int) -> DECModeReportState? {
        // DECHCCM (60) needs horizontal scrolling, which SwiftTerm does not have.
        if mode == 117 || mode == 60 {
            return .permanentlyReset
        }
        if mode == SpecialDECPrivateMode.graphemeClustering.rawValue {
            return .permanentlySet
        }
#if SWIFTTERM_EMBEDDED
        if mode == SpecialDECPrivateMode.kittyPasteEvents.rawValue { return .notRecognized }
#else
        if mode == SpecialDECPrivateMode.kittyPasteEvents.rawValue,
           !getKittyClipboardProtocol().isModeSupported()
        {
            return .notRecognized
        }
#endif
        guard let value = readDECPrivateMode(mode) else {
            return nil
        }
        return value ? .set : .reset
    }

    func cmdDecRqm (_ pars: CsiParameters, decMode: Bool) {
        // DECRQM is a VT320 feature.
        if conformance == .vt100 || conformance == .vt200 {
            return
        }
        let modeUnknown = 0
        let modeSet = 1
        let modeReset = 2
        //let modeAlwaysSet = 3
        let modeAlwaysReset = 4
        
        // Same as reset for now, but it is something that should change if the companion setting is ever implemented
        let modeCouldBeImplementedButReset = 2
        let modeCouldBeImplementedButSet = 1
        
        guard let mode = pars.first else {
            sendResponse (cc.CSI, ";0$y")
            return
        }
        var res = modeUnknown
        if decMode {
            switch mode {
            case 1: // DECCKM
                res = applicationCursor ? modeSet : modeReset
            case 2: // DECCKM - reserved for VT52 emulation
                res = modeSet
            case 3: // DECCOLM - 132 Column Mode
                res = buffer.cols == 132 ? modeSet : modeReset
            case 4: // DECSCLM - Smooth/jump scroll, we dont implement
                res = smoothScroll ? modeSet : modeReset
            case 5: // DECSCNM - Reverse Display Colors
                res = reverseColors ? modeSet : modeReset
            case 6: // DECOM - cursor origin
                res = originMode ? modeSet : modeReset
            case 7: // DECAWM - Wraparound Mode
                res = wraparound ? modeSet : modeReset
            case 8: // DECARM - Autorepeat mode
                res = modeCouldBeImplementedButSet
            case 9:
                res = mouseMode == .x10 ? modeSet : modeReset
            case 10:
                res = modeAlwaysReset
            case 12: // ATT610_BLINK
                res = cursorBlink ? modeSet : modeReset
            case 13: // user cursor blink setting
                res = modeCouldBeImplementedButReset
            case 14: // cursor blink xor
                res = modeCouldBeImplementedButReset
            case 25: // DECTCEM cursor visbiolity
                res = cursorHidden ? modeReset : modeSet
            case 30: // RXVT show scrollbar
                res = modeCouldBeImplementedButReset
            case 40: // Enable 80 to 132 transition
                res = allow80To132 ? modeSet : modeReset
            case 44: // MARGIN_BELL
                res = modeAlwaysReset
            case 45: // REVERSEWRAP
                res = reverseWraparound ? modeSet : modeReset
            case 1045: // REVERSEWRAP2
                res = reverseWraparoundExtended ? modeSet : modeReset
            case 46: // allow logging
                res = modeAlwaysReset
            case 47: // ALTBUF - alternate screen buffer
                res = isCurrentBufferAlternate ? modeSet : modeReset
            case 66: // DECNKCM
                res = applicationKeypad ? modeSet : modeReset
            case 67: // DECBKM - backarrow key sends backspace
                res = backarrowKeyMode ? modeSet : modeReset
            case 69: // DECLRMM - mmargins
                res = marginMode ? modeSet : modeReset
            case 80: // DECSDM - Sixel scrolling
                res = modeAlwaysReset
            case 95: // DECNCSM - clear on DECCOLM changes
                res = noClearOnColumnChange ? modeSet : modeReset
            case 1000:
                res = mouseMode == .vt200 ? modeSet : modeReset
            case 1001:
                res = modeCouldBeImplementedButReset
            case 1002:
                res = mouseMode == .buttonEventTracking ? modeSet : modeReset
            case 1003:
                res = mouseMode == .anyEvent ? modeSet : modeReset
            case 1004:
                res = sendFocus ? modeSet : modeReset
            case 1005:
                res = mouseProtocol == .utf8 ? modeSet : modeReset
            case 1006:
                res = mouseProtocol == .sgr ? modeSet : modeReset
            case 1007:
                res = alternateScrollMode ? modeSet : modeReset
            case 1015:
                res = mouseProtocol == .urxvt ? modeSet : modeReset
            case 1016:
                res = mouseProtocol == .sgrPixel ? modeSet : modeReset
            case 1034:
                // This is the esc+key toggles top bit, in this UTF world, I dont think it is worth support it ever.
                res = modeAlwaysReset
                // 1035, 1036, 1037, 1039, 1040, 1042, 1043, 1046
                // 1047 - what does this even do?
                // 1048, 1049,
                // keyboard emulation mode: 1050, 1051, 1052, 1053, 1060, 1061
            default:
                res = decPrivateModeReportState(mode)?.rawValue ?? modeUnknown
            }
        } else {
            switch mode {
            case 1: // GATM - guarded area transfer
                res = modeAlwaysReset
            case 2: // KAM - reported, but the keyboard is never locked
                res = keyboardActionMode ? modeSet : modeReset
            case 3: // CRM - Display control characters
                res = modeCouldBeImplementedButReset
            case 4: // IRM Insert mode
                res = insertMode ? modeSet : modeReset
            case 5: // SRTM Status reporting transfer
                res = modeAlwaysReset
            case 7: // VEM vertical editing
                res = modeAlwaysReset
            case 8: // BDSM BiDi support mode (terminal-wg)
                res = bidiSupportEnabled ? modeSet : modeReset
            case 10: // HEM horizontal editing
                res = modeAlwaysReset
            case 11: // PUM positioning unit
                res = modeAlwaysReset
            case 12: // SRM send-receive mode, reported, but SwiftTerm never echoes
                res = sendReceiveMode ? modeSet : modeReset
            case 13: // FEAM Format effector action
                res = modeAlwaysReset
            case 14: // FETM Format effector transfer
                res = modeAlwaysReset
            case 15: // MATM Multiple area transfer
                res = modeAlwaysReset
            case 16: // TTM transfer termination
                res = modeAlwaysReset
            case 17: // SATM selected area transfer
                res = modeAlwaysReset
            case 18: // TSM tabulation stop
                res = modeAlwaysReset
            case 19: // EBM Editing Boundary
                res = modeAlwaysReset
            case 20: // LNM Line feed/newline
                res = lineFeedMode ? modeSet : modeReset
            default:
                break
            }
        }
        if decMode {
            sendResponse (cc.CSI, "?\(mode);\(res)$y")
        } else {
            sendResponse (cc.CSI, "\(mode);\(res)$y")
        }
    }
    
    //
    // Proxy for various CSI .* p commands
    func csiPHandler (_ pars: CsiParameters, _ collect: cstring)
    {
        switch collect {
        case [UInt8 (ascii: "!")]:
            cmdSoftReset ()
        case [UInt8 (ascii: "\"")]:
            cmdSetConformanceLevel (pars, collect)
            
            // DECRQM - CSI ? Pa $ p
            // Request DEC mode
        case [63, 36]:
            cmdDecRqm (pars, decMode: true);
        
            // DECRQM - CSI Pa $ p
            // Request ANSI mode
        case [36]:
            cmdDecRqm (pars, decMode: false);
        default:
            var r = ""
            for x in collect {
                r.append ("\(x)")
            }
            log ("Unhandled CSI \(r) with pars=\(pars)")
        }
    }
    
    // CSI Pl ; Pc " p
    // Set conformance level (DECSCL), VT220 and up
    func cmdSetConformanceLevel (_ pars: CsiParameters, _ collect: cstring)
    {
        if pars.count > 0 {
            let level = pars [0]
            switch level {
            case 61:
                conformance = .vt100
                cc.send8bit = false
            case 62:
                conformance = .vt200
            case 63:
                conformance = .vt300
            case 64:
                conformance = .vt400
            case 65:
                conformance = .vt500
            default:
                conformance = .vt500
            }
        }
        if pars.count > 1 && conformance != .vt100 {
            switch pars [1] {
            case 0:
                cc.send8bit = true
            case 2:
                cc.send8bit = true
            default:
                cc.send8bit = false
            }
        }
    }
    
    //
    // http://vt100.net/docs/vt220-rm/table4-10.html
    //
    /* ! - CSI ! p   Soft terminal reset (DECSTR). */
    func cmdSoftReset ()
    {
        setCurrentBidiState(options.initialBidiState)
        bidiArrowKeySwap = options.initialBidiArrowKeySwap
        for mode in [1243, 2500, 2501] {
            savedPrivateModes.removeValue(forKey: mode)
        }
        cursorHidden = false
        insertMode = false
        keyboardActionMode = false
        sendReceiveMode = true
        backarrowKeyMode = false
        originMode = false

        reverseWraparound = false
        reverseWraparoundExtended = false
        // DEC STD 070: DECSTR resets DECLRMM.
        setMarginMode(false)

        setWraparound(true)  // defaults: xterm - true, vt100 - false
        applicationKeypad = false
        syncScrollArea ()
        applicationCursor = false
        buffer.scrollTop = 0
        buffer.scrollBottom = rows - 1
        setCurrentAttribute(CharData.defaultAttr)
        characterProtectionMode = .off
        setCharacterProtection(false)
        buffer.softReset ()
        resetSemanticPromptState(clearingScreenMarks: true)

        charset = nil
        setgLevel (0)
        conformance = .vt500
        activeHyperlink = nil
        lineFeedMode = options.convertEol
        resetAllColors()
        tdel?.showCursor(source: self)
        // MIGUEL TODO:
        // TODO: audit any new variables, those in setup might be useful
    }

    /// Performs a terminal soft-reset, the equivalent of the DECSTR sequence
    /// For a full reset see `resetToInitialState`
    public func softReset ()
    {
        cmdSoftReset()
    }
    
    //
    // CSI Ps n  Device Status Report (DSR).
    //     Ps = 5  -> Status Report.  Result (``OK'') is
    //   CSI 0 n
    //     Ps = 6  -> Report Cursor Position (CPR) [row;column].
    //   Result is
    //   CSI r ; c R
    // CSI ? Ps n
    //   Device Status Report (DSR, DEC-specific).
    //     Ps = 6  -> Report Cursor Position (CPR) [row;column] as CSI
    //     ? r ; c R (assumes page is zero).
    //     Ps = 1 5  -> Report Printer status as CSI ? 1 0  n  (ready).
    //     or CSI ? 1 1  n  (not ready).
    //     Ps = 2 5  -> Report UDK status as CSI ? 2 0  n  (unlocked)
    //     or CSI ? 2 1  n  (locked).
    //     Ps = 2 6  -> Report Keyboard status as
    //   CSI ? 2 7  ;  1  ;  0  ;  0  n  (North American).
    //   The last two parameters apply to VT400 & up, and denote key-
    //   board ready and LK01 respectively.
    //     Ps = 5 3  -> Report Locator status as
    //   CSI ? 5 3  n  Locator available, if compiled-in, or
    //   CSI ? 5 0  n  No Locator, if not.
    //
    func cmdDeviceStatus (_ pars: CsiParameters, _ collect: cstring)
    {
        let buffer = self.buffer
        if collect.count == 0 {
            switch (pars [0]) {
            case 5:
                // status report
                sendResponse (cc.CSI, "0n")
            case 6:
                // cursor position
                let y = max (1, buffer.y + 1 - (originMode ? buffer.scrollTop : 0))
                
                // Need the max, because the cursor could be before the leftMargin.
                // A pending wrap reports the column of the cursor, as xterm.
                let x = max (1, buffer.x + 1 - (originMode ? buffer.marginLeft : 0))
                sendResponse (cc.CSI, "\(y);\(x)R")
            default:
                break;
            }
        } else if (collect == [UInt8 (ascii: "?")]) {
            // modern xterm doesnt seem to
            // respond to any of these except ?6, 6, and 5
            switch pars [0] {
            case 6:
                // cursor position
                let y = buffer.y + 1 - (originMode ? buffer.scrollTop : 0)
                // Need the max, because the cursor could be before the leftMargin.
                let x = max (1, buffer.x + 1  - (usingMargins () ? buffer.marginLeft : 0))
                sendResponse (cc.CSI, "?\(y);\(x);1R")
            case 15:
                // Request printer status report, we respond "We are ready"
                sendResponse(cc.CSI, "?10n")
                break;
            case 25:
                // We respond "User defined keys are locked"
                sendResponse(cc.CSI, "?21n")
                break;
            case 26:
                // Requests keyboard type
                // We respond "American keyboard", TODO: worth plugging something else?  Mac perhaps?
                sendResponse(cc.CSI, "?27;1;0;0n")
    
                break;
            case 53:
                // TODO: no dec locator/mouse
                // this.handler(C0.ESC + '[?50n');
                break;
            case 55:
                // Request locator status
                sendResponse(cc.CSI, "?53n")
            case 56:
                // What kind of locator we have, we reply mouse, but perhaps on iOS we should respond something else
                sendResponse(cc.CSI, "?57;1n")
            case 62:
                // Macro space report
                sendResponse(cc.CSI, "0*{")
            case 63:
                // Requests checksum of macros, we return 0
                let id = pars.count > 1 ? pars [1] : 0
                sendResponse(cc.DCS, "\(id)!~0000", cc.ST)
            case 75:
                // Data integrity report, no issues:
                sendResponse (cc.CSI, "?70n")
            case 85:
                // Multiple session status, we reply single session
                sendResponse (cc.CSI, "?83n")
            case 996:
                // Report the current dark/light palette preference.
                reportColorScheme()
            case 998:
                reportTerminalVisibility()
            default:
                break
            }
        }
    }

    //
    // CSI Pm m  Character Attributes (SGR).
    //     Ps = 0  -> Normal (default).
    //     Ps = 1  -> Bold.
    //     Ps = 2  -> Faint, decreased intensity (ISO 6429).
    //     Ps = 4  -> Underlined.
    //     Ps = 5  -> Blink (appears as Bold).
    //     Ps = 7  -> Inverse.
    //     Ps = 8  -> Invisible, i.e., hidden (VT300).
    //     Ps = 9  -> Crossed out character
    //     Ps = 2 2  -> Normal (neither bold nor faint).
    //     Ps = 2 4  -> Not underlined.
    //     Ps = 2 5  -> Steady (not blinking).
    //     Ps = 2 7  -> Positive (not inverse).
    //     Ps = 2 8  -> Visible, i.e., not hidden (VT300).
    //     Ps = 2 9  -> Not crossed out
    //     Ps = 3 0  -> Set foreground color to Black.
    //     Ps = 3 1  -> Set foreground color to Red.
    //     Ps = 3 2  -> Set foreground color to Green.
    //     Ps = 3 3  -> Set foreground color to Yellow.
    //     Ps = 3 4  -> Set foreground color to Blue.
    //     Ps = 3 5  -> Set foreground color to Magenta.
    //     Ps = 3 6  -> Set foreground color to Cyan.
    //     Ps = 3 7  -> Set foreground color to White.
    //     Ps = 3 9  -> Set foreground color to default (original).
    //     Ps = 4 0  -> Set background color to Black.
    //     Ps = 4 1  -> Set background color to Red.
    //     Ps = 4 2  -> Set background color to Green.
    //     Ps = 4 3  -> Set background color to Yellow.
    //     Ps = 4 4  -> Set background color to Blue.
    //     Ps = 4 5  -> Set background color to Magenta.
    //     Ps = 4 6  -> Set background color to Cyan.
    //     Ps = 4 7  -> Set background color to White.
    //     Ps = 4 9  -> Set background color to default (original).
    //
    //   If 16-color support is compiled, the following apply.  Assume
    //   that xterm's resources are set so that the ISO color codes are
    //   the first 8 of a set of 16.  Then the aixterm colors are the
    //   bright versions of the ISO colors:
    //     Ps = 9 0  -> Set foreground color to Black.
    //     Ps = 9 1  -> Set foreground color to Red.
    //     Ps = 9 2  -> Set foreground color to Green.
    //     Ps = 9 3  -> Set foreground color to Yellow.
    //     Ps = 9 4  -> Set foreground color to Blue.
    //     Ps = 9 5  -> Set foreground color to Magenta.
    //     Ps = 9 6  -> Set foreground color to Cyan.
    //     Ps = 9 7  -> Set foreground color to White.
    //     Ps = 1 0 0  -> Set background color to Black.
    //     Ps = 1 0 1  -> Set background color to Red.
    //     Ps = 1 0 2  -> Set background color to Green.
    //     Ps = 1 0 3  -> Set background color to Yellow.
    //     Ps = 1 0 4  -> Set background color to Blue.
    //     Ps = 1 0 5  -> Set background color to Magenta.
    //     Ps = 1 0 6  -> Set background color to Cyan.
    //     Ps = 1 0 7  -> Set background color to White.
    //
    //   If xterm is compiled with the 16-color support disabled, it
    //   supports the following, from rxvt:
    //     Ps = 1 0 0  -> Set foreground and background color to
    //     default.
    //
    //   If 88- or 256-color support is compiled, the following apply.
    //     Ps = 3 8  ; 5  ; Ps -> Set foreground color to the second
    //     Ps.
    //     Ps = 4 8  ; 5  ; Ps -> Set background color to the second
    //     Ps.
    //
    func cmdCsiM (_ pars: CsiParameters, _ collect: cstring)
    {
        switch collect.count {
        case 0:
            cmdCharAttributes(pars)
        case 1:
            // Configure Modifier Key Reporting Formats
            // TODO: XTMODKEYS
            if collect[0] == UInt8(ascii: ">") {
                break
            }
        default:
            break
        }
    }

    @inline(__always)
    private func cmdCharAttributes(_ pars: CsiParameters) {
        // Optimize a single SGR0.
        if pars.count == 1 && pars [0] == 0 {
            setCurrentAttribute(CharData.defaultAttr)
            return;
        }

        let parCount = pars.count
        //let empty = CharacterStyle (attribute: 0)
        var style = curAttr.style
        var fg = curAttr.fg
        var bg = curAttr.bg
        var underlineStyle = curAttr.underlineStyle
        var underlineColor = curAttr.underlineColor
        let def = CharData.defaultAttr

        var i = 0
        
        assert(EscapeSequenceParser.maximumParameterCount <= 64)
        let sepIsColon = parser._parsColonMask

        func separator(after index: Int) -> UInt8? {
            guard index >= 0 && index < 64 else {
                return nil
            }
            let bit = UInt64(1) << UInt64(index)
            return sepIsColon & bit != 0 ? 0x3a : 0x3b
        }

        func colonChainEnd(from index: Int) -> Int {
            var end = index
            while end < pars.count - 1, separator(after: end) == 0x3a {
                end += 1
            }
            return end
        }

        func applyUnderlineStyle(code: Int) {
            switch code {
            case 0:
                style.remove(.underline)
                underlineStyle = .none
            case 1:
                style = [style, .underline]
                underlineStyle = .single
            case 2:
                style = [style, .underline]
                underlineStyle = .double
            case 3:
                style = [style, .underline]
                underlineStyle = .curly
            case 4:
                style = [style, .underline]
                underlineStyle = .dotted
            case 5:
                style = [style, .underline]
                underlineStyle = .dashed
            default:
                style = [style, .underline]
                underlineStyle = .single
            }
        }

        func parseExtendedColor(startIndex: Int, usesColon: Bool) -> (Attribute.Color?, Int) {
            guard startIndex < pars.count else {
                return (nil, 0)
            }
            let kind = pars[startIndex]
            if usesColon {
                let end = colonChainEnd(from: startIndex)
                let chainLength = end - startIndex + 1
                switch kind {
                case 2:
                    if chainLength >= 5 {
                        let red = pars[startIndex + 2]
                        let green = pars[startIndex + 3]
                        let blue = pars[startIndex + 4]
                        return (Attribute.Color.trueColor(red: UInt8(min(red, 255)),
                                                         green: UInt8(min(green, 255)),
                                                         blue: UInt8(min(blue, 255))),
                                chainLength)
                    } else if chainLength >= 4 {
                        let red = pars[startIndex + 1]
                        let green = pars[startIndex + 2]
                        let blue = pars[startIndex + 3]
                        return (Attribute.Color.trueColor(red: UInt8(min(red, 255)),
                                                         green: UInt8(min(green, 255)),
                                                         blue: UInt8(min(blue, 255))),
                                chainLength)
                    }
                case 5:
                    if chainLength >= 2 {
                        let code = pars[startIndex + 1]
                        return (Attribute.Color.ansi256(code: UInt8(min(255, code))), chainLength)
                    }
                default:
                    break
                }
                return (nil, chainLength)
            } else {
                switch kind {
                case 2:
                    if startIndex + 3 < pars.count {
                        let red = pars[startIndex + 1]
                        let green = pars[startIndex + 2]
                        let blue = pars[startIndex + 3]
                        return (Attribute.Color.trueColor(red: UInt8(min(red, 255)),
                                                         green: UInt8(min(green, 255)),
                                                         blue: UInt8(min(blue, 255))),
                                4)
                    }
                case 5:
                    if startIndex + 1 < pars.count {
                        let code = pars[startIndex + 1]
                        return (Attribute.Color.ansi256(code: UInt8(min(255, code))), 2)
                    }
                default:
                    break
                }
            }
            return (nil, 1)
        }

        // Extended Colors
        //
        // There is an ambiguity here that is troublesome, to support extended
        // colors and colorspaces, two competing systems exists, one uses for example:
        // 38;2;R;G;B;NEXT - foreground true color
        // 38:2:ColorSpace:R:G:B:REST;NEXT - second style for the same
        //
        // The former apparently was a mistake, but we need to disambiguate the meaning
        // of pars, based on whether the above uses ":" or ";" we need that, because
        // the SGR is a collection of attributes, so after our parameter values, we
        // need to continue processing
        func parseExtendedColor () -> Attribute.Color? {
            let usesColon = separator(after: i - 1) == 0x3a
            let parsed = parseExtendedColor(startIndex: i, usesColon: usesColon)
            i += max(parsed.1, 1)
            return parsed.0
        }
        
        while i < parCount {
            var p = pars [i]
            switch p {
            case 0:
                // default
                style = def.style
                fg = def.fg
                bg = def.bg
                underlineStyle = def.underlineStyle
                underlineColor = def.underlineColor
            case 1:
                // bold text
                style = [style, .bold]
            case 2:
                // dimmed text
                style = [style, .dim]
            case 3:
                // italic text
                style = [style, .italic]
            case 4:
                if separator(after: i) == 0x3a, i + 1 < parCount {
                    applyUnderlineStyle(code: pars[i + 1])
                    i += 2
                    continue
                } else {
                    // underlined text
                    style = [style, .underline]
                    underlineStyle = .single
                }
            case 5:
                // blink
                style = [style, .blink]
            case 7:
                // inverse and positive
                // test with: echo -e '\e[31m\e[42mhello\e[7mworld\e[27mhi\e[m'
                style = [style, .inverse]
            case 8:
                // invisible
                style = [style, .invisible]
            case 9:
                style = [style, .crossedOut]
            case 21:
                // double underline
                style = [style, .underline]
                underlineStyle = .double
            case 22:
                // not bold nor faint
                style.remove (.bold)
                style.remove (.dim)
            case 23:
                // not italic
                style.remove (.italic)
            case 24:
                // not underlined
                style.remove (.underline)
                underlineStyle = .none
            case 25:
                // not blink
                style.remove (.blink)
            case 27:
                // not inverse
                style.remove (.inverse)
            case 28:
                // not invisible
                style.remove (.invisible)
            case 29:
                // not crossed out
                style.remove (.crossedOut)
            case 30...37:
                // fg color 8
                fg = Attribute.Color.ansi256(code: UInt8(p - 30))
            case 38:
                i += 1
                if let parsed = parseExtendedColor () {
                    fg = parsed
                }
                continue
            case 39:
                // reset fg
                fg = CharData.defaultAttr.fg
            case 40...47:
                // bg color 8
                bg = Attribute.Color.ansi256(code: UInt8(p - 40))
            case 48:
                i += 1
                if let parsed = parseExtendedColor() {
                    bg = parsed
                }
                continue
                
            case 49:
                // reset bg
                bg = CharData.defaultAttr.bg
            case 90...97:
                // fg color 16
                p += 8
                fg = Attribute.Color.ansi256(code: UInt8(p - 90))
            case 100...107:
                // bg color 16
                p += 8;
                bg = Attribute.Color.ansi256(code: UInt8(p - 100))
                
            case 58:
                i += 1
                if let parsed = parseExtendedColor() {
                    underlineColor = parsed
                }
                continue

            case 59:
                // reset underline color
                underlineColor = nil
                
            default:
                log ("Unknown SGR attribute: \(p) \(pars)")
            }
            i += 1
        }
        setCurrentAttribute(Attribute(fg: fg,
                                      bg: bg,
                                      style: style,
                                      underlineStyle: underlineStyle,
                                      underlineColor: underlineColor))
    }

    //
    //CSI Pm l  Reset Mode (RM).
    //    Ps = 2  -> Keyboard Action Mode (AM).
    //    Ps = 4  -> Replace Mode (IRM).
    //    Ps = 1 2  -> Send/receive (SRM).
    //    Ps = 2 0  -> Normal Linefeed (LNM).
    //CSI ? Pm l
    //  DEC Private Mode Reset (DECRST).
    //    Ps = 1  -> Normal Cursor Keys (DECCKM).
    //    Ps = 2  -> Designate VT52 mode (DECANM).
    //    Ps = 3  -> 80 Column Mode (DECCOLM).
    //    Ps = 4  -> Jump (Fast) Scroll (DECSCLM).
    //    Ps = 5  -> Normal Video (DECSCNM).
    //    Ps = 6  -> Normal Cursor Mode (DECOM).
    //    Ps = 7  -> No Wraparound Mode (DECAWM).
    //    Ps = 8  -> No Auto-repeat Keys (DECARM).
    //    Ps = 9  -> Don't send Mouse X & Y on button press.
    //    Ps = 1 0  -> Hide toolbar (rxvt).
    //    Ps = 1 2  -> Stop Blinking Cursor (att610).
    //    Ps = 1 8  -> Don't print form feed (DECPFF).
    //    Ps = 1 9  -> Limit print to scrolling region (DECPEX).
    //    Ps = 2 5  -> Hide Cursor (DECTCEM).
    //    Ps = 3 0  -> Don't show scrollbar (rxvt).
    //    Ps = 3 5  -> Disable font-shifting functions (rxvt).
    //    Ps = 4 0  -> Disallow 80 -> 132 Mode.
    //    Ps = 4 1  -> No more(1) fix (see curses resource).
    //    Ps = 4 2  -> Disable Nation Replacement Character sets (DEC-
    //    NRCM).
    //    Ps = 4 4  -> Turn Off Margin Bell.
    //    Ps = 4 5  -> No Reverse-wraparound Mode.
    //    Ps = 4 6  -> Stop Logging.  (This is normally disabled by a
    //    compile-time option).
    //    Ps = 4 7  -> Use Normal Screen Buffer.
    //    Ps = 6 6  -> Numeric keypad (DECNKM).
    //    Ps = 6 7  -> Backarrow key sends delete (DECBKM).
    //    Ps = 1 0 0 0  -> Don't send Mouse X & Y on button press and
    //    release.  See the section Mouse Tracking.
    //    Ps = 1 0 0 1  -> Don't use Hilite Mouse Tracking.
    //    Ps = 1 0 0 2  -> Don't use Cell Motion Mouse Tracking.
    //    Ps = 1 0 0 3  -> Don't use All Motion Mouse Tracking.
    //    Ps = 1 0 0 4  -> Don't send FocusIn/FocusOut events.
    //    Ps = 1 0 0 5  -> Disable Extended Mouse Mode.
    //    Ps = 1 0 0 7  -> Disable Alternate Scroll Mode, xterm.  This
    //    corresponds to the alternateScroll resource.
    //    Ps = 1 0 1 0  -> Don't scroll to bottom on tty output
    //    (rxvt).
    //    Ps = 1 0 1 1  -> Don't scroll to bottom on key press (rxvt).
    //    Ps = 1 0 3 4  -> Don't interpret "meta" key.  (This disables
    //    the eightBitInput resource).
    //    Ps = 1 0 3 5  -> Disable special modifiers for Alt and Num-
    //    Lock keys.  (This disables the numLock resource).
    //    Ps = 1 0 3 6  -> Don't send ESC  when Meta modifies a key.
    //    (This disables the metaSendsEscape resource).
    //    Ps = 1 0 3 7  -> Send VT220 Remove from the editing-keypad
    //    Delete key.
    //    Ps = 1 0 3 9  -> Don't send ESC  when Alt modifies a key.
    //    (This disables the altSendsEscape resource).
    //    Ps = 1 0 4 0  -> Do not keep selection when not highlighted.
    //    (This disables the keepSelection resource).
    //    Ps = 1 0 4 1  -> Use the PRIMARY selection.  (This disables
    //    the selectToClipboard resource).
    //    Ps = 1 0 4 2  -> Disable Urgency window manager hint when
    //    Control-G is received.  (This disables the bellIsUrgent
    //    resource).
    //    Ps = 1 0 4 3  -> Disable raising of the window when Control-
    //    G is received.  (This disables the popOnBell resource).
    //    Ps = 1 0 4 7  -> Use Normal Screen Buffer, clearing screen
    //    first if in the Alternate Screen.  (This may be disabled by
    //    the titeInhibit resource).
    //    Ps = 1 0 4 8  -> Restore cursor as in DECRC.  (This may be
    //    disabled by the titeInhibit resource).
    //    Ps = 1 0 4 9  -> Use Normal Screen Buffer and restore cursor
    //    as in DECRC.  (This may be disabled by the titeInhibit
    //    resource).  This combines the effects of the 1 0 4 7  and 1 0
    //    4 8  modes.  Use this with terminfo-based applications rather
    //    than the 4 7  mode.
    //    Ps = 1 0 5 0  -> Reset terminfo/termcap function-key mode.
    //    Ps = 1 0 5 1  -> Reset Sun function-key mode.
    //    Ps = 1 0 5 2  -> Reset HP function-key mode.
    //    Ps = 1 0 5 3  -> Reset SCO function-key mode.
    //    Ps = 1 0 6 0  -> Reset legacy keyboard emulation (X11R6).
    //    Ps = 1 0 6 1  -> Reset keyboard emulation to Sun/PC style.
    //    Ps = 2 0 0 4  -> Reset bracketed paste mode.
    //
    func cmdResetMode (_ pars: CsiParameters, _ collect: cstring)
    {
        if pars.count == 0 {
            return
        }

        if pars.count > 1 {
            for i in 0..<pars.count {
                resetMode (pars [i], collect)
            }
            return
        }
        resetMode (pars [0], collect)
    }

    // DECCOLM changes the page. It does not reset the terminal.
    private func changeColumnMode(columns: Int) {
        guard allow80To132 else { return }

        resize(cols: columns, rows: rows)
        setMarginMode(false)
        // As in xterm, DECCOLM resets the margins of the two buffers, not only the active buffer.
        for page in [normalBuffer, altBuffer] {
            page.scrollTop = 0
            page.scrollBottom = rows - 1
            page.marginLeft = 0
            page.marginRight = cols - 1
        }
        buffer.x = 0
        buffer.y = 0
        // DECNCSM is a VT510 feature, so a lower DECSCL level always clears.
        if !noClearOnColumnChange || conformance != .vt500 {
            // Buffers without reflow keep cells past a narrower width. The cleared page must not keep them.
            for row in 0..<rows {
                buffer.lines[buffer.yBase + row].resize(cols: cols, fill: PackedCell())
            }
            eraseEntireDisplay()
            clearKittyImagesOnScreen()
        }
        refresh(startRow: 0, endRow: rows - 1)
        tdel?.sizeChanged(source: self)
    }

    func resetMode (_ par: Int, _ collect: cstring)
    {
        if collect == [] {
            switch (par) {
            case 2:
                // KAM mode - unlocks the keyboard
                keyboardActionMode = false
            case 4:
                // IRM Insert/Replace Mode
                setInsertMode(false)
            case 8:
                // BDSM explicit mode: present logical order, app does BiDi
                updateCurrentBidiState(property: .supportMode) { $0.supportMode = .explicit }
            case 12:
                // SRM—Local Echo: Send/Receive Mode
                sendReceiveMode = false
            case 20:
                // LNM—Line Feed/New Line Mode
                lineFeedMode = false
                break
            default:
                break
            }
        } else if collect == [UInt8 (ascii: "?")] {
            if applyDECPrivateMode(par, value: false) {
                return
            }
            switch (par) {
            case 1:
                applicationCursor = false
            case 3:
                changeColumnMode(columns: 80)
            case 4: // DECSCLM - Jump scroll mode
                smoothScroll = false
                break
            case 5:
                setReverseColors(false)
            case 6:
                // DECOM Reset
                originMode = false
            case 12:
                cursorBlink = false
            case 40:
                allow80To132 = false
            case 45:
                reverseWraparound = false
            case 1045:
                reverseWraparoundExtended = false
            case 66:
                //log ("Switching back to normal keypad.");
                applicationKeypad = false
                syncScrollArea ()
            case 69:
                // DECLRMM: as xterm, the left and right margins go back to the screen edges.
                setMarginMode(false)
                buffer.marginLeft = 0
                buffer.marginRight = cols - 1
            case 9: // X10 Mouse
                mouseMode = .off
            case 1000: // vt200 mouse
                mouseMode = .off
            case 95: // DECNCSM
                noClearOnColumnChange = false
            case 1002: // button event mouse
                mouseMode = .off
            case 1003: // any event mouse
                mouseMode = .off
            case 1004: // send focusin/focusout events
                sendFocus = false
            case 1007: // alternate scroll mode (xterm's alternateScroll resource)
                alternateScrollMode = false
            case 1005: // utf8 ext mode mouse
                // Resets the coordinate encoding only: 1005/1006/1015/1016 select how mouse
                // events are encoded, independent of the tracking modes (9/1000-1003). xterm
                // keeps tracking enabled when an encoding is reset; turning mouseMode off here
                // broke clients (e.g. mosh re-asserts modes as "CSI ?1003l ?1003h ?1006l ?1006h"
                // on every resize, which left tracking permanently disabled).
                mouseProtocol = .x10
            case 1006: // sgr ext mode mouse
                mouseProtocol = .x10
            case 1015: // urxvt ext mode mouse
                mouseProtocol = .x10
            case 1016: // sgrPixel mode
                mouseProtocol = .x10
            case 25: // hide cursor
                hideCursor ()
            case 1048: // alt screen cursor
                cmdRestoreCursor (.empty, [])
            case 1034:
                // Terminal.app ignores this request, and keeps sending ESC+letter
                break
            case 1049: // alt screen buffer cursor
                fallthrough
            case 47: // normal screen buffer
                fallthrough
            case 1047: // normal screen buffer - clearing it first
                   // Ensure the selection manager has the correct buffer
                activateNormalBuffer(clearAlt: par == 1047 || par == 1049)
                if (par == 1049){
                    cmdRestoreCursor (.empty, [])
                }
                refresh (startRow: 0, endRow: rows - 1)
                syncScrollArea ()
                showCursor ()
                tdel?.bufferActivated(source: self)
                
            default:
                log ("Unhandled DEC Private Mode Reset (DECRST) with \(par)")
                break
            }
        }
    }

    //
    // CSI Pm h  Set Mode (SM).
    //     Ps = 2  -> Keyboard Action Mode (AM).
    //     Ps = 4  -> Insert Mode (IRM).
    //     Ps = 1 2  -> Send/receive (SRM).
    //     Ps = 2 0  -> Automatic Newline (LNM).
    // CSI ? Pm h
    //   DEC Private Mode Set (DECSET).
    //     Ps = 1  -> Application Cursor Keys (DECCKM).
    //     Ps = 2  -> Designate USASCII for character sets G0-G3
    //     (DECANM), and set VT100 mode.
    //     Ps = 3  -> 132 Column Mode (DECCOLM).
    //     Ps = 4  -> Smooth (Slow) Scroll (DECSCLM).
    //     Ps = 5  -> Reverse Video (DECSCNM).
    //     Ps = 6  -> Origin Mode (DECOM).
    //     Ps = 7  -> Wraparound Mode (DECAWM).
    //     Ps = 8  -> Auto-repeat Keys (DECARM).
    //     Ps = 9  -> Send Mouse X & Y on button press.  See the sec-
    //     tion Mouse Tracking.
    //     Ps = 1 0  -> Show toolbar (rxvt).
    //     Ps = 1 2  -> Start Blinking Cursor (att610).
    //     Ps = 1 8  -> Print form feed (DECPFF).
    //     Ps = 1 9  -> Set print extent to full screen (DECPEX).
    //     Ps = 2 5  -> Show Cursor (DECTCEM).
    //     Ps = 3 0  -> Show scrollbar (rxvt).
    //     Ps = 3 5  -> Enable font-shifting functions (rxvt).
    //     Ps = 3 8  -> Enter Tektronix Mode (DECTEK).
    //     Ps = 4 0  -> Allow 80 -> 132 Mode.
    //     Ps = 4 1  -> more(1) fix (see curses resource).
    //     Ps = 4 2  -> Enable Nation Replacement Character sets (DECN-
    //     RCM).
    //     Ps = 4 4  -> Turn On Margin Bell.
    //     Ps = 4 5  -> Reverse-wraparound Mode.
    //     Ps = 4 6  -> Start Logging.  This is normally disabled by a
    //     compile-time option.
    //     Ps = 4 7  -> Use Alternate Screen Buffer.  (This may be dis-
    //     abled by the titeInhibit resource).
    //     Ps = 6 6  -> Application keypad (DECNKM).
    //     Ps = 6 7  -> Backarrow key sends backspace (DECBKM).
    //     Ps = 1 0 0 0  -> Send Mouse X & Y on button press and
    //     release.  See the section Mouse Tracking.
    //     Ps = 1 0 0 1  -> Use Hilite Mouse Tracking.
    //     Ps = 1 0 0 2  -> Use Cell Motion Mouse Tracking.
    //     Ps = 1 0 0 3  -> Use All Motion Mouse Tracking.
    //     Ps = 1 0 0 4  -> Send FocusIn/FocusOut events.
    //     Ps = 1 0 0 5  -> Enable Extended Mouse Mode.
    //     Ps = 1 0 0 7  -> Enable Alternate Scroll Mode, xterm.  This
    //     corresponds to the alternateScroll resource.
    //     Ps = 1 0 1 0  -> Scroll to bottom on tty output (rxvt).
    //     Ps = 1 0 1 1  -> Scroll to bottom on key press (rxvt).
    //     Ps = 1 0 3 4  -> Interpret "meta" key, sets eighth bit.
    //     (enables the eightBitInput resource).
    //     Ps = 1 0 3 5  -> Enable special modifiers for Alt and Num-
    //     Lock keys.  (This enables the numLock resource).
    //     Ps = 1 0 3 6  -> Send ESC   when Meta modifies a key.  (This
    //     enables the metaSendsEscape resource).
    //     Ps = 1 0 3 7  -> Send DEL from the editing-keypad Delete
    //     key.
    //     Ps = 1 0 3 9  -> Send ESC  when Alt modifies a key.  (This
    //     enables the altSendsEscape resource).
    //     Ps = 1 0 4 0  -> Keep selection even if not highlighted.
    //     (This enables the keepSelection resource).
    //     Ps = 1 0 4 1  -> Use the CLIPBOARD selection.  (This enables
    //     the selectToClipboard resource).
    //     Ps = 1 0 4 2  -> Enable Urgency window manager hint when
    //     Control-G is received.  (This enables the bellIsUrgent
    //     resource).
    //     Ps = 1 0 4 3  -> Enable raising of the window when Control-G
    //     is received.  (enables the popOnBell resource).
    //     Ps = 1 0 4 7  -> Use Alternate Screen Buffer.  (This may be
    //     disabled by the titeInhibit resource).
    //     Ps = 1 0 4 8  -> Save cursor as in DECSC.  (This may be dis-
    //     abled by the titeInhibit resource).
    //     Ps = 1 0 4 9  -> Save cursor as in DECSC and use Alternate
    //     Screen Buffer, clearing it first.  (This may be disabled by
    //     the titeInhibit resource).  This combines the effects of the 1
    //     0 4 7  and 1 0 4 8  modes.  Use this with terminfo-based
    //     applications rather than the 4 7  mode.
    //     Ps = 1 0 5 0  -> Set terminfo/termcap function-key mode.
    //     Ps = 1 0 5 1  -> Set Sun function-key mode.
    //     Ps = 1 0 5 2  -> Set HP function-key mode.
    //     Ps = 1 0 5 3  -> Set SCO function-key mode.
    //     Ps = 1 0 6 0  -> Set legacy keyboard emulation (X11R6).
    //     Ps = 1 0 6 1  -> Set VT220 keyboard emulation.
    //     Ps = 2 0 0 4  -> Set bracketed paste mode.
    // Modes:
    //   http: *vt100.net/docs/vt220-rm/chapter4.html
    //
    func cmdSetMode (_ pars: CsiParameters, _ collect: cstring)
    {
        if pars.count == 0 {
            return
        }

        if pars.count > 1 {
            for i in 0..<pars.count {
                setMode (pars [i], collect)
            }
            return
        }
        setMode (pars [0], collect)
    }

    func setMode (_ par: Int, _ collect: cstring)
    {
        if (collect == []) {
            switch par {
            case 2:
                // KAM mode - locks the keyboard. Only reported, see keyboardActionMode.
                keyboardActionMode = true
            case 4:
                // IRM Insert/Replace Mode
                // https://vt100.net/docs/vt510-rm/IRM.html
                setInsertMode(true)
            case 8:
                // BDSM implicit mode: the terminal performs BiDi reordering
                updateCurrentBidiState(property: .supportMode) { $0.supportMode = .implicit }
            case 12:
                // SRM—Local Echo: Send/Receive Mode
                sendReceiveMode = true
            case 20:
                // Automatic New Line (LNM)
                lineFeedMode = true
                break;
            default:
                log ("Unhandled verbatim setMode with \(par) and \(collect)")
                break
            }
        } else if collect == [UInt8 (ascii: "?")] {
            if applyDECPrivateMode(par, value: true) {
                return
            }
            switch par {
            case 1:
                applicationCursor = true
            case 2:
                setgCharset (0, charset: CharSets.defaultCharset)
                setgCharset (1, charset: CharSets.defaultCharset)
                setgCharset (2, charset: CharSets.defaultCharset)
                setgCharset (3, charset: CharSets.defaultCharset)
                // set VT100 mode here
                
            case 3: // DECCOLM - go to 132 col mode
                changeColumnMode(columns: 132)
            case 4: // Smooth scroll mode
                smoothScroll = true
                break
            case 5:
                setReverseColors(true)
            case 6:
                // DECOM Set
                originMode = true
            case 12:
                cursorBlink = true
                break;
            case 40:
                allow80To132 = true
            case 66:
                //log ("Serial port requested application keypad.")
                applicationKeypad = true
                syncScrollArea ()
            case 9:
                // X10 Mouse
                mouseMode = .x10
            case 45: // Xterm Reverse Wrap-around, which also needs DECAWM to work
                reverseWraparound = true
            case 1045: // Xterm Extended Reverse Wrap-around
                reverseWraparoundExtended = true
            case 69:
                // Enable left and right margin mode (DECLRMM), a VT420 feature.
                if conformance == .vt400 || conformance == .vt500 {
                    setMarginMode(true)
                }
            case 95: // DECNCSM
                noClearOnColumnChange = true
            case 1000:
                // SET_VT200_HIGHLIGHT_MOUSE
                mouseMode = .vt200
            case 1002:
                // SET_BTN_EVENT_MOUSE
                mouseMode = .buttonEventTracking

            case 1003:
                // SET_ANY_EVENT_MOUSE
                mouseMode = .anyEvent

            case 1004: // send focusin/focusout events
                   // focusin: ^[[I
                   // focusout: ^[[O
                sendFocus = true
                // Report the current state right away (xterm behavior), so
                // the application does not assume it is unfocused until the
                // first real focus change.
                sendFocusReport()
            case 1007: // alternate scroll mode (xterm's alternateScroll resource)
                alternateScrollMode = true
            case 1005:
                // utf8 ext mode mouse
                mouseProtocol = .utf8
                break;
            case 1006: // sgr ext mode mouse
                mouseProtocol = .sgr
            case 1015: // urxvt ext mode mouse
                mouseProtocol = .urxvt
            case 1016: // sgrPixel mode
                mouseProtocol = .sgrPixel
            case 25: // show cursor
                showCursor()
            case 63:
                // DECRLM - Cursor Right to Left Mode, not supported
                break
            case 1034:
                // Terminal.app ignores this request, and keeps sending ESC+letter
                // Given our UTF8 world, I do not think this is a worth encoding
                break
            case 1048: // alt screen cursor
                cmdSaveCursor (.empty, [])
            case 1049: // alt screen buffer cursor
                cmdSaveCursor (.empty, [])
                // FALL-THROUGH
                fallthrough
            case 47: // alt screen buffer
                fallthrough
            case 1047: // alt screen buffer
                activateAltBuffer (fillAttr: nil, clearAltPointerShapes: par == 1049)
                refresh (startRow: 0, endRow: rows - 1)
                syncScrollArea ()
                showCursor ()
                tdel?.bufferActivated(source: self)
                
            default:
                log ("Unhandled DEC Private Mode Set (DECSET) with \(par)")
                break;
            }
        } else {
            log ("Unhandled setMode (SM) with \(par) and \(collect)")
        }
        
    }


    //
    // CSI Ps g  Tab Clear (TBC).
    //     Ps = 0  -> Clear Current Column (default).
    //     Ps = 3  -> Clear All.
    // Potentially:
    //   Ps = 2  -> Clear Stops on Line.
    //   http://vt100.net/annarbor/aaa-ug/section6.html
    //
    func cmdTabClear (_ pars: CsiParameters, _ collect: cstring)
    {
        let p = pars.count == 0 ? 0 : pars [0]
        if p == 0 {
            buffer.tabClear(pos: buffer.x)
        } else if (p == 3) {
            buffer.clearTabStops ()
        }
    }


    //
    // CSI Ps ; Ps f
    //   Horizontal and Vertical Position [row;column] (default =
    //   [1,1]) (HVP).
    //
    func cmdHVPosition (_ pars: CsiParameters, _ collect: cstring)
    {
        cursorStartsNewGrapheme = true
        var p = 1
        var q = 1
        if pars.count > 0 {
            p = max (pars [0], 1)
            if (pars.count > 1){
                q = max (pars [1], 1)
            }
        }
        
        buffer.y = min (p - 1 + (originMode ? buffer.scrollTop : 0), rows - 1)
        buffer.x = min (q - 1 + (originMode && marginMode ? buffer.marginLeft : 0), cols - 1)
    }

    //
    // CSI Pm e  Vertical Position Relative (VPR)
    //   [rows] (default = [row+1,column])
    // reuse CSI Ps B ?
    //
    func cmdVPositionRelative (_ pars: CsiParameters, _ collect: cstring)
    {
        cursorStartsNewGrapheme = true
        let p = max (pars.count == 0 ? 1 : pars [0], 1)
        let newY = buffer.y + p

        // Setting y also cancels a pending wrap.
        if newY >= rows {
            buffer.y = rows - 1
        } else {
            buffer.y = newY
        }
    }


    //
    // CSI Pm d  Vertical Position Absolute (VPA)
    //   [row] (default = [1,column])
    //
    func cmdLinePosAbsolute (_ pars: CsiParameters, _ collect: cstring)
    {
        cursorStartsNewGrapheme = true
        let p = max (pars.count == 0 ? 1 : pars [0], 1)

        // As xterm, in origin mode the row is relative to the top margin, and
        // stops at the bottom margin.
        if originMode {
            buffer.y = min (buffer.scrollTop + p - 1, buffer.scrollBottom)
        } else {
            buffer.y = min (p - 1, rows - 1)
        }
    }

    //
    // CSI Ps c  Send Device Attributes (Primary DA).
    //     Ps = 0  or omitted -> request attributes from terminal.  The
    //     response depends on the decTerminalID resource setting.
    //     -> CSI ? 1 ; 2 c  (``VT100 with Advanced Video Option'')
    //     -> CSI ? 1 ; 0 c  (``VT101 with No Options'')
    //     -> CSI ? 6 c  (``VT102'')
    //     -> CSI ? 6 0 ; 1 ; 2 ; 6 ; 8 ; 9 ; 1 5 ; c  (``VT220'')
    //   The VT100-style response parameters do not mean anything by
    //   themselves.  VT220 parameters do, telling the host what fea-
    //   tures the terminal supports:
    //     Ps = 1  -> 132-columns.
    //     Ps = 2  -> Printer.
    //     Ps = 4  -> Sixel graphics
    //     Ps = 6  -> Selective erase.
    //     Ps = 8  -> User-defined keys.
    //     Ps = 9  -> National replacement character sets.
    //     Ps = 1 5  -> Technical characters.
    //     Ps = 2 2  -> ANSI color, e.g., VT525.
    //     Ps = 2 9  -> ANSI text locator (i.e., DEC Locator mode).
    // CSI > Ps c
    //   Send Device Attributes (Secondary DA).
    //     Ps = 0  or omitted -> request the terminal's identification
    //     code.  The response depends on the decTerminalID resource set-
    //     ting.  It should apply only to VT220 and up, but xterm extends
    //     this to VT100.
    //     -> CSI  > Pp ; Pv ; Pc c
    //   where Pp denotes the terminal type
    //     Pp = 0  -> ``VT100''.
    //     Pp = 1  -> ``VT220''.
    //   and Pv is the firmware version (for xterm, this was originally
    //   the XFree86 patch number, starting with 95).  In a DEC termi-
    //   nal, Pc indicates the ROM cartridge registration number and is
    //   always zero.
    // More information:
    //   xterm/charproc.c - line 2012, for more information.
    //   vim responds with ^[[?0c or ^[[?1c after the terminal's response (?)
    //
    func cmdSendDeviceAttributes (_ pars: CsiParameters, _ collect: cstring)
    {
        if pars.count > 0 && pars [0] > 0 {
            let safe = String(decoding: collect.prefix { $0 != 0 }, as: UTF8.self)
            log ("SendDeviceAttributes got \(pars) and \(safe)")
            return
        }

        if collect == [UInt8 (ascii: ">")] || collect == [UInt8 (ascii: ">"), UInt8 (ascii: "0")] {
            // DA2 Secondary Device Attributes
            if pars.count == 0 || pars [0] == 0 {
                let vt525 = 65 // we identified as a vt525
                let kbd = 1 // PC-style keyboard
                sendResponse(cc.CSI, ">\(vt525);20;\(kbd)c")
                return
            }
            log ("Got a CSI > c with an unknown set of argument")
            return
        }
        
        // We should use a terminal emulation level, and not rely on the TERM name
        // for now, "xterm" as a part of the name surfaces all the capabilities.
        let name = options.termName
        if collect == [] {
            let termVt525 = 65
            let sixel = options.enableSixelReported ? ";4" : ""
            let cols132 = 1
            let printer = 2
            let decsera = 6
            let terminalStateInterrogation = 17
            let horizontalScrolling = 21
            let ansiColor = 22
            let rectangularEditing = 28
            
            // Send Device Attributes (Primary DA).1
            if name.hasPrefix("xterm") {
                sendResponse (cc.CSI, "?\(termVt525)\(sixel);\(cols132);\(printer);\(decsera);\(horizontalScrolling);\(ansiColor);\(terminalStateInterrogation);\(rectangularEditing)c")
            } else if name.hasPrefix("screen") || name.hasPrefix ("rxvt-unicode") {
                sendResponse (cc.CSI, "?\(cols132);\(printer)c")
            } else if name.hasPrefix ("linux") {
                sendResponse (cc.CSI, "?\(decsera)c")
            }
        } else if collect.count == 1 && collect [0] == UInt8 (ascii: ">") {
            // xterm and urxvt
            // seem to spit this
            // out around ~370 times (?).
            if name.hasPrefix ("xterm") {
                sendResponse (cc.CSI, ">0;276;0c")
            } else if name.hasPrefix ("rxvt-unicode") {
                sendResponse (cc.CSI, ">85;95;0c")
            } else if name.hasPrefix ("linux") {
                // not supported by linux console.
                // linux console echoes parameters.
                sendResponse ("\(pars[0])c")
            } else if name.hasPrefix ("screen") {
                sendResponse (cc.CSI, ">83;40003;0c")
            }
        }
    }


    //
    // CSI Ps b  Repeat the preceding graphic character Ps times (REP).
    //
    func cmdRepeatPrecedingCharacter (_ pars: CsiParameters, _ collect: cstring)
    {
        // Maximum repeat, to avoid a denial of service
        let maxRepeat = cols*rows*2
        let p = min (maxRepeat, max (pars.count == 0 ? 1 : pars [0], 1))
        let line = buffer.lines [buffer.yBase + buffer.y]
        // With a pending wrap, the cell under the cursor is the last one
        // written. A wide glyph repeats from its lead cell.
        var column = buffer.pendingWrap ? buffer.x : buffer.x - 1
        while column > 0 && line.packedWidth(at: column) == 0 {
            column -= 1
        }
        let cell = column >= 0 ? line.packedCell(at: column) : PackedCell()
        // As xterm: only a character with a width repeats.
        if column >= 0 && line.packedWidth(at: column) == 0 {
            return
        }
        
        for _ in 0..<p {
            buffer.insertCharacter(cell)
        }
    }

    //
    //CSI Pm a  Character Position Relative
    //  [columns] (default = [row,col+1]) (HPR)
    //reuse CSI Ps C ?
    //
    func cmdHPositionRelative (_ pars: CsiParameters, _ collect: cstring)
    {
        cursorStartsNewGrapheme = true
        let p = max (pars.count == 0 ? 1 : pars [0], 1)
        
        buffer.x = min (buffer.x + p, cols - 1)
    }

    //
    // CSI Pm `  Character Position Absolute
    //   [column] (default = [row,1]) (HPA).
    //
    func cmdCharPosAbsolute (_ pars: CsiParameters, _ collect: cstring)
    {
        cursorStartsNewGrapheme = true
        let p = max (pars.count == 0 ? 1 : pars [0], 1)

        // As xterm, in origin mode the column is relative to the left margin,
        // and stops at the right margin.
        let left = usingMargins () ? buffer.marginLeft : 0
        let right = usingMargins () ? buffer.marginRight : cols - 1
        buffer.x = min (left + p - 1, right)
    }

    //
    //CSI Ps Z  Cursor Backward Tabulation Ps tab stops (default = 1) (CBT).
    //
    func cmdCursorBackwardTab (_ pars: CsiParameters, _ collect: cstring)
    {
        cursorStartsNewGrapheme = true
        let p = min (buffer.cols, max (pars.count == 0 ? 1 : pars [0], 1))

        for _ in 0..<p {
            buffer.x = buffer.previousTabStop ()
        }
    }

    //
    // CSI Ps X
    // Erase Ps Character(s) (default = 1) (ECH).
    //
    func cmdEraseChars (_ pars: CsiParameters, _ collect: cstring)
    {
        let p = max (pars.count == 0 ? 1 : pars [0], 1)
        // As xterm (ClearRight) and Ghostty.
        buffer.pendingWrap = false
        buffer.resetScreenEdgeWrapAfterCursorRow()

        // ECH keeps protected cells only for ISO protection.
        if characterProtectionMode == .iso {
            eraseUnprotectedInBufferLine (y: buffer.y, start: buffer.x, end: buffer.x + min (p, cols))
            return
        }

        let line = buffer.lines[buffer.y + buffer.yBase]
        buffer.clearTextOverwrittenImagesFromLine(line)
        line.repairWideSeam(at: buffer.x)
        line.repairWideSeam(at: buffer.x + p)
        line.replacePackedCells(
            start: buffer.x,
            end: buffer.x + p,
            fill: currentEraseBlankCell)
    }

    func csiT (_ pars: CsiParameters, _ collect: cstring)
    {
        if collect.count == 0 {
            cmdScrollDown(pars)
        } else if collect == [UInt8 (ascii: ">")] {
            cmdXtermTitleModeReset(pars)
        }
    }
    //
    // CSI Ps T  Scroll down Ps lines (default = 1) (SD).
    //
    func cmdScrollDown (_ pars: CsiParameters)
    {
        let p = min (max (pars.count == 0 ? 1 : pars [0], 1), rows)
        let defaultBlank = PackedCell()

        if marginMode {
            let row = buffer.scrollTop + buffer.yBase

            let columnCount = buffer.marginRight-buffer.marginLeft+1
            let rowCount = buffer.scrollBottom-buffer.scrollTop
            for i in 0...rowCount {
                repairWideCellsForColumnRestrictedShift(row: row + i)
            }
            for _ in 0..<p {
                for i in (0..<rowCount).reversed() {
                    let src = buffer.lines [row+i]
                    let dst = buffer.lines [row+i+1]

                    dst.copyFrom(src, srcCol: buffer.marginLeft, dstCol: buffer.marginLeft, len: columnCount)
                }
                let last = buffer.lines [row]
                last.fill(with: defaultBlank,
                          atCol: buffer.marginLeft, len: columnCount)
            }

            selectionsInvalidateForColumnRestrictedScroll (top: row, bottom: row + rowCount, left: buffer.marginLeft, right: buffer.marginRight)
        } else {
            for _ in 0..<p {
                buffer.lines.splice (start: buffer.yBase + buffer.scrollBottom, deleteCount: 1,
                                     items: [], change: { line in updateRange (line)})
                buffer.lines.splice (start: buffer.yBase + buffer.scrollTop, deleteCount: 0,
                                     items: [buffer.getBlankLine(packedBlank: defaultBlank)],
                                     change: { line in updateRange (line) })
            }

            let top = buffer.yBase + buffer.scrollTop
            let bottom = buffer.yBase + buffer.scrollBottom
            selectionsAdjustForInPlaceScroll (top: top, bottom: bottom, lines: -p)
        }
        if hasKittyPlacements {
            scrollKittyPlacementsInMargins(
                top: buffer.yBase + buffer.scrollTop,
                bottom: buffer.yBase + buffer.scrollBottom,
                left: marginMode ? buffer.marginLeft : 0,
                right: marginMode ? buffer.marginRight : cols - 1,
                delta: p)
        }
        hardenBidiScrollBoundaries(insertedAtTop: true, count: p)
        // this.maxRange();
        refreshScrolledRegion(top: buffer.scrollTop, bottom: buffer.scrollBottom, canBlit: false)
    }

    //
    // CSI Ps S  Scroll up Ps lines (default = 1) (SU).
    //
    func cmdScrollUp (_ pars: CsiParameters, _ collect: cstring)
    {
        let p = min (rows*2, max (pars.count == 0 ? 1 : pars [0], 1))
        let defaultBlank = PackedCell()

        // Like xterm, lines that SU scrolls off the top of the normal screen
        // go to scrollback, exactly as a linefeed at the bottom margin would.
        // tmux scrolls a burst of output with one CSI n S (with DECLRMM on but
        // full-width margins), so dropping these lines left gaps in the
        // scrollback of an attached client.
        let fullWidth = !marginMode || (buffer.marginLeft == 0 && buffer.marginRight == cols - 1)
        if fullWidth && buffer.hasScrollback && buffer.scrollTop == 0 {
            // xterm limits the count to the height of the scroll region
            // (xtermScroll in util.c). Without this limit, a large SU, which
            // some programs send to clear the screen, would also push blank
            // lines into scrollback.
            let count = min (p, buffer.scrollBottom - buffer.scrollTop + 1)
            for _ in 0..<count {
                scroll(isWrapped: false)
            }
            return
        }

        if marginMode {
            let row = buffer.scrollTop + buffer.yBase

            let columnCount = buffer.marginRight-buffer.marginLeft+1
            let rowCount = buffer.scrollBottom-buffer.scrollTop
            for i in 0...rowCount {
                repairWideCellsForColumnRestrictedShift(row: row + i)
            }
            for _ in 0..<p {
                for i in 0..<(rowCount) {
                    let src = buffer.lines [row+i+1]
                    let dst = buffer.lines [row+i]
                    
                    dst.copyFrom(src, srcCol: buffer.marginLeft, dstCol: buffer.marginLeft, len: columnCount)
                }
                let last = buffer.lines [row+rowCount]
                last.fill(with: defaultBlank,
                          atCol: buffer.marginLeft, len: columnCount)
            }

            selectionsInvalidateForColumnRestrictedScroll (top: row, bottom: row + rowCount, left: buffer.marginLeft, right: buffer.marginRight)
        } else {
            for _ in 0..<p {
                buffer.lines.splice (start: buffer.yBase + buffer.scrollTop, deleteCount: 1,
                                     items: [], change: { line in updateRange (line)})
                buffer.lines.splice (start: buffer.yBase + buffer.scrollBottom, deleteCount: 0,
                                     items: [buffer.getBlankLine(packedBlank: defaultBlank)],
                                     change: { line in updateRange (line) })
            }

            let top = buffer.yBase + buffer.scrollTop
            let bottom = buffer.yBase + buffer.scrollBottom
            selectionsAdjustForInPlaceScroll (top: top, bottom: bottom, lines: p)
        }
        if hasKittyPlacements {
            scrollKittyPlacementsInMargins(
                top: buffer.yBase + buffer.scrollTop,
                bottom: buffer.yBase + buffer.scrollBottom,
                left: marginMode ? buffer.marginLeft : 0,
                right: marginMode ? buffer.marginRight : cols - 1,
                delta: -p)
        }
        hardenBidiScrollBoundaries(insertedAtTop: false, count: p)
        // this.maxRange();
        refreshScrolledRegion(top: buffer.scrollTop, bottom: buffer.scrollBottom, canBlit: false)
    }

    private func hardenBidiScrollBoundaries(insertedAtTop: Bool, count: Int) {
        let top = buffer.yBase + buffer.scrollTop
        let bottom = buffer.yBase + buffer.scrollBottom
        guard top >= 0, top < buffer.lines.count else {
            return
        }
        buffer.lines[top].isWrapped = false
        let regionHeight = bottom - top + 1
        if insertedAtTop, count < regionHeight {
            let firstMovedRow = top + count
            if firstMovedRow < buffer.lines.count {
                buffer.lines[firstMovedRow].isWrapped = false
            }
        }
        if bottom + 1 < buffer.lines.count {
            buffer.lines[bottom + 1].isWrapped = false
        }
    }

    /// Line insertion and deletion preserve the state stored with moved rows,
    /// but they change which rows are adjacent. Break each new seam so a moved
    /// continuation row cannot attach to a blank or unrelated row.
    private func hardenBidiLineShiftBoundaries(firstChangedRow: Int,
                                                firstMovedRow: Int?,
                                                lastChangedRow: Int) {
        if firstChangedRow >= 0, firstChangedRow < buffer.lines.count {
            buffer.lines[firstChangedRow].isWrapped = false
        }
        if let firstMovedRow,
           firstMovedRow >= 0, firstMovedRow < buffer.lines.count {
            buffer.lines[firstMovedRow].isWrapped = false
        }
        if lastChangedRow + 1 < buffer.lines.count {
            buffer.lines[lastChangedRow + 1].isWrapped = false
        }
    }

    //
    // CSI Ps P
    // Delete Ps Character(s) (default = 1) (DCH).
    //
    func cmdDeleteChars (_ pars: CsiParameters, _ collect: cstring)
    {
        let buffer = self.buffer
        var p = max (pars.count == 0 ? 1 : pars [0], 1)
        // As xterm (DeleteChar) and Ghostty.
        buffer.pendingWrap = false
        
        if marginMode {
            if buffer.x < buffer.marginLeft || buffer.x > buffer.marginRight {
                return
            }
            if buffer.x + p > buffer.marginRight {
                p = buffer.marginRight - buffer.x + 1
            }
        }
        buffer.resetScreenEdgeWrapAfterCursorRow()
        buffer.lines[buffer.y + buffer.yBase].deletePackedCells(
            pos: buffer.x, n: p,
            rightMargin: marginMode ? buffer.marginRight : cols - 1,
            fill: currentEraseBlankCell)
        
        updateRange (buffer.y)
    }

    //
    // CSI Ps M
    // Delete Ps Line(s) (default = 1) (DL).
    //
    func cmdDeleteLines (_ pars: CsiParameters, _ collect: cstring)
    {
        restrictCursor()
        let buffer = self.buffer
        // No point deleting more lines than the available rows, prevents
        // a denial of service caused by very large numbers passed here
        let p = min (buffer.rows+1, max (pars.count == 0 ? 1 : pars [0], 1))
        let row = buffer.y + buffer.yBase
        var j = rows - 1 - buffer.scrollBottom
        j = rows - 1 + buffer.yBase - j
        let eraseBlank = currentEraseBlankCell
        
        if marginMode {
            // The non-margin branch below only acts when the cursor is inside
            // the vertical scroll region; this branch has to agree with it.
            if buffer.x >= buffer.marginLeft && buffer.x <= buffer.marginRight,
               buffer.y >= buffer.scrollTop, buffer.y <= buffer.scrollBottom {
                let columnCount = buffer.marginRight-buffer.marginLeft+1
                // Rows between the cursor and the bottom of the scroll region;
                // see the matching comment in cmdInsertLines.
                let rowCount = buffer.scrollBottom-buffer.y
                for i in 0...rowCount {
                    repairWideCellsForColumnRestrictedShift(row: row + i)
                }
                for _ in 0..<p {
                    for i in 0..<(rowCount) {
                        let src = buffer.lines [row+i+1]
                        let dst = buffer.lines [row+i]
                        
                        dst.copyFrom(src, srcCol: buffer.marginLeft, dstCol: buffer.marginLeft, len: columnCount)
                    }
                    
                    let last = buffer.lines [row+rowCount]
                    last.fill(with: eraseBlank,
                              atCol: buffer.marginLeft, len: columnCount)
                }

                selectionsInvalidateForColumnRestrictedScroll (top: row, bottom: row + rowCount, left: buffer.marginLeft, right: buffer.marginRight)
            }
        } else {
            if buffer.y >= buffer.scrollTop && buffer.y <= buffer.scrollBottom {
                for _ in 0..<p {
                    // test: echo -e '\e[44m\e[1M\e[0m'
                    // blankLine(true) - xterm/linux behavior
                    buffer.lines.splice (start: row, deleteCount: 1, items: [], change: { line in updateRange (line)})
                    buffer.lines.splice (start: j, deleteCount: 0,
                                         items: [buffer.getBlankLine(packedBlank: eraseBlank)],
                                         change: { line in updateRange (line)})
                }

                // Rows below the cursor moved up in place.
                selectionsAdjustForInPlaceScroll (top: row, bottom: j, lines: p)
                hardenBidiLineShiftBoundaries(firstChangedRow: row,
                                               firstMovedRow: nil,
                                               lastChangedRow: j)
            }
        }
        
        // this.maxRange();
        updateRange (startLine: buffer.y, endLine: buffer.scrollBottom)
        // A restricted region leaves stale pixels / a bottom-edge ghost outside
        // [y, scrollBottom] on the CG renderer (as in scroll()); the range above
        // already covers full-screen, so widen to the whole viewport only when the
        // region is restricted.
        refreshScrolledRegion(top: buffer.scrollTop, bottom: buffer.scrollBottom, canBlit: true)
    }

    //
    // CSI Ps ' ~
    // Delete Ps Column(s) (default = 1) (DECDC), VT420 and up.
    //
    // @vt: #Y CSI DECDC "Delete Columns"  "CSI Ps ' ~"  "Delete `Ps` columns at cursor position."
    // DECDC deletes `Ps` times columns at the cursor position for all lines with the scroll margins,
    // moving content to the left. Blank columns are added at the right margin.
    // DECDC has no effect outside the scrolling margins.

    func cmdDeleteColumns (_ pars: CsiParameters, _ collect: cstring)
    {
        let p = max (pars.count == 0 ? 1 : pars [0], 1)
        columnScroll (count: p, toLeft: true, at: buffer.x)
    }


    //
    // Helper method to reset cells in a terminal row.
    // The cell gets replaced with the eraseChar of the terminal and the isWrapped property is set to false.
    // @param y row index
    //
    func resetBufferLine (y: Int, bidiState: BidiPresentationState? = nil)
    {
        eraseInBufferLine (y: y, start: 0, end: cols, clearWrap: true, clearRenderMode: true)
        if let bidiState {
            buffer.lines[buffer.yBase + y].bidiState = bidiState
        }
        updateRange(y)
    }

    /**
     * Sends the provided text to the connected backend
     */
    public func sendResponse (text: String)
    {
        tdel?.send (source: self, data: ([UInt8] (text.utf8))[...])
    }

    public func sendResponse(_ text: String) { sendResponse(text: text) }
    public func sendResponse(_ bytes: [UInt8]) { tdel?.send(source: self, data: bytes[...]) }
    public func sendResponse(_ prefix: [UInt8], _ text: String) {
        var response = prefix
        response.append(contentsOf: text.utf8)
        tdel?.send(source: self, data: response[...])
    }
    public func sendResponse(_ prefix: [UInt8], _ bytes: [UInt8]) {
        var response = prefix
        response.append(contentsOf: bytes)
        tdel?.send(source: self, data: response[...])
    }
    public func sendResponse(_ prefix: [UInt8], _ text: String, _ suffix: [UInt8]) {
        var response = prefix
        response.append(contentsOf: text.utf8)
        response.append(contentsOf: suffix)
        tdel?.send(source: self, data: response[...])
    }
    
    /**
     * Sends the provided text to the connected backend, takes a variable list of arguments
     * that could be either [UInt8], Strings, or a single UInt8 value.
     */
#if !SWIFTTERM_EMBEDDED
    public func sendResponse (_ items: Any ...)
    {
        var buffer: [UInt8] = []
        
        for item in items {
            if let arr = item as? [UInt8] {
                buffer.append(contentsOf: arr)
            } else if let str = item as? String {
                buffer.append (contentsOf: [UInt8] (str.utf8))
            } else if let c = item as? UInt8 {
                buffer.append (c)
            } else {
                log ("Do not know how to handle type \(item)")
            }
        }
        tdel?.send (source: self, data: buffer[...])
    }
#endif
    
#if DEBUG
    public var silentLog = false
#else
    public var silentLog = true
#endif
    
    // The message is an autoclosure: `silentLog` is true in release builds, and
    // an eagerly built argument makes every caller pay for the interpolation it
    // then throws away. The parser error handler runs on the parse thread and
    // reflects over its state on each malformed sequence, which measured at
    // ~10% of parse time before this became lazy.
    func error (_ text: @autoclosure () -> String)
    {
        if !silentLog {
            print("Error: \(text())")
        }
    }

    func log (_ text: @autoclosure () -> String)
    {
        if !silentLog {
            print("Info: \(text())")
        }
    }
    
    /**
     * Processes the provided byte-array coming from the host, interprets them and
     * updates the screen state accordingly. The caller synchronizes via
     * `terminalLock`.
     */
    public func feed (byteArray: [UInt8])
    {
        parse (buffer: byteArray[...])
    }
    
    /**
     * Processes the provided byte-array coming from the host, interprets them and
     * updates the screen state accordingly. The caller synchronizes via
     * `terminalLock`.
     */
    public func feed (text: String)
    {
        parse (buffer: ([UInt8] (text.utf8))[...])
    }

    /**
     * Processes the provided byte-array coming from the host, interprets them and
     * updates the screen state accordingly. The caller synchronizes via
     * `terminalLock`.
     */
    public func feed (buffer: ArraySlice<UInt8>)
    {
        parse (buffer: buffer)
    }

    /// Processes one borrowed parser batch synchronously.
    func feedBorrowed(_ bytes: Span<UInt8>)
    {
        parseBorrowed(bytes)
    }

    /**
     * Processes the provided byte-array coming from the host, interprets them and
     * updates the screen state accordingly. The caller synchronizes via
     * `terminalLock`.
     */
    public func parse (buffer: ArraySlice<UInt8>)
    {
        if parseDepth == 0, styleReclamationRetryBytes > 0 {
            styleReclamationRetryBytes = max(0, styleReclamationRetryBytes - buffer.count)
        }
        parseDepth += 1
        defer {
            parseDepth -= 1
            if parseDepth == 0 {
                deliverPendingScrollNotification()
                reconcileSynchronizedOutputWatchdog()
            }
            #if DEBUG
            assertCursorInvariant()
            #endif
        }
        parser.parse(data: buffer, self)
    }

    #if DEBUG
    /// The cursor column is always a valid column; a pending wrap is a flag,
    /// not a column past the line. Debug builds only.
    private func assertCursorInvariant() {
        for b in [normalBuffer, altBuffer] {
            if b.x < 0 || b.x >= b.cols || b.y < 0 || b.y >= b.rows {
                fatalError("cursor (\(b.x), \(b.y)) is outside \(b.cols)x\(b.rows)")
            }
        }
    }
    #endif

    /// Parses one borrowed batch and completes all parser effects before return.
    private func parseBorrowed(_ bytes: Span<UInt8>)
    {
        if parseDepth == 0, styleReclamationRetryBytes > 0 {
            styleReclamationRetryBytes = max(0, styleReclamationRetryBytes - bytes.count)
        }
        parseDepth += 1
        defer {
            parseDepth -= 1
            if parseDepth == 0 {
                deliverPendingScrollNotification()
                reconcileSynchronizedOutputWatchdog()
            }
            #if DEBUG
            assertCursorInvariant()
            #endif
        }
        parser.parseBorrowed(bytes, self)
    }

    /// Records a scroll and delivers it immediately when no parse operation is
    /// active. The immediate path preserves the behavior of direct `scroll()`
    /// calls.
    private func recordScrollNotification ()
    {
        hasPendingScrollNotification = true
        if parseDepth == 0 {
            deliverPendingScrollNotification()
        }
    }

    private func deliverPendingScrollNotification ()
    {
        guard hasPendingScrollNotification else { return }
        hasPendingScrollNotification = false
        scrollPositionChanged()
    }

    /// Reports a combined scroll event to an internal terminal owner.
    /// Plain terminals have no view owner and do not need this event.
    func scrollPositionChanged ()
    {
    }
     
    /**
     * Registers the given line as requiring to be updated by the front-end engine
     *
     * The front-end engine should call `getUpdateRange` to
     * determine which region in the screen needs to be redrawn.   This method adds the specified
     * line to the range of modified lines
     *
     * Scrolling tells if this was just issued as part of scrolling which we don't register for the
     * scroll-invariant update ranges.
     */
    final func updateRange (_ y: Int, scrolling: Bool = false)
    {        
        if !scrolling {
            let effectiveY = _buffer._yDisp + y
            if effectiveY >= 0 {
                if effectiveY < scrollInvariantRefreshStart {
                    scrollInvariantRefreshStart = effectiveY
                }
                if effectiveY > scrollInvariantRefreshEnd {
                    scrollInvariantRefreshEnd = effectiveY
                }
            }
        }
        
        if y >= 0 {
            if y < refreshStart {
                refreshStart = y
            }
            if y > refreshEnd {
                refreshEnd = y
            }
        }
    }

    // Called several times per printed line and per scroll; keep it inlined.
    @inline(__always)
    final func updateRange (borrowing buffer: borrowing Buffer, _ y: Int, scrolling: Bool = false)
    {
        if !scrolling {
            let effectiveY = buffer._yDisp + y
            if effectiveY >= 0 {
                if effectiveY < scrollInvariantRefreshStart {
                    scrollInvariantRefreshStart = effectiveY
                }
                if effectiveY > scrollInvariantRefreshEnd {
                    scrollInvariantRefreshEnd = effectiveY
                }
            }
        }

        if y >= 0 {
            if y < refreshStart {
                refreshStart = y
            }
            if y > refreshEnd {
                refreshEnd = y
            }
        }
    }

    final func updateRange (startLine: Int, endLine: Int, scrolling: Bool = false)
    {
        updateRange (startLine, scrolling: scrolling)
        updateRange (endLine, scrolling: scrolling)
    }

    // Called several times per printed line and per scroll; keep it inlined.
    @inline(__always)
    final func updateRange (borrowing buffer: borrowing Buffer, startLine: Int,
                      endLine: Int, scrolling: Bool = false)
    {
        updateRange(borrowing: buffer, startLine, scrolling: scrolling)
        updateRange(borrowing: buffer, endLine, scrolling: scrolling)
    }
    
    public func updateFullScreen ()
    {
        refreshStart = 0
        refreshEnd = rows
        
        scrollInvariantRefreshStart = buffer.yDisp
        scrollInvariantRefreshEnd = buffer.yDisp + rows
    }
    
    /// Copies one active palette entry. Callers must serialize access as for
    /// other terminal getters. This method can run in a delegate callback
    /// that already holds the terminal lock.
    public func paletteColor(index: Int) -> Color? {
        guard ansiColors.indices.contains(index) else { return nil }
        return ansiColors[index]
    }

    /// Copies render state under one terminal lock. Do not call this method
    /// while you hold `terminalLock`. The copy does not clear pending damage.
    public func makeRenderSnapshot(scope: RenderSnapshotScope) -> TerminalRenderSnapshot {
        terminalLock.withLock {
            let source = displayBuffer
            let foreground = foregroundColor
            let background = backgroundColor
            let cursorColor = self.cursorColor
            let palette = ansiColors
            var modes: [BufferLine.RenderLineMode] = []
            modes.reserveCapacity(rows)
            for y in 0..<rows {
                let index = source.yDisp + y
                guard index >= 0 && index < source.lines.count else {
                    modes.append(.single)
                    continue
                }
                modes.append(source.lines[index].renderMode)
            }
            let metadata = PortableRenderMetadata(
                cols: cols, rows: rows, alternate: isCurrentBufferAlternate,
                yDisp: source.yDisp, linesTop: source.linesTop,
                foreground: foreground, background: background,
                cursorColor: cursorColor, palette: palette,
                reverse: reverseColors, modes: modes)
            if portableRenderMetadata != metadata {
                updateFullScreen()
            }
            let style = options.cursorStyle
            let styleBlinks: Bool
            switch style {
            case .blinkBlock, .blinkBar, .blinkUnderline: styleBlinks = true
            case .steadyBlock, .steadyBar, .steadyUnderline: styleBlinks = false
            }
            let viewportCursorRow = source.yBase + source.y - source.yDisp
            let cursorIsOffscreen = viewportCursorRow < 0 || viewportCursorRow >= rows
            let cursor = RenderSnapshotCursor(
                x: max(0, min(cols, source.x)),
                y: max(0, min(rows - 1, viewportCursorRow)),
                hidden: cursorHidden || cursorIsOffscreen, style: style, blink: styleBlinks || cursorBlink)
            if portableRenderCursor != cursor {
                if let old = portableRenderCursor, old.y >= 0 && old.y < rows {
                    updateRange(old.y)
                }
                if cursor.y >= 0 && cursor.y < rows {
                    updateRange(cursor.y)
                }
            }
            portableRenderMetadata = metadata
            portableRenderCursor = cursor

            let range: RenderSnapshotRange?
            if scope == .full {
                range = RenderSnapshotRange(startY: 0, endY: rows - 1)
            } else if let pending = getUpdateRange(),
                      pending.endY >= 0, pending.startY < rows {
                range = RenderSnapshotRange(startY: max(0, pending.startY),
                                            endY: min(rows - 1, pending.endY))
            } else {
                range = nil
            }
            let dirtyKind: RenderSnapshotDirtyKind
            if let range {
                dirtyKind = range.startY == 0 && range.endY == rows - 1 ? .full : .partial
            } else {
                dirtyKind = .clean
            }
            let scrollRange = getScrollInvariantUpdateRange().map {
                // updateFullScreen uses a one-past-end sentinel in both
                // ranges. Keep absolute coordinates and normalize that case.
                let end = $0.startY == source.yDisp && $0.endY == source.yDisp + rows
                    ? $0.endY - 1 : $0.endY
                return RenderSnapshotRange(startY: $0.startY, endY: end)
            }
            if portableRenderCells.count != rows {
                portableRenderCells = Array(repeating: nil, count: rows)
            }
            var copiedRows: [RenderSnapshotRow] = []
            if let range {
                copiedRows.reserveCapacity(range.endY - range.startY + 1)
                for y in range.startY...range.endY {
                    let index = source.yDisp + y
                    let line = index >= 0 && index < source.lines.count ? source.lines[index] : nil
                    var cells: [RenderSnapshotCell]
                    if let line, let cached = portableRenderCells[y],
                       cached.identity === line.renderIdentity,
                       cached.generation == line.generation, cached.cells.count == cols {
                        cells = cached.cells
                    } else {
                        cells = []
                        cells.reserveCapacity(cols)
                        for x in 0..<cols {
                            guard let line, x < line.count else {
                                cells.append(RenderSnapshotCell(text: "", width: 1,
                                    widthState: .narrow, attribute: CharData.defaultAttr,
                                    isProtected: false, semanticContent: .none, payloadID: nil))
                                continue
                            }
                            let cell = line.packedView(at: x)
                            cells.append(RenderSnapshotCell(
                                text: cell.code == 0 || cell.width == 0 ? "" : cell.getText(),
                                width: cell.width, widthState: RenderSnapshotWidthState(cell.packed.widthState),
                                attribute: cell.attribute, isProtected: cell.isProtected,
                                semanticContent: cell.semanticContent,
                                payloadID: cell.packed.payloadCode == 0 ? nil : cell.packed.payloadCode))
                        }
                        if let line {
                            portableRenderCells[y] = PortableRenderCellCache(
                                identity: line.renderIdentity, generation: line.generation, cells: cells)
                        } else {
                            portableRenderCells[y] = nil
                        }
                    }
                    let next = index + 1
                    copiedRows.append(RenderSnapshotRow(y: y,
                        isWrapped: line?.isWrapped ?? false,
                        wrapsToNext: next >= 0 && next < source.lines.count && source.lines[next].isWrapped,
                        renderMode: modes[y], cells: cells))
                }
            }
            return TerminalRenderSnapshot(cols: cols, rows: rows,
                isAlternateScreen: isCurrentBufferAlternate, dirtyKind: dirtyKind,
                dirtyRange: range, scrollDirtyRange: scrollRange,
                foregroundColor: foreground, backgroundColor: background,
                cursorColor: cursorColor, palette: palette, reverseVideo: reverseColors,
                synchronizedOutputActive: synchronizedOutputActive,
                cursor: cursor, lines: copiedRows)
        }
    }

    /**
     * Returns the starting and ending lines that need to be redrawn, or nil
     * if no part of the screen needs to be updated.   Alternatively, you can
     * get a Set<Int> with the changed lines by calling `changedLines()`.
     *
     * UI toolkits should call `clearUpdateRange` to reset these changes
     * after they have used this information, so that new changes only reflect
     * the actual changes.
     */
    public func getUpdateRange () -> (startY: Int, endY: Int)?
    {
        // The print and scroll paths do not mark their rows. The tracker
        // finds them from the line generations and identities.
        var start = refreshStart
        var end = refreshEnd
        if let changed = lineChanges.changedScreenRows(buffer, rows: rows) {
            start = min(start, changed.startY)
            end = max(end, changed.endY)
        }
        if end == -1 && start == Int.max {
            return nil
        }
        return (start, end)
    }

    /**
     * Check for payload identifiers that are not in use and stop retaining their payload,
     * to avoid accumulating memory for images and URLs that are no longer visible or
     * available by scrolling. The terminal also runs this on its own as hyperlink payloads
     * accumulate, and when atom codes run out; released codes are handed out again.
     */
    public func garbageCollectPayload() {
        if payloads.count == 0 {
            return
        }
        
        // Mark all atoms used in both buffers: one bit for each 16-bit code, read from the
        // packed cells without unpacking them.
        var used = [UInt64](repeating: 0, count: 1 << 10)
        used.withUnsafeMutableBufferPointer { bits in
            if let activeHyperlink, case .resolved(let atom) = activeHyperlink {
                bits[Int(atom.code &>> 6)] |= 1 &<< UInt64(atom.code & 63)
            }
            for buffer in [normalBuffer, altBuffer] {
                for line in buffer.lines.getArray() {
                    line?.forEachPayloadCode { code in
                        bits[Int(code &>> 6)] |= 1 &<< UInt64(code & 63)
                    }
                }
            }
        }
        let released = payloads.release(unused: used)
        if !released.isEmpty {
            TinyAtom.release(codes: released)
        }
        payloads.collectAtCount = max(1024, payloads.count * 2)
    }
    
    /**
     * Returns the starting and ending lines that need to be redrawn, or nil
     * if no part of the screen needs to be updated.
     *
     * This is different from getUpdateRange() in that lines are from start of scroll back,
     * not what the terminal has visible right now.
     *
     * A row is in the range when its buffer row shows a different or changed
     * line. A scroll that adds a line to the scrollback does not change the
     * rows above the new line. A scroll in a scroll region, or a scroll that
     * drops the first line of a full scrollback, moves the lines to different
     * buffer rows, so these rows are in the range.
     */
    public func getScrollInvariantUpdateRange () -> (startY: Int, endY: Int)?
    {
        var start = scrollInvariantRefreshStart
        var end = scrollInvariantRefreshEnd
        if let changed = lineChanges.changedBufferRows(buffer, rows: rows) {
            start = min(start, changed.startY)
            end = max(end, changed.endY)
        }
        if end == -1 && start == Int.max {
            return nil
        }
        return (start, end)
    }
    
    /**
     * Clears the state of the pending display redraw region as well as the dirtyLines set.
     */
    public func clearUpdateRange ()
    {
        refreshStart = Int.max
        refreshEnd = -1
        
        scrollInvariantRefreshStart = Int.max
        scrollInvariantRefreshEnd = -1
        lineChanges.record(buffer, rows: rows)
    }
    
    /**
     * Zero-based (row, column) of cursor location relative to visible part of display.
     * Returns: a tuple, where the first element contains the column (x) and the second the row (y) where the cursor is.
     */
    public func getCursorLocation() -> (x: Int, y: Int) {
        return (buffer.x, buffer.y)
    }
    
    /**
     * Returns the uppermost visible row on the terminal buffer
     */
    public func getTopVisibleRow() -> Int {
        return buffer.yDisp
    }
    
    // ESC c Full Reset (RIS)
    /// This performs a full reset of the terminal, like a soft reset, but additionally resets the buffer conents and scroll area.
    /// for a soft reset see `softReset`
    public func resetToInitialState ()
    {
        setCurrentBidiState(options.initialBidiState)
        bidiArrowKeySwap = options.initialBidiArrowKeySwap
        options.rows = rows
        options.cols = cols
        let savedCursorHidden = cursorHidden
        setup (isReset: true)
        clearAllKittyImages()
        cursorHidden = savedCursorHidden
        refresh (startRow: 0, endRow: rows-1)
        syncScrollArea ()
        // A full reset replaces the buffer, so the view's scroll geometry — which
        // is derived from `lines.count` and `yDisp` — is stale. `syncScrollArea()`
        // is a no-op stub, and none of the other paths that recompute it fire
        // here (no buffer switch, no scrolled line, no keystroke, no resize), so
        // notify explicitly. Without this the view keeps the contentSize and
        // contentOffset of a buffer that no longer exists and renders blank until
        // some unrelated layout pass happens to correct it.
        tdel?.bufferActivated (source: self)
    }

    // Support for:
    // ESC 6 Back Index (DECBI) and
    // ESC 9 Forward Index (DECFI)
    func columnIndex (back: Bool)
    {
        cursorStartsNewGrapheme = true
        let buffer = self.buffer
        let x = buffer.x
        let leftMargin = buffer.marginLeft
        if back {
            if x == leftMargin {
                columnScroll (count: 1, toLeft: false, at: x)
            } else {
                cursorBackward(count: 1)
            }
        } else {
            let rightMargin = buffer.marginRight
            if x == rightMargin  {
                // Also with a pending wrap, which the scroll keeps (xterm
                // xtermColScroll; Ghostty clears it).
                columnScroll (count: 1, toLeft: true, at: leftMargin)
            } else {
                cursorForward(count: 1)
            }
        }
    }
    
    //
    // The column scroll that these commands share (xterm xtermColScroll):
    //   SL and SR (CSI Ps SP @, CSI Ps SP A)
    //   DECIC and DECDC (CSI Ps ' }, CSI Ps ' ~)
    //   DECBI and DECFI (ESC 6, ESC 9)
    //
    // Each row of the scroll region moves `count` columns between `at` and the
    // right margin, and blanks with the current background fill the free
    // columns. Nothing occurs if the cursor is outside the margins. The cursor
    // and the pending wrap do not change.
    //
    func columnScroll (count: Int, toLeft: Bool, at: Int)
    {
        let buffer = self.buffer
        let leftMargin = marginMode ? buffer.marginLeft : 0
        let rightMargin = marginMode ? buffer.marginRight : cols - 1
        if buffer.y < buffer.scrollTop || buffer.y > buffer.scrollBottom
            || buffer.x < leftMargin || buffer.x > rightMargin
            || at < leftMargin || at > rightMargin {
            return
        }
        // The cell before the cursor can now be a different one.
        cursorStartsNewGrapheme = true
        let n = min (max (count, 1), rightMargin - at + 1)

        for y in buffer.scrollTop...buffer.scrollBottom {
            let line = buffer.lines [buffer.yBase + y]
            if toLeft {
                line.deletePackedCells(pos: at, n: n, rightMargin: rightMargin,
                                       fill: currentEraseBlankCell)
            } else {
                line.insertPackedCells(pos: at, n: n, rightMargin: rightMargin,
                                       fill: currentEraseBlankCell)
            }
            line.isWrapped = false
        }
        // The row below the region must not continue a row that moved.
        let below = buffer.yBase + buffer.scrollBottom + 1
        if below < buffer.lines.count {
            buffer.lines [below].isWrapped = false
        }
        updateRange (startLine: buffer.scrollTop, endLine: buffer.scrollBottom)
    }

    //
    // CSI Ps SP @  Scroll left Ps columns (default = 1) (SL), ECMA-48.
    // CSI Ps SP A  Scroll right Ps columns (default = 1) (SR), ECMA-48.
    //
    // As xterm, the scroll starts at the left margin, and the command does
    // nothing if the cursor is outside the margins.
    //
    func cmdScrollColumns (_ pars: CsiParameters, left: Bool)
    {
        columnScroll (count: pars.count > 0 ? pars [0] : 1, toLeft: left,
                      at: marginMode ? buffer.marginLeft : 0)
    }

    // ESC D Index (Index is 0x84) - IND
    func cmdIndex ()
    {
        cursorStartsNewGrapheme = true
        restrictCursor()

        let buffer = self.buffer
        let newY = buffer.y + 1

        // When left/right margins are active, only scroll if cursor is within margins
        let canScroll = !marginMode || (buffer.x >= buffer.marginLeft && buffer.x <= buffer.marginRight)

        var movedToNextLine = false
        if buffer.y > buffer.scrollBottom {
            // Below the scroll region, move down to the last row, but do not scroll.
            if newY < rows {
                buffer.y = newY
                movedToNextLine = true
            }
        } else if newY > buffer.scrollBottom {
            if canScroll {
                scroll ()
                movedToNextLine = true
            }
        } else {
            buffer.y = newY
            movedToNextLine = true
        }
        finishSemanticLineAdvance(buffer: _buffer, movedToNextLine: movedToNextLine)
    }
    
    /// Flag the scrolled region dirty. The CoreGraphics renderer now clears any
    /// dirtied region before painting (see AppleTerminalView), so flagging just
    /// [top, bottom] fixes the stale rows / bottom ghost — no whole-viewport repaint
    /// needed. Full-screen + scrollback (`canBlit`) keeps the cheap path.
    private func refreshScrolledRegion(top: Int, bottom: Int, canBlit: Bool) {
        if top != 0 || bottom != rows - 1 || !canBlit {
            updateRange(startLine: top, endLine: bottom)
        }
    }

    /// Scrolls the active buffer after a terminal operation.
    /// View clients use the public view scrolling API.
    /// A wrapped row that this method makes has no recorded cause.
    final func scroll (isWrapped: Bool = false)
    {
        scroll(buffer: _buffer, wrapCause: isWrapped ? .soft : .none)
    }

    /// Scrolls the active buffer and gives `wrapCause` to the new row.
    /// `.screenEdge` is for a scroll that a full-width automatic wrap
    /// causes. One value, and not two flags, goes through the scroll path:
    /// a second argument added instructions to each line feed that scrolls.
    final func scroll (wrapCause: BufferLine.WrapCause)
    {
        // Start the borrow from storage. A computed getter would return an
        // owned reference before the borrowed helper receives it.
        scroll(buffer: _buffer, wrapCause: wrapCause)
    }

    private func scroll (buffer: borrowing Buffer, wrapCause: BufferLine.WrapCause)
    {
        scroll(buffer: buffer, lines: buffer.lines, wrapCause: wrapCause)
    }

    /// Keep this ownership boundary out of line. It lets the caller lend the
    /// active buffer and line list for the complete scroll operation. Inlining
    /// this method can make the optimizer add the ARC traffic again.
    @inline(never)
    private func scroll (buffer: borrowing Buffer,
                         lines: borrowing CircularBufferLineList,
                         wrapCause: BufferLine.WrapCause)
    {
        let isWrapped = wrapCause != .none
        // The steady-state normal-screen case only rotates one full scrollback
        // ring and clears the recycled row. Keep it out of the general region
        // path below, which also handles margins, selections, images, viewport
        // anchoring, and a growing line list. Ghostty likewise gives this
        // full-screen operation a dedicated path.
        if !marginMode,
           buffer.hasScrollback,
           buffer.scrollTop == 0,
           buffer.scrollBottom == _rows - 1,
           lines.isFull,
           buffer.yBase + buffer.scrollBottom == lines.count - 1,
           activeSelectionCount == 0,
           !hasKittyPlacements,
           !userScrolling
        {
            let newLineState = isWrapped
                ? lines[lines.count - 1].bidiState
                : currentBidiState
            lines.recycle(owner: buffer, clearCell: currentEraseBlankCell,
                          wrapCause: wrapCause,
                          bidiState: newLineState)
            buffer.linesTop += 1
            buffer.yDisp = buffer.yBase
            updateRange(borrowing: buffer, startLine: 0, endLine: _rows - 1,
                        scrolling: true)
            recordScrollNotification()
            return
        }

        let scrollTop = buffer.scrollTop
        let scrollBottom = buffer.scrollBottom
        let topRow = buffer.yBase + scrollTop
        let bottomRow = buffer.yBase + scrollBottom

        if !marginMode,
           activeSelectionCount == 0,
           !hasKittyPlacements,
           !userScrolling,
           !(scrollTop == 0 && (bottomRow == lines.count - 1 || buffer.hasScrollback)),
           bottomRow < lines.count
        {
            scrollInPlaceRegionFast(buffer: buffer, lines: lines,
                                    scrollTop: scrollTop, scrollBottom: scrollBottom,
                                    topRow: topRow, bottomRow: bottomRow,
                                    wrapCause: wrapCause)
            return
        }

        scrollGeneral(buffer: buffer, lines: lines, wrapCause: wrapCause,
                      scrollTop: scrollTop, scrollBottom: scrollBottom,
                      topRow: topRow, bottomRow: bottomRow)
    }

    /// Cold and exceptional scroll cases stay out of the two steady-state
    /// workers so their ownership and instruction footprints remain small.
    @inline(never)
    private func scrollGeneral(buffer: borrowing Buffer,
                               lines: borrowing CircularBufferLineList,
                               wrapCause: BufferLine.WrapCause,
                               scrollTop: Int, scrollBottom: Int,
                               topRow: Int, bottomRow: Int)
    {
        let isWrapped = wrapCause != .none
        let screenEdge = wrapCause == .screenEdge
        let bMarginLeft = buffer.marginLeft
        let bMarginRight = buffer.marginRight
        let hasScrollback = buffer.hasScrollback
        var kittyInPlaceScroll = false
        var kittyTrimmedScrollback = false
        let newLineState: BidiPresentationState
        if isWrapped, bottomRow >= 0, bottomRow < lines.count {
            newLineState = lines[bottomRow].bidiState
        } else {
            newLineState = _currentBidiState
        }

        let eraseBlank = currentEraseBlankCell

        // When margin mode is active with left/right margins that are narrower than full width,
        // we cannot use scrollback (can't push partial lines), so we do in-place scrolling
        // within the margin columns only. This path is unconditional when narrow margins are
        // active, regardless of cursor position, to ensure consistent behavior.
        let hasNarrowMargins = marginMode && (bMarginLeft > 0 || bMarginRight < _cols - 1)
        if hasNarrowMargins {
            kittyInPlaceScroll = true
            let scrollRegionHeight = bottomRow - topRow + 1
            let columnCount = bMarginRight - bMarginLeft + 1
            // Shift content up within the margin columns only.
            //
            // LIMITATION: Line-level metadata (isWrapped, images, renderMode) cannot be
            // partially scrolled, so we reset them on all affected lines.
            //
            // Ideally, isWrapped would be tracked per-column-range so that triple-click
            // selection in one pane selects the wrapped logical line within that pane only.
            // However, isWrapped is currently a per-BufferLine property (spanning all columns),
            // so there's no way to represent "wrapped in cols 0-39, not wrapped in cols 40-79".
            // Implementing column-aware wrapping would require architectural changes to the
            // data model. For now, we clear isWrapped since partial-column scrolling breaks
            // the line-level wrapping semantic.
            //
            for i in 0..<(scrollRegionHeight - 1) {
                let src = lines[topRow + i + 1]
                let dst = lines[topRow + i]
                dst.copyFrom(src, srcCol: bMarginLeft, dstCol: bMarginLeft, len: columnCount)
                dst.isWrapped = false
                dst.bidiState = src.bidiState
                buffer.clearImagesFromLine(at: topRow + i)
                dst.renderMode = .single
            }

            // Clear the bottom row within the margin columns.
            let bottomLine = lines[bottomRow]
            bottomLine.fill(with: eraseBlank,
                            atCol: bMarginLeft, len: columnCount)
            bottomLine.isWrapped = false
            bottomLine.bidiState = _currentBidiState
            buffer.clearImagesFromLine(at: bottomRow)
            bottomLine.renderMode = .single

            selectionsInvalidateForColumnRestrictedScroll (top: topRow, bottom: bottomRow, left: bMarginLeft, right: bMarginRight)
        } else if scrollTop == 0 && (bottomRow == lines.count - 1 || hasScrollback) {
            // A partial region at the top of the normal buffer moves its first
            // row into scrollback. Keep the splice path for that case.
            // Determine whether the buffer is going to be trimmed after insertion.
            let willBufferBeTrimmed = lines.isFull

            // Insert the line using the fastest method
            if bottomRow == lines.count - 1 {
                if willBufferBeTrimmed {
                    lines.recycle(owner: buffer, clearCell: eraseBlank, wrapCause: wrapCause,
                                  bidiState: newLineState)
                } else {
                    let newLine = buffer.getBlankLine(packedBlank: eraseBlank,
                                                      isWrapped: isWrapped,
                                                      bidiState: newLineState)
                    if screenEdge { newLine.markScreenEdgeWrap() }
                    lines.push(newLine)
                }
            } else {
                let newLine = buffer.getBlankLine(packedBlank: eraseBlank,
                                                  isWrapped: isWrapped,
                                                  bidiState: newLineState)
                if screenEdge { newLine.markScreenEdgeWrap() }
                lines.splice (start: bottomRow + 1, deleteCount: 0,
                                     items: [newLine],
                                     change: { line in updateRange (line)})
            }

            // Only adjust ybase and ydisp when the buffer is not trimmed
            if !willBufferBeTrimmed {
                buffer.yBase += 1
                // Only scroll the ydisp with ybase if the user has not scrolled up
                if !userScrolling {
                    buffer.yDisp += 1
                }
            } else {
                kittyTrimmedScrollback = true
                if hasScrollback {
                    buffer.linesTop += 1
                }

                // Recycling removes the first buffer row and shifts every
                // remaining row up without changing yDisp.
                selectionsAdjustForInPlaceScroll (top: 0, bottom: lines.count - 1, lines: 1)

                // When the buffer is full and the user has scrolled up, keep the text
                // stable unless ydisp is right at the top
                if userScrolling {
                    buffer.yDisp = max (buffer.yDisp - 1, 0)
                }
            }
        } else {
            kittyInPlaceScroll = true
            // This region does not add a line to scrollback. Shift it in place.

            // Ensure the indices are within bounds to prevent crash (related to issue #256)
            // This can happen when the buffer has been trimmed and yBase is stale
            guard bottomRow < lines.count else {
                print ("scroll: bottomRow \(bottomRow) >= lines.count \(lines.count), state: yBase=\(buffer.yBase) scrollTop=\(scrollTop) scrollBottom=\(scrollBottom) isAlternate=\(isCurrentBufferAlternate)")
                return
            }

            if !lines.shiftUpAndRecycle(owner: buffer, top: topRow, bottom: bottomRow,
                                        clearCell: eraseBlank,
                                        wrapCause: wrapCause,
                                        bidiState: newLineState) {
                print ("Assertion on scroll, state was: bottomRow=\(bottomRow) topRow=\(topRow) yDisp=\(buffer.yDisp) linesTop=\(buffer.linesTop) isAlternate=\(isCurrentBufferAlternate)")
            }

            // The rows moved but yDisp did not, so any selection anchored to
            // absolute rows in this region now points at different text.
            selectionsAdjustForInPlaceScroll (top: topRow, bottom: bottomRow, lines: 1)
        }

        // Move the viewport to the bottom of the buffer unless the user is
        // scrolling.
        if !userScrolling {
            buffer.yDisp = buffer.yBase
        }

        if hasKittyPlacements {
            if kittyTrimmedScrollback {
                trimKittyPlacementRows()
            } else if kittyInPlaceScroll {
                scrollKittyPlacementsInMargins(
                    top: topRow,
                    bottom: bottomRow,
                    left: marginMode ? bMarginLeft : 0,
                    right: marginMode ? bMarginRight : _cols - 1,
                    delta: -1)
            }
        }

        //buffer.dump ()
        // No updateRange call: the scroll moves other lines to the screen
        // rows, and getUpdateRange finds these rows from the line identities.

        /**
         * This event is emitted whenever the terminal is scrolled.
         * The one parameter passed is the new y display position.
         *
         * @event scroll
         */
        recordScrollNotification()
    }

    /// Kept out of line so the caller's ownership-free guard stays small and
    /// the region-only operations do not inflate the general scroll function.
    @inline(never)
    private func scrollInPlaceRegionFast(buffer: borrowing Buffer,
                                         lines: borrowing CircularBufferLineList,
                                         scrollTop: Int, scrollBottom: Int,
                                         topRow: Int, bottomRow: Int,
                                         wrapCause: BufferLine.WrapCause)
    {
        let newLineState = wrapCause != .none
            ? lines[bottomRow].bidiState
            : _currentBidiState
        if !lines.shiftUpAndRecycle(owner: buffer, top: topRow, bottom: bottomRow,
                                    clearCell: currentEraseBlankCell,
                                    wrapCause: wrapCause,
                                    bidiState: newLineState) {
            print ("Assertion on scroll, state was: bottomRow=\(bottomRow) topRow=\(topRow) yDisp=\(buffer.yDisp) linesTop=\(buffer.linesTop) isAlternate=\(isCurrentBufferAlternate)")
        }
        buffer.yDisp = buffer.yBase
        // See scroll: getUpdateRange finds the moved rows.
        recordScrollNotification()
    }

    //
    // ESC n
    // ESC o
    // ESC |
    // ESC }
    // ESC ~
    //   DEC mnemonic: LS (https://vt100.net/docs/vt510-rm/LS.html)
    //   When you use a locking shift, the character set remains in GL or GR until
    //   you use another locking shift. (partly supported)
    //
    func setgLevel (_ v: UInt8)
    {
        gLevel = v
        let index = Int(v)
        if index < gCharsets.count {
            charset = gCharsets[index]
        } else {
            charset = nil
        }
    }
    
    //
    // ESC % @
    // ESC % G
    //   Select default character set. UTF-8 is not supported (string are unicode anyways)
    //   therefore ESC % G does the same.
    //
    func cmdSelectDefaultCharset ()
    {
        setgLevel (0)
        setgCharset (0, charset: CharSets.defaultCharset)
    }

    //
    // ESC c
    //   DEC mnemonic: RIS (https://vt100.net/docs/vt510-rm/RIS.html)
    //   Reset to initial state.
    //
    func cmdReset ()
    {
            parser.reset (self)
            // As xterm, RIS leaves 132-column mode when DECCOLM can change it.
            if allow80To132 && cols == 132 {
                resize (cols: 80, rows: rows)
            }
            resetToInitialState ()
    }
            
    //
    // ESC >
    //   DEC mnemonic: DECKPNM (https://vt100.net/docs/vt510-rm/DECKPNM.html)
    //   Enables the keypad to send numeric characters to the host.
    //
    func cmdKeypadNumericMode ()
    {
            applicationKeypad = false
            syncScrollArea ()
    }
                    
    //
    // ESC =
    //   DEC mnemonic: DECKPAM (https://vt100.net/docs/vt510-rm/DECKPAM.html)
    //   Enables the numeric keypad to send application sequences to the host.
    //
    func cmdKeypadApplicationMode ()
    {
            applicationKeypad = true
            syncScrollArea ()
    }

    func eraseAttr () -> Attribute
    {
        currentEraseAttribute
    }
    
    func setgCharset (_ v: UInt8, charset: [UInt8: String]?)
    {
        let index = Int(v)
        if index >= gCharsets.count {
            return
        }
        gCharsets[index] = charset
        if gLevel == v {
            self.charset = charset
        }
    }
    
    public func resize (cols: Int, rows: Int) {
        resize(cols: cols, rows: rows, committedCellSize: nil)
    }

    func resize(cols: Int, rows: Int, cellWidth: Int, cellHeight: Int) {
        resize(
            cols: cols,
            rows: rows,
            committedCellSize: validCellSize(width: cellWidth, height: cellHeight))
    }

    private func resize(
        cols: Int,
        rows: Int,
        committedCellSize: (width: Int, height: Int)?
    ) {
        let newCols = max (cols, MINIMUM_COLS)
        let newRows = max (rows, MINIMUM_ROWS)
        endSynchronizedOutput ()
        if newCols != self.cols || newRows != self.rows {
            let oldCols = self.cols
            resizeBuffers(newColumns: newCols, newRows: newRows)
            self._cols = newCols
            self._rows = newRows
            options.cols = newCols
            options.rows = newRows
            if normalBuffer.cols == newCols {
                normalBuffer.setupTabStops(index: oldCols, tabStopWidth: tabStopWidth)
            }
            altBuffer.setupTabStops (index: oldCols, tabStopWidth: tabStopWidth)
            refresh (startRow: 0, endRow: self.rows - 1)
        }

        if let committedCellSize {
            pixelGeometry = TerminalPixelGeometry(
                rows: newRows,
                columns: newCols,
                cellWidth: committedCellSize.width,
                cellHeight: committedCellSize.height)
        } else if let geometry = pixelGeometry {
            pixelGeometry = TerminalPixelGeometry(
                rows: newRows,
                columns: newCols,
                cellWidth: geometry.cellWidth,
                cellHeight: geometry.cellHeight)
        }
        if inBandSizeReportsEnabled {
            reportInBandSizeIfAvailable()
        }
    }

    /// Commits a new cell size in device pixels for the current terminal grid.
    public func updatePixelGeometry(cellWidth: Int, cellHeight: Int) {
        guard let cellSize = validCellSize(width: cellWidth, height: cellHeight) else {
            return
        }
        let geometry = TerminalPixelGeometry(
            rows: rows,
            columns: cols,
            cellWidth: cellSize.width,
            cellHeight: cellSize.height)
        guard geometry != pixelGeometry else { return }
        endSynchronizedOutput()
        pixelGeometry = geometry
        if inBandSizeReportsEnabled {
            reportInBandSizeIfAvailable()
        }
    }

    private func validCellSize(width: Int, height: Int) -> (width: Int, height: Int)? {
        guard width > 0, height > 0 else { return nil }
        return (width, height)
    }

    private func currentPixelGeometry() -> TerminalPixelGeometry? {
        if let pixelGeometry {
            return pixelGeometry
        }
        guard let cellSize = tdel?.cellSizeInPixels(source: self),
              let validSize = validCellSize(width: cellSize.width, height: cellSize.height)
        else {
            return nil
        }
        let geometry = TerminalPixelGeometry(
            rows: rows,
            columns: cols,
            cellWidth: validSize.width,
            cellHeight: validSize.height)
        pixelGeometry = geometry
        return geometry
    }

    private func reportInBandSizeIfAvailable() {
        guard let geometry = currentPixelGeometry() else { return }
        let height = saturatingProduct(geometry.rows, geometry.cellHeight)
        let width = saturatingProduct(geometry.columns, geometry.cellWidth)
        sendResponse(
            cc.CSI,
            "48;\(geometry.rows);\(geometry.columns);\(height);\(width)t")
    }

    private func saturatingProduct(_ lhs: Int, _ rhs: Int) -> Int {
        let result = lhs.multipliedReportingOverflow(by: rhs)
        return result.overflow ? Int.max : result.partialValue
    }

    /**
     * Changes the scrollback size of the terminal after it has been instantiated.
     * The new scrollback size only affects the normal buffer, not the alternate buffer.
     *
     * - Parameter newScrollback: The new scrollback size in lines. Pass `nil` to disable scrollback.
     */
    /// Discards the scrollback history (the lines scrolled off the top of the
    /// visible screen) without clearing the visible screen or changing the
    /// configured scrollback capacity
    public func clearScrollback ()
    {
        // Only the normal buffer has scrollback
        if normalBuffer.yBase > 0 { styleReclamationRetryBytes = 0 }
        normalBuffer.clearScrollback ()
        refresh (startRow: 0, endRow: self.rows - 1)
    }

    public func changeScrollback (_ newScrollback: Int?)
    {
        // Only the normal buffer has scrollback, the alt buffer should never have scrollback.
        let previousLineCount = normalBuffer.lines.count
        normalBuffer.changeHistorySize(newScrollback)
        if normalBuffer.lines.count < previousLineCount { styleReclamationRetryBytes = 0 }

        // Update the options to reflect the new scrollback size.
        options.scrollback = newScrollback ?? 0

        // Refresh the display to ensure proper rendering after scrollback size change.
        refresh (startRow: 0, endRow: self.rows - 1)
    }

    /**
     * Changes the scrollback (history) size of the terminal after it has been instantiated.
     * The new scrollback size only affects the normal buffer, not the alternate buffer.
     *
     * - Parameter newScrollback: The new scrollback size in lines. Pass `nil` to disable scrollback.
     */
    public func changeHistorySize (_ newScrollback: Int?)
    {
        changeScrollback(newScrollback)
    }
    
    func syncScrollArea ()
    {
        // This should call the viewport sync-scroll-area
    }

    // Mirrors ghostty: flip a flag and record a watchdog update. The view layer
    // pauses rendering while the flag is set (see updateDisplay's early-return).
    // The live buffer is mutated normally; no snapshot is taken.
    private func beginSynchronizedOutput ()
    {
        let wasActive = synchronizedOutputActive
        synchronizedOutputActive = true
        synchronizedOutputGeneration &+= 1
        synchronizedOutputWatchdogDirty = true
        if !wasActive {
            tdel?.synchronizedOutputChanged(source: self, active: true)
        }
        if parseDepth == 0 {
            reconcileSynchronizedOutputWatchdog()
        }
    }

    private func endSynchronizedOutput ()
    {
        guard synchronizedOutputActive else {
            return
        }
        synchronizedOutputActive = false
        synchronizedOutputWatchdogDirty = true
        refresh (startRow: 0, endRow: rows - 1)
        tdel?.synchronizedOutputChanged(source: self, active: false)
        if parseDepth == 0 {
            reconcileSynchronizedOutputWatchdog()
        }
    }

    func reconcileSynchronizedOutputWatchdog () {
        guard synchronizedOutputWatchdogDirty else { return }
        synchronizedOutputWatchdogDirty = false
        applySynchronizedOutputWatchdog(
            active: synchronizedOutputActive,
            generation: synchronizedOutputGeneration)
    }

    func applySynchronizedOutputWatchdog(active: Bool, generation: UInt64) {
#if SWIFTTERM_EMBEDDED
        if active {
            tdel?.scheduleSynchronizedOutputTimeout(source: self, afterMilliseconds: 1_000)
        }
#else
        guard active else {
            if let synchronizedOutputTimeoutItem {
                synchronizedOutputTimeoutItem.cancel()
                self.synchronizedOutputTimeoutItem = nil
                synchronizedOutputWatchdogCounters.cancelled += 1
            }
            return
        }

        if synchronizedOutputTimeoutItem == nil {
            synchronizedOutputWatchdogCounters.armed += 1
        } else {
            synchronizedOutputTimeoutItem?.cancel()
            synchronizedOutputWatchdogCounters.rearmed += 1
        }
        // Captures `self` strongly, on purpose. `[weak self]` here would be the
        // only remaining weak reference to a Terminal, and one is enough to move
        // it onto the runtime's side-table refcount path for life — roughly 9x
        // on every retain and release, paid by the parse loop, to protect a
        // timer that fires at most once per synchronized-output window.
        //
        // The cost of the strong capture is bounded and benign: libdispatch
        // releases the block once the item runs or its deadline passes, so a
        // Terminal abandoned with a timeout pending outlives its last external
        // reference by at most `synchronizedOutputTimeoutSeconds` (1 s). Unlike
        // any unowned scheme, this cannot race teardown.
        // See Docs/io-cpu-profile.md §3.1.
        #if os(WASI)
        let workItem = TerminalEventWorkItem { [weak self] in
            self?.synchronizedOutputWatchdogFired(generation: generation)
        }
        #else
        let workItem = TerminalEventWorkItem {
            self.synchronizedOutputWatchdogFired(generation: generation)
        }
        #endif
        synchronizedOutputTimeoutItem = workItem
        // Not the main queue: this is the valve that unfreezes a display an
        // application left frozen with DECSET 2026, and the main thread is the
        // one most likely to be stuck when it is needed (io-gaps.md G5c). The
        // handler already takes the terminal lock, so it is safe anywhere.
        scheduleEventTimer(.synchronizedOutput,
            deadline: .now() + synchronizedOutputTimeoutSeconds, execute: workItem)
#endif
    }

    public func expireSynchronizedOutput() { endSynchronizedOutput() }
#if os(WASI) && !SWIFTTERM_EMBEDDED
    /// Cancel pending browser callbacks before the host releases this terminal.
    public func cancelHostEvents() {
        hostEventQueue.clear()
        oscEventDispatcher.clearHostEvents()
        kittyClipboardProtocol?.terminalDestroyed()
        kittyClipboardProtocol = nil
    }

    public func takeHostEventOverflow() -> Bool {
        let timers = hostEventQueue.takeOverflow()
        let osc = oscEventDispatcher.takeHostEventOverflow()
        let clipboard = kittyClipboardProtocol?.takeHostEventOverflow() ?? false
        return timers || osc || clipboard
    }

    /// Run host callbacks and timers between serialized terminal operations.
    public func pollHostEvents() -> Bool {
        let timers = hostEventQueue.poll()
        let osc = oscEventDispatcher.pollHostEvents()
        let clipboard = kittyClipboardProtocol?.pollHostEvents() ?? false
        return timers || osc || clipboard
    }
#endif
#if !SWIFTTERM_EMBEDDED
    func synchronizedOutputWatchdogFired(generation: UInt64) {
        terminalLock.withLock {
            guard synchronizedOutputActive,
                  generation == synchronizedOutputGeneration
            else {
                return
            }
            synchronizedOutputWatchdogCounters.fired += 1
            synchronizedOutputTimeoutItem = nil
            endSynchronizedOutput()
        }
    }
#endif

    func setViewYDisp (_ newValue: Int)
    {
        buffer.yDisp = newValue
    }

    /**
     * Registers that the region between startRow and endRow was modified and needs to be updated by the
     */
    public func refresh (startRow: Int, endRow: Int)
    {
        // TO BE HONEST - This probably should not be called directly,
        // instead the view shoudl after feeding data, determine if there is a need
        // to refresh based on the parameters provided for refresh ranges, and then
        // update, to avoid the backend rtiggering this multiple times.

        updateRange (startLine: startRow, endLine: endRow)
    }
    
    public func showCursor ()
    {
        if cursorHidden == false {
            return
        }
        cursorHidden = false
        //refresh (startRow: buffer.y, endRow: buffer.y)
        tdel?.showCursor (source: self)
    }
    
    public func hideCursor ()
    {
        if cursorHidden {
            return
        }
        cursorHidden = true
        tdel?.hideCursor(source: self)
    }

    // Encode button and position to characters
    func encodeMouseUtf (data: inout [UInt8], ch: Int)
    {
        if ch == 2047 {
            data.append(0)
            return
        }
        // Like xterm, values below 128 are a single byte.
        if ch < 128 {
            data.append (UInt8(ch))
        } else {
            let rc = ch > 2047 ? 2047 : ch
            data.append (0xc0 | (UInt8 (rc >> 6)))
            data.append (0x80 | (UInt8 (rc & 0x3f)))
        }
    }
    
    // XTSHIFTESCAPE (CSI > Ps s)
    func cmdSetShiftEscape (_ pars: CsiParameters) {
        let ps = pars.isEmpty ? 0 : pars[0]
        switch ps {
        case 0:
            mouseShiftCapture = false
        case 1:
            mouseShiftCapture = true
        default:
            break
        }
    }

    /**
     * Encodes the button action for `sendEvent` or `sendMotion`.
     * - Parameter button: The button to encode
     * - Parameter release: `true` if this is a mouse release event
     * - Parameter shift: `true` if the shift key is pressed
     * - Parameter meta: `true` if the meta/alt key is pressed
     * - Parameter control: `true` if the control key is pressed
     * - Returns: the Cb value in the low byte, with release button metadata
     *   in the high bits. Pass the complete value to `sendEvent`.
     *
     * The protocol has no press encoding for button 3: a Cb of 3 without the
     * motion bit is a release. Button 3 and every unknown button therefore
     * encode as the left button.
     */
    public func encodeButton (button: Int, release: Bool, shift: Bool, meta: Bool, control: Bool) -> Int
    {
        var value: Int

        if release {
            value = 3
            // Keep the original release button for sendEvent. The low byte
            // remains the legacy Cb value; the high bits are local metadata.
            if button == 1 || button == 2 { value |= button << 8 }
        } else {
            switch (button) {
            case 0:
                value = 0
            case 1:
                value = 1
            case 2:
                value = 2
            case 4:
                value = 64
            case 5:
                value = 65
            case 6:
                value = 66
            case 7:
                value = 67
            default:
                value = 0
            }
        }
        if mouseMode.sendsModifiers() {
            if shift {
                value |= 4
            }
            if meta {
                value |= 8
            }
            if control {
                value |= 16
            }
        }
        return value
    }
    
    public func sendEvent (buttonFlags: Int, x: Int, y: Int) {
      sendEvent(buttonFlags: buttonFlags, x: x, y: y, pixelX: x, pixelY: y)
    }
    
    /**
     * Sends a mouse event for a specific button at the specific location
     * - Parameter buttonFlags: Cb flags, or the complete result of `encodeButton`.
     * - Parameter x: Zero-based cell column for the event.
     * - Parameter y: Zero-based cell row for the event.
     * - Parameter pixelX: Zero-based horizontal device-pixel coordinate for the event.
     * - Parameter pixelY: Zero-based vertical device-pixel coordinate for the event.
     */
    public func sendEvent (buttonFlags: Int, x: Int, y: Int, pixelX: Int, pixelY: Int)
    {
        sendResponse(mouseEventBytes(buttonFlags: buttonFlags, x: x, y: y,
                                     pixelX: pixelX, pixelY: pixelY))
    }

    /// Encodes a response without invoking the delegate. Owners can copy it
    /// under TerminalLock and deliver it after releasing the lock.
    func mouseEventBytes(buttonFlags: Int, x: Int, y: Int,
                         pixelX: Int, pixelY: Int) -> [UInt8] {
        let originalButton = (buttonFlags >> 8) & 3
        let buttonFlags = buttonFlags & 255
        let isRelease = (buttonFlags & 3) == 3 && (buttonFlags & (32 | 64)) == 0
        return mousePacketBytes(buttonFlags: buttonFlags, release: isRelease,
                                originalButton: originalButton, x: x, y: y,
                                pixelX: pixelX, pixelY: pixelY)
    }

    private func sendMousePacket(buttonFlags: Int, release: Bool, originalButton: Int,
                                 x: Int, y: Int, pixelX: Int, pixelY: Int) {
        sendResponse(mousePacketBytes(buttonFlags: buttonFlags, release: release,
                                      originalButton: originalButton, x: x, y: y,
                                      pixelX: pixelX, pixelY: pixelY))
    }

    private func mousePacketBytes(buttonFlags: Int, release: Bool, originalButton: Int,
                                  x: Int, y: Int, pixelX: Int, pixelY: Int) -> [UInt8] {
        switch mouseProtocol {
        case .x10:
            return cc.CSI + [UInt8(ascii: "M"), UInt8(min(buttonFlags+32, 255)),
                             UInt8(max(0, min(x, 222))+33), UInt8(max(0, min(y, 222))+33)]
        case .sgr:
            let bflags = release ? (buttonFlags & ~3) | originalButton : buttonFlags
            let m = release ? "m" : "M"
            return cc.CSI + Array("<\(bflags);\(x+1);\(y+1)\(m)".utf8)
        case .sgrPixel:
            let bflags = release ? (buttonFlags & ~3) | originalButton : buttonFlags
            let m = release ? "m" : "M"
            return cc.CSI + Array("<\(bflags);\(pixelX+1);\(pixelY+1)\(m)".utf8)
        case .urxvt:
            return cc.CSI + Array("\(buttonFlags+32);\(x+1);\(y+1)M".utf8)
        case .utf8:
            var buffer = cc.CSI + [UInt8(ascii: "M")]
            encodeMouseUtf(data: &buffer, ch: buttonFlags+32)
            encodeMouseUtf(data: &buffer, ch: x+33)
            encodeMouseUtf(data: &buffer, ch: y+33)
            return buffer
        }
    }
    
    /**
     * Sends a mouse motion event for a specific button at the specific location
     * - Parameter buttonFlags: Button flags encoded in Cb mode.
     * - Parameter x: X coordinate for the event
     * - Parameter y: Y coordinate for the event
     */
    public func sendMotion (buttonFlags: Int, x: Int, y: Int, pixelX: Int, pixelY: Int)
    {
        sendEvent(buttonFlags: buttonFlags+32, x: x, y: y, pixelX: pixelX, pixelY: pixelY)
    }
    
    /// Bits 0...2: tracking (off, X10, VT200, button, any).
    /// Bits 3...5: encoding (legacy, UTF-8, SGR, URXVT, SGR pixel).
    /// Bit 6: Shift capture; bit 7: alternate scroll; bit 8: alternate screen.
    public var hostPointerModes: UInt32 {
        let tracking: UInt32
        switch mouseMode {
        case .off: tracking = 0
        case .x10: tracking = 1
        case .vt200: tracking = 2
        case .buttonEventTracking: tracking = 3
        case .anyEvent: tracking = 4
        }
        let encoding: UInt32
        switch mouseProtocol {
        case .x10: encoding = 0
        case .utf8: encoding = 1
        case .sgr: encoding = 2
        case .urxvt: encoding = 3
        case .sgrPixel: encoding = 4
        }
        return tracking | (encoding << 3) | (mouseShiftCapture ? 64 : 0)
            | (alternateScrollMode ? 128 : 0) | (isCurrentBufferAlternate ? 256 : 0)
    }

    /// Send a semantic mouse event on the terminal processing executor.
    /// All positions are zero based. Pixels use the host's logical screen size.
    /// Modifier bits are Shift=1, Alt=2, Control=4, Super=8. Super is ignored.
    /// The host owns gesture routing, including Shift selection policy.
    @discardableResult
    public func sendHostMouse(action: TerminalMouseAction, button: TerminalMouseButton,
                              modifiers: UInt32, col: Int, row: Int,
                              pixelX: Int, pixelY: Int) -> Bool {
        guard col >= 0, col < cols, row >= 0, row < rows,
              pixelX >= 0, pixelX < Int.max, pixelY >= 0, pixelY < Int.max,
              modifiers <= 15 else { return false }
        let buttonValue = Int(button.rawValue)
        switch action {
        case .press:
            guard buttonValue < 3, mouseMode.sendButtonPress() else { return false }
        case .release:
            guard buttonValue < 3, mouseMode.sendButtonRelease() else { return false }
        case .move:
            guard buttonValue <= 3,
                  button == .none ? mouseMode.sendMotionEvent() : mouseMode.sendButtonTracking()
            else { return false }
        case .wheel:
            guard buttonValue >= 4, mouseMode.sendButtonPress() else { return false }
        }
        // Motion with no button held is the one case that needs a Cb of 3, and
        // it is only unambiguous once the motion bit is set.
        let noButton = action == .move && button == .none
        var flags = encodeButton(button: noButton ? 0 : buttonValue, release: action == .release,
            shift: modifiers & 1 != 0, meta: modifiers & 2 != 0, control: modifiers & 4 != 0) & 255
        if action == .move { flags |= 32 }
        if noButton { flags |= 3 }
        sendMousePacket(buttonFlags: flags, release: action == .release,
                        originalButton: buttonValue, x: col, y: row,
                        pixelX: pixelX, pixelY: pixelY)
        return true
    }

    static let matchColorCache : [Int:Int] = [:]
    func matchColor (_ r1: Int, _ g1: Int, _ b1: Int) -> Int32
    {
        // TODO
        fatalError("Color matching is not implemented")
    }
    
    static let maximumTitleStackDepth = 64

    var terminalTitle: String = ""              // The Xterm terminal title
    var iconTitle: String = ""                  // The Xterm minimized window title
    var terminalTitleStack: [String] = []
    var terminalIconStack: [String] = []

    private static func pushTitleStack(_ stack: inout [String], value: String) {
        if stack.count >= maximumTitleStackDepth {
            stack.removeFirst(stack.count - maximumTitleStackDepth + 1)
        }
        stack.append(value)
    }
    
    public func setTitle (text: String)
    {
        terminalTitle = text
        tdel?.setTerminalTitle(source: self, title: text)
    }

    public func setIconTitle (text: String)
    {
        iconTitle = text
        tdel?.setTerminalIconTitle(source: self, title: text)
    }

    func reverseIndex ()
    {
        cursorStartsNewGrapheme = true
        let buffer = self.buffer
        restrictCursor()

        // When left/right margins are active, only scroll if cursor is within margins
        let canScroll = !marginMode || (buffer.x >= buffer.marginLeft && buffer.x <= buffer.marginRight)
        

        if buffer.y == buffer.scrollTop {
            if canScroll {
                // possibly move the code below to term.reverseScroll()
                // test: echo -ne '\e[1;1H\e[44m\eM\e[0m'
                // blankLine(true) is xterm/linux behavior
                let topRow = buffer.yBase + buffer.scrollTop
                let bottomRow = buffer.yBase + buffer.scrollBottom

                // Ensure the start index is within bounds to prevent crash (issue #256)
                // This can happen when the buffer has been trimmed and yBase is stale
                guard topRow < buffer.lines.count else {
                    print ("reverseIndex: start index \(topRow) >= lines.count \(buffer.lines.count), state: y=\(buffer.y) yBase=\(buffer.yBase) scrollTop=\(buffer.scrollTop) scrollBottom=\(buffer.scrollBottom) isAlternate=\(isCurrentBufferAlternate)")
                    return
                }

                let hasNarrowMargins = marginMode && (buffer.marginLeft > 0 || buffer.marginRight < cols - 1)

                if hasNarrowMargins {
                    // Do in-place reverse scrolling within margin columns only
                    let scrollRegionHeight = bottomRow - topRow + 1
                    let columnCount = buffer.marginRight - buffer.marginLeft + 1
                    let eraseBlank = currentEraseBlankCell

                    // Shift content down within the margin columns (reverse of scroll)
                    for i in stride(from: scrollRegionHeight - 1, through: 1, by: -1) {
                        let src = buffer.lines[topRow + i - 1]
                        let dst = buffer.lines[topRow + i]
                        dst.copyFrom(src, srcCol: buffer.marginLeft, dstCol: buffer.marginLeft, len: columnCount)
                        dst.isWrapped = false
                        buffer.clearImagesFromLine(at: topRow + i)
                        dst.renderMode = .single
                    }

                    // Clear the top row within the margin columns
                    let topLine = buffer.lines[topRow]
                    topLine.fill(with: eraseBlank,
                                 atCol: buffer.marginLeft, len: columnCount)
                    topLine.isWrapped = false
                    buffer.clearImagesFromLine(at: topRow)
                    topLine.renderMode = .single

                    selectionsInvalidateForColumnRestrictedScroll (top: topRow, bottom: bottomRow, left: buffer.marginLeft, right: buffer.marginRight)
                } else {
                    // Full-width scrolling - use original shiftElements approach
                    let scrollRegionHeight = buffer.scrollBottom - buffer.scrollTop
                    if !buffer.lines.shiftElements (start: topRow, count: scrollRegionHeight, offset: 1) {
                        print ("Assertion on reverseIndex, state was: y=\(buffer.y) scrollTop=\(buffer.scrollTop)  yDisp=\(buffer.yDisp) linesTop=\(buffer.linesTop) isAlternate=\(isCurrentBufferAlternate)")
                    }
                    buffer.lines[topRow] = buffer.getBlankLine(packedBlank: currentEraseBlankCell)

                    // Lines moved down in place; translate selections with them.
                    selectionsAdjustForInPlaceScroll (top: topRow, bottom: bottomRow, lines: -1)
                }
                if hasKittyPlacements {
                    scrollKittyPlacementsInMargins(
                        top: topRow,
                        bottom: bottomRow,
                        left: marginMode ? buffer.marginLeft : 0,
                        right: marginMode ? buffer.marginRight : cols - 1,
                        delta: 1)
                }
                refreshScrolledRegion(top: buffer.scrollTop, bottom: buffer.scrollBottom, canBlit: false)
            }
        } else if buffer.y > 0 {
            buffer.y -= 1
        }
    }
    
    /**
     * Provides a baseline set of environment variables that would be useful to run the terminal,
     * you can customzie these accordingly.
     * - Parameters:
     *  - termName: desired name for the terminal, if set to nil (the default), it sets it to xterm-256color
     *  - trueColor: if set to true, sets the COLORTERM variable to truecolor,
     * - Returns: an array of default environment variables that include TERM set to the specified value, or xterm-256color,
     * and if trueColor is true, COLORTERM=truecolor, the LANG=en_US.UTF-8 and it mirrors the currently set values
     * for LOGNAME, USER, DISPLAY, LC_TYPE, USER and HOME.
     */
    public static func getEnvironmentVariables (termName: String? = nil, trueColor: Bool = true) -> [String]
    {
        var l : [String] = []
        let t = termName == nil ? "xterm-256color" : termName!
        l.append ("TERM=\(t)")
        if trueColor {
            l.append ("COLORTERM=truecolor")
        }
        
        // Without this, tools like "vi" produce sequences that are not UTF-8 friendly
        l.append ("LANG=en_US.UTF-8")
#if !SWIFTTERM_EMBEDDED
        let env = ProcessInfo.processInfo.environment
        for x in ["LOGNAME", "USER", "DISPLAY", "LC_TYPE", "USER", "HOME" /* "PATH" */ ] {
            if env.keys.contains(x) {
                l.append ("\(x)=\(env[x]!)")
            }
        }
#endif
        return l
    }
    
    /// Specified the kind of buffer is being requested from the terminal
    public enum BufferKind: Sendable {
        /// The currently active buffer (can be either normal or alt)
        case active
        /// The normal buffer, regardless of which buffer is active
        case normal
        /// The alternate buffer, regardless of which buffer is active
        case alt
    }

    /// Location type for link lookup requests.
    public enum LinkLookupLocation: Sendable {
        /// Buffer coordinates (absolute row/col in the active display buffer).
        case buffer(Position)
        /// Screen coordinates (row/col relative to the visible viewport).
        case screen(Position)
    }

    /// Link lookup behavior for explicit hyperlinks and implicit detection.
    public enum LinkLookupMode: Sendable {
        /// Only look for explicit hyperlink payloads.
        case explicitOnly
        /// Look for explicit hyperlinks first, then fall back to implicit detection.
        case explicitAndImplicit
    }

    struct LinkMatch: Sendable {
        struct RowRange: Equatable, Sendable {
            let row: Int
            let range: Range<Int>
        }

        let text: String
        let row: Int
        let range: Range<Int>
        let isExplicit: Bool
        let rowRanges: [RowRange]
    }

    func bufferFromKind (kind: BufferKind) -> Buffer
    {
        switch kind {
        case .active:
            return buffer
        case .normal:
            return normalBuffer
        case .alt:
            return altBuffer
        }
    }
    
#if SWIFTTERM_EMBEDDED
    public func getBufferAsData(kind: BufferKind = .active) -> TerminalData {
        var result: [UInt8] = []
        let b = bufferFromKind(kind: kind)
        for row in 0..<b.lines.count {
            let str = translateBufferLineToString(buffer: b, line: row, start: 0, end: -1)
            result.append(contentsOf: str.utf8)
            result.append(10)
        }
        return result
    }
#else
    /// Returns the contents of the specified terminal buffer encoded as UTF8 in the provided Data buffer
    /// - Parameter kind: which buffer to retrive the data for
    /// - Parameter encoding: which encoding to use for the returned value, defaults to utf8
    public func getBufferAsData (kind: BufferKind = .active, encoding: String.Encoding = .utf8) -> Data
    {
        var result = Data()
        
        let b = bufferFromKind(kind: kind)
        let newLine = Data([10])
        for row in 0..<b.lines.count {
            let str = translateBufferLineToString (buffer: b, line: row, start: 0, end: -1)
            if let encoded = str.data(using: encoding) {
                result.append (encoded)
                result.append (newLine)
            }
        }
        return result
    }
#endif
    
    /// Returns the text between the specified range
    ///
    public func getText (start: Position, end: Position) -> String
    {
        getText(start: start, end: end, buffer: buffer)
    }

    /// Returns a hyperlink or implicit link at the provided location.
    public func link(at location: LinkLookupLocation, mode: LinkLookupMode) -> String?
    {
        return linkMatch(at: location, mode: mode)?.text
    }

    func getDisplayText (start: Position, end: Position) -> String
    {
        getText(start: start, end: end, buffer: displayBuffer)
    }

    func linkMatch(at location: LinkLookupLocation, mode: LinkLookupMode) -> LinkMatch?
    {
        let buffer = displayBuffer
        guard let position = resolveLinkLocation(location, in: buffer) else {
            return nil
        }

        if let explicit = explicitLinkMatch(at: position, in: buffer) {
            return explicit
        }

        switch mode {
        case .explicitOnly:
            return nil
        case .explicitAndImplicit:
            return implicitLinkMatch(at: position, in: buffer)
        }
    }

    private func resolveLinkLocation(_ location: LinkLookupLocation, in buffer: Buffer) -> Position?
    {
        let pos: Position
        switch location {
        case .buffer(let position):
            pos = position
        case .screen(let position):
            pos = Position(col: position.col, row: position.row + buffer.yDisp)
        }

        if buffer.lines.isEmpty {
            return nil
        }
        let row = max(0, min(pos.row, buffer.lines.count - 1))
        let col = max(0, min(pos.col, cols - 1))
        return Position(col: col, row: row)
    }

    private func explicitLink(at position: Position, in buffer: Buffer) -> String?
    {
        guard enableOsc8Hyperlinks else { return nil }
        let line = buffer.lines[position.row]
        guard let payload = stringPayload(from: line.packedView(at: position.col)) else {
            return nil
        }
        return parseHyperlinkPayload(payload)
    }

    private func parseHyperlinkPayload(_ payload: String) -> String?
    {
        let split = payload.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false)
        guard split.count > 1, !split[1].isEmpty else {
            return nil
        }
        return String(split[1])
    }

    private func stringPayload(from cell: PackedCellView) -> String? {
#if SWIFTTERM_EMBEDDED
        return cell.getPayload()
#else
        return cell.getPayload() as? String
#endif
    }

    private func explicitLinkMatch(at position: Position, in buffer: Buffer) -> LinkMatch?
    {
        guard enableOsc8Hyperlinks else { return nil }
        guard let payloadToken = payloadCode(at: position, in: buffer) else {
            return nil
        }
        let line = buffer.lines[position.row]
        let lineLimit = min(cols, line.count)
        guard lineLimit > 0 else {
            return nil
        }
        var start = position.col
        while start > 0 && payloadCode(at: Position(col: start - 1, row: position.row), in: buffer) == payloadToken {
            start -= 1
        }
        var end = position.col
        while end < lineLimit && payloadCode(at: Position(col: end, row: position.row), in: buffer) == payloadToken {
            end += 1
        }
        guard start < end else {
            return nil
        }
        let rawPayload = stringPayload(from: line.packedView(at: position.col))
            ?? stringPayload(from: line.packedView(at: max(0, position.col - 1)))
        guard let payload = rawPayload, let url = parseHyperlinkPayload(payload) else {
            return nil
        }
        return LinkMatch(
            text: url,
            row: position.row,
            range: start..<end,
            isExplicit: true,
            rowRanges: [.init(row: position.row, range: start..<end)]
        )
    }

    private func implicitLinkMatch(at position: Position, in buffer: Buffer) -> LinkMatch?
    {
#if SWIFTTERM_EMBEDDED
        return nil
#else
        guard let lineMap = buildGhosttyImplicitLineMap(at: position, in: buffer) else {
            return nil
        }
        guard let regex = Self.ghosttyImplicitLinkRegex else {
            return nil
        }

        // Only a match over the target's characters can be its link. Find
        // where they sit once and pass over every other match before
        // measuring it: measuring each match from the line's start made a
        // long line full of links quadratic.
        let isTarget = { (cell: GhosttyImplicitCellRef) in
            cell.row == lineMap.targetRow && lineMap.targetCol >= cell.col
                && lineMap.targetCol < cell.col + max(1, cell.width)
        }
        // A combining mark can join the character before it, leaving the text
        // shorter than its cells; a target past the text's end has no match.
        guard let firstTarget = lineMap.cells.firstIndex(where: isTarget),
              let lastTarget = lineMap.cells.lastIndex(where: isTarget),
              let firstTargetIndex = lineMap.text.index(lineMap.text.startIndex, offsetBy: firstTarget,
                                                        limitedBy: lineMap.text.endIndex),
              let lastTargetIndex = lineMap.text.index(firstTargetIndex, offsetBy: lastTarget - firstTarget,
                                                       limitedBy: lineMap.text.endIndex) else {
            return nil
        }

        let matches = Self.ghosttyImplicitLinkMatches(in: lineMap.text, using: regex)
        for match in matches {
            guard match.range.length > 0,
                  let textRange = Range(match.range, in: lineMap.text)
            else {
                continue
            }
            if textRange.lowerBound > lastTargetIndex {
                break
            }
            if textRange.upperBound <= firstTargetIndex || suppressGhosttyLikeMatch(textRange, in: lineMap.text) {
                continue
            }

#if DEBUG
            testingImplicitLinkCandidates &+= 1
#endif
            let startOffset = lineMap.text.distance(from: lineMap.text.startIndex, to: textRange.lowerBound)
            let endOffset = lineMap.text.distance(from: lineMap.text.startIndex, to: textRange.upperBound)
            guard startOffset < lineMap.cells.count else {
                continue
            }
            let boundedEndOffset = min(endOffset, lineMap.cells.count)
            guard boundedEndOffset > startOffset else {
                continue
            }

            var containsTarget = false
            var rowStart: Int?
            var rowEnd: Int?
            var rowBounds: [Int: (start: Int, end: Int)] = [:]
            for idx in startOffset..<boundedEndOffset {
                let cell = lineMap.cells[idx]
                let cellEnd = cell.col + max(1, cell.width)

                if var bounds = rowBounds[cell.row] {
                    bounds.start = min(bounds.start, cell.col)
                    bounds.end = max(bounds.end, cellEnd)
                    rowBounds[cell.row] = bounds
                } else {
                    rowBounds[cell.row] = (start: cell.col, end: cellEnd)
                }

                if cell.row == lineMap.targetRow {
                    rowStart = min(rowStart ?? cell.col, cell.col)
                    rowEnd = max(rowEnd ?? cellEnd, cellEnd)
                    if lineMap.targetCol >= cell.col && lineMap.targetCol < cellEnd {
                        containsTarget = true
                    }
                }
            }
            guard containsTarget,
                  let rowStart,
                  let rowEnd,
                  rowStart < rowEnd
            else {
                continue
            }

            let rowRanges = rowBounds
                .keys
                .sorted()
                .compactMap { row -> LinkMatch.RowRange? in
                    guard let bounds = rowBounds[row], bounds.start < bounds.end else {
                        return nil
                    }
                    return .init(row: row, range: bounds.start..<bounds.end)
                }

            return LinkMatch(
                text: String(lineMap.text[textRange]),
                row: lineMap.targetRow,
                range: rowStart..<rowEnd,
                isExplicit: false,
                rowRanges: rowRanges
            )
        }
        return nil
#endif
    }

    private func payloadCode(at position: Position, in buffer: Buffer) -> UInt16?
    {
        guard position.row >= 0 && position.row < buffer.lines.count else {
            return nil
        }
        let line = buffer.lines[position.row]
        let lineLimit = min(cols, line.count)
        guard lineLimit > 0 else {
            return nil
        }
        let col = max(0, min(position.col, lineLimit - 1))
        let cell = line.packedCell(at: col)
        if cell.hasPayload {
            return cell.payloadCode
        }
        if isWideTail(line, col: col) {
            let base = line.packedCell(at: col - 1)
            if base.hasPayload {
                return base.payloadCode
            }
        }
        return nil
    }

    /// The tail cell of a wide character. It has no text, no payload, and
    /// no role of its own.
    @inline(__always)
    private func isWideTail(_ line: BufferLine, col: Int) -> Bool
    {
        col > 0 && line.packedCode(at: col) == 0 && line.packedWidth(at: col - 1) == 2
    }

#if !SWIFTTERM_EMBEDDED
    private struct GhosttyImplicitCellRef: Sendable {
        let row: Int
        let col: Int
        let width: Int
    }

    private struct GhosttyImplicitLineMap: Sendable {
        let text: String
        let cells: [GhosttyImplicitCellRef]
        let targetRow: Int
        let targetCol: Int
    }

    private static let ghosttyImplicitURLSchemes = #"https?://|mailto:|ftp://|file:|ssh:|git://|ssh://|tel:|magnet:|ipfs://|ipns://|gemini://|gopher://|news:"#
    private static let ghosttyImplicitPathCharacters = #"[\w\-.~:\/?#@!$&*+;=%]"#

    private static let ghosttyImplicitDirectPrefixRegex = try? NSRegularExpression(
        pattern: ghosttyImplicitURLSchemes + #"|\.\.?/|(?<!\w)~/|(?<![\w~/])/(?!/)"#)
    private static let ghosttyImplicitPathTokenRegex = try? NSRegularExpression(
        pattern: ghosttyImplicitPathCharacters + "+")
    private static let ghosttyImplicitComponentRegex = try? NSRegularExpression(
        pattern: #"[.-]*(\w[\w.-]*)|[.-]+"#)
    private static let ghosttyImplicitDottedComponentRegex = try? NSRegularExpression(pattern: #"\.\w"#)
    private static let ghosttyImplicitEnvironmentRegex = try? NSRegularExpression(
        pattern: #"(?<!\w)\$[A-Za-z_]\w*/"#)

    // An unanchored search retries the path prefix and dotted-path lookahead
    // at every character. A long word, or a long sequence of undotted path
    // components, therefore takes quadratic time even when there is no link.
    // Scan possible starts first, then apply the unchanged grammar only there.
    private static func ghosttyImplicitLinkMatches(in text: String, using regex: NSRegularExpression) -> [NSTextCheckingResult]
    {
        guard let directPrefixRegex = ghosttyImplicitDirectPrefixRegex,
              let pathTokenRegex = ghosttyImplicitPathTokenRegex,
              let componentRegex = ghosttyImplicitComponentRegex,
              let dottedComponentRegex = ghosttyImplicitDottedComponentRegex,
              let environmentRegex = ghosttyImplicitEnvironmentRegex else {
            return []
        }
        let string = text as NSString
        let fullRange = NSRange(location: 0, length: string.length)
        var starts = Set<Int>()
        directPrefixRegex.enumerateMatches(in: text, range: fullRange) { match, _, _ in
            if let match {
                starts.insert(match.range.location)
            }
        }

        // Cache the last dot in each run of path characters. Testing the
        // dotted-path lookahead afresh for every component would be quadratic.
        // Use literal search: a dot followed by a combining mark is still a dot
        // to ICU, whereas NSString's default search uses canonical equivalence.
        let tokens = pathTokenRegex.matches(in: text, range: fullRange).map { match in
            (range: match.range, lastDot: string.range(of: ".", options: [.literal, .backwards], range: match.range).location)
        }
        let environments = environmentRegex.matches(in: text, range: fullRange)
        var tokenIndex = 0
        var environmentIndex = 0
        var previousComponentEnd = -1
        var chainStart = 0
        func addEnvironments(before location: Int) {
            while environmentIndex < environments.count && environments[environmentIndex].range.location < location {
                let start = environments[environmentIndex].range.location
                // All contiguous components before $NAME/ belong to the same
                // prefix. Try the earliest start once, rather than every suffix
                // of a/a/.../$NAME/ when the required body is missing.
                starts.insert(previousComponentEnd == start ? chainStart : start)
                starts.insert(start)
                environmentIndex += 1
            }
        }
        componentRegex.enumerateMatches(in: text, range: fullRange) { match, _, _ in
            guard let match else { return }
            addEnvironments(before: match.range.location)
            guard NSMaxRange(match.range) < string.length,
                  string.character(at: NSMaxRange(match.range)) == 47, // "/"
                  match.range(at: 1).location != NSNotFound else { return }

            // Within a maximal component all later word starts share the same
            // slash and body. Keep its first word, and its first .word start,
            // to preserve the earliest match without retrying each suffix.
            let start = match.range(at: 1).location
            if previousComponentEnd != start {
                chainStart = start
            }
            previousComponentEnd = NSMaxRange(match.range) + 1
            while tokenIndex < tokens.count && NSMaxRange(tokens[tokenIndex].range) <= start {
                tokenIndex += 1
            }
            if tokenIndex < tokens.count {
                let lastDot = tokens[tokenIndex].lastDot
                if lastDot != NSNotFound && lastDot >= start {
                    starts.insert(start)
                }
            }
            if string.range(of: ".", options: .literal, range: match.range).location != NSNotFound,
               let dotted = dottedComponentRegex.firstMatch(in: text, range: match.range) {
                starts.insert(dotted.range.location)
            }
        }
        addEnvironments(before: string.length)

        var matches: [NSTextCheckingResult] = []
        var previousMatchEnd = 0
        for start in starts.sorted() where start >= previousMatchEnd {
            let range = NSRange(location: start, length: string.length - start)
            // Transparent bounds preserve lookbehinds at a candidate's start.
            if let match = regex.firstMatch(in: text, options: [.anchored, .withTransparentBounds], range: range) {
                matches.append(match)
                previousMatchEnd = NSMaxRange(match.range)
            }
        }
        return matches
    }

#if DEBUG
    /// Match ranges from the candidate-start search and from one unanchored
    /// search with the same regex. The two must be equal: the candidate
    /// scanner copies the regex's prefix grammar, and a test compares them
    /// so that a change to one side cannot silently drop links.
    static func testingImplicitLinkMatchRanges(in text: String) -> (candidates: [NSRange], unanchored: [NSRange])
    {
        guard let regex = ghosttyImplicitLinkRegex else {
            return ([], [])
        }
        let fullRange = NSRange(location: 0, length: (text as NSString).length)
        let candidates = ghosttyImplicitLinkMatches(in: text, using: regex).map(\.range)
        let unanchored = regex.matches(in: text, range: fullRange).map(\.range)
        return (candidates, unanchored)
    }
#endif

    // Ghostty-style URL/path pattern adapted for ICU regex.
    // Oniguruma uses a variable-length lookbehind in one branch; we keep
    // compatibility by applying an equivalent post-match suppression rule.
    private static let ghosttyImplicitLinkRegex: NSRegularExpression? = {
        let urlSchemes = ghosttyImplicitURLSchemes
        // NOTE: this used to be `\[[:0-9a-fA-F]+(?:[:0-9a-fA-F]*)+\]`. That inner `(?:X*)+` is a
        // classic catastrophic-backtracking construct: on input that opens a bracket but never
        // closes it (e.g. `https://[aaaaaaaa...`), ICU explores exponentially many ways to split
        // the run before failing. Measured on the unmodified pattern: 33 chars -> 2.7s,
        // 37 chars -> 23s, 41 chars -> 297s, all on the main thread. The nested quantifier is
        // also redundant -- `X+(?:X*)+` accepts exactly the same language as `X+` -- so removing
        // it is behaviour-preserving. Same inputs now complete in under a millisecond.
        let ipv6URLPattern = #"(?:\[[:0-9a-fA-F]+\](?::[0-9]+)?)"#
        let schemeURLChars = #"[\w\-.~:/?#@!$&*+,;=%]"#
        let pathChars = ghosttyImplicitPathCharacters
        let noTrailingPunctuation = #"(?<![,.])"#
        let noTrailingColon = #"(?<!:)"#
        let dottedPathLookahead = #"(?=[\w\-.~:\/?#@!$&*+;=%]*\.)"#
        let nonDottedPathLookahead = #"(?![\w\-.~:\/?#@!$&*+;=%]*\.)"#
        let dottedPathSpaceSegments = #"(?:(?<!:) (?!\w+:\/\/)(?!\.{0,2}\/)(?!~\/)[\w\-.~:\/?#@!$&*+;=%]*[\/.])*"#
        let anyPathSpaceSegments = #"(?:(?<!:) (?!\w+:\/\/)(?!\.{0,2}\/)(?!~\/)[\w\-.~:\/?#@!$&*+;=%]+)*"#

        // The body used to be `(?:IPV6|CHARS+SUFFIX?)+`: a `+` nested directly inside a `+`, so a
        // run of N body characters could be split across iterations in exponentially many ways.
        // Normally ICU exits early, because `(?<![,.])` only rejects an end position whose
        // preceding character is `.` or `,` -- backing off one character succeeds. But when the
        // match ends in a *run* of `.`/`,` (a URL followed by an ellipsis, dot leaders, or empty
        // CSV fields) every end position fails and the full 2^N enumeration is forced:
        // `https://example.com/a/b/c` + 17 dots (42 chars) blocked the main thread for 1.4s, each
        // extra dot multiplying the time by ~2.6.
        //
        // Consuming one token per iteration removes the ambiguity entirely. A token is either an
        // IPv6 literal or one URL character with its optional bracketed suffix. This keeps a
        // suffix attached to a URL character and prevents an IPv6 literal with a port from
        // absorbing following bracketed text.
        let bracketedWordSuffix = #"(?:[\(\[]\w*[\)\]])"#
        let schemeURLToken =
            "(?:" + ipv6URLPattern + "|" +
            schemeURLChars + "(?:" + bracketedWordSuffix + ")?)"
        let schemeURLBranch =
            "(?:" + urlSchemes + ")" +
            schemeURLToken + "+" +
            noTrailingPunctuation

        let rootedOrRelativePathPrefix = #"(?:\.\.\/|\.\/|(?<!\w)~\/|(?:[\w][\w\-.]*\/)*(?<!\w)\$[A-Za-z_]\w*\/|\.[\w][\w\-.]*\/|(?<![\w~\/])\/(?!\/))"#
        let rootedOrRelativePathBranch =
            rootedOrRelativePathPrefix +
            "(?:" +
            dottedPathLookahead +
            pathChars + "+" +
            dottedPathSpaceSegments +
            noTrailingColon +
            "|" +
            nonDottedPathLookahead +
            pathChars + "+" +
            anyPathSpaceSegments +
            noTrailingColon +
            ")"

        // Ghostty uses (?<!\$\d*) here, which is unsupported by ICU.
        // We enforce the same intent by skipping any match preceded by '$'.
        let bareRelativePathPrefix = #"(?<!\w)[\w][\w\-.]*\/"#
        let bareRelativePathBranch =
            dottedPathLookahead +
            bareRelativePathPrefix +
            pathChars + "+" +
            dottedPathSpaceSegments +
            noTrailingColon

        let regex = schemeURLBranch + "|" + rootedOrRelativePathBranch + "|" + bareRelativePathBranch
        return try? NSRegularExpression(pattern: regex, options: [])
    }()

    /// The OSC 133 role of a cell as Ghostty's `selectLine` compares it:
    /// output, prompt, or input. A cell with no role is output, so text
    /// from a shell that does not send OSC 133 has one role only.
    @inline(__always)
    private static func implicitLinkRole(_ cell: PackedCell) -> UInt8
    {
        switch cell.semanticContentCode {
        case 1...4: return 1
        case 5: return 2
        default: return 0
        }
    }

    /// Builds the text that implicit link lookup searches, and the cell of
    /// each character, for the logical line that contains `position`.
    ///
    /// This is Ghostty's `selectLine` and `selectionStringMap` for a link
    /// (`Surface.linkAtPin`). The logical line crosses only a recorded
    /// automatic wrap at the last column of the screen. A hard line break,
    /// a row that a program draws with cursor movement, and a wrap at an
    /// internal right margin each end the line. The shape of the text does
    /// not join rows. The line also ends where the OSC 133 role of the
    /// cells changes.
    ///
    /// Each row gives its cells up to the last cell that has a character.
    /// Spaces are characters, so they stay and they are a link boundary. A
    /// row before a recorded wrap had a character in the last column when
    /// the wrap occurred. Blank cells at its end are thus not text: they
    /// are the cell that a wide character did not fit in (Ghostty's spacer
    /// head, with or without a background color), or cells that a resize
    /// without reflow added.
    private func buildGhosttyImplicitLineMap(at position: Position, in buffer: Buffer) -> GhosttyImplicitLineMap?
    {
        guard position.row >= 0 && position.row < buffer.lines.count else {
            return nil
        }

        let targetRow = position.row
        let targetLine = buffer.lines[targetRow]
        let targetRawLimit = min(cols, targetLine.count)
        guard targetRawLimit > 0 else {
            return nil
        }

        var targetCol = max(0, min(position.col, targetRawLimit - 1))
        if isWideTail(targetLine, col: targetCol) {
            targetCol -= 1
        }

        // A buffer without reflow keeps the cells after a narrower width.
        // A row that has text there is cut on the screen, so its text does
        // not continue on the next row.
        let continues = { (row: Int) -> Bool in
            guard buffer.lines[row + 1].isScreenEdgeWrapped else { return false }
            let line = buffer.lines[row]
            return line.count <= self.cols || line.getTrimmedLength() <= self.cols
        }
        var startRow = targetRow
        while startRow > 0 && continues(startRow - 1) {
            startRow -= 1
        }
        var endRow = targetRow
        while endRow + 1 < buffer.lines.count && continues(endRow) {
            endRow += 1
        }

        // One pass over the rows. The role of each cell is kept, so that a
        // line with one role (the usual case) needs no second pass.
        var text = ""
        var cells: [GhosttyImplicitCellRef] = []
        var roles: [UInt8] = []
        cells.reserveCapacity((endRow - startRow + 1) * cols)
        roles.reserveCapacity((endRow - startRow + 1) * cols)
        var targetIndex: Int?
        var hasOneRole = true

        for row in startRow...endRow {
            let line = buffer.lines[row]
            let limit = min(min(cols, line.count), line.getTrimmedLength())
            var col = 0
            while col < limit {
                defer { col += 1 }
                if isWideTail(line, col: col) {
                    continue
                }
                let cell = line.packedView(at: col)
                var character = cell.getCharacter()
                if character == "\u{0}" {
                    character = " "
                }
                let role = Self.implicitLinkRole(line.packedCell(at: col))
                if let first = roles.first, first != role {
                    hasOneRole = false
                }
                if row == targetRow && col == targetCol {
                    targetIndex = cells.count
                }
                text.append(character)
                roles.append(role)
                cells.append(
                    GhosttyImplicitCellRef(
                        row: row,
                        col: col,
                        width: max(1, Int(cell.width))
                    )
                )
            }
        }

        // A target after the last character of its row has no text.
        guard let targetIndex else {
            return nil
        }

        if !hasOneRole {
            // Keep only the cells around the target that have its role.
            let role = roles[targetIndex]
            var first = targetIndex
            while first > 0 && roles[first - 1] == role {
                first -= 1
            }
            var end = targetIndex + 1
            while end < roles.count && roles[end] == role {
                end += 1
            }
            cells = Array(cells[first..<end])
            // Read the characters again. An offset into `text` is not a
            // cell index when a combining mark joined the character before
            // it.
            text = ""
            for cell in cells {
                let character = buffer.lines[cell.row].packedView(at: cell.col).getCharacter()
                text.append(character == "\u{0}" ? " " : character)
            }
        }

        return GhosttyImplicitLineMap(
            text: text,
            cells: cells,
            targetRow: targetRow,
            targetCol: targetCol
        )
    }

    private func suppressGhosttyLikeMatch(_ range: Range<String.Index>, in text: String) -> Bool
    {
        guard range.lowerBound > text.startIndex else {
            return false
        }
        return text[text.index(before: range.lowerBound)] == "$"
    }

#endif
    func getText (start: Position, end: Position, buffer: Buffer) -> String
    {
        let lines = getSelectedLines(p1: start, p2: end, buffer: buffer)
        if lines.count == 0 {
            return ""
        }
        var r = ""
        for line in lines {
            r += line.toString()
        }
        return r
    }

    // This version validates the input parameters
    func getSelectedLines(p1: Position, p2: Position, buffer: Buffer) -> [Line]
    {
        var start = p1
        var end = p2
        let b = buffer
        
        switch Position.compare (start, end) {
        case .equal:
            return []
        case .after:
            let tmp = start
            start = end
            end = tmp
        case .before:
            break
        }
        if start.row < 0 || start.row > b.lines.count {
            return []
        }
        
        if end.row >= b.lines.count {
            end.row = b.lines.count-1
        }
        return _getSelectedLines(start, end, buffer: buffer)
    }
    
    func _getSelectedLines(_ start: Position, _ end: Position, buffer: Buffer) -> [Line]
    {
        var lines: [Line] = []
        let buf = buffer
        var str = ""
        var currentLine = Line ()
        lines.append(currentLine)
        
        // keep a list of blank lines that we see. if we see content after a group
        // of blanks, add those blanks but skip all remaining / trailing blanks
        // these will be blank lines in the selected text output
        var blanks: [LineFragment] = []
        
        func addBlanks () {
            var lastLine = -1;
            for b in blanks {
                if lastLine != -1 && b.line != lastLine {
                    currentLine = Line ()
                    lines.append(currentLine)
                }
                
                lastLine = b.line
                currentLine.add(fragment: b)
            }
            blanks = []
        };
        
        // get the first line
        var bufferLine = buf.lines [start.row]
        if bufferLine.hasAnyContent() {
            let str: String = translateBufferLineToString (buffer: buf, line: start.row, start: start.col, end: start.row < end.row ? -1 : end.col)
            
            let fragment = LineFragment (text: str, line: start.row, location: start.col, length: str.count)
            currentLine.add (fragment: fragment)
        }
        
        // get the middle rows
        var line = start.row + 1
        var isWrapped = false
        while line < end.row {
            bufferLine = buffer.lines [line]
            isWrapped = bufferLine.isWrapped
            
            str = translateBufferLineToString (buffer: buf, line: line, start: 0, end: -1)
            
            if bufferLine.hasAnyContent () {
                // add previously gathered blank fragments
                addBlanks ()
                
                if !isWrapped {
                    // this line is not a wrapped line, so the
                    // prior line has a hard linefeed
                    // add a fragment to that line
                    currentLine.add (fragment: LineFragment.newLine (line: line - 1))
                    
                    // start a new line
                    currentLine = Line ()
                    lines.append(currentLine)
                }
                
                // add the text we found to the current line
                currentLine.add (fragment: LineFragment (text: str, line: line, location: 0, length: str.count))
            } else {
                // this line has no content, which means that it's a blank line inserted
                // somehow, or one of the trailing blank lines after the last actual content
                // make a note of the line
                // check that this line is a wrapped line, if so, add a line feed fragment
                if !isWrapped {
                    blanks.append (LineFragment.newLine (line: line - 1))
                }
                
                blanks.append(LineFragment (text: str, line: line, location: 0, length: str.count))
            }
            
            line += 1
        }
        
        // get the last row
        if end.row != start.row {
            bufferLine = buffer.lines [end.row]
            if bufferLine.hasAnyContent () {
                addBlanks ()
                
                isWrapped = bufferLine.isWrapped
                str = translateBufferLineToString (buffer: buf, line: end.row, start: 0, end: end.col)
                if !isWrapped {
                    currentLine.add(fragment: LineFragment.newLine (line: line - 1))
                    currentLine = Line ()
                    lines.append(currentLine)
                }
                
                currentLine.add (fragment: LineFragment (text: str, line: line, location: 0, length: str.count))
            }
        }
        return lines
    }
    
    func translateBufferLineToString (buffer: Buffer, line: Int, start: Int, end: Int) -> String
    {
        terminalReplacingNulls(buffer.translateBufferLineToString(lineIndex: line, trimRight: true, startCol: start, endCol: end, skipNullCellsFollowingWide: true, textProvider: { self.getText(for: $0) }))
    }

    // Stored properties added after the hot fields are declared last, so that
    // they do not move the offsets the parse and render paths touch.

    /// Whether the running application subscribed to terminal visibility reports.
    public private(set) var visibilityReportsEnabled: Bool = false

    /// The host-owned visibility state. RIS preserves this value.
    public private(set) var reportedVisibility: TerminalVisibility = .potentiallyVisible

    /// Whether the running application subscribed to in-band size reports.
    public private(set) var inBandSizeReportsEnabled: Bool = false

    /// Whether DEC private mode 5522 is stored as set.
    public private(set) var kittyPasteEventsEnabled: Bool = false

    /// The last complete pixel layout committed by the host. RIS preserves this value.
    public private(set) var pixelGeometry: TerminalPixelGeometry?

    /// The screen rows at the last `clearUpdateRange()`. The update ranges
    /// add the rows that changed after that call. This field is the last
    /// one, so it does not move the offsets of the hot fields.
    private let lineChanges = LineChangeTracker()

#if !SWIFTTERM_EMBEDDED
    private var kittyClipboardProtocol: KittyClipboardProtocol?

    /// Paste-token source. Tests replace it to model an entropy failure.
    var kittyClipboardTokenGenerator: @Sendable () -> String? = {
        KittyClipboardTokenGenerator.generate()
    }

    /// Monotonic nanosecond clock used for paste-token expiry. Tests replace it.
    var kittyClipboardClock: @Sendable () -> UInt64 = {
        TerminalEventTime.now().uptimeNanoseconds
    }
#endif
}

#if !SWIFTTERM_EMBEDDED
/// Terminal used by the built-in Apple views.
///
/// The public delegate does not expose view-only scroll events. This subclass
/// sends one combined event to its owner after each feed.
final class ViewTerminal: Terminal {
    private let scrollHandler: (Terminal) -> Void
    private let synchronizedOutputWatchdogHandler: @Sendable (Bool, UInt64) -> Void

    init (
        delegate: TerminalDelegate,
        options: TerminalOptions = TerminalOptions.default,
        synchronizedOutputWatchdogHandler: @escaping @Sendable (Bool, UInt64) -> Void,
        scrollHandler: @escaping (Terminal) -> Void
    ) {
        self.synchronizedOutputWatchdogHandler = synchronizedOutputWatchdogHandler
        self.scrollHandler = scrollHandler
        super.init(delegate: delegate, options: options)
    }

    override func applySynchronizedOutputWatchdog(active: Bool, generation: UInt64) {
        synchronizedOutputWatchdogHandler(active, generation)
    }

    override func scrollPositionChanged ()
    {
        scrollHandler(self)
    }
}
#endif

// Default implementations
public extension TerminalDelegate {
    func supportsMousePointerShape(source: Terminal, shape: MousePointerShape) -> Bool { false }

    func mousePointerShapeChanged(source: Terminal) {}

    func clipboardReadRequest(source: Terminal, selection: String) -> Bool { false }

    func cursorStyleChanged (source: Terminal, newStyle: CursorStyle)
    {
        // Do nothing
    }
    
    func setTerminalTitle (source: Terminal, title: String) {
        // Do nothing
    }

    func setTerminalIconTitle (source: Terminal, title: String) {
        // nothing
    }
    
    func bufferActivated(source: Terminal) {
        // nothing
    }

    func synchronizedOutputChanged(source: Terminal, active: Bool) {
        // nothing
    }
    
    func windowCommand(source: Terminal, command: Terminal.WindowManipulationCommand) -> [UInt8]? {
        // no special handling
        return nil
    }
    
    func sizeChanged(source: Terminal) {
        // nothing
    }
    
    func bell (source: Terminal){
        // nothing
    }
    
    func isProcessTrusted (source: Terminal) -> Bool {
        return true
    }
    
    func selectionChanged (source: Terminal){
        // nothing
    }
    
    func showCursor(source: Terminal) {
        // nothing
    }

    func hideCursor(source: Terminal) {
        // nothing
    }

    func mouseModeChanged(source: Terminal) {
    }

    func cellSizeInPixels(source: Terminal) -> (width: Int, height: Int)? {
        return nil
    }
    
    func hostCurrentDirectoryUpdated (source: Terminal) {
    }
    
    func hostCurrentDocumentUpdated (source: Terminal) {
    }
    
    func colorChanged (source: Terminal, idx: Int?) {
        
    }
    
    func getColors (source: Terminal) -> (foreground: Color, background: Color)
    {
        return (source.foregroundColor, source.backgroundColor)
    }
    
    func setForegroundColor (source: Terminal, color: Color)
    {
        source.foregroundColor = color
    }
    
    func setBackgroundColor (source: Terminal, color: Color)
    {
        source.backgroundColor = color
    }
    
    func setCursorColor (source: Terminal, color: Color?)
    {
        source.cursorColor = color
    }
    
    func iTermContent (source: Terminal, content: ArraySlice<UInt8>) {
    }
    
    func scheduleSynchronizedOutputTimeout(source: Terminal, afterMilliseconds: UInt32) {}

    func clipboardCopy(source: Terminal, content: TerminalData) {
    }
    
    func clipboardRead(source: Terminal) -> TerminalData? {
        return nil
    }

    func terminalControlBytesForPaste(source: Terminal) -> Set<UInt8> {
        TerminalPasteControls.approximateTerminalControlBytes
    }

#if !SWIFTTERM_EMBEDDED
    func kittyClipboardCapabilities(source: Terminal) -> KittyClipboardCapabilities {
        []
    }

    func kittyClipboardSendPasteEvent(source: Terminal, data: ArraySlice<UInt8>) -> Bool {
        send(source: source, data: data)
        return true
    }

    @discardableResult
    func kittyClipboardAvailableMimeTypes(
        source: Terminal,
        location: KittyClipboardLocation,
        completion: @escaping @Sendable ([String]?) -> Void
    ) -> Bool {
        false
    }

    @discardableResult
    func kittyClipboardRead(
        source: Terminal,
        location: KittyClipboardLocation,
        mimeType: String,
        completion: @escaping @Sendable (KittyClipboardReadResult) -> Void
    ) -> Bool {
        false
    }

    @discardableResult
    func kittyClipboardWrite(
        source: Terminal,
        location: KittyClipboardLocation,
        content: KittyClipboardWriteContent,
        completion: @escaping @Sendable (KittyClipboardWriteResult) -> Void
    ) -> Bool {
        false
    }

    @discardableResult
    func kittyClipboardRequestPermission(
        source: Terminal,
        request: KittyClipboardPermissionRequest,
        completion: @escaping @Sendable (KittyClipboardPermissionResult) -> Void
    ) -> Bool {
        false
    }
#endif
    
    func notify(source: Terminal, title: String, body: String) {
    }

    func progressReport(source: Terminal, report: Terminal.ProgressReport) {
    }

    func programStatusChanged(source: Terminal, records: [TerminalProgramStatus]) {
    }
    
    func createImageFromBitmap (source: Terminal, bytes: inout [UInt8], width: Int, height: Int){
    }

    func createImage (source: Terminal, data: TerminalData, width: ImageSizeRequest, height: ImageSizeRequest, preserveAspectRatio: Bool) {
    }    
}

// MARK: - TerminalStateSnapshot Capture & Restore

#if !SWIFTTERM_EMBEDDED
extension Terminal {
    /// Captures a complete, lossless snapshot of this terminal's emulator state
    /// under ``terminalLock``.
    ///
    /// Do not call this method while already holding ``terminalLock`` or from
    /// a ``TerminalDelegate`` callback.
    public func captureStateSnapshot() -> TerminalStateSnapshot {
        terminalLock.withLock { captureStateSnapshotLocked() }
    }

    /// Captures a complete, lossless snapshot of this terminal's emulator state.
    /// Caller must hold ``terminalLock``.
    public func captureStateSnapshotLocked() -> TerminalStateSnapshot {
        terminalLock.preconditionLocked()

        var styles: [Attribute] = [CharData.defaultAttr]
        var styleMap: [UInt16: UInt16] = [0: 0]
        var graphemes: [[UInt32]] = []
        var graphemeMap: [UInt32: UInt32] = [:]
        var hyperlinks: [String] = []
        var hyperlinkByCode: [UInt16: UInt16] = [:]
        var hyperlinkByString: [String: UInt16] = [:]

        func remapCell(_ cell: PackedCell, arena: CellArena) -> UInt64 {
            let tag = cell.contentTag
            var newContent = cell.content
            var newStyleID = cell.styleID
            var newPayloadCode: UInt16 = 0

            if tag == .codepoint || tag == .grapheme {
                if let mapped = styleMap[cell.styleID] {
                    newStyleID = mapped
                } else {
                    let attr = arena.attribute(for: cell.styleID)
                    let idx = UInt16(styles.count)
                    styles.append(attr)
                    styleMap[cell.styleID] = idx
                    newStyleID = idx
                }
            }

            if tag == .grapheme {
                if let mapped = graphemeMap[cell.content] {
                    newContent = mapped
                } else if let scalars = arena.grapheme(for: cell.content), !scalars.isEmpty {
                    graphemes.append(scalars)
                    let idx = UInt32(graphemes.count)
                    graphemeMap[cell.content] = idx
                    newContent = idx
                } else {
                    // Fallback to U+FFFD if an invalid grapheme ID is ever encountered.
                    return PackedCell.makeUnchecked(
                        contentTag: .codepoint,
                        content: 0xfffd,
                        styleID: newStyleID,
                        widthState: cell.widthState,
                        isProtected: cell.isProtected,
                        payloadCode: 0,
                        semanticContentCode: cell.semanticContentCode
                    ).rawValue
                }
            }

            let rawPayload = cell.payloadCode
            if rawPayload != 0 {
                if let mapped = hyperlinkByCode[rawPayload] {
                    newPayloadCode = mapped
                } else if let str = TinyAtom.stored(code: rawPayload).target as? String {
                    if let existing = hyperlinkByString[str] {
                        hyperlinkByCode[rawPayload] = existing
                        newPayloadCode = existing
                    } else if hyperlinks.count < Int(UInt16.max) {
                        hyperlinks.append(str)
                        let idx = UInt16(hyperlinks.count)
                        hyperlinkByString[str] = idx
                        hyperlinkByCode[rawPayload] = idx
                        newPayloadCode = idx
                    }
                }
            }

            return PackedCell.makeUnchecked(
                contentTag: tag,
                content: newContent,
                styleID: newStyleID,
                widthState: cell.widthState,
                isProtected: cell.isProtected,
                payloadCode: newPayloadCode,
                semanticContentCode: cell.semanticContentCode
            ).rawValue
        }

        var inlineImages: [TerminalStateSnapshot.InlineImageAssetSnapshot] = []
        var inlineImageByKey: [ObjectIdentifier: UInt32] = [:]
        var usedInlineImageIDs: Set<UInt32> = []
        var nextSyntheticImageID: UInt32 = 1

        func internInlineImage(_ record: SnapshotInlineImageRecord) -> UInt32? {
            if let existing = inlineImageByKey[record.assetKey] {
                return existing
            }
            guard inlineImages.count < TerminalStateSnapshot.Limits.maxInlineImageAssets else {
                return nil
            }
            let assetID: UInt32
            if record.id != 0 && !usedInlineImageIDs.contains(record.id) {
                assetID = record.id
            } else {
                while nextSyntheticImageID == 0 || usedInlineImageIDs.contains(nextSyntheticImageID) {
                    nextSyntheticImageID &+= 1
                }
                assetID = nextSyntheticImageID
                nextSyntheticImageID &+= 1
            }
            usedInlineImageIDs.insert(assetID)
            let index = UInt32(inlineImages.count)
            inlineImages.append(TerminalStateSnapshot.InlineImageAssetSnapshot(
                id: assetID,
                width: record.pixelWidth,
                height: record.pixelHeight,
                rgba: record.rgba
            ))
            inlineImageByKey[record.assetKey] = index
            return index
        }

        func captureBuffer(_ buf: Buffer) -> TerminalStateSnapshot.BufferSnapshot {
            let lineCount = buf.lines.count
            var capturedLines: [TerminalStateSnapshot.LineSnapshot] = []
            capturedLines.reserveCapacity(lineCount)
            for idx in 0..<lineCount {
                let line = buf.lines[idx]
                let cellCount = line.count
                var runs: [TerminalStateSnapshot.CellRun] = []
                if cellCount > 0 {
                    var currentRaw = remapCell(line.packedCell(at: 0), arena: buf.cellArena)
                    var currentCount: UInt32 = 1
                    for col in 1..<cellCount {
                        let nextRaw = remapCell(line.packedCell(at: col), arena: buf.cellArena)
                        if nextRaw == currentRaw {
                            currentCount += 1
                        } else {
                            runs.append(TerminalStateSnapshot.CellRun(count: currentCount, rawCell: currentRaw))
                            currentRaw = nextRaw
                            currentCount = 1
                        }
                    }
                    runs.append(TerminalStateSnapshot.CellRun(count: currentCount, rawCell: currentRaw))
                }
                var capturedImages: [TerminalStateSnapshot.LineImageSnapshot] = []
                if let lineImages = line.images, !lineImages.isEmpty {
                    capturedImages.reserveCapacity(lineImages.count)
                    for img in lineImages {
                        guard let exportable = img as? SnapshotInlineImageExportable,
                              let record = exportable.snapshotInlineImageRecord(),
                              let assetIndex = internInlineImage(record) else {
                            continue
                        }
                        capturedImages.append(TerminalStateSnapshot.LineImageSnapshot(
                            assetIndex: assetIndex,
                            column: record.column,
                            width: record.width,
                            height: record.height,
                            sourceY: record.sourceY,
                            sourceHeight: record.sourceHeight
                        ))
                    }
                }
                capturedLines.append(TerminalStateSnapshot.LineSnapshot(
                    wrapCause: line.wrapCause,
                    bidiState: line.bidiState,
                    renderMode: line.renderMode,
                    semanticMarks: line.semanticMarks,
                    semanticHardContinuationGroup: line.semanticHardContinuationGroup,
                    cellCount: cellCount,
                    runs: runs,
                    images: capturedImages
                ))
            }

            return TerminalStateSnapshot.BufferSnapshot(
                cols: buf.cols,
                rows: buf.rows,
                hasScrollback: buf.hasScrollback,
                scrollback: buf.scrollback,
                linesTop: buf.linesTop,
                x: buf.x,
                y: buf.y,
                yBase: buf.yBase,
                yDisp: buf.yDisp,
                xDisp: buf.xDisp,
                xBase: buf.xBase,
                pendingWrap: buf.pendingWrap,
                scrollTop: buf.scrollTop,
                scrollBottom: buf.scrollBottom,
                marginLeft: buf.marginLeft,
                marginRight: buf.marginRight,
                tabStops: buf.tabStops,
                savedX: buf.savedX,
                savedY: buf.savedY,
                savedAttr: buf.savedAttr,
                savedCharsetKey: CharSets.key(for: buf.savedCharset),
                savedOriginMode: buf.savedOriginMode,
                savedMarginMode: buf.savedMarginMode,
                savedCharacterProtection: buf.savedCharacterProtection,
                savedPendingWrap: buf.savedPendingWrap,
                semanticContent: buf.semanticContent,
                semanticInput: buf.semanticInput,
                semanticClickMode: buf.semanticClickMode,
                semanticUsesSpecialCursorKeys: buf.semanticUsesSpecialCursorKeys,
                semanticGroupCounter: buf.semanticGroupCounterValue,
                activeSemanticGroupID: buf.activeSemanticGroupID,
                semanticPromptStartRowIndex: buf.semanticPromptStartRow,
                mousePointerShapes: buf.mousePointerShapes,
                lines: capturedLines
            )
        }

        func captureKittyScreen(_ screen: KittyGraphicsScreenState) -> TerminalStateSnapshot.KittyScreenSnapshot {
            let images = screen.imagesById.keys.sorted().compactMap { id -> TerminalStateSnapshot.KittyImageSnapshot? in
                guard let img = screen.imagesById[id] else { return nil }
                let (rgba, width, height): ([UInt8], Int, Int)
                switch img.payload {
                case .rgba(let bytes, let w, let h):
                    (rgba, width, height) = (bytes, w, h)
                }
                let animSnap: TerminalStateSnapshot.KittyAnimationSnapshot? = img.animation.map { anim in
                    let playbackRaw: UInt8
                    switch anim.playbackState {
                    case .stopped: playbackRaw = 0
                    case .runningWait: playbackRaw = 1
                    case .running: playbackRaw = 2
                    }
                    return TerminalStateSnapshot.KittyAnimationSnapshot(
                        frames: anim.frames.map {
                            TerminalStateSnapshot.KittyAnimationFrameSnapshot(rgba: $0.rgba, gapMilliseconds: $0.gapMilliseconds)
                        },
                        currentIndex: anim.currentIndex,
                        playbackStateRaw: playbackRaw,
                        maxLoops: anim.maxLoops,
                        currentLoop: anim.currentLoop,
                        frameShownAtNanoseconds: anim.frameShownAtNanoseconds
                    )
                }
                return TerminalStateSnapshot.KittyImageSnapshot(
                    id: id,
                    rgba: rgba,
                    width: width,
                    height: height,
                    byteSize: img.byteSize,
                    lastAccessTick: img.lastAccessTick,
                    imageNumber: img.imageNumber,
                    contentGeneration: img.contentGeneration,
                    transient: img.transient,
                    animation: animSnap
                )
            }
            let imageNumbers = screen.imageNumbers.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
            let placements = screen.placementsByKey.values
                .sorted { $0.insertionOrder < $1.insertionOrder }
                .map { p in
                    TerminalStateSnapshot.KittyPlacementSnapshot(
                        token: p.token,
                        imageId: p.imageId,
                        clientPlacementId: p.clientPlacementId,
                        placementId: p.placementId,
                        parentImageId: p.parentImageId,
                        parentPlacementId: p.parentPlacementId,
                        parentPlacementIsAnonymous: p.parentPlacementIsAnonymous,
                        parentOffsetH: p.parentOffsetH,
                        parentOffsetV: p.parentOffsetV,
                        pixelOffsetX: p.pixelOffsetX,
                        pixelOffsetY: p.pixelOffsetY,
                        col: p.col,
                        row: p.row,
                        cols: p.cols,
                        rows: p.rows,
                        zIndex: p.zIndex,
                        isVirtual: p.isVirtual,
                        isAlternateBuffer: p.isAlternateBuffer,
                        sourceX: p.sourceX,
                        sourceY: p.sourceY,
                        sourceWidth: p.sourceWidth,
                        sourceHeight: p.sourceHeight,
                        insertionOrder: p.insertionOrder
                    )
                }
            return TerminalStateSnapshot.KittyScreenSnapshot(
                images: images,
                imageNumbers: imageNumbers,
                nextImplicitImageId: screen.nextImplicitImageId,
                nextPlacementId: screen.nextPlacementId,
                placements: placements,
                totalImageBytes: screen.totalImageBytes,
                nextImageAccessTick: screen.nextImageAccessTick,
                generation: screen.generation,
                nextToken: screen.nextToken,
                nextInsertionOrder: screen.nextInsertionOrder
            )
        }

        let kittyPending: TerminalStateSnapshot.KittyPendingSnapshot? = kittyGraphicsState.pending.map { pending in
            let c = pending.control
            let ctrl = TerminalStateSnapshot.KittyControlSnapshot(
                actionScalar: c.action.unicodeScalars.first?.value ?? 0,
                suppressResponses: c.suppressResponses,
                format: c.format,
                transmissionScalar: c.transmission.unicodeScalars.first?.value ?? 0,
                width: c.width,
                height: c.height,
                cropX: c.cropX,
                cropY: c.cropY,
                cropWidth: c.cropWidth,
                cropHeight: c.cropHeight,
                dataSize: c.dataSize,
                dataOffset: c.dataOffset,
                imageId: c.imageId,
                imageNumber: c.imageNumber,
                placementId: c.placementId,
                parentImageId: c.parentImageId,
                parentPlacementId: c.parentPlacementId,
                offsetH: c.offsetH,
                offsetV: c.offsetV,
                pixelOffsetX: c.pixelOffsetX,
                pixelOffsetY: c.pixelOffsetY,
                unicodePlaceholder: c.unicodePlaceholder,
                zIndex: c.zIndex,
                more: c.more,
                compressionScalar: c.compression?.unicodeScalars.first?.value,
                columns: c.columns,
                rows: c.rows,
                cursorPolicy: c.cursorPolicy,
                deleteModeScalar: c.deleteMode?.unicodeScalars.first?.value,
                usage: c.usage,
                invalidControl: c.invalidControl
            )
            return TerminalStateSnapshot.KittyPendingSnapshot(
                control: ctrl,
                base64Payload: pending.base64Payload,
                overflowed: pending.overflowed
            )
        }

        let activeHyperlinkString: String?
        switch activeHyperlink {
        case .none, .unavailable:
            activeHyperlinkString = nil
        case .pending(let payload):
            activeHyperlinkString = payload
        case .resolved(let atom):
            activeHyperlinkString = atom.target as? String
        }

        let charProtRaw: UInt8
        switch characterProtectionMode {
        case .off: charProtRaw = 0
        case .dec: charProtRaw = 1
        case .iso: charProtRaw = 2
        }

        let mouseProtocolRaw: UInt8
        switch mouseProtocol {
        case .x10: mouseProtocolRaw = 0
        case .utf8: mouseProtocolRaw = 1
        case .sgr: mouseProtocolRaw = 2
        case .urxvt: mouseProtocolRaw = 3
        case .sgrPixel: mouseProtocolRaw = 4
        }

        let conformanceRaw: UInt8
        switch conformance {
        case .vt100: conformanceRaw = 0
        case .vt200: conformanceRaw = 1
        case .vt300: conformanceRaw = 2
        case .vt400: conformanceRaw = 3
        case .vt500: conformanceRaw = 4
        }

        let semanticScanRaw: UInt8
        switch semanticScanState {
        case .ground: semanticScanRaw = 0
        case .escape: semanticScanRaw = 1
        case .csi: semanticScanRaw = 2
        case .ss3: semanticScanRaw = 3
        }

        let activeDcsSnap: TerminalStateSnapshot.ActiveDcsSnapshot
        if let xt = parser.activeDcsHandler as? XTGETTCAP {
            activeDcsSnap = .xtgettcap(bytes: xt.payload.bytes)
        } else if let dec = parser.activeDcsHandler as? DECRQSS {
            activeDcsSnap = .decrqss(bytes: dec.payload.bytes)
        } else if let sixel = parser.activeDcsHandler as? SixelDcsHandler {
            activeDcsSnap = .sixel(bytes: sixel.data, invalid: sixel.invalid)
        } else {
            activeDcsSnap = .none
        }

        let normalSnap = captureBuffer(normalBuffer)
        let altSnap = captureBuffer(altBuffer)

        let parserSnap = TerminalStateSnapshot.ParserSnapshot(
            utf8PutbackBuffer: readingBuffer.putbackBuffer,
            cursorStartsNewGrapheme: cursorStartsNewGrapheme,
            semanticScanStateRaw: semanticScanRaw,
            semanticScanInPaste: semanticScanInPaste,
            semanticScanParams: semanticScanParams,
            currentStateRaw: parser.currentState.rawValue,
            oscBuffer: parser._osc,
            oscLimitExceeded: parser._oscLimitExceeded,
            oscIgnoredPrefixBytes: parser._oscIgnoredPrefixBytes,
            oscStartedWithC1: parser._oscStartedWithC1,
            apcBuffer: parser._apc,
            apcLimitExceeded: parser._apcLimitExceeded,
            csiParams: parser._pars.copyValues(),
            csiColonMask: parser._parsColonMask,
            parameterLimitExceeded: parser._parameterLimitExceeded,
            collectBuffer: parser._collect,
            activeDcs: activeDcsSnap
        )

        return TerminalStateSnapshot(
            cols: _cols,
            rows: _rows,
            tabStopWidth: tabStopWidth,
            scrollbackLimit: _options.scrollback,
            isAlternateBuffer: isCurrentBufferAlternate,
            userScrolling: userScrolling,
            styles: styles,
            graphemes: graphemes,
            hyperlinks: hyperlinks,
            inlineImages: inlineImages,
            normalBuffer: normalSnap,
            altBuffer: altSnap,
            curAttr: curAttr,
            cursorStyle: _options.cursorStyle,
            cursorBlink: cursorBlink,
            cursorHidden: cursorHidden,
            applicationKeypad: applicationKeypad,
            applicationCursor: applicationCursor,
            reverseColors: reverseColors,
            keyboardModeNormal: TerminalStateSnapshot.KeyboardModeSnapshot(
                flags: keyboardModeNormal.flags,
                stack: keyboardModeNormal.stack
            ),
            keyboardModeAlt: TerminalStateSnapshot.KeyboardModeSnapshot(
                flags: keyboardModeAlt.flags,
                stack: keyboardModeAlt.stack
            ),
            sendFocus: sendFocus,
            reportedFocusState: reportedFocusState,
            currentBidiState: _currentBidiState,
            bidiArrowKeySwap: bidiArrowKeySwap,
            savedPrivateModes: savedPrivateModes,
            originMode: originMode,
            marginMode: marginMode,
            insertMode: insertMode,
            wraparound: wraparound,
            keyboardActionMode: keyboardActionMode,
            sendReceiveMode: sendReceiveMode,
            backarrowKeyMode: backarrowKeyMode,
            characterProtectionModeRaw: charProtRaw,
            characterProtection: characterProtection,
            bracketedPasteMode: bracketedPasteMode,
            alternateScrollMode: alternateScrollMode,
            synchronizedOutputActive: synchronizedOutputActive,
            colorSchemeUpdatesEnabled: colorSchemeUpdatesEnabled,
            colorSchemeIsLight: colorScheme == .light,
            visibilityReportsEnabled: visibilityReportsEnabled,
            reportedVisibility: reportedVisibility,
            inBandSizeReportsEnabled: inBandSizeReportsEnabled,
            kittyPasteEventsEnabled: kittyPasteEventsEnabled,
            reverseWraparound: reverseWraparound,
            reverseWraparoundExtended: reverseWraparoundExtended,
            allow80To132: allow80To132,
            noClearOnColumnChange: noClearOnColumnChange,
            lineFeedMode: lineFeedMode,
            smoothScroll: smoothScroll,
            mouseMode: mouseMode,
            mouseProtocolRaw: mouseProtocolRaw,
            mouseShiftCapture: mouseShiftCapture,
            xtermTitleSetUtf: xtermTitleSetUtf,
            xtermTitleSetHex: xtermTitleSetHex,
            xtermTitleQueryUtf: xtermTitleQueryUtf,
            xtermTitleQueryHex: xtermTitleQueryHex,
            conformanceRaw: conformanceRaw,
            send8bit: cc.send8bit,
            reportedOnlyDecModes: Array(reportedOnly.decModes).sorted(),
            reportedOnlyAttributeChangeExtent: reportedOnly.attributeChangeExtent,
            coldMoreFix: cold.moreFix,
            coldForegroundOverrideHost: cold.foregroundOverride?.host,
            coldForegroundOverrideOsc: cold.foregroundOverride?.osc,
            coldBackgroundOverrideHost: cold.backgroundOverride?.host,
            coldBackgroundOverrideOsc: cold.backgroundOverride?.osc,
            gCharsetKeys: gCharsets.map { CharSets.key(for: $0) },
            activeCharsetKey: CharSets.key(for: charset),
            gcharset: gcharset,
            gLevel: gLevel,
            installedColors: installedColors,
            defaultAnsiColors: defaultAnsiColors,
            ansiColors: ansiColors,
            foregroundColor: foregroundColor,
            backgroundColor: backgroundColor,
            cursorColor: cursorColor,
            terminalTitle: terminalTitle,
            iconTitle: iconTitle,
            terminalTitleStack: terminalTitleStack,
            terminalIconStack: terminalIconStack,
            hostCurrentDirectory: hostCurrentDirectory,
            hostCurrentDocument: hostCurrentDocument,
            activeHyperlink: activeHyperlinkString,
            programStatusRecords: programStatusRecords,
            kittyGraphics: TerminalStateSnapshot.KittyGraphicsSnapshot(
                activeIsAlternate: kittyGraphicsState.activeIsAlternate,
                nextGeneration: kittyGraphicsState.nextGeneration,
                primary: captureKittyScreen(kittyGraphicsState.primary),
                alternate: captureKittyScreen(kittyGraphicsState.alternate),
                pending: kittyPending
            ),
            parserState: parserSnap
        )
    }

    /// Restores this terminal to the exact state captured in `snapshot` under
    /// ``terminalLock``.
    ///
    /// Do not call this method while already holding ``terminalLock`` or from
    /// a ``TerminalDelegate`` callback.
    public func restoreStateSnapshot(_ snapshot: TerminalStateSnapshot) throws {
        try terminalLock.withLock {
            try restoreStateSnapshotLocked(snapshot)
        }
    }

    /// Restores this terminal to the exact state captured in `snapshot`.
    /// Caller must hold ``terminalLock``.
    public func restoreStateSnapshotLocked(_ snapshot: TerminalStateSnapshot) throws {
        terminalLock.preconditionLocked()

        let limits = TerminalStateSnapshot.Limits.self
        guard snapshot.cols >= MINIMUM_COLS, snapshot.cols <= limits.maxDimension,
              snapshot.rows >= MINIMUM_ROWS, snapshot.rows <= limits.maxDimension else {
            throw TerminalStateSnapshotError.invalidData("dimensions out of valid range \(snapshot.cols)x\(snapshot.rows)")
        }
        guard snapshot.gCharsetKeys.count == 4 else {
            throw TerminalStateSnapshotError.invalidData("expected 4 gCharset slots")
        }
        guard snapshot.gcharset >= 0 && snapshot.gcharset < 4 else {
            throw TerminalStateSnapshotError.invalidData("gcharset out of range \(snapshot.gcharset)")
        }
        guard snapshot.characterProtectionModeRaw <= 2 else {
            throw TerminalStateSnapshotError.invalidData("invalid characterProtectionMode \(snapshot.characterProtectionModeRaw)")
        }
        guard snapshot.mouseProtocolRaw <= 4 else {
            throw TerminalStateSnapshotError.invalidData("invalid mouseProtocol \(snapshot.mouseProtocolRaw)")
        }
        guard snapshot.conformanceRaw <= 4 else {
            throw TerminalStateSnapshotError.invalidData("invalid conformance \(snapshot.conformanceRaw)")
        }
        guard snapshot.parserState.semanticScanStateRaw <= 3 else {
            throw TerminalStateSnapshotError.invalidData("invalid semanticScanState \(snapshot.parserState.semanticScanStateRaw)")
        }
        guard let restoredParserState = ParserState(rawValue: snapshot.parserState.currentStateRaw) else {
            throw TerminalStateSnapshotError.invalidData("invalid ParserState \(snapshot.parserState.currentStateRaw)")
        }
        guard snapshot.installedColors.count == 16,
              snapshot.defaultAnsiColors.count == 256,
              snapshot.ansiColors.count == 256 else {
            throw TerminalStateSnapshotError.invalidData("invalid palette array lengths")
        }

        // Validate and construct inline raster image assets before mutating `self`.
        var restoredRasterImages: [TerminalRasterImage] = []
        restoredRasterImages.reserveCapacity(snapshot.inlineImages.count)
        for asset in snapshot.inlineImages {
            guard asset.width > 0, asset.height > 0,
                  asset.width <= limits.maxInlineImagePixelDimension,
                  asset.height <= limits.maxInlineImagePixelDimension else {
                throw TerminalStateSnapshotError.invalidData("invalid inline image dimensions \(asset.width)x\(asset.height)")
            }
            let (pixels, pOverflow) = asset.width.multipliedReportingOverflow(by: asset.height)
            let (expectedBytes, bOverflow) = pixels.multipliedReportingOverflow(by: 4)
            guard !pOverflow, !bOverflow, asset.rgba.count == expectedBytes,
                  let raster = TerminalRasterImage(id: asset.id, width: asset.width, height: asset.height, rgba: asset.rgba) else {
                throw TerminalStateSnapshotError.invalidData("invalid inline image RGBA payload size")
            }
            restoredRasterImages.append(raster)
        }

        // 1. Build fresh CellArena and pre-intern snapshot styles and graphemes.
        let newArena = CellArena(
            styleCapacity: max(cellArena.attributeLimit, snapshot.styles.count),
            graphemeCapacity: max(cellArena.graphemeLimit, snapshot.graphemes.count)
        )
        var styleIDMap = [UInt16](repeating: 0, count: max(1, snapshot.styles.count))
        for (idx, attr) in snapshot.styles.enumerated() {
            if idx == 0 {
                styleIDMap[0] = 0
            } else {
                styleIDMap[idx] = newArena.intern(attribute: attr) ?? 0
            }
        }
        var graphemeIDMap = [UInt32](repeating: 0, count: snapshot.graphemes.count + 1)
        for (idx, scalars) in snapshot.graphemes.enumerated() {
            guard !scalars.isEmpty, scalars.allSatisfy(PackedCell.isValidUnicodeScalar) else {
                throw TerminalStateSnapshotError.invalidData("invalid grapheme scalar sequence")
            }
            if let id = newArena.intern(grapheme: scalars) {
                graphemeIDMap[idx + 1] = id
            }
        }

        // Validate both buffers and Kitty screens BEFORE mutating `self` so any
        // malformed snapshot throws cleanly and leaves the terminal untouched.
        func validateBuffer(
            _ buf: TerminalStateSnapshot.BufferSnapshot,
            requireMatchingTerminalSize: Bool,
            allowEmptyLines: Bool
        ) throws {
            guard buf.cols >= MINIMUM_COLS, buf.cols <= limits.maxDimension,
                  buf.rows >= MINIMUM_ROWS, buf.rows <= limits.maxDimension else {
                throw TerminalStateSnapshotError.invalidData("invalid buffer dimensions \(buf.cols)x\(buf.rows)")
            }
            if requireMatchingTerminalSize {
                guard buf.cols == snapshot.cols, buf.rows == snapshot.rows else {
                    throw TerminalStateSnapshotError.invalidData(
                        "buffer dimensions \(buf.cols)x\(buf.rows) do not match snapshot \(snapshot.cols)x\(snapshot.rows)")
                }
            }
            if allowEmptyLines {
                guard buf.lines.isEmpty || buf.lines.count >= buf.rows else {
                    throw TerminalStateSnapshotError.invalidData(
                        "buffer has \(buf.lines.count) lines but requires at least \(buf.rows) rows")
                }
            } else {
                guard buf.lines.count >= buf.rows else {
                    throw TerminalStateSnapshotError.invalidData(
                        "buffer has \(buf.lines.count) lines but requires at least \(buf.rows) rows")
                }
            }
            guard buf.tabStops.count >= buf.cols else {
                throw TerminalStateSnapshotError.invalidData(
                    "tabStops count \(buf.tabStops.count) is smaller than buffer cols \(buf.cols)")
            }
            for line in buf.lines {
                guard line.cellCount >= buf.cols, line.cellCount <= limits.maxDimension else {
                    throw TerminalStateSnapshotError.invalidData(
                        "line cellCount \(line.cellCount) invalid for buffer width \(buf.cols)")
                }
                var totalCells = 0
                for run in line.runs {
                    let (nextTotal, overflow) = totalCells.addingReportingOverflow(Int(run.count))
                    guard !overflow, nextTotal <= line.cellCount else {
                        throw TerminalStateSnapshotError.invalidData("line runs exceed cellCount")
                    }
                    totalCells = nextTotal
                    let cell = PackedCell(rawValue: run.rawCell)
                    guard cell.hasValidEncoding else {
                        throw TerminalStateSnapshotError.invalidData("invalid PackedCell encoding")
                    }
                    if cell.contentTag == .codepoint || cell.contentTag == .grapheme {
                        guard Int(cell.styleID) < styleIDMap.count else {
                            throw TerminalStateSnapshotError.invalidData("styleID out of bounds")
                        }
                    }
                    if cell.contentTag == .grapheme {
                        guard Int(cell.content) > 0 && Int(cell.content) < graphemeIDMap.count else {
                            throw TerminalStateSnapshotError.invalidData("graphemeID out of bounds")
                        }
                    }
                    if cell.payloadCode != 0 {
                        guard Int(cell.payloadCode) <= snapshot.hyperlinks.count else {
                            throw TerminalStateSnapshotError.invalidData("hyperlink index out of bounds")
                        }
                    }
                }
                guard totalCells == line.cellCount else {
                    throw TerminalStateSnapshotError.invalidData(
                        "line runs total \(totalCells) != cellCount \(line.cellCount)")
                }
                for img in line.images {
                    guard Int(img.assetIndex) < restoredRasterImages.count else {
                        throw TerminalStateSnapshotError.invalidData("inline image assetIndex out of bounds")
                    }
                    guard img.column >= 0,
                          img.width.isFinite, img.width > 0,
                          img.height.isFinite, img.height > 0,
                          img.sourceY.isFinite, img.sourceY >= 0,
                          img.sourceHeight.isFinite, img.sourceHeight > 0 else {
                        throw TerminalStateSnapshotError.invalidData("invalid inline image slice geometry")
                    }
                }
            }
        }

        func validateKittyScreen(_ screen: TerminalStateSnapshot.KittyScreenSnapshot) throws {
            for img in screen.images {
                guard img.width > 0, img.height > 0,
                      img.width <= limits.maxKittyPixelDimension,
                      img.height <= limits.maxKittyPixelDimension,
                      img.byteSize >= 0 else {
                    throw TerminalStateSnapshotError.invalidData("invalid Kitty image dimensions \(img.width)x\(img.height)")
                }
                let (pixels, pOverflow) = img.width.multipliedReportingOverflow(by: img.height)
                let (expectedBytes, bOverflow) = pixels.multipliedReportingOverflow(by: 4)
                guard !pOverflow, !bOverflow, img.rgba.count == expectedBytes else {
                    throw TerminalStateSnapshotError.invalidData("Kitty image RGBA byte count mismatch")
                }
                if let anim = img.animation {
                    guard !anim.frames.isEmpty,
                          anim.currentIndex >= 0, anim.currentIndex < anim.frames.count,
                          anim.playbackStateRaw <= 2 else {
                        throw TerminalStateSnapshotError.invalidData("invalid Kitty animation metadata")
                    }
                    for frame in anim.frames {
                        guard frame.rgba.count == expectedBytes else {
                            throw TerminalStateSnapshotError.invalidData("Kitty animation frame RGBA byte count mismatch")
                        }
                    }
                }
            }
        }

        try validateBuffer(
            snapshot.normalBuffer,
            requireMatchingTerminalSize: !snapshot.isAlternateBuffer,
            allowEmptyLines: false
        )
        try validateBuffer(
            snapshot.altBuffer,
            requireMatchingTerminalSize: true,
            allowEmptyLines: !snapshot.isAlternateBuffer
        )
        try validateKittyScreen(snapshot.kittyGraphics.primary)
        try validateKittyScreen(snapshot.kittyGraphics.alternate)

        // 2. Replace hyperlink TinyAtoms cleanly.
        let oldAtoms = payloads.releaseAll()
        if !oldAtoms.isEmpty {
            TinyAtom.release(codes: oldAtoms)
        }
        var hyperlinkCodeMap = [UInt16](repeating: 0, count: snapshot.hyperlinks.count + 1)
        for (idx, link) in snapshot.hyperlinks.enumerated() {
            if let atom = makePayload(value: link) {
                hyperlinkCodeMap[idx + 1] = atom.code
                payloads.setLinkCode(atom.code, for: link, slot: PayloadState.slot(for: link))
            }
        }

        func rebuildLines(_ buf: TerminalStateSnapshot.BufferSnapshot) -> [BufferLine] {
            var rebuilt: [BufferLine] = []
            rebuilt.reserveCapacity(buf.lines.count)
            for lineSnap in buf.lines {
                var cells: [PackedCell] = []
                cells.reserveCapacity(lineSnap.cellCount)
                for run in lineSnap.runs {
                    let src = PackedCell(rawValue: run.rawCell)
                    let tag = src.contentTag
                    let mappedStyle = (tag == .codepoint || tag == .grapheme)
                        ? styleIDMap[Int(src.styleID)]
                        : src.styleID
                    let mappedContent = (tag == .grapheme)
                        ? graphemeIDMap[Int(src.content)]
                        : src.content
                    let mappedPayload = src.payloadCode != 0
                        ? hyperlinkCodeMap[Int(src.payloadCode)]
                        : 0
                    let cell = PackedCell.makeUnchecked(
                        contentTag: tag,
                        content: mappedContent,
                        styleID: mappedStyle,
                        widthState: src.widthState,
                        isProtected: src.isProtected,
                        payloadCode: mappedPayload,
                        semanticContentCode: src.semanticContentCode
                    )
                    for _ in 0..<run.count {
                        cells.append(cell)
                    }
                }
                let line = BufferLine(
                    restoringCells: cells,
                    wrapCause: lineSnap.wrapCause,
                    bidiState: lineSnap.bidiState,
                    renderMode: lineSnap.renderMode,
                    semanticMarks: lineSnap.semanticMarks,
                    semanticHardContinuationGroup: lineSnap.semanticHardContinuationGroup,
                    arena: newArena
                )
                if !lineSnap.images.isEmpty {
                    line.images = lineSnap.images.map { img in
                        RasterLineImage(
                            image: restoredRasterImages[Int(img.assetIndex)],
                            column: img.column,
                            width: img.width,
                            height: img.height,
                            sourceY: img.sourceY,
                            sourceHeight: img.sourceHeight
                        )
                    }
                }
                rebuilt.append(line)
            }
            return rebuilt
        }

        // 3. Apply arena, dimensions, and buffers.
        self.cellArena = newArena
        self.styleReclamationRetryBytes = 0
        self._cols = snapshot.cols
        self._rows = snapshot.rows
        self._options.cols = snapshot.cols
        self._options.rows = snapshot.rows
        self._options.scrollback = max(0, snapshot.scrollbackLimit)
        self.tabStopWidth = max(1, snapshot.tabStopWidth)
        self.userScrolling = snapshot.userScrolling

        func applyBuffer(_ target: Buffer, from snap: TerminalStateSnapshot.BufferSnapshot) {
            let lines = rebuildLines(snap)
            target.restoreFromSnapshot(
                cols: snap.cols,
                rows: snap.rows,
                hasScrollback: snap.hasScrollback,
                scrollback: snap.scrollback,
                linesTop: snap.linesTop,
                x: snap.x,
                y: snap.y,
                yBase: snap.yBase,
                yDisp: snap.yDisp,
                xDisp: snap.xDisp,
                xBase: snap.xBase,
                pendingWrap: snap.pendingWrap,
                scrollTop: snap.scrollTop,
                scrollBottom: snap.scrollBottom,
                marginLeft: snap.marginLeft,
                marginRight: snap.marginRight,
                tabStops: snap.tabStops,
                savedX: snap.savedX,
                savedY: snap.savedY,
                savedAttr: snap.savedAttr,
                savedCharset: CharSets.table(for: snap.savedCharsetKey),
                savedOriginMode: snap.savedOriginMode,
                savedMarginMode: snap.savedMarginMode,
                savedCharacterProtection: snap.savedCharacterProtection,
                savedPendingWrap: snap.savedPendingWrap,
                semanticContent: snap.semanticContent,
                semanticInput: snap.semanticInput,
                semanticClickMode: snap.semanticClickMode,
                semanticUsesSpecialCursorKeys: snap.semanticUsesSpecialCursorKeys,
                semanticGroupCounter: snap.semanticGroupCounter,
                activeSemanticGroupID: snap.activeSemanticGroupID,
                semanticPromptStartRowIndex: snap.semanticPromptStartRowIndex,
                mousePointerShapes: snap.mousePointerShapes,
                arena: newArena,
                restoredLines: lines
            )
        }

        applyBuffer(normalBuffer, from: snapshot.normalBuffer)
        applyBuffer(altBuffer, from: snapshot.altBuffer)
        self._buffer = snapshot.isAlternateBuffer ? altBuffer : normalBuffer

        // 4. Restore modes & attributes.
        self.curAttr = CharData.defaultAttr
        self.curStyleID = 0
        self.currentEraseAttribute = CharData.defaultAttr
        self.currentEraseBlankCell = PackedCell()
        self.currentEraseSpaceCell = PackedCell(rawValue: UInt64(32) << PackedCell.contentShift)
        setCurrentAttribute(snapshot.curAttr)

        self._options.cursorStyle = snapshot.cursorStyle
        self.cursorBlink = snapshot.cursorBlink
        self.cursorHidden = snapshot.cursorHidden
        self.applicationKeypad = snapshot.applicationKeypad
        self.applicationCursor = snapshot.applicationCursor
        self.reverseColors = snapshot.reverseColors
        self.keyboardModeNormal = KeyboardModeState(
            flags: snapshot.keyboardModeNormal.flags,
            stack: snapshot.keyboardModeNormal.stack
        )
        self.keyboardModeAlt = KeyboardModeState(
            flags: snapshot.keyboardModeAlt.flags,
            stack: snapshot.keyboardModeAlt.stack
        )
        self.sendFocus = snapshot.sendFocus
        self.reportedFocusState = snapshot.reportedFocusState
        self._currentBidiState = snapshot.currentBidiState
        self.bidiArrowKeySwap = snapshot.bidiArrowKeySwap
        self.savedPrivateModes = snapshot.savedPrivateModes
        self.originMode = snapshot.originMode
        setMarginMode(snapshot.marginMode)
        setInsertMode(snapshot.insertMode)
        setWraparound(snapshot.wraparound)
        self.keyboardActionMode = snapshot.keyboardActionMode
        self.sendReceiveMode = snapshot.sendReceiveMode
        self.backarrowKeyMode = snapshot.backarrowKeyMode
        switch snapshot.characterProtectionModeRaw {
        case 1: self.characterProtectionMode = .dec
        case 2: self.characterProtectionMode = .iso
        default: self.characterProtectionMode = .off
        }
        setCharacterProtection(snapshot.characterProtection)
        self.bracketedPasteMode = snapshot.bracketedPasteMode
        self.alternateScrollMode = snapshot.alternateScrollMode
        self.synchronizedOutputActive = snapshot.synchronizedOutputActive
        self.synchronizedOutputGeneration &+= 1
        self.synchronizedOutputWatchdogDirty = false
        self.applySynchronizedOutputWatchdog(
            active: self.synchronizedOutputActive,
            generation: self.synchronizedOutputGeneration
        )
        self.colorSchemeUpdatesEnabled = snapshot.colorSchemeUpdatesEnabled
        self.colorScheme = snapshot.colorSchemeIsLight ? .light : .dark
        self.visibilityReportsEnabled = snapshot.visibilityReportsEnabled
        self.reportedVisibility = snapshot.reportedVisibility
        self.inBandSizeReportsEnabled = snapshot.inBandSizeReportsEnabled
        self.kittyPasteEventsEnabled = snapshot.kittyPasteEventsEnabled
        self.reverseWraparound = snapshot.reverseWraparound
        self.reverseWraparoundExtended = snapshot.reverseWraparoundExtended
        self.allow80To132 = snapshot.allow80To132
        self.noClearOnColumnChange = snapshot.noClearOnColumnChange
        self.lineFeedMode = snapshot.lineFeedMode
        self.smoothScroll = snapshot.smoothScroll

        self.mouseModeChangesDeferred = true
        self.mouseMode = snapshot.mouseMode
        switch snapshot.mouseProtocolRaw {
        case 1: self.mouseProtocol = .utf8
        case 2: self.mouseProtocol = .sgr
        case 3: self.mouseProtocol = .urxvt
        case 4: self.mouseProtocol = .sgrPixel
        default: self.mouseProtocol = .x10
        }
        self.mouseShiftCapture = snapshot.mouseShiftCapture
        self.mouseModeChangesDeferred = false

        self.xtermTitleSetUtf = snapshot.xtermTitleSetUtf
        self.xtermTitleSetHex = snapshot.xtermTitleSetHex
        self.xtermTitleQueryUtf = snapshot.xtermTitleQueryUtf
        self.xtermTitleQueryHex = snapshot.xtermTitleQueryHex
        switch snapshot.conformanceRaw {
        case 0: self.conformance = .vt100
        case 1: self.conformance = .vt200
        case 2: self.conformance = .vt300
        case 3: self.conformance = .vt400
        default: self.conformance = .vt500
        }
        self.cc.send8bit = snapshot.send8bit
        self.reportedOnly.decModes = Set(snapshot.reportedOnlyDecModes)
        self.reportedOnly.attributeChangeExtent = snapshot.reportedOnlyAttributeChangeExtent
        self.cold.moreFix = snapshot.coldMoreFix
        if let h = snapshot.coldForegroundOverrideHost, let o = snapshot.coldForegroundOverrideOsc {
            self.cold.foregroundOverride = (host: h, osc: o)
        } else {
            self.cold.foregroundOverride = nil
        }
        if let h = snapshot.coldBackgroundOverrideHost, let o = snapshot.coldBackgroundOverrideOsc {
            self.cold.backgroundOverride = (host: h, osc: o)
        } else {
            self.cold.backgroundOverride = nil
        }

        self.gCharsets = snapshot.gCharsetKeys.map { CharSets.table(for: $0) }
        self.charset = CharSets.table(for: snapshot.activeCharsetKey)
        self.gcharset = min(max(0, snapshot.gcharset), 3)
        self.gLevel = snapshot.gLevel

        // 5. Restore colors & palette without triggering palette rebuilds.
        self.settingFgColor = true
        self.settingBgColor = true
        self.settingCursorColor = true
        self.foregroundColor = snapshot.foregroundColor
        self.backgroundColor = snapshot.backgroundColor
        self.cursorColor = snapshot.cursorColor
        self.installedColors = snapshot.installedColors
        self.defaultAnsiColors = snapshot.defaultAnsiColors
        self.ansiColors = snapshot.ansiColors
        self.settingFgColor = false
        self.settingBgColor = false
        self.settingCursorColor = false

        // 6. Restore metadata, active hyperlink, and OSC 7501 records.
        self.terminalTitle = snapshot.terminalTitle
        self.iconTitle = snapshot.iconTitle
        self.terminalTitleStack = snapshot.terminalTitleStack
        self.terminalIconStack = snapshot.terminalIconStack
        self.hostCurrentDirectory = snapshot.hostCurrentDirectory
        self.hostCurrentDocument = snapshot.hostCurrentDocument
        self.activeHyperlink = snapshot.activeHyperlink.map { .pending($0) }
        self.programStatusStore.restore(snapshot.programStatusRecords)

        // 7. Restore Kitty graphics state.
        func restoreKittyScreen(_ dst: KittyGraphicsScreenState, from snap: TerminalStateSnapshot.KittyScreenSnapshot) {
            dst.imagesById.removeAll(keepingCapacity: true)
            for img in snap.images {
                let anim: KittyGraphicsAnimation? = img.animation.map { a in
                    let playback: KittyGraphicsAnimation.PlaybackState
                    switch a.playbackStateRaw {
                    case 1: playback = .runningWait
                    case 2: playback = .running
                    default: playback = .stopped
                    }
                    return KittyGraphicsAnimation(
                        frames: a.frames.map { KittyGraphicsAnimationFrame(rgba: $0.rgba, gapMilliseconds: $0.gapMilliseconds) },
                        currentIndex: a.currentIndex,
                        playbackState: playback,
                        maxLoops: a.maxLoops,
                        currentLoop: a.currentLoop,
                        frameShownAtNanoseconds: a.frameShownAtNanoseconds
                    )
                }
                dst.imagesById[img.id] = KittyGraphicsImage(
                    payload: .rgba(bytes: img.rgba, width: img.width, height: img.height),
                    byteSize: img.byteSize,
                    lastAccessTick: img.lastAccessTick,
                    imageNumber: img.imageNumber,
                    contentGeneration: img.contentGeneration,
                    transient: img.transient,
                    animation: anim
                )
            }
            dst.imageNumbers.removeAll(keepingCapacity: true)
            for (num, id) in snap.imageNumbers {
                dst.imageNumbers[num] = id
            }
            dst.nextImplicitImageId = snap.nextImplicitImageId
            dst.nextPlacementId = snap.nextPlacementId
            dst.placementsByKey.removeAll(keepingCapacity: true)
            for p in snap.placements {
                let rec = KittyPlacementRecord(
                    token: p.token,
                    imageId: p.imageId,
                    clientPlacementId: p.clientPlacementId,
                    placementId: p.placementId,
                    parentImageId: p.parentImageId,
                    parentPlacementId: p.parentPlacementId,
                    parentPlacementIsAnonymous: p.parentPlacementIsAnonymous,
                    parentOffsetH: p.parentOffsetH,
                    parentOffsetV: p.parentOffsetV,
                    pixelOffsetX: p.pixelOffsetX,
                    pixelOffsetY: p.pixelOffsetY,
                    col: p.col,
                    row: p.row,
                    cols: p.cols,
                    rows: p.rows,
                    zIndex: p.zIndex,
                    isVirtual: p.isVirtual,
                    isAlternateBuffer: p.isAlternateBuffer,
                    sourceX: p.sourceX,
                    sourceY: p.sourceY,
                    sourceWidth: p.sourceWidth,
                    sourceHeight: p.sourceHeight,
                    insertionOrder: p.insertionOrder
                )
                dst.placementsByKey[rec.key] = rec
            }
            dst.totalImageBytes = snap.totalImageBytes
            dst.nextImageAccessTick = snap.nextImageAccessTick
            dst.generation = snap.generation
            dst.nextToken = snap.nextToken
            dst.nextInsertionOrder = snap.nextInsertionOrder
        }

        kittyGraphicsState.activeIsAlternate = snapshot.kittyGraphics.activeIsAlternate
        kittyGraphicsState.nextGeneration = snapshot.kittyGraphics.nextGeneration
        restoreKittyScreen(kittyGraphicsState.primary, from: snapshot.kittyGraphics.primary)
        restoreKittyScreen(kittyGraphicsState.alternate, from: snapshot.kittyGraphics.alternate)
        if let pending = snapshot.kittyGraphics.pending {
            let c = pending.control
            let action = UnicodeScalar(c.actionScalar).map(Character.init) ?? "t"
            let transmission = UnicodeScalar(c.transmissionScalar).map(Character.init) ?? "d"
            let compression = c.compressionScalar.flatMap(UnicodeScalar.init).map(Character.init)
            let deleteMode = c.deleteModeScalar.flatMap(UnicodeScalar.init).map(Character.init)
            kittyGraphicsState.pending = KittyGraphicsPending(
                control: KittyGraphicsControl(
                    action: action,
                    suppressResponses: c.suppressResponses,
                    format: c.format,
                    transmission: transmission,
                    width: c.width,
                    height: c.height,
                    cropX: c.cropX,
                    cropY: c.cropY,
                    cropWidth: c.cropWidth,
                    cropHeight: c.cropHeight,
                    dataSize: c.dataSize,
                    dataOffset: c.dataOffset,
                    imageId: c.imageId,
                    imageNumber: c.imageNumber,
                    placementId: c.placementId,
                    parentImageId: c.parentImageId,
                    parentPlacementId: c.parentPlacementId,
                    offsetH: c.offsetH,
                    offsetV: c.offsetV,
                    pixelOffsetX: c.pixelOffsetX,
                    pixelOffsetY: c.pixelOffsetY,
                    unicodePlaceholder: c.unicodePlaceholder,
                    zIndex: c.zIndex,
                    more: c.more,
                    compression: compression,
                    columns: c.columns,
                    rows: c.rows,
                    cursorPolicy: c.cursorPolicy,
                    deleteMode: deleteMode,
                    usage: c.usage,
                    invalidControl: c.invalidControl
                ),
                base64Payload: pending.base64Payload,
                overflowed: pending.overflowed
            )
        } else {
            kittyGraphicsState.pending = nil
        }
        updateHasKittyPlacements()
        kittyGraphicsDidActivateScreen()

        // 8. Restore mid-escape-sequence parser & print state.
        let p = snapshot.parserState
        readingBuffer.putbackBuffer = p.utf8PutbackBuffer
        cursorStartsNewGrapheme = p.cursorStartsNewGrapheme
        switch p.semanticScanStateRaw {
        case 1: semanticScanState = .escape
        case 2: semanticScanState = .csi
        case 3: semanticScanState = .ss3
        default: semanticScanState = .ground
        }
        semanticScanInPaste = p.semanticScanInPaste
        semanticScanParams = p.semanticScanParams

        parser.currentState = restoredParserState
        parser._osc = p.oscBuffer
        parser._oscLimitExceeded = p.oscLimitExceeded
        parser._oscIgnoredPrefixBytes = p.oscIgnoredPrefixBytes
        parser._oscStartedWithC1 = p.oscStartedWithC1
        parser._apc = p.apcBuffer
        parser._apcLimitExceeded = p.apcLimitExceeded
        parser._pars.restore(p.csiParams)
        parser._parsColonMask = p.csiColonMask
        parser._parameterLimitExceeded = p.parameterLimitExceeded
        parser._collect = p.collectBuffer
        switch p.activeDcs {
        case .none:
            parser.activeDcsHandler = nil
        case .xtgettcap(let bytes):
            let handler = XTGETTCAP(terminal: self)
            handler.restorePayload(bytes)
            parser.activeDcsHandler = handler
        case .decrqss(let bytes):
            let handler = DECRQSS(terminal: self)
            handler.restorePayload(bytes)
            parser.activeDcsHandler = handler
        case .sixel(let bytes, let invalid):
            let handler = SixelDcsHandler(terminal: self)
            handler.restore(data: bytes, invalid: invalid)
            parser.activeDcsHandler = handler
        }

        // 9. Invalidate caches & notify delegate so UI/host state stays synchronized.
        portableRenderMetadata = nil
        portableRenderCursor = nil
        portableRenderCells = []
        updateFullScreen()

        tdel?.bufferActivated(source: self)
        tdel?.setForegroundColor(source: self, color: foregroundColor)
        tdel?.setBackgroundColor(source: self, color: backgroundColor)
        tdel?.setCursorColor(source: self, color: cursorColor)
        tdel?.colorChanged(source: self, idx: nil)
        tdel?.cursorStyleChanged(source: self, newStyle: _options.cursorStyle)
        if cursorHidden {
            tdel?.hideCursor(source: self)
        } else {
            tdel?.showCursor(source: self)
        }
        tdel?.mouseModeChanged(source: self)
        tdel?.mousePointerShapeChanged(source: self)
        tdel?.synchronizedOutputChanged(source: self, active: synchronizedOutputActive)
        tdel?.setTerminalTitle(source: self, title: terminalTitle)
        tdel?.setTerminalIconTitle(source: self, title: iconTitle)
        tdel?.hostCurrentDirectoryUpdated(source: self)
        tdel?.hostCurrentDocumentUpdated(source: self)
        tdel?.programStatusChanged(source: self, records: programStatusRecords)
    }
}
#endif // !SWIFTTERM_EMBEDDED
