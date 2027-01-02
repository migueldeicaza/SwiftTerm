//
//  KittyPlaceholder.swift
//  SwiftTerm
//

#if !SWIFTTERM_EMBEDDED
import Foundation
#endif
#if canImport(CoreGraphics)
import CoreGraphics
#endif

struct KittyPlaceholderCell {
    let row: Int
    let col: Int
    let imageId: UInt32
    let placementId: UInt32
    let placeholderRow: Int
    let placeholderCol: Int
    let msb: Int

    /// Returns true if a virtual placement with `placementId`, `columns`, and
    /// `rows` covers this placeholder cell.
    ///
    /// Core callers must pass `KittyPlacementRecord.clientPlacementId`, not the
    /// internal `placementId`: an anonymous placement has `clientPlacementId == 0`
    /// and must not match an underline color specifying an explicit placement ID.
    func matchesVirtualPlacement(placementId: UInt32, columns: Int, rows: Int) -> Bool {
        (self.placementId == 0 || self.placementId == placementId)
            && columns > placeholderCol
            && rows > placeholderRow
            && columns > 0
            && rows > 0
    }
}

#if !SWIFTTERM_EMBEDDED
struct KittyVirtualPlacementDescriptor {
    let placementId: UInt32
    let columns: Int
    let rows: Int
    let source: KittyGraphicsPixelRect
    let pixelOffsetX: Int
    let pixelOffsetY: Int
}

struct KittyPlaceholderCellClip {
    let source: TerminalKittyPlaceholderRect
    let destination: TerminalKittyPlaceholderRect
}

extension KittyPlaceholderCell {
    /// Returns the first matching virtual placement in `placements`, which must
    /// be ordered by `(zIndex, insertionOrder)` as returned by
    /// `Terminal.kittyGraphicsRenderSnapshot()`.
    func matchingVirtualPlacement(
        in placements: [KittyGraphicsRenderPlacement]
    ) -> KittyGraphicsRenderPlacement? {
        placements.first { record in
            record.isVirtual
                && record.imageId == imageId
                && matchesVirtualPlacement(
                    placementId: record.placementId,
                    columns: record.geometry.columns,
                    rows: record.geometry.rows)
        }
    }

    /// Selects the first virtual placement in render order matching this
    /// placeholder cell's placement ID and grid bounds. Does not fall through
    /// to later placements if the winning placement clips to an empty margin.
    func firstMatchingVirtualPlacement<C: Collection>(
        in sortedPlacements: C,
        descriptor: (C.Element) -> KittyVirtualPlacementDescriptor
    ) -> C.Element? {
        sortedPlacements.first { element in
            let candidate = descriptor(element)
            return matchesVirtualPlacement(
                placementId: candidate.placementId,
                columns: candidate.columns,
                rows: candidate.rows)
        }
    }

    /// Computes the aspect-fit source and destination pixel rectangles for this
    /// placeholder cell in top-row-first coordinates, or `nil` when the cell
    /// lies entirely inside the placement's empty aspect-fit margin.
    func clippedRects(
        viewportRow: Int,
        placement: KittyVirtualPlacementDescriptor,
        cellSize: (width: Int, height: Int)
    ) -> KittyPlaceholderCellClip? {
        guard placement.columns > 0, placement.rows > 0,
              placement.source.width > 0, placement.source.height > 0,
              cellSize.width > 0, cellSize.height > 0 else {
            return nil
        }
        let cw = Double(cellSize.width)
        let ch = Double(cellSize.height)
        let width = Double(placement.columns) * cw
        let height = Double(placement.rows) * ch
        let scale = min(
            width / Double(placement.source.width),
            height / Double(placement.source.height))
        guard scale > 0, scale.isFinite else { return nil }
        let fitWidth = Double(placement.source.width) * scale
        let fitHeight = Double(placement.source.height) * scale
        let x = Double(col - placeholderCol) * cw
            + Double(placement.pixelOffsetX) + (width - fitWidth) / 2
        let y = Double(viewportRow - placeholderRow) * ch
            + Double(placement.pixelOffsetY) + (height - fitHeight) / 2
        let left = max(Double(col) * cw, x)
        let top = max(Double(viewportRow) * ch, y)
        let right = min(Double(col + 1) * cw, x + fitWidth)
        let bottom = min(Double(viewportRow + 1) * ch, y + fitHeight)
        guard right > left, bottom > top else { return nil }
        return KittyPlaceholderCellClip(
            source: TerminalKittyPlaceholderRect(
                x: Double(placement.source.x) + (left - x) / scale,
                y: Double(placement.source.y) + (top - y) / scale,
                width: (right - left) / scale,
                height: (bottom - top) / scale),
            destination: TerminalKittyPlaceholderRect(
                x: left, y: top, width: right - left, height: bottom - top))
    }
}

