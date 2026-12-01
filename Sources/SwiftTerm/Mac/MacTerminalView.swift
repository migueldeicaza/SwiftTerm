//
//  MacTerminalView.swift
//
// This is the AppKit version of the TerminalView and holds the state
// variables in the `TerminalView` class, but as much of the terminal
// implementation details live in the Apple/AppleTerminalView which
// contains the shared AppKit/UIKit code
//
//  Created by Miguel de Icaza on 3/4/20.
//
#if !SWIFTTERM_EMBEDDED
#if os(macOS)
import Foundation
import AppKit
import CoreText
import CoreGraphics
import Carbon.HIToolbox
import UniformTypeIdentifiers
#if canImport(MetalKit)
import MetalKit
#endif
#if canImport(os)
import os.log
#endif

/// Reports the full duration of knob tracking to the terminal view.
private final class TerminalScroller: NSScroller {
    var trackingChanged: ((Bool) -> Void)?

    override var isOpaque: Bool {
        scrollerStyle == .legacy && super.isOpaque
    }

    override func draw(_ dirtyRect: NSRect) {
        if scrollerStyle == .legacy {
            super.draw(dirtyRect)
        }
    }

    override func mouseDown(with event: NSEvent) {
        trackingChanged?(true)
        defer { trackingChanged?(false) }
        super.mouseDown(with: event)
    }
}

/// Draws the overlay knob while the parent scroller handles pointer events.
private final class OverlayScrollerIndicator: NSView {
    weak var scroller: NSScroller?

    init(scroller: NSScroller) {
        self.scroller = scroller
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier("SwiftTermOverlayScrollerIndicator")
        wantsLayer = true
        layer?.isOpaque = false
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isOpaque: Bool { false }
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.current?.cgContext.clear(bounds)
        guard let knob = scroller?.rect(for: .knob), !knob.isEmpty else { return }
        NSColor.labelColor.withAlphaComponent(0.55).setFill()
        NSBezierPath(roundedRect: knob, xRadius: knob.width / 2, yRadius: knob.width / 2).fill()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}

/**
 * TerminalView provides an AppKit front-end to the `Terminal` termininal emulator.
 * It is up to a subclass to either wire the terminal emulator to a remote terminal
 * via some socket, to an application that wants to run with terminal emulation, or
 * wiring this up to a pseudo-terminal.
 *
 * Users are notified of interesting events in their implementation of the `TerminalViewDelegate`
 * methods - an instance must be provided to the constructor of `TerminalView`.
 *
 * Developers might want to surface UIs for `optionAsMetaKey` and `allowMouseReporting` in
 * their application.  They both default to true, but this means that Option-Letter is hijacked for
 * terminal purposes to send the sequence ESC-Letter, instead of the macOS specific character and
 * means that when mouse-aware applications are running, they hijack the normal selection process.
 *
 * Use the `configureNativeColors()` to set the defaults colors for the view to match the OS
 * defaults, otherwise, this uses its own set of defaults colors.
 *
 * ## Terminal ownership
 *
 * `TerminalView` owns its mutable `Terminal`. It does not expose that terminal.
 * Parsing, rendering, and input can occur on different threads. Use copied reads
 * such as ``terminalDimensions``, ``terminalStateSnapshot()``, and
 * ``getBufferAsData(kind:encoding:)``. Use ``feed(byteArray:)`` for received
 * output and ``send(data:)`` for user input. Use ``pasteText(_:)`` for text
 * paste. See <doc:MigratingFrom1To2> for the complete access map.
 */
open class TerminalView: NSView, NSUserInterfaceValidations, TerminalDelegate {
    let coreGraphicsRenderCache = CoreGraphicsRenderCache()
    let frameCaptureCache = FrameCaptureCache()

#if canImport(MetalKit)
    // Default to throttling Metal redraws during live-resize; set SWIFTTERM_METAL_LIVE_RESIZE_THROTTLE=0 to disable.
    private static let metalLiveResizeThrottleEnabled: Bool = {
        let value = ProcessInfo.processInfo.environment["SWIFTTERM_METAL_LIVE_RESIZE_THROTTLE"]
        if value == "0" || value == "false" || value == "FALSE" {
            return false
        }
        return true
    }()
#endif
    // Per-window state for the macOS 26 mouse-moved fallback. `acceptsMouseMovedEvents`
    // is an NSWindow-wide setting and a single `.mouseMoved` local monitor is enough
    // to service every terminal view in the window, so this state is shared per window
    // rather than per view (multiple terminal views can share a window, e.g. a
    // split-pane host). It is a reference type so the monitor and the weak view set
    // can be mutated in place while held in the registry.
    @MainActor
    private final class MouseMovedFallbackWindowState {
        // The window's `acceptsMouseMovedEvents` value before we turned it on, so we
        // can put it back when the last interested terminal view stops tracking.
        let originalAcceptsMouseMovedEvents: Bool
        // The single local monitor servicing this window (removed with the last view).
        var monitor: Any?
        // The terminal views in this window that currently want move tracking.
        let views = NSHashTable<TerminalView>.weakObjects()

        init(originalAcceptsMouseMovedEvents: Bool) {
            self.originalAcceptsMouseMovedEvents = originalAcceptsMouseMovedEvents
        }
    }

    // AppKit owns this registry. Every access stays on the main actor.
    @MainActor
    private static var mouseMovedFallbackWindowStates: [ObjectIdentifier: MouseMovedFallbackWindowState] = [:]

    @MainActor
    private static func beginWindowMouseMovedFallback(view: TerminalView, window: NSWindow) {
        let identifier = ObjectIdentifier(window)
        let state: MouseMovedFallbackWindowState
        if let existing = mouseMovedFallbackWindowStates[identifier] {
            state = existing
        } else {
            state = MouseMovedFallbackWindowState(originalAcceptsMouseMovedEvents: window.acceptsMouseMovedEvents)
            mouseMovedFallbackWindowStates[identifier] = state
            window.acceptsMouseMovedEvents = true
            // A single window-scoped monitor dispatches to whichever view the pointer is
            // over. It captures only the window identifier (a value), never the window or
            // the state, so nothing is retained. Note: local monitors do not fire while
            // the application is inactive, so background mouse-move reporting that the old
            // `.activeAlways` tracking area provided is not available on macOS 26.
            state.monitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { event in
                MainActor.assumeIsolated {
                    TerminalView.dispatchWindowMouseMoved(event, windowIdentifier: identifier)
                }
                // Never consume the event: sibling/overlay `.mouseMoved`
                // tracking areas and AppKit's normal first-responder delivery
                // must still see it.
                return event
            }
        }
        state.views.add(view)
    }

    // `window` may be nil if it was deallocated before the view's deinit ran (ARC zeroes
    // the weak reference first). The identifier still lets us drop the registry entry so a
    // later NSWindow reusing the same address does not inherit stale state.
    @MainActor
    private static func endWindowMouseMovedFallback(view: TerminalView, identifier: ObjectIdentifier, window: NSWindow?) {
        guard let state = mouseMovedFallbackWindowStates[identifier] else { return }
        state.views.remove(view)
        guard state.views.allObjects.isEmpty else { return }

        mouseMovedFallbackWindowStates.removeValue(forKey: identifier)
        if let monitor = state.monitor {
            NSEvent.removeMonitor(monitor)
            state.monitor = nil
        }
        // Restore the original setting only if it is still the `true` we wrote. If the host
        // changed it out from under us we leave its choice in place rather than clobber it.
        if let window, window.acceptsMouseMovedEvents {
            window.acceptsMouseMovedEvents = state.originalAcceptsMouseMovedEvents
        }
    }

    // Called on the main thread from the per-window monitor. Delivers the move to every
    // terminal view in the window; each view decides whether the pointer is over it.
    @MainActor
    private static func dispatchWindowMouseMoved(_ event: NSEvent, windowIdentifier: ObjectIdentifier) {
        let views = mouseMovedFallbackWindowStates[windowIdentifier]?.views.allObjects ?? []

        for view in views {
            view.handleWindowMouseMoved(event)
        }
    }

    /// Drives the window registry without requiring an active AppKit event
    /// service in a headless test process.
    @MainActor
    static func dispatchWindowMouseMovedForTesting(_ event: NSEvent, window: NSWindow) {
        let identifier = ObjectIdentifier(window)
        let views = mouseMovedFallbackWindowStates[identifier]?.views.allObjects ?? []
        for view in views {
            view.mouseMoved(with: event)
        }
    }

    struct FontSet {
        public let normal: NSFont
        let bold: NSFont
        let italic: NSFont
        let boldItalic: NSFont
        let baseNormal: NSFont
        let unCascadedPrimaryFaces: [CTFont]
        let cascadeSignature: UInt64
        
        static var defaultFont: NSFont {
            if #available(macOS 10.15, *)  {
                return NSFont.monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
            } else {
                return NSFont(name: "Menlo Regular", size: NSFont.systemFontSize) ?? NSFont(name: "Courier", size: NSFont.systemFontSize)!
            }
        }
        
        public init(font baseFont: NSFont, fontSize: CGFloat? = nil, fallbackFonts: [NSFont] = []) {
            let resolved = FontCascade.buildFaces(from: baseFont, fallbackFonts: fallbackFonts)
            self.baseNormal = resolved.baseNormal
            self.normal = resolved.normal
            self.bold = resolved.bold
            self.italic = resolved.italic
            self.boldItalic = resolved.boldItalic
            self.unCascadedPrimaryFaces = resolved.unCascadedPrimaryFaces
            self.cascadeSignature = resolved.cascadeSignature
        }

        // Expected by the shared rendering code
        func underlinePosition () -> CGFloat
        {
            return normal.underlinePosition
        }

        // Expected by the shared rendering code
        func underlineThickness () -> CGFloat
        {
            return normal.underlineThickness
        }
    }
    
    /**
     * The delegate that the TerminalView uses to interact with its hosting
     */
    public weak var terminalDelegate: TerminalViewDelegate? {
        didSet {
            refreshKittyClipboardCapabilities()
        }
    }
    /// If true, the caret view will show different shapes depending on the focus
    /// otherwise, it will behave like it is focused
    public var caretViewTracksFocus: Bool {
        get {
            return caretView.tracksFocus
        }
        set {
            caretView.tracksFocus = newValue
#if canImport(MetalKit)
            frameDriver.markDirty()
#endif
        }
    }

    /// Keeps a blinking cursor visible while input is being sent by restarting
    /// its blink interval after every input payload. Defaults to `true`.
    public var cursorBlinkResetsOnInput = true

    /// Controls whether rendering pauses while the window is not visible.
    /// The default is `true`. A rendering benchmark can set this to `false`
    /// so window occlusion does not invalidate its measurements.
    public var suspendsRenderingWhenNotVisible: Bool {
        get { frameDriver?.isVisibilitySuspensionEnabled ?? true }
        set {
            precondition(Thread.isMainThread)
            frameDriver?.setVisibilitySuspensionEnabledOnMain(newValue)
        }
    }

    var accessibility: AccessibilityService = AccessibilityService()
    /// The selection VoiceOver last heard of.
    var accessibilitySelection: SnapshotSelectionState = .empty
    var search: SearchService!
    private var findBar: (any TerminalFindBar)?
    /// What showing the find bar changed in it, to undo when it is discarded.
    private var findBarConstraints: [NSLayoutConstraint] = []
    private var findBarTranslatedAutoresizingMask = true
    /// The delayed count of matches for the find bar.
    private var findCountTimer: Timer?
    /// The find bar's count is older than the search it describes.
    private var findCountPending = false
    /// The search generation the find bar's count was taken at.
    private var findCountGeneration: Int?
    /// Shares the query with other applications. Tests use a private one.
    var findPasteboard = NSPasteboard(name: .find)
    /// Makes the find bar this view shows; `nil` selects the built-in one.
    ///
    /// The view calls this the first time it needs a find bar and keeps the
    /// result. Setting the property discards a find bar made earlier; if that
    /// one was showing, the new one takes its place with the same query.
    public var findBarProvider: (() -> any TerminalFindBar)? {
        didSet {
            replaceFindBar()
        }
    }
    /// The most matches counted for the find bar's status.
    static let findBarMatchLimit = 1000
    /// How long typing must pause before the matches are counted.
    static let findCountDelay: TimeInterval = 0.15
    /// How often a showing count is checked against new output.
    static let findCountRefreshInterval: TimeInterval = 0.5
    var debug: TerminalDebugView?
    let viewStateLock = NSLock()
    /// Cropped bitmaps for the Kitty placements on screen, reused between
    /// repaints. Building a crop copies the visible pixels and makes a new
    /// image, which is far too expensive to repeat on every frame - a cursor
    /// blink alone would rebuild every placement.
    nonisolated let kittyPlacementImageCache = Locked([KittyPlacementImageKey: TTImage]())
    nonisolated let crossThreadState = Locked(TerminalViewCrossThreadState())
    nonisolated let frameSignal = FrameDriverSignal()
    public nonisolated let inputSender = TerminalInputSender()
    public nonisolated let feedSender = TerminalFeedSender()
    final var frameDriver: FrameDriver!
    // viewStateLock-guarded mirror of terminal.reverseColors (DECSCNM); see
    // effectiveNativeForegroundColor for why draw paths must not read the
    // terminal's flag directly. Access via reverseColorsActiveValue()/
    // setReverseColorsActive().
    var textBlinkVisible = true
    var textBlinkTimer: Timer?
    var textBlinkObservers: [(NotificationCenter, NSObjectProtocol)] = []
    var textBlinkApplicationActive = true
    /// Owns the mutable snapshot and renderer state. The view exchanges only
    /// checked-Sendable frame values with it.
    nonisolated let renderOwner = TerminalRenderOwner()

    var cursorColorIsDefault = true
    var cursorTextColorIsDefault = true

    // Guards the diagnostics counters, which the parse thread increments once
    // per batch. Deliberately not the terminal lock: see recordFedBytes.
    /// Builds styled segments for the Core Graphics draw path. The Metal
    /// renderer owns a separate instance, so the two never share a cache.
    let textBuilder = SnapshotTextBuilder()

    nonisolated let diagnosticsState = Locked(TerminalView.Diagnostics())
    /// Counts the output batches fed through the feed sender. Only the iOS text input reads
    /// it; it is declared here because the shared feed path increments it.
    nonisolated let outputGeneration = Locked(0)
#if canImport(MetalKit)
    var metalView: (NSView & MetalRenderTarget)?
    private var metalDrawDelegate: MetalMainActorDrawDelegate?
    /// Prepares and draws frames off the main thread. Non-nil only for the
    /// layer surface (io-gaps.md G1, WO-F4).
    ///
    /// Assigned on main, but read from the parse thread as well, so every
    /// access goes through `viewStateLock` — see `activeRenderLoop()`.
    private var renderLoopStorage: RenderLoop?

    /// The running render loop, or nil. Safe from any thread.
    func activeRenderLoop () -> RenderLoop? {
        viewStateLock.lock()
        let loop = renderLoopStorage
        viewStateLock.unlock()
        guard let loop, loop.isRunning else { return nil }
        return loop
    }

    var renderLoop: RenderLoop? {
        viewStateLock.lock()
        defer { viewStateLock.unlock() }
        return renderLoopStorage
    }
    /// Experimental GPU path: CoreText glyph atlas + Metal quads.
    /// Limitations: image caching is basic; GPU path is still evolving.
    private var useMetalRenderer = false
    /// The NSWindow that the current `metalView`'s CAMetalLayer is bound to.
    /// CAMetalLayer's binding to a window's WindowServer surface doesn't
    /// survive being reparented across NSWindow instances — `present(_:)`
    /// silently no-ops on the new window, leaving the terminal frozen on its
    /// last frame. When `viewDidMoveToWindow` fires with a different window,
    /// we rebuild the MTKView so a fresh CAMetalLayer binds to it.
    private weak var metalBoundWindow: NSWindow?
    /// Controls how the Metal renderer builds GPU buffers each frame.
    ///
    /// The default is ``MetalBufferingMode/perRowPersistent``, which caches
    /// per-row vertex data and only rebuilds dirty rows. Switch to
    /// ``MetalBufferingMode/perFrameAggregated`` for workloads that repaint
    /// most of the screen every frame.
    ///
    /// You can change this property at any time; the renderer picks up the
    /// new mode on the next frame.
    public var metalBufferingMode: MetalBufferingMode = .perRowPersistent

    /// Controls how monochrome glyph coverage is blended by the Metal renderer.
    public var metalTextBlending: MetalTextBlending = .native {
        didSet {
            guard metalTextBlending != oldValue else { return }
            withTerminal { $0.updateFullScreen() }
            frameDriver.markDirty()
        }
    }

    /// Overrides the backing scale used by the Metal renderer.
    ///
    /// Client applications that apply their own view transforms can set this
    /// to the effective on-screen pixels-per-point value so Metal rasterizes
    /// glyphs at the same scale the transformed view is displayed at.
    public var metalScaleFactorOverride: CGFloat? {
        didSet {
            guard oldValue != metalScaleFactorOverride else { return }
            guard useMetalRenderer else { return }
            let scale = metalRenderingScaleFactor()
            metalView?.renderContentsScale = scale
            metalView?.renderDrawableSize = CGSize(width: bounds.width * scale,
                                                    height: bounds.height * scale)
            frameDriver.markDirty()
        }
    }

    /// Whether the terminal view is currently using the Metal GPU renderer.
    ///
    /// Returns `true` after a successful call to ``setUseMetal(_:)`` with
    /// `true`, and `false` otherwise.
    public var isUsingMetalRenderer: Bool {
        return useMetalRenderer
    }

    /// Draws one Metal frame immediately when the Metal renderer is active.
    ///
    /// Normal applications do not need this method. It supports deterministic
    /// snapshots and tests when the main run loop cannot process an on-demand
    /// `MTKView` draw before the snapshot starts.
    public func drawMetalFrameNow() {
        guard useMetalRenderer, metalView != nil, renderOwner.hasMetalRenderer else { return }
        // The render loop owns the snapshot while it is running, so borrow it
        // rather than racing it. Rare and main-thread-only, so the wait is not
        // on any hot path.
        withRenderLoopSuspended {
            guard refreshSnapshotForMetal() else { return }
            if metalView?.needsExternalDrawCall == true {
                renderOwner.renderMetal()
            } else if let frame = metalView?.acquireDrawableFrame() {
                renderOwner.renderMetal(frame: frame)
            }
            renderOwner.discardPreparedMetalSnapshot()
        }
    }

    /// True when frames are prepared and drawn on the render loop rather than
    /// on the main thread.
    ///
    /// Only the layer surface can do this: `MTKView` draws from AppKit's
    /// display cycle, which is main-thread only (io-gaps.md G1, WO-F4).
    var usesRenderLoop: Bool {
        activeRenderLoop() != nil
    }

    /// Whether frames are being prepared and drawn on a render loop rather
    /// than on the main thread.
    ///
    /// Public because a report that names the renderer must ask what actually
    /// ran rather than re-derive it from the launch flags — the two drifted
    /// apart the moment the default changed, and a mislabelled row is worse
    /// than no row.
    public var isUsingRenderLoop: Bool {
        usesRenderLoop
    }

    func startRenderLoopIfNeeded () {
        guard usesMetalLayerSurfaceSetting, metalView?.needsExternalDrawCall == true else {
            return
        }
        let owner = renderOwner
        let applyEffects: @MainActor @Sendable (MainFrameEffects) -> Void = { [weak self] effects in
            guard let self else { return }
            var effects = effects
            // A resize applied at once on main can come after this frame
            // resized the terminal, and it has reported the newer size.
            // Do not report the older one after it.
            if let resized = effects.resizedTo {
                let current = self.withTerminal {
                    FrameTerminalSize(cols: $0.cols, rows: $0.rows)
                }
                if resized != current {
                    effects.resizedTo = nil
                }
            }
            self.applyFrameSideEffects(effects)
        }
        let loop = RenderLoop {
            guard let effects = owner.renderPublishedFrame() else { return }
            Task { @MainActor in applyEffects(effects) }
        }
        viewStateLock.lock()
        renderLoopStorage = loop
        viewStateLock.unlock()
        loop.start()
    }

    func stopRenderLoop () {
        viewStateLock.lock()
        let loop = renderLoopStorage
        renderLoopStorage = nil
        viewStateLock.unlock()
        loop?.invalidate()
    }

    /// Runs `body` on the main thread with no frame in flight.
    ///
    /// Use it for anything structural: replacing the surface, tearing the
    /// renderer down, drawing a frame synchronously. Must not be called while
    /// holding the terminal lock — see `RenderLoop.frameLock`.
    func withRenderLoopSuspended<T> (_ body: () -> T) -> T {
        guard let renderLoop, renderLoop.isRunning else { return body() }
        renderLoop.frameLock.lock()
        defer { renderLoop.frameLock.unlock() }
        return body()
    }

#endif

    var cellDimension: CellDimension!
    /// The backing scale `cellDimension` was snapped to; see `computeFontDimensions`.
    var cellDimensionBackingScale: CGFloat = 1
    var caretView: CaretView!
    var _fontSmoothing: Bool = true
    var _lineSpacing: CGFloat = 1.0
    var terminal: Terminal!

    /// Marked (uncommitted) text from an input source (IME, dictation, etc.).
    private var markedTextStorage: NSAttributedString?
    private var markedSelectedRange: NSRange = NSRange(location: NSNotFound, length: 0)
    private var markedTextOverlay: DictationOverlayTextView?
    /// The measured advance of each cluster the overlay has shown, for `font`.
    private var markedTextAdvanceCache: (font: NSFont, cascadeSignature: UInt64, advances: [String: CGFloat])?
    /// Line 1 of the marked-text overlay, in view coordinates, for `firstRect`.
    /// It is not the caret's rect when line 1 starts on the row below the caret.
    private var markedTextFirstLineRect: NSRect?
    private var progressBarView: TerminalProgressBarView?
    private(set) var progressReportTimer: Timer?
    var schedulesProgressReportTimer = true
    private enum UIShutdownState {
        case active
        case stopping
        case stopped
    }
    private var uiShutdownState = UIShutdownState.active

    /// Tracks the selection state of the terminal, and can be used to set it
    /// programmatically (see `SelectionService`).
    var selection: SelectionService!
    private var scroller: NSScroller!
    private var overlayScrollerIndicator: OverlayScrollerIndicator!
    private var overlayScrollerHideTimer: Timer?
    private var overlayScrollerFadeGeneration = 0
    private var overlayScrollerIsTracking = false
    
    // Attribute dictionary, maps a console attribute (color, flags) to the corresponding dictionary
    // of attributes for an NSAttributedString
    var attributes: [Attribute: [NSAttributedString.Key:Any]] = [:]
    var urlAttributes: [Attribute: [NSAttributedString.Key:Any]] = [:]
    
    
    // Cache for the colors in the 0..255 range
    var colors: [NSColor?] = Array(repeating: nil, count: 256)
    var trueColors: [Attribute.Color:NSColor] = [:]
    var transparent = TTColor.transparent ()
    var isBigSur = true
    
    /// This flag is automatically set to true after the initializer is called, if running on a system older than BigSur.
    /// Starting with BigSur any screen updates will invoke the draw() method with the whole region, regardless
    /// of how much changed.   Setting this to true, will disable this OS behavior, setting it to false, will keep
    /// the original BigSur behavior to redraw the whole region.
    ///
    /// For more details on this see:
    /// https://gist.github.com/lukaskubanek/9a61ac71dc0db8bb04db2028f2635779
    /// https://developer.apple.com/forums/thread/663256?answerId=646653022#646653022
    public var disableFullRedrawOnAnyChanges = false
    var fontSet: FontSet

    /// Options used to create the `Terminal` that backs this view; set by `init(frame:font:options:)`,
    /// consumed by `setupOptions` when the view creates its terminal
    var startupOptions: TerminalOptions = TerminalOptions.default

    /// The font to use to render the terminal
    public var font: NSFont {
        get {
            return fontSet.baseNormal
        }
        set {
            fontSet = FontSet (font: newValue, fallbackFonts: fallbackFonts)
            resetFont()
            selectNone()
        }
    }

    /// Ordered fallback fonts consulted when the primary terminal font lacks a
    /// glyph, ahead of any caller-supplied cascade list on ``font`` and the
    /// system default cascade list.
    ///
    /// Each fallback font is automatically resized to match `font.pointSize`,
    /// and bold/italic variants are derived for styled terminal cells.
    /// `fallbackFonts` is preserved across ``font`` changes and
    /// ``resetFontSize()``. Changing this property invalidates renderer caches
    /// and triggers a redraw without altering terminal cell metrics or grid
    /// dimensions.
    ///
    /// For per-codepoint symbol placement policies (such as Nerd Font icons),
    /// see ``glyphFallbackProvider``. For full details, see <doc:Customization>.
    public var fallbackFonts: [NSFont] = [] {
        didSet {
            applyFallbackFontsChange()
        }
    }

    private func applyFallbackFontsChange () {
        fontSet = FontSet (font: fontSet.baseNormal, fallbackFonts: fallbackFonts)
        markedTextAdvanceCache = nil
        resetCaches ()
        if terminal != nil {
            withTerminal { $0.updateFullScreen () }
        }
        invalidateTerminalContents ()
        needsDisplay = true
    }
    
    public init(frame: CGRect, font: NSFont?) {
        self.fontSet = FontSet (font: font ?? FontSet.defaultFont)

        super.init (frame: frame)
        _nativeFg = NSColor.textColor
        _nativeBg = NSColor.textBackgroundColor
        setup()
    }

    /// Creates a terminal view with explicit startup options; the `cols` and `rows` in the options
    /// are used as-is for a zero-sized frame, and are otherwise recomputed from the frame size
    public init(frame: CGRect, font: NSFont? = nil, options: TerminalOptions) {
        self.startupOptions = options
        self.fontSet = FontSet (font: font ?? FontSet.defaultFont)

        super.init (frame: frame)
        _nativeFg = NSColor.textColor
        _nativeBg = NSColor.textBackgroundColor
        setup()
    }


    public override init (frame: CGRect)
    {
        self.fontSet = FontSet (font: FontSet.defaultFont)
        super.init (frame: frame)
        _nativeFg = NSColor.textColor
        _nativeBg = NSColor.textBackgroundColor
        setup()
    }
    
    public required init? (coder: NSCoder)
    {
        self.fontSet = FontSet (font: FontSet.defaultFont)
        super.init (coder: coder)
        _nativeFg = NSColor.textColor
        _nativeBg = NSColor.textBackgroundColor
        setup()
    }
    
