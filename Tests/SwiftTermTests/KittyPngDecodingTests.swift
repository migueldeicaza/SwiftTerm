#if canImport(ImageIO) && canImport(CoreGraphics)
import CoreGraphics
import Foundation
import ImageIO
import Testing

@testable import SwiftTerm

struct KittyPngDecodingTests {
    private final class DummyDelegate: TerminalDelegate {
        func send(source: Terminal, data: ArraySlice<UInt8>) {}
    }

    private func makeTerminal() -> Terminal {
        Terminal(delegate: DummyDelegate(), options: TerminalOptions())
    }

    /// Reference implementation matching the original CGContext.draw + scalar unpremultiply path.
    private func decodeWithCoreGraphicsReference(_ data: Data) throws -> (bytes: [UInt8], width: Int, height: Int) {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        let source = try #require(CGImageSourceCreateWithData(data as CFData, options))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, options))
        let width = image.width
        let height = image.height
        let bytesPerRow = width * 4
        var output = [UInt8](repeating: 0, count: height * bytesPerRow)
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue |
            CGImageAlphaInfo.premultipliedLast.rawValue
        let context = try #require(CGContext(
            data: &output,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: bitmapInfo))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        for index in stride(from: 0, to: output.count, by: 4) {
            let alpha = Int(output[index + 3])
            if alpha == 0 {
                output[index] = 0
                output[index + 1] = 0
                output[index + 2] = 0
            } else if alpha < 255 {
                for component in index..<(index + 3) {
                    output[component] = UInt8(min(255, (Int(output[component]) * 255 + alpha / 2) / alpha))
                }
            }
        }
        return (output, width, height)
    }

    private static let crcTable: [UInt32] = {
        var table = [UInt32](repeating: 0, count: 256)
        for n in 0..<256 {
            var c = UInt32(n)
            for _ in 0..<8 {
                if (c & 1) != 0 {
                    c = 0xEDB88320 ^ (c >> 1)
                } else {
                    c >>= 1
                }
            }
            table[n] = c
        }
        return table
    }()

    private func crc32(_ bytes: [UInt8]) -> UInt32 {
        var c: UInt32 = 0xFFFFFFFF
        for byte in bytes {
            c = Self.crcTable[Int((c ^ UInt32(byte)) & 0xFF)] ^ (c >> 8)
        }
        return c ^ 0xFFFFFFFF
    }

    private func appendBE32(_ value: UInt32, to out: inout [UInt8]) {
        out.append(UInt8((value >> 24) & 0xFF))
        out.append(UInt8((value >> 16) & 0xFF))
        out.append(UInt8((value >> 8) & 0xFF))
        out.append(UInt8(value & 0xFF))
    }

    private func pngChunk(_ tag: String, payload: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        let tagBytes = Array(tag.utf8)
        appendBE32(UInt32(payload.count), to: &out)
        var crcInput = tagBytes
        crcInput.append(contentsOf: payload)
        out.append(contentsOf: crcInput)
        appendBE32(crc32(crcInput), to: &out)
        return out
    }

    private func zlibStored(_ data: [UInt8]) -> [UInt8] {
        var out: [UInt8] = [0x78, 0x01]
        var offset = 0
        repeat {
            let remaining = data.count - offset
            let chunkLen = min(remaining, 65_535)
            let isFinal: UInt8 = (offset + chunkLen == data.count) ? 1 : 0
            out.append(isFinal)
            let len = UInt16(chunkLen)
            let nlen = ~len
            out.append(UInt8(len & 0xFF))
            out.append(UInt8(len >> 8))
            out.append(UInt8(nlen & 0xFF))
            out.append(UInt8(nlen >> 8))
            if chunkLen > 0 {
                out.append(contentsOf: data[offset..<(offset + chunkLen)])
            }
            offset += chunkLen
        } while offset < data.count
        var s1: UInt32 = 1
        var s2: UInt32 = 0
        for byte in data {
            s1 = (s1 + UInt32(byte)) % 65_521
            s2 = (s2 + s1) % 65_521
        }
        appendBE32((s2 << 16) | s1, to: &out)
        return out
    }

    private func makePNG(
        width: Int,
        height: Int,
        bitDepth: UInt8,
        colorType: UInt8,
        rows: [[UInt8]],
        palette: [UInt8]? = nil,
        transparency: [UInt8]? = nil,
        extraChunks: [[UInt8]] = []
    ) -> Data {
        var out: [UInt8] = [137, 80, 78, 71, 13, 10, 26, 10]
        var ihdr: [UInt8] = []
        appendBE32(UInt32(width), to: &ihdr)
        appendBE32(UInt32(height), to: &ihdr)
        ihdr.append(bitDepth)
        ihdr.append(colorType)
        ihdr.append(0)
        ihdr.append(0)
        ihdr.append(0)
        out.append(contentsOf: pngChunk("IHDR", payload: ihdr))
        for chunk in extraChunks {
            out.append(contentsOf: chunk)
        }
        if let palette {
            out.append(contentsOf: pngChunk("PLTE", payload: palette))
        }
        if let transparency {
            out.append(contentsOf: pngChunk("tRNS", payload: transparency))
        }
        var rawScanlines: [UInt8] = []
        for row in rows {
            rawScanlines.append(0)
            rawScanlines.append(contentsOf: row)
        }
        out.append(contentsOf: pngChunk("IDAT", payload: zlibStored(rawScanlines)))
        out.append(contentsOf: pngChunk("IEND", payload: []))
        return Data(out)
    }

    private func assertMatchesReference(_ pngData: Data, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let terminal = makeTerminal()
        let decoded = try #require(terminal.decodePngToRgba(pngData), sourceLocation: sourceLocation)
        let reference = try decodeWithCoreGraphicsReference(pngData)
        #expect(decoded.width == reference.width, sourceLocation: sourceLocation)
        #expect(decoded.height == reference.height, sourceLocation: sourceLocation)
        #expect(decoded.bytes == reference.bytes, sourceLocation: sourceLocation)
    }

    @Test func opaqueIndexedPngBitDepthsMatchCoreGraphicsReference() throws {
        var palette256: [UInt8] = []
        palette256.reserveCapacity(256 * 3)
        for i in 0..<256 {
            palette256.append(UInt8((i &* 37) & 255))
            palette256.append(UInt8((i &* 73 + 17) & 255))
            palette256.append(UInt8((255 - i) & 255))
        }

        // 8-bit indexed with odd width (exercises padded bytesPerRow) and all 256 palette entries.
        let rows8 = (0..<13).map { y in
            (0..<257).map { x in UInt8((x + y * 19) & 255) }
        }
        try assertMatchesReference(makePNG(
            width: 257,
            height: 13,
            bitDepth: 8,
            colorType: 3,
            rows: rows8,
            palette: palette256))

        // 4-bit indexed with odd width.
        let rows4: [[UInt8]] = (0..<9).map { y in
            (0..<9).map { x -> UInt8 in
                let hi = (x * 2 + y) & 0x0F
                let lo = (x * 2 + y + 1) & 0x0F
                return UInt8((hi << 4) | lo)
            }
        }
        try assertMatchesReference(makePNG(
            width: 17,
            height: 9,
            bitDepth: 4,
            colorType: 3,
            rows: rows4,
            palette: Array(palette256.prefix(16 * 3))))

        // 2-bit indexed.
        let rows2 = (0..<7).map { y in
            (0..<5).map { x in UInt8(((x + y) * 29) & 255) }
        }
        try assertMatchesReference(makePNG(
            width: 17,
            height: 7,
            bitDepth: 2,
            colorType: 3,
            rows: rows2,
            palette: Array(palette256.prefix(4 * 3))))

        // 1-bit indexed.
        let rows1 = (0..<7).map { y in
            (0..<3).map { x in UInt8((0xA5 ^ (y * 17 + x * 31)) & 255) }
        }
        try assertMatchesReference(makePNG(
            width: 17,
            height: 7,
            bitDepth: 1,
            colorType: 3,
            rows: rows1,
            palette: Array(palette256.prefix(2 * 3))))
    }

    @Test func indexedPngColorSpacesMatchCoreGraphicsReference() throws {
        var palette: [UInt8] = []
        for i in 0..<64 {
            palette.append(UInt8((i * 4) & 255))
            palette.append(UInt8((255 - i * 3) & 255))
            palette.append(UInt8((i * 7 + 40) & 255))
        }
        let rows = (0..<8).map { y in
            (0..<19).map { x in UInt8((x + y * 5) % 64) }
        }

        // sRGB chunk.
        try assertMatchesReference(makePNG(
            width: 19,
            height: 8,
            bitDepth: 8,
            colorType: 3,
            rows: rows,
            palette: palette,
            extraChunks: [pngChunk("sRGB", payload: [0])]))

        // Non-standard gAMA chunk (gamma = 1.0 -> 100000).
        var gamaPayload: [UInt8] = []
        appendBE32(100_000, to: &gamaPayload)
        try assertMatchesReference(makePNG(
            width: 19,
            height: 8,
            bitDepth: 8,
            colorType: 3,
            rows: rows,
            palette: palette,
            extraChunks: [pngChunk("gAMA", payload: gamaPayload)]))

        // Embedded Display P3 ICC profile (iCCP chunk).
        if let p3 = CGColorSpace(name: CGColorSpace.displayP3),
           let iccData = p3.copyICCData() as Data? {
            var iccpPayload: [UInt8] = Array("Display P3".utf8)
            iccpPayload.append(0)
            iccpPayload.append(0)
            iccpPayload.append(contentsOf: zlibStored(Array(iccData)))
            try assertMatchesReference(makePNG(
                width: 19,
                height: 8,
                bitDepth: 8,
                colorType: 3,
                rows: rows,
                palette: palette,
                extraChunks: [pngChunk("iCCP", payload: iccpPayload)]))
        }
    }

    @Test func indexedPngTransparencyAndNonIndexedPngsMatchCoreGraphicsReference() throws {
        let palette: [UInt8] = [
            255, 0, 0,
            0, 255, 0,
            0, 0, 255,
            240, 120, 60
        ]
        let rowsIdx = [
            [UInt8(0), 1, 2, 3, 2, 1, 0],
            [UInt8(3), 2, 1, 0, 1, 2, 3]
        ]

        // Indexed with single transparent tRNS entry.
        try assertMatchesReference(makePNG(
            width: 7,
            height: 2,
            bitDepth: 8,
            colorType: 3,
            rows: rowsIdx,
            palette: palette,
            transparency: [0]))

        // Indexed with multi-entry partial alpha tRNS.
        try assertMatchesReference(makePNG(
            width: 7,
            height: 2,
            bitDepth: 8,
            colorType: 3,
            rows: rowsIdx,
            palette: palette,
            transparency: [0, 64, 128, 255]))

        // Opaque RGB24 PNG (verifies opaque unpremultiply skip).
        let rowsRgb: [[UInt8]] = (0..<4).map { y in
            (0..<11).flatMap { x -> [UInt8] in
                let r = UInt8((x * 23) & 255)
                let g = UInt8((y * 61) & 255)
                let b = UInt8(((x + y) * 19) & 255)
                return [r, g, b]
            }
        }
        try assertMatchesReference(makePNG(
            width: 11,
            height: 4,
            bitDepth: 8,
            colorType: 2,
            rows: rowsRgb))

        // Straight-alpha RGBA32 PNG covering all alpha values 0...255.
        let rowsRgba = (0..<16).map { y in
            (0..<16).flatMap { x -> [UInt8] in
                let alpha = UInt8(y * 16 + x)
                let r = UInt8((x * 17) & 255)
                let g = UInt8((255 - y * 15) & 255)
                let b = UInt8(((x + y) * 13) & 255)
                return [r, g, b, alpha]
            }
        }
        try assertMatchesReference(makePNG(
            width: 16,
            height: 16,
            bitDepth: 8,
            colorType: 6,
            rows: rowsRgba))

        // Grayscale and grayscale+alpha PNGs.
        let rowsGray = (0..<4).map { y in
            (0..<9).map { x in UInt8((x * 29 + y * 43) & 255) }
        }
        try assertMatchesReference(makePNG(
            width: 9,
            height: 4,
            bitDepth: 8,
            colorType: 0,
            rows: rowsGray))

        let rowsGrayAlpha: [[UInt8]] = (0..<4).map { y in
            (0..<9).flatMap { x -> [UInt8] in
                let gray = UInt8((x * 29 + y * 43) & 255)
                let alpha = UInt8((x * 31) & 255)
                return [gray, alpha]
            }
        }
        try assertMatchesReference(makePNG(
            width: 9,
            height: 4,
            bitDepth: 8,
            colorType: 4,
            rows: rowsGrayAlpha))
    }
}
#endif