extension Terminal {
    /// Visits decoded Kitty Unicode placeholder cells in a single `line` up to
    /// `colLimit` (or the full stored line when `colLimit` is `nil`), skipping
    /// blank leading and trailing spans via `BufferLine.usedColumnRange`.
    /// Return `false` from `body` to stop early.
    func forEachKittyPlaceholder(
        in line: BufferLine,
        row: Int,
        colLimit: Int? = nil,
        _ body: (_ placeholder: KittyPlaceholderCell) -> Bool
    ) {
        let colRange = line.usedColumnRange
        let maxCol = colLimit.map { min($0, colRange.upperBound) } ?? colRange.upperBound
        guard colRange.lowerBound < maxCol else { return }
        var previous: KittyPlaceholderCell?
        var previousAttribute: Attribute?
        for col in colRange.lowerBound..<maxCol {
            let cell = line.packedView(at: col)
            guard cell.code == Int32(KittyPlaceholder.baseScalar) else {
                previous = nil
                previousAttribute = nil
                continue
            }
            let attribute = cell.attribute
            let placeholder = KittyPlaceholderDecoder.decode(
                cell: cell,
                attribute: attribute,
                row: row,
                col: col,
                previous: previous,
                previousAttribute: previousAttribute)
            previous = placeholder
            previousAttribute = placeholder == nil ? nil : attribute
            if let placeholder, !body(placeholder) {
                return
            }
        }
    }

    /// Visits decoded Kitty Unicode placeholder cells in `buffer` across
    /// `rowRange`, skipping blank leading and trailing spans via
    /// `BufferLine.usedColumnRange`. Return `false` from `body` to stop early.
    func forEachKittyPlaceholder(
        in buffer: Buffer,
        rows rowRange: Range<Int>,
        colLimit: Int? = nil,
        _ body: (_ absoluteRow: Int, _ placeholder: KittyPlaceholderCell) -> Bool
    ) {
        let startRow = max(0, rowRange.lowerBound)
        let endRow = min(buffer.lines.count, rowRange.upperBound)
        let limit = colLimit ?? buffer.cols
        guard startRow < endRow, limit > 0 else { return }
        for lineIndex in startRow..<endRow {
            var keepGoing = true
            forEachKittyPlaceholder(
                in: buffer.lines[lineIndex],
                row: lineIndex,
                colLimit: limit
            ) { placeholder in
                keepGoing = body(lineIndex, placeholder)
                return keepGoing
            }
            if !keepGoing { return }
        }
    }

    /// Visits decoded Kitty Unicode placeholder cells in the active viewport
    /// (`displayBuffer.yDisp ..< displayBuffer.yDisp + rows`, `0 ..< cols`),
    /// skipping blank leading and trailing spans via `BufferLine.usedColumnRange`.
    /// Return `false` from `body` to stop scanning early.
    func forEachVisibleKittyPlaceholder(
        _ body: (_ viewportRow: Int, _ placeholder: KittyPlaceholderCell) -> Bool
    ) {
        let display = displayBuffer
        guard rows > 0, cols > 0 else { return }
        let viewportTop = max(0, display.yDisp)
        let viewportEndAdd = display.yDisp.addingReportingOverflow(rows)
        let viewportBottomExclusive = min(
            viewportEndAdd.overflow ? Int.max : viewportEndAdd.partialValue,
            display.lines.count)
        guard viewportTop < viewportBottomExclusive else { return }
        forEachKittyPlaceholder(
            in: display,
            rows: viewportTop..<viewportBottomExclusive,
            colLimit: cols
        ) { lineIndex, placeholder in
            body(lineIndex - display.yDisp, placeholder)
        }
    }
}
#endif

enum KittyPlaceholderDecoder {
    static func decode(character: Character,
                       attribute: Attribute,
                       row: Int,
                       col: Int,
                       previous: KittyPlaceholderCell?,
                       previousAttribute: Attribute?) -> KittyPlaceholderCell? {
        decode(scalars: character.unicodeScalars.lazy.map { $0.value }, attribute: attribute,
               row: row, col: col, previous: previous, previousAttribute: previousAttribute)
    }

