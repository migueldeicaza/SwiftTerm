//
//  AppleTerminalView.swift
//
// Shared code for UIKit and Appkit for the terminal view
//
//  Created by Miguel de Icaza on 4/21/20.
//
#if os(macOS) || os(iOS) || os(visionOS)
import Foundation
import CoreGraphics
import CoreText
#if canImport(MetalKit)
import MetalKit
#endif
#if canImport(ImageIO)
import ImageIO
#endif
import SwiftUI

let SwiftTermUnderlineStyleKey = NSAttributedString.Key("SwiftTermUnderlineStyle")

#if os(iOS) || os(visionOS)
import UIKit
typealias TTColor = UIColor
typealias TTFont = UIFont
typealias TTRect = CGRect
typealias TTBezierPath = UIBezierPath
public typealias TTImage = UIImage
#endif

#if os(macOS)
import AppKit
typealias TTColor = NSColor
typealias TTFont = NSFont
typealias TTRect = CGRect
typealias TTBezierPath = NSBezierPath
public typealias TTImage = NSImage
#endif

/// Controls how links are discovered during pointer/hover tracking in terminal views.
public enum LinkReporting {
    /// Disable link tracking.
    case none
    /// Track only explicit hyperlinks (OSC 8 payloads).
    case explicit
    /// Track explicit hyperlinks first, then fall back to implicit URL detection.
    case implicit
}

/// Controls how links are highlighted and whether click/tap activation is allowed.
public enum LinkHighlightMode {
    /// Underline only when hovering the matched link.
    case hover
    /// Underline only when hovering and the modifier key is pressed.
    case hoverWithModifier
    /// Always underline explicit links.
    case always
    /// Underline explicit links only while the modifier is pressed.
    case alwaysWithModifier
}

/// A rendered fragment that starts at a specific column and contains a run of
/// characters that all occupy the same number of columns.
struct ViewLineSegment {
    let column: Int
    let columnWidth: Int
    let characterCount: Int
    let attributedString: NSAttributedString
    /// Maps every UTF-16 unit of attributedString to the ordinal of the cell
    /// it belongs to, so glyphs can be positioned by cell (combining marks
    /// share their base's cell instead of shifting the column grid).
    let utf16ToCellOrdinal: [Int]
    /// True when every cell contributed exactly one UTF-16 unit, so the map
    /// is the identity and glyph index arithmetic can position runs directly.
    let utf16IsCellIdentity: Bool

    var columnSpan: Int {
        return max(0, characterCount * columnWidth)
    }

    @inline(__always)
    func cellOrdinal(forUTF16 index: Int) -> Int {
        if index >= 0 && index < utf16ToCellOrdinal.count {
            return utf16ToCellOrdinal[index]
        }
        return max(0, utf16ToCellOrdinal.last ?? 0)
    }
}

/// Attribute key and value pinning CoreText to left-to-right layout. Shared
/// constants, so adding them to a batch dictionary allocates nothing.
private let ltrWritingDirectionKey = NSAttributedString.Key(kCTWritingDirectionAttributeName as String)
private let ltrWritingDirectionValue: [NSNumber] = [NSNumber(value: 2)]

// Raw attribute keys as NSString, so per-run lookups on the unbridged
// CTRunGetAttributes dictionary neither bridge the dictionary nor the key.
private let fontKeyNS = NSAttributedString.Key.font.rawValue as NSString
private let foregroundKeyNS = NSAttributedString.Key.foregroundColor.rawValue as NSString
private let backgroundKeyNS = NSAttributedString.Key.backgroundColor.rawValue as NSString
private let selectionBackgroundKeyNS = NSAttributedString.Key.selectionBackgroundColor.rawValue as NSString
private let underlineStyleKeyNS = NSAttributedString.Key.underlineStyle.rawValue as NSString
private let strikethroughStyleKeyNS = NSAttributedString.Key.strikethroughStyle.rawValue as NSString

/// Values the draw passes need from a CTRun, extracted once per run so both
/// passes share them and the full attribute dictionary is never bridged on
/// undecorated runs.
struct PreparedRun {
    let run: CTRun
    let font: TTFont?
    let foregroundColor: TTColor?
    let backgroundColor: TTColor?
    /// True when the run carries underline or strikethrough attributes.
    let hasDecorations: Bool
    let attributes: NSDictionary
}

/// Cache of CGColors derived from drawing colors. Deriving a CGColor is
/// expensive (macOS 26 runs EDR-headroom evaluation on every conversion), and
/// the draw loops convert the same few colors repeatedly. Main-thread only,
/// like the CoreGraphics draw path that uses it; cleared in colorsChanged so
/// palette or appearance updates repopulate it.
private var cgColorCache: [TTColor: CGColor] = [:]

@inline(__always)
private func cachedCGColor(_ color: TTColor) -> CGColor {
    if let cg = cgColorCache[color] {
        return cg
    }
    if cgColorCache.count >= 1024 {
        cgColorCache.removeAll(keepingCapacity: true)
    }
    let cg = color.cgColor
    cgColorCache[color] = cg
    return cg
}

func clearCGColorCache() {
    cgColorCache.removeAll(keepingCapacity: true)
}

/// Fonts resolved for characters the base font cannot render (an Arabic cell
/// under a Latin monospace font, say). Without this, every isolated cell's
/// CTLine re-runs CoreText's font-fallback cascade on every frame, which
/// costs orders of magnitude more than the actual glyph drawing.
private struct FallbackFontKey: Hashable {
    let baseFont: ObjectIdentifier
    let character: Character
}
private var fallbackFontCache: [FallbackFontKey: TTFont] = [:]

private func resolvedFont(for character: Character, base: TTFont) -> TTFont {
    let key = FallbackFontKey(baseFont: ObjectIdentifier(base), character: character)
    if let cached = fallbackFontCache[key] {
        return cached
    }
    if fallbackFontCache.count >= 1024 {
        fallbackFontCache.removeAll(keepingCapacity: true)
    }
    let text = String(character) as CFString
    let resolved = CTFontCreateForString(base as CTFont, text,
                                         CFRange(location: 0, length: CFStringGetLength(text)))
    let font = resolved as TTFont
    fallbackFontCache[key] = font
    return font
}

/// CTLines keyed by their attributed string. Scrolling redraws recreate the
/// same shaped rows dozens of times a second (one row higher each frame), so
/// value-keyed reuse hits almost always; hashing a short attributed string is
/// far cheaper than relayout. Keys are immutable copies, entries are evicted
/// by the size bound, and stale entries are impossible because the key holds
/// every input that shaped the line. Main-thread only, like the draw path.
private var ctLineCache: [NSAttributedString: CTLine] = [:]

/// Only short segments are cached: they are the isolated BiDi cells whose
/// relayout (font-fallback cascade included) dwarfs the hash cost, and their
/// small population keeps the hit rate high. Long segments change too often
/// for value-keyed reuse to beat the extra hashing and key snapshot.
private let ctLineCacheMaxLength = 8

private func cachedCTLine(_ text: NSAttributedString) -> CTLine {
    guard text.length <= ctLineCacheMaxLength else {
        return CTLineCreateWithAttributedString(text)
    }
    if let line = ctLineCache[text] {
        return line
    }
    if ctLineCache.count >= 2048 {
        ctLineCache.removeAll(keepingCapacity: true)
    }
    let line = CTLineCreateWithAttributedString(text)
    // The builder hands us NSMutableAttributedString; snapshot the key.
    ctLineCache[text.copy() as! NSAttributedString] = line
    return line
}

// Holds the information used to render a line
struct ViewLineInfo {
    // Contains the generated segments for this line
    var segments: [ViewLineSegment]
    // contains an array of (image, column where the image was found)
    var images: [TerminalImage]?
    var kittyPlaceholders: [KittyPlaceholderCell]
    var blockElements: [BlockElementRenderItem]
    var boxDrawings: [BoxDrawingRenderItem]
    var powerlineGlyphs: [PowerlineRenderItem]
}

/// How to place a single glyph within its `columnWidth`-cell slot.
///
/// Full-width (CJK) and other substituted glyphs would otherwise be pinned to
/// the left edge of their slot, which dumps the slack between the glyph's
/// advance and the slot width onto the right of every cell — the phantom gap
/// reported for CJK text. ``GlyphSlotFit`` centers the glyph's advance box in
/// the slot so the slack is split evenly instead, matching Terminal.app and the
/// centering Ghostty applies to wide glyphs (its glyph constraint with
/// `align: .center`). As a safety net it also constrains a glyph whose ink
/// overflows its slot — too wide for the columns, or too tall for the cell —
/// scaling it down to fit and re-centering it vertically. That fit-to-cell guard
/// is in the spirit of Ghostty's `size` constraint; it is not Ghostty's
/// cap-height CJK down-scaling (#8709), which corrects an up-scaling we never do.
/// `dx`/`dy` are point offsets applied to the glyph origin; `scale` is a uniform
/// downscale (`<= 1`).
struct GlyphSlotFit {
    var dx: CGFloat = 0
    var dy: CGFloat = 0
    var scale: CGFloat = 1

    static let identity = GlyphSlotFit()

    var isIdentity: Bool { dx == 0 && dy == 0 && scale == 1 }
}

extension TerminalView {

    typealias CellDimension = CGSize

    var effectiveNativeForegroundColor: TTColor {
#if os(macOS)
        terminal.reverseColors ? nativeBackgroundColor : nativeForegroundColor
#else
        guard terminal.reverseColors else { return nativeForegroundColor }
        if nativeBackgroundColor.cgColor.alpha > 0 {
            return nativeBackgroundColor
        }
        if let savedBackground = reverseColorsSavedLayerBackground {
            return TTColor(cgColor: savedBackground)
        }
        return nativeBackgroundColor
#endif
    }

    var effectiveNativeBackgroundColor: TTColor {
        terminal.reverseColors ? nativeForegroundColor : nativeBackgroundColor
    }

    var effectiveCaretColor: TTColor {
        cursorColorIsDefault ? effectiveNativeForegroundColor : caretColor
    }

    var effectiveCaretTextColor: TTColor {
        cursorTextColorIsDefault
            ? effectiveNativeBackgroundColor
            : (caretTextColor ?? effectiveNativeForegroundColor)
    }

#if os(macOS)
    /// Controls whether font smoothing (sub-pixel rendering) is enabled during glyph drawing.
    /// Set to `false` to get thinner strokes on Retina displays, matching iTerm2's "Thin strokes" setting.
    /// Defaults to `true` (standard macOS font smoothing).
    @objc open var fontSmoothing: Bool {
        get { _fontSmoothing }
        set { _fontSmoothing = newValue }
    }
#endif

    /// Multiplier for vertical line spacing. 1.0 = default (ascent + descent + leading).
    /// Set to 1.1 for 110% vertical spacing (matches iTerm2's vertical spacing setting).
    /// Triggers a font reset and terminal resize when changed.
    @objc open var lineSpacing: CGFloat {
        get { _lineSpacing }
        set {
            _lineSpacing = newValue
            resetFont()
        }
    }

    func resetCaches ()
    {
        self.attributes = [:]
        self.urlAttributes = [:]
        self.colors = Array(repeating: nil, count: 256)
        self.trueColors = [:]
    }
    
    // This is invoked when the font changes to recompute state
    func resetFont()
    {
        resetCaches()
        self.cellDimension = computeFontDimensions ()
        if (frame.width > 0) && (frame.height > 0) {
            // Use getEffectiveWidth so the scroller's reserved width is taken
            // into account, matching processSizeChange(). Computing columns from
            // the raw frame width here would over-count by the scroller width,
            // so zooming the font in and back out would drift the column count.
            let newCols = Int(getEffectiveWidth(size: frame.size) / cellDimension.width)
            let newRows = Int(frame.height / cellDimension.height)
            resize(cols: newCols, rows: newRows)
        }
        updateCaretView()
        
        #if os(macOS)
        needsDisplay = true
        #else
        setNeedsDisplay(frame)
        #endif
    }
    
    func updateCaretView ()
    {
        guard let caretView else { return }
        caretView.frame.size = CGSize(width: cellDimension.width, height: cellDimension.height)
        caretView.updateCursorStyle()
    }
    
    /// The frame used by the caretView
    public var caretFrame: CGRect {
        return caretView?.frame ?? CGRect.zero
    }
    
    func setupOptions(width: CGFloat, height: CGFloat)
    {
        resetCaches ()
        // Calculation assume that all glyphs in the font have the same advancement.
        // Get the ascent + descent + leading from the font, already scaled for the font's size
        self.cellDimension = computeFontDimensions ()

        let zeroSizedView = width == 0 && height == 0
        let creatingTerminal = terminal == nil
        var terminalOptions = terminal?.options ?? startupOptions
        if !zeroSizedView {
            terminalOptions.cols = Int(width / cellDimension.width)
            terminalOptions.rows = Int(height / cellDimension.height)
        }

        if creatingTerminal {
            terminal = Terminal(delegate: self, options: terminalOptions)
        } else if !zeroSizedView {
            terminal.options = terminalOptions
            terminal.setup(isReset: false)
        }
        if creatingTerminal {
            terminal.backgroundColor = Color.defaultBackground
            terminal.foregroundColor = Color.defaultForeground
        }

        selection = SelectionService(terminal: terminal)
        
        // Install carret view
        if caretView == nil {
            let v = CaretView(frame: CGRect(origin: .zero, size: CGSize(width: cellDimension.width, height: cellDimension.height)), cursorStyle: terminal.options.cursorStyle, terminal: self)
            addSubview(v)
            caretView = v
        } else {
            updateCaretView ()
        }
        
        search = SearchService (terminal: terminal)
        
        #if os(macOS)
        needsDisplay = true
        #else
        setNeedsDisplay(frame)
        #endif
    }

    /// Returns the underlying terminal emulator that the `TerminalView` is a view for
    public func getTerminal () -> Terminal
    {
        return terminal
    }
    
    /// This function computes the new columns and rows for the terminal when a pixel-size changes
    /// Returns true if this changed the number of columns/rows, false otherwise
    @discardableResult
    func processSizeChange (newSize: CGSize) -> Bool {
        if newSize.width == 0 && newSize.height == 0 {
            return false
        }
        let newRows = Int (newSize.height / cellDimension.height)
        let newCols = Int (getEffectiveWidth (size: newSize) / cellDimension.width)
        
        if newCols != terminal.cols || newRows != terminal.rows {
            selection.active = false
            terminal.resize (cols: newCols, rows: newRows)
            
            // These used to be outside
            accessibility.invalidate ()
            search.invalidate ()
            
            terminalDelegate?.sizeChanged (source: self, newCols: newCols, newRows: newRows)
           
            updateScroller()
            return true
        }
        return false
    }
    
    // Computes the font dimensions once font.normal has been set
    func computeFontDimensions () -> CellDimension
    {
        let lineAscent = CTFontGetAscent (fontSet.normal)
        let lineDescent = CTFontGetDescent (fontSet.normal)
        let lineLeading = CTFontGetLeading (fontSet.normal)
        let cellHeight = ceil((lineAscent + lineDescent + lineLeading) * _lineSpacing)
        #if os(macOS)
        // The following is a more robust way of getting the largest ascii character width, but comes with a performance hit.
        // See: https://github.com/migueldeicaza/SwiftTerm/issues/286
        // var sizes = UnsafeMutablePointer<NSSize>.allocate(capacity: 95)
        // let ctFont = (font as CTFont)
        // var glyphs = (32..<127).map { CTFontGetGlyphWithName(ctFont, String(Unicode.Scalar($0)) as CFString) }
        // withUnsafePointer(to: glyphs[0]) { glyphsPtr in
        //     fontSet.normal.getAdvancements(NSSizeArray(sizes), forCGGlyphs: glyphsPtr, count: 95)
        // }
        // let cellWidth = (0..<95).reduce(into: 0) { partialResult, idx in
        //     partialResult = max(partialResult, sizes[idx].width)
        // }
        let glyph = fontSet.normal.glyph(withName: "W")
        let cellWidth = fontSet.normal.advancement(forGlyph: glyph).width
        #else
        let fontAttributes = [NSAttributedString.Key.font: fontSet.normal]
        let cellWidth = "W".size(withAttributes: fontAttributes).width
        #endif
        // Snap to pixel grid to avoid sub-pixel seams between adjacent cells
        let scale = backingScaleFactor()
        let snappedWidth = (cellWidth * scale).rounded() / scale
        let snappedHeight = ceil(cellHeight * scale) / scale
        return CellDimension(width: max(1, snappedWidth), height: max(min(snappedHeight, 8192), 1))
    }

