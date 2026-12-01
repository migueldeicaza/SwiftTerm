//
//  UntrustedInputLimitsTests.swift
//  SwiftTermTests
//
//  Regression tests for Sixel limits, Kitty zlib decompression & chunking,
//  OSC/APC parser caps, and window title stack depth bounds.
//

import Foundation
import Testing
@testable import SwiftTerm

#if canImport(Compression)
import Compression
#endif
#if os(macOS)
import AppKit
#endif

@Suite("Untrusted input limits")
struct UntrustedInputLimitsTests {
    private let esc = "\u{1b}"

    #if canImport(Compression)
    private func zlibCompress(_ input: [UInt8]) -> Data {
        var adlerA: UInt32 = 1
        var adlerB: UInt32 = 0
        for byte in input {
            adlerA = (adlerA + UInt32(byte)) % 65_521
            adlerB = (adlerB + adlerA) % 65_521
        }
        let adler = (adlerB << 16) | adlerA

        let dstCapacity = max(64, input.count + input.count / 10 + 64)
        var dst = [UInt8](repeating: 0, count: dstCapacity)
        let compressedCount = input.withUnsafeBytes { srcPtr in
            dst.withUnsafeMutableBytes { dstPtr in
                compression_encode_buffer(
                    dstPtr.bindMemory(to: UInt8.self).baseAddress!,
                    dstCapacity,
                    srcPtr.bindMemory(to: UInt8.self).baseAddress ?? UnsafePointer<UInt8>(bitPattern: 1)!,
                    input.count,
                    nil,
                    COMPRESSION_ZLIB)
            }
        }
        precondition(compressedCount > 0)

        var out: [UInt8] = [0x78, 0x9c]
        out.append(contentsOf: dst[0..<compressedCount])
        out.append(UInt8((adler >> 24) & 0xff))
        out.append(UInt8((adler >> 16) & 0xff))
        out.append(UInt8((adler >> 8) & 0xff))
        out.append(UInt8(adler & 0xff))
        return Data(out)
    }
    #endif

    // MARK: - Sixel limits (Items 1-5)

    @Test func sixelRowWithoutCarriageReturnDoesNotCrash() {
        let (terminal, _) = TerminalTestHarness.makeTerminal()
        terminal.feed(text: "\(esc)Pq#0~~\(esc)\\")
        terminal.feed(text: "\(esc)P q#0~~\(esc)\\")
    }

    @Test func sixelOverflowingNumbersAreRejected() {
        let (terminal, _) = TerminalTestHarness.makeTerminal()
        terminal.feed(text: "\(esc)Pq#99999999999999999999~\(esc)\\")
        terminal.feed(text: "\(esc)Pq#1!99999999999999999999~\(esc)\\")
    }

    @Test func sixelHugeRepeatAndRasterDimensionsAreRejected() {
        let (terminal, _) = TerminalTestHarness.makeTerminal()
        terminal.feed(text: "\(esc)Pq#1!999999999~-\(esc)\\")
        terminal.feed(text: "\(esc)Pq\"1;1;50000;50000#0~\(esc)\\")
    }

    @Test func sixelEnforcesInputPixelAndWriteLimits() {
        let (terminal, _) = TerminalTestHarness.makeTerminal()
        let smallLimits = SixelDcsHandler.Limits(maximumInputBytes: 32, maximumPixels: 16, maximumPixelWrites: 24)

        let overInput = SixelDcsHandler(terminal: terminal, limits: smallLimits)
        overInput.hook(collect: [], parameters: [], flag: 0x71)
        overInput.put(data: Array(repeating: UInt8(ascii: "~"), count: 33)[...])
        #expect(overInput.invalid)
        #expect(overInput.data.isEmpty)

        let overPixels = SixelDcsHandler(terminal: terminal, limits: smallLimits)
        overPixels.hook(collect: [], parameters: [], flag: 0x71)
        overPixels.put(data: Array("#0!10~".utf8)[...])
        overPixels.unhook()
        #expect(overPixels.invalid) // 10 x 6 = 60 > 16 pixels
    }