    static func decode(cell: PackedCellView,
                       attribute: Attribute,
                       row: Int,
                       col: Int,
                       previous: KittyPlaceholderCell?,
                       previousAttribute: Attribute?) -> KittyPlaceholderCell? {
        if cell.isSimpleRune {
            return decode(scalars: CollectionOfOne(UInt32(cell.code)), attribute: attribute,
                          row: row, col: col, previous: previous, previousAttribute: previousAttribute)
        }
        return decode(scalars: cell.getScalarValues(), attribute: attribute,
                      row: row, col: col, previous: previous, previousAttribute: previousAttribute)
    }

    static func decode<Scalars: Sequence>(scalars: Scalars,
                       attribute: Attribute,
                       row: Int,
                       col: Int,
                       previous: KittyPlaceholderCell?,
                       previousAttribute: Attribute?) -> KittyPlaceholderCell? where Scalars.Element == UInt32 {
        var scalars = scalars.makeIterator()
        guard scalars.next() == KittyPlaceholder.baseScalar else { return nil }
        var count = 0
        var explicitRow: Int?
        var explicitCol: Int?
        var explicitMsb: Int?
        while count < 3, let scalar = scalars.next() {
            guard let index = KittyPlaceholder.diacriticIndex[scalar] else { continue }
            switch count {
            case 0: explicitRow = index
            case 1: explicitCol = index
            default: explicitMsb = index
            }
            count += 1
        }

        let sameFg = previousAttribute?.fg == attribute.fg
        let sameUnderline = previousAttribute?.underlineColor == attribute.underlineColor
        let isAdjacent = previous?.row == row && previous?.col == col - 1

        var placeholderRow: Int?
        var placeholderCol: Int?
        var msb = explicitMsb ?? 0

        switch count {
        case 0:
            if let prev = previous, sameFg, sameUnderline, isAdjacent {
                placeholderRow = prev.placeholderRow
                placeholderCol = prev.placeholderCol + 1
                msb = prev.msb
            } else {
                placeholderRow = 0
                placeholderCol = 0
            }
        case 1:
            placeholderRow = explicitRow
            if let prev = previous, sameFg, sameUnderline, isAdjacent, prev.placeholderRow == placeholderRow {
                placeholderCol = prev.placeholderCol + 1
                msb = prev.msb
            } else {
                placeholderCol = 0
            }
        case 2:
            placeholderRow = explicitRow
            placeholderCol = explicitCol
            if let prev = previous, sameFg, sameUnderline, isAdjacent, prev.placeholderRow == placeholderRow, prev.placeholderCol + 1 == placeholderCol {
                msb = prev.msb
            }
        default:
            placeholderRow = explicitRow
            placeholderCol = explicitCol
        }

        guard let placeholderRow, let placeholderCol else {
            return nil
        }

        guard let imageBaseId = colorToId(attribute.fg) else {
            return nil
        }

        let imageId = imageBaseId | (UInt32(min(msb, 255)) << 24)
        let placementId = colorToId(attribute.underlineColor) ?? 0

        return KittyPlaceholderCell(row: row,
                                    col: col,
                                    imageId: imageId,
                                    placementId: placementId,
                                    placeholderRow: placeholderRow,
                                    placeholderCol: placeholderCol,
                                    msb: msb)
    }

    private static func colorToId(_ color: Attribute.Color?) -> UInt32? {
        guard let color else {
            return nil
        }
        switch color {
        case .ansi256(let code):
            return UInt32(code)
        case .trueColor(let red, let green, let blue):
            return (UInt32(red) << 16) | (UInt32(green) << 8) | UInt32(blue)
        case .defaultColor, .defaultInvertedColor:
            return 0
        }
    }
}

struct KittyPlaceholderSize: Equatable, Sendable {
    let width: Double
    let height: Double

    init(width: Double, height: Double) {
        self.width = width
        self.height = height
    }
}

struct KittyPlaceholderRenderPlacement: Equatable {
    let offsetX: Int
    let offsetY: Int
    let sourceX: Int
    let sourceY: Int
    let sourceWidth: Int
    let sourceHeight: Int
    let destWidth: Int
    let destHeight: Int

