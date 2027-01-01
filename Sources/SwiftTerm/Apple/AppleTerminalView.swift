//
//  AppleTerminalView.swift
//
// Shared code for UIKit and Appkit for the terminal view
//
//  Created by Miguel de Icaza on 4/21/20.
//
#if !SWIFTTERM_EMBEDDED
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
#if canImport(os)
import os.log
#endif
import SwiftUI

let SwiftTermUnderlineStyleKey = NSAttributedString.Key("SwiftTermUnderlineStyle")
/// Marks a run whose terminal cells specify a non-default background.
let SwiftTermExplicitBackgroundKey = NSAttributedString.Key("SwiftTermExplicitBackground")
/// Carries a ``TerminalGlyphPlacementPolicy`` on runs whose font is a host
/// glyph fallback, so both draw paths can apply the placement to each glyph.
let SwiftTermGlyphPolicyKey = NSAttributedString.Key("SwiftTermGlyphPolicy")

private func cellPixelDimension(_ points: CGFloat, scale: CGFloat) -> Int {
    let value = (points * scale).rounded()
    guard value.isFinite else { return Int.max }
    guard value < CGFloat(Int.max) else { return Int.max }
    return max(1, Int(value))
}

func terminalPixelCount(cells: Int, cellPoints: CGFloat, scale: CGFloat) -> Int {
    let cellPixels = cellPixelDimension(cellPoints, scale: scale)
    let result = cells.multipliedReportingOverflow(by: cellPixels)
    return result.overflow ? Int.max : max(1, result.partialValue)
}

func terminalDevicePixelIndex(pointOffset: CGFloat, scale: CGFloat, pixelCount: Int) -> Int {
    guard pointOffset.isFinite, scale.isFinite, pixelCount > 1 else { return 0 }
    let value = (pointOffset * scale).rounded(.down)
    guard value > 0 else { return 0 }
    guard value < CGFloat(pixelCount) else { return pixelCount - 1 }
    return Int(value)
}

func terminalCellIndex(
    offset: CGFloat,
    cellSize: CGFloat,
    minIndex: Int = 0,
    maxIndex: Int
) -> Int {
    let upper = max(minIndex, maxIndex)
    let fallback = min(max(0, minIndex), upper)
    guard !offset.isNaN, cellSize.isFinite, cellSize > 0 else {
        return fallback
    }
    if offset.isInfinite {
        return offset > 0 ? upper : minIndex
    }
    let raw = offset / cellSize
    guard raw.isFinite else {
        return offset >= 0 ? upper : minIndex
    }
    if raw <= CGFloat(minIndex) {
        return minIndex
    }
    // CGFloat(Int.max) rounds up to 2^63, which traps when converted to Int.
    let maxSafeFloat = CGFloat(Int.max).nextDown
    if raw >= min(CGFloat(upper), maxSafeFloat) {
        return upper
    }
    return min(max(minIndex, Int(raw)), upper)
}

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
public enum LinkHighlightMode: Sendable {
    /// Underline only when hovering the matched link.
    case hover
    /// Underline only when hovering and the modifier key is pressed.
    case hoverWithModifier
    /// Always underline explicit links, and also the URLs detected in the
    /// text when `underlineDetectedLinks` is true.
    case always
    /// Underline explicit links only while the modifier is pressed, and also
    /// the URLs detected in the text when `underlineDetectedLinks` is true.
    case alwaysWithModifier
}

/// A platform font that can cross to the render owner.
///
/// This is the only unchecked field in the frame capture. Apple documents
/// `UIFont` as immutable and safe for use from multiple threads. `NSFont` is
/// also immutable, and Cocoa permits immutable objects to move between
/// threads. Copying here prevents a mutable subclass from entering the
/// wrapper. The wrapper exposes no mutation API.
struct ImmutableFontReference: @unchecked Sendable {
    private let storage: TTFont

    @MainActor
    init (_ font: TTFont) {
        storage = font.copy() as! TTFont
    }

    var value: TTFont { storage }
}

/// Immutable `CTFont` array captured once on the main actor so per-run
/// primary-font checks do not allocate.
struct ImmutableCTFontList: @unchecked Sendable {
    let values: [CTFont]

    @MainActor
    init (_ fonts: [CTFont]) {
        values = fonts.map { ImmutableFontReference($0 as TTFont).value as CTFont }
    }
}

/// The four immutable fonts used by one frame.
struct FrameFontSet: Sendable {
    private let normalReference: ImmutableFontReference
    private let boldReference: ImmutableFontReference
    private let italicReference: ImmutableFontReference
    private let boldItalicReference: ImmutableFontReference
    private let unCascadedPrimaryFaces: ImmutableCTFontList
    let cascadeSignature: UInt64

    @MainActor
    init (_ fonts: TerminalView.FontSet) {
        normalReference = ImmutableFontReference(fonts.normal)
        boldReference = ImmutableFontReference(fonts.bold)
        italicReference = ImmutableFontReference(fonts.italic)
        boldItalicReference = ImmutableFontReference(fonts.boldItalic)
        unCascadedPrimaryFaces = ImmutableCTFontList(fonts.unCascadedPrimaryFaces)
        cascadeSignature = fonts.cascadeSignature
    }

    var normal: TTFont { normalReference.value }
    var bold: TTFont { boldReference.value }
    var italic: TTFont { italicReference.value }
    var boldItalic: TTFont { boldItalicReference.value }

    /// True when `font` is one of the frame's primary fonts (including an
    /// un-cascaded primary face resolved from a styled face's cascade); false
    /// for a font CoreText substituted from a fallback cascade.
    func contains (_ font: CTFont) -> Bool {
        FontCascade.isPrimaryFace(
            font,
            normal: normal as CTFont,
            bold: bold as CTFont,
            italic: italic as CTFont,
            boldItalic: boldItalic as CTFont,
            unCascadedPrimaryFaces: unCascadedPrimaryFaces.values)
    }

    func underlinePosition () -> CGFloat {
#if os(macOS)
        normal.underlinePosition
#else
        -1.2
#endif
    }
    func underlineThickness () -> CGFloat {
#if os(macOS)
        normal.underlineThickness
#else
        0.63
#endif
    }
}

/// An sRGB color captured on the main actor and rebuilt by the render owner.
struct FrameColor: Sendable, Hashable {
    let red: CGFloat
    let green: CGFloat
    let blue: CGFloat
    let alpha: CGFloat

    @MainActor
    init (_ color: TTColor, view: TerminalView) {
#if os(macOS)
        self.init(color, appearance: view.effectiveAppearance)
#else
        self.init(color, traitCollection: view.traitCollection)
#endif
    }

#if !os(macOS)
    /// Resolves `color` for `traitCollection`. Views without a `TerminalView`
    /// use this.
    @MainActor
    init (_ color: TTColor, traitCollection: UITraitCollection) {
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 1
        let resolved = color.resolvedColor(with: traitCollection)
        let captured = resolved.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        if !captured {
            // Pattern colors and colors in unsupported spaces use a stable
            // terminal-color fallback. Do this conversion on the main actor.
            let fallback = resolved.getTerminalColor()
            red = CGFloat(fallback.red) / 65535
            green = CGFloat(fallback.green) / 65535
            blue = CGFloat(fallback.blue) / 65535
            alpha = resolved.cgColor.alpha
        }
        self.red = min(max(red, 0), 1)
        self.green = min(max(green, 0), 1)
        self.blue = min(max(blue, 0), 1)
        self.alpha = min(max(alpha, 0), 1)
    }
#endif

#if os(macOS)
    /// Resolves `color` in `appearance`. Views without a `TerminalView` use this.
    @MainActor
    init (_ color: TTColor, appearance: NSAppearance) {
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 1
        var converted: TTColor?
        appearance.performAsCurrentDrawingAppearance {
            converted = color.usingColorSpace(.sRGB)
        }
        if let converted {
            converted.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        } else {
            // Pattern colors and colors in unsupported spaces use a stable
            // terminal-color fallback. Do this conversion on the main actor.
            let fallback = color.getTerminalColor()
            red = CGFloat(fallback.red) / 65535
            green = CGFloat(fallback.green) / 65535
            blue = CGFloat(fallback.blue) / 65535
            alpha = 1
        }
        self.red = min(max(red, 0), 1)
        self.green = min(max(green, 0), 1)
        self.blue = min(max(blue, 0), 1)
        self.alpha = min(max(alpha, 0), 1)
    }
#endif

    var nativeColor: TTColor {
#if os(macOS)
        TTColor.make(red: red, green: green, blue: blue, alpha: alpha)
#else
        TTColor(red: red, green: green, blue: blue, alpha: alpha)
#endif
    }
}

/// The colors whose platform resolution can change with the view appearance.
struct FrameAppearance: Sendable, Equatable {
    let effectiveForegroundColor: FrameColor
    let effectiveBackgroundColor: FrameColor
    let selectedTextBackgroundColor: FrameColor
    let selectedTextForegroundColor: FrameColor
    let caretColor: FrameColor
    let caretTextColor: FrameColor
    /// The host's link color, or `nil` when links keep their own colors.
    let linkColor: FrameColor?
    /// Overrides only the underline of highlighted links.
    let linkUnderlineColor: FrameColor?
    /// The background of the cells that "highlight all matches" paints, or
    /// `nil` for a view that has no search.
    var searchMatchBackgroundColor: FrameColor? = nil
    /// The text color of those cells; `nil` keeps the cell's own color.
    var searchMatchForegroundColor: FrameColor? = nil
}

/// Caches main-actor font copies and dynamic-color resolution for frame input.
///
/// The cache compares the native inputs on each capture. It rebuilds colors
/// when the platform appearance or trait collection changes, so callers do not
/// need a separate invalidation hook for each color setter.
@MainActor
final class FrameCaptureCache {
    private var sourceFonts: [TTFont] = []
    private var cachedFonts: FrameFontSet?
    private var sourceColors: [TTColor] = []
    private var sourceLinkColor: TTColor?
    private var sourceLinkUnderlineColor: TTColor?
    private var sourceSearchMatchBackgroundColor: TTColor?
    private var sourceSearchMatchForegroundColor: TTColor?
    private var appearanceSignature = 0
    private var cachedAppearance: FrameAppearance?

#if DEBUG
    private(set) var fontRebuildCount = 0
    private(set) var appearanceRebuildCount = 0
#endif

    func fonts (for view: TerminalView) -> FrameFontSet {
        let current = [view.fontSet.normal, view.fontSet.bold,
                       view.fontSet.italic, view.fontSet.boldItalic]
        if let cachedFonts,
           cachedFonts.cascadeSignature == view.fontSet.cascadeSignature,
           sourceFonts.count == current.count,
           zip(sourceFonts, current).allSatisfy({ $0.0.isEqual($0.1) }) {
            return cachedFonts
        }

        let result = FrameFontSet(view.fontSet)
        sourceFonts = current
        cachedFonts = result
#if DEBUG
        fontRebuildCount += 1
#endif
        return result
    }

    func appearance (for view: TerminalView) -> FrameAppearance {
        let current = [
            view.effectiveNativeForegroundColor,
            view.effectiveNativeBackgroundColor,
            view.selectedTextBackgroundColor,
            view.selectedTextForegroundColor,
            view.effectiveCaretColor,
            view.effectiveCaretTextColor
        ]
        let linkColor = view.linkColor
        let linkUnderlineColor = view.linkUnderlineColor
        let searchMatchBackgroundColor = view.searchMatchBackgroundColor
        let searchMatchForegroundColor = view.searchMatchForegroundColor
#if os(macOS)
        let signature = view.effectiveAppearance.name.rawValue.hashValue
#else
        let signature = view.traitCollection.hash
#endif
        if let cachedAppearance,
           appearanceSignature == signature,
           sourceColors.count == current.count,
           zip(sourceColors, current).allSatisfy({ $0.0.isEqual($0.1) }),
           sourceLinkColor?.isEqual(linkColor) ?? (linkColor == nil),
           sourceLinkUnderlineColor?.isEqual(linkUnderlineColor) ?? (linkUnderlineColor == nil),
           sourceSearchMatchBackgroundColor?.isEqual(searchMatchBackgroundColor) ?? false,
           sourceSearchMatchForegroundColor?.isEqual(searchMatchForegroundColor)
               ?? (searchMatchForegroundColor == nil) {
            return cachedAppearance
        }

        let result = FrameAppearance(
            effectiveForegroundColor: FrameColor(current[0], view: view),
            effectiveBackgroundColor: FrameColor(current[1], view: view),
            selectedTextBackgroundColor: FrameColor(current[2], view: view),
            selectedTextForegroundColor: FrameColor(current[3], view: view),
            caretColor: FrameColor(current[4], view: view),
            caretTextColor: FrameColor(current[5], view: view),
            linkColor: linkColor.map { FrameColor($0, view: view) },
            linkUnderlineColor: linkUnderlineColor.map { FrameColor($0, view: view) },
            searchMatchBackgroundColor: FrameColor(searchMatchBackgroundColor, view: view),
            searchMatchForegroundColor: searchMatchForegroundColor.map { FrameColor($0, view: view) })
        sourceSearchMatchBackgroundColor = searchMatchBackgroundColor
        sourceSearchMatchForegroundColor = searchMatchForegroundColor
        sourceColors = current
        sourceLinkColor = linkColor
        sourceLinkUnderlineColor = linkUnderlineColor
        appearanceSignature = signature
        cachedAppearance = result
#if DEBUG
        appearanceRebuildCount += 1
#endif
        return result
    }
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

    /// Terminal-cell ordinals covered by a UTF-16 source range. Unlike glyph
    /// counts, this includes every cell a ligature consumed.
    func cellOrdinals(in range: CFRange) -> Range<Int> {
        guard range.length > 0 else { return 0..<0 }
        let first = cellOrdinal(forUTF16: range.location)
        let last = cellOrdinal(forUTF16: range.location + range.length - 1)
        // cellOrdinal clamps out-of-range indices; keep the Range valid.
        return first..<(max(first, last) + 1)
    }
}

/// Attribute key and value pinning CoreText to left-to-right layout. Shared
/// constants, so adding them to a batch dictionary allocates nothing.
let ltrWritingDirectionKey = NSAttributedString.Key(kCTWritingDirectionAttributeName as String)
let ltrWritingDirectionValue: [NSNumber] = [NSNumber(value: 2)]
/// A left-to-right paragraph. Without it CoreText picks the paragraph
/// direction from the first strong character, or from the process's default
/// direction when there is none, and in a right-to-left paragraph it moves
/// trailing whitespace to the left edge, ahead of the overridden text.
/// Never mutated after creation, so sharing it across threads is safe.
nonisolated(unsafe) let ltrParagraphStyle: NSParagraphStyle = {
    let style = NSMutableParagraphStyle()
    style.baseWritingDirection = .leftToRight
    return style
}()

/// Checked-Sendable names for the CoreText attributes used by the draw pass.
fileprivate struct CoreTextRunAttributeNames: Sendable {
    let font = NSAttributedString.Key.font.rawValue
    let foreground = NSAttributedString.Key.foregroundColor.rawValue
    let background = NSAttributedString.Key.backgroundColor.rawValue
    let selectionBackground = NSAttributedString.Key.selectionBackgroundColor.rawValue
    let explicitBackground = SwiftTermExplicitBackgroundKey.rawValue
    let underlineStyle = NSAttributedString.Key.underlineStyle.rawValue
    let strikethroughStyle = NSAttributedString.Key.strikethroughStyle.rawValue
    let glyphPolicy = SwiftTermGlyphPolicyKey.rawValue
}

fileprivate let coreTextRunAttributeNames = CoreTextRunAttributeNames()

/// Owner-local bridged keys for unbridged CoreText run dictionaries.
///
/// Each Core Graphics renderer creates these immutable keys once. They do not
/// cross a concurrency boundary, and keyed lookups do not bridge per run.
fileprivate struct CoreTextRunAttributeKeys {
    let font: NSString
    let foreground: NSString
    let background: NSString
    let selectionBackground: NSString
    let explicitBackground: NSString
    let underlineStyle: NSString
    let strikethroughStyle: NSString
    let glyphPolicy: NSString

    init(names: CoreTextRunAttributeNames) {
        font = names.font as NSString
        foreground = names.foreground as NSString
        background = names.background as NSString
        selectionBackground = names.selectionBackground as NSString
        explicitBackground = names.explicitBackground as NSString
        underlineStyle = names.underlineStyle as NSString
        strikethroughStyle = names.strikethroughStyle as NSString
        glyphPolicy = names.glyphPolicy as NSString
    }
}

/// Values the draw passes need from a CTRun, extracted once per run so both
/// passes share them and the full attribute dictionary is never bridged on
/// undecorated runs.
struct PreparedRun {
    let run: CTRun
    let font: TTFont?
    let foregroundColor: TTColor?
    let backgroundColor: TTColor?
    let hasExplicitBackground: Bool
    let glyphPolicy: TerminalGlyphPlacementPolicy?
    /// True when the run carries underline or strikethrough attributes.
    let hasDecorations: Bool
    /// Terminal cells the run's source text came from; spans its background
    /// and decorations.
    let sourceCells: Range<Int>
    let attributes: NSDictionary
}

/// Per-view caches for the main-thread Core Graphics renderer.
///
/// A process-global cache lets two terminal views mutate the same dictionaries
/// at the same time. Keeping the cache with its view gives it the same lifetime
/// and executor as the Core Graphics draw path.
final class CoreGraphicsRenderCache {
    fileprivate let runAttributeKeys = CoreTextRunAttributeKeys(
        names: coreTextRunAttributeNames)
    private var cgColors: [TTColor: CGColor] = [:]
    private struct CTLineCacheKey: Hashable {
        let text: NSAttributedString
        let fallbackTag: UInt64
    }
    private var ctLines: [CTLineCacheKey: CTLine] = [:]

    @inline(__always)
    func cgColor(for color: TTColor) -> CGColor {
        if let cg = cgColors[color] {
            return cg
        }
        if cgColors.count >= 1024 {
            cgColors.removeAll(keepingCapacity: true)
        }
        let cg = color.cgColor
        cgColors[color] = cg
        return cg
    }

    func clearColors() {
        cgColors.removeAll(keepingCapacity: true)
    }

    func clearLines() {
        ctLines.removeAll(keepingCapacity: true)
    }

    /// Only short segments are cached. They are isolated BiDi cells whose
    /// layout cost is much greater than the key-copy cost. Host fallback runs
    /// also include the font object identity because platform font equality
    /// can treat two replacement fonts with the same name and size as equal.
    func line(for text: NSAttributedString) -> CTLine {
        let maxLength = 8
        guard text.length <= maxLength else {
            return CTLineCreateWithAttributedString(text)
        }
        var fallbackTag: UInt64 = 0
        if text.length > 0,
           text.attribute(SwiftTermGlyphPolicyKey, at: 0, effectiveRange: nil) != nil,
           let font = text.attribute(.font, at: 0, effectiveRange: nil) as? TTFont {
            fallbackTag = UInt64(bitPattern: Int64(ObjectIdentifier(font).hashValue))
        }
        let key = CTLineCacheKey(text: text, fallbackTag: fallbackTag)
        if let line = ctLines[key] {
            return line
        }
        if ctLines.count >= 2048 {
            ctLines.removeAll(keepingCapacity: true)
        }
        let line = CTLineCreateWithAttributedString(text)
        // The builder supplies NSMutableAttributedString. Store an immutable
        // key so later builder changes cannot invalidate the dictionary.
        ctLines[CTLineCacheKey(text: text.copy() as! NSAttributedString,
                               fallbackTag: fallbackTag)] = line
        return line
    }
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

struct SnapshotSelectionResolver {
    let style: SnapshotStyle
    let cols: Int

    func columns (forRow row: Int) -> Range<Int>? {
        guard style.selectionActive else { return nil }
        return SelectionService.selectedColumns(
            row: row, cols: cols, start: style.selectionStart, end: style.selectionEnd,
            block: style.selectionIsBlock, exclusiveEnd: style.selectionExclusiveEnd)
    }
}

/// The view state one frame reads, captured as a value on the main thread.
///
/// Preparing a frame — refreshing the snapshot under the terminal lock and
/// building the render context — has to be callable from a render thread
/// (io-gaps.md G1). Reaching into the view from there is a data race: fonts,
/// colors, selection and bounds all change on main. So main captures them once
/// per frame into this struct, and the preparation reads only the struct.
///
/// Adding a field here is fine. Reading live view state from the preparation
/// path instead is not: that is the invariant this type exists to hold.
struct FrameViewState: Sendable {
    // What TerminalSnapshot.refresh reads.
    let linkHighlightRange: [Terminal.LinkMatch.RowRange]?
    let linkHighlightMode: LinkHighlightMode
    let underlineDetectedLinks: Bool
    let commandActive: Bool
    let textBlinkVisible: Bool
    let notifyUpdateChanges: Bool
    /// The view's "highlight all matches" option. The render owner reads the
    /// option only from here.
    let highlightsAllSearchMatches: Bool

    // What SnapshotRenderContext reads, plus the geometry the frame tick uses
    // to compute its dirty region.
    let fonts: FrameFontSet
    let cellDimension: TerminalView.CellDimension
    let viewBounds: CGRect
    let viewFrameHeight: CGFloat
    let renderingScale: CGFloat
    let backingScale: CGFloat
    let cellPixelWidth: Int
    let cellPixelHeight: Int
    let imageScale: CGFloat
    let metalBufferingMode: MetalBufferingMode
    let metalTextBlending: MetalTextBlending
    let fontSmoothing: Bool
    let antiAliasCustomBlockGlyphs: Bool
    let cursorHasFocus: Bool
    let appearance: FrameAppearance
    let customBlockGlyphs: Bool
    let useBrightColors: Bool
    let collapseBrightColorsToBase: Bool
    let minimumContrastRatio: CGFloat
    let translucentCellBackgrounds: Bool
    let bidiHostPolicy: BidiHostPolicy
    let glyphFallbackProvider: (any TerminalGlyphFallbackProvider)?

    var effectiveForegroundColor: FrameColor { appearance.effectiveForegroundColor }
    var effectiveBackgroundColor: FrameColor { appearance.effectiveBackgroundColor }
    var selectedTextBackgroundColor: FrameColor { appearance.selectedTextBackgroundColor }
    var selectedTextForegroundColor: FrameColor { appearance.selectedTextForegroundColor }
    var caretColor: FrameColor { appearance.caretColor }
    var caretTextColor: FrameColor { appearance.caretTextColor }
    var linkColor: FrameColor? { appearance.linkColor }
    var linkUnderlineColor: FrameColor? { appearance.linkUnderlineColor }

    @MainActor
    init (view: TerminalView) {
        linkHighlightRange = view.linkHighlightRange
        linkHighlightMode = view.linkHighlightMode
        underlineDetectedLinks = view.underlineDetectedLinks
        commandActive = view.commandActive
        textBlinkVisible = view.textBlinkVisible
        notifyUpdateChanges = view.notifyUpdateChanges
        highlightsAllSearchMatches = view.highlightsAllSearchMatches

        fonts = view.frameCaptureCache.fonts(for: view)
        cellDimension = view.cellDimension
        viewBounds = view.bounds
        viewFrameHeight = view.frame.height
#if os(macOS)
        renderingScale = view.metalRenderingScaleFactor()
        fontSmoothing = view.fontSmoothing
        cursorHasFocus = !view.caretViewTracksFocus || view.hasFocus
#else
        renderingScale = view.backingScaleFactor()
        fontSmoothing = true
        cursorHasFocus = !view.caretViewTracksFocus || view.isFirstResponder
#endif
        let backingScale = view.backingScaleFactor()
        self.backingScale = backingScale
        cellPixelWidth = cellPixelDimension(cellDimension.width, scale: backingScale)
        cellPixelHeight = cellPixelDimension(cellDimension.height, scale: backingScale)
        imageScale = view.getImageScale()
        metalBufferingMode = view.metalBufferingMode
        metalTextBlending = view.metalTextBlending
        antiAliasCustomBlockGlyphs = view.antiAliasCustomBlockGlyphs
        appearance = view.frameCaptureCache.appearance(for: view)
        customBlockGlyphs = view.customBlockGlyphs
        useBrightColors = view.useBrightColors
        collapseBrightColorsToBase = view.collapseBrightColorsToBase
        minimumContrastRatio = view.minimumContrastRatio
#if os(macOS)
        translucentCellBackgrounds = view.translucentCellBackgrounds
#else
        translucentCellBackgrounds = false
#endif
        bidiHostPolicy = view.bidiHostPolicy
        glyphFallbackProvider = view.glyphFallbackProvider
    }
}

struct FrameChangedRange: Sendable, Equatable {
    let start: Int
    let end: Int
}

struct FrameTerminalSize: Sendable, Equatable {
    let cols: Int
    let rows: Int
}

/// The complete render-to-main message for one frame.
///
/// It contains only checked-Sendable values. Cursor render data stays with
/// `PreparedFrame` in the render owner.
struct MainFrameEffects: Sendable {
    var rangeChanged: FrameChangedRange?
    var notifyAccessibility: Bool
    var scrollPosition: Double
    var blinkRows: [Int] = []
    var resizedTo: FrameTerminalSize? = nil
    /// Not nil when the "highlight all matches" search was too slow: ask
    /// for a frame after this time, in seconds, to search again.
    var searchRetryDelay: TimeInterval? = nil
#if os(macOS)
    var scroller: TerminalView.ScrollerState? = nil
    /// The selection the frame shows, so VoiceOver hears of a change to it
    /// rather than of every frame.
    var selection: SnapshotSelectionState = .empty
#endif
}

/// Platform colors materialized inside the render owner.
struct SnapshotNativeColors {
    let effectiveForegroundColor: TTColor
    let effectiveBackgroundColor: TTColor
    let selectedTextBackgroundColor: TTColor
    let selectedTextForegroundColor: TTColor
    let caretColor: TTColor
    let caretTextColor: TTColor
    let linkColor: TTColor?
    let linkUnderlineColor: TTColor?
    let ansiColors: [TTColor]
    var searchMatchBackgroundColor: TTColor? = nil
    var searchMatchForegroundColor: TTColor? = nil
}

/// The highlight that covers a cell. The selection, which holds the current
/// search match, has priority.
enum CellHighlight {
    case none
    case selection
    case searchMatch
}

struct SnapshotRenderContext {
    let fonts: FrameFontSet
    let cellDimension: TerminalView.CellDimension
    let viewBounds: CGRect
    let renderingScale: CGFloat
    let backingScale: CGFloat
    let imageScale: CGFloat
    let metalBufferingMode: MetalBufferingMode
    let metalTextBlending: MetalTextBlending
    let fontSmoothing: Bool
    let antiAliasCustomBlockGlyphs: Bool
    let cursorHasFocus: Bool
    let effectiveForegroundColor: TTColor
    let effectiveBackgroundColor: TTColor
    let selectedTextBackgroundColor: TTColor
    let selectedTextForegroundColor: TTColor
    let caretColor: TTColor
    let caretTextColor: TTColor
    /// Replaces the foreground and underline color of highlighted link cells;
    /// `nil` keeps the cell's own colors.
    let linkColor: TTColor?
    let linkUnderlineColor: TTColor?
    let ansiColors: [TTColor]
    let selection: SnapshotSelectionResolver
    let textBlinkVisible: Bool
    let linkHighlightRange: [Terminal.LinkMatch.RowRange]?
    let linkHighlightMode: LinkHighlightMode
    let commandActive: Bool
    let customBlockGlyphs: Bool
    let enableOsc8Hyperlinks: Bool
    let useBrightColors: Bool
    let collapseBrightColorsToBase: Bool
    let minimumContrastRatio: CGFloat
    /// The alpha explicit cell backgrounds are drawn with, or nil when they
    /// stay opaque. Set when `translucentCellBackgrounds` is on and the
    /// default background is translucent; it is the default background's own
    /// alpha, so colored rows read as part of the same surface.
    ///
    /// While it is set, both renderers paint background fills by *replacing*
    /// the default background beneath them instead of compositing over it,
    /// so an explicit cell ends at exactly this alpha (a source-over fill at
    /// 0.4 over a 0.4 underlay would end at 0.64).
    let translucentCellBackgroundAlpha: CGFloat?
    /// The selection highlight as it is painted. While
    /// `translucentCellBackgroundAlpha` is set, background fills replace the
    /// default background, so the selection color arrives already composited
    /// over it; the pixels match the highlight drawn over the default background.
    let selectionFillColor: TTColor
    /// The columns of the search matches, by screen row; see
    /// `TerminalSnapshot.searchMatchRows`.
    let searchMatchRows: [[Range<Int>]]
    let searchMatchFirstRow: Int
    /// The search match highlight as it is painted, composited in the same
    /// way as `selectionFillColor`. `nil` paints no match.
    let searchMatchFillColor: TTColor?
    /// The text color of a search match; `nil` keeps the cell's own color.
    let searchMatchForegroundColor: TTColor?
    /// The columns of the detected URLs, by screen row from
    /// `searchMatchFirstRow`; see `TerminalSnapshot.detectedLinkRows`.
    let detectedLinkRows: [[Range<Int>]]
    let bidiHostPolicy: BidiHostPolicy
    let glyphFallbackProvider: (any TerminalGlyphFallbackProvider)?
    let cols: Int
    let rows: Int

