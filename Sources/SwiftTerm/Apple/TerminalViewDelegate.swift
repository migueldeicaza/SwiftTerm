//
//  TerminalViewDelegate.swift
//  
//
//  Created by Miguel de Icaza on 4/15/20.
//
#if !SWIFTTERM_EMBEDDED
#if os(iOS) || os(visionOS) || os(macOS)
import Foundation

/// Delegate used by ``TerminalView`` to notify the user of events happening
/// in it.
@MainActor
public protocol TerminalViewDelegate: AnyObject {
    /**
     * The client code sending commands to the terminal has requested a new size for the terminal
     * Applications that support this should call the `TerminalView.getOptimalFrameSize`
     * to get the ideal frame size.
     *
     * This is needed for the rare cases where the remote client request 80 or 132 column displays,
     * it is a rare feature and you most likely can ignore this request.
     *
     * ### If you resize a window here, do not animate it
     *
     * Resizing the window in response to this callback is a feedback loop: the
     * new frame resizes the terminal, which calls this method again. It settles
     * immediately when the frame you set is the one the terminal already wants.
     *
     * Animating that resize does not settle. `NSWindow.setFrame(_:display:animate:)`
     * with `animate: true` emits a stream of intermediate frames, each of which
     * resizes the terminal and calls back here, and each callback starts another
     * animation. Measured on a resize under load, main-thread stall p99 was
     * 14–35 ms animated against 6–17 ms not — before anything else was changed.
     *
     * Guard the callback by comparing frames rather than with a re-entrancy
     * flag. A `changingSize`-style flag only stops the loop while the callback
     * re-enters inside the same call stack, and SwiftTerm does not promise that:
     * during a live drag this notification is coalesced to one per display
     * frame and arrives after your flag has been cleared.
     *
     * ```swift
     * func sizeChanged (source: TerminalView, newCols: Int, newRows: Int) {
     *     guard let window = view.window else { return }
     *     let optimal = terminal.getOptimalFrameSize()
     *     let target = CGRect(x: window.frame.minX, y: window.frame.minY,
     *                         width: optimal.width,
     *                         height: window.frame.height - view.frame.height + optimal.height)
     *     // Idempotent: nothing to do when the window is already the right size.
     *     if abs(target.width - window.frame.width) < 0.5,
     *        abs(target.height - window.frame.height) < 0.5 { return }
     *     window.setFrame(target, display: true, animate: false)
     * }
     * ```
     *
     * See <doc:Embedding> for more information.
     */
    func sizeChanged (source: TerminalView, newCols: Int, newRows: Int)
  
    /**
     * Request to change the title of the terminal.
     */
    func setTerminalTitle(source: TerminalView, title: String)
  
    /**
     * Invoked when the terminal receives an OSC 7 working directory report.
     * A full terminal reset (RIS) that clears the reported directory also
     * invokes this method with `directory` set to nil.
     */
    func hostCurrentDirectoryUpdate (source: TerminalView, directory: String?)
    
    /**
     * Request that date be sent to the application running inside the terminal.
     * - Parameter data: Slice of data that should be sent
     */
    func send (source: TerminalView, data: ArraySlice<UInt8>)
  
    /**
     * Invoked when the terminal has been scrolled and the new position is provided
     * - Parameter position: the relative position that the code was scrolled to, a value between 0 and 1
     */
    func scrolled (source: TerminalView, position: Double)
    
    /**
     * Invoked when the user activates a link (click on macOS, tap on iOS/visionOS).
     *
     * `request.link` is the text from the terminal output, unchanged, and it is
     * untrusted. `request.isExplicit` tells an OSC 8 hyperlink from a detected link.
     *
     * On macOS, `request.openDefault(_:)` checks the link and opens it through
     * `NSWorkspace.shared.open`. It blocks unsafe local files and asks for
     * confirmation before custom URL schemes. OSC 8 targets need a URL scheme
     * or a file URL from the view's `resolveLocalLink(_:shellDirectory:)`.
     * You can call it later, for example after an async step, and with a rewrite
     * of the link, for example a relative path that you resolved.
     * A later call uses the session context at that time. Resolve a relative
     * path first if it must refer to the file at click time. If your app opens
     * the link itself, it must check the untrusted target. On macOS, override
     * the view's `pointerShowsHand(overLink:isExplicit:)` to return true for
     * links that your app opens and the default policy blocks. The pointer and
     * the Command-hover preview then do not show them as blocked.
     *
     * The default implementation calls ``requestOpenLink(source:link:params:)``.
     * On macOS, it checks the link first and gives that method the approved URL.
     * On iOS/visionOS, it gives that method the original link.
     * On iOS/visionOS, implement this method to handle link taps. Without an
     * implementation, a tap on a link does nothing.
     * - Parameter source: the terminalview that called this method
     * - Parameter request: the link, its OSC 8 parameters, and how it was activated
     */
    func requestOpenLink (source: TerminalView, request: TerminalLinkRequest)

