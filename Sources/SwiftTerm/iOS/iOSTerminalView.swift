//
//  iOSTerminalView.swift
//
// This is the AppKit version of the TerminalView and holds the state
// variables in the `TerminalView` class, but as much of the terminal
// implementation details live in the Apple/AppleTerminalView which
// contains the shared AppKit/UIKit code
//
//  The indicator "//X" means that this code was commented out from the Mac version for the sake of
//  porting and need to be audited.
//  Created by Miguel de Icaza on 3/4/20.
//

#if !SWIFTTERM_EMBEDDED
struct IOSKittyInputPolicy {
    static func isModifierKey(_ key: KittyFunctionalKey) -> Bool {
        key.isKittyModifierKey
    }

    static func shouldReportModifierDuringComposition(
        key: KittyFunctionalKey,
        flags: KittyKeyboardFlags
    ) -> Bool {
        flags.contains(.reportAllKeys) && isModifierKey(key)
    }

    static func shouldScrollPageLocally(key: KittyFunctionalKey,
                                        modifiers: KittyKeyboardModifiers,
                                        applicationCursor: Bool) -> Bool {
        guard key == .pageUp || key == .pageDown, !applicationCursor else {
            return false
        }
        return modifiers.intersection([.shift, .alt, .ctrl, .super]).isEmpty
    }

    static func repeatEvent(from event: KittyKeyEvent,
                            eventType: KittyKeyboardEventType,
                            composing: Bool) -> KittyKeyEvent {
        var result = event
        result.eventType = eventType
        result.composing = composing
        return result
    }
}

struct IOSKittyReportedPresses<Key: Hashable> {
    private var keys: Set<Key> = []

    mutating func record(_ key: Key) {
        keys.insert(key)
    }

    mutating func finish(_ key: Key) -> Bool {
        keys.remove(key) != nil
    }

    mutating func removeAll() {
        keys.removeAll()
    }
}

#if os(iOS) || os(visionOS)
import Foundation
import UIKit
import CoreText
import CoreGraphics
import os
import SwiftUI
import UniformTypeIdentifiers
#if canImport(MetalKit)
import MetalKit
#endif

@available(iOS 14.0, *)
internal let log = Logger(subsystem: "org.tirania.SwiftTerm", category: "msg")

public extension Notification.Name {
    /// Posted when TerminalView's controlModifier is reset to false
    static let terminalViewControlModifierReset = Notification.Name("SwiftTerm.TerminalView.controlModifierReset")
    /// Posted when TerminalView's metaModifier is reset to false
    static let terminalViewMetaModifierReset = Notification.Name("SwiftTerm.TerminalView.metaModifierReset")
}

/**
 * TerminalView provides an AppKit/UIKit front-end to the `Terminal` terminal emulator.
 * It is up to a subclass to either wire the terminal emulator to a remote terminal
 * via some socket, to an application that wants to run with terminal emulation, or
 * wiring this up to a pseudo-terminal.
 *
 * Users are notified of interesting events in their implementation of the `TerminalViewDelegate`
 * methods - an instance must be provided to the constructor of `TerminalView`.
 *
 * Developers might want to surface UIs for `optionAsMetaKey` which defaults to
 * true.  This means that Option-Letter is hijacked for terminal purposes
 * to send the sequence ESC-Letter.   Users can toggle this with command-option-o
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
open class TerminalView: UIScrollView, UITextInputTraits, UIKeyInput, UIScrollViewDelegate, TerminalDelegate, UIPointerInteractionDelegate {
    let coreGraphicsRenderCache = CoreGraphicsRenderCache()
    let frameCaptureCache = FrameCaptureCache()

    private enum PendingKoreanResyllabificationResult {
        case none
        case prefixReinserted
        case completed
    }

    public static var textInputDebugEnabled: Bool = ProcessInfo.processInfo.environment["SWIFTTERM_TEXT_INPUT_DEBUG"] == "1"
    internal static var textInputLogCounter: Int = 0

    struct FontSet {
        public let normal: UIFont
        let bold: UIFont
        let italic: UIFont
        let boldItalic: UIFont
        let baseNormal: UIFont
        let baseBold: UIFont
        let baseItalic: UIFont
        let baseBoldItalic: UIFont
        let unCascadedPrimaryFaces: [CTFont]
        let cascadeSignature: UInt64
        
        static var defaultFont: UIFont {
            UIFont.monospacedSystemFont (ofSize: 12, weight: .regular)
        }
        
        public init(font baseFont: UIFont, fallbackFonts: [UIFont] = []) {
            let resolved = FontCascade.buildFaces(from: baseFont, fallbackFonts: fallbackFonts)
            self.baseNormal = resolved.baseNormal
            self.baseBold = resolved.baseBold
            self.baseItalic = resolved.baseItalic
            self.baseBoldItalic = resolved.baseBoldItalic
            self.normal = resolved.normal
            self.bold = resolved.bold
            self.italic = resolved.italic
            self.boldItalic = resolved.boldItalic
            self.unCascadedPrimaryFaces = resolved.unCascadedPrimaryFaces
            self.cascadeSignature = resolved.cascadeSignature
        }
        
        public init (normal: UIFont, bold: UIFont, italic: UIFont, boldItalic: UIFont, fallbackFonts: [UIFont] = []) {
            let resolved = FontCascade.buildFaces(normal: normal, bold: bold, italic: italic, boldItalic: boldItalic, fallbackFonts: fallbackFonts)
            self.baseNormal = resolved.baseNormal
            self.baseBold = resolved.baseBold
            self.baseItalic = resolved.baseItalic
            self.baseBoldItalic = resolved.baseBoldItalic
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
            return -1.2
        }
        
        // Expected by the shared rendering code
        func underlineThickness () -> CGFloat
        {
            return 0.63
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
    
    /**
     * Whether mouse events are sent to the application running in the terminal once it has
     * requested them.
     *
     * While this is true and the application tracks the mouse, a tap is reported as a click and
     * a one-finger vertical drag is reported as bounded wheel presses; two fingers keep scrolling
     * the local scrollback. On an alternate screen that does not track the mouse, Alternate
     * Scroll Mode turns the same one-finger drag into cursor keys.
     * An attached mouse or trackpad reports wheel movement through the same routes.
     * Pointer hover reports require Any Event Tracking (mode 1003), and primary-button
     * pointer drags (modes 1000/1002/1003) require the host app to set
     * `UIApplicationSupportsIndirectInputEvents` to `true` in `Info.plist`.
     *
     * While this is false the terminal never reports the mouse. Taps select, and one-finger
     * drags return to UIKit, which scrolls the local scrollback as for any scroll view. No
     * cursor keys are generated in place of the reports.
     *
     * If the application has not requested mouse events this setting changes nothing: selection
     * and scrolling are handled locally either way.
     */
    public var allowMouseReporting: Bool = true {
        didSet {
            guard allowMouseReporting != oldValue, terminal != nil else { return }
            // A host that declines reports must get one-finger scrolling back even when the
            // application still has mouse tracking enabled.
            refreshProgramScrollGesture()
        }
    }

    /// Where the view copies the selected text each time the user completes
    /// a selection gesture. iOS and visionOS have no primary selection, thus
    /// only ``CopyOnSelectMode/clipboard`` and ``CopyOnSelectMode/both`` copy,
    /// and they write the general pasteboard.
    ///
    /// The copy occurs at the end of the gesture (a double tap, a triple tap,
    /// the Select and Select All commands, and the end of a selection drag),
    /// not during the drag. Selections that the search functions or the host
    /// API make are not copied, and a selection of only white space is not
    /// copied. The default is ``CopyOnSelectMode/off``.
    ///
    /// The delegate method ``TerminalViewDelegate/selectionFinished(source:)``
    /// reports the same event, for hosts that use a different policy.
    public var copyOnSelect: CopyOnSelectMode = .off

    func writeCopyOnSelectText (_ text: String) {
        if copyOnSelect == .clipboard || copyOnSelect == .both {
            writeSelectionToPasteboard(text)
        }
    }

    /// The selection revision when the current user gesture started.
    var selectionRevisionAtGestureStart: UInt64 = 0

    func writeSelectionToPasteboard (_ text: String) {
        UIPasteboard.general.string = text
    }

    /// Controls how link tracking resolves hovered links:
    /// `.explicit` = OSC 8 only, `.implicit` = explicit + implicit fallback, `.none` = off.
    public var linkReporting: LinkReporting = .implicit

    /// Controls link highlighting and link activation behavior.
    public var linkHighlightMode: LinkHighlightMode = .hover {
        didSet {
            linkHighlightRange = nil
            withTerminal { $0.updateFullScreen() }
            frameDriver.markDirty()
        }
    }

    /// Controls how a touch on a link activates it.
    ///
    /// A finger cannot hover, so the ``linkHighlightMode`` rules that apply to
    /// pointer clicks never accept a touch. This property sets the touch
    /// behavior. Pointer clicks (a mouse or a trackpad) do not use it.
    public var touchLinkActivation: TouchLinkActivation = .tap

    /// The color used to draw link text and its underline, or `nil` (the
    /// default) to draw each link in its cell's own foreground color.
    ///
    /// It applies to every cell drawn as a link, explicit (OSC 8) or implicit,
    /// whenever ``linkHighlightMode`` highlights it.
    public var linkColor: UIColor? {
        didSet {
            withTerminal { $0.updateFullScreen() }
            frameDriver.markDirty()
        }
    }

    /// Overrides only the underline of highlighted OSC 8 and implicit links.
    /// Text and strikethrough keep their existing colors. This takes precedence
    /// over ``linkColor`` for the underline; `nil` (the default) preserves it.
    /// Selection highlighting still takes precedence over link colors.
    public var linkUnderlineColor: UIColor? {
        didSet {
            urlAttributes.removeAll()
            withTerminal { $0.updateFullScreen() }
            frameDriver.markDirty()
        }
    }

    private var lastReportedLink: String?
    var commandActive = false
    private var activeCommandKeys: Set<UIKeyboardHIDUsage> = []
    private var shiftActive = false
    private var activeShiftKeys: Set<UIKeyboardHIDUsage> = []
    var lastPointerModifiers: UIKeyModifierFlags = []
    var isLocalPointerSelectionDrag = false
    private var pointerInteraction: UIPointerInteraction?
    private var hoverGesture: UIHoverGestureRecognizer?
    private var didFinishSetup = false
    enum UIShutdownState {
        case active
        case stopping
        case stopped
    }
    private(set) var uiShutdownState = UIShutdownState.active
    var linkHighlightRange: [Terminal.LinkMatch.RowRange]?
    private var lastPointerLocation: CGPoint?
    
    /**
     * If set, this turns Option-letter keystrokes into an escape + keystroke combination
     * which is convenient when you are an Emacs user for example.   But this means that
     * international input using the option key is not easy to enter.
     */
    public var optionAsMetaKey = true

    /// When `optionAsMetaKey` is `false`, Option goes to the OS so the keyboard
    /// layout can compose the character it puts behind the key. The layout
    /// composes nothing for the keys that carry no text: the arrows, Home, End,
    /// Page Up/Down, Insert, Delete, the function keys, the keypad, Escape,
    /// Enter, Tab and Backspace. Set this to `true` and Option stays Meta on
    /// those keys of a hardware keyboard while the layout keeps the rest.
    ///
    /// Without the kitty keyboard protocol, Option+Left and Option+Right still
    /// send the Emacs word movement (`ESC b` and `ESC f`), and Option+Enter
    /// sends `ESC CR` whatever the value of `returnByteSequence`.
    ///
    /// It has no effect while `optionAsMetaKey` is `true`, which already makes
    /// Option Meta on every key. The macOS view has the same property.
    public var optionAsMetaKeyForFunctionalKeys = false
    
    /**
     * If set to true, this will call the TerminalViewDelegate's rangeChanged method
     * when there are changes that are being performed on the UI
     */
    public var notifyUpdateChanges = false

    /// If true, the caret view will show different shapes depending on the focus
    /// otherwise, it will behave like it is focused
    public var caretViewTracksFocus: Bool {
        get {
            return caretView?.tracksFocus ?? false
        }
        set {
            caretView?.tracksFocus = newValue
#if canImport(MetalKit)
            frameDriver.markDirty()
#endif
        }
    }

    /// Keeps a blinking cursor visible while input is being sent by restarting
    /// its blink interval after every input payload. Defaults to `true`.
    public var cursorBlinkResetsOnInput = true

    var accessibility: AccessibilityService = AccessibilityService()
    var search: SearchService!
    var debug: UIView?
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
    var reverseColorsSavedLayerBackground: CGColor?

    // Guards the diagnostics counters, which the parse thread increments once
    // per batch. Deliberately not the terminal lock: see recordFedBytes.
    /// Builds styled segments for the Core Graphics draw path. The Metal
    /// renderer owns a separate instance, so the two never share a cache.
    let textBuilder = SnapshotTextBuilder()

    nonisolated let diagnosticsState = Locked(TerminalView.Diagnostics())
    /// Counts the output batches fed to the terminal. Unlike the diagnostics it is never
    /// reset, so the text input can tell whether output arrived since a backspace.
    nonisolated let outputGeneration = Locked(0)
#if canImport(MetalKit)
    var metalView: (UIView & MetalRenderTarget)?
    private var metalDrawDelegate: MetalMainActorDrawDelegate?
    /// Prepares and draws frames off the main thread. Non-nil only for the
    /// layer surface (io-gaps.md G1, WO-F4).
    ///
    /// Assigned on main, but read from the parse thread as well, so every
    /// access goes through `viewStateLock` — see `activeRenderLoop()`.
    var renderLoopStorage: RenderLoop?
    var usesMetalLayerSurfaceSetting = TerminalView.defaultUsesMetalLayerSurface
    var useMetalRenderer = false

    /// Whether the terminal view is currently using the Metal GPU renderer.
    ///
    /// Returns `true` after a successful call to ``setUseMetal(_:)`` with
    /// `true`, and `false` otherwise.
    public var isUsingMetalRenderer: Bool {
        return useMetalRenderer
    }