    /// Identifies the values used to build attributed-string dictionaries.
    /// Equal visual inputs produce the same identity across frames, so the
    /// renderer cache stays warm until a font, palette, or default color
    /// changes.
    let identity: UInt64

    init (viewState: FrameViewState, snapshot: TerminalSnapshot) {
        self.init(viewState: viewState, style: snapshot.style,
                  nativeColors: snapshot.nativeColors(for: viewState.appearance),
                  cols: snapshot.cols, rows: snapshot.rowCount,
                  searchMatchRows: snapshot.searchMatchRows,
                  searchMatchFirstRow: snapshot.firstRow,
                  detectedLinkRows: snapshot.detectedLinkRows)
    }

    init (viewState: FrameViewState, style: SnapshotStyle, ansiColors: [Color],
          cols: Int, rows: Int) {
        let appearance = viewState.appearance
        self.init(
            viewState: viewState,
            style: style,
            nativeColors: SnapshotNativeColors(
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
                searchMatchForegroundColor: appearance.searchMatchForegroundColor?.nativeColor),
            cols: cols, rows: rows)
    }

    private init (viewState: FrameViewState, style: SnapshotStyle,
                  nativeColors: SnapshotNativeColors, cols: Int, rows: Int,
                  searchMatchRows: [[Range<Int>]] = [], searchMatchFirstRow: Int = 0,
                  detectedLinkRows: [[Range<Int>]] = []) {
        fonts = viewState.fonts
        cellDimension = viewState.cellDimension
        viewBounds = viewState.viewBounds
        renderingScale = viewState.renderingScale
        backingScale = viewState.backingScale
        fontSmoothing = viewState.fontSmoothing
        cursorHasFocus = viewState.cursorHasFocus
        imageScale = viewState.imageScale
        metalBufferingMode = viewState.metalBufferingMode
        metalTextBlending = viewState.metalTextBlending
        antiAliasCustomBlockGlyphs = viewState.antiAliasCustomBlockGlyphs
        effectiveForegroundColor = nativeColors.effectiveForegroundColor
        effectiveBackgroundColor = nativeColors.effectiveBackgroundColor
        selectedTextBackgroundColor = nativeColors.selectedTextBackgroundColor
        selectedTextForegroundColor = nativeColors.selectedTextForegroundColor
        caretColor = nativeColors.caretColor
        caretTextColor = nativeColors.caretTextColor
        linkColor = nativeColors.linkColor
        linkUnderlineColor = nativeColors.linkUnderlineColor
        ansiColors = nativeColors.ansiColors
        selection = SnapshotSelectionResolver(style: style, cols: cols)
        textBlinkVisible = style.textBlinkVisible
        linkHighlightRange = style.linkHighlightRange
        linkHighlightMode = style.linkHighlightMode
        commandActive = style.commandActive
        enableOsc8Hyperlinks = style.enableOsc8Hyperlinks
        customBlockGlyphs = viewState.customBlockGlyphs
        useBrightColors = viewState.useBrightColors
        collapseBrightColorsToBase = viewState.collapseBrightColorsToBase
        minimumContrastRatio = viewState.minimumContrastRatio
        let defaultBackgroundAlpha = effectiveBackgroundColor.cgColor.alpha
        if viewState.translucentCellBackgrounds && defaultBackgroundAlpha < 1 {
            translucentCellBackgroundAlpha = defaultBackgroundAlpha
            selectionFillColor = compositedColor(selectedTextBackgroundColor,
                                                 over: effectiveBackgroundColor)
            if let matchColor = nativeColors.searchMatchBackgroundColor {
                searchMatchFillColor = compositedColor(matchColor, over: effectiveBackgroundColor)
            } else {
                searchMatchFillColor = nil
            }
        } else {
            translucentCellBackgroundAlpha = nil
            selectionFillColor = selectedTextBackgroundColor
            searchMatchFillColor = nativeColors.searchMatchBackgroundColor
        }
        searchMatchForegroundColor = nativeColors.searchMatchForegroundColor
        self.searchMatchRows = searchMatchFillColor == nil ? [] : searchMatchRows
        self.searchMatchFirstRow = searchMatchFirstRow
        self.detectedLinkRows = detectedLinkRows
        bidiHostPolicy = viewState.bidiHostPolicy
        glyphFallbackProvider = viewState.glyphFallbackProvider
        self.cols = cols
        self.rows = rows

        var identityHasher = Hasher()
        identityHasher.combine(fonts.normal.hash)
        identityHasher.combine(fonts.bold.hash)
        identityHasher.combine(fonts.italic.hash)
        identityHasher.combine(fonts.boldItalic.hash)
        identityHasher.combine(fonts.cascadeSignature)
        identityHasher.combine(glyphFallbackProvider?.cacheIdentity ?? 0)
        identityHasher.combine(effectiveForegroundColor.hash)
        identityHasher.combine(effectiveBackgroundColor.hash)
        identityHasher.combine(selectedTextBackgroundColor.hash)
        identityHasher.combine(selectedTextForegroundColor.hash)
        identityHasher.combine(caretColor.hash)
        identityHasher.combine(caretTextColor.hash)
        identityHasher.combine(linkColor?.hash)
        identityHasher.combine(linkUnderlineColor?.hash)
        identityHasher.combine(searchMatchFillColor?.hash)
        identityHasher.combine(searchMatchForegroundColor?.hash)
        for color in self.ansiColors {
            identityHasher.combine(color.hash)
        }
        identityHasher.combine(useBrightColors)
        identityHasher.combine(collapseBrightColorsToBase)
        identityHasher.combine(minimumContrastRatio)
        identityHasher.combine(translucentCellBackgroundAlpha)
        identity = UInt64(bitPattern: Int64(identityHasher.finalize()))
    }

    /// The colors that a highlighted cell gets in place of its own.
    /// A nil `foreground` keeps the cell's text color.
    @inline(__always)
    func highlightColors (_ highlight: CellHighlight) -> (fill: TTColor, foreground: TTColor?)? {
        switch highlight {
        case .none:
            return nil
        case .selection:
            return (selectionFillColor, selectedTextForegroundColor)
        case .searchMatch:
            return searchMatchFillColor.map { ($0, searchMatchForegroundColor) }
        }
    }

    /// The search match columns of the buffer row `absoluteRow`, in ascending
    /// order. Empty for a row with no match.
    @inline(__always)
    func searchMatchColumns (forRow absoluteRow: Int) -> [Range<Int>] {
        let index = absoluteRow - searchMatchFirstRow
        guard index >= 0, index < searchMatchRows.count else { return [] }
        return searchMatchRows[index]
    }

    /// The detected URL columns of the buffer row `absoluteRow`, in ascending
    /// order; see `detectedLinkRows`.
    @inline(__always)
    func detectedLinkColumns (forRow absoluteRow: Int) -> [Range<Int>] {
        let index = absoluteRow - searchMatchFirstRow
        guard index >= 0, index < detectedLinkRows.count else { return [] }
        return detectedLinkRows[index]
    }

    /// ``CellGeometry/baselineOffset(normalFont:cellHeight:)`` for the fonts and
    /// cell geometry captured in this frame. Both renderers read it from here so
    /// a frame's text, caret, and scaled glyphs share one baseline.
    var baselineOffset: CGFloat {
        CellGeometry.baselineOffset(normalFont: fonts.normal,
                                    cellHeight: cellDimension.height)
    }

    func glyphSlotFit (font: CTFont, glyph: CGGlyph, columnWidth: Int) -> GlyphSlotFit {
        GlyphSlotFit.calculate(font: font, glyph: glyph, columnWidth: columnWidth,
                               cellDimension: cellDimension, normalFont: fonts.normal)
    }
}

/// Text geometry derived from a cell's size. Not isolated to the main actor:
/// the snapshot renderers do this arithmetic on their own threads, from the
/// fonts and cell dimensions captured for the frame.
enum CellGeometry {
    /// Snap after the full drawing transform: a caret's local origin and a
    /// double-height row can both carry a fractional device-pixel translation.
    static func pixelAlignedGlyphOrigin(_ point: CGPoint, in context: CGContext) -> CGPoint {
        let device = context.convertToDeviceSpace(point)
        return context.convertToUserSpace(CGPoint(x: device.x.rounded(), y: device.y.rounded()))
    }

    /// Distance from the bottom of a cell to the glyph baseline.
    ///
    /// ``TerminalView/lineSpacing`` makes the cell taller than the font's
    /// natural line (ascent + descent + leading) in `computeFontDimensions`,
    /// but the baseline used to stay pinned at `descent + leading` from the
    /// cell's bottom, so every bit of the added height piled up above the text
    /// and rows looked bottom-heavy at the larger values (1.4-1.6). This
    /// splits the extra evenly above and below the glyph instead — the
    /// half-leading model iTerm2 and WezTerm use — so text stays vertically
    /// centered in its cell.
    ///
    /// The classic `ceil(descent + leading)` term is kept intact and the
    /// glyph's share of the extra is added as a whole number of points on top,
    /// rather than rounding the sum: that keeps the baseline on the same pixel
    /// grid the old offset landed on, and it makes the default exact rather
    /// than approximate. A cell within two points of the font's natural height
    /// — which pixel-grid snapping alone can produce at `lineSpacing == 1` on
    /// a fractional backing scale — yields the classic offset unchanged, so
    /// nobody who leaves `lineSpacing` alone sees a single pixel move.
    ///
    /// Every renderer — CoreGraphics, Metal, the caret views — and the glyph
    /// slot fitter must derive baselines from this one function. The local
    /// copies of the formula it replaces are how those paths drifted out of
    /// sync in the first place.
    static func baselineOffset (normalFont: CTFont, cellHeight: CGFloat) -> CGFloat
    {
        let descent = CTFontGetDescent (normalFont)
        let leading = CTFontGetLeading (normalFont)
        let naturalHeight = ceil (CTFontGetAscent (normalFont) + descent + leading)
        let extra = max (0, cellHeight - naturalHeight)
        return ceil (descent + leading) + floor (extra / 2)
    }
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
    var scaleX: CGFloat = 1
    var scaleY: CGFloat = 1

    /// Uniform scale for the paths that redraw by font size. Every non-policy
    /// fit is uniform; only a `.stretch` placement produces distinct per-axis
    /// scales, and its draw paths read `scaleX`/`scaleY` directly.
    var scale: CGFloat { scaleX }
    var isUniform: Bool { scaleX == scaleY }

    init (dx: CGFloat = 0, dy: CGFloat = 0, scale: CGFloat = 1) {
        self.dx = dx
        self.dy = dy
        scaleX = scale
        scaleY = scale
    }

    init (dx: CGFloat, dy: CGFloat, scaleX: CGFloat, scaleY: CGFloat) {
        self.dx = dx
        self.dy = dy
        self.scaleX = scaleX
        self.scaleY = scaleY
    }

    static let identity = GlyphSlotFit()

    var isIdentity: Bool { dx == 0 && dy == 0 && scaleX == 1 && scaleY == 1 }

    static func calculate (font: CTFont, glyph: CGGlyph, columnWidth: Int,
                           cellDimension: CGSize, normalFont: TTFont) -> GlyphSlotFit {
        guard columnWidth >= 2 else { return .identity }

        let metrics = GlyphMetrics.measure(font: font, glyph: glyph)
        let baselineFromBottom = CellGeometry.baselineOffset(normalFont: normalFont,
                                                             cellHeight: cellDimension.height)
        return calculate(metrics: metrics,
                         columnWidth: columnWidth,
                         cellDimension: cellDimension,
                         baselineFromBottom: baselineFromBottom,
                         renderingScale: 1)
    }

    /// Calculates the fit from metrics measured on a font scaled for rendering.
    /// Metric and geometry arithmetic is in pixels. The returned offsets remain
    /// in points because the existing vertex path applies the rendering scale.
    static func calculate(metrics: GlyphMetrics,
                          columnWidth: Int,
                          cellDimension: CGSize,
                          baselineFromBottom: CGFloat,
                          renderingScale: CGFloat) -> GlyphSlotFit {
        guard columnWidth >= 2, renderingScale > 0 else { return .identity }

        let slotWidth = CGFloat(columnWidth) * cellDimension.width * renderingScale
        let cellHeight = cellDimension.height * renderingScale
        let advance = metrics.horizontalAdvance
        guard advance > 0 else { return .identity }
        let ink = metrics.fitInkBounds

        var scale: CGFloat = 1
        if ink.width > slotWidth || ink.height > cellHeight,
           ink.width > 0, ink.height > 0 {
            scale = max(0.1, min(min(slotWidth / ink.width,
                                     cellHeight / ink.height), 1))
        }

        let dxPixels = (slotWidth - advance * scale) / 2
        var dyPixels: CGFloat = 0
        if scale < 1, ink.height > 0 {
            let inkCenterFromBaseline = (ink.origin.y + ink.height / 2) * scale
            dyPixels = (cellHeight / 2 - baselineFromBottom * renderingScale) -
                inkCenterFromBaseline
        }
        return GlyphSlotFit(dx: dxPixels / renderingScale,
                            dy: dyPixels / renderingScale,
                            scale: scale)
    }

    /// Shrinks a glyph that CoreText substituted from a fallback font when its
    /// advance is wider than the single cell it occupies. U+FB03 `ﬃ` from
    /// Lucida Grande is about 1.6 cells wide under Menlo and would otherwise
    /// paint over the next cell. The scale is anchored at the pen origin, so
    /// the glyph keeps its baseline and cell edge. Glyphs that fit are left
    /// untouched.
    static func fitFallbackToCell (metrics: GlyphMetrics, cellWidth: CGFloat,
                                   renderingScale: CGFloat) -> GlyphSlotFit {
        let slotWidth = cellWidth * renderingScale
        guard slotWidth > 0, metrics.horizontalAdvance > slotWidth else { return .identity }
        return GlyphSlotFit(scale: slotWidth / metrics.horizontalAdvance)
    }

    /// Internal tuning knob for the one-column icon-height limit; 1.0 leaves
    /// the primary font's ascent as the limit. Not public: the spec adds a
    /// host-visible setting only when the host already has one.
    static let adjustIconHeight: CGFloat = 1.0

    /// Applies a host ``TerminalGlyphPlacementPolicy`` to a fallback glyph.
    ///
    /// Unlike the guard-rail overload above this also constrains one-column
    /// glyphs, applies the policy's width limit and padding, honors the
    /// cover/stretch modes, and centers the ink box even when no downscale is
    /// needed. `iconHeight` is the primary font's icon-height limit in pixels
    /// (its ascent at the rendering scale); the grid stays based on the
    /// selected font, never on the fallback face's metrics. Icon placements
    /// never enlarge a glyph past its natural size; `.cover` and `.stretch`
    /// scale in either direction so the glyph fills its slot as specified.
    static func calculate (metrics: GlyphMetrics,
                           policy: TerminalGlyphPlacementPolicy,
                           columnWidth: Int,
                           cellDimension: CGSize,
                           baselineFromBottom: CGFloat,
                           iconHeight: CGFloat,
                           renderingScale: CGFloat) -> GlyphSlotFit {
        guard renderingScale > 0 else { return .identity }

        let cellWidth = cellDimension.width * renderingScale
        let cellHeight = cellDimension.height * renderingScale
        let slotColumns = max(1, min(columnWidth, policy.maximumCellWidth ?? columnWidth))
        let padLeft = policy.padding.left * cellWidth
        let padRight = policy.padding.right * cellWidth
        let padTop = policy.padding.top * cellHeight
        let padBottom = policy.padding.bottom * cellHeight
        let allowedWidth = max(1, CGFloat(slotColumns) * cellWidth - padLeft - padRight)
        let allowedHeight = max(1, cellHeight - padTop - padBottom)

        let ink = metrics.fitInkBounds
        guard ink.width > 0, ink.height > 0 else { return .identity }

        // Grouped icons fit their group's virtual box so that every member of
        // the group lands on the same vertical frame; the glyph's own ink is a
        // `relativeBounds` fraction of that box.
        var fitBox = ink
        if policy.placement == .grouped, let relative = policy.relativeBounds,
           relative.width > 0, relative.height > 0 {
            let groupWidth = ink.width / relative.width
            let groupHeight = ink.height / relative.height
            fitBox = CGRect(x: ink.origin.x - relative.minX * groupWidth,
                            y: ink.origin.y - relative.minY * groupHeight,
                            width: groupWidth,
                            height: groupHeight)
        }

        let scaleX: CGFloat
        let scaleY: CGFloat
        switch policy.placement {
        case .stretch:
            // Fill the padded slot exactly, scaling each axis independently
            // and in either direction. The icon-height limit does not apply.
            scaleX = allowedWidth / fitBox.width
            scaleY = allowedHeight / fitBox.height
        case .cover:
            // Fill the intended cell width, enlarging if needed, bounded only
            // by the cell height — the icon-height limit does not apply.
            let scale = max(0.1, min(allowedWidth / fitBox.width,
                                     allowedHeight / fitBox.height))
            scaleX = scale
            scaleY = scale
        case .icon, .explicitWidth, .grouped:
            let heightLimit = slotColumns == 1 && iconHeight > 0
                ? min(allowedHeight, iconHeight * adjustIconHeight)
                : allowedHeight
            // Contain fit: may shrink, never enlarges past natural size.
            let scale = max(0.1, min(min(allowedWidth / fitBox.width,
                                         heightLimit / fitBox.height), 1))
            scaleX = scale
            scaleY = scale
        }

        // Center the (scaled) box horizontally inside the padded slot and
        // vertically between the padding insets. dx/dy displace the glyph
        // origin, whose pen position sits on the baseline at the slot's left
        // edge, so the ink origin participates in both.
        let dxPixels = padLeft + (allowedWidth - fitBox.width * scaleX) / 2
            - fitBox.origin.x * scaleX
        let boxCenterFromBaseline = (fitBox.origin.y + fitBox.height / 2) * scaleY
        let targetCenterFromBottom = padBottom + allowedHeight / 2
        let dyPixels = (targetCenterFromBottom - baselineFromBottom * renderingScale)
            - boxCenterFromBaseline

        return GlyphSlotFit(dx: dxPixels / renderingScale,
                            dy: dyPixels / renderingScale,
                            scaleX: scaleX,
                            scaleY: scaleY)
    }
}

/// Unrounded Core Text metrics in the coordinate space of `font`.
///
/// The Metal renderer measures a font whose point size already includes the
/// rendering scale. These values are therefore pixel-space metrics there.
struct GlyphMetrics {
    let inkBounds: CGRect
    let horizontalAdvance: CGFloat
    let fontSize: CGFloat
    let fitInkSizeScale: CGFloat

    /// Interprets fixed color-bitmap strikes in the requested pixel space.
    /// Core Text can select a strike whose size differs from the requested
    /// point size. Its center remains in the requested coordinate space, but
    /// its width and height are in strike space.
    var fitInkBounds: CGRect {
        guard fitInkSizeScale != 1 else { return inkBounds }
        let size = CGSize(width: inkBounds.width * fitInkSizeScale,
                          height: inkBounds.height * fitInkSizeScale)
        return CGRect(x: inkBounds.origin.x,
                      y: inkBounds.midY - size.height / 2,
                      width: size.width,
                      height: size.height)
    }

    static func measure(font: CTFont, glyph: CGGlyph,
                        fittingFont: CTFont? = nil,
                        renderingScale: CGFloat = 1) -> GlyphMetrics {
        var glyph = glyph
        var advance = CGSize.zero
        let fittingFont = fittingFont ?? font
        CTFontGetAdvancesForGlyphs(fittingFont, .horizontal, &glyph, &advance, 1)
        var inkBounds = CGRect.zero
        CTFontGetBoundingRectsForGlyphs(font, .horizontal, &glyph, &inkBounds, 1)

        var fitInkSizeScale: CGFloat = 1
        if renderingScale != 1,
           CTFontGetSymbolicTraits(font).contains(.traitColorGlyphs) {
            let sourceAscent = CTFontGetAscent(fittingFont)
            let strikeAscent = CTFontGetAscent(font)
            if sourceAscent > 0, strikeAscent > 0 {
                let strikeScale = strikeAscent / sourceAscent
                fitInkSizeScale = renderingScale / strikeScale
            }
        }
        return GlyphMetrics(inkBounds: inkBounds,
                            horizontalAdvance: advance.width * renderingScale,
                            fontSize: CTFontGetSize(font),
                            fitInkSizeScale: fitInkSizeScale)
    }
}

private let terminalFramePresentedHandler = LockedVoidCallback()

/// A copied row from the visible terminal region.
public struct TerminalVisibleRowSnapshot: Sendable, Equatable {
    public let row: Int
    public let text: String
    public let isWrapped: Bool
    public let bidiState: BidiPresentationState
    /// The display width of each copied cell. Wide cells use `2` for the
    /// leading cell and `0` for the trailing cell.
    public let cellWidths: [Int]

    public init(row: Int, text: String, isWrapped: Bool,
                bidiState: BidiPresentationState, cellWidths: [Int]) {
        self.row = row
        self.text = text
        self.isWrapped = isWrapped
        self.bidiState = bidiState
        self.cellWidths = cellWidths
    }
}

/// A copied terminal state for status displays and diagnostics.
public struct TerminalViewStateSnapshot: Sendable {
    public let dimensions: TerminalDimensions
    public let cursor: Position
    public let viewportRow: Int
    /// Whether DEC private mode 2004 (bracketed paste) is enabled.
    public let bracketedPasteMode: Bool
    public let currentBidiState: BidiPresentationState
    public let bidiArrowKeySwap: Bool
    public let cursorStyle: CursorStyle
    public let ansi256PaletteStrategy: Ansi256PaletteStrategy
    public let visibleRows: [TerminalVisibleRowSnapshot]

    public init(
        dimensions: TerminalDimensions,
        cursor: Position,
        viewportRow: Int,
        bracketedPasteMode: Bool,
        currentBidiState: BidiPresentationState,
        bidiArrowKeySwap: Bool,
        cursorStyle: CursorStyle,
        ansi256PaletteStrategy: Ansi256PaletteStrategy,
        visibleRows: [TerminalVisibleRowSnapshot]
    ) {
        self.dimensions = dimensions
        self.cursor = cursor
        self.viewportRow = viewportRow
        self.bracketedPasteMode = bracketedPasteMode
        self.currentBidiState = currentBidiState
        self.bidiArrowKeySwap = bidiArrowKeySwap
        self.cursorStyle = cursorStyle
        self.ansi256PaletteStrategy = ansi256PaletteStrategy
        self.visibleRows = visibleRows
    }
}

/// Delivers input to one main-actor sink in FIFO order.
///
/// At most one drain task is pending. The queue preserves the order in which
/// callers enter ``enqueue(_:)`` without relying on unstructured task order.
private final class TerminalInputMainActorDelivery: Sendable {
    private struct State: Sendable {
        var pending: [[UInt8]] = []
        var drainScheduled = false
    }

    private let state = Locked(State())
    private let sink: @MainActor @Sendable ([UInt8]) -> Void

    init(sink: @escaping @MainActor @Sendable ([UInt8]) -> Void) {
        self.sink = sink
    }

    func enqueue(_ bytes: [UInt8]) {
        let shouldSchedule = state.withLock { state in
            state.pending.append(bytes)
            guard !state.drainScheduled else { return false }
            state.drainScheduled = true
            return true
        }

        guard shouldSchedule else { return }
        if Thread.isMainThread {
            MainActor.assumeIsolated { drain() }
        } else {
            Task { @MainActor in drain() }
        }
    }

