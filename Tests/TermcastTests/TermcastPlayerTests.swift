//
//  TermcastPlayerTests.swift
//  TermcastTests
//
//  Plays asciicast v2 and v3 files and checks the delays and the output.
//

import Foundation
import Testing
@testable import Termcast

@Suite("TermcastPlayer")
struct TermcastPlayerTests {
    private func play(_ cast: String) throws -> (delays: [TimeInterval], output: String) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).cast")
        try cast.write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }

        var delays: [TimeInterval] = []
        var output = ""
        let player = TermcastPlayer()
        player.sleepFor = { delays.append($0) }
        player.writeToStandardOutput = { output += $0 }
        try player.playback(from: url.path)
        return (delays, output)
    }

    @Test func playsAsciicastV3() throws {
        let (delays, output) = try play("""
            {"version": 3, "term": {"cols": 80, "rows": 24, "type": "xterm-256color"}}
            # event stream follows the header
            [0.25, "o", "hello"]
            [0.5, "r", "90x30"]
            [0.25, "o", " world"]
            [0.5, "x", "0"]
            """)
        #expect(delays == [0.25, 0.5, 0.25, 0.5])
        #expect(output == "\u{1B}[8;24;80thello\u{1B}[8;30;90t world\n")
    }

    @Test func playsAsciicastV2() throws {
        let (delays, output) = try play("""
            {"version": 2, "width": 80, "height": 24, "timestamp": 1504467315}
            [0.25, "o", "hello"]
            [0.75, "r", "90x30"]
            [1.0, "o", " world"]
            """)
        #expect(delays == [0.25, 0.5, 0.25])
        #expect(output == "\u{1B}[8;24;80thello\u{1B}[8;30;90t world\n")
    }
}