    private func setup()
    {
        wantsLayer = true
        // AppKit sends stage-2 pressure events only when the view requests a
	// deep-click pressure behavior before the pointer press starts.
        pressureConfiguration = NSPressureConfiguration(pressureBehavior: .primaryDeepClick)
        isBigSur = ProcessInfo.processInfo.isOperatingSystemAtLeast(OperatingSystemVersion(majorVersion: 11, minorVersion: 0, patchVersion: 0))
        if isBigSur {
            disableFullRedrawOnAnyChanges = true
        }
        if #available(macOS 14, *) {
            self.clipsToBounds = true
        }
        setupScroller()
        setupFrameDriver()
        eventQueue.configure(
            onDrain: { [weak self] event in
                self?.applyTerminalEvent(event)
            },
            canDeliverInline: { [weak self] in
                guard let self, let terminal = self.terminal else { return false }
                return !terminal.terminalLock.isLockedByCurrentThread
            })
        setupOptions()
        configureInputSender()
        configureFeedSender()
        updateTerminalFocus()
        setupProgressBar()
    }

#if canImport(MetalKit)
    /// Enables or disables GPU-accelerated rendering via Metal.
    ///
    /// When enabled, the terminal view replaces its CoreGraphics rendering
    /// path with a Metal-based renderer that rasterizes glyphs into a
    /// texture atlas and draws cells as GPU quads. This can significantly
    /// reduce CPU usage for large or rapidly-updating terminals.
    ///
    /// Metal rendering is **disabled by default**. Call this method after
    /// the view has been added to a window:
    ///
    /// ```swift
    /// try terminalView.setUseMetal(true)
    /// ```
    ///
    /// You can switch back to CoreGraphics at any time by passing `false`.
    ///
    /// - Parameter enabled: Pass `true` to activate Metal rendering, or
    ///   `false` to revert to CoreGraphics.
    /// - Throws: ``MetalError`` if the Metal device or pipeline cannot be
    ///   initialized (for example, on hardware without Metal support).
    public func setUseMetal(_ enabled: Bool) throws {
        if enabled == useMetalRenderer {
            return
        }
        if enabled {
            try updateMetalRenderer(enabled: true)
            useMetalRenderer = true
        } else {
            try updateMetalRenderer(enabled: false)
            useMetalRenderer = false
        }
    }

    private func updateMetalRenderer(enabled: Bool) throws {
        if enabled {
            if metalView != nil {
                return
            }
            guard let device = MTLCreateSystemDefaultDevice() else {
                throw MetalError.deviceUnavailable
            }
            let surface = makeMetalView(frame: bounds, device: device)
            let renderer = try MetalTerminalRenderer(target: surface)
            let frameSignal = frameDriver.signal
            renderer.requestRedraw = { frameSignal.markDirty() }
            renderOwner.installMetalRenderer(
                renderer,
                needsExternalDraw: surface.needsExternalDrawCall)
            metalDrawDelegate = bindSurface(surface)
            insertMetalView(surface, replacing: nil)
            metalView = surface
            metalBoundWindow = window
            startRenderLoopIfNeeded()
            updateBackingLayerBackground()
            needsDisplay = false
            surface.requestDisplay()
        } else {
            stopRenderLoop()
            guard renderOwner.removeMetalRenderer() else {
                startRenderLoopIfNeeded()
                throw MetalError.rendererBusy
            }
            detachMetalRendererUI()
        }
    }

    /// Detaches the Metal surface after the render owner has released it.
    private func detachMetalRendererUI() {
        unbindSurface(metalView)
        metalView?.removeFromSuperview()
        metalView = nil
        metalDrawDelegate = nil
        metalBoundWindow = nil
        updateBackingLayerBackground()
        if let caretView = caretView {
            caretView.isHidden = false
            caretView.updateCursorStyle()
        }
        needsDisplay = true
        invalidateTerminalContents()
    }

    func metalRenderingScaleFactor() -> CGFloat {
        max(1, metalScaleFactorOverride ?? backingScaleFactor())
    }

    /// The value `usesMetalLayerSurface` starts at. `SWIFTTERM_METAL_LAYER=0`
    /// picks the `MTKView` surface at launch, the same way `--metal` picks the
    /// renderer at launch — an initial value, not the switch itself.
    static let defaultUsesMetalLayerSurface =
        ProcessInfo.processInfo.environment["SWIFTTERM_METAL_LAYER"] != "0"

    /// Whether the renderer draws into a `CAMetalLayer` this view owns, which
    /// is what lets frames be prepared and drawn on a render loop instead of
    /// the main thread (io-gaps.md G1).
    ///
    /// **On by default since WO-F5.** On the bidi flood the main-thread stall
    /// p99 is 0.03–0.12 ms against 6.9–19.1 ms for `MTKView`, with throughput
    /// and frame production unchanged.
    ///
    /// Settable at runtime, like ``setUseMetal(_:)``: setting it while Metal
    /// is active rebuilds the surface in place, so a misbehaving frame can be
    /// compared against the other surface without relaunching and losing
    /// whatever provoked it. `MTKView` remains the only surface on iOS.
    public var usesMetalLayerSurface: Bool {
        get { usesMetalLayerSurfaceSetting }
        set { try? setUsesMetalLayerSurface(newValue) }
    }

    /// Selects the Metal surface, rebuilding it if Metal is already running.
    ///
    /// Throws for the same reasons ``setUseMetal(_:)`` does — the rebuild can
    /// fail to create a device, renderer or shader library — in which case the
    /// view falls back to Core Graphics rather than keeping a dead surface.
    public func setUsesMetalLayerSurface(_ enabled: Bool) throws {
        guard usesMetalLayerSurfaceSetting != enabled else { return }
        usesMetalLayerSurfaceSetting = enabled
        // Not running Metal: the choice applies the next time it starts.
        guard useMetalRenderer else { return }
        try updateMetalRenderer(enabled: false)
        try updateMetalRenderer(enabled: true)
    }

    private var usesMetalLayerSurfaceSetting =
        TerminalView.defaultUsesMetalLayerSurface

    /// Builds the Metal surface configured for terminal rendering. Used by both
    /// initial Metal enablement and `rebindMetalRendererToWindow` so the two
    /// paths can never drift out of sync on configuration.

    /// Connects a surface to its renderer.
    ///
    /// The two surfaces are driven differently, and this is the only place
    /// that difference lives: `MTKView` calls its delegate from AppKit's
    /// display cycle, while the layer surface has no delegate and asks us for
    /// a frame through a closure — which is what lets a render loop take over
    /// in WO-F4.
    private func bindSurface(_ surface: NSView & MetalRenderTarget)
        -> MetalMainActorDrawDelegate?
    {
        if let mtkView = surface as? MTKView {
            let delegate = MetalMainActorDrawDelegate(terminalView: self,
                                                       renderOwner: renderOwner)
            mtkView.delegate = delegate
            return delegate
        } else if let layerView = surface as? TerminalMetalLayerView {
            let frameSignal = frameDriver.signal
            layerView.onNeedsDisplay = {
                // Marking dirty, not rendering: the surface asks for a frame
                // from AppKit's layout pass, and the render loop is what turns
                // that into a draw on the next tick.
                frameSignal.markDirty()
            }
        }
        return nil
    }

    private func unbindSurface(_ surface: (NSView & MetalRenderTarget)?) {
        if let mtkView = surface as? MTKView {
            mtkView.delegate = nil
        } else if let layerView = surface as? TerminalMetalLayerView {
            layerView.onNeedsDisplay = nil
        }
    }

    private func makeMetalView(frame: CGRect, device: MTLDevice) -> (NSView & MetalRenderTarget) {
        if usesMetalLayerSurfaceSetting {
            let layerView = TerminalMetalLayerView(frame: frame)
            layerView.autoresizingMask = [.width, .height]
            layerView.renderDevice = device
            // Same configuration the MTKView path applies below. Every one of
            // these matters and none of them show up in a pixel comparison.
            layerView.metalLayer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
            layerView.metalLayer.isOpaque = backgroundOpacity >= 1.0
            layerView.renderContentsScale = metalRenderingScaleFactor()
            return layerView
        }
        let mtkView = MTKView(frame: frame, device: device)
        mtkView.autoresizingMask = [.width, .height]
        mtkView.isPaused = true
        mtkView.enableSetNeedsDisplay = true
        // MTKView updates its layer geometry during AppKit layout on main.
        // The renderer must not resize the layer from its render thread.
        mtkView.autoResizeDrawable = true
        mtkView.framebufferOnly = true
        mtkView.colorPixelFormat = .bgra8Unorm
        // Tag the metal layer with sRGB so the compositor color-manages our
        // pixels the same way it color-manages the layer-backed NSView
        // (whose backing store is in the display colorspace). Without this,
        // CAMetalLayer is untagged and our raw bytes are treated as
        // already-in-display-gamut, producing oversaturated colors on
        // wide-gamut displays — most visible on selection highlights and
        // any non-default cell backgrounds. NSColor components resolved via
        // `usingColorSpace(.deviceRGB)` are sRGB-encoded on modern macOS,
        // so this is the colorspace they actually live in.
        if let metalLayer = mtkView.layer as? CAMetalLayer {
            metalLayer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
            // Composite through the layer when the background is translucent
            metalLayer.isOpaque = backgroundOpacity >= 1.0
        }
        return mtkView
    }

    /// Inserts the Metal view into the view hierarchy with the correct
    /// z-order: below the caret (which is hidden while Metal owns the
    /// cursor), with the scroller and the progress bar above it. When there
    /// is no attached caret view and `replacing` is non-nil, the new view takes
    /// the old one's z-position instead. Actually removing the old view is the
    /// caller's responsibility — the rebind path defers removal until after
    /// the new view has drawn its first frame so the hierarchy is never empty.
    func insertMetalView(_ newView: NSView, replacing oldView: NSView?) {
        if let caretView = caretView, caretView.superview === self {
            addSubview(newView, positioned: .below, relativeTo: caretView)
        } else if let oldView = oldView {
            addSubview(newView, positioned: .above, relativeTo: oldView)
        } else {
            addSubview(newView, positioned: .below, relativeTo: nil)
        }
        caretView?.disableAnimations()
        caretView?.isHidden = true
        if let scroller = scroller {
            addSubview(scroller, positioned: .above, relativeTo: newView)
            addSubview(overlayScrollerIndicator, positioned: .above, relativeTo: scroller)
        }
        // The Metal surface is opaque and covers the whole view, so the
        // progress bar has to be lifted back to the top of the stack.
        if let progressBarView {
            addSubview(progressBarView, positioned: .above, relativeTo: nil)
        }
    }

    /// Swaps in a fresh MTKView (and therefore a fresh CAMetalLayer) bound
    /// to the current window's CAContext.
    ///
    /// CAMetalLayer's WindowServer binding does not survive being reparented
    /// across NSWindow instances. After the reparent, `present(_:)` silently
    /// no-ops on the new window and the terminal stays frozen on its last
    /// frame. Apple exposes no public API to rebind an existing layer to a
    /// new context, so the only reliable fix is to recreate the MTKView.
    ///
    /// To avoid the visible CoreGraphics-fallback flash that a naive
    /// disable/enable toggle produces, the new view is built and inserted
    /// before the old one is removed, and we force a synchronous draw plus a
    /// belt-and-braces `setNeedsDisplay` so the new layer has content the
    /// moment it is in the hierarchy.
    ///
    /// On failure (renderer init throws), we fall back to CoreGraphics
    /// rendering rather than leaving a frozen Metal view in place — a
    /// degraded but responsive terminal beats a dead one.
    private func rebindMetalRendererToWindow(_ targetWindow: NSWindow) {
        // Swapping the surface out from under an in-flight frame would have the
        // render loop present into a layer that is already off screen.
        withRenderLoopSuspended {
            rebindMetalRendererToWindowLocked(targetWindow)
        }
        // Outside the suspension on purpose: stopping the loop waits on the
        // same lock, so doing it from the failure path inside would deadlock.
        if metalView == nil {
            stopRenderLoop()
        }
    }

    private func rebindMetalRendererToWindowLocked(_ targetWindow: NSWindow) {
        guard useMetalRenderer, let oldView = metalView else { return }
        // Reuse the old view's MTLDevice when possible so we don't churn
        // GPUs unnecessarily on multi-GPU or eGPU setups.
        guard let device = oldView.renderDevice ?? MTLCreateSystemDefaultDevice() else {
            disableMetalRendererAfterRebindFailure(error: MetalError.deviceUnavailable)
            return
        }

        let newView = makeMetalView(frame: oldView.frame, device: device)

        let newRenderer: MetalTerminalRenderer
        do {
            newRenderer = try MetalTerminalRenderer(target: newView)
            let frameSignal = frameDriver.signal
            newRenderer.requestRedraw = { frameSignal.markDirty() }
        } catch {
            disableMetalRendererAfterRebindFailure(error: error)
            return
        }
        guard renderOwner.replaceMetalRenderer(
            newRenderer,
            needsExternalDraw: newView.needsExternalDrawCall)
        else {
#if canImport(os)
            os_log("SwiftTerm: kept the current Metal surface because its renderer is busy",
                   type: .error)
#endif
            return
        }
        let newDrawDelegate = bindSurface(newView)

        // Critical sequence: the new layer must have visible content before
        // the old view is removed. Force a synchronous draw, plus a
        // `setNeedsDisplay` belt-and-braces in case the synchronous draw bails
        // out (e.g. the new layer hasn't acquired its first drawable yet).
        insertMetalView(newView, replacing: oldView)
        if refreshSnapshotForMetal() {
            if newView.needsExternalDrawCall {
                renderOwner.renderMetal()
            } else if let frame = newView.acquireDrawableFrame() {
                renderOwner.renderMetal(frame: frame)
            }
            renderOwner.discardPreparedMetalSnapshot()
        }
        newView.requestDisplay()

        unbindSurface(oldView)
        oldView.removeFromSuperview()

        metalView = newView
        metalDrawDelegate = newDrawDelegate
        metalBoundWindow = targetWindow
    }

    /// Tears down the Metal renderer and reverts to CoreGraphics rendering
    /// after an unrecoverable rebind failure. Keeps the terminal usable when
    /// the GPU path can't be restored.
    private func disableMetalRendererAfterRebindFailure(error: Error) {
        guard renderOwner.removeMetalRenderer() else {
#if canImport(os)
            os_log("SwiftTerm: could not replace or remove the busy Metal renderer: %{public}@",
                   type: .error, String(describing: error))
#endif
            return
        }
#if canImport(os)
        os_log("SwiftTerm: Metal renderer rebind failed; falling back to CoreGraphics: %{public}@",
               type: .error, String(describing: error))
#endif
        unbindSurface(metalView)
        metalView?.removeFromSuperview()
        metalView = nil
        metalDrawDelegate = nil
        metalBoundWindow = nil
        useMetalRenderer = false
        if let caretView = caretView {
            caretView.isHidden = false
            caretView.updateCursorStyle()
        }
        needsDisplay = true
        invalidateTerminalContents()
    }
#endif

    /// Draws a frame as part of being unhidden.
    ///
    /// The frame driver runs on `NSView.displayLink(target:selector:)`, which
    /// does not fire while the view is hidden, so a hidden terminal draws
    /// nothing; output that arrives meanwhile only marks the driver dirty.
    /// Without this, the first frame after unhiding waits for the next
    /// display-link tick, and until then the layer shows the content from
    /// before the view was hidden. A host that hides inactive terminals and
    /// unhides one as part of a busy main-thread update (switching tabs) shows
    /// that old screen for as long as the update keeps the main thread.
    ///
    /// AppKit also sends this when the view or an ancestor is removed from a
    /// hidden ancestor, and a view can be unhidden while it is in no window or
    /// in an occluded one; nothing is drawn in those cases.
    open override func viewDidUnhide() {
        super.viewDidUnhide()
        guard uiShutdownState == .active,
              window != nil,
              !hasHiddenAncestor,
              frameDriver?.isVisibilitySuspended != true
        else { return }
        drawFrameOnUnhide()
    }

    /// Walks `isHidden` up the hierarchy instead of trusting the cached
    /// `isHiddenOrHasHiddenAncestor`: when a container of this view is removed
    /// from a hidden ancestor, AppKit has already cleared the container's
    /// cached flag by the time this view gets `viewDidUnhide`, while the
    /// container's superview is still the hidden one.
    private var hasHiddenAncestor: Bool {
        var ancestor = superview
        while let view = ancestor {
            if view.isHidden { return true }
            ancestor = view.superview
        }
        return false
    }

    /// `frameTick` for `viewDidUnhide`. The frame is prepared and submitted
    /// now, but its side effects, which include delegate callbacks such as
    /// `scrolled` and `rangeChanged`, are delivered on a later main-actor
    /// turn, the same contract the render loop has. Delivering them inside
    /// `isHidden = false` would run host code in the middle of whatever update
    /// is changing visibility.
    func drawFrameOnUnhide ()
    {
        guard let viewState = captureFrameViewState() else { return }
#if canImport(MetalKit)
        if usesRenderLoop {
            publishFrameViewState(viewState)
            renderLoop?.signal()
            return
        }
#endif
        guard let prepared = prepareFrame(viewState: viewState) else { return }
        updateCursorPosition(from: prepared.cursor, rowCount: prepared.cursorRowCount)
        submitFrameDraw(prepared)
        let effects = prepared.mainEffects
        Task { @MainActor [weak self] in
            guard let self, self.uiShutdownState == .active else { return }
            var effects = effects
            // Output can arrive, and a display-link frame can run, before this
            // Task: report the current scroll position, and drop a size that a
            // newer frame has already reported.
            let (current, scrollPosition) = self.withTerminal {
                (FrameTerminalSize(cols: $0.cols, rows: $0.rows), self.scrollPositionLocked())
            }
            effects.scrollPosition = scrollPosition
            // Use the blink rows from the latest frame. The captured rows can
            // stop a timer that a newer frame started, or start an old timer.
            effects.blinkRows = self.publishedBlinkRows()
            if let resized = effects.resizedTo, resized != current {
                effects.resizedTo = nil
            }
            self.applyFrameSideEffects(effects)
        }
    }

    open override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard uiShutdownState == .active else { return }
        frameDriver.bind(to: window == nil ? nil : self)
        hasFocus = window?.firstResponder === self
        updateTerminalFocus()
        // A view created before it had a window measured its cells against
        // the main screen; the window it lands in may be on another one.
        // On detach the helper does nothing, so the view keeps its grid until
        // it joins a window instead of re-measuring against the main screen.
        remeasureCellDimensionIfBackingScaleChanged()
        refreshCachedViewState()
        frameDriver.markDirty()
        if window == nil {
#if canImport(MetalKit)
            stopRenderLoop()
#endif
            stopWindowMouseMovedFallback()
            cancelLocalSelectionDragIfNeeded()
            stopSelectionAutoScrollTimer()
            stopFocusNotifications()
            stopTextBlinking()
            updatePointerFlagsFollowing()
        } else {
            setupFocusNotification()
            setupTextBlinking()
            startWindowMouseMovedFallback()
            updateTextBlinkLifecycle()
            updatePointerFlagsFollowing()
        }
#if canImport(MetalKit)
        guard useMetalRenderer, let currentWindow = window else { return }
        if currentWindow !== metalBoundWindow {
            rebindMetalRendererToWindow(currentWindow)
        }
        startRenderLoopIfNeeded()