    @MainActor
    private func drain() {
        while true {
            let batch = state.withLock { state -> [[UInt8]]? in
                guard !state.pending.isEmpty else {
                    state.drainScheduled = false
                    return nil
                }
                let batch = state.pending
                state.pending.removeAll(keepingCapacity: true)
                return batch
            }
            guard let batch else { return }
            for bytes in batch {
                sink(bytes)
            }
        }
    }
}

/// A checked handle for sending user input from any thread.
///
/// The handle retains no view. It registers semantic input under the render
/// owner's terminal lock, schedules UI effects on the main actor, and invokes
/// the current checked transport sink.
public final class TerminalInputSender: Sendable {
    private struct State: Sendable {
        var registerInput: (@Sendable ([UInt8]) -> Void)?
        var notifyUI: (@MainActor @Sendable () -> Void)?
        var deliver: (@Sendable ([UInt8]) -> Void)?
        var deliverOnMain: (@MainActor @Sendable ([UInt8]) -> Void)?
    }

    private let state = Locked(State())

    @MainActor
    fileprivate func configure(
        registerInput: @escaping @Sendable ([UInt8]) -> Void,
        notifyUI: @escaping @MainActor @Sendable () -> Void,
        deliver: @escaping @Sendable ([UInt8]) -> Void,
        deliverOnMain: @escaping @MainActor @Sendable ([UInt8]) -> Void
    ) {
        state.withLock { state in
            state.registerInput = registerInput
            state.notifyUI = notifyUI
            state.deliver = deliver
            state.deliverOnMain = deliverOnMain
        }
    }

    @MainActor
    func replaceDelivery(
        _ deliver: @escaping @Sendable ([UInt8]) -> Void
    ) {
        state.withLock { state in
            state.deliver = deliver
            state.deliverOnMain = { bytes in deliver(bytes) }
        }
    }

    /// Sends one input payload. Serial calls preserve their delivery order.
    /// Calls from concurrent threads need external ordering when byte order
    /// between those threads matters.
    public func send(data: ArraySlice<UInt8>) {
        let bytes = Array(data)
        let handlers = state.withLock {
            (register: $0.registerInput, notify: $0.notifyUI,
             deliver: $0.deliver, deliverOnMain: $0.deliverOnMain)
        }
        handlers.register?(bytes)
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                handlers.notify?()
                handlers.deliverOnMain?(bytes)
            }
            return
        }
        if let notify = handlers.notify {
            Task { @MainActor in notify() }
        }
        handlers.deliver?(bytes)
    }
}

/// A checked handle for feeding parser input from any thread.
public final class TerminalFeedSender: Sendable {
    private struct State: Sendable {
        var feedBytes: (@Sendable ([UInt8]) -> Void)?
        var feedText: (@Sendable (String) -> Void)?
    }

    private let state = Locked(State())

    @MainActor
    fileprivate func configure(
        feedBytes: @escaping @Sendable ([UInt8]) -> Void,
        feedText: @escaping @Sendable (String) -> Void
    ) {
        state.withLock { state in
            state.feedBytes = feedBytes
            state.feedText = feedText
        }
    }

    public func feed(byteArray: ArraySlice<UInt8>) {
        let bytes = Array(byteArray)
        state.withLock { $0.feedBytes }?(bytes)
    }

    public func feed(text: String) {
        state.withLock { $0.feedText }?(text)
    }
}

/// Identifies one cropped Kitty placement bitmap in `kittyPlacementImageCache`.
///
/// The crop depends on the placement, on the pixels of the frame on display and
/// on the part of the image the placement currently shows, so all three take
/// part in the key: a cache hit is only valid while none of them has changed.
struct KittyPlacementImageKey: Hashable {
    let token: UInt64
    let contentGeneration: UInt64
    let source: KittyGraphicsPixelRect
}

struct TerminalViewCrossThreadState: Sendable {
    var reverseColorsActive = false
    var cachedCellPointSize: CGSize?
    var cachedImageScale: CGFloat?
    var cachedCellPixelSize: (width: Int, height: Int)?
    var cachedNativeColors: (foreground: Color, background: Color)?
    var scrolledDirty = false
    /// The scroll position at the last end of synchronized output, waiting
    /// for `applyPendingViewUpdates`.
    var pendingSyncEndScrollPosition: Double?
    /// The last cursor style the terminal set, waiting for
    /// `applyPendingViewUpdates`.
    var pendingCursorStyle: CursorStyle?
    /// The last cursor color the terminal set (OSC 12) or reset (OSC 112),
    /// waiting for `applyPendingViewUpdates`.
    var pendingCursorColor: PendingCursorColor?
}

/// A cursor color change that waits for the main actor.
enum PendingCursorColor: Sendable {
    /// Use this color.
    case color(Color)
    /// Use the view's default cursor color.
    case reset
}

final class AppleKittyClipboardBridge: Sendable {
    let capabilities = Locked(KittyClipboardCapabilities())
}

extension TerminalView {

    /// Refreshes capabilities after the current delegate changes its host policy.
    ///
    /// The core protocol state is refreshed too: losing the complete
    /// standard-clipboard service resets mode 5522 and revokes every grant,
    /// paste token, and active write.
    public func refreshKittyClipboardCapabilities() {
        kittyClipboardBridge.capabilities.withLock {
            $0 = terminalDelegate?.kittyClipboardCapabilities(source: self) ?? []
        }
        // The lock is not re-entrant, so a caller that already holds it -- a
        // delegate assigned from inside `withTerminal` -- refreshes in place.
        if terminal.terminalLock.isLockedByCurrentThread {
            terminal.refreshKittyClipboardCapabilities()
        } else {
            withTerminal { $0.refreshKittyClipboardCapabilities() }
        }
    }

    public nonisolated func kittyClipboardCapabilities(
        source: Terminal
    ) -> KittyClipboardCapabilities {
        kittyClipboardBridge.capabilities.withLock { $0 }
    }

    @discardableResult
    public nonisolated func kittyClipboardAvailableMimeTypes(
        source: Terminal,
        location: KittyClipboardLocation,
        completion: @escaping @Sendable ([String]?) -> Void
    ) -> Bool {
        guard kittyClipboardCapabilities(source: source)
            .allows(direction: .read, location: location)
        else {
            return false
        }
        onMain { [weak self] in
            guard let self else {
                completion(nil)
                return
            }
            let custom = self.terminalDelegate?.kittyClipboardAvailableMimeTypes(
                source: self,
                location: location)
            completion(custom ?? self.kittyClipboardPlatformAvailableMimeTypes(location: location))
        }
        return true
    }

    @discardableResult
    public nonisolated func kittyClipboardRead(
        source: Terminal,
        location: KittyClipboardLocation,
        mimeType: String,
        completion: @escaping @Sendable (KittyClipboardReadResult) -> Void
    ) -> Bool {
        guard kittyClipboardCapabilities(source: source)
            .allows(direction: .read, location: location)
        else {
            return false
        }
        onMain { [weak self] in
            guard let self else {
                completion(.unavailable)
                return
            }
            let custom = self.terminalDelegate?.kittyClipboardRead(
                source: self,
                location: location,
                mimeType: mimeType)
            completion(custom ?? self.kittyPlatformRead(
                location: location,
                mimeType: mimeType))
        }
        return true
    }

    @discardableResult
    public nonisolated func kittyClipboardWrite(
        source: Terminal,
        location: KittyClipboardLocation,
        content: KittyClipboardWriteContent,
        completion: @escaping @Sendable (KittyClipboardWriteResult) -> Void
    ) -> Bool {
        guard kittyClipboardCapabilities(source: source)
            .allows(direction: .write, location: location)
        else {
            return false
        }
        onMain { [weak self] in
            guard let self else {
                completion(.ioError)
                return
            }
            let custom = self.terminalDelegate?.kittyClipboardWrite(
                source: self,
                location: location,
                content: content) ?? .unsupported
            guard case .unsupported = custom else {
                completion(custom)
                return
            }
            completion(self.kittyPlatformWrite(location: location, content: content))
        }
        return true
    }

    @discardableResult
    public nonisolated func kittyClipboardRequestPermission(
        source: Terminal,
        request: KittyClipboardPermissionRequest,
        completion: @escaping @Sendable (KittyClipboardPermissionResult) -> Void
    ) -> Bool {
        guard kittyClipboardCapabilities(source: source)
            .allows(direction: request.direction, location: request.location)
        else {
            return false
        }
        onMain { [weak self] in
            guard let self, let delegate = self.terminalDelegate else {
                completion(.deny)
                return
            }
            completion(delegate.kittyClipboardRequestPermission(source: self, request: request))
        }
        return true
    }

    /// Diagnostics hook: called when a frame has been drawn.
    ///
    /// Metal calls it on a Metal thread as the command buffer completes; Core
    /// Graphics calls it on the main thread at the end of `draw`. It exists to
    /// measure input-to-glyph latency, which cannot be derived from the frame
    /// counters — those say how many frames ran, not when the one carrying a
    /// particular byte reached the screen (io-gaps.md C0.2 case 3).
    ///
    /// Static rather than per-view for two reasons. Only one terminal is under
    /// measurement at a time, so per-view state would buy nothing; and a public
    /// stored property on `TerminalView` puts its accessors in the class
    /// vtable, where `LocalProcessTerminalView`'s metadata references them and
    /// `-dead_strip` then removes them — the SwiftPM executables failed to link
    /// with exactly that undefined symbol.
    ///
    /// Nil in normal use. Keep the closure short: it runs on the render path.
    public nonisolated static var onFramePresented: (@Sendable () -> Void)? {
        get { terminalFramePresentedHandler.current }
        set { terminalFramePresentedHandler.replace(with: newValue) }
    }

    @MainActor
    func configureInputSender() {
        let owner = renderOwner
        let notifyUI: @MainActor @Sendable () -> Void = { [weak self] in
            guard let self else { return }
            self.ensureCaretIsVisible()
            if self.cursorBlinkResetsOnInput {
                self.caretView?.resetBlinkAfterInput()
#if canImport(MetalKit)
                owner.resetMetalCursorBlinkAfterInput()
#endif
            }
        }
        let deliverOnMain: @MainActor @Sendable ([UInt8]) -> Void = { [weak self] bytes in
            guard let self else { return }
            self.terminalDelegate?.send(source: self, data: bytes[...])
        }
        let mainDelivery = TerminalInputMainActorDelivery(sink: deliverOnMain)
        inputSender.configure(
            registerInput: { bytes in owner.registerUserInput(bytes) },
            notifyUI: notifyUI,
            deliver: { bytes in mainDelivery.enqueue(bytes) },
            deliverOnMain: { bytes in mainDelivery.enqueue(bytes) })
    }

    @MainActor
    func configureFeedSender() {
        let owner = renderOwner
        let signal = frameSignal
        let diagnosticsState = diagnosticsState
        let outputGeneration = outputGeneration
        feedSender.configure(
            feedBytes: { bytes in
                signal.withDirtyHold {
                    let parse = Profiling.begin(.ioParse, "bytes=%d", bytes.count)
                    _ = owner.feed(bytes: bytes[...])
                    parse.end()
                    diagnosticsState.withLock { diagnostics in
                        diagnostics.bytesFed += bytes.count
                        diagnostics.batches += 1
                    }
                    outputGeneration.withLock { $0 &+= 1 }
                }
            },
            feedText: { text in
                signal.withDirtyHold {
                    _ = owner.feed(text: text)
                    diagnosticsState.withLock { diagnostics in
                        diagnostics.bytesFed += text.utf8.count
                        diagnostics.batches += 1
                    }
                    outputGeneration.withLock { $0 &+= 1 }
                }
            })
    }

    typealias CellDimension = CGSize

    // Reads the viewStateLock-guarded mirror of `terminal.reverseColors`,
    // refreshed synchronously by the colorChanged delegate (which DECSCNM
    // always fires, under the terminal lock). Reading the terminal directly
    // here would race the parse thread: these properties are used on unlocked
    // main-thread draw paths (caret layer, Metal clear color, IME overlay).
    nonisolated func reverseColorsActiveValue () -> Bool
    {
        crossThreadState.withLock { $0.reverseColorsActive }
    }

    nonisolated func setReverseColorsActive (_ value: Bool)
    {
        crossThreadState.withLock { $0.reverseColorsActive = value }
    }

    var effectiveNativeForegroundColor: TTColor {
#if os(macOS)
        reverseColorsActiveValue() ? nativeBackgroundColor : nativeForegroundColor
#else
        guard reverseColorsActiveValue() else { return nativeForegroundColor }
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
        reverseColorsActiveValue() ? nativeForegroundColor : nativeBackgroundColor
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
        set {
            guard _fontSmoothing != newValue else { return }
            _fontSmoothing = newValue
            withTerminal { $0.updateFullScreen() }
            frameDriver.markDirty()
        }
    }
#endif

    /// Multiplier for vertical line spacing. 1.0 = default (ascent + descent + leading).
    /// Set to 1.1 for 110% vertical spacing (matches iTerm2's vertical spacing setting).
    /// The extra height is split evenly above and below each glyph (see
    /// ``CellGeometry/baselineOffset(normalFont:cellHeight:)``), so text stays vertically
    /// centered within its cell.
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
        coreGraphicsRenderCache.clearLines()
    }
    
    // This is invoked when the font changes to recompute state
    func resetFont()
    {
        resetCaches()
        self.cellDimension = computeFontDimensions ()
        applyCellDimensionChange()
    }

    /// Applies a new `cellDimension` to the terminal and the screen.
    ///
    /// Used by `resetFont` and `remeasureCellDimensionIfBackingScaleChanged`.
    /// It goes through `processSizeChange`, not `resize(cols:rows:)`: the
    /// soft reset in `resize(cols:rows:)` would clear the modes, scroll region
    /// and attributes of the program that is running. `processSizeChange`
    /// also uses `getEffectiveWidth`, so the scroller width is not counted as
    /// columns, and zooming in and back out does not drift the column count.
    func applyCellDimensionChange ()
    {
        refreshCachedViewState()
        if (frame.width > 0) && (frame.height > 0) {
            processSizeChange(newSize: frame.size)
            // The renderers draw from the frame snapshot. If the grid keeps
            // the same row and column counts, a size change leaves no dirty
            // rows; request a full frame after the snapshot has the new cell
            // geometry.
            withTerminal { $0.updateFullScreen() }
            // A live resize may have queued counts measured with the old cell
            // size (or a frame may already be applying them), and the next
            // frame would restore them over the ones just set. Queue the
            // corrected counts in their place; if they match, the frame only
            // updates the pixel geometry.
            queueSizeChange(newSize: frame.size)
        }
        // `needsDisplay` alone repaints the previous snapshot, and the GPU
        // renderers ignore it. Mark the frame driver so a frame with the new
        // cell geometry is drawn even when the terminal is idle.
        invalidateTerminalContents()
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
    
    /// The frame of the cell under the cursor, in view coordinates.
    ///
    /// With Core Graphics, it is the frame of the caret view, at the cursor
    /// that the last frame drew. With Metal, the renderer draws the cursor and
    /// does not move the caret view. Then SwiftTerm calculates the frame from
    /// the terminal's cursor.
    ///
    /// You can read this property in a delegate callback that holds the
    /// terminal lock.
    public var caretFrame: CGRect {
#if canImport(MetalKit)
        if isUsingMetalRenderer, let rect = liveCaretRect() {
            return rect
        }
#endif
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
            terminal = ViewTerminal(
                delegate: self,
                options: terminalOptions,
                synchronizedOutputWatchdogHandler:
                    renderOwner.synchronizedOutputWatchdogHandler()
            ) { [weak self, mailbox = renderOwner.mailbox] _ in
                self?.markScrolledDirty()
#if os(macOS)
                // The frame that draws this scroll reads the scroller's state.
                mailbox.requestScrollerUpdate()
#endif
                self?.frameSignal.markDirty()
            }
        } else if !zeroSizedView {
            terminal.terminalLock.withLock {
                terminal.options = terminalOptions
                terminal.setup(isReset: false)
            }
        }
        let cursorStyle = terminal.terminalLock.withLock {
            terminal.backgroundColor = Color.defaultBackground
            terminal.foregroundColor = Color.defaultForeground
#if os(iOS) || os(visionOS)
            selection = SelectionService(terminal: terminal, exclusiveEnd: true)
#else
            selection = SelectionService(terminal: terminal)
#endif
            return terminal.options.cursorStyle
        }

        // Install carret view
        if caretView == nil {
            let v = CaretView(frame: CGRect(origin: .zero, size: CGSize(width: cellDimension.width, height: cellDimension.height)), cursorStyle: cursorStyle, terminal: self)
            addSubview(v)
            caretView = v
        } else {
            updateCaretView ()
        }
        
        search = SearchService (terminal: terminal)
        renderOwner.attach(terminal: terminal, selection: selection, search: search)
        refreshCachedViewState()
        let cellPixels = currentCellPixelSize()
        terminal.terminalLock.withLock {
            terminal.updatePixelGeometry(
                cellWidth: cellPixels.width,
                cellHeight: cellPixels.height)
        }
        
        #if os(macOS)
        needsDisplay = true
        #else
        setNeedsDisplay(frame)
        #endif
    }

    /// Whether the backspace key sends BS (^H) instead of DEL: the host set
    /// `backspaceSendsControlH`, or the application set DECBKM.
    var backspaceKeySendsControlH: Bool {
        backspaceSendsControlH || withTerminal { $0.backarrowKeyMode }
    }

    /// Runs `body` while holding the terminal lock.
    ///
    /// The closure must not call another API that synchronously acquires the
    /// terminal lock. Helpers that assume the lock is held use the `Locked`
    /// suffix and assert that contract in DEBUG builds.
    func withTerminal<T> (_ body: (Terminal) throws -> T, caller: StaticString = #function) rethrows -> T
    {
        if ProfilingStats.enabled && Thread.isMainThread {
            ProfilingLockCallers.shared.record(caller)
        }
        return try terminal.terminalLock.withLock {
            try body(terminal)
        }
    }

    /// Returns the current terminal grid size as a copied value.
    public nonisolated var terminalDimensions: TerminalDimensions {
        renderOwner.dimensions()
    }

    /// Answer DECRQCRA (Request Checksum of Rectangular Area) with the real
    /// checksum of the screen contents.
    ///
    /// An application in the terminal can use DECRQCRA to read back the screen
    /// text, so this is a screen-scraping channel. The default is true in debug
    /// builds and false in release builds. See
    /// ``TerminalOptions/enableRectangularAreaChecksum``.
    public var enableRectangularAreaChecksum: Bool {
        get { withTerminal { $0.enableRectangularAreaChecksum } }
        set { withTerminal { $0.enableRectangularAreaChecksum = newValue } }
    }

    /// Accept OSC 8 hyperlinks. The default is true.
    /// Changes also apply to links already in the terminal buffer.
    /// Implicit URL and path detection remain available when this is false.
    public var enableOsc8Hyperlinks: Bool {
        get { withTerminal { $0.enableOsc8Hyperlinks } }
        set {
            let changed = withTerminal { terminal -> Bool in
                guard terminal.enableOsc8Hyperlinks != newValue else { return false }
                terminal.enableOsc8Hyperlinks = newValue
                return true
            }
            guard changed else { return }
            linkHighlightRange = nil
#if os(macOS)
            removePreviewUrl()
#endif
            frameDriver.markDirty()
#if os(macOS)
            refreshPointer()
#endif
        }
    }

    /// The kitty keyboard protocol flags the running application has enabled, as a copied value.
    ///
    /// A host that handles key events in front of the view needs this to know when SwiftTerm
    /// will encode a key itself. `keyDown` is `public override` rather than `open`, so an
    /// application that rebinds a chord does it in an event monitor ahead of the view; when the
    /// application running in the terminal has enabled the protocol, that monitor has to stand
    /// down and let SwiftTerm produce the real encoding. The view's own key handling reads the
    /// same flags for the same decision.
    ///
    /// The flags are per-buffer: switching to the alternate buffer swaps in its own state.
    public nonisolated var keyboardEnhancementFlags: KittyKeyboardFlags {
        renderOwner.keyboardEnhancementFlags()
    }

    /// The text of the visible rows in `rows`, as copied values.
    ///
    /// For a host that reads a few rows often — a prompt detector watching the bottom of the
    /// screen on a timer, a click that needs the row under the pointer. It takes the same lock
    /// as ``terminalStateSnapshot()`` but copies only the rows asked for, where the snapshot
    /// copies every visible row with its cell widths. Each row is the same text
    /// ``TerminalVisibleRowSnapshot/text`` holds — the same conversion: a wide glyph's
    /// continuation cell is skipped, an unwritten cell before text reads as a space, trailing
    /// unwritten cells are dropped, and no NUL ever appears. Rows are zero-based from the top of
    /// the viewport and clamped to the screen; an empty or fully off-screen range yields no rows.
    ///
    /// - Parameter rows: The visible rows to copy, `0..<rows` being the whole screen.
    public nonisolated func visibleRowsText(_ rows: Range<Int>) -> [String] {
        renderOwner.visibleRowsText(rows)
    }

    /// Returns copied terminal state for status displays and diagnostics.
    public nonisolated func terminalStateSnapshot() -> TerminalViewStateSnapshot {
        renderOwner.stateSnapshot()
    }

    /// Copies input modes and dimensions without copying any rows.
    ///
    /// Safe to call from any thread, but not from a terminal delegate callback
    /// that already holds the terminal lock.
    /// Returns nil when no terminal session is attached.
    public nonisolated func terminalInputStateSnapshot() -> TerminalInputStateSnapshot? {
        renderOwner.inputStateSnapshot()
    }

    /// Copies a region of a buffer, with its palette and the input state, in
    /// one transaction.
    ///
    /// Safe to call from any thread, but not from a terminal delegate callback
    /// that already holds the terminal lock.
    ///
    /// `region` selects the rows; ``TerminalContentRegion/all`` copies every
    /// retained row. `buffer` selects the normal or alternate buffer
    /// regardless of which one is displayed. The snapshot is useful for inspection, text capture and
    /// re-encoding as ANSI through ``TerminalContentSnapshot/ansiRepresentation()``.
    /// It does not include images or hyperlinks.
    /// Returns nil when no terminal session is attached. The returned values
    /// remain valid after later feeds, resizes, scrolls, and history trimming.
    public nonisolated func terminalContentSnapshot(
        region: TerminalContentRegion,
        buffer: Terminal.BufferKind = .active
    ) -> TerminalContentSnapshot? {
        renderOwner.contentSnapshot(region: region, buffer: buffer)
    }

    /// Copies terminal buffer contents without exposing the mutable terminal.
    public nonisolated func getBufferAsData(
        kind: Terminal.BufferKind = .active,
        encoding: String.Encoding = .utf8
    ) -> Data {
        renderOwner.bufferData(kind: kind, encoding: encoding)
    }

    /// Observes copied OSC sequences as the view's terminal encounters them,
    /// without changing how the view handles them.
    ///
    /// This forwards to ``Terminal/observeOscEvents(codes:_:)`` on the
    /// terminal the view owns, so a host can react to sequences the view does
    /// not surface itself — desktop notifications sent with OSC 9, 99 or 777,
    /// for instance — without access to the mutable terminal. `codes` limits
    /// the events to these OSC codes (nil observes every code). Events are
    /// delivered asynchronously on a private serial queue in encounter order.
    /// Retain the returned token for as long as events are needed.
    @MainActor
    public func observeOscEvents(
        codes: Set<Int>? = nil,
        _ handler: @escaping @Sendable (TerminalOscEvent) -> Void
    ) -> TerminalOscObservation {
        terminal.observeOscEvents(codes: codes, handler)
    }

    /// Records the light/dark preference represented by the current palette and optionally
    /// notifies an application that subscribed with `CSI ? 2031 h`.
    ///
    /// Call this after installing the palette so the application's follow-up OSC 10/11 query
    /// sees the new colors. Pass `notify: false` to record the preference without announcing it,
    /// then call ``notifyColorScheme()`` when the host is ready for the application to re-query.
    public nonisolated func updateColorScheme(
        _ colorScheme: TerminalColorScheme,
        notify: Bool = true
    ) {
        renderOwner.updateColorScheme(colorScheme, notify: notify)
    }

    /// Re-sends the current light/dark preference when the application subscribed with
    /// `CSI ? 2031 h`.
    public nonisolated func notifyColorScheme() {
        renderOwner.notifyColorScheme()
    }

    /// Returns the closest primary semantic-prompt row above the viewport.
    public nonisolated func previousSemanticPromptRow() -> Int? {
        renderOwner.semanticPromptRow(searchingUpward: true)
    }

    /// Returns the closest primary semantic-prompt row below the viewport.
    public nonisolated func nextSemanticPromptRow() -> Int? {
        renderOwner.semanticPromptRow(searchingUpward: false)
    }

    /// Returns the buffer rows that hold the output of one OSC 133 command,
    /// scrollback included.
    ///
    /// The range starts at the first row after the prompt that has output,
    /// and ends at the last row before the next prompt that has output. Blank
    /// lines between the two are part of the range. The command's input rows
    /// and trailing blank lines are not.
    ///
    /// A host can use this to enable a "Select Command Output" command, and
    /// ``selectSemanticCommandOutput(forPromptAt:)`` to do it.
    ///
    /// - Parameter promptRow: A buffer row that opens a primary prompt, as
    ///   ``previousSemanticPromptRow()`` or ``nextSemanticPromptRow()`` return
    ///   it. When nil, the newest command that has output is used.
    /// - Returns: nil when `promptRow` does not open a primary prompt, when
    ///   the command has no output, or while the alternate buffer is shown.
    public nonisolated func semanticCommandOutputRows(forPromptAt promptRow: Int? = nil) -> ClosedRange<Int>? {
        renderOwner.semanticCommandOutputRows(forPromptAt: promptRow)
    }

    /// Performs DECSTR through the normal parser feed path.
    public nonisolated func softReset() {
        feedSender.feed(text: "\u{1b}[!p")
    }

    /// Performs RIS through the normal parser feed path.
    public nonisolated func resetToInitialState() {
        feedSender.feed(text: "\u{1b}c")
    }

    /// Changes the cursor style without sending data to the host.
    public func setCursorStyle(_ style: CursorStyle) {
        renderOwner.setCursorStyle(style)
        frameSignal.markDirty()
    }

    /// Changes the default cursor style used by full resets (RIS), soft resets
    /// (DECSTR), and `CSI 0 SP q`, without changing the current cursor style.
    public func setDefaultCursorStyle(_ style: CursorStyle) {
        renderOwner.setDefaultCursorStyle(style)
    }

    /// Strategy used to derive palette entries 16 through 255.
    public var ansi256PaletteStrategy: Ansi256PaletteStrategy {
        get { renderOwner.ansi256PaletteStrategy() }
        set {
            renderOwner.setAnsi256PaletteStrategy(newValue)
            frameSignal.markDirty()
        }
    }

    /// Maximum number of rows in one bidi paragraph.
    public var maximumBidiParagraphRows: Int {
        get { renderOwner.maximumBidiParagraphRows() }
        set {
            renderOwner.setMaximumBidiParagraphRows(newValue)
            frameSignal.markDirty()
        }
    }

    nonisolated func onMain (_ body: @escaping @MainActor @Sendable () -> Void,
                            caller: StaticString = #function)
    {
        let recordedBody: @MainActor @Sendable () -> Void = { [weak self] in
            self?.recordMainHop()
            body()
        }
        let dispatchBody: @Sendable () -> Void = {
            MainActor.assumeIsolated {
                recordedBody()
            }
        }
        if ProfilingStats.enabled {
            ProfilingHopCounter.shared.record(caller)
        }
        DispatchQueue.main.async(execute: dispatchBody)
    }

    func recordMainHop ()
    {
        diagnosticsState.withLock { $0.mainHops += 1 }
    }
    
    /// This function computes the new columns and rows for the terminal when a pixel-size changes
    /// Returns true if this changed the number of columns/rows, false otherwise
    /// Records a size for the next frame to apply, instead of resizing the
    /// terminal now.
    ///
    /// A live window drag calls `setFrameSize` on every step, and each
    /// synchronous `processSizeChange` took the terminal lock, resized, soft
    /// reset the scroll region, invalidated search and notified the delegate —
    /// which does the pty `ioctl`. Coalescing to one resize per frame is what
    /// Ghostty does with a timer on its IO thread (io-gaps.md G5b).
    ///
    /// The geometry is computed here, on main, on purpose: it reads
    /// `cellDimension` and the scroller's width, which are view state. Only
    /// the resulting cell counts cross to the frame path, which may run on the
    /// render loop.
    ///
    /// **Only use this during a live resize.** Deferring `sizeChanged` to a
    /// later frame breaks the re-entrancy guard that hosts write around it:
    ///
    /// ```swift
    /// func sizeChanged(...) {
    ///     if changingSize { return }        // never true any more
    ///     changingSize = true
    ///     window.setFrame(optimalSize, display: true, animate: true)
    ///     changingSize = false              // reset before the callback lands
    /// }
    /// ```
    ///
    /// Synchronously, the frame change re-enters `sizeChanged` inside that
    /// guard and stops. Deferred, the callback arrives a frame later with the
    /// flag already cleared, so every intermediate frame of the animation
    /// starts another animation. Measured on the resize-under-flood case:
    /// main-thread stall p99 went from 16–28 ms to 133–205 ms. MacTerminal is
    /// the host in question and the pattern is entirely ordinary.
    func queueSizeChange (newSize: CGSize) {
        if newSize.width == 0 && newSize.height == 0 {
            return
        }
        let newRows = Int (newSize.height / cellDimension.height)
        let newCols = Int (getEffectiveWidth (size: newSize) / cellDimension.width)

        renderOwner.mailbox.queueSize(cols: newCols, rows: newRows)
        frameDriver?.markDirty()
    }

    /// Resizes the terminal immediately.
    ///
    /// Still the right call for a one-off change — a font change, a
    /// programmatic resize, iOS layout — where the caller expects
    /// `terminal.cols` to be correct when it returns. The live-drag path uses
    /// `queueSizeChange` instead.
    @discardableResult
    func processSizeChange (newSize: CGSize) -> Bool {
        if newSize.width == 0 && newSize.height == 0 {
            return false
        }
        let newRows = Int (newSize.height / cellDimension.height)
        let newCols = Int (getEffectiveWidth (size: newSize) / cellDimension.width)
        let cellPixels = currentCellPixelSize()
        // Counts queued before this, by a font change or a live resize, were
        // measured on an older frame. A caller that wants a frame to apply
        // counts after this queues them again (applyCellDimensionChange).
        renderOwner.mailbox.dropQueuedSize()
        
        var didResize = false
        var pixelsChanged = false
        withTerminal { terminal in
            if newCols != terminal.cols || newRows != terminal.rows {
                selection.active = false
                terminal.resize(
                    cols: newCols,
                    rows: newRows,
                    cellWidth: cellPixels.width,
                    cellHeight: cellPixels.height)
                search.invalidate ()
                didResize = true
            } else {
                let previous = terminal.pixelGeometry
                terminal.updatePixelGeometry(
                    cellWidth: cellPixels.width,
                    cellHeight: cellPixels.height)
                pixelsChanged = terminal.pixelGeometry != previous
            }
        }
        if didResize {
            accessibility.invalidate ()
            terminalDelegate?.sizeChanged (source: self, newCols: newCols, newRows: newRows)
            updateScroller()
            return true
        }
        if pixelsChanged {
            // A font or line-spacing change can alter the cell pixels and keep
            // the rows and columns. The host must still get the new size: for
            // example, `LocalProcessTerminalView` sends `ws_xpixel` and
            // `ws_ypixel` to the PTY from this callback.
            terminalDelegate?.sizeChanged (source: self, newCols: newCols, newRows: newRows)
        }
        return false
    }

    func refreshCachedViewState ()
    {
        let scale = backingScaleFactor()
        let imageScale = getImageScale()
        let pixelSize: (width: Int, height: Int)?
        let currentCellDimension: CellDimension? = cellDimension
        if let currentCellDimension {
            pixelSize = (Int(round(currentCellDimension.width * scale)), Int(round(currentCellDimension.height * scale)))
        } else {
            pixelSize = nil
        }
        let nativeColors: (foreground: Color, background: Color)?
        if _nativeFg != nil && _nativeBg != nil {
            nativeColors = (nativeForegroundColor.getTerminalColor(), nativeBackgroundColor.getTerminalColor())
        } else {
            nativeColors = nil
        }

        crossThreadState.withLock { state in
            state.cachedCellPointSize = currentCellDimension
            state.cachedImageScale = imageScale
            state.cachedCellPixelSize = pixelSize
            state.cachedNativeColors = nativeColors
        }
    }

    nonisolated func cachedCellPixelSizeValue () -> (width: Int, height: Int)?
    {
        crossThreadState.withLock { $0.cachedCellPixelSize }
    }

    private func currentCellPixelSize() -> (width: Int, height: Int) {
        let scale = backingScaleFactor()
        return (
            cellPixelDimension(cellDimension.width, scale: scale),
            cellPixelDimension(cellDimension.height, scale: scale))
    }

    nonisolated func cachedNativeColorsValue () -> (foreground: Color, background: Color)?
    {
        crossThreadState.withLock { $0.cachedNativeColors }
    }

    nonisolated func cachedImageMetricsValue () -> (cellSize: CGSize, imageScale: CGFloat)?
    {
        crossThreadState.withLock { state in
            guard let cellSize = state.cachedCellPointSize,
                  let imageScale = state.cachedImageScale else {
                return nil
            }
            return (cellSize, imageScale)
        }
    }

    nonisolated func markScrolledDirty ()
    {
        crossThreadState.withLock { $0.scrolledDirty = true }
    }

    func consumeScrolledDirty () -> Bool
    {
        crossThreadState.withLock { state in
            let dirty = state.scrolledDirty
            state.scrolledDirty = false
            return dirty
        }
    }

    private func setAccessibilityNotificationForNextFrame (_ shouldNotify: Bool) {
        renderOwner.mailbox.setAccessibilityNotification(shouldNotify)
    }
    
    // Computes the font dimensions once font.normal has been set
    #if os(macOS)
    /// The advance of "W" in `font`: the unsnapped cell width.
    static func cellAdvance (of font: NSFont) -> CGFloat
    {
        // Look W up by character, not by glyph name: fonts whose glyphs are
        // unnamed or named by CID (BIZ UDGothic, STHeiti, Songti) have no glyph
        // named "W", and the name lookup returns .notdef, which is usually a
        // full em wide and spreads the text across twice as many columns.
        var characters: [UniChar] = [0x57]
        var glyphs: [CGGlyph] = [0]
        let glyph = CTFontGetGlyphsForCharacters (font, &characters, &glyphs, 1) ? NSGlyph (glyphs [0]) : font.glyph(withName: "W")
        return font.advancement(forGlyph: glyph).width
    }
    #endif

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
        let cellWidth = Self.cellAdvance(of: fontSet.normal)
        #else
        let fontAttributes = [NSAttributedString.Key.font: fontSet.normal]
        let cellWidth = "W".size(withAttributes: fontAttributes).width
        #endif
        // Snap to pixel grid to avoid sub-pixel seams between adjacent cells
        let scale = sanitizedBackingScale()
        // Remembered so the grid can be re-snapped when the view moves to a
        // screen with a different pixel density; see
        // `remeasureCellDimensionIfBackingScaleChanged`.
        cellDimensionBackingScale = scale
        let snappedWidth = (cellWidth * scale).rounded() / scale
        let snappedHeight = ceil(cellHeight * scale) / scale
        let safeWidth = snappedWidth.isNaN ? 1 : min(max(1, snappedWidth), 8192)
        let safeHeight = snappedHeight.isNaN ? 1 : min(max(1, snappedHeight), 8192)
        return CellDimension(width: safeWidth, height: safeHeight)
    }

    private func sanitizedBackingScale () -> CGFloat
    {
        let rawScale = backingScaleFactor()
        return rawScale.isFinite && rawScale > 0 ? rawScale : 1
    }

    /// Re-snaps the cell grid when the view's pixel density no longer matches
    /// the one `computeFontDimensions` measured against.
    ///
    /// The cell width and height are snapped to the pixel grid of the screen
    /// the view was on when the font was set. Without this, moving the window
    /// to a screen with another backing scale (an external monitor to a
    /// Retina laptop display, or back) kept drawing a grid snapped for the
    /// old screen: cell edges fell between pixels, glyphs bled into their
    /// neighbours and the column count no longer matched the width.
    ///
    /// Only runs while the view has a window: a detached view would measure
    /// against `NSScreen.main`, so it keeps its grid until it is attached.
    ///
    /// Like `resetFont`, this uses `applyCellDimensionChange`, so the modes
    /// that the running program set are kept. Returns whether the grid was
    /// re-measured.
    @discardableResult
    func remeasureCellDimensionIfBackingScaleChanged () -> Bool
    {
        guard window != nil, cellDimension != nil, sanitizedBackingScale() != cellDimensionBackingScale else {
            return false
        }
        cellDimension = computeFontDimensions()
        applyCellDimensionChange()
        return true
    }

    /// ``CellGeometry/baselineOffset(normalFont:cellHeight:)`` for this view's
    /// current font and cell geometry.
    var baselineOffset: CGFloat {
        let currentCellDimension: CellDimension? = cellDimension
        return CellGeometry.baselineOffset (normalFont: fontSet.normal,
                                            cellHeight: currentCellDimension?.height ?? 0)
    }

    func mapColor (color: Attribute.Color, isFg: Bool, isBold: Bool, useBrightColors: Bool = true) -> TTColor
    {
        // Reads terminal.ansiColors below; only reachable from Locked helpers.
        terminal.terminalLock.preconditionLocked()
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
                midx = ansi < 8 ? (Int (ansi) + (isBold ? 8 : 0)) : Int (ansi)
            } else {
                midx = collapseBrightColorsToBase && ansi > 7 ? (Int (ansi) - 8) : Int(ansi)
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



    // Clears the cached state for colors and triggers a full display
    func colorsChanged ()
    {
        withTerminal { _ in
            colorsChangedLocked()
        }
    }

    func colorsChangedLocked ()
    {
        urlAttributes = [:]
        attributes = [:]
        terminal.terminalLock.preconditionLocked()
        // Refresh the mirror while we hold the terminal lock; every
        // reverseColors change funnels through here via colorChanged.
        // (terminalLock -> viewStateLock is the sanctioned lock order.)
        setReverseColorsActive(terminal.reverseColors)
        coreGraphicsRenderCache.clearColors()

#if os(macOS)
        updateBackingLayerBackground()
#else
        if reverseColorsActiveValue() {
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
        frameDriver.markDirty()
    }

    func colorsChangedOnMain ()
    {
        // May be queued from a callback fired during Terminal.init, before
        // the constructing thread finished assigning `terminal`.
        guard terminal != nil else { return }
        withTerminal { _ in
            colorsChangedLocked()
        }
    }

    @MainActor
    func setupTextBlinking() {
        guard textBlinkObservers.isEmpty else { return }
#if os(macOS)
        textBlinkApplicationActive = NSApplication.shared.isActive
        let appCenter = NotificationCenter.default
        let becameActive = appCenter.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                                  object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.textBlinkApplicationActive = true
                self?.updateTextBlinkLifecycle()
            }
        }
        let resignedActive = appCenter.addObserver(forName: NSApplication.willResignActiveNotification,
                                                    object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.textBlinkApplicationActive = false
                self?.updateTextBlinkLifecycle()
            }
        }
        textBlinkObservers.append((appCenter, becameActive))
        textBlinkObservers.append((appCenter, resignedActive))

        let workspaceCenter = NSWorkspace.shared.notificationCenter
        let accessibilityChanged = workspaceCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.updateTextBlinkLifecycle()
                }
            }
        textBlinkObservers.append((workspaceCenter, accessibilityChanged))
