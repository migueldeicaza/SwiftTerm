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

        // An 18-digit c= value overflows UInt32, so the parser rejects the command.
        sendKitty(terminal, control: "a=T,f=32,s=1,v=1,i=1,c=999999999999999999", payload: [0, 0, 255, 255])
        #expect(lastResponse(delegate) == "\(esc)_Gi=1;EINVAL: invalid control data\(esc)\\")
        sendKitty(terminal, control: "a=T,f=32,s=1,v=1,i=2,c=999999999", payload: [0, 0, 255, 255])
        #expect(lastResponse(delegate) == "\(esc)_Gi=2;EINVAL: placement dimensions too large\(esc)\\")
        sendKitty(terminal, control: "a=T,f=32,s=1,v=1,i=3,r=999999999", payload: [0, 0, 255, 255])
        #expect(lastResponse(delegate) == "\(esc)_Gi=3;EINVAL: placement dimensions too large\(esc)\\")
        sendKitty(terminal, control: "a=T,f=32,s=1,v=1,i=4,c=4294967295,r=4294967295", payload: [0, 0, 255, 255])
        #expect(lastResponse(delegate) == "\(esc)_Gi=4;EINVAL: placement dimensions too large\(esc)\\")

        // None of the rejected oversized placements should be stored.
        let placementIds = Set(terminal.kittyGraphicsRenderSnapshot().placements.map(\.imageId))
        #expect(!placementIds.contains(1))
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

    @Test func kittyNumericActionValueDoesNotAliasToDeleteAndReportsError() {
        let (terminal, delegate) = TerminalTestHarness.makeTerminal(cols: 40, rows: 10)
        sendKitty(terminal, control: "a=T,f=32,s=1,v=1,i=1,p=1,c=1,r=1,C=1", payload: [1, 2, 3, 255])
        #expect(terminal.kittyGraphicsRenderSnapshot().placements.count == 1)

        // ASCII 'd' is 100. Numeric a=100 must not alias to delete action 'd'.
        terminal.feed(text: "\(esc)_Ga=100,i=9\(esc)\\")
        #expect(terminal.kittyGraphicsRenderSnapshot().placements.count == 1)
        #expect(lastResponse(delegate) == "\(esc)_Gi=9;EINVAL: invalid control data\(esc)\\")

        // q=2 suppresses error replies even when another control field is invalid.
        let repliesBefore = delegate.sentData.count
        terminal.feed(text: "\(esc)_Ga=100,i=10,q=2\(esc)\\")
        #expect(delegate.sentData.count == repliesBefore)
        #expect(terminal.kittyGraphicsRenderSnapshot().placements.count == 1)
    }

    @Test func kittyPendingBase64LimitFollowsStorageAndDeclaredLimits() {
        func pendingLimit(_ terminal: Terminal, control: String) -> Int {
            let parsed = terminal.parseKittyGraphicsControl(Array(control.utf8)[...]).0
            return terminal.kittyMaxPendingBase64BytesLimit(for: parsed)
        }

        // Default storageLimitBytesPerScreen is 10_000_000, so chunked transfers
        // stay well below 65 MiB under default options.
        let defaultTerminal = Terminal(delegate: TerminalTestDelegate())
        let largeRawControl = "a=t,f=32,s=5120,v=2880,i=1,m=1"
        #expect(pendingLimit(defaultTerminal, control: largeRawControl) == ((10_000_000 + 2) / 3) * 4)
        #expect(pendingLimit(defaultTerminal, control: largeRawControl) < Terminal.kittyMaxApcBytes)

        // PNG (f=100) allows 2 * storageCap + 64 KiB raw (~26.8 MB base64 default, below 65 MiB).
        let pngLimitDefault = pendingLimit(defaultTerminal, control: "a=t,f=100,i=1,m=1")
        #expect(pngLimitDefault == (((2 * 10_000_000 + 64 * 1024) + 2) / 3) * 4)
        #expect(pngLimitDefault < Terminal.kittyMaxApcBytes)

        // Compressed raw transfer declaring s=1,v=1,o=z uses declared size + headroom,
        // not the full 10 MB storage cap.
        let compressedOnePixelLimit = pendingLimit(defaultTerminal, control: "a=t,f=32,s=1,v=1,o=z,i=1,m=1")
        #expect(compressedOnePixelLimit == (((4 + 1 + 1024) + 2) / 3) * 4)

        // When a host raises storageLimitBytesPerScreen above maximumImageBytes,
        // the pending base64 limit scales up to maximumImageBytes (exceeding 65 MiB).
        let raisedOptions = TerminalOptions(
            kittyGraphics: KittyGraphicsConfiguration(storageLimitBytesPerScreen: 500 * 1024 * 1024)
        )
        let raisedTerminal = Terminal(delegate: TerminalTestDelegate(), options: raisedOptions)
        #expect(pendingLimit(raisedTerminal, control: "a=t,f=100,i=1,m=1") > Terminal.kittyMaxApcBytes)
        #expect(pendingLimit(raisedTerminal, control: "a=t,f=100,i=1,m=1") == ((400 * 1024 * 1024 + 2) / 3) * 4)
        #expect(pendingLimit(raisedTerminal, control: largeRawControl) > Terminal.kittyMaxApcBytes)

        // A raw transfer declaring s=1,v=1,f=32 (4 bytes -> 8 base64 bytes) rejects
        // oversized chunks immediately without buffering up to the storage budget.
        let (rawTerminal, rawDelegate) = TerminalTestHarness.makeTerminal(cols: 40, rows: 10)
        let oversizedForOnePixel = Data([UInt8](repeating: 0xAA, count: 128)).base64EncodedString()
        rawTerminal.feed(text: "\(esc)_Ga=t,f=32,s=1,v=1,i=3,m=1;\(oversizedForOnePixel)\(esc)\\")
        #expect(rawTerminal.kittyGraphicsState.pending?.overflowed == true)
        #expect(rawTerminal.kittyGraphicsState.pending?.data.isEmpty == true)
        rawTerminal.feed(text: "\(esc)_Gm=0;\(esc)\\")
        #expect(lastResponse(rawDelegate) == "\(esc)_Gi=3;EFBIG: payload too large\(esc)\\")
        #expect(rawTerminal.kittyGraphicsRenderSnapshot().imagesById[3] == nil)

        let smallOptions = TerminalOptions(
            kittyGraphics: KittyGraphicsConfiguration(maximumImageBytes: 12)
        )
        let smallDelegate = TerminalTestDelegate()
        let smallTerminal = Terminal(delegate: smallDelegate, options: smallOptions)
        #expect(pendingLimit(smallTerminal, control: "a=t,f=32,s=2,v=2,i=5,m=1") == 16)
        #expect(pendingLimit(smallTerminal, control: "a=t,f=100,i=5,m=1") == 16)

        // 16 raw bytes -> 24 base64 bytes (> 16 byte base64 cap), sent across 2 chunks.
        let encoded = Data([UInt8](repeating: 0xAB, count: 16)).base64EncodedString()
        let splitIndex = encoded.index(encoded.startIndex, offsetBy: 12)
        smallTerminal.feed(text: "\(esc)_Ga=t,f=32,s=2,v=2,i=5,m=1;\(encoded[..<splitIndex])\(esc)\\")
        #expect(smallDelegate.sentData.isEmpty)
        smallTerminal.feed(text: "\(esc)_Gm=0;\(encoded[splitIndex...])\(esc)\\")

        #expect(lastResponse(smallDelegate) == "\(esc)_Gi=5;EFBIG: payload too large\(esc)\\")
        #expect(smallTerminal.kittyGraphicsRenderSnapshot().imagesById[5] == nil)
        #expect(smallTerminal.kittyGraphicsState.pending == nil)

        // q=2 on the final chunk suppresses the EFBIG reply.
        let repliesBefore = smallDelegate.sentData.count
        smallTerminal.feed(text: "\(esc)_Ga=t,f=32,s=2,v=2,i=6,m=1;\(encoded[..<splitIndex])\(esc)\\")
        smallTerminal.feed(text: "\(esc)_Gm=0,q=2;\(encoded[splitIndex...])\(esc)\\")
        #expect(smallDelegate.sentData.count == repliesBefore)
        #expect(smallTerminal.kittyGraphicsRenderSnapshot().imagesById[6] == nil)
    }

    @Test func kittyInvalidChunkAbortsPendingTransferAndReportsFirstChunkError() {
        let (terminal, delegate) = TerminalTestHarness.makeTerminal(cols: 40, rows: 10)
        let part1 = Data([1, 2, 3, 4]).base64EncodedString()
        let part2 = Data([5, 6, 7, 8]).base64EncodedString()

        terminal.feed(text: "\(esc)_Ga=t,f=32,s=2,v=2,i=5,m=1;\(part1)\(esc)\\")
        #expect(terminal.kittyGraphicsState.pending != nil)

        // An invalid continuation chunk aborts the pending transfer and reports
        // the error with the first chunk's identifier.
        terminal.feed(text: "\(esc)_Gm=0,x=-1;\(part2)\(esc)\\")
        #expect(terminal.kittyGraphicsState.pending == nil)
        #expect(lastResponse(delegate) == "\(esc)_Gi=5;EINVAL: invalid control data\(esc)\\")

        // The next unrelated command executes cleanly instead of appending to i=5.
        sendKitty(terminal, control: "a=T,f=32,s=1,v=1,i=6,C=1", payload: [10, 20, 30, 255])
        #expect(lastResponse(delegate) == "\(esc)_Gi=6;OK\(esc)\\")
        #expect(terminal.kittyGraphicsRenderSnapshot().imagesById[6] != nil)
        #expect(terminal.kittyGraphicsRenderSnapshot().placements.contains { $0.imageId == 6 })
    }

    @Test func kittyPendingCapMatchesDecoderForAnimationFramesPngAndCompressedStreams() throws {
        // 1. a=f chunked animation frame with more bytes than s*v*4 succeeds instead of EFBIG.
        let (animTerminal, animDelegate) = TerminalTestHarness.makeTerminal(cols: 40, rows: 10)
        sendKitty(animTerminal, control: "a=t,f=32,s=1,v=1,i=1", payload: [1, 2, 3, 255])
        let paddedFrame = Data([4, 5, 6, 255] + [UInt8](repeating: 0, count: 60)).base64EncodedString()
        let animSplit = paddedFrame.index(paddedFrame.startIndex, offsetBy: paddedFrame.count / 2)
        animTerminal.feed(text: "\(esc)_Ga=f,f=32,s=1,v=1,i=1,X=1,m=1;\(paddedFrame[..<animSplit])\(esc)\\")
        animTerminal.feed(text: "\(esc)_Gm=0;\(paddedFrame[animSplit...])\(esc)\\")
        #expect(lastResponse(animDelegate) == "\(esc)_Gi=1,r=2;OK\(esc)\\")

        // 2. f=100 chunked PNG whose file size exceeds storageLimitBytesPerScreen
        //    still succeeds when its decoded RGBA fits the storage budget.
        let pngBase64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABAQMAAAAl21bKAAAAA1BMVEX/AAAZ4gk3AAAACklEQVQI12NgAAAAAgAB4iG8MwAAAABJRU5ErkJggg=="
        let pngData = try #require(Data(base64Encoded: pngBase64))
        #expect(pngData.count > 32)
        let pngOptions = TerminalOptions(
            kittyGraphics: KittyGraphicsConfiguration(storageLimitBytesPerScreen: 32)
        )
        let pngDelegate = TerminalTestDelegate()
        let pngTerminal = Terminal(delegate: pngDelegate, options: pngOptions)
        let pngSplit = pngBase64.index(pngBase64.startIndex, offsetBy: pngBase64.count / 2)
        pngTerminal.feed(text: "\(esc)_Ga=t,f=100,i=2,m=1;\(pngBase64[..<pngSplit])\(esc)\\")
        pngTerminal.feed(text: "\(esc)_Gm=0;\(pngBase64[pngSplit...])\(esc)\\")
        #expect(lastResponse(pngDelegate) == "\(esc)_Gi=2;OK\(esc)\\")
        #expect(pngTerminal.kittyGraphicsRenderSnapshot().imagesById[2] != nil)

        // 3. o=z chunked transfer whose compressed stream grows beyond tight
        //    zlib compressBound (e.g., 20 empty stored blocks + 4-byte pixel) succeeds.
        //    RFC 1950 header (78 01) + 20 empty non-final stored blocks (00 00 00 FF FF)
        //    + final stored block with [9, 8, 7, 255] + Adler-32 checksum.
        var paddedZlib: [UInt8] = [0x78, 0x01]
        for _ in 0..<20 {
            paddedZlib += [0x00, 0x00, 0x00, 0xFF, 0xFF]
        }
        let pixel: [UInt8] = [9, 8, 7, 255]
        paddedZlib += [0x01, 0x04, 0x00, 0xFB, 0xFF] + pixel
        var adlerA: UInt32 = 1
        var adlerB: UInt32 = 0
        for byte in pixel {
            adlerA = (adlerA + UInt32(byte)) % 65_521
            adlerB = (adlerB + adlerA) % 65_521
        }
        let checksum = (adlerB << 16) | adlerA
        paddedZlib += [
            UInt8((checksum >> 24) & 0xFF),
            UInt8((checksum >> 16) & 0xFF),
            UInt8((checksum >> 8) & 0xFF),
            UInt8(checksum & 0xFF),
        ]
        #expect(paddedZlib.count > 100)
        let zlibBase64 = Data(paddedZlib).base64EncodedString()
        // Each chunk except the last must have a length that is a multiple of 4.
        let zlibSplit = zlibBase64.index(zlibBase64.startIndex, offsetBy: (zlibBase64.count / 8) * 4)
        let (zTerminal, zDelegate) = TerminalTestHarness.makeTerminal(cols: 40, rows: 10)
        zTerminal.feed(text: "\(esc)_Ga=t,f=32,s=1,v=1,i=3,o=z,m=1;\(zlibBase64[..<zlibSplit])\(esc)\\")
        zTerminal.feed(text: "\(esc)_Gm=0;\(zlibBase64[zlibSplit...])\(esc)\\")
        #expect(lastResponse(zDelegate) == "\(esc)_Gi=3;OK\(esc)\\")
        #expect(Array(zTerminal.kittyGraphicsRenderSnapshot().imagesById[3]?.rgba ?? []) == pixel)
    }

    @Test func titleAndIconStacksAreBounded() {
        let (terminal, delegate) = TerminalTestHarness.makeTerminal(cols: 40, rows: 10)
        withExtendedLifetime(delegate) {
            let totalPushes = Terminal.maximumTitleStackDepth + 20

            for index in 0..<totalPushes {
                terminal.feed(text: "\(esc)]0;title-\(index)\u{7}")
                terminal.setIconTitle(text: "icon-\(index)")
                terminal.feed(text: "\(esc)[22;0t")
            }

            #expect(terminal.terminalTitleStack.count == Terminal.maximumTitleStackDepth)
            #expect(terminal.terminalIconStack.count == Terminal.maximumTitleStackDepth)
            #expect(terminal.terminalTitleStack.last == "title-\(totalPushes - 1)")
            #expect(terminal.terminalIconStack.last == "icon-\(totalPushes - 1)")
            #expect(terminal.terminalTitleStack.first == "title-20")
            #expect(terminal.terminalIconStack.first == "icon-20")

            // Pop restores the most recently pushed title and icon title.
            terminal.feed(text: "\(esc)]0;current\u{7}")
            terminal.setIconTitle(text: "current-icon")
            terminal.feed(text: "\(esc)[23;0t")
            #expect(terminal.terminalTitle == "title-\(totalPushes - 1)")
            #expect(terminal.iconTitle == "icon-\(totalPushes - 1)")
            #expect(terminal.terminalTitleStack.count == Terminal.maximumTitleStackDepth - 1)
            #expect(terminal.terminalIconStack.count == Terminal.maximumTitleStackDepth - 1)
        }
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

        // Extreme aspect ratio (1x4000) with width=200px scales down cleanly within the row cap.
        let tallPng = try encodedImageData(width: 1, height: 4000, uti: "public.png")
        let boundedOptions = TerminalOptions(
            inlineImages: InlineImageConfiguration(maximumDisplayDimension: 200, maximumDisplayRows: 20)
        )
        let boundedView = makeView(options: boundedOptions)
        boundedView.feed(text: "\(esc)]1337;File=inline=1;width=200px:\(tallPng.base64EncodedString())\u{7}")
        let attached = attachedImageCount(in: boundedView)
        #expect(attached >= 1 && attached <= 20)

        // An image whose height exceeds maximumDisplayRows scales down to fit instead of vanishing.
        let portraitPng = try encodedImageData(width: 200, height: 1200, uti: "public.png")
        let rowCappedOptions = TerminalOptions(
            inlineImages: InlineImageConfiguration(maximumDisplayDimension: 4000, maximumDisplayRows: 8)
        )
        let rowCappedView = makeView(options: rowCappedOptions)
        rowCappedView.feed(text: "\(esc)]1337;File=inline=1;height=1200px:\(portraitPng.base64EncodedString())\u{7}")
        let rowCappedCount = attachedImageCount(in: rowCappedView)
        #expect(rowCappedCount >= 1 && rowCappedCount <= 8)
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

        // PNG does not subsample during decode, so maximumDecodedBytes rejects it.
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

    private func encodedFloatRgbaTiffData(width: Int, height: Int) throws -> Data {
        let floatCount = width * height * 4
        var floats = [Float](repeating: 0.5, count: floatCount)
        let pixels = Data(bytes: &floats, count: floatCount * MemoryLayout<Float>.stride)
        let provider = try #require(CGDataProvider(data: pixels as CFData))
        let bitmapInfo = CGBitmapInfo(rawValue:
            CGImageAlphaInfo.premultipliedLast.rawValue
            | CGBitmapInfo.floatComponents.rawValue
            | CGBitmapInfo.byteOrder32Little.rawValue)
        let cgImage = try #require(CGImage(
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
        let out = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(out, "public.tiff" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, cgImage, nil)
        #expect(CGImageDestinationFinalize(destination))
        return out as Data
    }

    @MainActor
    @Test func floatTiffAccountsForChannelDepthInInlineAndKittyDecoders() throws {
        // 64x64 32-bit float RGBA = 65,536 bytes (16 Bpp) vs 16,384 bytes at 4 Bpp.
        let tiffData = try encodedFloatRgbaTiffData(width: 64, height: 64)
        let source = try #require(CGImageSourceCreateWithData(tiffData as CFData, nil))

        // Limit between 4 Bpp (16,384) and 16 Bpp (65,536) must reject both decoders.
        let tightLimit = 32_768
        let tightOptions = TerminalOptions(
            kittyGraphics: KittyGraphicsConfiguration(maximumImageBytes: tightLimit),
            inlineImages: InlineImageConfiguration(maximumDecodedBytes: tightLimit)
        )
        let tightView = makeView(options: tightOptions)
        #expect(tightView.terminal.validatedKittyImageDimensions(source) == nil)
        #expect(TerminalView.decodeInlineImage(data: tiffData, terminal: tightView.terminal) == nil)

        // Raising the limit to >= 65,536 bytes accepts the 32-bit float RGBA TIFF.
        let sufficientLimit = 65_536
        let sufficientOptions = TerminalOptions(
            kittyGraphics: KittyGraphicsConfiguration(maximumImageBytes: sufficientLimit),
            inlineImages: InlineImageConfiguration(maximumDecodedBytes: sufficientLimit)
        )
        let sufficientView = makeView(options: sufficientOptions)
        let dims = try #require(sufficientView.terminal.validatedKittyImageDimensions(source))
        #expect(dims.width == 64 && dims.height == 64)
        #expect(TerminalView.decodeInlineImage(data: tiffData, terminal: sufficientView.terminal) != nil)
    }

    @Test func inlineImageSourceByteCeilingDoesNotDropBelowMaximumDecodedBytes() {
        let highLimit = 500 * 1024 * 1024
        let highConfig = InlineImageConfiguration(
            maximumDecodedBytes: highLimit,
            downsampleOversizedImages: true)
        let pngCeiling = TerminalView.inlineImageSourceByteCeiling(forType: "public.png", limits: highConfig)
        let jpegCeiling = TerminalView.inlineImageSourceByteCeiling(forType: "public.jpeg", limits: highConfig)
        let heicCeiling = TerminalView.inlineImageSourceByteCeiling(forType: "public.heic", limits: highConfig)

        #expect(pngCeiling == Int64(highLimit))
        #expect(jpegCeiling >= Int64(highLimit))
        #expect(jpegCeiling >= pngCeiling)
        #expect(heicCeiling >= pngCeiling)

        // Below 100 MiB, subsampled formats still get up to 4x maximumDecodedBytes (capped at 400 MiB).
        let mediumConfig = InlineImageConfiguration(
            maximumDecodedBytes: 64 * 1024 * 1024,
            downsampleOversizedImages: true)
        #expect(TerminalView.inlineImageSourceByteCeiling(forType: "public.jpeg", limits: mediumConfig) == Int64(256 * 1024 * 1024))
    }

    private func encodedGray16PngData(width: Int, height: Int) throws -> Data {
        let pixels = Data(repeating: 0x80, count: width * height * 2)
        let provider = try #require(CGDataProvider(data: pixels as CFData))
        let bitmapInfo = CGBitmapInfo(rawValue:
            CGImageAlphaInfo.none.rawValue | CGBitmapInfo.byteOrder16Big.rawValue)
        let cgImage = try #require(CGImage(
            width: width,
            height: height,
            bitsPerComponent: 16,
            bitsPerPixel: 16,
            bytesPerRow: width * 2,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent))
        let out = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, cgImage, nil)
        #expect(CGImageDestinationFinalize(destination))
        return out as Data
    }

    private func encodedProgressiveJpegData(width: Int, height: Int) throws -> Data {
        let pixels = Data(repeating: 200, count: width * height * 4)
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
        let destination = try #require(CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil))
        let props: [CFString: Any] = [
            kCGImagePropertyJFIFDictionary: [
                kCGImagePropertyJFIFIsProgressive: true,
            ],
        ]
        CGImageDestinationAddImage(destination, cgImage, props as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return out as Data
    }

    @MainActor
    @Test func sixteenBitGrayscalePngUsesChannelCountInBudgetEstimate() throws {
        // 64x64 16-bit grayscale is 2 Bpp raw and 4 Bpp RGBA (16,384 bytes), not 8 Bpp (32,768 bytes).
        let pngData = try encodedGray16PngData(width: 64, height: 64)
        let source = try #require(CGImageSourceCreateWithData(pngData as CFData, nil))

        let budget = 20_000
        let options = TerminalOptions(
            kittyGraphics: KittyGraphicsConfiguration(maximumImageBytes: budget),
            inlineImages: InlineImageConfiguration(maximumDecodedBytes: budget)
        )
        let view = makeView(options: options)
        let dims = try #require(view.terminal.validatedKittyImageDimensions(source))
        #expect(dims.width == 64 && dims.height == 64)
        #expect(TerminalView.decodeInlineImage(data: pngData, terminal: view.terminal) != nil)
    }

    /// Removes APP0 (JFIF) segments from a JPEG so ImageIO cannot rely on
    /// `kCGImagePropertyJFIFIsProgressive` and must inspect the SOF marker.
    private func stripJpegApp0Segments(_ data: Data) -> Data {
        let bytes = Array(data)
        guard bytes.count >= 4, bytes[0] == 0xFF, bytes[1] == 0xD8 else { return data }
        var out: [UInt8] = [0xFF, 0xD8]
        var i = 2
        while i + 1 < bytes.count {
            guard bytes[i] == 0xFF else {
                out.append(contentsOf: bytes[i...])
                break
            }
            let markerStart = i
            while i < bytes.count && bytes[i] == 0xFF { i += 1 }
            guard i < bytes.count else { break }
            let marker = bytes[i]
            i += 1
            if marker == 0xDA || marker == 0xD9 {
                out.append(contentsOf: bytes[markerStart...])
                break
            }
            if marker == 0x01 || (marker >= 0xD0 && marker <= 0xD8) {
                out.append(contentsOf: bytes[markerStart..<i])
                continue
            }
            guard i + 1 < bytes.count else { break }
            let length = (Int(bytes[i]) << 8) | Int(bytes[i + 1])
            guard length >= 2, i + length <= bytes.count else { break }
            let segmentEnd = i + length
            if marker != 0xE0 {
                out.append(contentsOf: bytes[markerStart..<segmentEnd])
            }
            i = segmentEnd
        }
        return Data(out)
    }

    @MainActor
    @Test func progressiveJpegIsRasterizedOnceInDecodeInlineImage() throws {
        let progressive = try encodedProgressiveJpegData(width: 64, height: 64)
        let baseline = try encodedImageData(width: 64, height: 64, uti: "public.jpeg")
        let strippedProgressive = stripJpegApp0Segments(progressive)

        // Direct SOF marker scanner tests covering progressive, baseline, fill bytes,
        // skipped APP/DQT segments, and malformed inputs.
        #expect(TerminalView.isProgressiveJpegData(progressive) == true)
        #expect(TerminalView.isProgressiveJpegData(strippedProgressive) == true)
        #expect(TerminalView.isProgressiveJpegData(baseline) == false)
        // Synthetic JPEG with APP1 segment, 0xFF fill bytes, and SOF2 / SOF0 markers.
        let syntheticProgressive = Data([
            0xFF, 0xD8,                         // SOI
            0xFF, 0xE1, 0x00, 0x04, 0x01, 0x02, // APP1 (length 4)
            0xFF, 0xFF, 0xC2, 0x00, 0x02,       // fill byte + SOF2 (progressive)
        ])
        let syntheticBaseline = Data([
            0xFF, 0xD8,                         // SOI
            0xFF, 0xE1, 0x00, 0x04, 0x01, 0x02, // APP1 (length 4)
            0xFF, 0xC0, 0x00, 0x02,             // SOF0 (baseline)
        ])
        #expect(TerminalView.isProgressiveJpegData(syntheticProgressive) == true)
        #expect(TerminalView.isProgressiveJpegData(syntheticBaseline) == false)
        #expect(TerminalView.isProgressiveJpegData(Data([0xFF, 0xD8, 0xFF])) == false)
        #expect(TerminalView.isProgressiveJpegData(Data("not a jpeg".utf8)) == false)

        let view = makeView()
        for sample in [progressive, strippedProgressive] {
            let image = try #require(TerminalView.decodeInlineImage(data: sample, terminal: view.terminal))
            var proposed = CGRect(origin: .zero, size: image.size)
            let cgImage = try #require(image.cgImage(forProposedRect: &proposed, context: nil, hints: nil))
            #expect(cgImage.width == 64 && cgImage.height == 64)
            // Rasterization converts the progressive JPEG into an 8-bit premultiplied RGBA bitmap.
            #expect(cgImage.bitsPerPixel == 32)
            #expect(cgImage.alphaInfo == .premultipliedLast)
        }
    }

    @MainActor
    @Test func osc1337SubsamplesOversizedJpegAtDctDivisorsWithoutRoundingRejection() throws {
        let defaultBudget = 64 * 1024 * 1024
        let plan9000 = try #require(TerminalView.subsampledInlineDecodePlan(
            width: 9000, height: 3000, bytesPerPixel: 4, maximumDecodedBytes: defaultBudget))
        #expect(plan9000.divisor == 2 && plan9000.maxPixelSize == 4500)

        let plan8000 = try #require(TerminalView.subsampledInlineDecodePlan(
            width: 8000, height: 8000, bytesPerPixel: 4, maximumDecodedBytes: defaultBudget))
        #expect(plan8000.divisor == 2 && plan8000.maxPixelSize == 4000)

        let planOdd = try #require(TerminalView.subsampledInlineDecodePlan(
            width: 101, height: 101, bytesPerPixel: 4, maximumDecodedBytes: 10_201))
        #expect(planOdd.divisor == 4 && planOdd.maxPixelSize == 25)

        // 900x300 JPEG at budget 671,088 mirrors the 9000x3000 / 64 MiB aspect ratio.
        let wideJpeg = try encodedImageData(width: 900, height: 300, uti: "public.jpeg")
        let wideView = makeView(options: TerminalOptions(
            inlineImages: InlineImageConfiguration(maximumDecodedBytes: 671_088)
        ))
        let decodedWide = try #require(TerminalView.decodeInlineImage(data: wideJpeg, terminal: wideView.terminal))
        var wideRect = CGRect(origin: .zero, size: decodedWide.size)
        let wideCG = try #require(decodedWide.cgImage(forProposedRect: &wideRect, context: nil, hints: nil))
        #expect(wideCG.width <= 450 && wideCG.height <= 150)
        #expect(wideCG.width * wideCG.height * 4 <= 671_088)

        // 101x101 JPEG (40,804 bytes) at budget 10,201 fits the 4x ceiling, exceeds
        // 1/2 subsampling (51x51x4 = 10,404), and steps down to 1/4 subsampling.
        let oddJpeg = try encodedImageData(width: 101, height: 101, uti: "public.jpeg")
        let oddView = makeView(options: TerminalOptions(
            inlineImages: InlineImageConfiguration(maximumDecodedBytes: 10_201)
        ))
        let decodedOdd = try #require(TerminalView.decodeInlineImage(data: oddJpeg, terminal: oddView.terminal))
        var oddRect = CGRect(origin: .zero, size: decodedOdd.size)
        let oddCG = try #require(decodedOdd.cgImage(forProposedRect: &oddRect, context: nil, hints: nil))
        #expect(oddCG.width <= 26 && oddCG.height <= 26)
        #expect(oddCG.width * oddCG.height * 4 <= 10_201)
    }

    @MainActor
    @Test func csiWindowResizeSequenceAndDirectResizeToCallsDoNotTrapMacTerminalView() {
        let view = makeView()
        view.feed(text: "\(esc)[8;24;80tOK")
        let cursor = view.terminal.getCursorLocation()
        #expect(cursor.x == 2)

        // Direct calls to both overloaded `.resizeTo` cases must not trap.
        #expect(view.windowCommand(source: view.terminal, command: .resizeTo(cols: 80, rows: 24)) == nil)
        #expect(view.windowCommand(source: view.terminal, command: .resizeTo(lines: 24)) == nil)
    }
    #endif
}
