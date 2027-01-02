//
//  KittyUnpaddedBase64Tests.swift
//
//  `kitten icat` sends base64 data without the trailing `=` padding.
//
import Testing
import Foundation

@testable import SwiftTerm

final class KittyUnpaddedBase64Tests {
    private func makeTerminal() -> (Terminal, TerminalTestDelegate) {
        let harness = TerminalTestHarness.makeTerminal(cols: 10, rows: 5)
        return (harness.terminal, harness.delegate)
    }

    /// Sends a 1x1 RGBA image in one sequence for each chunk.
    private func transmit(_ chunks: [String], to terminal: Terminal) {
        for (index, chunk) in chunks.enumerated() {
            let more = index == chunks.count - 1 ? 0 : 1
            let control = index == 0 ? "a=t,t=d,f=32,s=1,v=1,i=7,m=\(more)" : "m=\(more)"
            terminal.feed(text: "\u{1b}_G\(control);\(chunk)\u{1b}\\")
        }
    }

    @Test(arguments: [
        ["/wAA/w=="], ["/wAA/w"],
        ["/wAA", "/w=="], ["/wAA", "/w"],
        // The last chunk boundary is not a multiple of 4.
        ["/wAA/", "w"],
        ["/wAA/w", ""],
    ])
    func acceptsPayload(chunks: [String]) {
        let (terminal, _) = makeTerminal()
        transmit(chunks, to: terminal)
        #expect(terminal.kittyGraphicsState.imagesById[7] != nil)
    }

    @Test(arguments: [
        // A length of 4n + 1 cannot be base64.
        ["/wAA/"], ["/"], ["/wAA", "/"],
        // Wrong or misplaced padding is not repaired.
        ["/wAA/w="], ["/w=A/w"],
        // Chunks are joined before decoding, so padding inside the joined text fails.
        ["/wA=", "/w=="],
        [""], ["", ""],
    ])
    func rejectsInvalidPayload(chunks: [String]) {
        let (terminal, delegate) = makeTerminal()
        transmit(chunks, to: terminal)
        #expect(terminal.kittyGraphicsState.imagesById[7] == nil)
        let response = String(bytes: delegate.sentData.flatMap { $0 }, encoding: .utf8)
        #expect(response?.contains("EINVAL: invalid data") == true)
    }
}
