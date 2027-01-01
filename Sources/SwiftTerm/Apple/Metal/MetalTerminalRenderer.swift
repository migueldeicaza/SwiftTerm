#if !SWIFTTERM_EMBEDDED
#if os(macOS) || os(iOS) || os(visionOS)
import Foundation
import Accelerate
#if canImport(os)
import os
#endif
import CoreText
import Metal
import MetalKit
#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct GlyphKey: Hashable {
    let rasterFontToken: UInt32
    let glyph: CGGlyph
    /// True only when macOS font smoothing is enabled and this glyph is drawn
    /// dark-on-light; false otherwise so both polarities coexist in the atlas
    /// without flushing on selections, inverse video, or visual bells.
    let darkOnLight: Bool

    init(rasterFontToken: UInt32, glyph: CGGlyph, darkOnLight: Bool = false) {
        self.rasterFontToken = rasterFontToken
        self.glyph = glyph
        self.darkOnLight = darkOnLight
    }
}

private struct CoreTextFontIdentity: Hashable {
    let font: CTFont
    private let coreTextHash: CFHashCode

    init(_ font: CTFont) {
        self.font = font
        coreTextHash = CFHash(font)
    }

    static func == (lhs: CoreTextFontIdentity, rhs: CoreTextFontIdentity) -> Bool {
        CFEqual(lhs.font, rhs.font)
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(coreTextHash)
    }
}

private struct ProfileFullFontIdentity: Hashable {
    let rasterFont: CoreTextFontIdentity
    let fittingFont: CoreTextFontIdentity
    let renderingScale: CGFloat
}

private struct ProfileFullGlyphKey: Hashable {
    let fullFontToken: UInt32
    let glyph: CGGlyph
}

/// Bounded, renderer-owned cache for platform color-space conversions.
///
/// Each entry retains its color. This prevents an object address from being
/// reused for a different color while its identity remains in the cache.
/// Dynamic platform colors are resolved into frame values on the main actor
/// before they reach this render-owned cache.
final class MetalColorSIMDCache {
    let maxEntries: Int
    private var entries: [ObjectIdentifier: SIMD4<Float>] = [:]
    private var retainedColors: [TTColor] = []

    init(maxEntries: Int = 4_096) {
        precondition(maxEntries > 0)
        self.maxEntries = maxEntries
        entries.reserveCapacity(min(maxEntries, 1_024))
        retainedColors.reserveCapacity(min(maxEntries, 1_024))
    }

    var count: Int { entries.count }

    /// Truecolor conversions by value, for plain rows, which carry truecolor
    /// as values rather than as platform colors. Each is the conversion of
    /// the color the shaped path makes for that value, so both paths agree.
    private var rgbEntries: [UInt32: SIMD4<Float>] = [:]
    let maxRGBEntries = 65_536

    @inline(__always)
    func value(rgb: UInt32) -> SIMD4<Float> {
        if let cached = rgbEntries[rgb] {
            return cached
        }
        let color = TTColor.make(red: CGFloat(rgb & 0xff) / 255,
                                 green: CGFloat((rgb >> 8) & 0xff) / 255,
                                 blue: CGFloat((rgb >> 16) & 0xff) / 255,
                                 alpha: 1)
        let value = convert(color)
        if rgbEntries.count >= maxRGBEntries {
            rgbEntries.removeAll(keepingCapacity: true)
        }
        rgbEntries[rgb] = value
        return value
    }

    @inline(__always)
    func value(for color: TTColor) -> SIMD4<Float> {
        let identity = ObjectIdentifier(color)
        if let cached = entries[identity] {
            return cached
        }

        let value = convert(color)
        if entries.count >= maxEntries {
            entries.removeAll(keepingCapacity: true)
            retainedColors.removeAll(keepingCapacity: true)
        }
        // Keep the object alive while its identity is a key. Cache hits then
        // read only the SIMD value and do not copy a strong reference.
        retainedColors.append(color)
        entries[identity] = value
        return value
    }

    private func convert(_ color: TTColor) -> SIMD4<Float> {
        #if os(macOS)
        let rgb = color.usingColorSpace(.deviceRGB) ?? color
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 1
        rgb.getRed(&r, green: &g, blue: &b, alpha: &a)
        return SIMD4<Float>(Float(r), Float(g), Float(b), Float(a))
        #else
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 1
        if color.getRed(&r, green: &g, blue: &b, alpha: &a) {
            return SIMD4<Float>(Float(r), Float(g), Float(b), Float(a))
        }
        let cgColor = color.cgColor
        let components = cgColor.components ?? [0, 0, 0, 1]
        if components.count >= 4 {
            return SIMD4<Float>(Float(components[0]),
                                Float(components[1]),
                                Float(components[2]),
                                Float(components[3]))
        }
        if components.count == 2 {
            return SIMD4<Float>(Float(components[0]),
                                Float(components[0]),
                                Float(components[0]),
                                Float(components[1]))
        }
        return SIMD4<Float>(0, 0, 0, 1)
        #endif
    }
}

/// Gives equivalent Core Text fonts one renderer-owned atlas token.
///
/// Core Text equality includes size, matrix, and variation attributes. The
/// registry therefore avoids a font-name string on each glyph lookup without
/// merging font configurations that can produce different bitmaps.
final class RasterFontRegistry {
    let maxFonts: Int
    private var tokensByFont: [CoreTextFontIdentity: UInt32] = [:]
    private var nextToken: UInt32 = 1

    init(maxFonts: Int = 4_096) {
        precondition(maxFonts > 0)
        self.maxFonts = maxFonts
        tokensByFont.reserveCapacity(min(maxFonts, 64))
    }

    var count: Int { tokensByFont.count }

    func intern(_ rasterFont: CTFont) -> UInt32? {
        let identity = CoreTextFontIdentity(rasterFont)
        if let token = tokensByFont[identity] {
            return token
        }
        guard tokensByFont.count < maxFonts else {
            return nil
        }
        let token = nextToken
        nextToken &+= 1
        precondition(nextToken != 0, "atlas font token exhausted")
        tokensByFont[identity] = token
        return token
    }

    func removeAll() {
        tokensByFont.removeAll(keepingCapacity: true)
    }
}

/// Bounded negative cache for glyphs that have stable zero ink bounds.
final class PermanentEmptyGlyphCache {
    let maxEntries: Int
    private var values: Set<GlyphKey> = []
    private(set) var evictionCount = 0
    private(set) var highWaterCount = 0

    init(maxEntries: Int = 4_096) {
        precondition(maxEntries > 0)
        self.maxEntries = maxEntries
        values.reserveCapacity(min(maxEntries, 1_024))
    }

    var count: Int { values.count }

    func contains(_ key: GlyphKey) -> Bool {
        values.contains(key)
    }

    func insert(_ key: GlyphKey) {
        if values.contains(key) {
            return
        }
        if values.count >= maxEntries {
            values.removeAll(keepingCapacity: true)
            evictionCount += 1
        }
        values.insert(key)
        highWaterCount = max(highWaterCount, values.count)
    }

    func removeAll() {
        guard !values.isEmpty else { return }
        values.removeAll(keepingCapacity: true)
        evictionCount += 1
    }
}

private struct RetainedFontIdentity: Hashable {
    let font: CTFont
    private let identifier: ObjectIdentifier

    init(_ font: CTFont) {
        self.font = font
        identifier = ObjectIdentifier(font)
    }

    static func == (lhs: RetainedFontIdentity, rhs: RetainedFontIdentity) -> Bool {
        lhs.identifier == rhs.identifier
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(identifier)
    }
}

private struct ScaledFontKey: Hashable {
    let sourceFont: CoreTextFontIdentity
    let scale: CGFloat
}

/// Bounded cache of the fonts rescaled to the backing pixel size.
///
/// The key is the font's value, not its object: Core Text returns a new object
/// for a substitute face with each line it lays out. Core Text equality covers
/// size, matrix, variation and feature settings. Fonts that it treats as equal
/// already share one raster token.
final class ScaledFontCache {
    let maxEntries: Int
    private var fonts: [ScaledFontKey: CTFont] = [:]

    init(maxEntries: Int = 1_024) {
        precondition(maxEntries > 0)
        self.maxEntries = maxEntries
        fonts.reserveCapacity(min(maxEntries, 64))
    }

    var count: Int { fonts.count }

    func scaled(_ font: CTFont, by scale: CGFloat) -> CTFont {
        let key = ScaledFontKey(sourceFont: CoreTextFontIdentity(font), scale: scale)
        if let cached = fonts[key] {
            return cached
        }
        let scaled = CTFontCreateCopyWithAttributes(font, CTFontGetSize(font) * scale, nil, nil)
        if fonts.count >= maxEntries {
            fonts.removeAll(keepingCapacity: true)
        }
        fonts[key] = scaled
        return scaled
    }

    func removeAll() {
        fonts.removeAll(keepingCapacity: true)
    }
}

struct GlyphEntry {
    let region: AtlasRegion
    let size: CGSize
    let bearing: CGPoint
    let isColor: Bool
    let atlasKind: GlyphAtlasKind
}

struct ResolvedGlyph {
    let entry: GlyphEntry
    /// Present only when the drawable miss already required metrics.
    let metricsFromMiss: GlyphMetrics?

    func fitMetrics(columnWidth: Int, required: Bool = false,
                    lookup: () -> GlyphMetrics) -> GlyphFitMetricsResolution {
        // Placement policies (host glyph fallback) need metrics for
        // single-column glyphs too; `required` bypasses the width early-out.
        guard columnWidth >= 2 || required else {
            return GlyphFitMetricsResolution(metrics: nil, origin: .notNeeded)
        }
        if let metricsFromMiss {
            return GlyphFitMetricsResolution(metrics: metricsFromMiss,
                                             origin: .drawableMiss)
        }
        return GlyphFitMetricsResolution(metrics: lookup(), origin: .metricsCache)
    }
}

enum GlyphFitMetricsOrigin: Equatable {
    case notNeeded
    case drawableMiss
    case metricsCache
}

struct GlyphFitMetricsResolution {
    let metrics: GlyphMetrics?
    let origin: GlyphFitMetricsOrigin
}

enum GlyphBitmapCacheLookup {
    case drawable(GlyphEntry)
    case permanentEmpty
    case miss
}

/// Keeps bitmap and permanent-empty results behind the same raster key.
final class GlyphBitmapResultCache {
    private var drawables: [GlyphKey: GlyphEntry] = [:]
    private let permanentEmpty: PermanentEmptyGlyphCache

    init(maximumEmptyEntries: Int = 4_096) {
        permanentEmpty = PermanentEmptyGlyphCache(maxEntries: maximumEmptyEntries)
    }

    var emptyEvictionCount: Int { permanentEmpty.evictionCount }
    var emptyHighWaterCount: Int { permanentEmpty.highWaterCount }

    func lookup(_ key: GlyphKey) -> GlyphBitmapCacheLookup {
        if let entry = drawables[key] {
            return .drawable(entry)
        }
        if permanentEmpty.contains(key) {
            return .permanentEmpty
        }
        return .miss
    }

    func storeDrawable(_ entry: GlyphEntry, for key: GlyphKey) {
        drawables[key] = entry
    }

    func storePermanentEmpty(_ key: GlyphKey) {
        permanentEmpty.insert(key)
    }

    func removeDrawables() {
        drawables.removeAll(keepingCapacity: true)
    }

    func removeAll() {
        removeDrawables()
        permanentEmpty.removeAll()
    }
}

enum GlyphAtlasKind {
    case grayscale
    case color
}

struct GlyphVertex {
    var position: SIMD2<Float>
    var texCoord: SIMD2<Float>
    var color: SIMD4<Float>
}

struct ColorVertex {
    var position: SIMD2<Float>
    var color: SIMD4<Float>
}

struct TextCell {
    var position: SIMD2<Float>
    var size: SIMD2<Float>
    var texOrigin: SIMD2<Float>
    var texSize: SIMD2<Float>
    var color: SIMD4<Float>
}

struct ColorCell {
    var position: SIMD2<Float>
    var size: SIMD2<Float>
    var color: SIMD4<Float>
}

struct ImageDraw {
    let texture: MTLTexture
    let vertices: [GlyphVertex]
}

struct ImageDrawBuffer {
    let texture: MTLTexture
    let buffer: MTLBuffer
    let vertexCount: Int
}

struct RowDrawData {
    var backgroundCells: [ColorCell]
    var powerlineJoinCells: [ColorCell]
    var glyphCellsGray: [TextCell]
    var glyphCellsColor: [TextCell]
    var decorationCells: [ColorCell]
    var belowBackgroundImageDraws: [ImageDraw]
    var underImageDraws: [ImageDraw]
    var placeholderImageDraws: [ImageDraw]
    var overImageDraws: [ImageDraw]
    var otherImageDraws: [ImageDraw]
}

struct RowDrawBuffers {
    var backgroundBuffer: MTLBuffer?
    var backgroundCount: Int
    var powerlineJoinBuffer: MTLBuffer?
    var powerlineJoinCount: Int
    var glyphGrayBuffer: MTLBuffer?
    var glyphGrayCount: Int
    var glyphColorBuffer: MTLBuffer?
    var glyphColorCount: Int
    var decorationBuffer: MTLBuffer?
    var decorationCount: Int
    var belowBackgroundImageBuffers: [ImageDrawBuffer]
    var underImageBuffers: [ImageDrawBuffer]
    var placeholderImageBuffers: [ImageDrawBuffer]
    var overImageBuffers: [ImageDrawBuffer]
    var otherImageBuffers: [ImageDrawBuffer]
}

/// A box drawing, block element or Powerline cell with its atlas entry and
/// color resolved.
struct PreparedCustomGlyph {
    let column: Int
    let columnWidth: Int
    let itemWidthPx: Int
    let entrySize: CGSize
    let codePoint: UInt32
    let u0: Float
    let v0: Float
    let u1: Float
    let v1: Float
    let color: SIMD4<Float>
}

struct PreparedBackground {
    let startColumn: Int
    let columnSpan: Int
    let color: SIMD4<Float>
}

/// One shaped glyph. Its horizontal extent does not depend on the row, so it
/// is final; the vertical terms are kept apart so that placing the row
/// repeats the arithmetic of a full build exactly.
struct PreparedGlyph {
    let x0: CGFloat
    let x1: CGFloat
    let coreTextY: CGFloat
    let fitDY: CGFloat
    /// The bitmap bearing scaled by the slot fit, in pixels.
    let bearingY: CGFloat
    /// The bitmap height scaled by the slot fit, in pixels.
    let height: CGFloat
    let u0: Float
    let v0: Float
    let u1: Float
    let v1: Float
    let color: SIMD4<Float>
    let usesColorAtlas: Bool
}

struct PreparedDecorationSpan {
    let x0: CGFloat
    let x1: CGFloat
    let coreTextY: CGFloat
}

/// An underline or strikethrough across one run.
struct PreparedDecoration {
    let style: UnderlineStyle
    let isDouble: Bool
    let color: SIMD4<Float>
    let thicknessPx: CGFloat
    /// Distance of the line's center above the baseline, in points.
    let position: CGFloat
    /// The second line of a double decoration sits this far plus one point
    /// below the first.
    let doubleGap: CGFloat
    let spans: [PreparedDecorationSpan]
}

struct PreparedImage {
    let texture: MTLTexture
    let column: Int
    let size: CGSize
}

/// The part of a row's draw data that does not depend on where the row is on
/// screen: the attributed string, shaping, glyph lookup, slot fitting and
/// colors. ``MetalTerminalRenderer`` caches it per buffer line, so a row that
/// only moved, because the screen scrolled, is placed again instead of being
/// rebuilt.
struct PreparedRow {
    var renderMode: BufferLine.RenderLineMode
    var boxDrawings: [PreparedCustomGlyph] = []
    var blockElements: [PreparedCustomGlyph] = []
    var powerlineGlyphs: [PreparedCustomGlyph] = []
    var backgrounds: [PreparedBackground] = []
    var glyphs: [PreparedGlyph] = []
    var decorations: [PreparedDecoration] = []
    var images: [PreparedImage] = []
    var kittyPlaceholders: [KittyPlaceholderCell] = []
}

/// What a row's pixels depend on besides the line's own cells, its screen
/// position and the frame-wide ``CacheSignature``.
struct RowCacheInputs {
    /// The selected columns, from the row's buffer position.
    var selection: Range<Int>?
    /// The hovered link's columns, in the hover highlight modes. In the
    /// other modes, the columns of the detected URLs.
    var link: [Range<Int>]
    /// The columns of the search matches, for "highlight all matches".
    var searchMatches: [Range<Int>]
    var images: [SnapshotImage]
    var hasBidiLayout: Bool

    private static func linkRanges(forRow absoluteRow: Int,
                                   in ranges: [Terminal.LinkMatch.RowRange]?) -> [Range<Int>] {
        guard let ranges else { return [] }
        var result: [Range<Int>] = []
        for item in ranges where item.row == absoluteRow {
            result.append(item.range)
        }
        return result
    }

    init(row: TerminalSnapshot.Row, absoluteRow: Int, context: SnapshotRenderContext) {
        selection = context.selection.columns(forRow: absoluteRow)
        searchMatches = context.searchMatchColumns(forRow: absoluteRow)
        switch context.linkHighlightMode {
        case .always, .alwaysWithModifier:
            // Explicit links are decided by the cells' own link payloads and
            // the modifier, which is part of the signature. The detected
            // URLs of a row can change with no change to its cells.
            link = context.detectedLinkColumns(forRow: absoluteRow)
        case .hover:
            link = Self.linkRanges(forRow: absoluteRow, in: context.linkHighlightRange)
        case .hoverWithModifier:
            link = context.commandActive
                ? Self.linkRanges(forRow: absoluteRow, in: context.linkHighlightRange)
                : []
        }
        images = row.images
        hasBidiLayout = row.bidiLayout != nil
    }

    func matches(_ other: RowCacheInputs) -> Bool {
        selection == other.selection && link == other.link &&
            searchMatches == other.searchMatches &&
            hasBidiLayout == other.hasBidiLayout &&
            images.count == other.images.count &&
            zip(images, other.images).allSatisfy { $0.hasSameValue(as: $1) }
    }
}

/// A row's cached draw data, keyed by the buffer line it shows rather than by
/// screen row, so it survives scrolling.
///
/// A class so that carrying every visible row from one frame's cache to the
/// next costs a reference, not a copy of each of its arrays.
final class RowCacheEntry {
    /// The line's content generation when `prepared` was built. With the
    /// line's identity, which keys the cache, it pins the cells.
    let sourceGeneration: UInt64
    /// The snapshot row's revision, compared only for BiDi rows (see
    /// `canReuse`). Snapshot rows are per screen position, so it is only
    /// meaningful at the same `screenRow`.
    var revision: UInt64
    let inputs: RowCacheInputs
    let prepared: PreparedRow
    /// The screen row `data` or `buffers` are placed at.
    var screenRow: Int
    /// Kept in the per-frame aggregated mode.
    var data: RowDrawData?
    /// Kept in the per-row persistent mode.
    var buffers: RowDrawBuffers?

    init(sourceGeneration: UInt64, revision: UInt64, inputs: RowCacheInputs,
         prepared: PreparedRow, screenRow: Int, data: RowDrawData?, buffers: RowDrawBuffers?) {
        self.sourceGeneration = sourceGeneration
        self.revision = revision
        self.inputs = inputs
        self.prepared = prepared
        self.screenRow = screenRow
        self.data = data
        self.buffers = buffers
    }

    func canReuse(for row: TerminalSnapshot.Row, inputs: RowCacheInputs, screenRow: Int) -> Bool {
        guard sourceGeneration == row.sourceGeneration, self.inputs.matches(inputs) else {
            return false
        }
        // A BiDi row's layout depends on the other lines of its paragraph,
        // which this line's generation does not cover. The snapshot row's
        // revision does, but only for the row at that position, so such a row
        // is reused only where it was built.
        if inputs.hasBidiLayout {
            return revision == row.revision && self.screenRow == screenRow
        }
        return true
    }
}

struct FrameDrawData {
    var backgroundCells: [ColorCell]
    var powerlineJoinCells: [ColorCell]
    var glyphCellsGray: [TextCell]
    var glyphCellsColor: [TextCell]
    var decorationCells: [ColorCell]
    var belowBackgroundImageDraws: [ImageDraw]
    var underImageDraws: [ImageDraw]
    var placeholderImageDraws: [ImageDraw]
    var overImageDraws: [ImageDraw]
    var otherImageDraws: [ImageDraw]
}

struct DrawData {
    var rows: [RowDrawBuffers]
    var frame: FrameDrawData?
    var cursorColorVertices: [ColorVertex]
    var cursorGlyphVerticesGray: [GlyphVertex]
    var cursorGlyphVerticesColor: [GlyphVertex]
}

struct KittyImageSignature: Hashable {
    let kind: UInt8
    let width: Int
    let height: Int
    let byteCount: Int
    let headHash: UInt32
}

struct ClipRect {
    let minX: Float
    let minY: Float
    let maxX: Float
    let maxY: Float
}

struct CustomGlyphKey: Hashable {
    let codePoint: UInt32
    let cellWidthPx: Int
    let cellHeightPx: Int
    let baseThicknessPx: Int
    let scale: Int
    let antiAlias: Bool
}

struct CustomGlyphEntry {
    let region: AtlasRegion
    let size: CGSize
}

struct CustomGlyphBitmap {
    let width: Int
    let height: Int
    let pixels: [UInt8]
}

struct KittyCacheStamp: Hashable {
    let imagesCount: Int
    let placementsCount: Int
    let generation: UInt64
    let cellWidth: Int
    let cellHeight: Int
}

/// Frame-wide inputs to every row's draw data. A change drops the row cache.
/// The scroll position is deliberately not one: rows are cached per buffer
/// line and placed at their screen row each frame.
struct CacheSignature: Hashable {
    let scale: Double
    let cellWidth: Double
    let cellHeight: Double
    let viewWidth: Double
    let viewHeight: Double
    let rows: Int
    let cols: Int
    let fontName: String
    let fontSize: Double
    let fontCascadeSignature: UInt64
    let isAltBuffer: Bool
    let kittyStamp: KittyCacheStamp
    let bidiHostPolicy: BidiHostPolicy
    let attributeContextIdentity: UInt64
    let glyphFallbackIdentity: UInt64
    let textBlinkVisible: Bool
    let linkHighlightMode: LinkHighlightMode
    let enableOsc8Hyperlinks: Bool
    /// The modifier, in the highlight modes that read it.
    let linkModifierActive: Bool
    let customBlockGlyphs: Bool
    let antiAliasCustomBlockGlyphs: Bool
    let fontSmoothing: Bool
    let imageScale: Double
}

struct MetalProfileCounters {
    var metricsCacheLookups = 0
    var metricsCacheHits = 0
    var metricsCacheMisses = 0
    var glyphAtlasLookups = 0
    var glyphAtlasHits = 0
    var glyphAtlasMisses = 0
    var permanentEmptyHits = 0
    var fullGlyphCacheMisses = 0
    var rasterizations = 0
    var bitmapRasterizationResults = 0
    var emptyRasterizationResults = 0
    var transientRasterizationFailures = 0
    var glyphBoundsQueries = 0
    var glyphDrawCalls = 0
    var negativeCacheEvictions = 0
    var negativeCacheHighWater = 0
    var rasterFontRegistryLookups = 0
    var rasterFontRegistryHits = 0
    var rasterFontRegistryMisses = 0
    var rasterFontRegistryHighWater = 0
    var rasterFontRegistryTeardowns = 0
    var drawableHitsAvoidedMetricsLookup = 0
    var drawableHitsRequiredMetricsLookup = 0
    var metricsReusedFromDrawableMiss = 0
    var metricsFontRegistryHighWater = 0
    var fullIdentityTokensAliasingRasterIdentity = 0
    var fullCacheKeysAliasingRasterGlyphKey = 0
    var grayscaleAtlasGrows = 0
    var colorAtlasGrows = 0
    var grayscaleAtlasResets = 0
    var colorAtlasResets = 0
    var metricsEntryLimitResets = 0
    var metricsFontLimitResets = 0
    var rowsRebuilt = 0
    var atlasInvalidationBuildAttempts = 0

    mutating func add(_ other: MetalProfileCounters) {
        metricsCacheLookups += other.metricsCacheLookups
        metricsCacheHits += other.metricsCacheHits
        metricsCacheMisses += other.metricsCacheMisses
        glyphAtlasLookups += other.glyphAtlasLookups
        glyphAtlasHits += other.glyphAtlasHits
        glyphAtlasMisses += other.glyphAtlasMisses
        permanentEmptyHits += other.permanentEmptyHits
        fullGlyphCacheMisses += other.fullGlyphCacheMisses
        rasterizations += other.rasterizations
        bitmapRasterizationResults += other.bitmapRasterizationResults
        emptyRasterizationResults += other.emptyRasterizationResults
        transientRasterizationFailures += other.transientRasterizationFailures
        glyphBoundsQueries += other.glyphBoundsQueries
        glyphDrawCalls += other.glyphDrawCalls
        negativeCacheEvictions += other.negativeCacheEvictions
        negativeCacheHighWater = max(negativeCacheHighWater, other.negativeCacheHighWater)
        rasterFontRegistryLookups += other.rasterFontRegistryLookups
        rasterFontRegistryHits += other.rasterFontRegistryHits
        rasterFontRegistryMisses += other.rasterFontRegistryMisses
        rasterFontRegistryHighWater = max(rasterFontRegistryHighWater,
                                          other.rasterFontRegistryHighWater)
        rasterFontRegistryTeardowns += other.rasterFontRegistryTeardowns
        drawableHitsAvoidedMetricsLookup += other.drawableHitsAvoidedMetricsLookup
        drawableHitsRequiredMetricsLookup += other.drawableHitsRequiredMetricsLookup
        metricsReusedFromDrawableMiss += other.metricsReusedFromDrawableMiss
        metricsFontRegistryHighWater = max(metricsFontRegistryHighWater,
                                           other.metricsFontRegistryHighWater)
        fullIdentityTokensAliasingRasterIdentity +=
            other.fullIdentityTokensAliasingRasterIdentity
        fullCacheKeysAliasingRasterGlyphKey += other.fullCacheKeysAliasingRasterGlyphKey
        grayscaleAtlasGrows += other.grayscaleAtlasGrows
        colorAtlasGrows += other.colorAtlasGrows
        grayscaleAtlasResets += other.grayscaleAtlasResets
        colorAtlasResets += other.colorAtlasResets
        metricsEntryLimitResets += other.metricsEntryLimitResets
        metricsFontLimitResets += other.metricsFontLimitResets
        rowsRebuilt += other.rowsRebuilt
        atlasInvalidationBuildAttempts += other.atlasInvalidationBuildAttempts
    }
}