#else
        textBlinkApplicationActive = UIApplication.shared.applicationState == .active
        let center = NotificationCenter.default
        let becameActive = center.addObserver(forName: UIApplication.didBecomeActiveNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.textBlinkApplicationActive = true
                self?.updateTextBlinkLifecycle()
            }
        }
        let resignedActive = center.addObserver(forName: UIApplication.willResignActiveNotification,
                                                 object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.textBlinkApplicationActive = false
                self?.updateTextBlinkLifecycle()
            }
        }
        let motionChanged = center.addObserver(
            forName: UIAccessibility.reduceMotionStatusDidChangeNotification,
            object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.updateTextBlinkLifecycle()
                }
            }
        textBlinkObservers.append((center, becameActive))
        textBlinkObservers.append((center, resignedActive))
        textBlinkObservers.append((center, motionChanged))
#endif
        updateTextBlinkLifecycle()
    }

    @MainActor
    func stopTextBlinking() {
        textBlinkTimer?.invalidate()
        textBlinkTimer = nil
        textBlinkVisible = true
        for (center, observer) in textBlinkObservers {
            center.removeObserver(observer)
        }
        textBlinkObservers.removeAll()
    }

    @MainActor
    private var textBlinkMotionReduced: Bool {
#if os(macOS)
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
#else
        UIAccessibility.isReduceMotionEnabled
#endif
    }

    private func visibleBlinkRowsLocked(_ terminal: Terminal) -> [Int] {
        terminal.terminalLock.preconditionLocked()
        let buffer = terminal.displayBuffer
        guard !buffer.lines.isEmpty else { return [] }
        let first = max(0, buffer.yDisp)
        let last = min(buffer.lines.count, first + buffer.rows)
        guard first < last else { return [] }
        var result: [Int] = []
        for row in first..<last {
            let line = buffer.lines[row]
            for column in 0..<buffer.cols where line.packedAttribute(at: column).style.contains(.blink) {
                result.append(row)
                break
            }
        }
        return result
    }

    func visibleBlinkRows() -> [Int] {
        guard terminal != nil else { return [] }
        return withTerminal { terminal in
            visibleBlinkRowsLocked(terminal)
        }
    }

    /// Walks the snapshot for rows carrying blinking text.
    ///
    /// Called from frame preparation, which means it can run on the render
    /// loop. Its result is published to `lastBlinkRows` so the blink timer,
    /// which runs on main, never has to touch the snapshot itself.
    /// The blinking rows the last prepared frame found. Safe on any thread.
    func publishedBlinkRows() -> [Int] {
        renderOwner.mailbox.currentBlinkRows()
    }

    @MainActor
    func updateTextBlinkLifecycle(blinkRows suppliedBlinkRows: [Int]? = nil) {
        let blinkRows: [Int]
        if let suppliedBlinkRows {
            blinkRows = suppliedBlinkRows
        } else {
            blinkRows = visibleBlinkRows()
        }
        let canBlink = window != nil && textBlinkApplicationActive
            && !textBlinkMotionReduced && !blinkRows.isEmpty
        guard canBlink else {
            textBlinkTimer?.invalidate()
            textBlinkTimer = nil
            if !textBlinkVisible {
                textBlinkVisible = true
                if suppliedBlinkRows == nil {
                    invalidateTextBlinkRows(blinkRows)
                }
            }
            return
        }
        guard textBlinkTimer == nil else { return }
        textBlinkVisible = true
        let timer = Timer(timeInterval: 0.7, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.textBlinkVisible.toggle()
                // The published copy, not the snapshot: this fires on main,
                // and the render loop may be mid-frame inside the snapshot.
                self.invalidateTextBlinkRows(self.publishedBlinkRows())
            }
        }
        textBlinkTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    @MainActor
    func setTextBlinkVisibleForTesting(_ visible: Bool) {
        textBlinkTimer?.invalidate()
        textBlinkTimer = nil
        textBlinkVisible = visible
        withTerminal { terminal in
            let buffer = terminal.displayBuffer
            for row in visibleBlinkRowsLocked(terminal) {
                terminal.updateRange(borrowing: buffer, row - buffer.yDisp)
            }
        }
    }

    private func invalidateTextBlinkRows(_ absoluteRows: [Int]) {
        withTerminal { terminal in
            let buffer = terminal.displayBuffer
            for row in absoluteRows {
                terminal.updateRange(borrowing: buffer, row - buffer.yDisp)
            }
        }
        frameDriver.markDirty()
    }
    
    public nonisolated func hostCurrentDirectoryUpdated (source: Terminal)
    {
        let directory = source.hostCurrentDirectory
        onMain { [weak self] in
            guard let self else { return }
#if os(macOS)
            self.refreshPreviewUrl()
#endif
            self.terminalDelegate?.hostCurrentDirectoryUpdate(source: self, directory: directory)
#if os(macOS)
            self.refreshPointer()
#endif
        }
    }

    public nonisolated func hostCurrentDocumentUpdated (source: Terminal)
    {
        let _ = source.hostCurrentDocument
    }

    
    /// Installs the new colors as the default colors and recomputes the
    /// current and ansi palette.   This installs both the colors into the terminal
    /// engine and updates the UI accordingly.
    /// 
    /// - Parameter colors: this should be an array of 16 values that correspond to the 16 ANSI colors,
    /// if the array does not contain 16 elements, it will not do anything
    public func installColors (_ colors: [Color])
    {
        withTerminal { terminal in
            terminal.installPalette(colors: colors)
            self.colors = Array(repeating: nil, count: 256)
            self.colorsChangedLocked()
        }
    }
    
    public nonisolated func colorChanged (source: Terminal, idx: Int?)
    {
        // Fires under the terminal lock. Mirror reverseColors synchronously so
        // draw paths (and callers that assert right after feed returns) see
        // the DECSCNM flip without waiting for the main-queue hop.
        setReverseColorsActive(source.reverseColors)
        let index = idx
        onMain { [weak self] in
            guard let self else { return }
            if let index {
                self.colors [index] = nil
            } else {
                self.colors = Array(repeating: nil, count: 256)
            }
            self.colorsChangedOnMain()
        }
    }

    public nonisolated func synchronizedOutputChanged (source: Terminal, active: Bool)
    {
        // Only deactivation needs a repaint/notification: while the flag is
        // set the renderers keep showing the last frame on purpose.
        guard !active else { return }
        source.terminalLock.preconditionLocked()
        let displayBuffer = source.displayBuffer
        let position: Double
        if source.isDisplayBufferAlternate || displayBuffer.yDisp <= 0 {
            position = 0
        } else {
            let maxScrollback = displayBuffer.lines.count - displayBuffer.rows
            position = displayBuffer.yDisp >= maxScrollback
                ? 1
                : Double(displayBuffer.yDisp) / Double(maxScrollback)
        }
        // A program that wraps each frame in 2026 ends it thousands of times
        // a second. Record only the latest position: the frame driver applies
        // it once, at its next tick (applyPendingViewUpdates).
        crossThreadState.withLock { $0.pendingSyncEndScrollPosition = position }
        frameSignal.requestViewUpdate()
    }

    public nonisolated func kittyGraphicsAnimationFrameChanged (source: Terminal)
    {
        frameSignal.markDirty()
    }

    /// Applies the changes the parse thread recorded for the main actor since
    /// the last call. The frame driver calls this before it draws.
    func applyPendingViewUpdates ()
    {
        let (position, cursorStyle, cursorColor) = crossThreadState.withLock { state in
            let pending = (state.pendingSyncEndScrollPosition, state.pendingCursorStyle,
                           state.pendingCursorColor)
            state.pendingSyncEndScrollPosition = nil
            state.pendingCursorStyle = nil
            state.pendingCursorColor = nil
            return pending
        }
        if let cursorStyle {
            caretView?.style = cursorStyle
            updateCaretView()
        }
        switch cursorColor {
        case .color(let color):
            cursorColorIsDefault = false
            caretColor = TTColor.make(color: color)
        case .reset:
            if let caretView {
                cursorColorIsDefault = true
                caretView.caretColor = caretView.defaultCaretColor
            }
        case nil:
            break
        }
        if let position {
#if os(macOS)
            // A view update comes with a dirty mark, so a frame follows and
            // reads the scroller's state. `updateScroller()` would mark the
            // driver dirty again, for one more frame with nothing new.
            if terminal != nil {
                renderOwner.mailbox.requestScrollerUpdate()
            }
#else
            updateScroller()
#endif
            terminalDelegate?.scrolled(source: self, position: position)
        }
    }

    public nonisolated func setBackgroundColor(source: Terminal, color: Color) {
        let nativeColor = TTColor.make(color: color)
#if !os(macOS)
        // Native setters already run on the main thread. Apply their callback
        // before settingBg is reset, so an RGB-only echo cannot replace .clear.
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                self.setNativeBackgroundColorFromTerminal(nativeColor)
            }
            // The callback can hold the terminal lock. Refresh colors later.
            onMain { [weak self] in
                self?.colorsChangedOnMain()
            }
            return
        }
