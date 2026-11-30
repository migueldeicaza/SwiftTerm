//
//  ImageAndKittySecurityTests.swift
//  SwiftTermTests
//
//  Regression tests for inline image format/dimension hardening (OSC 1337),
//  insertImage NaN/bounds guards, Kitty placement/delete/offset arithmetic,
//  and configurable image limits on TerminalOptions.
//

import Foundation
import Testing
@testable import SwiftTerm

#if os(macOS)
import AppKit
import CoreGraphics
import ImageIO
#endif

@Suite("Image and Kitty security hardening")
struct ImageAndKittySecurityTests {
    private let esc = "\u{1b}"

    private func sendKitty(
        _ terminal: Terminal,
        control: String,
        payload: [UInt8] = []
    ) {
        terminal.feed(text: "\(esc)_G\(control);\(Data(payload).base64EncodedString())\(esc)\\")
    }

    private func lastResponse(_ delegate: TerminalTestDelegate) -> String? {
        guard let last = delegate.sentData.last else { return nil }
        return String(decoding: last, as: UTF8.self)
    }

    /// Builds a minimal PNG signature + IHDR chunk claiming arbitrary dimensions.
    private func pngHeader(width: UInt32, height: UInt32, depth: UInt8 = 8, colorType: UInt8 = 6) -> Data {
        var bytes: [UInt8] = [137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82]
        for value in [width, height] {
            for shift in [24, 16, 8, 0] {
                bytes.append(UInt8(truncatingIfNeeded: value >> shift))
            }
        }
        bytes += [depth, colorType, 0, 0, 0, 0, 0, 0, 0]
        return Data(bytes)
    }

    // MARK: - Kitty arithmetic & configurable placement limits

    @Test func kittyHugeColumnAndRowRequestsDoNotTrapAndAreRejectedByDefault() {
        let (terminal, delegate) = TerminalTestHarness.makeTerminal(cols: 80, rows: 24)
        terminal.feed(text: "\(esc)[5;5H")

        // Very long digit string (ignored by parser) and huge UInt32 values.
        sendKitty(terminal, control: "a=T,f=32,s=1,v=1,i=1,c=999999999999999999", payload: [0, 0, 255, 255])
        sendKitty(terminal, control: "a=T,f=32,s=1,v=1,i=2,c=999999999", payload: [0, 0, 255, 255])
        #expect(lastResponse(delegate) == "\(esc)_Gi=2;EINVAL: placement dimensions too large\(esc)\\")
        sendKitty(terminal, control: "a=T,f=32,s=1,v=1,i=3,r=999999999", payload: [0, 0, 255, 255])
        #expect(lastResponse(delegate) == "\(esc)_Gi=3;EINVAL: placement dimensions too large\(esc)\\")
        sendKitty(terminal, control: "a=T,f=32,s=1,v=1,i=4,c=4294967295,r=4294967295", payload: [0, 0, 255, 255])
        #expect(lastResponse(delegate) == "\(esc)_Gi=4;EINVAL: placement dimensions too large\(esc)\\")

        // None of the rejected oversized placements should be stored.
        let placementIds = Set(terminal.kittyGraphicsRenderSnapshot().placements.map(\.imageId))
        #expect(!placementIds.contains(2))
        #expect(!placementIds.contains(3))
        #expect(!placementIds.contains(4))
    }

