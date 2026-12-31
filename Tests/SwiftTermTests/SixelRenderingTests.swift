#if os(macOS)
import AppKit
import CoreGraphics
import Testing
@testable import SwiftTerm

struct SixelRenderingTests {
    @Test func validRepeatPaletteAndFinalBandKeepExactPixels() {
        let host = HeadlessTerminal { _ in }
        host.terminal.feed(text: "\u{1b}Pq\"1;1;3;6#1;2;100;0;0#1!3~\u{1b}\\")
        #expect(host.images.count == 1)
        guard let image = host.images.first else { return }
        #expect(image.1 == 3)
        #expect(image.2 == 6)
        #expect(image.0 == Array(repeating: [UInt8(255), 0, 0, 255], count: 18).flatMap { $0 })
    }

    @Test func defaultPaletteAndZeroRepeatRemainValid() {
        let host = HeadlessTerminal { _ in }
        host.terminal.feed(text: "\u{1b}Pq!0~\u{1b}\\")
        #expect(host.images.count == 1)
        #expect(host.images.first?.1 == 1)
        #expect(host.images.first?.2 == 6)
    }

    @Test func rasterAttributesDoNotForceLargeAllocation() {
        let host = HeadlessTerminal { _ in }
        host.terminal.feed(text: "\u{1b}Pq\"1;1;4096;4096#0~\u{1b}\\")
        #expect(host.images.count == 1)
        #expect(host.images.first?.0.count == 24)
    }
    @Test func transparentColorPassesPreserveEarlierPixels() {
        let host = HeadlessTerminal { _ in }
        host.terminal.feed(text: "\u{1b}Pq#1;2;100;0;0#1!3~$#2!3?$#3!3?\u{1b}\\")
        #expect(host.images.count == 1)
        guard let image = host.images.first else { return }
        #expect(image.1 == 3)
        #expect(image.2 == 6)
        #expect(image.0 == Array(repeating: [UInt8(255), 0, 0, 255], count: 18).flatMap { $0 })
    }

    @Test func p2OneTreatsUndefinedColorZeroAsTransparent() {
        let host = HeadlessTerminal { _ in }
        // yazi emits P2=1 with undefined #0 for alpha==0 pixels and explicit #1 for opaque pixels.
        host.terminal.feed(text: "\u{1b}P9;1q#1;2;100;0;0#0~#1~\u{1b}\\")
        #expect(host.images.count == 1)
        guard let image = host.images.first else { return }
        #expect(image.1 == 2)
        #expect(image.2 == 6)
        for row in 0..<6 {
            let left = (row * 2 + 0) * 4
            let right = (row * 2 + 1) * 4
            #expect(Array(image.0[left..<(left + 4)]) == [0, 0, 0, 0])
            #expect(Array(image.0[right..<(right + 4)]) == [255, 0, 0, 255])
        }
    }

    @Test func p2OneStillPaintsExplicitlyDefinedColorZero() {
        let host = HeadlessTerminal { _ in }
        host.terminal.feed(text: "\u{1b}P9;1q#0;2;0;100;0#0~\u{1b}\\")
        #expect(host.images.count == 1)
        guard let image = host.images.first else { return }
        #expect(image.1 == 1)
        #expect(image.2 == 6)
        #expect(image.0 == Array(repeating: [UInt8(0), 255, 0, 255], count: 6).flatMap { $0 })
    }

    @Test func p2OneUndefinedZeroDoesNotEraseEarlierPassPixels() {
        let host = HeadlessTerminal { _ in }
        // First pass paints red at col 0..1; carriage return ($) + undefined #0~ under P2=1
        // must paint nothing and keep the earlier red pixels intact.
        host.terminal.feed(text: "\u{1b}P9;1q#1;2;100;0;0#1~~$#0~~\u{1b}\\")
        #expect(host.images.count == 1)
        guard let image = host.images.first else { return }
        #expect(image.1 == 2)
        #expect(image.2 == 6)
        #expect(image.0 == Array(repeating: [UInt8(255), 0, 0, 255], count: 12).flatMap { $0 })
    }