    /// Computes how to center `glyph` within its `columnWidth`-cell slot (and
    /// scale it down if its ink overflows). Returns ``GlyphSlotFit/identity`` for
    /// ordinary single-cell glyphs, so Latin text in a monospace font is rendered
    /// exactly as before and the hot path stays untouched. Shared by the
    /// CoreGraphics and Metal glyph renderers so they stay pixel-consistent.
    func glyphSlotFit (font: CTFont, glyph: CGGlyph, columnWidth: Int) -> GlyphSlotFit
    {
        // Only wide cells need adjusting: a single-width glyph in a monospace
        // font already fills its cell, so we skip the metric lookups entirely.
        guard columnWidth >= 2, cellDimension != nil else { return .identity }

        let cellWidth = cellDimension.width
        let cellHeight = cellDimension.height
        let slotWidth = CGFloat(columnWidth) * cellWidth

        var g = glyph
        var advance = CGSize.zero
        CTFontGetAdvancesForGlyphs(font, .horizontal, &g, &advance, 1)
        guard advance.width > 0 else { return .identity }

        var ink = CGRect.zero
        CTFontGetBoundingRectsForGlyphs(font, .horizontal, &g, &ink, 1)

        // Scale down only when the ink would spill outside its slot (rare; this
        // protects oversized substitute glyphs). Never enlarge.
        var scale: CGFloat = 1
        if ink.width > slotWidth || ink.height > cellHeight, ink.width > 0, ink.height > 0 {
            scale = max(0.1, min(min(slotWidth / ink.width, cellHeight / ink.height), 1))
        }

        // Center the (scaled) advance box horizontally in the slot. Centering by
        // advance rather than ink keeps glyphs that are intentionally off-center
        // within their em square — e.g. the CJK comma `、` — in their place.
        let dx = (slotWidth - advance.width * scale) / 2

        // Preserve the natural Latin baseline unless the glyph was scaled, in
        // which case center its ink vertically so it doesn't sit too low/high.
        var dy: CGFloat = 0
        if scale < 1, ink.height > 0 {
            let baselineFromBottom = ceil(CTFontGetDescent(fontSet.normal) + CTFontGetLeading(fontSet.normal))
            let inkCenterFromBaseline = (ink.origin.y + ink.height / 2) * scale
            dy = (cellHeight / 2 - baselineFromBottom) - inkCenterFromBaseline
        }

        return GlyphSlotFit(dx: dx, dy: dy, scale: scale)
    }

    func mapColor (color: Attribute.Color, isFg: Bool, isBold: Bool, useBrightColors: Bool = true) -> TTColor
    {
        switch color {
        case .defaultColor:
            if isFg {
                return effectiveNativeForegroundColor
            } else {
                return effectiveNativeBackgroundColor
            }
        case .defaultInvertedColor:
            // Reverse video *swaps* the default pair, it does not invert its RGB. Inverting
            // produced the expected pixels only for a pure black/white pair; with any other
            // palette it produced a color that belongs to neither side (inverting Solarized's
            // base03 background yields a pink block), and over a translucent background it
            // produced an unreadable highlight: the block inherited the background's alpha and
            // vanished, leaving text painted in the inverse of the foreground over whatever the
            // window showed through.
            //
            // The swapped colors are forced opaque, the way Terminal.app draws reverse video
            // over a translucent background: the highlight is the one thing that must stay
            // readable at any `backgroundOpacity`.
            if isFg {
                return effectiveNativeBackgroundColor.withAlphaComponent(1)
            } else {
                return effectiveNativeForegroundColor.withAlphaComponent(1)
            }
        case .ansi256(let ansi):
            var midx: Int
            // if high - bright colors are enabled we will represent bold text by using more intense colors
            // otherwise we will reduce colors but use bold fonts
            if useBrightColors {
                midx = ansi < 7 ? (Int (ansi) + (isBold ? 8 : 0)) : Int (ansi)
            } else {
                midx = ansi > 7 ? (Int (ansi) - 8) : Int(ansi)
            }
            if let c = colors [midx] {
                return c
            }
            let tcolor = terminal.ansiColors [midx]
            let newColor = TTColor.make (color: tcolor)
            colors [midx] = newColor
            return newColor
        case .trueColor(let r, let g, let b):
            if let tc = trueColors [color] {
                return tc
            }
            let newColor = TTColor.make(red: CGFloat (r) / 255.0,
                                        green: CGFloat (g) / 255.0,
                                        blue: CGFloat (b) / 255.0,
                                        alpha: 1.0)
            // Truecolor content can use an unbounded number of distinct
            // colors; keep the cache from growing (and rehashing) forever.
            if trueColors.count >= 4096 {
                trueColors.removeAll(keepingCapacity: true)
            }
            trueColors [color] = newColor
            return newColor
        }
    }

    func nsUnderlineStyle(_ style: UnderlineStyle) -> NSUnderlineStyle {
        switch style {
        case .none:
            return []
        case .single:
            return .single
        case .double:
            return .double
        case .curly:
            return .single
        case .dotted:
            return [.single, .patternDot]
        case .dashed:
            return [.single, .patternDash]
        }
    }

    // Clears the cached state for colors and triggers a full display
    func colorsChanged ()
    {
        urlAttributes = [:]
        attributes = [:]
        clearCGColorCache()

#if os(macOS)
        if !isUsingMetalRenderer {
            layer?.backgroundColor = effectiveNativeBackgroundColor.cgColor
        }
#else
        if terminal.reverseColors {
            let opacity = layer.backgroundColor?.alpha ?? 1
            if let savedBackground = reverseColorsSavedLayerBackground {
                reverseColorsSavedLayerBackground = savedBackground.copy(alpha: opacity)
            } else {
                reverseColorsSavedLayerBackground = layer.backgroundColor
            }
            layer.backgroundColor = effectiveNativeBackgroundColor.cgColor.copy(alpha: opacity)
        } else if let savedBackground = reverseColorsSavedLayerBackground {
            layer.backgroundColor = savedBackground
            reverseColorsSavedLayerBackground = nil
        }
#endif

        terminal.updateFullScreen ()
        queuePendingDisplay()
    }

    func setupTextBlinking() {
        guard textBlinkObservers.isEmpty else { return }
#if os(macOS)
        textBlinkApplicationActive = NSApplication.shared.isActive
        let appCenter = NotificationCenter.default
        let becameActive = appCenter.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                                  object: nil, queue: .main) { [weak self] _ in
            self?.textBlinkApplicationActive = true
            self?.updateTextBlinkLifecycle()
        }
        let resignedActive = appCenter.addObserver(forName: NSApplication.willResignActiveNotification,
                                                    object: nil, queue: .main) { [weak self] _ in
            self?.textBlinkApplicationActive = false
            self?.updateTextBlinkLifecycle()
        }
        textBlinkObservers.append((appCenter, becameActive))
        textBlinkObservers.append((appCenter, resignedActive))

        let workspaceCenter = NSWorkspace.shared.notificationCenter
        let accessibilityChanged = workspaceCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil, queue: .main) { [weak self] _ in
                self?.updateTextBlinkLifecycle()
            }
        textBlinkObservers.append((workspaceCenter, accessibilityChanged))
#else
        textBlinkApplicationActive = UIApplication.shared.applicationState == .active
        let center = NotificationCenter.default
        let becameActive = center.addObserver(forName: UIApplication.didBecomeActiveNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            self?.textBlinkApplicationActive = true
            self?.updateTextBlinkLifecycle()
        }
        let resignedActive = center.addObserver(forName: UIApplication.willResignActiveNotification,
                                                 object: nil, queue: .main) { [weak self] _ in
            self?.textBlinkApplicationActive = false
            self?.updateTextBlinkLifecycle()
        }
        let motionChanged = center.addObserver(
            forName: UIAccessibility.reduceMotionStatusDidChangeNotification,
            object: nil, queue: .main) { [weak self] _ in
                self?.updateTextBlinkLifecycle()
            }
        textBlinkObservers.append((center, becameActive))
        textBlinkObservers.append((center, resignedActive))
        textBlinkObservers.append((center, motionChanged))
