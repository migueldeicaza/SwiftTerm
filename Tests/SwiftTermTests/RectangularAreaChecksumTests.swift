import Foundation
import Testing

@testable import SwiftTerm

/// DECRQCRA can read back the screen, so the host must enable it.
final class RectangularAreaChecksumTests: TerminalDelegate {
    var responses: [String] = []

    func send(source: Terminal, data: ArraySlice<UInt8>) {
        responses.append(String(decoding: data, as: UTF8.self))
    }

    func isProcessTrusted(source: Terminal) -> Bool { true }

    private func checksum(_ terminal: Terminal, request: String = "\u{1b}[7;1;1;1;1;1*y") -> String? {
        responses.removeAll()
        terminal.feed(text: request)
        let response = responses.joined()
        guard let marker = response.range(of: "!~") else { return nil }
        let afterMarker = response[marker.upperBound...]
        guard let st = afterMarker.range(of: "\u{1b}\\") else { return nil }
        return String(afterMarker[..<st.lowerBound])
    }

    @Test func defaultFollowsTheBuildConfiguration() {
        #if DEBUG
        #expect(TerminalOptions.default.enableRectangularAreaChecksum == true)
        #else
        #expect(TerminalOptions.default.enableRectangularAreaChecksum == false)
        #endif
    }

    @Test func disabledAnswersZeroAndEnabledAnswersTheChecksum() {
        let terminal = Terminal(delegate: self, options: TerminalOptions(
            cols: 10, rows: 2, enableRectangularAreaChecksum: false))
        terminal.feed(text: "A")
        #expect(checksum(terminal) == "0000")

        terminal.enableRectangularAreaChecksum = true
        // "A" is 0x41.
        #expect(checksum(terminal) == "0041")

        terminal.enableRectangularAreaChecksum = false
        #expect(checksum(terminal) == "0000")
    }

    @Test func checksumReportsLow16BitsAsFourHexDigits() {
        let terminal = Terminal(delegate: self, options: TerminalOptions(
            cols: 10, rows: 2, enableRectangularAreaChecksum: true))
        terminal.feed(text: "\u{10FFFD}\u{10000}")

        #expect(checksum(terminal, request: "\u{1b}[1;1;1;1;1;1*y") == "fffd")
        #expect(checksum(terminal, request: "\u{1b}[1;1;1;2;1;2*y") == "0000")
        #expect(checksum(terminal, request: "\u{1b}[1;1;1;1;1;2*y") == "fffd")
    }

    @Test func highScalarScreenDoesNotOverflowUInt32() {
        let cols = 120
        let rows = 40
        let terminal = Terminal(delegate: self, options: TerminalOptions(
            cols: cols, rows: rows, enableRectangularAreaChecksum: true))
        let cellCount = cols * rows
        // 4800 * 0x10FFFD = 5,347,723,200 > UInt32.max (4,294,967,295).
        terminal.feed(text: String(repeating: "\u{10FFFD}", count: cellCount))

        let expected = String((UInt64(cellCount) * 0x10FFFD) & 0xffff, radix: 16)
            .leftPadding(toLength: 4, withPad: "0")
        let actual = checksum(terminal, request: "\u{1b}[1;1;1;1;\(rows);\(cols)*y")
        #expect(actual == expected)
        #expect(actual?.count == 4)
    }

    @Test func stackedCombiningScalarsDoNotOverflowUInt32() {
        let cols = 20
        let rows = 10
        let terminal = Terminal(delegate: self, options: TerminalOptions(
            cols: cols, rows: rows, enableRectangularAreaChecksum: true))
        // U+E0100 is a variation selector (combining mark) with scalar value 0xE0100.
        // 200 cells * (0x41 + 25 * 0xE0100) = 4,588,813,000 > UInt32.max.
        let marksPerCell = 25
        let cellText = "A" + String(repeating: "\u{E0100}", count: marksPerCell)
        let cellCount = cols * rows
        terminal.feed(text: String(repeating: cellText, count: cellCount))

        let perCellSum: UInt64 = 0x41 + UInt64(marksPerCell) * 0xE0100
        let expected = String((UInt64(cellCount) * perCellSum) & 0xffff, radix: 16)
            .leftPadding(toLength: 4, withPad: "0")
        let actual = checksum(terminal, request: "\u{1b}[1;1;1;1;\(rows);\(cols)*y")
        #expect(actual == expected)
        #expect(actual?.count == 4)
    }
}
