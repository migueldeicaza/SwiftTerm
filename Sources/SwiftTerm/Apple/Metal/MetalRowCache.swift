#if os(macOS) || os(iOS) || os(visionOS)
import Foundation
import Metal
#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct RowDrawData {
    var backgroundCells: [ColorCell]
    var powerlineJoinCells: [ColorCell]
    var glyphCellsGray: [TextCell]
    var glyphCellsColor: [TextCell]
    var decorationCells: [ColorCell]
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
    var underImageBuffers: [ImageDrawBuffer]
    var placeholderImageBuffers: [ImageDrawBuffer]
    var overImageBuffers: [ImageDrawBuffer]
    var otherImageBuffers: [ImageDrawBuffer]
}

/// Exact inputs for eligible same-position text geometry. The normal font also supplies
/// row baseline and decoration metrics outside the shaped runs.
struct MetalTextRow: Equatable {
    let segments: [ViewLineSegment]
    let font: TTFont
    let smoothing: Bool

    init?(_ info: ViewLineInfo, line: BufferLine, view: TerminalView) {
        guard line.renderMode == .single, info.images == nil, info.kittyPlaceholders.isEmpty,
              info.blockElements.isEmpty, info.boxDrawings.isEmpty, info.powerlineGlyphs.isEmpty,
              info.segments.reduce(0, { $0 + $1.attributedString.length }) <= 512 else { return nil }
        segments = info.segments
        font = view.fontSet.normal
#if os(macOS)
        smoothing = view.fontSmoothing
#else
        smoothing = false
#endif
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.font === rhs.font, lhs.smoothing == rhs.smoothing else { return false }
        return lhs.segments.elementsEqual(rhs.segments) { a, b in
            a.column == b.column && a.columnWidth == b.columnWidth &&
            a.characterCount == b.characterCount && a.utf16IsCellIdentity == b.utf16IsCellIdentity &&
            a.utf16ToCellOrdinal == b.utf16ToCellOrdinal &&
            a.attributedString.string.utf16.elementsEqual(b.attributedString.string.utf16) &&
            a.attributedString.isEqual(to: b.attributedString)
        }
    }
}

struct RowCacheEntry {
    var lineRef: BufferLine
    var generation: UInt64
    var bidiParagraphRevision: Int
    var data: RowDrawData?
    var buffers: RowDrawBuffers?
    var textRow: MetalTextRow? = nil

    mutating func reuseText(_ updated: MetalTextRow?, for line: BufferLine,
                            generation: UInt64, bidiRevision: Int) -> Bool {
        guard lineRef === line, let updated, data != nil, textRow == updated else { return false }
        // A feed during text construction must invalidate this entry on the next frame.
        self.generation = generation
        bidiParagraphRevision = bidiRevision
        return true
    }
}

/// A dynamic terminal or selection color can compare equal to itself across appearances
/// even though the resolved pixels for the same attributed text changed.
struct MetalFrameColors: Equatable {
    let foreground: CGColor
    let background: CGColor
    let selectionForeground: CGColor
    let selectionBackground: CGColor

    init(_ view: TerminalView) {
        foreground = view.effectiveNativeForegroundColor.cgColor
        background = view.effectiveNativeBackgroundColor.cgColor
        selectionForeground = view.selectedTextForegroundColor.cgColor
        selectionBackground = view.selectedTextBackgroundColor.cgColor
    }

    /// Faint and inverse attributes may have concrete colors derived from dynamic defaults.
    /// Drop them without requesting another display while a frame is already in progress.
    func invalidateAttributes(in view: TerminalView, replacing previous: Self?) {
        guard foreground != previous?.foreground || background != previous?.background else { return }
        view.attributes.removeAll(keepingCapacity: true)
        view.urlAttributes.removeAll(keepingCapacity: true)
    }
}

struct CacheSignature: Equatable {
    let scale: Double
    let cellWidth: Double
    let cellHeight: Double
    let viewWidth: Double
    let viewHeight: Double
    let yDisp: Int
    let rows: Int
    let cols: Int
    let fontName: String
    let fontSize: Double
    let isAltBuffer: Bool
    let kittyStamp: KittyCacheStamp
    let bidiHostPolicy: BidiHostPolicy
    let colors: MetalFrameColors
}
#endif