    @Test func p2ZeroKeepsDefaultAnsiColorForUndefinedZero() {
        let host = HeadlessTerminal { _ in }
        host.terminal.feed(text: "\u{1b}P9;0q#0~\u{1b}\\")
        #expect(host.images.count == 1)
        guard let image = host.images.first else { return }
        #expect(image.1 == 1)
        #expect(image.2 == 6)
        for row in 0..<6 {
            #expect(image.0[row * 4 + 3] == 255)
        }
    }

#if canImport(AppKit)
    /// The cell width is in points; Sixel images are in device pixels.
    @Test func sixelImagesTakeTheTerminalWidthOnlyWhenWiderInDevicePixels() {
        func isFullWidth(_ width: Int, scale: CGFloat) -> Bool {
            if case .percent(100) = TerminalView.sixelWidthRequest(imageWidth: width, columns: 80,
                                                                   cellWidth: 8, imageScale: scale) {
                return true
            }
            return false
        }
        // 80 columns of 8 points: 640 points, 1280 device pixels at 2×.
        #expect(!isFullWidth(1000, scale: 2))
        #expect(!isFullWidth(1280, scale: 2))
        #expect(isFullWidth(1281, scale: 2))
        #expect(!isFullWidth(640, scale: 1))
        #expect(isFullWidth(641, scale: 1))
    }
#endif

    @Test(arguments: [
        "!999999999999999999999999~",
        "!\(Int.max)~",
        "!\(Int.max)?~~",
        "#999999999999999999999999~"
    ])
    func unrepresentableNumbersDoNotTrap(payload: String) {
        let host = HeadlessTerminal { _ in }
        host.terminal.feed(text: "\u{1b}Pq" + payload + "\u{1b}\\OK")
        #expect(host.images.isEmpty)
        #expect(host.terminal.getCursorLocation().x == 2)
    }

