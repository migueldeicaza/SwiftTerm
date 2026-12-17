//
//  GhosttyImplicitLinkDetectionTests.swift
//
//
//  Created by Codex on 2/26/26.
//

import Foundation
import Testing

@testable import SwiftTerm

final class GhosttyImplicitLinkDetectionTests: TerminalDelegate {
    func send(source: Terminal, data: ArraySlice<UInt8>) {
    }

    private func makeTerminal(for input: String) -> Terminal {
        let cols = max(256, input.count + 8)
        return Terminal(delegate: self, options: TerminalOptions(cols: cols, rows: 1))
    }

    private func assertImplicitMatch(input: String, expected: String) {
        let terminal = makeTerminal(for: input)
        terminal.feed(text: input)

        guard let expectedRange = input.range(of: expected) else {
            Issue.record("expected match not found in input: \(expected)")
            return
        }

        let expectedStart = input.distance(from: input.startIndex, to: expectedRange.lowerBound)
        let hitOffset = expectedStart + min(1, max(expected.count - 1, 0))
        let link = terminal.link(at: .buffer(Position(col: hitOffset, row: 0)), mode: .explicitAndImplicit)
        #expect(link == expected)
    }

    private func assertNoImplicitMatch(input: String) {
        let terminal = makeTerminal(for: input)
        terminal.feed(text: input)

        let colsToCheck = max(1, input.count)
        for col in 0..<colsToCheck {
            let link = terminal.link(at: .buffer(Position(col: col, row: 0)), mode: .explicitAndImplicit)
            #expect(link == nil)
        }
    }

    /// A line wrapped over thousands of rows and full of links finds the
    /// hovered one in a pass over the line: measuring every match from the
    /// line's start made the lookup quadratic, twice for each mouse move
    /// while Command is down.
    @Test func testImplicitLinkInALongLineOfLinks() {
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 80, rows: 24, scrollback: 10_000))
        let rows = 2_000
        // Five 16-character links a row.
        terminal.feed(text: (0..<5 * rows).map { "https://ex.io/\($0 % 10) " }.joined())

        terminal.terminalLock.withLock {
#if DEBUG
            let candidatesBefore = terminal.testingImplicitLinkCandidates
#endif
            let middle = terminal.link(at: .buffer(Position(col: 2, row: rows / 2)), mode: .explicitAndImplicit)
            let last = terminal.link(at: .buffer(Position(col: 66, row: rows - 1)), mode: .explicitAndImplicit)
            #expect(middle == "https://ex.io/0")
            #expect(last == "https://ex.io/9")
#if DEBUG
            let candidates = terminal.testingImplicitLinkCandidates - candidatesBefore
            #expect(candidates == 2)
#endif
        }
    }

    // None of these inputs has a link. The unanchored regex used to retry
    // the whole remaining word/component chain at every character, blocking
    // the caller for seconds on a single long logical line.
    @Test func testLongNonLinksDoNotRetryEverySuffix() {
        let inputs = [
            String(repeating: "a", count: 81_920),
            String(repeating: "a/", count: 40_960),
            String(repeating: "a-", count: 40_960) + "/",
            String(repeating: "a/", count: 40_960) + "$HOME/"
        ]
        for input in inputs {
            let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 80, rows: 24, scrollback: 5_000))
            terminal.feed(text: input)
            let start = ProcessInfo.processInfo.systemUptime
            let link = terminal.link(at: .buffer(Position(col: 20, row: 500)), mode: .explicitAndImplicit)
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            #expect(link == nil)
            // A generous bound catches the multi-second regression without
            // requiring a microbenchmark's timing on shared CI runners.
            #expect(elapsed < 2)
        }
    }

    @Test func testLongLinksRemainCompleteAcrossWrappedRows() {
        let inputs = [
            "https://example.com/" + String(repeating: "a", count: 81_920),
            "/" + String(repeating: "a/", count: 40_960) + "file",
            String(repeating: "a/", count: 40_960) + "file.txt",
            String(repeating: "a/", count: 40_960) + "$HOME/file"
        ]
        for input in inputs {
            let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 80, rows: 24, scrollback: 5_000))
            terminal.feed(text: input)
            let link = terminal.link(at: .buffer(Position(col: 20, row: 500)), mode: .explicitAndImplicit)
            #expect(link == input)
        }
    }

    @Test func testLinkAfterLongNonLinkText() {
        let prefix = String(repeating: "a", count: 81_920) + " \""
        let expected = "https://example.com/file.txt"
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 80, rows: 24, scrollback: 5_000))
        terminal.feed(text: prefix + expected + "\"")
        let offset = prefix.utf8.count + 5
        let link = terminal.link(at: .buffer(Position(col: offset % 80, row: offset / 80)), mode: .explicitAndImplicit)
        #expect(link == expected)
    }

    @Test func testCandidatePrefixesPreserveUnicodeAndBoundaries() {
        let cases: [(String, String)] = [
            ("a.\u{301}/file", "a.\u{301}/file"),
            ("--foo/file.txt", "foo/file.txt"),
            ("...config/file", ".config/file"),
            ("中/$HOME/file", "中/$HOME/file"),
            ("https://x/(word) .config/file", ".config/file"),
            ("/tmp/a.txt .config/file", "/tmp/a.txt .config/")
        ]
        for (input, expected) in cases {
            assertImplicitMatch(input: input, expected: expected)
        }
        assertNoImplicitMatch(input: "foo$HOME/bar")
        assertNoImplicitMatch(input: "foo~/bar")
    }

