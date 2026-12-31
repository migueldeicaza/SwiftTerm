//
//  KittyGraphicsCompositionTests.swift
//  SwiftTermTests
//
//  Verifies Kitty graphics pixel composition (overwrite and straight-alpha
//  blending across Accelerate and MutableSpan paths), copy-on-write avoidance
//  for uniquely owned frames, snapshot isolation, and animation state invariants.
//

import Foundation
import Testing

@testable import SwiftTerm

@Suite(.serialized)
struct KittyGraphicsCompositionTests {
    private func send(
        _ terminal: Terminal,
        control: String,
        payload: [UInt8] = []
    ) {
        let encoded = Data(payload).base64EncodedString()
        terminal.feed(text: "\u{1b}_G\(control);\(encoded)\u{1b}\\")
    }

    private func response(_ delegate: TerminalTestDelegate) -> [UInt8] {
        delegate.sentData.flatMap { $0 }
    }

    /// Reads the element-storage address of an image's frame without keeping a
    /// local `[UInt8]` alive in the caller's Debug stack frame.
    private func storageAddress(
        in terminal: Terminal,
        imageId: UInt32,
        frameIndex: Int = 0
    ) -> UInt? {
        guard let image = terminal.kittyGraphicsState.imagesById[imageId] else {
            return nil
        }
        if let animation = image.animation, frameIndex < animation.frames.count {
            return animation.frames[frameIndex].rgba.withUnsafeBufferPointer {
                UInt(bitPattern: $0.baseAddress)
            }
        }
        guard frameIndex == 0, case .rgba(let bytes, _, _) = image.payload else {
            return nil
        }
        return bytes.withUnsafeBufferPointer { UInt(bitPattern: $0.baseAddress) }
    }

    private func storageAddress(_ bytes: [UInt8]) -> UInt {
        bytes.withUnsafeBufferPointer { UInt(bitPattern: $0.baseAddress) }
    }

    /// Reference straight-alpha Porter-Duff source-over blend with consistent
    /// `(0, 0, 0, 0)` canonicalization when both source and destination are
    /// completely transparent.
    private func referenceBlendPixel(
        sr: UInt8, sg: UInt8, sb: UInt8, sa: UInt8,
        dr: UInt8, dg: UInt8, db: UInt8, da: UInt8
    ) -> (UInt8, UInt8, UInt8, UInt8) {
        if sa == 0 {
            if da == 0 {
                return (0, 0, 0, 0)
            }
            return (dr, dg, db, da)
        }
        if sa == 255 || da == 0 {
            return (sr, sg, sb, sa)
        }
        let sA = Int(sa)
        let dA = Int(da)
        let inv = 255 - sA
        let numA = sA * 255 + dA * inv
        let outA = (numA + 127) / 255
        let r = (Int(sr) * sA * 255 + Int(dr) * dA * inv + numA / 2) / numA
        let g = (Int(sg) * sA * 255 + Int(dg) * dA * inv + numA / 2) / numA
        let b = (Int(sb) * sA * 255 + Int(db) * dA * inv + numA / 2) / numA
        return (
            UInt8(min(255, r)),
            UInt8(min(255, g)),
            UInt8(min(255, b)),
            UInt8(min(255, outA))
        )
    }

    private final class AnimationTimerDelegate: TerminalDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private var _frameChangedCount = 0
        private var semaphore: DispatchSemaphore?

        var frameChangedCount: Int {
            lock.lock()
            defer { lock.unlock() }
            return _frameChangedCount
        }

        func installSemaphore(_ sem: DispatchSemaphore?) {
            lock.lock()
            semaphore = sem
            lock.unlock()
        }

        func send(source: Terminal, data: ArraySlice<UInt8>) {}

