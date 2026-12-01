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

        sendKitty(terminal, control: "a=T,f=32,s=1,v=1,i=1,c=999999999999999999", payload: [0, 0, 255, 255])
        sendKitty(terminal, control: "a=T,f=32,s=1,v=1,i=2,c=999999999", payload: [0, 0, 255, 255])
        #expect(lastResponse(delegate) == "\(esc)_Gi=2;EINVAL: placement dimensions too large\(esc)\\")
        sendKitty(terminal, control: "a=T,f=32,s=1,v=1,i=3,r=999999999", payload: [0, 0, 255, 255])
        #expect(lastResponse(delegate) == "\(esc)_Gi=3;EINVAL: placement dimensions too large\(esc)\\")
        sendKitty(terminal, control: "a=T,f=32,s=1,v=1,i=4,c=4294967295,r=4294967295", payload: [0, 0, 255, 255])
        #expect(lastResponse(delegate) == "\(esc)_Gi=4;EINVAL: placement dimensions too large\(esc)\\")

        let placementIds = Set(terminal.kittyGraphicsState.placementsByKey.keys.map(\.imageId))
        #expect(!placementIds.contains(2))
        #expect(!placementIds.contains(3))
        #expect(!placementIds.contains(4))
    }

    @Test func kittyMaximumPlacementCellsCanBeConfigured() {
        let defaultDelegate = TerminalTestDelegate()
        let defaultTerminal = Terminal(delegate: defaultDelegate)
        sendKitty(defaultTerminal, control: "a=T,f=32,s=1,v=1,i=1,c=5000,r=1,C=1,U=1", payload: [1, 2, 3, 255])
        #expect(defaultTerminal.kittyGraphicsState.placementsByKey.isEmpty)

        let raisedOptions = TerminalOptions(
            kittyGraphics: KittyGraphicsConfiguration(maximumPlacementCells: 8_192)
        )
        let raisedDelegate = TerminalTestDelegate()
        let raisedTerminal = Terminal(delegate: raisedDelegate, options: raisedOptions)
        sendKitty(raisedTerminal, control: "a=T,f=32,s=1,v=1,i=1,c=5000,r=1,C=1,U=1", payload: [1, 2, 3, 255])
        #expect(raisedTerminal.kittyGraphicsState.placementsByKey.count == 1)
        #expect(lastResponse(raisedDelegate) == "\(esc)_Gi=1;OK\(esc)\\")

        // Even when raised to UInt32.max (clamped on 32-bit), cursor movement and placement math must not trap.
        let uncappedOptions = TerminalOptions(
            kittyGraphics: KittyGraphicsConfiguration(maximumPlacementCells: Int(clamping: UInt32.max))
        )
        let uncappedTerminal = Terminal(delegate: TerminalTestDelegate(), options: uncappedOptions)
        uncappedTerminal.feed(text: "\(esc)[5;5H")
        sendKitty(uncappedTerminal, control: "a=T,f=32,s=1,v=1,i=1,c=4294967295,r=4294967295", payload: [1, 2, 3, 255])
        #expect(uncappedTerminal.kittyGraphicsState.imagesById[1] != nil)
    }

    @Test func kittyRejectedPlacementReplacementPreservesExistingPlacement() {
        let (terminal, delegate) = TerminalTestHarness.makeTerminal(cols: 40, rows: 10)
        sendKitty(terminal, control: "a=T,f=32,s=1,v=1,i=1,p=7,c=2,r=2,C=1,U=1", payload: [1, 2, 3, 255])
        #expect(terminal.kittyGraphicsState.placementsByKey.count == 1)

        // A replacement placement rejected by the size cap must not delete (i=1, p=7).
        terminal.feed(text: "\(esc)_Ga=p,i=1,p=7,c=999999,r=1,C=1\(esc)\\")
        #expect(lastResponse(delegate) == "\(esc)_Gi=1,p=7;EINVAL: placement dimensions too large\(esc)\\")
        let surviving = terminal.kittyGraphicsState.placementsByKey[KittyPlacementKey(imageId: 1, placementId: 7)]
        #expect(surviving != nil)
        #expect(surviving?.cols == 2)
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
        sendKitty(terminal, control: "a=T,f=32,s=1,v=1,i=1,c=1,r=1,C=1,U=1", payload: [1, 2, 3, 255])

        // 4294967296 overflows UInt32; 4294967295 is UInt32.max.
        terminal.feed(text: "\(esc)_Ga=d,d=r,x=1,y=4294967296\(esc)\\")
        #expect(terminal.kittyGraphicsState.placementsByKey.count == 1)

        terminal.feed(text: "\(esc)_Ga=d,d=r,x=1,y=4294967295\(esc)\\")
        #expect(terminal.kittyGraphicsState.placementsByKey.isEmpty)

        // Delete by row/cell with extreme y must not overflow row + yBase.
        terminal.feed(text: "\(esc)_Ga=d,d=y,y=4294967295\(esc)\\")
        terminal.feed(text: "\(esc)_Ga=d,d=p,x=4294967295,y=4294967295\(esc)\\")
    }

    @Test func kittyRelativePlacementExtremeOffsetsDoNotTrap() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 40, rows: 10)
        terminal.feed(text: "\(esc)[5;5H")
        sendKitty(terminal, control: "a=T,f=32,s=1,v=1,i=1,p=1,c=1,r=1,C=1,U=1", payload: [1, 2, 3, 255])

        terminal.feed(text: "\(esc)_Ga=p,i=1,p=2,P=1,Q=1,V=9223372036854775807\(esc)\\")
        terminal.feed(text: "\(esc)_Ga=p,i=1,p=3,P=1,Q=1,H=2147483647,V=2147483647\(esc)\\")
        terminal.feed(text: "\(esc)_Ga=p,i=1,p=4,P=1,Q=3,H=2147483647,V=2147483647\(esc)\\")
        terminal.updateKittyRelativePlacementsForCurrentBuffer()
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
        #expect(strictTerminal.kittyGraphicsState.imagesById.isEmpty)
    }

    @Test func deprecatedCacheLimitOptionMapsToStorageLimit() {
        let options = TerminalOptions(kittyImageCacheLimitBytes: 123_456)
        #expect(options.kittyGraphics.storageLimitBytes == 123_456)
        #expect(options.kittyGraphics.localMediaPolicy == [])
        #expect(TerminalOptions.default.kittyGraphics.storageLimitBytes == 320 * 1024 * 1024)
        #expect(TerminalOptions.default.kittyGraphics.localMediaPolicy == [])
    }

    @Test func kittyImageExceedingCacheLimitReturnsEFBIGAndPreservesExistingImages() {
        let options = TerminalOptions(
            kittyGraphics: KittyGraphicsConfiguration(
                storageLimitBytes: 1_024,
                maximumImageBytes: 8_192)
        )
        let delegate = TerminalTestDelegate()
        let terminal = Terminal(delegate: delegate, options: options)

        // 16x8 RGBA = 512 bytes fits in 1024-byte cache.
        sendKitty(terminal, control: "a=t,f=32,s=16,v=8,i=1", payload: [UInt8](repeating: 255, count: 512))
        #expect(terminal.kittyGraphicsState.imagesById[1] != nil)
        #expect(lastResponse(delegate) == "\(esc)_Gi=1;OK\(esc)\\")

        // 32x16 RGBA = 2048 bytes exceeds 1024-byte cache: must fail with EFBIG
        // without evicting image 1.
        sendKitty(terminal, control: "a=t,f=32,s=32,v=16,i=2", payload: [UInt8](repeating: 255, count: 2_048))
        #expect(lastResponse(delegate) == "\(esc)_Gi=2;EFBIG: image exceeds cache limit\(esc)\\")
        #expect(terminal.kittyGraphicsState.imagesById[2] == nil)
        #expect(terminal.kittyGraphicsState.imagesById[1] != nil)
    }

    @Test func kittyNumericActionValueDoesNotAliasToDeleteAndReportsError() {
        let (terminal, delegate) = TerminalTestHarness.makeTerminal(cols: 40, rows: 10)
        sendKitty(terminal, control: "a=T,f=32,s=1,v=1,i=1,p=1,c=1,r=1,C=1,U=1", payload: [1, 2, 3, 255])
        #expect(terminal.kittyGraphicsState.placementsByKey.count == 1)

        // ASCII 100 is 'd'; a=100 must NOT be interpreted as a=d (delete all).
        terminal.feed(text: "\(esc)_Ga=100,i=5\(esc)\\")
        #expect(terminal.kittyGraphicsState.placementsByKey.count == 1)
        #expect(lastResponse(delegate) == "\(esc)_Gi=5;EINVAL: invalid control data\(esc)\\")

        // q=2 suppresses error replies for invalid control values.
        delegate.clearSentData()
        terminal.feed(text: "\(esc)_Ga=100,q=2\(esc)\\")
        #expect(delegate.sentData.isEmpty)
    }

    @Test func kittyZeroStorageLimitStillAllowsQueryAndDelete() {
        let options = TerminalOptions(
            kittyGraphics: KittyGraphicsConfiguration(storageLimitBytes: 0)
        )
        let delegate = TerminalTestDelegate()
        let terminal = Terminal(delegate: delegate, options: options)

        // Query still responds OK.
        sendKitty(terminal, control: "a=q,f=32,s=1,v=1,i=1", payload: [1, 2, 3, 255])
        #expect(lastResponse(delegate) == "\(esc)_Gi=1;OK\(esc)\\")

        // Delete still executes without error.
        terminal.feed(text: "\(esc)_Ga=d,d=a\(esc)\\")

        // Keyed transmit is rejected with EFBIG since storageLimitBytes is 0.
        sendKitty(terminal, control: "a=t,f=32,s=1,v=1,i=2", payload: [1, 2, 3, 255])
        #expect(lastResponse(delegate) == "\(esc)_Gi=2;EFBIG: image exceeds cache limit\(esc)\\")
        #expect(terminal.kittyGraphicsState.imagesById.isEmpty)
    }

    @Test func kittyPendingBase64LimitFollowsMaximumImageBytes() {
        let defaultTerminal = Terminal(delegate: TerminalTestDelegate())
        // Default maximumImageBytes is 400 MiB (> 65 MiB single-APC cap).
        #expect(defaultTerminal.kittyMaxPendingBase64BytesLimit > Terminal.kittyMaxApcBytes)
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
        var count = 0
        for index in 0..<terminal.buffer.lines.count {
            count += terminal.buffer.lines[index].images?.count ?? 0
        }
        return count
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

        let strictOptions = TerminalOptions(
            inlineImages: InlineImageConfiguration(maximumPixelDimension: 8)
        )
        let strictView = makeView(options: strictOptions)
        strictView.feed(text: "\(esc)]1337;File=inline=1:\(png.base64EncodedString())\u{7}")
        #expect(attachedImageCount(in: strictView) == 0)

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

        let emptyImage = NSImage(size: .zero)
        view.insertImage(emptyImage, width: .cells(5), height: .auto, preserveAspectRatio: true)
        view.insertImage(emptyImage, width: .auto, height: .cells(5), preserveAspectRatio: true)
        #expect(attachedImageCount(in: view) == 0)

        // Corrupt 1x1 GIF payload via OSC 1337 with width=5 must not crash.
        let corruptGif = Data([0x47, 0x49, 0x46, 0x38, 0x39, 0x61, 0x01, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x3b])
        view.feed(text: "\(esc)]1337;File=inline=1;width=5:\(corruptGif.base64EncodedString())\u{7}")

        // Extreme aspect ratio (1x4000) with width=200px must scale down cleanly without freezing.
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
        let jpeg = try encodedImageData(width: 100, height: 100, uti: "public.jpeg")
        let png = try encodedImageData(width: 100, height: 100, uti: "public.png")

        let downsampleOptions = TerminalOptions(
            inlineImages: InlineImageConfiguration(maximumDecodedBytes: 10_000)
        )
        #expect(downsampleOptions.inlineImages.downsampleOversizedImages == true)
        let downsampleView = makeView(options: downsampleOptions)

        let decodedJpeg = try #require(TerminalView.decodeInlineImage(data: jpeg, terminal: downsampleView.terminal))
        var proposed = CGRect(origin: .zero, size: decodedJpeg.size)
        let cgImage = try #require(decodedJpeg.cgImage(forProposedRect: &proposed, context: nil, hints: nil))
        #expect(cgImage.width <= 50 && cgImage.height <= 50)
        #expect(cgImage.width * cgImage.height * 4 <= 10_000)

        #expect(TerminalView.decodeInlineImage(data: png, terminal: downsampleView.terminal) == nil)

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
    @Test func csiWindowResizeSequenceAndDirectResizeToCallsDoNotTrapMacTerminalView() {
        let view = makeView()
        view.feed(text: "\(esc)[8;24;80tOK")
        let cursor = view.terminal.getCursorLocation()
        #expect(cursor.x == 2)

        // Direct calls with both overloaded `resizeTo` cases must not trap.
        _ = view.windowCommand(source: view.terminal, command: .resizeTo(cols: 80, rows: 24))
        _ = view.windowCommand(source: view.terminal, command: .resizeTo(lines: 24))
        _ = view.windowCommand(source: view.terminal, command: .resizeTerminal(cols: 80, rows: 24))
    }

    @MainActor
    @Test func floatTiffAccountsForChannelDepthInInlineAndKittyDecoders() throws {
        let width = 64
        let height = 64
        // 64x64 32-bit float RGBA = 65,536 bytes (vs 16,384 bytes at 4 B/px).
        let floatPixels = Data(repeating: 0, count: width * height * 16)
        let provider = try #require(CGDataProvider(data: floatPixels as CFData))
        let bitmapInfo = CGBitmapInfo(rawValue:
            CGImageAlphaInfo.premultipliedLast.rawValue
            | CGBitmapInfo.floatComponents.rawValue
            | CGBitmapInfo.byteOrder32Little.rawValue)
        let floatCG = try #require(CGImage(
            width: width,
            height: height,
            bitsPerComponent: 32,
            bitsPerPixel: 128,
            bytesPerRow: width * 16,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent))
        let floatOut = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(floatOut, "public.tiff" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, floatCG, nil)
        #expect(CGImageDestinationFinalize(dest))
        let floatTiff = floatOut as Data

        let eightBitTiff = try encodedImageData(width: width, height: height, uti: "public.tiff")

        // Budget of 32 KiB permits 8-bit 64x64 (16 KiB) but must reject 32-bit float 64x64 (64 KiB).
        let options = TerminalOptions(
            kittyGraphics: KittyGraphicsConfiguration(maximumImageBytes: 32_768),
            inlineImages: InlineImageConfiguration(maximumDecodedBytes: 32_768)
        )
        let view = makeView(options: options)

        #expect(TerminalView.decodeInlineImage(data: eightBitTiff, terminal: view.terminal) != nil)
        #expect(TerminalView.decodeInlineImage(data: floatTiff, terminal: view.terminal) == nil)
        #expect(TerminalView.decodeInlineImage(data: floatTiff, terminal: view.terminal, useKittyLimits: true) == nil)

        // Kitty f=100 validation must also reject the float TIFF under the same 32 KiB budget.
        let src = try #require(CGImageSourceCreateWithData(floatTiff as CFData, nil))
        #expect(view.terminal.validatedKittyImageDimensions(src) == nil)
    }

    @MainActor
    @Test func jpegDecodeMaterializesBitmapOnceAndMultiPageTiffDecodesPageZero() throws {
        let view = makeView()
        let jpeg = try encodedImageData(width: 32, height: 32, uti: "public.jpeg")
        let decoded = try #require(TerminalView.decodeInlineCGImage(data: jpeg, terminal: view.terminal))
        // Materialized RGBA8 bitmap has 8 bpc / 32 bpp / premultipliedLast.
        #expect(decoded.cgImage.bitsPerComponent == 8)
        #expect(decoded.cgImage.bitsPerPixel == 32)
        #expect(decoded.cgImage.alphaInfo == .premultipliedLast)

        // Multi-page TIFF: page 0 is 8x8, page 1 is 128x128.
        let smallBytes = Data(repeating: 255, count: 8 * 8 * 4)
        let largeBytes = Data(repeating: 255, count: 128 * 128 * 4)
        let smallProvider = try #require(CGDataProvider(data: smallBytes as CFData))
        let largeProvider = try #require(CGDataProvider(data: largeBytes as CFData))
        let smallCG = try #require(CGImage(
            width: 8, height: 8, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 32,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: smallProvider,
            decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let largeCG = try #require(CGImage(
            width: 128, height: 128, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 512,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: largeProvider,
            decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let tiffOut = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(tiffOut, "public.tiff" as CFString, 2, nil))
        CGImageDestinationAddImage(dest, smallCG, nil)
        CGImageDestinationAddImage(dest, largeCG, nil)
        #expect(CGImageDestinationFinalize(dest))

        let pageZero = try #require(TerminalView.decodeInlineImage(
            data: tiffOut as Data,
            terminal: view.terminal,
            useKittyLimits: true))
        #expect(pageZero.size.width == 8 && pageZero.size.height == 8)
    }

    @MainActor
    @Test func kittyViewPlacementUsesKittyLimitsNotOsc1337DisplayClamp() {
        // Strict OSC 1337 display limits (64 pt, 2 rows), normal Kitty limits.
        let options = TerminalOptions(
            inlineImages: InlineImageConfiguration(maximumDisplayDimension: 64, maximumDisplayRows: 2)
        )
        let view = makeView(options: options)
        // 16x160 RGBA image at 1x/2x spans > 2 rows and > 64 pt; Kitty must not clamp it to 2 rows.
        let width = 16
        let height = 160
        let payload = [UInt8](repeating: 255, count: width * height * 4)
        sendKitty(view.terminal, control: "a=T,f=32,s=\(width),v=\(height),i=1,p=1", payload: payload)

        let attached = attachedImageCount(in: view)
        let recordedRows = view.terminal.kittyGraphicsState.placementsByKey[KittyPlacementKey(imageId: 1, placementId: 1)]?.rows
        #expect(attached > 2)
        #expect(recordedRows == attached)
    }
    #endif
}