#if DEBUG
    // The candidate-start search must find the same matches as one unanchored
    // search with the same regex. Random strings from link fragments catch a
    // change to the regex's prefixes that the candidate scanner does not copy.
    @Test func testCandidateSearchMatchesUnanchoredSearch() {
        struct SeededGenerator: RandomNumberGenerator {
            var state: UInt64
            mutating func next() -> UInt64 {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                return state
            }
        }
        let fragments = [
            "a", "b", "1", "_", "é", "中", "😀", "\u{301}", "x.txt", ".", "..", "-", "/", "//", "~", "~/",
            "./", "../", "$", "$H/", "$1", ":", ":80", ",", " ", "  ", "\t", "(", ")", "[", "]", "[::1]",
            "\"", "'", "?", "#", "@", "!", "&", "*", "+", ";", "=", "%",
            "http://", "https://", "file:", "ssh:", "ssh://", "tel:", "news:", "mailto:"
        ]
        var generator = SeededGenerator(state: 0x5357_5446_5445_524d)
        var failures = 0
        for _ in 0..<5_000 {
            var text = ""
            for _ in 0..<Int.random(in: 1...40, using: &generator) {
                text += fragments[Int.random(in: 0..<fragments.count, using: &generator)]
            }
            let ranges = Terminal.testingImplicitLinkMatchRanges(in: text)
            if ranges.candidates != ranges.unanchored {
                failures += 1
                if failures <= 5 {
                    Issue.record("\(text.debugDescription): candidates \(ranges.candidates), unanchored \(ranges.unanchored)")
                }
            }
        }
        #expect(failures == 0)
    }
