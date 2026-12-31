#if os(macOS) || os(Linux)
import Foundation
import Testing

@testable import SwiftTerm

/// `Buffer.hasAnyImages` must follow each row that has images when an
/// operation moves the row or drops it.
@Suite struct ImageRowAccountingTests {
    private struct TestImage: TerminalImage {
        var pixelWidth = 1
        var pixelHeight = 1
        var col = 0
    }

    struct Case: CustomTestStringConvertible, Sendable {
        let name: String
        let imageRow: Int
        let input: String
        let keepsImage: Bool
        var testDescription: String { name }
    }

    /// The page has six rows. The scroll region, when set, is rows 2 to 5.
    static let cases: [Case] = [
        Case(name: "IL drops the last row", imageRow: 5, input: "\u{1b}[1;1H\u{1b}[L", keepsImage: false),
        Case(name: "IL moves a row", imageRow: 2, input: "\u{1b}[1;1H\u{1b}[L", keepsImage: true),
        Case(name: "DL drops the cursor row", imageRow: 2, input: "\u{1b}[3;1H\u{1b}[M", keepsImage: false),
        Case(name: "DL moves a row", imageRow: 4, input: "\u{1b}[3;1H\u{1b}[M", keepsImage: true),
        Case(name: "SD drops the last row", imageRow: 5, input: "\u{1b}[T", keepsImage: false),
        Case(name: "SD moves a row", imageRow: 0, input: "\u{1b}[T", keepsImage: true),
        Case(name: "SU drops the region top", imageRow: 1, input: "\u{1b}[2;5r\u{1b}[S", keepsImage: false),
        Case(name: "SU keeps a row out of the region", imageRow: 5, input: "\u{1b}[2;5r\u{1b}[S", keepsImage: true),
        Case(name: "RI drops the last row", imageRow: 5, input: "\u{1b}[1;1H\u{1b}M", keepsImage: false),
        Case(name: "RI drops the region bottom", imageRow: 4, input: "\u{1b}[2;5r\u{1b}[2;1H\u{1b}M", keepsImage: false),
        Case(name: "RI moves a row", imageRow: 0, input: "\u{1b}[1;1H\u{1b}M", keepsImage: true),
    ]

    private func makeTerminal() -> HeadlessTerminal {
        HeadlessTerminal(options: TerminalOptions(cols: 20, rows: 6, scrollback: 10)) { _ in }
    }

    @Test(arguments: cases) func rowOperationKeepsImageFlagCorrect(_ item: Case) {
        let headless = makeTerminal()
        let terminal = headless.terminal!
        let buffer = terminal.buffer
        buffer.attachImage(TestImage(), toLineAt: buffer.yBase + item.imageRow)

        terminal.feed(text: item.input)

        let found = (0..<buffer.lines.count).contains { buffer.lines[$0].images != nil }
        #expect(found == item.keepsImage)
        #expect(buffer.hasAnyImages == item.keepsImage)
    }

    @Test func shorterPageDropsImageBelowCursor() {
        let headless = makeTerminal()
        let terminal = headless.terminal!
        terminal.feed(text: "\u{1b}[1;1H")
        terminal.buffer.attachImage(TestImage(), toLineAt: terminal.buffer.yBase + 5)

        terminal.resize(cols: 20, rows: 4)

        #expect(!terminal.buffer.hasAnyImages)
    }
}
#endif