    /**
     * Invoked when the user activates a link (click on macOS, tap on iOS/visionOS).
     *
     * SwiftTerm calls this method only from the default implementation of
     * ``requestOpenLink(source:request:)``.
     *
     * On macOS, the view checks terminal links before this call. It blocks unsafe
     * local files and asks for confirmation before custom URL schemes. The link
     * is an absolute URL; local paths are canonicalized. The default handler opens
     * the checked URL through `NSWorkspace.shared.open`.
     * On iOS/visionOS, `link` is the text from the terminal output, unchanged.
     * - Parameter source: the terminalview that called this method
     * - Parameter link: the string that was encoded as a link by the client application, typically a url,
     * but could be anything, and could be used to communicate by the embedded application and the host
     * - Parameter params: the specification allows for key/value pairs to be provided, this contains the
     * key and value pairs that were provided
     */
    @available(*, deprecated, message: "Implement requestOpenLink(source:request:)")
    func requestOpenLink (source: TerminalView, link: String, params: [String:String])
    
    /**
     * This method will be invoked when the host beeps.
     *
     * The default implementation of ``bell(source:style:)`` calls this method
     * for the `.sound` and `.soundAndVisual` bell styles. The default
     * implementation of this method calls `TerminalView.playDefaultBell()`.
     */
    func bell (source: TerminalView)

    /// Tells the delegate that the view delivered a bell (BEL). It runs on
    /// the main actor.
    ///
    /// The view calls this method for the `.sound`, `.visual` and
    /// `.soundAndVisual` bell styles. It does not call it for `.none`.
    ///
    /// The delegate plays the sound. The view does not. The default
    /// implementation calls ``bell(source:)`` if `style.playsSound` is true.
    /// A delegate that implements this method and wants the default sound
    /// calls `source.playDefaultBell()`.
    ///
    /// If `style.flashes` is true, the view flashes after this call.
    ///
    /// The view drops a bell that comes less than 100 ms after the last
    /// delivered bell. A burst of BEL characters thus gives one call. Do not
    /// use the number of calls as a count of BEL characters.
    ///
    /// - Parameters:
    ///   - source: The view that rang the bell.
    ///   - style: The bell style of the view. It is never `.none`.
    func bell (source: TerminalView, style: BellStyle)
    
    /**
     * This method is invoked when the client application has issued a OSC 52
     * to put data on the clipboard.
     *
     * - Parameters:
     *  - source: identifies the instance of the terminal that sent this request
     *  - content: the data to place on the clipboard
     * The default implementation does nothing.
     */
    func clipboardCopy(source: TerminalView, content: Data)
    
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
    func clipboardRead(source: TerminalView) -> Data?

    /// Returns the Kitty clipboard services that this host explicitly supports.
    func kittyClipboardCapabilities(source: TerminalView) -> KittyClipboardCapabilities

    /// Returns available MIME types for an OSC 5522 read or a paste event.
    ///
    /// Return `nil` to use the platform pasteboard. A non-nil list makes the
    /// host the clipboard source for the paste snapshot as well, so the event
    /// and a later read describe the same clipboard.
    func kittyClipboardAvailableMimeTypes(
        source: TerminalView,
        location: KittyClipboardLocation
    ) -> [String]?

    /// Reads one MIME representation for an OSC 5522 read or a paste event.
    ///
    /// Return `nil` to use the platform pasteboard. The result distinguishes
    /// data, unavailable, denied, and busy; empty data is a valid
    /// representation.
    func kittyClipboardRead(
        source: TerminalView,
        location: KittyClipboardLocation,
        mimeType: String
    ) -> KittyClipboardReadResult?

    /// Publishes every OSC 5522 representation and alias as one atomic update.
    ///
    /// Return ``KittyClipboardWriteResult/unsupported`` to use the platform
    /// pasteboard.
    func kittyClipboardWrite(
        source: TerminalView,
        location: KittyClipboardLocation,
        content: KittyClipboardWriteContent
    ) -> KittyClipboardWriteResult