#endif

    @Test func testGhosttyStyleImplicitPositiveCases() {
        let cases: [(String, String)] = [
            ("hello https://example.com world", "https://example.com"),
            ("https://example.com/foo(bar) more", "https://example.com/foo(bar)"),
            ("https://example.com/foo(bar)baz more", "https://example.com/foo(bar)baz"),
            ("Link inside (https://example.com) parens", "https://example.com"),
            ("Link period https://example.com. More text.", "https://example.com"),
            ("Link trailing comma https://example.com, more text.", "https://example.com"),
            ("Link in double quotes \"https://example.com\" and more", "https://example.com"),
            ("Link in single quotes 'https://example.com' and more", "https://example.com"),
            ("some file with https://google.com https://duckduckgo.com links.", "https://google.com"),
            ("and links in it. links https://yahoo.com mailto:test@example.com ssh://1.2.3.4", "https://yahoo.com"),
            ("also match http://example.com non-secure links", "http://example.com"),
            ("match tel://+12123456789 phone numbers", "tel://+12123456789"),
            ("match tel:+18005551234 tel links", "tel:+18005551234"),
            ("match with query url https://example.com?query=1&other=2 and more text.", "https://example.com?query=1&other=2"),
            ("url with dashes [mode 2027](https://github.com/contour-terminal/terminal-unicode-core) for better unicode support", "https://github.com/contour-terminal/terminal-unicode-core"),
            ("dot.http://example.com", "http://example.com"),
            ("weird characters https://example.com/~user/?query=1&other=2#hash and more", "https://example.com/~user/?query=1&other=2#hash"),
            ("square brackets https://example.com/[foo] and more", "https://example.com/[foo]"),
            ("[13]:TooManyStatements: TempFile#assign_temp_file_to_entity has approx 7 statements [https://example.com/docs/Too-Many-Statements.md]", "https://example.com/docs/Too-Many-Statements.md"),
            ("match ftp://example.com ftp links", "ftp://example.com"),
            ("match file://example.com file links", "file://example.com"),
            ("match ssh://example.com ssh links", "ssh://example.com"),
            ("match git://example.com git links", "git://example.com"),
            ("/tmp/test.txt http://www.google.com", "/tmp/test.txt"),
            ("match news:comp.infosystems.www.servers.unix news links", "news:comp.infosystems.www.servers.unix"),
            ("Serving HTTP on :: port 8000 (http://[::]:8000/)", "http://[::]:8000/"),
            ("IPv6 address https://[2001:db8::1]:8080/path", "https://[2001:db8::1]:8080/path"),
            ("IPv6 address https://[2001:db8::1]:8080(foo)", "https://[2001:db8::1]:8080"),
            ("../example.py", "../example.py"),
            ("../example.py ", "../example.py"),
            ("first time ../example.py contributor ", "../example.py"),
            ("src/config/url.zig", "src/config/url.zig"),
            ("app/folder/file.rb:1", "app/folder/file.rb:1"),
            ("lib/ghostty/terminal.zig:42:10", "lib/ghostty/terminal.zig:42:10"),
            ("~/foo/bar.txt", "~/foo/bar.txt"),
            ("$HOME/src/config/url.zig", "$HOME/src/config/url.zig"),
            ("foo/$BAR/baz", "foo/$BAR/baz"),
            (".foo/bar/$VAR", ".foo/bar/$VAR"),
            (".config/ghostty/config", ".config/ghostty/config"),
            ("loaded from .local/share/ghostty/state.db now", ".local/share/ghostty/state.db"),
            ("  - shared/src/foo/SomeItem.m:12, shared/src/", "shared/src/foo/SomeItem.m:12"),
            ("foo.local/share", "foo.local/share"),
            ("2024/report.txt", "2024/report.txt"),
            ("./spaces-end.   ", "./spaces-end"),
            ("./space middle", "./space middle")
        ]

        for (input, expected) in cases {
            assertImplicitMatch(input: input, expected: expected)
        }
    }

    // A space segment must not continue into a word that starts a new path,
    // matching Ghostty's `(?!\.{0,2}\/)(?!~\/)` lookaheads.
    @Test func testAdjacentPathsAreSeparateMatches() {
        let cases: [(String, String)] = [
            ("cp /a/b ./c/d", "/a/b"),
            ("cp /a/b ./c/d", "./c/d"),
            ("cp /a/b ../c/d", "../c/d"),
            ("mv ~/x/y ~/z/w", "~/x/y"),
            ("mv ~/x/y ~/z/w", "~/z/w"),
            ("diff /tmp/a.txt /tmp/b.txt", "/tmp/a.txt"),
            ("diff /tmp/a.txt /tmp/b.txt", "/tmp/b.txt"),
            ("/tmp/test folder/file.txt", "/tmp/test folder/file.txt")
        ]

        for (input, expected) in cases {
            assertImplicitMatch(input: input, expected: expected)
        }
    }

    // Sentence punctuation after a path is not part of it, matching Ghostty's
    // `no_trailing_path_punctuation`. The dots of a final `.` or `..` segment stay.
    @Test func testPathTrailingPunctuationIsExcluded() {
        let cases: [(String, String)] = [
            ("The PR description is in /Users/alice/project/pr.md.", "/Users/alice/project/pr.md"),
            ("See /etc/hosts.", "/etc/hosts"),
            ("Wrote ./out/report.pdf.", "./out/report.pdf"),
            ("Edit src/config/url.zig.", "src/config/url.zig"),
            ("Loading /usr/share/foo...", "/usr/share/foo"),
            ("Shift+Cmd+click ~/.config/ghostty/config again.", "~/.config/ghostty/config"),
            ("Is it in /etc/hosts?", "/etc/hosts"),
            ("Did you edit src/main.zig?", "src/main.zig"),
            ("Edit ./config.toml!", "./config.toml"),
            ("see /etc/hosts; then reload", "/etc/hosts"),
            ("./foo bar! wow", "./foo bar"),
            ("cd ../..", "../.."),
            ("cd ../../..", "../../.."),
            ("ls /tmp/..", "/tmp/.."),
            ("ls ~/.", "~/.")
        ]

        for (input, expected) in cases {
            assertImplicitMatch(input: input, expected: expected)
        }
    }

    // A long run of dots after a path backs off one character at a time;
    // it must not reintroduce the backtracking fixed for scheme URLs.
    @Test func testPathWithLongTrailingPunctuation() {
        let path = "/Users/alice/project/pr.md"
        let input = path + String(repeating: ".", count: 200)

        assertImplicitMatch(input: input, expected: path)
    }

    @Test func testSchemeURLWithLongTrailingPunctuation() {
        let url = "https://example.com/a/b/c"
        let input = url + String(repeating: ".", count: 20)

        assertImplicitMatch(input: input, expected: url)
    }

    @Test func testGhosttyStyleImplicitNoMatchCases() {
        let noMatchCases = [
            "example.com",
            "www.example.com",
            "input/output",
            "foo/bar",
            "$10/bar",
            "$10/$20",
            "$10/bar.txt",
            "foo/bar,baz.txt",
            "foo$BAR/baz.txt",
            "foo~/bar.txt",
            "// foo bar",
            "//foo",
            // A trailing period does not make a bare path dotted.
            "see foo/bar."
        ]

        for input in noMatchCases {
            assertNoImplicitMatch(input: input)
        }
    }

    @Test func testGhosttyStyleImplicitSpansWrappedRows() {
        let input = "https://example.com/this/is/a/wrapped/link"
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 10, rows: 8))
        terminal.feed(text: input)

        let row0 = terminal.link(at: .buffer(Position(col: 2, row: 0)), mode: .explicitAndImplicit)
        #expect(row0 == input)

        let row1 = terminal.link(at: .buffer(Position(col: 2, row: 1)), mode: .explicitAndImplicit)
        #expect(row1 == input)

        let row2 = terminal.link(at: .buffer(Position(col: 2, row: 2)), mode: .explicitAndImplicit)
        #expect(row2 == input)
    }

    /// These characters join the letter after them into one `Character`, so
    /// the URL starts inside the first `Character` of the line.
    @Test(arguments: ["\u{600}", "\u{6dd}", "\u{d4e}", "\u{110bd}"])
    func testLookupOfAURLThatStartsInsideACharacter(_ prefix: String) {
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 40, rows: 4))
        terminal.feed(text: prefix + "https://example.com")

        let firstCell = terminal.link(at: .buffer(Position(col: 0, row: 0)), mode: .explicitAndImplicit)
        #expect(firstCell == "https://example.com")

        let interior = terminal.link(at: .buffer(Position(col: 5, row: 0)), mode: .explicitAndImplicit)
        #expect(interior == "https://example.com")

        let midLine = Terminal(delegate: self, options: TerminalOptions(cols: 40, rows: 4))
        midLine.feed(text: "foo " + prefix + "https://example.com")

        #expect(midLine.link(at: .buffer(Position(col: 3, row: 0)), mode: .explicitAndImplicit) == nil)
        #expect(midLine.link(at: .buffer(Position(col: 4, row: 0)), mode: .explicitAndImplicit) == "https://example.com")
        #expect(midLine.link(at: .buffer(Position(col: 9, row: 0)), mode: .explicitAndImplicit) == "https://example.com")
    }

    /// A `Prepend` character also joins a following `$` into one `Character`;
    /// stepping by scalar must still suppress a `$`-prefixed path match.
    @Test(arguments: ["\u{600}", "\u{6dd}", "\u{d4e}", "\u{110bd}"])
    func testDollarSuppressionStillAppliesAfterPrependCharacter(_ prefix: String) {
        assertNoImplicitMatch(input: prefix + "$10/bar.txt")
    }

    private func urlRowRanges(_ terminal: Terminal, row: Int) -> [Terminal.LinkMatch.RowRange] {
        let buffer = terminal.displayBuffer
        guard let rows = terminal.implicitURLLineRows(containing: row, in: buffer) else {
            return []
        }
        return terminal.implicitURLRowRanges(inLogicalLine: rows, in: buffer)
    }

    @Test func testURLRowRangesCoverEachRowOfAWrappedURL() {
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 10, rows: 8))
        terminal.feed(text: "xx https://example.com/abc z\r\nnext")

        let expected: [Terminal.LinkMatch.RowRange] = [
            .init(row: 0, range: 3..<10), .init(row: 1, range: 0..<10), .init(row: 2, range: 0..<6),
        ]
        for row in 0...2 {
            #expect(terminal.implicitLinkLineRows(containing: row, in: terminal.displayBuffer) == 0...2)
            #expect(urlRowRanges(terminal, row: row) == expected)
        }
        #expect(urlRowRanges(terminal, row: 3).isEmpty)
    }

    @Test func testURLRowRangesHaveURLsWithASchemeOnly() {
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 100, rows: 4))
        terminal.feed(text: "a https://a.io/1 ./x.txt src/main.swift:12 $HOME/x https://b.io/2, \u{65e5}\u{672c} mailto:me@b.io")

        #expect(urlRowRanges(terminal, row: 0) == [
            .init(row: 0, range: 2..<16), .init(row: 0, range: 51..<65), .init(row: 0, range: 72..<86),
        ])
        // The ranges are the links that a lookup gives.
        #expect(terminal.link(at: .buffer(Position(col: 51, row: 0)), mode: .explicitAndImplicit) == "https://b.io/2")
        #expect(terminal.link(at: .buffer(Position(col: 85, row: 0)), mode: .explicitAndImplicit) == "mailto:me@b.io")
        // A detected path is a link, but it has no range.
        #expect(terminal.link(at: .buffer(Position(col: 18, row: 0)), mode: .explicitAndImplicit)?.hasPrefix("./x.txt") == true)
    }

    /// A scalar of the Unicode class Prepend joins the next scalar into one
    /// character, so the URL starts inside a character of the text.
    @Test(arguments: ["\u{0600}", "\u{0605}", "\u{06DD}", "\u{070F}", "\u{08E2}", "\u{0D4E}", "\u{110BD}", "\u{111C2}"])
    func testURLRowRangesOfAURLAfterAPrependingScalar(_ scalar: String) {
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 40, rows: 4))
        terminal.feed(text: scalar + "https://a.io/x\r\n" + scalar + "$https://a.io/x")
        // The scalar has its cell, so it is in the text that is searched.
        #expect(String(terminal.displayBuffer.lines[0][0].getCharacter()) == scalar)

        #expect(urlRowRanges(terminal, row: 0).count == 1)
        // A `$` before the URL stops the match, also after such a scalar.
        #expect(urlRowRanges(terminal, row: 1).isEmpty)
    }

    /// The limit is in cells: at each width, a line of the limit is searched
    /// and a line of one more row is not.
    @Test(arguments: [10, 64, 200])
    func testURLRowRangesSkipALogicalLineOverTheCellLimit(cols: Int) {
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: cols, rows: 8, scrollback: 1000))
        let rows = Terminal.implicitURLMaximumCells / cols
        terminal.feed(text: "https://example.com/" + String(repeating: "a", count: rows * cols - 20) + "\r\n")
        terminal.feed(text: "https://example.com/" + String(repeating: "b", count: rows * cols - 19))
        let buffer = terminal.displayBuffer

        // The result is the same from the first, a middle and the last row.
        for row in [0, rows / 2, rows - 1] {
            #expect(terminal.implicitURLLineRows(containing: row, in: buffer) == 0...(rows - 1))
            #expect(urlRowRanges(terminal, row: row).count == rows)
            let match = terminal.linkMatch(at: .buffer(Position(col: 0, row: row)), mode: .explicitAndImplicit)
            #expect(match.map { terminal.isImplicitURL($0, in: buffer) } == true)
        }

        let long = rows...(2 * rows)
        for row in [long.lowerBound, long.lowerBound + rows / 2, long.upperBound] {
            #expect(terminal.implicitLinkLineRows(containing: row, in: buffer) == long)
            #expect(terminal.implicitURLLineRows(containing: row, in: buffer) == nil)
            // The text is still a link for a lookup, but not an underlined URL.
            let match = terminal.linkMatch(at: .buffer(Position(col: 0, row: row)), mode: .explicitAndImplicit)
            #expect(match != nil)
            #expect(match.map { terminal.isImplicitURL($0, in: buffer) } == false)
        }
    }

    @Test func testURLLineRowsOfAVeryLongLogicalLine() {
        let rows = 15_000
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 10, rows: 8, scrollback: rows))
        terminal.feed(text: String(repeating: "a", count: 10 * rows) + "\r\nhttps://a.io")
        let buffer = terminal.displayBuffer

        for row in [0, rows / 2, rows - 1] {
            #expect(terminal.implicitURLLineRows(containing: row, in: buffer) == nil)
        }
        #expect(terminal.implicitURLLineRows(containing: rows, in: buffer) == rows...(rows + 1))
        #expect(urlRowRanges(terminal, row: rows).count == 2)
    }
}