#endif
    }

    open override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        guard uiShutdownState == .active else { return }
        // This also fires for color space changes, where the grid is still
        // right and a full re-measure (and the resize it can imply) would be
        // wrong. The re-measure refreshes the cached view state itself, and
        // does nothing while the view has no window.
        if !remeasureCellDimensionIfBackingScaleChanged() {
            refreshCachedViewState()
        }
        frameDriver.markDirty()
    }

    open override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        // Dynamic NSColor objects keep their identity when Aqua changes. Make
        // every renderer resolve them again and schedule a frame with the new
        // effective appearance.
        colorsChangedOnMain()
    }
    
    /// AppKit keeps the first responder when a window loses key status. Terminal
    /// focus therefore depends on both responder ownership and window activation.
    private func updateTerminalFocus() {
        guard uiShutdownState == .active, terminal != nil else { return }
        let focused = hasFocus
        // Releases can be lost when either the responder or the key window changes.
        if !focused { keyboardRouter.focusLost() }
        withTerminal { terminal in
            if terminal.reportedFocusState != focused {
                terminal.setTerminalFocus(focused)
            }
        }
        caretView.updateCursorStyle()
        frameDriver.markDirty()
    }

    var becomeKeyObserver, resignKeyObserver: NSObjectProtocol?
    
    @MainActor
    func setupFocusNotification() {
        let center = NotificationCenter.default
        if becomeKeyObserver == nil {
            becomeKeyObserver = center.addObserver(
                forName: NSWindow.didBecomeKeyNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                let changedWindow = notification.object as? NSWindow
                MainActor.assumeIsolated {
                    guard let self, let changedWindow,
                          self.window === changedWindow else { return }
                    self.updateTerminalFocus()
                }
            }
        }
        if resignKeyObserver == nil {
            resignKeyObserver = center.addObserver(
                forName: NSWindow.didResignKeyNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                let changedWindow = notification.object as? NSWindow
                MainActor.assumeIsolated {
                    guard let self, let changedWindow,
                          self.window === changedWindow else { return }
                    self.cancelLocalSelectionDragIfNeeded()
                    self.updateTerminalFocus()
                }
            }
        }
    }

    @MainActor
    private func stopFocusNotifications() {
        let center = NotificationCenter.default
        if let becomeKeyObserver {
            center.removeObserver(becomeKeyObserver)
            self.becomeKeyObserver = nil
        }
        if let resignKeyObserver {
            center.removeObserver(resignKeyObserver)
            self.resignKeyObserver = nil
        }
    }

    private func setupProgressBar() {
        let bar = TerminalProgressBarView(frame: .zero)
        bar.isHidden = true
        // Topmost: the bar overlays the terminal content, the scroller and
        // any renderer surface, the same way Ghostty overlays its own.
        addSubview(bar, positioned: .above, relativeTo: nil)
        progressBarView = bar
        updateProgressBarFrame()
    }

    private func updateProgressBarFrame() {
        guard let progressBarView else { return }
        let height = TerminalProgressBarView.preferredHeight
        progressBarView.frame = CGRect(x: 0, y: bounds.height - height, width: bounds.width, height: height)
    }

    /// The silence that clears a bar the application started and never
    /// removed, when ``progressReportTimeout`` is left alone.
    public static let defaultProgressReportTimeout: TimeInterval = 15

    /// How long the view waits for the next OSC 9;4 report before it clears a
    /// bar the application started and never removed. `nil` turns that clear
    /// off and leaves the bar up until the application removes it.
    ///
    /// The wait is a safety net for a program that dies mid-report, and it
    /// assumes reports keep arriving while the work runs. A program that
    /// reports only at the start and the end of a long task looks silent in
    /// between and loses its bar halfway through, so a host that trusts its
    /// program to close every bar it opens can turn the net off. Setting this
    /// while a bar is on screen restarts the wait from now, and `nil` cancels
    /// a wait that is already running.
    public var progressReportTimeout: TimeInterval? = TerminalView.defaultProgressReportTimeout {
        didSet {
            guard progressBarView?.isHidden == false else { return }
            resetProgressReportTimer()
        }
    }

    @MainActor
    private func resetProgressReportTimer() {
        progressReportTimer?.invalidate()
        progressReportTimer = nil
        guard let progressReportTimeout else { return }
        let timer = Timer(timeInterval: progressReportTimeout, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.clearProgressReport()
            }
        }
        if schedulesProgressReportTimer {
            RunLoop.current.add(timer, forMode: .default)
        }
        progressReportTimer = timer
    }

    @MainActor
    private func clearProgressReport() {
        progressReportTimer?.invalidate()
        progressReportTimer = nil
        progressBarView?.apply(state: .remove, progress: nil)
    }

    @MainActor
    private func handleProgressReport(_ report: Terminal.ProgressReport) {
        if report.state == .remove {
            clearProgressReport()
            return
        }

        progressBarView?.apply(state: report.state, progress: report.progress)
        resetProgressReportTimer()
    }

    /// Permanently releases UI drivers and renderer resources.
    ///
    /// An owner must call this method when it permanently releases the view.
    /// A temporary `window == nil` transition is not permanent teardown.
    ///
    /// Returns `false` when committed GPU work is still active. In that case,
    /// the complete Metal graph stays attached and the owner must retry.
    @MainActor
    @discardableResult
    public func updateUiClosed() -> Bool {
        guard uiShutdownState != .stopped else { return true }
        uiShutdownState = .stopping
        frameDriver.shutdown()
#if canImport(MetalKit)
        stopRenderLoop()
        if useMetalRenderer {
            guard renderOwner.removeMetalRenderer() else { return false }
            detachMetalRendererUI()
            useMetalRenderer = false
        }
#endif
        cancelLocalSelectionDragIfNeeded()
        stopSelectionAutoScrollTimer()
        stopWindowMouseMovedFallback()
        stopFocusNotifications()
        stopTextBlinking()
        updatePointerFlagsFollowing()
        clearProgressReport()
        overlayScrollerHideTimer?.invalidate()
        overlayScrollerHideTimer = nil
        renderOwner.invalidateSynchronizedOutputWatchdog()
        uiShutdownState = .stopped
        return true
    }
    
    func setupOptions ()
    {
        setupOptions (width: getEffectiveWidth (size: bounds.size), height: bounds.height)
        layer?.backgroundColor = nativeBackgroundColor.cgColor
    }

    /// This controls whether the backspace should send ^? or ^H, the default is ^?
    /// The backspace key also sends ^H while the application sets DECBKM (`CSI ? 67 h`).
    public var backspaceSendsControlH: Bool = false
    
    var _nativeFg, _nativeBg: TTColor!
    var settingFg = false, settingBg = false
    func setNativeForegroundColorLocked (_ newValue: NSColor)
    {
        terminal.terminalLock.preconditionLocked()
        if settingFg { return }
        settingFg = true
        _nativeFg = newValue
        terminal.foregroundColor = newValue.getTerminalColor()
        refreshCachedViewState()
        settingFg = false
    }

    func setNativeBackgroundColorLocked (_ newValue: NSColor)
    {
        terminal.terminalLock.preconditionLocked()
        if settingBg { return }
        settingBg = true
        _nativeBg = newValue
        terminal.backgroundColor = newValue.getTerminalColor()
        updateBackingLayerBackground()
        refreshCachedViewState()
        settingBg = false
    }

    /// Keeps an opaque terminal color behind the Metal surface so a host does
    /// not show through before that surface obtains its first drawable. A
    /// translucent Metal background still needs a clear host layer; otherwise
    /// Core Animation would composite the same color and alpha twice.
    ///
    /// The Core Graphics path normally lets this layer paint the default
    /// background. With `translucentCellBackgrounds` over a translucent
    /// background the draw paints it instead, because explicit cell
    /// backgrounds must replace it rather than composite over it; the layer
    /// stays clear so the color is not painted twice.
    func updateBackingLayerBackground()
    {
        let background = effectiveNativeBackgroundColor
        let isOpaque = background.cgColor.alpha >= 1.0
        metalView?.layer?.isOpaque = isOpaque
        let layerPaintsBackground = isOpaque || (metalView == nil && !translucentCellBackgrounds)
        layer?.backgroundColor = layerPaintsBackground
            ? background.cgColor : NSColor.clear.cgColor
    }

    func setNativeForegroundColorFromTerminal (_ newValue: NSColor)
    {
        if settingFg { return }
        // An asynchronous echo must not apply once the model has moved on to a different color.
        // setupOptions broadcasts the defaults on every pass, and that echo can land on main after a host installed its own palette.
        if let terminal, withTerminal({ $0.foregroundColor }) != newValue.getTerminalColor() { return }
        settingFg = true
        _nativeFg = newValue
        refreshCachedViewState()
        settingFg = false
    }

    func setNativeBackgroundColorFromTerminal (_ newValue: NSColor)
    {
        if settingBg { return }
        // Stale-echo guard, see setNativeForegroundColorFromTerminal.
        // The setup-time default stamp used to echo a black background that overwrote a host background for one frame.
        if let terminal, withTerminal({ $0.backgroundColor }) != newValue.getTerminalColor() { return }
        settingBg = true
        // The terminal model stores RGB only. Keep the host opacity when its
        // asynchronous color callback reconstructs an opaque native color.
        let opacity = _nativeBg?.cgColor.alpha ?? 1.0
        _nativeBg = newValue.withAlphaComponent(opacity)
        refreshCachedViewState()
        settingBg = false
    }

    /**
     * This will set the native foreground color to the specified native color (UIColor or NSColor)
     * and will have this reflected into the underlying's terminal `foregroundColor` and
     * `backgroundColor`
     */
    public var nativeForegroundColor: NSColor {
        get { _nativeFg }
        set {
            guard terminal != nil else {
                setNativeForegroundColorFromTerminal(newValue)
                return
            }
            withTerminal { _ in
                setNativeForegroundColorLocked(newValue)
            }
        }
    }

    /**
     * This will set the native foreground color to the specified native color (UIColor or NSColor)
     * and will have this reflected into the underlying's terminal `foregroundColor` and
     * `backgroundColor`
     */
    public var nativeBackgroundColor: NSColor {
        get { _nativeBg }
        set {
            guard terminal != nil else {
                setNativeBackgroundColorFromTerminal(newValue)
                return
            }
            withTerminal { _ in
                setNativeBackgroundColorLocked(newValue)
            }
        }
    }
    
    /**
     * Opacity of the terminal's default background, in the 0...1 range (values are clamped).
     *
     * Values below 1 render the default background translucently, in the style of
     * Terminal.app's background opacity: only the default background is affected;
     * text, the caret, selections and cells with explicit background colors stay
     * fully opaque (see `translucentCellBackgrounds` to make explicit cell
     * backgrounds translucent as well). The opacity is carried in the alpha channel of
     * `nativeBackgroundColor`, so assigning that property with an alpha-bearing
     * color is equivalent.
     *
     * For the translucency to be visible, the hosting window must be configured
     * to composite it: `window.isOpaque = false` and a clear
     * `window.backgroundColor`.
     */
    public var backgroundOpacity: CGFloat {
        get {
            return _nativeBg.cgColor.alpha
        }
        set {
            let clamped = max (0.0, min (1.0, newValue))
            nativeBackgroundColor = _nativeBg.withAlphaComponent (clamped)
            colorsChanged ()
        }
    }

    /**
     * Whether cells with an explicit background color (ANSI, 256-color, truecolor)
     * share the default background's `backgroundOpacity`.
     *
     * `false` (the default) keeps them fully opaque, the way Terminal.app draws
     * them. `true` gives every cell background the default background's alpha, the
     * way iTerm2 does by default, so colored rows (diffs, prompts, TUI chrome) read
     * as part of one translucent surface instead of solid blocks over it. An
     * explicit background replaces the default background beneath it rather than
     * compositing over it, so it ends at exactly `backgroundOpacity`.
     *
     * Text keeps its opacity, and so does the same color used as a foreground.
     * Reverse-video highlights stay opaque either way, and this has no effect
     * while `backgroundOpacity` is 1. Kitty images placed below cell backgrounds
     * are not visible through a translucent explicit background.
     */
    public var translucentCellBackgrounds: Bool = false {
        didSet {
            guard translucentCellBackgrounds != oldValue else { return }
            colorsChanged ()
        }
    }

    /// Promotes bold ANSI foreground text to bright colors. When disabled,
    /// `collapseBrightColorsToBase` controls whether explicit bright indexes
    /// are also collapsed and rendered with a bold font.
    public var useBrightColors: Bool = true {
        didSet {
            guard useBrightColors != oldValue else { return }
            colorsChanged ()
        }
    }

    /// Preserves the historical foreground-index collapse when `useBrightColors`
    /// is false. Set this to false to keep explicit ANSI indexes (including the
    /// 256-color palette) while disabling automatic bright colors for bold text.
    /// The default is true for compatibility.
    public var collapseBrightColorsToBase: Bool = true {
        didSet {
            guard collapseBrightColorsToBase != oldValue else { return }
            colorsChanged ()
        }
    }

    /// The least contrast, as a WCAG ratio from 1 to 21, that text keeps against its background. Text whose colors
    /// fall below it, such as colors a program picked for a background of the other brightness, is darkened or
    /// lightened just enough to reach it. Powerline separators, box drawing, and block elements keep their colors.
    /// The default, 1, keeps every color as it is; 4.5 matches WCAG AA and VS Code's terminal default.
    public var minimumContrastRatio: CGFloat = 1 {
        didSet {
            guard minimumContrastRatio != oldValue else { return }
            colorsChanged ()
        }
    }

    /// Controls whether this view applies the terminal's BiDi presentation state.
    public var bidiHostPolicy: BidiHostPolicy = .respectTerminal {
        didSet {
            withTerminal { $0.updateFullScreen() }
            frameDriver.markDirty()
            updateCursorPosition()
        }
    }

    /// When true, block element (U+2580-U+259F) and box drawing (U+2500-U+257F) characters use custom rendering.
    public var customBlockGlyphs: Bool = true {
        didSet {
            withTerminal { $0.updateFullScreen() }
            frameDriver.markDirty()
        }
    }

    /// Host-supplied fallback for symbol glyphs (for example Nerd Font icons)
    /// that the selected font does not contain. `nil`, the default, disables
    /// the feature entirely. See ``TerminalGlyphFallbackProvider``.
    public var glyphFallbackProvider: (any TerminalGlyphFallbackProvider)? = nil {
        didSet {
            withTerminal { $0.updateFullScreen() }
            frameDriver.markDirty()
        }
    }

    /// When true, custom block/box glyphs use anti-aliasing instead of pixel-aligned edges.
    public var antiAliasCustomBlockGlyphs: Bool = false {
        didSet {
            withTerminal { $0.updateFullScreen() }
            frameDriver.markDirty()
        }
    }
    
    /// Controls the color for the caret
    public var caretColor: NSColor {
        get { caretView.caretColor }
        set {
            cursorColorIsDefault = false
            caretView.caretColor = newValue
        }
    }

    /// Controls the color for the text in the caret when using a block cursor, if not set
    /// the cursor will render with the foreground color
    public var caretTextColor: NSColor? {
        get { caretView.caretTextColor }
        set {
            cursorTextColorIsDefault = newValue == nil
            caretView.caretTextColor = newValue
        }
    }

    /// Controls the color of the OSC 9;4 progress bar while it is running, if not set
    /// the bar will render with the system accent color.
    ///
    /// The error and paused states keep their system colors (red and orange) either
    /// way, so a host that themes the terminal can tint the bar without losing the
    /// meaning those two states carry. Setting this recolors a bar that is already
    /// on screen.
    public var progressBarColor: NSColor? {
        get { progressBarView?.tint }
        set { progressBarView?.tint = newValue }
    }

    var _selectedTextBackgroundColor = NSColor(srgbRed: 0, green: 166.0 / 255.0, blue: 178.0 / 255.0, alpha: 1.0)
    /// The background color used to render the selection.
    public var selectedTextBackgroundColor: NSColor {
        get {
            return _selectedTextBackgroundColor
        }
        set {
            _selectedTextBackgroundColor = newValue
            withTerminal { $0.updateFullScreen() }
            frameDriver.markDirty()
        }
    }

    var _selectedTextForegroundColor = NSColor.black
    /// The foreground color used to render selected text.
    public var selectedTextForegroundColor: NSColor {
        get {
            return _selectedTextForegroundColor
        }
        set {
            _selectedTextForegroundColor = newValue
            withTerminal { $0.updateFullScreen() }
            frameDriver.markDirty()
        }
    }

    /// Paints all matches of the current search pattern at the same time.
    ///
    /// The pattern is the term and the options of the last
    /// ``findNext(_:options:scrollToResult:)`` or
    /// ``findPrevious(_:options:scrollToResult:)``. The matches on the visible
    /// rows are painted with ``searchMatchBackgroundColor``. The current match
    /// stays as the selection and keeps the selection colors.
    /// ``clearSearchHighlights()`` and ``clearSearch()`` remove the highlights.
    /// The default is `false`.
    ///
    /// The highlights are found again for the visible rows when the content
    /// changes. For a line that wraps across more rows than the view shows, a
    /// match far from the visible rows can be different from the match that
    /// `findNext` selects.
    public var highlightsAllSearchMatches: Bool = false {
        didSet {
            if highlightsAllSearchMatches != oldValue {
                frameDriver?.markDirty()
            }
        }
    }

    /// The background color of the matches that ``highlightsAllSearchMatches`` paints.
    public var searchMatchBackgroundColor: NSColor = NSColor(srgbRed: 1, green: 0.84, blue: 0.2, alpha: 1) {
        didSet {
            withTerminal { $0.updateFullScreen() }
            frameDriver?.markDirty()
        }
    }

    /// The text color of the matches that ``highlightsAllSearchMatches`` paints,
    /// or `nil` to keep the color of each cell. The default is black.
    public var searchMatchForegroundColor: NSColor? = .black {
        didSet {
            withTerminal { $0.updateFullScreen() }
            frameDriver?.markDirty()
        }
    }

    func backingScaleFactor () -> CGFloat
    {
        window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1
    }
    
    @objc
    func scrollerActivated ()
    {
        switch scroller.hitPart {
        case .decrementPage:
            pageUp()
            scroller.doubleValue = scrollPosition
        case .incrementPage:
            pageDown()
            scroller.doubleValue = scrollPosition
        case .knob:
            scroll(toPosition: scroller.doubleValue)
        case .knobSlot:
            print ("Scroller .knobSlot clicked")
        case .noPart:
            print ("Scroller .noPart clicked")
        case .decrementLine:
            print ("Scroller .decrementLine clicked")
        case .incrementLine:
            print ("Scroller .incrementLine clicked")
        default:
            print ("Scroller: New value introduced")
        }
    }

    /// Style for the terminal's scroll indicator. The default overlay scroller
    /// appears during scrolling and does not reduce the terminal width.
    public var scrollerStyle: NSScroller.Style = .overlay {
        didSet {
            scroller?.scrollerStyle = scrollerStyle
            if let scroller {
                scroller.controlSize = scrollerControlSize
                let width = NSScroller.scrollerWidth(
                    for: scrollerControlSize,
                    scrollerStyle: scrollerStyle)
                scroller.constraints.first(where: { $0.firstAttribute == .width })?.constant = width
                scroller.alphaValue = scrollerStyle == .overlay ? 0 : 1
                scroller.isHidden = scrollerStyle == .overlay
                overlayScrollerIndicator?.isHidden = true
                overlayScrollerIndicator?.alphaValue = 0
                window?.invalidateCursorRects(for: self)
            }
            overlayScrollerHideTimer?.invalidate()
            overlayScrollerHideTimer = nil
            if oldValue != scrollerStyle, cellDimension != nil,
               frame.width > 0, frame.height > 0 {
                _ = processSizeChange(newSize: frame.size)
            }
        }
    }

    func getScrollerFrame() -> CGRect {
        let width = reservedScrollerWidth
        return NSRect(x: bounds.maxX - width, y: 0, width: width, height: bounds.height)
    }

    func setupScroller()
    {
        if scroller == nil {
            let terminalScroller = TerminalScroller(frame: .zero)
            terminalScroller.trackingChanged = { [weak self] isTracking in
                self?.setOverlayScrollerTracking(isTracking)
            }
            scroller = terminalScroller
            scroller.translatesAutoresizingMaskIntoConstraints = false
            addSubview(scroller)

            overlayScrollerIndicator = OverlayScrollerIndicator(scroller: scroller)
            overlayScrollerIndicator.translatesAutoresizingMaskIntoConstraints = false
            overlayScrollerIndicator.isHidden = true
            overlayScrollerIndicator.alphaValue = 0
            addSubview(overlayScrollerIndicator, positioned: .above, relativeTo: scroller)

            // Use Auto Layout to position the scroller. This ensures correct layout
            // whether the parent view uses frame-based or constraint-based layout.
            NSLayoutConstraint.activate([
                scroller.trailingAnchor.constraint(equalTo: trailingAnchor),
                scroller.topAnchor.constraint(equalTo: topAnchor),
                scroller.bottomAnchor.constraint(equalTo: bottomAnchor),
                scroller.widthAnchor.constraint(equalToConstant: scrollerWidth),
                overlayScrollerIndicator.trailingAnchor.constraint(equalTo: scroller.trailingAnchor),
                overlayScrollerIndicator.topAnchor.constraint(equalTo: scroller.topAnchor),
                overlayScrollerIndicator.bottomAnchor.constraint(equalTo: scroller.bottomAnchor),
                overlayScrollerIndicator.widthAnchor.constraint(equalTo: scroller.widthAnchor)
            ])
        }
        scroller.scrollerStyle = scrollerStyle
        scroller.controlSize = scrollerControlSize
        scroller.alphaValue = scrollerStyle == .overlay ? 0 : 1
        scroller.isHidden = scrollerStyle == .overlay
        overlayScrollerIndicator.isHidden = true
        scroller.knobProportion = 0.1
        scroller.isEnabled = false
        if let progressBarView {
            addSubview(progressBarView, positioned: .above, relativeTo: scroller)
        }
        scroller.action = #selector(scrollerActivated)
        scroller.target = self
    }

    func updateScrollerFrame() {
        // Scroller position is managed by Auto Layout constraints
    }

    open override func hitTest(_ point: NSPoint) -> NSView? {
        if scrollerStyle == .overlay, !scroller.isHidden, scroller.frame.contains(point) {
            return scroller
        }
        return super.hitTest(point)
    }

    /// This method sents the `nativeForegroundColor` and `nativeBackgroundColor`
    /// to match macOS default colors for text and its background.
    public func configureNativeColors ()
    {
        self.nativeForegroundColor = NSColor.textColor
        self.nativeBackgroundColor = NSColor.textBackgroundColor
    }
    
    nonisolated open func bufferActivated(source: Terminal) {
        eventQueue.post(.bufferActivated)
    }
    
    nonisolated open func send(source: Terminal, data: ArraySlice<UInt8>) {
        let capturedData = Array(data)
        onMain { [weak self] in
            guard let self else { return }
            self.terminalDelegate?.send(source: self, data: capturedData[...])
        }
    }
        
    private var scrollerWidth: CGFloat {
        NSScroller.scrollerWidth(for: scrollerControlSize, scrollerStyle: scrollerStyle)
    }

    private var scrollerControlSize: NSControl.ControlSize {
        scrollerStyle == .overlay ? .small : .regular
    }

    private var reservedScrollerWidth: CGFloat {
        guard scroller?.isHidden != true, scrollerStyle == .legacy else {
            return 0
        }
        return scrollerWidth
    }

    /**
     * Given the current set of columns and rows returns a frame that would host this control.
     *
     * Typically called from ``TerminalViewDelegate/sizeChanged(source:newCols:newRows:)``
     * to snap a window to whole cells. If you do that, set the frame without
     * animating it and compare before setting — see that method's notes and
     * <doc:Embedding>; animating the snap is a measurable performance problem
     * rather than a cosmetic choice.
     */
    open func getOptimalFrameSize () -> NSRect
    {
        let size = withTerminal { terminal in
            (cols: terminal.cols, rows: terminal.rows)
        }
        return NSRect (x: 0, y: 0, width: cellDimension.width * CGFloat(size.cols) + reservedScrollerWidth, height: cellDimension.height * CGFloat(size.rows))
    }

    func getEffectiveWidth (size: CGSize) -> CGFloat
    {
        max(0, size.width - reservedScrollerWidth)
    }
    
    /// This vaiable controls whether mouse events are sent to the application running under the
    /// terminal if it has requested the data.   This poses a problem for selection, so users
    /// need a way of toggling this behavior.
    public var allowMouseReporting: Bool = true {
        didSet {
            pointerRuleChanged()
        }
    }

    /// Where the view copies the selected text each time the user completes
    /// a selection gesture: the system clipboard, the primary selection that
    /// ``pastePrimarySelection()`` reads, or the two of them.
    ///
    /// The copy occurs at the end of the gesture (mouse up after a drag, a
    /// double-click, a triple-click or a Shift-click, and the Select All
    /// command), not during the drag. Selections that the search functions or
    /// the host API make are not copied, and a selection of only white space
    /// is not copied. The default is ``CopyOnSelectMode/off``.
    ///
    /// The view does not wait for a possible subsequent click, thus a
    /// triple-click copies the word first and then the row.
    ///
    /// The delegate method ``TerminalViewDelegate/selectionFinished(source:)``
    /// reports the same event, for hosts that use a different policy.
    public var copyOnSelect: CopyOnSelectMode = .off

    /// The system clipboard that the Copy and Paste commands use. Tests
    /// replace it.
    var selectionPasteboard: NSPasteboard = .general

    /// The primary selection that ``pastePrimarySelection()`` reads. Tests
    /// replace it.
    var primarySelectionPasteboard = NSPasteboard(name: NSPasteboard.Name("NSSelectionPboard"))

    func writeCopyOnSelectText (_ text: String) {
        if copyOnSelect == .clipboard || copyOnSelect == .both {
            writeSelectionToPasteboard(text)
        }
        if copyOnSelect == .primarySelection || copyOnSelect == .both {
            primarySelectionPasteboard.clearContents()
            primarySelectionPasteboard.setString(text, forType: .string)
        }
    }

    /// The selection revision when the current user gesture started.
    var selectionRevisionAtGestureStart: UInt64 = 0

    func writeSelectionToPasteboard (_ text: String) {
        selectionPasteboard.clearContents()
        selectionPasteboard.setString(text, forType: .string)
    }

    /// Controls how link tracking resolves hovered links:
    /// `.explicit` = OSC 8 only, `.implicit` = explicit + implicit fallback, `.none` = off.
    public var linkReporting: LinkReporting = .implicit

    /// Controls link highlighting and link activation behavior.
    public var linkHighlightMode: LinkHighlightMode = .hoverWithModifier {
        didSet {
            linkHighlightRange = nil
            updateLinkHighlightTracking()
            withTerminal { $0.updateFullScreen() }
            frameDriver.markDirty()
            refreshPointer()
        }
    }

    /// The color used to draw link text and its underline, or `nil` (the
    /// default) to draw each link in its cell's own foreground color.
    ///
    /// It applies to every cell drawn as a link, explicit (OSC 8) or implicit,
    /// whenever ``linkHighlightMode`` highlights it.
    public var linkColor: NSColor? {
        didSet {
            withTerminal { $0.updateFullScreen() }
            frameDriver.markDirty()
        }
    }

    /// Overrides only the underline of highlighted OSC 8 and implicit links.
    /// Text and strikethrough keep their existing colors. This takes precedence
    /// over ``linkColor`` for the underline; `nil` (the default) preserves it.
    /// Selection highlighting still takes precedence over link colors.
    public var linkUnderlineColor: NSColor? {
        didSet {
            urlAttributes.removeAll()
            withTerminal { $0.updateFullScreen() }
            frameDriver.markDirty()
        }
    }

    var linkHighlightRange: [Terminal.LinkMatch.RowRange]?

    /**
     * If set to true, this will call the TerminalViewDelegate's rangeChanged method
     * when there are changes that are being performed on the UI
     */
    public var notifyUpdateChanges = false

    func updateDebugDisplay()
    {
        debug?.update()
    }
    
    /// Requests a scroller refresh. The work happens once per frame, inside
    /// the lock `frameTick` already holds.
    ///
    /// This used to take the terminal lock itself, and it is called from many
    /// paths — buffer switches, scrollback changes, every frame. Measured on a
    /// binary flood: 2 216 acquisitions for 633 frames, each waiting a full
    /// ~3 ms parse batch. Marking a flag costs nothing and the scroller is a
    /// once-per-frame visual anyway.
    func updateScroller () {
        // May be queued from a callback fired during Terminal.init, before
        // the constructing thread finished assigning `terminal`.
        guard terminal != nil else { return }
        renderOwner.mailbox.requestScrollerUpdate()
        frameDriver?.markDirty()
    }

    /// The three values a scroller refresh needs, read under the terminal lock
    /// and applied on the main thread.
    ///
    /// Applying them where they are read would put an AppKit mutation inside
    /// the frame preparation, which from WO-F4 on runs on a render thread
    /// (io-gaps.md G1).
    struct ScrollerState: Sendable {
        var isEnabled: Bool
        var doubleValue: Double
        var knobProportion: CGFloat
    }

    /// Applies a scroller refresh. Main thread only.
    func applyScrollerState (_ state: ScrollerState) {
        scroller.isEnabled = state.isEnabled
        scroller.doubleValue = state.doubleValue
        scroller.knobProportion = state.knobProportion
        overlayScrollerIndicator.needsDisplay = true
        if !state.isEnabled, scrollerStyle == .overlay {
            hideOverlayScroller(animated: false)
        }
    }

    /// Shows the overlay scroller and restarts its fade delay.
    func showOverlayScroller() {
        guard scrollerStyle == .overlay, scroller.isEnabled else { return }
        overlayScrollerHideTimer?.invalidate()
        overlayScrollerFadeGeneration += 1
        scroller.isHidden = false
        scroller.alphaValue = 0
        scroller.needsDisplay = true
        overlayScrollerIndicator.isHidden = false
        overlayScrollerIndicator.alphaValue = 1
        overlayScrollerIndicator.needsDisplay = true
        overlayScrollerIndicator.displayIfNeeded()
        window?.invalidateCursorRects(for: self)
        guard !overlayScrollerIsTracking else { return }
        overlayScrollerHideTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: false) {
            [weak self] _ in
            MainActor.assumeIsolated {
                self?.hideOverlayScroller(animated: true)
            }
        }
    }

    private func hideOverlayScroller(animated: Bool) {
        overlayScrollerHideTimer?.invalidate()
        overlayScrollerHideTimer = nil
        overlayScrollerFadeGeneration += 1
        let generation = overlayScrollerFadeGeneration
        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.25
                overlayScrollerIndicator.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.overlayScrollerFadeGeneration == generation else { return }
                    self.overlayScrollerIndicator.isHidden = true
                    self.scroller.isHidden = true
                    self.window?.invalidateCursorRects(for: self)
                }
            })
        } else {
            scroller.alphaValue = 0
            scroller.isHidden = true
            overlayScrollerIndicator.alphaValue = 0
            overlayScrollerIndicator.isHidden = true
            window?.invalidateCursorRects(for: self)
        }
    }

    private func setOverlayScrollerTracking(_ isTracking: Bool) {
        overlayScrollerIsTracking = isTracking
        showOverlayScroller()
    }
    
    var userScrolling = false

    override open func viewWillDraw() {
        
        // Starting with BigSur, it looks like even sending one pixel to be redrawn will trigger
        // a call to draw() for the whole surface
        if disableFullRedrawOnAnyChanges {
            let layer = self.layer
            layer?.contentsFormat = .RGBA8Uint
        }
    }
    #if false
    override open func setNeedsDisplay(_ invalidRect: NSRect) {
        print ("setNeeds: \(invalidRect)")
        super.setNeedsDisplay(invalidRect)
    }
    #endif
    
    func getCurrentGraphicsContext () -> CGContext?
    {
        NSGraphicsContext.current?.cgContext
    }
    
    override public func draw (_ dirtyRect: NSRect) {
#if canImport(MetalKit)
        if metalView != nil {
            return
        }
#endif
        guard let currentContext = getCurrentGraphicsContext() else {
            return
        }
        drawTerminalContents (dirtyRect: dirtyRect, context: currentContext, bufferOffset: 0)
        TerminalView.onFramePresented?()
    }
    
    public override func cursorUpdate(with event: NSEvent)
    {
        setPointer(at: convert(event.locationInWindow, from: nil))
    }

    /// The pointer shown over the terminal while `modifiers` are held, in
    /// priority order:
    ///
    /// 1. An active local selection drag: the crosshair for a block selection
    ///    and the I-beam for a stream selection.
    /// 2. Modifier preview:
    ///    - When mouse reporting is off: Option previews the crosshair for
    ///      block selection; otherwise Shift previews the I-beam (revealing the
    ///      pointer over an OSC 22 shape such as `none`).
    ///    - When mouse reporting is on and Shift bypasses it: Shift+Option
    ///      previews the crosshair; Shift alone previews the I-beam.
    /// 3. The active screen's OSC 22 pointer shape, if set.
    /// 4. The default fallback: the arrow while the application receives the
    ///    mouse, and the I-beam otherwise.
    ///
    /// The cursor rect asks for it with no modifiers.
    ///
    /// Override it to show another pointer. AppKit's cursor callbacks call it
    /// on the main thread, so it must not take the terminal lock, and it must
    /// return shared cursors such as `NSCursor.arrow`, since the view compares
    /// them by identity to skip work when nothing changed.
    ///
    /// Over a link that a click can open, the view shows the pointing hand in
    /// place of this pointer, except during an active local selection drag.
    /// The view finds the link itself, with the terminal lock, after it calls
    /// this method, so an override does not do that check. To change which
    /// links show the hand, override
    /// ``pointerShowsHand(overLink:isExplicit:)``.
    ///
    /// The view refreshes the pointer on `.flagsChanged` while it is active in
    /// a window. An override whose pointer depends on other state calls
    /// ``refreshPointer(modifiers:)`` when that state changes.
    open func pointerCursor(modifiers: NSEvent.ModifierFlags) -> NSCursor {
        if didSelectionDrag || optionDragIsLocal {
            return (pressSelectsBlock || optionDragIsLocal) ? .crosshair : .iBeam
        }
        let tracking = allowMouseReporting && currentMouseMode != .off
        let shiftBypasses = !mouseShiftCaptureState.withLock { $0 }
        if !tracking {
            if modifiers.contains(.option) { return .crosshair }
            if modifiers.contains(.shift) { return .iBeam }
        } else if shiftBypasses {
            if modifiers.contains(.shift) {
                return modifiers.contains(.option) ? .crosshair : .iBeam
            }
        }
        if let shape = currentMousePointerShape {
            return PointerCursors.cursor(for: shape)
        }
        return tracking ? .arrow : .iBeam
    }

    @MainActor
    private enum PointerCursors {
        // A transparent cursor is scoped to this view's cursor rect. Unlike
        // NSCursor.hide(), it cannot leave the process-wide hide count unbalanced.
        static let hidden = NSCursor(
            image: NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
                NSGraphicsContext.current?.cgContext.clear(rect)
                return true
            }, hotSpot: .zero)

        static let help = makeBadgeCursor(symbolName: "questionmark.circle.fill")
        static let progress = makeBadgeCursor(symbolName: "hourglass")
        static let wait = makeCenteredSymbolCursor(symbolName: "hourglass")
        static let cell = makeCellCursor()
        static let move = makeCenteredSymbolCursor(symbolName: "arrow.up.and.down.and.arrow.left.and.right")
        static let neswResizeFallback = makeCenteredSymbolCursor(symbolName: "arrow.up.right.and.arrow.down.left")
        static let nwseResizeFallback = makeCenteredSymbolCursor(symbolName: "arrow.up.left.and.arrow.down.right")
        static let zoomInFallback = makeCenteredSymbolCursor(symbolName: "plus.magnifyingglass")
        static let zoomOutFallback = makeCenteredSymbolCursor(symbolName: "minus.magnifyingglass")

        @MainActor
        @available(macOS 15, *)
        private enum MacOS15Cursors {
            static let columnResize = NSCursor.columnResize
            static let rowResize = NSCursor.rowResize
            static let nResize = NSCursor.frameResize(position: .top, directions: .outward)
            static let eResize = NSCursor.frameResize(position: .right, directions: .outward)
            static let sResize = NSCursor.frameResize(position: .bottom, directions: .outward)
            static let wResize = NSCursor.frameResize(position: .left, directions: .outward)
            static let neResize = NSCursor.frameResize(position: .topRight, directions: .outward)
            static let nwResize = NSCursor.frameResize(position: .topLeft, directions: .outward)
            static let seResize = NSCursor.frameResize(position: .bottomRight, directions: .outward)
            static let swResize = NSCursor.frameResize(position: .bottomLeft, directions: .outward)
            static let ewResize = NSCursor.frameResize(position: .left, directions: .all)
            static let nsResize = NSCursor.frameResize(position: .top, directions: .all)
            static let neswResize = NSCursor.frameResize(position: .topRight, directions: .all)
            static let nwseResize = NSCursor.frameResize(position: .topLeft, directions: .all)
            static let zoomIn = NSCursor.zoomIn
            static let zoomOut = NSCursor.zoomOut
        }

        static func cursor(for shape: MousePointerShape) -> NSCursor {
            switch shape {
            case .defaultShape: return .arrow
            case .contextMenu: return .contextualMenu
            case .help: return help
            case .pointer: return .pointingHand
            case .progress: return progress
            case .wait: return wait
            case .cell: return cell
            case .crosshair: return .crosshair
            case .text: return .iBeam
            case .verticalText: return .iBeamCursorForVerticalLayout
            case .alias: return .dragLink
            case .copy: return .dragCopy
            case .move: return move
            case .noDrop: return .operationNotAllowed
            case .notAllowed: return .operationNotAllowed
            case .grab: return .openHand
            case .grabbing: return .closedHand
            case .allScroll: return move
            case .colResize:
                if #available(macOS 15, *) { return MacOS15Cursors.columnResize }
                return .resizeLeftRight
            case .rowResize:
                if #available(macOS 15, *) { return MacOS15Cursors.rowResize }
                return .resizeUpDown
            case .nResize:
                if #available(macOS 15, *) { return MacOS15Cursors.nResize }
                return .resizeUp
            case .eResize:
                if #available(macOS 15, *) { return MacOS15Cursors.eResize }
                return .resizeRight
            case .sResize:
                if #available(macOS 15, *) { return MacOS15Cursors.sResize }
                return .resizeDown
            case .wResize:
                if #available(macOS 15, *) { return MacOS15Cursors.wResize }
                return .resizeLeft
            case .neResize:
                if #available(macOS 15, *) { return MacOS15Cursors.neResize }
                return neswResizeFallback
            case .nwResize:
                if #available(macOS 15, *) { return MacOS15Cursors.nwResize }
                return nwseResizeFallback
            case .seResize:
                if #available(macOS 15, *) { return MacOS15Cursors.seResize }
                return nwseResizeFallback
            case .swResize:
                if #available(macOS 15, *) { return MacOS15Cursors.swResize }
                return neswResizeFallback
            case .ewResize:
                if #available(macOS 15, *) { return MacOS15Cursors.ewResize }
                return .resizeLeftRight
            case .nsResize:
                if #available(macOS 15, *) { return MacOS15Cursors.nsResize }
                return .resizeUpDown
            case .neswResize:
                if #available(macOS 15, *) { return MacOS15Cursors.neswResize }
                return neswResizeFallback
            case .nwseResize:
                if #available(macOS 15, *) { return MacOS15Cursors.nwseResize }
                return nwseResizeFallback
            case .zoomIn:
                if #available(macOS 15, *) { return MacOS15Cursors.zoomIn }
                return zoomInFallback
            case .zoomOut:
                if #available(macOS 15, *) { return MacOS15Cursors.zoomOut }
                return zoomOutFallback
            case .hidden:
                return hidden
            }
        }

        private static let outlineOffsets: [NSPoint] = [
            NSPoint(x: -1, y: -1), NSPoint(x: 0, y: -1), NSPoint(x: 1, y: -1),
            NSPoint(x: -1, y: 0),                         NSPoint(x: 1, y: 0),
            NSPoint(x: -1, y: 1),  NSPoint(x: 0, y: 1),  NSPoint(x: 1, y: 1),
        ]

        private static func tintedSymbol(_ symbol: NSImage, size: NSSize, color: NSColor) -> NSImage {
            NSImage(size: size, flipped: false) { rect in
                symbol.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
                color.setFill()
                rect.fill(using: .sourceAtop)
                return true
            }
        }

        private static func aspectFitRect(for sourceSize: NSSize, inside bounds: NSRect) -> NSRect {
            guard sourceSize.width > 0, sourceSize.height > 0 else { return bounds }
            let scale = min(bounds.width / sourceSize.width, bounds.height / sourceSize.height)
            let width = sourceSize.width * scale
            let height = sourceSize.height * scale
            return NSRect(
                x: bounds.midX - width / 2,
                y: bounds.midY - height / 2,
                width: width,
                height: height)
        }

        private static func drawOutlinedSymbol(_ symbol: NSImage, in bounds: NSRect) {
            let drawRect = aspectFitRect(for: symbol.size, inside: bounds)
            let white = tintedSymbol(symbol, size: drawRect.size, color: .white)
            let black = tintedSymbol(symbol, size: drawRect.size, color: .black)
            for offset in outlineOffsets {
                let shifted = drawRect.offsetBy(dx: offset.x, dy: offset.y)
                white.draw(in: shifted, from: .zero, operation: .sourceOver,
                           fraction: 1, respectFlipped: true, hints: nil)
            }
            black.draw(in: drawRect, from: .zero, operation: .sourceOver,
                       fraction: 1, respectFlipped: true, hints: nil)
        }

        private static func configuredSymbol(_ symbolName: String, pointSize: CGFloat) -> NSImage? {
            guard let base = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil) else {
                return nil
            }
            let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold)
            return base.withSymbolConfiguration(config) ?? base
        }

        private static func makeCenteredSymbolCursor(symbolName: String) -> NSCursor {
            guard let symbol = configuredSymbol(symbolName, pointSize: 13) else {
                return .arrow
            }
            let canvas = NSSize(width: 18, height: 18)
            let image = NSImage(size: canvas, flipped: false) { _ in
                drawOutlinedSymbol(symbol, in: NSRect(x: 1.5, y: 1.5, width: 15, height: 15))
                return true
            }
            return NSCursor(image: image, hotSpot: NSPoint(x: 9, y: 9))
        }

        private static func makeBadgeCursor(symbolName: String) -> NSCursor {
            guard let symbol = configuredSymbol(symbolName, pointSize: 9) else {
                return .arrow
            }
            let arrow = NSCursor.arrow
            let arrowImage = arrow.image
            let arrowSize = arrowImage.size
            let hotSpot = arrow.hotSpot
            let badgeRect = NSRect(x: hotSpot.x + 9, y: hotSpot.y + 11, width: 10, height: 10)
            let canvas = NSSize(
                width: max(arrowSize.width, badgeRect.maxX + 2),
                height: max(arrowSize.height, badgeRect.maxY + 2))
            let image = NSImage(size: canvas, flipped: true) { _ in
                arrowImage.draw(
                    in: NSRect(origin: .zero, size: arrowSize),
                    from: .zero,
                    operation: .sourceOver,
                    fraction: 1,
                    respectFlipped: true,
                    hints: nil)
                drawOutlinedSymbol(symbol, in: badgeRect)
                return true
            }
            return NSCursor(image: image, hotSpot: hotSpot)
        }

        private static func makeCellCursor() -> NSCursor {
            let canvas = NSSize(width: 18, height: 18)
            let image = NSImage(size: canvas, flipped: false) { _ in
                let center: CGFloat = 9
                let halfArm: CGFloat = 1.5
                let halfSpan: CGFloat = 7
                let path = NSBezierPath()
                path.move(to: NSPoint(x: center - halfArm, y: center - halfSpan))
                path.line(to: NSPoint(x: center + halfArm, y: center - halfSpan))
                path.line(to: NSPoint(x: center + halfArm, y: center - halfArm))
                path.line(to: NSPoint(x: center + halfSpan, y: center - halfArm))
                path.line(to: NSPoint(x: center + halfSpan, y: center + halfArm))
                path.line(to: NSPoint(x: center + halfArm, y: center + halfArm))
                path.line(to: NSPoint(x: center + halfArm, y: center + halfSpan))
                path.line(to: NSPoint(x: center - halfArm, y: center + halfSpan))
                path.line(to: NSPoint(x: center - halfArm, y: center + halfArm))
                path.line(to: NSPoint(x: center - halfSpan, y: center + halfArm))
                path.line(to: NSPoint(x: center - halfSpan, y: center - halfArm))
                path.line(to: NSPoint(x: center - halfArm, y: center - halfArm))
                path.close()
                NSColor.white.setFill()
                path.fill()
                NSColor.black.setStroke()
                path.lineWidth = 1
                path.lineJoinStyle = .miter
                path.stroke()
                return true
            }
            return NSCursor(image: image, hotSpot: NSPoint(x: 9, y: 9))
        }
    }

    /// Reads the keys held now unless given, since an event's flags can miss a
    /// Shift held since before the cursor update AppKit sends after a rect change.
    /// Over a subview that shows its own pointer, such as the find bar, it
    /// leaves the pointer alone and removes the hover underline, since the
    /// pointer is no longer over the link.
    private func setPointer(at point: NSPoint, modifiers: NSEvent.ModifierFlags? = nil) {
        guard let hit = hitTest(convert(point, to: superview)), isTerminalPointerView(hit) else {
            clearHoverLink()
            pointerLinkDecision = nil
            return
        }
        // AppKit calls cursorUpdate on every mouse move over the view and on every display
        // cycle that re-evaluates cursor rects. With a customized pointer (size or
        // colour in Accessibility settings) each set() re-renders the cursor image,
        // so setting the cursor that is already current is expensive. Skip it.
        let cursor = pointerCursor(at: point, modifiers: modifiers ?? heldModifierFlags())
        if NSCursor.current != cursor {
            cursor.set()
        }
    }

    /// The default policy's last answer for the link under the pointer, so
    /// that the check does not run again on each mouse move over that link.
    private var pointerLinkDecision: (link: String, explicit: Bool, directory: String?,
                                      resolvesAgainstShell: Bool, allowed: Bool)?

    func pointerCursor(at point: NSPoint, modifiers: NSEvent.ModifierFlags) -> NSCursor {
        let cursor = pointerCursor(modifiers: modifiers)
        guard !didSelectionDrag, !optionDragIsLocal,
              visibleRect.contains(point),
              point.x < getEffectiveWidth(size: bounds.size) else {
            pointerLinkDecision = nil
            return cursor
        }
        let hit = calculateMouseHit(at: point).grid
        let command = modifiers.contains(.command)
        let link: (link: String, params: [String: String], isExplicit: Bool)?
        switch updateHoverLink(at: hit, commandOverride: command) {
        case .looked(let match):
            // Use the match of the hover update: the implicit-link regex
            // runs at most once for each pointer update.
            link = match.flatMap { match in
                withTerminal { _ in
                    linkVisibleForClick(match: match, hasCommandModifier: command)
                        ? resolvedLinkLocked(match: match, at: hit) : nil
                }
            }
        case .skipped:
            // No hover underline, so an implicit link cannot be visible:
            // linkForClick looks up explicit links only.
            link = linkForClick(at: hit, hasCommandModifier: command)
        }
        guard let link else {
            pointerLinkDecision = nil
            return cursor
        }
        // A click does nothing on an OSC 8 link while OSC 8 links are off.
        guard allowsLink(isExplicit: link.isExplicit) else { return cursor }
        return pointerShowsHand(overLink: link.link, isExplicit: link.isExplicit) ? .pointingHand : cursor
    }

    /// Whether the pointing hand shows over `link`, a link that a click on it
    /// activates now. When it returns false, the view shows the pointer of
    /// ``pointerCursor(modifiers:)``.
    ///
    /// The default asks SwiftTerm's default opening policy, and returns false
    /// for a link that the policy blocks, such as a local file that does not
    /// exist. Override it when the delegate's `requestOpenLink` opens links
    /// that the default policy blocks, for example paths on a remote host.
    /// Return true for those links, and call `super` for the others.
    ///
    /// The view calls it on the main thread, outside the terminal lock, on
    /// each pointer update over a link, so it must be fast. It changes only
    /// the pointer and the preview: a click still sends the link to
    /// `requestOpenLink`.
    ///
    /// The Command-hover preview of an OSC 8 link also uses it. When it returns
    /// false, the preview marks the target "(blocked)". When it returns true
    /// for a link that the default policy blocks, the preview shows the
    /// original target, because the default target can be wrong.
    ///
    /// - Parameters:
    ///   - link: The target as the terminal output has it: the OSC 8 URI, or
    ///     the text of a detected link.
    ///   - isExplicit: True for an OSC 8 link, false for a detected link.
    open func pointerShowsHand(overLink link: String, isExplicit: Bool) -> Bool {
        let directory = withTerminal { $0.hostCurrentDirectory }
        if let cached = pointerLinkDecision, cached.link == link, cached.explicit == isExplicit,
           cached.directory == directory, cached.resolvesAgainstShell == resolvesLinksAgainstShellDirectory {
            return cached.allowed
        }

        // Keep the answer while the pointer stays on the link. Opening the
        // link checks it again.
        let target = linkTarget(link, isExplicit: isExplicit)
        let allowed: Bool
        if case .deny = target.decision { allowed = false } else { allowed = true }
        pointerLinkDecision = (link, isExplicit, directory, resolvesLinksAgainstShellDirectory, allowed)
        return allowed
    }

    /// The cursor the rect was last built with, so that a change of the rule
    /// makes AppKit build the rects again only when it changes the rect.
    private var cursorRectPointer: NSCursor?

    /// The modifier keys that are held now. Tests replace it: without that, a
    /// Shift key that the user holds while the tests run changes the result.
    var heldModifierFlags: () -> NSEvent.ModifierFlags = { NSEvent.modifierFlags }

    /// The pointer's location in `window` when the application is active and
    /// `window` is the topmost window under it, `nil` otherwise, also under a
    /// window that ignores mouse events. Tests replace it, since they cannot
    /// move the real pointer and their windows are off screen.
    var pointerLocationInTopmostWindow: (NSWindow) -> NSPoint? = { window in
        guard NSApp?.isActive == true else { return nil }
        let location = NSEvent.mouseLocation
        guard NSWindow.windowNumber(at: location, belowWindowWithWindowNumber: 0) == window.windowNumber else {
            return nil
        }
        return window.convertPoint(fromScreen: location)
    }

    /// The terminal views whose pointer follows modifier keys: those active in
    /// a window. AppKit sends `flagsChanged` only to the first responder, and
    /// the pointer can be over another terminal view, so one local monitor
    /// serves them all, and each view checks whether the pointer is over it.
    /// The set holds the views weakly, so a view that goes away with its window
    /// leaves it without a deinit.
    @MainActor
    private static let pointerFlagsViews = NSHashTable<TerminalView>.weakObjects()

    @MainActor
    private static var pointerFlagsMonitor: Any?

    @MainActor
    private static func updatePointerFlagsMonitor() {
        if pointerFlagsViews.allObjects.isEmpty {
            if let monitor = pointerFlagsMonitor {
                NSEvent.removeMonitor(monitor)
                pointerFlagsMonitor = nil
            }
        } else if pointerFlagsMonitor == nil {
            pointerFlagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
                MainActor.assumeIsolated {
                    guard NSApp?.isActive == true else { return }
                    let views = pointerFlagsViews.allObjects
                    guard !views.isEmpty else {
                        updatePointerFlagsMonitor()
                        return
                    }
                    let screenLocation = NSEvent.mouseLocation
                    let topmostWindowNumber = NSWindow.windowNumber(
                        at: screenLocation,
                        belowWindowWithWindowNumber: 0)
                    for view in views {
                        view.refreshPointer(
                            modifiers: event.modifierFlags,
                            topmostWindowNumber: topmostWindowNumber,
                            screenLocation: screenLocation)
                    }
                    updatePointerFlagsMonitor()
                }
                return event
            }
        }
    }

    /// Whether the shared flags monitor refreshes this view's pointer.
    var followsPointerFlags: Bool {
        TerminalView.pointerFlagsViews.contains(self)
    }

    /// Applies a change of the mouse mode, the shift capture or
    /// `allowMouseReporting` to the pointer.
    private func pointerRuleChanged() {
        updatePointerFlagsFollowing()
        refreshPointer()
    }

    private func updatePointerFlagsFollowing() {
        let follows = window != nil && uiShutdownState == .active
        if follows {
            TerminalView.pointerFlagsViews.add(self)
        } else {
            TerminalView.pointerFlagsViews.remove(self)
        }
        TerminalView.updatePointerFlagsMonitor()
    }

    /// Applies a change of the pointer's rule at once when the pointer is over
    /// the terminal's text, since AppKit only reads the cursor rects again on
    /// the next move.
    ///
    /// The view calls it when the mouse mode, the Shift capture, the OSC 22
    /// pointer shape, `allowMouseReporting`, ``linkHighlightMode``,
    /// ``enableOsc8Hyperlinks``, ``resolvesLinksAgainstShellDirectory``, the
    /// shell's current directory from OSC 7, or a local selection drag changes,
    /// and on `.flagsChanged` while the view is active in a window. A subclass
    /// whose ``pointerCursor(modifiers:)`` depends on other state calls it when
    /// that state changes.
    ///
    /// - Parameter modifiers: The modifier keys held now, passed to
    ///   ``pointerCursor(modifiers:)``. When `nil`, the view reads the keys
    ///   held now.
    public func refreshPointer(modifiers: NSEvent.ModifierFlags? = nil) {
        guard let window else { return }
        if pointerCursor(modifiers: []) != cursorRectPointer {
            window.invalidateCursorRects(for: self)
        }
        if let point = pointerLocation(over: window) {
            setPointer(at: point, modifiers: modifiers)
        }
    }

    private func refreshPointer(
        modifiers: NSEvent.ModifierFlags,
        topmostWindowNumber: Int,
        screenLocation: NSPoint
    ) {
        guard let window else { return }
        if pointerCursor(modifiers: []) != cursorRectPointer {
            window.invalidateCursorRects(for: self)
        }
        guard window.windowNumber == topmostWindowNumber,
              let point = pointerLocation(
                over: window,
                locationInWindow: window.convertPoint(fromScreen: screenLocation)
              ) else {
            return
        }
        setPointer(at: point, modifiers: modifiers)
    }

    /// The pointer location over terminal text in the topmost window.
    /// Find controls supply their own pointer; Metal, the caret, and composed
    /// text count as terminal text.
    private func pointerLocation(over window: NSWindow) -> NSPoint? {
        guard let location = pointerLocationInTopmostWindow(window) else {
            return nil
        }
        return pointerLocation(over: window, locationInWindow: location)
    }

    private func pointerLocation(over window: NSWindow, locationInWindow location: NSPoint) -> NSPoint? {
        guard window.isVisible, !isHiddenOrHasHiddenAncestor,
              let contentView = window.contentView else {
            return nil
        }
        let point = contentView.superview?.convert(location, from: nil) ?? location
        guard let hit = contentView.hitTest(point), isTerminalPointerView(hit) else { return nil }
        return convert(location, from: nil)
    }

    private func isTerminalPointerView(_ hit: NSView) -> Bool {
        if hit === self || hit === markedTextOverlay || hit === caretView { return true }
#if canImport(MetalKit)
        return hit === metalView
#else
        return false
#endif
    }
    
    func makeFirstResponder ()
    {
        window?.makeFirstResponder (self)
    }

    open override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateScrollerFrame()
        updateProgressBarFrame()
        guard cellDimension != nil else { return }
        // Coalesce only while the user is dragging the window, which is the
        // case G5b is about. Outside a live resize the change stays
        // synchronous, and that is not conservatism — see the note on
        // `queueSizeChange`, where deferring broke a host's re-entrancy guard
        // and made stalls ten times worse.
        if inLiveResize {
            queueSizeChange(newSize: frame.size)
        } else {
            _ = processSizeChange(newSize: frame.size)
        }