    @Test func kittyMaximumPlacementCellsCanBeConfigured() {
        let defaultTerminal = Terminal(delegate: TerminalTestDelegate())
        sendKitty(defaultTerminal, control: "a=T,f=32,s=1,v=1,i=1,c=5000,r=1,C=1", payload: [1, 2, 3, 255])
        #expect(defaultTerminal.kittyGraphicsRenderSnapshot().placements.isEmpty)

        let raisedOptions = TerminalOptions(
            kittyGraphics: KittyGraphicsConfiguration(maximumPlacementCells: 8_192)
        )
        let raisedDelegate = TerminalTestDelegate()
        let raisedTerminal = Terminal(delegate: raisedDelegate, options: raisedOptions)
        sendKitty(raisedTerminal, control: "a=T,f=32,s=1,v=1,i=1,c=5000,r=1,C=1", payload: [1, 2, 3, 255])
        #expect(raisedTerminal.kittyGraphicsRenderSnapshot().placements.count == 1)
        #expect(lastResponse(raisedDelegate) == "\(esc)_Gi=1;OK\(esc)\\")

        // Even when raised to UInt32.max (clamped on 32-bit), cursor movement and placement math must not trap.
        let uncappedOptions = TerminalOptions(
            kittyGraphics: KittyGraphicsConfiguration(maximumPlacementCells: Int(clamping: UInt32.max))
        )
        let uncappedTerminal = Terminal(delegate: TerminalTestDelegate(), options: uncappedOptions)
        uncappedTerminal.feed(text: "\(esc)[5;5H")
        sendKitty(uncappedTerminal, control: "a=T,f=32,s=1,v=1,i=1,c=4294967295,r=4294967295", payload: [1, 2, 3, 255])
        #expect(uncappedTerminal.kittyGraphicsRenderSnapshot().placements.count == 1)
    }

    @Test func kittyRejectedPlacementReplacementPreservesExistingPlacement() {
        let (terminal, delegate) = TerminalTestHarness.makeTerminal(cols: 40, rows: 10)
        sendKitty(terminal, control: "a=T,f=32,s=1,v=1,i=1,p=7,c=2,r=2,C=1", payload: [1, 2, 3, 255])
        #expect(terminal.kittyGraphicsRenderSnapshot().placements.count == 1)

        // A replacement placement rejected by the size cap must not delete (i=1, p=7).
        terminal.feed(text: "\(esc)_Ga=p,i=1,p=7,c=999999,r=1,C=1\(esc)\\")
        #expect(lastResponse(delegate) == "\(esc)_Gi=1,p=7;EINVAL: placement dimensions too large\(esc)\\")
        let surviving = terminal.kittyGraphicsRenderSnapshot().placements
        #expect(surviving.count == 1)
        #expect(surviving.first?.placementId == 7)
        #expect(surviving.first?.geometry.columns == 2)
    }

    @Test func rasterAllowlistIncludesModernRasterFormatsAndExcludesVectors() {
        for required in ["public.png", "public.jpeg", "com.compuserve.gif", "public.avif", "public.jpeg-xl", "public.jpeg-2000", "com.microsoft.ico"] {
            #expect(Terminal.allowedRasterImageTypes.contains(required))
        }
        for excluded in ["public.svg-image", "com.adobe.pdf", "com.adobe.encapsulated-postscript", "com.adobe.photoshop-image"] {
            #expect(!Terminal.allowedRasterImageTypes.contains(excluded))
        }
    }

