//
//  DecrqssLimitTests.swift
//  SwiftTermTests
//
import Testing

@testable import SwiftTerm

struct DecrqssLimitTests {
    private let esc = "\u{1b}"

    private var invalidReply: [UInt8] {
        Array("\(esc)P0$r\(esc)\\".utf8)
    }

    private func request(_ payload: String) -> String {
        "\(esc)P$q\(payload)\(esc)\\"
    }

    @Test func theAccumulatorKeepsAPayloadAtTheLimit() {
        var payload = Terminal.BoundedDcsPayload(limit: 2)
        payload.append([0x61][...])
        payload.append([0x62][...])
        #expect(payload.take() == [0x61, 0x62])
        #expect(payload.bytes == [])
    }

    @Test func theAccumulatorDiscardsAndDoesNotTruncate() {
        var payload = Terminal.BoundedDcsPayload(limit: 2)
        payload.append([0x61, 0x62][...])
        payload.append([0x63][...])
        #expect(payload.bytes == nil)
        payload.append([0x64][...])
        #expect(payload.take() == nil)
        #expect(payload.bytes == [])
    }

    @Test func theLimitIsTheLengthOfTheLongestKnownRequest() {
        let longest = Terminal.DECRQSS.knownRequests.map { $0.utf8.count }.max()
        #expect(longest == Terminal.DECRQSS.maximumRequestBytes)
    }

    @Test func eachKnownRequestReceivesAValidReply() {
        let (terminal, delegate) = TerminalTestHarness.makeTerminal()
        for known in Terminal.DECRQSS.knownRequests {
            terminal.feed(text: request(known))
        }
        #expect(delegate.sentData.count == Terminal.DECRQSS.knownRequests.count)
        let prefix = Array("\(esc)P1$r".utf8)
        for reply in delegate.sentData {
            #expect(reply.starts(with: prefix))
        }
    }

    @Test(arguments: [" qX", "mm", "rr"])
    func aValidRequestWithOneMoreByteIsInvalid(_ payload: String) {
        let (terminal, delegate) = TerminalTestHarness.makeTerminal()
        terminal.feed(text: request(payload))
        #expect(delegate.sentData == [invalidReply])
    }

    @Test func aLongPayloadIsNotKeptAndReceivesOneReply() {
        let (terminal, delegate) = TerminalTestHarness.makeTerminal()
        terminal.feed(text: "\(esc)P$q")
        for _ in 0..<8 {
            terminal.feed(text: "AAAAAAAA")
        }
        let handler = terminal.activeDcsHandlerForTesting as? Terminal.DECRQSS
        #expect(handler != nil)
        #expect(handler?.payload.bytes == nil)
        #expect(delegate.sentData.isEmpty)

        terminal.feed(text: "\(esc)\\")
        #expect(delegate.sentData == [invalidReply])
        #expect(terminal.activeDcsHandlerForTesting == nil)
    }

    @Test func anEmptyDecrqssUnhooksAndRepliesInvalid() {
        let (terminal, delegate) = TerminalTestHarness.makeTerminal()
        terminal.feed(text: request(""))
        #expect(delegate.sentData == [invalidReply])
        #expect(terminal.activeDcsHandlerForTesting == nil)
    }

    @Test func aValidRequestSplitAcrossFeedsReceivesItsReply() {
        let (terminal, delegate) = TerminalTestHarness.makeTerminal()
        terminal.feed(text: "\(esc)P$q ")
        terminal.feed(text: "q\(esc)\\")
        #expect(delegate.sentData == [Array("\(esc)P1$r2 q\(esc)\\".utf8)])
    }

    @Test func aValidRequestAfterALongRequestReceivesItsReply() {
        let (terminal, delegate) = TerminalTestHarness.makeTerminal()
        terminal.feed(text: request(String(repeating: "A", count: 64)))
        terminal.feed(text: request(" q"))
        #expect(delegate.sentData == [
            invalidReply,
            Array("\(esc)P1$r2 q\(esc)\\".utf8),
        ])
    }

    @Test func anUnterminatedLongRequestSendsNothingOnParserReset() {
        let (terminal, delegate) = TerminalTestHarness.makeTerminal()
        terminal.feed(text: "\(esc)P$q" + String(repeating: "A", count: 64))
        terminal.resetParserForTesting()
        #expect(terminal.activeDcsHandlerForTesting == nil)
        #expect(delegate.sentData.isEmpty)

        terminal.feed(text: request(" q"))
        #expect(delegate.sentData == [Array("\(esc)P1$r2 q\(esc)\\".utf8)])
    }
}