    /// Requests user permission for an OSC 5522 operation.
    func kittyClipboardRequestPermission(
        source: TerminalView,
        request: KittyClipboardPermissionRequest
    ) -> KittyClipboardPermissionResult
    
    /**
     * This method is invoked when the client application (iTerm2) has issued a OSC 1337 and
     * SwiftTerm did not handle a handler for it.
     *
     * The default implementaiton does nothing.
     */
    func iTermContent (source: TerminalView, content: ArraySlice<UInt8>)
    
    /**
     * This method is invoked when there are visual changes in the terminal buffer if
     * the `notifyUpdateChanges` variable is set to true.
     */
    func rangeChanged (source: TerminalView, startY: Int, endY: Int)

    /// Receives current OSC 7501 records on the main actor.
    /// Updates can be combined before delivery. Text is untrusted plain text.
    func programStatusChanged(source: TerminalView, records: [TerminalProgramStatus])

    /// Tells the host that the user completed a selection gesture.
    ///
    /// The view calls this once at the end of a gesture that left a selection
    /// that is not empty: a drag, a word or line selection, a selection
    /// extension, or the Select All command. The view does not call it during
    /// the drag, and does not call it for selections that the program, the
    /// search functions or the host API make.
    ///
    /// Each click of a multiple click is a gesture, and the view does not
    /// wait for a possible subsequent click. Thus a triple-click gives two
    /// calls: one for the word after the second click, and one for the row
    /// after the third click.
    ///
    /// Use ``TerminalView/getSelection()`` to get the text. The call occurs
    /// with any value of ``TerminalView/copyOnSelect``, thus a host can keep
    /// that property at ``CopyOnSelectMode/off`` and apply its own policy here.
    ///
    /// The default implementation does nothing.
    func selectionFinished(source: TerminalView)

    /**
     * Invoked every time the terminal view handles an OSC 9;4 progress report, with the
     * report it just applied to the progress bar.
     *
     * The bar draws the progress itself; this callback exists for hosts that also want to
     * know whether the session is busy — a launcher that shows a spinner next to the tab,
     * an editor that holds back input until the command finishes. The view keeps its own
     * state, so an implementation only has to mirror what it is told.
     *
     * `set` and `indeterminate` mean the application is working. `error` and `pause` keep
     * the report live too: the work stopped on a failure, or is paused, so a host that shows
     * the session as busy should treat them as their own states rather than as work in
     * progress. Like every live report, they end when the application removes them or when
     * the silence timer (``TerminalView/progressReportTimeout``) runs out; with the default
     * timeout, a failure the application leaves up turns into a `remove` after 15 seconds.
     *
     * Every live report is followed by exactly one `remove`: from the application, from the
     * silence timer (``TerminalView/progressReportTimeout``), from the process exiting, or
     * from the view closing; the last three arrive as a synthetic ``Terminal/ProgressReport``
     * with the ``Terminal/ProgressReportState/remove`` state. A host that runs its own session
     * ends a live report with ``TerminalView/endProgressReport()`` when that session ends. A `remove` the application sends
     * with no report live is not passed on, and nothing is reported once the view closes. A
     * delegate attached while a report is live reads it from
     * ``TerminalView/currentProgressReport``.
     *
     * The default implementation does nothing.
     */
    func progressReport (source: TerminalView, report: Terminal.ProgressReport)

    /**
     * Invoked when the client application posts a desktop notification with OSC 777
     * (`ESC ] 777 ; notify ; title ; body BEL`) or with iTerm2's OSC 9
     * (`ESC ] 9 ; body BEL`), which has no title and arrives with an empty one. An OSC 9
     * payload that is a number, alone or before a semicolon, is one of ConEmu's commands, not a
     * notification.
     *
     * SwiftTerm never posts a notification itself: what the host does with one — a banner,
     * a badge, an entry in its own inbox, nothing at all — is the host's policy.
     *
     * The title and body are untrusted plain text, passed on verbatim, one call for each
     * sequence: any program that writes to the terminal can send them, including a remote one
     * over SSH or a file being printed with `cat`. Do not present them as if they came from
     * the system, and expect them in bursts.
     *
     * The default implementation does nothing.
     */
    func notification (source: TerminalView, title: String, body: String)
}

public extension TerminalViewDelegate {
    func bell (source: TerminalView, style: BellStyle) {
        if style.playsSound {
            bell (source: source)
        }
    }

    func selectionFinished(source: TerminalView) {}
    func programStatusChanged(source: TerminalView, records: [TerminalProgramStatus]) {}
}
#endif

#endif // !SWIFTTERM_EMBEDDED