#endif
        updateTextBlinkLifecycle()
    }

    func stopTextBlinking() {
        textBlinkTimer?.invalidate()
        textBlinkTimer = nil
        textBlinkVisible = true
        for (center, observer) in textBlinkObservers {
            center.removeObserver(observer)
        }
        textBlinkObservers.removeAll()
    }

    private var textBlinkMotionReduced: Bool {
#if os(macOS)
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
#else
        UIAccessibility.isReduceMotionEnabled
#endif
    }

    func visibleBlinkRows() -> [Int] {
        guard terminal != nil else { return [] }
        let buffer = terminal.displayBuffer
        guard !buffer.lines.isEmpty else { return [] }
        let first = max(0, buffer.yDisp)
        let last = min(buffer.lines.count, first + buffer.rows)
        guard first < last else { return [] }
        var result: [Int] = []
        for row in first..<last {
            let line = buffer.lines[row]
            for column in 0..<buffer.cols where line[column].attribute.style.contains(.blink) {
                result.append(row)
                break
            }
        }
        return result
    }

    func updateTextBlinkLifecycle() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.updateTextBlinkLifecycle() }
            return
        }
        let blinkRows = visibleBlinkRows()
        let canBlink = window != nil && textBlinkApplicationActive
            && !textBlinkMotionReduced && !blinkRows.isEmpty
        guard canBlink else {
            textBlinkTimer?.invalidate()
            textBlinkTimer = nil
            if !textBlinkVisible {
                textBlinkVisible = true
                invalidateTextBlinkRows(blinkRows)
            }
            return
        }
        guard textBlinkTimer == nil else { return }
        textBlinkVisible = true
        let timer = Timer(timeInterval: 0.7, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.textBlinkVisible.toggle()
            self.invalidateTextBlinkRows(self.visibleBlinkRows())
        }
        textBlinkTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func setTextBlinkVisibleForTesting(_ visible: Bool) {
        textBlinkTimer?.invalidate()
        textBlinkTimer = nil
        textBlinkVisible = visible
        let buffer = terminal.displayBuffer
        for row in visibleBlinkRows() {
            terminal.updateRange(borrowing: buffer, row - buffer.yDisp)
        }
    }

    private func invalidateTextBlinkRows(_ absoluteRows: [Int]) {
        let buffer = terminal.displayBuffer
        for row in absoluteRows {
            terminal.updateRange(borrowing: buffer, row - buffer.yDisp)
        }
        queuePendingDisplay()
    }
    
    public func hostCurrentDirectoryUpdated (source: Terminal)
    {
        terminalDelegate?.hostCurrentDirectoryUpdate(source: self, directory: terminal.hostCurrentDirectory)
    }

    
    /// Installs the new colors as the default colors and recomputes the
    /// current and ansi palette.   This installs both the colors into the terminal
    /// engine and updates the UI accordingly.
    /// 
    /// - Parameter colors: this should be an array of 16 values that correspond to the 16 ANSI colors,
    /// if the array does not contain 16 elements, it will not do anything
    public func installColors (_ colors: [Color])
    {
        terminal.installPalette(colors: colors)
        self.colors = Array(repeating: nil, count: 256)
        self.colorsChanged()
    }
    
    public func colorChanged (source: Terminal, idx: Int?)
    {
        if let index = idx {
            colors [index] = nil
        } else {
            colors = Array(repeating: nil, count: 256)
        }
        colorsChanged ()
    }

    public func synchronizedOutputChanged (source: Terminal, active: Bool)
    {
        if !active {
            updateScroller()
            queuePendingDisplay()
            terminalDelegate?.scrolled(source: self, position: scrollPosition)
        }
    }

    public func setBackgroundColor(source: Terminal, color: Color) {
        // Can not implement this until I change the color to not be this struct
        nativeBackgroundColor = TTColor.make (color: color)
        colorsChanged()
    }
    
    public func setForegroundColor(source: Terminal, color: Color) {
        nativeForegroundColor = TTColor.make (color: color)
        colorsChanged()
    }
    
    /// Sets the color for the cursor block, and the text when it is under that cursor in block mode
    public func setCursorColor(source: Terminal, color: Color?, textColor: Color?) {
        if let setColor = color {
            cursorColorIsDefault = false
            caretColor = TTColor.make (color: setColor)
        } else {
            if let caretView {
                cursorColorIsDefault = true
                caretView.caretColor = caretView.defaultCaretColor
            }
        }
        if let setColor = textColor {
            cursorTextColorIsDefault = false
            caretTextColor = TTColor.make (color: setColor)
        } else {
            if let caretView {
                cursorTextColorIsDefault = true
                caretView.caretTextColor = caretView.defaultCaretTextColor
            }
        }
#if canImport(MetalKit) && os(macOS)
        queueMetalDisplay()
#endif
    }
    
    func getAttributedValue (_ attribute: Attribute, usingFg: TTColor, andBg: TTColor) -> [NSAttributedString.Key:Any]?
    {
        let flags = attribute.style
        var bg = andBg
        var fg = usingFg
        
        if flags.contains (.inverse) {
            swap (&bg, &fg)
        }
        
        var tf: TTFont
        let isBold = flags.contains(.bold)
        if isBold {
            if flags.contains (.italic) {
                tf = fontSet.boldItalic
            } else {
                tf = fontSet.bold
            }
        } else if flags.contains (.italic) {
            tf = fontSet.italic
        } else {
            tf = fontSet.normal
        }
        
        var nsattr: [NSAttributedString.Key:Any] = [
            .font: tf,
            .foregroundColor: fg,
            .backgroundColor: bg
        ]
        if flags.contains (.underline) {
            let underlineColor = attribute.underlineColor.map {
                mapColor(color: $0, isFg: true, isBold: flags.contains(.bold), useBrightColors: useBrightColors)
            } ?? fg
            let underlineVariant = attribute.underlineStyle == .none ? .single : attribute.underlineStyle
            nsattr [.underlineColor] = underlineColor
            nsattr [.underlineStyle] = nsUnderlineStyle(underlineVariant).rawValue
            nsattr [SwiftTermUnderlineStyleKey] = Int(underlineVariant.rawValue)
        }
        if flags.contains (.crossedOut) {
            nsattr [.strikethroughColor] = fg
            nsattr [.strikethroughStyle] = NSUnderlineStyle.single.rawValue
        }
        return nsattr
    }
    
    //
    // Given a vt100 attribute, return the NSAttributedString attributes used to render it
    //
    func getAttributes (_ attribute: Attribute, withUrl: Bool) -> [NSAttributedString.Key:Any]?
    {
        if let result = withUrl ? urlAttributes [attribute] : attributes [attribute] {
            return result
        }

        let flags = attribute.style
        var bg = attribute.bg
        var fg = attribute.fg

        if flags.contains (.inverse) {
            swap (&bg, &fg)

            if fg == .defaultColor {
                fg = .defaultInvertedColor
            }
            if bg == .defaultColor {
                bg = .defaultInvertedColor
            }
        }
        
        var useBoldForBrightColor: Bool = false
        // if high - bright colors are disabled in settings we will use bold font instead
        if case .ansi256(let code) = fg, code > 7, !useBrightColors {
            useBoldForBrightColor = true
        }
        var tf: TTFont
        let isBold = flags.contains(.bold)
        
        if isBold || useBoldForBrightColor {
            if flags.contains (.italic) {
                tf = fontSet.boldItalic
            } else {
                tf = fontSet.bold
            }
        } else if flags.contains (.italic) {
            tf = fontSet.italic
        } else {
            tf = fontSet.normal
        }
        
        var fgColor = mapColor (color: fg, isFg: true, isBold: isBold, useBrightColors: useBrightColors)
        let bgColor = mapColor (color: bg, isFg: false, isBold: false)
        // Apply dim/faint attribute (SGR 2)
        if flags.contains (.dim) {
            fgColor = fgColor.dimmedColor (towards: bgColor)
        }
        let shapeColor = fgColor
        fgColor = fgColor.withContrast (atLeast: minimumContrastRatio, against: bgColor)
        var nsattr: [NSAttributedString.Key:Any] = [
            .font: tf,
            .foregroundColor: fgColor,
            .backgroundColor: bgColor
        ]
        if fgColor !== shapeColor {
            nsattr [SwiftTermShapeColorKey] = shapeColor
        }
        if flags.contains (.underline) {
            let underlineColor = attribute.underlineColor.map {
                mapColor(color: $0, isFg: true, isBold: isBold, useBrightColors: useBrightColors)
            } ?? fgColor
            let underlineVariant = attribute.underlineStyle == .none ? .single : attribute.underlineStyle
            nsattr [.underlineColor] = underlineColor
            nsattr [.underlineStyle] = nsUnderlineStyle(underlineVariant).rawValue
            nsattr [SwiftTermUnderlineStyleKey] = Int(underlineVariant.rawValue)
        }
        if flags.contains (.crossedOut) {
            nsattr [.strikethroughColor] = fgColor
            nsattr [.strikethroughStyle] = NSUnderlineStyle.single.rawValue
        }

        if withUrl {
            nsattr [.underlineStyle] = NSUnderlineStyle.single.rawValue
            nsattr [.underlineColor] = fgColor
            nsattr [SwiftTermUnderlineStyleKey] = Int(UnderlineStyle.dashed.rawValue)

            // Add to cache; truecolor attributes are unbounded, so cap it
            if urlAttributes.count >= 4096 {
                urlAttributes.removeAll(keepingCapacity: true)
            }
            urlAttributes [attribute] = nsattr
        } else {
            // Just add to cache; truecolor attributes are unbounded, so cap it
            if attributes.count >= 4096 {
                attributes.removeAll(keepingCapacity: true)
            }
            attributes [attribute] = nsattr
        }
        return nsattr
    }

    private func kittyImageFromRgba(bytes: [UInt8], width: Int, height: Int) -> TTImage? {
        let rgbColorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        let data = Data(bytes)
        guard let providerRef = CGDataProvider(data: data as CFData) else {
            return nil
        }
        guard let cgimage = CGImage(width: width,
                                    height: height,
                                    bitsPerComponent: 8,
                                    bitsPerPixel: 32,
                                    bytesPerRow: width * 4,
                                    space: rgbColorSpace,
                                    bitmapInfo: bitmapInfo,
                                    provider: providerRef,
                                    decode: nil,
                                    shouldInterpolate: true,
                                    intent: .defaultIntent) else {
            return nil
        }
        return TTImage(cgImage: cgimage, size: CGSize(width: width, height: height))
    }

    private func kittyPlaceholderImage(imageId: UInt32, cache: inout [UInt32: TTImage]) -> TTImage? {
        if let cached = cache[imageId] {
            return cached
        }
        guard let kittyImage = terminal.kittyGraphicsState.imagesById[imageId] else {
            return nil
        }
        let image: TTImage?
        switch kittyImage.payload {
        case .png(let data):
            image = Self.decodeInlineImage(data: data, terminal: terminal, useKittyLimits: true)
        case .rgba(let bytes, let width, let height):
            image = kittyImageFromRgba(bytes: bytes, width: width, height: height)
        }
        if let image {
            cache[imageId] = image
        }
        return image
    }

    private func kittyAspectFitRect(imageSize: CGSize, in rect: CGRect) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0, rect.width > 0, rect.height > 0 else {
            return rect
        }
        let scale = min(rect.width / imageSize.width, rect.height / imageSize.height)
        let width = imageSize.width * scale
        let height = imageSize.height * scale
        return CGRect(x: rect.origin.x + (rect.width - width) / 2,
                      y: rect.origin.y + (rect.height - height) / 2,
                      width: width,
                      height: height)
    }
    
    //
    // Helper used by buildAttributedString to construct segments.
    //
    fileprivate struct ViewLineSegmentBuilder {
        let column: Int
        let columnWidth: Int
        private var attributedString = NSMutableAttributedString()
        private var characterCount: Int = 0
        private var utf16ToCellOrdinal: [Int] = []
        private var cellCount: Int = 0
        private var utf16IsCellIdentity = true
        
        init(column: Int, columnWidth: Int) {
            self.column = column
            self.columnWidth = columnWidth
        }
        
        var isEmpty: Bool {
            characterCount == 0
        }
        
        /// Appends a batch of text; `cellUTF16Lengths` holds one entry per
        /// terminal cell in the batch (its text length in UTF-16 units).
        mutating func append(text: String, attributes: [NSAttributedString.Key: Any],
                             cellUTF16Lengths: [Int]) {
            attributedString.append(NSAttributedString(string: text, attributes: attributes))
            characterCount += 1
            for length in cellUTF16Lengths {
                let units = max(1, length)
                if units != 1 {
                    utf16IsCellIdentity = false
                }
                for _ in 0..<units {
                    utf16ToCellOrdinal.append(cellCount)
                }
                cellCount += 1
            }
        }

        func buildIfNeeded() -> ViewLineSegment? {
            guard !isEmpty else {
                return nil
            }
            return ViewLineSegment(column: column, columnWidth: columnWidth, characterCount: characterCount, attributedString: attributedString, utf16ToCellOrdinal: utf16ToCellOrdinal, utf16IsCellIdentity: utf16IsCellIdentity)
        }
    }
    
    //
    // Given a line of text with attributes, returns column-aware segments that can be drawn later.
    //
    func buildAttributedString (row: Int, line: BufferLine, cols: Int) -> ViewLineInfo
    {
        var segments: [ViewLineSegment] = []
        let selectionColumns = selectedColumnsRange(row: row, cols: cols)
        var col = 0
        var builder: ViewLineSegmentBuilder?

        // The layout uses the complete soft-wrapped paragraph. Pure LTR
        // paragraphs use the unchanged logical path.
        let bidiLayout = TerminalBidi.layout(row: row, buffer: terminal.displayBuffer,
                                             cols: cols, terminal: terminal,
                                             font: fontSet.normal,
                                             hostPolicy: bidiHostPolicy)
        // Rows without RTL content skip the writing-direction override:
        // CoreText does not reorder pure-LTR text, and omitting the attribute
        // keeps its bidi resolution machinery out of the common path.
        let needsDirectionOverride = bidiLayout != nil
            || TerminalBidi.mayNeedBidi(line: line, cols: cols, terminal: terminal)
        var visualCol = 0
        var visualIndex = 0
        var kittyPlaceholders: [KittyPlaceholderCell] = []
        var previousPlaceholder: KittyPlaceholderCell?
        var previousPlaceholderAttribute: Attribute?
        var blockElements: [BlockElementRenderItem] = []
        var boxDrawings: [BoxDrawingRenderItem] = []
        var powerlineGlyphs: [PowerlineRenderItem] = []
        
        // Batching state: accumulate consecutive characters with the same attributes
        var pendingText = ""
        var pendingCellLengths: [Int] = []
        var pendingAttrs: [NSAttributedString.Key: Any]? = nil
        var lastAttr: Attribute? = nil
        var lastHasUrl = false
        var lastIsSelected = false
        var lastBlinkHidden = false

        func flushPending() {
            if !pendingText.isEmpty, let attrs = pendingAttrs {
                builder?.append(text: pendingText, attributes: attrs,
                                cellUTF16Lengths: pendingCellLengths)
                pendingText = ""
                pendingCellLengths = []
            }
        }

        while true {
            var displayOverride: Character? = nil
            if let bidiLayout {
                guard visualIndex < bidiLayout.visualCells.count else { break }
                let visualCell = bidiLayout.visualCells[visualIndex]
                visualIndex += 1
                col = visualCell.logicalCol
                displayOverride = visualCell.display
            } else if col >= cols {
                break
            }
            let ch: CharData = line[col]
            let width = max(1, Int(ch.width))
            let attr = ch.attribute
            let hasUrl = shouldUnderlineLink(row: row, column: col, width: width, cell: ch)
            guard let attributes = getAttributes(attr, withUrl: hasUrl) else {
                flushPending()
                if let finished = builder?.buildIfNeeded() {
                    segments.append(finished)
                }
                builder = nil
                previousPlaceholder = nil
                previousPlaceholderAttribute = nil
                if bidiLayout == nil {
                    col += width
                }
                visualCol += width
                continue
            }

            if builder == nil || builder!.columnWidth != width {
                flushPending()
                if let finished = builder?.buildIfNeeded() {
                    segments.append(finished)
                }
                builder = ViewLineSegmentBuilder(column: visualCol, columnWidth: width)
            }

            let isSelected = isColumnSelected(selectionColumns, column: col, width: width)
            let blinkHidden = !textBlinkVisible && attr.style.contains(.blink)

            // Flush batch when attributes change; the batch dictionary is only
            // rebuilt at these boundaries, so unchanged cells append without
            // copying it.
            if attr != lastAttr || hasUrl != lastHasUrl || isSelected != lastIsSelected
                || blinkHidden != lastBlinkHidden
                || pendingAttrs == nil {
                flushPending()
                lastAttr = attr
                lastHasUrl = hasUrl
                lastIsSelected = isSelected
                lastBlinkHidden = blinkHidden
                var batchAttributes = attributes
                if isSelected {
                    batchAttributes[.selectionBackgroundColor] = selectedTextBackgroundColor
                    batchAttributes[.foregroundColor] = selectedTextForegroundColor
                    batchAttributes.removeValue(forKey: SwiftTermShapeColorKey)
                    if batchAttributes[.underlineColor] != nil {
                        batchAttributes[.underlineColor] = selectedTextForegroundColor
                    }
                    if batchAttributes[.strikethroughColor] != nil {
                        batchAttributes[.strikethroughColor] = selectedTextForegroundColor
                    }
                }
                if blinkHidden {
                    batchAttributes[.foregroundColor] = TTColor.clear
                    batchAttributes.removeValue(forKey: .underlineColor)
                    batchAttributes.removeValue(forKey: .underlineStyle)
                    batchAttributes.removeValue(forKey: .strikethroughColor)
                    batchAttributes.removeValue(forKey: .strikethroughStyle)
                    batchAttributes.removeValue(forKey: SwiftTermUnderlineStyleKey)
                }
                if needsDirectionOverride {
                    // SwiftTerm owns cell placement. A BiDi layout is already in
                    // visual order, and rows with RTL content on the legacy and
                    // explicit-LTR paths must keep logical cell order. The LTR
                    // override stops CoreText from applying a second,
                    // renderer-specific ordering pass.
                    batchAttributes[ltrWritingDirectionKey] = ltrWritingDirectionValue
                }
                pendingAttrs = batchAttributes
            }
            let currentAttributes = pendingAttrs!

            let character: Character = displayOverride ?? (ch.code == 0 ? " " : terminal.getCharacter(for: ch))
            let renderCodePoint = character.unicodeScalars.count == 1
                ? character.unicodeScalars.first!.value : UInt32(ch.code)

            // Render Powerline separators independently of the font so their
            // joining edge shares the background's exact pixel boundary.
            if !blinkHidden && PowerlineRenderer.shouldRender(codePoint: renderCodePoint,
                                              customGlyphsEnabled: customBlockGlyphs) {
                flushPending()
                let fgColor = (currentAttributes[SwiftTermShapeColorKey] as? TTColor) ?? (currentAttributes[.foregroundColor] as? TTColor) ?? effectiveNativeForegroundColor
                powerlineGlyphs.append(PowerlineRenderItem(column: visualCol,
                                                           columnWidth: width,
                                                           codePoint: renderCodePoint,
                                                           foregroundColor: fgColor))
                builder?.append(text: " ", attributes: currentAttributes,
                                cellUTF16Lengths: [1])
                previousPlaceholder = nil
                previousPlaceholderAttribute = nil
            // Renders box drawing characters independently of the font
            // U+2500...U+257F
            } else if !blinkHidden, customBlockGlyphs,
               renderCodePoint >= UInt32(BoxDrawingRenderer.lowerBoundary),
               renderCodePoint <= UInt32(BoxDrawingRenderer.upperBoundary) {
                flushPending()
                let fgColor = (currentAttributes[SwiftTermShapeColorKey] as? TTColor) ?? (currentAttributes[.foregroundColor] as? TTColor) ?? effectiveNativeForegroundColor
                boxDrawings.append(BoxDrawingRenderItem(column: visualCol,
                                                        columnWidth: width,
                                                        codePoint: renderCodePoint,
                                                        foregroundColor: fgColor))
                builder?.append(text: " ", attributes: currentAttributes, cellUTF16Lengths: [1])
                previousPlaceholder = nil
                previousPlaceholderAttribute = nil
            // Renders block elements independently of the font
            // U+2580...U+259F
            } else if !blinkHidden, customBlockGlyphs,
                      (renderCodePoint >= UInt32(BlockElementMapping.lowerBoundary)
                       && renderCodePoint <= UInt32(BlockElementMapping.upperBoundary)),
                      let rects = BlockElementMapping.rects(for: renderCodePoint) {
                flushPending()
                let fgColor = (currentAttributes[SwiftTermShapeColorKey] as? TTColor) ?? (currentAttributes[.foregroundColor] as? TTColor) ?? effectiveNativeForegroundColor
                blockElements.append(BlockElementRenderItem(column: visualCol,
                                                            columnWidth: width,
                                                            codePoint: renderCodePoint,
                                                            rects: rects,
                                                            foregroundColor: fgColor))
                builder?.append(text: " ", attributes: currentAttributes, cellUTF16Lengths: [1])
                previousPlaceholder = nil
                previousPlaceholderAttribute = nil
            } else if let placeholder = KittyPlaceholderDecoder.decode(character: character,
                                                                       attribute: attr,
                                                                       row: row,
                                                                       col: visualCol,
                                                                       previous: previousPlaceholder,
                                                                       previousAttribute: previousPlaceholderAttribute) {
                flushPending()
                kittyPlaceholders.append(placeholder)
                builder?.append(text: " ", attributes: currentAttributes, cellUTF16Lengths: [1])
                previousPlaceholder = placeholder
                previousPlaceholderAttribute = attr
            } else if !blinkHidden && bidiLayout != nil && TerminalBidi.needsCellIsolation(character) {
                // In BiDi rows, Arabic-script cells and cells holding combining
                // sequences or emoji are isolated into their own column-anchored
                // segment so that font-side ligation or extra mark glyphs cannot
                // shift the columns of the cells that follow them.
                flushPending()
                if let finished = builder?.buildIfNeeded() {
                    segments.append(finished)
                }
                builder = ViewLineSegmentBuilder(column: visualCol, columnWidth: width)
                // Resolve the fallback font here, once per (font, character):
                // otherwise every one of these single-cell CTLines re-runs the
                // font cascade to discover the same Arabic-capable font.
                var isolatedAttributes = currentAttributes
                let baseFont = (currentAttributes[.font] as? TTFont) ?? fontSet.normal
                isolatedAttributes[.font] = resolvedFont(for: character, base: baseFont)
                builder?.append(text: String(character), attributes: isolatedAttributes,
                                cellUTF16Lengths: [character.utf16.count])
                if let finished = builder?.buildIfNeeded() {
                    segments.append(finished)
                }
                builder = nil
                previousPlaceholder = nil
                previousPlaceholderAttribute = nil
            } else if !blinkHidden, let shapeColor = currentAttributes[SwiftTermShapeColorKey] as? TTColor,
                      PowerlineRenderer.glyph(for: renderCodePoint) != nil
                        || (renderCodePoint >= UInt32(BoxDrawingRenderer.lowerBoundary)
                            && renderCodePoint <= UInt32(BlockElementMapping.upperBoundary)) {
                // A shape the font draws (custom block glyphs off) keeps the
                // program's color, as the custom-drawn ones do: pixel art and
                // prompt segments are meant to blend with their neighbors.
                flushPending()
                var shapeAttributes = currentAttributes
                shapeAttributes[.foregroundColor] = shapeColor
                builder?.append(text: String(character), attributes: shapeAttributes,
                                cellUTF16Lengths: [character.utf16.count])
                previousPlaceholder = nil
                previousPlaceholderAttribute = nil
            } else {
                // Common path: just accumulate into the batch
                let renderedCharacter: Character = blinkHidden ? " " : character
                pendingText.append(renderedCharacter)
                var cellUTF16Length = renderedCharacter.utf16.count
                if !blinkHidden && UnicodeUtil.prefersTextPresentation(renderedCharacter) {
                    // Steer font fallback away from Apple Color Emoji for
                    // default-text-presentation symbols (see prefersTextPresentation).
                    pendingText.append("\u{FE0E}")
                    cellUTF16Length += 1
                }
                pendingCellLengths.append(cellUTF16Length)
                previousPlaceholder = nil
                previousPlaceholderAttribute = nil
            }

            if bidiLayout == nil {
                col += width
            }
            visualCol += width
        }
        flushPending()
        
        if let finished = builder?.buildIfNeeded() {
            segments.append(finished)
        }
        
        return ViewLineInfo(segments: segments,
                            images: line.images,
                            kittyPlaceholders: kittyPlaceholders,
                            blockElements: blockElements,
                            boxDrawings: boxDrawings,
                            powerlineGlyphs: powerlineGlyphs)
    }

    func shouldUnderlineLink(row: Int, column: Int, width: Int, cell: CharData) -> Bool
    {
        switch linkHighlightMode {
        case .always:
            return cell.hasPayload
        case .alwaysWithModifier:
            return commandActive && cell.hasPayload
        case .hover:
            guard let highlights = linkHighlightRange,
                  let highlight = highlights.first(where: { $0.row == row })
            else {
                return false
            }
            let cellRange = column..<(column + width)
            return highlight.range.overlaps(cellRange)
        case .hoverWithModifier:
            guard commandActive,
                  let highlights = linkHighlightRange,
                  let highlight = highlights.first(where: { $0.row == row })
            else {
                return false
            }
            let cellRange = column..<(column + width)
            return highlight.range.overlaps(cellRange)
        }
    }

    // The payload contains terminal data expected to be in the form:
    // "k=v:k2=v2;URL"
    func urlAndParamsFrom(payload: String) -> (String, [String:String])?
    {
        let split = payload.split(separator: ";", maxSplits: Int.max, omittingEmptySubsequences: false)
        if split.count > 1 {
            let pairs = split[0].split(separator: ":")
            var params: [String:String] = [:]
            for p in pairs {
                let kv = p.split(separator: "=")
                if kv.count == 2 {
                    params[String(kv[0])] = String(kv[1])
                }
            }
            return (String(split[1]), params)
        }
        return nil
    }

    func payloadString(at position: Position) -> String?
    {
        let buffer = terminal.displayBuffer
        guard position.row >= 0 && position.row < buffer.lines.count else {
            return nil
        }
        let line = buffer.lines[position.row]
        let maxCol = max(0, min(terminal.cols - 1, line.count - 1))
        let col = max(0, min(position.col, maxCol))
        let cell = line[col]
        if let payload = cell.getPayload() as? String {
            return payload
        }
        if cell.code == 0 && col > 0 && line[col - 1].width == 2 {
            let base = line[col - 1]
            if let payload = base.getPayload() as? String {
                return payload
            }
        }
        return nil
    }

    func invalidateLinkHighlight(oldRange: [Terminal.LinkMatch.RowRange]?, newRange: [Terminal.LinkMatch.RowRange]?)
    {
        let oldRows = Set(oldRange?.map(\.row) ?? [])
        let newRows = Set(newRange?.map(\.row) ?? [])
        for row in oldRows.union(newRows) {
            invalidateLinkHighlightRow(row)
        }
    }

    func invalidateLinkHighlightRow(_ bufferRow: Int)
    {
        let displayBuffer = terminal.displayBuffer
        let screenRow = bufferRow - displayBuffer.yDisp
        guard screenRow >= 0 && screenRow < terminal.rows else {
            return
        }
        terminal.updateRange(borrowing: displayBuffer, screenRow)
    }

    func linkVisibleForClick(match: Terminal.LinkMatch, hasCommandModifier: Bool) -> Bool
    {
        switch linkHighlightMode {
        case .always:
            return match.isExplicit
        case .alwaysWithModifier:
            return match.isExplicit && hasCommandModifier
        case .hover:
            return linkHighlightRange == match.rowRanges
        case .hoverWithModifier:
            return hasCommandModifier && linkHighlightRange == match.rowRanges
        }
    }

    /// Whether an implicit (regex-detected) match could possibly be accepted by
    /// `linkVisibleForClick` under the current highlight mode. Implicit detection runs a
    /// backtracking-prone regular expression over the whole wrapped line group, so when the
    /// result is guaranteed to be discarded we must not pay for it. Mirrors the early-out
    /// `updateHoverLink` already performs on the hover path.
    func implicitLinkCouldBeVisible(hasCommandModifier: Bool) -> Bool
    {
        switch linkHighlightMode {
        case .always, .alwaysWithModifier:
            // Both branches return `match.isExplicit`, so an implicit match never qualifies.
            return false
        case .hover:
            return linkHighlightRange != nil
        case .hoverWithModifier:
            return hasCommandModifier && linkHighlightRange != nil
        }
    }

    func linkForClick(at position: Position, hasCommandModifier: Bool) -> (link: String, params: [String:String])?
    {
        let mode: Terminal.LinkLookupMode = implicitLinkCouldBeVisible(hasCommandModifier: hasCommandModifier)
            ? .explicitAndImplicit
            : .explicitOnly
        guard let match = terminal.linkMatch(at: .buffer(position), mode: mode) else {
            return nil
        }
        guard linkVisibleForClick(match: match, hasCommandModifier: hasCommandModifier) else {
            return nil
        }
        if match.isExplicit,
           let payload = payloadString(at: position),
           let (url, params) = urlAndParamsFrom(payload: payload) {
            return (url, params)
        }
        return (match.text, [:])
    }
    
    /// Returns the selection range for the specified row, if any.
    func selectedColumnsRange(row: Int, cols: Int) -> Range<Int>? {
        guard let selection = self.selection, selection.active else {
            return nil
        }

        let startRow = selection.start.row
        let endRow = selection.end.row
        let startCol = selection.start.col
        let endCol = selection.end.col

        var selectionRange: NSRange = .empty

        // single row
        if endRow == startRow && startRow == row {
            if startCol < endCol {
                let extra = endCol == terminal.cols-1 ? 1 : 0
                selectionRange = NSRange(location: startCol, length: endCol - startCol + extra)
            } else if startCol > endCol {
                selectionRange = NSRange(location: endCol, length: startCol - endCol)
            }
        } else if endRow > startRow {
            // first row
            if startRow == row && endRow > row {
                selectionRange = NSRange(location: startCol, length: cols - startCol)
            }

            // in between
            if startRow < row && endRow > row {
                selectionRange = NSRange(location: 0, length: cols)
            }

            // last row
            if startRow < row && endRow == row {
                let extra = endCol == terminal.cols-1 ? 1 : 0
                selectionRange = NSRange(location: 0, length: endCol + extra)
            }
        } else if endRow < startRow {
            // first row
            if endRow == row && startRow > row {
                selectionRange = NSRange(location: endCol, length: cols - endCol)
            }

            // in between
            if startRow > row && endRow < row {
                selectionRange = NSRange(location: 0, length: cols)
            }

            // last row
            if endRow < row && startRow == row {
                let extra = startCol == terminal.cols-1 ? 1 : 0
                selectionRange = NSRange(location: 0, length: startCol + extra)
            }
        }

        if selectionRange == .empty || selectionRange.length == 0 {
            return nil
        }

        let lowerBound = max(0, min(selectionRange.location, cols))
        let upperBound = max(lowerBound, min(cols, selectionRange.location + selectionRange.length))
        if lowerBound == upperBound {
            return nil
        }
        return lowerBound..<upperBound
    }
    
    func isColumnSelected(_ selectionRange: Range<Int>?, column: Int, width: Int) -> Bool {
        guard let selectionRange else {
            return false
        }
        let endColumn = column + width
        return selectionRange.lowerBound < endColumn && column < selectionRange.upperBound
    }

    func drawRunAttributes(_ attributes: [NSAttributedString.Key : Any], glyphPositions positions: [CGPoint], in currentContext: CGContext) {
        currentContext.saveGState()

        let scale = backingScaleFactor()

        if attributes.keys.contains(.underlineStyle) {
            // draw underline at font.normal.underlinePosition baseline
            let underlineColor = attributes[.underlineColor] as? TTColor ?? effectiveNativeForegroundColor
            let underlinePosition = fontSet.underlinePosition ()
            let underlineThickness = max(round(scale * fontSet.underlineThickness ()) / scale, 0.5)
            let dashLength = max(underlineThickness * 2, 2)
            let dotLength = max(underlineThickness, 1)

            func resolveUnderlineStyle(_ attributes: [NSAttributedString.Key: Any]) -> UnderlineStyle {
                if let raw = attributes[SwiftTermUnderlineStyleKey] as? Int,
                   let style = UnderlineStyle(rawValue: UInt8(raw)) {
                    return style
                }
                let rawStyle = attributes[.underlineStyle] as? NSUnderlineStyle.RawValue ?? 0
                let underlineStyle = NSUnderlineStyle(rawValue: rawStyle)
                if underlineStyle.contains(.double) {
                    return .double
                }
                if underlineStyle.contains(.patternDot) {
                    return .dotted
                }
                if underlineStyle.contains(.patternDash) || underlineStyle.contains(.patternDashDot) || underlineStyle.contains(.patternDashDotDot) {
                    return .dashed
                }
                return underlineStyle.isEmpty ? .none : .single
            }

            func strokePatternedLine(from start: CGPoint, to end: CGPoint, thickness: CGFloat, style: UnderlineStyle) {
                let path = TTBezierPath()
                path.move(to: start)
                path.addLine(to: end)
                path.lineWidth = thickness
                switch style {
                case .dashed:
                    let pattern: [CGFloat] = [dashLength]
                    path.setLineDash(pattern, count: pattern.count, phase: 0)
                case .dotted:
                    let pattern: [CGFloat] = [dotLength, dotLength * 2]
                    path.lineCapStyle = .round
                    path.setLineDash(pattern, count: pattern.count, phase: 0)
                default:
                    break
                }
                path.stroke()
            }

            func strokeWavyLine(from start: CGPoint, to end: CGPoint, thickness: CGFloat) {
                let amplitude = max(thickness, 1)
                let wavelength = max(thickness * 4, 4)
                let step = max(thickness, 1)
                let path = TTBezierPath()
                path.lineWidth = thickness
                var x = start.x
                path.move(to: CGPoint(x: start.x, y: start.y))
                while x <= end.x {
                    let phase = Double((x - start.x) / wavelength * (CGFloat.pi * 2))
                    let y = start.y + amplitude * CGFloat(sin(phase))
                    path.addLine(to: CGPoint(x: x, y: y))
                    x += step
                }
                path.stroke()
            }

            let underlineStyle = resolveUnderlineStyle(attributes)

            currentContext.setShouldAntialias(false)
            currentContext.setStrokeColor(cachedCGColor(underlineColor))

            for p in positions {
                let start = p.applying(.init(translationX: 0, y: underlinePosition))
                let end = p.applying(.init(translationX: ceil(cellDimension.width), y: underlinePosition))
                switch underlineStyle {
                case .none:
                    break
                case .double:
                    strokePatternedLine(from: start, to: end, thickness: underlineThickness, style: .single)
                    let offset = underlineThickness + 1
                    let start2 = p.applying(.init(translationX: 0, y: underlinePosition - offset))
                    let end2 = p.applying(.init(translationX: ceil(cellDimension.width), y: underlinePosition - offset))
                    strokePatternedLine(from: start2, to: end2, thickness: underlineThickness, style: .single)
                case .curly:
                    strokeWavyLine(from: start, to: end, thickness: underlineThickness)
                case .dotted, .dashed, .single:
                    strokePatternedLine(from: start, to: end, thickness: underlineThickness, style: underlineStyle)
                }
            }
        }

        if attributes.keys.contains(.strikethroughStyle) {
            let strikeStyle = NSUnderlineStyle(rawValue: attributes[.strikethroughStyle] as? NSUnderlineStyle.RawValue ?? 0)
            let strikeColor = attributes[.strikethroughColor] as? TTColor ?? effectiveNativeForegroundColor
            let font = (attributes[.font] as? TTFont) ?? fontSet.normal
            let ctFont = font as CTFont
            let strikeThickness = max(round(scale * CTFontGetUnderlineThickness(ctFont)) / scale, 0.5)
            let strikePosition = (CTFontGetXHeight(ctFont) + strikeThickness) * 0.5

            currentContext.setShouldAntialias(false)
            currentContext.setStrokeColor(cachedCGColor(strikeColor))

            for p in positions {
                let path = TTBezierPath()
                path.move(to: p.applying(.init(translationX: 0, y: strikePosition)))
                path.addLine(to: p.applying(.init(translationX: ceil(cellDimension.width), y: strikePosition)))
                path.lineWidth = strikeThickness

                if strikeStyle.contains(.patternDash) {
                    let pattern: [CGFloat] = [2.0]
                    path.setLineDash(pattern, count: pattern.count, phase: 0)
                }
                path.stroke()

                if strikeStyle.contains(.double) {
                    let path2 = TTBezierPath()
                    let offset = strikeThickness + 1
                    path2.move(to: p.applying(.init(translationX: 0, y: strikePosition - offset)))
                    path2.addLine(to: p.applying(.init(translationX: ceil(cellDimension.width), y: strikePosition - offset)))
                    path2.lineWidth = strikeThickness
                    if strikeStyle.contains(.patternDash) {
                        let pattern: [CGFloat] = [2.0]
                        path2.setLineDash(pattern, count: pattern.count, phase: 0)
                    }
                    path2.stroke()
                }
            }
        }
        currentContext.restoreGState()
    }

    private func alignToPixel(_ value: CGFloat, scale: CGFloat, rule: FloatingPointRoundingRule) -> CGFloat {
        guard scale > 0 else {
            return value
        }
        return (value * scale).rounded(rule) / scale
    }

    private func pixelAlignedRect(_ rect: CGRect, scale: CGFloat) -> CGRect {
        let minX = alignToPixel(rect.minX, scale: scale, rule: .down)
        let maxX = alignToPixel(rect.maxX, scale: scale, rule: .up)
        let minY = alignToPixel(rect.minY, scale: scale, rule: .down)
        let maxY = alignToPixel(rect.maxY, scale: scale, rule: .up)
        return CGRect(x: minX,
                      y: minY,
                      width: max(0, maxX - minX),
                      height: max(0, maxY - minY))
    }

    private func drawBlockElements(_ elements: [BlockElementRenderItem], lineOrigin: CGPoint, in context: CGContext) {
        guard !elements.isEmpty else {
            return
        }
        context.saveGState()
        let useAntialias = antiAliasCustomBlockGlyphs
        context.setShouldAntialias(useAntialias)
        context.setAllowsAntialiasing(useAntialias)

        let scale = backingScaleFactor()
        let cellHeight = cellDimension.height

        for element in elements {
            let cellWidth = cellDimension.width * CGFloat(element.columnWidth)
            let cellOrigin = CGPoint(x: lineOrigin.x + CGFloat(element.column) * cellDimension.width,
                                     y: lineOrigin.y)
            let xEighth = cellWidth / 8.0
            let yEighth = cellHeight / 8.0
            let baseAlpha = element.foregroundColor.cgColor.alpha

            for rect in element.rects {
                var drawRect = rect.rect(in: cellOrigin, xEighth: xEighth, yEighth: yEighth, cellHeight: cellHeight)
                if !useAntialias {
                    drawRect = pixelAlignedRect(drawRect, scale: scale)
                }
                if drawRect.width <= 0 || drawRect.height <= 0 {
                    continue
                }
                let resolvedAlpha = max(0, min(1, baseAlpha * rect.alpha.rawValue))
                let fillColor = element.foregroundColor.withAlphaComponent(resolvedAlpha)
                context.setFillColor(fillColor.cgColor)
                context.fill(drawRect)
            }
        }
        context.restoreGState()
    }

    private func drawBoxDrawings(_ items: [BoxDrawingRenderItem], lineOrigin: CGPoint, in context: CGContext) {
        guard !items.isEmpty else {
            return
        }
        context.saveGState()
        context.setShouldAntialias(false)
        context.setAllowsAntialiasing(false)

        let scale = backingScaleFactor()
        let boxThicknessScale: CGFloat = 1.35
        let minThicknessPx = max(1, Int(round(scale)))
        let baseThicknessPx = max(minThicknessPx,
                                  Int(round(scale * fontSet.underlineThickness() * boxThicknessScale)))
        let baseCellWidthPx = max(1, Int(round(cellDimension.width * scale)))
        let baseCellHeightPx = max(1, Int(round(cellDimension.height * scale)))
        let cellHeight = CGFloat(baseCellHeightPx) / scale
        let lineOriginPxX = round(lineOrigin.x * scale)
        let lineOriginPxY = round(lineOrigin.y * scale)

        for item in items {
            let cellWidthPx = baseCellWidthPx * item.columnWidth
            let cellWidth = CGFloat(cellWidthPx) / scale
            let cellOrigin = CGPoint(x: (lineOriginPxX + CGFloat(item.column * baseCellWidthPx)) / scale,
                                     y: lineOriginPxY / scale)
            let baseAlpha = item.foregroundColor.cgColor.alpha
            let resolvedAlpha = max(0, min(1, baseAlpha))
            let color = item.foregroundColor.withAlphaComponent(resolvedAlpha)
            BoxDrawingRenderer.draw(codePoint: item.codePoint,
                                    in: context,
                                    cellOrigin: cellOrigin,
                                    cellSize: CGSize(width: cellWidth, height: cellHeight),
                                    scale: scale,
                                    color: color,
                                    baseThicknessPx: baseThicknessPx)
        }

        context.restoreGState()
    }

    private func drawPowerlineGlyphs(_ items: [PowerlineRenderItem],
                                     lineOrigin: CGPoint,
                                     renderMode: BufferLine.RenderLineMode,
                                     in context: CGContext) {
        guard !items.isEmpty else { return }
        let scale = backingScaleFactor()
        let scaleX = renderMode == .single ? scale : scale * 2
        let scaleY: CGFloat
        switch renderMode {
        case .doubledDown, .doubledTop: scaleY = scale * 2
        case .single, .doubleWidth: scaleY = scale
        }
        for item in items {
            let cellRect = CGRect(x: lineOrigin.x + CGFloat(item.column) * cellDimension.width,
                                  y: lineOrigin.y,
                                  width: CGFloat(item.columnWidth) * cellDimension.width,
                                  height: cellDimension.height)
            PowerlineRenderer.draw(codePoint: item.codePoint,
                                   in: context,
                                   cellRect: cellRect,
                                   scaleX: scaleX,
                                   scaleY: scaleY,
                                   color: item.foregroundColor.cgColor)
        }
    }

    
    // TODO: this should not render any lines outside the dirtyRect
    func drawTerminalContents (dirtyRect: TTRect, context: CGContext, bufferOffset: Int)
    {
        let lineDescent = CTFontGetDescent(fontSet.normal)
        let lineLeading = CTFontGetLeading(fontSet.normal)
        let yOffset = ceil(lineDescent+lineLeading)
        let displayBuffer = terminal.displayBuffer

        func calcLineOffset (forRow: Int) -> CGFloat {
            cellDimension.height * CGFloat (forRow-bufferOffset+1)
        }
        // draw lines
        #if os(iOS) || os(visionOS)
        // On iOS, use contentOffset.y to determine the first visible row rather than
        // dirtyRect.minY. UIKit coalesces dirty rects across scroll and data updates and
        // can deliver a rect with minY=0 even when the scroll position (contentOffset.y)
        // is non-zero. This causes SwiftTerm to draw scrollback-buffer rows at viewport
        // positions, producing garbled output. contentOffset.y is always correct because
        // the scroll view is kept in sync with yDisp (contentOffset.y == yDisp * cellHeight).
        let cellHeight = cellDimension.height
        let firstRow = Int(contentOffset.y / cellHeight)
        let lastRow = firstRow + Int(ceil(bounds.height / cellHeight))
        #else
        // On Mac, we are drawing the terminal buffer
        let cellHeight = cellDimension.height
        let boundsMaxY = bounds.maxY
        let firstRow = displayBuffer.yDisp+Int ((boundsMaxY-dirtyRect.maxY)/cellHeight)
        let lastRow = displayBuffer.yDisp+Int((boundsMaxY-dirtyRect.minY)/cellHeight)
        #endif

        let isAltBuffer = terminal.isCurrentBufferAlternate
        var virtualPlacementsByImageId: [UInt32: [KittyPlacementRecord]] = [:]
        if !terminal.kittyGraphicsState.placementsByKey.isEmpty {
            for record in terminal.kittyGraphicsState.placementsByKey.values where record.isVirtual && record.isAlternateBuffer == isAltBuffer {
                virtualPlacementsByImageId[record.imageId, default: []].append(record)
            }
        }
        var placeholderImageCache: [UInt32: TTImage] = [:]

        #if os(macOS)
        // Clear the invalidated region before painting. We fill only cells that carry
        // an explicit background; default-background cells rely on transparent backing-
        // store pixels showing the layer's background color. AppKit clears the backing
        // store only on a full-view redraw, so a partial repaint (a restricted DECSTBM
        // scroll region, line insert/delete) otherwise keeps stale glyphs/backgrounds.
        // Clear to transparent — not fill — so a translucent background is preserved.
        context.clear(dirtyRect)
        #endif

        for row in firstRow...lastRow {
            if row < 0 {
                continue
            }
            if row >= displayBuffer.lines.count {
                continue
            }
            let renderMode = displayBuffer.lines [row].renderMode
            let lineOffset = calcLineOffset(forRow: row)
            let lineOrigin = CGPoint(x: 0, y: frame.height - lineOffset)

            switch renderMode {
            case .single:
                break
            case .doubledDown:
                context.saveGState()
                let pivot = lineOrigin.y
                let lineRect = CGRect (origin: CGPoint (x: 0, y: lineOrigin.y), size: CGSize (width: dirtyRect.width, height: cellDimension.height))
                context.clip(to: [lineRect])
                // Debug aid
                //  context.setFillColor(CGColor(red: 0, green: Double (row)/25.0, blue: 0, alpha: 1))
                // context.fill([lineRect])

                context.translateBy(x: 0, y: pivot)
                context.scaleBy (x: 2, y: 2)
                context.translateBy(x: 0, y: -pivot)

            case .doubledTop:
                context.saveGState()
                let pivot = lineOrigin.y + cellDimension.height
                let lineRect = CGRect (origin: CGPoint (x: 0, y: lineOrigin.y), size: CGSize (width: dirtyRect.width, height: cellDimension.height))

                context.clip(to: [lineRect])
                
                // Debug Aid
                //context.setFillColor(CGColor(red: Double (row)/25.0, green: 0, blue: 0, alpha: 1))
                //context.fill([lineRect])

                context.translateBy(x: 0, y: pivot)
                context.scaleBy (x: 2, y: 2)
                context.translateBy(x: 0, y: -pivot)
                
            case .doubleWidth:
                context.saveGState()
                context.scaleBy (x: 2, y: 1)
            }
            #if false
            // This optimization is useful, but only if we can get proper exposed regions
            // and while it works most of the time with the BigSur change, there is still
            // a case where we just get full exposes despite requesting only a line
            // repro: fill 300 lines, then clear screen then repeatedly output commands
            // that produce 3-5 lines of text: while we send AppKit the right boundary,
            // AppKit still send everything.  
            let lineRect = CGRect (origin: lineOrigin, size: CGSize (width: dirtyRect.width, height: cellDimension.height))
            
            if !lineRect.intersects(dirtyRect) {
                //print ("Skipping row \(row) because it does nto intersect")
                continue
            } 
            #endif
            let line = displayBuffer.lines [row]
            let lineInfo = buildAttributedString(row: row, line: line, cols: displayBuffer.cols)
            let rowBase = lineOrigin.y + cellDimension.height
            var underTextImages: [AppleImage] = []
            var overTextKittyImages: [AppleImage] = []
            var otherImages: [AppleImage] = []
            if let images = lineInfo.images {
                for basicImage in images {
                    guard let image = basicImage as? AppleImage else {
                        continue
                    }
                    if image.kittyIsKitty {
                        if image.kittyZIndex < 0 {
                            underTextImages.append(image)
                        } else {
                            overTextKittyImages.append(image)
                        }
                    } else {
                        otherImages.append(image)
                    }
                }
                let sortKitty: (AppleImage, AppleImage) -> Bool = { lhs, rhs in
                    if lhs.kittyZIndex != rhs.kittyZIndex {
                        return lhs.kittyZIndex < rhs.kittyZIndex
                    }
                    let leftId = lhs.kittyImageId ?? 0
                    let rightId = rhs.kittyImageId ?? 0
                    return leftId < rightId
                }
                underTextImages.sort(by: sortKitty)
                overTextKittyImages.sort(by: sortKitty)
            }

            // Pre-create CTLines and runs once per row to avoid duplicate
            // creation, and extract the attribute values both draw passes need
            // once per run: bridging the whole attribute dictionary per pass is
            // far more expensive than these keyed lookups.
            let preparedSegments: [(segment: ViewLineSegment, ctLine: CTLine, runs: [PreparedRun])] =
                lineInfo.segments.compactMap { segment in
                    guard segment.attributedString.length > 0 else { return nil }
                    let ctLine = cachedCTLine(segment.attributedString)
                    guard let ctRuns = CTLineGetGlyphRuns(ctLine) as? [CTRun] else { return nil }
                    let runs = ctRuns.map { run -> PreparedRun in
                        // Toll-free cast: no per-entry bridging.
                        let attrs = CTRunGetAttributes(run) as NSDictionary
                        let selectionBackground = attrs.object(forKey: selectionBackgroundKeyNS) as? TTColor
                        return PreparedRun(
                            run: run,
                            font: attrs.object(forKey: fontKeyNS) as? TTFont,
                            foregroundColor: attrs.object(forKey: foregroundKeyNS) as? TTColor,
                            backgroundColor: selectionBackground
                                ?? attrs.object(forKey: backgroundKeyNS) as? TTColor,
                            hasDecorations: attrs.object(forKey: underlineStyleKeyNS) != nil
                                || attrs.object(forKey: strikethroughStyleKeyNS) != nil,
                            attributes: attrs)
                    }
                    return (segment, ctLine, runs)
                }

            // Background fill loop — uses cached CTLines
            context.saveGState()
            context.setShouldAntialias(false)
            context.setLineCap(.square)
            context.setLineWidth(0)

            for prepared in preparedSegments {
                var processedGlyphs = 0
                for preparedRun in prepared.runs {
                    let run = preparedRun.run
                    let runGlyphsCount = CTRunGetGlyphCount(run)
                    if runGlyphsCount == 0 {
                        continue
                    }
                    let startColumn: Int
                    let endColumn: Int
                    if prepared.segment.utf16IsCellIdentity {
                        // One UTF-16 unit per cell: glyph index arithmetic
                        // yields the column span directly.
                        startColumn = prepared.segment.column + (processedGlyphs * prepared.segment.columnWidth)
                        endColumn = startColumn + (runGlyphsCount * prepared.segment.columnWidth)
                    } else {
                        // Span the columns of the cells this run's characters came
                        // from: combining marks add glyphs but not columns.
                        var runIndices = [CFIndex](repeating: 0, count: runGlyphsCount)
                        CTRunGetStringIndices(run, CFRange(), &runIndices)
                        var minOrdinal = Int.max
                        var maxOrdinal = Int.min
                        for index in runIndices {
                            let ordinal = prepared.segment.cellOrdinal(forUTF16: index)
                            minOrdinal = min(minOrdinal, ordinal)
                            maxOrdinal = max(maxOrdinal, ordinal)
                        }
                        startColumn = prepared.segment.column + (minOrdinal * prepared.segment.columnWidth)
                        endColumn = prepared.segment.column + ((maxOrdinal + 1) * prepared.segment.columnWidth)
                    }
                    processedGlyphs += runGlyphsCount

                    // Runs carrying the default background are not filled: the
                    // view's layer background already paints that color, and
                    // filling it again would double-composite when the
                    // background is translucent (backgroundOpacity < 1)
                    if let backgroundColor = preparedRun.backgroundColor, backgroundColor != effectiveNativeBackgroundColor {
                        let columnSpan = max(0, endColumn - startColumn)
                        if columnSpan > 0 {
                            var rect = CGRect(
                                x: lineOrigin.x + (CGFloat(startColumn) * cellDimension.width),
                                y: lineOrigin.y,
                                width: CGFloat(columnSpan) * cellDimension.width,
                                height: cellDimension.height)

                            #if (lastLineExtends)
                            if (row-displayBuffer.yDisp) >= displayBuffer.rows - 1 {
                                let missing = frame.height - (cellDimension.height + CGFloat(row) + 1)
                                rect.size.height += missing
                                rect.origin.y -= missing
                            }
                            #endif

                            // The right margin beyond the last column needs no
                            // fill: the layer background paints it

                            context.setFillColor(cachedCGColor(backgroundColor))
                            context.fill(rect)
                        }
                    }
                }
            }

            context.restoreGState()

            if !underTextImages.isEmpty {
                let offsetScale = getImageScale()
                for image in underTextImages {
                    let col = image.col
                    let offsetX = CGFloat(image.kittyPixelOffsetX) / offsetScale
                    let offsetY = CGFloat(image.kittyPixelOffsetY) / offsetScale
                    let rect = CGRect(x: CGFloat (col)*cellDimension.width + offsetX,
                                      y: rowBase - CGFloat (image.pixelHeight) + offsetY,
                                      width: CGFloat (image.pixelWidth),
                                      height: CGFloat (image.pixelHeight))
                    image.image.draw (in: rect)
                }
            }

            if !lineInfo.boxDrawings.isEmpty {
                drawBoxDrawings(lineInfo.boxDrawings, lineOrigin: lineOrigin, in: context)
            }

            if !lineInfo.blockElements.isEmpty {
                drawBlockElements(lineInfo.blockElements, lineOrigin: lineOrigin, in: context)
            }

            if !lineInfo.powerlineGlyphs.isEmpty {
                drawPowerlineGlyphs(lineInfo.powerlineGlyphs,
                                    lineOrigin: lineOrigin,
                                    renderMode: renderMode,
                                    in: context)
            }

            context.setShouldAntialias(true)
            context.setAllowsAntialiasing(true)
            #if os(macOS)
            context.setShouldSmoothFonts(fontSmoothing)
            context.setAllowsFontSmoothing(fontSmoothing)
            #endif

            // Glyph drawing loop — reuses cached CTLines
            for prepared in preparedSegments {
                var processedGlyphs = 0
                for preparedRun in prepared.runs {
                    let run = preparedRun.run
                    let runGlyphsCount = CTRunGetGlyphCount(run)
                    if runGlyphsCount == 0 {
                        continue
                    }
                    let runFont = preparedRun.font ?? fontSet.normal

                    let runGlyphs = [CGGlyph](unsafeUninitializedCapacity: runGlyphsCount) { (bufferPointer, count) in
                        CTRunGetGlyphs(run, CFRange(), bufferPointer.baseAddress!)
                        count = runGlyphsCount
                    }

                    var coreTextPositions = [CGPoint](repeating: .zero, count: runGlyphsCount)
                    CTRunGetPositions(run, CFRange(), &coreTextPositions)

                    var positions = [CGPoint](repeating: .zero, count: runGlyphsCount)
                    if prepared.segment.utf16IsCellIdentity {
                        // One UTF-16 unit per cell: glyph index arithmetic
                        // yields each glyph's column directly.
                        let startColumn = prepared.segment.column + (processedGlyphs * prepared.segment.columnWidth)
                        for i in 0..<runGlyphsCount {
                            let glyphColumn = startColumn + (i * prepared.segment.columnWidth)
                            positions[i] = CGPoint(
                                x: lineOrigin.x + CGFloat(glyphColumn) * cellDimension.width,
                                y: lineOrigin.y + yOffset + coreTextPositions[i].y)
                        }
                    } else {
                        var runIndices = [CFIndex](repeating: 0, count: runGlyphsCount)
                        CTRunGetStringIndices(run, CFRange(), &runIndices)

                        // Position each glyph at its source cell's column; glyphs
                        // sharing a cell (base + combining marks) keep their
                        // CoreText offsets relative to the cluster's first glyph,
                        // so marks overlay the base instead of shifting columns.
                        // Same-cell glyphs are adjacent in glyph order, so a pair
                        // of locals replaces a per-run anchor dictionary.
                        var anchorOrdinal = -1
                        var anchorX: CGFloat = 0
                        for i in 0..<runGlyphsCount {
                            let ctPosition = coreTextPositions[i]
                            let ordinal = prepared.segment.cellOrdinal(forUTF16: runIndices[i])
                            let intraCluster: CGFloat
                            if ordinal == anchorOrdinal {
                                intraCluster = ctPosition.x - anchorX
                            } else {
                                anchorOrdinal = ordinal
                                anchorX = ctPosition.x
                                intraCluster = 0
                            }
                            let glyphColumn = prepared.segment.column + (ordinal * prepared.segment.columnWidth)
                            positions[i] = CGPoint(
                                x: lineOrigin.x + CGFloat(glyphColumn) * cellDimension.width + intraCluster,
                                y: lineOrigin.y + yOffset + ctPosition.y)
                        }
                    }
                    processedGlyphs += runGlyphsCount

                    context.setFillColor(
                        cachedCGColor(preparedRun.foregroundColor ?? effectiveNativeForegroundColor))

                    // Center full-width (CJK) and substituted glyphs within their
                    // multi-cell slot instead of pinning them to the cell's left
                    // edge. `positions` stays grid-aligned for the decorations
                    // below; only `glyphPositions` is shifted/scaled.
                    let ctRunFont = runFont as CTFont
                    var glyphPositions = positions
                    var scaledFits: [GlyphSlotFit]? = nil
                    if prepared.segment.columnWidth >= 2 {
                        var computed = [GlyphSlotFit](repeating: .identity, count: runGlyphsCount)
                        var anyScaled = false
                        for i in 0..<runGlyphsCount {
                            let fit = glyphSlotFit(font: ctRunFont, glyph: runGlyphs[i], columnWidth: prepared.segment.columnWidth)
                            computed[i] = fit
                            glyphPositions[i].x += fit.dx
                            glyphPositions[i].y += fit.dy
                            if fit.scale != 1 { anyScaled = true }
                        }
                        if anyScaled { scaledFits = computed }
                    }

                    if let scaledFits {
                        // Rare path: at least one glyph overflowed its slot and is
                        // drawn individually at a reduced point size.
                        for i in 0..<runGlyphsCount {
                            let s = scaledFits[i].scale
                            let drawFont: CTFont = s == 1
                                ? ctRunFont
                                : CTFontCreateCopyWithAttributes(ctRunFont, CTFontGetSize(ctRunFont) * s, nil, nil)
                            var g = runGlyphs[i]
                            var p = glyphPositions[i]
                            CTFontDrawGlyphs(drawFont, &g, &p, 1, context)
                        }
                    } else {
                        CTFontDrawGlyphs(runFont, runGlyphs, &glyphPositions, glyphPositions.count, context)
                    }

                    // Draw other attributes (decorations stay grid-aligned).
                    // The dictionary is only bridged for the rare decorated
                    // runs; undecorated runs skip the call entirely.
                    if preparedRun.hasDecorations {
                        let runAttributes = preparedRun.attributes as? [NSAttributedString.Key: Any] ?? [:]
                        drawRunAttributes(runAttributes, glyphPositions: positions, in: context)
                    }
                }
            }

            if !lineInfo.kittyPlaceholders.isEmpty {
                for placeholder in lineInfo.kittyPlaceholders {
                    guard let records = virtualPlacementsByImageId[placeholder.imageId] else {
                        continue
                    }
                    guard let record = records.first(where: { record in
                        if placeholder.placementId != 0 && record.placementId != placeholder.placementId {
                            return false
                        }
                        return record.cols > placeholder.placeholderCol &&
                            record.rows > placeholder.placeholderRow &&
                            record.cols > 0 &&
                            record.rows > 0
                    }) else {
                        continue
                    }
                    guard let image = kittyPlaceholderImage(imageId: placeholder.imageId, cache: &placeholderImageCache) else {
                        continue
                    }

                    let offsetScale = getImageScale()
                    let offsetX = CGFloat(record.pixelOffsetX) / offsetScale
                    let offsetY = CGFloat(record.pixelOffsetY) / offsetScale
                    let placementOriginX = lineOrigin.x + CGFloat(placeholder.col - placeholder.placeholderCol) * cellDimension.width + offsetX
                    let placementTopY = lineOrigin.y + CGFloat(placeholder.placeholderRow) * cellDimension.height
                    let placementOriginY = placementTopY - CGFloat(record.rows - 1) * cellDimension.height + offsetY
                    let placementRect = CGRect(x: placementOriginX,
                                               y: placementOriginY,
                                               width: CGFloat(record.cols) * cellDimension.width,
                                               height: CGFloat(record.rows) * cellDimension.height)
                    if placementRect.width <= 0 || placementRect.height <= 0 {
                        continue
                    }
                    let imageRect = kittyAspectFitRect(imageSize: image.size, in: placementRect)
                    let cellRect = CGRect(x: lineOrigin.x + CGFloat(placeholder.col) * cellDimension.width,
                                          y: lineOrigin.y,
                                          width: cellDimension.width,
                                          height: cellDimension.height)
                    context.saveGState()
                    context.clip(to: cellRect)
                    image.draw(in: imageRect)
                    context.restoreGState()
                }
            }

            if !overTextKittyImages.isEmpty {
                let offsetScale = getImageScale()
                for image in overTextKittyImages {
                    let col = image.col
                    let offsetX = CGFloat(image.kittyPixelOffsetX) / offsetScale
                    let offsetY = CGFloat(image.kittyPixelOffsetY) / offsetScale
                    let rect = CGRect(x: CGFloat (col)*cellDimension.width + offsetX,
                                      y: rowBase - CGFloat (image.pixelHeight) + offsetY,
                                      width: CGFloat (image.pixelWidth),
                                      height: CGFloat (image.pixelHeight))
                    image.image.draw (in: rect)
                }
            }
            if !otherImages.isEmpty {
                for image in otherImages {
                    let col = image.col
                    let rect = CGRect(x: CGFloat (col)*cellDimension.width,
                                      y: rowBase - CGFloat (image.pixelHeight),
                                      width: CGFloat (image.pixelWidth),
                                      height: CGFloat (image.pixelHeight))
                    image.image.draw (in: rect)
                }
            }
            switch renderMode {
            case .single:
                break
            case .doubledDown:
                context.restoreGState()
            case .doubledTop:
                context.restoreGState()
            case .doubleWidth:
                context.restoreGState()
            }
        }
        
#if os(macOS)
        // Fills gaps at the end with the default terminal background
        let box = CGRect (x: 0, y: 0, width: bounds.width, height: bounds.height.truncatingRemainder(dividingBy: cellHeight))
        if dirtyRect.intersects(box) {
            effectiveNativeBackgroundColor.setFill()
            context.fill ([box])
        }
#elseif false
        // Currently the caller on iOS is clearing the entire dirty region due to the ordering of
        // font change sizes, but once we fix that, we should remove the clearing of the dirty
        // region in the calling code, and enable this code instead.
        let lineOffset = calcLineOffset(forRow: lastRow)
        let lineOrigin = CGPoint(x: 0, y: frame.height - lineOffset)

        let inter = dirtyRect.intersection(CGRect (x: 0, y: lineOrigin.y, width: bounds.width, height: cellHeight))
        if !inter.isEmpty {
            effectiveNativeBackgroundColor.setFill()
            context.fill ([inter])
        }
#endif
        
#if os(iOS) || os(visionOS)
        if selection.active {
            let start, end: Position

            func drawSelectionHandle (drawStart: Bool, row: Int) {
                let lineOffset = calcLineOffset(forRow: row)
                let lineOrigin = frame.height - lineOffset
                
                context.saveGState ()
                let start = CGPoint (
                    x: CGFloat (drawStart ? start.col : end.col) * cellDimension.width,
                    y: lineOrigin)
                let end = CGPoint(x: start.x, y: start.y + cellDimension.height)
                
                context.move(to: end)
                context.addLine(to: start)
                let size = 12.0
                let location = drawStart ? end : start
                
                let rect = CGRect (origin:
                                    CGPoint (x: location.x-(size/2.0),
                                             y: location.y - (drawStart ? 0.0 : size)),
                                   size: CGSize (width: size, height: size))
                context.addEllipse(in: rect)
                context.closePath()
                context.setLineWidth(2)
                selectionHandleColor.set ()
                //TTColor.systemBlue.set ()
                context.drawPath(using: .fillStroke)
                context.restoreGState()
            }
            
            // Normalize the selection start/end, regardless of where it started
            let sstart = selection.start
            let send = selection.end
            if Position.compare (sstart, send) == .before {
                start = sstart
                end = send
            } else {
                start = send
                end = sstart
            }
            
            drawSelectionHandle (drawStart: true, row: start.row)
            drawSelectionHandle (drawStart: false, row: end.row)
        }
#endif
    }
    
    /// Update visible area
    func updateDisplay (notifyAccessibility: Bool)
    {
        defer { pendingDisplay = false }
        if terminal.synchronizedOutputActive {
            return
        }
        updateCursorPosition()
        guard let (rowStart, rowEnd) = terminal.getUpdateRange () else {
            if notifyUpdateChanges {
                let buffer = terminal.displayBuffer
                let y = buffer.yDisp+buffer.y
                terminalDelegate?.rangeChanged (source: self, startY: y, endY: y)
            }
            // Pure cursor moves (e.g. CSI C / CSI D from word-jumps) don't
            // mark any row dirty, so getUpdateRange() returns nil. With Metal
            // the cursor is drawn by the renderer reading buffer.x/y at draw
            // time, and MTKView is paused — without an explicit redraw the
            // cursor stays at its old screen position until something else
            // dirties a row. Trigger a redraw if the cursor moved.
            #if canImport(MetalKit)
            if metalView != nil {
                let buffer = terminal.displayBuffer
                let cursor = (x: buffer.x, y: buffer.yBase + buffer.y, hidden: terminal.cursorHidden)
                if lastRenderedCursor == nil || lastRenderedCursor! != cursor {
                    lastRenderedCursor = cursor
                    requestMetalDisplay()
                }
            }
            #endif
            return
        }
        if notifyUpdateChanges {
            terminalDelegate?.rangeChanged (source: self, startY: rowStart, endY: rowEnd)
        }

        terminal.clearUpdateRange ()

        #if os(macOS)
        let displayBuffer = terminal.displayBuffer
        var redrawStart = rowStart
        var redrawEnd = rowEnd
        var absoluteDependencyRange: ClosedRange<Int>?
        if !displayBuffer.lines.isEmpty,
           rowStart >= 0, rowEnd >= rowStart, rowEnd < terminal.rows {
            let maxRow = displayBuffer.lines.count - 1
            let absoluteStart = max(0, min(displayBuffer.yDisp + rowStart, maxRow))
            let absoluteEnd = max(absoluteStart,
                                  min(displayBuffer.yDisp + rowEnd, maxRow))
            let dependencies = TerminalBidi.renderingDependencyRange(
                rows: absoluteStart...absoluteEnd,
                buffer: displayBuffer,
                maximumRows: terminal.options.maximumBidiParagraphRows)
            absoluteDependencyRange = dependencies
            redrawStart = max(0, dependencies.lowerBound - displayBuffer.yDisp)
            redrawEnd = min(terminal.rows - 1,
                            dependencies.upperBound - displayBuffer.yDisp)
        }
        let baseLine = frame.height
        var region: CGRect
        // `rowStart`/`rowEnd` come from the terminal's update range, which is recorded
        // in `buffer.y` space (relative to `yBase`, the live screen). The rect below
        // maps them to the screen as if row `y` were screen row `y`, but
        // drawTerminalContents maps screen rects back to buffer rows via `yDisp`.
        // Those two agree only while the viewport is pinned to the bottom. Once the
        // user scrolls back by `k` rows, the cells that changed are drawn at screen
        // row `y + k` while the invalidation still covers screen row `y`, so the rows
        // that actually changed are never repainted and keep stale pixels until
        // something forces a full redraw. Invalidate everything in that case; the
        // draw still only repaints rows intersecting the dirty rect and reads each
        // from its correct `yDisp`-relative buffer line.
        if displayBuffer.yDisp != displayBuffer.yBase {
            region = CGRect (x: 0, y: 0, width: frame.width, height: frame.height)
        } else {
            region = CGRect (x: 0,
                             y: baseLine - (cellDimension.height + CGFloat(redrawEnd) * cellDimension.height),
                             width: frame.width,
                             height: CGFloat(redrawEnd-redrawStart + 1) * cellDimension.height)

            // If we are the last line, we should also queue a refresh for the "remaining" bits at the
            // end which can be redrawn by large unicode
            if redrawEnd == terminal.rows - 1 {
                let oh = region.height
                let oy = region.origin.y
                region = CGRect (x: 0, y: 0, width: frame.width, height: oh + oy)
            } else {
                // Region ends mid-screen (a restricted DECSTBM region): extend the
                // invalidation down by one cell so the sub-cell remainder just below the
                // band's bottom row (descenders / tall unicode) is cleared too. Previously
                // only rowEnd == rows-1 got this, leaving a one-row ghost below the region.
                let extra = cellDimension.height
                let newY = max (0, region.origin.y - extra)
                region = CGRect (x: 0, y: newY, width: frame.width, height: region.maxY - newY)
            }
        }
#if canImport(MetalKit)
        if metalView != nil {
            let buffer = displayBuffer
            if buffer.lines.count == 0 {
                metalDirtyRange = nil
            } else if let absoluteDependencyRange {
                metalDirtyRange = absoluteDependencyRange
            } else {
                let maxRow = buffer.lines.count - 1
                let visibleStart = buffer.yDisp
                let visibleEnd = min(maxRow, buffer.yDisp + buffer.rows - 1)
                if rowStart >= 0 && rowEnd >= rowStart && rowEnd < terminal.rows {
                    let absStart = buffer.yDisp + rowStart
                    let absEnd = buffer.yDisp + rowEnd
                    let clampedStart = max(0, min(absStart, maxRow))
                    let clampedEnd = max(0, min(absEnd, maxRow))
                    if clampedStart <= clampedEnd {
                        metalDirtyRange = clampedStart...clampedEnd
                    } else if visibleStart <= visibleEnd {
                        metalDirtyRange = visibleStart...visibleEnd
                    } else {
                        metalDirtyRange = nil
                    }
                } else if visibleStart <= visibleEnd {
                    metalDirtyRange = visibleStart...visibleEnd
                } else {
                    metalDirtyRange = nil
                }
            }
            lastRenderedCursor = (x: buffer.x, y: buffer.yBase + buffer.y, hidden: terminal.cursorHidden)
            requestMetalDisplay()
        } else {
            setNeedsDisplay(region)
        }
#else
        setNeedsDisplay(region)
#endif
        #else
        // TODO iOS: need to update the code above, but will do that when I get some real
        // life data being fed into it.
        #if canImport(MetalKit)
        if metalView != nil {
            metalDirtyRange = metalVisibleRange()
            let buffer = terminal.displayBuffer
            lastRenderedCursor = (x: buffer.x, y: buffer.yBase + buffer.y, hidden: terminal.cursorHidden)
            requestMetalDisplay()
        } else {
            setNeedsDisplay(bounds)
        }
        #else
        setNeedsDisplay(bounds)
        #endif
        #endif

        updateDebugDisplay ()
        
        if (notifyAccessibility) {
            accessibility.invalidate ()
            #if os(iOS)
            UIAccessibility.post(notification: .layoutChanged, argument: nil)
            #endif
            #if os(macOS)
            NSAccessibility.post (element: self, notification: .valueChanged)
            NSAccessibility.post (element: self, notification: .selectedTextChanged)
            #endif
        }
    }
    
    func updateCursorPosition()
    {
        guard let caretView else { return }
        //let lineOrigin = CGPoint(x: 0, y: frame.height - (cellDimension.height * (CGFloat(terminal.buffer.y - terminal.buffer.yDisp + 1))))
        //caretView.frame.origin = CGPoint(x: lineOrigin.x + (cellDimension.width * CGFloat(terminal.buffer.x)), y: lineOrigin.y)
        let buffer = terminal.displayBuffer
        let vy = buffer.yBase + buffer.y
        
        if vy >= buffer.yDisp + buffer.rows {
            caretView.removeFromSuperview()
            return
        } else if terminal.cursorHidden == false && caretView.superview != self {
            addSubview(caretView)
        } else if terminal.cursorHidden == true && caretView.superview == self {
            caretView.removeFromSuperview()
        }
        let doublePosition = buffer.lines [vy].renderMode == .single ? 1.0 : 2.0
        #if os(iOS) || os(visionOS)
        let offset = (cellDimension.height * (CGFloat(buffer.y+(buffer.yBase))))
        let lineOrigin = CGPoint(x: 0, y: offset)
        #else
        let offset = (cellDimension.height * (CGFloat(buffer.y-(buffer.yDisp-buffer.yBase)+1)))
        let lineOrigin = CGPoint(x: 0, y: frame.height - offset)
        #endif
        let charUnderCursor = buffer.lines [vy][buffer.x]
        // Span the caret across the full character so a block cursor covers a
        // full-width (CJK) glyph instead of only its left half.
        let cursorColumnWidth = max(1, Int(charUnderCursor.width))
        // In BiDi rows the caret is drawn at the visual column of the logical
        // cursor position.
        var caretCol = buffer.x
        if vy >= 0, vy < buffer.lines.count,
           let bidiLayout = TerminalBidi.layout(row: vy, buffer: buffer,
                                                cols: terminal.cols, terminal: terminal,
                                                font: fontSet.normal,
                                                hostPolicy: bidiHostPolicy),
           caretCol >= 0, caretCol < bidiLayout.logicalToVisualCol.count {
            caretCol = bidiLayout.logicalToVisualCol[caretCol]
        }
        caretView.frame.origin = CGPoint(x: lineOrigin.x + (cellDimension.width * doublePosition * CGFloat(caretCol)), y: lineOrigin.y)
        caretView.frame.size.width = cellDimension.width * doublePosition * CGFloat(cursorColumnWidth)
        caretView.setText (ch: charUnderCursor)
    }
    
    // Does not use a default argument and merge, because it is called back
    func updateDisplay ()
    {
        updateTextBlinkLifecycle()
        updateDisplay (notifyAccessibility: true)
        updateDebugDisplay()
        pendingDisplay = false
    }
    
    //
    // The code below is intended to not repaint too often, which can produce flicker, for example
    // when the user refreshes the display, and this repains the screen, as dispatch delivers data
    // in blocks of 1024 bytes, which is not enough to cover the whole screen, so this delays
    // the update for a 1/600th of a second.
    //
    // It is also cheap, so should be called when new data has been posted or received.
    func queuePendingDisplay ()
    {
        if terminal.synchronizedOutputActive {
            return
        }
        // throttle
        if !pendingDisplay {
            let fps60 = 16670000
            // let fps30 = 16670000*2
            let fpsDelay = fps60
            pendingDisplay = true
            DispatchQueue.main.asyncAfter(
                deadline: DispatchTime (uptimeNanoseconds: DispatchTime.now().uptimeNanoseconds + UInt64 (fpsDelay)),
                execute: updateDisplay)
        } else {
        }
    }