    static func compute(imageSize: KittyPlaceholderSize,
                        placementCols: Int,
                        placementRows: Int,
                        cellSize: KittyPlaceholderSize,
                        col: Int,
                        row: Int,
                        width: Int,
                        height: Int) -> KittyPlaceholderRenderPlacement? {
        guard imageSize.width > 0,
              imageSize.height > 0,
              placementCols > 0,
              placementRows > 0,
              cellSize.width > 0,
              cellSize.height > 0 else {
            return nil
        }

        let placementWidth = Double(placementCols) * cellSize.width
        let placementHeight = Double(placementRows) * cellSize.height
        let scale = min(placementWidth / imageSize.width, placementHeight / imageSize.height)
        let scaledWidth = imageSize.width * scale
        let scaledHeight = imageSize.height * scale
        let imageOffsetX = (placementWidth - scaledWidth) / 2
        let imageOffsetY = (placementHeight - scaledHeight) / 2

        let runX = Double(col) * cellSize.width
        let runY = Double(row) * cellSize.height
        let runWidth = Double(width) * cellSize.width
        let runHeight = Double(height) * cellSize.height

        let destLeft = max(runX, imageOffsetX)
        let destTop = max(runY, imageOffsetY)
        let destRight = min(runX + runWidth, imageOffsetX + scaledWidth)
        let destBottom = min(runY + runHeight, imageOffsetY + scaledHeight)

        let destWidth = destRight - destLeft
        let destHeight = destBottom - destTop
        if destWidth <= 0 || destHeight <= 0 {
            return nil
        }

        let offsetX = destLeft - runX
        let offsetY = destTop - runY
        let sourceX = (destLeft - imageOffsetX) / scale
        let sourceY = (destTop - imageOffsetY) / scale
        let sourceWidth = destWidth / scale
        let sourceHeight = destHeight / scale

        func roundInt(_ value: Double) -> Int {
            Int(value.rounded())
        }

        return KittyPlaceholderRenderPlacement(offsetX: roundInt(offsetX),
                                               offsetY: roundInt(offsetY),
                                               sourceX: roundInt(sourceX),
                                               sourceY: roundInt(sourceY),
                                               sourceWidth: roundInt(sourceWidth),
                                               sourceHeight: roundInt(sourceHeight),
                                               destWidth: roundInt(destWidth),
                                               destHeight: roundInt(destHeight))
    }
}