    // MARK: - Kitty zlib & chunking (Items 6-7)

    #if canImport(Compression)
    @Test func kittyZlibRoundTripAndMalformedStreams() {
        let raw: [UInt8] = [255, 0, 128, 255]
        let compressed = zlibCompress(raw)
        #expect(Terminal.decompressZlib(compressed, limit: 4) == Data(raw))
        #expect(Terminal.decompressZlib(compressed, limit: 3) == nil)

        // Malformed / truncated streams must return nil quickly without hanging.
        #expect(Terminal.decompressZlib(Data([0, 0, 0]), limit: 1024) == nil)
        #expect(Terminal.decompressZlib(Data([0x78, 0x9c, 0x00, 0x00, 0x00, 0x00]), limit: 1024) == nil)

        let (terminal, _) = TerminalTestHarness.makeTerminal()
        // Report 1 Item 6 minimal input: must not loop forever.
        terminal.feed(text: "\(esc)_Ga=T,f=32,s=1,v=1,o=z;AAAA\(esc)\\")
        #expect(terminal.kittyGraphicsState.imagesById.isEmpty)

        // Real zlib image decodes cleanly.
        terminal.feed(text: "\(esc)_Ga=t,f=32,s=1,v=1,i=7,o=z;\(compressed.base64EncodedString())\(esc)\\")
        #expect(terminal.kittyGraphicsState.imagesById[7] != nil)
    }

    @Test func kittyZlibBombIsStoppedAtRunningLimit() {
        // 256 KiB of zeros compresses to ~300 bytes, well above declared 1x1 (4 bytes).
        let zeros = [UInt8](repeating: 0, count: 256 * 1024)
        let compressed = zlibCompress(zeros)
        #expect(Terminal.decompressZlib(compressed, limit: 4) == nil)

        let (terminal, _) = TerminalTestHarness.makeTerminal()
        terminal.feed(text: "\(esc)_Ga=t,f=32,s=1,v=1,i=8,o=z;\(compressed.base64EncodedString())\(esc)\\")
        #expect(terminal.kittyGraphicsState.imagesById[8] == nil)
    }
    @Test func kittyZlibInflateIsBoundedByMaximumImageBytesNotCacheLimit() {
        // Cache limit is 512 bytes, maximumImageBytes is 4096 bytes.
        let options = TerminalOptions(
            kittyGraphics: KittyGraphicsConfiguration(
                storageLimitBytes: 512,
                maximumImageBytes: 4_096)
        )
        let delegate = TerminalTestDelegate()
        let terminal = Terminal(delegate: delegate, options: options)
        let raw = [UInt8](repeating: 42, count: 16 * 16 * 4) // 1024 bytes
        let compressed = zlibCompress(raw)

        // Keyed transfer gets EFBIG (not EINVAL from inflate limit).
        terminal.feed(text: "\(esc)_Ga=t,f=32,s=16,v=16,i=9,o=z;\(compressed.base64EncodedString())\(esc)\\")
        let last = delegate.sentData.last.map { String(decoding: $0, as: UTF8.self) }
        #expect(last == "\(esc)_Gi=9;EFBIG: image exceeds cache limit\(esc)\\")
    }
    #endif