#if canImport(MetalKit)
        if useMetalRenderer {
            if inLiveResize && TerminalView.metalLiveResizeThrottleEnabled {
                frameDriver.markDirty()
            } else {
                frameDriver.markDirty()
            }
        } else {
            needsDisplay = true
            invalidateTerminalContents()
        }
#else
        needsDisplay = true
        invalidateTerminalContents()
#endif
        updateCursorPosition()
    }

    public override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        updateScroller()
        withTerminal { _ in
            selection.active = false
        }
        updateProgressBarFrame()
    }
    
    private var _hasFocus = false
    open var hasFocus : Bool {
        get {
            //print ("hasFocus: \(_hasFocus) window=\(window?.isKeyWindow)")
            return _hasFocus && (window?.isKeyWindow ?? true)
        }
        set {
            _hasFocus = newValue
            caretView.focused = newValue
#if canImport(MetalKit)
            frameDriver.markDirty()
#endif
        }
    }

    //
    // NSTextInputClient protocol implementation
    //
    public override func becomeFirstResponder() -> Bool {
        let response = super.becomeFirstResponder()
        if response {
            hasFocus = true
            updateTerminalFocus()
        }
        return response
    }
    
    public override func resignFirstResponder() -> Bool {
        let response = super.resignFirstResponder()
        if response {
            caretView.disableAnimations()
            hasFocus = false
            updateTerminalFocus()
        }
        return response
    }
    
    public override var acceptsFirstResponder: Bool {
        get {
            return true
        }
    }
    
    // Tracking object, maintained by `startTracking` and `deregisterTrackingInterest`
    var tracking: NSTrackingArea? = nil

    // macOS 26 can synthesize left-mouse-down events while a tracking area asks
    // for `.mouseMoved`.  Keep using the area for enter/exit notifications, and
    // receive movement through a shared per-window monitor instead (see
    // `MouseMovedFallbackWindowState`).  We remember the window we registered
    // with so we can unregister; the identifier is stored separately as a value
    // so cleanup still works if the window has already been deallocated.
    private weak var mouseMovedFallbackWindow: NSWindow?
    private var mouseMovedFallbackWindowIdentifier: ObjectIdentifier?
    
    // Turns on AppKit mouse event tracking - used both by the url highlighter and the mouse move,
    // when the client application has set MouseMove.anyEvent
    //
    // Can be invoked multiple times, use the "deregisterTrackingInterest" method to turn it off
    // which will take into account both the url highlighter state (which is bound to the command
    // key being pressed) and the client requirements
    func startTracking ()
    {
        if tracking == nil {
            var options: NSTrackingArea.Options = [.activeAlways, .mouseEnteredAndExited, .cursorUpdate, .inVisibleRect]
            if #available(macOS 26, *) {
                // See the Tahoe WindowServer workaround above.
            } else {
                options.insert(.mouseMoved)
            }
            tracking = NSTrackingArea (rect: .zero, options: options, owner: self, userInfo: [:])
            addTrackingArea(tracking!)
        }
        startWindowMouseMovedFallback()
    }

    @MainActor
    private func startWindowMouseMovedFallback() {
        guard #available(macOS 26, *) else { return }
        guard tracking != nil, let window else {
            stopWindowMouseMovedFallback()
            return
        }

        guard mouseMovedFallbackWindow !== window else { return }
        stopWindowMouseMovedFallback()
        mouseMovedFallbackWindow = window
        mouseMovedFallbackWindowIdentifier = ObjectIdentifier(window)
        TerminalView.beginWindowMouseMovedFallback(view: self, window: window)
    }

    @MainActor
    private func stopWindowMouseMovedFallback() {
        guard #available(macOS 26, *) else { return }

        if let identifier = mouseMovedFallbackWindowIdentifier {
            TerminalView.endWindowMouseMovedFallback(view: self, identifier: identifier, window: mouseMovedFallbackWindow)
        }
        mouseMovedFallbackWindow = nil
        mouseMovedFallbackWindowIdentifier = nil
    }

    // Invoked by the shared per-window monitor for every terminal view in the window.
    @MainActor
    fileprivate func handleWindowMouseMoved(_ event: NSEvent) {
        guard shouldHandleWindowMouseMoved(event) else { return }
        // The first responder already receives `mouseMoved` through AppKit's normal
        // dispatch (because `acceptsMouseMovedEvents` is on), so only synthesize
        // delivery for a hovered view that is *not* the first responder; otherwise we
        // would report the same move twice.
        if window?.firstResponder === self { return }
        mouseMoved(with: event)
    }

    private func shouldHandleWindowMouseMoved(_ event: NSEvent) -> Bool {
        guard tracking != nil,
              shouldTrackMouse(),
              let window,
              event.window === window else {
            return false
        }
        let point = convert(event.locationInWindow, from: nil)
        return bounds.contains(point)
    }
    
    func shouldTrackMouse () -> Bool
    {
        if currentMouseMode == .anyEvent {
            return true
        }
        if commandActive {
            return true
        }
        if linkHighlightMode == .hover || linkHighlightMode == .always {
            return true
        }
        if linkHighlightMode == .hoverWithModifier && commandActive {
            return true
        }
        return false
    }

    // Can be invoked by both the keyboard handler monitoring the command key, and the
    // mouse tracking system, only when both are off, this is turned off.
    func deregisterTrackingInterest ()
    {
        if !shouldTrackMouse() {
            if tracking != nil {
                removeTrackingArea(tracking!)
                tracking = nil
            }
            stopWindowMouseMovedFallback()
        }
    }

    func updateLinkHighlightTracking ()
    {
        if shouldTrackMouse() {
            startTracking()
        } else {
            deregisterTrackingInterest()
        }
    }
    
    func turnOffUrlPreview ()
    {
        if commandActive {
            commandActive = false
            deregisterTrackingInterest()
            removePreviewUrl()
            lastReportedLink = nil
            if linkHighlightMode == .hoverWithModifier {
                let oldRange = linkHighlightRange
                linkHighlightRange = nil
                invalidateLinkHighlight(oldRange: oldRange, newRange: nil)
                frameDriver.markDirty()
            }
            if linkHighlightMode == .alwaysWithModifier {
                withTerminal { $0.updateFullScreen() }
                frameDriver.markDirty()
            }
        }
    }
    
    // If true, the Command key has been pressed
    var commandActive = false
    
    // We monitor the flags changed to enable URL previews on mouse-hover like iTerm
    // when the Command key is pressed.
    
    public override func flagsChanged(with event: NSEvent) {
        if event.modifierFlags.contains(.command){
            commandActive = true
            startTracking()

            if let hit = currentMouseHit() {
                if let payload = payloadString(at: hit) {
                    previewUrl(payload: payload)
                } else {
                    removePreviewUrl()
                }
                reportLink(at: hit)
                updateHoverLink(at: hit)
            } else if let payload = getPayload(for: event) as? String {
                previewUrl (payload: payload)
            } else {
                removePreviewUrl()
            }
            if linkHighlightMode == .alwaysWithModifier {
                withTerminal { $0.updateFullScreen() }
                frameDriver.markDirty()
            }
        } else {
            turnOffUrlPreview ()
        }
        keyboardRouter.flagsChanged(event)
        super.flagsChanged(with: event)
        refreshPointer(modifiers: event.modifierFlags)
    }
    
    public override func mouseExited(with event: NSEvent) {
        pointerLinkDecision = nil
        turnOffUrlPreview()
        if linkHighlightMode == .hover || linkHighlightMode == .hoverWithModifier {
            let oldRange = linkHighlightRange
            linkHighlightRange = nil
            invalidateLinkHighlight(oldRange: oldRange, newRange: nil)
            frameDriver.markDirty()
        }
        super.mouseExited(with: event)
    }
    
    /// If set to true, the terminal treats the "Option" key as the Meta key in old terminals,
    /// which has the effect of sending the ESC character before the character that was
    /// entered.  Applications use this to provide bindings for Alt-keys, or in Emacs terms
    /// the Meta key (M-x stands for Meta-x, or pressing the option key and x).
    ///
    /// If this is set to `false`, then the key is passed to the OS, which produces the
    /// OS specific feature.
    public var optionAsMetaKey: Bool = true

    /// The Option keys that are Meta while `optionAsMetaKey` is `true`. The
    /// default is `.both`. With `.left` or `.right`, the other Option key goes
    /// to the OS, so the keyboard layout composes the character it puts behind
    /// the key: a user of a Norwegian layout keeps Meta on one Option key and
    /// types "|" with Option+7 on the other one.
    ///
    /// This has no effect while `optionAsMetaKey` is `false`. The key that is
    /// not Meta obeys `optionAsMetaKeyForFunctionalKeys`. An event that does
    /// not show which Option key is down (a synthetic event) gets Meta.
    public var optionAsMetaSide: OptionMetaSide = .both

    /// When `optionAsMetaKey` is `false`, Option goes to the OS so the keyboard
    /// layout can compose the character it puts behind the key (Option+Q is "@"
    /// on a Turkish layout, Option+2 on a Czech one). The layout composes
    /// nothing for the keys that carry no text: the arrows, Home, End, Page
    /// Up/Down, Insert, Delete, the function keys, the keypad, Escape, Enter,
    /// Tab and Backspace. Set this to `true` and Option stays Meta on those
    /// keys while the layout keeps the rest: Option+Left still moves a word
    /// back, Option+Backspace still deletes one and Option+Q still types "@".
    ///
    /// This is what iTerm2 does when its Option key is set to "Normal", and
    /// what kitty and Ghostty do with Option not acting as Alt. It has no
    /// effect while `optionAsMetaKey` is `true`, which already makes Option
    /// Meta on every key.
    public var optionAsMetaKeyForFunctionalKeys: Bool = false

    /// When `true`, a held letter opens the accent menu of macOS (the
    /// press-and-hold feature) and the key does not repeat. The default is
    /// `false`: a held key repeats, as terminal programs expect.
    ///
    /// macOS uses the key repeat to open the menu, so a key cannot do both.
    /// The setting has no effect when the user or the application has set
    /// the `ApplePressAndHoldEnabled` default to `false`; the menu is then
    /// off for all views.
    public var pressAndHoldShowsAccentMenu: Bool = false

    //
    // We capture a handful of keydown events and pre-process those, and then let
    // interpretKeyEvents do the rest of the work, that includes text-insertion, and
    // keybinding mapping.
    //
    // That is why we do not handle things like the return key here, instead those are
    // handled by doCommand below.
    //
    // This currently handles the function keys here, but probably should be done in
    // doCommand/noop: - but more research needs to take place to figure out the priority
    // of those keys.
    //
    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if keyboardRouter.performKeyEquivalent(event) {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    public override func keyDown(with event: NSEvent) {
        keyboardRouter.keyDown(event)
    }

    public override func keyUp(with event: NSEvent) {
        keyboardRouter.keyUp(event)
        super.keyUp(with: event)
    }
    
    public override func doCommand(by selector: Selector) {
        keyboardRouter.doCommand(selector)
    }
    
    // NSTextInputClient protocol implementation
    open func insertText(_ string: Any, replacementRange: NSRange) {
        insertText(string, replacementRange: replacementRange, isPaste: false)
    }
    
    func insertText(_ string: Any, replacementRange: NSRange, isPaste: Bool) {
        markedTextStorage = nil
        markedSelectedRange = NSRange(location: NSNotFound, length: 0)
        updateMarkedTextOverlay()
        guard let str = string as? NSString else {
            keyboardRouter.markedTextChanged(composing: false)
            return
        }
        if isPaste {
            keyboardRouter.textWillBePasted()
            pasteText(str as String)
            return
        }
        // A commit ends the preedit in every mode; the router clears it.
        keyboardRouter.insertText(str as String)
    }
    
    // NSTextInputClient protocol implementation
    open func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        switch string {
        case let attributed as NSAttributedString:
            markedTextStorage = attributed.length > 0 ? attributed : nil
        case let plain as String:
            markedTextStorage = plain.isEmpty ? nil : NSAttributedString(string: plain)
        default:
            markedTextStorage = nil
        }
        markedSelectedRange = selectedRange
        // An empty marked string ends the preedit. hasMarkedText() reports
        // the same state to AppKit.
        keyboardRouter.markedTextChanged(composing: markedTextStorage != nil)
        updateMarkedTextOverlay()
    }

    /// Shows or hides a floating overlay that previews in-progress marked text
    /// (e.g. dictation hypotheses or IME composition) at the current cursor position.
    private func updateMarkedTextOverlay() {
        guard let markedTextStorage, markedTextStorage.length > 0 else {
            markedTextOverlay?.removeFromSuperview()
            markedTextOverlay = nil
            markedTextAdvanceCache = nil
            markedTextFirstLineRect = nil
            return
        }

        let overlay: DictationOverlayTextView
        if let existing = markedTextOverlay {
            overlay = existing
        } else {
            let tv = DictationOverlayTextView(frame: .zero)
            tv.isEditable = false
            tv.isSelectable = false
            tv.isRichText = true
            tv.textContainerInset = .zero
            tv.textContainer?.lineFragmentPadding = 0
            // Our subclass fills the background behind the marked text instead
            // of over the whole frame, so turn off NSTextView's built-in fill.
            tv.drawsBackground = false
            addSubview(tv, positioned: .above, relativeTo: nil)
            markedTextOverlay = tv
            overlay = tv
        }

        // Match the background of the cell under the caret so the overlay blends
        // in with the row it covers. TUIs such as Codex paint their input line
        // with an explicit background; the terminal's default background would
        // show up there as a dark band. Falls back to `effectiveNativeBackgroundColor`
        // (typically `NSColor.windowBackgroundColor` when the host has called
        // `configureNativeColors()`) when the cell carries no color of its own.
        let caretColors = markedTextColorsAtCaret()
        overlay.overlayBackgroundColor = caretColors.background
        overlay.coverEnd = { [weak self] textEnd in
            self?.markedTextCoverEnd(textEnd: textEnd) ?? textEnd
        }

        // Match terminal line metrics so wrapped lines line up with terminal rows.
        // The terminal wraps per character, and moves a wide character that does
        // not fit in the last column to the next row; character wrapping does both.
        let lineHeight = cellDimension.height
        let para = NSMutableParagraphStyle()
        para.minimumLineHeight = lineHeight
        para.maximumLineHeight = lineHeight
        para.lineBreakMode = .byCharWrapping
        // The terminal writes the text from the caret to the right, also for
        // right-to-left text. A natural direction would put the indent of an
        // RTL paragraph on the right edge, and the text over the prompt.
        para.baseWritingDirection = .leftToRight
        para.alignment = .left

        // Match the terminal's effective foreground color. This preserves
        // host-selected themes and terminal foreground-color changes.
        let display = NSMutableAttributedString(attributedString: markedTextStorage)
        let fullRange = NSRange(location: 0, length: display.length)
        display.addAttributes([
            .font: fontSet.normal,
            .foregroundColor: caretColors.foreground,
            .paragraphStyle: para,
        ], range: fullRange)
        let firstColumns = alignToCells(display)

        // The overlay spans the terminal's columns, so it wraps where the
        // terminal does. Line 1 starts at the caret, after the text already to
        // its left (e.g. the prompt); wrapped lines 2+ start from the first column.
        let overlayX: CGFloat = 0
        let cols = withTerminal { $0.cols }
        let overlayWidth = CGFloat(max(1, cols)) * cellDimension.width
        // Use `caretFrame`, not `caretView.frame`: Metal draws the cursor
        // itself and does not move `caretView`.
        let caret = caretFrame
        let caretX = max(0, caret.origin.x - overlayX)
        // The terminal moves a wide character that does not fit in the cells
        // left on the caret's row to the next row, so the overlay starts there.
        // After a write that fills the last column, the caret stays on that
        // column with a wrap pending, and with autowrap set any character goes
        // to the next row.
        let wrapPending = withTerminal { $0.wraparound && $0.displayBuffer.pendingWrap }
        let startsOnNextRow = firstColumns > 0 && (wrapPending || (caretX > 0
            && CGFloat(firstColumns) * cellDimension.width > overlayWidth - caretX + 0.25))
        let firstLineIndent = startsOnNextRow ? 0 : caretX

        // An indent, not an exclusion path, moves line 1 to the caret: TextKit
        // drops an exclusion-path line fragment narrower than 15 points, which
        // put the text of a caret in the last column on the wrong row. Only the
        // first paragraph starts at the caret; a newline in dictated text
        // starts the next one in the first column.
        if firstLineIndent > 0 {
            let firstParagraph = (display.string as NSString).paragraphRange(for: NSRange(location: 0, length: 0))
            let indented = para.mutableCopy() as! NSMutableParagraphStyle
            indented.firstLineHeadIndent = firstLineIndent
            display.addAttribute(.paragraphStyle, value: indented, range: firstParagraph)
        }
        overlay.textStorage?.setAttributedString(display)
        overlay.firstLineIndent = firstLineIndent
        overlay.firstLineIsOnCaretRow = !startsOnNextRow

        if let container = overlay.textContainer {
            // The kerned advances add up to whole cells, and cellDimension.width
            // is pixel-snapped, so a full row fills the width almost exactly.
            // The slack absorbs the floating-point rounding in that sum; it is
            // too narrow for any character.
            container.containerSize = NSSize(width: overlayWidth + 0.5, height: .greatestFiniteMagnitude)
            container.exclusionPaths = []
        }

        // Size the text view so its frame exactly wraps the wrapped line fragments.
        overlay.layoutManager?.ensureLayout(for: overlay.textContainer!)
        let overlayHeight = overlay.layoutManager?.usedRect(for: overlay.textContainer!).maxY ?? lineHeight
        // On the bottom row there is no row below the caret in the view, and
        // the view clips its subviews. The commit scrolls the terminal up one
        // row, so line 1 shows on the caret's row, where the text then lands.
        let rowBelowIsInView = caret.minY - lineHeight >= bounds.minY - 0.5
        let overlayTop = caret.maxY - (startsOnNextRow && rowBelowIsInView ? lineHeight : 0)
        markedTextFirstLineRect = startsOnNextRow
            ? NSRect(x: overlayX, y: overlayTop - lineHeight,
                     width: CGFloat(max(1, firstColumns)) * cellDimension.width, height: lineHeight)
            : caret

        overlay.frame = NSRect(
            x: overlayX,
            y: overlayTop - overlayHeight,
            width: overlayWidth,
            height: overlayHeight
        )
    }

    /// The end of the terminal cells under marked text on the caret's row that
    /// ends at `textEnd`. The overlay starts at the first column and `alignToCells`
    /// ends each character on a cell boundary, so the text covers whole cells;
    /// when the cell after them is a wide character's second column, the end
    /// moves past it so no half of that character shows.
    private func markedTextCoverEnd(textEnd: CGFloat) -> CGFloat {
        let cellWidth = cellDimension.width
        guard cellWidth > 0 else { return textEnd }
        var column = Int((textEnd / cellWidth).rounded())
        withTerminal { terminal in
            let buffer = terminal.displayBuffer
            let row = buffer.yBase + buffer.y
            if row < buffer.lines.count, column > 0, column < buffer.cols, buffer.lines[row][column].width == 0 {
                column += 1
            }
        }
        return CGFloat(column) * cellWidth
    }

    /// Kerns each character of the marked text so it spans the columns the
    /// terminal gives it once committed: one cell for most characters, two for
    /// wide ones such as CJK. Their glyphs, often from a fallback font, are
    /// narrower than two cells, and the terminal pixel-snaps cell widths, so the
    /// font's own advances would drift from the grid.
    ///
    /// Returns the number of columns of the first character that takes any, or
    /// 0 when no character does.
    private func alignToCells(_ text: NSMutableAttributedString) -> Int {
        let cellWidth = cellDimension.width
        let regionalIndicatorWidth = withTerminal { $0.options.regionalIndicatorWidth }
        // Each IME keystroke and dictation hypothesis lays out the whole string
        // again, so measure each distinct cluster once. Core Text cannot measure
        // it instead: it adds spacing between Latin and CJK runs and picks other
        // fallback fonts than the overlay's text view.
        var advances = markedTextAdvanceCache.flatMap {
            $0.cascadeSignature == fontSet.cascadeSignature && $0.font == fontSet.normal ? $0.advances : nil
        } ?? [:]
        var firstColumns: Int?
        let string = text.string as NSString
        string.enumerateSubstrings(in: NSRange(location: 0, length: string.length),
                                   options: .byComposedCharacterSequences) { substring, range, _, _ in
            guard let substring else { return }
            let columns = substring.reduce(0) {
                $0 + UnicodeUtil.columnWidth(of: $1, regionalIndicatorWidth: regionalIndicatorWidth)
            }
            // A zero-width character such as a lone combining mark goes with
            // the character after it, so it does not decide where line 1 starts.
            if firstColumns == nil, columns > 0 {
                firstColumns = columns
            }
            // The IME can send a .glyphInfo that replaces the glyph and its
            // width, so the string alone does not identify such a cluster.
            let cacheable = text.attribute(.glyphInfo, at: range.location, longestEffectiveRange: nil, in: range) == nil
            let advance: CGFloat
            if cacheable, let cached = advances[substring] {
                advance = cached
            } else {
                advance = text.attributedSubstring(from: range).size().width
                if cacheable {
                    advances[substring] = advance
                }
            }
            text.addAttribute(.kern,
                              value: CGFloat(columns) * cellWidth - advance,
                              range: range)
        }
        markedTextAdvanceCache = (fontSet.normal, fontSet.cascadeSignature, advances)
        return firstColumns ?? 0
    }

    /// Colors for the marked-text overlay, taken from the cell under the caret.
    ///
    /// Only the cell's background is adopted. Its foreground usually belongs to
    /// whatever the overlay is hiding — an empty prompt's dimmed placeholder,
    /// say — so the text keeps the terminal's default foreground, except under
    /// reverse video, where the default pair is swapped and the default
    /// foreground would vanish into the background.
    ///
    /// The background is mapped the way the renderer fills cells: bold never
    /// brightens it, only the foreground.
    private func markedTextColorsAtCaret() -> (foreground: NSColor, background: NSColor) {
        withTerminal { terminal in
            let buffer = terminal.displayBuffer
            let row = buffer.yBase + buffer.y
            guard row >= 0, row < buffer.lines.count, buffer.x >= 0, buffer.x < buffer.cols else {
                return (effectiveNativeForegroundColor, effectiveNativeBackgroundColor)
            }
            let attribute = buffer.lines[row][buffer.x].attribute
            let isBold = attribute.style.contains(.bold)
            guard attribute.style.contains(.inverse) else {
                return (effectiveNativeForegroundColor,
                        mapColor(color: attribute.bg, isFg: false, isBold: false, useBrightColors: useBrightColors))
            }
            let fg = attribute.bg == .defaultColor ? .defaultInvertedColor : attribute.bg
            let bg = attribute.fg == .defaultColor ? .defaultInvertedColor : attribute.fg
            return (mapColor(color: fg, isFg: true, isBold: isBold, useBrightColors: useBrightColors),
                    mapColor(color: bg, isFg: false, isBold: false, useBrightColors: useBrightColors))
        }
    }

    // NSTextInputClient protocol implementation
    open func unmarkText() {
        markedTextStorage = nil
        markedSelectedRange = NSRange(location: NSNotFound, length: 0)
        keyboardRouter.markedTextChanged(composing: false)
        updateMarkedTextOverlay()
    }
    
    // NSTextInputClient protocol implementation
    open func selectedRange() -> NSRange {
        withTerminal { terminal in
            if let selection = self.selection, selection.active {
                let displayBuffer = terminal.displayBuffer
                var startLocation = (selection.start.row * displayBuffer.rows) + selection.start.col
                var endLocation = (selection.end.row * displayBuffer.rows) + selection.end.col
                if startLocation > endLocation {
                    swap(&startLocation, &endLocation)
                }
                let length = endLocation - startLocation
                if length > 0 {
                    return NSRange(location: startLocation, length: length)
                }
            }
            let cursorLocation = terminal.buffer.y * terminal.cols + terminal.buffer.x
            return NSRange(location: cursorLocation, length: 0)
        }
    }
    
    // NSTextInputClient protocol implementation
    open func markedRange() -> NSRange {
        guard let marked = markedTextStorage else {
            return NSRange.empty
        }
        return NSRange(location: 0, length: marked.length)
    }
    
    // NSTextInputClient protocol implementation
    open func hasMarkedText() -> Bool {
        markedTextStorage != nil
    }
    
    // NSTextInputClient protocol implementation
    open func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        // Return the marked text when the requested range overlaps it.
        if let marked = markedTextStorage, range.location != NSNotFound, range.location < marked.length {
            let clampedLength = min(range.length, marked.length - range.location)
            if clampedLength > 0 {
                let clampedRange = NSRange(location: range.location, length: clampedLength)
                actualRange?.pointee = clampedRange
                return marked.attributedSubstring(from: clampedRange)
            }
        }
        return nil
    }

    // NSTextInputClient Protocol implementation
    open func validAttributesForMarkedText() -> [NSAttributedString.Key] {
        [.underlineStyle, .markedClauseSegment, .glyphInfo]
    }
    
    // NSTextInputClient protocol implementation
    open func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        actualRange?.pointee = range
        
        // The IME puts its candidate window below this rect, so while marked
        // text shows it is line 1 of the overlay, which can be on the row
        // below the caret.
        let anchor = markedTextOverlay != nil ? markedTextFirstLineRect ?? caretFrame : caretFrame
        if let r = window?.convertToScreen(convert(anchor, to: nil)) {
            return r
        }
        
        return .zero
    }
    
    // NSTextInputClient protocol implementation
    open func characterIndex(for point: NSPoint) -> Int {
        let local = convert(point, from: nil)
        let col = Int(local.x / cellDimension.width)
        let row = Int((bounds.height - local.y) / cellDimension.height)
        return withTerminal { terminal in
            row * terminal.cols + col
        }
    }
    
    open func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        //print ("Validating selector: \(item.action)")
        switch item.action {
        case #selector(performFindPanelAction(_:)):
            switch item.tag {
            case Int(NSFindPanelAction.showFindPanel.rawValue):
                return true
            case Int(NSFindPanelAction.next.rawValue):
                return true
            case Int(NSFindPanelAction.previous.rawValue):
                return true
            case Int(NSFindPanelAction.setFindString.rawValue):
                return withTerminal { _ in selection.active }
            default:
                return false
            }
        case #selector(performTextFinderAction(_:)):
            if let fa = NSTextFinder.Action (rawValue: item.tag) {
                switch fa {
                case .showFindInterface:
                    return true
                case .showReplaceInterface:
                    return true
                case .hideReplaceInterface:
                    return true
                case .hideFindInterface:
                    return true
                case .nextMatch:
                    return true
                case .previousMatch:
                    return true
                case .setSearchString:
                    return withTerminal { _ in selection.active }
                default:
                    return false
                }
            }
            return false
        case #selector(paste(_:)):
            return true
        case #selector(selectAll(_:)):
            return true
        case #selector(copy(_:)):
            return withTerminal { _ in selection.active }
        default:
            print ("Validating User Interface Item: \(item)")
            return false
        }
    }

    @objc open func performFindPanelAction(_ sender: Any?) {
        guard let menuItem = sender as? NSMenuItem else {
            return
        }
        switch menuItem.tag {
        case Int(NSFindPanelAction.showFindPanel.rawValue):
            showFindBar(prefillSelection: true)
        case Int(NSFindPanelAction.next.rawValue):
            performFind(next: true)
        case Int(NSFindPanelAction.previous.rawValue):
            performFind(next: false)
        case Int(NSFindPanelAction.setFindString.rawValue):
            setFindPasteboardFromSelection()
            showFindBar(prefillSelection: true)
        default:
            break
        }
    }

    open override func performTextFinderAction(_ sender: Any?) {
        guard let menuItem = sender as? NSMenuItem,
              let action = NSTextFinder.Action(rawValue: menuItem.tag) else {
            return
        }

        switch action {
        case .nextMatch:
            performFind(next: true)
        case .previousMatch:
            performFind(next: false)
        case .setSearchString:
            setFindPasteboardFromSelection()
            showFindBar(prefillSelection: true)
        case .showFindInterface:
            showFindBar(prefillSelection: true)
        case .hideFindInterface:
            hideFindBar()
        default:
            break
        }
    }

    private var visibleFindBar: (any TerminalFindBar)? {
        guard let findBar, !findBar.isHidden else {
            return nil
        }
        return findBar
    }

    private func performFind(next: Bool) {
        let bar = visibleFindBar
        guard let term = bar?.searchText ?? findPasteboardString(), !term.isEmpty else {
            return
        }
        updateFindPasteboard(term)
        runFind(term, options: bar?.options ?? SearchOptions(), forward: next, deferCount: false)
    }

    /// Selects the next or previous match and tells the find bar the outcome.
    /// With `deferCount` the matches are counted once the user stops typing.
    private func runFind(_ term: String, options: SearchOptions, forward: Bool, deferCount: Bool) {
        cancelFindCount()
        let bar = visibleFindBar
        let wantsCount = bar?.showsMatchCount == true
        // With no find bar on screen, there is no control to remove the
        // highlights. A find then changes no highlight pattern: the host's
        // highlights stay, with the host's term.
        let outcome = find(term, options: options, forward: forward,
                           countLimit: wantsCount && !deferCount ? TerminalView.findBarMatchLimit : nil,
                           highlights: bar != nil ? .findBar : nil)
        guard let bar else {
            return
        }
        guard outcome.found else {
            bar.setFindStatus(findFailureStatus(term, options: options))
            if wantsCount {
                // Later output may contain the term.
                scheduleFindCount(after: TerminalView.findCountRefreshInterval)
            }
            return
        }
        if let count = outcome.count {
            findCountGeneration = count.generation
            bar.setFindStatus(.matches(current: count.index, total: count.total, capped: count.capped))
        } else {
            bar.setFindStatus(.found)
        }
        if wantsCount {
            findCountPending = outcome.count == nil
            scheduleFindCount(after: deferCount ? TerminalView.findCountDelay : TerminalView.findCountRefreshInterval)
        }
    }

    private func findFailureStatus(_ term: String, options: SearchOptions) -> TerminalFindStatus {
        if options.regex, (try? NSRegularExpression(pattern: term)) == nil {
            return .message("Invalid regular expression")
        }
        return .notFound
    }

    private func cancelFindCount() {
        findCountTimer?.invalidate()
        findCountTimer = nil
        findCountPending = false
        findCountGeneration = nil
    }

    private func scheduleFindCount(after delay: TimeInterval) {
        findCountTimer?.invalidate()
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshFindCount()
            }
        }
        findCountTimer = timer
        // Common modes: the count also arrives during a resize or a menu.
        RunLoop.main.add(timer, forMode: .common)
    }

    /// Counts the matches again if the count is due or output changed the
    /// content since, and keeps checking for as long as the bar shows one.
    private func refreshFindCount() {
        findCountTimer = nil
        guard let bar = visibleFindBar, bar.showsMatchCount else {
            return
        }
        let term = bar.searchText
        guard !term.isEmpty else {
            return
        }
        if findCountPending || searchGeneration() != findCountGeneration {
            let options = bar.options
            let count = searchMatchCount(term, options: options, limit: TerminalView.findBarMatchLimit)
            findCountPending = false
            findCountGeneration = count.generation
            if count.total == 0 {
                bar.setFindStatus(findFailureStatus(term, options: options))
            } else {
                bar.setFindStatus(.matches(current: count.index, total: count.total, capped: count.capped))
            }
        }
        scheduleFindCount(after: TerminalView.findCountRefreshInterval)
    }

    private func setFindPasteboardFromSelection() {
        let selected = withTerminal { _ in
            selection.getSelectedText()
        }
        guard !selected.isEmpty else {
            return
        }
        findPasteboard.clearContents()
        findPasteboard.setString(selected, forType: .string)
    }

    private func findPasteboardString() -> String? {
        findPasteboard.string(forType: .string)
    }

    private func updateFindPasteboard(_ term: String) {
        guard findPasteboard.string(forType: .string) != term else {
            return
        }
        findPasteboard.clearContents()
        findPasteboard.setString(term, forType: .string)
    }

    private func ensureFindBar() -> any TerminalFindBar {
        if let findBar {
            return findBar
        }
        let bar: any TerminalFindBar = findBarProvider?() ?? TerminalFindBarView()
        // A bar that only has a frame keeps its size. The constraints for that
        // are the weakest there are, below any content hugging, so whatever
        // sizing the bar has of its own wins.
        let size = bar.frame.size
        let frameSizePriority = NSLayoutConstraint.Priority(1)
        findBarTranslatedAutoresizingMask = bar.translatesAutoresizingMaskIntoConstraints
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.isHidden = true
        bar.findBarDelegate = self

        addSubview(bar)
        // A bar too wide for the view sticks out on the left instead of
        // breaking its own width.
        let leading = bar.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 8)
        leading.priority = NSLayoutConstraint.Priority(999)
        var constraints = [
            bar.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            bar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            leading
        ]
        if size.width > 0 {
            let width = bar.widthAnchor.constraint(equalToConstant: size.width)
            width.priority = frameSizePriority
            constraints.append(width)
        }
        if size.height > 0 {
            let height = bar.heightAnchor.constraint(equalToConstant: size.height)
            height.priority = frameSizePriority
            constraints.append(height)
        }
        NSLayoutConstraint.activate(constraints)
        findBarConstraints = constraints
        findBar = bar
        return bar
    }

    /// Whether the keyboard focus is in the find bar.
    private func findBarHasFocus(_ bar: any TerminalFindBar) -> Bool {
        guard let responder = window?.firstResponder as? NSView else {
            return false
        }
        return responder === bar || responder.isDescendant(of: bar)
    }

    /// Drops the find bar and gives the application its view back as it was.
    private func discardFindBar() {
        guard let bar = findBar else {
            return
        }
        cancelFindCount()
        NSLayoutConstraint.deactivate(findBarConstraints)
        findBarConstraints = []
        bar.removeFromSuperview()
        bar.translatesAutoresizingMaskIntoConstraints = findBarTranslatedAutoresizingMask
        bar.isHidden = false
        if bar.findBarDelegate === self {
            bar.findBarDelegate = nil
        }
        findBar = nil
        window?.invalidateCursorRects(for: self)
    }

    /// The provider changed: a showing bar is replaced by one from the new
    /// provider, which starts the search over with its own options.
    private func replaceFindBar() {
        guard let old = findBar else {
            return
        }
        let wasVisible = !old.isHidden
        let hadFocus = wasVisible && findBarHasFocus(old)
        let term = old.searchText
        discardFindBar()
        guard wasVisible else {
            return
        }
        let bar = ensureFindBar()
        bar.isHidden = false
        bar.searchText = term
        clearSearch(keepingHostHighlights: true)
        handleFindBarSearchChanged(bar)
        if hadFocus {
            bar.focusSearchField()
        }
    }

    private func showFindBar(prefillSelection: Bool) {
        let bar = ensureFindBar()
        bar.isHidden = false
        let selectedText = prefillSelection ? withTerminal({ _ in selection.getSelectedText() }) : nil
        let initial = (selectedText?.isEmpty == false) ? selectedText : findPasteboardString()
        if let initial {
            bar.searchText = initial
            handleFindBarSearchChanged(bar)
        }
        bar.focusSearchField()
        window?.invalidateCursorRects(for: self)
    }

    private func hideFindBar() {
        cancelFindCount()
        findBar?.isHidden = true
        // The highlights that the bar made active go away with it. The
        // selection stays, and so do highlights from the host's own search.
        clearSearchHighlights(owner: .findBar)
        window?.makeFirstResponder(self)
        window?.invalidateCursorRects(for: self)
    }

    private func handleFindBarSearchChanged(_ bar: any TerminalFindBar) {
        let term = bar.searchText
        if term.isEmpty {
            cancelFindCount()
            clearSearch(keepingHostHighlights: true)
            bar.setFindStatus(.none)
            return
        }
        updateFindPasteboard(term)
        runFind(term, options: bar.options, forward: true, deferCount: true)
    }

    private func handleFindBarOptionsChanged(_ bar: any TerminalFindBar) {
        let term = bar.searchText
        if !term.isEmpty {
            runFind(term, options: bar.options, forward: true, deferCount: false)
        }
    }

    nonisolated open func selectionChanged(source: Terminal) {
        onMain { [weak self] in
            guard let self, self.terminal != nil else { return }
            // Every renderer, not just Metal: the Core Graphics path draws from
            // the render snapshot too, so `needsDisplay` on its own repainted the
            // previous frame and the selection never showed up.
            self.invalidateTerminalContents()
        }
    }
    
    func cut (sender: Any?) {}
    
    @objc
    open func paste(_ sender: Any)
    {
        pasteClipboard(.standard)
    }

    /// Pastes the platform primary selection when the host provides one.
    public func pastePrimarySelection() {
        pasteClipboard(.primary)
    }

    private func pasteClipboard(_ location: KittyClipboardLocation) {
        guard !sendKittyPasteEvent(location: location) else { return }
        insertText(
            kittyPasteboard(location).string(forType: .string) ?? "",
            replacementRange: NSRange(location: 0, length: 0),
            isPaste: true)
    }
    
    @objc
    open func copy(_ sender: Any)
    {
        // find the selected range of text in the buffer and put in the clipboard
        let str = withTerminal { _ in
            selection.getSelectedText()
        }
        
        writeSelectionToPasteboard(str)
    }
    
    public override func selectAll(_ sender: Any?)
    {
        userSelectionGesture { selectAll () }
    }
    
    //func undo (sender: Any) {}
    //func redo (sender: Any) {}
    func zoomIn (sender: Any) {}
    func zoomOut (sender: Any) {}
    func zoomReset (sender: Any) {}
    
    // Returns the vt100 mouseflags
    func encodeMouseEvent (with event: NSEvent, overwriteRelease: Bool = false) -> Int
    {
        withTerminal { _ in
            encodeMouseEventLocked(with: event, overwriteRelease: overwriteRelease)
        }
    }

    func encodeMouseEventLocked (with event: NSEvent, overwriteRelease: Bool = false) -> Int
    {
        terminal.terminalLock.preconditionLocked()
        let flags = event.modifierFlags
        let isReleaseEvent = overwriteRelease || [NSEvent.EventType.leftMouseUp, .otherMouseUp, .rightMouseUp].contains(event.type)
        // AppKit numbers the right button as 1 and the middle button as 2.
        // Terminal mouse protocols use the reverse order.
        let button: Int
        switch event.buttonNumber {
        case 1: button = 2
        case 2: button = 1
        default: button = event.buttonNumber
        }
        return terminal.encodeButton(button: button, release: isReleaseEvent, shift: flags.contains(.shift), meta: flags.contains(.option), control: flags.contains(.control))
    }
    
    func calculateMouseHit (with event: NSEvent) -> (grid: Position, pixels: Position)
    {
        let point = convert(event.locationInWindow, from: nil)
        return calculateMouseHit(at: point)
    }

    func calculateMouseHit (at point: CGPoint) -> (grid: Position, pixels: Position)
    {
        withTerminal { _ in
            calculateMouseHitLocked(at: point)
        }
    }

    func calculateMouseHitLocked (at point: CGPoint) -> (grid: Position, pixels: Position)
    {
        terminal.terminalLock.preconditionLocked()
        func toInt (_ p: NSPoint) -> Position {
            let scale = backingScaleFactor()
            let width = terminalPixelCount(
                cells: terminal.cols,
                cellPoints: cellDimension.width,
                scale: scale)
            let height = terminalPixelCount(
                cells: terminal.rows,
                cellPoints: cellDimension.height,
                scale: scale)
            return Position(
                col: terminalDevicePixelIndex(
                    pointOffset: p.x - bounds.minX,
                    scale: scale,
                    pixelCount: width),
                row: terminalDevicePixelIndex(
                    pointOffset: bounds.maxY - p.y,
                    scale: scale,
                    pixelCount: height))
        }
        let displayBuffer = terminal.displayBuffer
        let col = Int (point.x / cellDimension.width)
        let row = Int ((frame.height-point.y) / cellDimension.height)
        var colValue = min (max (0, col), terminal.cols-1)
        let bufferRow = row + displayBuffer.yDisp
        let maxRow = max (0, displayBuffer.lines.count - 1)
        let rowValue = min (max (0, bufferRow), maxRow)
        // In BiDi rows the clicked (visual) column is translated back to the
        // logical buffer column it displays.
        if rowValue < displayBuffer.lines.count,
           let bidiLayout = TerminalBidi.layout(row: rowValue, buffer: displayBuffer,
                                                cols: terminal.cols, terminal: terminal,
                                                font: fontSet.normal,
                                                hostPolicy: bidiHostPolicy),
           colValue < bidiLayout.visualToLogicalCol.count {
            colValue = bidiLayout.visualToLogicalCol[colValue]
        }
        return (Position(col: colValue, row: rowValue), toInt (point))
    }
    
    private func sharedMouseEvent (with event: NSEvent)
    {
        withTerminal { _ in
            sharedMouseEventLocked(with: event)
        }
    }

    private func sharedMouseEventLocked(with event: NSEvent) {
        terminal.terminalLock.preconditionLocked()
        let displayBuffer = terminal.displayBuffer
        let hit = calculateMouseHitLocked(at: convert(event.locationInWindow, from: nil))
        let buttonFlags = encodeMouseEventLocked(with: event)
        let screenRow = max (0, min (displayBuffer.rows - 1, hit.grid.row - displayBuffer.yDisp))
        terminal.sendEvent(buttonFlags: buttonFlags, x: hit.grid.col, y: screenRow, pixelX: hit.pixels.col, pixelY: hit.pixels.row)
    }
    
    private var autoScrollDelta = 0
    private var selectionAutoScrollTimer: Timer?
    private var previousPressureStage = 0
    private var forceClickHandledForCurrentPress = false
    var forceClickEnabledProvider: () -> Bool = {
        UserDefaults.standard.bool(forKey: "com.apple.trackpad.forceClick")
    }
    // Last mouse location (view coordinates) seen during a selection drag, used
    // to re-extend the selection as the auto-scroll timer advances the viewport
    // while the pointer is held still past the top or bottom edge.
    private var lastSelectionDragPoint: CGPoint?

    @MainActor
    private func startSelectionAutoScrollTimer() {
        if selectionAutoScrollTimer != nil {
            return
        }
        // The timer has to fire while the mouse is being tracked: during a drag
        // the run loop is in .eventTracking mode, in which timers scheduled in
        // the default mode are suspended. Add it in .common modes so it keeps
        // ticking while the button is held down at the edge.
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.scrollingTimerElapsed()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        selectionAutoScrollTimer = timer
    }

    @MainActor
    private func stopSelectionAutoScrollTimer() {
        selectionAutoScrollTimer?.invalidate()
        selectionAutoScrollTimer = nil
    }

    // Callback from the selection auto-scroll timer: advance the viewport while
    // the pointer is held past an edge, and grow the selection to match.
    @MainActor
    private func scrollingTimerElapsed ()
    {
        if autoScrollDelta == 0 {
            return
        }
        if autoScrollDelta < 0 {
            scrollUp(lines: autoScrollDelta * -1)
        } else {
            scrollDown(lines: autoScrollDelta)
        }
        // Extend the selection to the pointer's position under the new viewport.
        if selection.active, let point = lastSelectionDragPoint {
            let hit = calculateMouseHit(at: point).grid
            selection.dragExtend(bufferPosition: Position(col: hit.col, row: hit.row))
        }
        setNeedsDisplay(bounds)
    }
    
    private func shiftBypassesMouseReporting(for event: NSEvent) -> Bool {
        withTerminal { _ in
            shiftBypassesMouseReportingLocked(for: event)
        }
    }

    private func shiftBypassesMouseReportingLocked(for event: NSEvent) -> Bool {
        terminal.terminalLock.preconditionLocked()
        return event.modifierFlags.contains(.shift) && !terminal.mouseShiftCapture
    }

    private func semanticPromptModifiers(for event: NSEvent) -> SemanticPromptClickModifiers {
        var result: SemanticPromptClickModifiers = []
        let flags = event.modifierFlags
        if flags.contains(.shift) { result.insert(.shift) }
        if flags.contains(.control) { result.insert(.control) }
        if flags.contains(.option) { result.insert(.option) }
        if flags.contains(.command) { result.insert(.command) }
        return result
    }

    // R6: the gesture state is captured at press time, before any handler
    // mutates it; guards that test live view state after earlier handlers
    // changed it are a known defect class.
    private var pointerPressSnapshot = SemanticPromptPointerSnapshot(
        selectionWasActive: false, didDrag: false, clickCount: 0,
        pressWasSemanticEligible: false)
    private var pointerPressPoint: CGPoint?
    private var pointerPressGrid: Position?
    // Keep the viewport cell so output scrolling cannot look like pointer movement.
    private var pointerPressScreenGrid: Position?
    /// Whether this press is a single click holding Option, so a drag from
    /// it selects a block, as in Terminal.app.
    private var pressSelectsBlock = false
    /// An Option press that mouse reporting would have sent. It waits for
    /// the button to come up, and then the application gets the press and
    /// the release, or for the pointer to move, and then it becomes a block
    /// selection and the application gets nothing.
    private var heldOptionPress: NSEvent?
    /// Set when an Option press left mouse reporting to select a block. The
    /// rest of the press, the release too, stays in the view.
    private var optionDragIsLocal = false

    /// Starts the selection a drag makes: a block when the press held
    /// Option, else a stream. Callers hold the terminal lock.
    private func beginDragSelectionLocked(to hit: Position) {
        terminal.terminalLock.preconditionLocked()
        let anchor = pointerPressGrid ?? hit
        if pressSelectsBlock {
            selection.startBlockSelection(bufferPosition: anchor)
        } else {
            selection.setSoftStart(bufferPosition: anchor)
            selection.startSelection()
        }
        selection.dragExtend(bufferPosition: hit)
    }

    /// Lets go of a held Option press once the pointer has moved past the
    /// drag threshold: the application never hears of it, and the press
    /// becomes a block selection. True when that happened.
    private func releaseHeldOptionPressForDragLocked(to point: CGPoint, hit: Position) -> Bool {
        terminal.terminalLock.preconditionLocked()
        guard heldOptionPress != nil,
              isSelectionDrag(to: point, hit: hit, yDisp: terminal.displayBuffer.yDisp) else {
            return false
        }
        heldOptionPress = nil
        optionDragIsLocal = true
        return true
    }

    /// Whether mouse reports for this event go to the application.
    private func reportsMouseLocked(for event: NSEvent) -> Bool {
        terminal.terminalLock.preconditionLocked()
        return allowMouseReporting && !optionDragIsLocal && !shiftBypassesMouseReportingLocked(for: event)
    }

    private func cancelLocalSelectionDragIfNeeded() {
        let hadDragState = didSelectionDrag || optionDragIsLocal || pressSelectsBlock || heldOptionPress != nil
        guard hadDragState else { return }
        let wasSelectionDrag = didSelectionDrag || optionDragIsLocal
        didSelectionDrag = false
        optionDragIsLocal = false
        pressSelectsBlock = false
        heldOptionPress = nil
        pointerPressPoint = nil
        pointerPressGrid = nil
        pointerPressScreenGrid = nil
        pointerPressSnapshot.pressWasSemanticEligible = false
        stopSelectionAutoScrollTimer()
        autoScrollDelta = 0
        lastSelectionDragPoint = nil
        if wasSelectionDrag {
            refreshPointer()
        }
    }

    open override func mouseDown(with event: NSEvent) {
        let wasSelectionDrag = didSelectionDrag || optionDragIsLocal
        didSelectionDrag = false
        previousPressureStage = 0
        forceClickHandledForCurrentPress = false
        heldOptionPress = nil
        optionDragIsLocal = false
        pressSelectsBlock = event.modifierFlags.contains(.option) && event.clickCount == 1
        if wasSelectionDrag {
            refreshPointer(modifiers: event.modifierFlags)
        }
        let shouldSendButtonPress = withTerminal { terminal in
            selectionRevisionAtGestureStart = selection.revision
            pointerPressSnapshot = SemanticPromptPointerSnapshot(
                selectionWasActive: selection.active,
                didDrag: false,
                clickCount: event.clickCount,
                pressWasSemanticEligible: false)
            let pressPoint = convert(event.locationInWindow, from: nil)
            let pressLocation = calculateMouseHitLocked(at: pressPoint).grid
            pointerPressPoint = pressPoint
            pointerPressGrid = pressLocation
            pointerPressScreenGrid = Position(
                col: pressLocation.col,
                row: pressLocation.row - terminal.displayBuffer.yDisp)
            terminal.beginPrimaryPointerPress(at: pressLocation)
            if reportsMouseLocked(for: event) && terminal.mouseMode.sendButtonPress() {
                if pressSelectsBlock {
                    // Hold it: a drag selects a block without the application,
                    // a click still reaches it.
                    heldOptionPress = event
                    return false
                }
                return true
            }
            pointerPressSnapshot.pressWasSemanticEligible = true
            let hit = pressLocation
            switch event.clickCount {
            case 1:
                if selection.active == true {
                    if event.modifierFlags.contains(.shift) {
                        selection.shiftExtend(bufferPosition: Position(col: hit.col, row: hit.row))
                    } else {
                        selection.selectNone()
                    }
                }
            case 2:
                let displayBuffer = terminal.displayBuffer
                selection.selectWordOrExpression(at: Position(col: hit.col, row: hit.row), in: displayBuffer)

            default:
                selection.select(row: hit.row)
            }
            return false
        }
        if shouldSendButtonPress {
            sharedMouseEvent(with: event)
            return
        }
        setNeedsDisplay(bounds)
    }
    
    open override func rightMouseDown(with event: NSEvent) {
        if shouldReportMouseEvent(with: event, when: { $0.sendButtonPress() }) {
            sharedMouseEvent(with: event)
        } else {
            super.rightMouseDown(with: event)
        }
    }

    open override func rightMouseUp(with event: NSEvent) {
        if shouldReportMouseEvent(with: event, when: { $0.sendButtonRelease() }) {
            sharedMouseEvent(with: event)
        } else {
            super.rightMouseUp(with: event)
        }
    }

    open override func rightMouseDragged(with event: NSEvent) {
        if !reportAuxiliaryMouseDrag(with: event) {
            super.rightMouseDragged(with: event)
        }
    }

    private func shouldReportMouseEvent(
        with event: NSEvent,
        when mouseModeAllows: (Terminal.MouseMode) -> Bool
    ) -> Bool {
        withTerminal { terminal in
            allowMouseReporting && !shiftBypassesMouseReportingLocked(for: event)
                && mouseModeAllows(terminal.mouseMode)
        }
    }

    private func reportAuxiliaryMouseDrag(with event: NSEvent) -> Bool {
        let point = convert(event.locationInWindow, from: nil)
        return withTerminal { terminal -> Bool in
            guard allowMouseReporting,
                  !shiftBypassesMouseReportingLocked(for: event),
                  terminal.mouseMode.sendButtonTracking() else { return false }
            let displayBuffer = terminal.displayBuffer
            let hit = calculateMouseHitLocked(at: point)
            let flags = encodeMouseEventLocked(with: event)
            let screenRow = max(0, min(displayBuffer.rows - 1, hit.grid.row - displayBuffer.yDisp))
            terminal.sendMotion(buttonFlags: flags, x: hit.grid.col, y: screenRow,
                                pixelX: hit.pixels.col, pixelY: hit.pixels.row)
            return true
        }
    }

    private func isReportableOtherMouseButton(_ event: NSEvent) -> Bool {
        // AppKit reports the middle button as 2, which encodeMouseEventLocked maps
        // to terminal button 1. Higher AppKit buttons are back/forward-style
        // buttons, but SwiftTerm does not encode xterm's 128+ extended button
        // range here; passing them through would misreport button 3 as left and
        // buttons 4...7 as wheel events.
        event.buttonNumber == 2
    }

    open override func otherMouseDown(with event: NSEvent) {
        guard isReportableOtherMouseButton(event) else {
            super.otherMouseDown(with: event)
            return
        }
        if shouldReportMouseEvent(with: event, when: { $0.sendButtonPress() }) {
            sharedMouseEvent(with: event)
        } else {
            super.otherMouseDown(with: event)
        }
    }

    open override func otherMouseUp(with event: NSEvent) {
        guard isReportableOtherMouseButton(event) else {
            super.otherMouseUp(with: event)
            return
        }
        if shouldReportMouseEvent(with: event, when: { $0.sendButtonRelease() }) {
            sharedMouseEvent(with: event)
        } else {
            super.otherMouseUp(with: event)
        }
    }

    open override func otherMouseDragged(with event: NSEvent) {
        guard isReportableOtherMouseButton(event) else {
            super.otherMouseDragged(with: event)
            return
        }
        if !reportAuxiliaryMouseDrag(with: event) {
            super.otherMouseDragged(with: event)
        }
    }

    func getPayload (for event: NSEvent) -> Any?
    {
        let hit = calculateMouseHit(with: event).grid
        return withTerminal { terminal in
            guard terminal.enableOsc8Hyperlinks else { return nil }
            let displayBuffer = terminal.displayBuffer
            return displayBuffer.lines[hit.row].packedView(at: hit.col).getPayload()
        }
    }
    
    var didSelectionDrag: Bool = false

    private func isSelectionDrag(to point: CGPoint, hit: Position, yDisp: Int) -> Bool {
        guard let pressPoint = pointerPressPoint,
              let pressScreenGrid = pointerPressScreenGrid else {
            return false
        }
        let screenGrid = Position(col: hit.col, row: hit.row - yDisp)
        if screenGrid != pressScreenGrid { return true }
        let threshold = max(3, min(cellDimension.width, cellDimension.height) / 2)
        return hypot(point.x - pressPoint.x, point.y - pressPoint.y) >= threshold
    }
    
    open override func mouseUp(with event: NSEvent) {
        defer {
            // The press was the view's own, not one that the application
            // got as a mouse report.
            let pressWasLocal = pointerPressSnapshot.pressWasSemanticEligible || optionDragIsLocal
            let wasSelectionDrag = didSelectionDrag || optionDragIsLocal
            didSelectionDrag = false
            pointerPressSnapshot.pressWasSemanticEligible = false
            pointerPressPoint = nil
            pointerPressGrid = nil
            pointerPressScreenGrid = nil
            forceClickHandledForCurrentPress = false
            heldOptionPress = nil
            optionDragIsLocal = false
            pressSelectsBlock = false
            withTerminal { terminal in
                terminal.endPrimaryPointerPress()
            }
            if pressWasLocal {
                endUserSelectionGesture ()
            }
            if wasSelectionDrag {
                refreshPointer(modifiers: event.modifierFlags)
            }
        }
        stopSelectionAutoScrollTimer()
        autoScrollDelta = 0
        lastSelectionDragPoint = nil
        let releasePoint = convert(event.locationInWindow, from: nil)
        let (hit, startedDrag) = withTerminal { terminal -> (Position, Bool) in
            let hit = calculateMouseHitLocked(at: releasePoint).grid
            let leftReporting = releaseHeldOptionPressForDragLocked(to: releasePoint, hit: hit)
            guard !didSelectionDrag, !forceClickHandledForCurrentPress,
                  heldOptionPress == nil,
                  !(reportsMouseLocked(for: event) && terminal.mouseMode != .off),
                  isSelectionDrag(to: releasePoint, hit: hit,
                                  yDisp: terminal.displayBuffer.yDisp) else {
                return (hit, false)
            }
            if selection.active && !leftReporting {
                selection.dragExtend(bufferPosition: hit)
            } else if pointerPressGrid != nil {
                beginDragSelectionLocked(to: hit)
            }
            return (hit, true)
        }
        if startedDrag {
            didSelectionDrag = true
            setNeedsDisplay(bounds)
        }
        // Send the held press only if the current mode and release policy
        // still permit mouse reports.
        withTerminal { terminal in
            guard let press = heldOptionPress else { return }
            heldOptionPress = nil
            guard reportsMouseLocked(for: event), terminal.mouseMode.sendButtonPress() else { return }
            sharedMouseEventLocked(with: press)
        }
        updateHoverLink(at: hit, commandOverride: commandActive || event.modifierFlags.contains(.command))
        // A click holding the modifiers the prompt policy asks for, such as
        // Option, goes to the prompt before a link can take it.
        let modifiers = semanticPromptModifiers(for: event)
        if !modifiers.isEmpty, routeSemanticPromptClick(at: hit, modifiers: modifiers) {
            return
        }
        if !forceClickHandledForCurrentPress,
           !didSelectionDrag,
           let result = linkForClick(at: hit, hasCommandModifier: event.modifierFlags.contains(.command)) {
            activateLink(result.link, params: result.params, isExplicit: result.isExplicit)
            return
        }
        if withTerminal({ terminal in reportsMouseLocked(for: event) && terminal.mouseMode.sendButtonRelease() }) {
            sharedMouseEvent(with: event)
            return
        }
        if modifiers.isEmpty {
            routeSemanticPromptClick(at: hit, modifiers: modifiers)
        }

        #if DEBUG
        // let hit = calculateMouseHit(with: event)
        //print ("Up at col=\(hit.col) row=\(hit.row) count=\(event.clickCount) selection.active=\(selection.active) didSelectionDrag=\(didSelectionDrag) ")
        #endif

    }

    /// Routes a finished single click to the OSC 133 prompt, when the press
    /// was the view's own and the terminal's policy takes these modifiers.
    /// Later presses still select words or rows by their click count. True
    /// when the click moved the cursor.
    @discardableResult
    private func routeSemanticPromptClick(at hit: Position, modifiers: SemanticPromptClickModifiers) -> Bool {
        guard !forceClickHandledForCurrentPress else { return false }
        var snapshot = pointerPressSnapshot
        snapshot.didDrag = didSelectionDrag
        guard snapshot.clickCount == 1 else { return false }
        let handled = withTerminal { terminal -> Bool in
            snapshot.selectionIsActiveAtRelease = selection.active
            guard terminal.mightRouteSemanticPromptClick(modifiers: modifiers,
                                                          snapshot: snapshot) else {
                return false
            }
            return terminal.handleSemanticPromptClick(
                at: hit, modifiers: modifiers, snapshot: snapshot)
        }
        if handled { setNeedsDisplay(bounds) }
        return handled
    }
    
    open override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let dragInfo = withTerminal { terminal -> (hit: Position, displayYDisp: Int, displayRows: Int, handled: Bool) in
            let displayBuffer = terminal.displayBuffer
            let mouseHit = calculateMouseHitLocked(at: point)
            let hit = mouseHit.grid
            // A held Option press sends nothing while it may still be a click.
            let leftReporting = releaseHeldOptionPressForDragLocked(to: point, hit: hit)
            if heldOptionPress != nil {
                return (hit, displayBuffer.yDisp, displayBuffer.rows, true)
            }
            if reportsMouseLocked(for: event) {
                if terminal.mouseMode.sendButtonTracking() {
                    let flags = encodeMouseEventLocked(with: event)
                    let screenRow = max (0, min (displayBuffer.rows - 1, hit.row - displayBuffer.yDisp))
                    terminal.sendMotion(buttonFlags: flags, x: hit.col, y: screenRow, pixelX: mouseHit.pixels.col, pixelY: mouseHit.pixels.row)
                    return (hit, displayBuffer.yDisp, displayBuffer.rows, true)
                }
                if terminal.mouseMode != .off {
                    return (hit, displayBuffer.yDisp, displayBuffer.rows, true)
                }
            }

            if !didSelectionDrag &&
                !isSelectionDrag(to: point, hit: hit, yDisp: displayBuffer.yDisp) {
                return (hit, displayBuffer.yDisp, displayBuffer.rows, true)
            }

            if selection.active && !leftReporting {
                selection.dragExtend(bufferPosition: Position(col: hit.col, row: hit.row))
            } else {
                beginDragSelectionLocked(to: hit)
            }
            return (hit, displayBuffer.yDisp, displayBuffer.rows, false)
        }
        if dragInfo.handled {
            return
        }
        let wasSelectionDrag = didSelectionDrag
        didSelectionDrag = true
        if !wasSelectionDrag {
            refreshPointer(modifiers: event.modifierFlags)
        }
        lastSelectionDragPoint = point
        autoScrollDelta = 0
        let screenRow = dragInfo.hit.row - dragInfo.displayYDisp
        if withTerminal({ _ in selection.active }) {
            if screenRow <= 0 {
                autoScrollDelta = calcScrollingVelocity(delta: screenRow * -1) * -1
            } else if screenRow >= dragInfo.displayRows {
                autoScrollDelta = calcScrollingVelocity(delta: screenRow - dragInfo.displayRows)
            }
        }
        // Keep auto-scrolling while the pointer is held past an edge; the mouse
        // stops emitting drag events once it stops moving, so a timer drives it.
        if autoScrollDelta != 0 {
            startSelectionAutoScrollTimer()
        } else {
            stopSelectionAutoScrollTimer()
        }
        setNeedsDisplay(bounds)
    }

    open override func pressureChange(with event: NSEvent) {
        guard terminal != nil else {
            super.pressureChange(with: event)
            return
        }

        let pressLocation = withTerminal { terminal in
            terminal.updatePressure(stage: event.stage, pressure: event.pressure)
        }
        let enteredDeepPressure = previousPressureStage < 2 && event.stage == 2
        previousPressureStage = event.stage

        guard let pressLocation else { return }

        withTerminal { terminal in
            selection.selectWordOrExpression(at: pressLocation, in: terminal.displayBuffer)
        }
        if didSelectionDrag {
            didSelectionDrag = false
            refreshPointer(modifiers: event.modifierFlags)
        }
        stopSelectionAutoScrollTimer()
        autoScrollDelta = 0
        lastSelectionDragPoint = nil
        forceClickHandledForCurrentPress = true
        setNeedsDisplay(bounds)

        guard enteredDeepPressure, forceClickEnabledProvider() else { return }
        quickLook(with: event)
    }

    open override func quickLook(with event: NSEvent) {
        let hit = calculateMouseHit(with: event).grid
        let wordAndScreenRow = withTerminal { terminal -> (word: (text: String, start: Position), screenRow: Int)? in
            guard let word = selection.word(at: hit, in: terminal.displayBuffer) else {
                return nil
            }
            return (word, word.start.row - terminal.displayBuffer.yDisp)
        }
        guard let wordAndScreenRow else {
            super.quickLook(with: event)
            return
        }

        let definition = NSAttributedString(
            string: wordAndScreenRow.word.text,
            attributes: [.font: fontSet.normal])
        // The popover anchors on the word's baseline, which lineSpacing moves.
        let baselineOffset = self.baselineOffset
        let baseline = NSPoint(
            x: CGFloat(wordAndScreenRow.word.start.col) * cellDimension.width,
            y: frame.height - CGFloat(wordAndScreenRow.screenRow + 1) * cellDimension.height
                + baselineOffset)
        showDefinition(for: definition, at: baseline)
    }
    
    func tryUrlFont () -> NSFont
    {
        for x in ["Optima", "Helvetica", "Helvetica Neue"] {
            if let font = NSFont (name: x, size: 12) {
                return font
            }
        }
        return NSFont.systemFont(ofSize: 12)
    }
    
    var urlPreview: NSTextField?
    private var urlPreviewTarget: (link: String, display: String, directory: String?)?
    private var lastReportedLink: String?
    func previewUrl (payload: String)
    {
        guard enableOsc8Hyperlinks else {
            removePreviewUrl()
            return
        }
        if let (target, _) = urlAndParamsFrom(payload: payload) {
            let directory = withTerminal { $0.hostCurrentDirectory }
            let url: String
            if let cached = urlPreviewTarget, cached.link == target, cached.directory == directory {
                url = cached.display
            } else {
                // linkTarget takes the nonrecursive terminal lock; call outside withTerminal.
                let resolved = linkTarget(target, isExplicit: true)
                let allowedByDefault: Bool
                if case .deny = resolved.decision { allowedByDefault = false } else { allowedByDefault = true }
                // The preview and the pointer give the same verdict. Store the
                // default answer first, so that the default pointerShowsHand
                // does not call the resolver again.
                pointerLinkDecision = (target, true, directory, resolvesLinksAgainstShellDirectory, allowedByDefault)
                if !pointerShowsHand(overLink: target, isExplicit: true) {
                    url = resolved.displayString + " (blocked)"
                } else if allowedByDefault {
                    url = resolved.displayString
                } else {
                    // The host opens a link that the default policy blocks,
                    // so the default target can be wrong. Show the original.
                    url = UntrustedTerminalLink(target).originalDisplayString
                }
                // Cache the display until the preview or session changes.
                urlPreviewTarget = (target, url, directory)
            }
            if let up = urlPreview {
                up.stringValue = url
                up.sizeToFit()
            } else {
                let nup: NSTextField
                if #available(macOS 10.12, *) {
                    nup = NSTextField (string: url)
                } else {
                    nup = NSTextField ()
                }
                nup.isBezeled = false
                nup.font = tryUrlFont ()
                nup.backgroundColor = nativeForegroundColor
                nup.textColor = nativeBackgroundColor
                nup.sizeToFit()
                nup.frame = CGRect (x: 0, y: 0, width: nup.frame.width, height: nup.frame.height)
                addSubview(nup)
                urlPreview = nup
            }
        }
    }
    
    func refreshPreviewUrl ()
    {
        if let cached = urlPreviewTarget {
            previewUrl(payload: ";" + cached.link)
        }
    }

    func removePreviewUrl ()
    {
        urlPreviewTarget = nil
        if let urlPreview = self.urlPreview {
            urlPreview.removeFromSuperview()
            self.urlPreview = nil
        }
    }

    func reportLink(at position: Position)
    {
        guard linkReporting != .none else {
            lastReportedLink = nil
            return
        }
        let mode: Terminal.LinkLookupMode = linkReporting == .explicit ? .explicitOnly : .explicitAndImplicit
        let link = withTerminal { terminal in
            terminal.link(at: .buffer(position), mode: mode)
        }
        if link != lastReportedLink {
            lastReportedLink = link
        }
    }

    /// The result of a hover update: `.skipped` when the highlight mode does
    /// not underline links under the pointer now, otherwise the match that the
    /// update found, so that the caller does not look up the link again.
    enum HoverLinkLookup {
        case skipped
        case looked(Terminal.LinkMatch?)
    }

    @discardableResult
    func updateHoverLink(at position: Position, commandOverride: Bool? = nil) -> HoverLinkLookup
    {
        let hoverModes: [LinkHighlightMode] = [.hover, .hoverWithModifier]
        let effectiveCommandActive = commandOverride ?? commandActive
        guard hoverModes.contains(linkHighlightMode),
              linkHighlightMode != .hoverWithModifier || effectiveCommandActive else {
            clearHoverLink()
            return .skipped
        }
        let match = withTerminal { terminal in
            terminal.linkMatch(at: .buffer(position), mode: .explicitAndImplicit)
        }
        let newRange = match?.rowRanges
        if newRange != linkHighlightRange {
            let oldRange = linkHighlightRange
            linkHighlightRange = newRange
            invalidateLinkHighlight(oldRange: oldRange, newRange: newRange)
            frameDriver.markDirty()
        }
        return .looked(match)
    }

    /// Removes the hover underline, if there is one.
    func clearHoverLink()
    {
        guard linkHighlightRange != nil else { return }
        let oldRange = linkHighlightRange
        linkHighlightRange = nil
        invalidateLinkHighlight(oldRange: oldRange, newRange: nil)
        frameDriver.markDirty()
    }

    func currentMouseHit() -> Position?
    {
        guard let window else {
            return nil
        }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        return calculateMouseHit(at: point).grid
    }
    
    public override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if #available(macOS 26, *) {
            // On macOS 26 movement arrives via `acceptsMouseMovedEvents`, which delivers
            // to the first responder regardless of the pointer's location. Ignore moves
            // outside our bounds so we do not report cells the pointer is not over.
            if !bounds.contains(point) { return }
        }
        let hit = calculateMouseHit(at: point)
        if commandActive {
            if let payload = getPayload(for: event) as? String {
                previewUrl (payload: payload)
            } else {
                removePreviewUrl()
            }
            reportLink(at: hit.grid)
        }
        setPointer(at: point, modifiers: event.modifierFlags)
        
        if withTerminal({ $0.mouseMode.sendMotionEvent() }) {
            let flags = encodeMouseEvent(with: event, overwriteRelease: true)
            withTerminal { terminal in
                let displayBuffer = terminal.displayBuffer
                let screenRow = max(0, min(displayBuffer.rows - 1, hit.grid.row - displayBuffer.yDisp))
                terminal.sendMotion(buttonFlags: flags, x: hit.grid.col, y: screenRow, pixelX: hit.pixels.col, pixelY: hit.pixels.row)
            }
        }
    }
    
    /* Legacy wheel handler superseded by the precise-scroll implementation below.
    public override func scrollWheel(with event: NSEvent) {
        if event.deltaY == 0 {
            return
        }
        let mouseMode = withTerminal { $0.mouseMode }
        if allowMouseReporting && !shiftBypassesMouseReporting(for: event) && mouseMode != .off {
            let hit = calculateMouseHit(with: event)
            let displayMetrics = withTerminal { terminal in
                (rows: terminal.displayBuffer.rows, yDisp: terminal.displayBuffer.yDisp)
            }
            let screenRow = max (0, min (displayMetrics.rows - 1, hit.grid.row - displayMetrics.yDisp))
            let button = event.deltaY > 0 ? 4 : 5
            let flags = event.modifierFlags
            let buttonFlags = withTerminal { terminal in
                terminal.encodeButton(button: button, release: false, shift: flags.contains(.shift), meta: flags.contains(.option), control: flags.contains(.control))
            }
            let lines = calcScrollingVelocity(delta: Int(abs(event.deltaY)))
            for _ in 0..<lines {
                withTerminal { terminal in
                    terminal.sendEvent(buttonFlags: buttonFlags, x: hit.grid.col, y: screenRow, pixelX: hit.pixels.col, pixelY: hit.pixels.row)
                }
            }
        } else if withTerminal({ $0.isDisplayBufferAlternate }) {
            let lines = calcScrollingVelocity(delta: Int(abs(event.deltaY)))
            for _ in 0..<lines {
                if event.deltaY > 0 {
                    sendKeyUp()
                } else {
                    sendKeyDown()
                }
            }
        } else {
            let velocity = calcScrollingVelocity(delta: Int(abs(event.deltaY)))
            if event.deltaY > 0 {
                scrollUp(lines: velocity)
            } else {
                scrollDown(lines: velocity)
            }
        }
    }
    
    /// Velocity curve used by drag-selection auto-scroll (how fast to scroll
    /// when a selection drag is held past a terminal edge).
    private func calcScrollingVelocity (delta: Int) -> Int
    {
        if delta > 9 {
            return max (withTerminal { $0.rows }, 20)
        }
        if delta > 5 {
            return 10
        }
        if delta > 1 {
            return 3
        }
        return 1
    }
    */

    /// Velocity curve used by drag-selection auto-scroll.
    private func calcScrollingVelocity (delta: Int) -> Int
    {
        if delta > 9 { return max(withTerminal { $0.rows }, 20) }
        if delta > 5 { return 10 }
        if delta > 1 { return 3 }
        return 1
    }

    /// Leftover fractional trackpad scroll (in points) carried between events so
    /// sub-cell precise deltas accumulate instead of being dropped. The bank belongs to one
    /// route: travel that was reported to the application never scrolls locally when Option
    /// arrives, and locally scrolled travel never becomes a report when Option lifts.
    private var scrollAccumulator = WheelDistanceAccumulator<WheelRoute>()
    private var wheelReportBudget = WheelReportBudget()

    /// Why this wheel event belongs to SwiftTerm. Keeping bypass and alternate-scroll decisions
    /// distinct prevents a modifier intended for local handling from becoming cursor-key input.
    private enum WheelRoute: String {
        case mouse
        case cursorKeys
        case localScrollback
        case none
    }

    /// Multiplier applied to wheel/trackpad scroll deltas. `1.0` scrolls at the
    /// system's native rate; values below `1.0` slow scrolling down, above speed
    /// it up. Host apps can expose this as a user preference. Clamped to a small
    /// positive floor so it can never disable scrolling entirely.
    public var scrollSensitivity: CGFloat = 1.0 {
        didSet { scrollSensitivity = max(0.05, scrollSensitivity) }
    }

    private static let logsMouseInput =
        ProcessInfo.processInfo.environment["SWIFTTERM_MOUSE_LOG"] == "1"

    public override func scrollWheel(with event: NSEvent) {
        // Preserves the previous `deltaY == 0` early exit, restated against the
        // delta this method now reads. Without it a zero delta would fall into
        // the non-precise branch below and be turned into a spurious -1 line.
        if event.scrollingDeltaY == 0 {
            return
        }
        guard let cellHeight = cellDimension?.height, cellHeight > 0 else {
            return
        }

        let scrollRoute = withTerminal { terminal -> WheelRoute in
            let requestsLocalHandling =
                shiftBypassesMouseReportingLocked(for: event) ||
                event.modifierFlags.contains(.option)
            if requestsLocalHandling {
                return terminal.isDisplayBufferAlternate ? .none : .localScrollback
            }
            if allowMouseReporting && terminal.mouseMode != .off {
                return .mouse
            }
            if terminal.isDisplayBufferAlternate {
                return terminal.alternateScrollMode ? .cursorKeys : .none
            }
            return .localScrollback
        }

        // A suppressed event must not bank a partial trackpad row and hand it to a later route.
        // This includes Alternate Scroll Mode being reset and a local-handling modifier being
        // held over the alternate buffer, which has no local scrollback.
        if scrollRoute == .none {
            scrollAccumulator.reset()
            return
        }

        // Translate the wheel/trackpad delta into a whole number of terminal
        // lines while preserving a 1:1 feel. Precise (trackpad) deltas are pixel
        // values we accumulate and divide by the cell height, keeping the
        // remainder for the next event; classic mouse-wheel deltas already come
        // in line units. This replaces the old step-function velocity that
        // jumped a full page on fast flicks — the cause of the visible line
        // "skipping" during fast scrolls. `scrollSensitivity` scales the delta.
        let scaledDelta = event.scrollingDeltaY * scrollSensitivity
        let lines: Int
        if event.hasPreciseScrollingDeltas {
            lines = scrollAccumulator.takeWholeLines(
                distance: scaledDelta,
                cellHeight: cellHeight,
                route: scrollRoute)
        } else {
            scrollAccumulator.reset()
            // A non-precise wheel notch must always move at least one line, even
            // when a low sensitivity would otherwise round it away to zero.
            let rounded = Int(scaledDelta.rounded())
            lines = rounded != 0 ? rounded : (event.scrollingDeltaY > 0 ? 1 : -1)
        }
        if lines == 0 {
            if Self.logsMouseInput {
                NSLog("SwiftTerm mouse scroll: deltaY=%g scrollingDeltaY=%g precise=%@ inverted=%@ accumulated=%g lines=0 route=%@",
                      event.deltaY, event.scrollingDeltaY,
                      event.hasPreciseScrollingDeltas.description,
                      event.isDirectionInvertedFromDevice.description,
                      scrollAccumulator.remainder,
                      scrollRoute.rawValue)
            }
            return
        }
        let scrollingUp = lines > 0
        let magnitude = abs(lines)

        if scrollRoute == .mouse {
            let hit = calculateMouseHit(with: event)
            // AppKit has already applied the system scroll-direction setting to
            // scrollingDeltaY. Preserve that sign, as Ghostty does, when the
            // delta becomes a terminal mouse report. Applying
            // isDirectionInvertedFromDevice here would invert trackpad input a
            // second time.
            let button = scrollingUp ? 4 : 5
            if Self.logsMouseInput {
                NSLog("SwiftTerm mouse scroll: deltaY=%g scrollingDeltaY=%g precise=%@ inverted=%@ accumulated=%g lines=%ld route=mouse button=%d",
                      event.deltaY, event.scrollingDeltaY,
                      event.hasPreciseScrollingDeltas.description,
                      event.isDirectionInvertedFromDevice.description,
                      scrollAccumulator.remainder, lines, button)
            }
            let flags = event.modifierFlags
            withTerminal { terminal in
                let displayBuffer = terminal.displayBuffer
                let screenRow = max(0, min(displayBuffer.rows - 1, hit.grid.row - displayBuffer.yDisp))
                let buttonFlags = terminal.encodeButton(button: button, release: false,
                                                        shift: flags.contains(.shift), meta: flags.contains(.option), control: flags.contains(.control))
                let wantedReports = WheelReportBudget.requestedReports(
                    lineCount: lines,
                    isPrecise: event.hasPreciseScrollingDeltas)
                let reports = wheelReportBudget.grant(wantedReports)
                for _ in 0..<reports {
                    terminal.sendEvent(buttonFlags: buttonFlags, x: hit.grid.col, y: screenRow,
                                       pixelX: hit.pixels.col, pixelY: hit.pixels.row)
                }
            }
        } else if scrollRoute == .cursorKeys {
            if Self.logsMouseInput {
                NSLog("SwiftTerm mouse scroll: deltaY=%g scrollingDeltaY=%g precise=%@ inverted=%@ accumulated=%g lines=%ld route=alternate key=%@",
                      event.deltaY, event.scrollingDeltaY,
                      event.hasPreciseScrollingDeltas.description,
                      event.isDirectionInvertedFromDevice.description,
                      scrollAccumulator.remainder, lines, scrollingUp ? "up" : "down")
            }
            // A full-screen application executes each arrow key on its own, so a flick that
            // banked a hundred lines must not become a hundred keystrokes in one event.
            let keys = wheelReportBudget.grant(
                WheelReportBudget.requestedKeys(lineCount: lines))
            for _ in 0..<keys {
                if scrollingUp {
                    sendKeyUp()
                } else {
                    sendKeyDown()
                }
            }
        } else {
            if Self.logsMouseInput {
                NSLog("SwiftTerm mouse scroll: deltaY=%g scrollingDeltaY=%g precise=%@ inverted=%@ accumulated=%g lines=%ld route=scrollback direction=%@",
                      event.deltaY, event.scrollingDeltaY,
                      event.hasPreciseScrollingDeltas.description,
                      event.isDirectionInvertedFromDevice.description,
                      scrollAccumulator.remainder, lines, scrollingUp ? "up" : "down")
            }
            if scrollingUp {
                scrollUp(lines: magnitude)
            } else {
                scrollDown(lines: magnitude)
            }
            showOverlayScroller()
        }
    }
    
    private var cursorRectsSnapshot: [NSRect] = []

    /// The rectangles inside `bounds` that show the terminal pointer.
    ///
    /// This function removes only the scroller, the overlay scroller
    /// indicator, and the find bar, so AppKit keeps their standard pointers
    /// even when OSC 22 sets `none`. Other subviews, such as `caretView` on
    /// the Core Graphics path, stay inside the rects.
    func pointerCursorRects() -> [NSRect] {
        var rects = [bounds]
        let controls: [NSView?] = [scroller, overlayScrollerIndicator, findBar]
        for case let control? in controls where control.superview === self && !control.isHidden && !control.frame.isEmpty {
            let cut = control.frame
            var remaining: [NSRect] = []
            remaining.reserveCapacity(rects.count + 3)
            for rect in rects {
                let inter = rect.intersection(cut)
                if inter.isEmpty {
                    remaining.append(rect)
                    continue
                }
                if inter.minX > rect.minX {
                    remaining.append(NSRect(x: rect.minX, y: rect.minY,
                                            width: inter.minX - rect.minX, height: rect.height))
                }
                if rect.maxX > inter.maxX {
                    remaining.append(NSRect(x: inter.maxX, y: rect.minY,
                                            width: rect.maxX - inter.maxX, height: rect.height))
                }
                if inter.minY > rect.minY {
                    remaining.append(NSRect(x: inter.minX, y: rect.minY,
                                            width: inter.width, height: inter.minY - rect.minY))
                }
                if rect.maxY > inter.maxY {
                    remaining.append(NSRect(x: inter.minX, y: inter.maxY,
                                            width: inter.width, height: rect.maxY - inter.maxY))
                }
            }
            rects = remaining
        }
        return rects
    }

    open override func layout() {
        super.layout()
        if window != nil, pointerCursorRects() != cursorRectsSnapshot {
            window?.invalidateCursorRects(for: self)
        }
    }

    public override func resetCursorRects() {
        let cursor = pointerCursor(modifiers: [])
        cursorRectPointer = cursor
        let rects = pointerCursorRects()
        cursorRectsSnapshot = rects
        for rect in rects {
            addCursorRect(rect, cursor: cursor)
        }
    }
    
    public func resetFontSize ()
    {
        // Recompute metrics and redraw, but unlike the font setter do not
        // clear the active selection
        fontSet = FontSet (font: FontSet.defaultFont, fallbackFonts: fallbackFonts)
        resetFont ()
    }
    
    func getImageScale () -> CGFloat {
        self.window?.backingScaleFactor ?? 1
    }
    
    nonisolated func scale (image: NSImage, size: CGSize) -> NSImage {
        guard let source = bitmapCGImage(from: image),
              let context = bitmapContext(size: size) else {
            return image
        }
        let srcRatio = image.size.height/image.size.width
        let scaledRatio = size.width/size.height
        let dstRect: CGRect
        
        if srcRatio < scaledRatio {
            let nw = (size.height * image.size.width) / image.size.height
            dstRect = CGRect (x: (size.width-nw)/2, y: 0, width: nw, height: size.height)
        } else {
            let nh = (size.width * image.size.height) / image.size.width
            dstRect = CGRect (x: 0, y: (size.height-nh)/2, width: size.width, height: nh)
        }
        context.interpolationQuality = .high
        context.draw(source, in: dstRect)
        guard let scaled = context.makeImage() else { return image }
        return NSImage(cgImage: scaled, size: size)
    }
    
    nonisolated func drawImageInStripe (image: TTImage, srcY: CGFloat, width: CGFloat, srcHeight: CGFloat, dstHeight: CGFloat, size: CGSize) -> TTImage? {
        guard image.size.width > 0, image.size.height > 0,
              let source = bitmapCGImage(from: image),
              let context = bitmapContext(size: size) else { return nil }
        let scaleX = CGFloat(source.width) / image.size.width
        let scaleY = CGFloat(source.height) / image.size.height
        let cropRect = CGRect(x: 0,
                              y: (image.size.height - srcY - srcHeight) * scaleY,
                              width: image.size.width * scaleX,
                              height: srcHeight * scaleY).integral
        guard let cropped = source.cropping(to: cropRect) else { return nil }
        context.interpolationQuality = .high
        context.draw(cropped, in: CGRect(x: 0, y: 0, width: width, height: dstHeight))
        guard let stripe = context.makeImage() else { return nil }
        return NSImage(cgImage: stripe, size: size)
    }

    nonisolated private func bitmapCGImage(from image: NSImage) -> CGImage? {
        for representation in image.representations {
            if let bitmap = representation as? NSBitmapImageRep,
               let cgImage = bitmap.cgImage {
                return cgImage
            }
        }
        var proposedRect = CGRect(origin: .zero, size: image.size)
        return image.cgImage(forProposedRect: &proposedRect, context: nil, hints: nil)
    }

    nonisolated private func bitmapContext(size: CGSize) -> CGContext? {
        let width = max(1, Int(ceil(size.width)))
        let height = max(1, Int(ceil(size.height)))
        return CGContext(data: nil, width: width, height: height,
                         bitsPerComponent: 8, bytesPerRow: width * 4,
                         space: CGColorSpaceCreateDeviceRGB(),
                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }
    
    nonisolated open func showCursor(source: Terminal) {
        frameSignal.markDirty()
    }

    nonisolated open func hideCursor(source: Terminal) {
        frameSignal.markDirty()
    }
    
    nonisolated open func cursorStyleChanged (source: Terminal, newStyle: CursorStyle) {
        // Applied by applyPendingViewUpdates at the frame driver's next tick.
        crossThreadState.withLock { $0.pendingCursorStyle = newStyle }
        frameSignal.requestViewUpdate()
    }

    /// Controls how this view responds to the bell character. The default
    /// is `.sound`.
    ///
    /// For each style but `.none`, the view calls
    /// ``TerminalViewDelegate/bell(source:style:)``.
    public var bellStyle: BellStyle = .sound {
        didSet {
            bellPolicy.setStyle(bellStyle)
        }
    }

    /// Gate consulted when a queued bell is delivered on the main thread.
    let bellPolicy = BellPolicy()

    /// Coalescing channel for idempotent notifications (io-gaps.md G6).
    nonisolated let eventQueue = TerminalEventQueue()
    nonisolated let programStatusState = Locked<[TerminalProgramStatus]>([])

    /// Set by `updateScroller`, applied by `frameTick` under the lock.

    /// Last mouse mode reported by the terminal, captured while the notifying
    /// thread held the lock. Read by hit-testing paths that must not take the
    /// terminal lock: `shouldTrackMouse` ran 1 611 times in one measured run.
    nonisolated private let mouseModeState = Locked(Terminal.MouseMode.off)

    /// Last XTSHIFTESCAPE state reported by the terminal, captured with
    /// `mouseModeState` so that the pointer's AppKit callbacks never take the
    /// terminal lock.
    nonisolated private let mouseShiftCaptureState = Locked(false)

    nonisolated private let mousePointerShapeState = Locked<MousePointerShape?>(nil)

    /// The active screen's OSC 22 pointer shape, or nil for the usual pointer.
    /// This copied read does not take the terminal lock.
    public var currentMousePointerShape: MousePointerShape? {
        mousePointerShapeState.withLock { $0 }
    }

    /// The mouse reporting mode the program in the terminal last asked for,
    /// `.off` when it has none. Hosts that give a click their own meaning, such
    /// as a control-click context menu, can check it to leave the click to the
    /// program while it is tracking the mouse. Reading it does not take the
    /// terminal lock.
    public var currentMouseMode: Terminal.MouseMode {
        mouseModeState.withLock { $0 }
    }

    nonisolated open func bell(source: Terminal) {
        // Ghostty's shape: the read path pushes a payloadless value and
        // forgets. The style check and the 100 ms debounce happen at the drain,
        // on the main thread. Affordable here only because the queue collapses
        // a burst into one pending drain (io-gaps.md G9 phase 2).
        eventQueue.post(.bell)
    }

    /// Applies one coalesced event. Main thread.
    func applyTerminalEvent (_ event: TerminalEvent) {
        switch event {
        case .bufferActivated:
            updateScroller()
        case .mouseModeChanged:
            if currentMouseMode == .anyEvent {
                startTracking()
            } else {
                deregisterTrackingInterest()
            }
            pointerRuleChanged()
        case .mousePointerShapeChanged:
            pointerRuleChanged()
        case .bell:
            deliverBell()
        case .programStatusChanged:
            terminalDelegate?.programStatusChanged(source: self, records: programStatusRecords)
        }
    }

    private func deliverBell () {
        // The policy drops each bell when the style is `.none`.
        guard bellPolicy.shouldDeliver() else { return }
        let style = bellStyle
        // The delegate comes first and the flash second.
        terminalDelegate?.bell(source: self, style: style)
        if style.flashes {
            flashVisualBell()
        }
    }

    /// Plays the default bell sound, which is the system beep.
    ///
    /// The default implementation of ``TerminalViewDelegate/bell(source:)``
    /// calls this method. A delegate that gets a bell and wants the default
    /// sound also calls it.
    public func playDefaultBell () {
        NSSound.beep()
    }

    /// Briefly flashes the view with the foreground color, the "visual bell"
    func flashVisualBell ()
    {
        guard let layer = self.layer else { return }
        let flash = CALayer ()
        flash.frame = bounds
        flash.backgroundColor = nativeForegroundColor.cgColor
        flash.opacity = 0
        layer.addSublayer (flash)
        CATransaction.begin ()
        CATransaction.setCompletionBlock { flash.removeFromSuperlayer() }
        let animation = CAKeyframeAnimation(keyPath: "opacity")
        animation.values = [0.0, 0.35, 0.0]
        animation.keyTimes = [0, 0.3, 1]
        animation.duration = 0.2
        flash.add(animation, forKey: "visualBell")
        CATransaction.commit ()
    }

    public nonisolated func progressReport(source: Terminal, report: Terminal.ProgressReport) {
        onMain { [weak self] in
            self?.handleProgressReport(report)
        }
    }

    public nonisolated func isProcessTrusted(source: Terminal) -> Bool {
        true
    }

    public nonisolated func cellSizeInPixels(source: Terminal) -> (width: Int, height: Int)? {
        cachedCellPixelSizeValue()
    }

    nonisolated open func terminalControlBytesForPaste(source: Terminal) -> Set<UInt8> {
        TerminalPasteControls.approximateTerminalControlBytes
    }
    
    public nonisolated func mouseModeChanged(source: Terminal) {
        // Captured here, where the notifying thread holds the terminal lock.
        // The drain then applies it without taking the lock at all.
        mouseModeState.withLock { $0 = source.mouseMode }
        mouseShiftCaptureState.withLock { $0 = source.mouseShiftCapture }
        eventQueue.post(.mouseModeChanged)
    }

    nonisolated open func supportsMousePointerShape(source: Terminal, shape: MousePointerShape) -> Bool {
        true
    }

    nonisolated open func mousePointerShapeChanged(source: Terminal) {
        mousePointerShapeState.withLock { $0 = source.mousePointerShape }
        eventQueue.post(.mousePointerShapeChanged)
    }
    
    public nonisolated func setTerminalTitle(source: Terminal, title: String) {
        let capturedTitle = title
        onMain { [weak self] in
            guard let self else { return }
            self.terminalDelegate?.setTerminalTitle(source: self, title: capturedTitle)
        }
    }
    
    public nonisolated func sizeChanged(source: Terminal) {
        let cols = source.cols
        let rows = source.rows
        onMain { [weak self] in
            guard let self else { return }
            self.terminalDelegate?.sizeChanged(source: self, newCols: cols, newRows: rows)
            self.updateScroller()
        }
    }
    
    func ensureCaretIsVisible ()
    {
        let target = withTerminal { terminal -> Int? in
            guard !terminal.synchronizedOutputActive else { return nil }
            let displayBuffer = terminal.displayBuffer
            let realCaret = displayBuffer.y + displayBuffer.yBase
            let viewportEnd = displayBuffer.yDisp + displayBuffer.rows

            if realCaret >= viewportEnd || realCaret < displayBuffer.yDisp {
                return displayBuffer.yBase
            }
            return nil
        }
        if let target {
            scrollTo(row: target)
        }
    }
    
    public nonisolated func setTerminalIconTitle(source: Terminal, title: String) {
        let _ = title
    }
    
    // Terminal.Delegate method implementation
    public nonisolated func windowCommand(source: Terminal, command: Terminal.WindowManipulationCommand) -> [UInt8]? {
        switch command {
        case .bringToFront:
            return nil
        case .deiconifyWindow:
            return nil
        case .iconifyWindow:
            return nil
        case .maximizeWindow:
            return nil
        case .maximizeWindowHorizontally:
            return nil
        case .maximizeWindowVertically:
            return nil
        case .moveWindowTo(_, _):
            return nil
        case .refreshWindow:
            return nil
        case .reportCellSizeInPixels:
            if let cellSize = cachedCellPixelSizeValue() {
                return source.cc.CSI + "6;\(cellSize.height);\(cellSize.width)t".utf8
            }
            return nil
        case .reportIconLabel:
            return nil
        case .reportScreenSizeCharacters:
            return nil
        case .resizeWindowTo(width: let width, height: let height):
            print("Request to resize to \(width)x\(height)")
            return nil
        case .sendToBack:
            return nil
        case .resizeTo(_):
            return nil
        case .resizeTerminal:
            return nil
        case .restoreMaximizedWindow:
            return nil
        case .undoFullScreen:
            return nil
        case .switchToFullScreen:
            return nil
        case .toggleFullScreen:
            return nil
        case .reportTerminalState:
            return nil
        case .reportTerminalPosition:
            return nil
        case .reportTextAreaPosition:
            return nil
        case .reportTextAreaPixelDimension:
            guard let cellSize = cachedCellPixelSizeValue() else { return nil }
            let dimensions = (cols: source.cols, rows: source.rows)
            let h = cellSize.height * dimensions.rows
            let w = cellSize.width * dimensions.cols
            return source.cc.CSI + "4;\(h);\(w)t".utf8
        case .reportSizeOfScreenInPixels:
            return nil
        case .reportTextAreaCharacters:
            // The base implementation is good enough
            return nil
        case .reportWindowTitle:
            return nil
        case .reportTerminalWindowPixelDimension:
            return nil
        }
    }
    
    public nonisolated func iTermContent (source: Terminal, content: ArraySlice<UInt8>) {
        let capturedContent = Array(content)
        onMain { [weak self] in
            guard let self else { return }
            self.terminalDelegate?.iTermContent(source: self, content: capturedContent[...])
        }
    }
    
    public nonisolated func clipboardCopy(source: Terminal, content: Data) {
        let capturedContent = content
        onMain { [weak self] in
            guard let self else { return }
            self.terminalDelegate?.clipboardCopy(source: self, content: capturedContent)
        }
    }
    
    public nonisolated func clipboardRead(source: Terminal) -> Data? {
        if Thread.isMainThread && !source.terminalLock.isLockedByCurrentThread {
            return MainActor.assumeIsolated {
                terminalDelegate?.clipboardRead(source: self)
            }
        }

        // Avoid main.sync here: OSC 52 can query the clipboard while the main
        // thread is parsing with the terminal lock held, which would deadlock.
        let selectionChars = "c"
        DispatchQueue.main.async { [weak self] in
            guard let self, let content = self.terminalDelegate?.clipboardRead(source: self) else {
                return
            }
            let base64 = content.base64EncodedString()
            let reply = Array("\u{1b}]52;\(selectionChars);\(base64)\u{1b}\\".utf8)
            self.send(data: reply[...])
        }
        return nil
    }

    @MainActor
    private func kittyPasteboard(_ location: KittyClipboardLocation) -> NSPasteboard {
        location == .primary ? primarySelectionPasteboard : selectionPasteboard
    }

    /// The platform type identifiers at one location, or `nil` when the
    /// location has no pasteboard.
    @MainActor
    func kittyPlatformTypeIdentifiers(location: KittyClipboardLocation) -> [String]? {
        (kittyPasteboard(location).types ?? []).map(\.rawValue)
    }

    /// The pasteboard change counter used to detect clipboard replacement.
    @MainActor
    func kittyPlatformChangeCount(location: KittyClipboardLocation) -> UInt64 {
        UInt64(bitPattern: Int64(kittyPasteboard(location).changeCount))
    }

    /// The data stored under one platform type identifier.
    @MainActor
    func kittyPlatformData(location: KittyClipboardLocation, identifier: String) -> Data? {
        kittyPasteboard(location).data(forType: NSPasteboard.PasteboardType(identifier))
    }

    /// Publishes every entry as one `NSPasteboardItem` with one `writeObjects` call.
    @MainActor
    func kittyPlatformPublish(
        location: KittyClipboardLocation,
        items: [(identifier: String, data: Data)]
    ) -> KittyClipboardWriteResult {
        let item = NSPasteboardItem()
        for entry in items {
            guard item.setData(entry.data, forType: NSPasteboard.PasteboardType(entry.identifier))
            else {
                return .ioError
            }
        }
        let pasteboard = kittyPasteboard(location)
        pasteboard.clearContents()
        return pasteboard.writeObjects([item]) ? .success : .ioError
    }

    // Keep new stored properties at the end of the class. Moving the existing
    // render-path fields changes their Release layout and can reduce throughput.
    nonisolated let kittyClipboardBridge = AppleKittyClipboardBridge()

    /// Return true to give a Command key equivalent to the terminal program
    /// when it has enabled the enhanced keyboard protocol. The default lets
    /// the host menu handle its shortcuts first.
    public var shouldSendCommandKeyToTerminal: ((NSEvent) -> Bool)?

    /// Decides what each key sends; persistent and remote views use the
    /// same router (``TerminalKeyboardRouter``).
    private lazy var keyboardRouter = TerminalKeyboardRouter(host: self)

    // Set only while a checked link is sent to the delegate.
    var approvedLinkForDelegate: ApprovedLink?

    /// Set to true when the terminal shows a session on this Mac. Then a
    /// detected relative path resolves against the shell's directory from OSC 7.
    ///
    /// OSC 7 is terminal output, so it cannot prove that the session is local:
    /// a remote program can report a "file://localhost/..." directory. Keep
    /// this false for a remote session. The default is false, and relative
    /// paths resolve against the directory of the application. When OSC 7
    /// names another host, detected paths do not open, with either value.
    /// `LocalProcessTerminalView` sets it to true. A local shell can still
    /// start a remote session, for example with ssh; SwiftTerm cannot see that.
    public var resolvesLinksAgainstShellDirectory = false {
        didSet {
            guard resolvesLinksAgainstShellDirectory != oldValue else { return }
            removePreviewUrl()
            refreshPointer()
        }
    }

    /// Resolves a path from the terminal output with the host's knowledge
    /// of the session, for example a container or a project directory.
    ///
    /// The view calls this method when a link goes through its default opening
    /// policy. `link` is the text as the terminal output has it, for example
    /// "main.swift:12", "Makefile:3" or "~/notes.txt". URLs such as
    /// "https://example.com" and "tel:5551234", text with unsafe characters,
    /// and paths from a remote host in OSC 7 do not come to this method.
    ///
    /// `shellDirectory` is the local shell directory from OSC 7, or nil when
    /// there is none. It is given even if `resolvesLinksAgainstShellDirectory`
    /// is false. OSC 7 is terminal output, so it does not prove that the
    /// session is local.
    ///
    /// Return one of these:
    /// - `.file(url)`: open this file URL. Remove a `:line` or `:line:column`
    ///   suffix first. The file still goes through SwiftTerm's file checks.
    ///   A URL that is not a file URL blocks the link.
    /// - `.blocked`: do not open the link. The click shows an alert.
    /// - `.useDefault`: use the default policy, as if this method was not
    ///   overridden. Return it for the paths that your host does not know.
    ///
    /// The default implementation returns `.useDefault`.
    ///
    /// The view calls this method on the main thread: on a click, from
    /// `TerminalLinkRequest.isAllowedByDefaultPolicy(_:)`, and from the default
    /// ``pointerShowsHand(overLink:isExplicit:)``. The last one runs when the
    /// pointer moves onto a link, and for the OSC 8 preview. So it must be
    /// fast and must not block. Do not call `withTerminal` or `getTerminal()`:
    /// a host that calls `isAllowedByDefaultPolicy(_:)` from a callback can
    /// hold the terminal lock.
    ///
    /// The pointer and the preview keep the answer while they stay on the link.
    /// When your answers change, call ``invalidateLocalLinkResolution()``.
    /// A click always resolves and checks the file again.
    ///
    /// A file URL has no line or column. To open a file at a line, or to
    /// resolve a path with an async step, implement
    /// `requestOpenLink(source:request:)` and call `request.openDefault(_:)`.
    open func resolveLocalLink(_ link: String, shellDirectory: URL?) -> TerminalLocalLinkResolution {
        .useDefault
    }

    /// Tells the view that the answers of
    /// ``resolveLocalLink(_:shellDirectory:)`` changed. The view removes the
    /// answers that the pointer and the preview keep, and updates the pointer.
    public func invalidateLocalLinkResolution() {
        removePreviewUrl()
        pointerLinkDecision = nil
        refreshPointer()
    }
}