    @Test func kittyDeleteRangeWithExtremeValuesDoesNotTrap() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 40, rows: 10)
        sendKitty(terminal, control: "a=T,f=32,s=1,v=1,i=1,c=1,r=1,C=1", payload: [1, 2, 3, 255])

        // 4294967296 overflows UInt32; 4294967295 is UInt32.max.
        terminal.feed(text: "\(esc)_Ga=d,d=r,x=1,y=4294967296\(esc)\\")
        #expect(terminal.kittyGraphicsRenderSnapshot().placements.count == 1)

        terminal.feed(text: "\(esc)_Ga=d,d=r,x=1,y=4294967295\(esc)\\")
        #expect(terminal.kittyGraphicsRenderSnapshot().placements.isEmpty)

        // Delete by row with extreme y must not overflow row + yBase.
        terminal.feed(text: "\(esc)_Ga=d,d=y,y=4294967295\(esc)\\")
        terminal.feed(text: "\(esc)_Ga=d,d=p,x=4294967295,y=4294967295\(esc)\\")
    }

    @Test func kittyRelativePlacementExtremeOffsetsDoNotTrap() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 40, rows: 10)
        terminal.feed(text: "\(esc)[5;5H")
        sendKitty(terminal, control: "a=T,f=32,s=1,v=1,i=1,p=1,c=1,r=1,C=1", payload: [1, 2, 3, 255])

        // Out-of-range Int32 offset (9223372036854775807) and chained Int32.max offsets.
        terminal.feed(text: "\(esc)_Ga=p,i=1,p=2,P=1,Q=1,V=9223372036854775807\(esc)\\")
        terminal.feed(text: "\(esc)_Ga=p,i=1,p=3,P=1,Q=1,H=2147483647,V=2147483647\(esc)\\")
        terminal.feed(text: "\(esc)_Ga=p,i=1,p=4,P=1,Q=3,H=2147483647,V=2147483647\(esc)\\")
        _ = terminal.kittyGraphicsRenderSnapshot()
    }

    @Test func kittyImageDimensionLimitCanBeConfigured() {
        let strictOptions = TerminalOptions(
            kittyGraphics: KittyGraphicsConfiguration(maximumImageDimension: 2, maximumImageBytes: 64)
        )
        let strictDelegate = TerminalTestDelegate()
        let strictTerminal = Terminal(delegate: strictDelegate, options: strictOptions)
        // 3x1 RGBA exceeds maximumImageDimension=2.
        sendKitty(strictTerminal, control: "a=t,f=32,s=3,v=1,i=1", payload: [UInt8](repeating: 255, count: 12))
        #expect(lastResponse(strictDelegate) == "\(esc)_Gi=1;EINVAL: dimensions too large\(esc)\\")
        #expect(strictTerminal.kittyGraphicsRenderSnapshot().imagesById.isEmpty)
    }

    // MARK: - Inline Image (OSC 1337) & Apple View Hardening

    #if os(macOS)
    private func encodedImageData(
        width: Int,
        height: Int,
        uti: String,
        dpi: Double? = nil,
        orientation: UInt32? = nil
    ) throws -> Data {
        let pixels = Data(repeating: 255, count: width * height * 4)
        let provider = try #require(CGDataProvider(data: pixels as CFData))
        let cgImage = try #require(CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent))
        let out = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(out, uti as CFString, 1, nil))
        var props: [CFString: Any] = [:]
        if let dpi {
            props[kCGImagePropertyDPIWidth] = dpi
            props[kCGImagePropertyDPIHeight] = dpi
        }
        if let orientation {
            props[kCGImagePropertyOrientation] = orientation
        }
        CGImageDestinationAddImage(destination, cgImage, props.isEmpty ? nil : props as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return out as Data
    }

    @MainActor
    private func makeView(options: TerminalOptions = .default) -> TerminalView {
        let view = TerminalView(frame: .zero, options: options)
        view.setFrameSize(NSSize(width: view.cellDimension.width * 40,
                                 height: view.cellDimension.height * 12))
        return view
    }

    @MainActor
    private func attachedImageCount(in view: TerminalView) -> Int {
        let terminal: Terminal = view.terminal
        return terminal.terminalLock.withLock {
            var count = 0
            for index in 0..<terminal.buffer.lines.count {
                count += terminal.buffer.lines[index].images?.count ?? 0
            }
            return count
        }
    }

    @MainActor
    @Test func osc1337RejectsSvgAndPdfPayloads() {
        let view = makeView()
        let svg = Data("""
            <svg xmlns="http://www.w3.org/2000/svg" width="100" height="100">
              <rect width="100" height="100" fill="red"/>
            </svg>
            """.utf8)
        let pdf = Data("""
            %PDF-1.4
            1 0 obj << /Type /Catalog /Pages 2 0 R >> endobj
            2 0 obj << /Type /Pages /Kids [3 0 R] /Count 1 >> endobj
            3 0 obj << /Type /Page /Parent 2 0 R /MediaBox [0 0 100 100] >> endobj
            trailer << /Root 1 0 R >>
            %%EOF
            """.utf8)

        #expect(TerminalView.decodeInlineImage(data: svg, terminal: view.terminal) == nil)
        #expect(TerminalView.decodeInlineImage(data: pdf, terminal: view.terminal) == nil)
        #expect(view.terminal.decodeTerminalImage(svg) == nil)
        #expect(view.terminal.decodeTerminalImage(pdf) == nil)

        view.feed(text: "\(esc)]1337;File=inline=1:\(svg.base64EncodedString())\u{7}")
        view.feed(text: "\(esc)]1337;File=inline=1:\(pdf.base64EncodedString())\u{7}")
        #expect(attachedImageCount(in: view) == 0)
    }

    @MainActor
    @Test func osc1337RejectsOversizedPngHeadersBeforeDecode() {
        let view = makeView()
        for (width, height): (UInt32, UInt32) in [(50_000, 50_000), (20_000, 20_000), (10_000, 10_000)] {
            let bomb = pngHeader(width: width, height: height, depth: 8, colorType: 6)
            #expect(TerminalView.decodeInlineImage(data: bomb, terminal: view.terminal) == nil)
            view.feed(text: "\(esc)]1337;File=inline=1:\(bomb.base64EncodedString())\u{7}")
        }
        #expect(attachedImageCount(in: view) == 0)
    }

    @MainActor
    @Test func osc1337AcceptsValidRasterImagesAndHonorsConfiguredLimits() throws {
        let png = try encodedImageData(width: 16, height: 16, uti: "public.png")
        let jpeg = try encodedImageData(width: 16, height: 16, uti: "public.jpeg")

        let defaultView = makeView()
        defaultView.feed(text: "\(esc)]1337;File=inline=1:\(png.base64EncodedString())\u{7}")
        let afterPng = attachedImageCount(in: defaultView)
        #expect(afterPng > 0)

        defaultView.feed(text: "\(esc)]1337;File=inline=1:\(jpeg.base64EncodedString())\u{7}")
        #expect(attachedImageCount(in: defaultView) > afterPng)

        // Lowering maximumPixelDimension below 16 rejects the 16x16 PNG.
        let strictOptions = TerminalOptions(
            inlineImages: InlineImageConfiguration(maximumPixelDimension: 8)
        )
        let strictView = makeView(options: strictOptions)
        strictView.feed(text: "\(esc)]1337;File=inline=1:\(png.base64EncodedString())\u{7}")
        #expect(attachedImageCount(in: strictView) == 0)

        // Setting maximumDecodedBytes to 0 disables inline image decoding.
        let disabledOptions = TerminalOptions(
            inlineImages: InlineImageConfiguration(maximumDecodedBytes: 0)
        )
        let disabledView = makeView(options: disabledOptions)
        disabledView.feed(text: "\(esc)]1337;File=inline=1:\(png.base64EncodedString())\u{7}")
        #expect(attachedImageCount(in: disabledView) == 0)
    }

    @MainActor
    @Test func insertImageGuardsAgainstZeroSizeAndExtremeAspectRatio() throws {
        let view = makeView()

        // Zero-sized NSImage with explicit width previously divided by 0 -> Int(NaN) trap.
        let emptyImage = NSImage(size: .zero)
        view.terminal.terminalLock.withLock {
            view.insertImage(emptyImage, terminal: view.terminal, width: .cells(5), height: .auto, preserveAspectRatio: true)
            view.insertImage(emptyImage, terminal: view.terminal, width: .auto, height: .cells(5), preserveAspectRatio: true)
        }
        #expect(attachedImageCount(in: view) == 0)

        // Corrupt 1x1 GIF payload via OSC 1337 with width=5 must not crash.
        let corruptGif = Data([0x47, 0x49, 0x46, 0x38, 0x39, 0x61, 0x01, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x3b])
        view.feed(text: "\(esc)]1337;File=inline=1;width=5:\(corruptGif.base64EncodedString())\u{7}")

        // Extreme aspect ratio (1x4000) with width=4000px must scale down cleanly without freezing.
        let tallPng = try encodedImageData(width: 1, height: 4000, uti: "public.png")
        let boundedOptions = TerminalOptions(
            inlineImages: InlineImageConfiguration(maximumDisplayDimension: 200, maximumDisplayRows: 20)
        )
        let boundedView = makeView(options: boundedOptions)
        boundedView.feed(text: "\(esc)]1337;File=inline=1;width=200px:\(tallPng.base64EncodedString())\u{7}")
        #expect(attachedImageCount(in: boundedView) <= 20)
    }

    @MainActor
    @Test func osc1337DownsamplesSubsampledFormatsOnlyAndNeverBypassesPngLimit() throws {
        // 100x100 RGBA is 40,000 bytes; cap decoded budget at 10,000 bytes (50x50 max).
        let jpeg = try encodedImageData(width: 100, height: 100, uti: "public.jpeg")
        let png = try encodedImageData(width: 100, height: 100, uti: "public.png")

        let downsampleOptions = TerminalOptions(
            inlineImages: InlineImageConfiguration(maximumDecodedBytes: 10_000)
        )
        #expect(downsampleOptions.inlineImages.downsampleOversizedImages == true)
        let downsampleView = makeView(options: downsampleOptions)

        // JPEG supports subsampled decode, so ImageIO downsamples it within 10,000 bytes.
        let decodedJpeg = try #require(TerminalView.decodeInlineImage(data: jpeg, terminal: downsampleView.terminal))
        var proposed = CGRect(origin: .zero, size: decodedJpeg.size)
        let cgImage = try #require(decodedJpeg.cgImage(forProposedRect: &proposed, context: nil, hints: nil))
        #expect(cgImage.width <= 50 && cgImage.height <= 50)
        #expect(cgImage.width * cgImage.height * 4 <= 10_000)

        // PNG does not subsample during decode, so it is strictly rejected by maximumDecodedBytes.
        #expect(TerminalView.decodeInlineImage(data: png, terminal: downsampleView.terminal) == nil)

        // Disabling downsampling rejects the oversized JPEG as well.
        let rejectOptions = TerminalOptions(
            inlineImages: InlineImageConfiguration(
                maximumDecodedBytes: 10_000,
                downsampleOversizedImages: false)
        )
        let rejectView = makeView(options: rejectOptions)
        #expect(TerminalView.decodeInlineImage(data: jpeg, terminal: rejectView.terminal) == nil)
    }

    @MainActor
    @Test func osc1337HonorsEmbeddedDpiAndExifOrientation() throws {
        let png144 = try encodedImageData(width: 40, height: 20, uti: "public.png", dpi: 144.0)
        let png72 = try encodedImageData(width: 40, height: 20, uti: "public.png", dpi: 72.0)
        let rotatedJpeg = try encodedImageData(width: 40, height: 20, uti: "public.jpeg", dpi: 144.0, orientation: 6)
        let view = makeView()

        let img144 = try #require(TerminalView.decodeInlineImage(data: png144, terminal: view.terminal))
        let img72 = try #require(TerminalView.decodeInlineImage(data: png72, terminal: view.terminal))
        let imgRotated = try #require(TerminalView.decodeInlineImage(data: rotatedJpeg, terminal: view.terminal))

        #expect(img144.size.width == 20 && img144.size.height == 10)
        #expect(img72.size.width == 40 && img72.size.height == 20)
        #expect(imgRotated.size.width == 10 && imgRotated.size.height == 20)

        var proposed = CGRect(origin: .zero, size: imgRotated.size)
        let rotatedCG = try #require(imgRotated.cgImage(forProposedRect: &proposed, context: nil, hints: nil))
        #expect(rotatedCG.width == 20 && rotatedCG.height == 40)
    }

    @MainActor
    @Test func csiWindowResizeSequenceDoesNotTrapMacTerminalView() {
        let view = makeView()
        view.feed(text: "\(esc)[8;24;80tOK")
        let cursor = view.terminal.getCursorLocation()
        #expect(cursor.x == 2)
    }
    #endif
}
