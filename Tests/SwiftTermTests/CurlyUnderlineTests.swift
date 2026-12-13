//
//  CurlyUnderlineTests.swift
//  SwiftTermTests
//
//  A curly underline (SGR 4:3) is a wave. The Core Graphics renderer strokes it as
//  one path; the Metal renderer builds it from short pieces, which must join, or the
//  wave reads as a row of separate dots.
//

#if os(macOS) && canImport(MetalKit) && DEBUG
import AppKit
import Metal
import Testing
@testable import SwiftTerm

@MainActor
@Suite(.serialized)
struct CurlyUnderlineTests {
    /// Each row's underline pixels, joined edge to edge, form one shape for each font
    /// and scale: across cell boundaries, whatever the cell width, and when the font's
    /// underline is thinner than a pixel.
    @Test(.enabled(if: MetalRowCacheTests.metalIsUsable)) func curlyUnderlineIsOneConnectedWave() async throws {
        // Cell widths that are and are not whole wavelengths, and underlines under half
        // a point (half a pixel at scale 1) at different heights within a pixel.
        let faces: [(String, [CGFloat])] = [("Menlo", [9, 10, 11, 12, 13, 15]),
                                            ("Courier New", [8, 9, 12]), ("Andale Mono", [8, 9])]
        let fonts: [NSFont?] = [nil, NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)]
            + faces.flatMap { name, sizes in sizes.map { NSFont(name: name, size: $0) } }
        for font in fonts {
            for scale: CGFloat in [1, 1.5, 2, 3] {
                let harness = try #require(MetalRowCacheTests.Harness(scale: scale))
                if let font { harness.view.font = font }
                // A red underline under letters without descenders, so only the wave is
                // red, on several rows: a fractional line height puts each row's baseline
                // at a different offset within a pixel.
                let rows = 4
                let line = "\u{1b}[4:3;58;2;255;0;0m" + String(repeating: "x", count: 24) + "\u{1b}[0m"
                harness.view.feed(text: Array(repeating: line, count: rows).joined(separator: "\r\n"))
                let frame = try #require(await harness.frame())
                let width = Int(harness.target.renderDrawableSize.width)
                let pieces = Self.pieces(frame.pixels, width: width)
                let name = font.map { "\($0.fontName) \($0.pointSize)" } ?? "the default font"
                #expect(pieces == rows, "\(name) at scale \(scale): \(rows) curly underlines are \(pieces) separate pieces")
            }
        }
    }

    /// Shapes of saturated red pixels, joined edge to edge (not corner to corner),
    /// ignoring single stray pixels.
    static func pieces(_ pixels: [UInt8], width: Int) -> Int {
        let height = pixels.count / (width * 4)
        func red(_ i: Int) -> Bool {
            let channels = [pixels[i * 4], pixels[i * 4 + 1], pixels[i * 4 + 2]]
            let high = channels.filter { $0 >= 160 }.count
            let low = channels.filter { $0 <= 90 }.count
            return high == 1 && low == 2
        }
        var seen = [Bool](repeating: false, count: width * height)
        var count = 0
        for start in 0..<(width * height) where !seen[start] && red(start) {
            var stack = [start]
            seen[start] = true
            var size = 0
            while let i = stack.popLast() {
                size += 1
                let (x, y) = (i % width, i / width)
                for (nx, ny) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)]
                where nx >= 0 && nx < width && ny >= 0 && ny < height {
                    let n = ny * width + nx
                    if !seen[n] && red(n) {
                        seen[n] = true
                        stack.append(n)
                    }
                }
            }
            if size > 1 { count += 1 }
        }
        return count
    }
}
#endif