#endif
        onMain { [weak self] in
            guard let self else { return }
            self.setNativeBackgroundColorFromTerminal(nativeColor)
            self.colorsChangedOnMain()
        }
    }
    
    public nonisolated func setForegroundColor(source: Terminal, color: Color) {
        let nativeColor = TTColor.make(color: color)
        onMain { [weak self] in
            guard let self else { return }
            self.setNativeForegroundColorFromTerminal(nativeColor)
            self.colorsChangedOnMain()
        }
    }
    
    /// Implements TerminalDelegate's cursor color callback (OSC 12 / OSC 112).
    public nonisolated func setCursorColor(source: Terminal, color: Color?) {
        // Programs such as vim send OSC 112 many times a second. Record only
        // the latest color: the frame driver applies it once, at its next
        // tick (applyPendingViewUpdates), and draws after it.
        let pending: PendingCursorColor = color.map { .color($0) } ?? .reset
        crossThreadState.withLock { $0.pendingCursorColor = pending }
        frameSignal.requestViewUpdate()
    }

    public nonisolated func getColors (source: Terminal) -> (foreground: Color, background: Color)
    {
        cachedNativeColorsValue() ?? (source.foregroundColor, source.backgroundColor)
    }

    public nonisolated func notify(source: Terminal, title: String, body: String)
    {
        let capturedTitle = title
        let capturedBody = body
        onMain { [weak self] in
            guard let self, self.uiShutdownState == .active else { return }
            self.terminalDelegate?.notification(source: self, title: capturedTitle, body: capturedBody)
        }
    }

    // MARK: Progress reports (OSC 9;4)

    /// Applies a report to the bar and tells the host.
    ///
    /// Nothing reaches the host once the view is closing: a report the parser
    /// queued before ``updateUiClosed()``, or one the process writes after it,
    /// would land after the removal the close sent and leave the host busy for
    /// a session that is gone. A removal is passed on only while a report is
    /// live, so the host hears each report end once, and never an end it did
    /// not hear start: some shell integrations send `9;4;0` at every prompt.
    @MainActor
    func handleProgressReport(_ report: Terminal.ProgressReport) {
        guard uiShutdownState == .active else { return }
        if report.state == .remove {
            let wasLive = currentProgressReport != nil
            clearProgressReport()
            guard wasLive else { return }
        } else {
            currentProgressReport = report
            progressBarView?.apply(state: report.state, progress: report.progress)
            resetProgressReportTimer()
        }
        terminalDelegate?.progressReport(source: self, report: report)
    }

    /// Ends the live OSC 9;4 report, and tells the host with a removal.
    /// Nothing happens when no report is live.
    ///
    /// The view calls it when the silence timer runs out, and
    /// ``LocalProcessTerminalView`` calls it when its process exits. A host
    /// that runs its own session, an SSH connection or its own
    /// ``LocalProcess``, calls it when that session ends, since a program
    /// that goes away mid-report never sends its removal.
    ///
    /// It also works while ``updateUiClosed()`` waits for the GPU to finish,
    /// so a host is not left busy until that close is retried.
    @MainActor
    public func endProgressReport() {
        guard uiShutdownState != .stopped, currentProgressReport != nil else { return }
        clearProgressReport()
        terminalDelegate?.progressReport(source: self, report: Terminal.ProgressReport(state: .remove, progress: nil))
    }

    @MainActor
    func clearProgressReport() {
        cancelProgressReportTimer()
        currentProgressReport = nil
        progressBarView?.apply(state: .remove, progress: nil)
    }

    /// Clears the report while the view is stopping, and says whether the host
    /// is owed its removal. ``updateUiClosed()`` sends it once the view has
    /// stopped, so a host that closes the session when it hears the removal
    /// finds the teardown finished, and its own ``updateUiClosed()`` returns
    /// at once.
    @MainActor
    func shutdownProgressReport() -> Bool {
        let owed = currentProgressReport != nil
        clearProgressReport()
        return owed
    }

    /// The removal owed for a report that was live when the view closed.
    @MainActor
    func reportClosedProgressRemoval() {
        terminalDelegate?.progressReport(source: self, report: Terminal.ProgressReport(state: .remove, progress: nil))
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
        if case .ansi256(let code) = fg, code > 7, !useBrightColors, collapseBrightColorsToBase {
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
        fgColor = fgColor.withContrast (atLeast: minimumContrastRatio, against: bgColor)
        var nsattr: [NSAttributedString.Key:Any] = [
            .font: tf,
            .foregroundColor: fgColor,
            .backgroundColor: bgColor
        ]
        if flags.contains (.underline) {
            let underlineColor = attribute.underlineColor.map {
                mapColor(color: $0, isFg: true, isBold: false, useBrightColors: useBrightColors)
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
            nsattr [.underlineColor] = linkUnderlineColor ?? fgColor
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




    //
    // Helper used by buildAttributedString to construct segments.
    //
    struct ViewLineSegmentBuilder {
        let column: Int
        let columnWidth: Int
        private var attributedString = NSMutableAttributedString()
        private var characterCount: Int = 0
        private var utf16ToCellOrdinal: [Int] = []
        private var cellCount: Int = 0

        init(column: Int, columnWidth: Int) {
            self.column = column
            self.columnWidth = columnWidth
        }
        
        var isEmpty: Bool {
            characterCount == 0
        }
        
        /// Appends a batch of text; `cellUTF16Lengths` holds one entry per
        /// terminal cell in the batch (its text length in UTF-16 units).
        mutating func append(text: String, attributes: SnapshotTextAttributes,
                             cellUTF16Lengths: [Int]) {
            let location = attributedString.length
            let length = text.utf16.count
            let mutableString = attributedString as CFMutableAttributedString
            CFAttributedStringReplaceString(
                mutableString,
                CFRange(location: location, length: 0),
                text as CFString)
            if length > 0 {
                CFAttributedStringSetAttributes(
                    mutableString,
                    CFRange(location: location, length: length),
                    attributes.objectiveC as CFDictionary,
                    true)
            }
            characterCount += 1
            for length in cellUTF16Lengths {
                let units = max(1, length)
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
            return ViewLineSegment(column: column, columnWidth: columnWidth, characterCount: characterCount, attributedString: attributedString, utf16ToCellOrdinal: utf16ToCellOrdinal)
        }
    }
    
    //
    // Given a line of text with attributes, returns column-aware segments that can be drawn later.
    //
    func buildAttributedStringLocked (row: Int, line: BufferLine, cols: Int) -> ViewLineInfo
    {
        terminal.terminalLock.preconditionLocked()
        let snapshotRow = TerminalSnapshot.Row(source: line, borrowing: true)
        snapshotRow.sourceGeneration = line.generation
        snapshotRow.bidiParagraphRevision = TerminalBidi.layoutRevision(
            row: row, buffer: terminal.displayBuffer,
            maximumRows: terminal.options.maximumBidiParagraphRows)
        snapshotRow.bidiLayout = TerminalBidi.layout(
            row: row, buffer: terminal.displayBuffer, cols: cols,
            terminal: terminal, font: fontSet.normal, hostPolicy: bidiHostPolicy)
        var column = 0
        while column < min(cols, line.count) {
            let cell = line.packedView(at: column)
            if !cell.isSimpleRune {
                let text = cell.getText()
                snapshotRow.resolvedCharacters[column] = text.first
                snapshotRow.resolvedText[column] = text
            }
            column += max(1, Int(cell.width))
        }
        let liveStyle = SnapshotStyle(
            selectionActive: selection?.active == true,
            selectionStart: selection?.start ?? Position(col: 0, row: 0),
            selectionEnd: selection?.end ?? Position(col: 0, row: 0),
            selectionIsBlock: selection?.isBlock == true,
            selectionExclusiveEnd: selection?.usesExclusiveEnd == true,
            linkHighlightRange: linkHighlightRange,
            linkHighlightMode: linkHighlightMode,
            commandActive: commandActive,
            textBlinkVisible: textBlinkVisible)
        let context = SnapshotRenderContext(viewState: FrameViewState(view: self),
                                            style: liveStyle,
                                            ansiColors: terminal.ansiColors, cols: cols,
                                            rows: terminal.rows)
        var result = textBuilder.buildAttributedString(row: snapshotRow, absoluteRow: row,
                                                       context: context)
        result.images = line.images
        return result
    }
    // The payload contains terminal data expected to be in the form:
    // "k=v:k2=v2;URL"
    func urlAndParamsFrom(payload: String) -> (String, [String:String])?
    {
        // Only the first ";" is a separator: the URL itself can contain more.
        let split = payload.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false)
        // An empty URI is not a link.
        if split.count > 1 && !split[1].isEmpty {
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
        withTerminal { _ in
            payloadStringLocked(at: position)
        }
    }

    func payloadStringLocked(at position: Position) -> String?
    {
        terminal.terminalLock.preconditionLocked()
        guard terminal.enableOsc8Hyperlinks else { return nil }
        let buffer = terminal.displayBuffer
        guard position.row >= 0 && position.row < buffer.lines.count else {
            return nil
        }
        let line = buffer.lines[position.row]
        let maxCol = max(0, min(terminal.cols - 1, line.count - 1))
        let col = max(0, min(position.col, maxCol))
        let cell = line.packedView(at: col)
        if let payload = cell.getPayload() as? String {
            return payload
        }
        if cell.code == 0 && col > 0 && line.packedWidth(at: col - 1) == 2 {
            let base = line.packedView(at: col - 1)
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
        withTerminal { _ in
            invalidateLinkHighlightRowLocked(bufferRow)
        }
    }

    func invalidateLinkHighlightRowLocked(_ bufferRow: Int)
    {
        terminal.terminalLock.preconditionLocked()
        let displayBuffer = terminal.displayBuffer
        let screenRow = bufferRow - displayBuffer.yDisp
        guard screenRow >= 0 && screenRow < terminal.rows else {
            return
        }
        terminal.updateRange(borrowing: displayBuffer, screenRow)
    }

    func linkVisibleForClick(match: Terminal.LinkMatch, hasCommandModifier: Bool) -> Bool
    {
        // The implicit links that `underlineDetectedLinks` underlines.
        let isUnderlined = { [self] in
            match.isExplicit ||
                (underlineDetectedLinks && terminal.isImplicitURL(match, in: terminal.displayBuffer))
        }
        switch linkHighlightMode {
        case .always:
            return isUnderlined()
        case .alwaysWithModifier:
            return hasCommandModifier && isUnderlined()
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
        case .always:
            // Without `underlineDetectedLinks` only an explicit match qualifies.
            return underlineDetectedLinks
        case .alwaysWithModifier:
            return underlineDetectedLinks && hasCommandModifier
        case .hover:
            return linkHighlightRange != nil
        case .hoverWithModifier:
            return hasCommandModifier && linkHighlightRange != nil
        }
    }

    func linkForClick(at position: Position, hasCommandModifier: Bool) -> (link: String, params: [String:String], isExplicit: Bool)?
    {
        withTerminal { _ in
            linkForClickLocked(at: position, hasCommandModifier: hasCommandModifier)
        }
    }

    func linkForClickLocked(at position: Position, hasCommandModifier: Bool) -> (link: String, params: [String:String], isExplicit: Bool)?
    {
        terminal.terminalLock.preconditionLocked()
        var implicitAllowed = implicitLinkCouldBeVisible(hasCommandModifier: hasCommandModifier)
        if implicitAllowed, linkHighlightMode == .always || linkHighlightMode == .alwaysWithModifier {
            // In these modes only an underlined URL qualifies, and a line over
            // the cell limit has none. Test the limit before the search: the
            // pointer calls this on each move, and the search reads the full line.
            implicitAllowed = terminal.implicitURLLineRows(containing: position.row, in: terminal.displayBuffer) != nil
        }
        let mode: Terminal.LinkLookupMode = implicitAllowed ? .explicitAndImplicit : .explicitOnly
        guard let match = terminal.linkMatch(at: .buffer(position), mode: mode) else {
            return nil
        }
        guard linkVisibleForClick(match: match, hasCommandModifier: hasCommandModifier) else {
            return nil
        }
        return resolvedLinkLocked(match: match, at: position)
    }

    /// The link at a buffer position, explicit or implicit. It ignores the
    /// highlight mode, the hover state and the modifier keys.
    func linkAtPositionLocked(_ position: Position) -> (link: String, params: [String:String], isExplicit: Bool)?
    {
        terminal.terminalLock.preconditionLocked()
        guard let match = terminal.linkMatch(at: .buffer(position), mode: .explicitAndImplicit) else {
            return nil
        }
        return resolvedLinkLocked(match: match, at: position)
    }

    /// Gives the target and the OSC 8 parameters of a match.
    func resolvedLinkLocked(match: Terminal.LinkMatch, at position: Position) -> (link: String, params: [String:String], isExplicit: Bool)
    {
        if match.isExplicit,
           let payload = payloadStringLocked(at: position),
           let (url, params) = urlAndParamsFrom(payload: payload) {
            return (url, params, true)
        }
        return (match.text, [:], match.isExplicit)
    }
    
    /// Returns the selection range for the specified row, if any.
    func selectedColumnsRange(row: Int, cols: Int) -> Range<Int>? {
        terminal.terminalLock.preconditionLocked()
        guard let selection = self.selection, selection.active else {
            return nil
        }
        return selection.selectedColumnsRange(row: row, cols: cols)
    }
    

}

// MARK: - Core Graphics snapshot painter
//
// Everything below reads only the snapshot and `CoreGraphicsPaintHost`, so
// that `TerminalView` and `TerminalRenderView` paint with the same code.
extension CoreGraphicsPaintHost {
    /// Computes how to center `glyph` within its `columnWidth`-cell slot (and
    /// scale it down if its ink overflows). Returns ``GlyphSlotFit/identity`` for
    /// ordinary single-cell glyphs, so Latin text in a monospace font is rendered
    /// exactly as before and the hot path stays untouched. Shared by the
    /// CoreGraphics and Metal glyph renderers so they stay pixel-consistent.
    func glyphSlotFit (font: CTFont, glyph: CGGlyph, columnWidth: Int) -> GlyphSlotFit
    {
        let currentCellDimension: TerminalView.CellDimension? = cellDimension
        guard let currentCellDimension else { return .identity }
        return GlyphSlotFit.calculate(font: font, glyph: glyph,
                                      columnWidth: columnWidth,
                                      cellDimension: currentCellDimension,
                                      normalFont: fontSet.normal)
    }

    /// ``GlyphSlotFit/fitFallbackToCell(metrics:cellWidth:renderingScale:)``
    /// in point space, for the CoreGraphics draw path and the caret.
    func fallbackGlyphFit (font: CTFont, glyph: CGGlyph) -> GlyphSlotFit
    {
        let currentCellDimension: TerminalView.CellDimension? = cellDimension
        guard let currentCellDimension else { return .identity }
        return GlyphSlotFit.fitFallbackToCell(metrics: GlyphMetrics.measure(font: font, glyph: glyph),
                                              cellWidth: currentCellDimension.width,
                                              renderingScale: 1)
    }

    /// True when `font` is one of the view's primary fonts (including an
    /// un-cascaded primary face resolved from a styled face's cascade); false
    /// for a font CoreText substituted from a fallback cascade.
    func isPrimaryFont (_ font: CTFont) -> Bool
    {
        FontCascade.isPrimaryFace(
            font,
            normal: fontSet.normal as CTFont,
            bold: fontSet.bold as CTFont,
            italic: fontSet.italic as CTFont,
            boldItalic: fontSet.boldItalic as CTFont,
            unCascadedPrimaryFaces: fontSet.unCascadedPrimaryFaces)
    }

    /// Policy-aware variant for host glyph-fallback runs: applies the run's
    /// ``TerminalGlyphPlacementPolicy`` to one- and multi-column glyphs. Point
    /// space, like the CoreGraphics draw path that calls it.
    func glyphSlotFit (font: CTFont, glyph: CGGlyph, columnWidth: Int,
                       policy: TerminalGlyphPlacementPolicy) -> GlyphSlotFit
    {
        let currentCellDimension: TerminalView.CellDimension? = cellDimension
        guard let currentCellDimension else { return .identity }
        let normalFont = fontSet.normal
        let metrics = GlyphMetrics.measure(font: font, glyph: glyph)
        let baselineFromBottom = CellGeometry.baselineOffset(
            normalFont: normalFont, cellHeight: currentCellDimension.height)
        return GlyphSlotFit.calculate(metrics: metrics,
                                      policy: policy,
                                      columnWidth: columnWidth,
                                      cellDimension: currentCellDimension,
                                      baselineFromBottom: baselineFromBottom,
                                      iconHeight: CTFontGetAscent(normalFont),
                                      renderingScale: 1)
    }

    nonisolated private func kittyImageFromRgba(bytes: [UInt8], width: Int, height: Int) -> TTImage? {
        let rgbColorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue:
            CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.last.rawValue)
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

    /// Draws a Kitty image upright in the bottom-left coordinates of `drawTerminalContents`.
    nonisolated private func drawKittyImage(_ image: TTImage, in rect: CGRect, context: CGContext) {
        #if os(iOS) || os(visionOS)
        // UIImage draws for a top-left origin, so undo the view's flip around the image.
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: 0, y: rect.minY + rect.maxY)
        context.scaleBy(x: 1, y: -1)
        #endif
        image.draw(in: rect)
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
    
    /// Draws underline and strikethrough: one `cellWidth` stroke per position.
    func drawRunAttributes(_ attributes: [NSAttributedString.Key : Any], glyphPositions positions: [CGPoint], cellWidth: CGFloat, in currentContext: CGContext) {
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
            currentContext.setStrokeColor(coreGraphicsRenderCache.cgColor(for: underlineColor))

            for p in positions {
                let start = p.applying(.init(translationX: 0, y: underlinePosition))
                let end = p.applying(.init(translationX: cellWidth, y: underlinePosition))
                switch underlineStyle {
                case .none:
                    break
                case .double:
                    strokePatternedLine(from: start, to: end, thickness: underlineThickness, style: .single)
                    let offset = underlineThickness + 1
                    let start2 = p.applying(.init(translationX: 0, y: underlinePosition - offset))
                    let end2 = p.applying(.init(translationX: cellWidth, y: underlinePosition - offset))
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
            currentContext.setStrokeColor(coreGraphicsRenderCache.cgColor(for: strikeColor))

            for p in positions {
                let path = TTBezierPath()
                path.move(to: p.applying(.init(translationX: 0, y: strikePosition)))
                path.addLine(to: p.applying(.init(translationX: cellWidth, y: strikePosition)))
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
                    path2.addLine(to: p.applying(.init(translationX: cellWidth, y: strikePosition - offset)))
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
        let minThicknessPx = max(1, Int(round(scale)))
        let lineWidthPx = max(minThicknessPx,
                              Int(round(scale * fontSet.underlineThickness() * 1.35)))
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
                                   color: item.foregroundColor.cgColor,
                                   lineWidthPx: lineWidthPx * (renderMode == .doubledDown || renderMode == .doubledTop ? 2 : 1))
        }
    }

    
    // TODO: this should not render any lines outside the dirtyRect
    func drawTerminalContents (dirtyRect: TTRect, context: CGContext, bufferOffset: Int)
    {
        // The Core Graphics draw: glyph shaping and painting from the snapshot,
        // with no terminal lock held. The Metal path has its own Metal.Draw
        // signpost. Without this interval a main-thread stall cannot be
        // attributed, because the frame tick and the lock are both far too
        // short to explain the stalls the baselines show.
        let drawInterval = Profiling.begin(.frameDraw)
        defer { drawInterval.end() }
        didDrawCoreGraphicsFrame()

        guard let viewState = captureFrameViewState() else { return }
        let kittyCellWidth = cellDimension.width
        let kittyCellHeight = cellDimension.height
        let kittyBackingScale = backingScaleFactor()
        withSnapshotForDrawing(viewState: viewState) { snapshot, renderContext in
        let yOffset = renderContext.baselineOffset
        #if os(macOS)
        let renderBufferOffset = snapshot.yDisp
        #else
        let renderBufferOffset = bufferOffset
        #endif
        let frameCellHeight = cellDimension.height

        func calcLineOffset (forRow: Int) -> CGFloat {
            frameCellHeight * CGFloat (forRow-renderBufferOffset+1)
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
        let firstRow = firstPaintedRow(snapshot: snapshot)
        let lastRow = firstRow + Int(ceil(bounds.height / cellHeight))
        #else
        // On Mac, we are drawing the terminal buffer
        let cellHeight = cellDimension.height
        let boundsMaxY = bounds.maxY
        let firstRow = snapshot.yDisp+Int ((boundsMaxY-dirtyRect.maxY)/cellHeight)
        let lastRow = snapshot.yDisp+Int((boundsMaxY-dirtyRect.minY)/cellHeight)
        #endif

        let kittyRenderSnapshot = snapshot.kitty.renderSnapshot
        let kittyProtocolScaleX = (kittyRenderSnapshot.cellWidth > 0 && kittyCellWidth > 0)
            ? CGFloat(kittyRenderSnapshot.cellWidth) / kittyCellWidth
            : kittyBackingScale
        let kittyProtocolScaleY = (kittyRenderSnapshot.cellHeight > 0 && kittyCellHeight > 0)
            ? CGFloat(kittyRenderSnapshot.cellHeight) / kittyCellHeight
            : kittyBackingScale
        // Most frames carry no image at all. Everything below - the grouping
        // dictionary, the live-key set, and the three per-row placement passes -
        // produces nothing in that case, so it is all behind this one test.
        let hasKittyPlacements = !kittyRenderSnapshot.placements.isEmpty
        let virtualPlacementsByImageId: [UInt32: [KittyGraphicsRenderPlacement]]
        if hasKittyPlacements {
            virtualPlacementsByImageId = Dictionary(
                grouping: kittyRenderSnapshot.placements.filter(\.isVirtual),
                by: \.imageId)

            // Drop the crops that this snapshot can no longer use - a removed
            // placement, a new animation frame, a new visible source rectangle -
            // and keep the rest for the placements this pass does not repaint.
            var liveKittyImageKeys = Set<KittyPlacementImageKey>()
            liveKittyImageKeys.reserveCapacity(kittyRenderSnapshot.placements.count)
            for placement in kittyRenderSnapshot.placements {
                guard let image = kittyRenderSnapshot.imagesById[placement.imageId] else { continue }
                liveKittyImageKeys.insert(KittyPlacementImageKey(
                    token: placement.token,
                    contentGeneration: image.contentGeneration,
                    source: placement.visibleSource))
            }
            kittyPlacementImageCache.withLock { cache in
                if cache.contains(where: { !liveKittyImageKeys.contains($0.key) }) {
                    cache = cache.filter { liveKittyImageKeys.contains($0.key) }
                }
            }
        } else {
            virtualPlacementsByImageId = [:]
            // No placement survives, so no crop can be reused. The sweep still
            // has to run once to release the last frame's crops.
            kittyPlacementImageCache.withLock { cache in
                if !cache.isEmpty {
                    cache.removeAll()
                }
            }
        }

        func kittyRenderImage(_ placement: KittyGraphicsRenderPlacement) -> TTImage? {
            guard let image = kittyRenderSnapshot.imagesById[placement.imageId] else {
                return nil
            }
            let source = placement.visibleSource
            let key = KittyPlacementImageKey(
                token: placement.token,
                contentGeneration: image.contentGeneration,
                source: source)
            if let cached = kittyPlacementImageCache.withLock({ $0[key] }) { return cached }
            var rgba = [UInt8]()
            rgba.reserveCapacity(source.width * source.height * 4)
            for row in source.y..<(source.y + source.height) {
                let start = (row * image.width + source.x) * 4
                let end = start + source.width * 4
                rgba.append(contentsOf: image.rgba[start..<end])
            }
            guard let decoded = kittyImageFromRgba(
                bytes: rgba, width: source.width, height: source.height) else { return nil }
            kittyPlacementImageCache.withLock { $0[key] = decoded }
            return decoded
        }

        func drawKittyPlacements(
            onScreenRow screenRow: Int,
            lineOrigin: CGPoint,
            layer: KittyGraphicsRenderLayer
        ) {
            let lineRect = CGRect(
                x: 0, y: lineOrigin.y,
                width: CGFloat(snapshot.cols) * kittyCellWidth,
                height: kittyCellHeight)
            for placement in kittyRenderSnapshot.placements where !placement.isVirtual {
                guard KittyGraphicsRenderLayer(zIndex: placement.zIndex) == layer else {
                    continue
                }
                let geometry = placement.geometry
                let rowEndAdd = geometry.row.addingReportingOverflow(geometry.rows)
                let rowEnd = rowEndAdd.overflow ? Int.max : rowEndAdd.partialValue
                guard screenRow >= geometry.row,
                      screenRow < rowEnd,
                      let image = kittyRenderImage(placement) else { continue }
                let offsetX = CGFloat(placement.pixelOffsetX) / kittyProtocolScaleX
                let offsetY = CGFloat(placement.pixelOffsetY) / kittyProtocolScaleY
                let destWidth = placement.pixelWidth > 0
                    ? CGFloat(placement.pixelWidth) / kittyProtocolScaleX
                    : max(0, CGFloat(geometry.columns) * kittyCellWidth - offsetX)
                let destHeight = placement.pixelHeight > 0
                    ? CGFloat(placement.pixelHeight) / kittyProtocolScaleY
                    : max(0, CGFloat(geometry.rows) * kittyCellHeight - offsetY)
                let placementTopY = lineOrigin.y + CGFloat(screenRow - geometry.row + 1) * kittyCellHeight
                let rect = CGRect(
                    x: CGFloat(geometry.column) * kittyCellWidth + offsetX,
                    y: placementTopY - offsetY - destHeight,
                    width: destWidth,
                    height: destHeight)
                guard rect.origin.x.isFinite, rect.origin.y.isFinite,
                      rect.width.isFinite, rect.height.isFinite,
                      rect.width > 0, rect.height > 0 else { continue }
                context.saveGState()
                context.clip(to: lineRect)
                drawKittyImage(image, in: rect, context: context)
                context.restoreGState()
            }
        }

        #if os(macOS)
        // Clear the invalidated region before painting. We fill only cells that carry
        // an explicit background; default-background cells rely on transparent backing-
        // store pixels showing the layer's background color. AppKit clears the backing
        // store only on a full-view redraw, so a partial repaint (a restricted DECSTBM
        // scroll region, line insert/delete) otherwise keeps stale glyphs/backgrounds.
        // Clear to transparent — not fill — so a translucent background is preserved.
        context.clear(dirtyRect)
        if renderContext.translucentCellBackgroundAlpha != nil {
            // Translucent cell backgrounds: the layer stays clear (see
            // updateBackingLayerBackground) and the default background is
            // painted here, so the explicit fills below can replace it.
            context.setFillColor(coreGraphicsRenderCache.cgColor(for: renderContext.effectiveBackgroundColor))
            context.fill(dirtyRect)
        }
        #endif

        // Rows can be negative: an external frame can use any increasing
        // line numbering. `row(atAbsolute:)` skips rows outside the snapshot.
        for row in firstRow...lastRow {
            guard let snapshotRow = snapshot.row(atAbsolute: row) else {
                continue
            }
            let renderMode = snapshotRow.line.renderMode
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
            let lineInfo = textBuilder.buildAttributedString(row: snapshotRow, absoluteRow: row,
                                                             context: renderContext)
            let rowBase = lineOrigin.y + cellDimension.height
            var otherImages: [SnapshotImage] = []
            if let images = lineInfo.images {
                for basicImage in images {
                    guard let image = basicImage as? SnapshotImage else {
                        continue
                    }
                    otherImages.append(image)
                }
            }

            // Pre-create CTLines and runs once per row to avoid duplicate
            // creation, and extract the attribute values both draw passes need
            // once per run: bridging the whole attribute dictionary per pass is
            // far more expensive than these keyed lookups.
            let runAttributeKeys = coreGraphicsRenderCache.runAttributeKeys
            let preparedSegments: [(segment: ViewLineSegment, ctLine: CTLine, runs: [PreparedRun])] =
                lineInfo.segments.compactMap { segment in
                    guard segment.attributedString.length > 0 else { return nil }
                    let ctLine = coreGraphicsRenderCache.line(for: segment.attributedString)
                    guard let ctRuns = CTLineGetGlyphRuns(ctLine) as? [CTRun] else { return nil }
                    let runs = ctRuns.map { run -> PreparedRun in
                        // Toll-free cast: no per-entry bridging.
                        let attrs = CTRunGetAttributes(run) as NSDictionary
                        let selectionBackground = attrs.object(
                            forKey: runAttributeKeys.selectionBackground) as? TTColor
                        return PreparedRun(
                            run: run,
                            font: attrs.object(forKey: runAttributeKeys.font) as? TTFont,
                            foregroundColor: attrs.object(
                                forKey: runAttributeKeys.foreground) as? TTColor,
                            backgroundColor: selectionBackground
                                ?? attrs.object(
                                    forKey: runAttributeKeys.background) as? TTColor,
                            hasExplicitBackground: selectionBackground != nil
                                || attrs.object(
                                    forKey: runAttributeKeys.explicitBackground) != nil,
                            glyphPolicy: attrs.object(
                                forKey: runAttributeKeys.glyphPolicy)
                                as? TerminalGlyphPlacementPolicy,
                            hasDecorations: attrs.object(
                                forKey: runAttributeKeys.underlineStyle) != nil
                                || attrs.object(
                                    forKey: runAttributeKeys.strikethroughStyle) != nil,
                            sourceCells: segment.cellOrdinals(in: CTRunGetStringRange(run)),
                            attributes: attrs)
                    }
                    return (segment, ctLine, runs)
                }

            if hasKittyPlacements {
                drawKittyPlacements(
                    onScreenRow: row - snapshot.yDisp,
                    lineOrigin: lineOrigin,
                    layer: .belowBackground)
            }

            // Background fill loop — uses cached CTLines
            context.saveGState()
            context.setShouldAntialias(false)
            context.setLineCap(.square)
            context.setLineWidth(0)
            if renderContext.translucentCellBackgroundAlpha != nil {
                // Translucent cell backgrounds replace the default background
                // painted above instead of compositing over it, so a cell ends
                // at the alpha it carries. Selection fills arrive already
                // composited over the default background.
                context.setBlendMode(.copy)
            }

            for prepared in preparedSegments {
                for preparedRun in prepared.runs {
                    // Runs carrying the default background are not filled: the
                    // view's layer background already paints that color, and
                    // filling it again would double-composite when the
                    // background is translucent (backgroundOpacity < 1)
                    if preparedRun.hasExplicitBackground,
                       let backgroundColor = preparedRun.backgroundColor {
                        let startColumn = prepared.segment.column
                            + preparedRun.sourceCells.lowerBound * prepared.segment.columnWidth
                        let endColumn = prepared.segment.column
                            + preparedRun.sourceCells.upperBound * prepared.segment.columnWidth
                        let columnSpan = max(0, endColumn - startColumn)
                        if columnSpan > 0 {
                            var rect = CGRect(
                                x: lineOrigin.x + (CGFloat(startColumn) * cellDimension.width),
                                y: lineOrigin.y,
                                width: CGFloat(columnSpan) * cellDimension.width,
                                height: cellDimension.height)

                            #if (lastLineExtends)
                            if (row-snapshot.yDisp) >= snapshot.rowCount - 1 {
                                let missing = frame.height - (cellDimension.height + CGFloat(row) + 1)
                                rect.size.height += missing
                                rect.origin.y -= missing
                            }
                            #endif

                            // The right margin beyond the last column needs no
                            // fill: the layer background paints it

                            context.setFillColor(coreGraphicsRenderCache.cgColor(for: backgroundColor))
                            context.fill(rect)
                        }
                    }
                }
            }

            context.restoreGState()

            if hasKittyPlacements {
                drawKittyPlacements(
                    onScreenRow: row - snapshot.yDisp,
                    lineOrigin: lineOrigin,
                    layer: .belowText)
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

                    // Glyphs are mapped to cells through their source UTF-16
                    // index, not their glyph index: a ligature covers several
                    // cells with one glyph, and combining marks put several
                    // glyphs in one cell. CoreText exposes the indices without
                    // a copy for plain runs; shaped runs need the copy.
                    let indicesPtr = CTRunGetStringIndicesPtr(run)
                    var copiedIndices: [CFIndex] = []
                    if indicesPtr == nil {
                        copiedIndices = [CFIndex](repeating: 0, count: runGlyphsCount)
                        CTRunGetStringIndices(run, CFRange(), &copiedIndices)
                    }
                    func cellOrdinal(ofGlyph i: Int) -> Int {
                        prepared.segment.cellOrdinal(forUTF16: indicesPtr?[i] ?? copiedIndices[i])
                    }

                    var positions = [CGPoint](repeating: .zero, count: runGlyphsCount)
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
                        let ordinal = cellOrdinal(ofGlyph: i)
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
                    context.setFillColor(
                        coreGraphicsRenderCache.cgColor(
                            for: preparedRun.foregroundColor ?? renderContext.effectiveForegroundColor))

                    // Center full-width (CJK) and substituted glyphs within their
                    // multi-cell slot instead of pinning them to the cell's left
                    // edge. `positions` stays grid-aligned; only
                    // `glyphPositions` is shifted/scaled.
                    let ctRunFont = runFont as CTFont
                    var glyphPositions = positions
                    var scaledFits: [GlyphSlotFit]? = nil
                    let glyphPolicy = preparedRun.glyphPolicy
                    // Single-cell glyphs are only fitted when CoreText took
                    // them from a fallback font, so primary-font text keeps
                    // the fast path.
                    let fitsFallbackGlyphs = glyphPolicy == nil
                        && prepared.segment.columnWidth == 1
                        && !isPrimaryFont(ctRunFont)
                    if glyphPolicy != nil || prepared.segment.columnWidth >= 2 || fitsFallbackGlyphs {
                        var computed = [GlyphSlotFit](repeating: .identity, count: runGlyphsCount)
                        var anyScaled = false
                        for i in 0..<runGlyphsCount {
                            let fit: GlyphSlotFit
                            if let glyphPolicy {
                                fit = glyphSlotFit(font: ctRunFont, glyph: runGlyphs[i],
                                                   columnWidth: prepared.segment.columnWidth,
                                                   policy: glyphPolicy)
                            } else if fitsFallbackGlyphs {
                                // Only a glyph that is alone in exactly one
                                // cell: combining marks stay on their base,
                                // and a conjunct keeps its multi-cell span.
                                let ordinal = cellOrdinal(ofGlyph: i)
                                let isAlone = (i == 0 || cellOrdinal(ofGlyph: i - 1) != ordinal)
                                    && (i + 1 < runGlyphsCount ? cellOrdinal(ofGlyph: i + 1)
                                                               : preparedRun.sourceCells.upperBound) == ordinal + 1
                                fit = isAlone ? fallbackGlyphFit(font: ctRunFont, glyph: runGlyphs[i]) : .identity
                            } else {
                                fit = glyphSlotFit(font: ctRunFont, glyph: runGlyphs[i], columnWidth: prepared.segment.columnWidth)
                            }
                            computed[i] = fit
                            glyphPositions[i].x += fit.dx
                            glyphPositions[i].y += fit.dy
                            if fit.scaleX != 1 || fit.scaleY != 1 { anyScaled = true }
                        }
                        if anyScaled { scaledFits = computed }
                    }

                    // Slot fitting and fractional view heights can place an
                    // otherwise cell-aligned glyph between device pixels.
                    // Rasterize at an integral origin, matching the Metal atlas.
                    for i in glyphPositions.indices {
                        glyphPositions[i] = CellGeometry.pixelAlignedGlyphOrigin(glyphPositions[i], in: context)
                    }

                    if let scaledFits {
                        // Rare path: at least one glyph is scaled and is drawn
                        // individually — uniform scales via a resized font,
                        // per-axis (stretch policy) scales via the CTM.
                        for i in 0..<runGlyphsCount {
                            let fit = scaledFits[i]
                            var g = runGlyphs[i]
                            var p = glyphPositions[i]
                            if fit.isUniform {
                                let s = fit.scale
                                let drawFont: CTFont = s == 1
                                    ? ctRunFont
                                    : CTFontCreateCopyWithAttributes(ctRunFont, CTFontGetSize(ctRunFont) * s, nil, nil)
                                CTFontDrawGlyphs(drawFont, &g, &p, 1, context)
                            } else {
                                context.saveGState()
                                context.translateBy(x: p.x, y: p.y)
                                context.scaleBy(x: fit.scaleX, y: fit.scaleY)
                                var origin = CGPoint.zero
                                CTFontDrawGlyphs(ctRunFont, &g, &origin, 1, context)
                                context.restoreGState()
                            }
                        }
                    } else {
                        CTFontDrawGlyphs(runFont, runGlyphs, &glyphPositions, glyphPositions.count, context)
                    }

                    // Draw other attributes, once per source cell (a ligature
                    // covers several cells, a wide cell several columns).
                    // The dictionary is only bridged for the rare decorated
                    // runs; undecorated runs skip the call entirely.
                    if preparedRun.hasDecorations {
                        let runAttributes = preparedRun.attributes as? [NSAttributedString.Key: Any] ?? [:]
                        let baselineY = lineOrigin.y + yOffset + coreTextPositions[0].y
                        let decorationPositions = preparedRun.sourceCells.map { ordinal in
                            CGPoint(x: lineOrigin.x + CGFloat(prepared.segment.column + ordinal * prepared.segment.columnWidth) * cellDimension.width,
                                    y: baselineY)
                        }
                        drawRunAttributes(runAttributes,
                                          glyphPositions: decorationPositions,
                                          cellWidth: ceil(CGFloat(prepared.segment.columnWidth) * cellDimension.width),
                                          in: context)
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
                        return record.geometry.columns > placeholder.placeholderCol &&
                            record.geometry.rows > placeholder.placeholderRow &&
                            record.geometry.columns > 0 &&
                            record.geometry.rows > 0
                    }) else {
                        continue
                    }
                    guard let image = kittyRenderImage(record) else {
                        continue
                    }

                    let offsetX = CGFloat(record.pixelOffsetX) / kittyProtocolScaleX
                    let offsetY = CGFloat(record.pixelOffsetY) / kittyProtocolScaleY
                    let placementOriginX = lineOrigin.x + CGFloat(placeholder.col - placeholder.placeholderCol) * cellDimension.width + offsetX
                    let placementTopY = lineOrigin.y + CGFloat(placeholder.placeholderRow) * cellDimension.height
                    let placementOriginY = placementTopY - CGFloat(record.geometry.rows - 1) * cellDimension.height - offsetY
                    let placementRect = CGRect(x: placementOriginX,
                                               y: placementOriginY,
                                               width: CGFloat(record.geometry.columns) * cellDimension.width,
                                               height: CGFloat(record.geometry.rows) * cellDimension.height)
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
                    drawKittyImage(image, in: imageRect, context: context)
                    context.restoreGState()
                }
            }

            if hasKittyPlacements {
                drawKittyPlacements(
                    onScreenRow: row - snapshot.yDisp,
                    lineOrigin: lineOrigin,
                    layer: .aboveText)
            }
            if !otherImages.isEmpty {
                for image in otherImages {
                    let col = image.col
                    let rect = CGRect(x: CGFloat (col) * cellDimension.width,
                                      y: rowBase - image.size.height,
                                      width: image.size.width,
                                      height: image.size.height)
                    if let cgImage = image.cgImage {
                        // The stripes are upright, and this context has the y axis up.
                        context.draw (cgImage, in: rect)
                    } else if let external = image.externalImage {
                        external.draw (in: rect)
                    }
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
        // Fills gaps at the end with the default terminal background. A
        // translucent background is already there: the layer paints it (or,
        // with translucent cell backgrounds, the fill at the top of this
        // draw), and filling it again would composite it twice.
        let box = CGRect (x: 0, y: 0, width: bounds.width, height: bounds.height.truncatingRemainder(dividingBy: cellHeight))
        if dirtyRect.intersects(box) && renderContext.effectiveBackgroundColor.cgColor.alpha >= 1 {
            renderContext.effectiveBackgroundColor.setFill()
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
            renderContext.effectiveBackgroundColor.setFill()
            context.fill ([inter])
        }
#endif
        
#if os(iOS) || os(visionOS)
        if snapshot.style.selectionActive {
            let start, end: Position

            @MainActor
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
                let size = SelectionService.selectionHandleKnobSize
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
            let sstart = snapshot.style.selectionStart
            let send = snapshot.style.selectionEnd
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
    }
    
}

extension TerminalView {
    /// What one prepared frame implies for the main thread.
    ///
    /// `PreparedFrame` stays in the render owner. Only its checked-Sendable
    /// `mainEffects` value crosses to the main actor. The cursor can therefore
    /// keep the framework values that the renderer needs.
    struct PreparedFrame {
        var mainEffects: MainFrameEffects
        var region: CGRect?
        var needsMetalDisplay: Bool
        var cursor: SnapshotCursor?
        /// Snapshot row count at prepare time, so placing the caret
        /// needs no second look at the snapshot.
        var cursorRowCount: Int

        init (region: CGRect?, rangeChanged: (start: Int, end: Int)?,
              notifyAccessibility: Bool, needsMetalDisplay: Bool,
              cursor: SnapshotCursor?, cursorRowCount: Int,
              scrollPosition: Double) {
            mainEffects = MainFrameEffects(
                rangeChanged: rangeChanged.map {
                    FrameChangedRange(start: $0.start, end: $0.end)
                },
                notifyAccessibility: notifyAccessibility,
                scrollPosition: scrollPosition)
            self.region = region
            self.needsMetalDisplay = needsMetalDisplay
            self.cursor = cursor
            self.cursorRowCount = cursorRowCount
        }

        var blinkRows: [Int] {
            get { mainEffects.blinkRows }
            set { mainEffects.blinkRows = newValue }
        }
        var resizedTo: (cols: Int, rows: Int)? {
            get {
                mainEffects.resizedTo.map { (cols: $0.cols, rows: $0.rows) }
            }
            set {
                mainEffects.resizedTo = newValue.map {
                    FrameTerminalSize(cols: $0.cols, rows: $0.rows)
                }
            }
        }
#if os(macOS)
        var scroller: ScrollerState? {
            get { mainEffects.scroller }
            set { mainEffects.scroller = newValue }
        }
#endif
    }

    /// Refreshes the terminal snapshot and submits one frame.
    ///
    /// Always runs on the main thread. When a render loop is active this does
    /// almost nothing: it captures the view state and hands the frame over
    /// (io-gaps.md G1, WO-F4).
    func frameTick ()
    {
        let tick = Profiling.begin(.frameTick)
        defer { tick.end() }
        guard let viewState = captureFrameViewState() else { return }
#if canImport(MetalKit)
        if usesRenderLoop {
            publishFrameViewState(viewState)
            renderLoop?.signal()
            return
        }
#endif
        guard let prepared = prepareFrame(viewState: viewState) else { return }
        applyFrameSideEffects(prepared.mainEffects)
        updateCursorPosition(from: prepared.cursor, rowCount: prepared.cursorRowCount)
        submitFrameDraw(prepared)
    }

    /// Captures what this frame needs from the view. Main thread only — this is
    /// the boundary the rest of the frame path is not allowed to cross.
    @MainActor
    func captureFrameViewState () -> FrameViewState?
    {
        guard terminal != nil else { return nil }
#if os(macOS)
        if urlPreview != nil && !enableOsc8Hyperlinks {
            removePreviewUrl()
        }
#endif
        return FrameViewState(view: self)
    }

    /// Hands the capture to the render loop.
    ///
    /// Republished every tick rather than invalidated whenever a font, color or
    /// selection changes: capturing costs microseconds and there is no list of
    /// setters to keep in step, which is the failure mode a cache invalidation
    /// scheme would have.
    func publishFrameViewState (_ viewState: FrameViewState)
    {
        renderOwner.mailbox.publish(viewState)
    }

    /// Refreshes the snapshot under the terminal lock and works out what the
    /// frame implies.
    ///
    /// Reads only `viewState` and the terminal, so it is safe to call off the
    /// main thread (io-gaps.md G1, WO-F2/WO-F4). Anything that needs AppKit or
    /// UIKit belongs in `applyFrameSideEffects` instead.
    func prepareFrame (viewState: FrameViewState) -> PreparedFrame?
    {
        renderOwner.prepareFrame(viewState: viewState)
    }

    /// The AppKit/UIKit half of a frame: what `prepareFrame` deliberately left
    /// undone because it touches the view. Main thread only.
    func applyFrameSideEffects (_ effects: MainFrameEffects)
    {
        if let resized = effects.resizedTo {
            // The delegate call is what reaches the pty ioctl, so it runs once
            // per frame now rather than once per drag step.
            accessibility.invalidate()
            terminalDelegate?.sizeChanged(source: self, newCols: resized.cols,
                                          newRows: resized.rows)
#if os(macOS)
            // `prepareFrame` already captured `effects.scroller` after applying
            // the pending resize, applied immediately below.
            if effects.scroller == nil {
                updateScroller()
            }
#else
            updateScroller()
#endif
        }
#if os(macOS)
        if let scroller = effects.scroller {
            applyScrollerState(scroller)
        }
#endif
        updateTextBlinkLifecycle(blinkRows: effects.blinkRows)

        if let delay = effects.searchRetryDelay {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.frameDriver?.markDirty()
            }
        }

        if let changed = effects.rangeChanged {
            terminalDelegate?.rangeChanged(source: self, startY: changed.start,
                                           endY: changed.end)
        }

        if effects.notifyAccessibility {
            accessibility.invalidate()
#if os(iOS)
            UIAccessibility.post(notification: .layoutChanged, argument: nil)
#endif
#if os(macOS)
            NSAccessibility.post(element: self, notification: .valueChanged)
#endif
        }
#if os(macOS)
        // On a change to the selection, not on each frame of output:
        // VoiceOver reads the whole selection each time it hears this.
        if effects.selection != accessibilitySelection {
            accessibilitySelection = effects.selection
            NSAccessibility.post(element: self, notification: .selectedTextChanged)
        }
#endif

        if consumeScrolledDirty() {
#if os(macOS)
            // The frame that drew the scroll has read the scroller's state
            // already. Only a frame that took its request before the scroll
            // asks for another: `updateScroller()` marks the driver dirty,
            // and that frame draws the whole view again with nothing new.
            if effects.scroller == nil {
                updateScroller()
            }
#else
            updateScroller()
#endif
            terminalDelegate?.scrolled(source: self, position: effects.scrollPosition)
        }
        updateDebugDisplay()
    }

    /// Delivers `effects` on a later main-actor turn, filtering out state that
    /// a newer frame or shutdown has superseded before the task runs.
    func scheduleDeferredFrameSideEffects (_ effects: MainFrameEffects)
    {
        Task { @MainActor [weak self] in
            guard let self, self.uiShutdownState == .active else { return }
            var effects = effects
            // Output can arrive, and a display-link frame can run, before this
            // Task: report the current scroll position and scroller state, and
            // drop a size that a newer frame has already reported.
#if os(macOS)
            let (current, scrollPosition, scrollerState) = self.withTerminal { terminal in
                (
                    FrameTerminalSize(cols: terminal.cols, rows: terminal.rows),
                    self.scrollPositionLocked(),
                    effects.scroller != nil ? TerminalRenderOwner.scrollerState(terminal) : nil
                )
            }
            effects.scroller = scrollerState
#else
            let (current, scrollPosition) = self.withTerminal {
                (FrameTerminalSize(cols: $0.cols, rows: $0.rows), self.scrollPositionLocked())
            }
#endif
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

    /// Hands the prepared frame to whichever renderer is active.
    func submitFrameDraw (_ prepared: PreparedFrame)
    {
#if canImport(MetalKit)
        if prepared.needsMetalDisplay {
            if metalView?.needsExternalDrawCall == true {
                // No display callback exists for this surface: render now.
                // Routing through requestDisplay() here would only mark the
                // driver dirty again and spin without ever drawing.
                renderOwner.renderMetal()
            } else {
                // MTKView: AppKit will call the delegate, which renders.
                metalView?.requestDisplay()
            }
            return
        }
#endif
        if let region = prepared.region {
            setNeedsDisplay(region)
        }
    }

#if canImport(MetalKit)
    /// Fallback for a draw that arrives with no snapshot prepared for it — a
    /// live resize on the `MTKView` path, where AppKit calls the delegate
    /// outside the frame tick.
    ///
    /// The render loop never needs it: `submitFrameDraw` hands the renderer a
    /// snapshot immediately before every `render()`.
    @MainActor
    func refreshSnapshotForMetal () -> Bool {
        guard let viewState = captureFrameViewState() else { return false }
        return renderOwner.refreshMetalSnapshot(viewState: viewState)
    }

    @MainActor
    func renderSnapshotForMetal (renderer: MetalTerminalRenderer,
                                 target: any MetalRenderTarget) -> Bool {
        guard let viewState = captureFrameViewState() else { return false }
        return renderOwner.renderMetalSnapshot(
            viewState: viewState,
            renderer: renderer,
            target: target)
    }
#endif

#if canImport(MetalKit)
    /// The running render loop, or nil. Safe from any thread.
    ///
    /// The loop is assigned on main but read from the parse thread as well, so
    /// every access goes through `viewStateLock`.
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

    /// True when frames are prepared and drawn on the render loop rather than
    /// on the main thread.
    ///
    /// Only the layer surface can do this: `MTKView` draws from the view
    /// system's display cycle, which is main-thread only (io-gaps.md G1, WO-F4).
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
        guard usesMetalLayerSurfaceSetting, metalView?.needsExternalDrawCall == true,
              renderLoop == nil else {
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
#if os(macOS)
                let (current, scrollerState) = self.withTerminal { terminal in
                    let current = FrameTerminalSize(cols: terminal.cols, rows: terminal.rows)
                    let refreshedScroller = (resized != current && effects.scroller != nil)
                        ? TerminalRenderOwner.scrollerState(terminal)
                        : effects.scroller
                    return (current, refreshedScroller)
                }
                if resized != current {
                    effects.resizedTo = nil
                    effects.scroller = scrollerState
                }
#else
                let current = self.withTerminal {
                    FrameTerminalSize(cols: $0.cols, rows: $0.rows)
                }
                if resized != current {
                    effects.resizedTo = nil
                }
#endif
            }
            self.applyFrameSideEffects(effects)
        }
        let loop = RenderLoop {
            guard let effects = owner.renderPublishedFrame() else { return }
            Task { @MainActor in applyEffects(effects) }
        }
#if !os(macOS)
        if frameDriver?.isVisibilitySuspended == true {
            loop.pause()
        }
#endif
        viewStateLock.lock()
        renderLoopStorage = loop
        viewStateLock.unlock()
        loop.start()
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

#if !os(macOS)
    /// Pauses the render loop and waits for the GPU while nothing can see the
    /// terminal, and lets it draw again when something can. Runs before the
    /// background notification returns: iOS terminates an app that submits
    /// GPU work in the background.
    func holdRenderLoop (while hidden: Bool) {
        if hidden {
            renderLoop?.pause()
            if !renderOwner.waitForMetalIdle() {
#if canImport(os)
                os_log("SwiftTerm: Metal renderer remained busy while pausing for background",
                       log: .default, type: .error)
#endif
            }
        } else {
            if let viewState = captureFrameViewState() {
                publishFrameViewState(viewState)
            }
            renderLoop?.resume()
        }
    }
#endif

    func stopRenderLoop () {
        viewStateLock.lock()
        let loop = renderLoopStorage
        renderLoopStorage = nil
        viewStateLock.unlock()
        loop?.invalidate()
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
    /// whatever provoked it.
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

    /// Connects a surface to its renderer.
    ///
    /// The two surfaces are driven differently, and this is the only place
    /// that difference lives: `MTKView` calls its delegate from the view
    /// system's display cycle, while the layer surface has no delegate and
    /// asks us for a frame through a closure — which is what lets a render
    /// loop take over in WO-F4.
    func bindSurface(_ surface: any MetalRenderTarget) -> MetalMainActorDrawDelegate? {
        if let mtkView = surface as? MTKView {
            let delegate = MetalMainActorDrawDelegate(terminalView: self,
                                                       renderOwner: renderOwner)
            mtkView.delegate = delegate
            return delegate
        } else if let layerView = surface as? TerminalMetalLayerView {
            let frameSignal = frameDriver.signal
            layerView.onNeedsDisplay = {
                // Marking dirty, not rendering: the surface asks for a frame
                // from the layout pass, and the render loop is what turns
                // that into a draw on the next tick.
                frameSignal.markDirty()
            }
        }
        return nil
    }

    func unbindSurface(_ surface: (any MetalRenderTarget)?) {
        if let mtkView = surface as? MTKView {
            mtkView.delegate = nil
        } else if let layerView = surface as? TerminalMetalLayerView {
            layerView.onNeedsDisplay = nil
        }
    }
#endif

    func updateCursorPosition()
    {
        guard let viewState = captureFrameViewState() else { return }
#if canImport(MetalKit)
        // The render loop owns the snapshot, and under Metal the renderer draws
        // the cursor itself — `caretView` is not on screen. Refreshing here
        // would only race the loop for a caret nobody sees.
        if renderOwner.hasMetalRenderer {
            frameDriver?.markDirty()
            return
        }
#endif
        renderOwner.withUpdatedCursor(viewState: viewState) { [weak self] cursor, rowCount in
            self?.updateCursorPosition(from: cursor, rowCount: rowCount)
        }
    }

    func updateCursorPosition (from cursor: SnapshotCursor?, rowCount: Int)
    {
        guard let caretView else { return }
        guard let cursor, cursor.screenRow >= 0,
              cursor.screenRow < rowCount else {
            caretView.removeFromSuperview()
            return
        }
        if !cursor.hidden && caretView.superview != self {
            addSubview(caretView)
        } else if cursor.hidden && caretView.superview == self {
            caretView.removeFromSuperview()
        }
        let rect = caretRect(screenRow: cursor.screenRow, absoluteRow: cursor.absoluteRow,
                             visualCol: cursor.visualCol, columnWidth: cursor.columnWidth,
                             renderMode: cursor.renderMode)
        caretView.frame.origin = rect.origin
        caretView.frame.size.width = rect.width
        caretView.powerlineRenderMode = cursor.renderMode
        caretView.setText(cursor.renderData)
    }
    
    /// The caret rectangle, in view coordinates, for a cursor at these cells.
    /// The height is one cell; `caretView` gets its height from `updateCaretView`.
    func caretRect (screenRow: Int, absoluteRow: Int, visualCol: Int, columnWidth: Int,
                    renderMode: BufferLine.RenderLineMode) -> CGRect
    {
        let doublePosition = renderMode == .single ? 1.0 : 2.0
        #if os(iOS) || os(visionOS)
        let y = cellDimension.height * CGFloat(absoluteRow)
        #else
        let y = frame.height - cellDimension.height * CGFloat(screenRow + 1)
        #endif
        return CGRect(x: cellDimension.width * doublePosition * CGFloat(visualCol),
                      y: y,
                      width: cellDimension.width * doublePosition * CGFloat(columnWidth),
                      height: cellDimension.height)
    }

#if canImport(MetalKit)
    /// Calculates the caret rectangle, in view coordinates, from the terminal's
    /// live cursor. Use it only when Metal draws the cursor: Metal does not
    /// move `caretView`.
    ///
    /// On macOS, when the cursor is not on a visible row (the user scrolled
    /// back), the rectangle goes on the nearest visible row, at the cursor
    /// column. On iOS and visionOS, the view is a scroll view and `caretRect`
    /// calculates y from the absolute row. Thus the rectangle stays at the
    /// cursor row in the content.
    ///
    /// The terminal lock is not reentrant. When the calling thread holds the
    /// lock (for example in a delegate callback), this function reads the
    /// terminal directly. It cannot then enter the render owner, so it uses
    /// the logical column also on a BiDi row.
    ///
    /// This function does not do a BiDi layout under the terminal lock. It
    /// gets the visual column from the BiDi layout of the last render
    /// snapshot, after it releases the lock.
    func liveCaretRect () -> CGRect?
    {
        let lockHeld = terminal.terminalLock.isLockedByCurrentThread
        let read = { (terminal: Terminal) -> (screenRow: Int, absoluteRow: Int, logicalCol: Int,
                                               columnWidth: Int, renderMode: BufferLine.RenderLineMode,
                                               onScreen: Bool)? in
            let buffer = terminal.displayBuffer
            let absoluteRow = buffer.yBase + buffer.y
            guard terminal.rows > 0, absoluteRow >= 0, absoluteRow < buffer.lines.count else {
                return nil
            }
            let screenRow = absoluteRow - buffer.yDisp
            let onScreen = screenRow >= 0 && screenRow < terminal.rows
            let line = buffer.lines[absoluteRow]
            // The same cell that the render snapshot uses for its cursor.
            let logicalCol = line.count > 0 ? max(0, min(buffer.x, line.count - 1)) : buffer.x
            let width = line.count > 0 ? max(1, Int(line.packedView(at: logicalCol).width)) : 1
            return (min(max(screenRow, 0), terminal.rows - 1), absoluteRow, logicalCol,
                    width, line.renderMode, onScreen)
        }
        guard let cursor = lockHeld ? read(terminal) : withTerminal(read) else { return nil }
        var visualCol = cursor.logicalCol
        if !lockHeld, cursor.onScreen,
           let column = renderOwner.snapshotVisualColumn(absoluteRow: cursor.absoluteRow,
                                                         logicalColumn: cursor.logicalCol) {
            visualCol = column
        }
        return caretRect(screenRow: cursor.screenRow, absoluteRow: cursor.absoluteRow,
                         visualCol: visualCol, columnWidth: cursor.columnWidth,
                         renderMode: cursor.renderMode)
    }
#endif

    /// Queues a frame without waiting for the next display-link callback.
    func updateDisplay ()
    {
        requestImmediateFrame()
    }

    /// Invalidates what is on screen after terminal-visible state changed.
    ///
    /// `needsDisplay`/`setNeedsDisplay` alone is not enough on any renderer.
    /// Drawing reads the render owner's snapshot, and only a frame tick
    /// refreshes it, so
    /// an AppKit invalidation repaints the *previous* frame's state — a
    /// selection highlight that never appears, for example. Under a GPU
    /// renderer it repaints nothing at all, because `draw(_:)` returns
    /// immediately.
    ///
    /// Marking the frame driver dirty is what schedules the refresh. Safe from
    /// any thread.
    func invalidateTerminalContents () {
        frameDriver?.markDirty()
    }

    /// Asks for the terminal to be redrawn.
    ///
    /// Call this after changing custom drawing state that SwiftTerm cannot
    /// observe. View reset, palette and feed APIs mark the frame themselves.
    ///
    /// **`setNeedsDisplay` is not a substitute.** With a GPU renderer the view
    /// does not draw through AppKit at all: `draw(_:)` returns immediately and
    /// frames come from the frame driver, so an invalidation is silently
    /// dropped. That has been true whenever Metal was enabled, and Metal is
    /// the default on macOS since the render loop landed.
    ///
    /// Safe to call from any thread.
    public nonisolated func requestRedraw ()
    {
        frameSignal.markDirty()
    }

    /// Asks for a frame ahead of the display cadence. Safe from any thread.
    ///
    /// With a render loop running this signals the loop directly instead of
    /// posting a main-queue tick. Two reasons, and the second is the one that
    /// bit: signalling is lower latency than a hop through main, and a
    /// main-queue tick is now so cheap that under a flood the main thread spun
    /// on it — 4 134 immediate ticks for 423 drawn frames, against 442 total
    /// ticks on the MTKView path. The old path was self-limiting only because
    /// each tick carried the 6 ms draw.
    func requestImmediateFrame ()
    {
#if canImport(MetalKit)
        // Not while nothing can see the terminal: signalling the loop bypasses
        // the display link, which is where the occlusion pause lives, so this
        // is the one path that could keep a render thread drawing into an
        // occluded window (io-gaps.md G8b).
        if let loop = activeRenderLoop(), frameDriver?.isVisibilitySuspended != true {
            frameDriver?.markDirty()
            loop.signal()
            return
        }
#endif
        frameDriver.requestImmediateTick()
    }

    /// Counters describing how much data the view consumed and how many frames
    /// it produced over a measurement window.
    ///
    /// Intended for benchmarking and for diagnosing a terminal that feels slow:
    /// a large `bytesFed` with few `frames` means output is being coalesced (a
    /// healthy flood), while many `idleTicks` means the display link is running
    /// with nothing to show. Reset the window with `resetDiagnostics()`.
    public struct Diagnostics: Sendable {
        /// Bytes handed to `feed`, across every overload.
        public var bytesFed: Int = 0
        /// Calls to `feed`. Under a local process this is one per pty batch.
        public var batches: Int = 0
        /// Display or immediate ticks delivered to the frame driver.
        public var ticks: Int = 0
        /// Ticks that produced a frame.
        public var frames: Int = 0
        /// Ticks that found nothing to draw.
        public var idleTicks: Int = 0
        /// Times the frame driver paused the display link after idling.
        public var pauses: Int = 0
        /// Frames requested outside the display cadence.
        public var immediateTicks: Int = 0
        /// Frames actually drawn — GPU submissions on the Metal path, or
        /// completed Core Graphics draws. Compare against `frames`: a large
        /// gap means the driver is ticking without producing anything.
        public var renders: Int = 0
        /// Delegate notifications marshalled to the main queue by `onMain`.
        /// Each one is a main-queue block that may take the terminal lock, so a
        /// large value relative to `frames` means callback amplification.
        public var mainHops: Int = 0
        /// Frames prepared and drawn on the render loop rather than on the main
        /// thread. Zero when no render loop is running.
        public var renderLoopFrames: Int = 0
        /// Render-loop wakeups folded into an already-pending frame. Under a
        /// flood this should be large: it is the producer being coalesced,
        /// which is the intended behaviour.
        public var renderLoopCoalesced: Int = 0
        /// Raw glyph-metrics cache activity in Metal Release profiling runs.
        public var metricsCacheLookups: Int = 0
        public var metricsCacheHits: Int = 0
        public var metricsCacheMisses: Int = 0
        /// Atlas-backed glyph-entry cache activity.
        public var glyphAtlasLookups: Int = 0
        public var glyphAtlasHits: Int = 0
        public var glyphAtlasMisses: Int = 0
        public var permanentEmptyGlyphHits: Int = 0
        public var fullGlyphCacheMisses: Int = 0
        public var glyphRasterizations: Int = 0
        public var bitmapRasterizationResults: Int = 0
        public var emptyRasterizationResults: Int = 0
        public var transientRasterizationFailures: Int = 0
        public var glyphBoundsQueries: Int = 0
        public var glyphDrawCalls: Int = 0
        public var negativeGlyphCacheEvictions: Int = 0
        public var negativeGlyphCacheHighWater: Int = 0
        public var rasterFontRegistryLookups: Int = 0
        public var rasterFontRegistryHits: Int = 0
        public var rasterFontRegistryMisses: Int = 0
        public var rasterFontRegistryHighWater: Int = 0
        public var rasterFontRegistryTeardowns: Int = 0
        public var drawableHitsAvoidedMetricsLookup: Int = 0
        public var drawableHitsRequiredMetricsLookup: Int = 0
        public var metricsReusedFromDrawableMiss: Int = 0
        public var metricsFontRegistryHighWater: Int = 0
        public var fullIdentityTokensAliasingRasterIdentity: Int = 0
        public var fullCacheKeysAliasingRasterGlyphKey: Int = 0
        public var grayscaleAtlasGrows: Int = 0
        public var colorAtlasGrows: Int = 0
        public var grayscaleAtlasResets: Int = 0
        public var colorAtlasResets: Int = 0
        public var metricsEntryLimitResets: Int = 0
        public var metricsFontLimitResets: Int = 0
        public var metalRowsRebuilt: Int = 0
        public var atlasInvalidationBuildAttempts: Int = 0

        /// Mean bytes per `feed` call, or zero when nothing was fed.
        public var meanBatchBytes: Int {
            batches == 0 ? 0 : bytesFed / batches
        }
    }

    /// A snapshot of the current diagnostics. Safe to read from any thread.
    public var diagnostics: Diagnostics {
        var result = diagnosticsState.withLock { $0 }
        let frameCounters = frameDriver?.currentCounters ?? FrameDriverCounters()
        result.ticks = frameCounters.ticks
        result.frames = frameCounters.frames
        result.idleTicks = frameCounters.idleTicks
        result.pauses = frameCounters.pauses
        result.immediateTicks = frameCounters.immediateTicks
#if canImport(MetalKit)
        result.renders += renderOwner.completedMetalRenders
        if let counters = renderOwner.metalProfileCounters {
            result.metricsCacheLookups = counters.metricsCacheLookups
            result.metricsCacheHits = counters.metricsCacheHits
            result.metricsCacheMisses = counters.metricsCacheMisses
            result.glyphAtlasLookups = counters.glyphAtlasLookups
            result.glyphAtlasHits = counters.glyphAtlasHits
            result.glyphAtlasMisses = counters.glyphAtlasMisses
            result.permanentEmptyGlyphHits = counters.permanentEmptyHits
            result.fullGlyphCacheMisses = counters.fullGlyphCacheMisses
            result.glyphRasterizations = counters.rasterizations
            result.bitmapRasterizationResults = counters.bitmapRasterizationResults
            result.emptyRasterizationResults = counters.emptyRasterizationResults
            result.transientRasterizationFailures = counters.transientRasterizationFailures
            result.glyphBoundsQueries = counters.glyphBoundsQueries
            result.glyphDrawCalls = counters.glyphDrawCalls
            result.negativeGlyphCacheEvictions = counters.negativeCacheEvictions
            result.negativeGlyphCacheHighWater = counters.negativeCacheHighWater
            result.rasterFontRegistryLookups = counters.rasterFontRegistryLookups
            result.rasterFontRegistryHits = counters.rasterFontRegistryHits
            result.rasterFontRegistryMisses = counters.rasterFontRegistryMisses
            result.rasterFontRegistryHighWater = counters.rasterFontRegistryHighWater
            result.rasterFontRegistryTeardowns = counters.rasterFontRegistryTeardowns
            result.drawableHitsAvoidedMetricsLookup = counters.drawableHitsAvoidedMetricsLookup
            result.drawableHitsRequiredMetricsLookup = counters.drawableHitsRequiredMetricsLookup
            result.metricsReusedFromDrawableMiss = counters.metricsReusedFromDrawableMiss
            result.metricsFontRegistryHighWater = counters.metricsFontRegistryHighWater
            result.fullIdentityTokensAliasingRasterIdentity =
                counters.fullIdentityTokensAliasingRasterIdentity
            result.fullCacheKeysAliasingRasterGlyphKey =
                counters.fullCacheKeysAliasingRasterGlyphKey
            result.grayscaleAtlasGrows = counters.grayscaleAtlasGrows
            result.colorAtlasGrows = counters.colorAtlasGrows
            result.grayscaleAtlasResets = counters.grayscaleAtlasResets
            result.colorAtlasResets = counters.colorAtlasResets
            result.metricsEntryLimitResets = counters.metricsEntryLimitResets
            result.metricsFontLimitResets = counters.metricsFontLimitResets
            result.metalRowsRebuilt = counters.rowsRebuilt
            result.atlasInvalidationBuildAttempts = counters.atlasInvalidationBuildAttempts
        }
        if let loopCounters = renderLoop?.currentCounters {
            result.renderLoopFrames = loopCounters.frames
            result.renderLoopCoalesced = loopCounters.coalesced
        }
#endif
        return result
    }

    /// Starts a new measurement window.
    public func resetDiagnostics ()
    {
        diagnosticsState.withLock { $0 = Diagnostics() }
        frameDriver?.resetCounters()
#if canImport(MetalKit)
        renderOwner.resetMetalCounters()
        renderLoop?.resetCounters()
#endif
    }

    /// Counts one `feed` call. Called from the parse thread, so it uses its own
    /// small lock rather than the terminal lock: this must not extend the
    /// locked region that G2 is trying to shrink.
    nonisolated func recordFedBytes (_ count: Int)
    {
        diagnosticsState.withLock { diagnostics in
            diagnostics.bytesFed += count
            diagnostics.batches += 1
        }
        outputGeneration.withLock { $0 &+= 1 }
    }

    func setupFrameDriver () {
        let driver = FrameDriver(signal: frameSignal)
        driver.onTick = { [weak self] in
            self?.frameTick()
        }
        driver.onViewUpdate = { [weak self] in
            self?.applyPendingViewUpdates()
        }
        if driver.isVisibilitySuspended {
            renderOwner.setTerminalVisibility(.notVisible)
        }
        driver.onVisibilityChanged = { [weak self] visible in
            guard let self else { return }
            self.renderOwner.setTerminalVisibility(
                visible ? .potentiallyVisible : .notVisible)
#if canImport(MetalKit) && !os(macOS)
            self.holdRenderLoop(while: !visible)
#endif
        }
        frameDriver = driver
    }
    
    ///
    /// This takes a string returned by events (NSEvent or UIKey) as the 'charactersIngoringModifiers'
    /// and returns the control-version of that, and only applies to a handful of characters.
    ///
    /// As in kitty and Ghostty, Control-/ also sends Control-_, the digits 2 to 8 send NUL, ESC,
    /// FS, GS, RS, US and DEL, and Control-? sends DEL.
    ///
    func applyControlToEventCharacters (_ ch: String) -> [UInt8]
    {
        Self.controlBytes(forEventCharacters: ch)
    }

    /// The Control version of a key's characters, for the characters that
    /// have one (see ``applyControlToEventCharacters(_:)``).
    nonisolated static func controlBytes (forEventCharacters ch: String) -> [UInt8]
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
            case "\\", "4":
                value = 0x1c
            case "_", "/", "7":
                value = 0x1f
            case "]", "5":
                value = 0x1d
            case "[", "3":
                value = 0x1b
            case "^", "6":
                value = 0x1e
            case " ", "@", "2":
                value = 0
            case "?", "8":
                value = 0x7f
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
            withTerminal { terminal in
                scrollThumbsizeLocked()
            }
        }
    }

    func scrollThumbsizeLocked () -> CGFloat {
        terminal.terminalLock.preconditionLocked()
        let displayBuffer = terminal.displayBuffer
        if terminal.isDisplayBufferAlternate {
            return 0
        }

        return max (CGFloat (displayBuffer.rows) / CGFloat (displayBuffer.lines.count), 0.01)
    }
    
    /**
     * Gets a value indicating the relative position of the terminal viewport
     */
    public var scrollPosition: Double {
        get {
            withTerminal { terminal in
                scrollPositionLocked()
            }
        }
    }

    func scrollPositionLocked () -> Double {
        terminal.terminalLock.preconditionLocked()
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
    
    /// <summary>
    /// Gets a value indicating whether or not the user can scroll the terminal contents
    /// </summary>
    public var canScroll: Bool {
        get {
            withTerminal { terminal in
                canScrollLocked()
            }
        }
    }

    func canScrollLocked () -> Bool {
        terminal.terminalLock.preconditionLocked()
        let displayBuffer = terminal.displayBuffer
        return !terminal.isDisplayBufferAlternate &&
            displayBuffer.hasScrollback &&
            displayBuffer.lines.count > displayBuffer.rows
    }
    
    public func scroll (toPosition: Double)
    {
        let scroll = withTerminal { terminal -> (position: Int, changed: Bool) in
            let displayBuffer = terminal.displayBuffer
            let oldPosition = displayBuffer.yDisp
            let maxScrollback = max(0, displayBuffer.lines.count - displayBuffer.rows)
            let position = max(0, min(Int(Double(maxScrollback) * toPosition), maxScrollback))
            return (position, position != oldPosition)
        }
        if scroll.changed {
            scrollTo(row: scroll.position)
        } else {
            withTerminal { terminal in
                updateUserScrollingStateLocked(for: scroll.position, in: terminal.displayBuffer)
            }
        }
    }

    private func updateUserScrollingStateLocked(for row: Int, in displayBuffer: Buffer) {
        terminal.terminalLock.preconditionLocked()
        let maxScrollback = max(0, displayBuffer.lines.count - displayBuffer.rows)
        let isUserScrolling = row < maxScrollback
        userScrolling = isUserScrolling
        terminal.userScrolling = isUserScrolling
    }
    
    public func scrollTo (row: Int, notifyAccessibility: Bool = true)
    {
#if os(iOS) || os(visionOS)
        resetManualScrollOffsetWithinRow()
#endif
        let didScroll = withTerminal { terminal in
            let displayBuffer = terminal.displayBuffer
            let maxScrollback = max(0, displayBuffer.lines.count - displayBuffer.rows)
            let targetRow = max(0, min(row, maxScrollback))
            updateUserScrollingStateLocked(for: targetRow, in: displayBuffer)
            if targetRow == displayBuffer.yDisp {
                return false
            }
            terminal.setViewYDisp (targetRow)
            
            // tell the terminal we want to refresh all the rows
            terminal.refresh (startRow: 0, endRow: terminal.rows)
            return true
        }
        if didScroll {
            setAccessibilityNotificationForNextFrame(notifyAccessibility)
            frameDriver.markDirty()
            terminalDelegate?.scrolled (source: self, position: scrollPosition)
            updateScroller()
#if os(macOS)
            showOverlayScroller()
#endif
        } else {
#if os(iOS) || os(visionOS)
            // resetManualScrollOffsetWithinRow() changed the visual offset even
            // when the terminal stayed on the same row.
            updateScroller()
#endif
        }
    }
    
    /// Scrolls the content of the terminal one page up
    public func pageUp()
    {
        let state = withTerminal { terminal in
            (terminal.isDisplayBufferAlternate, terminal.rows)
        }
        if state.0 {
            send (EscapeSequences.cmdPageUp)
        } else {
            scrollUp (lines: state.1)
        }
    }
    
    /// Scrolls the content of the terminal one page down
    public func pageDown ()
    {
        let state = withTerminal { terminal in
            (terminal.isDisplayBufferAlternate, terminal.rows)
        }
        if state.0 {
            send (EscapeSequences.cmdPageDown)
        } else {
            scrollDown (lines: state.1)
        }
    }

    /// Scrolls up the content of the terminal the specified number of lines
    public func scrollUp (lines: Int)
    {
        let newPosition = withTerminal { terminal in
            max (terminal.displayBuffer.yDisp - lines, 0)
        }
        scrollTo (row: newPosition)
    }
    
    /// Scrolls down the content of the terminal the specified number of lines
    public func scrollDown (lines: Int)
    {
        let newPosition = withTerminal { terminal in
            let displayBuffer = terminal.displayBuffer
            return max (0, min (displayBuffer.yDisp + lines, displayBuffer.lines.count - displayBuffer.rows))
        }
        scrollTo (row: newPosition)
    }
      
    /// Sends data to the terminal emulator for interpretation, this can be invoked from a background thread
    public nonisolated func feed (byteArray: ArraySlice<UInt8>)
    {
        feedSender.feed(byteArray: byteArray)
    }
    
    /// Sends data to the terminal emulator for interpretation, this can be invoked from a background thread
    public nonisolated func feed (text: String)
    {
        feedSender.feed(text: text)
    }

    /// Current OSC 7501 records. This value snapshot is safe to read without
    /// the terminal lock. It includes inherited program names.
    public nonisolated var programStatusRecords: [TerminalProgramStatus] {
        programStatusState.withLock { $0 }
    }

    public nonisolated func programStatusChanged(source: Terminal, records: [TerminalProgramStatus]) {
        programStatusState.withLock { $0 = records }
        eventQueue.post(.programStatusChanged)
    }

    /// Removes a status record and its descendants. An empty id removes all.
    public func clearProgramStatus(id: String = "") {
        withTerminal { $0.clearProgramStatus(id: id) }
    }

    /// Call this after a remote process exits and its output is parsed.
    public func programStatusProcessExited() {
        withTerminal { $0.programStatusProcessExited() }
    }

    /// Empties both pointer-shape stacks after a remote or child process exits.
    public func resetMousePointerShapes() {
        withTerminal { $0.resetMousePointerShapes() }
    }
         
    /**
     * Triggers a resize of the underlying terminal to the desired columsn and rows
     */
    public func resize (cols: Int, rows: Int)
    {
        let cellPixels = currentCellPixelSize()
        withTerminal { terminal in
            terminal.resize(
                cols: cols,
                rows: rows,
                cellWidth: cellPixels.width,
                cellHeight: cellPixels.height)
            terminal.softResetPreservingCursorStyle()
            // Search positions and highlight ranges are for the old layout.
            search?.invalidate()
        }
        terminalDelegate?.sizeChanged(source: self, newCols: cols, newRows: rows)
        updateScroller()
        frameDriver.markDirty()
    }

    /**
     * Changes the scrollback size at runtime.
     *
     * - Parameter newScrollback: The new scrollback size in lines. Pass `nil` to disable scrollback.
     */
    public func changeScrollback (_ newScrollback: Int?)
    {
        withTerminal { terminal in
            terminal.changeScrollback(newScrollback)
        }
        updateScroller()
        terminalDelegate?.scrolled(source: self, position: scrollPosition)
        frameDriver.markDirty()
    }

    /**
     * Discards the scrollback history without clearing the visible screen,
     * the equivalent of Terminal.app's "Clear to Start" / Cmd-K affordance.
     */
    public func clearScrollback ()
    {
        withTerminal { terminal in
            terminal.clearScrollback()
        }
        updateScroller()
        terminalDelegate?.scrolled(source: self, position: scrollPosition)
        frameDriver.markDirty()
    }
    
    /**
     * Sends the specified slice of byte arrays to the program running under the terminal emulator
     * - Parameter data: the slice of an array to send to the client
     *
     * Callable from any thread. A host that receives input on a transport
     * thread — SSH, an agent, an automation bridge — can call this directly
     * with no marshalling (io-gaps.md G5a).
     *
     * The one rule: do not call it from inside a terminal delegate callback.
     * Those run with the terminal lock held, and this method takes that lock;
     * the precondition below catches it rather than deadlocking.
     *
     * Ordering between concurrent callers is the caller's problem, and always
     * was: two threads sending at once interleave their bytes in the pty. If
     * the order of two sends matters, the caller must sequence them.
     */
    public nonisolated func send(data: ArraySlice<UInt8>)
    {
        inputSender.send(data: data)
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

    /// Sends a mouse response using the currently negotiated protocol.
    ///
    /// Cell coordinates are zero-based. Pixel coordinates default to the cell
    /// coordinates, matching Terminal.sendEvent. Buttons 0, 1, 2 and 4...7
    /// are supported; other buttons and negative or overflowing cell coordinates
    /// are ignored. `motion` reports the pointer moving with `button` held, as
    /// Terminal.sendMotion does (a drag); it is ignored on a release. The host
    /// decides when to report an event;
    /// this method does not consult allowMouseReporting or suppress off-mode
    /// reports. Unlike keyboard input, mouse responses do not register an
    /// OSC 133 semantic submission. Delivery is synchronous on the main actor,
    /// after releasing the terminal lock.
    ///
    /// Use one handler to report each gesture. If both the host and the view
    /// report the same gesture, the program receives duplicate mouse events.
    /// Disable the view's matching gesture handler when the host reports it.
    ///
    /// For a drag, send a press before motion. If the mouse mode requires a
    /// release, send it when the gesture ends or is cancelled. A host that
    /// stops a reported drag must still send that release. Without it, the
    /// program can keep the button in the pressed state.
    @MainActor
    public func sendMouseEvent(button: Int, release: Bool, motion: Bool = false,
                               shift: Bool = false, meta: Bool = false,
                               control: Bool = false, col: Int, row: Int,
                               pixelX: Int? = nil, pixelY: Int? = nil) {
        guard let bytes = renderOwner.mouseEventBytes(
            button: button, release: release, motion: motion, shift: shift, meta: meta,
            control: control, col: col, row: row, pixelX: pixelX, pixelY: pixelY)
        else { return }
        terminalDelegate?.send(source: self, data: bytes[...])
    }
    
    /// Sends the Up key with the active terminal modes.
    public func sendKeyUp ()
    {
        send (withTerminal { $0.applicationCursor } ? EscapeSequences.moveUpApp : EscapeSequences.moveUpNormal)
    }
    
    /// Sends the Down key with the active terminal modes.
    public func sendKeyDown ()
    {
        send (withTerminal { $0.applicationCursor } ? EscapeSequences.moveDownApp : EscapeSequences.moveDownNormal)
    }

    /// Sends the Home key with the active cursor-key mode.
    public func sendKeyHome() {
        send(withTerminal { $0.applicationCursor }
             ? EscapeSequences.moveHomeApp : EscapeSequences.moveHomeNormal)
    }

    /// Sends the End key with the active cursor-key mode.
    public func sendKeyEnd() {
        send(withTerminal { $0.applicationCursor }
             ? EscapeSequences.moveEndApp : EscapeSequences.moveEndNormal)
    }

    /// Resolves a visual horizontal arrow direction against the current row's
    /// BiDi direction and cursor-key mode, returning both the escape sequence
    /// and the logical caret offset delta (`-1` for logical left, `+1` for
    /// logical right).
    func resolvedHorizontalKey(visualLeft: Bool) -> (sequence: [UInt8], logicalDelta: Int) {
        withTerminal { terminal in
            let buffer = terminal.displayBuffer
            let row = buffer.yBase + buffer.y
            let baseDirection = TerminalBidi.resolvedBaseDirection(
                row: row, buffer: buffer, cols: terminal.cols, terminal: terminal,
                font: fontSet.normal, hostPolicy: bidiHostPolicy)
            let swap = terminal.bidiArrowKeySwap && baseDirection == .rightToLeft
            let logicalLeft = swap ? !visualLeft : visualLeft
            let sequence = logicalLeft
                ? (terminal.applicationCursor ? EscapeSequences.moveLeftApp : EscapeSequences.moveLeftNormal)
                : (terminal.applicationCursor ? EscapeSequences.moveRightApp : EscapeSequences.moveRightNormal)
            return (sequence, logicalLeft ? -1 : 1)
        }
    }

    private func sendHorizontalKey(left: Bool) {
        send(resolvedHorizontalKey(visualLeft: left).sequence)
    }
    
    /// Sends the Left key with the active terminal modes.
    public func sendKeyLeft()
    {
        sendHorizontalKey(left: true)
    }
    
    /// Sends the Right key with the active terminal modes.
    public func sendKeyRight ()
    {
        sendHorizontalKey(left: false)
    }
    
    // One row of an inline image or a Sixel image. `image` is upright and
    // `size` is its display size on screen, in points, derived from the stripe bitmap.
    class AppleImage: TerminalImage {
        var image: CGImage
        var size: CGSize
        var col: Int
        var pixelWidth: Int { image.width }
        var pixelHeight: Int { image.height }

        init (image: CGImage, size: CGSize, onCol: Int) {
            self.image = image
            self.size = size
            self.col = onCol
        }
    }

    nonisolated static func cgImage(from image: TTImage) -> CGImage? {
        #if os(macOS)
        var bestBitmap: CGImage?
        var bestArea = 0
        for representation in image.representations {
            if let bitmap = representation as? NSBitmapImageRep,
               let cgImage = bitmap.cgImage {
                let area = cgImage.width * cgImage.height
                if area > bestArea {
                    bestArea = area
                    bestBitmap = cgImage
                }
            }
        }
        if let bestBitmap {
            return bestBitmap
        }
        return image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        #else
        return image.cgImage
        #endif
    }
    // Computes the number of columns and rows used by the image
    func computeCellRows (_ size: CGSize) -> (cols: Int, rows: Int) {
        guard let metrics = cachedImageMetricsValue() else {
            return (0, 0)
        }
        let cellSize = metrics.cellSize
        return (cols: Int ((size.width+cellSize.width-1)/cellSize.width),
                rows: Int ((size.height+cellSize.height-1)/cellSize.height))
    }
    
    public nonisolated func createImageFromBitmap(source: Terminal, bytes: inout [UInt8], width: Int, height: Int) {
        guard width > 0, height > 0 else {
            return
        }
        let (bytesPerRow, rowOverflow) = width.multipliedReportingOverflow(by: 4)
        let (totalBytes, totalOverflow) = bytesPerRow.multipliedReportingOverflow(by: height)
        guard !rowOverflow, !totalOverflow, bytes.count >= totalBytes else {
            return
        }
        let rgbColorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo: CGBitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        let pixelData = NSData(bytes: bytes, length: bytes.count)
        guard let providerRef: CGDataProvider = CGDataProvider(data: pixelData) else {
            return
        }
        guard let cgimage: CGImage = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: bytesPerRow, space: rgbColorSpace, bitmapInfo: bitmapInfo,
                provider: providerRef, decode: nil, shouldInterpolate: true,
                intent: .defaultIntent) else {
            return
        }
        
        let image = TTImage (cgImage: cgimage, size: CGSize (width: width, height: height))
        guard let metrics = cachedImageMetricsValue() else {
            return
        }
        insertImage(image, terminal: source,
                    width: Self.sixelWidthRequest(imageWidth: width, columns: source.cols,
                                                  cellWidth: metrics.cellSize.width,
                                                  imageScale: metrics.imageScale),
                    height: .auto,
                    preserveAspectRatio: true)
    }

    /// The width of a Sixel image of `imageWidth` pixels. Programs size Sixel
    /// images with the cell size that the terminal reports, in device pixels,
    /// and `.auto` shows one image pixel on one device pixel. Only an image
    /// wider than the terminal in device pixels takes the terminal's width.
    nonisolated static func sixelWidthRequest (imageWidth: Int, columns: Int, cellWidth: CGFloat,
                                               imageScale: CGFloat) -> ImageSizeRequest {
        let terminalPixels = CGFloat(columns) * cellWidth * imageScale
        return CGFloat(imageWidth) > terminalPixels ? .percent(100) : .auto
    }

    /// ImageIO formats that support subsampled decoding without allocating the
    /// full uncompressed pixel buffer first.
    private nonisolated static let subsampledRasterImageTypes: Set<String> = [
        "public.jpeg",
        "public.heic",
        "public.heif",
    ]

    /// Draws a lazy ImageIO `CGImage` once into an RGBA bitmap so `insertImage`
    /// does not re-decode the source container on every stripe.
    private nonisolated static func rasterizeInlineCGImage(_ image: CGImage) -> CGImage? {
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

    /// Scans JPEG markers up to the first start-of-frame or scan header and
    /// returns `true` when the bitstream uses progressive encoding (SOF2/6/10/14).
    nonisolated static func isProgressiveJpegData(_ data: Data) -> Bool {
        guard data.count >= 4 else { return false }
        return data.withUnsafeBytes { raw in
            guard let bytes = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                return false
            }
            let count = raw.count
            guard bytes[0] == 0xFF, bytes[1] == 0xD8 else { return false }
            var i = 2
            while i + 1 < count {
                if bytes[i] != 0xFF {
                    return false
                }
                while i < count && bytes[i] == 0xFF {
                    i += 1
                }
                guard i < count else { return false }
                let marker = bytes[i]
                i += 1
                switch marker {
                case 0xC2, 0xC6, 0xCA, 0xCE:
                    return true
                case 0xC0, 0xC1, 0xC3, 0xC5, 0xC7, 0xC9, 0xCB, 0xCD, 0xCF, 0xDA, 0xD9:
                    return false
                case 0x01, 0xD0...0xD8:
                    continue
                default:
                    guard i + 1 < count else { return false }
                    let segmentLength = (Int(bytes[i]) << 8) | Int(bytes[i + 1])
                    guard segmentLength >= 2, i + segmentLength <= count else { return false }
                    i += segmentLength
                }
            }
            return false
        }
    }

    #if canImport(ImageIO)
    /// Returns `true` when JFIF metadata or JPEG SOF markers indicate
    /// progressive encoding, which causes ImageIO to decode the full image on
    /// each crop.
    private nonisolated static func isProgressiveJpeg(data: Data, props: [CFString: Any]) -> Bool {
        if let jfif = props[kCGImagePropertyJFIFDictionary] as? [CFString: Any],
           (jfif[kCGImagePropertyJFIFIsProgressive] as? NSNumber)?.boolValue == true {
            return true
        }
        return Self.isProgressiveJpegData(data)
    }
    #endif

    /// Selects the smallest power-of-two divisor (2, 4, or 8) whose reduced
    /// dimensions fit within `maximumDecodedBytes`, and returns
    /// `max(1, max(width, height) / divisor)` as the thumbnail pixel cap.
    /// Setting `kCGImageSourceThumbnailMaxPixelSize` at or below `longSide / 2`
    /// lets ImageIO decode at a reduced resolution instead of decoding the full
    /// source image first. Divisor 2 handles almost all inputs within the 4x
    /// source ceiling; 4 and 8 cover odd-dimension rounding and narrow strips.
    nonisolated static func subsampledInlineDecodePlan(
        width: Int,
        height: Int,
        bytesPerPixel: Int,
        maximumDecodedBytes: Int
    ) -> (divisor: Int, maxPixelSize: Int)? {
        guard width > 0, height > 0, bytesPerPixel > 0, maximumDecodedBytes > 0 else {
            return nil
        }
        let longSide = max(width, height)
        for divisor in [2, 4, 8] {
            let subWidth = (width + divisor - 1) / divisor
            let subHeight = (height + divisor - 1) / divisor
            let (pixels, pOverflow) = Int64(subWidth).multipliedReportingOverflow(by: Int64(subHeight))
            let (bytes, bOverflow) = pixels.multipliedReportingOverflow(by: Int64(bytesPerPixel))
            if !pOverflow && !bOverflow && bytes > 0 && bytes <= Int64(maximumDecodedBytes) {
                return (divisor, max(1, longSide / divisor))
            }
        }
        return nil
    }

    /// Computes the maximum estimated source decoded byte size before ImageIO
    /// decoding or subsampled downsampling.
    nonisolated static func inlineImageSourceByteCeiling(
        forType type: String,
        limits: InlineImageConfiguration
    ) -> Int64 {
        let canDownsample = limits.downsampleOversizedImages && Self.subsampledRasterImageTypes.contains(type)
        if canDownsample {
            let (quadBytes, quadOverflow) = Int64(limits.maximumDecodedBytes).multipliedReportingOverflow(by: 4)
            let cappedQuad = min(Int64(400 * 1024 * 1024), quadOverflow ? Int64.max : quadBytes)
            return max(Int64(limits.maximumDecodedBytes), cappedQuad)
        } else {
            return Int64(limits.maximumDecodedBytes)
        }
    }

    /// Decodes an untrusted inline image payload through ImageIO using
    /// `Terminal.allowedRasterImageTypes` and the pixel and byte limits in
    /// `terminal.options.inlineImages`. This method rejects vector formats,
    /// document formats, and oversized images before it allocates a bitmap.
    /// When `downsampleOversizedImages` is `true`, it downsamples JPEG and
    /// HEIC/HEIF images whose full decoded size exceeds `maximumDecodedBytes`
    /// while their dimensions stay within `maximumPixelDimension`. It honors
    /// embedded EXIF orientation and DPI metadata on both macOS and iOS.
    nonisolated static func decodeInlineImage(data: Data, terminal: Terminal) -> TTImage? {
        let limits = terminal.options.inlineImages
        guard !data.isEmpty,
              limits.maximumPixelDimension > 0,
              limits.maximumDecodedBytes > 0 else {
            return nil
        }
        #if canImport(ImageIO)
        let pngSignature: [UInt8] = [137, 80, 78, 71, 13, 10, 26, 10]
        if data.starts(with: pngSignature),
           !terminal.validateKittyPNGHeader(
                data,
                maxDimension: limits.maximumPixelDimension,
                maxPixelBytes: limits.maximumDecodedBytes) {
            return nil
        }
        let imageOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, imageOptions),
              let type = CGImageSourceGetType(source) as String?,
              Terminal.allowedRasterImageTypes.contains(type),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, imageOptions) as? [CFString: Any],
              let pixelWidth = props[kCGImagePropertyPixelWidth] as? Int,
              let pixelHeight = props[kCGImagePropertyPixelHeight] as? Int,
              pixelWidth > 0,
              pixelHeight > 0,
              pixelWidth <= limits.maximumPixelDimension,
              pixelHeight <= limits.maximumPixelDimension,
              let bytesPerPixel = Terminal.estimatedDecodedBytesPerPixel(from: props) else {
            return nil
        }
        let (pixelCount, pixelOverflow) = Int64(pixelWidth).multipliedReportingOverflow(by: Int64(pixelHeight))
        let (fullDecodedBytes, byteOverflow) = pixelCount.multipliedReportingOverflow(by: Int64(bytesPerPixel))
        guard !pixelOverflow, !byteOverflow, fullDecodedBytes > 0 else {
            return nil
        }

        let sourceByteCeiling = Self.inlineImageSourceByteCeiling(forType: type, limits: limits)
        guard fullDecodedBytes <= sourceByteCeiling else {
            return nil
        }

        func decodedImageFitsBudget(_ image: CGImage) -> Bool {
            let decodedBpp = max(4, (image.bitsPerPixel + 7) / 8)
            let (pixels, pOverflow) = Int64(image.width).multipliedReportingOverflow(by: Int64(image.height))
            let (bytes, bOverflow) = pixels.multipliedReportingOverflow(by: Int64(decodedBpp))
            return !pOverflow && !bOverflow && bytes > 0 && bytes <= Int64(limits.maximumDecodedBytes)
        }

        let orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value ?? 1
        let swapsAxes = orientation >= 5 && orientation <= 8
        let needsDownsample = fullDecodedBytes > Int64(limits.maximumDecodedBytes)
        let needsTransform = orientation != 1

        let cgImage: CGImage
        if !needsDownsample && !needsTransform {
            guard let decoded = CGImageSourceCreateImageAtIndex(source, 0, imageOptions),
                  decoded.width == pixelWidth,
                  decoded.height == pixelHeight,
                  decodedImageFitsBudget(decoded) else {
                return nil
            }
            // Rasterize once into an 8-bit RGBA bitmap (including baseline JPEGs)
            // so per-row full-image draws in ImageStripes do not re-decode the
            // compressed source on every stripe while terminalLock is held.
            cgImage = Self.rasterizeInlineCGImage(decoded) ?? decoded
        } else {
            let maxPixelSize: Int
            if needsDownsample {
                guard let plan = Self.subsampledInlineDecodePlan(
                    width: pixelWidth,
                    height: pixelHeight,
                    bytesPerPixel: bytesPerPixel,
                    maximumDecodedBytes: limits.maximumDecodedBytes) else {
                    return nil
                }
                maxPixelSize = plan.maxPixelSize
            } else {
                maxPixelSize = max(pixelWidth, pixelHeight)
            }

            func makeThumbnail(maxPixels: Int) -> CGImage? {
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: maxPixels,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCacheImmediately: false,
                    kCGImageSourceShouldCache: false,
                ]
                return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            }

            guard let firstThumb = makeThumbnail(maxPixels: maxPixelSize),
                  firstThumb.width > 0,
                  firstThumb.height > 0 else {
                return nil
            }
            let selectedThumb: CGImage
            if decodedImageFitsBudget(firstThumb) {
                selectedThumb = firstThumb
            } else if needsDownsample {
                let actualBpp = max(4, (firstThumb.bitsPerPixel + 7) / 8)
                let actualBytes = Double(firstThumb.width) * Double(firstThumb.height) * Double(actualBpp)
                let shrink = sqrt(Double(limits.maximumDecodedBytes) / actualBytes)
                let longSide = max(firstThumb.width, firstThumb.height)
                let retryMaxPixels = max(1, min(maxPixelSize - 1, Int(floor(Double(longSide) * shrink)) - 1))
                guard retryMaxPixels < maxPixelSize,
                      let retryThumb = makeThumbnail(maxPixels: retryMaxPixels),
                      retryThumb.width > 0,
                      retryThumb.height > 0,
                      decodedImageFitsBudget(retryThumb) else {
                    return nil
                }
                selectedThumb = retryThumb
            } else {
                return nil
            }
            cgImage = Self.rasterizeInlineCGImage(selectedThumb) ?? selectedThumb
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
        #if os(iOS) || os(visionOS)
        let imageScale = CGFloat(cgImage.width) / pointWidth
        let validScale = (imageScale.isFinite && imageScale > 0) ? imageScale : 1.0
        return UIImage(cgImage: cgImage, scale: validScale, orientation: .up)
        #else
        return NSImage(cgImage: cgImage, size: CGSize(width: pointWidth, height: pointHeight))
        #endif
        #else
        return nil
        #endif
    }

    public nonisolated func createImage (source: Terminal, data: Data, width widthRequest: ImageSizeRequest, height heightRequest: ImageSizeRequest, preserveAspectRatio: Bool)
    {
        guard let img = Self.decodeInlineImage(data: data, terminal: source) else {
            return
        }
        insertImage(img, terminal: source,
                    width: widthRequest,
                    height: heightRequest,
                    preserveAspectRatio: preserveAspectRatio)
    }
    
    // Inserts the specified image at the current buffer position (x, y) using the specified size requests
    // and aspect ratio request.   The insertion is done by adding slices of the image, one per line
    // to the buffer.
    nonisolated func insertImage (_ image: TTImage,
                                  terminal: Terminal,
                                  width widthRequest: ImageSizeRequest,
                                  height heightRequest: ImageSizeRequest,
                                  preserveAspectRatio: Bool)
    {
        let limits = terminal.options.inlineImages
        guard limits.maximumDisplayDimension > 0,
              limits.maximumDisplayRows > 0,
              let metrics = cachedImageMetricsValue() else {
            return
        }
        let cellSize = metrics.cellSize
        let displayScale = metrics.imageScale
        guard image.size.width.isFinite, image.size.height.isFinite,
              image.size.width > 0, image.size.height > 0,
              cellSize.width.isFinite, cellSize.height.isFinite,
              cellSize.width > 0, cellSize.height > 0,
              displayScale.isFinite, displayScale > 0 else {
            return
        }
        let buffer = terminal.buffer
        let img = image
        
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

        let widthImageSize = img.size.width
        let heightImageSize = img.size.height

        let terminalRegion = CGSize(width: CGFloat(terminal.cols) * cellSize.width,
                                    height: CGFloat(terminal.rows) * cellSize.height)
        var width = getPixels (fromDim: widthRequest, regionSize: terminalRegion.width, imageSize: widthImageSize, cellSize: cellSize.width)
        var height = getPixels (fromDim: heightRequest, regionSize: terminalRegion.height, imageSize: heightImageSize, cellSize: cellSize.height)
        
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
            return
        }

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
        let maxHeightForRows = CGFloat(limits.maximumDisplayRows) * cellSize.height
        if height > maxHeightForRows {
            if preserveAspectRatio {
                let factor = maxHeightForRows / height
                width *= factor
                height = maxHeightForRows
            } else {
                height = maxHeightForRows
            }
        }
        guard width.isFinite, height.isFinite, width > 0, height > 0 else {
            return
        }

        let rowsDouble = ceil (height / cellSize.height)
        guard rowsDouble.isFinite,
              rowsDouble >= 1 else {
            return
        }
        let rows = min(limits.maximumDisplayRows, Int(rowsDouble))

        guard let sourceCGImage = Self.cgImage(from: img) else {
            return
        }

        let imageRect: CGRect
        if needsScale {
            let fitScale = min(width / img.size.width, height / img.size.height)
            guard fitScale.isFinite, fitScale > 0 else {
                return
            }
            let fittedWidth = img.size.width * fitScale
            let fittedHeight = img.size.height * fitScale
            imageRect = CGRect(
                x: (width - fittedWidth) / 2,
                y: (height - fittedHeight) / 2,
                width: fittedWidth,
                height: fittedHeight)
        } else {
            imageRect = CGRect(x: 0, y: 0, width: width, height: height)
        }

        guard let stripeScale = ImageStripes.effectiveScale(
            boxWidth: width,
            boxHeight: height,
            cellHeight: cellSize.height,
            rows: rows,
            requestedScale: displayScale,
            maximumTotalBytes: limits.maximumDecodedBytes
        ) else {
            return
        }

        var didScroll = false
        for row in 0..<rows {
            let rowTop = CGFloat(row) * cellSize.height
            let stripeHeight = min(cellSize.height, height - rowTop)
            if stripeHeight > 0,
               let stripe = ImageStripes.draw(
                    sourceCGImage,
                    boxWidth: width,
                    imageRect: imageRect,
                    rowTop: rowTop,
                    stripeHeight: stripeHeight,
                    scale: stripeScale) {
                let displaySize = CGSize(
                    width: CGFloat(stripe.width) / stripeScale,
                    height: CGFloat(stripe.height) / stripeScale)
                let attachedImage = AppleImage(image: stripe, size: displaySize, onCol: terminal.buffer.x)
                buffer.attachImage(attachedImage, toLineAt: buffer.y + buffer.yBase)
            }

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
        if didScroll {
            terminal.updateFullScreen()
        }
    }
    
    /// Which clicks at an OSC 133 shell prompt move the cursor to the click.
    /// The default, `.enabled`, takes a click with no modifiers held.
    /// `.requireModifier([.option])` takes only an Option-click, as
    /// Terminal.app does, and leaves plain clicks to select and open links.
    public var semanticPromptClickBehavior: SemanticPromptClickBehavior {
        get { withTerminal { $0.semanticPromptClickBehavior } }
        set { withTerminal { $0.semanticPromptClickBehavior = newValue } }
    }

    /// Set to true if the selection is active, false otherwise
    public var selectionActive: Bool {
        get {
            withTerminal { _ in
                selection.active
            }
        }
    }
    
    
    /// Returns the contents of the selection, if active, or nil otherwise
    public func getSelection () -> String?
    {
        withTerminal { _ in
            if selection.active {
                return selection.getSelectedText()
            }
            return nil
        }
    }
    
    /// Records the selection at the start of a user gesture.
    func beginUserSelectionGesture () {
        guard terminal != nil else { return }
        selectionRevisionAtGestureStart = withTerminal { _ in selection.revision }
    }

    /// Reports the selection as finished if it changed after
    /// ``beginUserSelectionGesture()``. A second call with no new gesture
    /// does nothing.
    func endUserSelectionGesture () {
        guard terminal != nil else { return }
        let revision = withTerminal { _ in selection.revision }
        guard revision != selectionRevisionAtGestureStart else { return }
        selectionRevisionAtGestureStart = revision
        userSelectionFinished ()
    }

    /// Runs a user gesture that completes in one step, such as a tap or a
    /// menu command, and reports the selection if the gesture changed it.
    func userSelectionGesture (_ body: () -> Void) {
        beginUserSelectionGesture ()
        body ()
        endUserSelectionGesture ()
    }

    /// Notifies the delegate, then copies the text as ``copyOnSelect`` specifies.
    /// Does nothing when no range is selected.
    private func userSelectionFinished () {
        guard withTerminal({ _ in selection.active && selection.hasSelectionRange }) else { return }
        terminalDelegate?.selectionFinished (source: self)
        // Read the text after the delegate call, because the host can change
        // or clear the selection there. Build it only when it is necessary.
        guard copyOnSelect != .off, let text = getSelection (),
              !text.allSatisfy(\.isWhitespace) else { return }
        writeCopyOnSelectText (text)
    }

    /// Selects the entire buffer
    public func selectAll () {
        withTerminal { _ in
            selection.selectAll()
        }
    }
    
    /// Clears the selection
    public func selectNone () {
        withTerminal { _ in
            selection.selectNone()
        }
    }

    /// Sets the selection to the given buffer positions, scrollback included.
    ///
    /// A host can use this to highlight a region without a drag gesture, for
    /// example the cells of a search match. The selection looks and copies
    /// the same as one the user made. The end is exclusive, except that an
    /// end in the last column includes that column. Positions outside the
    /// buffer are clamped to it.
    public func setSelectionRange(start: Position, end: Position) {
        withTerminal { terminal in
            var adjustedStart = start
            var adjustedEnd = end
            #if os(iOS) || os(visionOS)
            if selection.exclusiveEnd {
                let cols = terminal.displayBuffer.cols
                if cols > 0 {
                    let clampedStart = selection.clamp(terminal.displayBuffer, start)
                    let clampedEnd = selection.clamp(terminal.displayBuffer, end)
                    switch Position.compare(clampedStart, clampedEnd) {
                    case .before where clampedEnd.col == cols - 1:
                        adjustedEnd = Position(col: cols, row: clampedEnd.row)
                    case .after where clampedStart.col == cols - 1:
                        adjustedStart = Position(col: cols, row: clampedStart.row)
                    default:
                        break
                    }
                }
            }
            #endif
            selection.setSelection(start: adjustedStart, end: adjustedEnd)
        }
    }

    /// Selects the output of one OSC 133 command, as whole rows.
    ///
    /// The selection is a row selection, as a triple-click makes: the copy
    /// includes the last column, and Shift-click extends it by whole rows.
    /// The search and the selection occur in one hold of the terminal lock,
    /// so output that arrives during the call cannot move the rows. The rows
    /// are the ones ``semanticCommandOutputRows(forPromptAt:)`` returns.
    ///
    /// - Parameter promptRow: A buffer row that opens a primary prompt. When
    ///   nil, the newest command that has output is used.
    /// - Returns: true when the output is selected. false when there is no
    ///   such output, or while the alternate buffer is shown. The current
    ///   selection does not change.
    @discardableResult
    public func selectSemanticCommandOutput(forPromptAt promptRow: Int? = nil) -> Bool {
        withTerminal { terminal in
            guard !terminal.isCurrentBufferAlternate,
                  let rows = terminal.buffer.semanticCommandOutputRows(forPromptAt: promptRow) else {
                return false
            }
            selection.select(rows: rows)
            return true
        }
    }

}

/// Token bucket shared by macOS wheel and iOS finger-to-wheel reporting, and by the cursor keys
/// Alternate Scroll Mode generates in their place.
///
/// Accelerated gestures can represent hundreds of lines in one event. Bounding generated input
/// keeps a slow terminal application from being overwhelmed while preserving a small immediate
/// burst for a deliberate gesture.
struct WheelReportBudget {
    static let reportsPerSecond: Double = 100
    static let burst = 6

    private var allowance: Double = Double(Self.burst)
    private var stampNanoseconds: UInt64

    init(nowNanoseconds: UInt64 = DispatchTime.now().uptimeNanoseconds) {
        stampNanoseconds = nowNanoseconds
    }

    /// A classic wheel event is one notch however far acceleration says it travelled, because a
    /// mouse report is a notch and the application chooses how far a notch scrolls.
    static func requestedReports(lineCount: Int, isPrecise: Bool) -> Int {
        guard lineCount != 0 else { return 0 }
        return isPrecise ? requestedKeys(lineCount: lineCount) : 1
    }

    /// A cursor key carries its own distance, so an accelerated event keeps its line count up to
    /// the burst and only the rate is bounded.
    static func requestedKeys(lineCount: Int) -> Int {
        Int(min(lineCount.magnitude, UInt(burst)))
    }

    mutating func grant(
        _ wanted: Int,
        nowNanoseconds: UInt64 = DispatchTime.now().uptimeNanoseconds
    ) -> Int {
        guard wanted > 0 else { return 0 }
        let elapsedNanoseconds: UInt64
        if nowNanoseconds >= stampNanoseconds {
            elapsedNanoseconds = nowNanoseconds - stampNanoseconds
            stampNanoseconds = nowNanoseconds
        } else {
            elapsedNanoseconds = 0
        }
        let elapsed = Double(elapsedNanoseconds) / 1_000_000_000
        allowance = min(
            Double(Self.burst),
            allowance + elapsed * Self.reportsPerSecond)
        let granted = min(wanted, Int(allowance))
        allowance -= Double(granted)
        return granted
    }
}

/// Fractional wheel or finger travel retained only within one gesture and one route.
///
/// Sub-cell movement is banked for the route that produced it. Travel that was reported to the
/// application must not scroll locally when a modifier arrives, and travel that was handled
/// locally must not become part of a report when the modifier lifts, so a change of route starts
/// the bank over.
struct WheelDistanceAccumulator<Route: Equatable> {
    private(set) var remainder: CGFloat = 0
    private var route: Route?

    mutating func reset() {
        remainder = 0
        route = nil
    }

    mutating func takeWholeLines(distance: CGFloat, cellHeight: CGFloat, route: Route) -> Int {
        guard cellHeight > 0 else { return 0 }
        if route != self.route {
            remainder = 0
            self.route = route
        }
        remainder += distance
        let lines = Int(remainder / cellHeight)
        remainder -= CGFloat(lines) * cellHeight
        return lines
    }
}

enum ProgramScrollRoute: Equatable {
    case mouse
    case cursorKeys
    case none
}

struct ProgramScrollRouting {
    static func route(
        allowMouseReporting: Bool,
        shiftBypassesMouseReporting: Bool,
        mouseTracking: Bool,
        alternateBuffer: Bool,
        alternateScrollMode: Bool
    ) -> ProgramScrollRoute {
        guard allowMouseReporting, !shiftBypassesMouseReporting else { return .none }
        if mouseTracking {
            return .mouse
        }
        if alternateBuffer && alternateScrollMode {
            return .cursorKeys
        }
        return .none
    }

    /// An alternate buffer is captured even when Alternate Scroll Mode is reset. It has no local
    /// scrollback, so allowing UIScrollView to pan it only exposes empty space.
    static func capturesGesture(
        allowMouseReporting: Bool,
        mouseTracking: Bool,
        alternateBuffer: Bool
    ) -> Bool {
        allowMouseReporting && (mouseTracking || alternateBuffer)
    }
}

extension TerminalViewDelegate {
    public func kittyClipboardCapabilities(source: TerminalView) -> KittyClipboardCapabilities {
        []
    }

    public func kittyClipboardAvailableMimeTypes(
        source: TerminalView,
        location: KittyClipboardLocation
    ) -> [String]? {
        nil
    }

    public func kittyClipboardRead(
        source: TerminalView,
        location: KittyClipboardLocation,
        mimeType: String
    ) -> KittyClipboardReadResult? {
        nil
    }

    public func kittyClipboardWrite(
        source: TerminalView,
        location: KittyClipboardLocation,
        content: KittyClipboardWriteContent
    ) -> KittyClipboardWriteResult {
        .unsupported
    }

    public func kittyClipboardRequestPermission(
        source: TerminalView,
        request: KittyClipboardPermissionRequest
    ) -> KittyClipboardPermissionResult {
        .deny
    }

    public func progressReport(source: TerminalView, report: Terminal.ProgressReport) {
    }

    public func notification(source: TerminalView, title: String, body: String) {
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

#endif // !SWIFTTERM_EMBEDDED
