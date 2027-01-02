//
//  KittyUnpaddedBase64Tests.swift
//
//  Tests for unpadded base64 payloads (as sent by `kitten icat`) and
//  per-chunk base64 decoding in Kitty graphics direct transmissions.
//
import Foundation
import Testing

@testable import SwiftTerm

final class KittyUnpaddedBase64Tests {
    private func makeTerminal() -> (Terminal, TerminalTestDelegate) {
        let harness = TerminalTestHarness.makeTerminal(cols: 10, rows: 5)
        return (harness.terminal, harness.delegate)
    }

    /// Sends a 1x1 RGBA image (`[255, 0, 0, 255]`) across one or more chunks.
    private func transmitRgba(_ chunks: [String], id: Int = 7, to terminal: Terminal) {
        for (index, chunk) in chunks.enumerated() {
            let more = index == chunks.count - 1 ? 0 : 1
            let control = index == 0 ? "a=t,t=d,f=32,s=1,v=1,i=\(id),m=\(more)" : "m=\(more)"
            terminal.feed(text: "\u{1b}_G\(control);\(chunk)\u{1b}\\")
        }
    }

    @Test(arguments: [
        // Single sequence, padded and unpadded (4 bytes -> 6 base64 chars, rem 2).
        ["/wAA/w=="],
        ["/wAA/w"],
        // Multi-chunk with padded and unpadded final chunk.
        ["/wAA", "/w=="],
        ["/wAA", "/w"],
        // Trailing and leading empty chunks.
        ["/wAA/w", ""],
        ["", "/wAA/w"],
        // Per-chunk padded base64 (decoded chunk by chunk as in Kitty and Ghostty).
        ["/wA=", "AP8="],
        ["/w==", "AAD/"],
        ["/w==", "AA==", "AA==", "/w=="],
        // Per-chunk unpadded base64.
        ["/wA", "AP8"],
        ["/w", "AAD/"],
    ])
    func acceptsValidDirectPayloads(chunks: [String]) {
        let (terminal, delegate) = makeTerminal()
        transmitRgba(chunks, to: terminal)
        guard case .rgba(let bytes, let width, let height) = terminal.kittyGraphicsState.imagesById[7]?.payload else {
            Issue.record("Expected image 7 to be stored")
            return
        }
        #expect(width == 1)
        #expect(height == 1)
        #expect(bytes == [255, 0, 0, 255])
        let response = String(bytes: delegate.sentData.flatMap { $0 }, encoding: .utf8)
        #expect(response == "\u{1b}_Gi=7;OK\u{1b}\\")
    }

    @Test(arguments: [
        // 2x1 RGBA = 8 bytes -> padded length 12 ("="), unpadded length 11 (rem 3).
        "/wAA/wAA//8=",
        "/wAA/wAA//8",
    ])
    func acceptsRemainderThreeUnpaddedPayload(payload: String) {
        let (terminal, delegate) = makeTerminal()
        terminal.feed(text: "\u{1b}_Ga=t,t=d,f=32,s=2,v=1,i=9;\(payload)\u{1b}\\")
        guard case .rgba(let bytes, let width, let height) = terminal.kittyGraphicsState.imagesById[9]?.payload else {
            Issue.record("Expected image 9 to be stored")
            return
        }
        #expect(width == 2)
        #expect(height == 1)
        #expect(bytes == [255, 0, 0, 255, 0, 0, 255, 255])
        let response = String(bytes: delegate.sentData.flatMap { $0 }, encoding: .utf8)
        #expect(response == "\u{1b}_Gi=9;OK\u{1b}\\")
    }

    @Test func acceptsUnpaddedDirectAnimationFramesAndQuery() {
        let (terminal, delegate) = makeTerminal()

        // Direct query (`a=q`) with unpadded payload.
        terminal.feed(text: "\u{1b}_Ga=q,t=d,f=32,s=1,v=1,i=1;/wAA/w\u{1b}\\")
        #expect(String(bytes: delegate.sentData.flatMap { $0 }, encoding: .utf8) == "\u{1b}_Gi=1;OK\u{1b}\\")
        delegate.clearSentData()

        // Root frame (`a=t`) with unpadded payload.
        terminal.feed(text: "\u{1b}_Ga=t,t=d,f=32,s=1,v=1,i=2;/wAA/w\u{1b}\\")
        #expect(String(bytes: delegate.sentData.flatMap { $0 }, encoding: .utf8) == "\u{1b}_Gi=2;OK\u{1b}\\")
        delegate.clearSentData()

        // Second animation frame (`a=f`), single unpadded sequence (green pixel: [0, 255, 0, 255] -> "AP8A/w").
        terminal.feed(text: "\u{1b}_Ga=f,t=d,f=32,s=1,v=1,i=2,X=1;AP8A/w\u{1b}\\")
        #expect(String(bytes: delegate.sentData.flatMap { $0 }, encoding: .utf8) == "\u{1b}_Gi=2,r=2;OK\u{1b}\\")
        delegate.clearSentData()

        // Third animation frame (`a=f`), chunked with unpadded final chunk (blue pixel: [0, 0, 255, 255] -> "AAD/" + "/w").
        terminal.feed(text: "\u{1b}_Ga=f,t=d,f=32,s=1,v=1,i=2,X=1,m=1;AAD/\u{1b}\\")
        terminal.feed(text: "\u{1b}_Gm=0;/w\u{1b}\\")
        #expect(String(bytes: delegate.sentData.flatMap { $0 }, encoding: .utf8) == "\u{1b}_Gi=2,r=3;OK\u{1b}\\")

        let frames = terminal.kittyGraphicsState.imagesById[2]?.animation?.frames
        #expect(frames?.count == 3)
        #expect(frames?[0].rgba == [255, 0, 0, 255])
        #expect(frames?[1].rgba == [0, 255, 0, 255])
        #expect(frames?[2].rgba == [0, 0, 255, 255])
    }