/// A font interned for raw glyph-metrics lookup.
///
/// The token is monotonic for the renderer lifetime. The cache can discard a
/// generation, but it never gives that generation's tokens to later fonts.
struct GlyphMetricsFont {
    fileprivate(set) var token: UInt32
    let font: CTFont
    let fittingFont: CTFont
    let renderingScale: CGFloat
    fileprivate(set) var generation: UInt64
}

private struct RegisteredMetricsFont {
    let font: CTFont
    let fittingFont: CTFont
    let renderingScale: CGFloat
}

private struct MetricsFontIdentity: Hashable {
    let rasterFont: CoreTextFontIdentity
    let fittingFont: CoreTextFontIdentity
    let renderingScale: CGFloat
}

private struct GlyphMetricsCacheKey: Hashable {
    let fontToken: UInt32
    let glyph: CGGlyph
}

fileprivate enum GlyphMetricsDiscardReason {
    case entryLimit
    case fontLimit
}

struct GlyphMetricsLookup {
    let metrics: GlyphMetrics
    let wasHit: Bool
}

/// Renderer-local cache shared by rasterization and slot fitting.
///
/// The render thread is the only caller. A clear-all eviction bounds both the
/// metrics and retained-font registries without adding LRU work to a lookup.
final class GlyphMetricsCache {
    let maxEntries: Int
    let maxFonts: Int

    private var values: [GlyphMetricsCacheKey: GlyphMetrics] = [:]
    private var tokensByFont: [MetricsFontIdentity: UInt32] = [:]
    private var fontsByToken: [UInt32: RegisteredMetricsFont] = [:]
    private var nextToken: UInt32 = 1
    private(set) var generation: UInt64 = 1
    private(set) var fontRegistryHighWater = 0
    fileprivate var lastDiscardReason: GlyphMetricsDiscardReason?

#if DEBUG
    private(set) var hitCount = 0
    private(set) var missCount = 0
#endif

    // The unicode/symbols benchmark shapes to about 46,000 distinct keys.
    // A 65,536-entry bound keeps one full pass warm.
    // At Swift Dictionary's target load, the 8-byte key and 56-byte value use
    // about 5.4 MiB at the entry limit. Control storage and the 1,024 retained
    // font references keep the incremental total below 8 MiB.
    init(maxEntries: Int = 65_536, maxFonts: Int = 1_024) {
        precondition(maxEntries > 0 && maxFonts > 0)
        self.maxEntries = maxEntries
        self.maxFonts = maxFonts
        // Do not pay the full bound when a terminal uses only a small glyph set.
        // The dictionary grows during cold misses and does not allocate on warm hits.
        values.reserveCapacity(min(maxEntries, 4_096))
        tokensByFont.reserveCapacity(min(maxFonts, 64))
        fontsByToken.reserveCapacity(min(maxFonts, 64))
    }

    var count: Int { values.count }
    var fontRegistryCount: Int { fontsByToken.count }

    /// Interns one complete metrics context. Core Text equality coalesces
    /// equivalent fonts and keeps different raster or fitting configurations
    /// distinct without a large key for each glyph.
    func intern(font: CTFont, fittingFont: CTFont? = nil,
                renderingScale: CGFloat = 1) -> GlyphMetricsFont {
        let fittingFont = fittingFont ?? font
        let identity = MetricsFontIdentity(rasterFont: CoreTextFontIdentity(font),
                                           fittingFont: CoreTextFontIdentity(fittingFont),
                                           renderingScale: renderingScale)
        if let token = tokensByFont[identity] {
            let registered = fontsByToken[token]!
            return GlyphMetricsFont(token: token, font: registered.font,
                                    fittingFont: registered.fittingFont,
                                    renderingScale: registered.renderingScale,
                                    generation: generation)
        }
        if fontsByToken.count >= maxFonts {
            discardGeneration(reason: .fontLimit)
        }
        let token = nextToken
        nextToken &+= 1
        precondition(nextToken != 0, "glyph metrics font token exhausted")
        tokensByFont[identity] = token
        fontsByToken[token] = RegisteredMetricsFont(font: font,
                                                    fittingFont: fittingFont,
                                                    renderingScale: renderingScale)
        fontRegistryHighWater = max(fontRegistryHighWater, fontsByToken.count)
        return GlyphMetricsFont(token: token, font: font,
                                fittingFont: fittingFont,
                                renderingScale: renderingScale,
                                generation: generation)
    }

    /// Returns raw metrics and updates a stale run token after cache eviction.
    func metrics(font: inout GlyphMetricsFont, glyph: CGGlyph) -> GlyphMetricsLookup {
        if font.generation != generation {
            font = intern(font: font.font, fittingFont: font.fittingFont,
                          renderingScale: font.renderingScale)
        }
        var key = GlyphMetricsCacheKey(fontToken: font.token, glyph: glyph)
        if let cached = values[key] {
#if DEBUG
            hitCount += 1
#endif
            return GlyphMetricsLookup(metrics: cached, wasHit: true)
        }

#if DEBUG
        missCount += 1
#endif
        let result = GlyphMetrics.measure(font: font.font, glyph: glyph,
                                          fittingFont: font.fittingFont,
                                          renderingScale: font.renderingScale)

        if values.count >= maxEntries {
            discardGeneration(reason: .entryLimit)
            font = intern(font: font.font, fittingFont: font.fittingFont,
                          renderingScale: font.renderingScale)
            key = GlyphMetricsCacheKey(fontToken: font.token, glyph: glyph)
        }
        values[key] = result
        return GlyphMetricsLookup(metrics: result, wasHit: false)
    }

    private func discardGeneration(reason: GlyphMetricsDiscardReason) {
        values.removeAll(keepingCapacity: true)
        tokensByFont.removeAll(keepingCapacity: true)
        fontsByToken.removeAll(keepingCapacity: true)
        generation &+= 1
        precondition(generation != 0, "glyph metrics generation exhausted")
        lastDiscardReason = reason
    }
}

/// Cross-thread redraw and cursor-blink state for one renderer.
///
/// Completion handlers and the main-actor blink timer capture this checked
/// owner instead of capturing the non-Sendable renderer.
final class MetalRedrawState: Sendable {
    typealias RedrawCallback = @Sendable () -> Void

    private struct State: Sendable {
        var pendingRedraw = false
        var cursorBlinkOn = true
        var cursorBlinkWanted = false
        var callbackConfigured = false
        var callback: RedrawCallback?
    }

    private let state = Locked(State())

    func configure(callback: @escaping RedrawCallback) {
        state.withLock { state in
            precondition(!state.callbackConfigured,
                         "Metal redraw callback configured twice")
            state.callbackConfigured = true
            state.callback = callback
        }
    }

    var callback: RedrawCallback? {
        state.withLock { $0.callback }
    }

    func requestRedraw() {
        let callback = state.withLock { $0.callback }
        callback?()
    }

    func markPendingRedraw() {
        state.withLock { $0.pendingRedraw = true }
    }

    func consumePendingRedraw() -> Bool {
        state.withLock { state in
            let pending = state.pendingRedraw
            state.pendingRedraw = false
            return pending
        }
    }

    var cursorBlinkOn: Bool {
        state.withLock { $0.cursorBlinkOn }
    }

    var cursorBlinkWanted: Bool {
        state.withLock { $0.cursorBlinkWanted }
    }

    /// Returns true when the main-actor timer must change.
    func setCursorBlinkWanted(_ wanted: Bool) -> Bool {
        state.withLock { state in
            let changed = state.cursorBlinkWanted != wanted
            state.cursorBlinkWanted = wanted
            if changed && !wanted {
                state.cursorBlinkOn = true
            }
            return changed
        }
    }

    func resetCursorBlink() {
        state.withLock { $0.cursorBlinkOn = true }
    }

    func toggleCursorBlink() {
        state.withLock { $0.cursorBlinkOn.toggle() }
    }
}

private final class MetalCursorBlinkLifetime: Sendable {
    private let active = Locked(true)

    func stop() {
        active.withLock { $0 = false }
    }

    var isActive: Bool {
        active.withLock { $0 }
    }
}

/// Owns the run-loop timer. All Timer access stays on the main actor.
@MainActor
final class MetalCursorBlinkController {
    private let redrawState: MetalRedrawState
    private let interval: TimeInterval
    private let lifetime = MetalCursorBlinkLifetime()
    private var timer: Timer?

    init(redrawState: MetalRedrawState, interval: TimeInterval = 0.7) {
        precondition(interval > 0)
        self.redrawState = redrawState
        self.interval = interval
    }

    deinit {
        // Timer's run loop can retain it until the next firing. The callback
        // sees this flag, invalidates itself, and performs no redraw work.
        lifetime.stop()
    }

    var isRunning: Bool { timer != nil }

    func apply(shouldBlink: Bool) {
        // Several changes can queue before main drains them. Apply only the
        // latest value published by the render thread.
        guard redrawState.cursorBlinkWanted == shouldBlink else { return }

        if shouldBlink {
            guard timer == nil else { return }
            redrawState.resetCursorBlink()
            let redrawState = redrawState
            let lifetime = lifetime
            timer = Timer.scheduledTimer(withTimeInterval: interval,
                                         repeats: true) { timer in
                guard lifetime.isActive else {
                    timer.invalidate()
                    return
                }
                redrawState.toggleCursorBlink()
                redrawState.requestRedraw()
            }
        } else {
            shutdown()
        }
    }

    func shutdown() {
        timer?.invalidate()
        timer = nil
        redrawState.resetCursorBlink()
    }

    /// Restarts the interval with the cursor visible. If input arrives more
    /// frequently than the interval, the cursor never reaches its hidden phase.
    func resetAfterInput() {
        guard redrawState.cursorBlinkWanted else { return }
        timer?.invalidate()
        timer = nil
        redrawState.resetCursorBlink()
        redrawState.requestRedraw()
        apply(shouldBlink: true)
    }
}

final class MetalTerminalRenderer {
#if canImport(os)
    private static let profileLog = OSLog(subsystem: "org.tirania.SwiftTerm", category: "MetalProfile")
    private static let profileEnabled = ProcessInfo.processInfo.environment["SWIFTTERM_PROFILE"] == "1"
#endif
    private let renderSurface: (any MetalRenderSurface)?
    /// The render-thread surface this renderer draws into, or nil for a
    /// main-actor target. Immutable and `Sendable`: a host can acquire a
    /// drawable from it without holding the renderer, then hand the frame to
    /// ``render(acquiredFrame:)``.
    var detachedSurface: (any MetalRenderSurface)? { renderSurface }
    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let textPipeline: MTLRenderPipelineState
    private let textGrayPipeline: MTLRenderPipelineState
    private let textGrayLinearPipeline: MTLRenderPipelineState
    private let colorPipeline: MTLRenderPipelineState
    private let cellTextPipeline: MTLRenderPipelineState
    private let cellTextGrayPipeline: MTLRenderPipelineState
    private let cellTextGrayLinearPipeline: MTLRenderPipelineState
    private let cellColorPipeline: MTLRenderPipelineState
    /// Cell backgrounds that replace the pass clear instead of blending over
    /// it; see `SnapshotRenderContext.translucentCellBackgroundAlpha`.
    private let cellBackgroundReplacePipeline: MTLRenderPipelineState
    private let sampler: MTLSamplerState
    private let textureLoader: MTKTextureLoader
    /// Largest texture width or height the device accepts. Images above it are
    /// scaled down before upload. Tests lower it to exercise the scaling.
    var maximumTextureDimension: Int
    private let bufferPool: BufferPool
    private let shaperCache = ShaperCache(maxEntries: 2048)
    private let grayscaleAtlas: GlyphAtlas
    private let colorAtlas: GlyphAtlas
    private let rasterizer = CoreTextGlyphRasterizer()
    private let glyphBitmapResultCache = GlyphBitmapResultCache()
    private let rasterFontRegistry = RasterFontRegistry()
    /// Whether a raster font can hold colour glyphs, by raster font token.
    /// Tokens are never rebound, so an entry stays true for its token; the
    /// table is emptied with the registry only to bound it.
    private var colorCapableRasterFonts: [UInt32: Bool] = [:]
    private let glyphMetricsCache = GlyphMetricsCache()
    private let colorSIMDCache = MetalColorSIMDCache()
    // Profiling-only identity comparison. These maps stay empty when
    // SWIFTTERM_PROFILE_STATS is off and stop accepting new values at their
    // fixed bounds.
    private var profileFullFontTokens: [ProfileFullFontIdentity: UInt32] = [:]
    private var profileFirstFullFontByRaster: [UInt32: UInt32] = [:]
    private var profileFullGlyphKeys: Set<ProfileFullGlyphKey> = []
    private var profileFirstFullGlyphByRaster: [GlyphKey: ProfileFullGlyphKey] = [:]
    private var nextProfileFullFontToken: UInt32 = 1
    private var metricsCacheGeneration: UInt64 = 1
    private let scaledFontCache = ScaledFontCache()
    private var customGlyphCache: [CustomGlyphKey: CustomGlyphEntry] = [:]
    private let imageTextureCache = NSMapTable<AnyObject, MTLTexture>(keyOptions: .weakMemory, valueOptions: .strongMemory)
    private var kittyTextureCache: [UInt32: (signature: KittyImageSignature, texture: MTLTexture)] = [:]
    /// Keyed by the identity of the buffer line each visible row shows.
    private var rowCache: [ObjectIdentifier: RowCacheEntry] = [:]
    private var cacheSignature: CacheSignature?
    private var atlasInvalidatedDuringBuild = false
    private let redrawState: MetalRedrawState
    private let cursorBlinkController: MetalCursorBlinkController
    private let frameSemaphore = DispatchSemaphore(value: 1)
    private let redrawLock = NSLock()
    private var activeProfileCounters = MetalProfileCounters()
    private var totalProfileCounters = MetalProfileCounters()
    private var profileResetGeneration: UInt64 = 0
    private var preparedSnapshot: (snapshot: TerminalSnapshot,
                                   context: SnapshotRenderContext)?

    /// Testing hook: block until the GPU finishes, so the drawable texture can
    /// be read back. Never set in production; a synchronous wait on the render
    /// path is exactly what this work is trying to remove.
    var waitForCompletionAfterCommit = false

    /// Frames actually submitted to the GPU.
    ///
    /// Distinct from the frame driver's tick count on purpose: a driver that
    /// ticks without drawing looks identical in the tick counter, which is how
    /// a spin loop once reported *better* numbers than the working path while
    /// the window sat frozen.
    /// Guarded by `redrawLock`: written on the render loop, read from main.
    private var completedRenderCount = 0

    var completedRenders: Int {
        get {
            redrawLock.lock()
            defer { redrawLock.unlock() }
            return completedRenderCount
        }
    }

    var profileCounters: MetalProfileCounters {
        redrawLock.lock()
        defer { redrawLock.unlock() }
        return totalProfileCounters
    }

    func resetRenderCounter() {
        redrawLock.lock()
        completedRenderCount = 0
        totalProfileCounters = MetalProfileCounters()
        profileResetGeneration &+= 1
        redrawLock.unlock()
    }

    private func beginProfileBuild() -> UInt64? {
        guard ProfilingStats.enabled else { return nil }
        activeProfileCounters = MetalProfileCounters()
        redrawLock.lock()
        let generation = profileResetGeneration
        redrawLock.unlock()
        return generation
    }

    private func commitProfileBuild(generation: UInt64?) {
        guard let generation else { return }
        redrawLock.lock()
        if generation == profileResetGeneration {
            totalProfileCounters.add(activeProfileCounters)
        }
        redrawLock.unlock()
    }

    /// Testing hook: retains the texture this renderer actually drew into.
    ///
    /// Necessary because asking the surface for a drawable a second time
    /// returns a *different* one from the pool, not the frame just rendered —
    /// comparing that instead silently compares uninitialised memory.
    var capturesRenderedTexture = false
    private(set) var lastRenderedTexture: MTLTexture?

    /// Testing hook: retains the draw data of the last frame built, so a test
    /// can compare the vertex data a cached row draws with a fresh build's.
    var capturesDrawData = false
    private(set) var lastDrawData: DrawData?

    /// Testing hook: drops every cached row, so the next frame builds each row
    /// from scratch with the same glyph atlas.
    func discardRowCache() {
        rowCache.removeAll()
    }

    /// Asks the host to schedule a frame. A callback rather than a reference to
    /// the view's frame driver, so the renderer needs no view access
    /// (io-gaps.md G1, WO-F1c).
    var requestRedraw: MetalRedrawState.RedrawCallback? {
        get { redrawState.callback }
        set {
            guard let newValue else { return }
            redrawState.configure(callback: newValue)
        }
    }

    /// The renderer's own text builder. Owning it, rather than calling into
    /// the view, is what frees this path from the main thread (io-gaps.md G1).
    /// It also means this cache is never shared with the Core Graphics path.
    private let textBuilder = SnapshotTextBuilder()

    /// Whether rows of plain cells are mapped straight to glyphs. Off only in
    /// tests that compare that path with the shaped one.
    var plainTextEnabled = true

    private enum PlainFontAnalysis {
        case plain(PlainTextFont)
        case notPlain
    }
    /// By font object; a font set holds the same objects frame to frame.
    private var plainTextFonts: [RetainedFontIdentity: PlainFontAnalysis] = [:]
#if DEBUG
    private var debugFrameCount = 0
    private var debugLastLogTime = CFAbsoluteTimeGetCurrent()
    private var debugRowsRebuilt = 0
    private var debugRowsCached = 0
    private var debugRowsMoved = 0
    private var debugRowsPlain = 0

    /// The last frame's rows: built from scratch, taken from the cache, and
    /// of those taken from the cache, the ones placed at a new screen row.
    var debugRowCacheCounts: (rebuilt: Int, cached: Int, moved: Int) {
        (debugRowsRebuilt, debugRowsCached, debugRowsMoved)
    }

    /// The last frame's rows built from plain cells without shaping.
    var debugPlainRowCount: Int { debugRowsPlain }

    /// Entries of the scaled-font cache.
    var debugScaledFontCount: Int { scaledFontCache.count }
#endif
#if DEBUG
    private var imageTextureFailures: Set<ObjectIdentifier> = []
    private var kittyTextureFailures: Set<UInt32> = []
#endif

    @MainActor
    init(target: any MetalRenderTarget) throws {
        guard let device = target.renderDevice ?? MTLCreateSystemDefaultDevice() else {
            throw MetalError.deviceUnavailable
        }
        let redrawState = MetalRedrawState()
        self.redrawState = redrawState
        cursorBlinkController = MetalCursorBlinkController(redrawState: redrawState)
        self.device = device
        target.renderDevice = device
        renderSurface = target.detachedRenderSurface
        self.textureLoader = MTKTextureLoader(device: device)
        self.maximumTextureDimension = GlyphAtlas.maxTextureDimension(of: device)
        self.bufferPool = BufferPool(device: device)
        guard let commandQueue = device.makeCommandQueue() else {
            throw MetalError.commandQueueUnavailable
        }
        self.commandQueue = commandQueue
        // Color glyphs (emoji) are rare on a terminal screen, so the color
        // atlas starts at the smallest size and grows when they come.
        guard let grayscaleAtlas = GlyphAtlas(device: device,
                                              maxSize: GlyphAtlas.recommendedMaxSize(device: device, format: .grayscale),
                                              format: .grayscale),
              let colorAtlas = GlyphAtlas(device: device,
                                          size: 256,
                                          maxSize: GlyphAtlas.recommendedMaxSize(device: device, format: .bgra),
                                          format: .bgra) else {
            throw MetalError.atlasUnavailable
        }
        self.grayscaleAtlas = grayscaleAtlas
        self.colorAtlas = colorAtlas
        let library = try MetalTerminalRenderer.makeLibrary(device: device)
        let pixelFormat = target.renderPixelFormat
        guard let textPipeline = MetalTerminalRenderer.makeTextPipeline(device: device,
                                                                        library: library,
                                                                        pixelFormat: pixelFormat,
                                                                        vertexName: "terminal_text_vertex",
                                                                        fragmentName: "terminal_text_fragment"),
              let textGrayPipeline = MetalTerminalRenderer.makeTextPipeline(device: device,
                                                                            library: library,
                                                                            pixelFormat: pixelFormat,
                                                                            vertexName: "terminal_text_vertex",
                                                                            fragmentName: "terminal_text_fragment_gray"),
              let textGrayLinearPipeline = MetalTerminalRenderer.makeTextPipeline(device: device,
                                                                                  library: library,
                                                                                  pixelFormat: pixelFormat,
                                                                                  vertexName: "terminal_text_vertex",
                                                                                  fragmentName: "terminal_text_fragment_gray_linear"),
              let cellTextPipeline = MetalTerminalRenderer.makeTextPipeline(device: device,
                                                                            library: library,
                                                                            pixelFormat: pixelFormat,
                                                                            vertexName: "terminal_cell_text_vertex",
                                                                            fragmentName: "terminal_text_fragment"),
              let cellTextGrayPipeline = MetalTerminalRenderer.makeTextPipeline(device: device,
                                                                                library: library,
                                                                                pixelFormat: pixelFormat,
                                                                                vertexName: "terminal_cell_text_vertex",
                                                                                fragmentName: "terminal_text_fragment_gray"),
              let cellTextGrayLinearPipeline = MetalTerminalRenderer.makeTextPipeline(device: device,
                                                                                      library: library,
                                                                                      pixelFormat: pixelFormat,
                                                                                      vertexName: "terminal_cell_text_vertex",
                                                                                      fragmentName: "terminal_text_fragment_gray_linear"),
              let colorPipeline = MetalTerminalRenderer.makeColorPipeline(device: device,
                                                                          library: library,
                                                                          pixelFormat: pixelFormat,
                                                                          vertexName: "terminal_color_vertex",
                                                                          fragmentName: "terminal_color_fragment"),
              let cellColorPipeline = MetalTerminalRenderer.makeColorPipeline(device: device,
                                                                              library: library,
                                                                              pixelFormat: pixelFormat,
                                                                              vertexName: "terminal_cell_color_vertex",
                                                                              fragmentName: "terminal_color_fragment"),
              let cellBackgroundReplacePipeline = MetalTerminalRenderer.makeColorPipeline(device: device,
                                                                                          library: library,
                                                                                          pixelFormat: pixelFormat,
                                                                                          vertexName: "terminal_cell_color_vertex",
                                                                                          fragmentName: "terminal_color_fragment",
                                                                                          blending: false) else {
            throw MetalError.pipelineCreationFailed("text/color/cell")
        }
        self.textPipeline = textPipeline
        self.textGrayPipeline = textGrayPipeline
        self.textGrayLinearPipeline = textGrayLinearPipeline
        self.colorPipeline = colorPipeline
        self.cellTextPipeline = cellTextPipeline
        self.cellTextGrayPipeline = cellTextGrayPipeline
        self.cellTextGrayLinearPipeline = cellTextGrayLinearPipeline
        self.cellColorPipeline = cellColorPipeline
        self.cellBackgroundReplacePipeline = cellBackgroundReplacePipeline
        let samplerDesc = MTLSamplerDescriptor()
        samplerDesc.minFilter = .linear
        samplerDesc.magFilter = .linear
        samplerDesc.sAddressMode = .clampToEdge
        samplerDesc.tAddressMode = .clampToEdge
        guard let sampler = device.makeSamplerState(descriptor: samplerDesc) else {
            throw MetalError.samplerUnavailable
        }
        self.sampler = sampler
#if DEBUG
        // This fault models a command buffer that does not release the frame
        // permit. Every draw then uses the real semaphore refusal path.
        if ProcessInfo.processInfo.environment["SWIFTTERM_TEST_METAL_FRAME_PERMIT_HELD"] == "1" {
            _ = frameSemaphore.wait(timeout: .now())
            // A real command buffer retains this semaphore in its completion
            // handler. Keep the same lifetime when this fault is active.
            _ = Unmanaged.passRetained(frameSemaphore)
        }
#endif
    }

    func prepareSnapshotForImmediateDraw(snapshot: TerminalSnapshot,
                                         context: SnapshotRenderContext) {
        preparedSnapshot = (snapshot, context)
    }

    var hasPreparedSnapshot: Bool {
        preparedSnapshot != nil
    }

    func discardPreparedSnapshot() {
        preparedSnapshot = nil
    }

    /// Whether a frame drawn now would use a drawable: a snapshot is prepared
    /// and no committed frame holds the frame permit.
    ///
    /// The owner calls this inside the render domain before it waits for a
    /// drawable outside it, so a frame that cannot draw does not wait in
    /// `nextDrawable()` for a drawable it would discard. A frame that finds
    /// the permit held is marked for a redraw, as ``render(frame:)`` does.
    /// The permit is not kept: the frame takes it when it draws.
    func readyForDrawable() -> Bool {
        guard preparedSnapshot != nil else { return false }
        guard frameSemaphore.wait(timeout: .now()) == .success else {
            markPendingRedraw()
            return false
        }
        frameSemaphore.signal()
        return true
    }