        func kittyGraphicsAnimationFrameChanged(source: Terminal) {
            lock.lock()
            _frameChangedCount += 1
            let sem = semaphore
            lock.unlock()
            sem?.signal()
        }
    }

    // MARK: - Direct Overwrite Composition

    @Test func composeKittyPixelsFullCanvasOverwrite() {
        let (terminal, _) = TerminalTestHarness.makeTerminal()
        var dst = [UInt8](repeating: 10, count: 4 * 3 * 4)
        let src: [UInt8] = (0..<(4 * 3 * 4)).map { UInt8(truncatingIfNeeded: $0 &+ 1) }

        terminal.composeKittyPixels(
            destination: &dst,
            destinationWidth: 4,
            destinationHeight: 3,
            source: src,
            sourceWidth: 4,
            sourceHeight: 3,
            destinationX: 0,
            destinationY: 0,
            overwrite: true)

        #expect(dst == src)
    }

    @Test func composeKittyPixelsPartialAndClippedOverwrite() {
        let (terminal, _) = TerminalTestHarness.makeTerminal()
        // 4x3 destination initialized to (1, 2, 3, 255)
        var dst = [UInt8]()
        for _ in 0..<(4 * 3) {
            dst += [1, 2, 3, 255]
        }
        // 2x2 source with distinct pixels
        let src: [UInt8] = [
            10, 11, 12, 255,   20, 21, 22, 128,
            30, 31, 32, 64,    40, 41, 42, 0
        ]

        // Negative offset (-1, -1): only bottom-right pixel (40,41,42,0) lands at (0,0)
        terminal.composeKittyPixels(
            destination: &dst,
            destinationWidth: 4,
            destinationHeight: 3,
            source: src,
            sourceWidth: 2,
            sourceHeight: 2,
            destinationX: -1,
            destinationY: -1,
            overwrite: true)
        #expect(Array(dst[0..<4]) == [40, 41, 42, 0])
        #expect(Array(dst[4..<8]) == [1, 2, 3, 255])

        // Bottom-right overflow (3, 2): only top-left pixel (10,11,12,255) lands at (3,2)
        terminal.composeKittyPixels(
            destination: &dst,
            destinationWidth: 4,
            destinationHeight: 3,
            source: src,
            sourceWidth: 2,
            sourceHeight: 2,
            destinationX: 3,
            destinationY: 2,
            overwrite: true)
        let lastOffset = (2 * 4 + 3) * 4
        #expect(Array(dst[lastOffset..<(lastOffset + 4)]) == [10, 11, 12, 255])

        // Completely out-of-bounds is a no-op
        let snapshot = dst
        terminal.composeKittyPixels(
            destination: &dst,
            destinationWidth: 4,
            destinationHeight: 3,
            source: src,
            sourceWidth: 2,
            sourceHeight: 2,
            destinationX: 4,
            destinationY: 0,
            overwrite: true)
        #expect(dst == snapshot)
    }

    @Test func composeKittyCanvasPixelsPartialOverwrite() {
        let (terminal, _) = TerminalTestHarness.makeTerminal()
        let width = 4, height = 4
        var dst = [UInt8](repeating: 9, count: width * height * 4)
        var src = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                src[i] = UInt8(x * 10 + 1)
                src[i + 1] = UInt8(y * 10 + 2)
                src[i + 2] = 77
                src[i + 3] = 200
            }
        }

        terminal.composeKittyCanvasPixels(
            destination: &dst,
            source: src,
            canvasWidth: width,
            width: 2,
            height: 2,
            sourceX: 1,
            sourceY: 2,
            destinationX: 2,
            destinationY: 1,
            overwrite: true)

        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                if x >= 2 && x < 4 && y >= 1 && y < 3 {
                    let sx = 1 + (x - 2)
                    let sy = 2 + (y - 1)
                    let si = (sy * width + sx) * 4
                    #expect(Array(dst[i..<(i + 4)]) == Array(src[si..<(si + 4)]))
                } else {
                    #expect(Array(dst[i..<(i + 4)]) == [9, 9, 9, 9])
                }
            }
        }
    }

    @Test func composeKittyCanvasPixelsInPlaceOverwrite() {
        let (terminal, _) = TerminalTestHarness.makeTerminal()
        let width = 4, height = 4
        var canvas = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                canvas[i] = UInt8(x + 1)
                canvas[i + 1] = UInt8(y + 10)
                canvas[i + 2] = UInt8(x * 4 + y)
                canvas[i + 3] = 255
            }
        }
        let before = canvas

        // Horizontally adjacent non-overlapping 2x2 copy: (0,0) -> (2,0)
        terminal.composeKittyCanvasPixelsInPlace(
            canvas: &canvas,
            canvasWidth: width,
            width: 2,
            height: 2,
            sourceX: 0,
            sourceY: 0,
            destinationX: 2,
            destinationY: 0,
            overwrite: true)

        for y in 0..<2 {
            for x in 0..<2 {
                let srcI = (y * width + x) * 4
                let dstI = (y * width + (x + 2)) * 4
                #expect(Array(canvas[srcI..<(srcI + 4)]) == Array(before[srcI..<(srcI + 4)]))
                #expect(Array(canvas[dstI..<(dstI + 4)]) == Array(before[srcI..<(srcI + 4)]))
            }
        }

        // Vertically separated non-overlapping 4x1 copy: row 0 -> row 3
        let beforeVertical = canvas
        terminal.composeKittyCanvasPixelsInPlace(
            canvas: &canvas,
            canvasWidth: width,
            width: 4,
            height: 1,
            sourceX: 0,
            sourceY: 0,
            destinationX: 0,
            destinationY: 3,
            overwrite: true)
        #expect(Array(canvas[(3 * width * 4)..<(4 * width * 4)]) == Array(beforeVertical[0..<(width * 4)]))
    }

    // MARK: - Alpha-Blended Composition

    @Test func composeKittyPixelsAlphaBlendEdgeCases() {
        let (terminal, _) = TerminalTestHarness.makeTerminal()
        // 6 pixels covering every branch:
        // 0: sa=0 over opaque -> unchanged
        // 1: sa=0 over da=0 with non-zero hidden dst RGB -> canonical (0,0,0,0)
        // 2: sa=255 over semi-transparent -> copies src
        // 3: semi-transparent over da=0 -> copies src
        // 4: semi-transparent (sa=128) over opaque (da=255)
        // 5: semi-transparent (sa=100) over semi-transparent (da=150)
        var dst: [UInt8] = [
            10, 20, 30, 255,
            99, 88, 77, 0,
            40, 50, 60, 128,
            11, 22, 33, 0,
            0, 100, 200, 255,
            20, 200, 50, 150,
        ]
        let src: [UInt8] = [
            250, 240, 230, 0,
            123, 45, 67, 0,
            200, 150, 100, 255,
            80, 90, 100, 120,
            200, 50, 10, 128,
            240, 40, 180, 100,
        ]
        let initialDst = dst

        terminal.composeKittyPixels(
            destination: &dst,
            destinationWidth: 6,
            destinationHeight: 1,
            source: src,
            sourceWidth: 6,
            sourceHeight: 1,
            destinationX: 0,
            destinationY: 0,
            overwrite: false)

        // Exact edge-case pixels 0..3
        #expect(Array(dst[0..<4]) == [10, 20, 30, 255])
        #expect(Array(dst[4..<8]) == [0, 0, 0, 0])
        #expect(Array(dst[8..<12]) == [200, 150, 100, 255])
        #expect(Array(dst[12..<16]) == [80, 90, 100, 120])

        // Semi-transparent pixels 4..5: exact alpha, color within 1 LSB of integer reference
        for p in 4..<6 {
            let i = p * 4
            let exp = referenceBlendPixel(
                sr: src[i], sg: src[i + 1], sb: src[i + 2], sa: src[i + 3],
                dr: initialDst[i], dg: initialDst[i + 1], db: initialDst[i + 2], da: initialDst[i + 3])
            #expect(dst[i + 3] == exp.3)
            #expect(abs(Int(dst[i]) - Int(exp.0)) <= 1)
            #expect(abs(Int(dst[i + 1]) - Int(exp.1)) <= 1)
            #expect(abs(Int(dst[i + 2]) - Int(exp.2)) <= 1)
        }
    }

    #if canImport(Accelerate)
    @Test func accelerateBlendMatchesReferenceWithinOneLSB() {
        let samples: [UInt8] = [0, 1, 2, 127, 128, 254, 255]
        let colors: [UInt8] = [0, 73, 128, 255]
        var src: [UInt8] = []
        var dst: [UInt8] = []
        var expected: [UInt8] = []

        for sa in samples {
            for da in samples {
                for sr in colors {
                    for dr in colors {
                        let sg = 255 &- sr
                        let sb: UInt8 = 100
                        let dg = 255 &- dr
                        let db: UInt8 = 200
                        src += [sr, sg, sb, sa]
                        dst += [dr, dg, db, da]
                        let e = referenceBlendPixel(
                            sr: sr, sg: sg, sb: sb, sa: sa,
                            dr: dr, dg: dg, db: db, da: da)
                        expected += [e.0, e.1, e.2, e.3]
                    }
                }
            }
        }

        let pixelCount = src.count / 4
        var outTwoBuffer = dst
        Terminal.blendKittyRectWithAccelerate(
            destination: &outTwoBuffer,
            destinationStrideBytes: pixelCount * 4,
            destinationOffsetBytes: 0,
            source: src,
            sourceStrideBytes: pixelCount * 4,
            sourceOffsetBytes: 0,
            width: pixelCount,
            height: 1)

        // Side-by-side in-place layout: [src | dst] on a single row of 2 * pixelCount pixels.
        var canvas = src + dst
        Terminal.blendKittyRectInPlaceWithAccelerate(
            canvas: &canvas,
            strideBytes: pixelCount * 2 * 4,
            destinationOffsetBytes: pixelCount * 4,
            sourceOffsetBytes: 0,
            width: pixelCount,
            height: 1)
        let outInPlace = Array(canvas[(pixelCount * 4)...])

        #expect(Array(canvas[0..<(pixelCount * 4)]) == src, "source half must remain untouched")
        #expect(outTwoBuffer == outInPlace)

        for i in stride(from: 0, to: expected.count, by: 4) {
            #expect(outTwoBuffer[i + 3] == expected[i + 3], "alpha must be exact at pixel \(i / 4)")
            #expect(abs(Int(outTwoBuffer[i]) - Int(expected[i])) <= 1)
            #expect(abs(Int(outTwoBuffer[i + 1]) - Int(expected[i + 1])) <= 1)
            #expect(abs(Int(outTwoBuffer[i + 2]) - Int(expected[i + 2])) <= 1)
        }
    }

    @Test func accelerateBlendMultiStripeInPlace() {
        // 130 rows forces 3 stripes (64 + 64 + 2) with side-by-side non-overlapping rects.
        let canvasWidth = 16
        let height = 130
        let rectWidth = 8
        var canvas = [UInt8](repeating: 0, count: canvasWidth * height * 4)
        for y in 0..<height {
            for x in 0..<rectWidth {
                let srcI = (y * canvasWidth + x) * 4
                canvas[srcI] = UInt8(truncatingIfNeeded: x * 31 + y)
                canvas[srcI + 1] = UInt8(truncatingIfNeeded: y * 7)
                canvas[srcI + 2] = 180
                canvas[srcI + 3] = UInt8((x * 37 + y * 13) % 256)

                let dstI = (y * canvasWidth + rectWidth + x) * 4
                canvas[dstI] = 40
                canvas[dstI + 1] = UInt8(truncatingIfNeeded: 255 - y)
                canvas[dstI + 2] = 90
                canvas[dstI + 3] = UInt8((x * 29 + y * 17 + 1) % 256)
            }
        }
        let before = canvas

        Terminal.blendKittyRectInPlaceWithAccelerate(
            canvas: &canvas,
            strideBytes: canvasWidth * 4,
            destinationOffsetBytes: rectWidth * 4,
            sourceOffsetBytes: 0,
            width: rectWidth,
            height: height)

        for y in 0..<height {
            for x in 0..<rectWidth {
                let srcI = (y * canvasWidth + x) * 4
                let dstI = (y * canvasWidth + rectWidth + x) * 4
                #expect(Array(canvas[srcI..<(srcI + 4)]) == Array(before[srcI..<(srcI + 4)]))
                let exp = referenceBlendPixel(
                    sr: before[srcI], sg: before[srcI + 1], sb: before[srcI + 2], sa: before[srcI + 3],
                    dr: before[dstI], dg: before[dstI + 1], db: before[dstI + 2], da: before[dstI + 3])
                #expect(canvas[dstI + 3] == exp.3)
                #expect(abs(Int(canvas[dstI]) - Int(exp.0)) <= 1)
                #expect(abs(Int(canvas[dstI + 1]) - Int(exp.1)) <= 1)
                #expect(abs(Int(canvas[dstI + 2]) - Int(exp.2)) <= 1)
            }
        }
    }
    #endif

    @Test func spanBlendMatchesReferenceBitExact() {
        guard #available(macOS 26.0, iOS 26.0, tvOS 26.0, visionOS 26.0, watchOS 26.0, *) else {
            return
        }
        let samples: [UInt8] = [0, 1, 2, 127, 128, 254, 255]
        let colors: [UInt8] = [0, 73, 128, 255]
        var src: [UInt8] = []
        var dst: [UInt8] = []
        var expected: [UInt8] = []

        for sa in samples {
            for da in samples {
                for sr in colors {
                    for dr in colors {
                        let sg = 255 &- sr
                        let sb: UInt8 = 100
                        let dg = 255 &- dr
                        let db: UInt8 = 200
                        src += [sr, sg, sb, sa]
                        dst += [dr, dg, db, da]
                        let e = referenceBlendPixel(
                            sr: sr, sg: sg, sb: sb, sa: sa,
                            dr: dr, dg: dg, db: db, da: da)
                        expected += [e.0, e.1, e.2, e.3]
                    }
                }
            }
        }

        let rowBytes = src.count
        var outTwoBuffer = dst
        Terminal.blendKittyRectWithSpan(
            destination: &outTwoBuffer,
            destinationStrideBytes: rowBytes,
            destinationOffsetBytes: 0,
            source: src,
            sourceStrideBytes: rowBytes,
            sourceOffsetBytes: 0,
            rowBytes: rowBytes,
            height: 1)
        #expect(outTwoBuffer == expected)

        var canvas = src + dst
        Terminal.blendKittyRectInPlaceWithSpan(
            canvas: &canvas,
            strideBytes: rowBytes * 2,
            destinationOffsetBytes: rowBytes,
            sourceOffsetBytes: 0,
            rowBytes: rowBytes,
            height: 1)
        #expect(Array(canvas[0..<rowBytes]) == src)
        #expect(Array(canvas[rowBytes...]) == expected)
    }

    // MARK: - Protocol-Level a=f and a=c Behavior

    @Test func animationFrameBackgroundFillsComposeSourcePixels() throws {
        let (terminal, _) = TerminalTestHarness.makeTerminal()
        // 2x2 root image
        send(terminal, control: "a=t,f=32,s=2,v=2,i=1",
             payload: [UInt8](repeating: 255, count: 16))

        // Frame 2: default uniform background (Y=0 -> 0,0,0,0), partial 1x1 at (1,0), overwrite (X=1)
        send(terminal, control: "a=f,f=32,s=1,v=1,i=1,x=1,y=0,X=1",
             payload: [90, 80, 70, 255])
        send(terminal, control: "a=a,i=1,c=2")
        let frame2 = try #require(terminal.kittyGraphicsRenderSnapshot().imagesById[1]).rgba
        #expect(Array(frame2[0..<4]) == [0, 0, 0, 0])
        #expect(Array(frame2[4..<8]) == [90, 80, 70, 255])
        #expect(Array(frame2[8..<16]) == [UInt8](repeating: 0, count: 8))

        // Frame 3: non-uniform background Y=0x112233FF, partial 1x1 semi-alpha blend (X=0) at (0,1)
        let bg: UInt32 = 0x112233FF
        send(terminal, control: "a=f,f=32,s=1,v=1,i=1,x=0,y=1,Y=\(bg),X=0",
             payload: [200, 100, 50, 128])
        send(terminal, control: "a=a,i=1,c=3")
        let frame3 = try #require(terminal.kittyGraphicsRenderSnapshot().imagesById[1]).rgba
        #expect(Array(frame3[0..<4]) == [0x11, 0x22, 0x33, 0xFF])
        #expect(Array(frame3[4..<8]) == [0x11, 0x22, 0x33, 0xFF])
        #expect(Array(frame3[12..<16]) == [0x11, 0x22, 0x33, 0xFF])

        let blended = referenceBlendPixel(
            sr: 200, sg: 100, sb: 50, sa: 128,
            dr: 0x11, dg: 0x22, db: 0x33, da: 0xFF)
        #expect(frame3[11] == blended.3)
        #expect(abs(Int(frame3[8]) - Int(blended.0)) <= 1)
        #expect(abs(Int(frame3[9]) - Int(blended.1)) <= 1)
        #expect(abs(Int(frame3[10]) - Int(blended.2)) <= 1)
    }

    @Test func animationFrameOnRunningAnimationKeepsRealTimerAlive() throws {
        // Mirrors `animationTimerNotifiesDelegateWhileIdle`: the image must be
        // placed and running, and we must wait for the real timer after `a=f`
        // (calling `fireKittyAnimationTimer` or `kittyGraphicsAdvanceAnimations`
        // would mask a detached-image bug inside `handleKittyAnimationFrame`).
        let delegate = AnimationTimerDelegate()
        let firstTick = DispatchSemaphore(value: 0)
        delegate.installSemaphore(firstTick)
        let terminal = Terminal(delegate: delegate, options: TerminalOptions())

        terminal.terminalLock.withLock {
            send(terminal, control: "a=T,f=32,s=2,v=1,i=42,c=1,r=1,C=1,q=2",
                 payload: [230, 50, 50, 255, 10, 20, 30, 255])
            send(terminal, control: "a=f,f=32,s=2,v=1,i=42,z=25,X=1,q=2",
                 payload: [50, 120, 240, 255, 40, 50, 60, 255])
            send(terminal, control: "a=a,i=42,r=1,z=25,q=2")
            send(terminal, control: "a=a,i=42,s=3,v=1,q=2")
        }

        let initialResult = firstTick.wait(timeout: .now() + .seconds(2))
        #expect(initialResult == .success)

        // Now send both an in-place frame edit and a new frame while the
        // animation is running, then wait for a real timer tick afterward.
        let postEditTick = DispatchSemaphore(value: 0)
        delegate.installSemaphore(postEditTick)
        let countBeforeEdit = delegate.frameChangedCount
        terminal.terminalLock.withLock {
            send(terminal, control: "a=f,f=32,s=1,v=1,i=42,r=2,x=0,X=1,q=2",
                 payload: [1, 2, 3, 255])
            send(terminal, control: "a=f,f=32,s=2,v=1,i=42,z=25,X=1,q=2",
                 payload: [70, 80, 90, 255, 100, 110, 120, 255])
        }

        let afterEditResult = postEditTick.wait(timeout: .now() + .seconds(2))
        terminal.terminalLock.withLock {
            send(terminal, control: "a=a,i=42,s=1,q=2")
        }
        delegate.installSemaphore(nil)

        #expect(afterEditResult == .success, "real animation timer must keep firing after a=f")
        #expect(delegate.frameChangedCount > countBeforeEdit)
    }

    @Test func animationFrameEnospcPreservesExistingFrames() throws {
        // 8 bytes holds 2 frames of 1x1 RGBA (4 bytes each), but rejects a 3rd.
        let configuration = KittyGraphicsConfiguration(storageLimitBytesPerScreen: 8)
        let (terminal, delegate) = TerminalTestHarness.makeTerminal(kittyGraphics: configuration)
        send(terminal, control: "a=t,f=32,s=1,v=1,i=1", payload: [1, 2, 3, 255])
        send(terminal, control: "a=f,f=32,s=1,v=1,i=1,z=50,X=1", payload: [4, 5, 6, 255])

        delegate.clearSentData()
        send(terminal, control: "a=f,f=32,s=1,v=1,i=1,z=60,X=1", payload: [7, 8, 9, 255])

        let reply = String(decoding: response(delegate), as: UTF8.self)
        #expect(reply.contains("ENOSPC"))

        let stored = try #require(terminal.kittyGraphicsState.imagesById[1])
        let animation = try #require(stored.animation)
        #expect(animation.frames.count == 2)
        #expect(animation.frames[0].rgba == [1, 2, 3, 255])
        #expect(animation.frames[1].rgba == [4, 5, 6, 255])
        #expect(animation.frames[1].gapMilliseconds == 50)
        #expect(stored.byteSize == 8)
        #expect(terminal.kittyGraphicsState.totalImageBytes == 8)
    }

    @Test func animationEditsUpdateContentGenerationGapAndTotals() throws {
        let (terminal, _) = TerminalTestHarness.makeTerminal()
        send(terminal, control: "a=t,f=32,s=2,v=1,i=1",
             payload: [10, 20, 30, 255, 40, 50, 60, 255])
        send(terminal, control: "a=f,f=32,s=2,v=1,i=1,z=30,X=1",
             payload: [1, 2, 3, 255, 4, 5, 6, 255])
        send(terminal, control: "a=a,i=1,c=2")

        let storedBefore = try #require(terminal.kittyGraphicsState.imagesById[1])
        #expect(storedBefore.byteSize == 16)
        #expect(terminal.kittyGraphicsState.totalImageBytes == 16)
        #expect(storedBefore.animation?.frames[1].gapMilliseconds == 30)
        let genBefore = storedBefore.contentGeneration

        // Edit displayed frame 2 with a new gap z=75
        send(terminal, control: "a=f,f=32,s=1,v=1,i=1,r=2,x=1,z=75,X=1",
             payload: [99, 98, 97, 255])
        let storedAfterF = try #require(terminal.kittyGraphicsState.imagesById[1])
        #expect(storedAfterF.contentGeneration > genBefore)
        #expect(storedAfterF.animation?.frames[1].gapMilliseconds == 75)
        #expect(storedAfterF.animation?.frameShownAtNanoseconds == nil)
        #expect(storedAfterF.animation?.frames[1].rgba == [1, 2, 3, 255, 99, 98, 97, 255])

        // Compose onto displayed frame 2 (a=c) must also bump contentGeneration
        let genBeforeC = storedAfterF.contentGeneration
        send(terminal, control: "a=c,i=1,r=1,c=2,x=0,y=0,w=1,h=1,X=0,Y=0,C=1")
        let storedAfterC = try #require(terminal.kittyGraphicsState.imagesById[1])
        #expect(storedAfterC.contentGeneration > genBeforeC)
        #expect(storedAfterC.animation?.frames[1].rgba == [10, 20, 30, 255, 99, 98, 97, 255])
    }

    @Test func oneFrameAnimationCollapsesCleanlyOnCompose() throws {
        let (terminal, delegate) = TerminalTestHarness.makeTerminal()
        send(terminal, control: "a=t,f=32,s=2,v=1,i=1",
             payload: [200, 100, 50, 255, 10, 20, 30, 255])
        // Editing frame 1 creates a 1-frame KittyGraphicsAnimation.
        send(terminal, control: "a=f,f=32,s=1,v=1,i=1,r=1,x=0,X=1",
             payload: [255, 0, 0, 128])
        #expect(terminal.kittyGraphicsState.imagesById[1]?.animation?.frames.count == 1)

        let genBefore = try #require(terminal.kittyGraphicsState.imagesById[1]).contentGeneration
        delegate.clearSentData()
        // Blend pixel 0 (255,0,0,128) onto pixel 1 (10,20,30,255) within frame 1.
        send(terminal, control: "a=c,i=1,r=1,c=1,x=1,y=0,w=1,h=1,X=0,Y=0,C=0")
        #expect(response(delegate) == Array("\u{1b}_Gi=1;OK\u{1b}\\".utf8))

        let stored = try #require(terminal.kittyGraphicsState.imagesById[1])
        #expect(stored.animation == nil, "a=c on a 1-frame animation must collapse animation back to nil")
        #expect(stored.contentGeneration > genBefore)

        let rgba = try #require(terminal.kittyGraphicsRenderSnapshot().imagesById[1]).rgba
        #expect(Array(rgba[0..<4]) == [255, 0, 0, 128])
        let exp = referenceBlendPixel(
            sr: 255, sg: 0, sb: 0, sa: 128,
            dr: 10, dg: 20, db: 30, da: 255)
        #expect(rgba[7] == exp.3)
        #expect(abs(Int(rgba[4]) - Int(exp.0)) <= 1)
        #expect(abs(Int(rgba[5]) - Int(exp.1)) <= 1)
        #expect(abs(Int(rgba[6]) - Int(exp.2)) <= 1)
    }

    // MARK: - CoW Avoidance and Snapshot Isolation

    @Test func uniqueFramesMutateInPlaceWithoutCoW() throws {
        let (terminal, _) = TerminalTestHarness.makeTerminal()
        // 4x1 root image
        send(terminal, control: "a=t,f=32,s=4,v=1,i=1", payload: [
            10, 20, 30, 255,  40, 50, 60, 255,
            70, 80, 90, 255,  100, 110, 120, 255,
        ])

        // 1. Root-only same-frame a=c (overwrite and blend) mutates in place.
        let rootAddr = try #require(storageAddress(in: terminal, imageId: 1, frameIndex: 0))
        send(terminal, control: "a=c,i=1,r=1,c=1,x=2,y=0,w=1,h=1,X=0,Y=0,C=1")
        #expect(storageAddress(in: terminal, imageId: 1, frameIndex: 0) == rootAddr)
        send(terminal, control: "a=c,i=1,r=1,c=1,x=3,y=0,w=1,h=1,X=1,Y=0,C=0")
        #expect(storageAddress(in: terminal, imageId: 1, frameIndex: 0) == rootAddr)

        // 2. Partial a=f on frame 1 (creating 1-frame animation) mutates in place.
        send(terminal, control: "a=f,f=32,s=1,v=1,i=1,r=1,x=0,X=1",
             payload: [1, 2, 3, 255])
        #expect(storageAddress(in: terminal, imageId: 1, frameIndex: 0) == rootAddr)

        // 3. Same-frame a=c on 1-frame animation mutates in place.
        send(terminal, control: "a=c,i=1,r=1,c=1,x=2,y=0,w=1,h=1,X=0,Y=0,C=1")
        #expect(storageAddress(in: terminal, imageId: 1, frameIndex: 0) == rootAddr)

        // 4. Add uniquely owned frame 2 (from background, not baseFrame copy).
        send(terminal, control: "a=f,f=32,s=1,v=1,i=1,x=0,X=1",
             payload: [200, 100, 50, 128])
        let frame1Addr = try #require(storageAddress(in: terminal, imageId: 1, frameIndex: 0))
        let frame2Addr = try #require(storageAddress(in: terminal, imageId: 1, frameIndex: 1))

        // Partial a=f edit on frame 1 and frame 2 mutate in place.
        send(terminal, control: "a=f,f=32,s=1,v=1,i=1,r=1,x=1,X=0",
             payload: [50, 60, 70, 128])
        #expect(storageAddress(in: terminal, imageId: 1, frameIndex: 0) == frame1Addr)
        send(terminal, control: "a=f,f=32,s=1,v=1,i=1,r=2,x=1,X=1",
             payload: [80, 90, 100, 255])
        #expect(storageAddress(in: terminal, imageId: 1, frameIndex: 1) == frame2Addr)

        // Same-frame and cross-frame partial a=c on uniquely owned frame 2 mutate in place.
        send(terminal, control: "a=c,i=1,r=2,c=2,x=2,y=0,w=1,h=1,X=0,Y=0,C=1")
        #expect(storageAddress(in: terminal, imageId: 1, frameIndex: 1) == frame2Addr)
        send(terminal, control: "a=c,i=1,r=1,c=2,x=3,y=0,w=1,h=1,X=0,Y=0,C=0")
        #expect(storageAddress(in: terminal, imageId: 1, frameIndex: 1) == frame2Addr)
    }

    @Test func snapshotIsolationPreservesPixelsAcrossOverwriteAndBlend() throws {
        let (terminal, _) = TerminalTestHarness.makeTerminal()
        let initial: [UInt8] = [
            10, 20, 30, 255,  40, 50, 60, 255,
            70, 80, 90, 255,  100, 110, 120, 255,
        ]
        send(terminal, control: "a=T,f=32,s=4,v=1,i=1,C=1", payload: initial)

        // Hold snapshot of root frame, then do same-frame a=c overwrite.
        let snap1 = try #require(terminal.kittyGraphicsRenderSnapshot().imagesById[1])
        send(terminal, control: "a=c,i=1,r=1,c=1,x=2,y=0,w=1,h=1,X=0,Y=0,C=1")
        #expect(snap1.rgba == initial)
        #expect(storageAddress(snap1.rgba) != storageAddress(in: terminal, imageId: 1, frameIndex: 0))

        // Add frame 2, display it, hold snapshot, then partial a=f blend and cross-frame a=c overwrite.
        send(terminal, control: "a=f,f=32,s=4,v=1,i=1,X=1", payload: [
            200, 100, 50, 255,  10, 20, 30, 255,
            40, 50, 60, 255,    70, 80, 90, 255,
        ])
        send(terminal, control: "a=a,i=1,c=2")
        let snap2 = try #require(terminal.kittyGraphicsRenderSnapshot().imagesById[1])
        let snap2Expected = snap2.rgba

        send(terminal, control: "a=f,f=32,s=1,v=1,i=1,r=2,x=0,X=0",
             payload: [0, 255, 0, 128])
        #expect(snap2.rgba == snap2Expected)
        #expect(storageAddress(snap2.rgba) != storageAddress(in: terminal, imageId: 1, frameIndex: 1))

        let snap3 = try #require(terminal.kittyGraphicsRenderSnapshot().imagesById[1])
        let snap3Expected = snap3.rgba
        send(terminal, control: "a=c,i=1,r=1,c=2,w=4,h=1,C=1")
        #expect(snap3.rgba == snap3Expected)
        #expect(storageAddress(snap3.rgba) != storageAddress(in: terminal, imageId: 1, frameIndex: 1))
    }
}