extension TerminalView: @MainActor NSTextInputClient {}

extension TerminalView: TerminalKeyboardHost {
    public var keyboardModes: TerminalKeyboardModes {
        withTerminal { terminal in
            TerminalKeyboardModes(kittyFlags: terminal.keyboardEnhancementFlags,
                                  applicationCursor: terminal.applicationCursor,
                                  applicationKeypad: terminal.applicationKeypad,
                                  backarrowKeyMode: terminal.backarrowKeyMode)
        }
    }

    public var swapsHorizontalArrowKeys: Bool {
        withTerminal { terminal in
            guard terminal.bidiArrowKeySwap else { return false }
            let buffer = terminal.displayBuffer
            let row = buffer.yBase + buffer.y
            return TerminalBidi.resolvedBaseDirection(
                row: row, buffer: buffer, cols: terminal.cols, terminal: terminal,
                font: fontSet.normal, hostPolicy: bidiHostPolicy) == .rightToLeft
        }
    }

    public func keyboardRouterKeyDown(_ event: NSEvent) {
        withTerminal { _ in
            selection.active = false
        }
    }

    public func keyboardRouter(send event: TerminalKeyEvent, bytes: [UInt8]) {
        send(bytes)
    }

    public func keyboardRouter(send bytes: [UInt8]) {
        send(bytes)
    }