    @Test func kittyChunkedPayloadSurvivesCsi2JAndDropsOnReset() {
        let options = TerminalOptions(
            kittyGraphics: KittyGraphicsConfiguration(maximumImageBytes: 16 * 1024)
        )
        let delegate = TerminalTestDelegate()
        let terminal = Terminal(delegate: delegate, options: options)

        // CSI 2 J during a chunked transfer must NOT cancel the pending transfer.
        let raw = Data([10, 20, 30, 255]).base64EncodedString()
        let mid = raw.index(raw.startIndex, offsetBy: 2)
        terminal.feed(text: "\(esc)_Ga=t,f=32,s=1,v=1,i=11,q=2,m=1;\(raw[..<mid])\(esc)\\")
        terminal.feed(text: "\(esc)[2J")
        #expect(terminal.kittyGraphicsState.pending != nil)
        terminal.feed(text: "\(esc)_Gm=0;\(raw[mid...])\(esc)\\")
        #expect(terminal.kittyGraphicsState.imagesById[11] != nil)
        #expect(delegate.sentData.isEmpty)

        // Hard reset (RIS) must drop pending state.
        terminal.feed(text: "\(esc)_Ga=t,f=32,s=1,v=1,i=1,m=1;AA==\(esc)\\")
        #expect(terminal.kittyGraphicsState.pending != nil)
        terminal.feed(text: "\(esc)c")
        #expect(terminal.kittyGraphicsState.pending == nil)

        // Oversized chunked transfer triggers EFBIG without keeping unbounded data.
        let chunk = [UInt8](repeating: UInt8(ascii: "A"), count: 4096)
        let header = Array("\(esc)_Ga=t,f=32,s=1,v=1,i=2,m=1;".utf8)
        let trailer = Array("\(esc)\\".utf8)
        for _ in 0..<8 {
            terminal.feed(byteArray: header + chunk + trailer)
        }
        #expect(terminal.kittyGraphicsState.pending?.overflowed == true)
        #expect(terminal.kittyGraphicsState.pending?.base64Payload.isEmpty == true)
        terminal.feed(text: "\(esc)_Gm=0;\(esc)\\")
        #expect(terminal.kittyGraphicsState.pending == nil)
        let last = delegate.sentData.last.map { String(decoding: $0, as: UTF8.self) }
        #expect(last == "\(esc)_Gi=2;EFBIG: payload too large\(esc)\\")
    }

    @Test func chunkedOscAccumulationIsLinearAndReleasesLargeBuffer() {
        let parser = EscapeSequenceParser(maximumOscBytes: 8 * 1024 * 1024)
        var receivedCount = 0
        parser.oscHandlerFallback = { code, data in
            if code == 99 {
                receivedCount = data.count
            }
        }

        let payloadBytes = 4 * 1024 * 1024
        let chunkSize = 4096
        let chunk = [UInt8](repeating: UInt8(ascii: "A"), count: chunkSize)
        parser.parse(data: Array("\(esc)]99;".utf8)[...])
        for _ in 0..<(payloadBytes / chunkSize) {
            parser.parse(data: chunk[...])
        }
        parser.parse(data: [0x07][...])

        #expect(receivedCount == payloadBytes)
        #expect(parser._osc.isEmpty)
        #expect(parser._osc.capacity <= EscapeSequenceParser.maximumRetainedOscBytes)
    }

    // MARK: - Parser OSC & APC buffer bounds + Title stack cap

    @Test func oscAndApcOverLimitAreDroppedWholeAndParserRecovers() {
        let parser = EscapeSequenceParser(maximumOscBytes: 16, maximumApcBytes: 16)
        var receivedOsc: [(Int, String)] = []
        var receivedApc: [(UInt8, String)] = []
        parser.oscHandlerFallback = { code, data in
            receivedOsc.append((code, String(decoding: data, as: UTF8.self)))
        }
        parser.apcHandlerFallback = { cmd, data in
            receivedApc.append((cmd, String(decoding: data, as: UTF8.self)))
        }

        // Exact limit dispatches.
        let exactOsc = Array("\(esc)]99;1234567890123\u{7}".utf8) // "99;1234567890123" = 16 bytes
        parser.parse(data: exactOsc[...])
        #expect(receivedOsc.count == 1)
        #expect(receivedOsc[0].1 == "1234567890123")

        // Over limit (17 bytes, split across chunks) is dropped whole.
        parser.parse(data: Array("\(esc)]99;1234567890".utf8)[...])
        parser.parse(data: Array("1234\u{7}".utf8)[...])
        #expect(receivedOsc.count == 1)

        // Subsequent valid OSC still works.
        parser.parse(data: Array("\(esc)]99;ok\u{7}".utf8)[...])
        #expect(receivedOsc.count == 2)
        #expect(receivedOsc[1].1 == "ok")

        // APC over limit is dropped whole and subsequent APC works.
        parser.parse(data: Array(("\(esc)_G" + String(repeating: "A", count: 20) + "\(esc)\\").utf8)[...])
        #expect(receivedApc.isEmpty)
        parser.parse(data: Array("\(esc)_Gok\(esc)\\".utf8)[...])
        #expect(receivedApc.count == 1)
        #expect(receivedApc[0].1 == "ok")
    }