#if canImport(MetalKit)
    func requestMetalDisplay() {
        guard let metalView = metalView else {
            return
        }
        metalView.setNeedsDisplay(metalView.bounds)
    }

    func queueMetalDisplay() {
        guard metalView != nil else {
            return
        }
        if !pendingMetalDisplay {
            let fps60 = 16670000
            let fpsDelay = fps60
            pendingMetalDisplay = true
            DispatchQueue.main.asyncAfter(
                deadline: DispatchTime (uptimeNanoseconds: DispatchTime.now().uptimeNanoseconds + UInt64 (fpsDelay))) { [weak self] in
                    guard let self else { return }
                    self.pendingMetalDisplay = false
                    self.metalView?.setNeedsDisplay(self.metalView?.bounds ?? .zero)
                }
        }
    }
#endif
    
    ///
    /// This takes a string returned by events (NSEvent or UIKey) as the 'charactersIngoringModifiers'
    /// and returns the control-version of that, and only applies to a handful of characters
    ///
    func applyControlToEventCharacters (_ ch: String) -> [UInt8]
    {
        let arr = [UInt8](ch.utf8)
        if arr.count == 1 {
            let ch = Character (UnicodeScalar (arr [0]))
            var value: UInt8
            switch ch {
            case "A"..."Z":
                value = (ch.asciiValue! - 0x40 /* - 'A' + 1 */)
            case "a"..."z":
                value = (ch.asciiValue! - 0x60 /* - 'a' + 1 */)
            case "\\":
                value = 0x1c
            case "_":
                value = 0x1f
            case "]":
                value = 0x1d
            case "[":
                value = 0x1b
            case "^", "6":
                value = 0x1e
            case " ":
                value = 0
            default:
                return []
            }
            return [value]
        }
        return []
    }
    /**
     * Returns the thumb size in proportion to the visible content of the entire content, alternate buffers are not scrollable, so this returns 0
     */
    public var scrollThumbsize: CGFloat {
        get {
            let displayBuffer = terminal.displayBuffer
            if terminal.isDisplayBufferAlternate {
                return 0
            }
            
            // the thumb size is the proportion of the visible content of the
            // entire content but don't make it too small
            return max (CGFloat (displayBuffer.rows) / CGFloat (displayBuffer.lines.count), 0.01)
        }
    }
    
    /**
     * Gets a value indicating the relative position of the terminal viewport
     */
    public var scrollPosition: Double {
        get {
            let displayBuffer = terminal.displayBuffer
            if terminal.isDisplayBufferAlternate || displayBuffer.yDisp <= 0 {
                return 0
            }
            
            let maxScrollback = displayBuffer.lines.count - displayBuffer.rows
            if displayBuffer.yDisp >= maxScrollback {
                return 1
            }
            
            return Double (displayBuffer.yDisp) / Double (maxScrollback)
        }
    }
    
    /// <summary>
    /// Gets a value indicating whether or not the user can scroll the terminal contents
    /// </summary>
    public var canScroll: Bool {
        get {
            let displayBuffer = terminal.displayBuffer
            return !terminal.isDisplayBufferAlternate &&
                displayBuffer.hasScrollback &&
                displayBuffer.lines.count > displayBuffer.rows
        }
    }
    
    public func scroll (toPosition: Double)
    {
        let displayBuffer = terminal.displayBuffer
        let oldPosition = displayBuffer.yDisp
        
        let maxScrollback = max(0, displayBuffer.lines.count - displayBuffer.rows)
        var newScrollPosition = Int (Double (maxScrollback) * toPosition)
        
        if newScrollPosition < 0 {
            newScrollPosition = 0
        }
        if newScrollPosition > maxScrollback {
            newScrollPosition = maxScrollback
        }

        if newScrollPosition != oldPosition {
            scrollTo(row: newScrollPosition)
        } else {
            updateUserScrollingState(for: newScrollPosition, in: displayBuffer)
        }
    }

    private func updateUserScrollingState(for row: Int, in displayBuffer: Buffer) {
        let maxScrollback = max(0, displayBuffer.lines.count - displayBuffer.rows)
        let isUserScrolling = row < maxScrollback
        userScrolling = isUserScrolling
        terminal.userScrolling = isUserScrolling
    }
    
    public func scrollTo (row: Int, notifyAccessibility: Bool = true)
    {
        let displayBuffer = terminal.displayBuffer
        let maxScrollback = max(0, displayBuffer.lines.count - displayBuffer.rows)
        let targetRow = max(0, min(row, maxScrollback))
#if os(iOS) || os(visionOS)
        resetManualScrollOffsetWithinRow()
#endif
        updateUserScrollingState(for: targetRow, in: displayBuffer)

        if targetRow != displayBuffer.yDisp {
            terminal.setViewYDisp (targetRow)

            // tell the terminal we want to refresh all the rows
            terminal.refresh (startRow: 0, endRow: terminal.rows)

            // do the display update
            updateDisplay (notifyAccessibility: notifyAccessibility)
            //selectionView.notifyScrolled(source: terminal)
            terminalDelegate?.scrolled (source: self, position: scrollPosition)
            updateScroller()
            setNeedsDisplay(frame)
        } else {
#if os(iOS) || os(visionOS)
            // The row did not change, but we just cleared any sub-row manual
            // scroll offset above; resync contentOffset so a later output-driven
            // updateScroller does not snap the view up by that stale fractional
            // amount.
            updateScroller()
#endif
        }
    }
    
    /// Scrolls the content of the terminal one page up
    public func pageUp()
    {
        if terminal.isDisplayBufferAlternate {
            send (EscapeSequences.cmdPageUp)
        } else {
            scrollUp (lines: terminal.rows)
        }
    }
    
    /// Scrolls the content of the terminal one page down
    public func pageDown ()
    {
        if terminal.isDisplayBufferAlternate {
            send (EscapeSequences.cmdPageDown)
        } else {
            scrollDown (lines: terminal.rows)
        }
    }

    /// Scrolls up the content of the terminal the specified number of lines
    public func scrollUp (lines: Int)
    {
        let newPosition = max (terminal.displayBuffer.yDisp - lines, 0)
        scrollTo (row: newPosition)
    }
    
    /// Scrolls down the content of the terminal the specified number of lines
    public func scrollDown (lines: Int)
    {
        let displayBuffer = terminal.displayBuffer
        let newPosition = max (0, min (displayBuffer.yDisp + lines, displayBuffer.lines.count - displayBuffer.rows))
        scrollTo (row: newPosition)
    }
      
    func feedPrepare()
    {
        search.invalidate()
        // Preserve manual selection while output is streaming when mouse reporting is disabled.
        if allowMouseReporting {
            selection.active = false
        }
        startDisplayUpdates()
    }
    
    func feedFinish ()
    {
        suspendDisplayUpdates ()
        if shouldDisplayImmediatelyAfterUserInput() {
            displayImmediately()
            return
        }
        queuePendingDisplay()
    }

    private func shouldDisplayImmediatelyAfterUserInput() -> Bool {
        guard !terminal.synchronizedOutputActive else { return false }
        let last = loadLastUserInputUptimeNs()
        guard last > 0 else { return false }
        let now = DispatchTime.now().uptimeNanoseconds
        guard now >= last else { return false }
        return now - last <= interactiveInputDisplayWindowNs
    }

    /// Records that the user just produced input, opening the immediate-display
    /// window. `lastUserInputUptimeNs` is written here on the main thread but
    /// read from the (possibly background) feed thread in feedFinish(), so both
    /// accesses go through userInputLock to avoid a data race / torn read.
    func recordUserInput() {
        let now = DispatchTime.now().uptimeNanoseconds
        userInputLock.lock()
        lastUserInputUptimeNs = now
        userInputLock.unlock()
    }

    private func loadLastUserInputUptimeNs() -> UInt64 {
        userInputLock.lock()
        defer { userInputLock.unlock() }
        return lastUserInputUptimeNs
    }

    private func displayImmediately() {
        guard !Thread.isMainThread else {
            updateDisplay()
            return
        }
        // Coalesce with the throttled path: if a redraw is already scheduled
        // (either here or via queuePendingDisplay), don't post another. This
        // bypasses the 16.67ms frame-rate timer so echo feels responsive, while
        // still collapsing a burst of feed chunks into a single main-thread
        // redraw instead of flooding the main queue with one updateDisplay per
        // chunk. updateDisplay() clears pendingDisplay, reopening the gate.
        guard !pendingDisplay else { return }
        pendingDisplay = true
        DispatchQueue.main.async { [weak self] in
            self?.updateDisplay()
        }
    }

    /// Sends data to the terminal emulator for interpretation, this can be invoked from a background thread
    public func feed (byteArray: ArraySlice<UInt8>)
    {
        feedPrepare()
        terminal.feed (buffer: byteArray)
        feedFinish()
    }
    
    /// Sends data to the terminal emulator for interpretation, this can be invoked from a background thread
    public func feed (text: String)
    {
        feedPrepare()
        terminal.feed (text: text)
        feedFinish()
    }
         
    /**
     * Triggers a resize of the underlying terminal to the desired columsn and rows
     */
    public func resize (cols: Int, rows: Int)
    {
        terminal.resize (cols: cols, rows: rows)
        sizeChanged (source: terminal)
        terminal.softReset()
    }

    /**
     * Changes the scrollback size at runtime.
     *
     * - Parameter newScrollback: The new scrollback size in lines. Pass `nil` to disable scrollback.
     */
    public func changeScrollback (_ newScrollback: Int?)
    {
        terminal.changeScrollback(newScrollback)
        updateScroller()
        terminalDelegate?.scrolled(source: self, position: scrollPosition)
        queuePendingDisplay()
    }

    /**
     * Discards the scrollback history without clearing the visible screen,
     * the equivalent of Terminal.app's "Clear to Start" / Cmd-K affordance.
     */
    public func clearScrollback ()
    {
        terminal.clearScrollback()
        updateScroller()
        terminalDelegate?.scrolled(source: self, position: scrollPosition)
        queuePendingDisplay()
    }
    
    /**
     * Sends the specified slice of byte arrays to the program running under the terminal emulator
     * - Parameter data: the slice of an array to send to the client
     *
     * Thread contract (F.4): this runs the OSC 133 submission heuristic
     * (`terminal.registerUserInput`) synchronously, mutating terminal state, so
     * it MUST be called on the same thread that drives `terminal.feed` — the
     * main thread for a `TerminalView`. Do not call it from a background I/O
     * thread while feeding the terminal from another; doing so races the
     * scanner against the parser and can leave the buffer armed after a
     * submission (the injection direction). A host that needs a different
     * threading model must marshal input onto the view's thread itself. The
     * debug precondition below catches violations early.
     */
    public func send(data: ArraySlice<UInt8>)
    {
        #if DEBUG
        // Catch a host that violates the same-thread contract. Uses
        // `Thread.isMainThread` rather than `dispatchPrecondition(.onQueue:)`,
        // which is unreliable under Swift Concurrency's main-actor executor.
        assert(Thread.isMainThread, "TerminalView.send(data:) must be called on the main thread")
        #endif
        recordUserInput()
        ensureCaretIsVisible ()
        #if os(iOS) || os(visionOS)
        if TerminalView.textInputDebugEnabled {
            let previewBytes = data.prefix(32).map { String(format: "%02X", $0) }.joined(separator: " ")
            print("UITextInput[\(TerminalView.textInputLogCounter + 1)]: send bytes=\(data.count) [\(previewBytes)]")
            TerminalView.textInputLogCounter += 1
        }
        #endif
        terminal.registerUserInput(data)
        terminalDelegate?.send(source: self, data: data)
    }
    
    /**
     * Sends the specified string encoded at utf8 to the program running under the terminal emulator
     * - Parameter txt: the string to send to the client
     */
    public func send (txt: String) {
        #if os(iOS) || os(visionOS)
        if TerminalView.textInputDebugEnabled {
            print("UITextInput[\(TerminalView.textInputLogCounter + 1)]: send txt=\(txt.debugDescription)")
            TerminalView.textInputLogCounter += 1
        }
        #endif
        let array = [UInt8] (txt.utf8)
        send (data: array[...])
    }
    
    /**
     * Sends the specified array of bytes to the program running under the terminal emulator
     * - Parameter bytes: the bytes to send to the client
     */
    public func send (_ bytes: [UInt8]) {
        send (data: (bytes)[...])
    }
    
    func sendKeyUp ()
    {
        send (terminal.applicationCursor ? EscapeSequences.moveUpApp : EscapeSequences.moveUpNormal)
    }
    
    func sendKeyDown ()
    {
        send (terminal.applicationCursor ? EscapeSequences.moveDownApp : EscapeSequences.moveDownNormal)
    }

    private func sendHorizontalKey(left: Bool) {
        let buffer = terminal.displayBuffer
        let row = buffer.yBase + buffer.y
        let baseDirection = TerminalBidi.resolvedBaseDirection(
            row: row, buffer: buffer, cols: terminal.cols, terminal: terminal,
            font: fontSet.normal, hostPolicy: bidiHostPolicy)
        let swap = terminal.bidiArrowKeySwap && baseDirection == .rightToLeft
        let sendLeft = swap ? !left : left
        if sendLeft {
            send(terminal.applicationCursor
                 ? EscapeSequences.moveLeftApp : EscapeSequences.moveLeftNormal)
        } else {
            send(terminal.applicationCursor
                 ? EscapeSequences.moveRightApp : EscapeSequences.moveRightNormal)
        }
    }
    
    func sendKeyLeft()
    {
        sendHorizontalKey(left: true)
    }
    
    func sendKeyRight ()
    {
        sendHorizontalKey(left: false)
    }
    
    class AppleImage: TerminalImage, KittyPlacementImage {
        var image: TTImage
        var pixelWidth: Int
        var pixelHeight: Int
        var col: Int
        var kittyIsKitty: Bool = false
        var kittyImageId: UInt32?
        var kittyImageNumber: UInt32?
        var kittyPlacementId: UInt32?
        var kittyZIndex: Int = 0
        var kittyCol: Int = 0
        var kittyRow: Int = 0
        var kittyCols: Int = 0
        var kittyRows: Int = 0
        var kittyPixelOffsetX: Int = 0
        var kittyPixelOffsetY: Int = 0
        
        init (image: TTImage, width: Int, height: Int, onCol: Int) {
            self.image = image
            self.pixelWidth = width
            self.pixelHeight = height
            self.col = onCol
        }
    }
    // Computes the number of columns and rows used by the image
    func computeCellRows (_ size: CGSize) -> (cols: Int, rows: Int) {
        return (cols: Int ((size.width+cellDimension.width-1)/cellDimension.width),
                rows: Int ((size.height+cellDimension.height-1)/cellDimension.height))
    }
    
    public func createImageFromBitmap(source: Terminal, bytes: inout [UInt8], width: Int, height: Int) {
        guard width > 0, height > 0 else {
            source.kittyPlacementContext?.placementRejected = true
            return
        }
        let (bytesPerRow, rowOverflow) = width.multipliedReportingOverflow(by: 4)
        let (totalBytes, totalOverflow) = bytesPerRow.multipliedReportingOverflow(by: height)
        guard !rowOverflow, !totalOverflow, bytes.count >= totalBytes else {
            source.kittyPlacementContext?.placementRejected = true
            return
        }
        let rgbColorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo: CGBitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        let pixelData = NSData(bytes: bytes, length: bytes.count)
        guard let providerRef: CGDataProvider = CGDataProvider(data: pixelData) else {
            source.kittyPlacementContext?.placementRejected = true
            return
        }
        guard let cgimage: CGImage = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: bytesPerRow, space: rgbColorSpace, bitmapInfo: bitmapInfo,
                provider: providerRef, decode: nil, shouldInterpolate: true,
                intent: .defaultIntent) else {
            source.kittyPlacementContext?.placementRejected = true
            return
        }
        
        let image = TTImage (cgImage: cgimage, size: CGSize (width: width, height: height))
        if let context = terminal.kittyPlacementContext {
            insertImage (image, width: context.widthRequest, height: context.heightRequest, preserveAspectRatio: context.preserveAspectRatio)
        } else {
            insertImage (image, width: CGFloat (width) > frame.width ? .percent(100) : .auto, height: .auto, preserveAspectRatio: true)
        }
    }

    /// ImageIO formats that support subsampled decoding without allocating the
    /// full uncompressed pixel buffer first.
    private static let subsampledRasterImageTypes: Set<String> = [
        "public.jpeg",
        "public.heic",
        "public.heif",
    ]

    /// Draws a lazy ImageIO `CGImage` once into an RGBA bitmap so `insertImage`
    /// does not re-decode the source container on every stripe.
    private static func rasterizeInlineCGImage(_ image: CGImage) -> CGImage? {
        let width = image.width
        let height = image.height
        let (bytesPerRow, overflow) = width.multipliedReportingOverflow(by: 4)
        guard width > 0, height > 0, !overflow,
              let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return nil
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    /// Decodes page 0 of an untrusted raster image payload through ImageIO using
    /// `Terminal.allowedRasterImageTypes`, bit-depth-aware pixel byte limits, and
    /// single-pass rasterization. Returns the rasterized `CGImage` and its logical point size.
    static func decodeInlineCGImage(
        data: Data,
        terminal: Terminal,
        useKittyLimits: Bool? = nil
    ) -> (cgImage: CGImage, pointSize: CGSize)? {
        let isKitty = useKittyLimits ?? (terminal.kittyPlacementContext != nil)
        let maxPixelDimension = isKitty
            ? terminal.options.kittyGraphics.maximumImageDimension
            : terminal.options.inlineImages.maximumPixelDimension
        let maxDecodedBytes = isKitty
            ? terminal.options.kittyGraphics.maximumImageBytes
            : terminal.options.inlineImages.maximumDecodedBytes
        let allowDownsample = !isKitty && terminal.options.inlineImages.downsampleOversizedImages

        guard !data.isEmpty,
              maxPixelDimension > 0,
              maxDecodedBytes > 0 else {
            return nil
        }
        #if canImport(ImageIO)
        let pngSignature: [UInt8] = [137, 80, 78, 71, 13, 10, 26, 10]
        if data.starts(with: pngSignature),
           !terminal.validateKittyPNGHeader(
                data,
                maxDimension: maxPixelDimension,
                maxPixelBytes: maxDecodedBytes) {
            return nil
        }
        let imageOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, imageOptions),
              let type = CGImageSourceGetType(source) as String?,
              Terminal.allowedRasterImageTypes.contains(type),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, imageOptions) as? [CFString: Any],
              let pixelWidth = props[kCGImagePropertyPixelWidth] as? Int,
              let pixelHeight = props[kCGImagePropertyPixelHeight] as? Int,
              let bytesPerPixel = Terminal.estimatedDecodedBytesPerPixel(from: props),
              pixelWidth > 0,
              pixelHeight > 0,
              pixelWidth <= maxPixelDimension,
              pixelHeight <= maxPixelDimension else {
            return nil
        }
        let (pixelCount, pixelOverflow) = Int64(pixelWidth).multipliedReportingOverflow(by: Int64(pixelHeight))
        let (fullDecodedBytes, byteOverflow) = pixelCount.multipliedReportingOverflow(by: Int64(bytesPerPixel))
        guard !pixelOverflow, !byteOverflow, fullDecodedBytes > 0 else {
            return nil
        }

        let canDownsample = allowDownsample && Self.subsampledRasterImageTypes.contains(type)
        let sourceByteCeiling: Int64
        if canDownsample {
            let (quadBytes, quadOverflow) = Int64(maxDecodedBytes).multipliedReportingOverflow(by: 4)
            let cappedQuad = min(Int64(400 * 1024 * 1024), quadOverflow ? Int64.max : quadBytes)
            sourceByteCeiling = max(Int64(maxDecodedBytes), cappedQuad)
        } else {
            sourceByteCeiling = Int64(maxDecodedBytes)
        }
        guard fullDecodedBytes <= sourceByteCeiling else {
            return nil
        }

        let orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value ?? 1
        let swapsAxes = orientation >= 5 && orientation <= 8
        let needsDownsample = fullDecodedBytes > Int64(maxDecodedBytes)
        let needsTransform = orientation != 1

        let cgImage: CGImage
        if !needsDownsample && !needsTransform {
            guard let decoded = CGImageSourceCreateImageAtIndex(source, 0, imageOptions),
                  decoded.width == pixelWidth,
                  decoded.height == pixelHeight else {
                return nil
            }
            let decodedBpp = max(4, (decoded.bitsPerPixel + 7) / 8)
            let (decodedPixels, dpOverflow) = Int64(decoded.width).multipliedReportingOverflow(by: Int64(decoded.height))
            let (decodedBytes, dbOverflow) = decodedPixels.multipliedReportingOverflow(by: Int64(decodedBpp))
            guard !dpOverflow, !dbOverflow, decodedBytes <= Int64(maxDecodedBytes) else {
                return nil
            }
            // Rasterize once into an 8-bit RGBA bitmap (including JPEG) so
            // multi-stripe rendering does not re-decode the container per row.
            cgImage = Self.rasterizeInlineCGImage(decoded) ?? decoded
        } else {
            let maxPixelSize: Int
            if needsDownsample {
                let scale = sqrt(Double(maxDecodedBytes) / Double(fullDecodedBytes))
                maxPixelSize = max(1, Int(floor(Double(max(pixelWidth, pixelHeight)) * scale)))
            } else {
                maxPixelSize = max(pixelWidth, pixelHeight)
            }
            let thumbnailOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: false,
                kCGImageSourceShouldCache: false,
            ]
            guard let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary),
                  thumb.width > 0,
                  thumb.height > 0 else {
                return nil
            }
            let thumbBpp = max(4, (thumb.bitsPerPixel + 7) / 8)
            let (thumbPixels, thumbPixelOverflow) = Int64(thumb.width).multipliedReportingOverflow(by: Int64(thumb.height))
            let (thumbBytes, thumbByteOverflow) = thumbPixels.multipliedReportingOverflow(by: Int64(thumbBpp))
            guard !thumbPixelOverflow, !thumbByteOverflow,
                  thumbBytes <= Int64(maxDecodedBytes) else {
                return nil
            }
            cgImage = Self.rasterizeInlineCGImage(thumb) ?? thumb
        }

        func validDpi(_ key: CFString) -> CGFloat {
            guard let raw = (props[key] as? NSNumber)?.doubleValue,
                  raw.isFinite, raw >= 1.0, raw <= 72_000.0 else {
                return 72.0
            }
            return CGFloat(raw)
        }
        let rawDpiWidth = validDpi(kCGImagePropertyDPIWidth)
        let rawDpiHeight = validDpi(kCGImagePropertyDPIHeight)
        let orientedPixelWidth = swapsAxes ? pixelHeight : pixelWidth
        let orientedPixelHeight = swapsAxes ? pixelWidth : pixelHeight
        let orientedDpiWidth = swapsAxes ? rawDpiHeight : rawDpiWidth
        let orientedDpiHeight = swapsAxes ? rawDpiWidth : rawDpiHeight
        let pointWidth = CGFloat(orientedPixelWidth) * 72.0 / orientedDpiWidth
        let pointHeight = CGFloat(orientedPixelHeight) * 72.0 / orientedDpiHeight
        guard pointWidth.isFinite, pointHeight.isFinite, pointWidth > 0, pointHeight > 0 else {
            return nil
        }
        return (cgImage, CGSize(width: pointWidth, height: pointHeight))
        #else
        return nil
        #endif
    }

    /// Decodes an untrusted inline image payload through ImageIO using
    /// `Terminal.allowedRasterImageTypes` and the pixel and byte limits in
    /// `terminal.options.inlineImages` (or `terminal.options.kittyGraphics`
    /// while placing or rendering a Kitty image). Rejects vector formats, document
    /// formats, and oversized images before allocating a bitmap.
    static func decodeInlineImage(
        data: Data,
        terminal: Terminal,
        useKittyLimits: Bool? = nil
    ) -> TTImage? {
        guard let decoded = decodeInlineCGImage(
            data: data,
            terminal: terminal,
            useKittyLimits: useKittyLimits) else {
            return nil
        }
        #if os(iOS) || os(visionOS)
        let imageScale = CGFloat(decoded.cgImage.width) / decoded.pointSize.width
        let validScale = (imageScale.isFinite && imageScale > 0) ? imageScale : 1.0
        return UIImage(cgImage: decoded.cgImage, scale: validScale, orientation: .up)
        #else
        return NSImage(cgImage: decoded.cgImage, size: decoded.pointSize)
        #endif
    }
   
    public func createImage (source: Terminal, data: Data, width widthRequest: ImageSizeRequest, height heightRequest: ImageSizeRequest, preserveAspectRatio: Bool)
    {
        guard let img = Self.decodeInlineImage(data: data, terminal: source) else {
            source.kittyPlacementContext?.placementRejected = true
            return
        }
        insertImage (img, width: widthRequest, height: heightRequest, preserveAspectRatio: preserveAspectRatio)
    }
    
    // Inserts the specified image at the current buffer position (x, y) using the specified size requests
    // and aspect ratio request.   The insertion is done by adding slices of the image, one per line
    // to the buffer.
    func insertImage (_ image: TTImage, width widthRequest: ImageSizeRequest, height heightRequest: ImageSizeRequest, preserveAspectRatio: Bool)
    {
        let placementContext = terminal.kittyPlacementContext
        func rejectKittyIfNeeded() {
            if placementContext != nil {
                terminal.kittyPlacementContext?.placementRejected = true
            }
        }

        let limits = terminal.options.inlineImages
        if placementContext != nil {
            guard terminal.kittyMaxPlacementCellsLimit > 0 else {
                rejectKittyIfNeeded()
                return
            }
        } else {
            guard limits.maximumDisplayDimension > 0,
                  limits.maximumDisplayRows > 0 else {
                return
            }
        }
        let displayScale = getImageScale ()
        guard image.size.width.isFinite, image.size.height.isFinite,
              image.size.width > 0, image.size.height > 0,
              cellDimension.width.isFinite, cellDimension.height.isFinite,
              cellDimension.width > 0, cellDimension.height > 0,
              displayScale.isFinite, displayScale > 0 else {
            rejectKittyIfNeeded()
            return
        }
        let buffer = terminal.buffer
        var img = image
        
        // Converts a size request in a single dimension into an absolute pixel value, where
        // the `dim` is the request, `regionSize` is the available view space, and `imageSize` is
        // the size of the image along the dimension being requested
        func getPixels (fromDim dim: ImageSizeRequest, regionSize: CGFloat, imageSize: CGFloat, cellSize: CGFloat) -> CGFloat {
            switch dim {
            case .auto:
                return imageSize/displayScale
            case .cells(let n):
                return cellSize * CGFloat (n)
            case .pixels(let n):
                return CGFloat (n)
            case .percent(let pct):
                return CGFloat (pct) * 0.01 * regionSize
            }
        }

        func pixelSizeForImage (_ image: TTImage) -> CGSize? {
            #if os(macOS)
            for rep in image.representations {
                if rep.pixelsWide > 0 && rep.pixelsHigh > 0 {
                    return CGSize(width: rep.pixelsWide, height: rep.pixelsHigh)
                }
            }
            return nil
            #else
            if let cgImage = image.cgImage {
                return CGSize(width: cgImage.width, height: cgImage.height)
            }
            let scale = image.scale
            if scale > 0 {
                return CGSize(width: image.size.width * scale, height: image.size.height * scale)
            }
            return nil
            #endif
        }

        let pixelSize = placementContext == nil ? nil : pixelSizeForImage(img)
        let widthImageSize: CGFloat
        let heightImageSize: CGFloat
        switch widthRequest {
        case .auto:
            widthImageSize = pixelSize?.width ?? img.size.width
        default:
            widthImageSize = img.size.width
        }
        switch heightRequest {
        case .auto:
            heightImageSize = pixelSize?.height ?? img.size.height
        default:
            heightImageSize = img.size.height
        }

        var width = getPixels (fromDim: widthRequest, regionSize: frame.width, imageSize: widthImageSize, cellSize: cellDimension.width)
        var height = getPixels (fromDim: heightRequest, regionSize: frame.height, imageSize: heightImageSize, cellSize: cellDimension.height)
        
        var needsScale = false
        if preserveAspectRatio {
            switch (widthRequest, heightRequest) {
            case (.auto, .auto):
                break
            case (_, .auto):
                height = (width * img.size.height) / img.size.width
            case (.auto, _):
                width = (height * img.size.width) / img.size.height
            case (_, _):
                needsScale = true
            }
        }

        guard width.isFinite, height.isFinite, width > 0, height > 0 else {
            rejectKittyIfNeeded()
            return
        }

        let maxRows: Int
        if placementContext != nil {
            // Kitty placements enforce Kitty's own maximumPlacementCells limit
            // rather than OSC 1337's inlineImages display clamp, so rendered
            // dimensions stay consistent with Kitty's grid and cursor math.
            let maxSurface: CGFloat = 32_768
            guard width <= maxSurface, height <= maxSurface else {
                rejectKittyIfNeeded()
                return
            }
            maxRows = terminal.kittyMaxPlacementCellsLimit
        } else {
            let maxDisplay = CGFloat(limits.maximumDisplayDimension)
            if width > maxDisplay || height > maxDisplay {
                if preserveAspectRatio {
                    let factor = min(maxDisplay / width, maxDisplay / height)
                    width *= factor
                    height *= factor
                } else {
                    width = min(width, maxDisplay)
                    height = min(height, maxDisplay)
                }
            }
            guard width.isFinite, height.isFinite, width > 0, height > 0 else {
                return
            }
            maxRows = limits.maximumDisplayRows
        }

        let rowsDouble = ceil (height / cellDimension.height)
        let colsDouble = ceil (width / cellDimension.width)
        guard rowsDouble.isFinite, colsDouble.isFinite,
              rowsDouble >= 1, colsDouble >= 1,
              rowsDouble <= Double(maxRows) else {
            rejectKittyIfNeeded()
            return
        }
        if placementContext != nil, colsDouble > Double(terminal.kittyMaxPlacementCellsLimit) {
            rejectKittyIfNeeded()
            return
        }
        let rows = Int (rowsDouble)
        let cols = Int (colsDouble)

        let stripeSize = CGSize (width: width, height: cellDimension.height)
        let stripePixelWidth = max(1, Int(stripeSize.width.rounded(.up)))
        let stripePixelHeight = max(1, Int(cellDimension.height.rounded(.up)))

        if placementContext != nil {
            #if os(macOS)
            let backingScale = max(displayScale, NSScreen.main?.backingScaleFactor ?? 1.0)
            #else
            let backingScale = max(displayScale, traitCollection.displayScale > 0 ? traitCollection.displayScale : 1.0)
            #endif
            let backingWidthDouble = (stripeSize.width * backingScale).rounded(.up)
            let backingHeightDouble = (cellDimension.height * backingScale).rounded(.up)
            guard backingWidthDouble.isFinite, backingHeightDouble.isFinite,
                  backingWidthDouble >= 1, backingHeightDouble >= 1,
                  backingWidthDouble <= Double(Int64.max),
                  backingHeightDouble <= Double(Int64.max) else {
                rejectKittyIfNeeded()
                return
            }
            let backingStripeWidth = Int64(backingWidthDouble)
            let backingStripeHeight = Int64(backingHeightDouble)
            let stripeArea = backingStripeWidth.multipliedReportingOverflow(by: backingStripeHeight)
            let totalStripePixels = stripeArea.overflow
                ? (partialValue: Int64.max, overflow: true)
                : stripeArea.partialValue.multipliedReportingOverflow(by: Int64(rows))
            let maxStripePixels = terminal.kittyMaxPlacementStripePixelsLimit
            guard maxStripePixels > 0,
                  !totalStripePixels.overflow,
                  totalStripePixels.partialValue <= maxStripePixels else {
                rejectKittyIfNeeded()
                return
            }
        }

        if needsScale {
            img = scale (image: img, size: CGSize (width: width, height: height))
            guard img.size.width.isFinite, img.size.height.isFinite,
                  img.size.width > 0, img.size.height > 0 else {
                rejectKittyIfNeeded()
                return
            }
        }

        let heightRatio = img.size.height / height
        guard heightRatio.isFinite, heightRatio > 0 else {
            rejectKittyIfNeeded()
            return
        }

        if placementContext != nil {
            terminal.kittyPlacementContext?.actualPlacementGrid = (cols: cols, rows: rows)
        }

        let placementRow = buffer.y + buffer.yBase
        let placementCol = buffer.x
        if let context = placementContext,
           let imageId = context.imageId,
           let placementId = context.placementId {
            terminal.registerKittyPlacement(imageId: imageId,
                                            placementId: placementId,
                                            parentImageId: context.parentImageId,
                                            parentPlacementId: context.parentPlacementId,
                                            parentOffsetH: context.parentOffsetH,
                                            parentOffsetV: context.parentOffsetV,
                                            pixelOffsetX: context.pixelOffsetX,
                                            pixelOffsetY: context.pixelOffsetY,
                                            col: placementCol,
                                            row: placementRow,
                                            cols: cols,
                                            rows: rows,
                                            zIndex: context.zIndex,
                                            isVirtual: false)
        }
        
        var didScroll = false
        #if os(iOS) || os(visionOS)
        var srcY: CGFloat = 0
        #else
        var srcY: CGFloat = img.size.height
        #endif
        
        for _ in 0..<rows {
            autoreleasepool {
                #if os(macOS)
                srcY -= cellDimension.height * heightRatio
                #endif
                guard let stripe = drawImageInStripe (image: img, srcY: srcY, width: width, srcHeight: cellDimension.height * heightRatio, dstHeight: cellDimension.height, size: stripeSize) else {
                    return
                }
                #if os(iOS) || os(visionOS)
                srcY += cellDimension.height * heightRatio
                #endif
                
                let attachedImage = AppleImage (image: stripe, width: stripePixelWidth, height: stripePixelHeight, onCol: terminal.buffer.x)
                if let context = placementContext {
                    attachedImage.kittyIsKitty = true
                    attachedImage.kittyImageId = context.imageId
                    attachedImage.kittyImageNumber = context.imageNumber
                    attachedImage.kittyPlacementId = context.placementId
                    attachedImage.kittyZIndex = context.zIndex
                    attachedImage.kittyCol = placementCol
                    attachedImage.kittyRow = placementRow
                    attachedImage.kittyCols = cols
                    attachedImage.kittyRows = rows
                    attachedImage.kittyPixelOffsetX = context.pixelOffsetX
                    attachedImage.kittyPixelOffsetY = context.pixelOffsetY
                }
                
                buffer.attachImage(attachedImage, toLineAt: buffer.y+buffer.yBase)

                terminal.updateRange (buffer.y)

                // The buffer.x position would have changed depending on the lineFeedMode (LNM)
                // for image rendering, we want the x to remain the same
                let savedX = buffer.x
                let previousYBase = buffer.yBase
                let previousLinesTop = buffer.linesTop
                terminal.cmdLineFeed()
                if buffer.yBase != previousYBase || buffer.linesTop != previousLinesTop {
                    didScroll = true
                }
                buffer.x = savedX
            }
        }
        if didScroll {
            terminal.updateFullScreen()
        }
        if let context = placementContext,
           context.cursorPolicy == 0,
           !context.isRelative {
            let moveCols = max(1, cols)
            let moveRows = max(1, rows)
            let colAdd = placementCol.addingReportingOverflow(moveCols)
            let rowAdd = placementRow.addingReportingOverflow(moveRows)
            let targetCol = colAdd.overflow ? Int.max : colAdd.partialValue
            let targetRow = rowAdd.overflow ? Int.max : rowAdd.partialValue
            let ySub = targetRow.subtractingReportingOverflow(buffer.yBase)
            buffer.x = targetCol
            buffer.y = ySub.overflow ? Int.max : ySub.partialValue
            terminal.restrictCursor()
        }
    }
    
    /// Set to true if the selection is active, false otherwise
    public var selectionActive: Bool {
        get {
            selection.active
        }
    }
    
    
    /// Returns the contents of the selection, if active, or nil otherwise
    public func getSelection () -> String?
    {
        if selection.active {
            return selection.getSelectedText()
        }
        return nil
    }
    
    /// Selects the entire buffer
    public func selectAll () {
        selection.selectAll()
    }
    
    /// Clears the selection
    public func selectNone () {
        selection.selectNone()
    }

}

#if canImport(UIKit) && DEBUG
#Preview {
    SwiftUITerminalView { t in
        t.nativeBackgroundColor = UIColor.black
        t.selectedTextBackgroundColor = UIColor.red
        t.caretColor = UIColor.blue
        t.feed(text: "م اَلْفِرَاق\n\rbbفِaa\n\r123456\n\r🖐🏾 or 👩‍👩‍👦‍👦")
    }
}
#endif

#endif