#endif
    var cellDimension: CellDimension
    /// The backing scale `cellDimension` was snapped to; see `computeFontDimensions`.
    var cellDimensionBackingScale: CGFloat = 1
    var caretView: CaretView?
    var _lineSpacing: CGFloat = 1.0
    var terminal: Terminal!
    private(set) var progressBarView: TerminalProgressBarView?
    private(set) var progressReportTimer: Timer?
    /// The OSC 9;4 report the application has up and has not removed, or `nil`
    /// when none is live: what a host mirroring the session should show. A
    /// delegate attached while a report is live reads it here.
    public internal(set) var currentProgressReport: Terminal.ProgressReport?
    
    /// Tracks the selection state of the terminal, and can be used to set it
    /// programmatically (see `SelectionService`).
    var selection: SelectionService!
    var attrStrBuffer: CircularList<ViewLineInfo>!
    var images:[(image: TerminalImage, col: Int, row: Int)] = []

    // Attribute dictionary, maps a console attribute (color, flags) to the corresponding dictionary
    // of attributes for an NSAttributedString
    var attributes: [Attribute: [NSAttributedString.Key:Any]] = [:]
    var urlAttributes: [Attribute: [NSAttributedString.Key:Any]] = [:]

    // Cache for the colors in the 0..255 range
    var colors: [UIColor?] = Array(repeating: nil, count: 256)
    var trueColors: [Attribute.Color:UIColor] = [:]
    var transparent = TTColor.transparent ()
    private var lastLayoutBounds: CGRect = .zero
    
    // UITextInput support starts
    public lazy var tokenizer: UITextInputTokenizer = UITextInputStringTokenizer (textInput: self) // TerminalInputTokenizer()
    
    // We use this as temporary storage for UITextInput, which we send to the terminal on demand
    var textInputStorage: String = ""
    /// True while `textInputStorage` holds placeholder spaces for text the program wrote,
    /// not typed text: see `seedTextInputPlaceholder`. The next typed text replaces it.
    var textInputStorageIsPlaceholder = false
    /// Backspaces sent since the program last wrote output, which the screen may not show
    /// yet. Any output is taken to echo them all, since a program answers in order.
    private var backspacesSinceOutput = 0
    private var outputGenerationAtLastBackspace = 0
    var pendingAutoPeriodDeleteWasSpace: Bool = false
    var koreanResyllabificationTransaction = HangulInput.ResyllabificationTransaction()

    func resetKoreanResyllabificationTransaction() {
        koreanResyllabificationTransaction.reset()
    }

    var koreanResyllabificationIsPending: Bool { koreanResyllabificationTransaction.isPending }

    private var currentOutputGeneration: Int { outputGeneration.withLock { $0 } }

    /// Backspaces sent that the screen does not show yet.
    var unechoedBackspaceCount: Int {
        currentOutputGeneration == outputGenerationAtLastBackspace ? backspacesSinceOutput : 0
    }

    /// Sends `count` backspaces and counts them as not yet echoed. The generation is read
    /// before sending: a host that echoes inside `send` moves it, and that echo must count.
    private func sendCountedBackspaces(_ count: Int, _ sendOne: () -> Void) {
        guard count > 0 else { return }
        let generation = currentOutputGeneration
        if generation != outputGenerationAtLastBackspace {
            backspacesSinceOutput = 0
            outputGenerationAtLastBackspace = generation
        }
        backspacesSinceOutput += count
        for _ in 0..<count {
            sendOne()
        }
    }

    func sendCountedBackspaceKeys(_ count: Int, applyModifiers: Bool = false) {
        sendCountedBackspaces(count) { sendBackspaceKey(applyModifiers: applyModifiers) }
    }

    /// A raw DEL, as `replace` has always sent, without the key encoding.
    func sendCountedRawBackspaces(_ count: Int) {
        sendCountedBackspaces(count) { send([0x7f]) }
    }

    // This tracks the marked text, part of the UITextInput protocol, which is used to flag temporary data entry, that might
    // be removed afterwards by the input system (input methods will insert approximiations, mark and change on demand)
    var _markedTextRange: TextRange?

    // The input delegate is part of UITextInput, and we notify it of changes.
    public weak var inputDelegate: UITextInputDelegate?

    // This tracks the selection in the textInputStorage, it is not the same as our global selection, it is temporary
    var _selectedTextRange: TextRange = TextRange(from: TextPosition(offset: 0), to: TextPosition(offset: 0))

    var _markedTextStyle: [NSAttributedString.Key: Any]?

    // Used for the keyboard long-press gesture that works as a cursor
    var lastFloatingCursorLocation: CGPoint?
    
    var fontSet: FontSet

    /// Options used to create the `Terminal` that backs this view; set by `init(frame:font:options:)`,
    /// consumed by `setupOptions` when the view creates its terminal
    var startupOptions: TerminalOptions = TerminalOptions.default
    
    /// The font to use to render the terminal, this attempts to derive the bold, italic and italic/bold variants from
    /// the original font, using the iOS UIFontDescriptor APIs.   For full control use the `setFonts(normal:bold:italic:boldItalic)`
    /// API instead
    public var font: UIFont {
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
    /// ``setFonts(normal:bold:italic:boldItalic:)``. Changing this property
    /// invalidates renderer caches and triggers a redraw without altering
    /// terminal cell metrics or grid dimensions.
    ///
    /// For per-codepoint symbol placement policies (such as Nerd Font icons),
    /// see ``glyphFallbackProvider``. For full details, see <doc:Customization>.
    public var fallbackFonts: [UIFont] = [] {
        didSet {
            applyFallbackFontsChange()
        }
    }

    private func applyFallbackFontsChange () {
        fontSet = FontSet (normal: fontSet.baseNormal,
                           bold: fontSet.baseBold,
                           italic: fontSet.baseItalic,
                           boldItalic: fontSet.baseBoldItalic,
                           fallbackFonts: fallbackFonts)
        resetCaches ()
        if terminal != nil {
            withTerminal { $0.updateFullScreen () }
        }
        invalidateTerminalContents ()
        setNeedsDisplay (bounds)
    }
    
    /// Sets the various fonts to be used by the terminal to render text, their size is ignored
    /// - Parameters:
    ///  - normal: The font used by default for most text
    ///  - bold: The font used for bold text
    ///  - italic: The font used for italic text
    ///  - boldItalic: The font used for text that is both bold and italic.
    public func setFonts (normal: UIFont, bold: UIFont, italic: UIFont, boldItalic: UIFont) {
        fontSet = FontSet (normal: normal, bold: bold, italic: italic, boldItalic: boldItalic, fallbackFonts: fallbackFonts)
        resetFont ()
        selectNone ()
    }
    
    public init(frame: CGRect, font: UIFont?) {
        self.fontSet = FontSet (font: font ?? FontSet.defaultFont)
        cellDimension = CellDimension(width: 1, height: 1)
        super.init (frame: frame)
        completeInit()
    }

    /// Creates a terminal view with explicit startup options; the `cols` and `rows` in the options
    /// are used as-is for a zero-sized frame, and are otherwise recomputed from the frame size
    public init(frame: CGRect, font: UIFont? = nil, options: TerminalOptions) {
        self.startupOptions = options
        self.fontSet = FontSet (font: font ?? FontSet.defaultFont)
        cellDimension = CellDimension(width: 1, height: 1)
        super.init (frame: frame)
        completeInit()
    }


    public override init (frame: CGRect)
    {
        self.fontSet = FontSet (font: FontSet.defaultFont)
        cellDimension = CellDimension(width: 1, height: 1)
        super.init (frame: frame)
        completeInit()
    }
    
    public required init? (coder: NSCoder)
    {
        self.fontSet = FontSet (font: FontSet.defaultFont)
        cellDimension = CellDimension(width: 1, height: 1)
        super.init (coder: coder)
        _nativeFg = UIColor.label
        _nativeBg = UIColor.systemBackground
        setup()
    }

    // Shared tail of the frame-based designated initializers
    private func completeInit()
    {
        _nativeFg = UIColor.label
        _nativeBg = UIColor.systemBackground
        isAccessibilityElement = true
        accessibilityTraits.formUnion([.staticText, .causesPageTurn])
        accessibilityTextualContext = .sourceCode
        setup()
    }
          
    func setup()
    {
        showsHorizontalScrollIndicator = true
        indicatorStyle = .white
        
        setupKeyboardButtonColors()
        setupFrameDriver()
        frameDriver.setWindowAttachedOnMain(window != nil)
        eventQueue.configure(
            onDrain: { [weak self] event in
                self?.applyTerminalEvent(event)
            },
            canDeliverInline: { [weak self] in
                guard let self, let terminal = self.terminal else { return false }
                return !terminal.terminalLock.isLockedByCurrentThread
            })
        setupOptions ()
        configureInputSender()
        configureFeedSender()
        setupProgressBar()
        setupGestures ()
        setupLinkReportingInteractions()
        setupAccessoryView ()
        setupTextBlinking()
        didFinishSetup = true
    }

    open override func didMoveToWindow() {
        super.didMoveToWindow()
        guard uiShutdownState == .active else { return }
#if canImport(MetalKit)
        // Nothing can see a frame drawn while the view is out of a window, and
        // the render loop is the one path that does not wait for the frame
        // driver, so it stops with the window and starts again with the next.
        // The loop starts before the view is reported attached: it starts
        // paused, and the attach resumes it, so the work queued while detached
        // is drawn on the render thread rather than on main.
        if window != nil, useMetalRenderer {
            refreshCachedViewState()
            startRenderLoopIfNeeded()
        }
#endif
        frameDriver.setWindowAttachedOnMain(window != nil)
        refreshCachedViewState()
        frameDriver.markDirty()
        updateTextBlinkLifecycle()
#if canImport(MetalKit)
        if window == nil {
            stopRenderLoop()
        }
#endif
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

    func updateMetalRenderer(enabled: Bool) throws {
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
            // Below every other subview: the caret is out of the hierarchy
            // while the cursor is hidden, so placing the surface relative to
            // it can put the surface over the progress bar.
            insertSubview(surface, at: 0)
            if let caretView = caretView {
                caretView.disableAnimations()
                caretView.isHidden = true
            }
            metalView = surface
            startRenderLoopIfNeeded()
            setNeedsDisplay(bounds)
            surface.requestDisplay()
        } else {
            precondition(terminal == nil || !terminal.terminalLock.isLockedByCurrentThread,
                         "Metal teardown cannot wait while the terminal lock is held")
            stopRenderLoop()
            guard renderOwner.removeMetalRenderer() else {
                if window != nil {
                    startRenderLoopIfNeeded()
                }
                throw MetalError.rendererBusy
            }
            detachMetalRendererUI()
        }
    }

    /// Builds the Metal surface that ``usesMetalLayerSurface`` selects.
    private func makeMetalView(frame: CGRect, device: MTLDevice) -> (UIView & MetalRenderTarget) {
        if usesMetalLayerSurfaceSetting {
            let layerView = TerminalMetalLayerView(frame: frame)
            layerView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            layerView.isUserInteractionEnabled = false
            layerView.renderDevice = device
            // The renderer lays cells out at the view's scale and sizes its
            // viewport from the drawable, so the two must agree.
            layerView.hostContentsScale = backingScaleFactor()
            // Composite through the layer when the background is translucent.
            // The layer view tags itself sRGB, as the MTKView path does below.
            layerView.metalLayer.isOpaque = backgroundOpacity >= 1.0
            return layerView
        }
        let mtkView = MTKView(frame: frame, device: device)
        mtkView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        mtkView.isPaused = true
        mtkView.enableSetNeedsDisplay = true
        mtkView.framebufferOnly = true
        mtkView.colorPixelFormat = .bgra8Unorm
        mtkView.isUserInteractionEnabled = false
        // Tag the metal layer with sRGB so the compositor color-manages our
        // pixels the same way as a regular UIView's layer. Without this,
        // CAMetalLayer is untagged and raw bytes are treated as
        // already-in-display-gamut, oversaturating colors on wide-gamut
        // displays.
        if let metalLayer = mtkView.layer as? CAMetalLayer {
            metalLayer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
            // Composite through the layer when the background is translucent
            metalLayer.isOpaque = backgroundOpacity >= 1.0
        }
        return mtkView
    }

    /// Detaches the Metal surface after the render owner has released it.
    private func detachMetalRendererUI() {
        unbindSurface(metalView)
        metalView?.removeFromSuperview()
        metalView = nil
        metalDrawDelegate = nil
        if let caretView = caretView {
            caretView.isHidden = false
            caretView.updateCursorStyle()
        }
        setNeedsDisplay(bounds)
    }
#endif

    private func setupProgressBar() {
        let bar = TerminalProgressBarView(frame: .zero)
        bar.isHidden = true
        addSubview(bar)
        if #available(iOS 11.0, visionOS 1.0, *) {
            bar.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                bar.topAnchor.constraint(equalTo: frameLayoutGuide.topAnchor),
                bar.leadingAnchor.constraint(equalTo: frameLayoutGuide.leadingAnchor),
                bar.trailingAnchor.constraint(equalTo: frameLayoutGuide.trailingAnchor),
                bar.heightAnchor.constraint(equalToConstant: TerminalProgressBarView.preferredHeight)
            ])
        } else {
            bar.autoresizingMask = [.flexibleWidth, .flexibleBottomMargin]
            bar.frame = CGRect(x: 0, y: 0, width: bounds.width, height: TerminalProgressBarView.preferredHeight)
        }
        progressBarView = bar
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
            guard currentProgressReport != nil else { return }
            resetProgressReportTimer()
        }
    }

    func resetProgressReportTimer() {
        cancelProgressReportTimer()
        guard let progressReportTimeout else { return }
        progressReportTimer = Timer.scheduledTimer(withTimeInterval: progressReportTimeout, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.endProgressReport()
            }
        }
    }

    func cancelProgressReportTimer() {
        progressReportTimer?.invalidate()
        progressReportTimer = nil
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
        stopTextBlinking()
        let owesProgressRemoval = shutdownProgressReport()
        renderOwner.invalidateSynchronizedOutputWatchdog()
        uiShutdownState = .stopped
        if owesProgressRemoval { reportClosedProgressRemoval() }
        return true
    }
    
    @objc open override func paste (_ sender: Any?) {
        disableSelectionPanGesture()
        if !sendKittyPasteEvent(location: .standard), let text = UIPasteboard.general.string {
            pasteText(text)
        }
        frameDriver.markDirty()
    }

    @objc open override func copy(_ sender: Any?) {
        writeSelectionToPasteboard(withTerminal { _ in
            let text = selection.getSelectedText()
            selection.selectNone()
            return text
        })
        disableSelectionPanGesture()
    }
        
    @objc open override func selectAll(_ sender: Any?) {
        userSelectionGesture {
            withTerminal { _ in selection.selectAll() }
        }
        enableSelectionPanGesture()
    }
    
    /// Invoked when the user has long-pressed and then clicked "Select"
    @objc public override func select (_ sender: Any?)  {
        if let loc = lastLongSelect {
            userSelectionGesture {
                withTerminal { terminal in
                    selection.selectWordOrExpression(at: Position (col: loc.col, row: loc.row), in: terminal.displayBuffer)
                    selection.selectionMode = .character
                }
            }
            enableSelectionPanGesture()
            DispatchQueue.main.async {
                self.showContextMenu(forRegion:  self.makeContextMenuRegionForSelection(), pos: loc)
            }
            
        }
        lastLongSelect = nil
    }
    
    @objc func resetCmd(_ sender: Any?) {
        withTerminal { terminal in
            terminal.cmdReset()
            selection.selectNone()
        }
        disableSelectionPanGesture()
        frameDriver.markDirty()
    }

    @objc
    public override func canPerformAction(
        _ action: Selector,
        withSender sender: Any?
    ) -> Bool {
        switch action {
        case #selector(copy(_:)):
            return withTerminal { _ in selection.active }
        case #selector(paste(_:)):
            return true
        case #selector(select(_:)):
            return withTerminal { _ in !selection.active }
        case #selector(selectAll(_:)):
            return true
        case #selector(resetCmd(_:)):
            return true
        default:
            //print ("canPerformAction invoked for \(action)")
            return false
        }
    }
    
    /// Shows the context menu for the terminal, the arguments play a key role:
    /// - Parameters:
    ///  - region: This is the location that we want to avoid having the menu being shown
    ///  - pos: the location where this was triggered in the buffer, it used at a later point
    ///  to auto-select a word
    func showContextMenu (forRegion: CGRect, pos: Position) {
        let items: [UIMenuItem] = []
        
        lastLongSelect = pos
        lastLongSelectRegion = forRegion

        //GAR: Declutter context menu
        //items.append (UIMenuItem(title: "Reset", action: #selector(resetCmd)))
        
        // Configure the shared menu controller
        let menuController = UIMenuController.shared
        menuController.menuItems = items
        
        // Set the location of the menu in the view.
        //let menuLocation = CGRect (origin: at, size: CGSize (width: cellDimension.width, height: cellDimension.height))
        menuController.showMenu(from: self, rect: forRegion)
    }
    
    // This is a position relative to the buffer
    var lastLongSelect: Position?
    var lastLongSelectRegion = CGRect.zero
    
    /// Creates a region suitable to be passed to the showContextMenu that wants a
    /// region for the menu to avoid.
    func makeContextMenuRegionForTap (point: CGPoint) -> CGRect {
        CGRect (origin: point, size: CGSize (width: cellDimension.width, height: cellDimension.height))
    }
                    
    func makeContextMenuRegionForSelection () -> CGRect {
        withTerminal { _ in
            let width = selection.isMultiLine ? frame.width : CGFloat(selection.end.col-selection.start.col)*cellDimension.width

            return CGRect (x: CGFloat (selection.start.col)*cellDimension.width,
                           y: CGFloat (selection.start.row)*cellDimension.height,
                           width: width,
                           height: CGFloat (selection.end.row-selection.start.row+1)*cellDimension.height)
        }
    }
    
    @objc func longPress (_ gestureRecognizer: UILongPressGestureRecognizer)
    {
         if gestureRecognizer.state == .began {
             let _ = self.becomeFirstResponder()
             let tapLocation = gestureRecognizer.location(in: gestureRecognizer.view)
             let tapRegion = makeContextMenuRegionForTap (point: tapLocation)
             
             showContextMenu (forRegion: tapRegion,
                              pos: calculateTapHit (gesture: gestureRecognizer).grid)
          }
    }
    
    /// This controls whether the backspace should send ^? or ^H, the default is ^?
    /// The backspace key also sends ^H while the application sets DECBKM (`CSI ? 67 h`).
    public var backspaceSendsControlH: Bool = false

    /// If this variable is set, this simulates the control key being pressed, it auto resets after we send data
    public var controlModifier: Bool = false {
        didSet {
            if oldValue && !controlModifier {
                NotificationCenter.default.post(name: .terminalViewControlModifierReset, object: self)
            }
        }
    }

    /// If this variable is set, this simulates the meta key being pressed, sending an esc before the text
    public var metaModifier: Bool = false {
        didSet {
            if oldValue && !metaModifier {
                NotificationCenter.default.post(name: .terminalViewMetaModifierReset, object: self)
            }
        }
    }

    /// Returns a buffer-relative position, instead of a screen position.
    /// - Parameters:
    ///   - gesture: the location of where the event took place
    /// - Returns: both the position where the event took place (either in screen resolution, or buffer relative) and the pixel position to construct the menu location
    func calculateTapHit (gesture: UIGestureRecognizer) -> (grid: Position, pixels: Position)
    {
        return calculateTapHit(point: gesture.location(in: self))
    }

    /// Returns a buffer-relative position, instead of a screen position.
    /// - Parameter point: location of where the event took place in view coordinates
    /// - Returns: both the position where the event took place (either in screen resolution, or buffer relative) and the pixel position to construct the menu location
    func calculateTapHit (point: CGPoint) -> (grid: Position, pixels: Position)
    {
        withTerminal { _ in
            calculateTapHitLocked(point: point)
        }
    }

    func calculateTapHitLocked (point: CGPoint) -> (grid: Position, pixels: Position)
    {
        terminal.terminalLock.preconditionLocked()
        func toInt (_ p: CGPoint) -> Position {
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
                    pointOffset: p.y - bounds.minY,
                    scale: scale,
                    pixelCount: height))
        }

        let displayBuffer = terminal.displayBuffer
        let maxRow = max(0, displayBuffer.lines.count - 1)
        let row = terminalCellIndex(
            offset: point.y,
            cellSize: cellDimension.height,
            minIndex: -1,
            maxIndex: maxRow)
        if row < 0 {
            return (Position(col: 0, row: 0), toInt (point))
        }
        var logicalColumn = terminalCellIndex(
            offset: point.x,
            cellSize: cellDimension.width,
            minIndex: 0,
            maxIndex: max(0, terminal.cols - 1))
        if row < displayBuffer.lines.count,
           let bidiLayout = TerminalBidi.layout(row: row, buffer: displayBuffer,
                                                cols: terminal.cols, terminal: terminal,
                                                font: fontSet.normal,
                                                hostPolicy: bidiHostPolicy),
           logicalColumn < bidiLayout.visualToLogicalCol.count {
            logicalColumn = bidiLayout.visualToLogicalCol[logicalColumn]
        }
        return (Position(col: logicalColumn, row: row), toInt(point))
    }

    func encodeFlags (release: Bool) -> Int
    {
        let encodedFlags = withTerminal { terminal in
            terminal.encodeButton(
                button: 0,
                release: release,
                shift: false,
                meta: false,
                control: terminalAccessory?.controlModifier ?? controlModifier)
        }
        terminalAccessory?.controlModifier = false
        controlModifier = false
        return encodedFlags
    }
    
    func sharedMouseEvent (gestureRecognizer: UIGestureRecognizer, release: Bool)
    {
        sharedMouseEvent(at: gestureRecognizer.location(in: self), release: release)
    }

    func sharedMouseEvent(at point: CGPoint, release: Bool)
    {
        withTerminal { terminal in
            let hit = calculateTapHitLocked(point: point)
            if let grid = hit.grid.toScreenCoordinate(from: terminal.displayBuffer) {
                let buttonFlags = terminal.encodeButton(
                    button: 0,
                    release: release,
                    shift: false,
                    meta: false,
                    control: terminalAccessory?.controlModifier ?? controlModifier)
                terminal.sendEvent(buttonFlags: buttonFlags, x: grid.col, y: grid.row, pixelX: hit.pixels.col, pixelY: hit.pixels.row)
            }
        }
        terminalAccessory?.controlModifier = false
        controlModifier = false
    }

    /// Reports a complete primary-button click at a point and returns whether the running
    /// application requested it.
    @discardableResult
    public func forwardTap(at point: CGPoint) -> Bool {
        let routing = withTerminal { terminal in
            (press: allowMouseReporting && terminal.mouseMode.sendButtonPress(),
             release: terminal.mouseMode.sendButtonRelease())
        }
        guard routing.press else { return false }
        sharedMouseEvent(at: point, release: false)
        if routing.release {
            sharedMouseEvent(at: point, release: true)
        }
        frameDriver.markDirty()
        return true
    }
    
    // Returns offsets for the first and last visible terminal buffer lines.
    func getVisibleLineRange () -> ClosedRange<Int> {
        let topVisibleLine = contentOffset.y/cellDimension.height
        let bottomVisibleLine = (topVisibleLine+frame.height/cellDimension.height)-1

        return Int(topVisibleLine)...Int(bottomVisibleLine)
    }
    
    public func repositionVisibleFrame () {
        let topVisibleLine = contentOffset.y/cellDimension.height
        let bottomVisibleLine = (topVisibleLine+frame.height/cellDimension.height)-1
        let lines = withTerminal { $0.displayBuffer.lines.count }
        contentOffset.y = max(0, CGFloat(lines) - bottomVisibleLine) * cellDimension.height
    }
    
    /// Returns true when the user is holding Shift on an attached hardware keyboard
    /// and the running application has not opted in to capturing shift via XTSHIFTESCAPE.
    /// In that case the gesture should fall through to local selection handling instead
    /// of being forwarded to the application as a mouse event.
    private func shiftBypassesMouseReportingLocked(for gestureRecognizer: UIGestureRecognizer) -> Bool {
        terminal.terminalLock.preconditionLocked()
        return gestureRecognizer.modifierFlags.contains(.shift) && !terminal.mouseShiftCapture
    }

    private func semanticPromptModifiers(for gestureRecognizer: UIGestureRecognizer) -> SemanticPromptClickModifiers {
        var result: SemanticPromptClickModifiers = []
        let flags = gestureRecognizer.modifierFlags
        if flags.contains(.shift) { result.insert(.shift) }
        if flags.contains(.control) { result.insert(.control) }
        if flags.contains(.alternate) { result.insert(.option) }
        if flags.contains(.command) { result.insert(.command) }
        return result
    }

    private func tapAction(tapCount: Int,
                           gestureRecognizer: UIGestureRecognizer) -> TerminalTapAction {
        withTerminal { terminal in
            let mouseReportingActive = allowMouseReporting &&
                !shiftBypassesMouseReportingLocked(for: gestureRecognizer) &&
                terminal.mouseMode.sendButtonPress()
            return TerminalTapPolicy.action(tapCount: tapCount,
                                            hasActiveSelection: selection.active,
                                            mouseReportingActive: mouseReportingActive)
        }
    }

    /// Whether a single tap can skip waiting for the double tap to fail: the view is
    /// not first responder, no application tracks the mouse and the tap does not
    /// activate a link, so `singleTap(_:)` would only make the view first responder.
    func singleTapSkipsDoubleTapWait(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        // Same test as doubleTap(_:): while a tracking application is active, an unfocused
        // double tap must reach doubleTap(_:) still unfocused so that it only focuses,
        // even when shift or a selection keeps the single tap from forwarding a click.
        guard !isFirstResponder,
              !(allowMouseReporting && withTerminal({ $0.mouseMode.sendButtonPress() })) else {
            return false
        }
        let touchType = (gestureRecognizer as? TerminalTapGestureRecognizer)?.touchType
        return linkRequestForTap(at: gestureRecognizer.location(in: self), touchType: touchType) == nil
    }

    /// Returns the link at a point in the view's coordinates, or nil when the
    /// point is not on a link.
    ///
    /// The lookup finds OSC 8 links and links that SwiftTerm detects in the
    /// text. It ignores ``linkHighlightMode``, the hover state and the modifier
    /// keys. Use it with ``touchLinkActivation`` set to `.none` to show your
    /// own menu or to use your own gesture for links.
    public func linkRequest(at point: CGPoint) -> TerminalLinkRequest?
    {
        let hit = calculateTapHit(point: point).grid
        return withTerminal { _ in linkAtPositionLocked(hit) }.map {
            TerminalLinkRequest(link: $0.link, params: $0.params, isExplicit: $0.isExplicit)
        }
    }

    /// The link that a single tap activates, or nil.
    func linkRequestForTap(at point: CGPoint, touchType: UITouch.TouchType?) -> TerminalLinkRequest?
    {
        let hit = calculateTapHit(point: point).grid
        if let result = linkForClick(at: hit, hasCommandModifier: commandActive) {
            return TerminalLinkRequest(link: result.link, params: result.params, isExplicit: result.isExplicit)
        }
        guard TerminalTapPolicy.touchActivatesLink(
            tapActivates: touchLinkActivation == .tap, isPointer: touchType == .indirectPointer) else {
            return nil
        }
        return linkRequest(at: point)
    }

    @objc func singleTap (_ gestureRecognizer: UITapGestureRecognizer)
    {
        guard gestureRecognizer.view != nil,
              gestureRecognizer.state == .ended else { return }

        let tapHit = calculateTapHit(gesture: gestureRecognizer).grid
        let touchType = (gestureRecognizer as? TerminalTapGestureRecognizer)?.touchType
        if let request = linkRequestForTap(at: gestureRecognizer.location(in: self), touchType: touchType) {
            terminalDelegate?.requestOpenLink(source: self, request: request)
            return
        }

        // A tracking application owns the click even while the software keyboard is dismissed.
        // Spending the first tap only on focus makes TUI controls unreachable from a phone.
        if !isFirstResponder,
           tapAction(tapCount: 1, gestureRecognizer: gestureRecognizer) == .forwardClick {
            _ = forwardTap(at: gestureRecognizer.location(in: self))
            return
        }

        guard isFirstResponder else {
            let point = gestureRecognizer.location(in: self)
            let timestamp = (gestureRecognizer as? TerminalTapGestureRecognizer)?.firstTouchTimestamp
            focusTap = withTerminal { terminal in
                guard let timestamp, !(allowMouseReporting && terminal.mouseMode.sendButtonPress()) else { return nil }
                // The host can scroll the buffer as soon as the keyboard starts to show.
                let position = calculateTapHitLocked(point: point).grid
                let buffer = terminal.displayBuffer
                guard position.row < buffer.lines.count else { return nil }
                let line = buffer.lines[position.row]
                return FocusTap(timestamp: timestamp, position: position, columns: buffer.cols,
                                line: line, recycleGeneration: line.recycleGeneration)
            }
            if !becomeFirstResponder() { focusTap = nil }
            return
        }

        let action = tapAction(tapCount: 1, gestureRecognizer: gestureRecognizer)
        if action == .forwardClick {
            sharedMouseEvent(gestureRecognizer: gestureRecognizer, release: false)

            if withTerminal({ $0.mouseMode.sendButtonRelease() }) {
                sharedMouseEvent(gestureRecognizer: gestureRecognizer, release: true)
            }
        } else if action == .dismissSelection {
            withTerminal { _ in selection.selectNone() }
            disableSelectionPanGesture()
            frameDriver.markDirty()
        } else {
            let state = withTerminal { terminal -> (hadSelection: Bool, snapshot: SemanticPromptPointerSnapshot, cursor: Position) in
                let snapshot = SemanticPromptPointerSnapshot(
                    selectionWasActive: selection.active,
                    didDrag: false,
                    clickCount: 1,
                    pressWasSemanticEligible: true,
                    selectionIsActiveAtRelease: false)
                let hadSelection = selection.active
                if selection.active {
                    selection.selectNone()
                }
                let buffer = terminal.displayBuffer
                return (hadSelection, snapshot, Position(col: buffer.x, row: buffer.y + buffer.yBase))
            }
            if state.hadSelection { disableSelectionPanGesture() }
            if UIMenuController.shared.isMenuVisible {
                UIMenuController.shared.hideMenu()
            } else {
                let location = gestureRecognizer.location(in: gestureRecognizer.view)
                let tapLoc = calculateTapHit(gesture: gestureRecognizer).grid
                let nearCursor = abs(tapLoc.col - state.cursor.col) < 4 &&
                    abs(tapLoc.row - state.cursor.row) < 2
                if TerminalTapPolicy.showsContextMenu(
                    nearCursor: nearCursor, clearedSelection: state.hadSelection) {
                    showContextMenu (forRegion: makeContextMenuRegionForTap (point: location), pos: tapLoc)
                } else if !nearCursor {
                    _ = withTerminal { terminal in
                        terminal.handleSemanticPromptClick(
                            at: tapHit,
                            modifiers: semanticPromptModifiers(for: gestureRecognizer),
                            snapshot: state.snapshot)
                    }
                }
            }
        }
        frameDriver.markDirty()
    }
    
    /// Uses the original buffer position only for the sequence that began by focusing.
    private func selectionTapHit(_ gestureRecognizer: UITapGestureRecognizer) -> Position {
        defer { focusTap = nil }
        let point = gestureRecognizer.location(in: self)
        let timestamp = (gestureRecognizer as? TerminalTapGestureRecognizer)?.firstTouchTimestamp
        return withTerminal { terminal in
            let buffer = terminal.displayBuffer
            if let focusTap, timestamp == focusTap.timestamp, let line = focusTap.line,
               line.recycleGeneration == focusTap.recycleGeneration, buffer.cols == focusTap.columns {
                let original = focusTap.position
                if original.row < buffer.lines.count, buffer.lines[original.row] === line {
                    return original
                }
                // A full scrollback can trim old rows during a height-only resize.
                if let row = buffer.absoluteRow(of: line) {
                    return Position(col: original.col, row: row)
                }
            }
            return calculateTapHitLocked(point: point).grid
        }
    }

    @objc func doubleTap (_ gestureRecognizer: UITapGestureRecognizer)
    {
        guard gestureRecognizer.view != nil else { return }

        if gestureRecognizer.state != .ended {
            return
        }

        // A single tap belongs to an unfocused tracking application. Reserve a deliberate double
        // tap as the way to bring the software keyboard back.
        if !isFirstResponder,
           allowMouseReporting,
           withTerminal({ $0.mouseMode.sendButtonPress() }) {
            _ = becomeFirstResponder()
            return
        }

        if tapAction(tapCount: 2, gestureRecognizer: gestureRecognizer) == .selectWord {
            let hit = selectionTapHit(gestureRecognizer)
            userSelectionGesture {
                withTerminal { terminal in
                    selection.selectWordOrExpression(at: hit, in: terminal.displayBuffer)
                    selection.selectionMode = .character
                }
            }
            enableSelectionPanGesture()
            showContextMenu (forRegion: makeContextMenuRegionForSelection(), pos: hit)
            frameDriver.markDirty()
        }
    }

    @objc func tripleTap (_ gestureRecognizer: UITapGestureRecognizer)
    {
        guard gestureRecognizer.view != nil else { return }

        if gestureRecognizer.state != .ended {
            return
        }

        if tapAction(tapCount: 3, gestureRecognizer: gestureRecognizer) == .selectLine {
            let hit = selectionTapHit(gestureRecognizer)
            userSelectionGesture {
                withTerminal { _ in selection.select(row: hit.row) }
            }
            enableSelectionPanGesture()
            showContextMenu (forRegion: makeContextMenuRegionForSelection(), pos: hit)
            frameDriver.markDirty()
        }
    }
    
    var directionView: UIView?
    var directionCount: Int = 0
    var lastCursorImage: String? = nil
    func createDirectionView () -> UIView {
        let timeout = 0.5
        if directionView == nil {
            let w = 80
            let h = 80
            let f = frame
            directionView = UIView (
                frame: CGRect (x: (Int (f.width)-w)/2,
                               y: (Int(f.height)-w)/2,
                               width: w,
                               height: h))
            addSubview(directionView!)
        }
        let dv = directionView!
        dv.backgroundColor = UIColor.gray
        dv.alpha = 0.5
        
        directionCount += 1
        DispatchQueue.main.asyncAfter (deadline: .now() + timeout) {
            self.directionCount -= 1
            if self.directionCount == 0 {
                if let dv = self.directionView {
                    self.directionView = nil
                    UIView.animate(withDuration: 0.3, animations: {
                        dv.alpha = 0
                    }, completion: { x in
                        dv.removeFromSuperview()
                    })
                }
            }
        }
        return dv
    }
    
    func sendKey (deltaCol: Int, deltaRow: Int) {
        if deltaCol == 0 && deltaRow == 0 { return }
        let host = createDirectionView()
        var imgName: String? = nil
        if deltaRow > 0 {
            imgName = "arrow.up.square.fill"
            sendKeyUp()
        } else if deltaRow < 0 {
            imgName = "arrow.down.square.fill"
            sendKeyDown()
        }
        if deltaCol > 0 {
            imgName = "arrow.left.square.fill"
            sendKeyLeft()
        } else if deltaCol < 0 {
            imgName = "arrow.right.square.fill"
            sendKeyRight()
        }
        if imgName == nil {
            print ("What?")
        }
        guard let name = imgName else { return }

        if lastCursorImage == name { return }
        guard let img = UIImage(systemName: name) else { return }
        lastCursorImage = name
        if let child = host.subviews.first {
            child.removeFromSuperview()
        }

        let imgView = UIImageView (image: img)
        host.addSubview (imgView)
        imgView.translatesAutoresizingMaskIntoConstraints = false
        imgView.center = host.center
        imgView.topAnchor.constraint(equalTo: host.topAnchor, constant: 0).isActive = true
        imgView.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 0).isActive = true
        imgView.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: 0).isActive = true
        imgView.bottomAnchor.constraint(equalTo: host.bottomAnchor, constant: 0).isActive = true
        imgView.tintColor = .white
    }
    
    private var wheelDragAccumulator = WheelDistanceAccumulator<ProgramScrollRoute>()
    private var wheelReportBudget = WheelReportBudget()

    /// A one-finger drag is this device's wheel for a mouse-tracking application. In an
    /// alternate buffer that does not track the mouse, Alternate Scroll Mode turns the same drag
    /// into cursor keys. Two fingers remain available for local scrollback.
    @objc func panMouseHandler (_ gestureRecognizer: UIPanGestureRecognizer) {
        guard gestureRecognizer.view != nil, allowMouseReporting else { return }
        switch gestureRecognizer.state {
        case .began:
            wheelDragAccumulator.reset()
        case .changed:
            let travelled = gestureRecognizer.translation(in: self).y
            gestureRecognizer.setTranslation(.zero, in: self)
            forwardWheelDrag(distance: travelled, gestureRecognizer: gestureRecognizer)
        case .ended, .cancelled, .failed:
            wheelDragAccumulator.reset()
        default:
            break
        }
    }

    /// Reports whole-cell drag distance as bounded wheel presses, or as cursor keys when an
    /// alternate-screen application relies on Alternate Scroll Mode instead of mouse tracking.
    func forwardWheelDrag(
        distance: CGFloat,
        gestureRecognizer: UIGestureRecognizer
    ) {
        forwardWheel(distance: distance,
                     point: gestureRecognizer.location(in: self),
                     modifiers: gestureRecognizer.modifierFlags,
                     accumulator: &wheelDragAccumulator)
    }

    /// Pointer travel is separate from finger travel. Positive pan translation moves up.
    func forwardPointerScroll(distance: CGFloat, gestureRecognizer: UIGestureRecognizer) {
        forwardWheel(distance: distance,
                     point: gestureRecognizer.location(in: self),
                     modifiers: gestureRecognizer.modifierFlags,
                     accumulator: &pointerScrollAccumulator,
                     isPrecise: (gestureRecognizer as? UIPanGestureRecognizer)?
                        .allowedScrollTypesMask != .discrete)
    }

    private func forwardWheel(
        distance: CGFloat,
        point: CGPoint,
        modifiers: UIKeyModifierFlags,
        accumulator: inout WheelDistanceAccumulator<ProgramScrollRoute>,
        isPrecise: Bool = true
    ) {
        let cellHeight = cellDimension.height
        guard cellHeight > 0 else { return }

        // Keep routing, coordinate conversion, and reports in one terminal operation.
        let cursorLines = withTerminal { terminal -> Int in
            let route = ProgramScrollRouting.route(
                allowMouseReporting: allowMouseReporting,
                shiftBypassesMouseReporting:
                    modifiers.contains(.shift) && !terminal.mouseShiftCapture,
                mouseTracking: terminal.mouseMode != .off,
                alternateBuffer: terminal.isDisplayBufferAlternate,
                alternateScrollMode: terminal.alternateScrollMode)
            guard route != .none else {
                accumulator.reset()
                return 0
            }

            let lines: Int
            if isPrecise {
                lines = accumulator.takeWholeLines(
                    distance: distance, cellHeight: cellHeight, route: route)
            } else {
                accumulator.reset()
                lines = distance == 0 ? 0 : (distance > 0 ? 1 : -1)
            }
            guard lines != 0 else { return 0 }

            switch route {
            case .mouse:
                guard bounds.contains(point) else { return 0 }
                let hit = calculateTapHitLocked(point: point)
                guard let grid = hit.grid.toScreenCoordinate(from: terminal.displayBuffer),
                      grid.row < terminal.rows else {
                    return 0
                }
                let reports = wheelReportBudget.grant(
                    WheelReportBudget.requestedReports(lineCount: lines, isPrecise: isPrecise))
                let flags = terminal.encodeButton(
                    button: lines > 0 ? 4 : 5,
                    release: false,
                    shift: modifiers.contains(.shift),
                    meta: modifiers.contains(.alternate),
                    control: modifiers.contains(.control) ||
                        (terminalAccessory?.controlModifier ?? controlModifier))
                for _ in 0..<reports {
                    terminal.sendEvent(
                        buttonFlags: flags,
                        x: grid.col,
                        y: grid.row,
                        pixelX: hit.pixels.col,
                        pixelY: hit.pixels.row)
                }
                return 0
            case .cursorKeys:
                let keys = wheelReportBudget.grant(
                    WheelReportBudget.requestedKeys(lineCount: lines))
                return lines > 0 ? keys : -keys
            case .none:
                return 0
            }
        }
        // The key helpers acquire the terminal lock themselves.
        for _ in 0..<abs(cursorLines) {
            if cursorLines > 0 {
                sendKeyUp()
            } else {
                sendKeyDown()
            }
        }
    }

    @objc func handlePointerScroll(_ gestureRecognizer: UIPanGestureRecognizer) {
        switch gestureRecognizer.state {
        case .began:
            pointerScrollAccumulator.reset()
            fallthrough
        case .changed:
            let distance = gestureRecognizer.translation(in: self).y
            gestureRecognizer.setTranslation(.zero, in: self)
            forwardPointerScroll(distance: distance, gestureRecognizer: gestureRecognizer)
        case .ended, .cancelled, .failed:
            pointerScrollAccumulator.reset()
        default:
            break
        }
    }

    func shouldCapturePointerScroll(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard terminal != nil else { return false }
        return withTerminal { terminal in
            !shiftBypassesMouseReportingLocked(for: gestureRecognizer) &&
                ProgramScrollRouting.capturesGesture(
                    allowMouseReporting: allowMouseReporting,
                    mouseTracking: terminal.mouseMode != .off,
                    alternateBuffer: terminal.isDisplayBufferAlternate)
        }
    }
   
    @MainActor
    func startSelectionTimer (_ callback: @MainActor @escaping ()->()) {
        panTask = Task {
            while !Task.isCancelled {
                callback ()
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }
    }
    
    func stopSelectionTimer () {
        panTask?.cancel()
        panTask = nil
    }
    
    // The start of the pan operation, for the case where we are not sending the input to the client
    var panStart: Position?
    var panTask: Task<(),Never>?
    
    // Whether the pan in progress picked up one of the selection handles.
    var panDragsSelectionHandle = false
    // How far the finger went down from the point the picked up handle
    // stands for. The handle follows the finger less this offset.
    var panSelectionHandleOffset = CGPoint.zero
    // The selection end that the picked up handle stood for.
    var panSelectionHandleOrigin = Position (col: 0, row: 0)

    func selectionHandleDragHit (_ gestureRecognizer: UIPanGestureRecognizer) -> Position {
        let location = gestureRecognizer.location (in: self)
        let point = CGPoint (x: location.x - panSelectionHandleOffset.x,
                             y: location.y - panSelectionHandleOffset.y)
        return withTerminal { terminal in
            // While the drag is in the handle's own cell, the end does not
            // move. The tap hit can differ from the end there: it stops at the
            // last column, but an end can be one past it, and it maps the
            // column through the bidi layout, but the handle is drawn without it.
            let origin = panSelectionHandleOrigin
            let col = terminalCellIndex (offset: point.x, cellSize: cellDimension.width,
                                         minIndex: 0, maxIndex: terminal.cols)
            let row = terminalCellIndex (offset: point.y, cellSize: cellDimension.height,
                                         minIndex: -1,
                                         maxIndex: max (0, terminal.displayBuffer.lines.count - 1))
            if col == origin.col && row == origin.row {
                return origin
            }
            if row >= 0 && col == terminal.cols {
                let candidate = Position (col: terminal.cols, row: row)
                if let pivot = selection.pivot, Position.compare (candidate, pivot) == .after {
                    let displayBuffer = terminal.displayBuffer
                    let hasBidi = row < displayBuffer.lines.count &&
                        TerminalBidi.layout(row: row, buffer: displayBuffer,
                                            cols: terminal.cols, terminal: terminal,
                                            font: fontSet.normal,
                                            hostPolicy: bidiHostPolicy) != nil
                    if !hasBidi {
                        return candidate
                    }
                }
            }
            return calculateTapHitLocked (point: point).grid
        }
    }

    @objc func panSelectionHandler (_ gestureRecognizer: UIPanGestureRecognizer) {
        switch gestureRecognizer.state {
        case .began:
            // The pan is recognized after the finger has already moved, and
            // UIKit removes its recognition hysteresis from `translation(in:)`.
            // Use the touch-down location recorded in `touchesBegan` so the
            // handle stays under the finger.
            let touchDown = (gestureRecognizer as? TerminalSelectionPanGestureRecognizer)?.touchDownLocation
                ?? gestureRecognizer.location (in: self)
            let cellSize = CGSize (width: cellDimension.width, height: cellDimension.height)
            let (selectionWasActive, pickedHandle) = withTerminal { _ -> (Bool, Bool) in
                guard selection.active else {
                    return (false, false)
                }
                guard let handle = SelectionService.selectionHandle (
                    at: touchDown, start: selection.start, end: selection.end,
                    cellSize: cellSize) else {
                    return (true, false)
                }
                let anchor = SelectionService.selectionHandleAnchor (
                    handle, start: selection.start, end: selection.end, cellSize: cellSize)
                panSelectionHandleOffset = CGPoint (x: touchDown.x - anchor.x, y: touchDown.y - anchor.y)
                let ordered = Position.compare (selection.start, selection.end) == .after
                    ? (first: selection.end, last: selection.start)
                    : (first: selection.start, last: selection.end)
                panSelectionHandleOrigin = handle == .start ? ordered.first : ordered.last
                // The handle that was not picked up stays where it is.
                selection.pivot = handle == .start ? ordered.last : ordered.first
                return (true, true)
            }
            panDragsSelectionHandle = pickedHandle
            if pickedHandle {
                isLocalPointerSelectionDrag = true
                invalidatePointerForHiddenOverrideIfNeeded()
                beginUserSelectionGesture()
                panStart = nil
                let hit = selectionHandleDragHit (gestureRecognizer)
                withTerminal { _ in selection.pivotExtend(bufferPosition: hit) }
                requestDisplay()
                break
            }
            if selectionWasActive {
                panStart = nil
                break
            }
            isLocalPointerSelectionDrag = true
            invalidatePointerForHiddenOverrideIfNeeded()
            beginUserSelectionGesture()
            panStart = calculateTapHit(gesture: gestureRecognizer).grid
        case .changed:
            let absoluteY = gestureRecognizer.location (in: self).y - contentOffset.y
            if withTerminal({ _ in selection.active }) {
                // A drag that started away from both handles leaves the
                // selection alone.
                guard panDragsSelectionHandle else {
                    break
                }
                let hit = selectionHandleDragHit (gestureRecognizer)
                stopSelectionTimer()
                withTerminal { _ in selection.pivotExtend(bufferPosition: hit) }
                if absoluteY < 0 || absoluteY > bounds.height {
                    startSelectionTimer {
                        let newPlace = CGRect (x: 0, y: max (0, self.contentOffset.y+absoluteY), width: self.bounds.width, height: self.bounds.height)
                        self.scrollRectToVisible(newPlace, animated: true)
                    }
                }
                requestDisplay()
            } else {
                if let ps = panStart {
                    let hit = calculateTapHit(gesture: gestureRecognizer).grid
                    let deltaRow = ps.row - hit.row
                    if allowMouseReporting {
                        // TODO: what scenario would have this?
                        scrollDown (lines: deltaRow)
                    } else {
                        let deltaCol = ps.col - hit.col
                        
                        sendKey (deltaCol: deltaCol, deltaRow: deltaRow)
                    }
                }
            }
        case .ended:
            let draggedHandle = panDragsSelectionHandle
            panDragsSelectionHandle = false
            panStart = nil
            if isLocalPointerSelectionDrag {
                isLocalPointerSelectionDrag = false
                invalidatePointerForHiddenOverrideIfNeeded()
            }
            stopSelectionTimer()
            if draggedHandle, withTerminal({ _ in selection.active }) {
                endUserSelectionGesture()
                showContextMenu (forRegion: makeContextMenuRegionForSelection(), pos: calculateTapHit(gesture: gestureRecognizer).grid)
            }
            break
        case .cancelled:
            let draggedHandle = panDragsSelectionHandle
            panDragsSelectionHandle = false
            panStart = nil
            if isLocalPointerSelectionDrag {
                isLocalPointerSelectionDrag = false
                invalidatePointerForHiddenOverrideIfNeeded()
            }
            stopSelectionTimer()
            if draggedHandle {
                withTerminal { _ in selection.active = false }
            }
        case .failed:
            panDragsSelectionHandle = false
            panStart = nil
            if isLocalPointerSelectionDrag {
                isLocalPointerSelectionDrag = false
                invalidatePointerForHiddenOverrideIfNeeded()
            }
            stopSelectionTimer()
        default:
            break
        }
    }
    
    var panMouseGesture: UIPanGestureRecognizer?
    func enableMousePanGesture () {
        guard panMouseGesture == nil else {
            return
        }
        let gesture = UIPanGestureRecognizer (target: self, action: #selector(panMouseHandler))
        gesture.maximumNumberOfTouches = 1
        if let pointerDragGesture {
            gesture.require(toFail: pointerDragGesture)
        }
        addGestureRecognizer(gesture)
        panMouseGesture = gesture
        panGestureRecognizer.minimumNumberOfTouches = 2
    }
    
    func disableMousePanGesture () {
        guard let gesture = panMouseGesture else {
            return
        }
        removeGestureRecognizer(gesture)
        panMouseGesture = nil
        panGestureRecognizer.minimumNumberOfTouches = 1
    }
    
    func shouldTrackSelectionPanTouch (at point: CGPoint) -> Bool {
        guard terminal != nil else { return false }
        let cellSize = CGSize (width: cellDimension.width, height: cellDimension.height)
        return withTerminal { _ in
            guard selection.active else {
                // Keep the non-selection pan path working when no selection is active.
                return true
            }
            return SelectionService.selectionHandle (
                at: point, start: selection.start, end: selection.end,
                cellSize: cellSize) != nil
        }
    }

    func selectionPanShouldBeRequiredToFailBy (_ otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        otherGestureRecognizer === panGestureRecognizer || otherGestureRecognizer === panMouseGesture
    }

    var panSelectionGesture: TerminalSelectionPanGestureRecognizer?
    private var selectionPanDelegate: SelectionPanGestureDelegate?
    func enableSelectionPanGesture () {
        guard panSelectionGesture == nil else {
            return
        }
        let gesture = TerminalSelectionPanGestureRecognizer (target: self, action: #selector(panSelectionHandler))
        gesture.shouldTrackTouch = { [weak self] point in
            self?.shouldTrackSelectionPanTouch (at: point) ?? false
        }
        let delegate = SelectionPanGestureDelegate (terminalView: self)
        selectionPanDelegate = delegate
        gesture.delegate = delegate
        addGestureRecognizer(gesture)
        self.panSelectionGesture = gesture
    }
    
    func disableSelectionPanGesture() {
        panDragsSelectionHandle = false
        panStart = nil
        stopSelectionTimer()
        if isLocalPointerSelectionDrag {
            isLocalPointerSelectionDrag = false
            invalidatePointerForHiddenOverrideIfNeeded()
        }
        guard let gesture = panSelectionGesture else {
            return
        }
        removeGestureRecognizer(gesture)
        panSelectionGesture = nil
        selectionPanDelegate = nil
    }
    
    func setupGestures ()
    {
        let longPress = UILongPressGestureRecognizer (target: self, action: #selector(longPress(_:)))
        longPress.minimumPressDuration = 0.7
        addGestureRecognizer(longPress)
        longPressGesture = longPress
        
        let singleTap = TerminalTapGestureRecognizer (target: self, action: #selector(singleTap(_:)))
        addGestureRecognizer(singleTap)
        
        let doubleTap = TerminalTapGestureRecognizer (target: self, action: #selector(doubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)

        let tripleTap = TerminalTapGestureRecognizer (target: self, action: #selector(tripleTap(_:)))
        tripleTap.numberOfTapsRequired = 3
        addGestureRecognizer(tripleTap)

        // A tap that only focuses the terminal does not wait for the double
        // tap to fail; the delegate keeps that wait for every other tap.
        let tapDelegate = SingleTapGestureDelegate(terminalView: self, doubleTap: doubleTap)
        singleTapDelegate = tapDelegate
        singleTap.delegate = tapDelegate
        doubleTap.require(toFail: tripleTap)
    }

    func setupLinkReportingInteractions ()
    {
        let scrollDelegate = PointerScrollGestureDelegate(terminalView: self)
        pointerScrollDelegate = scrollDelegate
        for scrollType: UIScrollTypeMask in [.continuous, .discrete] {
            let scroll = UIPanGestureRecognizer(target: self, action: #selector(handlePointerScroll(_:)))
            scroll.allowedScrollTypesMask = scrollType
            scroll.allowedTouchTypes = []
            scroll.delegate = scrollDelegate
            addGestureRecognizer(scroll)
            // The application gets pointer scrolls first. Rejected gestures scroll locally.
            panGestureRecognizer.require(toFail: scroll)
        }

        let dragDelegate = PointerDragGestureDelegate(terminalView: self)
        pointerDragDelegate = dragDelegate
        let pointerDrag = TerminalPointerDragGestureRecognizer(target: self, action: #selector(handlePointerDrag(_:)))
        pointerDrag.delegate = dragDelegate
        pointerDrag.shouldTrackPress = { [weak self] point, modifiers in
            self?.shouldCapturePointerDrag(at: point, modifiers: modifiers) ?? false
        }
        addGestureRecognizer(pointerDrag)
        pointerDragGesture = pointerDrag
        panGestureRecognizer.require(toFail: pointerDrag)
        panMouseGesture?.require(toFail: pointerDrag)
        longPressGesture?.require(toFail: pointerDrag)

        if #available(iOS 13.4, visionOS 1.0, *) {
            let interaction = UIPointerInteraction(delegate: self)
            addInteraction(interaction)
            pointerInteraction = interaction
        }
        if #available(iOS 13.0, visionOS 1.0, *) {
            let hover = UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:)))
            addGestureRecognizer(hover)
            hoverGesture = hover
        }
    }

    @available(iOS 13.4, visionOS 1.0, *)
    public func pointerInteraction(_ interaction: UIPointerInteraction, regionFor request: UIPointerRegionRequest, defaultRegion: UIPointerRegion) -> UIPointerRegion?
    {
        lastPointerLocation = request.location
        #if os(iOS)
        let hadShift = lastPointerModifiers.contains(.shift)
        lastPointerModifiers = request.modifiers
        if hadShift != request.modifiers.contains(.shift) {
            invalidatePointerForHiddenOverrideIfNeeded()
        }
        #endif
        reportLinkIfNeeded(at: request.location, modifiers: request.modifiers, force: false)
        updateLinkHighlightIfNeeded(at: request.location, modifiers: request.modifiers, force: false)
        #if os(iOS)
        return currentMousePointerShape != nil ? defaultRegion : nil
        #else
        return nil
        #endif
    }

    #if os(iOS)
    private func invalidatePointerForHiddenOverrideIfNeeded() {
        guard currentMousePointerShape == .hidden else { return }
        if #available(iOS 13.4, *) {
            pointerInteraction?.invalidate()
        }
    }

    @available(iOS 13.4, *)
    public func pointerInteraction(_ interaction: UIPointerInteraction, styleFor region: UIPointerRegion) -> UIPointerStyle?
    {
        guard let shape = currentMousePointerShape else { return nil }
        let beamHeight = cellDimension.height.isFinite ? max(cellDimension.height, 14) : 14
        let beamWidth = cellDimension.width.isFinite ? max(cellDimension.width, 14) : 14
        switch shape {
        case .hidden:
            let tracking = allowMouseReporting && mouseModeState.withLock { $0 } != .off
            let shiftBypasses = !tracking || !mouseShiftCaptureState.withLock { $0 }
            let shiftReveals = shiftBypasses && (shiftActive || lastPointerModifiers.contains(.shift))
            if isLocalPointerSelectionDrag || shiftReveals {
                return UIPointerStyle(shape: .verticalBeam(length: beamHeight))
            }
            return .hidden()
        case .text:
            return UIPointerStyle(shape: .verticalBeam(length: beamHeight))
        case .verticalText:
            return UIPointerStyle(shape: .horizontalBeam(length: beamWidth))
        case .crosshair, .cell:
            return UIPointerStyle(shape: .path(Self.makePlusPointerPath()))
        case .defaultShape:
            if #available(iOS 15, *) {
                return .system()
            }
            return nil
        case .nResize, .eResize, .sResize, .wResize,
             .neResize, .nwResize, .seResize, .swResize,
             .ewResize, .nsResize, .neswResize, .nwseResize,
             .colResize, .rowResize, .move, .allScroll:
            if #available(iOS 15, *) {
                return Self.makeAccessoryPointerStyle(for: shape)
            }
            return nil
        default:
            return nil
        }
    }

    @available(iOS 15, *)
    private static func makeAccessoryPointerStyle(for shape: MousePointerShape) -> UIPointerStyle? {
        let positions: [UIPointerAccessory.Position]
        switch shape {
        case .nResize: positions = [.top]
        case .eResize: positions = [.right]
        case .sResize: positions = [.bottom]
        case .wResize: positions = [.left]
        case .neResize: positions = [.topRight]
        case .nwResize: positions = [.topLeft]
        case .seResize: positions = [.bottomRight]
        case .swResize: positions = [.bottomLeft]
        case .ewResize, .colResize: positions = [.left, .right]
        case .nsResize, .rowResize: positions = [.top, .bottom]
        case .neswResize: positions = [.topRight, .bottomLeft]
        case .nwseResize: positions = [.topLeft, .bottomRight]
        case .move, .allScroll: positions = [.top, .right, .bottom, .left]
        default: return nil
        }
        let style = UIPointerStyle.system()
        style.accessories = positions.map { UIPointerAccessory.arrow($0) }
        return style
    }

    private static func makePlusPointerPath() -> UIBezierPath {
        let halfArm: CGFloat = 1
        let halfSpan: CGFloat = 7
        let path = UIBezierPath()
        path.move(to: CGPoint(x: -halfArm, y: -halfSpan))
        path.addLine(to: CGPoint(x: halfArm, y: -halfSpan))
        path.addLine(to: CGPoint(x: halfArm, y: -halfArm))
        path.addLine(to: CGPoint(x: halfSpan, y: -halfArm))
        path.addLine(to: CGPoint(x: halfSpan, y: halfArm))
        path.addLine(to: CGPoint(x: halfArm, y: halfArm))
        path.addLine(to: CGPoint(x: halfArm, y: halfSpan))
        path.addLine(to: CGPoint(x: -halfArm, y: halfSpan))
        path.addLine(to: CGPoint(x: -halfArm, y: halfArm))
        path.addLine(to: CGPoint(x: -halfSpan, y: halfArm))
        path.addLine(to: CGPoint(x: -halfSpan, y: -halfArm))
        path.addLine(to: CGPoint(x: -halfArm, y: -halfArm))
        path.close()
        return path
    }
    #else
    private func invalidatePointerForHiddenOverrideIfNeeded() {}
    #endif

    @objc func handleHover (_ gestureRecognizer: UIHoverGestureRecognizer)
    {
        switch gestureRecognizer.state {
        case .began, .changed:
            let location = gestureRecognizer.location(in: self)
            lastPointerLocation = location
            reportLinkIfNeeded(at: location, modifiers: [], force: true)
            updateLinkHighlightIfNeeded(at: location, modifiers: [.command], force: true)
            forwardPointerHover(at: location, modifiers: gestureRecognizer.modifierFlags)
        case .ended, .cancelled:
            lastPointerLocation = nil
            lastReportedLink = nil
            if linkHighlightMode == .hover || linkHighlightMode == .hoverWithModifier {
                let oldRange = linkHighlightRange
                linkHighlightRange = nil
                invalidateLinkHighlight(oldRange: oldRange, newRange: nil)
                frameDriver.markDirty()
            }
        default:
            break
        }
    }

    /// Hover has no pressed button. Only Any Event Tracking (1003) requests these reports.
    func forwardPointerHover(at point: CGPoint, modifiers: UIKeyModifierFlags) {
        guard !pointerDragActive, allowMouseReporting, bounds.contains(point) else { return }
        withTerminal { terminal in
            guard terminal.mouseMode.sendMotionEvent(),
                  !modifiers.contains(.shift) || terminal.mouseShiftCapture else { return }
            let hit = calculateTapHitLocked(point: point)
            guard let grid = hit.grid.toScreenCoordinate(from: terminal.displayBuffer),
                  grid.row < terminal.rows else { return }
            // Do not consume the keyboard's pending Control modifier on pointer motion.
            let flags = terminal.encodeButton(
                button: 0, release: true,
                shift: modifiers.contains(.shift),
                meta: modifiers.contains(.alternate),
                control: modifiers.contains(.control))
            terminal.sendMotion(buttonFlags: flags, x: grid.col, y: grid.row,
                                pixelX: hit.pixels.col, pixelY: hit.pixels.row)
        }
    }

    func shouldCapturePointerDrag(at point: CGPoint? = nil, modifiers: UIKeyModifierFlags) -> Bool {
        guard terminal != nil, allowMouseReporting else { return false }
        if modifiers.contains(.command) || commandActive {
            return false
        }
        return withTerminal { terminal in
            let shiftBypasses = modifiers.contains(.shift) && !terminal.mouseShiftCapture
            guard !shiftBypasses,
                  !selection.active,
                  terminal.mouseMode.sendButtonPress() else {
                return false
            }
            if let point, bounds.contains(point) {
                let hit = calculateTapHitLocked(point: point).grid
                if linkForClickLocked(at: hit, hasCommandModifier: false) != nil {
                    return false
                }
            }
            return true
        }
    }

    func shouldCapturePointerDrag(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if let drag = gestureRecognizer as? TerminalPointerDragGestureRecognizer {
            return shouldCapturePointerDrag(at: drag.pressLocation, modifiers: drag.currentModifiers)
        }
        return shouldCapturePointerDrag(at: gestureRecognizer.location(in: self), modifiers: gestureRecognizer.modifierFlags)
    }

    @objc func handlePointerDrag(_ gestureRecognizer: TerminalPointerDragGestureRecognizer) {
        switch gestureRecognizer.state {
        case .began:
            beginPointerDrag(
                at: gestureRecognizer.pressLocation,
                currentPoint: gestureRecognizer.currentLocation,
                modifiers: gestureRecognizer.currentModifiers)
        case .changed:
            updatePointerDrag(
                at: gestureRecognizer.currentLocation,
                modifiers: gestureRecognizer.currentModifiers)
        case .ended, .cancelled:
            endPointerDrag(
                at: gestureRecognizer.currentLocation,
                modifiers: gestureRecognizer.currentModifiers)
        default:
            break
        }
    }

    private func clampedPointToBounds(_ point: CGPoint) -> CGPoint {
        let minX = bounds.minX
        let maxX = max(minX, bounds.maxX)
        let minY = max(0, bounds.minY)
        let maxY = max(minY, bounds.maxY)
        return CGPoint(
            x: min(max(point.x, minX), maxX),
            y: min(max(point.y, minY), maxY))
    }

    private func clampedScreenCoordinateLocked(for hit: Position, in terminal: Terminal) -> Position {
        terminal.terminalLock.preconditionLocked()
        let buffer = terminal.displayBuffer
        let row = max(0, min(buffer.rows - 1, hit.row - buffer.yDisp))
        let col = max(0, min(terminal.cols - 1, hit.col))
        return Position(col: col, row: row)
    }

    func beginPointerDrag(at pressPoint: CGPoint, currentPoint: CGPoint, modifiers: UIKeyModifierFlags) {
        guard allowMouseReporting, bounds.contains(pressPoint) else { return }
        guard !modifiers.contains(.command), !commandActive else { return }
        let latchedControl = terminalAccessory?.controlModifier ?? controlModifier
        let started: Bool = withTerminal { terminal in
            let shiftBypasses = modifiers.contains(.shift) && !terminal.mouseShiftCapture
            guard !shiftBypasses, !selection.active, terminal.mouseMode.sendButtonPress() else {
                return false
            }
            let hit = calculateTapHitLocked(point: pressPoint)
            guard linkForClickLocked(at: hit.grid, hasCommandModifier: false) == nil else {
                return false
            }
            guard let grid = hit.grid.toScreenCoordinate(from: terminal.displayBuffer),
                  grid.row < terminal.rows else {
                return false
            }
            let flags = terminal.encodeButton(
                button: 0,
                release: false,
                shift: modifiers.contains(.shift),
                meta: modifiers.contains(.alternate),
                control: modifiers.contains(.control) || latchedControl)
            terminal.sendEvent(
                buttonFlags: flags,
                x: grid.col,
                y: grid.row,
                pixelX: hit.pixels.col,
                pixelY: hit.pixels.row)
            pointerDragMotionFilter.recordPress(cell: grid, pixels: hit.pixels)
            return true
        }
        guard started else { return }
        pointerDragActive = true
        terminalAccessory?.controlModifier = false
        controlModifier = false
        if currentPoint != pressPoint {
            updatePointerDrag(at: currentPoint, modifiers: modifiers)
        }
    }

    func updatePointerDrag(at point: CGPoint, modifiers: UIKeyModifierFlags) {
        guard pointerDragActive, allowMouseReporting else { return }
        guard point.x.isFinite, point.y.isFinite else { return }
        let clampedPoint = clampedPointToBounds(point)
        withTerminal { terminal in
            let shiftBypasses = modifiers.contains(.shift) && !terminal.mouseShiftCapture
            guard !shiftBypasses, terminal.mouseMode.sendButtonTracking() else { return }
            let hit = calculateTapHitLocked(point: clampedPoint)
            let grid = clampedScreenCoordinateLocked(for: hit.grid, in: terminal)
            guard pointerDragMotionFilter.shouldReportMove(
                cell: grid,
                pixels: hit.pixels,
                isPixelProtocol: terminal.isPixelMouseProtocol) else {
                return
            }
            let flags = terminal.encodeButton(
                button: 0,
                release: false,
                shift: modifiers.contains(.shift),
                meta: modifiers.contains(.alternate),
                control: modifiers.contains(.control))
            terminal.sendMotion(
                buttonFlags: flags,
                x: grid.col,
                y: grid.row,
                pixelX: hit.pixels.col,
                pixelY: hit.pixels.row)
        }
    }

    func endPointerDrag(at point: CGPoint, modifiers: UIKeyModifierFlags) {
        guard pointerDragActive else { return }
        let fallbackCell = pointerDragMotionFilter.lastCell
        let fallbackPixels = pointerDragMotionFilter.lastPixels
        pointerDragActive = false
        pointerDragMotionFilter.reset()
        guard allowMouseReporting else { return }
        let clampedPoint = (point.x.isFinite && point.y.isFinite) ? clampedPointToBounds(point) : nil
        withTerminal { terminal in
            guard terminal.mouseMode.sendButtonRelease() else { return }
            let grid: Position
            let pixels: Position
            if let clampedPoint {
                let hit = calculateTapHitLocked(point: clampedPoint)
                grid = clampedScreenCoordinateLocked(for: hit.grid, in: terminal)
                pixels = hit.pixels
            } else if let fallbackCell, let fallbackPixels {
                grid = fallbackCell
                pixels = fallbackPixels
            } else {
                return
            }
            let flags = terminal.encodeButton(
                button: 0,
                release: true,
                shift: modifiers.contains(.shift),
                meta: modifiers.contains(.alternate),
                control: modifiers.contains(.control))
            terminal.sendEvent(
                buttonFlags: flags,
                x: grid.col,
                y: grid.row,
                pixelX: pixels.col,
                pixelY: pixels.row)
        }
    }

    private func reportLinkIfNeeded(at point: CGPoint, modifiers: UIKeyModifierFlags, force: Bool)
    {
        guard linkReporting != .none else {
            lastReportedLink = nil
            return
        }
        if !force && !commandActive && !modifiers.contains(.command) {
            return
        }
        let hit = calculateTapHit(point: point).grid
        let mode: Terminal.LinkLookupMode = linkReporting == .explicit ? .explicitOnly : .explicitAndImplicit
        let link = withTerminal { terminal in
            terminal.link(at: .buffer(hit), mode: mode)
        }
        if link != lastReportedLink {
            lastReportedLink = link
        }
    }

    private func updateLinkHighlightIfNeeded(at point: CGPoint, modifiers: UIKeyModifierFlags, force: Bool)
    {
        if linkHighlightMode == .always || linkHighlightMode == .alwaysWithModifier {
            return
        }
        let requiresModifier = linkHighlightMode == .hoverWithModifier
        if requiresModifier && !commandActive && !modifiers.contains(.command) {
            if linkHighlightRange != nil {
                let oldRange = linkHighlightRange
                linkHighlightRange = nil
                invalidateLinkHighlight(oldRange: oldRange, newRange: nil)
                frameDriver.markDirty()
            }
            return
        }
        if !force && !commandActive && !modifiers.contains(.command) && linkHighlightMode == .hoverWithModifier {
            return
        }
        let hit = calculateTapHit(point: point).grid
        let match = withTerminal { terminal in
            terminal.linkMatch(at: .buffer(hit), mode: .explicitAndImplicit)
        }
        let newRange = match?.rowRanges
        if newRange != linkHighlightRange {
            let oldRange = linkHighlightRange
            linkHighlightRange = newRange
            invalidateLinkHighlight(oldRange: oldRange, newRange: newRange)
            frameDriver.markDirty()
        }
    }
    
    var _inputAccessory: UIView?
    var _inputView: UIView?
    
    ///
    /// You can set this property to a UIView to be your input accessory, by default
    /// this is an instance of `TerminalAccessory`
    ///
    #if os(visionOS)
    public var inputAccessoryView: UIView? {
        get { _inputAccessory }
        set {
            _inputAccessory = newValue
        }
    }
    #else
    public override var inputAccessoryView: UIView? {
        get { _inputAccessory }
        set {
            _inputAccessory = newValue
        }
    }
    #endif

    ///
    /// You can set this property to a UIView to be your input accessory, by default
    /// this is an instance of `TerminalAccessory`
    ///
    public override var inputView: UIView? {
        get { _inputView }
        set {
            _inputView = newValue
        }
    }

    /// Returns the inputaccessory in case it is a TerminalAccessory and we can use it
    var terminalAccessory: TerminalAccessory? {
        get {
            _inputAccessory as? TerminalAccessory
        }
    }

    func setupAccessoryView ()
    {
        let short = UIDevice.current.userInterfaceIdiom == .phone
        let ta = TerminalAccessory(frame: CGRect(x: 0, y: 0, width: frame.width, height: short ? 36 : 48),
                                   inputViewStyle: .keyboard, container: self)
        #if !os(visionOS)
        inputAssistantItem.leadingBarButtonGroups = []
        inputAssistantItem.trailingBarButtonGroups = []
        #endif
        ta.sizeToFit()
        inputAccessoryView = ta
        
        //inputAccessoryView?.autAoresizingMask = .flexibleHeight
    }
    
    func setupOptions ()
    {
        setupOptions(width: bounds.width, height: bounds.height)
        layer.backgroundColor = nativeBackgroundColor.cgColor
        nativeBackgroundColor = UIColor.clear
        // The terminal background is provided by `layer.backgroundColor`, and
        // `draw(_:)` paints glyph cells with a transparent backdrop so that the
        // layer colour shows through the gaps. That only works if the view is
        // non-opaque: an opaque view gets an alpha-less graphics context where
        // the transparent fill is a no-op, leaving uninitialised backing-store
        // garbage in every default-background region. When the scroll view blits
        // and re-exposes strips during scrolling, that garbage becomes visible as
        // flickering/striped corruption. Marking the view non-opaque makes the
        // transparent compositing behave as intended.
        isOpaque = false
    }
    
    var _nativeFg, _nativeBg: TTColor!
    var settingFg = false, settingBg = false
    func setNativeForegroundColorLocked (_ newValue: UIColor)
    {
        terminal.terminalLock.preconditionLocked()
        if settingFg { return }
        settingFg = true
        _nativeFg = newValue
        terminal.foregroundColor = newValue.getTerminalColor()
        refreshCachedViewState()
        settingFg = false
    }

    func setNativeBackgroundColorLocked (_ newValue: UIColor)
    {
        terminal.terminalLock.preconditionLocked()
        if settingBg { return }
        settingBg = true
        _nativeBg = newValue
        terminal.backgroundColor = newValue.getTerminalColor()
        updateBackgroundLayerColor(newValue)
        refreshCachedViewState()
        settingBg = false
    }

    func setNativeForegroundColorFromTerminal (_ newValue: UIColor)
    {
        if settingFg { return }
        settingFg = true
        _nativeFg = newValue
        refreshCachedViewState()
        settingFg = false
    }

    func setNativeBackgroundColorFromTerminal (_ newValue: UIColor)
    {
        if settingBg { return }
        settingBg = true
        _nativeBg = newValue
        updateBackgroundLayerColor(newValue)
        refreshCachedViewState()
        settingBg = false
    }

    private func updateBackgroundLayerColor (_ color: UIColor)
    {
        // A clear native color lets default cells use the host's layer color.
        guard color.cgColor.alpha > 0 else { return }
        let background = color.cgColor.copy(alpha: backgroundOpacity)
        if reverseColorsActiveValue() || reverseColorsSavedLayerBackground != nil {
            // Also update a restore that is waiting for its color callback.
            reverseColorsSavedLayerBackground = background
        } else {
            layer.backgroundColor = background
        }
    }

    /**
     * This will set the native foreground color to the specified native color (UIColor or NSColor)
     * and will have this reflected into the underlying's terminal `foregroundColor` and
     * `backgroundColor`
     */
    public var nativeForegroundColor: UIColor {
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
    public var nativeBackgroundColor: UIColor {
        get { _nativeBg }
        set {
            guard terminal != nil else {
                setNativeBackgroundColorFromTerminal(newValue)
                return
            }
            withTerminal { _ in
                setNativeBackgroundColorLocked(newValue)
            }
            colorsChanged()
        }
    }

    /// Controls the color for the caret
    public var caretColor: UIColor {
        get { caretView?.caretColor ?? UIColor.black }
        set {
            cursorColorIsDefault = false
            caretView?.caretColor = newValue
        }
    }
    
    /// Controls the color for the text in the caret when using a block cursor, if not set
    /// the cursor will render with the foreground color
    public var caretTextColor: UIColor? {
        get { caretView?.caretTextColor }
        set {
            cursorTextColorIsDefault = newValue == nil
            caretView?.caretTextColor = newValue
        }
    }

    /// Controls the color of the OSC 9;4 progress bar while it is running, if not set
    /// the bar will render with the view's tint color.
    ///
    /// The error and paused states keep their system colors (red and orange) either
    /// way, so a host that themes the terminal can tint the bar without losing the
    /// meaning those two states carry. Setting this recolors a bar that is already
    /// on screen.
    public var progressBarColor: UIColor? {
        get { progressBarView?.tint }
        set { progressBarView?.tint = newValue }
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

    var _selectedTextBackgroundColor = UIColor(red: 0, green: 166.0 / 255.0, blue: 178.0 / 255.0, alpha: 1.0)
    /// The background color used to render the selection.
    public var selectedTextBackgroundColor: UIColor {
        get {
            return _selectedTextBackgroundColor
        }
        set {
            _selectedTextBackgroundColor = newValue
            withTerminal { $0.updateFullScreen() }
            frameDriver.markDirty()
        }
    }

    var _selectedTextForegroundColor = UIColor.black
    /// The foreground color used to render selected text.
    public var selectedTextForegroundColor: UIColor {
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
    public var searchMatchBackgroundColor: UIColor = UIColor(red: 1, green: 0.84, blue: 0.2, alpha: 1) {
        didSet {
            withTerminal { $0.updateFullScreen() }
            frameDriver?.markDirty()
        }
    }

    /// The text color of the matches that ``highlightsAllSearchMatches`` paints,
    /// or `nil` to keep the color of each cell. The default is black.
    public var searchMatchForegroundColor: UIColor? = .black {
        didSet {
            withTerminal { $0.updateFullScreen() }
            frameDriver?.markDirty()
        }
    }
    
    var _selectionHandleColor: UIColor = UIColor.systemBlue
    /// The color used to render the selection handles
    public var selectionHandleColor: UIColor {
        get {
            return _selectionHandleColor
        }
        set {
            _selectionHandleColor = newValue
        }
    }

    /// Whether the terminal currently has an active text selection.
    ///
    /// Exposed publicly so embedders (e.g. a UIScrollView subclass that
    /// hosts the terminal) can veto their own gesture recognisers while
    /// the user is dragging a selection handle. The underlying
    /// `SelectionService` is intentionally `internal`; this read-only
    /// accessor is the minimum public surface needed for the common
    /// "don't scroll while I'm dragging the selection handle" pattern.
    ///
    /// Added by the meshTerm fork (`v1.13.0-meshterm.1`). An upstream
    /// PR has been filed mirroring this accessor; once merged we will
    /// switch back to upstream and drop the fork.
    public var hasActiveSelection: Bool {
        return selection?.active ?? false
    }

    /// Clears any active selection. Companion to `setSelectionRange`
    /// for callers that don't have a UIResponder hook into the menu
    /// system (where `selectNone` would otherwise come from).
    public func clearSelection() {
        selection?.selectNone()
    }

    /// Programmatically presents SwiftTerm's standard Copy / Paste /
    /// Select All context menu at the given point in the terminal's
    /// coordinate space. Mirrors the path the built-in long-press
    /// gesture takes — becomes first responder, computes the menu
    /// region around the tap point, then calls the existing internal
    /// `showContextMenu(forRegion:pos:)` presenter.
    ///
    /// Useful when a host app replaces the built-in long-press gesture
    /// with custom behaviour (e.g. a cursor-drag mode) but still wants
    /// the existing menu as a fallback for release-without-movement.
    public func showStandardContextMenu(at point: CGPoint) {
        _ = becomeFirstResponder()
        let region = makeContextMenuRegionForTap(point: point)
        let hit = calculateTapHit(point: point)
        showContextMenu(forRegion: region, pos: hit.grid)
    }

    var lineAscent: CGFloat = 0
    var lineDescent: CGFloat = 0
    var lineLeading: CGFloat = 0
    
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
    
    /**
     * Given the current set of columns and rows returns a frame that would host this control.
     */
    open func getOptimalFrameSize () -> CGRect
    {
        let size = withTerminal { terminal in
            (cols: terminal.cols, rows: terminal.rows)
        }
        return CGRect (x: 0, y: 0, width: cellDimension.width * CGFloat(size.cols), height: cellDimension.height * CGFloat(size.rows))
    }
    
    func getImageScale () -> CGFloat {
        self.window?.contentScaleFactor ?? 1
    }
    
    func getEffectiveWidth (size: CGSize) -> CGFloat
    {
        return size.width
    }
    
    func updateDebugDisplay ()
    {
    }
    
    nonisolated func scale (image: UIImage, size: CGSize) -> UIImage {
        guard image.size.width.isFinite, image.size.height.isFinite,
              image.size.width > 0, image.size.height > 0,
              size.width.isFinite, size.height.isFinite,
              size.width > 0, size.height > 0,
              size.width <= 32_768, size.height <= 32_768 else {
            return image
        }
        UIGraphicsBeginImageContext(size)
        defer { UIGraphicsEndImageContext() }
        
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
        image.draw (in: dstRect)
        
        return UIGraphicsGetImageFromCurrentImageContext() ?? image
    }
    
    nonisolated func drawImageInStripe (image: TTImage, srcY: CGFloat, width: CGFloat, srcHeight: CGFloat, dstHeight: CGFloat, size: CGSize) -> TTImage? {
        guard image.size.width.isFinite, image.size.height.isFinite,
              image.size.width > 0, image.size.height > 0,
              srcY.isFinite, width.isFinite, srcHeight.isFinite, dstHeight.isFinite,
              size.width.isFinite, size.height.isFinite,
              width > 0, srcHeight > 0, dstHeight > 0,
              size.width > 0, size.height > 0,
              size.width <= 32_768, size.height <= 32_768 else {
            return nil
        }
        guard let source = image.cgImage else {
            return nil
        }
        let scaleX = CGFloat(source.width) / image.size.width
        let scaleY = CGFloat(source.height) / image.size.height
        let srcRect = CGRect(x: 0,
                             y: srcY * scaleY,
                             width: image.size.width * scaleX,
                             height: srcHeight * scaleY).integral
        guard let cropCG = source.cropping(to: srcRect) else {
            return nil
        }
        let uicrop = UIImage (cgImage: cropCG)
        
        let destRect = CGRect(x: 0, y: 0, width: width, height: dstHeight)
        
        UIGraphicsBeginImageContextWithOptions(size, false, 0.0)
        defer { UIGraphicsEndImageContext() }
        guard let ctx = UIGraphicsGetCurrentContext() else {
            return nil
        }
        ctx.translateBy(x: 0, y: dstHeight)
        ctx.scaleBy(x: 1, y: -1)

        uicrop.draw(in: destRect)
        
        return UIGraphicsGetImageFromCurrentImageContext()
    }

    func updateScroller ()
    {
        // May be queued from a callback fired during Terminal.init, before
        // the constructing thread finished assigning `terminal`.
        guard terminal != nil else { return }
        withTerminal { _ in
            updateScrollerLocked()
        }
    }

    func updateScrollerLocked ()
    {
        terminal.terminalLock.preconditionLocked()
        let displayBuffer = terminal.displayBuffer
        // UIKit can change `contentOffset` synchronously when `contentSize`
        // changes. Suppress the observer so it does not take the terminal lock
        // again.
        updatingContentOffsetFromTerminal = true
        contentSize = CGSize (width: CGFloat (displayBuffer.cols) * cellDimension.width,
                              height: CGFloat (displayBuffer.lines.count) * cellDimension.height)
        updatingContentOffsetFromTerminal = false
        // Let the gesture own contentOffset while the finger is physically down
        // (isTracking), and while frozen history coasts under momentum —
        // re-asserting it there fights the drag and blocks the user from reaching
        // the bottom. But when following the bottom (userScrolling == false) we
        // must keep pinning to the bottom even during deceleration: otherwise
        // streaming output grows the content faster than the coasting offset, the
        // tail pulls away, and the view falls behind the live output.
        //
        // NOTE: isTracking (finger down), not isDragging — on device isDragging
        // stays true through the whole momentum coast, so it cannot distinguish
        // an active drag from post-lift deceleration. contentSize is still
        // updated above so the newly appended rows remain reachable.
        if isTracking || (userScrolling && isDecelerating) {
            return
        }
        let rowOffset = CGFloat (displayBuffer.yDisp) * cellDimension.height
        let desiredY = userScrolling ? rowOffset + manualScrollOffsetWithinRow : rowOffset
        // Clamp to the scroll view's real maximum so following the bottom rests
        // flush against the last line instead of over-scrolling past it.
        let offsetY = min(desiredY, maxContentOffsetY())
        setContentOffsetFromTerminal(CGPoint (x: 0, y: offsetY))
        //Xscroller.doubleValue = scrollPosition
        //Xscroller.knobProportion = scrollThumbsize
    }

    var userScrolling = false
    private var updatingContentOffsetFromTerminal = false
    private var manualScrollOffsetWithinRow: CGFloat = 0

    private var contentOffsetTolerance: CGFloat {
        1 / max(backingScaleFactor(), 1)
    }

    private func maxDisplayRow(in displayBuffer: Buffer) -> Int {
        max(0, displayBuffer.lines.count - displayBuffer.rows)
    }

    /// The largest resting `contentOffset.y` the scroll view can actually reach.
    /// This is smaller than `maxDisplayRow * cellHeight` by the partial-row
    /// remainder whenever the viewport height is not an exact multiple of the
    /// cell height, so it — not the row offset — is the true "bottom" of the
    /// content for both follow-mode positioning and at-bottom detection. The
    /// `adjustedContentInset.bottom` term matches UIScrollView's own clamp: with
    /// a bottom inset (accessory view, safe area, keyboard) the resting maximum
    /// shifts, and ignoring it left the user unable to ever reach the bottom to
    /// disengage the freeze — even by overscrolling.
    private func maxContentOffsetY() -> CGFloat {
        max(0, contentSize.height - bounds.height + adjustedContentInset.bottom)
    }

    private func setContentOffsetFromTerminal(_ newContentOffset: CGPoint) {
        if abs(contentOffset.x - newContentOffset.x) <= contentOffsetTolerance &&
            abs(contentOffset.y - newContentOffset.y) <= contentOffsetTolerance {
            return
        }

        updatingContentOffsetFromTerminal = true
        contentOffset = newContentOffset
        updatingContentOffsetFromTerminal = false
    }

    private func setManualScrolling(_ enabled: Bool) {
        withTerminal { terminal in
            setManualScrollingLocked(enabled, terminal: terminal)
        }
    }

    private func setManualScrollingLocked(_ enabled: Bool, terminal: Terminal) {
        terminal.terminalLock.preconditionLocked()
        userScrolling = enabled
        terminal.userScrolling = enabled
        if !enabled {
            manualScrollOffsetWithinRow = 0
        }
    }

    func resetManualScrollOffsetWithinRow() {
        manualScrollOffsetWithinRow = 0
    }

    private func resetManualScrollTracking() {
        let bottomRow = withTerminal { terminal -> Int in
            setManualScrollingLocked(false, terminal: terminal)
            let displayBuffer = terminal.displayBuffer
            terminal.setViewYDisp(maxDisplayRow(in: displayBuffer))
            return displayBuffer.yDisp
        }
        let bottomOffset = min(CGFloat(bottomRow) * cellDimension.height, maxContentOffsetY())
        setContentOffsetFromTerminal(CGPoint(x: 0, y: bottomOffset))
    }

    private func syncYDispFromContentOffset() {
        guard terminal != nil, !updatingContentOffsetFromTerminal, cellDimension.height > 0 else {
            return
        }

        let maxContentOffset = maxContentOffsetY()
        let offsetY = min(max(contentOffset.y, 0), maxContentOffset)

        // A drag that lands within half a row of the bottom (or overscrolls past
        // it) re-engages auto-follow. A sub-pixel tolerance was too tight —
        // fractional cell heights and contentInset rounding left the user a hair
        // short of the exact maximum, so the freeze never disengaged.
        let atBottomThreshold = max(contentOffsetTolerance, cellDimension.height / 2)
        if offsetY >= maxContentOffset - atBottomThreshold {
            withTerminal { terminal in
                let displayBuffer = terminal.displayBuffer
                let maxRow = maxDisplayRow(in: displayBuffer)
                if displayBuffer.yDisp != maxRow {
                    terminal.setViewYDisp(maxRow)
                    terminal.refresh(startRow: 0, endRow: terminal.rows - 1)
                }
                setManualScrollingLocked(false, terminal: terminal)
            }
            return
        }

        // A drag can disable auto-follow. Continue to update the displayed
        // row while that drag decelerates. After the view reaches the bottom,
        // deceleration must not disable auto-follow again.
        // Ignore offset changes from layout while the view follows output.
        guard isTracking || (userScrolling && isDecelerating) else {
            return
        }

        withTerminal { terminal in
            let displayBuffer = terminal.displayBuffer
            let maxRow = maxDisplayRow(in: displayBuffer)
            let row = max(0, min(maxRow, Int(floor((offsetY + contentOffsetTolerance) /
                cellDimension.height))))
            manualScrollOffsetWithinRow = offsetY - CGFloat(row) * cellDimension.height
            if displayBuffer.yDisp != row {
                terminal.setViewYDisp(row)
                terminal.refresh(startRow: 0, endRow: terminal.rows - 1)
            }
            setManualScrollingLocked(true, terminal: terminal)
        }
    }

    func getCurrentGraphicsContext () -> CGContext?
    {
        UIGraphicsGetCurrentContext ()
    }

    func requestDisplay() {
#if canImport(MetalKit)
        if useMetalRenderer {
            frameDriver.markDirty()
            return
        }
#endif
        setNeedsDisplay(bounds)
    }

    func backingScaleFactor () -> CGFloat
    {
        #if os(visionOS)
        1.0
        #else
        UIScreen.main.scale
        #endif
    }
    
    override public func draw (_ dirtyRect: CGRect) {
#if canImport(MetalKit)
        if useMetalRenderer {
            return
        }
#endif
        guard let context = getCurrentGraphicsContext() else {
            return
        }

        // Clear old glyphs without covering the background supplied by the layer.
        context.clear(dirtyRect)
        // Global reverse video needs an opaque background for its swapped text color.
        if reverseColorsActiveValue() {
            effectiveNativeBackgroundColor.setFill()
            context.fill(dirtyRect)
        }

        // drawTerminalContents and CoreText expect the AppKit coordinate system
        context.scaleBy (x: 1, y: -1)
        context.translateBy(x: 0, y: -frame.height)

        drawTerminalContents (dirtyRect: dirtyRect, context: context, bufferOffset: 0)
    }
    open override func layoutSubviews() {
        super.layoutSubviews()
        guard didFinishSetup else { return }

        let currentBounds = bounds
        let sizeChanged = currentBounds.size != lastLayoutBounds.size
        let originChanged = currentBounds.origin != lastLayoutBounds.origin

        if sizeChanged {
            processSizeChange(newSize: currentBounds.size)
            updateCursorPosition()
        }

#if canImport(MetalKit)
        if useMetalRenderer, let metalView = metalView {
            metalView.frame = bounds
            if sizeChanged, window != nil, frameDriver?.isVisibilitySuspended != true,
               bounds.width > 0, bounds.height > 0,
               let layerView = metalView as? TerminalMetalLayerView {
                presentResizedFrame(layerView)
            }
            frameDriver.markDirty()
        } else {
	    if sizeChanged || originChanged {
                setNeedsDisplay(bounds)
	    }
        }
#else
        if sizeChanged || originChanged {
            setNeedsDisplay(bounds)
	}
#endif

        lastLayoutBounds = currentBounds
    }

#if canImport(MetalKit)
    /// Draws the resized layer surface inside the layout's Core Animation
    /// transaction.
    ///
    /// The layer takes its new bounds in this transaction. A frame drawn on
    /// the render loop instead is presented outside it: until it lands, the
    /// previous drawable is shown scaled to the new bounds, and during a
    /// rotation the system holds the transition for it, so the text stays
    /// stretched for an instant before the rotation moves. `sizeChanged`
    /// has already run in `processSizeChange` during this layout; the other
    /// side effects of the frame (scroller, accessibility) run on a later
    /// main-actor turn.
    private func presentResizedFrame(_ surface: TerminalMetalLayerView) {
        withRenderLoopSuspended {
            // One frame can be in flight, and the renderer drops a frame that
            // finds it there, which would leave the resize to the loop.
            guard renderOwner.waitForMetalIdle() else { return }
            // The drawable size changes here, with no frame acquiring one.
            surface.layoutIfNeeded()
            guard let viewState = captureFrameViewState() else { return }
            // The loop's next frame reads the published state; it must see
            // the new bounds, not the ones from before the resize.
            publishFrameViewState(viewState)
            let prepared = prepareFrame(viewState: viewState)
            if prepared == nil {
                guard refreshSnapshotForMetal() else { return }
            }
            surface.setPresentsWithTransaction(true)
            defer { surface.setPresentsWithTransaction(false) }
            renderOwner.renderMetal()
            renderOwner.discardPreparedMetalSnapshot()
            guard let prepared else { return }
            updateCursorPosition(from: prepared.cursor, rowCount: prepared.cursorRowCount)
            scheduleDeferredFrameSideEffects(prepared.mainEffects)
        }
    }
#endif

    open override var contentOffset: CGPoint {
        didSet {
            syncYDispFromContentOffset()
            // Core Graphics also draws from a copied viewport snapshot.
            // A scroll must refresh that snapshot before the next draw.
            if oldValue != contentOffset {
                frameDriver?.markDirty()
            }
        }
    }

    open override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        let pageHeight = max(bounds.height, cellDimension.height)
        let maxOffsetY = max(0, contentSize.height - bounds.height)
        let targetOffsetY: CGFloat

        switch direction {
        case .down, .right, .next:
            targetOffsetY = min(maxOffsetY, contentOffset.y + pageHeight)
        case .up, .left, .previous:
            targetOffsetY = max(0, contentOffset.y - pageHeight)
        default:
            return super.accessibilityScroll(direction)
        }

        guard targetOffsetY != contentOffset.y else {
            return false
        }

        let targetRow: Int
        if targetOffsetY >= maxOffsetY {
            // A partial text row makes the bottom offset smaller than the
            // last display row's offset. Keep the last viewport and follow output.
            targetRow = withTerminal { maxDisplayRow(in: $0.displayBuffer) }
        } else {
            targetRow = Int(floor(targetOffsetY / cellDimension.height))
        }
        scrollTo(row: targetRow, notifyAccessibility: false)
        // Based on WWDC 2019 presentation: argument is nil
        UIAccessibility.post(notification: .pageScrolled, argument: nil)
        return true
    }

    // iOS Keyboard input
    
    // UITextInputTraits
    public var keyboardType: UIKeyboardType {
        get {
            .`default`
        }
    }
    
    public var keyboardAppearance: UIKeyboardAppearance = .`default`
    public var returnKeyType: UIReturnKeyType = .`default`
    
    // This is wrong, but I can not find another good one
    public var textContentType: UITextContentType! = .none
    
    public var isSecureTextEntry: Bool = false
    public var enablesReturnKeyAutomatically: Bool = false
    public var autocapitalizationType: UITextAutocapitalizationType = .none
    public var autocorrectionType: UITextAutocorrectionType = .no
    public var spellCheckingType: UITextSpellCheckingType = .no
    public var smartQuotesType: UITextSmartQuotesType = .no
    public var smartDashesType: UITextSmartDashesType = .no
    public var smartInsertDeleteType: UITextSmartInsertDeleteType = .no
    
    open override var canBecomeFirstResponder: Bool {
        true
    }
    
    open override var canBecomeFocused: Bool {
        true
    }
    
    /// Whether the delete key has anything to act on.
    ///
    /// `open` rather than `public` because the answer belongs to the embedder: this
    /// reports the input-session shadow: what was typed, or after a delete that emptied it,
    /// placeholder spaces for the text left of the cursor (`seedTextInputPlaceholder`). It is
    /// empty at a fresh prompt and at the start of a row, while `deleteBackward()`, already
    /// `open`, sends a backspace in that same state. A host that knows its far side always
    /// has something to delete can say so.
    open var hasText: Bool {
        return !textInputStorage.isEmpty
    }

    func isAutoPeriodReplacement(_ text: String) -> Bool {
        text == "." || text == ". "
    }

    private var isKoreanTextInput: Bool {
        textInputMode?.primaryLanguage?.hasPrefix("ko") == true
    }

    private func normalizedTextForPendingAutoPeriodDelete(_ text: String) -> String? {
        switch text {
        case ".":
            // Some keyboards split auto-period into "." followed by " ".
            return " "
        case ". ":
            return "  "
        default:
            return nil
        }
    }

    func normalizedAutoPeriodReplacementText(_ text: String, oldText: Substring, rangeToReplace: TextRange) -> String? {
        if pendingAutoPeriodDeleteWasSpace, let normalized = normalizedTextForPendingAutoPeriodDelete(text) {
            pendingAutoPeriodDeleteWasSpace = false
            uitiLog("auto-period replacement pending text:\(text.debugDescription) -> \(normalized.debugDescription)")
            return normalized
        }
        guard isAutoPeriodReplacement(text) else { return nil }
        guard rangeToReplace.endPosition.offset == textInputStorage.textInputUTF16Count else { return nil }
        guard oldText.count <= 2 else { return nil }
        guard oldText.allSatisfy({ $0 == " " }) else { return nil }
        if text == "." {
            let normalized = oldText.count == 1 ? " " : String(oldText)
            uitiLog("auto-period replacement range text:\(text.debugDescription) old:\(String(oldText).debugDescription) -> \(normalized.debugDescription)")
            return normalized
        }
        if oldText.count == 1 {
            uitiLog("auto-period replacement range text:\(text.debugDescription) old:\(String(oldText).debugDescription) -> \"  \"")
            return "  "
        }
        uitiLog("auto-period replacement range text:\(text.debugDescription) old:\(String(oldText).debugDescription) -> \(String(oldText).debugDescription)")
        return String(oldText)
    }

    private func normalizedAutoPeriodInsertionText(_ text: String, rangeToReplace: TextRange, hadPendingAutoPeriodDelete: Bool) -> String? {
        guard isAutoPeriodReplacement(text) else { return nil }
        if hadPendingAutoPeriodDelete, let normalized = normalizedTextForPendingAutoPeriodDelete(text) {
            pendingAutoPeriodDeleteWasSpace = false
            uitiLog("auto-period insertion pending text:\(text.debugDescription) -> \(normalized.debugDescription)")
            return normalized
        }
        pendingAutoPeriodDeleteWasSpace = false
        guard text == ". " else { return nil }
        guard rangeToReplace.isEmpty else { return nil }
        guard rangeToReplace.endPosition.offset == textInputStorage.textInputUTF16Count else { return nil }
        guard textInputStorage.last == " " else { return nil }
        uitiLog("auto-period insertion range text:\(text.debugDescription) -> \" \"")
        return " "
    }

    func commitTextInput(_ text: String, applyModifiers: Bool) {
        // Read before the drop: deleting the only typed character, a space, leaves the
        // placeholder in the buffer, and the drop's reset clears the flag.
        let hadPendingAutoPeriodDelete = pendingAutoPeriodDeleteWasSpace
        dropTextInputPlaceholder()
        if !isAutoPeriodReplacement(text) {
            pendingAutoPeriodDeleteWasSpace = false
        }

        switch processPendingKoreanResyllabification(text, applyModifiers: applyModifiers) {
        case .completed:
            return
        case .prefixReinserted:
            break
        case .none:
            if tryResyllabifyKoreanFinalBeforeVowel(text, applyModifiers: applyModifiers) ||
                tryComposeKoreanSyllable(text, applyModifiers: applyModifiers) {
                return
            }
        }

        beginTextInputEdit()

        let rangeToReplace = _markedTextRange ?? _selectedTextRange
        var textToInsert = text
        if let normalized = normalizedAutoPeriodInsertionText(text, rangeToReplace: rangeToReplace, hadPendingAutoPeriodDelete: hadPendingAutoPeriodDelete) {
            textToInsert = normalized
        }
        if textToInsert != text {
            uitiLog("commitTextInput normalized:\(text.debugDescription) -> \(textToInsert.debugDescription)")
        }

        let rangeStartIndex = rangeToReplace.startPosition.offset
        textInputStorage.replaceSubrange(rangeToReplace.fullRange(in: textInputStorage), with: textToInsert)
        _markedTextRange = nil
        let insertedOffset = textInputStorage.textInputValidUTF16Offset(
            rangeStartIndex + textToInsert.textInputUTF16Count,
            rounding: .forward)
        let insertedPosition = TextPosition(offset: insertedOffset)
        _selectedTextRange = TextRange(from: insertedPosition, to: insertedPosition)

        endTextInputEdit()

        if !withTerminal({ $0.keyboardEnhancementFlags }).isEmpty {
            sendKittyTextInput(textToInsert, applyModifiers: applyModifiers)
        } else if applyModifiers && (terminalAccessory?.controlModifier ?? controlModifier) {
            self.send(applyControlToEventCharacters(textToInsert))
            terminalAccessory?.controlModifier = false
            controlModifier = false
        } else if applyModifiers && metaModifier {
            self.send([0x1b])
            self.send(txt: text)
            metaModifier = false
        } else {
            if textToInsert == "\n" {
                resetInputBuffer()
                self.send(data: returnByteSequence [0...])
            } else {
                self.send(txt: textToInsert)
            }
        }

        frameDriver.markDirty()
    }

    func insertTextFromAccessory(_ text: String) {
        commitTextInput(text, applyModifiers: false)
    }

    /*
        Soft keyboard input. Hardware keyboard text input is delivered here; special keys are handled in pressesBegan.
    */
    open func insertText(_ text: String) {
        uitiLog("insertText(\(text.debugDescription)) \(textInputStateDescription())")
        commitTextInput(text, applyModifiers: true)
    }
    private func kittyEncoder() -> KittyKeyboardEncoder {
        let terminalState = withTerminal { terminal in
            (terminal.keyboardEnhancementFlags, terminal.applicationCursor, terminal.applicationKeypad,
             terminal.backarrowKeyMode)
        }
        return KittyKeyboardEncoder(flags: terminalState.0,
                                    applicationCursor: terminalState.1,
                                    applicationKeypad: terminalState.2,
                                    backspaceSendsControlH: backspaceSendsControlH || terminalState.3)
    }

    private func kittyModifiers(from key: UIKey, includeOption: Bool) -> KittyKeyboardModifiers {
        var modifiers: KittyKeyboardModifiers = []
        if key.modifierFlags.contains(.shift) { modifiers.insert(.shift) }
        if key.modifierFlags.contains(.control) { modifiers.insert(.ctrl) }
        if includeOption, key.modifierFlags.contains(.alternate) { modifiers.insert(.alt) }
        if key.modifierFlags.contains(.command) { modifiers.insert(.super) }
        if key.modifierFlags.contains(.alphaShift) { modifiers.insert(.capsLock) }
        return modifiers
    }

    /// Whether Option acts as Meta for this key: on every key when
    /// `optionAsMetaKey` is on, and on the keys the layout composes nothing for
    /// when `optionAsMetaKeyForFunctionalKeys` is on. While the input method
    /// holds marked text, every key belongs to it.
    private func optionIsMeta(for keyCode: UIKeyboardHIDUsage) -> Bool {
        if optionAsMetaKey {
            return true
        }
        guard optionAsMetaKeyForFunctionalKeys, !kittyIsComposing else {
            return false
        }
        return kittyFunctionalKey(for: keyCode) != nil || kittyReturnOrBackspaceKey(for: keyCode) != nil
    }

    /// Whether this is an arrow with Option as its only modifier that keeps its
    /// legacy binding instead of the xterm encoding. Left and Right always move
    /// by word (`ESC b` and `ESC f`), as on macOS. Up and Down send the plain
    /// arrow only while `optionAsMetaKey` is off; with it on, they report Option.
    private func usesLegacyOptionArrow(_ key: UIKey) -> Bool {
        guard key.modifierFlags.intersection([.shift, .control, .alternate, .command]) == .alternate else {
            return false
        }
        switch key.keyCode {
        case .keyboardLeftArrow, .keyboardRightArrow:
            return true
        case .keyboardUpArrow, .keyboardDownArrow:
            return !optionAsMetaKey
        default:
            return false
        }
    }

    private func kittyFunctionalKey(for keyCode: UIKeyboardHIDUsage) -> KittyFunctionalKey? {
        switch keyCode {
        case .keyboardCapsLock, .keyboardLockingCapsLock:
            return .capsLock
        case .keyboardLockingNumLock:
            return .numLock
        case .keyboardScrollLock, .keyboardLockingScrollLock:
            return .scrollLock
        case .keyboardLeftShift:
            return .leftShift
        case .keyboardRightShift:
            return .rightShift
        case .keyboardLeftControl:
            return .leftControl
        case .keyboardRightControl:
            return .rightControl
        case .keyboardLeftAlt:
            return .leftAlt
        case .keyboardRightAlt:
            return .rightAlt
        case .keyboardLeftGUI:
            return .leftSuper
        case .keyboardRightGUI:
            return .rightSuper
        case .keyboardUpArrow:
            return .up
        case .keyboardDownArrow:
            return .down
        case .keyboardLeftArrow:
            return .left
        case .keyboardRightArrow:
            return .right
        case .keyboardPageUp:
            return .pageUp
        case .keyboardPageDown:
            return .pageDown
        case .keyboardHome:
            return .home
        case .keyboardEnd:
            return .end
        case .keyboardInsert:
            return .insert
        case .keyboardDeleteForward:
            return .delete
        case .keyboardEscape:
            return .escape
        case .keyboardTab:
            return .tab
        case .keyboardF1:
            return .f1
        case .keyboardF2:
            return .f2
        case .keyboardF3:
            return .f3
        case .keyboardF4:
            return .f4
        case .keyboardF5:
            return .f5
        case .keyboardF6:
            return .f6
        case .keyboardF7:
            return .f7
        case .keyboardF8:
            return .f8
        case .keyboardF9:
            return .f9
        case .keyboardF10:
            return .f10
        case .keyboardF11:
            return .f11
        case .keyboardF12:
            return .f12
        case .keyboardF13:
            return .f13
        case .keyboardF14:
            return .f14
        case .keyboardF15:
            return .f15
        case .keyboardF16:
            return .f16
        case .keyboardF17:
            return .f17
        case .keyboardF18:
            return .f18
        case .keyboardF19:
            return .f19
        case .keyboardF20:
            return .f20
        case .keyboardF21:
            return .f21
        case .keyboardF22:
            return .f22
        case .keyboardF23:
            return .f23
        case .keyboardF24:
            return .f24
        case .keypadNumLock:
            return .numLock
        case .keypadSlash:
            return .keypadDivide
        case .keypadAsterisk:
            return .keypadMultiply
        case .keypadHyphen:
            return .keypadSubtract
        case .keypadPlus:
            return .keypadAdd
        case .keypadEnter:
            return .keypadEnter
        case .keypad1:
            return .keypad1
        case .keypad2:
            return .keypad2
        case .keypad3:
            return .keypad3
        case .keypad4:
            return .keypad4
        case .keypad5:
            return .keypad5
        case .keypad6:
            return .keypad6
        case .keypad7:
            return .keypad7
        case .keypad8:
            return .keypad8
        case .keypad9:
            return .keypad9
        case .keypad0:
            return .keypad0
        case .keypadPeriod:
            return .keypadDecimal
        case .keypadEqualSign, .keypadEqualSignAS400:
            return .keypadEqual
        case .keypadComma:
            return .keypadSeparator
        case .keyboardPause:
            return .pause
        case .keyboardPrintScreen:
            return .printScreen
        case .keyboardStop:
            return .mediaStop
        case .keyboardMute:
            return .volumeMute
        case .keyboardVolumeUp:
            return .volumeUp
        case .keyboardVolumeDown:
            return .volumeDown
        case .keyboardApplication:
            return .menu
        case .keyboardMenu:
            return .menu
        default:
            return nil
        }
    }

    private func kittyBaseLayoutKey(for keyCode: UIKeyboardHIDUsage) -> UnicodeScalar? {
        func scalar(_ char: Character) -> UnicodeScalar {
            char.unicodeScalars.first!
        }
        switch keyCode {
        case .keyboardA: return scalar("a")
        case .keyboardB: return scalar("b")
        case .keyboardC: return scalar("c")
        case .keyboardD: return scalar("d")
        case .keyboardE: return scalar("e")
        case .keyboardF: return scalar("f")
        case .keyboardG: return scalar("g")
        case .keyboardH: return scalar("h")
        case .keyboardI: return scalar("i")
        case .keyboardJ: return scalar("j")
        case .keyboardK: return scalar("k")
        case .keyboardL: return scalar("l")
        case .keyboardM: return scalar("m")
        case .keyboardN: return scalar("n")
        case .keyboardO: return scalar("o")
        case .keyboardP: return scalar("p")
        case .keyboardQ: return scalar("q")
        case .keyboardR: return scalar("r")
        case .keyboardS: return scalar("s")
        case .keyboardT: return scalar("t")
        case .keyboardU: return scalar("u")
        case .keyboardV: return scalar("v")
        case .keyboardW: return scalar("w")
        case .keyboardX: return scalar("x")
        case .keyboardY: return scalar("y")
        case .keyboardZ: return scalar("z")
        case .keyboard1: return scalar("1")
        case .keyboard2: return scalar("2")
        case .keyboard3: return scalar("3")
        case .keyboard4: return scalar("4")
        case .keyboard5: return scalar("5")
        case .keyboard6: return scalar("6")
        case .keyboard7: return scalar("7")
        case .keyboard8: return scalar("8")
        case .keyboard9: return scalar("9")
        case .keyboard0: return scalar("0")
        case .keyboardHyphen: return scalar("-")
        case .keyboardEqualSign: return scalar("=")
        case .keyboardOpenBracket: return scalar("[")
        case .keyboardCloseBracket: return scalar("]")
        case .keyboardBackslash: return scalar("\\")
        case .keyboardSemicolon: return scalar(";")
        case .keyboardQuote: return scalar("'")
        case .keyboardGraveAccentAndTilde: return scalar("`")
        case .keyboardComma: return scalar(",")
        case .keyboardPeriod: return scalar(".")
        case .keyboardSlash: return scalar("/")
        case .keyboardSpacebar: return scalar(" ")
        default:
            return nil
        }
    }

    private func isKittyModifierKey(_ key: KittyFunctionalKey) -> Bool {
        IOSKittyInputPolicy.isModifierKey(key)
    }

    private var kittyIsComposing: Bool {
        _markedTextRange != nil
    }

    private func kittyTextEvent(from key: UIKey, eventType: KittyKeyboardEventType, text: String? = nil) -> KittyKeyEvent? {
        guard let chars = key.charactersIgnoringModifiers.unicodeScalars.first else {
            return nil
        }
        let baseScalar = String(chars).lowercased().unicodeScalars.first ?? chars
        let shiftedScalar = key.modifierFlags.contains(.shift) ? key.characters.unicodeScalars.first : nil
        let baseLayout = kittyBaseLayoutKey(for: key.keyCode)
        let baseLayoutKey = baseLayout == baseScalar ? nil : baseLayout
        let modifiers = kittyModifiers(from: key, includeOption: optionAsMetaKey)
        return KittyKeyEvent(key: .unicode(baseScalar.value),
                             modifiers: modifiers,
                             eventType: eventType,
                             text: text,
                             shiftedKey: shiftedScalar,
                             baseLayoutKey: baseLayoutKey,
                             composing: kittyIsComposing)
    }

    private func kittyReturnOrBackspaceKey(for keyCode: UIKeyboardHIDUsage) -> KittyFunctionalKey? {
        switch keyCode {
        case .keyboardReturnOrEnter:
            return .enter
        case .keyboardDeleteOrBackspace:
            return .backspace
        default:
            return nil
        }
    }

    private func kittyKeyEvent(from key: UIKey, eventType: KittyKeyboardEventType, text: String? = nil) -> KittyKeyEvent? {
        if let functionKey = kittyFunctionalKey(for: key.keyCode) ?? kittyReturnOrBackspaceKey(for: key.keyCode) {
            let includeOption = optionIsMeta(for: key.keyCode) || functionKey == .leftAlt || functionKey == .rightAlt
            let modifiers = kittyModifiers(from: key, includeOption: includeOption)
            return KittyKeyEvent(key: .functional(functionKey),
                                 modifiers: modifiers,
                                 eventType: eventType,
                                 text: text,
                                 shiftedKey: nil,
                                 baseLayoutKey: nil,
                                 composing: kittyIsComposing)
        }
        return kittyTextEvent(from: key, eventType: eventType, text: text)
    }

    private func kittyTextEventFromText(_ text: String, modifiers: KittyKeyboardModifiers, eventType: KittyKeyboardEventType) -> KittyKeyEvent {
        return KittyKeyEvent(key: .none,
                             modifiers: modifiers,
                             eventType: eventType,
                             text: text,
                             shiftedKey: nil,
                             baseLayoutKey: nil,
                             composing: kittyIsComposing)
    }

    private func kittyTextForFunctionalKey(_ key: KittyFunctionalKey, uiKey: UIKey) -> String? {
        switch key {
        case .keypad0, .keypad1, .keypad2, .keypad3, .keypad4,
             .keypad5, .keypad6, .keypad7, .keypad8, .keypad9,
             .keypadDecimal, .keypadDivide, .keypadMultiply, .keypadSubtract,
             .keypadAdd, .keypadEqual, .keypadSeparator:
            let text = uiKey.characters
            return text.isEmpty ? nil : text
        default:
            return nil
        }
    }

    @discardableResult
    private func sendKittyEvent(_ event: KittyKeyEvent) -> Bool {
        guard let bytes = kittyEncoder().encode(event) else { return false }
        send(bytes)
        return true
    }

    private func sendKittyTextInput(_ text: String, applyModifiers: Bool) {
        let flags = withTerminal { $0.keyboardEnhancementFlags }
        let controlActive = applyModifiers && (terminalAccessory?.controlModifier ?? controlModifier)
        let metaActive = applyModifiers && metaModifier
        if controlActive {
            terminalAccessory?.controlModifier = false
            controlModifier = false
        }
        if metaActive {
            metaModifier = false
        }
        let pendingEvent = pendingKittyKeyEvent
        pendingKittyKeyEvent = nil

        if text == "\n" {
            resetInputBuffer()
            var modifiers: KittyKeyboardModifiers = []
            if let pendingEvent, pendingEvent.key.keyCode == .keyboardReturnOrEnter {
                modifiers = kittyModifiers(from: pendingEvent.key, includeOption: optionIsMeta(for: pendingEvent.key.keyCode))
            }
            if controlActive { modifiers.insert(.ctrl) }
            if metaActive { modifiers.insert(.alt) }
            let hasRealModifiers = !modifiers.subtracting([.capsLock, .numLock]).isEmpty
            if flags.contains(.reportAllKeys) ||
                (hasRealModifiers && !flags.isDisjoint(with: [.disambiguate, .reportEvents])) {
                let sent = sendKittyEvent(KittyKeyEvent(key: .functional(.enter),
                                                        modifiers: modifiers,
                                                        eventType: .press,
                                                        text: nil,
                                                        shiftedKey: nil,
                                                        baseLayoutKey: nil,
                                                        composing: kittyIsComposing))
                if sent, let pendingEvent, pendingEvent.key.keyCode == .keyboardReturnOrEnter {
                    recordReportedKittyPress(pendingEvent.key.keyCode, flags: flags)
                }
            } else {
                send(data: returnByteSequence [0...])
            }
            return
        }

        if controlActive && text.unicodeScalars.count == 1, let scalar = text.unicodeScalars.first {
            let baseScalar = String(scalar).lowercased().unicodeScalars.first ?? scalar
            var modifiers: KittyKeyboardModifiers = [.ctrl]
            if metaActive { modifiers.insert(.alt) }
            let event = KittyKeyEvent(key: .unicode(baseScalar.value),
                                      modifiers: modifiers,
                                      eventType: .press,
                                      text: nil,
                                      shiftedKey: nil,
                                      baseLayoutKey: nil,
                                      composing: kittyIsComposing)
            if sendKittyEvent(event), let pendingEvent {
                recordReportedKittyPress(pendingEvent.key.keyCode, flags: flags)
            }
            return
        }

        let event: KittyKeyEvent
        let reportedKeyCode: UIKeyboardHIDUsage?
        if text.unicodeScalars.count == 1,
           let pendingEvent,
           let kittyEvent = kittyTextEvent(from: pendingEvent.key, eventType: pendingEvent.eventType, text: text) {
            event = kittyEvent
            reportedKeyCode = pendingEvent.key.keyCode
        } else {
            let modifiers: KittyKeyboardModifiers = metaActive ? [.alt] : []
            event = kittyTextEventFromText(text, modifiers: modifiers, eventType: .press)
            reportedKeyCode = nil
        }
        if sendKittyEvent(event), let reportedKeyCode {
            recordReportedKittyPress(reportedKeyCode, flags: flags)
        }
    }

    /// Remembers that a kitty press was reported for a hardware key, so that
    /// `pressesEnded` reports the matching release.
    private func recordReportedKittyPress(_ keyCode: UIKeyboardHIDUsage, flags: KittyKeyboardFlags) {
        guard flags.contains(.reportEvents) else { return }
        reportedKittyPresses.record(keyCode)
    }

    private func sendBackspaceKey(applyModifiers: Bool = false) {
        let flags = withTerminal { $0.keyboardEnhancementFlags }
        let controlActive = applyModifiers && (terminalAccessory?.controlModifier ?? controlModifier)
        let metaActive = applyModifiers && metaModifier
        if controlActive {
            terminalAccessory?.controlModifier = false
            controlModifier = false
        }
        if metaActive {
            metaModifier = false
        }
        if flags.isEmpty {
            let base: UInt8 = controlActive ? ControlCodes.BS : (backspaceKeySendsControlH ? 8 : 0x7f)
            if metaActive {
                send([0x1b, base])
            } else {
                send([base])
            }
            return
        }
        let pendingEvent = pendingKittyKeyEvent
        pendingKittyKeyEvent = nil
        var modifiers: KittyKeyboardModifiers = []
        if let pendingEvent, pendingEvent.key.keyCode == .keyboardDeleteOrBackspace {
            modifiers = kittyModifiers(from: pendingEvent.key, includeOption: optionIsMeta(for: pendingEvent.key.keyCode))
        }
        if controlActive { modifiers.insert(.ctrl) }
        if metaActive { modifiers.insert(.alt) }
        let sent = sendKittyEvent(KittyKeyEvent(key: .functional(.backspace),
                                                modifiers: modifiers,
                                                eventType: .press,
                                                text: nil,
                                                shiftedKey: nil,
                                                baseLayoutKey: nil,
                                                composing: kittyIsComposing))
        if sent, let pendingEvent, pendingEvent.key.keyCode == .keyboardDeleteOrBackspace {
            recordReportedKittyPress(pendingEvent.key.keyCode, flags: flags)
        }
    }

    // Extend the unmarked Korean fallback to compound vowels and finals as
    // well as the first final: 도 + ㅣ -> 되, 안 + ㅎ -> 않, 우 + ㅇ -> 웅.
    private func tryComposeKoreanSyllable(_ text: String, applyModifiers: Bool) -> Bool {
        guard isKoreanTextInput else { return false }
        guard _markedTextRange == nil else { return false }
        guard _selectedTextRange.isEmpty, _selectedTextRange.endPosition.offset == textInputStorage.textInputUTF16Count else { return false }
        guard text.count == 1, let jamo = text.first else { return false }
        guard let lastChar = textInputStorage.last else { return false }
        guard let composed = HangulInput.composeSyllable(base: lastChar, followingJamo: jamo) else { return false }

        uitiLog("koreanComposeSyllable base:\(lastChar) jamo:\(jamo) -> \(composed)")

        beginTextInputEdit()
        textInputStorage.removeLast()
        textInputStorage.append(composed)
        let newOffset = textInputStorage.textInputUTF16Count
        _markedTextRange = nil
        _selectedTextRange = TextRange(from: TextPosition(offset: newOffset), to: TextPosition(offset: newOffset))
        endTextInputEdit()

        sendKoreanReplacement(charactersToDelete: 1, textToInsert: String(composed), applyModifiers: applyModifiers)
        frameDriver.markDirty()
        return true
    }

    /// Completes the delete -> prefix reinsert -> composed syllable sequence
    /// emitted by the Korean iOS keyboard when it moves a final consonant to
    /// the next syllable. When there was a character before the base syllable,
    /// replace UIKit's reinserted prefix with the complete corrected text. At
    /// the start of the input buffer, append the corrected text directly.
    private func processPendingKoreanResyllabification(_ text: String, applyModifiers: Bool) -> PendingKoreanResyllabificationResult {
        guard isKoreanTextInput,
              _markedTextRange == nil,
              _selectedTextRange.isEmpty,
              _selectedTextRange.endPosition.offset == textInputStorage.textInputUTF16Count else {
            resetKoreanResyllabificationTransaction()
            return .none
        }

        switch koreanResyllabificationTransaction.consumeInsertion(text) {
        case .noMatch:
            return .none
        case .prefixReinserted:
            return .prefixReinserted
        case let .replacement(edit):
            guard edit.charactersToDelete <= textInputStorage.count else {
                return .none
            }
            if edit.charactersToDelete > 0 {
                let textToReplace = String(textInputStorage.suffix(edit.charactersToDelete))
                guard edit.textToInsert.hasPrefix(textToReplace) else { return .none }
            }

            uitiLog("koreanResyllabifyTransaction delete:\(edit.charactersToDelete) insert:\(edit.textToInsert.debugDescription)")

            beginTextInputEdit()
            for _ in 0..<edit.charactersToDelete {
                textInputStorage.removeLast()
            }
            textInputStorage.append(contentsOf: edit.textToInsert)
            let newOffset = textInputStorage.textInputUTF16Count
            _markedTextRange = nil
            _selectedTextRange = TextRange(from: TextPosition(offset: newOffset), to: TextPosition(offset: newOffset))
            endTextInputEdit()

            sendKoreanReplacement(charactersToDelete: edit.charactersToDelete,
                                  textToInsert: edit.textToInsert,
                                  applyModifiers: applyModifiers)
            frameDriver.markDirty()
            return .completed
        }
    }

    // If a vowel follows a syllable with a final consonant, Korean IMEs can
    // reinterpret that final consonant as the initial consonant of the next
    // syllable. For example, "핫" + "ㅔ" must replace "핫" with "하세",
    // preserving the previous syllable instead of sending only "세".
    private func tryResyllabifyKoreanFinalBeforeVowel(_ text: String, applyModifiers: Bool) -> Bool {
        guard isKoreanTextInput else { return false }
        guard _markedTextRange == nil else { return false }
        guard _selectedTextRange.isEmpty, _selectedTextRange.endPosition.offset == textInputStorage.textInputUTF16Count else { return false }
        guard text.count == 1, let vowel = text.first else { return false }
        guard HangulInput.vowelIndexByJamo[vowel] != nil else { return false }
        guard let lastChar = textInputStorage.last else { return false }
        guard let edit = HangulInput.resyllabificationEdit(base: lastChar, followingVowel: vowel) else { return false }

        uitiLog("koreanResyllabifyFinal base:\(lastChar) vowel:\(vowel) delete:\(edit.charactersToDelete) insert:\(edit.textToInsert.debugDescription)")

        beginTextInputEdit()
        for _ in 0..<edit.charactersToDelete {
            textInputStorage.removeLast()
        }
        textInputStorage.append(contentsOf: edit.textToInsert)
        let newOffset = textInputStorage.textInputUTF16Count
        _markedTextRange = nil
        _selectedTextRange = TextRange(from: TextPosition(offset: newOffset), to: TextPosition(offset: newOffset))
        endTextInputEdit()

        sendKoreanReplacement(charactersToDelete: edit.charactersToDelete,
                              textToInsert: edit.textToInsert,
                              applyModifiers: applyModifiers)
        frameDriver.markDirty()
        return true
    }

    private func sendKoreanReplacement(charactersToDelete: Int, textToInsert: String, applyModifiers: Bool) {
        let kittyEnabled = !withTerminal { $0.keyboardEnhancementFlags }.isEmpty
        let pendingEvent = kittyEnabled ? pendingKittyKeyEvent : nil
        if kittyEnabled {
            // The backspaces are synthetic. Keep the input key for the text
            // event so the encoder can report its matching release.
            pendingKittyKeyEvent = nil
        }
        sendCountedBackspaceKeys(charactersToDelete)
        if kittyEnabled {
            pendingKittyKeyEvent = pendingEvent
            sendKittyTextInput(textToInsert, applyModifiers: applyModifiers)
        } else {
            send(txt: textToInsert)
        }
    }

    private func trackKoreanResyllabificationDeletion(_ deletedText: Substring, range: TextRange) {
        guard isKoreanTextInput,
              _markedTextRange == nil,
              range.endPosition.offset == textInputStorage.textInputUTF16Count else {
            resetKoreanResyllabificationTransaction()
            return
        }

        koreanResyllabificationTransaction.begin(deletedText: String(deletedText))
    }

    func ensureCaretIsVisible ()
    {
        let shouldUpdate = withTerminal { terminal -> Bool in
            guard !terminal.synchronizedOutputActive else { return false }
            let displayBuffer = terminal.displayBuffer
            let realCaret = displayBuffer.y + displayBuffer.yBase
            let viewportEnd = displayBuffer.yDisp + displayBuffer.rows
            return userScrolling || terminal.userScrolling || realCaret >= viewportEnd || realCaret < displayBuffer.yDisp
        }
        if shouldUpdate {
            resetManualScrollTracking()
            updateScroller()
        }
    }
    
    open func deleteBackward() {
        uitiLog("deleteBackward() \(textInputStateDescription())")

        // after backward deletion, marked range is always cleared, and length of selected range is always zero
        let rangeToDelete = _markedTextRange ?? _selectedTextRange
        var rangeStartPosition = rangeToDelete.startPosition
        var rangeStartIndex = rangeStartPosition.offset
        if rangeToDelete.isEmpty {
            resetKoreanResyllabificationTransaction()
            if (terminalAccessory?.controlModifier ?? controlModifier) || metaModifier {
                resetInputBuffer()
                sendCountedBackspaceKeys(1, applyModifiers: true)
                seedTextInputPlaceholder()
                return
            }
            // If there is no selected text, delete the character before the cursor

            if rangeStartIndex == 0 {
                // This is the case when the user hits backspace, but there is no text in the
                // text input buffer.  This happens for example when text has been pasted.
                // In that scenario, we should just send the backspace character to the terminal
                pendingAutoPeriodDeleteWasSpace = false
                sendCountedBackspaceKeys(1)
                uitiLog("deleteBackward() no text to delete, sending backspace")
                // Only an empty buffer: the cursor can be at its start with text after it
                // (moved there with the space-bar trackpad).
                seedTextInputPlaceholder()
                return
            }

            beginTextInputEdit()

            guard let deleteRange = textInputStorage.textInputCharacterRange(beforeUTF16Offset: rangeStartIndex) else {
                pendingAutoPeriodDeleteWasSpace = false
                sendCountedBackspaceKeys(1)
                uitiLog("deleteBackward() no text to delete, sending backspace")
                endTextInputEdit()
                return
            }
            rangeStartIndex = textInputStorage.textInputUTF16Offset(of: deleteRange.lowerBound)
            let deletedChar = textInputStorage[deleteRange]
            let deletingAtEnd = rangeStartPosition.offset == textInputStorage.textInputUTF16Count
            pendingAutoPeriodDeleteWasSpace = deletingAtEnd && deletedChar == " " && _markedTextRange == nil
            textInputStorage.removeSubrange(deleteRange)
            rangeStartPosition = TextPosition(offset: rangeStartIndex)

            sendCountedBackspaceKeys(1)
        } else {
            pendingAutoPeriodDeleteWasSpace = false
            beginTextInputEdit()
            // Send as many backspaces that are in the range to delete. When on auto-repeat, after a some time
            // pressing the backspace, it will delete chunks of text at a time.
            let oldText = textInputStorage[rangeToDelete.fullRange(in: textInputStorage)]
            trackKoreanResyllabificationDeletion(oldText, range: rangeToDelete)
            sendCountedBackspaceKeys(oldText.count)

            textInputStorage.removeSubrange(rangeToDelete.fullRange(in: textInputStorage))
        }

        _markedTextRange = nil
        _selectedTextRange = TextRange(from: rangeStartPosition, to: rangeStartPosition)

        endTextInputEdit()
        seedTextInputPlaceholder()
    }

    enum SendData {
        case text(String)
        case bytes([UInt8])
    }
    
    func sendData (data: SendData?)
    {
        switch data {
        case .bytes(let b):
            self.send (b)
        case .text(let txt):
            self.send (txt: txt)
        default:
            break
        }
    }
 
    open override func becomeFirstResponder() -> Bool {
        let response = super.becomeFirstResponder()
        if response {
            caretView?.updateCursorStyle()
            withTerminal { $0.setTerminalFocus(true) }
#if canImport(MetalKit)
            frameDriver.markDirty()
#endif
        }
        return response
    }
    
    open override func resignFirstResponder() -> Bool {
        let code = super.resignFirstResponder()
        
        if code {
            withTerminal { $0.setTerminalFocus(false) }
            caretView?.updateCursorStyle()
#if canImport(MetalKit)
            frameDriver.markDirty()
#endif
            stopAllKeyRepeats()
            reportedKittyPresses.removeAll()
            
            terminalAccessory?.cancelTimer()
        }
        return code
    }
    private var keyRepeats: [UIKeyboardHIDUsage: Timer] = [:]
    private var reportedKittyPresses = IOSKittyReportedPresses<UIKeyboardHIDUsage>()

    /// Starts auto-repeat for `keyCode`. As with a hardware keyboard, only
    /// the most recent key repeats, so any other repeat stops first. The
    /// release of a different key does not stop this repeat.
    private final func startKeyRepeat(for keyCode: UIKeyboardHIDUsage,
                                _ tick: @escaping @MainActor @Sendable (TerminalView) -> Void) {
        stopAllKeyRepeats()
        let timer = Timer(fire: Date(timeInterval: 0.4, since: Date()),
                          interval: 0.1,
                          repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                tick(self)
            }
        }
        keyRepeats[keyCode] = timer
        RunLoop.current.add(timer, forMode: .default)
    }

    private func stopKeyRepeat(for keyCode: UIKeyboardHIDUsage) {
        keyRepeats.removeValue(forKey: keyCode)?.invalidate()
    }

    private func stopAllKeyRepeats() {
        for timer in keyRepeats.values {
            timer.invalidate()
        }
        keyRepeats.removeAll()
    }

    private struct PendingKittyKeyEvent {
        let key: UIKey
        let eventType: KittyKeyboardEventType
    }

    private var pendingKittyKeyEvent: PendingKittyKeyEvent?
    
    /// It looks like sending carriage return works on Unix and Windows remote hosts, so add that, but keeping a public
    /// property in case someone needs the return key to send different sequences.
    public var returnByteSequence: [UInt8] = [13]
    
    open override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var didHandleEvent = false
        let wasCommandActive = commandActive
        let terminalState = withTerminal { terminal in
            (terminal.keyboardEnhancementFlags, terminal.applicationCursor)
        }
        let kittyFlags = terminalState.0

        for press in presses {
            guard let key = press.key else { continue }
            if key.keyCode == .keyboardLeftShift || key.keyCode == .keyboardRightShift {
                activeShiftKeys.insert(key.keyCode)
                if !shiftActive {
                    shiftActive = true
                    invalidatePointerForHiddenOverrideIfNeeded()
                }
            }
        }

        if _markedTextRange != nil {
            pendingKittyKeyEvent = nil
            for press in presses {
                guard let key = press.key,
                      let functionKey = kittyFunctionalKey(for: key.keyCode),
                      IOSKittyInputPolicy.shouldReportModifierDuringComposition(
                        key: functionKey,
                        flags: kittyFlags),
                      let kittyEvent = kittyKeyEvent(from: key, eventType: .press),
                      sendKittyEvent(kittyEvent) else {
                    continue
                }
                if kittyFlags.contains(.reportEvents) {
                    reportedKittyPresses.record(key.keyCode)
                }
            }
            super.pressesBegan(presses, with: event)
            return
        }
        if !kittyFlags.isEmpty {
            pendingKittyKeyEvent = nil
        }
        
        for press in presses {
            guard let key = press.key else { continue }
            if key.keyCode == .keyboardLeftGUI || key.keyCode == .keyboardRightGUI {
                activeCommandKeys.insert(key.keyCode)
            }
            if key.modifierFlags.contains(.command) || !activeCommandKeys.isEmpty {
                commandActive = true
            }
            uitiLog("pressesBegan keyCode:\(key.keyCode) chars:\(key.characters.debugDescription) ignoring:\(key.charactersIgnoringModifiers.debugDescription) modifiers:\(key.modifierFlags)")
            if kittyFlags.isEmpty,
               key.modifierFlags.contains(.command),
               !(key.modifierFlags.contains(.alternate) && key.charactersIgnoringModifiers == "o") {
                continue
            }
            if kittyFlags.isEmpty,
               !key.modifierFlags.contains(.command),
               (!key.modifierFlags.contains(.alternate) || optionIsMeta(for: key.keyCode)),
               !usesLegacyOptionArrow(key),
               let functionKey = kittyFunctionalKey(for: key.keyCode),
               !isKittyModifierKey(functionKey) {
                let modifiers = kittyModifiers(from: key, includeOption: optionIsMeta(for: key.keyCode))
                let isUnmodifiedPageKey = IOSKittyInputPolicy.shouldScrollPageLocally(
                    key: functionKey,
                    modifiers: modifiers,
                    applicationCursor: terminalState.1)
                if isUnmodifiedPageKey {
                    if functionKey == .pageUp {
                        pageUp()
                    } else {
                        pageDown()
                    }
                    didHandleEvent = true
                    continue
                }
                let functionKeyText = kittyTextForFunctionalKey(functionKey, uiKey: key)
                let pressEvent = KittyKeyEvent(key: .functional(functionKey),
                                               modifiers: modifiers,
                                               eventType: .press,
                                               text: functionKeyText,
                                               shiftedKey: nil,
                                               baseLayoutKey: nil,
                                               composing: kittyIsComposing)
                if sendKittyEvent(pressEvent) {
                    didHandleEvent = true
                    startKeyRepeat(for: key.keyCode) { view in
                        let repeatEvent = IOSKittyInputPolicy.repeatEvent(
                            from: pressEvent,
                            eventType: .repeatPress,
                            composing: view.kittyIsComposing)
                        _ = view.sendKittyEvent(repeatEvent)
                    }
                }
                continue
            }
            // Meta+Enter and Meta+Backspace. The encoder selects the bytes:
            // UIKit supplies U+0008 as the characters of Backspace, but the
            // key sends DEL unless `backspaceSendsControlH` or DECBKM is set.
            if kittyFlags.isEmpty,
               !key.modifierFlags.contains(.command),
               metaModifier || (key.modifierFlags.contains(.alternate) && optionIsMeta(for: key.keyCode)),
               let specialKey = kittyReturnOrBackspaceKey(for: key.keyCode) {
                var modifiers = kittyModifiers(from: key, includeOption: false)
                modifiers.insert(.alt)
                if terminalAccessory?.controlModifier ?? controlModifier {
                    modifiers.insert(.ctrl)
                    terminalAccessory?.controlModifier = false
                    controlModifier = false
                }
                metaModifier = false
                resetInputBuffer()
                let pressEvent = KittyKeyEvent(key: .functional(specialKey),
                                               modifiers: modifiers,
                                               eventType: .press,
                                               text: nil,
                                               shiftedKey: nil,
                                               baseLayoutKey: nil,
                                               composing: kittyIsComposing)
                if sendKittyEvent(pressEvent) {
                    didHandleEvent = true
                    startKeyRepeat(for: key.keyCode) { view in
                        let repeatEvent = IOSKittyInputPolicy.repeatEvent(
                            from: pressEvent,
                            eventType: .repeatPress,
                            composing: view.kittyIsComposing)
                        _ = view.sendKittyEvent(repeatEvent)
                    }
                }
                continue
            }
            if !kittyFlags.isEmpty {
                if key.modifierFlags.contains([.alternate, .command]) && key.charactersIgnoringModifiers == "o" {
                    optionAsMetaKey.toggle()
                    didHandleEvent = true
                    continue
                }
                let repeatEventType: KittyKeyboardEventType = kittyFlags.contains(.reportEvents) ? .repeatPress : .press
                if let functionKey = kittyFunctionalKey(for: key.keyCode) {
                    let isModifierKey = isKittyModifierKey(functionKey)
                    if isModifierKey && !kittyFlags.contains(.reportAllKeys) {
                        continue
                    }
                    let includeOption = optionIsMeta(for: key.keyCode) || functionKey == .leftAlt || functionKey == .rightAlt
                    let modifiers = kittyModifiers(from: key, includeOption: includeOption)
                    if IOSKittyInputPolicy.shouldScrollPageLocally(
                        key: functionKey,
                        modifiers: modifiers,
                        applicationCursor: terminalState.1) {
                        if functionKey == .pageUp {
                            pageUp()
                        } else {
                            pageDown()
                        }
                        didHandleEvent = true
                        continue
                    }
                    let functionKeyText = kittyTextForFunctionalKey(functionKey, uiKey: key)
                    let pressEvent = KittyKeyEvent(key: .functional(functionKey),
                                                   modifiers: modifiers,
                                                   eventType: .press,
                                                   text: functionKeyText,
                                                   shiftedKey: nil,
                                                   baseLayoutKey: nil,
                                                   composing: kittyIsComposing)
                    if sendKittyEvent(pressEvent) {
                        didHandleEvent = true
                        if kittyFlags.contains(.reportEvents) {
                            reportedKittyPresses.record(key.keyCode)
                        }
                        if !isModifierKey {
                            startKeyRepeat(for: key.keyCode) { view in
                                let repeatEvent = IOSKittyInputPolicy.repeatEvent(
                                    from: pressEvent,
                                    eventType: repeatEventType,
                                    composing: view.kittyIsComposing)
                                _ = view.sendKittyEvent(repeatEvent)
                            }
                        }
                    }
                    continue
                }
                if let specialKey = kittyReturnOrBackspaceKey(for: key.keyCode) {
                    var modifiers = kittyModifiers(from: key, includeOption: optionIsMeta(for: key.keyCode))
                    let controlActive = terminalAccessory?.controlModifier ?? controlModifier
                    let metaActive = metaModifier
                    if controlActive { modifiers.insert(.ctrl) }
                    if metaActive { modifiers.insert(.alt) }
                    let hasRealModifiers = !modifiers.subtracting([.capsLock, .numLock]).isEmpty
                    let handlesDirectly =
                        (hasRealModifiers && !kittyFlags.isDisjoint(with: [.disambiguate, .reportEvents, .reportAllKeys]))
                        || (kittyFlags.contains([.reportAllKeys, .reportEvents]) && !isKoreanTextInput)
                    if handlesDirectly {
                        if controlActive {
                            terminalAccessory?.controlModifier = false
                            controlModifier = false
                        }
                        if metaActive {
                            metaModifier = false
                        }
                        resetInputBuffer()
                        let pressEvent = KittyKeyEvent(key: .functional(specialKey),
                                                       modifiers: modifiers,
                                                       eventType: .press,
                                                       text: nil,
                                                       shiftedKey: nil,
                                                       baseLayoutKey: nil,
                                                       composing: kittyIsComposing)
                        if sendKittyEvent(pressEvent) {
                            didHandleEvent = true
                            if kittyFlags.contains(.reportEvents) {
                                reportedKittyPresses.record(key.keyCode)
                            }
                            startKeyRepeat(for: key.keyCode) { view in
                                let repeatEvent = IOSKittyInputPolicy.repeatEvent(
                                    from: pressEvent,
                                    eventType: repeatEventType,
                                    composing: view.kittyIsComposing)
                                _ = view.sendKittyEvent(repeatEvent)
                            }
                        }
                        continue
                    }
                }
                if key.modifierFlags.contains(.control) || (optionAsMetaKey && key.modifierFlags.contains(.alternate)) {
                    if let kittyEvent = kittyTextEvent(from: key, eventType: .press),
                       sendKittyEvent(kittyEvent) {
                        didHandleEvent = true
                        if kittyFlags.contains(.reportEvents) {
                            reportedKittyPresses.record(key.keyCode)
                        }
                        startKeyRepeat(for: key.keyCode) { view in
                            let repeatEvent = IOSKittyInputPolicy.repeatEvent(
                                from: kittyEvent,
                                eventType: repeatEventType,
                                composing: view.kittyIsComposing)
                            _ = view.sendKittyEvent(repeatEvent)
                        }
                        continue
                    }
                }
                pendingKittyKeyEvent = PendingKittyKeyEvent(key: key, eventType: .press)
                continue
            }
                
            var data: SendData? = nil

            switch key.keyCode {
            case .keyboardCapsLock:
                break // ignored
            case .keyboardLeftAlt:
                break // ignored
            case .keyboardLeftControl:
                break // ignored
            case .keyboardLeftGUI:
                commandActive = true
                break // ignored
            case .keyboardLeftShift:
                break // ignored
            case .keyboardLockingCapsLock:
                break // ignored
            case .keyboardLockingNumLock:
                break // ignored
            case .keyboardLockingScrollLock:
                break // ignored
            case .keyboardRightAlt:
                break // ignored
            case .keyboardRightControl:
                break // ignored
            case .keyboardRightGUI:
                commandActive = true
                break // ignored
            case .keyboardRightShift:
                break // ignored
            case .keyboardScrollLock:
                break // ignored
            case .keyboardUpArrow:
                data = .bytes (withTerminal({ $0.applicationCursor }) ? EscapeSequences.moveUpApp : EscapeSequences.moveUpNormal)
            case .keyboardDownArrow:
                data = .bytes (withTerminal({ $0.applicationCursor }) ? EscapeSequences.moveDownApp : EscapeSequences.moveDownNormal)
            case .keyboardLeftArrow:
                if key.modifierFlags.contains ([.alternate]) {
                    data = .bytes (EscapeSequences.emacsBack)
                } else if key.modifierFlags.contains ([.control]) {
                    data = .bytes (EscapeSequences.controlLeft)
                } else {
                    data = .bytes (withTerminal({ $0.applicationCursor }) ? EscapeSequences.moveLeftApp : EscapeSequences.moveLeftNormal)
                }
            case .keyboardRightArrow:
                if key.modifierFlags.contains ([.alternate]) {
                    data = .bytes (EscapeSequences.emacsForward)
                } else if key.modifierFlags.contains ([.control]) {
                    data = .bytes (EscapeSequences.controlRight)
                } else {
                    data = .bytes (withTerminal({ $0.applicationCursor }) ? EscapeSequences.moveRightApp : EscapeSequences.moveRightNormal)
                }
            case .keyboardPageUp:
                if withTerminal({ $0.applicationCursor }) {
                    data = .bytes (EscapeSequences.cmdPageUp)
                } else {
                    pageUp()
                }

            case .keyboardPageDown:
                if withTerminal({ $0.applicationCursor }) {
                    data = .bytes (EscapeSequences.cmdPageDown)
                } else {
                    pageDown()
                }
            case .keyboardHome:
                data = .bytes (withTerminal({ $0.applicationCursor }) ? EscapeSequences.moveHomeApp : EscapeSequences.moveHomeNormal)
                
            case .keyboardEnd:
                data = .bytes (withTerminal({ $0.applicationCursor }) ? EscapeSequences.moveEndApp : EscapeSequences.moveEndNormal)
            case .keyboardDeleteForward:
                data = .bytes (EscapeSequences.cmdDelKey)
                
            case .keyboardEscape:
                data = .bytes ([0x1b])
                
            case .keyboardInsert:
                print (".keyboardInsert ignored")
                break
                
            case .keyboardTab:
                if key.modifierFlags.contains ([.shift]) {
                    data = .bytes (EscapeSequences.cmdBackTab)
                } else {
                    data = .bytes ([9])
                }

            case .keyboardF1:
                data = .bytes (EscapeSequences.cmdF [0])
            case .keyboardF2:
                data = .bytes (EscapeSequences.cmdF [1])
            case .keyboardF3:
                data = .bytes (EscapeSequences.cmdF [2])
            case .keyboardF4:
                data = .bytes (EscapeSequences.cmdF [3])
            case .keyboardF5:
                data = .bytes (EscapeSequences.cmdF [4])
            case .keyboardF6:
                data = .bytes (EscapeSequences.cmdF [5])
            case .keyboardF7:
                data = .bytes (EscapeSequences.cmdF [6])
            case .keyboardF8:
                data = .bytes (EscapeSequences.cmdF [7])
            case .keyboardF9:
                data = .bytes (EscapeSequences.cmdF [8])
            case .keyboardF10:
                data = .bytes (EscapeSequences.cmdF [9])
            case .keyboardF11:
                data = .bytes (EscapeSequences.cmdF [10])
            case .keyboardF12:
                data = .bytes (EscapeSequences.cmdF [11])
            case .keyboardF13, .keyboardF14, .keyboardF15, .keyboardF16,
                 .keyboardF17, .keyboardF18, .keyboardF19, .keyboardF20, .keyboardF21,
                 .keyboardF22, .keyboardF23, .keyboardF24:
                break
            case .keyboardPause, .keyboardStop, .keyboardMute, .keyboardVolumeUp, .keyboardVolumeDown:
                break
                
            default:
                if key.modifierFlags.contains ([.alternate, .command]) && key.charactersIgnoringModifiers == "o" {
                    optionAsMetaKey.toggle()
                } else if (key.modifierFlags.contains (.alternate) && optionAsMetaKey) || metaModifier {
                    // Meta prefixes the Control-transformed character for a
                    // combined chord, just as in the enhanced keyboard encoder.
                    if key.modifierFlags.contains(.control) {
                        let controlBytes = applyControlToEventCharacters(key.charactersIgnoringModifiers)
                        if controlBytes.isEmpty {
                            // Keep the legacy Meta input for keys with no Control mapping.
                            data = .text("\u{1b}\(key.charactersIgnoringModifiers)")
                        } else {
                            data = .bytes([0x1b] + controlBytes)
                        }
                    } else {
                        data = .text("\u{1b}\(key.charactersIgnoringModifiers)")
                    }
                    metaModifier = false
                } else if key.modifierFlags.contains (.control) {
                    let controlBytes = applyControlToEventCharacters(key.charactersIgnoringModifiers)
                    if !controlBytes.isEmpty {
                        data = .bytes(controlBytes)
                    }
                }
            }
            if let sendableData = data {
                didHandleEvent = true
                startKeyRepeat(for: key.keyCode) { view in
                    view.sendData(data: sendableData)
                }
                sendData (data: sendableData)
            }
        }
        if commandActive != wasCommandActive {
            if let point = lastPointerLocation {
                reportLinkIfNeeded(at: point, modifiers: [.command], force: true)
                updateLinkHighlightIfNeeded(at: point, modifiers: [.command], force: true)
            }
            if linkHighlightMode == .alwaysWithModifier {
                withTerminal { $0.updateFullScreen() }
            }
            if linkHighlightMode == .alwaysWithModifier || linkHighlightMode == .hoverWithModifier {
                frameDriver.markDirty()
            }
        }
        if didHandleEvent == false {
            super.pressesBegan(presses, with: event)
        }
    }
    
    open override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let wasCommandActive = commandActive
        for press in presses {
            guard let key = press.key else { continue }
            stopKeyRepeat(for: key.keyCode)
            switch key.keyCode {
            case .keyboardLeftGUI, .keyboardRightGUI:
                activeCommandKeys.remove(key.keyCode)
            case .keyboardLeftShift, .keyboardRightShift:
                activeShiftKeys.remove(key.keyCode)
            default:
                break
            }
        }
        commandActive = !activeCommandKeys.isEmpty
        let wasShiftActive = shiftActive
        shiftActive = !activeShiftKeys.isEmpty
        if shiftActive != wasShiftActive {
            invalidatePointerForHiddenOverrideIfNeeded()
        }
        if !commandActive {
            lastReportedLink = nil
            if linkHighlightMode == .hoverWithModifier {
                let oldRange = linkHighlightRange
                linkHighlightRange = nil
                invalidateLinkHighlight(oldRange: oldRange, newRange: nil)
            }
        }
        if commandActive != wasCommandActive {
            if linkHighlightMode == .alwaysWithModifier {
                withTerminal { $0.updateFullScreen() }
            }
            if linkHighlightMode == .alwaysWithModifier || linkHighlightMode == .hoverWithModifier {
                frameDriver.markDirty()
            }
        }
        let flags = withTerminal { $0.keyboardEnhancementFlags }
        for press in presses {
            guard let key = press.key else { continue }
            let wasReported = reportedKittyPresses.finish(key.keyCode)
            if flags.contains(.reportEvents),
               wasReported,
               var kittyEvent = kittyKeyEvent(from: key, eventType: .release, text: nil) {
                // A composition can start after this key's press. The matching
                // release must still reach the application.
                kittyEvent.composing = false
                _ = sendKittyEvent(kittyEvent)
            }
        }
        super.pressesEnded(presses, with: event)
    }

    open override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let flags = withTerminal { $0.keyboardEnhancementFlags }
        for press in presses {
            // A press with no key is not a keyboard key. Do not reset the
            // state of keys whose press was reported: their release events
            // must still be sent when they end.
            guard let key = press.key else { continue }
            stopKeyRepeat(for: key.keyCode)
            let wasReported = reportedKittyPresses.finish(key.keyCode)
            if flags.contains(.reportEvents),
               wasReported,
               var kittyEvent = kittyKeyEvent(from: key, eventType: .release, text: nil) {
                kittyEvent.composing = false
                _ = sendKittyEvent(kittyEvent)
            }
            if key.keyCode == .keyboardLeftGUI || key.keyCode == .keyboardRightGUI {
                activeCommandKeys.remove(key.keyCode)
            }
            if key.keyCode == .keyboardLeftShift || key.keyCode == .keyboardRightShift {
                activeShiftKeys.remove(key.keyCode)
            }
        }
        commandActive = !activeCommandKeys.isEmpty
        let wasShiftActive = shiftActive
        shiftActive = !activeShiftKeys.isEmpty
        if shiftActive != wasShiftActive {
            invalidatePointerForHiddenOverrideIfNeeded()
        }
        super.pressesCancelled(presses, with: event)
    }
    
    nonisolated let selectionChangePending = Locked(false)
    
    var buttonBackgroundColor: UIColor = .white
    var buttonShadowColor: UIColor = .black
    var buttonColor: UIColor = .black
    var buttonDarkBackgroundColor: UIColor = .systemGray
    func setupKeyboardButtonColors ()
    {
        func getColor (_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> UIColor {
            return UIColor (red: r/255.0, green: g/255.0, blue: b/255.0, alpha: 1.0)
        }
        if traitCollection.userInterfaceStyle == .dark {
            buttonBackgroundColor = UIColor (red: 150/255.0, green: 150/255.0, blue: 150/255.0, alpha: 1)
            buttonShadowColor = UIColor (red: 26/255.0, green: 26/255.0, blue: 26/255.0, alpha: 1)
            buttonColor = .white
            buttonDarkBackgroundColor = getColor (117, 117, 117)
        } else {
            buttonBackgroundColor = UIColor (red: 1, green: 1, blue: 1, alpha: 1)
            buttonShadowColor = UIColor (red: 139/255.0, green: 141/255.0, blue: 144/255.0, alpha: 1)
            buttonColor = .black
            buttonDarkBackgroundColor = getColor (180, 184, 193)
        }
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
    /**
     * Opacity of the terminal's default background, in the 0...1 range (values are clamped).
     *
     * On iOS the default background is painted by the view's layer, so the
     * opacity is carried in the alpha of `layer.backgroundColor`; the view
     * behind the terminal shows through when the value is below 1.
     */
    public var backgroundOpacity: CGFloat {
        get {
            return layer.backgroundColor?.alpha ?? 1.0
        }
        set {
            let clamped = max (0.0, min (1.0, newValue))
            if let background = layer.backgroundColor {
                layer.backgroundColor = background.copy (alpha: clamped)
            }
            colorsChanged ()
        }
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
    nonisolated private let mouseModeState = Locked<Terminal.MouseMode>(.off)
    nonisolated private let mouseShiftCaptureState = Locked(false)
    nonisolated private let mousePointerShapeState = Locked<MousePointerShape?>(nil)

    /// The active screen's OSC 22 pointer shape, or nil for the usual pointer.
    /// This copied read does not take the terminal lock.
    public var currentMousePointerShape: MousePointerShape? {
        mousePointerShapeState.withLock { $0 }
    }

    nonisolated open func bell(source: Terminal) {
        // See the macOS view and io-gaps.md G9: push and forget, debounce at
        // the drain.
        eventQueue.post(.bell)
    }

    /// Applies one coalesced event. Main thread.
    func applyTerminalEvent (_ event: TerminalEvent) {
        switch event {
        case .bufferActivated:
            resetManualScrollTracking()
            updateScroller()
            refreshProgramScrollGesture()
        case .mouseModeChanged:
            #if os(iOS)
            invalidatePointerForHiddenOverrideIfNeeded()
            #endif
        case .mousePointerShapeChanged:
            #if os(iOS)
            if #available(iOS 13.4, *) {
                pointerInteraction?.invalidate()
            }
            #endif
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

    /// Plays the default bell. On iOS, it gives haptic feedback. On visionOS,
    /// it does nothing.
    ///
    /// The default implementation of ``TerminalViewDelegate/bell(source:)``
    /// calls this method. A delegate that gets a bell and wants the default
    /// bell also calls it.
    public func playDefaultBell () {
        #if os(iOS)
        let generator = UINotificationFeedbackGenerator()
        generator.notificationOccurred(.warning)
        #endif
    }

    /// Briefly flashes the view with the foreground color, the "visual bell"
    func flashVisualBell ()
    {
        let flash = CALayer()
        flash.frame = bounds
        flash.backgroundColor = nativeForegroundColor.cgColor
        flash.opacity = 0
        layer.addSublayer(flash)
        CATransaction.begin()
        CATransaction.setCompletionBlock { flash.removeFromSuperlayer() }
        let animation = CAKeyframeAnimation(keyPath: "opacity")
        animation.values = [0.0, 0.35, 0.0]
        animation.keyTimes = [0, 0.3, 1]
        animation.duration = 0.2
        flash.add(animation, forKey: "visualBell")
        CATransaction.commit()
    }

    public nonisolated func progressReport(source: Terminal, report: Terminal.ProgressReport) {
        onMain { [weak self] in
            self?.handleProgressReport(report)
        }
    }

    nonisolated open func selectionChanged(source: Terminal) {
        let mustSchedule = selectionChangePending.withLock { pending in
            guard !pending else { return false }
            pending = true
            return true
        }
        guard mustSchedule else { return }
        onMain { [weak self] in
            guard let self, self.terminal != nil else { return }
            self.selectionChangePending.withLock { $0 = false }

            self.inputDelegate?.selectionWillChange (self)
            self.inputDelegate?.selectionDidChange(self)
 
            // Every renderer: the Core Graphics path draws from
            // the render snapshot, which only a frame tick refreshes, so
            // `setNeedsDisplay` alone repaints the previous frame.
            self.invalidateTerminalContents()

            if !self.withTerminal({ _ in self.selection.active }) {
                UIMenuController.shared.hideMenu()
                self.withTerminal { _ in self.selection.selectNone() }
                self.disableSelectionPanGesture()
            }
        }
    }

    nonisolated open func isProcessTrusted(source: Terminal) -> Bool {
        true
    }

    nonisolated open func cellSizeInPixels(source: Terminal) -> (width: Int, height: Int)? {
        cachedCellPixelSizeValue()
    }

    nonisolated open func terminalControlBytesForPaste(source: Terminal) -> Set<UInt8> {
        TerminalPasteControls.approximateTerminalControlBytes
    }
    
    nonisolated open func mouseModeChanged(source: Terminal) {
        let mouseMode = source.mouseMode
        mouseModeState.withLock { $0 = mouseMode }
        mouseShiftCaptureState.withLock { $0 = source.mouseShiftCapture }
        eventQueue.post(.mouseModeChanged)
        onMain { [weak self] in
            guard let self else { return }
            self.refreshProgramScrollGesture(mouseMode: mouseMode)
        }
    }

    nonisolated open func supportsMousePointerShape(source: Terminal, shape: MousePointerShape) -> Bool {
        #if os(iOS)
        switch shape {
        case .hidden, .defaultShape, .text, .verticalText, .crosshair, .cell:
            return true
        case .nResize, .eResize, .sResize, .wResize,
             .neResize, .nwResize, .seResize, .swResize,
             .ewResize, .nsResize, .neswResize, .nwseResize,
             .colResize, .rowResize, .move, .allScroll:
            if #available(iOS 15, *) {
                return true
            }
            return false
        default:
            return false
        }
        #else
        return false
        #endif
    }

    nonisolated open func mousePointerShapeChanged(source: Terminal) {
        mousePointerShapeState.withLock { $0 = source.mousePointerShape }
        eventQueue.post(.mousePointerShapeChanged)
    }

    private func refreshProgramScrollGesture(mouseMode: Terminal.MouseMode? = nil) {
        pointerScrollAccumulator.reset()
        let capturesProgramScroll = withTerminal { terminal in
            ProgramScrollRouting.capturesGesture(
                allowMouseReporting: allowMouseReporting,
                mouseTracking: (mouseMode ?? terminal.mouseMode) != .off,
                alternateBuffer: terminal.isDisplayBufferAlternate)
        }
        if capturesProgramScroll {
            enableMousePanGesture()
        } else {
            disableMousePanGesture()
        }
    }
    
    nonisolated open func setTerminalTitle(source: Terminal, title: String) {
        let capturedTitle = title
        onMain { [weak self] in
            guard let self else { return }
            self.terminalDelegate?.setTerminalTitle(source: self, title: capturedTitle)
        }
    }
  
    nonisolated open func sizeChanged(source: Terminal) {
        let cols = source.cols
        let rows = source.rows
        onMain { [weak self] in
            guard let self else { return }
            self.terminalDelegate?.sizeChanged(source: self, newCols: cols, newRows: rows)
            self.updateScroller()
        }
    }
  
    nonisolated open func setTerminalIconTitle(source: Terminal, title: String) {
        let _ = title
    }
  
    // Terminal.Delegate method implementation
    nonisolated open func windowCommand(source: Terminal, command: Terminal.WindowManipulationCommand) -> [UInt8]? {
        switch command {
        case .reportTextAreaPixelDimension, .reportTerminalWindowPixelDimension:
            guard let cellSize = cellSizeInPixels(source: source) else { return nil }
            let height = cellSize.height * source.rows
            let width = cellSize.width * source.cols
            return source.cc.CSI + "4;\(height);\(width)t".utf8
        case .reportSizeOfScreenInPixels:
            guard let cellSize = cellSizeInPixels(source: source) else { return nil }
            let height = cellSize.height * source.rows
            let width = cellSize.width * source.cols
            return source.cc.CSI + "5;\(height);\(width)t".utf8
        case .reportCellSizeInPixels:
            guard let cellSize = cellSizeInPixels(source: source) else { return nil }
            return source.cc.CSI + "6;\(cellSize.height);\(cellSize.width)t".utf8
        default:
            return nil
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

    /// UIKit has no primary selection, so only the standard clipboard exists.
    @MainActor
    func kittyPlatformTypeIdentifiers(location: KittyClipboardLocation) -> [String]? {
        guard location == .standard else { return nil }
        return UIPasteboard.general.types
    }

    @MainActor
    func kittyPlatformChangeCount(location: KittyClipboardLocation) -> UInt64 {
        guard location == .standard else { return 0 }
        return UInt64(bitPattern: Int64(UIPasteboard.general.changeCount))
    }

    /// The data stored under one platform type identifier.
    @MainActor
    func kittyPlatformData(location: KittyClipboardLocation, identifier: String) -> Data? {
        guard location == .standard else { return nil }
        return UIPasteboard.general.data(forPasteboardType: identifier)
    }

    /// Publishes every entry as one logical pasteboard item.
    @MainActor
    func kittyPlatformPublish(
        location: KittyClipboardLocation,
        items: [(identifier: String, data: Data)]
    ) -> KittyClipboardWriteResult {
        guard location == .standard else { return .unsupported }
        var item: [String: Any] = [:]
        for entry in items {
            item[entry.identifier] = entry.data
        }
        UIPasteboard.general.setItems([item])
        return .success
    }

    public nonisolated func iTermContent (source: Terminal, content: ArraySlice<UInt8>) {
        let capturedContent = Array(content)
        onMain { [weak self] in
            guard let self else { return }
            self.terminalDelegate?.iTermContent(source: self, content: capturedContent[...])
        }
    }

    // Keep new stored properties at the end of the class. Moving the existing
    // render-path fields changes their Release layout and can reduce throughput.
    nonisolated let kittyClipboardBridge = AppleKittyClipboardBridge()
    private var pointerScrollAccumulator = WheelDistanceAccumulator<ProgramScrollRoute>()
    private var pointerScrollDelegate: PointerScrollGestureDelegate?
    private var singleTapDelegate: SingleTapGestureDelegate?
    /// First tap's buffer position before its focus action can resize the terminal.
    private var focusTap: FocusTap?
    var floatingCursorTracker = FloatingCursorTracker()
    private var longPressGesture: UILongPressGestureRecognizer?
    var pointerDragGesture: TerminalPointerDragGestureRecognizer?
    private var pointerDragDelegate: PointerDragGestureDelegate?
    private var pointerDragActive = false
    private var pointerDragMotionFilter = PointerDragMotionFilter()

    private struct FocusTap {
        let timestamp: TimeInterval
        let position: Position
        let columns: Int
        weak var line: BufferLine?
        let recycleGeneration: UInt64
    }
}

@MainActor
private final class PointerDragGestureDelegate: NSObject, UIGestureRecognizerDelegate {
    private weak var terminalView: TerminalView?

    init(terminalView: TerminalView) {
        self.terminalView = terminalView
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        terminalView?.shouldCapturePointerDrag(gestureRecognizer) ?? false
    }
}

@MainActor
private final class PointerScrollGestureDelegate: NSObject, UIGestureRecognizerDelegate {
    private weak var terminalView: TerminalView?

    init(terminalView: TerminalView) {
        self.terminalView = terminalView
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        terminalView?.shouldCapturePointerScroll(gestureRecognizer) ?? false
    }
}

@MainActor
private final class SingleTapGestureDelegate: NSObject, UIGestureRecognizerDelegate {
    private weak var terminalView: TerminalView?
    private weak var doubleTap: UIGestureRecognizer?

    init(terminalView: TerminalView, doubleTap: UIGestureRecognizer) {
        self.terminalView = terminalView
        self.doubleTap = doubleTap
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRequireFailureOf otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        guard otherGestureRecognizer === doubleTap else { return false }
        return !(terminalView?.singleTapSkipsDoubleTapWait(gestureRecognizer) ?? false)
    }
}

@MainActor
private final class SelectionPanGestureDelegate: NSObject, UIGestureRecognizerDelegate {
    private weak var terminalView: TerminalView?

    init(terminalView: TerminalView) {
        self.terminalView = terminalView
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        terminalView?.selectionPanShouldBeRequiredToFailBy(otherGestureRecognizer) ?? false
    }
}

// Default implementations for TerminalViewDelegate

extension TerminalViewDelegate {    
    public func requestOpenLink (source: TerminalView, request: TerminalLinkRequest)
    {
        requestOpenLinkWithoutDeprecationWarning(source: source, link: request.link, params: request.params)
    }

    public func requestOpenLink (source: TerminalView, link: String, params: [String:String])
    {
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

extension TerminalView: UIAccessibilityReadingContent {
    private func accessibilityBaseAttributes() -> [NSAttributedString.Key: Any] {
        terminal.terminalLock.preconditionLocked()
        return getAttributes(CharData.defaultAttr, withUrl: false) ?? [.font: fontSet.normal]
    }

    private func accessibilityAttributedLine(_ row: Int, endCol: Int = -1) -> NSAttributedString {
        withTerminal { _ in
            accessibilityAttributedLineLocked(row, endCol: endCol)
        }
    }

    private func accessibilityAttributedLineLocked(_ row: Int, endCol: Int = -1) -> NSAttributedString {
        terminal.terminalLock.preconditionLocked()
        guard row >= 0, row < terminal.displayBuffer.lines.count else {
            return NSAttributedString(string: "")
        }

        let line = terminal.displayBuffer.lines[row]
        let rawLimit = endCol == -1 ? line.count : min(endCol, line.count)
        let lineLimit = min(rawLimit, line.getTrimmedLength())
        guard line.hasAnyContent(), lineLimit > 0 else {
            return NSAttributedString(string: "")
        }

        let result = NSMutableAttributedString()
        var column = 0
        while column < lineLimit {
            let cell = line.packedView(at: column)
            let width = max(1, Int(cell.width))
            let text = cell.code == 0 ? " " : cell.getText()
            let attributes = getAttributes(cell.attribute, withUrl: false)
                ?? accessibilityBaseAttributes()
            result.append(NSAttributedString(string: text, attributes: attributes))
            column += width
        }
        return result
    }

    private func accessibilityAttributedDisplayText(start: Position, end: Position) -> NSAttributedString {
        withTerminal { _ in
            accessibilityAttributedDisplayTextLocked(start: start, end: end)
        }
    }

    private func accessibilityAttributedDisplayTextLocked(start: Position, end: Position) -> NSAttributedString {
        terminal.terminalLock.preconditionLocked()
        let buffer = terminal.displayBuffer
        guard !buffer.lines.isEmpty else {
            return NSAttributedString(string: "")
        }

        var start = start
        var end = end

        switch Position.compare(start, end) {
        case .equal:
            return NSAttributedString(string: "")
        case .after:
            swap(&start, &end)
        case .before:
            break
        }

        guard start.row >= 0, start.row <= buffer.lines.count else {
            return NSAttributedString(string: "")
        }

        if end.row >= buffer.lines.count {
            end.row = buffer.lines.count - 1
        }

        let newline = NSAttributedString(string: "\n", attributes: accessibilityBaseAttributes())
        var lines: [NSMutableAttributedString] = [NSMutableAttributedString()]
        var currentLine = lines[0]
        var blanks: [NSMutableAttributedString] = []

        func addBlanks() {
            guard !blanks.isEmpty else {
                return
            }
            for blank in blanks {
                lines.append(blank)
            }
            currentLine = blanks.last!
            blanks.removeAll()
        }

        var bufferLine = buffer.lines[start.row]
        if bufferLine.hasAnyContent() {
            currentLine.append(accessibilityAttributedLineLocked(start.row, endCol: start.row < end.row ? -1 : end.col))
        }

        var line = start.row + 1
        var isWrapped = false
        while line < end.row {
            bufferLine = buffer.lines[line]
            isWrapped = bufferLine.isWrapped

            if bufferLine.hasAnyContent() {
                addBlanks()

                if !isWrapped {
                    currentLine = NSMutableAttributedString()
                    lines.append(currentLine)
                }

                currentLine.append(accessibilityAttributedLineLocked(line))
            } else {
                if !isWrapped || blanks.isEmpty {
                    blanks.append(NSMutableAttributedString())
                }
            }

            line += 1
        }

        if end.row != start.row {
            bufferLine = buffer.lines[end.row]
            if bufferLine.hasAnyContent() {
                addBlanks()

                isWrapped = bufferLine.isWrapped
                if !isWrapped {
                    currentLine = NSMutableAttributedString()
                    lines.append(currentLine)
                }

                currentLine.append(accessibilityAttributedLineLocked(end.row, endCol: end.col))
            }
        }

        let result = NSMutableAttributedString()
        for (index, attributedLine) in lines.enumerated() {
            if index > 0 {
                result.append(newline)
            }
            result.append(attributedLine)
        }
        return result
    }

    public func accessibilityLineNumber(for point: CGPoint) -> Int {
        return Int(floor(max(point.y,0) / cellDimension.height))
    }
    
    func startingLine(forLineNumber lineNumber: Int) -> Int {
        withTerminal { _ in
            startingLineLocked(forLineNumber: lineNumber)
        }
    }

    func startingLineLocked(forLineNumber lineNumber: Int) -> Int {
        terminal.terminalLock.preconditionLocked()
        var startingLine = lineNumber
        while startingLine >= 1 {
            startingLine -= 1
            if terminal.buffer.lines[startingLine + 1].isWrapped {
                continue
            }
            let start = Position(col: 0, row: startingLine)
            let end = Position(col: terminal.buffer.lines[startingLine].count, row: startingLine)
            let text =  terminal.getDisplayText(start: start, end: end)
            if (text.count != terminal.buffer.lines[startingLine].count || text.last != " ") {
                // previous line is incomplete. Don't use it
                startingLine += 1
                break
            }
        }
        return startingLine
    }

    func endingLine(forLineNumber lineNumber: Int) -> Int {
        withTerminal { _ in
            endingLineLocked(forLineNumber: lineNumber)
        }
    }

    func endingLineLocked(forLineNumber lineNumber: Int) -> Int {
        terminal.terminalLock.preconditionLocked()
        var endingLine = lineNumber
        while (endingLine < terminal.buffer.lines.count - 1) {
            // A row that wraps onto the next continues whatever its text, so
            // read the text only where the line could end: reading every row
            // of a line wrapped over thousands of them made each VoiceOver
            // query of it slow.
            if !terminal.buffer.lines[endingLine + 1].isWrapped {
                let start = Position(col: 0, row: endingLine)
                let end = Position(col: terminal.buffer.lines[endingLine].count, row: endingLine)
                let text =  terminal.getDisplayText(start: start, end: end)
                if text.count != terminal.buffer.lines[endingLine].count || text.last != " " {
                    // this line is incomplete. We stop here.
                    break
                }
            }
            endingLine += 1
        }
        return endingLine
    }

    public func accessibilityContent(forLineNumber lineNumber: Int) -> String? {
        withTerminal { terminal in
            let startingLine = startingLineLocked(forLineNumber: lineNumber)
            let endingLine = endingLineLocked(forLineNumber: lineNumber)
            let start = Position(col: 0, row: startingLine)
            let end = Position(col: terminal.buffer.lines[endingLine].count,
                               row: endingLine)
            return terminal.getDisplayText(start: start, end: end)
        }
    }

    public func accessibilityFrame(forLineNumber lineNumber: Int) -> CGRect {
        let topVisibleLine = Int(contentOffset.y/cellDimension.height)
        let offset = contentOffset.y - CGFloat(topVisibleLine) * cellDimension.height
        let metrics = withTerminal { terminal in
            let startingLine = startingLineLocked(forLineNumber: lineNumber)
            let endingLine = endingLineLocked(forLineNumber: lineNumber)
            return (startingLine: startingLine,
                    endingLine: endingLine,
                    columnCount: terminal.buffer.lines[lineNumber].count)
        }
        let verticalWidth = CGFloat(metrics.endingLine - metrics.startingLine + 1)
        let lineOffset =  cellDimension.height * CGFloat (metrics.startingLine - topVisibleLine + 1)
        let lineOrigin = CGPoint(x: 0, y: lineOffset)
        let rect = CGRect(
            x: lineOrigin.x,
            y: lineOrigin.y + 3 - offset,
            width: CGFloat(metrics.columnCount) * cellDimension.width,
            height: verticalWidth * cellDimension.height)
        return rect
    }

    public func accessibilityPageContent() -> String? {
        let pageHeight = max(bounds.height, cellDimension.height)
        let lines = Int(floor(pageHeight/cellDimension.height))
        let startLine = Int(floor(contentOffset.y / cellDimension.height))
        return withTerminal { terminal in
            let start = Position(col: 0, row: startLine)
            let end = Position(col: terminal.buffer.lines[startLine].count,
                               row: startLine + lines)
            return terminal.getDisplayText(start: start, end: end)
        }
    }

    public func accessibilityAttributedContent(forLineNumber lineNumber: Int) -> NSAttributedString? {
        withTerminal { terminal in
            let startingLine = startingLineLocked(forLineNumber: lineNumber)
            let endingLine = endingLineLocked(forLineNumber: lineNumber)
            let start = Position(col: 0, row: startingLine)
            let end = Position(col: terminal.buffer.lines[endingLine].count,
                               row: endingLine)
            return accessibilityAttributedDisplayTextLocked(start: start, end: end)
        }
    }

    public func accessibilityAttributedPageContent() -> NSAttributedString? {
        let pageHeight = max(bounds.height, cellDimension.height)
        let lines = Int(floor(pageHeight/cellDimension.height))
        let startLine = Int(floor(contentOffset.y / cellDimension.height))
        return withTerminal { terminal in
            let start = Position(col: 0, row: startLine)
            let end = Position(col: terminal.buffer.lines[startLine].count,
                               row: startLine + lines)
            return accessibilityAttributedDisplayTextLocked(start: start, end: end)
        }
    }
}


#if canImport(UIKit) && DEBUG
#Preview {
    SwiftUITerminalView { t in
        t.nativeBackgroundColor = UIColor.blue
        t.selectedTextBackgroundColor = UIColor.red
        t.caretColor = UIColor.blue
        t.feed(text: "🖐🏾 or 👩‍👩‍👦‍👦")
    }
}
#endif

#endif

#endif // !SWIFTTERM_EMBEDDED