    /// Renders one frame into the current target.
    ///
    /// A main-actor MTKView adapter supplies `frame`. With no `frame`, the
    /// renderer acquires one from `renderSurface` itself: only the off-screen
    /// `TerminalRenderOwner.renderMetalSnapshot` and hosts that own their
    /// renderer do this. The render loop acquires its drawable outside the
    /// render domain and calls ``render(acquiredFrame:)``. In all cases
    /// snapshot preparation, including terminal-lock work, finishes before
    /// drawable acquisition.
    func render(frame suppliedFrame: MetalDrawableFrame? = nil) {
        render(from: suppliedFrame.map { .acquired($0) } ?? .surface)
    }

    /// Renders one frame into a drawable the caller already asked
    /// ``detachedSurface`` for. A nil frame is an acquisition that failed:
    /// the frame is skipped and drawn again later, as when the renderer's own
    /// acquisition fails.
    ///
    /// This lets the owner wait for a drawable (`nextDrawable()` blocks up to
    /// a second when drawables are scarce, as in full screen) before it takes
    /// the render domain, so nothing else waits for that lock meanwhile.
    func render(acquiredFrame: MetalDrawableFrame?) {
        render(from: .acquired(acquiredFrame))
    }

    private enum FrameSource {
        /// Acquire from `renderSurface` once the frame is known to draw.
        case surface
        /// A frame acquired by the caller; nil when that failed.
        case acquired(MetalDrawableFrame?)
    }

    private func render(from source: FrameSource) {
        // Same event as the Core Graphics draw: only one renderer is active at
        // a time, and the report names which. Needed to compare the two paths
        // and to grade io-gaps.md G1.
        let drawInterval = Profiling.begin(.frameDraw)
        defer { drawInterval.end() }

#if canImport(os)
        let drawID = OSSignpostID(log: MetalTerminalRenderer.profileLog)
        if MetalTerminalRenderer.profileEnabled {
            os_signpost(.begin, log: MetalTerminalRenderer.profileLog, name: "Metal.Draw", signpostID: drawID)
        }
        defer {
            if MetalTerminalRenderer.profileEnabled {
                os_signpost(.end, log: MetalTerminalRenderer.profileLog, name: "Metal.Draw", signpostID: drawID)
            }
        }
#endif
        if frameSemaphore.wait(timeout: .now()) != .success {
            markPendingRedraw()
            return
        }
        guard let refreshed = preparedSnapshot else {
            frameSemaphore.signal()
            return
        }
        preparedSnapshot = nil
        let snapshot = refreshed.snapshot
        let renderContext = refreshed.context
#if os(macOS)
        rasterizer.fontSmoothing = renderContext.fontSmoothing
        let scale = renderContext.renderingScale
#else
        let scale = renderContext.renderingScale
#endif
#if canImport(os)
        let drawableID = OSSignpostID(log: MetalTerminalRenderer.profileLog)
        if MetalTerminalRenderer.profileEnabled {
            os_signpost(.begin, log: MetalTerminalRenderer.profileLog, name: "Metal.CurrentDrawable", signpostID: drawableID)
        }
#endif
        let drawableInterval = Profiling.begin(.metalDrawable)
        let drawableFrame: MetalDrawableFrame?
        switch source {
        case .surface: drawableFrame = renderSurface?.acquireDrawableFrame()
        case .acquired(let frame): drawableFrame = frame
        }
        drawableInterval.end()
#if canImport(os)
        if MetalTerminalRenderer.profileEnabled {
            os_signpost(.end, log: MetalTerminalRenderer.profileLog, name: "Metal.CurrentDrawable", signpostID: drawableID)
        }
#endif

#if canImport(os)
        let passID = OSSignpostID(log: MetalTerminalRenderer.profileLog)
        if MetalTerminalRenderer.profileEnabled {
            os_signpost(.begin, log: MetalTerminalRenderer.profileLog, name: "Metal.RenderPass", signpostID: passID)
        }
#endif
        let passDescriptor = drawableFrame?.renderPassDescriptor
#if canImport(os)
        if MetalTerminalRenderer.profileEnabled {
            os_signpost(.end, log: MetalTerminalRenderer.profileLog, name: "Metal.RenderPass", signpostID: passID)
        }
#endif
        guard let drawableFrame, let passDescriptor else {
            markPendingRedraw()
            frameSemaphore.signal()
            return
        }
        let drawable = drawableFrame.drawable
        // The viewport must match the texture we render into. Under a
        // non-integral scale the reported drawableSize is fractional while the
        // texture is truncated to whole pixels; using drawableSize shifts every
        // cell and lets the sampler bleed neighbouring atlas glyphs.
        let drawableSize = CGSize(width: drawable.texture.width, height: drawable.texture.height)
#if canImport(os)
        let buildID = OSSignpostID(log: MetalTerminalRenderer.profileLog)
        if MetalTerminalRenderer.profileEnabled {
            os_signpost(.begin, log: MetalTerminalRenderer.profileLog, name: "Metal.BuildDrawData", signpostID: buildID)
        }
#endif
        let shouldBlink = isBlinkStyle(snapshot.cursorStyle)
            && snapshot.cursor?.hidden == false
            && renderContext.cursorHasFocus
        updateCursorBlinkTimer(shouldBlink: shouldBlink)
        let buildInterval = Profiling.begin(.metalBuildDrawData)
        let drawData = buildDrawData(snapshot: snapshot, context: renderContext)
        buildInterval.end()
        if capturesDrawData {
            lastDrawData = drawData
        }
#if canImport(os)
        if MetalTerminalRenderer.profileEnabled {
            os_signpost(.end, log: MetalTerminalRenderer.profileLog, name: "Metal.BuildDrawData", signpostID: buildID)
        }
#endif
#if DEBUG
        debugFrameCount += 1
        let now = CFAbsoluteTimeGetCurrent()
        let elapsed = now - debugLastLogTime
        if elapsed >= 1.0 {
            let totalRows = debugRowsRebuilt + debugRowsCached
            let fps = Double(debugFrameCount) / elapsed
            print(String(format: "Metal FPS: %.1f (rows rebuilt: %d/%d)", fps, debugRowsRebuilt, totalRows))
            debugFrameCount = 0
            debugLastLogTime = now
        }
#endif
        let encodeInterval = Profiling.begin(.metalEncode)
        defer { encodeInterval.end() }
        // The drawable holds premultiplied values (the blend states assume so
        // and Core Animation composites it that way), so a translucent default
        // background is premultiplied here like every other color.
        let bgColor = colorToSIMD(renderContext.effectiveBackgroundColor)
        passDescriptor.colorAttachments[0].clearColor = MTLClearColorMake(Double(bgColor.x * bgColor.w),
                                                                         Double(bgColor.y * bgColor.w),
                                                                         Double(bgColor.z * bgColor.w),
                                                                         Double(bgColor.w))
        passDescriptor.colorAttachments[0].loadAction = .clear

#if canImport(os)
        let encodeID = OSSignpostID(log: MetalTerminalRenderer.profileLog)
        if MetalTerminalRenderer.profileEnabled {
            os_signpost(.begin, log: MetalTerminalRenderer.profileLog, name: "Metal.Encode", signpostID: encodeID)
        }
#endif
        guard let commandBuffer = commandQueue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: passDescriptor) else {
#if canImport(os)
            if MetalTerminalRenderer.profileEnabled {
                os_signpost(.end, log: MetalTerminalRenderer.profileLog, name: "Metal.Encode", signpostID: encodeID)
            }
#endif
            frameSemaphore.signal()
            return
        }
        let frameSemaphore = self.frameSemaphore
        let redrawState = redrawState
        commandBuffer.addCompletedHandler { _ in
            frameSemaphore.signal()
            // Fires on a Metal thread the moment the frame is done, which is
            // the closest thing to "the glyph is on screen" available without
            // a display-link correlation.
            TerminalView.onFramePresented?()
            if redrawState.consumePendingRedraw() {
                redrawState.requestRedraw()
            }
        }
        bufferPool.beginFrame()
        let viewport = SIMD2<Float>(Float(drawableSize.width), Float(drawableSize.height))

        let backgroundPipeline = renderContext.translucentCellBackgroundAlpha == nil
            ? cellColorPipeline : cellBackgroundReplacePipeline
        let activeCellTextGrayPipeline = renderContext.metalTextBlending == .linearCorrected
            ? cellTextGrayLinearPipeline : cellTextGrayPipeline
        let activeTextGrayPipeline = renderContext.metalTextBlending == .linearCorrected
            ? textGrayLinearPipeline : textGrayPipeline
        if let frame = drawData.frame {
            drawFrameData(frame, backgroundPipeline: backgroundPipeline,
                          cellTextGrayPipeline: activeCellTextGrayPipeline,
                          encoder: encoder, viewport: viewport)
        } else {
            let rows = drawData.rows
            drawImageRows(rows: rows,
                          imageKey: \.belowBackgroundImageBuffers,
                          encoder: encoder,
                          viewport: viewport)

            drawVertexBuffers(rows: rows,
                              bufferKey: \.backgroundBuffer,
                              countKey: \.backgroundCount,
                              pipeline: backgroundPipeline,
                              texture: nil,
                              encoder: encoder,
                              viewport: viewport)

            drawImageRows(rows: rows,
                          imageKey: \.underImageBuffers,
                          encoder: encoder,
                          viewport: viewport)

            drawVertexBuffers(rows: rows,
                              bufferKey: \.powerlineJoinBuffer,
                              countKey: \.powerlineJoinCount,
                              pipeline: cellColorPipeline,
                              texture: nil,
                              encoder: encoder,
                              viewport: viewport)

            drawVertexBuffers(rows: rows,
                              bufferKey: \.glyphGrayBuffer,
                              countKey: \.glyphGrayCount,
                              pipeline: activeCellTextGrayPipeline,
                              texture: grayscaleAtlas.texture,
                              encoder: encoder,
                              viewport: viewport)

            drawVertexBuffers(rows: rows,
                              bufferKey: \.glyphColorBuffer,
                              countKey: \.glyphColorCount,
                              pipeline: cellTextPipeline,
                              texture: colorAtlas.texture,
                              encoder: encoder,
                              viewport: viewport)

            drawVertexBuffers(rows: rows,
                              bufferKey: \.decorationBuffer,
                              countKey: \.decorationCount,
                              pipeline: cellColorPipeline,
                              texture: nil,
                              encoder: encoder,
                              viewport: viewport)

            drawImageRows(rows: rows,
                          imageKey: \.placeholderImageBuffers,
                          encoder: encoder,
                          viewport: viewport)
            drawImageRows(rows: rows,
                          imageKey: \.overImageBuffers,
                          encoder: encoder,
                          viewport: viewport)
            drawImageRows(rows: rows,
                          imageKey: \.otherImageBuffers,
                          encoder: encoder,
                          viewport: viewport)
        }

        if !drawData.cursorColorVertices.isEmpty {
            if let buffer = makeBuffer(drawData.cursorColorVertices) {
                encoder.setRenderPipelineState(colorPipeline)
                encoder.setVertexBuffer(buffer, offset: 0, index: 0)
                var viewportVar = viewport
                encoder.setVertexBytes(&viewportVar, length: MemoryLayout<SIMD2<Float>>.stride, index: 1)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: drawData.cursorColorVertices.count)
            }
        }

        if !drawData.cursorGlyphVerticesGray.isEmpty {
            if let buffer = makeBuffer(drawData.cursorGlyphVerticesGray) {
                encoder.setRenderPipelineState(activeTextGrayPipeline)
                encoder.setVertexBuffer(buffer, offset: 0, index: 0)
                var viewportVar = viewport
                encoder.setVertexBytes(&viewportVar, length: MemoryLayout<SIMD2<Float>>.stride, index: 1)
                encoder.setFragmentTexture(grayscaleAtlas.texture, index: 0)
                encoder.setFragmentSamplerState(sampler, index: 0)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: drawData.cursorGlyphVerticesGray.count)
            }
        }

        if !drawData.cursorGlyphVerticesColor.isEmpty {
            if let buffer = makeBuffer(drawData.cursorGlyphVerticesColor) {
                encoder.setRenderPipelineState(textPipeline)
                encoder.setVertexBuffer(buffer, offset: 0, index: 0)
                var viewportVar = viewport
                encoder.setVertexBytes(&viewportVar, length: MemoryLayout<SIMD2<Float>>.stride, index: 1)
                encoder.setFragmentTexture(colorAtlas.texture, index: 0)
                encoder.setFragmentSamplerState(sampler, index: 0)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: drawData.cursorGlyphVerticesColor.count)
            }
        }

        encoder.endEncoding()
#if canImport(os)
        if MetalTerminalRenderer.profileEnabled {
            os_signpost(.end, log: MetalTerminalRenderer.profileLog, name: "Metal.Encode", signpostID: encodeID)
        }
        let commitID = OSSignpostID(log: MetalTerminalRenderer.profileLog)
        if MetalTerminalRenderer.profileEnabled {
            os_signpost(.begin, log: MetalTerminalRenderer.profileLog, name: "Metal.Commit", signpostID: commitID)
        }
#endif
        redrawLock.lock()
        completedRenderCount += 1
        redrawLock.unlock()
        if capturesRenderedTexture {
            lastRenderedTexture = drawable.texture
        }
        bufferPool.commit(commandBuffer: commandBuffer)
        if drawableFrame.presentsWithTransaction {
            // CAMetalLayer.presentsWithTransaction: commit, wait until
            // scheduled, then present, so the drawable joins the current
            // Core Animation transaction.
            commandBuffer.commit()
            commandBuffer.waitUntilScheduled()
            drawable.present()
        } else {
            commandBuffer.present(drawable)
            commandBuffer.commit()
        }
        if waitForCompletionAfterCommit {
            // Testing only: makes the drawable texture readable right after
            // render() returns, so a test can compare what two surfaces
            // actually produced.
            commandBuffer.waitUntilCompleted()
        }
#if canImport(os)
        if MetalTerminalRenderer.profileEnabled {
            os_signpost(.end, log: MetalTerminalRenderer.profileLog, name: "Metal.Commit", signpostID: commitID)
        }