    @Test(arguments: [
        // Lengths of 4n + 1 are never valid base64.
        ["/wAA/"],
        ["/"],
        ["/wAA", "/"],
        ["/wAA/", "w"],
        ["/wAA/", "w=="],
        // Incomplete, misplaced, or excessive padding is rejected.
        ["/wAA/w="],
        ["/wAA/w=", ""],
        ["/w=A/w"],
        ["/w==/w=="],
        ["===="],
        ["=="],
        // Non-base64 characters.
        ["/wAA/!"],
        // Invalid intermediate chunk still yields a single EINVAL on the final chunk.
        ["/w=A", "/wAA/w"],
        // Empty payloads.
        [""],
        ["", ""],
    ])
    func rejectsInvalidPayloads(chunks: [String]) {
        let (terminal, delegate) = makeTerminal()
        transmitRgba(chunks, to: terminal)
        #expect(terminal.kittyGraphicsState.imagesById[7] == nil)
        let response = String(bytes: delegate.sentData.flatMap { $0 }, encoding: .utf8)
        #expect(response == "\u{1b}_Gi=7;EINVAL: invalid data\u{1b}\\")
        #expect(terminal.kittyGraphicsState.pending == nil)
    }

    /// Per-chunk padding characters must not count against the pending raw size limit.
    @Test func perChunkPaddingDoesNotExceedPendingSizeLimit() {
        let (terminal, delegate) = makeTerminal()
        let pixels = [UInt8](0..<64)
        let control = "a=t,t=d,f=32,s=4,v=4,i=7"
        for (index, byte) in pixels.enumerated() {
            let more = index == pixels.count - 1 ? 0 : 1
            let chunk = Data([byte]).base64EncodedString()
            terminal.feed(text: "\u{1b}_G\(index == 0 ? control + "," : "")m=\(more);\(chunk)\u{1b}\\")
        }
        guard case .rgba(let bytes, let width, let height) = terminal.kittyGraphicsState.imagesById[7]?.payload else {
            Issue.record("Expected image 7 to be stored")
            return
        }
        #expect(width == 4)
        #expect(height == 4)
        #expect(bytes == pixels)
        let response = String(bytes: delegate.sentData.flatMap { $0 }, encoding: .utf8)
        #expect(response == "\u{1b}_Gi=7;OK\u{1b}\\")
    }

    /// Each chunk is decoded independently (matching Kitty and Ghostty), so a
    /// client that slices one base64 stream at non-multiple-of-4 boundaries
    /// violates the Kitty graphics spec and fails rather than carrying leftover
    /// base64 characters into the next chunk.
    @Test(arguments: [
        (chunkSize: 77, expectedReply: "\u{1b}_Gi=11;EINVAL: invalid data\u{1b}\\"),
        (chunkSize: 502, expectedReply: "\u{1b}_Gi=11;ENODATA: insufficient data\u{1b}\\"),
    ])
    func unalignedBase64StreamSplitsAreRejected(chunkSize: Int, expectedReply: String) {
        let (terminal, delegate) = makeTerminal()
        let pixels = (0..<(16 * 16 * 4)).map { UInt8($0 & 0xFF) }
        let encoded = Array(Data(pixels).base64EncodedString())
        let chunks = stride(from: 0, to: encoded.count, by: chunkSize).map { start in
            String(encoded[start..<min(start + chunkSize, encoded.count)])
        }

        for (index, chunk) in chunks.enumerated() {
            let more = index == chunks.count - 1 ? 0 : 1
            let control = index == 0 ? "a=t,t=d,f=32,s=16,v=16,i=11,m=\(more)" : "m=\(more)"
            terminal.feed(text: "\u{1b}_G\(control);\(chunk)\u{1b}\\")
        }

        #expect(terminal.kittyGraphicsState.imagesById[11] == nil)
        #expect(terminal.kittyGraphicsState.pending == nil)
        let response = String(bytes: delegate.sentData.flatMap { $0 }, encoding: .utf8)
        #expect(response == expectedReply)
    }
}