    @Test func resetMidReadPreservesFollowingSplitSequences() {
        let (terminal, delegate) = TerminalTestHarness.makeTerminal()
        withExtendedLifetime(delegate) {
            // Split CSI after RIS (ESC c) in the same read must stay in CSI state.
            terminal.feed(text: "\(esc)c\(esc)[3")
            terminal.feed(text: "1mX")
            let lineText = terminal.getLine(row: 0)?.translateToString(trimRight: true)
            #expect(lineText == "X")
            let cell = terminal.getCharData(col: 0, row: 0)
            #expect(cell?.attribute.fg == .ansi256(code: 1))

            // Split OSC after RIS in the same read must keep accumulating.
            terminal.feed(text: "\(esc)c\(esc)]0;hel")
            terminal.feed(text: "lo\u{7}")
            #expect(terminal.terminalTitle == "hello")

            // Split APC after RIS in the same read must keep accumulating.
            delegate.clearSentData()
            terminal.feed(text: "\(esc)c\(esc)_Ga=q,f=32,s=1,v=1,i=7")
            terminal.feed(text: ";AAD//w==\(esc)\\")
            let apcReplies = delegate.sentData.map { String(decoding: $0, as: UTF8.self) }
            #expect(apcReplies.contains("\(esc)_Gi=7;OK\(esc)\\"))

            // Split DCS after RIS in the same read must keep active DCS handler.
            delegate.clearSentData()
            terminal.feed(text: "\(esc)c\(esc)P$q")
            terminal.feed(text: "m\(esc)\\")
            let dcsReplies = delegate.sentData.map { String(decoding: $0, as: UTF8.self) }
            #expect(dcsReplies.contains { $0.hasPrefix("\(esc)P1$r") && $0.hasSuffix("m\(esc)\\") })
        }
    }

    @Test func titleAndIconStacksAreBounded() {
        let (terminal, delegate) = TerminalTestHarness.makeTerminal()
        withExtendedLifetime(delegate) {
            for i in 0..<(Terminal.maximumTitleStackDepth + 20) {
                terminal.feed(text: "\(esc)]0;title-\(i)\u{7}\(esc)[22;0t")
            }
            #expect(terminal.terminalTitleStack.count == Terminal.maximumTitleStackDepth)
            #expect(terminal.terminalIconStack.count == Terminal.maximumTitleStackDepth)
            #expect(terminal.terminalTitleStack.last == "title-\(Terminal.maximumTitleStackDepth + 19)")
        }
    }

    // MARK: - View-level Kitty freeze regression (Items 12-13)

    #if os(macOS)
    private final class ViewReplyCaptureDelegate: TerminalViewDelegate {
        var replies: [String] = []
        func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
        func setTerminalTitle(source: TerminalView, title: String) {}
        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
        func send(source: TerminalView, data: ArraySlice<UInt8>) {
            replies.append(String(decoding: data, as: UTF8.self))
        }
        func scrolled(source: TerminalView, position: Double) {}
        func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
        func bell(source: TerminalView) {}
        func clipboardCopy(source: TerminalView, content: Data) {}
        func clipboardRead(source: TerminalView) -> Data? { nil }
        func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    }