#endif
    }


    private func markPendingRedraw() {
        redrawState.markPendingRedraw()
    }

    /// Waits for the last committed frame before a host removes or rebinds
    /// its surface. Never call while holding the terminal lock.
    ///
    /// The timeout bounds teardown on a failed GPU. A successful wait returns
    /// the permit immediately so future frames can continue.
    func waitForIdle(timeout: TimeInterval = 5) -> Bool {
        precondition(timeout >= 0)
        let result = frameSemaphore.wait(timeout: .now() + timeout)
        guard result == .success else { return false }
        frameSemaphore.signal()
        return true
    }

    /// Worst case before the working set is stable: a few grows
    /// (1024 -> ... -> maxSize) can invalidate passes, then one reset, and
    /// finally one frozen pass that is guaranteed not to invalidate.
    private static let maxAtlasRebuildPasses = 5

    private func buildDrawData(snapshot: TerminalSnapshot,
                               context: SnapshotRenderContext) -> DrawData {
        let profileGeneration = beginProfileBuild()
        defer {
            commitProfileBuild(generation: profileGeneration)
            grayscaleAtlas.frozen = false
            colorAtlas.frozen = false
        }
        var attempt = 0
        while true {
            if attempt == Self.maxAtlasRebuildPasses {
                // Final pass: no grow/reset allowed. Glyphs that do not fit
                // are skipped (rendered blank) instead of invalidating the
                // regions this pass has already referenced.
                GlyphAtlas.log.fault("glyph working set exceeds max atlas capacity; some glyphs will be skipped this frame")
                grayscaleAtlas.frozen = true
                colorAtlas.frozen = true
            }
            atlasInvalidatedDuringBuild = false
            let result = buildDrawDataPass(snapshot: snapshot, context: context)
            if !atlasInvalidatedDuringBuild || attempt >= Self.maxAtlasRebuildPasses {
                return result
            }
            // The invalidation site flushed the caches, but the row being
            // built when it struck mixes pre- and post-invalidation UVs and
            // was cached after the flush along with the rows that followed.
            // Drop them all so the retry pass rebuilds every row.
            rowCache.removeAll()
            attempt += 1
            if ProfilingStats.enabled {
                activeProfileCounters.atlasInvalidationBuildAttempts += 1
            }
            GlyphAtlas.log.info("glyph atlas changed during frame build; rebuild pass \(attempt)/\(Self.maxAtlasRebuildPasses)")
        }
    }

    private func buildDrawDataPass(snapshot: TerminalSnapshot,
                                   context: SnapshotRenderContext) -> DrawData {
#if DEBUG
        debugRowsPlain = 0
#endif
        pruneKittyTextureCache(kitty: snapshot.kitty)
        let scale = context.renderingScale
        let cellWidth = context.cellDimension.width
        let cellHeight = context.cellDimension.height
        let yOffset = context.baselineOffset
        let viewWidthPx = context.viewBounds.width * scale

        let rowInfo = visibleRowRange(snapshot: snapshot)
        guard let (firstRow, lastRow, visibleDisp) = rowInfo else {
#if DEBUG
            debugRowsRebuilt = 0
            debugRowsCached = 0
            debugRowsMoved = 0
#endif
            return DrawData(rows: [],
                            frame: nil,
                            cursorColorVertices: [],
                            cursorGlyphVerticesGray: [],
                            cursorGlyphVerticesColor: [])
        }
        let bufferingMode = context.metalBufferingMode
        let kittyStamp = KittyCacheStamp(
            imagesCount: snapshot.kitty.renderSnapshot.imagesById.count,
            placementsCount: snapshot.kitty.renderSnapshot.placements.count,
            generation: snapshot.kitty.renderSnapshot.storageGeneration,
            cellWidth: snapshot.kitty.renderSnapshot.cellWidth,
            cellHeight: snapshot.kitty.renderSnapshot.cellHeight)
        let linkModifierActive: Bool
        switch context.linkHighlightMode {
        case .hoverWithModifier, .alwaysWithModifier:
            linkModifierActive = context.commandActive
        case .hover, .always:
            linkModifierActive = false
        }
        let signature = CacheSignature(scale: Double(scale),
                                       cellWidth: Double(cellWidth),
                                       cellHeight: Double(cellHeight),
                                       viewWidth: Double(context.viewBounds.width),
                                       viewHeight: Double(context.viewBounds.height),
                                       rows: snapshot.rowCount,
                                       cols: snapshot.cols,
                                       fontName: context.fonts.normal.fontName,
                                       fontSize: Double(context.fonts.normal.pointSize),
                                       fontCascadeSignature: context.fonts.cascadeSignature,
                                       isAltBuffer: snapshot.isAltBuffer,
                                       kittyStamp: kittyStamp,
                                       bidiHostPolicy: context.bidiHostPolicy,
                                       attributeContextIdentity: context.identity,
                                       glyphFallbackIdentity: context.glyphFallbackProvider?.cacheIdentity ?? 0,
                                       textBlinkVisible: context.textBlinkVisible,
                                       linkHighlightMode: context.linkHighlightMode,
                                       enableOsc8Hyperlinks: context.enableOsc8Hyperlinks,
                                       linkModifierActive: linkModifierActive,
                                       customBlockGlyphs: context.customBlockGlyphs,
                                       antiAliasCustomBlockGlyphs: context.antiAliasCustomBlockGlyphs,
                                       fontSmoothing: rasterizer.fontSmoothing,
                                       imageScale: Double(context.imageScale))
        if signature != cacheSignature {
            if signature.glyphFallbackIdentity != cacheSignature?.glyphFallbackIdentity {
                // A replaced host fallback font can be CFEqual to its
                // predecessor (same PostScript name and size), which would
                // rebind the predecessor's raster token and serve its atlas
                // bitmaps. Tear the registry down, as rasterFontToken does,
                // so tokens are never rebound to another font.
                glyphBitmapResultCache.removeAll()
                rasterFontRegistry.removeAll()
                colorCapableRasterFonts.removeAll(keepingCapacity: true)
                scaledFontCache.removeAll()
            }
            if signature.fontCascadeSignature != cacheSignature?.fontCascadeSignature {
                shaperCache.removeAll()
            }
            if signature.fontSmoothing != cacheSignature?.fontSmoothing {
                glyphBitmapResultCache.removeAll()
                customGlyphCache.removeAll()
                grayscaleAtlas.reset()
                colorAtlas.reset()
            }
            rowCache.removeAll()
            cacheSignature = signature
        }

        var rows: [RowDrawBuffers] = []
        var frameData: FrameDrawData?
        if bufferingMode == .perFrameAggregated {
            frameData = FrameDrawData(backgroundCells: [],
                                      powerlineJoinCells: [],
                                      glyphCellsGray: [],
                                      glyphCellsColor: [],
                                      decorationCells: [],
                                      belowBackgroundImageDraws: [],
                                      underImageDraws: [],
                                      placeholderImageDraws: [],
                                      overImageDraws: [],
                                      otherImageDraws: [])
        }

        // Entries move from the previous frame's cache to this frame's as
        // their lines are found on screen; lines no longer visible drop out.
        var visibleRowCache: [ObjectIdentifier: RowCacheEntry] = [:]
        visibleRowCache.reserveCapacity(lastRow - firstRow + 1)
        var rebuiltRows = 0
        var cachedRows = 0
        var movedRows = 0
        for absoluteRow in firstRow...lastRow {
            guard let snapshotRow = snapshot.row(atAbsolute: absoluteRow) else {
                continue
            }
            let sourceIdentity = snapshotRow.sourceIdentity!
            let screenRow = absoluteRow - visibleDisp
            let inputs = RowCacheInputs(row: snapshotRow, absoluteRow: absoluteRow, context: context)
            let entry: RowCacheEntry
            // Removed, not just read: an entry is used at most once a frame,
            // so writing into its buffers can never touch a row already drawn.
            let previous = rowCache.removeValue(forKey: sourceIdentity)
            if let cached = previous,
               cached.canReuse(for: snapshotRow, inputs: inputs, screenRow: screenRow) {
                let moved = cached.screenRow != screenRow
                let needsPlacement: Bool
                switch bufferingMode {
                case .perRowPersistent:
                    needsPlacement = moved || cached.buffers == nil
                case .perFrameAggregated:
                    needsPlacement = moved || cached.data == nil
                }
                if needsPlacement {
                    let placeInterval = Profiling.begin(.metalRowPlace)
                    defer { placeInterval.end() }
                    let rowData = placeRow(cached.prepared,
                                           screenRow: screenRow,
                                           snapshot: snapshot,
                                           context: context,
                                           cellWidth: cellWidth,
                                           cellHeight: cellHeight,
                                           yOffset: yOffset,
                                           viewWidthPx: viewWidthPx,
                                           scale: scale)
                    switch bufferingMode {
                    case .perRowPersistent:
                        cached.buffers = makeRowBuffers(from: rowData, reusing: cached.buffers)
                        cached.data = nil
                    case .perFrameAggregated:
                        cached.data = rowData
                        cached.buffers = nil
                    }
                    cached.screenRow = screenRow
                    if moved {
                        movedRows += 1
                    }
                }
                cached.revision = snapshotRow.revision
                entry = cached
                cachedRows += 1
            } else {
                let rowInterval = Profiling.begin(.metalRowBuild)
                defer { rowInterval.end() }
                let prepared = prepareRow(row: snapshotRow,
                                          absoluteRow: absoluteRow,
                                          context: context,
                                          cellWidth: cellWidth,
                                          cellHeight: cellHeight,
                                          yOffset: yOffset,
                                          scale: scale)
                let rowData = placeRow(prepared,
                                       screenRow: screenRow,
                                       snapshot: snapshot,
                                       context: context,
                                       cellWidth: cellWidth,
                                       cellHeight: cellHeight,
                                       yOffset: yOffset,
                                       viewWidthPx: viewWidthPx,
                                       scale: scale)
                entry = RowCacheEntry(sourceGeneration: snapshotRow.sourceGeneration,
                                      revision: snapshotRow.revision,
                                      inputs: inputs,
                                      prepared: prepared,
                                      screenRow: screenRow,
                                      data: bufferingMode == .perFrameAggregated ? rowData : nil,
                                      buffers: bufferingMode == .perRowPersistent
                                        ? makeRowBuffers(from: rowData, reusing: previous?.buffers) : nil)
                rebuiltRows += 1
            }
            visibleRowCache[sourceIdentity] = entry
            if let rowBuffers = entry.buffers {
                rows.append(rowBuffers)
            }
            if let rowData = entry.data, var currentFrame = frameData {
                currentFrame.backgroundCells.append(contentsOf: rowData.backgroundCells)
                currentFrame.powerlineJoinCells.append(contentsOf: rowData.powerlineJoinCells)
                currentFrame.glyphCellsGray.append(contentsOf: rowData.glyphCellsGray)
                currentFrame.glyphCellsColor.append(contentsOf: rowData.glyphCellsColor)
                currentFrame.decorationCells.append(contentsOf: rowData.decorationCells)
                currentFrame.belowBackgroundImageDraws.append(
                    contentsOf: rowData.belowBackgroundImageDraws)
                currentFrame.underImageDraws.append(contentsOf: rowData.underImageDraws)
                currentFrame.placeholderImageDraws.append(contentsOf: rowData.placeholderImageDraws)
                currentFrame.overImageDraws.append(contentsOf: rowData.overImageDraws)
                currentFrame.otherImageDraws.append(contentsOf: rowData.otherImageDraws)
                frameData = currentFrame
            }
        }
        // An atlas change during this pass already dropped the cache, and
        // buildDrawData drops this pass's rows before it builds them again.
        rowCache = visibleRowCache
#if DEBUG
        debugRowsRebuilt = rebuiltRows
        debugRowsCached = cachedRows
        debugRowsMoved = movedRows
#endif
        if ProfilingStats.enabled {
            activeProfileCounters.rowsRebuilt += rebuiltRows
        }

        let cursorData = buildCursorDrawData(snapshot: snapshot,
                                             context: context,
                                             scale: scale,
                                             cellWidth: cellWidth,
                                             cellHeight: cellHeight,
                                             yDisp: visibleDisp,
                                             firstRow: firstRow,
                                             lastRow: lastRow)

        return DrawData(rows: rows,
                        frame: frameData,
                        cursorColorVertices: cursorData.colorVertices,
                        cursorGlyphVerticesGray: cursorData.glyphVerticesGray,
                        cursorGlyphVerticesColor: cursorData.glyphVerticesColor)
    }

    private func visibleRowRange(snapshot: TerminalSnapshot) -> (Int, Int, Int)? {
        guard snapshot.linesCount > 0, snapshot.rowCount > 0,
              !snapshot.rows.isEmpty else {
            return nil
        }
        let firstRow = snapshot.firstRow
        let lastRow = min(snapshot.linesCount - 1,
                          firstRow + min(snapshot.rowCount, snapshot.rows.count) - 1)
        guard firstRow <= lastRow else { return nil }
        return (firstRow, lastRow, snapshot.yDisp)
    }

    /// Builds everything about a row's draw data that does not depend on its
    /// screen position. `placeRow` finishes it.
    ///
    /// The split falls where the row's origin first enters the arithmetic.
    /// `placeRow` evaluates the remaining expressions with the same operands
    /// in the same order, so a row placed from a cached `PreparedRow` draws
    /// bit for bit what a row built from scratch at that position draws.
    private func prepareRow(row: TerminalSnapshot.Row,
                            absoluteRow: Int,
                            context: SnapshotRenderContext,
                            cellWidth: CGFloat,
                            cellHeight: CGFloat,
                            yOffset: CGFloat,
                            scale: CGFloat) -> PreparedRow {
        if plainTextEnabled, case .plain = plainTextFont(context.fonts.normal) {
            let plainInterval = Profiling.begin(.rowPlain)
            defer { plainInterval.end() }
            if let plain = textBuilder.plainRow(row: row, absoluteRow: absoluteRow, context: context),
               let fonts = plainTextFonts(for: plain, context: context) {
#if DEBUG
                debugRowsPlain += 1
#endif
                return preparePlainRow(plain, fonts: fonts, row: row, context: context,
                                       cellWidth: cellWidth, yOffset: yOffset, scale: scale)
            }
        }
        let line = row.line
        var prepared = PreparedRow(renderMode: line.renderMode)
        // Rows always start at the left edge; only their vertical origin
        // depends on where they are, and that is `placeRow`'s.
        let lineOriginX: CGFloat = 0
        let attrInterval = Profiling.begin(.rowAttributedString)
        let lineInfo = textBuilder.buildAttributedString(row: row,
                                                         absoluteRow: absoluteRow,
                                                         context: context)
        attrInterval.end()
        let shapeInterval = Profiling.begin(.rowShape)
        let shapedSegments = buildShapedSegments(lineInfo.segments, context: context)
        shapeInterval.end()
        let cellWidthPx = cellWidth * scale
        let cellHeightPx = cellHeight * scale
        let baseCellWidthPx = max(1, Int(round(cellWidthPx)))
        let baseCellHeightPx = max(1, Int(round(cellHeightPx)))
        let underlinePosition = context.fonts.underlinePosition()
        let underlineThickness = max(round(scale * context.fonts.underlineThickness()) / scale, 0.5)
        let decorationCellWidth = ceil(cellWidth)

        if !lineInfo.boxDrawings.isEmpty || !lineInfo.blockElements.isEmpty || !lineInfo.powerlineGlyphs.isEmpty {
            let boxThicknessScale: CGFloat = 1.35
            let minThicknessPx = max(1, Int(round(scale)))
            let baseThicknessPx = max(minThicknessPx,
                                      Int(round(scale * context.fonts.underlineThickness() * boxThicknessScale)))
            let antiAliasBlocks = context.antiAliasCustomBlockGlyphs

            for item in lineInfo.boxDrawings {
                let itemWidthPx = baseCellWidthPx * item.columnWidth
                guard let entry = customGlyphEntry(codePoint: item.codePoint,
                                                   cellWidthPx: itemWidthPx,
                                                   cellHeightPx: baseCellHeightPx,
                                                   scale: scale,
                                                   baseThicknessPx: baseThicknessPx,
                                                   antiAlias: false) else {
                    continue
                }
                let atlasSize = Float(grayscaleAtlas.size)
                prepared.boxDrawings.append(PreparedCustomGlyph(
                    column: item.column,
                    columnWidth: item.columnWidth,
                    itemWidthPx: itemWidthPx,
                    entrySize: entry.size,
                    codePoint: item.codePoint,
                    u0: Float(entry.region.x) / atlasSize,
                    v0: Float(entry.region.y) / atlasSize,
                    u1: Float(entry.region.x + entry.region.width) / atlasSize,
                    v1: Float(entry.region.y + entry.region.height) / atlasSize,
                    color: colorToSIMD(item.foregroundColor)))
            }

            for element in lineInfo.blockElements {
                let itemWidthPx: Int
                if antiAliasBlocks {
                    itemWidthPx = max(1, Int(round(cellWidthPx * CGFloat(element.columnWidth))))
                } else {
                    itemWidthPx = baseCellWidthPx * element.columnWidth
                }
                guard let entry = customGlyphEntry(codePoint: element.codePoint,
                                                   cellWidthPx: itemWidthPx,
                                                   cellHeightPx: baseCellHeightPx,
                                                   scale: scale,
                                                   baseThicknessPx: 0,
                                                   antiAlias: antiAliasBlocks) else {
                    continue
                }
                let atlasSize = Float(grayscaleAtlas.size)
                prepared.blockElements.append(PreparedCustomGlyph(
                    column: element.column,
                    columnWidth: element.columnWidth,
                    itemWidthPx: itemWidthPx,
                    entrySize: entry.size,
                    codePoint: element.codePoint,
                    u0: Float(entry.region.x) / atlasSize,
                    v0: Float(entry.region.y) / atlasSize,
                    u1: Float(entry.region.x + entry.region.width) / atlasSize,
                    v1: Float(entry.region.y + entry.region.height) / atlasSize,
                    color: colorToSIMD(element.foregroundColor)))
            }

            for item in lineInfo.powerlineGlyphs {
                let itemWidthPx = baseCellWidthPx * item.columnWidth
                guard let entry = customGlyphEntry(codePoint: item.codePoint,
                                                   cellWidthPx: itemWidthPx,
                                                   cellHeightPx: baseCellHeightPx,
                                                   scale: scale,
                                                   baseThicknessPx: baseThicknessPx,
                                                   antiAlias: true) else {
                    continue
                }
                let atlasSize = Float(grayscaleAtlas.size)
                prepared.powerlineGlyphs.append(PreparedCustomGlyph(
                    column: item.column,
                    columnWidth: item.columnWidth,
                    itemWidthPx: itemWidthPx,
                    entrySize: entry.size,
                    codePoint: item.codePoint,
                    u0: Float(entry.region.x) / atlasSize,
                    v0: Float(entry.region.y) / atlasSize,
                    u1: Float(entry.region.x + entry.region.width) / atlasSize,
                    v1: Float(entry.region.y + entry.region.height) / atlasSize,
                    color: colorToSIMD(item.foregroundColor)))
            }
        }

        for shaped in shapedSegments {
            for run in shaped.runs {
                let runGlyphsCount = run.shaperRun.glyphCount
                if runGlyphsCount == 0 {
                    continue
                }
                let runAttributes = run.attributes
                var backgroundColor: TTColor?
                if runAttributes.keys.contains(.selectionBackgroundColor) {
                    backgroundColor = runAttributes[.selectionBackgroundColor] as? TTColor
                } else if runAttributes.keys.contains(.backgroundColor) {
                    backgroundColor = runAttributes[.backgroundColor] as? TTColor
                }
                // Default-background cells emit no quad. The pass clear
                // paints them, so Kitty images below explicit cell
                // backgrounds remain visible through these cells.
                let hasExplicitBackground =
                    runAttributes.keys.contains(.selectionBackgroundColor)
                    || runAttributes.keys.contains(SwiftTermExplicitBackgroundKey)
                if hasExplicitBackground, let backgroundColor {
                    let startColumn = shaped.segment.column
                        + run.sourceCells.lowerBound * shaped.segment.columnWidth
                    let endColumn = shaped.segment.column
                        + run.sourceCells.upperBound * shaped.segment.columnWidth
                    let columnSpan = max(0, endColumn - startColumn)
                    if columnSpan > 0 {
                        prepared.backgrounds.append(PreparedBackground(startColumn: startColumn,
                                                                       columnSpan: columnSpan,
                                                                       color: colorToSIMD(backgroundColor)))
                    }
                }
            }
        }

        if let images = lineInfo.images {
            for basicImage in images {
                guard let image = basicImage as? SnapshotImage else {
                    continue
                }
                guard let texture = texture(for: image) else {
                    continue
                }
                prepared.images.append(PreparedImage(texture: texture,
                                                     column: image.col,
                                                     size: image.size))
            }
        }

        for shaped in shapedSegments {
            for run in shaped.runs {
                let runGlyphsCount = run.shaperRun.glyphCount
                if runGlyphsCount == 0 {
                    continue
                }
                let runAttributes = run.attributes
                let runFont = runAttributes[.font] as? TTFont ?? context.fonts.normal
                let ctFont = runFont as CTFont
                // Decorations are drawn once per source cell, full cell width,
                // on the baseline of the run's first glyph.
                let decorationWidth = decorationCellWidth * CGFloat(shaped.segment.columnWidth)
                let decorationCoreTextY = run.shaperRun.glyphRuns.first?.positions.first?.y ?? 0

                let textColor = runAttributes[.foregroundColor] as? TTColor ?? context.effectiveForegroundColor
                let textColorSIMD = colorToSIMD(textColor)
                let cellBgColor = (runAttributes[.selectionBackgroundColor] as? TTColor)
                    ?? (runAttributes[.backgroundColor] as? TTColor)
                    ?? context.effectiveBackgroundColor
                let hasExplicitBg = runAttributes.keys.contains(.selectionBackgroundColor)
                    || runAttributes.keys.contains(SwiftTermExplicitBackgroundKey)
                let darkOnLight = usesDarkOnLightSmoothing(
                    foreground: textColorSIMD,
                    background: colorToSIMD(cellBgColor),
                    defaultBackground: hasExplicitBg ? colorToSIMD(context.effectiveBackgroundColor) : nil)

                let glyphPolicy = runAttributes[SwiftTermGlyphPolicyKey] as? TerminalGlyphPlacementPolicy
                let policyIconHeight = glyphPolicy != nil
                    ? CTFontGetAscent(context.fonts.normal as CTFont) * scale : 0

                // Same-cell glyphs (base + combining marks) are adjacent in
                // glyph order, so a pair of locals replaces a per-run anchor
                // dictionary.
                var anchorOrdinal = -1
                var anchorX: CGFloat = 0
                let glyphRuns = run.shaperRun.glyphRuns
                for (glyphRunIndex, glyphRun) in glyphRuns.enumerated() {
                    // Single-cell glyphs are only fitted when CoreText took
                    // them from a fallback font, mirroring the CoreGraphics path.
                    let fitsFallbackGlyphs = glyphPolicy == nil
                        && shaped.segment.columnWidth == 1
                        && !context.fonts.contains(glyphRun.font)
                    func cellOrdinal(ofGlyph i: Int) -> Int {
                        shaped.segment.cellOrdinal(forUTF16: run.utf16Offset + glyphRun.stringIndices[i])
                    }
                    let scaledFont = scaledFontFor(font: glyphRun.font, scale: scale)
                    let rasterFontToken = rasterFontToken(for: scaledFont)
                    let fullFontToken = profileFullFontToken(
                        rasterFont: scaledFont,
                        fittingFont: glyphRun.font,
                        renderingScale: scale,
                        rasterFontToken: rasterFontToken)
                    var metricsFont: GlyphMetricsFont?
                    for i in 0..<glyphRun.glyphs.count {
                        let glyph = glyphRun.glyphs[i]
                        recordProfileGlyphIdentityAlias(
                            fullFontToken: fullFontToken,
                            rasterFontToken: rasterFontToken,
                            glyph: glyph)
                        guard let resolvedGlyph = glyphEntry(
                            rasterFontToken: rasterFontToken,
                            font: scaledFont,
                            fittingFont: glyphRun.font,
                            renderingScale: scale,
                            metricsFont: &metricsFont,
                            glyph: glyph,
                            darkOnLight: darkOnLight) else {
                            continue
                        }
                        let entry = resolvedGlyph.entry
                        if entry.size.width <= 0 || entry.size.height <= 0 {
                            continue
                        }
                        let ctPos = glyphRun.positions[i]
                        let ordinal = cellOrdinal(ofGlyph: i)
                        // Only a glyph alone in exactly one cell is fitted:
                        // combining marks stay on their base, and a conjunct
                        // keeps its multi-cell span.
                        var isAlone = false
                        if fitsFallbackGlyphs {
                            let previousOrdinal: Int? = i > 0
                                ? cellOrdinal(ofGlyph: i - 1)
                                : glyphRunIndex > 0 ? glyphRuns[glyphRunIndex - 1].stringIndices.last
                                    .map { shaped.segment.cellOrdinal(forUTF16: run.utf16Offset + $0) } : nil
                            let nextOrdinal: Int = i + 1 < glyphRun.glyphs.count
                                ? cellOrdinal(ofGlyph: i + 1)
                                : glyphRunIndex + 1 < glyphRuns.count
                                    ? glyphRuns[glyphRunIndex + 1].stringIndices.first
                                        .map { shaped.segment.cellOrdinal(forUTF16: run.utf16Offset + $0) }
                                        ?? run.sourceCells.upperBound
                                    : run.sourceCells.upperBound
                            isAlone = previousOrdinal != ordinal && nextOrdinal == ordinal + 1
                        }
                        let intraCluster: CGFloat
                        if ordinal == anchorOrdinal {
                            intraCluster = ctPos.x - anchorX
                        } else {
                            anchorOrdinal = ordinal
                            anchorX = ctPos.x
                            intraCluster = 0
                        }
                        let glyphColumn = shaped.segment.column + (ordinal * shaped.segment.columnWidth)
                        // Center full-width (CJK) and substituted glyphs within
                        // their multi-cell slot instead of pinning them to the
                        // cell's left edge, mirroring the CoreGraphics path. The
                        // decoration loops below keep using the grid column, so
                        // underlines/strikethroughs stay cell-aligned.
                        let fit = glyphSlotFit(resolvedGlyph: resolvedGlyph,
                                               glyph: glyph,
                                               columnWidth: shaped.segment.columnWidth,
                                               cellDimension: context.cellDimension,
                                               baselineFromBottom: yOffset,
                                               font: scaledFont,
                                               fittingFont: glyphRun.font,
                                               renderingScale: scale,
                                               metricsFont: &metricsFont,
                                               policy: glyphPolicy,
                                               iconHeight: policyIconHeight,
                                               fitsFallbackToCell: fitsFallbackGlyphs && isAlone)
                        let basePosX = lineOriginX + (cellWidth * CGFloat(glyphColumn)) + intraCluster + fit.dx
                        let pxX = basePosX * scale + entry.bearing.x * fit.scaleX

                        let atlasSize = entry.atlasKind == .color ? colorAtlas.size : grayscaleAtlas.size
                        prepared.glyphs.append(PreparedGlyph(
                            x0: pxX,
                            x1: pxX + entry.size.width * fit.scaleX,
                            coreTextY: ctPos.y,
                            fitDY: fit.dy,
                            bearingY: entry.bearing.y * fit.scaleY,
                            height: entry.size.height * fit.scaleY,
                            u0: Float(entry.region.x) / Float(atlasSize),
                            v0: Float(entry.region.y) / Float(atlasSize),
                            u1: Float(entry.region.x + entry.region.width) / Float(atlasSize),
                            v1: Float(entry.region.y + entry.region.height) / Float(atlasSize),
                            color: entry.isColor ? SIMD4<Float>(1, 1, 1, 1) : textColorSIMD,
                            usesColorAtlas: entry.atlasKind == .color))
                    }
                }

                func decorationSpans() -> [PreparedDecorationSpan] {
                    var spans: [PreparedDecorationSpan] = []
                    spans.reserveCapacity(run.sourceCells.count)
                    for ordinal in run.sourceCells {
                        let glyphColumn = shaped.segment.column + (ordinal * shaped.segment.columnWidth)
                        let basePosX = lineOriginX + (cellWidth * CGFloat(glyphColumn))
                        spans.append(PreparedDecorationSpan(x0: basePosX * scale,
                                                            x1: (basePosX + decorationWidth) * scale,
                                                            coreTextY: decorationCoreTextY))
                    }
                    return spans
                }

                if let rawStyle = runAttributes[.underlineStyle] as? Int,
                   rawStyle != 0 {
                    let underlineStyle = resolveUnderlineStyle(runAttributes)
                    let underlineColor = (runAttributes[.underlineColor] as? TTColor) ??
                        context.effectiveForegroundColor
                    prepared.decorations.append(PreparedDecoration(
                        style: underlineStyle == .double ? .single : underlineStyle,
                        isDouble: underlineStyle == .double,
                        color: colorToSIMD(underlineColor),
                        thicknessPx: underlineThickness * scale,
                        position: underlinePosition,
                        doubleGap: underlineThickness,
                        spans: decorationSpans()))
                }

                if let rawStyle = runAttributes[.strikethroughStyle] as? Int,
                   rawStyle != 0 {
                    let style = NSUnderlineStyle(rawValue: rawStyle)
                    let strikeColor = (runAttributes[.strikethroughColor] as? TTColor) ??
                        context.effectiveForegroundColor
                    let strikeStyle: UnderlineStyle
                    if style.contains(.patternDot) {
                        strikeStyle = .dotted
                    } else if style.contains(.patternDash) || style.contains(.patternDashDot) || style.contains(.patternDashDotDot) {
                        strikeStyle = .dashed
                    } else {
                        strikeStyle = .single
                    }
                    let strikeThickness = max(round(scale * CTFontGetUnderlineThickness(ctFont)) / scale, 0.5)
                    let strikePosition = (CTFontGetXHeight(ctFont) + strikeThickness) * 0.5
                    prepared.decorations.append(PreparedDecoration(
                        style: strikeStyle,
                        isDouble: style.contains(.double),
                        color: colorToSIMD(strikeColor),
                        thicknessPx: strikeThickness * scale,
                        position: strikePosition,
                        doubleGap: strikeThickness,
                        spans: decorationSpans()))
                }
            }
        }

        prepared.kittyPlaceholders = lineInfo.kittyPlaceholders
        return prepared
    }

    private func plainTextFont(_ font: TTFont) -> PlainFontAnalysis {
        let key = RetainedFontIdentity(font as CTFont)
        if let analysis = plainTextFonts[key] {
            return analysis
        }
        if plainTextFonts.count >= 32 {
            plainTextFonts.removeAll()
        }
        let analysis: PlainFontAnalysis = PlainTextFont.analyze(font as CTFont).map { .plain($0) } ?? .notPlain
        plainTextFonts[key] = analysis
        return analysis
    }

    /// The plain fonts of the four faces a row's runs use, or nil when one
    /// of them must be shaped.
    private func plainTextFonts(for plain: PlainRow, context: SnapshotRenderContext) -> [PlainTextFont?]? {
        var fonts: [PlainTextFont?] = [nil, nil, nil, nil]
        for run in plain.runs where fonts[run.style.fontIndex] == nil {
            guard case .plain(let font) = plainTextFont(SnapshotTextBuilder.font(run.style.fontIndex, context)) else {
                return nil
            }
            fonts[run.style.fontIndex] = font
        }
        return fonts
    }

    @inline(__always)
    private func colorToSIMD(_ color: PlainColor) -> SIMD4<Float> {
        switch color {
        case .rgb(let value): return colorSIMDCache.value(rgb: value)
        case .color(let color): return colorSIMDCache.value(for: color)
        }
    }

    /// `prepareRow` for a row of plain cells in plain fonts: the glyphs come
    /// from the fonts' `cmap` instead of an attributed string and Core Text.
    ///
    /// It produces what the shaped path does for such a row, value for value:
    /// one background per run, each cell's glyph at its column (one column, no
    /// placement policy, fitted to the cell only as a fallback-font glyph
    /// would be), and each run's decorations.
    /// Core Text would give each cell its `cmap` glyph, on the baseline, in
    /// the font `PlainTextFont` found it reports, and that is all the shaped
    /// path takes from Core Text for such a row.
    private func preparePlainRow(_ plain: PlainRow,
                                 fonts: [PlainTextFont?],
                                 row: TerminalSnapshot.Row,
                                 context: SnapshotRenderContext,
                                 cellWidth: CGFloat,
                                 yOffset: CGFloat,
                                 scale: CGFloat) -> PreparedRow {
        var prepared = PreparedRow(renderMode: row.line.renderMode)
        let lineOriginX: CGFloat = 0
        let underlinePosition = context.fonts.underlinePosition()
        let underlineThickness = max(round(scale * context.fonts.underlineThickness()) / scale, 0.5)
        let decorationCellWidth = ceil(cellWidth)

        for run in plain.runs {
            let style = run.style
            let explicit = style.selectionBackground != nil || style.explicitBackground
            if explicit {
                let color = style.selectionBackground.map { colorToSIMD($0) } ?? colorToSIMD(style.background)
                prepared.backgrounds.append(PreparedBackground(startColumn: run.start,
                                                               columnSpan: run.end - run.start,
                                                               color: color))
            }
        }

        for image in row.images {
            guard let texture = texture(for: image) else {
                continue
            }
            prepared.images.append(PreparedImage(texture: texture,
                                                 column: image.col,
                                                 size: image.size))
        }

        // Per face, resolved once a row rather than once a run.
        var scaledFonts: [CTFont?] = [nil, nil, nil, nil]
        var fitsFallback: [Bool] = [false, false, false, false]
        var rasterTokens: [UInt32] = [0, 0, 0, 0]
        var fullTokens: [UInt32] = [0, 0, 0, 0]
        var metricsFonts: [GlyphMetricsFont?] = [nil, nil, nil, nil]
        prepared.glyphs.reserveCapacity(plain.codes.count)
        for run in plain.runs {
            let style = run.style
            let face = style.fontIndex
            guard let font = fonts[face] else {
                preconditionFailure("plainTextFonts(for:) resolves every face a run uses")
            }
            let scaledFont: CTFont
            if let resolved = scaledFonts[face] {
                scaledFont = resolved
            } else {
                scaledFont = scaledFontFor(font: font.shapedFont, scale: scale)
                scaledFonts[face] = scaledFont
                // The shaped path fits a single-cell glyph to its cell when
                // Core Text drew it from a font outside the frame's set. Every
                // plain glyph is alone in its cell, so only the font decides.
                fitsFallback[face] = !context.fonts.contains(font.shapedFont)
                rasterTokens[face] = rasterFontToken(for: scaledFont)
                fullTokens[face] = profileFullFontToken(rasterFont: scaledFont,
                                                        fittingFont: font.shapedFont,
                                                        renderingScale: scale,
                                                        rasterFontToken: rasterTokens[face])
            }
            let rasterFontToken = rasterTokens[face]
            let textColorSIMD = colorToSIMD(style.foreground)
            let cellBgSIMD: SIMD4<Float>
            let hasExplicitBg: Bool
            if let selectionBackground = style.selectionBackground {
                cellBgSIMD = colorToSIMD(selectionBackground)
                hasExplicitBg = true
            } else if style.explicitBackground {
                cellBgSIMD = colorToSIMD(style.background)
                hasExplicitBg = true
            } else {
                cellBgSIMD = colorToSIMD(context.effectiveBackgroundColor)
                hasExplicitBg = false
            }
            let darkOnLight = usesDarkOnLightSmoothing(
                foreground: textColorSIMD,
                background: cellBgSIMD,
                defaultBackground: hasExplicitBg ? colorToSIMD(context.effectiveBackgroundColor) : nil)
            for column in run.start..<run.end {
                let glyph = font.glyph(for: UInt32(plain.codes[column]))
                recordProfileGlyphIdentityAlias(fullFontToken: fullTokens[face],
                                                rasterFontToken: rasterFontToken,
                                                glyph: glyph)
                guard let resolvedGlyph = glyphEntry(rasterFontToken: rasterFontToken,
                                                     font: scaledFont,
                                                     fittingFont: font.shapedFont,
                                                     renderingScale: scale,
                                                     metricsFont: &metricsFonts[face],
                                                     glyph: glyph,
                                                     darkOnLight: darkOnLight) else {
                    continue
                }
                let entry = resolvedGlyph.entry
                if entry.size.width <= 0 || entry.size.height <= 0 {
                    continue
                }
                let fit = glyphSlotFit(resolvedGlyph: resolvedGlyph,
                                       glyph: glyph,
                                       columnWidth: 1,
                                       cellDimension: context.cellDimension,
                                       baselineFromBottom: yOffset,
                                       font: scaledFont,
                                       fittingFont: font.shapedFont,
                                       renderingScale: scale,
                                       metricsFont: &metricsFonts[face],
                                       fitsFallbackToCell: fitsFallback[face])
                // One glyph per cell, so no offset within a cluster.
                let intraCluster: CGFloat = 0
                let basePosX = lineOriginX + (cellWidth * CGFloat(column)) + intraCluster + fit.dx
                let pxX = basePosX * scale + entry.bearing.x * fit.scaleX
                let atlasSize = entry.atlasKind == .color ? colorAtlas.size : grayscaleAtlas.size
                prepared.glyphs.append(PreparedGlyph(
                    x0: pxX,
                    x1: pxX + entry.size.width * fit.scaleX,
                    coreTextY: 0,
                    fitDY: fit.dy,
                    bearingY: entry.bearing.y * fit.scaleY,
                    height: entry.size.height * fit.scaleY,
                    u0: Float(entry.region.x) / Float(atlasSize),
                    v0: Float(entry.region.y) / Float(atlasSize),
                    u1: Float(entry.region.x + entry.region.width) / Float(atlasSize),
                    v1: Float(entry.region.y + entry.region.height) / Float(atlasSize),
                    color: entry.isColor ? SIMD4<Float>(1, 1, 1, 1) : textColorSIMD,
                    usesColorAtlas: entry.atlasKind == .color))
            }

            // The shaped path's decorations: one per source cell, one column
            // wide, on the baseline of the run's first glyph, which is the
            // baseline itself in a plain font.
            func decorationSpans() -> [PreparedDecorationSpan] {
                (run.start..<run.end).map { column in
                    let basePosX = lineOriginX + (cellWidth * CGFloat(column))
                    return PreparedDecorationSpan(x0: basePosX * scale,
                                                  x1: (basePosX + decorationCellWidth) * scale,
                                                  coreTextY: 0)
                }
            }
            if let underline = style.underline {
                prepared.decorations.append(PreparedDecoration(
                    style: underline.style == .double ? .single : underline.style,
                    isDouble: underline.style == .double,
                    color: colorToSIMD(underline.color),
                    thicknessPx: underlineThickness * scale,
                    position: underlinePosition,
                    doubleGap: underlineThickness,
                    spans: decorationSpans()))
            }
            if let strikethrough = style.strikethrough {
                let ctFont = SnapshotTextBuilder.font(face, context) as CTFont
                let strikeThickness = max(round(scale * CTFontGetUnderlineThickness(ctFont)) / scale, 0.5)
                let strikePosition = (CTFontGetXHeight(ctFont) + strikeThickness) * 0.5
                prepared.decorations.append(PreparedDecoration(
                    style: .single,
                    isDouble: false,
                    color: colorToSIMD(strikethrough),
                    thicknessPx: strikeThickness * scale,
                    position: strikePosition,
                    doubleGap: strikeThickness,
                    spans: decorationSpans()))
            }
        }
        return prepared
    }

    /// Places a prepared row at `screenRow`. Cheap: no shaping, no cache
    /// lookups, only the arithmetic that depends on the row's origin.
    private func placeRow(_ prepared: PreparedRow,
                          screenRow: Int,
                          snapshot: TerminalSnapshot,
                          context: SnapshotRenderContext,
                          cellWidth: CGFloat,
                          cellHeight: CGFloat,
                          yOffset: CGFloat,
                          viewWidthPx: CGFloat,
                          scale: CGFloat) -> RowDrawData {
        var backgroundCells: [ColorCell] = []
        var powerlineJoinCells: [ColorCell] = []
        var glyphCellsGray: [TextCell] = []
        var glyphCellsColor: [TextCell] = []
        var decorationCells: [ColorCell] = []
        var belowBackgroundImageDraws: [ImageDraw] = []
        var underImageDraws: [ImageDraw] = []
        var placeholderImageDraws: [ImageDraw] = []
        var overImageDraws: [ImageDraw] = []
        var otherImageDraws: [ImageDraw] = []

        let renderMode = prepared.renderMode
        let lineOffset = cellHeight * CGFloat(screenRow + 1)
        let lineOrigin = CGPoint(x: 0, y: context.viewBounds.height - lineOffset)
        let rowBase = lineOrigin.y + cellHeight
        let lineOriginPx = CGPoint(x: lineOrigin.x * scale, y: lineOrigin.y * scale)
        let cellWidthPx = cellWidth * scale
        let cellHeightPx = cellHeight * scale
        let baseCellWidthPx = max(1, Int(round(cellWidthPx)))
        let baseCellHeightPx = max(1, Int(round(cellHeightPx)))
        let clipRect: ClipRect? = {
            switch renderMode {
            case .doubledDown, .doubledTop:
                return ClipRect(minX: 0,
                                minY: Float(lineOriginPx.y),
                                maxX: Float(viewWidthPx),
                                maxY: Float(lineOriginPx.y + cellHeightPx))
            case .single, .doubleWidth:
                return nil
            }
        }()
        let pivotY: CGFloat = {
            switch renderMode {
            case .doubledDown:
                return lineOrigin.y * scale
            case .doubledTop:
                return (lineOrigin.y + cellHeight) * scale
            case .single, .doubleWidth:
                return 0
            }
        }()

        func transformPoint(_ point: CGPoint) -> CGPoint {
            switch renderMode {
            case .single:
                return point
            case .doubleWidth:
                return CGPoint(x: point.x * 2, y: point.y)
            case .doubledDown, .doubledTop:
                return CGPoint(x: point.x * 2, y: pivotY + (point.y - pivotY) * 2)
            }
        }

        func transformRect(x0: CGFloat, y0: CGFloat, x1: CGFloat, y1: CGFloat) -> (Float, Float, Float, Float) {
            let p0 = transformPoint(CGPoint(x: x0, y: y0))
            let p1 = transformPoint(CGPoint(x: x1, y: y1))
            let minX = min(p0.x, p1.x)
            let minY = min(p0.y, p1.y)
            let maxX = max(p0.x, p1.x)
            let maxY = max(p0.y, p1.y)
            return (Float(minX), Float(minY), Float(maxX), Float(maxY))
        }

        if !prepared.boxDrawings.isEmpty || !prepared.blockElements.isEmpty || !prepared.powerlineGlyphs.isEmpty {
            let antiAliasBlocks = context.antiAliasCustomBlockGlyphs

            for item in prepared.boxDrawings {
                let alignedOriginX = round(lineOriginPx.x)
                let alignedOriginY = round(lineOriginPx.y)
                let x0 = alignedOriginX + CGFloat(item.column * baseCellWidthPx)
                let y0 = alignedOriginY
                let x1 = x0 + CGFloat(item.itemWidthPx)
                let placementHeightPx = antiAliasBlocks ? cellHeightPx : CGFloat(baseCellHeightPx)
                let y1 = y0 + placementHeightPx
                let (tx0, ty0, tx1, ty1) = transformRect(x0: x0, y0: y0, x1: x1, y1: y1)
                if let clipped = self.clipRect(tx0, ty0, tx1, ty1, item.u0, item.v0, item.u1, item.v1, clipRect) {
                    glyphCellsGray.append(makeTextCell(x0: clipped.x0,
                                                       y0: clipped.y0,
                                                       x1: clipped.x1,
                                                       y1: clipped.y1,
                                                       u0: clipped.u0,
                                                       v0: clipped.v0,
                                                       u1: clipped.u1,
                                                       v1: clipped.v1,
                                                       color: item.color))
                }
            }

            for element in prepared.blockElements {
                let originX: CGFloat
                let originY: CGFloat
                if antiAliasBlocks {
                    originX = lineOriginPx.x + CGFloat(element.column) * cellWidthPx
                    originY = lineOriginPx.y
                } else {
                    let alignedOriginX = round(lineOriginPx.x)
                    let alignedOriginY = round(lineOriginPx.y)
                    originX = alignedOriginX + CGFloat(element.column * baseCellWidthPx)
                    originY = alignedOriginY
                }
                let x0 = originX
                let y0 = originY
                let placementWidthPx = antiAliasBlocks ? (cellWidthPx * CGFloat(element.columnWidth)) : CGFloat(element.itemWidthPx)
                let x1 = x0 + placementWidthPx
                let y1 = y0 + CGFloat(baseCellHeightPx)
                let (tx0, ty0, tx1, ty1) = transformRect(x0: x0, y0: y0, x1: x1, y1: y1)
                if let clipped = self.clipRect(tx0, ty0, tx1, ty1, element.u0, element.v0, element.u1, element.v1, clipRect) {
                    glyphCellsGray.append(makeTextCell(x0: clipped.x0,
                                                       y0: clipped.y0,
                                                       x1: clipped.x1,
                                                       y1: clipped.y1,
                                                       u0: clipped.u0,
                                                       v0: clipped.v0,
                                                       u1: clipped.u1,
                                                       v1: clipped.v1,
                                                       color: element.color))
                }
            }

            for item in prepared.powerlineGlyphs {
                // Use the same origin as the background quads. Rounding
                // just the separator leaves a half-pixel step at the joint
                // when the view's height is fractional.
                let x0 = lineOriginPx.x + CGFloat(item.column) * cellWidthPx
                let y0 = lineOriginPx.y
                let x1 = x0 + item.entrySize.width
                let y1 = y0 + item.entrySize.height
                let (tx0, ty0, tx1, ty1) = transformRect(x0: x0, y0: y0, x1: x1, y1: y1)
                if let clipped = self.clipRect(tx0, ty0, tx1, ty1, item.u0, item.v0, item.u1, item.v1, clipRect) {
                    glyphCellsGray.append(makeTextCell(x0: clipped.x0,
                                                       y0: clipped.y0,
                                                       x1: clipped.x1,
                                                       y1: clipped.y1,
                                                       u0: clipped.u0,
                                                       v0: clipped.v0,
                                                       u1: clipped.u1,
                                                       v1: clipped.v1,
                                                       color: item.color))
                }
                // Add the joining edge after the DEC line transform so it is
                // exactly one final device pixel even for 2x line modes.
                let transformedCellRect = CGRect(x: CGFloat(min(tx0, tx1)),
                                                 y: CGFloat(min(ty0, ty1)),
                                                 width: CGFloat(abs(tx1 - tx0)),
                                                 height: CGFloat(abs(ty1 - ty0)))
                if let joinRect = PowerlineRenderer.devicePixelJoinRect(codePoint: item.codePoint,
                                                                        transformedCellRect: transformedCellRect),
                   let clippedJoin = self.clipRect(Float(joinRect.minX),
                                                   Float(joinRect.minY),
                                                   Float(joinRect.maxX),
                                                   Float(joinRect.maxY),
                                                   clipRect) {
                    powerlineJoinCells.append(makeColorCell(x0: clippedJoin.0,
                                                            y0: clippedJoin.1,
                                                            x1: clippedJoin.2,
                                                            y1: clippedJoin.3,
                                                            color: item.color))
                }
            }
        }

        for background in prepared.backgrounds {
            let x0 = lineOriginPx.x + (CGFloat(background.startColumn) * cellWidthPx)
            let y0 = lineOriginPx.y
            let x1 = lineOriginPx.x + (CGFloat(background.startColumn + background.columnSpan) * cellWidthPx)
            let y1 = lineOriginPx.y + cellHeightPx
            let (tx0, ty0, tx1, ty1) = transformRect(x0: x0, y0: y0, x1: x1, y1: y1)
            if let clipped = self.clipRect(tx0, ty0, tx1, ty1, clipRect) {
                var color = background.color
                if context.translucentCellBackgroundAlpha != nil {
                    // Both text paths use this step. The replace pipeline
                    // writes premultiplied colors to the drawable.
                    color = SIMD4<Float>(color.x * color.w, color.y * color.w,
                                         color.z * color.w, color.w)
                }
                backgroundCells.append(makeColorCell(x0: clipped.0,
                                                     y0: clipped.1,
                                                     x1: clipped.2,
                                                     y1: clipped.3,
                                                     color: color))
            }
        }

        for image in prepared.images {
            let rect = CGRect(x: CGFloat(image.column) * cellWidth,
                              y: rowBase - image.size.height,
                              width: image.size.width,
                              height: image.size.height)
            if let draw = imageDraw(texture: image.texture,
                                    rect: rect,
                                    uvRect: CGRect(x: 0, y: 0, width: 1, height: 1),
                                    renderMode: renderMode,
                                    clipRect: clipRect,
                                    pivotY: pivotY,
                                    scale: scale) {
                otherImageDraws.append(draw)
            }
        }

        let kittySnapshot = snapshot.kitty.renderSnapshot
        let kittyProtocolScaleX = (kittySnapshot.cellWidth > 0 && cellWidth > 0)
            ? CGFloat(kittySnapshot.cellWidth) / cellWidth
            : context.backingScale
        let kittyProtocolScaleY = (kittySnapshot.cellHeight > 0 && cellHeight > 0)
            ? CGFloat(kittySnapshot.cellHeight) / cellHeight
            : context.backingScale

        // Skipped whole on a frame with no image, which is the common case:
        // the clip rectangle and the loop below produce nothing then.
        if !kittySnapshot.placements.isEmpty {
            let kittyLineClip = ClipRect(
                minX: 0,
                minY: Float(lineOriginPx.y),
                maxX: Float(viewWidthPx),
                maxY: Float(lineOriginPx.y + cellHeightPx))
            for placement in kittySnapshot.placements where !placement.isVirtual {
                let geometry = placement.geometry
                let rowEndAdd = geometry.row.addingReportingOverflow(geometry.rows)
                let rowEnd = rowEndAdd.overflow ? Int.max : rowEndAdd.partialValue
                guard screenRow >= geometry.row,
                      screenRow < rowEnd,
                      let image = kittySnapshot.imagesById[placement.imageId],
                      let texture = kittyTexture(
                        imageId: placement.imageId,
                        renderSnapshot: kittySnapshot) else { continue }
                let offsetX = CGFloat(placement.pixelOffsetX) / kittyProtocolScaleX
                let offsetY = CGFloat(placement.pixelOffsetY) / kittyProtocolScaleY
                let destWidth = placement.pixelWidth > 0
                    ? CGFloat(placement.pixelWidth) / kittyProtocolScaleX
                    : max(0, CGFloat(geometry.columns) * cellWidth - offsetX)
                let destHeight = placement.pixelHeight > 0
                    ? CGFloat(placement.pixelHeight) / kittyProtocolScaleY
                    : max(0, CGFloat(geometry.rows) * cellHeight - offsetY)
                let placementTopY = lineOrigin.y + CGFloat(screenRow - geometry.row + 1) * cellHeight
                let rect = CGRect(
                    x: CGFloat(geometry.column) * cellWidth + offsetX,
                    y: placementTopY - offsetY - destHeight,
                    width: destWidth,
                    height: destHeight)
                guard rect.origin.x.isFinite, rect.origin.y.isFinite,
                      rect.width.isFinite, rect.height.isFinite,
                      rect.width > 0, rect.height > 0 else { continue }
                let source = placement.visibleSource
                let uvRect = CGRect(
                    x: CGFloat(source.x) / CGFloat(image.width),
                    y: CGFloat(source.y) / CGFloat(image.height),
                    width: CGFloat(source.width) / CGFloat(image.width),
                    height: CGFloat(source.height) / CGFloat(image.height))
                guard let draw = imageDraw(
                    texture: texture,
                    rect: rect,
                    uvRect: uvRect,
                    textureOriginTopLeft: true,
                    renderMode: renderMode,
                    clipRect: kittyLineClip,
                    pivotY: pivotY,
                    scale: scale) else { continue }
                switch KittyGraphicsRenderLayer(zIndex: placement.zIndex) {
                case .belowBackground:
                    belowBackgroundImageDraws.append(draw)
                case .belowText:
                    underImageDraws.append(draw)
                case .aboveText:
                    overImageDraws.append(draw)
                }
            }
        }

        for glyph in prepared.glyphs {
            let basePosY = lineOrigin.y + yOffset + glyph.coreTextY + glyph.fitDY
            let pxY = basePosY * scale + glyph.bearingY
            let y0 = pxY
            let y1 = pxY + glyph.height
            let (rawX0, rawY0, rawX1, rawY1) = transformRect(x0: glyph.x0, y0: y0, x1: glyph.x1, y1: y1)
            // Snap in final device space, after DEC double-height transforms.
            // Translate the quad as a whole so fitted glyph sizes stay intact.
            let tx0 = rawX0.rounded()
            let ty0 = rawY0.rounded()
            let tx1 = tx0 + (rawX1 - rawX0)
            let ty1 = ty0 + (rawY1 - rawY0)
            if let clipped = self.clipRect(tx0, ty0, tx1, ty1, glyph.u0, glyph.v0, glyph.u1, glyph.v1, clipRect) {
                let cell = makeTextCell(x0: clipped.x0,
                                        y0: clipped.y0,
                                        x1: clipped.x1,
                                        y1: clipped.y1,
                                        u0: clipped.u0,
                                        v0: clipped.v0,
                                        u1: clipped.u1,
                                        v1: clipped.v1,
                                        color: glyph.color)
                if glyph.usesColorAtlas {
                    glyphCellsColor.append(cell)
                } else {
                    glyphCellsGray.append(cell)
                }
            }
        }

        for decoration in prepared.decorations {
            for span in decoration.spans {
                let basePosY = lineOrigin.y + yOffset + span.coreTextY
                let yCenter = (basePosY + decoration.position) * scale
                appendUnderlineSegments(x0: span.x0,
                                        x1: span.x1,
                                        yCenter: yCenter,
                                        thickness: decoration.thicknessPx,
                                        color: decoration.color,
                                        style: decoration.style,
                                        patternScale: scale,
                                        renderMode: renderMode,
                                        clipRect: clipRect,
                                        pivotY: pivotY,
                                        output: &decorationCells)
                if decoration.isDouble {
                    let yDouble = (basePosY + decoration.position - decoration.doubleGap - 1) * scale
                    appendUnderlineSegments(x0: span.x0,
                                            x1: span.x1,
                                            yCenter: yDouble,
                                            thickness: decoration.thicknessPx,
                                            color: decoration.color,
                                            style: decoration.style,
                                            patternScale: scale,
                                            renderMode: renderMode,
                                            clipRect: clipRect,
                                            pivotY: pivotY,
                                            output: &decorationCells)
                }
            }
        }

        if !prepared.kittyPlaceholders.isEmpty {
            for placeholder in prepared.kittyPlaceholders {
                guard let record = snapshot.kitty.renderSnapshot.placements.first(where: { record in
                    guard record.isVirtual, record.imageId == placeholder.imageId else { return false }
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
                guard let image = snapshot.kitty.renderSnapshot.imagesById[placeholder.imageId],
                      let texture = kittyTexture(imageId: placeholder.imageId,
                                                 renderSnapshot: snapshot.kitty.renderSnapshot) else {
                    continue
                }

                let offsetX = CGFloat(record.pixelOffsetX) / kittyProtocolScaleX
                let offsetY = CGFloat(record.pixelOffsetY) / kittyProtocolScaleY
                let placementOriginX = lineOrigin.x + CGFloat(placeholder.col - placeholder.placeholderCol) * cellWidth + offsetX
                let placementTopY = lineOrigin.y + CGFloat(placeholder.placeholderRow) * cellHeight
                let placementOriginY = placementTopY - CGFloat(record.geometry.rows - 1) * cellHeight - offsetY
                let placementRect = CGRect(x: placementOriginX,
                                           y: placementOriginY,
                                           width: CGFloat(record.geometry.columns) * cellWidth,
                                           height: CGFloat(record.geometry.rows) * cellHeight)
                if placementRect.width <= 0 || placementRect.height <= 0 {
                    continue
                }
                let cellRect = CGRect(x: lineOrigin.x + CGFloat(placeholder.col) * cellWidth,
                                      y: lineOrigin.y,
                                      width: cellWidth,
                                      height: cellHeight)
                guard let geometry = Self.kittyVirtualImageGeometry(
                    source: record.visibleSource,
                    imageWidth: image.width,
                    imageHeight: image.height,
                    placementRect: placementRect,
                    cellRect: cellRect,
                    scale: scale) else {
                    continue
                }
                if let draw = imageDraw(texture: texture,
                                        rect: geometry.visibleRect,
                                        uvRect: geometry.uvRect,
                                        textureOriginTopLeft: true,
                                        renderMode: renderMode,
                                        clipRect: clipRect,
                                        pivotY: pivotY,
                                        scale: scale) {
                    placeholderImageDraws.append(draw)
                }
            }
        }

        return RowDrawData(backgroundCells: backgroundCells,
                           powerlineJoinCells: powerlineJoinCells,
                           glyphCellsGray: glyphCellsGray,
                           glyphCellsColor: glyphCellsColor,
                           decorationCells: decorationCells,
                           belowBackgroundImageDraws: belowBackgroundImageDraws,
                           underImageDraws: underImageDraws,
                           placeholderImageDraws: placeholderImageDraws,
                           overImageDraws: overImageDraws,
                           otherImageDraws: otherImageDraws)
    }

    private func buildShapedSegments(_ segments: [ViewLineSegment],
                                     context: SnapshotRenderContext) -> [ShapedSegment] {
        var shapedSegments: [ShapedSegment] = []
        for segment in segments {
            guard segment.attributedString.length > 0 else {
                continue
            }
            let fullString = segment.attributedString.string as NSString
            var shapedRuns: [ShapedRun] = []
            segment.attributedString.enumerateAttributes(in: NSRange(location: 0, length: segment.attributedString.length),
                                                         options: []) { attributes, range, _ in
                let text = fullString.substring(with: range)
                guard !text.isEmpty else {
                    return
                }
                let runFont = attributes[.font] as? TTFont ?? context.fonts.normal
                // A host fallback font can be replaced by another with the
                // same PostScript name and size; the cached run retains its
                // font, so the object identity is a stable discriminator.
                let fallbackTag: UInt64 = attributes[SwiftTermGlyphPolicyKey] != nil
                    ? UInt64(bitPattern: Int64(ObjectIdentifier(runFont).hashValue)) : 0
                guard let shaped = shaperCache.shape(text: text, font: runFont as CTFont,
                                                     fallbackTag: fallbackTag,
                                                     cascadeSignature: context.fonts.cascadeSignature) else {
                    return
                }
                shapedRuns.append(ShapedRun(attributes: attributes,
                                            utf16Offset: range.location,
                                            sourceCells: segment.cellOrdinals(in: CFRange(location: range.location, length: range.length)),
                                            shaperRun: shaped))
            }
            if !shapedRuns.isEmpty {
                shapedSegments.append(ShapedSegment(segment: segment, runs: shapedRuns))
            }
        }
        return shapedSegments
    }

    /// Reacts to a grow or reset that `ensureRegion` performed on `atlas`.
    /// A reset invalidates every previously issued region, so all glyph
    /// caches must go. A grow preserves pixel coordinates, so glyph entries
    /// stay valid; only UVs already normalized against the old atlas size
    /// (the row caches, and rows emitted earlier in this build pass) are
    /// stale. Either way the current build pass must be redone.
    private func handleAtlasChange(_ atlas: GlyphAtlas, previousSize: Int) {
        if atlas.didReset {
            glyphBitmapResultCache.removeDrawables()
            customGlyphCache.removeAll()
            rowCache.removeAll()
            atlasInvalidatedDuringBuild = true
            if ProfilingStats.enabled {
                if atlas === colorAtlas {
                    activeProfileCounters.colorAtlasResets += 1
                } else {
                    activeProfileCounters.grayscaleAtlasResets += 1
                }
            }
        } else if atlas.size != previousSize {
            rowCache.removeAll()
            atlasInvalidatedDuringBuild = true
            if ProfilingStats.enabled {
                if atlas === colorAtlas {
                    activeProfileCounters.colorAtlasGrows += 1
                } else {
                    activeProfileCounters.grayscaleAtlasGrows += 1
                }
            }
        }
    }

    private func internMetricsFont(_ font: CTFont, fittingFont: CTFont,
                                   renderingScale: CGFloat) -> GlyphMetricsFont {
        let interned = glyphMetricsCache.intern(font: font,
                                                fittingFont: fittingFont,
                                                renderingScale: renderingScale)
        handleMetricsGenerationChange()
        if ProfilingStats.enabled {
            activeProfileCounters.metricsFontRegistryHighWater = max(
                activeProfileCounters.metricsFontRegistryHighWater,
                glyphMetricsCache.fontRegistryHighWater)
        }
        return interned
    }

    private func rasterFontToken(for font: CTFont) -> UInt32 {
        let previousCount = ProfilingStats.enabled ? rasterFontRegistry.count : 0
        if let token = rasterFontRegistry.intern(font) {
            if ProfilingStats.enabled {
                activeProfileCounters.rasterFontRegistryLookups += 1
                if rasterFontRegistry.count == previousCount {
                    activeProfileCounters.rasterFontRegistryHits += 1
                } else {
                    activeProfileCounters.rasterFontRegistryMisses += 1
                }
                activeProfileCounters.rasterFontRegistryHighWater = max(
                    activeProfileCounters.rasterFontRegistryHighWater,
                    rasterFontRegistry.count)
            }
            return token
        }

        // This is a renderer-owned font-registry teardown. Atlas resets do not
        // clear these tokens. A teardown is allowed to clear both glyph-key
        // caches because their tokens must never be rebound to another font.
        let previousEvictions = glyphBitmapResultCache.emptyEvictionCount
        glyphBitmapResultCache.removeAll()
        colorCapableRasterFonts.removeAll(keepingCapacity: true)
        if ProfilingStats.enabled {
            activeProfileCounters.rasterFontRegistryLookups += 1
            activeProfileCounters.rasterFontRegistryMisses += 1
            activeProfileCounters.rasterFontRegistryHighWater = max(
                activeProfileCounters.rasterFontRegistryHighWater,
                rasterFontRegistry.count)
            activeProfileCounters.rasterFontRegistryTeardowns += 1
        }
        rasterFontRegistry.removeAll()
        if ProfilingStats.enabled {
            activeProfileCounters.negativeCacheEvictions +=
                glyphBitmapResultCache.emptyEvictionCount - previousEvictions
        }
        guard let token = rasterFontRegistry.intern(font) else {
            preconditionFailure("raster font registry did not accept a font after teardown")
        }
        return token
    }

    private func profileFullFontToken(rasterFont: CTFont,
                                      fittingFont: CTFont,
                                      renderingScale: CGFloat,
                                      rasterFontToken: UInt32) -> UInt32 {
        guard ProfilingStats.enabled else { return 0 }
        let identity = ProfileFullFontIdentity(
            rasterFont: CoreTextFontIdentity(rasterFont),
            fittingFont: CoreTextFontIdentity(fittingFont),
            renderingScale: renderingScale)
        if let token = profileFullFontTokens[identity] {
            return token
        }
        let maximumFullFonts = 4_096
        guard profileFullFontTokens.count < maximumFullFonts else { return 0 }
        let token = nextProfileFullFontToken
        nextProfileFullFontToken &+= 1
        precondition(nextProfileFullFontToken != 0,
                     "profile full font token exhausted")
        profileFullFontTokens[identity] = token
        if profileFirstFullFontByRaster[rasterFontToken] == nil {
            profileFirstFullFontByRaster[rasterFontToken] = token
        } else {
            activeProfileCounters.fullIdentityTokensAliasingRasterIdentity += 1
        }
        return token
    }

    private func recordProfileGlyphIdentityAlias(fullFontToken: UInt32,
                                                 rasterFontToken: UInt32,
                                                 glyph: CGGlyph) {
        guard ProfilingStats.enabled, fullFontToken != 0 else { return }
        let fullKey = ProfileFullGlyphKey(fullFontToken: fullFontToken,
                                          glyph: glyph)
        if profileFullGlyphKeys.contains(fullKey) {
            return
        }
        let maximumFullGlyphKeys = 65_536
        guard profileFullGlyphKeys.count < maximumFullGlyphKeys else { return }
        profileFullGlyphKeys.insert(fullKey)
        let rasterKey = GlyphKey(rasterFontToken: rasterFontToken, glyph: glyph)
        if profileFirstFullGlyphByRaster[rasterKey] == nil {
            profileFirstFullGlyphByRaster[rasterKey] = fullKey
        } else {
            activeProfileCounters.fullCacheKeysAliasingRasterGlyphKey += 1
        }
    }

    private func handleMetricsGenerationChange() {
        guard metricsCacheGeneration != glyphMetricsCache.generation else { return }
        metricsCacheGeneration = glyphMetricsCache.generation
        guard ProfilingStats.enabled else { return }
        switch glyphMetricsCache.lastDiscardReason {
        case .entryLimit:
            activeProfileCounters.metricsEntryLimitResets += 1
        case .fontLimit:
            activeProfileCounters.metricsFontLimitResets += 1
        case nil:
            break
        }
    }

    @inline(__always)
    private func glyphMetrics(font: inout GlyphMetricsFont, glyph: CGGlyph) -> GlyphMetrics {
        let lookup = glyphMetricsCache.metrics(font: &font, glyph: glyph)
        handleMetricsGenerationChange()
        if ProfilingStats.enabled {
            activeProfileCounters.metricsCacheLookups += 1
            if lookup.wasHit {
                activeProfileCounters.metricsCacheHits += 1
            } else {
                activeProfileCounters.metricsCacheMisses += 1
                activeProfileCounters.glyphBoundsQueries += 1
            }
        }
        return lookup.metrics
    }

    private func resolvedGlyphMetrics(font: CTFont,
                                      fittingFont: CTFont,
                                      renderingScale: CGFloat,
                                      metricsFont: inout GlyphMetricsFont?,
                                      glyph: CGGlyph) -> GlyphMetrics {
        var resolvedMetricsFont = metricsFont ?? internMetricsFont(
            font, fittingFont: fittingFont, renderingScale: renderingScale)
        let metrics = glyphMetrics(font: &resolvedMetricsFont, glyph: glyph)
        metricsFont = resolvedMetricsFont
        return metrics
    }

    @inline(__always)
    private static func relativeLuminance(_ color: SIMD4<Float>) -> Float {
        0.2126 * color.x + 0.7152 * color.y + 0.0722 * color.z
    }

    @inline(__always)
    private func usesDarkOnLightSmoothing(foreground: SIMD4<Float>,
                                          background: SIMD4<Float>,
                                          defaultBackground: SIMD4<Float>? = nil) -> Bool {
#if os(macOS)
        guard rasterizer.fontSmoothing else { return false }
        let fgLuma = Self.relativeLuminance(foreground)
        // Composite translucent cell/selection backgrounds over the terminal's
        // default background, and weight any remaining window translucency
        // against a mid-gray backdrop so low-alpha backgrounds do not
        // misclassify text polarity.
        let backdropLuma: Float
        if let defaultBackground {
            backdropLuma = Self.relativeLuminance(defaultBackground) * defaultBackground.w
                + 0.5 * (1 - defaultBackground.w)
        } else {
            backdropLuma = 0.5
        }
        let bgLuma = Self.relativeLuminance(background) * background.w
            + backdropLuma * (1 - background.w)
        return fgLuma < bgLuma
#else
        return false
#endif
    }

    private func rasterFontCanContainColorGlyphs(token: UInt32, font: CTFont) -> Bool {
        if let known = colorCapableRasterFonts[token] {
            return known
        }
        let capable = CoreTextGlyphRasterizer.canContainColorGlyphs(font)
        colorCapableRasterFonts[token] = capable
        return capable
    }

    private func glyphEntry(rasterFontToken: UInt32,
                            font: CTFont,
                            fittingFont: CTFont,
                            renderingScale: CGFloat,
                            metricsFont: inout GlyphMetricsFont?,
                            glyph: CGGlyph,
                            darkOnLight: Bool = false) -> ResolvedGlyph? {
        // The rasterizer draws a colour-capable font the same way for either
        // polarity, so such a font keeps one atlas entry per glyph.
        let effectiveDarkOnLight = darkOnLight && rasterizer.fontSmoothing
            && !rasterFontCanContainColorGlyphs(token: rasterFontToken, font: font)
        let key = GlyphKey(rasterFontToken: rasterFontToken,
                           glyph: glyph,
                           darkOnLight: effectiveDarkOnLight)
        if ProfilingStats.enabled {
            activeProfileCounters.glyphAtlasLookups += 1
        }
        switch glyphBitmapResultCache.lookup(key) {
        case .drawable(let cached):
            if ProfilingStats.enabled {
                activeProfileCounters.glyphAtlasHits += 1
            }
            return ResolvedGlyph(entry: cached, metricsFromMiss: nil)
        case .permanentEmpty:
            if ProfilingStats.enabled {
                activeProfileCounters.glyphAtlasMisses += 1
                activeProfileCounters.permanentEmptyHits += 1
                activeProfileCounters.negativeCacheHighWater = max(
                    activeProfileCounters.negativeCacheHighWater,
                    glyphBitmapResultCache.emptyHighWaterCount)
            }
            return nil
        case .miss:
            if ProfilingStats.enabled {
                activeProfileCounters.glyphAtlasMisses += 1
                activeProfileCounters.fullGlyphCacheMisses += 1
            }
        }

        let metrics = resolvedGlyphMetrics(font: font,
                                           fittingFont: fittingFont,
                                           renderingScale: renderingScale,
                                           metricsFont: &metricsFont,
                                           glyph: glyph)
        if metrics.inkBounds.width <= 0 || metrics.inkBounds.height <= 0 {
            cachePermanentEmpty(key)
            return nil
        }

        if ProfilingStats.enabled {
            activeProfileCounters.rasterizations += 1
        }
        let bitmap: GlyphBitmap
        switch rasterizer.rasterize(font: font, glyph: glyph, metrics: metrics, darkOnLight: effectiveDarkOnLight) {
        case .bitmap(let result):
            bitmap = result
            if ProfilingStats.enabled {
                activeProfileCounters.bitmapRasterizationResults += 1
                activeProfileCounters.glyphDrawCalls += 1
            }
        case .empty:
            cachePermanentEmpty(key)
            return nil
        case .transientFailure:
            if ProfilingStats.enabled {
                activeProfileCounters.transientRasterizationFailures += 1
            }
            return nil
        }
        let atlasKind: GlyphAtlasKind = bitmap.isColor ? .color : .grayscale
        let atlas = atlasKind == .color ? colorAtlas : grayscaleAtlas
        let previousSize = atlas.size
        let maybeRegion = atlas.ensureRegion(width: bitmap.width, height: bitmap.height)
        handleAtlasChange(atlas, previousSize: previousSize)
        guard let region = maybeRegion else {
            return nil
        }
        atlas.write(region: region, pixels: bitmap.pixels, width: bitmap.width, height: bitmap.height)
        let entry = GlyphEntry(region: region,
                               size: CGSize(width: bitmap.width, height: bitmap.height),
                               bearing: bitmap.bearing,
                               isColor: bitmap.isColor,
                               atlasKind: atlasKind)
        glyphBitmapResultCache.storeDrawable(entry, for: key)
        return ResolvedGlyph(entry: entry, metricsFromMiss: metrics)
    }

    private func glyphSlotFit(resolvedGlyph: ResolvedGlyph,
                              glyph: CGGlyph,
                              columnWidth: Int,
                              cellDimension: CGSize,
                              baselineFromBottom: CGFloat,
                              font: CTFont,
                              fittingFont: CTFont,
                              renderingScale: CGFloat,
                              metricsFont: inout GlyphMetricsFont?,
                              policy: TerminalGlyphPlacementPolicy? = nil,
                              iconHeight: CGFloat = 0,
                              fitsFallbackToCell: Bool = false) -> GlyphSlotFit {
        let resolution = resolvedGlyph.fitMetrics(columnWidth: columnWidth,
                                                  required: policy != nil || fitsFallbackToCell) {
            resolvedGlyphMetrics(font: font,
                                 fittingFont: fittingFont,
                                 renderingScale: renderingScale,
                                 metricsFont: &metricsFont,
                                 glyph: glyph)
        }
        if ProfilingStats.enabled {
            switch resolution.origin {
            case .notNeeded where resolvedGlyph.metricsFromMiss == nil:
                activeProfileCounters.drawableHitsAvoidedMetricsLookup += 1
            case .drawableMiss:
                activeProfileCounters.metricsReusedFromDrawableMiss += 1
            case .metricsCache:
                activeProfileCounters.drawableHitsRequiredMetricsLookup += 1
            case .notNeeded:
                break
            }
        }
        guard let metrics = resolution.metrics else { return .identity }
        if let policy {
            return GlyphSlotFit.calculate(metrics: metrics,
                                          policy: policy,
                                          columnWidth: columnWidth,
                                          cellDimension: cellDimension,
                                          baselineFromBottom: baselineFromBottom,
                                          iconHeight: iconHeight,
                                          renderingScale: renderingScale)
        }
        if fitsFallbackToCell {
            return GlyphSlotFit.fitFallbackToCell(metrics: metrics,
                                                  cellWidth: cellDimension.width,
                                                  renderingScale: renderingScale)
        }
        return GlyphSlotFit.calculate(metrics: metrics,
                                      columnWidth: columnWidth,
                                      cellDimension: cellDimension,
                                      baselineFromBottom: baselineFromBottom,
                                      renderingScale: renderingScale)
    }

    private func cachePermanentEmpty(_ key: GlyphKey) {
        let previousEvictions = glyphBitmapResultCache.emptyEvictionCount
        glyphBitmapResultCache.storePermanentEmpty(key)
        guard ProfilingStats.enabled else { return }
        activeProfileCounters.emptyRasterizationResults += 1
        activeProfileCounters.negativeCacheEvictions +=
            glyphBitmapResultCache.emptyEvictionCount - previousEvictions
        activeProfileCounters.negativeCacheHighWater = max(
            activeProfileCounters.negativeCacheHighWater,
            glyphBitmapResultCache.emptyHighWaterCount)
    }

    private func scaledFontFor(font: CTFont, scale: CGFloat) -> CTFont {
        scaledFontCache.scaled(font, by: scale)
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

    private func customGlyphEntry(codePoint: UInt32,
                                  cellWidthPx: Int,
                                  cellHeightPx: Int,
                                  scale: CGFloat,
                                  baseThicknessPx: Int,
                                  antiAlias: Bool) -> CustomGlyphEntry? {
        let scaleInt = max(1, Int(round(scale)))
        let key = CustomGlyphKey(codePoint: codePoint,
                                 cellWidthPx: cellWidthPx,
                                 cellHeightPx: cellHeightPx,
                                 baseThicknessPx: baseThicknessPx,
                                 scale: scaleInt,
                                 antiAlias: antiAlias)
        if let cached = customGlyphCache[key] {
            return cached
        }
        guard let bitmap = renderCustomGlyphBitmap(codePoint: codePoint,
                                                   cellWidthPx: cellWidthPx,
                                                   cellHeightPx: cellHeightPx,
                                                   scale: scale,
                                                   baseThicknessPx: baseThicknessPx,
                                                   antiAlias: antiAlias) else {
            return nil
        }
        let previousSize = grayscaleAtlas.size
        let maybeRegion = grayscaleAtlas.ensureRegion(width: bitmap.width, height: bitmap.height)
        handleAtlasChange(grayscaleAtlas, previousSize: previousSize)
        guard let region = maybeRegion else {
            return nil
        }
        grayscaleAtlas.write(region: region,
                             pixels: bitmap.pixels,
                             width: bitmap.width,
                             height: bitmap.height)
        let entry = CustomGlyphEntry(region: region,
                                     size: CGSize(width: bitmap.width, height: bitmap.height))
        customGlyphCache[key] = entry
        return entry
    }

    private func renderCustomGlyphBitmap(codePoint: UInt32,
                                         cellWidthPx: Int,
                                         cellHeightPx: Int,
                                         scale: CGFloat,
                                         baseThicknessPx: Int,
                                         antiAlias: Bool) -> CustomGlyphBitmap? {
        guard cellWidthPx > 0, cellHeightPx > 0 else {
            return nil
        }
        let bytesPerPixel = 4
        var pixels = Array(repeating: UInt8(0), count: cellWidthPx * cellHeightPx * bytesPerPixel)
        let drew = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress else {
                return false
            }
            guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
                return false
            }
            let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
            guard let context = CGContext(data: base,
                                          width: cellWidthPx,
                                          height: cellHeightPx,
                                          bitsPerComponent: 8,
                                          bytesPerRow: cellWidthPx * bytesPerPixel,
                                          space: colorSpace,
                                          bitmapInfo: bitmapInfo) else {
                return false
            }

            let cellSize = CGSize(width: CGFloat(cellWidthPx) / scale,
                                  height: CGFloat(cellHeightPx) / scale)
            let cellOrigin = CGPoint.zero

            switch codePoint {
            case let value where PowerlineRenderer.glyph(for: value) != nil:
                context.setShouldAntialias(true)
                context.setAllowsAntialiasing(true)
                context.scaleBy(x: scale, y: scale)
                PowerlineRenderer.draw(codePoint: codePoint,
                                       in: context,
                                       cellRect: CGRect(x: 0,
                                                        y: 0,
                                                        width: cellSize.width,
                                                        height: cellSize.height),
                                       scaleX: scale,
                                       scaleY: scale,
                                       color: TTColor.white.cgColor,
                                       lineWidthPx: baseThicknessPx,
                                       includeJoinOverdraw: false)
                return true
            case UInt32(BoxDrawingRenderer.lowerBoundary)...UInt32(BoxDrawingRenderer.upperBoundary):
                context.setShouldAntialias(false)
                context.setAllowsAntialiasing(false)
                context.scaleBy(x: scale, y: scale)
                BoxDrawingRenderer.draw(codePoint: codePoint,
                                        in: context,
                                        cellOrigin: cellOrigin,
                                        cellSize: cellSize,
                                        scale: scale,
                                        color: TTColor.white,
                                        baseThicknessPx: baseThicknessPx)
                return true
            case UInt32(BlockElementMapping.lowerBoundary)...UInt32(BlockElementMapping.upperBoundary):
                guard let rects = BlockElementMapping.rects(for: codePoint) else {
                    return false
                }
                context.setShouldAntialias(antiAlias)
                context.setAllowsAntialiasing(antiAlias)
                context.scaleBy(x: scale, y: scale)
                let xEighth = cellSize.width / 8.0
                let yEighth = cellSize.height / 8.0
                for rect in rects {
                    var drawRect = rect.rect(in: cellOrigin,
                                             xEighth: xEighth,
                                             yEighth: yEighth,
                                             cellHeight: cellSize.height)
                    if !antiAlias {
                        drawRect = pixelAlignedRect(drawRect, scale: scale)
                    }
                    if drawRect.width <= 0 || drawRect.height <= 0 {
                        continue
                    }
                    let alpha = max(0, min(1, rect.alpha.rawValue))
                    context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: alpha))
                    context.fill(drawRect)
                }
                return true
            default:
                return false
            }
        }
        guard drew else {
            return nil
        }
        return CustomGlyphBitmap(width: cellWidthPx,
                                 height: cellHeightPx,
                                 pixels: pixels)
    }

    private func quadVertices(x0: CGFloat, y0: CGFloat, x1: CGFloat, y1: CGFloat, color: SIMD4<Float>) -> [ColorVertex] {
        let p0 = SIMD2<Float>(Float(x0), Float(y0))
        let p1 = SIMD2<Float>(Float(x1), Float(y0))
        let p2 = SIMD2<Float>(Float(x0), Float(y1))
        let p3 = SIMD2<Float>(Float(x1), Float(y1))
        return [
            ColorVertex(position: p0, color: color),
            ColorVertex(position: p1, color: color),
            ColorVertex(position: p2, color: color),
            ColorVertex(position: p1, color: color),
            ColorVertex(position: p3, color: color),
            ColorVertex(position: p2, color: color),
        ]
    }

    private func glyphQuadVertices(x0: Float, y0: Float, x1: Float, y1: Float,
                                   u0: Float, v0: Float, u1: Float, v1: Float,
                                   color: SIMD4<Float>) -> [GlyphVertex] {
        let p0 = SIMD2<Float>(x0, y0)
        let p1 = SIMD2<Float>(x1, y0)
        let p2 = SIMD2<Float>(x0, y1)
        let p3 = SIMD2<Float>(x1, y1)
        let t0 = SIMD2<Float>(u0, v0)
        let t1 = SIMD2<Float>(u1, v0)
        let t2 = SIMD2<Float>(u0, v1)
        let t3 = SIMD2<Float>(u1, v1)
        return [
            GlyphVertex(position: p0, texCoord: t0, color: color),
            GlyphVertex(position: p1, texCoord: t1, color: color),
            GlyphVertex(position: p2, texCoord: t2, color: color),
            GlyphVertex(position: p1, texCoord: t1, color: color),
            GlyphVertex(position: p3, texCoord: t3, color: color),
            GlyphVertex(position: p2, texCoord: t2, color: color),
        ]
    }

    private func makeColorCell(x0: Float, y0: Float, x1: Float, y1: Float, color: SIMD4<Float>) -> ColorCell {
        let position = SIMD2<Float>(x0, y0)
        let size = SIMD2<Float>(x1 - x0, y1 - y0)
        return ColorCell(position: position, size: size, color: color)
    }

    private func makeTextCell(x0: Float,
                              y0: Float,
                              x1: Float,
                              y1: Float,
                              u0: Float,
                              v0: Float,
                              u1: Float,
                              v1: Float,
                              color: SIMD4<Float>) -> TextCell {
        let position = SIMD2<Float>(x0, y0)
        let size = SIMD2<Float>(x1 - x0, y1 - y0)
        let texOrigin = SIMD2<Float>(u0, v0)
        let texSize = SIMD2<Float>(u1 - u0, v1 - v0)
        return TextCell(position: position,
                        size: size,
                        texOrigin: texOrigin,
                        texSize: texSize,
                        color: color)
    }

    /// Retains Metal buffers until the GPU completes their command buffer.
    ///
    /// The completion handler carries only this checked owner and a value ID.
    /// MTLBuffer references stay inside Locked storage and never enter the
    /// Sendable completion closure.
    final class MetalBufferRecycler: Sendable {
        private struct State {
            var available: [Int: [MTLBuffer]] = [:]
            var pending: [UInt64: [MTLBuffer]] = [:]
            var nextBatchID: UInt64 = 1
        }

        private let maxBuffersPerSize: Int
        private let state = Locked(State())

        init(maxBuffersPerSize: Int = 4) {
            precondition(maxBuffersPerSize > 0)
            self.maxBuffersPerSize = maxBuffersPerSize
        }

        func take(length: Int) -> MTLBuffer? {
            state.withLock { state in
                guard var bucket = state.available[length],
                      let buffer = bucket.popLast() else { return nil }
                state.available[length] = bucket
                return buffer
            }
        }

        func retainUntilCompletion(_ buffers: [MTLBuffer]) -> UInt64? {
            guard !buffers.isEmpty else { return nil }
            return state.withLock { state in
                let batchID = state.nextBatchID
                state.nextBatchID &+= 1
                precondition(state.nextBatchID != 0,
                             "Metal buffer batch identifier exhausted")
                state.pending[batchID] = buffers
                return batchID
            }
        }

        func complete(batchID: UInt64) {
            state.withLock { state in
                guard let buffers = state.pending.removeValue(forKey: batchID) else {
                    return
                }
                for buffer in buffers {
                    let length = buffer.length
                    var bucket = state.available[length, default: []]
                    if bucket.count < maxBuffersPerSize {
                        bucket.append(buffer)
                        state.available[length] = bucket
                    }
                }
            }
        }

        var pendingBatchCount: Int {
            state.withLock { $0.pending.count }
        }
    }

    private final class BufferPool {
        private let device: MTLDevice
        private let alignment = 256
        private let recycler = MetalBufferRecycler()
        private var frameBuffers: [MTLBuffer] = []

        init(device: MTLDevice) {
            self.device = device
        }

        func beginFrame() {
            frameBuffers.removeAll(keepingCapacity: true)
        }

        func makeBuffer<T>(_ vertices: [T]) -> MTLBuffer? {
            let byteCount = vertices.count * MemoryLayout<T>.stride
            guard byteCount > 0 else {
                return nil
            }
            let length = alignedLength(byteCount)
            guard let buffer = dequeue(length: length) else {
                return nil
            }
            _ = vertices.withUnsafeBytes { raw in
                memcpy(buffer.contents(), raw.baseAddress!, byteCount)
            }
            frameBuffers.append(buffer)
            return buffer
        }

        func commit(commandBuffer: MTLCommandBuffer) {
            let buffers = frameBuffers
            guard let batchID = recycler.retainUntilCompletion(buffers) else { return }
            let recycler = recycler
            commandBuffer.addCompletedHandler { _ in
                recycler.complete(batchID: batchID)
            }
        }

        private func alignedLength(_ length: Int) -> Int {
            // Round up to a coarse power-of-two size class. Exact-length
            // buckets never match again when the number of drawn cells
            // changes every frame (e.g. htop), so the pool would retain
            // up to maxBuffersPerSize buffers per distinct length and grow
            // without bound. Size classes keep the bucket count small and
            // make recycled buffers actually reusable.
            let aligned = ((length + alignment - 1) / alignment) * alignment
            let minimumClass = 4096
            if aligned <= minimumClass {
                return minimumClass
            }
            var size = minimumClass
            while size < aligned {
                size *= 2
            }
            return size
        }

        private func dequeue(length: Int) -> MTLBuffer? {
            if let buffer = recycler.take(length: length) {
                return buffer
            }
            return device.makeBuffer(length: length, options: .storageModeShared)
        }
    }

    struct ShaperKey: Hashable {
        let fontName: String
        let fontSize: CGFloat
        let text: String
        /// Distinguishes host fallback fonts that share a PostScript name and
        /// size but are different fonts (for example after the host reloads
        /// its font and bumps the provider generation). 0 for ordinary runs.
        let fallbackTag: UInt64
        /// Distinguishes fonts with the same PostScript name and size that
        /// carry different cascade lists (`fallbackFonts` or caller cascades).
        let cascadeSignature: UInt64
    }

    struct ShaperGlyphRun {
        let font: CTFont
        let glyphs: [CGGlyph]
        let positions: [CGPoint]
        let stringIndices: [CFIndex]
    }

    struct ShaperRun {
        let glyphRuns: [ShaperGlyphRun]
        let glyphCount: Int
    }

    private struct ShapedRun {
        let attributes: [NSAttributedString.Key: Any]
        let utf16Offset: Int
        /// Terminal cells covered by this run's source text.
        let sourceCells: Range<Int>
        let shaperRun: ShaperRun
    }

    private struct ShapedSegment {
        let segment: ViewLineSegment
        let runs: [ShapedRun]
    }

    final class ShaperCache {
        private let maxEntries: Int
        private var cache: [ShaperKey: ShaperRun] = [:]
        private var order: [ShaperKey] = []

        init(maxEntries: Int) {
            self.maxEntries = maxEntries
        }

        func removeAll() {
            cache.removeAll(keepingCapacity: true)
            order.removeAll(keepingCapacity: true)
        }

        func shape(text: String, font: CTFont, fallbackTag: UInt64 = 0, cascadeSignature: UInt64 = 0) -> ShaperRun? {
            guard !text.isEmpty else {
                return nil
            }
            let key = ShaperKey(fontName: CTFontCopyPostScriptName(font) as String,
                                fontSize: CTFontGetSize(font),
                                text: text,
                                fallbackTag: fallbackTag,
                                cascadeSignature: cascadeSignature)
            if let cached = cache[key] {
                return cached
            }

            // buildAttributedString supplies terminal cells in their final
            // screen order. Keep that order when CoreText shapes glyphs for
            // the Metal atlas; otherwise CoreText applies BiDi a second time.
            let writingDirectionKey = NSAttributedString.Key(kCTWritingDirectionAttributeName as String)
            let attributedString = NSAttributedString(string: text, attributes: [
                .font: font,
                writingDirectionKey: [NSNumber(value: 2)],
            ])
            let line = CTLineCreateWithAttributedString(attributedString)
            guard let runs = CTLineGetGlyphRuns(line) as? [CTRun], !runs.isEmpty else {
                return nil
            }

            var glyphRuns: [ShaperGlyphRun] = []
            var glyphCount = 0
            for run in runs {
                let count = CTRunGetGlyphCount(run)
                if count == 0 {
                    continue
                }
                let attributes = CTRunGetAttributes(run) as? [NSAttributedString.Key: Any] ?? [:]
                let runFont: CTFont = {
                    if let runFont = attributes[.font] as? TTFont {
                        return runFont as CTFont
                    }
                    return font
                }()
                let glyphs = [CGGlyph](unsafeUninitializedCapacity: count) { bufferPointer, countOut in
                    CTRunGetGlyphs(run, CFRange(), bufferPointer.baseAddress!)
                    countOut = count
                }
                var runPositions = [CGPoint](repeating: .zero, count: count)
                CTRunGetPositions(run, CFRange(), &runPositions)
                var runStringIndices = [CFIndex](repeating: 0, count: count)
                CTRunGetStringIndices(run, CFRange(), &runStringIndices)
                glyphRuns.append(ShaperGlyphRun(font: runFont,
                                                glyphs: glyphs,
                                                positions: runPositions,
                                                stringIndices: runStringIndices))
                glyphCount += count
            }

            let result = ShaperRun(glyphRuns: glyphRuns, glyphCount: glyphCount)
            insert(key: key, run: result)
            return result
        }

        private func insert(key: ShaperKey, run: ShaperRun) {
            if cache[key] == nil {
                order.append(key)
            }
            cache[key] = run
            while order.count > maxEntries {
                let evicted = order.removeFirst()
                cache.removeValue(forKey: evicted)
            }
        }
    }

    @inline(__always)
    private func colorToSIMD(_ color: TTColor) -> SIMD4<Float> {
        colorSIMDCache.value(for: color)
    }

    private func makeBuffer<T>(_ vertices: [T]) -> MTLBuffer? {
        return bufferPool.makeBuffer(vertices)
    }

    private func makeStaticBuffer<T>(_ vertices: [T]) -> (MTLBuffer?, Int) {
        let count = vertices.count
        guard count > 0 else {
            return (nil, 0)
        }
        let byteCount = count * MemoryLayout<T>.stride
        guard let buffer = device.makeBuffer(length: byteCount, options: .storageModeShared) else {
            return (nil, 0)
        }
        _ = vertices.withUnsafeBytes { raw in
            memcpy(buffer.contents(), raw.baseAddress!, byteCount)
        }
        return (buffer, count)
    }

    private func makeImageDrawBuffers(_ draws: [ImageDraw]) -> [ImageDrawBuffer] {
        guard !draws.isEmpty else {
            return []
        }
        var result: [ImageDrawBuffer] = []
        result.reserveCapacity(draws.count)
        for draw in draws {
            let (buffer, count) = makeStaticBuffer(draw.vertices)
            guard let buffer, count > 0 else {
                continue
            }
            result.append(ImageDrawBuffer(texture: draw.texture, buffer: buffer, vertexCount: count))
        }
        return result
    }

    /// Copies `vertices` into `buffer` when it is large enough, or else into
    /// a new buffer.
    ///
    /// Writing into a buffer an earlier frame drew from is safe only because
    /// `render` holds the single frame permit while it builds: every frame
    /// before this one has completed on the GPU.
    private func makeStaticBuffer<T>(_ vertices: [T], reusing buffer: MTLBuffer?) -> (MTLBuffer?, Int) {
        let count = vertices.count
        let byteCount = count * MemoryLayout<T>.stride
        guard count > 0, let buffer, buffer.length >= byteCount else {
            return makeStaticBuffer(vertices)
        }
        _ = vertices.withUnsafeBytes { raw in
            memcpy(buffer.contents(), raw.baseAddress!, byteCount)
        }
        return (buffer, count)
    }

    /// Makes a row's buffers, writing into `previous`'s buffers where they are
    /// large enough: a row placed again after it moved has the same number of
    /// cells, so scrolling allocates nothing, and a line rebuilt in place
    /// usually fits the buffers it had.
    private func makeRowBuffers(from data: RowDrawData, reusing previous: RowDrawBuffers?) -> RowDrawBuffers {
        let (backgroundBuffer, backgroundCount) = makeStaticBuffer(data.backgroundCells,
                                                                   reusing: previous?.backgroundBuffer)
        let (powerlineJoinBuffer, powerlineJoinCount) = makeStaticBuffer(data.powerlineJoinCells,
                                                                         reusing: previous?.powerlineJoinBuffer)
        let (glyphGrayBuffer, glyphGrayCount) = makeStaticBuffer(data.glyphCellsGray,
                                                                 reusing: previous?.glyphGrayBuffer)
        let (glyphColorBuffer, glyphColorCount) = makeStaticBuffer(data.glyphCellsColor,
                                                                   reusing: previous?.glyphColorBuffer)
        let (decorationBuffer, decorationCount) = makeStaticBuffer(data.decorationCells,
                                                                   reusing: previous?.decorationBuffer)
        return RowDrawBuffers(backgroundBuffer: backgroundBuffer,
                              backgroundCount: backgroundCount,
                              powerlineJoinBuffer: powerlineJoinBuffer,
                              powerlineJoinCount: powerlineJoinCount,
                              glyphGrayBuffer: glyphGrayBuffer,
                              glyphGrayCount: glyphGrayCount,
                              glyphColorBuffer: glyphColorBuffer,
                              glyphColorCount: glyphColorCount,
                              decorationBuffer: decorationBuffer,
                              decorationCount: decorationCount,
                              belowBackgroundImageBuffers: makeImageDrawBuffers(
                                data.belowBackgroundImageDraws),
                              underImageBuffers: makeImageDrawBuffers(data.underImageDraws),
                              placeholderImageBuffers: makeImageDrawBuffers(data.placeholderImageDraws),
                              overImageBuffers: makeImageDrawBuffers(data.overImageDraws),
                              otherImageBuffers: makeImageDrawBuffers(data.otherImageDraws))
    }

    private func drawCellBuffer<T>(_ cells: [T],
                                   pipeline: MTLRenderPipelineState,
                                   texture: MTLTexture?,
                                   encoder: MTLRenderCommandEncoder,
                                   viewport: SIMD2<Float>) {
        guard !cells.isEmpty, let buffer = makeBuffer(cells) else {
            return
        }
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBuffer(buffer, offset: 0, index: 0)
        var viewportVar = viewport
        encoder.setVertexBytes(&viewportVar, length: MemoryLayout<SIMD2<Float>>.stride, index: 1)
        if let texture {
            encoder.setFragmentTexture(texture, index: 0)
            encoder.setFragmentSamplerState(sampler, index: 0)
        }
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: cells.count * 6)
    }

    private func drawFrameData(_ frame: FrameDrawData, backgroundPipeline: MTLRenderPipelineState,
                               cellTextGrayPipeline: MTLRenderPipelineState,
                               encoder: MTLRenderCommandEncoder, viewport: SIMD2<Float>) {
        drawImageBatches(frame.belowBackgroundImageDraws, encoder: encoder, viewport: viewport)

        drawCellBuffer(frame.backgroundCells,
                       pipeline: backgroundPipeline,
                       texture: nil,
                       encoder: encoder,
                       viewport: viewport)

        drawImageBatches(frame.underImageDraws, encoder: encoder, viewport: viewport)

        drawCellBuffer(frame.powerlineJoinCells,
                       pipeline: cellColorPipeline,
                       texture: nil,
                       encoder: encoder,
                       viewport: viewport)

        drawCellBuffer(frame.glyphCellsGray,
                       pipeline: cellTextGrayPipeline,
                       texture: grayscaleAtlas.texture,
                       encoder: encoder,
                       viewport: viewport)

        drawCellBuffer(frame.glyphCellsColor,
                       pipeline: cellTextPipeline,
                       texture: colorAtlas.texture,
                       encoder: encoder,
                       viewport: viewport)

        drawCellBuffer(frame.decorationCells,
                       pipeline: cellColorPipeline,
                       texture: nil,
                       encoder: encoder,
                       viewport: viewport)

        drawImageBatches(frame.placeholderImageDraws, encoder: encoder, viewport: viewport)
        drawImageBatches(frame.overImageDraws, encoder: encoder, viewport: viewport)
        drawImageBatches(frame.otherImageDraws, encoder: encoder, viewport: viewport)
    }

    private func drawImageBatches(_ draws: [ImageDraw], encoder: MTLRenderCommandEncoder, viewport: SIMD2<Float>) {
        guard !draws.isEmpty else {
            return
        }
        encoder.setRenderPipelineState(textPipeline)
        encoder.setFragmentSamplerState(sampler, index: 0)
        var viewportVar = viewport
        encoder.setVertexBytes(&viewportVar, length: MemoryLayout<SIMD2<Float>>.stride, index: 1)
        for draw in draws {
            guard let buffer = makeBuffer(draw.vertices) else {
                continue
            }
            encoder.setVertexBuffer(buffer, offset: 0, index: 0)
            encoder.setFragmentTexture(draw.texture, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: draw.vertices.count)
        }
    }

    private func drawVertexBuffers(rows: [RowDrawBuffers],
                                   bufferKey: KeyPath<RowDrawBuffers, MTLBuffer?>,
                                   countKey: KeyPath<RowDrawBuffers, Int>,
                                   pipeline: MTLRenderPipelineState,
                                   texture: MTLTexture?,
                                   encoder: MTLRenderCommandEncoder,
                                   viewport: SIMD2<Float>) {
        var hasAny = false
        for row in rows {
            if row[keyPath: bufferKey] != nil {
                hasAny = true
                break
            }
        }
        guard hasAny else {
            return
        }
        encoder.setRenderPipelineState(pipeline)
        var viewportVar = viewport
        encoder.setVertexBytes(&viewportVar, length: MemoryLayout<SIMD2<Float>>.stride, index: 1)
        if let texture {
            encoder.setFragmentTexture(texture, index: 0)
            encoder.setFragmentSamplerState(sampler, index: 0)
        }
        for row in rows {
            guard let buffer = row[keyPath: bufferKey] else {
                continue
            }
            let count = row[keyPath: countKey]
            if count == 0 {
                continue
            }
            encoder.setVertexBuffer(buffer, offset: 0, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: count * 6)
        }
    }

    private func drawImageRows(rows: [RowDrawBuffers],
                               imageKey: KeyPath<RowDrawBuffers, [ImageDrawBuffer]>,
                               encoder: MTLRenderCommandEncoder,
                               viewport: SIMD2<Float>) {
        var hasAny = false
        for row in rows {
            if !row[keyPath: imageKey].isEmpty {
                hasAny = true
                break
            }
        }
        guard hasAny else {
            return
        }
        encoder.setRenderPipelineState(textPipeline)
        encoder.setFragmentSamplerState(sampler, index: 0)
        var viewportVar = viewport
        encoder.setVertexBytes(&viewportVar, length: MemoryLayout<SIMD2<Float>>.stride, index: 1)
        for row in rows {
            for draw in row[keyPath: imageKey] {
                encoder.setVertexBuffer(draw.buffer, offset: 0, index: 0)
                encoder.setFragmentTexture(draw.texture, index: 0)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: draw.vertexCount)
            }
        }
    }

    private func buildCursorDrawData(snapshot: TerminalSnapshot,
                                     context: SnapshotRenderContext,
                                     scale: CGFloat,
                                     cellWidth: CGFloat,
                                     cellHeight: CGFloat,
                                     yDisp: Int,
                                     firstRow: Int,
                                     lastRow: Int) -> (colorVertices: [ColorVertex],
                                                       glyphVerticesGray: [GlyphVertex],
                                                       glyphVerticesColor: [GlyphVertex]) {
        guard let cursor = snapshot.cursor, !cursor.hidden else {
            return ([], [], [])
        }
        let cursorRow = cursor.absoluteRow
        if cursorRow < firstRow || cursorRow > lastRow {
            return ([], [], [])
        }
        if cursor.visualCol < 0 || cursor.visualCol >= snapshot.cols {
            return ([], [], [])
        }
        let cursorStyle = snapshot.cursorStyle
        let hasFocus = context.cursorHasFocus
        let blinkOn = redrawState.cursorBlinkOn
        if hasFocus && isBlinkStyle(cursorStyle) && !blinkOn {
            return ([], [], [])
        }
        let lineOffset = cellHeight * CGFloat(cursorRow - yDisp + 1)
        let lineOrigin = CGPoint(x: 0, y: context.viewBounds.height - lineOffset)
        let lineOriginPx = CGPoint(x: lineOrigin.x * scale, y: lineOrigin.y * scale)
        let cellWidthPx = cellWidth * scale
        let cellHeightPx = cellHeight * scale
        let doublePosition: CGFloat = cursor.renderMode == .single ? 1.0 : 2.0
        // Span the cursor across the full character so a block/underline cursor
        // covers a full-width (CJK) glyph instead of only its left half, matching
        // the CoreGraphics caret.
        let cursorColumnWidth = CGFloat(cursor.columnWidth)

        let x0 = lineOriginPx.x + CGFloat(cursor.visualCol) * cellWidthPx * doublePosition
        let y0 = lineOriginPx.y
        let x1 = x0 + cellWidthPx * doublePosition * cursorColumnWidth
        let y1 = y0 + cellHeightPx

        let renderData = cursor.renderData
        let cursorColor = colorToSIMD(renderData.cursorColor)
        let cursorClip = ClipRect(minX: Float(x0), minY: Float(y0), maxX: Float(x1), maxY: Float(y1))
        var colorVertices: [ColorVertex] = []
        var glyphVerticesGray: [GlyphVertex] = []
        var glyphVerticesColor: [GlyphVertex] = []

        if !hasFocus {
            // Core Graphics centers its 3-point stroke on the cell boundary.
            // Clipping keeps only the inner half of that stroke.
            let stroke = max(1, 1.5 * scale)
            colorVertices.append(contentsOf: quadVertices(x0: CGFloat(x0),
                                                          y0: CGFloat(y0),
                                                          x1: CGFloat(x1),
                                                          y1: CGFloat(y0 + stroke),
                                                          color: cursorColor))
            colorVertices.append(contentsOf: quadVertices(x0: CGFloat(x0),
                                                          y0: CGFloat(y1 - stroke),
                                                          x1: CGFloat(x1),
                                                          y1: CGFloat(y1),
                                                          color: cursorColor))
            colorVertices.append(contentsOf: quadVertices(x0: CGFloat(x0),
                                                          y0: CGFloat(y0 + stroke),
                                                          x1: CGFloat(x0 + stroke),
                                                          y1: CGFloat(y1 - stroke),
                                                          color: cursorColor))
            colorVertices.append(contentsOf: quadVertices(x0: CGFloat(x1 - stroke),
                                                          y0: CGFloat(y0 + stroke),
                                                          x1: CGFloat(x1),
                                                          y1: CGFloat(y1 - stroke),
                                                          color: cursorColor))
            return (colorVertices, [], [])
        }

        switch cursorStyle {
        case .blinkBar, .steadyBar:
            let barWidth = max(1, 2 * scale)
            colorVertices.append(contentsOf: quadVertices(x0: CGFloat(x0),
                                                          y0: CGFloat(y0),
                                                          x1: CGFloat(x0 + barWidth),
                                                          y1: CGFloat(y1),
                                                          color: cursorColor))
            return (colorVertices, [], [])
        case .blinkUnderline, .steadyUnderline:
            let underlineHeight = max(1, 2 * scale)
            colorVertices.append(contentsOf: quadVertices(x0: CGFloat(x0),
                                                          y0: CGFloat(y0),
                                                          x1: CGFloat(x1),
                                                          y1: CGFloat(y0 + underlineHeight),
                                                          color: cursorColor))
            return (colorVertices, [], [])
        case .blinkBlock, .steadyBlock:
            colorVertices.append(contentsOf: quadVertices(x0: CGFloat(x0),
                                                          y0: CGFloat(y0),
                                                          x1: CGFloat(x1),
                                                          y1: CGFloat(y1),
                                                          color: cursorColor))
        }

        let caretTextColor = renderData.textColor
        if renderData.cellAttribute.style.contains(.invisible)
            || (!snapshot.style.textBlinkVisible && renderData.cellAttribute.style.contains(.blink)) {
            return (colorVertices, [], [])
        }
        if PowerlineRenderer.shouldRender(codePoint: UInt32(renderData.code),
                                          customGlyphsEnabled: renderData.customBlockGlyphs) {
            let cursorCellWidthPx = max(1, Int(round(cellWidthPx * cursorColumnWidth)))
            let cursorCellHeightPx = max(1, Int(round(cellHeightPx)))
            let minThicknessPx = max(1, Int(round(scale)))
            let baseThicknessPx = max(minThicknessPx,
                                      Int(round(scale * context.fonts.underlineThickness() * 1.35)))
            if let entry = customGlyphEntry(codePoint: UInt32(renderData.code),
                                            cellWidthPx: cursorCellWidthPx,
                                            cellHeightPx: cursorCellHeightPx,
                                            scale: scale,
                                            baseThicknessPx: baseThicknessPx,
                                            antiAlias: true) {
                let atlasSize = Float(grayscaleAtlas.size)
                let u0 = Float(entry.region.x) / atlasSize
                let v0 = Float(entry.region.y) / atlasSize
                let u1 = Float(entry.region.x + entry.region.width) / atlasSize
                let v1 = Float(entry.region.y + entry.region.height) / atlasSize
                let glyphX0 = Float(x0)
                // Reuse the row's base-size mask and apply its DEC line
                // transform, rather than rasterizing a wider/narrower stroke
                // under the cursor. The cursor clip selects the visible half
                // of a double-height line.
                let glyphX1 = glyphX0 + Float(entry.size.width * doublePosition)
                let glyphY0: Float
                let glyphHeight: Float
                switch cursor.renderMode {
                case .doubledTop:
                    glyphY0 = Float(y0 - cellHeightPx)
                    glyphHeight = Float(entry.size.height * 2)
                case .doubledDown:
                    glyphY0 = Float(y0)
                    glyphHeight = Float(entry.size.height * 2)
                case .single, .doubleWidth:
                    glyphY0 = Float(y0)
                    glyphHeight = Float(entry.size.height)
                }
                let glyphY1 = glyphY0 + glyphHeight
                if let clipped = self.clipRect(glyphX0, glyphY0, glyphX1, glyphY1,
                                               u0, v0, u1, v1, cursorClip) {
                    glyphVerticesGray.append(contentsOf: glyphQuadVertices(x0: clipped.x0,
                                                                           y0: clipped.y0,
                                                                           x1: clipped.x1,
                                                                           y1: clipped.y1,
                                                                           u0: clipped.u0,
                                                                           v0: clipped.v0,
                                                                           u1: clipped.u1,
                                                                           v1: clipped.v1,
                                                                           color: colorToSIMD(caretTextColor)))
                }
            }
            return (colorVertices, glyphVerticesGray, glyphVerticesColor)
        }
        let attributes = renderData.attributes.isEmpty
            ? [.font: renderData.normalFont] : renderData.attributes
        // A host glyph fallback carries an explicit font; appending a
        // variation selector would only fight it.
        let usesGlyphFallback = attributes[SwiftTermGlyphPolicyKey] != nil
        let attributedString = NSAttributedString(
            string: usesGlyphFallback ? String(renderData.character)
                                      : UnicodeUtil.textPresentationAdjusted(renderData.character),
            attributes: attributes)
        let ctline = CTLineCreateWithAttributedString(attributedString)
        guard let runs = CTLineGetGlyphRuns(ctline) as? [CTRun] else {
            return (colorVertices, [], [])
        }
        let yOffset = context.baselineOffset
        let textColorSIMD = colorToSIMD(caretTextColor)
        let cursorDarkOnLight = usesDarkOnLightSmoothing(
            foreground: textColorSIMD,
            background: cursorColor,
            defaultBackground: colorToSIMD(context.effectiveBackgroundColor))

        for run in runs {
            let runGlyphsCount = CTRunGetGlyphCount(run)
            if runGlyphsCount == 0 {
                continue
            }
            let runAttributes = CTRunGetAttributes(run) as? [NSAttributedString.Key: Any] ?? [:]
            let runFont = runAttributes[.font] as? TTFont ?? renderData.normalFont
            let ctFont = runFont as CTFont
            let scaledFont = scaledFontFor(font: ctFont, scale: scale)
            let rasterFontToken = rasterFontToken(for: scaledFont)
            let fullFontToken = profileFullFontToken(rasterFont: scaledFont,
                                                     fittingFont: ctFont,
                                                     renderingScale: scale,
                                                     rasterFontToken: rasterFontToken)
            var metricsFont: GlyphMetricsFont?

            let runGlyphs = [CGGlyph](unsafeUninitializedCapacity: runGlyphsCount) { bufferPointer, count in
                CTRunGetGlyphs(run, CFRange(), bufferPointer.baseAddress!)
                count = runGlyphsCount
            }
            var coreTextPositions = [CGPoint](repeating: .zero, count: runGlyphsCount)
            CTRunGetPositions(run, CFRange(), &coreTextPositions)

            for i in 0..<runGlyphsCount {
                let glyph = runGlyphs[i]
                recordProfileGlyphIdentityAlias(fullFontToken: fullFontToken,
                                                rasterFontToken: rasterFontToken,
                                                glyph: glyph)
                guard let resolvedGlyph = glyphEntry(
                    rasterFontToken: rasterFontToken,
                    font: scaledFont,
                    fittingFont: ctFont,
                    renderingScale: scale,
                    metricsFont: &metricsFont,
                    glyph: glyph,
                    darkOnLight: cursorDarkOnLight) else {
                    continue
                }
                let entry = resolvedGlyph.entry
                if entry.size.width <= 0 || entry.size.height <= 0 {
                    continue
                }
                let ctPos = coreTextPositions[i]
                // Center the glyph under the cursor the same way as normal text so
                // a full-width (CJK) character doesn't shift when the caret lands on it.
                let cursorGlyphPolicy = runAttributes[SwiftTermGlyphPolicyKey]
                    as? TerminalGlyphPlacementPolicy
                let fit = glyphSlotFit(resolvedGlyph: resolvedGlyph,
                                       glyph: glyph,
                                       columnWidth: cursor.columnWidth,
                                       cellDimension: context.cellDimension,
                                       baselineFromBottom: yOffset,
                                       font: scaledFont,
                                       fittingFont: ctFont,
                                       renderingScale: scale,
                                       metricsFont: &metricsFont,
                                       policy: cursorGlyphPolicy,
                                       iconHeight: cursorGlyphPolicy != nil
                                           ? CTFontGetAscent(context.fonts.normal as CTFont) * scale : 0)
                let basePos = CGPoint(x: lineOrigin.x + cellWidth * doublePosition * CGFloat(cursor.visualCol) + fit.dx * doublePosition,
                                      y: lineOrigin.y + yOffset + ctPos.y + fit.dy)
                // The block cursor uses the same pixel grid as the row glyphs.
                let x0 = Float(basePos.x * scale + entry.bearing.x * fit.scaleX).rounded()
                let y0 = Float(basePos.y * scale + entry.bearing.y * fit.scaleY).rounded()
                let x1 = x0 + Float(entry.size.width * fit.scaleX)
                let y1 = y0 + Float(entry.size.height * fit.scaleY)

                let atlasSize = entry.atlasKind == .color ? colorAtlas.size : grayscaleAtlas.size
                let u0 = Float(entry.region.x) / Float(atlasSize)
                let v0 = Float(entry.region.y) / Float(atlasSize)
                let u1 = Float(entry.region.x + entry.region.width) / Float(atlasSize)
                let v1 = Float(entry.region.y + entry.region.height) / Float(atlasSize)

                let color = entry.isColor ? SIMD4<Float>(1, 1, 1, 1) : textColorSIMD
                if let clipped = self.clipRect(x0, y0, x1, y1, u0, v0, u1, v1, cursorClip) {
                    let vertices = glyphQuadVertices(x0: clipped.x0, y0: clipped.y0,
                                                     x1: clipped.x1, y1: clipped.y1,
                                                     u0: clipped.u0, v0: clipped.v0,
                                                     u1: clipped.u1, v1: clipped.v1,
                                                     color: color)
                    switch entry.atlasKind {
                    case .grayscale:
                        glyphVerticesGray.append(contentsOf: vertices)
                    case .color:
                        glyphVerticesColor.append(contentsOf: vertices)
                    }
                }
            }
        }

        return (colorVertices, glyphVerticesGray, glyphVerticesColor)
    }

    private func texture(for image: SnapshotImage) -> MTLTexture? {
        if let cached = imageTextureCache.object(forKey: image) {
            return cached
        }
        var texture: MTLTexture?
        if let cgImage = image.cgImage {
            texture = loadTexture(cgImage: cgImage)
        }
        #if os(macOS)
        if texture == nil, let data = image.externalImage?.tiffRepresentation {
            texture = loadTexture(data: data)
        }
        #else
        if texture == nil, let data = image.externalImage?.pngData() {
            texture = loadTexture(data: data)
        }
        #endif
        if let texture {
            imageTextureCache.setObject(texture, forKey: image)
        } else {
#if DEBUG
            let key = ObjectIdentifier(image)
            if !imageTextureFailures.contains(key) {
                imageTextureFailures.insert(key)
                print("Metal: failed to create texture for image size=\(image.size)")
            }
#endif
        }
        return texture
    }

    private func loadTexture(cgImage: CGImage) -> MTLTexture? {
        // MTKTextureLoader aborts on an oversized image instead of throwing.
        guard let fitted = Self.scaleToFit(cgImage, maximumDimension: maximumTextureDimension) else {
            return nil
        }
        let uploadImage = Self.premultiplyStraightAlphaIfNeeded(fitted)
        return try? textureLoader.newTexture(cgImage: uploadImage, options: textureOptions())
    }

    private func loadTexture(data: Data) -> MTLTexture? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else {
            return nil
        }
        if max(width, height) > maximumTextureDimension {
            guard let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                return nil
            }
            return loadTexture(cgImage: cgImage)
        }
        return try? textureLoader.newTexture(data: data, options: textureOptions())
    }

    private func kittyTexture(
        imageId: UInt32,
        renderSnapshot: KittyGraphicsRenderSnapshot
    ) -> MTLTexture? {
        guard let image = renderSnapshot.imagesById[imageId] else {
            return nil
        }
        let signature = KittyImageSignature(
            kind: 2,
            width: image.width,
            height: image.height,
            byteCount: image.rgba.count,
            headHash: UInt32(truncatingIfNeeded: image.contentGeneration))
        let existingTexture: MTLTexture?
        if let cached = kittyTextureCache[imageId] {
            if cached.signature == signature {
                return cached.texture
            }
            existingTexture = cached.texture
        } else {
            existingTexture = nil
        }
        guard let texture = textureFromRGBA(
            bytes: image.rgba,
            width: image.width,
            height: image.height,
            reusing: existingTexture
        ) else {
            kittyTextureCache.removeValue(forKey: imageId)
#if DEBUG
            if kittyTextureFailures.insert(imageId).inserted {
                print("Metal: failed to create Kitty texture id=\(imageId) size=\(image.width)x\(image.height) bytes=\(image.rgba.count)")
            }
#endif
            return nil
        }
        kittyTextureCache[imageId] = (signature, texture)
#if DEBUG
        kittyTextureFailures.remove(imageId)
#endif
        return texture
    }

    private func hashBytes(_ data: Data, limit: Int) -> UInt32 {
        let count = min(limit, data.count)
        if count == 0 {
            return 0
        }
        var hash: UInt32 = 2166136261
        for byte in data.prefix(count) {
            hash ^= UInt32(byte)
            hash &*= 16777619
        }
        return hash
    }

    static let kittyUploadStripRows = 64

    /// Uploads premultiplied Kitty RGBA pixels into `reusing` when its
    /// dimensions and pixel format match, or into a newly allocated texture.
    ///
    /// An axis longer than `maximumTextureDimension` is scaled down to it. The
    /// axes are independent: texture coordinates are normalized to the original
    /// image, so the placement keeps its aspect ratio.
    ///
    /// Writing into a texture an earlier frame drew from is safe only because
    /// `render` holds the single frame permit (`frameSemaphore`, value 1) while
    /// it builds: every frame before this one has completed on the GPU.
    private func textureFromRGBA(
        bytes: [UInt8],
        width: Int,
        height: Int,
        reusing existing: MTLTexture? = nil
    ) -> MTLTexture? {
        guard width > 0, height > 0 else {
            return nil
        }
        let rowBytes = width * 4
        guard bytes.count >= rowBytes * height else {
            return nil
        }
        let textureWidth = min(width, maximumTextureDimension)
        let textureHeight = min(height, maximumTextureDimension)
        var scaledPixels: [UInt8]?
        if textureWidth != width || textureHeight != height {
            guard let scaled = Self.scaledPremultipliedKittyPixels(
                bytes: bytes,
                width: width,
                height: height,
                scaledWidth: textureWidth,
                scaledHeight: textureHeight) else {
                return nil
            }
            scaledPixels = scaled
        }
        let texture: MTLTexture
        if let existing,
           existing.width == textureWidth,
           existing.height == textureHeight,
           existing.pixelFormat == .rgba8Unorm {
            texture = existing
        } else {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm,
                                                                      width: textureWidth,
                                                                      height: textureHeight,
                                                                      mipmapped: false)
            descriptor.usage = [.shaderRead]
            descriptor.storageMode = .shared
            guard let created = device.makeTexture(descriptor: descriptor) else {
                return nil
            }
            texture = created
        }
        if let scaledPixels {
            texture.replace(
                region: MTLRegionMake2D(0, 0, textureWidth, textureHeight),
                mipmapLevel: 0,
                withBytes: scaledPixels,
                bytesPerRow: textureWidth * 4)
            return texture
        }
        // Kitty RGBA rows start at the top of the image. Upload them top-first
        // in L2-friendly strips and flip V in the quad texture coordinates
        // instead of reversing rows on the CPU.
        Self.forEachPremultipliedKittyStrip(
            bytes: bytes,
            width: width,
            height: height
        ) { row, count, baseAddress, bytesPerRow in
            let region = MTLRegionMake2D(0, row, width, count)
            texture.replace(
                region: region,
                mipmapLevel: 0,
                withBytes: baseAddress,
                bytesPerRow: bytesPerRow)
        }
        return texture
    }

    /// Premultiplies straight-alpha RGBA pixels, then resamples them. The order
    /// matters: scaling straight alpha bleeds the color of transparent pixels.
    static func scaledPremultipliedKittyPixels(
        bytes: [UInt8],
        width: Int,
        height: Int,
        scaledWidth: Int,
        scaledHeight: Int
    ) -> [UInt8]? {
        guard scaledWidth > 0, scaledHeight > 0 else {
            return nil
        }
        let scaledRowBytes = scaledWidth * 4
        var scaled = [UInt8](repeating: 0, count: scaledRowBytes * scaledHeight)
        var succeeded = false
        // One strip that holds every row: the scaler needs the whole image.
        forEachPremultipliedKittyStrip(
            bytes: bytes,
            width: width,
            height: height,
            stripRows: height
        ) { _, rowCount, baseAddress, bytesPerRow in
            scaled.withUnsafeMutableBytes { raw in
                var source = vImage_Buffer(
                    data: UnsafeMutableRawPointer(mutating: baseAddress),
                    height: vImagePixelCount(rowCount),
                    width: vImagePixelCount(width),
                    rowBytes: bytesPerRow)
                var destination = vImage_Buffer(
                    data: raw.baseAddress,
                    height: vImagePixelCount(scaledHeight),
                    width: vImagePixelCount(scaledWidth),
                    rowBytes: scaledRowBytes)
                // The channel order does not matter to the ARGB scaler.
                guard vImageScale_ARGB8888(
                    &source, &destination, nil, vImage_Flags(kvImageNoFlags)) == kvImageNoError else {
                    return
                }
                // The resampling filter overshoots at sharp edges, which can
                // leave a color above its alpha. The blend would add the excess
                // light to the background.
                var clipped = destination
                succeeded = vImageClipToAlpha_RGBA8888(
                    &destination, &clipped, vImage_Flags(kvImageNoFlags)) == kvImageNoError
            }
        }
        return succeeded ? scaled : nil
    }

    static func forEachPremultipliedKittyStrip(
        bytes: [UInt8],
        width: Int,
        height: Int,
        stripRows: Int = kittyUploadStripRows,
        _ body: (_ row: Int, _ rowCount: Int, _ baseAddress: UnsafeRawPointer, _ bytesPerRow: Int) -> Void
    ) {
        guard width > 0, height > 0, stripRows > 0 else {
            return
        }
        let rowBytes = width * 4
        guard bytes.count >= rowBytes * height else {
            return
        }
        let rowsPerStrip = min(height, stripRows)
        var strip = [UInt8](repeating: 0, count: rowsPerStrip * rowBytes)
        let flags = vImage_Flags(kvImageDoNotTile)
        bytes.withUnsafeBytes { srcRaw in
            guard let srcBase = srcRaw.baseAddress else {
                return
            }
            strip.withUnsafeMutableBytes { dstRaw in
                guard let dstBase = dstRaw.baseAddress else {
                    return
                }
                var row = 0
                while row < height {
                    let count = min(rowsPerStrip, height - row)
                    var srcBuf = vImage_Buffer(
                        data: UnsafeMutableRawPointer(mutating: srcBase + row * rowBytes),
                        height: vImagePixelCount(count),
                        width: vImagePixelCount(width),
                        rowBytes: rowBytes)
                    var dstBuf = vImage_Buffer(
                        data: dstBase,
                        height: vImagePixelCount(count),
                        width: vImagePixelCount(width),
                        rowBytes: rowBytes)
                    let error = vImagePremultiplyData_RGBA8888(&srcBuf, &dstBuf, flags)
                    precondition(error == kvImageNoError, "vImagePremultiplyData_RGBA8888 failed: \(error)")
                    body(row, count, UnsafeRawPointer(dstBase), rowBytes)
                    row += count
                }
            }
        }
    }

    static func premultiplyStraightAlphaIfNeeded(_ cgImage: CGImage) -> CGImage {
        switch cgImage.alphaInfo {
        case .last, .first:
            break
        default:
            return cgImage
        }
        return redrawPremultiplied(cgImage, width: cgImage.width, height: cgImage.height) ?? cgImage
    }

    /// Returns `cgImage` with each axis limited to `maximumDimension` pixels, or
    /// nil when an oversized image cannot be redrawn.
    static func scaleToFit(_ cgImage: CGImage, maximumDimension: Int) -> CGImage? {
        guard max(cgImage.width, cgImage.height) > maximumDimension else {
            return cgImage
        }
        return redrawPremultiplied(
            cgImage,
            width: min(cgImage.width, maximumDimension),
            height: min(cgImage.height, maximumDimension))
    }

    private static func redrawPremultiplied(_ cgImage: CGImage, width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0 else {
            return nil
        }
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let context: CGContext? = cgImage.colorSpace.flatMap { space in
            CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: space,
                bitmapInfo: bitmapInfo)
        } ?? CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: bitmapInfo)
        guard let context else {
            return nil
        }
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        context.clear(rect)
        context.draw(cgImage, in: rect)
        return context.makeImage()
    }

    private func textureOptions() -> [MTKTextureLoader.Option: Any] {
        // ImageStripes produces upright CGImages on all Apple platforms (macOS,
        // iOS, and visionOS), matching Core Graphics's Y-up terminal context.
        return [
            .SRGB: false,
            .origin: MTKTextureLoader.Origin.bottomLeft
        ]
    }

    private func imageDraw(texture: MTLTexture,
                           rect: CGRect,
                           uvRect: CGRect,
                           textureOriginTopLeft: Bool = false,
                           renderMode: BufferLine.RenderLineMode,
                           clipRect: ClipRect?,
                           pivotY: CGFloat,
                           scale: CGFloat) -> ImageDraw? {
        let x0 = rect.minX * scale
        let y0 = rect.minY * scale
        let x1 = rect.maxX * scale
        let y1 = rect.maxY * scale
        let (tx0, ty0, tx1, ty1) = transformImageRect(x0: x0, y0: y0, x1: x1, y1: y1, renderMode: renderMode, pivotY: pivotY)
        let u0 = Float(uvRect.minX)
        let u1 = Float(uvRect.maxX)
        let v0 = Float(textureOriginTopLeft ? uvRect.maxY : uvRect.minY)
        let v1 = Float(textureOriginTopLeft ? uvRect.minY : uvRect.maxY)
        guard let clipped = self.clipRect(tx0, ty0, tx1, ty1, u0, v0, u1, v1, clipRect) else {
            return nil
        }
        let vertices = glyphQuadVertices(x0: clipped.x0, y0: clipped.y0, x1: clipped.x1, y1: clipped.y1,
                                         u0: clipped.u0, v0: clipped.v0, u1: clipped.u1, v1: clipped.v1,
                                         color: SIMD4<Float>(1, 1, 1, 1))
        return ImageDraw(texture: texture, vertices: vertices)
    }

    private func clipRect(_ x0: Float,
                          _ y0: Float,
                          _ x1: Float,
                          _ y1: Float,
                          _ clip: ClipRect?) -> (Float, Float, Float, Float)? {
        guard let clip = clip else {
            return (x0, y0, x1, y1)
        }
        let minX = max(x0, clip.minX)
        let minY = max(y0, clip.minY)
        let maxX = min(x1, clip.maxX)
        let maxY = min(y1, clip.maxY)
        if minX >= maxX || minY >= maxY {
            return nil
        }
        return (minX, minY, maxX, maxY)
    }

    private func clipRect(_ x0: Float,
                          _ y0: Float,
                          _ x1: Float,
                          _ y1: Float,
                          _ u0: Float,
                          _ v0: Float,
                          _ u1: Float,
                          _ v1: Float,
                          _ clip: ClipRect?) -> (x0: Float, y0: Float, x1: Float, y1: Float,
                                                 u0: Float, v0: Float, u1: Float, v1: Float)? {
        guard let clip = clip else {
            return (x0: x0, y0: y0, x1: x1, y1: y1, u0: u0, v0: v0, u1: u1, v1: v1)
        }
        let width = x1 - x0
        let height = y1 - y0
        if width <= 0 || height <= 0 {
            return nil
        }
        let minX = max(x0, clip.minX)
        let minY = max(y0, clip.minY)
        let maxX = min(x1, clip.maxX)
        let maxY = min(y1, clip.maxY)
        if minX >= maxX || minY >= maxY {
            return nil
        }
        let du = u1 - u0
        let dv = v1 - v0
        let newU0 = u0 + (minX - x0) / width * du
        let newU1 = u0 + (maxX - x0) / width * du
        let newV0 = v0 + (minY - y0) / height * dv
        let newV1 = v0 + (maxY - y0) / height * dv
        return (x0: minX, y0: minY, x1: maxX, y1: maxY,
                u0: newU0, v0: newV0, u1: newU1, v1: newV1)
    }

    private func transformImageRect(x0: CGFloat,
                                    y0: CGFloat,
                                    x1: CGFloat,
                                    y1: CGFloat,
                                    renderMode: BufferLine.RenderLineMode,
                                    pivotY: CGFloat) -> (Float, Float, Float, Float) {
        func transformPoint(_ point: CGPoint) -> CGPoint {
            switch renderMode {
            case .single:
                return point
            case .doubleWidth:
                return CGPoint(x: point.x * 2, y: point.y)
            case .doubledDown, .doubledTop:
                return CGPoint(x: point.x * 2, y: pivotY + (point.y - pivotY) * 2)
            }
        }
        let p0 = transformPoint(CGPoint(x: x0, y: y0))
        let p1 = transformPoint(CGPoint(x: x1, y: y1))
        let minX = min(p0.x, p1.x)
        let minY = min(p0.y, p1.y)
        let maxX = max(p0.x, p1.x)
        let maxY = max(p0.y, p1.y)
        return (Float(minX), Float(minY), Float(maxX), Float(maxY))
    }

    /// `imageWidth` and `imageHeight` are the dimensions `source` is measured
    /// in, which exceed the texture's when the image was scaled down to fit.
    static func kittyVirtualImageGeometry(
        source: KittyGraphicsPixelRect,
        imageWidth: Int,
        imageHeight: Int,
        placementRect: CGRect,
        cellRect: CGRect,
        scale: CGFloat
    ) -> (imageRect: CGRect, visibleRect: CGRect, uvRect: CGRect)? {
        guard source.width > 0, source.height > 0,
              imageWidth > 0, imageHeight > 0, scale > 0 else { return nil }
        let imageSize = CGSize(
            width: CGFloat(source.width) / scale,
            height: CGFloat(source.height) / scale)
        let imageRect = kittyAspectFitRect(imageSize: imageSize, in: placementRect)
        let visible = imageRect.intersection(cellRect)
        guard !visible.isEmpty, imageRect.width > 0, imageRect.height > 0 else { return nil }

        let localU0 = (visible.minX - imageRect.minX) / imageRect.width
        let localV0 = (visible.minY - imageRect.minY) / imageRect.height
        let localU1 = (visible.maxX - imageRect.minX) / imageRect.width
        let localV1 = (visible.maxY - imageRect.minY) / imageRect.height
        let sourceWidth = CGFloat(source.width)
        let sourceHeight = CGFloat(source.height)
        let imageWidth = CGFloat(imageWidth)
        let imageHeight = CGFloat(imageHeight)
        let u0 = (CGFloat(source.x) + localU0 * sourceWidth) / imageWidth
        let u1 = (CGFloat(source.x) + localU1 * sourceWidth) / imageWidth
        // Kitty textures store row 0 at the top (v = 0). `localV0` / `localV1`
        // measure bottom-to-top in Y-up placement space, so `localV1` (cell top)
        // maps to the smaller V coordinate and `localV0` (cell bottom) to the
        // larger V coordinate.
        let vTop = (CGFloat(source.y) + (1 - localV1) * sourceHeight) / imageHeight
        let vBottom = (CGFloat(source.y) + (1 - localV0) * sourceHeight) / imageHeight
        return (
            imageRect,
            visible,
            CGRect(x: u0, y: vTop, width: u1 - u0, height: vBottom - vTop))
    }

    private static func kittyAspectFitRect(imageSize: CGSize, in rect: CGRect) -> CGRect {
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

    private func appendUnderlineSegments(x0: CGFloat,
                                         x1: CGFloat,
                                         yCenter: CGFloat,
                                         thickness: CGFloat,
                                         color: SIMD4<Float>,
                                         style: UnderlineStyle,
                                         patternScale: CGFloat,
                                         renderMode: BufferLine.RenderLineMode,
                                         clipRect: ClipRect?,
                                         pivotY: CGFloat,
                                         output: inout [ColorCell]) {
        let half = thickness / 2
        let baseY = yCenter
        let dashLength = max(thickness * 2, patternScale * 2)
        let dotLength = max(thickness, patternScale)

        func emitSegment(start: CGFloat, end: CGFloat, centerY: CGFloat) {
            emitRect(start: start, end: end, y0: centerY - half, y1: centerY + half)
        }

        func emitRect(start: CGFloat, end: CGFloat, y0: CGFloat, y1: CGFloat) {
            let rects = transformUnderlineRect(x0: start, x1: end, y0: y0, y1: y1, renderMode: renderMode, pivotY: pivotY)
            if let clipped = self.clipRect(rects.0, rects.1, rects.2, rects.3, clipRect) {
                output.append(makeColorCell(x0: clipped.0,
                                            y0: clipped.1,
                                            x1: clipped.2,
                                            y1: clipped.3,
                                            color: color))
            }
        }

        switch style {
        case .curly:
            let span = x1 - x0
            guard span > 0 else { break }
            let amplitude = max(thickness, patternScale)
            let wavelength = max(thickness * 4, patternScale * 4)
            // Each piece reaches from the previous sample's height to its own, so the
            // pieces join rather than sit apart at different heights. Spans are one
            // cell wide: the phase is taken from the line, not the span, so the wave
            // runs on across cells whatever the cell width. Splitting the span evenly
            // into pieces at least `step` wide (and at least a pixel tall) avoids a
            // sub-pixel tail piece that could fall between pixel centres and break
            // the wave at cell boundaries on fractional scales.
            let step = max(amplitude / 2, 1)
            let pad = max(half, 0.5)
            let pieces = max(1, Int(floor(span / step)))
            let pieceWidth = span / CGFloat(pieces)
            func height(_ x: CGFloat) -> CGFloat {
                baseY + amplitude * CGFloat(sin(Double(x / wavelength * (CGFloat.pi * 2))))
            }
            var start = x0
            var previous = height(x0)
            for index in 1...pieces {
                let end = index == pieces ? x1 : x0 + pieceWidth * CGFloat(index)
                let next = height(end)
                emitRect(start: start, end: end, y0: min(previous, next) - pad, y1: max(previous, next) + pad)
                start = end
                previous = next
            }
        case .dotted, .dashed:
            let segmentLength = style == .dotted ? dotLength : dashLength
            let gapLength = style == .dotted ? (dotLength * 2) : dashLength
            var start = x0
            while start < x1 {
                let end = min(start + segmentLength, x1)
                emitSegment(start: start, end: end, centerY: baseY)
                start += segmentLength + gapLength
            }
        case .none:
            break
        case .double, .single:
            emitSegment(start: x0, end: x1, centerY: baseY)
        }
    }

    private func resolveUnderlineStyle(_ attributes: [NSAttributedString.Key: Any]) -> UnderlineStyle {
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

    private func transformUnderlineRect(x0: CGFloat,
                                        x1: CGFloat,
                                        y0: CGFloat,
                                        y1: CGFloat,
                                        renderMode: BufferLine.RenderLineMode,
                                        pivotY: CGFloat) -> (Float, Float, Float, Float) {
        func transformPoint(_ point: CGPoint) -> CGPoint {
            switch renderMode {
            case .single:
                return point
            case .doubleWidth:
                return CGPoint(x: point.x * 2, y: point.y)
            case .doubledDown, .doubledTop:
                return CGPoint(x: point.x * 2, y: pivotY + (point.y - pivotY) * 2)
            }
        }
        let p0 = transformPoint(CGPoint(x: x0, y: y0))
        let p1 = transformPoint(CGPoint(x: x1, y: y1))
        let minX = min(p0.x, p1.x)
        let minY = min(p0.y, p1.y)
        let maxX = max(p0.x, p1.x)
        let maxY = max(p0.y, p1.y)
        return (Float(minX), Float(minY), Float(maxX), Float(maxY))
    }

    private static func makeTextPipeline(device: MTLDevice,
                                         library: MTLLibrary,
                                         pixelFormat: MTLPixelFormat,
                                         vertexName: String,
                                         fragmentName: String) -> MTLRenderPipelineState? {
        guard let vertex = library.makeFunction(name: vertexName),
              let fragment = library.makeFunction(name: fragmentName) else {
            return nil
        }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        let attachment = descriptor.colorAttachments[0]!
        attachment.pixelFormat = pixelFormat
        attachment.isBlendingEnabled = true
        attachment.rgbBlendOperation = .add
        attachment.alphaBlendOperation = .add
        attachment.sourceRGBBlendFactor = .one
        attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
        attachment.sourceAlphaBlendFactor = .one
        attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        return try? device.makeRenderPipelineState(descriptor: descriptor)
    }

    private static func makeColorPipeline(device: MTLDevice,
                                          library: MTLLibrary,
                                          pixelFormat: MTLPixelFormat,
                                          vertexName: String,
                                          fragmentName: String,
                                          blending: Bool = true) -> MTLRenderPipelineState? {
        guard let vertex = library.makeFunction(name: vertexName),
              let fragment = library.makeFunction(name: fragmentName) else {
            return nil
        }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        let attachment = descriptor.colorAttachments[0]!
        attachment.pixelFormat = pixelFormat
        // Without blending the fragment color is written as is, so callers
        // pass premultiplied colors.
        attachment.isBlendingEnabled = blending
        attachment.rgbBlendOperation = .add
        attachment.alphaBlendOperation = .add
        attachment.sourceRGBBlendFactor = .sourceAlpha
        attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
        attachment.sourceAlphaBlendFactor = .one
        attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        return try? device.makeRenderPipelineState(descriptor: descriptor)
    }

    private func isBlinkStyle(_ style: CursorStyle) -> Bool {
        switch style {
        case .blinkBlock, .blinkUnderline, .blinkBar:
            return true
        case .steadyBlock, .steadyUnderline, .steadyBar:
            return false
        }
    }

    /// Starts or stops the cursor blink.
    ///
    /// Called from `render()`, which runs on the render loop under WO-F4. A
    /// `Timer` scheduled there would attach to a run loop that never runs, so
    /// the cursor would simply stop blinking. A main-actor controller owns the
    /// timer, while checked redraw state carries the current value between the
    /// timer and render threads. A steady frame schedules no main-actor work.
    private func updateCursorBlinkTimer(shouldBlink: Bool) {
        let changed = redrawState.setCursorBlinkWanted(shouldBlink)
        guard changed else { return }

        let controller = cursorBlinkController
        Task { @MainActor in
            controller.apply(shouldBlink: shouldBlink)
        }
    }

    @MainActor
    func resetCursorBlinkAfterInput() {
        cursorBlinkController.resetAfterInput()
    }

    private func pruneKittyTextureCache(kitty: SnapshotKitty) {
        let liveIds = kitty.renderSnapshot.imagesById
        if kittyTextureCache.isEmpty {
            return
        }
        let staleIds = kittyTextureCache.keys.filter { liveIds[$0] == nil }
        if staleIds.isEmpty {
            return
        }
        for imageId in staleIds {
            kittyTextureCache.removeValue(forKey: imageId)
#if DEBUG
            kittyTextureFailures.remove(imageId)
#endif
        }
    }

    /// Whether a shader library can be built here at all.
    ///
    /// Exposed for tests. The result is cached because the library build is the
    /// only reliable way to answer this.
    static let shaderLibraryIsAvailable: Bool = {
        guard let device = MTLCreateSystemDefaultDevice() else { return false }
        return (try? makeLibrary(device: device)) != nil
    }()

    private static func makeLibrary(device: MTLDevice) throws -> MTLLibrary {
        if let library = device.makeDefaultLibrary(),
           libraryHasRequiredFunctions(library) {
            return library
        }
        do {
            let library = try device.makeLibrary(source: swiftTermMetalShaderSource, options: nil)
            if libraryHasRequiredFunctions(library) {
                return library
            }
            throw MetalError.shaderFunctionMissing(requiredShaderFunctions().joined(separator: ", "))
        } catch let error as MetalError {
            throw error
        } catch {
            throw MetalError.shaderCompilationFailed(String(describing: error))
        }
    }

    private static func libraryHasRequiredFunctions(_ library: MTLLibrary) -> Bool {
        for name in requiredShaderFunctions() {
            if library.makeFunction(name: name) == nil {
                return false
            }
        }
        return true
    }

    private static func requiredShaderFunctions() -> [String] {
        return [
            "terminal_text_vertex",
            "terminal_cell_text_vertex",
            "terminal_text_fragment",
            "terminal_text_fragment_gray",
            "terminal_color_vertex",
            "terminal_cell_color_vertex",
            "terminal_color_fragment"
        ]
    }

}
#endif

#endif // !SWIFTTERM_EMBEDDED