    public func keyboardRouter(sendText text: String) {
        send(txt: text)
    }

    public func keyboardRouterScrollPage(up: Bool) {
        if up {
            pageUp()
        } else {
            pageDown()
        }
    }
}


extension TerminalView {
    /// Checks a terminal link before opening it with its default handler.
    /// Custom URL schemes require confirmation. Unsafe local files are blocked.
    /// The link is checked as a detected link. In `requestOpenLink(source:request:)`,
    /// call `request.openDefault(_:)` to also apply the OSC 8 rules.
    public static func openDefaultLink (_ link: String)
    {
        TerminalLinkOpening.request(defaultLinkTarget(link, isExplicit: false), window: nil) {
            NSWorkspace.shared.open($0)
        }
    }

    /// Converts a link to the URL that the default handler must open.
    /// A relative path resolves against `pathBase`.
    nonisolated static func defaultLinkURL (
        _ link: String,
        pathBase: LinkPathBase = .processDirectory,
        fileManager: FileManager = .default
    ) -> URL?
    {
        if hasURLScheme(link), let url = URL(string: link) {
            return url
        }

        var path = NSString(string: link).expandingTildeInPath
        switch pathBase {
        case .processDirectory:
            break
        case .directory(let directory):
            if !path.hasPrefix("/") {
                path = NSString(string: directory).appendingPathComponent(path)
            }
        case .remote:
            // The path names a file on the remote host.
            return nil
        }
        if fileManager.fileExists(atPath: path) {
            return URL(fileURLWithPath: path)
        }

        // Implicit link detection preserves source locations such as
        // "file.swift:12" and "file.swift:12:4". Check the filesystem path
        // without that suffix if the complete string is not an existing file.
        guard let locationRange = path.range(
            of: #":[0-9]+(?::[0-9]+)?$"#,
            options: .regularExpression
        ) else {
            return nil
        }
        let pathWithoutLocation = String(path[..<locationRange.lowerBound])
        guard fileManager.fileExists(atPath: pathWithoutLocation) else {
            return nil
        }
        return URL(fileURLWithPath: pathWithoutLocation)
    }

