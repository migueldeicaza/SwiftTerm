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
    /// Each row's underline pixels, joined edge to edge, form one wave-shaped
    /// component for each font and scale: across cell boundaries, whatever the
    /// cell width, on fractional scales, and when the font's underline is thinner
    /// than a pixel.
    @Test(.enabled(if: MetalRowCacheTests.metalIsUsable)) func curlyUnderlineIsOneConnectedWave() async throws {
        // Cell widths that are and are not whole wavelengths, and underlines under half
        // a point (half a pixel at scale 1) at different heights within a pixel.
        let harness = try #require(MetalRowCacheTests.Harness(scale: 1))
        let defaultFont = harness.view.font
        let faces: [(String, [CGFloat])] = [("Menlo", [9, 10, 11, 12, 13, 15]),
                                            ("Courier New", [8, 9, 12]), ("Andale Mono", [8, 9])]
        let fonts: [(String, NSFont)] = [
            ("the default font", defaultFont),
            ("monospaced system 13.0", NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)),
        ] + faces.flatMap { name, sizes in
            sizes.compactMap { size in
                NSFont(name: name, size: size).map { ("\($0.fontName) \($0.pointSize)", $0) }
            }
        }
        // A red underline under letters without descenders, so only the wave is
        // red, on several rows: a fractional line height puts each row's baseline
        // at a different offset within a pixel.
        let rows = 4
        let line = "\u{1b}[4:3;58;2;255;0;0m" + String(repeating: "x", count: 24) + "\u{1b}[0m"
        harness.view.feed(text: Array(repeating: line, count: rows).joined(separator: "\r\n"))

        for (name, font) in fonts {
            harness.view.font = font
            for scale: CGFloat in [1, 1.25, 1.5, 1.75, 2, 3] {
                harness.setScale(scale)
                let frame = try #require(await harness.frame())
                let width = Int(harness.target.renderDrawableSize.width)
                let components = Self.components(frame.pixels, width: width)
                #expect(components.count == rows,
                        "\(name) at scale \(scale): \(rows) curly underlines are \(components.count) separate pieces")
                let minWaveHeight = max(2, Int(ceil(scale * 2)))
                for component in components {
                    #expect(component.height >= minWaveHeight,
                            "\(name) at scale \(scale): curly underline height \(component.height) is flatter than a wave")
                }
            }
        }
    }

    struct Component {
        var size: Int
        var height: Int
    }

    /// 4-connected components of saturated red pixels (joined edge to edge, not
    /// corner to corner), including single-pixel pieces so detached dots are caught.
    static func components(_ pixels: [UInt8], width: Int) -> [Component] {
        let height = pixels.count / (width * 4)
        let total = width * height
        @inline(__always)
        func isRed(_ i: Int) -> Bool {
            let o = i * 4
            let c0 = pixels[o]
            let c1 = pixels[o + 1]
            let c2 = pixels[o + 2]
            let high = (c0 >= 160 ? 1 : 0) + (c1 >= 160 ? 1 : 0) + (c2 >= 160 ? 1 : 0)
            let low = (c0 <= 90 ? 1 : 0) + (c1 <= 90 ? 1 : 0) + (c2 <= 90 ? 1 : 0)
            return high == 1 && low == 2
        }
        var seen = [Bool](repeating: false, count: total)
        var result: [Component] = []
        var stack: [Int] = []
        for start in 0..<total where !seen[start] && isRed(start) {
            seen[start] = true
            stack.append(start)
            var size = 0
            var minY = start / width
            var maxY = minY
            while let i = stack.popLast() {
                size += 1
                let x = i % width
                let y = i / width
                if y < minY { minY = y }
                if y > maxY { maxY = y }
                if x > 0 {
                    let n = i - 1
                    if !seen[n] && isRed(n) { seen[n] = true; stack.append(n) }
                }
                if x + 1 < width {
                    let n = i + 1
                    if !seen[n] && isRed(n) { seen[n] = true; stack.append(n) }
                }
                if y > 0 {
                    let n = i - width
                    if !seen[n] && isRed(n) { seen[n] = true; stack.append(n) }
                }
                if y + 1 < height {
                    let n = i + width
                    if !seen[n] && isRed(n) { seen[n] = true; stack.append(n) }
                }
            }
            result.append(Component(size: size, height: maxY - minY + 1))
        }
        return result
    }
}
#endif