    @MainActor
    @Test func viewKittyHugeColumnsAndRowsDoNotFreeze() {
        let view = TerminalView(frame: NSRect(x: 0, y: 0, width: 400, height: 240))
        view.feed(text: "\(esc)_Ga=T,f=32,s=1,v=1,r=999999999;AAD//w==\(esc)\\")
        view.feed(text: "\(esc)_Ga=T,f=32,s=1,v=1,c=999999999;AAD//w==\(esc)\\")
        var attached = 0
        for idx in 0..<view.terminal.buffer.lines.count {
            attached += view.terminal.buffer.lines[idx].images?.count ?? 0
        }
        #expect(attached == 0)
    }

    @MainActor
    @Test func viewKittyStretchedPlacementExceedingStripePixelLimitIsRejectedWithEINVAL() {
        let view = TerminalView(frame: NSRect(x: 0, y: 0, width: 400, height: 240))
        let delegate = ViewReplyCaptureDelegate()
        view.terminalDelegate = delegate
        withExtendedLifetime(delegate) {
            // Exact probe: 1x1 image stretched to c=2000, r=400 must be rejected
            // before allocating stripes, returning EINVAL and leaving cursor untouched.
            view.feed(text: "\(esc)_Ga=T,f=32,s=1,v=1,i=1,c=2000,r=400;AAD//w==\(esc)\\")
            #expect(delegate.replies.contains { $0.contains("EINVAL") })
            var attached = 0
            for idx in 0..<view.terminal.buffer.lines.count {
                attached += view.terminal.buffer.lines[idx].images?.count ?? 0
            }
            #expect(attached == 0)
            #expect(view.terminal.buffer.x == 0)
            #expect(view.terminal.buffer.y == 0)

            // Valid small placement succeeds, and a subsequent oversized replacement
            // of the same (i, p) is rejected with EINVAL while preserving it.
            delegate.replies.removeAll()
            view.feed(text: "\(esc)_Ga=T,f=32,s=1,v=1,i=2,p=3,c=2,r=2;AAD//w==\(esc)\\")
            #expect(delegate.replies.contains { $0.contains("OK") })
            var beforeReplacement = 0
            for idx in 0..<view.terminal.buffer.lines.count {
                beforeReplacement += view.terminal.buffer.lines[idx].images?.count ?? 0
            }
            #expect(beforeReplacement == 2)

            delegate.replies.removeAll()
            view.feed(text: "\(esc)_Ga=p,i=2,p=3,c=2000,r=400\(esc)\\")
            #expect(delegate.replies.contains { $0.contains("EINVAL") })
            var afterReplacement = 0
            for idx in 0..<view.terminal.buffer.lines.count {
                afterReplacement += view.terminal.buffer.lines[idx].images?.count ?? 0
            }
            #expect(afterReplacement == 2)

            // Hosts can configure maximumPlacementStripePixels on KittyGraphicsConfiguration.
            #expect(view.terminal.options.kittyGraphics.maximumPlacementStripePixels == 16_777_216)
            view.terminal.options.kittyGraphics.maximumPlacementStripePixels = 100
            delegate.replies.removeAll()
            view.feed(text: "\(esc)_Ga=T,f=32,s=1,v=1,i=3,c=2,r=2;AAD//w==\(esc)\\")
            #expect(delegate.replies.contains { $0.contains("EINVAL") })

            view.terminal.options.kittyGraphics.maximumPlacementStripePixels = 16_777_216
            delegate.replies.removeAll()
            view.feed(text: "\(esc)_Ga=T,f=32,s=1,v=1,i=4,c=2,r=2;AAD//w==\(esc)\\")
            #expect(delegate.replies.contains { $0.contains("OK") })
        }
    }
    #endif
}