    /// True when the link is a URL. Foundation parses "main.swift:12" as a URL
    /// with the scheme "main.swift", so a name with a location suffix is a path.
    /// A known scheme with a numeric target, such as "tel:5551234", stays a URL.
    nonisolated static func hasURLScheme (_ link: String) -> Bool
    {
        guard let scheme = URL(string: link)?.scheme else { return false }
        if numericURLSchemes.contains(scheme.lowercased()) {
            return true
        }
        return link.range(of: #"^[^:/]+:[0-9]+(?::[0-9]+)?$"#, options: .regularExpression) == nil
    }

    /// Schemes whose target can be only digits. A file with the same name as
    /// the scheme must not take the link.
    nonisolated static let numericURLSchemes: Set<String> = [
        "tel", "sms", "facetime", "facetime-audio", "callto", "fax",
    ]

    /// The directory that relative paths in the terminal output resolve against.
    enum LinkPathBase: Equatable {
        /// No OSC 7 directory: use the directory of this process.
        case processDirectory
        /// The local directory from OSC 7.
        case directory(String)
        /// OSC 7 names another host, so paths are not local files.
        case remote
    }

    /// Reads the OSC 7 value, such as "file://host/Users/me/project".
    nonisolated static func linkPathBase (hostCurrentDirectory: String?) -> LinkPathBase
    {
        guard let value = hostCurrentDirectory, !value.isEmpty else { return .processDirectory }
        if value.hasPrefix("/") {
            return .directory(value)
        }
        guard let url = URL(string: value), url.scheme != nil, !url.path.isEmpty else {
            return .processDirectory
        }
        if let host = url.host, !isLocalHost(host) {
            return .remote
        }
        return .directory(url.path)
    }

    nonisolated static func isLocalHost (_ host: String) -> Bool
    {
        func shortName(_ name: String) -> String {
            let name = name.lowercased()
            return name.hasSuffix(".local") ? String(name.dropLast(6)) : name
        }
        if host.isEmpty || host.caseInsensitiveCompare("localhost") == .orderedSame {
            return true
        }
        var buffer = [CChar](repeating: 0, count: Int(MAXHOSTNAMELEN) + 1)
        guard gethostname(&buffer, buffer.count - 1) == 0 else { return false }
        return shortName(host) == shortName(String(cString: buffer))
    }
}


// Default implementations for TerminalViewDelegate

extension TerminalViewDelegate {
    public func requestOpenLink (source: TerminalView, request: TerminalLinkRequest)
    {
        source.requestOpenLinkWithCheckedURL(request, delegate: self)
    }

