//
//  MetalScaledFontCacheTests.swift
//  SwiftTermTests
//
//  Core Text returns a new CTFont object for a substitute face (emoji,
//  symbols, CJK) with each line it lays out. The Metal renderer's cache of
//  scaled fonts must find such a font by value, and stay bounded.
//

#if os(macOS) && canImport(MetalKit) && DEBUG
import AppKit
import CoreText
import Metal
import Testing
@testable import SwiftTerm

@MainActor
@Suite(.serialized)
struct MetalScaledFontCacheTests {
    @Test(.enabled(if: MetalRowCacheTests.metalIsUsable))
    func relaidSubstituteFontsReuseScaledFonts() async throws {
        let harness = try #require(MetalRowCacheTests.Harness())
        // The shaper caches by a segment's text, and narrow and wide cells
        // shape as separate segments, so each segment carries the line's own
        // text. Core Text then hands out new objects for the substitute faces.
        func draw(_ index: Int) async throws {
            let ideograph = String(UnicodeScalar(0x4E00 + index)!)
            harness.view.feed(text: "\r\n✻ \(index) ⎿ 😀\(ideograph)")
            _ = try #require(await harness.frame())
        }
        for index in 0..<20 {
            try await draw(index)
        }
        let settled = harness.renderer.debugScaledFontCount
        #expect(settled > 1)
        for index in 20..<220 {
            try await draw(index)
        }
        let count = harness.renderer.debugScaledFontCount
        // A margin: another font setup may bring in a further substitute face.
        #expect(count <= settled + 4, "\(settled) entries after 20 lines, \(count) after 220")
    }

    @Test func equalFontsShareOneScaledFont() {
        let cache = ScaledFontCache()
        let first = CTFontCreateWithName("Menlo-Regular" as CFString, 13, nil)
        let second = CTFontCreateWithName("Menlo-Regular" as CFString, 13, nil)
        #expect(first !== second)

        let scaled = cache.scaled(first, by: 2)
        #expect(cache.scaled(second, by: 2) === scaled)
        #expect(CTFontGetSize(scaled) == 26)
        #expect(cache.count == 1)
    }

    @Test func differentFontsGetTheirOwnScaledFont() throws {
        let cache = ScaledFontCache()
        let regular = CTFontCreateWithName("HoeflerText-Regular" as CFString, 13, nil)
        var skew = CGAffineTransform(a: 1, b: 0, c: 0.2, d: 1, tx: 0, ty: 0)
        let skewed = CTFontCreateCopyWithAttributes(regular, 13, &skew, nil)
        let larger = CTFontCreateCopyWithAttributes(regular, 14, nil, nil)
        // Lining figures differ from the plain font in a feature setting only.
        let settings = [[kCTFontFeatureTypeIdentifierKey: kNumberCaseType,
                         kCTFontFeatureSelectorIdentifierKey: kUpperCaseNumbersSelector]]
        let descriptor = CTFontDescriptorCreateWithAttributes(
            [kCTFontNameAttribute: "HoeflerText-Regular",
             kCTFontFeatureSettingsAttribute: settings] as CFDictionary)
        let featured = CTFontCreateWithFontDescriptor(descriptor, 13, nil)
        try #require(CTFontCopyFeatureSettings(featured) != nil)
        let system = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular) as CTFont
        let heavier = CTFontCreateCopyWithAttributes(
            system, 13, nil,
            CTFontDescriptorCreateWithAttributes(
                [kCTFontVariationAttribute: [NSNumber(value: 0x7767_6874): 500]] as CFDictionary))

        for font in [regular, skewed, larger, featured, system, heavier] {
            _ = cache.scaled(font, by: 2)
        }
        _ = cache.scaled(regular, by: 1)

        #expect(cache.count == 7)
    }

    @Test func entriesStayWithinTheLimit() {
        let cache = ScaledFontCache(maxEntries: 8)
        for size in 1...100 {
            let font = CTFontCreateWithName("Menlo-Regular" as CFString, CGFloat(size), nil)
            #expect(CTFontGetSize(cache.scaled(font, by: 2)) == CGFloat(size * 2))
            #expect(cache.count <= cache.maxEntries)
        }
    }
}
#endif
