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
            textureWidth: 2,
            textureHeight: 1,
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
            textureWidth: 1,
            textureHeight: 4,
            placementRect: CGRect(x: 0, y: 0, width: 20, height: 20),
            cellRect: CGRect(x: 0, y: 0, width: 20, height: 20),
            scale: 1))
        #expect(abs(verticalCrop.uvRect.minY - 0.5) < 0.000_001)
        #expect(abs(verticalCrop.uvRect.height - 0.25) < 0.000_001)
    }

    @Test func metalKittyTextureUploadPremultipliesStraightAlpha() {
        let pixels = MetalTerminalRenderer.kittyPremultipliedRGBA([
            255, 64, 0, 128,
            10, 20, 30, 0,
            1, 2, 3, 255
        ])
        #expect(pixels == [
            128, 32, 0, 128,
            0, 0, 0, 0,
            1, 2, 3, 255
        ])
    }

    @Test func metalKittyTextureUploadConvertsTopFirstRowsToBottomLeftOrigin() {
        // A red top row and blue bottom row make a vertical mirror visible.
        let pixels = MetalTerminalRenderer.kittyPremultipliedRGBA(
            [
                255, 0, 0, 255,
                0, 0, 255, 255
            ],
            width: 1,
            height: 2,
            flipVertically: true)
        #expect(pixels == [
            0, 0, 255, 255,
            255, 0, 0, 255
        ])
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
}
#endif