enum KittyPlaceholder {
    static let baseScalar: UInt32 = 0x10EEEE
    static let diacritics: [UInt32] = [
        0x0305,
        0x030D,
        0x030E,
        0x0310,
        0x0312,
        0x033D,
        0x033E,
        0x033F,
        0x0346,
        0x034A,
        0x034B,
        0x034C,
        0x0350,
        0x0351,
        0x0352,
        0x0357,
        0x035B,
        0x0363,
        0x0364,
        0x0365,
        0x0366,
        0x0367,
        0x0368,
        0x0369,
        0x036A,
        0x036B,
        0x036C,
        0x036D,
        0x036E,
        0x036F,
        0x0483,
        0x0484,
        0x0485,
        0x0486,
        0x0487,
        0x0592,
        0x0593,
        0x0594,
        0x0595,
        0x0597,
        0x0598,
        0x0599,
        0x059C,
        0x059D,
        0x059E,
        0x059F,
        0x05A0,
        0x05A1,
        0x05A8,
        0x05A9,
        0x05AB,
        0x05AC,
        0x05AF,
        0x05C4,
        0x0610,
        0x0611,
        0x0612,
        0x0613,
        0x0614,
        0x0615,
        0x0616,
        0x0617,
        0x0657,
        0x0658,
        0x0659,
        0x065A,
        0x065B,
        0x065D,
        0x065E,
        0x06D6,
        0x06D7,
        0x06D8,
        0x06D9,
        0x06DA,
        0x06DB,
        0x06DC,
        0x06DF,
        0x06E0,
        0x06E1,
        0x06E2,
        0x06E4,
        0x06E7,
        0x06E8,
        0x06EB,
        0x06EC,
        0x0730,
        0x0732,
        0x0733,
        0x0735,
        0x0736,
        0x073A,
        0x073D,
        0x073F,
        0x0740,
        0x0741,
        0x0743,
        0x0745,
        0x0747,
        0x0749,
        0x074A,
        0x07EB,
        0x07EC,
        0x07ED,
        0x07EE,
        0x07EF,
        0x07F0,
        0x07F1,
        0x07F3,
        0x0816,
        0x0817,
        0x0818,
        0x0819,
        0x081B,
        0x081C,
        0x081D,
        0x081E,
        0x081F,
        0x0820,
        0x0821,
        0x0822,
        0x0823,
        0x0825,
        0x0826,
        0x0827,
        0x0829,
        0x082A,
        0x082B,
        0x082C,
        0x082D,
        0x0951,
        0x0953,
        0x0954,
        0x0F82,
        0x0F83,
        0x0F86,
        0x0F87,
        0x135D,
        0x135E,
        0x135F,
        0x17DD,
        0x193A,
        0x1A17,
        0x1A75,
        0x1A76,
        0x1A77,
        0x1A78,
        0x1A79,
        0x1A7A,
        0x1A7B,
        0x1A7C,
        0x1B6B,
        0x1B6D,
        0x1B6E,
        0x1B6F,
        0x1B70,
        0x1B71,
        0x1B72,
        0x1B73,
        0x1CD0,
        0x1CD1,
        0x1CD2,
        0x1CDA,
        0x1CDB,
        0x1CE0,
        0x1DC0,
        0x1DC1,
        0x1DC3,
        0x1DC4,
        0x1DC5,
        0x1DC6,
        0x1DC7,
        0x1DC8,
        0x1DC9,
        0x1DCB,
        0x1DCC,
        0x1DD1,
        0x1DD2,
        0x1DD3,
        0x1DD4,
        0x1DD5,
        0x1DD6,
        0x1DD7,
        0x1DD8,
        0x1DD9,
        0x1DDA,
        0x1DDB,
        0x1DDC,
        0x1DDD,
        0x1DDE,
        0x1DDF,
        0x1DE0,
        0x1DE1,
        0x1DE2,
        0x1DE3,
        0x1DE4,
        0x1DE5,
        0x1DE6,
        0x1DFE,
        0x20D0,
        0x20D1,
        0x20D4,
        0x20D5,
        0x20D6,
        0x20D7,
        0x20DB,
        0x20DC,
        0x20E1,
        0x20E7,
        0x20E9,
        0x20F0,
        0x2CEF,
        0x2CF0,
        0x2CF1,
        0x2DE0,
        0x2DE1,
        0x2DE2,
        0x2DE3,
        0x2DE4,
        0x2DE5,
        0x2DE6,
        0x2DE7,
        0x2DE8,
        0x2DE9,
        0x2DEA,
        0x2DEB,
        0x2DEC,
        0x2DED,
        0x2DEE,
        0x2DEF,
        0x2DF0,
        0x2DF1,
        0x2DF2,
        0x2DF3,
        0x2DF4,
        0x2DF5,
        0x2DF6,
        0x2DF7,
        0x2DF8,
        0x2DF9,
        0x2DFA,
        0x2DFB,
        0x2DFC,
        0x2DFD,
        0x2DFE,
        0x2DFF,
        0xA66F,
        0xA67C,
        0xA67D,
        0xA6F0,
        0xA6F1,
        0xA8E0,
        0xA8E1,
        0xA8E2,
        0xA8E3,
        0xA8E4,
        0xA8E5,
        0xA8E6,
        0xA8E7,
        0xA8E8,
        0xA8E9,
        0xA8EA,
        0xA8EB,
        0xA8EC,
        0xA8ED,
        0xA8EE,
        0xA8EF,
        0xA8F0,
        0xA8F1,
        0xAAB0,
        0xAAB2,
        0xAAB3,
        0xAAB7,
        0xAAB8,
        0xAABE,
        0xAABF,
        0xAAC1,
        0xFE20,
        0xFE21,
        0xFE22,
        0xFE23,
        0xFE24,
        0xFE25,
        0xFE26,
        0x10A0F,
        0x10A38,
        0x1D185,
        0x1D186,
        0x1D187,
        0x1D188,
        0x1D189,
        0x1D1AA,
        0x1D1AB,
        0x1D1AC,
        0x1D1AD,
        0x1D242,
        0x1D243,
        0x1D244,
    ]
    static let diacriticIndex: [UInt32: Int] = {
        var map: [UInt32: Int] = [:]
        for (idx, scalar) in KittyPlaceholder.diacritics.enumerated() {
            map[scalar] = idx
        }
        return map
    }()
}