    private func makeRGBAImage(width: Int, height: Int, pixel: (_ x: Int, _ y: Int) -> (UInt8, UInt8, UInt8, UInt8)) throws -> CGImage {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let (r, g, b, a) = pixel(x, y)
                let i = (y * width + x) * 4
                bytes[i] = r
                bytes[i + 1] = g
                bytes[i + 2] = b
                bytes[i + 3] = a
            }
        }
        let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
        return try #require(CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent))
    }

    private func readRGBA(_ image: CGImage) throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let ctx = try #require(CGContext(
            data: &bytes,
            width: image.width,
            height: image.height,
            bitsPerComponent: 8,
            bytesPerRow: image.width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return bytes
    }

    @Test func retinaStripePreservesBackingPixelsAndBitmapDerivedSize() throws {
        // 20x12 alternating red/blue vertical 1px columns rendered at 2x into a 10x6 pt stripe.
        let source = try makeRGBAImage(width: 20, height: 12) { x, _ in
            x.isMultiple(of: 2) ? (255, 0, 0, 255) : (0, 0, 255, 255)
        }
        let stripe = try #require(ImageStripes.draw(
            source,
            boxWidth: 10,
            imageRect: CGRect(x: 0, y: 0, width: 10, height: 6),
            rowTop: 0,
            stripeHeight: 6,
            scale: 2))
        #expect(stripe.width == 20)
        #expect(stripe.height == 12)
        let displaySize = CGSize(width: CGFloat(stripe.width) / 2, height: CGFloat(stripe.height) / 2)
        #expect(displaySize == CGSize(width: 10, height: 6))

        let pixels = try readRGBA(stripe)
        // Column 0 should stay crisp red and column 1 crisp blue (not blurred together at 1x).
        #expect(pixels[0] > 230 && pixels[2] < 25)
        #expect(pixels[4] < 25 && pixels[6] > 230)
    }

    @Test func partialLastRowKeepsExactRemainingHeightInsteadOfStretching() throws {
        // 20x30 image: top 20 rows red, bottom 10 rows green, sliced onto 20 pt cells at 1x.
        let source = try makeRGBAImage(width: 20, height: 30) { _, y in
            y < 20 ? (255, 0, 0, 255) : (0, 255, 0, 255)
        }
        let first = try #require(ImageStripes.draw(
            source,
            boxWidth: 20,
            imageRect: CGRect(x: 0, y: 0, width: 20, height: 30),
            rowTop: 0,
            stripeHeight: 20,
            scale: 1))
        let second = try #require(ImageStripes.draw(
            source,
            boxWidth: 20,
            imageRect: CGRect(x: 0, y: 0, width: 20, height: 30),
            rowTop: 20,
            stripeHeight: 10,
            scale: 1))
        #expect(first.height == 20)
        #expect(second.height == 10)
        let secondPixels = try readRGBA(second)
        // Every row of the partial last stripe is green.
        #expect(secondPixels[1] > 230 && secondPixels[0] < 25)
        let lastRowStart = (9 * 20) * 4
        #expect(secondPixels[lastRowStart + 1] > 230 && secondPixels[lastRowStart] < 25)
    }

    @Test func oddPixelWidthAt2xPreservesHalfPointDisplaySize() throws {
        let source = try makeRGBAImage(width: 101, height: 20) { _, _ in (0, 200, 0, 255) }
        let stripe = try #require(ImageStripes.draw(
            source,
            boxWidth: 50.5,
            imageRect: CGRect(x: 0, y: 0, width: 50.5, height: 10),
            rowTop: 0,
            stripeHeight: 10,
            scale: 2))
        #expect(stripe.width == 101)
        #expect(stripe.height == 20)
        let displaySize = CGSize(width: CGFloat(stripe.width) / 2, height: CGFloat(stripe.height) / 2)
        #expect(displaySize.width == 50.5)
        #expect(displaySize.height == 10)
    }

    @Test func aspectFitCentersWideImageInSquareBoxWithoutCroppingSides() throws {
        // 200x100 image: left half red, right half blue. Fitted in 100x100 box -> 100x50 at y=25..75.
        let source = try makeRGBAImage(width: 200, height: 100) { x, _ in
            x < 100 ? (255, 0, 0, 255) : (0, 0, 255, 255)
        }
        let imageRect = CGRect(x: 0, y: 25, width: 100, height: 50)
        // Row 0 (y=0..20) and row 4 (y=80..100) are empty letterbox rows -> nil.
        #expect(ImageStripes.draw(source, boxWidth: 100, imageRect: imageRect, rowTop: 0, stripeHeight: 20, scale: 1) == nil)
        #expect(ImageStripes.draw(source, boxWidth: 100, imageRect: imageRect, rowTop: 80, stripeHeight: 20, scale: 1) == nil)

        // Row 1 (y=20..40): top 5 rows transparent, bottom 15 rows left=red / right=blue.
        let row1 = try #require(ImageStripes.draw(source, boxWidth: 100, imageRect: imageRect, rowTop: 20, stripeHeight: 20, scale: 1))
        let row1Pixels = try readRGBA(row1)
        #expect(row1Pixels[3] == 0) // (x=0, y=0) letterbox top is transparent
        let row1BottomLeft = (15 * 100 + 5) * 4
        let row1BottomRight = (15 * 100 + 95) * 4
        #expect(row1Pixels[row1BottomLeft] > 230 && row1Pixels[row1BottomLeft + 3] == 255)
        #expect(row1Pixels[row1BottomRight + 2] > 230 && row1Pixels[row1BottomRight + 3] == 255)

        // Row 3 (y=60..80): top 15 rows drawn, bottom 5 rows transparent.
        let row3 = try #require(ImageStripes.draw(source, boxWidth: 100, imageRect: imageRect, rowTop: 60, stripeHeight: 20, scale: 1))
        let row3Pixels = try readRGBA(row3)
        let row3TopLeft = (5 * 100 + 5) * 4
        let row3BottomLeft = (19 * 100 + 5) * 4
        #expect(row3Pixels[row3TopLeft] > 230 && row3Pixels[row3TopLeft + 3] == 255)
        #expect(row3Pixels[row3BottomLeft + 3] == 0)
    }

    @Test func oversizedStripeBitmapIsRejectedRatherThanClamped() throws {
        let source = try makeRGBAImage(width: 4, height: 4) { _, _ in (255, 0, 0, 255) }
        #expect(ImageStripes.maximumTextureDimension == 16_384)
        #expect(ImageStripes.canAllocate(boxWidth: 16_384, maxStripeHeight: 20, scale: 1))
        #expect(!ImageStripes.canAllocate(boxWidth: 16_385, maxStripeHeight: 20, scale: 1))
        #expect(!ImageStripes.canAllocate(boxWidth: 8_193, maxStripeHeight: 20, scale: 2))
        #expect(ImageStripes.draw(
            source,
            boxWidth: 16_385,
            imageRect: CGRect(x: 0, y: 0, width: 16_385, height: 20),
            rowTop: 0,
            stripeHeight: 20,
            scale: 1) == nil)
    }

    @Test func effectiveScaleCapsAggregateStripeBytesAndWideTextureDimensions() throws {
        let budget64MiB = 64 * 1024 * 1024
        // Finding 8: 4096x4096 pt at 2x or 3x must step down so aggregate stripe memory
        // stays within the 64 MiB decoded budget instead of allocating 256/576 MiB.
        for requestedScale in [CGFloat(2), CGFloat(3)] {
            let scale = try #require(ImageStripes.effectiveScale(
                boxWidth: 4096,
                boxHeight: 4096,
                cellHeight: 16,
                rows: 256,
                requestedScale: requestedScale,
                maximumTotalBytes: budget64MiB))
            #expect(scale <= 1.0)
            let bytes = try #require(ImageStripes.totalStripeBytes(
                boxWidth: 4096,
                boxHeight: 4096,
                cellHeight: 16,
                rows: 256,
                scale: scale))
            #expect(bytes <= budget64MiB)
        }

        // Finding 10: a host raising maximumDisplayDimension past 16,384 device pixels
        // steps stripe scale down to fit within Metal's 16,384 px texture limit.
        let wideScale = try #require(ImageStripes.effectiveScale(
            boxWidth: 20_000,
            boxHeight: 100,
            cellHeight: 20,
            rows: 5,
            requestedScale: 2,
            maximumTotalBytes: budget64MiB))
        let wideDims = try #require(ImageStripes.backingDimensions(
            width: 20_000,
            height: 20,
            scale: wideScale))
        #expect(wideDims.width <= ImageStripes.maximumTextureDimension)
        #expect(wideDims.height <= ImageStripes.maximumTextureDimension)
    }

    @Test func externalImageCachesHighestResolutionCGImageRepresentation() throws {
        // Finding 13: NSImage with both 1x and 2x NSBitmapImageReps must pick the 2x rep
        // and cache it once on TerminalExternalImage.
        let lowRes = try makeRGBAImage(width: 20, height: 10) { _, _ in (255, 0, 0, 255) }
        let highRes = try makeRGBAImage(width: 40, height: 20) { _, _ in (0, 255, 0, 255) }
        let nsImage = NSImage(size: NSSize(width: 20, height: 10))
        nsImage.addRepresentation(NSBitmapImageRep(cgImage: lowRes))
        nsImage.addRepresentation(NSBitmapImageRep(cgImage: highRes))

        let external = TerminalExternalImage(image: nsImage, column: 0, width: 20, height: 10)
        let cached = try #require(external.cgImage)
        #expect(cached.width == 40)
        #expect(cached.height == 20)
        let snap1 = SnapshotImage(external: external)
        let snap2 = SnapshotImage(external: external)
        #expect(snap1.cgImage === cached)
        #expect(snap2.cgImage === cached)
    }

    @Test @MainActor func windowlessViewsUseBackingScaleFactorForImageScale() {
        let view = TerminalView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        #expect(view.getImageScale() == view.backingScaleFactor())

        let renderView = TerminalRenderView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        #expect(renderView.getImageScale() == renderView.backingScaleFactor())
    }

    @Test @MainActor func insertImagePreservesAspectFitAndPartialLastRowEndToEnd() throws {
        let view = TerminalView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        let cellHeight = view.cellDimension.height
        let scale = view.getImageScale()
        // 200x100 image (left red, right blue) into an explicit 100x100 pt box with preserveAspectRatio=true.
        let source = try makeRGBAImage(width: 200, height: 100) { x, _ in
            x < 100 ? (255, 0, 0, 255) : (0, 0, 255, 255)
        }
        let nsImage = NSImage(cgImage: source, size: NSSize(width: 200, height: 100))
        view.insertImage(
            nsImage,
            terminal: view.terminal,
            width: .pixels(100),
            height: .pixels(100),
            preserveAspectRatio: true)

        let expectedRows = Int(ceil(100.0 / cellHeight))
        #expect(view.terminal.buffer.y == expectedRows)

        let attached = (0..<expectedRows).compactMap { row -> TerminalView.AppleImage? in
            view.terminal.buffer.lines[row].images?.first as? TerminalView.AppleImage
        }
        #expect(!attached.isEmpty)
        for stripe in attached {
            #expect(stripe.size.width == CGFloat(stripe.image.width) / scale)
            #expect(stripe.size.height == CGFloat(stripe.image.height) / scale)
            #expect(stripe.image.width == Int(ceil(100.0 * scale)))
        }
    }

}
#endif