    public func requestOpenLink (source: TerminalView, link: String, params: [String:String])
    {
        source.openLinkFromDelegate(link)
    }

    public func bell (source: TerminalView)
    {
        source.playDefaultBell()
    }
    
    public func iTermContent (source: TerminalView, content: ArraySlice<UInt8>) {
    }
    
    public func clipboardCopy(source: TerminalView, content: Data) {
    }
    
    public func clipboardRead(source: TerminalView) -> Data? {
        return nil
    }

}

/// NSTextView subclass used for the dictation / IME marked-text overlay.
///
/// Fills its background behind the marked text rather than across the full
/// frame; see ``backgroundRects``. Line 1 starts at `firstLineIndent`, after
/// the pre-existing terminal text to the left of the caret (e.g. the prompt),
/// so that area stays untouched.
final class DictationOverlayTextView: NSTextView {
    var overlayBackgroundColor: NSColor = .clear {
        didSet { needsDisplay = true }
    }

    /// Where the background of the caret's row stops, given the x where its text
    /// ends: past every terminal cell the text covers, including both columns of
    /// a wide character it covers in part.
    var coverEnd: (_ textEnd: CGFloat) -> CGFloat = { $0 }

    /// The x where line 1 starts: the caret's position on its row, or 0 when
    /// line 1 starts on the row after the caret's.
    var firstLineIndent: CGFloat = 0 {
        didSet { needsDisplay = true }
    }

    /// False when a wide character that does not fit in the cells left on the
    /// caret's row moves line 1 to the next row.
    var firstLineIsOnCaretRow = true {
        didSet { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        let rects = backgroundRects
        overlayBackgroundColor.setFill()
        for rect in rects where rect.intersects(dirtyRect) {
            rect.fill()
        }
        // A glyph wider than its cells would otherwise draw over the terminal character next to it.
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath.clip(rects)
        super.draw(dirtyRect)
        NSGraphicsContext.restoreGraphicsState()
    }

    /// The area behind the marked text on each line. Every line below the caret
    /// spans the full width, since the terminal row under it is not the text
    /// after the caret but another row, such as a TUI's border or status line.
    /// The caret's row covers its text only when the text ends inside the row,
    /// so characters to the right of the caret stay visible while composing in
    /// the middle of a line.
    var backgroundRects: [NSRect] {
        guard let layoutManager, let container = textContainer else { return [] }
        let glyphRange = layoutManager.glyphRange(for: container)
        let string = (textStorage?.string ?? "") as NSString
        let origin = textContainerOrigin
        var rects: [NSRect] = []
        layoutManager.enumerateLineFragments(forGlyphRange: glyphRange) { fragmentRect, usedRect, _, lineGlyphs, _ in
            let characters = layoutManager.characterRange(forGlyphRange: lineGlyphs, actualGlyphRange: nil)
            let isLast = NSMaxRange(lineGlyphs) >= NSMaxRange(glyphRange)
            let endsInNewline = characters.length > 0
                && CharacterSet.newlines.contains(UnicodeScalar(string.character(at: NSMaxRange(characters) - 1)) ?? " ")
            guard rects.isEmpty, self.firstLineIsOnCaretRow, isLast || endsInNewline else {
                var rect = fragmentRect.offsetBy(dx: origin.x, dy: origin.y)
                // Line 1 starts at the caret, after the prompt.
                if rects.isEmpty {
                    let indent = min(self.firstLineIndent, rect.width)
                    rect.origin.x += indent
                    rect.size.width -= indent
                }
                rects.append(rect)
                return
            }
            var rect = usedRect.offsetBy(dx: origin.x, dy: origin.y)
            rect.size.width = self.coverEnd(rect.maxX) - rect.minX
            rects.append(rect)
        }
        return rects
    }
}

private extension NSBezierPath {
    static func clip(_ rects: [NSRect]) {
        let path = NSBezierPath()
        rects.forEach { path.appendRect($0) }
        path.addClip()
    }
}

extension TerminalView: TerminalFindBarDelegate {
    // Only the bar this view shows drives its search: a bar the view has
    // discarded, or one that belongs to another view, is ignored.

    public func findBarSearchTextChanged(_ bar: TerminalFindBar) {
        guard bar === visibleFindBar else {
            return
        }
        handleFindBarSearchChanged(bar)
    }

    public func findBarOptionsChanged(_ bar: TerminalFindBar) {
        guard bar === visibleFindBar else {
            return
        }
        handleFindBarOptionsChanged(bar)
    }

    public func findBar(_ bar: TerminalFindBar, findNext forward: Bool) {
        guard bar === visibleFindBar else {
            return
        }
        performFind(next: forward)
    }

    public func findBarClose(_ bar: TerminalFindBar) {
        guard bar === visibleFindBar else {
            return
        }
        hideFindBar()
    }
}
#endif

#endif // !SWIFTTERM_EMBEDDED
