#if os(macOS)
import AppKit
import Foundation
import Metal
import Testing

@testable import SwiftTerm

@MainActor
@Suite(.serialized)
struct KittyRendererTests {
    private func send(
        _ view: TerminalView,
        control: String,
        payload: [UInt8] = []
    ) {
        let encoded = Data(payload).base64EncodedString()
        view.feed(text: "\u{1b}_G\(control);\(encoded)\u{1b}\\")
    }

    private func makeView() -> TerminalView {
        let view = TerminalView(frame: NSRect(x: 0, y: 0, width: 240, height: 120))
        view.setFrameSize(NSSize(
            width: view.cellDimension.width * 10,
            height: view.cellDimension.height * 4))
        return view
    }

    private func render(_ view: TerminalView) throws -> NSBitmapImageRep {
        view.frameTick()
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return bitmap
    }

    private func count(
        _ bitmap: NSBitmapImageRep,
        red: ClosedRange<CGFloat>,
        green: ClosedRange<CGFloat>,
        blue: ClosedRange<CGFloat>
    ) -> Int {
        var result = 0
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else {
                    continue
                }
                if red.contains(color.redComponent),
                   green.contains(color.greenComponent),
                   blue.contains(color.blueComponent) {
                    result += 1
                }
            }
        }
        return result
    }

    @Test func sourceClippingAndZOrderReachCpuRenderer() throws {
        let clipping = makeView()
        send(clipping,
             control: "a=T,f=32,s=2,v=1,i=1,x=1,w=1,c=1,r=1,C=1",
             payload: [255, 0, 0, 255, 0, 255, 0, 255])
        let clipped = try render(clipping)
        #expect(count(clipped, red: 0...0.2, green: 0.8...1, blue: 0...0.2) > 20)
        #expect(count(clipped, red: 0.8...1, green: 0...0.2, blue: 0...0.2) == 0)

        let layering = makeView()
        send(layering, control: "a=T,f=32,s=1,v=1,i=1,c=1,r=1,z=-1,C=1",
             payload: [255, 0, 0, 255])
        send(layering, control: "a=T,f=32,s=1,v=1,i=2,c=1,r=1,z=1,C=1",
             payload: [0, 255, 0, 255])
        let layered = try render(layering)
        #expect(count(layered, red: 0...0.2, green: 0.8...1, blue: 0...0.2) > 20)
        #expect(count(layered, red: 0.8...1, green: 0...0.2, blue: 0...0.2) == 0)
    }

    @Test func backgroundZIndexBoundaryReachesCpuRenderer() throws {
        #expect(KittyGraphicsRenderLayer(zIndex: -1_073_741_825) == .belowBackground)
        #expect(KittyGraphicsRenderLayer(zIndex: -1_073_741_824) == .belowText)
        #expect(KittyGraphicsRenderLayer(zIndex: -1) == .belowText)
        #expect(KittyGraphicsRenderLayer(zIndex: 0) == .aboveText)

        let belowBackground = makeView()
        belowBackground.feed(text: "\u{1b}[48;2;0;0;255m \u{1b}[0m\u{1b}[H")
        send(belowBackground,
             control: "a=T,f=32,s=1,v=1,i=1,c=1,r=1,z=-1073741825,C=1",
             payload: [255, 0, 0, 255])
        let backgroundWins = try render(belowBackground)
        #expect(count(backgroundWins, red: 0.8...1, green: 0...0.2, blue: 0...0.2) == 0)
        #expect(count(backgroundWins, red: 0...0.2, green: 0...0.2, blue: 0.4...1) > 20)

        let belowText = makeView()
        belowText.feed(text: "\u{1b}[48;2;0;0;255m \u{1b}[0m\u{1b}[H")
        send(belowText,
             control: "a=T,f=32,s=1,v=1,i=1,c=1,r=1,z=-1073741824,C=1",
             payload: [255, 0, 0, 255])
        let imageWins = try render(belowText)
        #expect(count(imageWins, red: 0.8...1, green: 0...0.2, blue: 0...0.2) > 20)
        #expect(count(imageWins, red: 0...0.2, green: 0...0.2, blue: 0.4...1) == 0)
    }

    @Test func defaultBackgroundDoesNotCoverBelowBackgroundImage() throws {
        let defaultBackground = makeView()
        defaultBackground.nativeBackgroundColor = NSColor(
            calibratedRed: 40.0 / 255,
            green: 44.0 / 255,
            blue: 52.0 / 255,
            alpha: 1)
        send(defaultBackground,
             control: "a=T,f=32,s=1,v=1,i=1,c=1,r=1,z=-1073741825,C=1",
             payload: [255, 0, 0, 255])
        let visibleImage = try render(defaultBackground)
        #expect(count(visibleImage, red: 0.8...1, green: 0...0.2, blue: 0...0.2) > 20)

        let explicitBackground = makeView()
        explicitBackground.nativeBackgroundColor = NSColor(
            srgbRed: 40.0 / 255,
            green: 44.0 / 255,
            blue: 52.0 / 255,
            alpha: 1)
        explicitBackground.feed(text: "\u{1b}[48;2;40;44;52m \u{1b}[0m\u{1b}[H")
        send(explicitBackground,
             control: "a=T,f=32,s=1,v=1,i=1,c=1,r=1,z=-1073741825,C=1",
             payload: [255, 0, 0, 255])
        let coveredImage = try render(explicitBackground)
        #expect(count(coveredImage, red: 0.8...1, green: 0...0.2, blue: 0...0.2) == 0)
    }

    @Test func unicodePlaceholderAndAnimationUseCurrentCoreFrame() throws {
        let placeholder = makeView()
        send(placeholder, control: "a=T,f=32,s=1,v=1,i=1,c=1,r=1,U=1,C=1",
             payload: [0, 0, 255, 255])
        placeholder.feed(text: "\u{1b}[38;2;0;0;1m\u{10eeee}")
        let placeholderPixels = try render(placeholder)
        #expect(count(placeholderPixels, red: 0...0.2, green: 0...0.2, blue: 0.8...1) > 20)

        let animation = makeView()
        send(animation, control: "a=T,f=32,s=1,v=1,i=1,c=1,r=1,C=1",
             payload: [255, 0, 0, 255])
        send(animation, control: "a=f,f=32,s=1,v=1,i=1,X=1",
             payload: [0, 255, 0, 255])
        let first = try render(animation)
        #expect(count(first, red: 0.8...1, green: 0...0.2, blue: 0...0.2) > 20)

        send(animation, control: "a=a,i=1,c=2")
        let second = try render(animation)
        #expect(count(second, red: 0...0.2, green: 0.8...1, blue: 0...0.2) > 20)
    }

    @Test func placementCropsAreReusedBetweenRepaints() throws {
        let view = makeView()
        send(view, control: "a=T,f=32,s=2,v=1,i=1,c=1,r=1,C=1",
             payload: [255, 0, 0, 255, 0, 0, 255, 255])
        _ = try render(view)
        let afterFirst = view.kittyPlacementImageCache.withLock { $0 }
        #expect(afterFirst.count == 1)

        // A repaint that changes nothing must reuse the bitmap. Building it
        // copies the visible pixels and makes a new image, which is far too
        // expensive to repeat for every frame.
        _ = try render(view)
        let afterSecond = view.kittyPlacementImageCache.withLock { $0 }
        #expect(afterSecond.count == 1)
        let firstImage = try #require(afterFirst.first?.value)
        let secondImage = try #require(afterSecond.first?.value)
        #expect(firstImage === secondImage)

        // New pixels for the placed image invalidate the entry instead.
        send(view, control: "a=f,f=32,s=1,v=1,i=1,X=1", payload: [0, 255, 0, 255])
        send(view, control: "a=a,i=1,c=2")
        _ = try render(view)
        let afterFrameChange = view.kittyPlacementImageCache.withLock { $0 }
        #expect(afterFrameChange.count == 1)
        #expect(afterFrameChange.first?.key != afterFirst.first?.key)

        // Deleting the placement empties the cache rather than keeping the
        // bitmap for a placement that no longer exists.
        view.feed(text: "\u{1b}_Ga=d,d=I,i=1\u{1b}\\")
        _ = try render(view)
        #expect(view.kittyPlacementImageCache.withLock { $0 }.isEmpty)
    }

    @Test func metalVirtualPlacementGeometryAppliesSourceCrop() throws {
        let geometry = try #require(MetalTerminalRenderer.kittyVirtualImageGeometry(
            source: KittyGraphicsPixelRect(x: 1, y: 0, width: 1, height: 1),
            imageWidth: 2,
            imageHeight: 1,
            placementRect: CGRect(x: 0, y: 0, width: 20, height: 20),
            cellRect: CGRect(x: 0, y: 0, width: 20, height: 20),
            scale: 1))

        #expect(geometry.imageRect == CGRect(x: 0, y: 0, width: 20, height: 20))
        #expect(geometry.visibleRect == geometry.imageRect)
        #expect(abs(geometry.uvRect.minX - 0.5) < 0.000_001)
        #expect(abs(geometry.uvRect.width - 0.5) < 0.000_001)
        #expect(abs(geometry.uvRect.minY) < 0.000_001)
        #expect(abs(geometry.uvRect.height - 1) < 0.000_001)

        let verticalCrop = try #require(MetalTerminalRenderer.kittyVirtualImageGeometry(
            source: KittyGraphicsPixelRect(x: 0, y: 1, width: 1, height: 1),
            imageWidth: 1,
            imageHeight: 4,
            placementRect: CGRect(x: 0, y: 0, width: 20, height: 20),
            cellRect: CGRect(x: 0, y: 0, width: 20, height: 20),
            scale: 1))
        #expect(abs(verticalCrop.uvRect.minY - 0.25) < 0.000_001)
        #expect(abs(verticalCrop.uvRect.height - 0.25) < 0.000_001)

        // Top half of a Y-up placement rect maps to smaller top-left V than the bottom half.
        let topCell = try #require(MetalTerminalRenderer.kittyVirtualImageGeometry(
            source: KittyGraphicsPixelRect(x: 0, y: 1, width: 1, height: 2),
            imageWidth: 1,
            imageHeight: 4,
            placementRect: CGRect(x: 0, y: 0, width: 20, height: 40),
            cellRect: CGRect(x: 0, y: 20, width: 20, height: 20),
            scale: 1))
        let bottomCell = try #require(MetalTerminalRenderer.kittyVirtualImageGeometry(
            source: KittyGraphicsPixelRect(x: 0, y: 1, width: 1, height: 2),
            imageWidth: 1,
            imageHeight: 4,
            placementRect: CGRect(x: 0, y: 0, width: 20, height: 40),
            cellRect: CGRect(x: 0, y: 0, width: 20, height: 20),
            scale: 1))
        #expect(abs(topCell.uvRect.minY - 0.25) < 0.000_001)
        #expect(abs(topCell.uvRect.maxY - 0.5) < 0.000_001)
        #expect(abs(bottomCell.uvRect.minY - 0.5) < 0.000_001)
        #expect(abs(bottomCell.uvRect.maxY - 0.75) < 0.000_001)
    }

    private func collectPremultipliedKittyStrips(
        bytes: [UInt8],
        width: Int,
        height: Int
    ) -> (pixels: [UInt8], strips: [(row: Int, rowCount: Int)]) {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        var strips: [(row: Int, rowCount: Int)] = []
        MetalTerminalRenderer.forEachPremultipliedKittyStrip(
            bytes: bytes,
            width: width,
            height: height
        ) { row, rowCount, baseAddress, bytesPerRow in
            #expect(bytesPerRow == width * 4)
            strips.append((row, rowCount))
            let byteCount = rowCount * bytesPerRow
            let slice = UnsafeBufferPointer(
                start: baseAddress.assumingMemoryBound(to: UInt8.self),
                count: byteCount)
            let startOffset = row * bytesPerRow
            pixels.replaceSubrange(startOffset..<(startOffset + byteCount), with: slice)
        }
        return (pixels, strips)
    }

    @Test func metalKittyTextureUploadPremultipliesStraightAlphaInStrips() {
        let spot = collectPremultipliedKittyStrips(
            bytes: [
                255, 64, 0, 128,
                10, 20, 30, 0,
                1, 2, 3, 255
            ],
            width: 3,
            height: 1)
        #expect(spot.strips.count == 1)
        #expect(spot.strips[0].row == 0)
        #expect(spot.strips[0].rowCount == 1)
        #expect(spot.pixels == [
            128, 32, 0, 128,
            0, 0, 0, 0,
            1, 2, 3, 255
        ])

        // Exhaustively verify all 256x256 (channel, alpha) pairs across 4 strips of 64 rows.
        let width = 256
        let height = 256
        var input = [UInt8](repeating: 0, count: width * height * 4)
        var expected = [UInt8](repeating: 0, count: width * height * 4)
        for alpha in 0..<256 {
            for channel in 0..<256 {
                let offset = (alpha * width + channel) * 4
                let c = UInt8(channel)
                let a = UInt8(alpha)
                let g = UInt8(255 - channel)
                let b = UInt8((channel &* 3) & 255)
                input[offset] = c
                input[offset + 1] = g
                input[offset + 2] = b
                input[offset + 3] = a
                expected[offset] = UInt8((Int(c) * alpha + 127) / 255)
                expected[offset + 1] = UInt8((Int(g) * alpha + 127) / 255)
                expected[offset + 2] = UInt8((Int(b) * alpha + 127) / 255)
                expected[offset + 3] = a
            }
        }
        let exhaustive = collectPremultipliedKittyStrips(bytes: input, width: width, height: height)
        #expect(exhaustive.strips.count == 4)
        #expect(exhaustive.strips[0] == (0, 64))
        #expect(exhaustive.strips[1] == (64, 64))
        #expect(exhaustive.strips[2] == (128, 64))
        #expect(exhaustive.strips[3] == (192, 64))
        #expect(exhaustive.pixels == expected)

        // Verify non-multiple-of-64 heights preserve strip boundaries and top-first row order.
        for testHeight in [1, 63, 64, 65, 130] {
            let testWidth = 5
            var src = [UInt8](repeating: 0, count: testWidth * testHeight * 4)
            var want = [UInt8](repeating: 0, count: testWidth * testHeight * 4)
            for y in 0..<testHeight {
                for x in 0..<testWidth {
                    let offset = (y * testWidth + x) * 4
                    let r = UInt8((y * 7 + x) & 255)
                    let g = UInt8((y * 3 + x * 11) & 255)
                    let b = UInt8((y + x * 19) & 255)
                    let a = UInt8((y * 5 + x * 17) & 255)
                    src[offset] = r
                    src[offset + 1] = g
                    src[offset + 2] = b
                    src[offset + 3] = a
                    want[offset] = UInt8((Int(r) * Int(a) + 127) / 255)
                    want[offset + 1] = UInt8((Int(g) * Int(a) + 127) / 255)
                    want[offset + 2] = UInt8((Int(b) * Int(a) + 127) / 255)
                    want[offset + 3] = a
                }
            }
            let result = collectPremultipliedKittyStrips(bytes: src, width: testWidth, height: testHeight)
            let expectedStrips = (testHeight + MetalTerminalRenderer.kittyUploadStripRows - 1) / MetalTerminalRenderer.kittyUploadStripRows
            #expect(result.strips.count == expectedStrips)
            #expect(result.strips.reduce(0) { $0 + $1.rowCount } == testHeight)
            #expect(result.pixels == want)
        }
    }

    private func renderMetal(_ view: TerminalView) throws -> (bytes: [UInt8], width: Int, height: Int, scale: CGFloat)? {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        view.frameTick()
        let scale = view.metalRenderingScaleFactor()
        let width = Int((view.bounds.width * scale).rounded())
        let height = Int((view.bounds.height * scale).rounded())
        let layerView = TerminalMetalLayerView(frame: view.bounds)
        layerView.renderDevice = device
        layerView.metalLayer.framebufferOnly = false
        layerView.renderContentsScale = scale
        layerView.renderDrawableSize = CGSize(width: width, height: height)
        let renderer = try MetalTerminalRenderer(target: layerView)
        renderer.waitForCompletionAfterCommit = true
        renderer.capturesRenderedTexture = true
        #expect(view.renderSnapshotForMetal(renderer: renderer, target: layerView))
        let texture = try #require(renderer.lastRenderedTexture)
        #expect(texture.width > 0 && texture.height > 0)
        let bytesPerRow = texture.width * 4
        var bytes = [UInt8](repeating: 0, count: bytesPerRow * texture.height)
        bytes.withUnsafeMutableBytes { raw in
            texture.getBytes(raw.baseAddress!,
                             bytesPerRow: bytesPerRow,
                             from: MTLRegionMake2D(0, 0, texture.width, texture.height),
                             mipmapLevel: 0)
        }
        return (bytes, texture.width, texture.height, scale)
    }

    private func firstRedRow(in bitmap: NSBitmapImageRep, maxX: Int) -> Int? {
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<min(maxX, bitmap.pixelsWide) {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else {
                    continue
                }
                if color.redComponent > 0.8 && color.greenComponent < 0.2 && color.blueComponent < 0.2 {
                    return y
                }
            }
        }
        return nil
    }

    private func lastRedRow(in bitmap: NSBitmapImageRep, maxX: Int) -> Int? {
        for y in stride(from: bitmap.pixelsHigh - 1, through: 0, by: -1) {
            for x in 0..<min(maxX, bitmap.pixelsWide) {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else {
                    continue
                }
                if color.redComponent > 0.8 && color.greenComponent < 0.2 && color.blueComponent < 0.2 {
                    return y
                }
            }
        }
        return nil
    }

    private func firstRedRow(in bgra: [UInt8], width: Int, height: Int, maxX: Int) -> Int? {
        for y in 0..<height {
            for x in 0..<min(maxX, width) {
                let idx = (y * width + x) * 4
                let b = bgra[idx]
                let g = bgra[idx + 1]
                let r = bgra[idx + 2]
                if r > 200 && g < 50 && b < 50 {
                    return y
                }
            }
        }
        return nil
    }

    private func lastRedRow(in bgra: [UInt8], width: Int, height: Int, maxX: Int) -> Int? {
        for y in stride(from: height - 1, through: 0, by: -1) {
            for x in 0..<min(maxX, width) {
                let idx = (y * width + x) * 4
                let b = bgra[idx]
                let g = bgra[idx + 1]
                let r = bgra[idx + 2]
                if r > 200 && g < 50 && b < 50 {
                    return y
                }
            }
        }
        return nil
    }

    @Test func nonVirtualKittyYOffsetShiftsTopRowDownByExactOffset() throws {
        let view = makeView()
        view.nativeBackgroundColor = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        view.feed(text: "\u{1b}[?25l")
        let yOffset = 7
        send(view, control: "a=T,f=32,s=1,v=1,i=1,c=2,r=2,Y=\(yOffset),C=1",
             payload: [255, 0, 0, 255])

        // CoreGraphics exact top & bottom row check (verifies 1x shift, not 0x or 2x)
        let bitmap = try render(view)
        let cgScale = CGFloat(bitmap.pixelsHigh) / view.bounds.height
        let expectedCgTopRow = Int((CGFloat(yOffset) / view.getImageScale() * cgScale).rounded())
        let expectedCgBottomRow = Int((view.cellDimension.height * 2 * cgScale).rounded()) - 1
        let cgCellWidthPx = Int((view.cellDimension.width * cgScale).rounded())
        let cgTopRow = try #require(firstRedRow(in: bitmap, maxX: cgCellWidthPx))
        let cgBottomRow = try #require(lastRedRow(in: bitmap, maxX: cgCellWidthPx))
        #expect(cgTopRow == expectedCgTopRow)
        #expect(cgBottomRow == expectedCgBottomRow)

        // Metal exact top & bottom row check
        if let metal = try renderMetal(view) {
            let expectedMetalTopRow = Int((CGFloat(yOffset) / view.getImageScale() * metal.scale).rounded())
            let expectedMetalBottomRow = Int((view.cellDimension.height * 2 * metal.scale).rounded()) - 1
            let metalCellWidthPx = Int((view.cellDimension.width * metal.scale).rounded())
            let metalTopRow = try #require(firstRedRow(
                in: metal.bytes, width: metal.width, height: metal.height, maxX: metalCellWidthPx))
            let metalBottomRow = try #require(lastRedRow(
                in: metal.bytes, width: metal.width, height: metal.height, maxX: metalCellWidthPx))
            #expect(metalTopRow == expectedMetalTopRow)
            #expect(metalBottomRow == expectedMetalBottomRow)
        }
    }

    @Test func virtualKittyYOffsetShiftsTopRowDownByExactOffset() throws {
        let view = makeView()
        view.nativeBackgroundColor = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        view.feed(text: "\u{1b}[?25l")
        let yOffset = 7
        // Use a tall 1x8 source image so aspect-fit fills the full vertical height
        // of the 2x2 placement rect with no vertical letterboxing.
        let tallRed: [UInt8] = Array(repeating: [UInt8(255), UInt8(0), UInt8(0), UInt8(255)], count: 8).flatMap { $0 }
        send(view, control: "a=T,f=32,s=1,v=8,i=1,c=2,r=2,Y=\(yOffset),U=1,C=1",
             payload: tallRed)
        view.feed(text: "\u{1b}[38;2;0;0;1m\u{10eeee}\u{10eeee}\r\n\u{10eeee}\u{10eeee}")

        let bitmap = try render(view)
        let cgScale = CGFloat(bitmap.pixelsHigh) / view.bounds.height
        let expectedCgTopRow = Int((CGFloat(yOffset) / view.getImageScale() * cgScale).rounded())
        let cgSpanWidthPx = Int((view.cellDimension.width * 2 * cgScale).rounded())
        let cgTopRow = try #require(firstRedRow(in: bitmap, maxX: cgSpanWidthPx))
        #expect(cgTopRow == expectedCgTopRow)

        if let metal = try renderMetal(view) {
            let expectedMetalTopRow = Int((CGFloat(yOffset) / view.getImageScale() * metal.scale).rounded())
            let metalSpanWidthPx = Int((view.cellDimension.width * 2 * metal.scale).rounded())
            let metalTopRow = try #require(firstRedRow(
                in: metal.bytes, width: metal.width, height: metal.height, maxX: metalSpanWidthPx))
            #expect(metalTopRow == expectedMetalTopRow)
        }
    }

    @Test func metalStraightAlphaSnapshotImageBlendsIdenticallyToPremultiplied() throws {
        // Straight-alpha 8x8 RGBA: (255, 0, 0, 128)
        let straightPixels: [UInt8] = Array(repeating: [UInt8(255), UInt8(0), UInt8(0), UInt8(128)], count: 64).flatMap { $0 }
        let premulPixels: [UInt8] = Array(repeating: [UInt8(128), UInt8(0), UInt8(0), UInt8(128)], count: 64).flatMap { $0 }

        func makeCGImage(bytes: [UInt8], alphaInfo: CGImageAlphaInfo) throws -> CGImage {
            let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
            return try #require(CGImage(
                width: 8,
                height: 8,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: 32,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: alphaInfo.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent))
        }

        let straightCG = try makeCGImage(bytes: straightPixels, alphaInfo: .last)
        let premulCG = try makeCGImage(bytes: premulPixels, alphaInfo: .premultipliedLast)

        let converted = MetalTerminalRenderer.premultiplyStraightAlphaIfNeeded(straightCG)
        #expect(converted.alphaInfo == CGImageAlphaInfo.premultipliedLast)

        func makeViewWithImage(_ cgImage: CGImage) -> TerminalView {
            let view = makeView()
            view.nativeBackgroundColor = NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
            let attached = TerminalView.AppleImage(image: cgImage, size: CGSize(width: 8, height: 8), onCol: 0)
            view.terminal.buffer.attachImage(attached, toLineAt: view.terminal.buffer.yBase)
            return view
        }

        let straightView = makeViewWithImage(straightCG)
        let premulView = makeViewWithImage(premulCG)
        guard let straightMetal = try renderMetal(straightView),
              let premulMetal = try renderMetal(premulView) else {
            return
        }
        #expect(straightMetal.bytes.count == premulMetal.bytes.count)
        // Sample the middle of the 8x8 image drawn at row 0, col 0.
        let sampleX = Int((4 * straightMetal.scale).rounded())
        let sampleY = Int((4 * straightMetal.scale).rounded())
        let idx = (sampleY * straightMetal.width + sampleX) * 4
        // Blended 50% red (255,0,0,128) over opaque blue (0,0,255,255) -> BGRA approx (127, 0, 128, 255).
        // Un-premultiplied straight alpha would have produced red ~255 instead of ~128!
        let rStraight = Int(straightMetal.bytes[idx + 2])
        let rPremul = Int(premulMetal.bytes[idx + 2])
        #expect(abs(rStraight - rPremul) <= 2)
        #expect(rStraight >= 110 && rStraight <= 145)
    }

    @Test func nativeSizeKittyPlacementDrawsExactPixelsWithoutStretchingToCells() throws {
        let view = makeView()
        view.nativeBackgroundColor = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        // Hide the cursor so the cell (0,0) caret border does not cover the top rows of the 6x6 image.
        view.feed(text: "\u{1b}[?25l")
        // Native 6x6 red image with neither c= nor r=. Cell size is much larger than 6x6 pixels,
        // so without pixelWidth/pixelHeight it would stretch across the entire cell.
        let red6x6: [UInt8] = Array(repeating: [UInt8(255), UInt8(0), UInt8(0), UInt8(255)], count: 36).flatMap { $0 }
        send(view, control: "a=T,f=32,s=6,v=6,i=1,C=1", payload: red6x6)

        let bitmap = try render(view)
        let cgScale = CGFloat(bitmap.pixelsHigh) / view.bounds.height
        let expectedPx = Int((6.0 / view.backingScaleFactor() * cgScale).rounded())
        let cgTop = try #require(firstRedRow(in: bitmap, maxX: bitmap.pixelsWide))
        let cgBottom = try #require(lastRedRow(in: bitmap, maxX: bitmap.pixelsWide))
        #expect(cgTop == 0)
        #expect((cgBottom - cgTop + 1) == expectedPx)

        if let metal = try renderMetal(view) {
            let expectedMetalPx = Int((6.0 / view.backingScaleFactor() * metal.scale).rounded())
            let metalTop = try #require(firstRedRow(in: metal.bytes, width: metal.width, height: metal.height, maxX: metal.width))
            let metalBottom = try #require(lastRedRow(in: metal.bytes, width: metal.width, height: metal.height, maxX: metal.width))
            #expect(metalTop == 0)
            #expect((metalBottom - metalTop + 1) == expectedMetalPx)
        }
    }

    @Test func metalScaleFactorOverrideDoesNotChangeKittyDestinationPointSize() throws {
        // Finding 6: setting metalScaleFactorOverride must not distort Kitty placement size.
        let view = makeView()
        view.nativeBackgroundColor = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        view.feed(text: "\u{1b}[?25l")
        let backing = view.backingScaleFactor()
        let cellH = Int(round(view.cellDimension.height * backing))
        let cellW = Int(round(view.cellDimension.width * backing))
        let targetH = max(4, cellH / 2)
        let targetW = max(4, cellW / 2)
        let red: [UInt8] = Array(repeating: [UInt8(255), UInt8(0), UInt8(0), UInt8(255)], count: targetW * targetH).flatMap { $0 }
        send(view, control: "a=T,f=32,s=\(targetW),v=\(targetH),i=1,C=1", payload: red)

        // Override Metal rendering scale to 1 (different from 2x backing scale on Retina).
        view.metalScaleFactorOverride = 1
        if let metal = try renderMetal(view) {
            let expectedMetalPx = Int((CGFloat(targetH) / backing * metal.scale).rounded())
            let metalTop = try #require(firstRedRow(in: metal.bytes, width: metal.width, height: metal.height, maxX: metal.width))
            let metalBottom = try #require(lastRedRow(in: metal.bytes, width: metal.width, height: metal.height, maxX: metal.width))
            #expect(metalTop == 0)
            #expect(abs((metalBottom - metalTop + 1) - expectedMetalPx) <= 1)
        }
    }

    @Test func terminalRenderViewScalesKittyPixelsBySourceSnapshotCellSize() throws {
        // Finding 7: TerminalRenderView must convert Kitty protocol pixels using the
        // source snapshot's cellWidth/cellHeight rather than only the local backing scale.
        @MainActor
        final class StaticKittyFrameSource: TerminalExternalFrameSource {
            var frame: TerminalExternalFrame
            let store = TerminalRowStore()
            init(frame: TerminalExternalFrame) { self.frame = frame }
            func withFrame(_ body: (TerminalExternalFrame, TerminalRowStore, (Int) -> BufferLine?) -> Void) {
                body(frame, store) { _ in self.store.makeLine(columns: self.frame.columns) }
            }
        }

        let renderView = TerminalRenderView(frame: NSRect(x: 0, y: 0, width: 240, height: 120))
        renderView.nativeBackgroundColor = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        renderView.setFrameSize(NSSize(
            width: renderView.cellDimension.width * 10,
            height: renderView.cellDimension.height * 4))

        // Source terminal has huge 100x200 protocol cell pixels; placement is 50x100 px
        // (exactly half of one cell in width and height).
        let image = KittyGraphicsRenderImage(
            imageId: 1, imageNumber: nil, width: 2, height: 2,
            rgba: [255, 0, 0, 255, 255, 0, 0, 255, 255, 0, 0, 255, 255, 0, 0, 255],
            contentGeneration: 1)
        let placement = KittyGraphicsRenderPlacement(
            token: 1, placementId: 1, imageId: 1,
            visibleSource: KittyGraphicsPixelRect(x: 0, y: 0, width: 2, height: 2),
            geometry: KittyGraphicsCellGeometry(column: 0, row: 0, columns: 1, rows: 1),
            pixelOffsetX: 0, pixelOffsetY: 0,
            pixelWidth: 50, pixelHeight: 100,
            zIndex: 0, isVirtual: false, insertionOrder: 1)
        let kitty = KittyGraphicsRenderSnapshot(
            storageGeneration: 1,
            imagesById: [1: image],
            placements: [placement],
            cellWidth: 100,
            cellHeight: 200)
        var frame = TerminalExternalFrame(
            columns: 10, rows: 4, topLine: 0,
            cursorLine: 0, cursorColumn: 0, cursorVisible: false,
            cursorStyle: .steadyBlock, isAlternateBuffer: false,
            palette: [], selection: nil)
        frame.kitty = kitty
        let source = StaticKittyFrameSource(frame: frame)
        renderView.frameSource = source
        renderView.frameTick()

        let bitmap = try #require(renderView.bitmapImageRepForCachingDisplay(in: renderView.bounds))
        renderView.cacheDisplay(in: renderView.bounds, to: bitmap)
        let cgScale = CGFloat(bitmap.pixelsHigh) / renderView.bounds.height
        let expectedHeightPx = Int((renderView.cellDimension.height * 0.5 * cgScale).rounded())
        let cgTop = try #require(firstRedRow(in: bitmap, maxX: bitmap.pixelsWide))
        let cgBottom = try #require(lastRedRow(in: bitmap, maxX: bitmap.pixelsWide))
        #expect(cgTop == 0)
        #expect(abs((cgBottom - cgTop + 1) - expectedHeightPx) <= 1)
    }

    private func colorRowBounds(
        in bgra: [UInt8],
        width: Int,
        height: Int,
        maxX: Int,
        matches: (_ r: UInt8, _ g: UInt8, _ b: UInt8) -> Bool
    ) -> (first: Int, last: Int)? {
        var first: Int?
        var last: Int?
        let xLimit = min(maxX, width)
        for y in 0..<height {
            for x in 0..<xLimit {
                let idx = (y * width + x) * 4
                let b = bgra[idx]
                let g = bgra[idx + 1]
                let r = bgra[idx + 2]
                if matches(r, g, b) {
                    if first == nil {
                        first = y
                    }
                    last = y
                    break
                }
            }
        }
        guard let first, let last else {
            return nil
        }
        return (first, last)
    }

    @Test func metalDirectKittyPlacementOrientationDrawsTopRowAboveBottomRow() throws {
        let view = makeView()
        view.nativeBackgroundColor = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        view.feed(text: "\u{1b}[?25l")
        send(
            view,
            control: "a=T,f=32,s=1,v=2,i=1,c=2,r=2,C=1",
            payload: [
                255, 0, 0, 255,
                0, 0, 255, 255
            ])

        guard let metal = try renderMetal(view) else {
            return
        }
        let maxX = Int((view.cellDimension.width * 2 * metal.scale).rounded())
        let red = try #require(colorRowBounds(in: metal.bytes, width: metal.width, height: metal.height, maxX: maxX) { r, g, b in
            r > 200 && g < 50 && b < 50
        })
        let blue = try #require(colorRowBounds(in: metal.bytes, width: metal.width, height: metal.height, maxX: maxX) { r, g, b in
            r < 50 && g < 50 && b > 200
        })
        #expect(red.first == 0)
        #expect(red.last < blue.first)
    }

    @Test func metalDirectKittyPlacementVerticalSourceCropOrientation() throws {
        let view = makeView()
        view.nativeBackgroundColor = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        view.feed(text: "\u{1b}[?25l")
        send(
            view,
            control: "a=T,f=32,s=1,v=4,i=1,y=1,h=2,c=2,r=2,C=1",
            payload: [
                255, 0, 0, 255,
                0, 255, 0, 255,
                0, 0, 255, 255,
                255, 255, 0, 255
            ])

        guard let metal = try renderMetal(view) else {
            return
        }
        let maxX = Int((view.cellDimension.width * 2 * metal.scale).rounded())
        let red = colorRowBounds(in: metal.bytes, width: metal.width, height: metal.height, maxX: maxX) { r, g, b in
            r > 200 && g < 50 && b < 50
        }
        let yellow = colorRowBounds(in: metal.bytes, width: metal.width, height: metal.height, maxX: maxX) { r, g, b in
            r > 200 && g > 200 && b < 50
        }
        let green = try #require(colorRowBounds(in: metal.bytes, width: metal.width, height: metal.height, maxX: maxX) { r, g, b in
            r < 50 && g > 200 && b < 50
        })
        let blue = try #require(colorRowBounds(in: metal.bytes, width: metal.width, height: metal.height, maxX: maxX) { r, g, b in
            r < 50 && g < 50 && b > 200
        })
        let cellH = Int((view.cellDimension.height * metal.scale).rounded())
        #expect(red == nil)
        #expect(yellow == nil)
        // Linear filtering blends the top crop boundary against row 0; pure green
        // begins inside row 0 and stays strictly above blue in row 1.
        #expect(green.first < cellH)
        #expect(green.last < blue.first)
        #expect(blue.last >= cellH)
    }

    @Test func metalVirtualKittyPlacementOrientationDrawsTopRowAboveBottomRow() throws {
        let view = makeView()
        view.nativeBackgroundColor = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        view.feed(text: "\u{1b}[?25l")
        let topRed = Array(repeating: [UInt8(255), UInt8(0), UInt8(0), UInt8(255)], count: 4).flatMap { $0 }
        let bottomBlue = Array(repeating: [UInt8(0), UInt8(0), UInt8(255), UInt8(255)], count: 4).flatMap { $0 }
        send(
            view,
            control: "a=T,f=32,s=1,v=8,i=1,c=2,r=2,U=1,C=1",
            payload: topRed + bottomBlue)
        view.feed(text: "\u{1b}[38;2;0;0;1m\u{10eeee}\u{0305}\u{10eeee}\r\n\u{10eeee}\u{030d}\u{10eeee}")

        guard let metal = try renderMetal(view) else {
            return
        }
        let maxX = Int((view.cellDimension.width * 2 * metal.scale).rounded())
        let red = try #require(colorRowBounds(in: metal.bytes, width: metal.width, height: metal.height, maxX: maxX) { r, g, b in
            r > 200 && g < 50 && b < 50
        })
        let blue = try #require(colorRowBounds(in: metal.bytes, width: metal.width, height: metal.height, maxX: maxX) { r, g, b in
            r < 50 && g < 50 && b > 200
        })
        #expect(red.first == 0)
        #expect(red.last < blue.first)
    }

    @Test func metalDecDoubleHeightKittyPlacementOrientation() throws {
        let view = makeView()
        view.nativeBackgroundColor = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        view.feed(text: "\u{1b}[?25l")
        // Row 0 is DEC double-height top (ESC#3); row 1 is DEC double-height bottom (ESC#4).
        view.feed(text: "\u{1b}#3\r\n\u{1b}#4")
        view.feed(text: "\u{1b}[1;1H")
        send(
            view,
            control: "a=T,f=32,s=1,v=2,i=1,c=1,r=1,C=1",
            payload: [
                255, 0, 0, 255,
                0, 0, 255, 255
            ])
        view.feed(text: "\u{1b}[2;1H")
        send(
            view,
            control: "a=p,i=1,p=2,c=1,r=1,C=1")

        guard let metal = try renderMetal(view) else {
            return
        }
        let cellH = Int((view.cellDimension.height * metal.scale).rounded())
        let maxX = Int((view.cellDimension.width * 2 * metal.scale).rounded())
        // Row 0 (.doubledTop) clips to the top half of the 2x-scaled image (red).
        // Row 1 (.doubledDown) clips to the bottom half of the 2x-scaled image (blue).
        let red = try #require(colorRowBounds(in: metal.bytes, width: metal.width, height: metal.height, maxX: maxX) { r, g, b in
            r > 200 && g < 50 && b < 50
        })
        let blue = try #require(colorRowBounds(in: metal.bytes, width: metal.width, height: metal.height, maxX: maxX) { r, g, b in
            r < 50 && g < 50 && b > 200
        })
        #expect(red.first == 0)
        #expect(red.last < cellH)
        #expect(blue.first >= cellH)
        #expect(blue.last < cellH * 2)
    }

    @MainActor
    private final class SingleRendererHarness {
        let view: TerminalView
        let target: TerminalMetalLayerView
        let renderer: MetalTerminalRenderer

        init?() throws {
            guard MetalTerminalRenderer.shaderLibraryIsAvailable,
                  let device = MTLCreateSystemDefaultDevice() else {
                return nil
            }
            let view = TerminalView(frame: NSRect(x: 0, y: 0, width: 240, height: 120))
            view.setFrameSize(NSSize(
                width: view.cellDimension.width * 10,
                height: view.cellDimension.height * 4))
            view.frameDriver.invalidate()
            view.nativeBackgroundColor = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
            view.feed(text: "\u{1b}[?25l")
            let scale = view.metalRenderingScaleFactor()
            let width = Int((view.bounds.width * scale).rounded())
            let height = Int((view.bounds.height * scale).rounded())
            let target = TerminalMetalLayerView(frame: view.bounds)
            target.renderDevice = device
            target.metalLayer.framebufferOnly = false
            target.renderContentsScale = scale
            target.renderDrawableSize = CGSize(width: width, height: height)
            let renderer = try MetalTerminalRenderer(target: target)
            renderer.waitForCompletionAfterCommit = true
            renderer.capturesRenderedTexture = true
            renderer.capturesDrawData = true
            self.view = view
            self.target = target
            self.renderer = renderer
        }

        func renderFrame() throws -> (bytes: [UInt8], width: Int, height: Int, texture: MTLTexture) {
            view.frameTick()
            #expect(view.renderSnapshotForMetal(renderer: renderer, target: target))
            let rendered = try #require(renderer.lastRenderedTexture)
            let drawData = try #require(renderer.lastDrawData)
            let kittyTexture = try #require(Self.firstKittyTexture(in: drawData))
            let bytesPerRow = rendered.width * 4
            var bytes = [UInt8](repeating: 0, count: bytesPerRow * rendered.height)
            bytes.withUnsafeMutableBytes { raw in
                rendered.getBytes(
                    raw.baseAddress!,
                    bytesPerRow: bytesPerRow,
                    from: MTLRegionMake2D(0, 0, rendered.width, rendered.height),
                    mipmapLevel: 0)
            }
            return (bytes, rendered.width, rendered.height, kittyTexture)
        }

        private static func firstKittyTexture(in drawData: DrawData) -> MTLTexture? {
            if let frame = drawData.frame {
                return frame.overImageDraws.first?.texture
                    ?? frame.underImageDraws.first?.texture
                    ?? frame.belowBackgroundImageDraws.first?.texture
                    ?? frame.placeholderImageDraws.first?.texture
            }
            for row in drawData.rows {
                if let texture = row.overImageBuffers.first?.texture
                    ?? row.underImageBuffers.first?.texture
                    ?? row.belowBackgroundImageBuffers.first?.texture
                    ?? row.placeholderImageBuffers.first?.texture {
                    return texture
                }
            }
            return nil
        }
    }

    @Test func metalKittyTextureReusedForSameImageIdWhenDimensionsUnchanged() throws {
        guard let harness = try SingleRendererHarness() else {
            return
        }
        let red2x2: [UInt8] = Array(repeating: [UInt8(255), UInt8(0), UInt8(0), UInt8(255)], count: 4).flatMap { $0 }
        let green2x2: [UInt8] = Array(repeating: [UInt8(0), UInt8(255), UInt8(0), UInt8(255)], count: 4).flatMap { $0 }
        let blue2x2: [UInt8] = Array(repeating: [UInt8(0), UInt8(0), UInt8(255), UInt8(255)], count: 4).flatMap { $0 }

        send(harness.view, control: "a=T,f=32,s=2,v=2,i=1,c=2,r=2,C=1", payload: red2x2)
        let first = try harness.renderFrame()
        #expect(colorRowBounds(in: first.bytes, width: first.width, height: first.height, maxX: first.width) { r, g, b in
            r > 200 && g < 50 && b < 50
        } != nil)

        // Animation frame switch updates contentGeneration at the same dimensions.
        send(harness.view, control: "a=f,f=32,s=2,v=2,i=1,X=1", payload: green2x2)
        send(harness.view, control: "a=a,i=1,c=2")
        let second = try harness.renderFrame()
        #expect(first.texture === second.texture)
        #expect(colorRowBounds(in: second.bytes, width: second.width, height: second.height, maxX: second.width) { r, g, b in
            r < 50 && g > 200 && b < 50
        } != nil)
        #expect(colorRowBounds(in: second.bytes, width: second.width, height: second.height, maxX: second.width) { r, g, b in
            r > 200 && g < 50 && b < 50
        } == nil)

        // Retransmitting the same imageId with the same dimensions also reuses the texture.
        send(harness.view, control: "a=T,f=32,s=2,v=2,i=1,c=2,r=2,C=1", payload: blue2x2)
        let third = try harness.renderFrame()
        #expect(first.texture === third.texture)
        #expect(colorRowBounds(in: third.bytes, width: third.width, height: third.height, maxX: third.width) { r, g, b in
            r < 50 && g < 50 && b > 200
        } != nil)
    }

    @Test func metalKittyTextureReplacedWhenImageDimensionsChange() throws {
        guard let harness = try SingleRendererHarness() else {
            return
        }
        let red2x2: [UInt8] = Array(repeating: [UInt8(255), UInt8(0), UInt8(0), UInt8(255)], count: 4).flatMap { $0 }
        let green4x3: [UInt8] = Array(repeating: [UInt8(0), UInt8(255), UInt8(0), UInt8(255)], count: 12).flatMap { $0 }

        send(harness.view, control: "a=T,f=32,s=2,v=2,i=1,c=2,r=2,C=1", payload: red2x2)
        let first = try harness.renderFrame()
        // Keep a strong reference to the original texture so a new allocation
        // cannot reuse its address.
        let originalTexture = first.texture
        #expect(originalTexture.width == 2)
        #expect(originalTexture.height == 2)

        send(harness.view, control: "a=T,f=32,s=4,v=3,i=1,c=2,r=2,C=1", payload: green4x3)
        let second = try harness.renderFrame()
        #expect(originalTexture !== second.texture)
        #expect(second.texture.width == 4)
        #expect(second.texture.height == 3)
        #expect(colorRowBounds(in: second.bytes, width: second.width, height: second.height, maxX: second.width) { r, g, b in
            r < 50 && g > 200 && b < 50
        } != nil)
    }

    @Test func metalKittyImageAboveDeviceTextureLimitIsScaledDown() throws {
        guard let harness = try SingleRendererHarness() else {
            return
        }
        // One pixel past the real limit: creating this texture unscaled aborts.
        let limit = harness.renderer.maximumTextureDimension
        #expect(limit >= 8_192)
        harness.view.terminal.options.kittyGraphics.maximumImageDimension = limit + 1
        let red = Array(repeating: [UInt8(255), UInt8(0), UInt8(0), UInt8(255)], count: limit + 1).flatMap { $0 }
        send(harness.view, control: "a=T,f=32,s=\(limit + 1),v=1,i=1,c=2,r=2,C=1", payload: red)
        let frame = try harness.renderFrame()
        #expect(frame.texture.width == limit)
        #expect(frame.texture.height == 1)
        #expect(colorRowBounds(in: frame.bytes, width: frame.width, height: frame.height, maxX: frame.width) { r, g, b in
            r > 200 && g < 50 && b < 50
        } != nil)
    }

    /// 16 rows of 4 pixels: 4 red rows, 4 green rows, 4 blue rows, 4 yellow rows.
    private var bandedKittyPixels: [UInt8] {
        let bands: [[UInt8]] = [[255, 0, 0, 255], [0, 255, 0, 255], [0, 0, 255, 255], [255, 255, 0, 255]]
        return bands.flatMap { band in
            Array(repeating: band, count: 16).flatMap { $0 }
        }
    }

    /// Checks that a crop of the green and blue bands of `bandedKittyPixels`
    /// shows green above blue with neither neighbor filling a visible area.
    private func expectGreenAboveBlue(
        _ frame: (bytes: [UInt8], width: Int, height: Int, texture: MTLTexture)
    ) throws {
        #expect(frame.texture.width == 4)
        #expect(frame.texture.height == 8)
        let green = try #require(colorRowBounds(in: frame.bytes, width: frame.width, height: frame.height, maxX: frame.width) { r, g, b in
            r < 50 && g > 200 && b < 50
        })
        let blue = try #require(colorRowBounds(in: frame.bytes, width: frame.width, height: frame.height, maxX: frame.width) { r, g, b in
            r < 50 && g < 50 && b > 200
        })
        #expect(green.last < blue.first)
        #expect(colorRowBounds(in: frame.bytes, width: frame.width, height: frame.height, maxX: frame.width) { r, g, b in
            r > 200 && b < 50 && (g < 50 || g > 200)
        } == nil)
    }

    @Test func metalScaledDownKittyImageKeepsDirectSourceCrop() throws {
        guard let harness = try SingleRendererHarness() else {
            return
        }
        harness.renderer.maximumTextureDimension = 8
        send(harness.view, control: "a=T,f=32,s=4,v=16,i=1,y=4,h=8,c=2,r=2,C=1", payload: bandedKittyPixels)
        try expectGreenAboveBlue(try harness.renderFrame())
    }

    @Test func metalScaledDownKittyImageKeepsVirtualSourceCrop() throws {
        guard let harness = try SingleRendererHarness() else {
            return
        }
        harness.renderer.maximumTextureDimension = 8
        send(harness.view, control: "a=T,U=1,f=32,s=4,v=16,i=1,y=4,h=8,c=2,r=2", payload: bandedKittyPixels)
        let placeholder = "\u{10EEEE}"
        harness.view.feed(text: "\u{1b}[38;5;1m\(placeholder)\u{0305}\u{0305}\(placeholder)\u{0305}\u{030D}\r\n")
        harness.view.feed(text: "\(placeholder)\u{030D}\u{0305}\(placeholder)\u{030D}\u{030D}\u{1b}[0m")
        try expectGreenAboveBlue(try harness.renderFrame())
    }

    @Test func metalKittyScalingPremultipliesBeforeResampling() throws {
        // Transparent green next to opaque red: no green may survive.
        let pair: [UInt8] = [255, 0, 0, 255, 0, 255, 0, 0]
        let pixels = Array(repeating: pair, count: 8).flatMap { $0 }
        let scaled = try #require(MetalTerminalRenderer.scaledPremultipliedKittyPixels(
            bytes: pixels, width: 16, height: 1, scaledWidth: 8, scaledHeight: 1))
        #expect(scaled.count == 32)
        for pixel in 0..<8 {
            #expect(scaled[pixel * 4 + 1] == 0)
            #expect(scaled[pixel * 4 + 3] > 0)
        }
    }

    @Test func metalKittyScalingKeepsColorsWithinTranslucentAlpha() throws {
        // Sharp white and black bars at half opacity make the filter overshoot.
        let bars: [UInt8] = Array(repeating: [255, 255, 255, 128], count: 4).flatMap { $0 }
            + Array(repeating: [0, 0, 0, 128], count: 4).flatMap { $0 }
        let pixels = Array(repeating: bars, count: 1_250).flatMap { $0 }
        let scaled = try #require(MetalTerminalRenderer.scaledPremultipliedKittyPixels(
            bytes: pixels, width: 10_000, height: 1, scaledWidth: 8_192, scaledHeight: 1))
        let excess = stride(from: 0, to: scaled.count, by: 4).filter { offset in
            scaled[offset..<offset + 3].max()! > scaled[offset + 3]
        }
        #expect(excess.count == 0)
        // Clipping must not flatten the bars.
        #expect(scaled.contains(0))
        #expect(stride(from: 0, to: scaled.count, by: 4).contains { scaled[$0] >= 127 })
    }

    @Test func metalSnapshotImageAboveDeviceTextureLimitIsScaledDown() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            return
        }
        let limit = GlyphAtlas.maxTextureDimension(of: device)
        let context = try #require(CGContext(
            data: nil,
            width: limit + 1,
            height: 8,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: limit + 1, height: 8))
        let cgImage = try #require(context.makeImage())
        let fitted = try #require(MetalTerminalRenderer.scaleToFit(cgImage, maximumDimension: limit))
        #expect(fitted.width == limit)
        #expect(fitted.height == 8)

        let view = makeView()
        view.nativeBackgroundColor = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        view.feed(text: "\u{1b}[?25l")
        let attached = TerminalView.AppleImage(image: cgImage, size: CGSize(width: 16, height: 8), onCol: 0)
        view.terminal.buffer.attachImage(attached, toLineAt: view.terminal.buffer.yBase)
        guard let metal = try renderMetal(view) else {
            return
        }
        #expect(colorRowBounds(in: metal.bytes, width: metal.width, height: metal.height, maxX: metal.width) { r, g, b in
            r > 200 && g < 50 && b < 50
        } != nil)
    }

    /// Moving a virtual parent's placeholder moves its relative child across rows whose text
    /// did not change (`V=-2`). Metal must invalidate its row cache so the old child row has
    /// no stale pixels and the new child row shows the child.
    @Test func metalMovedVirtualParentChildClearsOldUnchangedRow() throws {
        guard let harness = try SingleRendererHarness() else {
            return
        }
        let view = harness.view
        let placeholder = "\u{1b}[38;5;1m\u{10EEEE}\u{0305}\u{0305}\u{1b}[39m"
        // Hide cursor explicitly so the cursor block cannot obscure any cell pixels.
        view.feed(text: "\u{1b}[?25l")
        send(view, control: "a=t,f=32,s=1,v=1,i=1,q=2", payload: [255, 0, 0, 255])
        view.feed(text: "\u{1b}_Ga=p,U=1,i=1,p=1,c=1,r=1,q=2\u{1b}\\")
        send(view, control: "a=T,f=32,s=1,v=1,i=2,p=1,P=1,Q=1,V=-2,c=1,r=1,C=1,q=2",
             payload: [0, 0, 255, 255])

        // Frame 1: placeholder on row 3 -> blue child on row 1 (rows 0 and 1 have no text edits).
        view.feed(text: "\u{1b}[4;1H" + placeholder)
        let scale = harness.target.renderContentsScale
        let cellH = Int((view.cellDimension.height * scale).rounded())
        let cellW = Int((view.cellDimension.width * scale).rounded())

        let frame1 = try harness.renderFrame()
        let blue1 = try #require(colorRowBounds(
            in: frame1.bytes, width: frame1.width, height: frame1.height, maxX: cellW
        ) { r, g, b in r < 50 && g < 50 && b > 200 })
        #expect(blue1.first >= cellH - 1 && blue1.last <= cellH * 2 + 1)

        // Frame 2: move placeholder to row 2 -> text changes on rows 2-3 only; child moves to row 0.
        view.feed(text: "\u{1b}[4;1H \u{1b}[3;1H" + placeholder)
        let frame2 = try harness.renderFrame()
        let blue2 = try #require(colorRowBounds(
            in: frame2.bytes, width: frame2.width, height: frame2.height, maxX: cellW
        ) { r, g, b in r < 50 && g < 50 && b > 200 })
        #expect(blue2.first == 0)
        #expect(blue2.last < cellH + 1)
    }

    /// Moving a virtual parent's placeholder across rows whose text did not change (`V=-2`)
    /// must invalidate Core Graphics across both the old and new child rows and repaint them.
    @Test func coreGraphicsMovedVirtualParentChildRepaintsUnchangedRows() throws {
        let view = makeView()
        view.frameDriver.invalidate()
        view.nativeBackgroundColor = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        view.feed(text: "\u{1b}[?25l")
        let placeholder = "\u{1b}[38;5;1m\u{10EEEE}\u{0305}\u{0305}\u{1b}[39m"
        send(view, control: "a=t,f=32,s=1,v=1,i=1,q=2", payload: [255, 0, 0, 255])
        view.feed(text: "\u{1b}_Ga=p,U=1,i=1,p=1,c=1,r=1,q=2\u{1b}\\")
        send(view, control: "a=T,f=32,s=1,v=1,i=2,p=1,P=1,Q=1,V=-2,c=1,r=1,C=1,q=2",
             payload: [0, 0, 255, 255])

        // Frame 1: placeholder on row 3 -> blue child on row 1.
        view.feed(text: "\u{1b}[4;1H" + placeholder)
        let viewState1 = try #require(view.captureFrameViewState())
        let prepared1 = try #require(view.prepareFrame(viewState: viewState1))
        let region1 = try #require(prepared1.region)
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        func drawIntoBitmap(_ dirtyRect: NSRect) throws {
            let context = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            defer { NSGraphicsContext.restoreGraphicsState() }
            context.cgContext.saveGState()
            context.cgContext.clip(to: dirtyRect)
            view.draw(dirtyRect)
            context.cgContext.restoreGState()
        }
        try drawIntoBitmap(region1)

        func blueRows(in rep: NSBitmapImageRep) -> (first: Int, last: Int)? {
            let maxX = max(1, Int((CGFloat(rep.pixelsWide) / 10.0).rounded()))
            var first: Int?
            var last: Int?
            for y in 0..<rep.pixelsHigh {
                for x in 0..<min(maxX, rep.pixelsWide) {
                    guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                    if c.redComponent < 0.2 && c.greenComponent < 0.2 && c.blueComponent > 0.8 {
                        if first == nil { first = y }
                        last = y
                        break
                    }
                }
            }
            guard let first, let last else { return nil }
            return (first, last)
        }

        let cgScale = CGFloat(bitmap.pixelsHigh) / view.bounds.height
        let cellH = Int((view.cellDimension.height * cgScale).rounded())
        let blue1 = try #require(blueRows(in: bitmap))
        #expect(blue1.first >= cellH - 1 && blue1.last <= cellH * 2 + 1)

        // Frame 2: move placeholder to row 2 -> child moves from row 1 to row 0 (neither row had text edits).
        view.feed(text: "\u{1b}[4;1H \u{1b}[3;1H" + placeholder)
        let viewState2 = try #require(view.captureFrameViewState())
        let prepared2 = try #require(view.prepareFrame(viewState: viewState2))
        let region2 = try #require(prepared2.region)
        // Dirty region must cover both row 0 (top) and row 1 (second from top) in macOS coordinates.
        let row1Bottom = view.bounds.height - view.cellDimension.height * 2
        let row0Top = view.bounds.height
        #expect(region2.minY <= row1Bottom + 1)
        #expect(region2.maxY >= row0Top - 1)

        // Repaint ONLY `region2` onto the same backing bitmap to verify old row 1 is cleared.
        try drawIntoBitmap(region2)
        let blue2 = try #require(blueRows(in: bitmap))
        #expect(blue2.first <= 1)
        #expect(blue2.last < cellH + 1)
    }
}
#endif
