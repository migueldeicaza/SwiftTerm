import Dispatch
import Foundation
import Testing
@testable import SwiftTerm

@Suite("OSC 7577 program resume framing")
struct ProgramResumeFramingTests {
    private static let barrierCode = 7578

    /// Observes the requested OSC codes plus a barrier code, runs `body`, and
    /// drains the serial observer queue before returning the captured events.
    private func observeEvents(
        on terminal: Terminal,
        codes: Set<Int> = [7577],
        during body: () -> Void
    ) -> [TerminalOscEvent] {
        let received = Locked<[TerminalOscEvent]>([])
        let barrier = DispatchSemaphore(value: 0)
        var observedCodes = codes
        observedCodes.insert(Self.barrierCode)

        let observation = terminal.observeOscEvents(codes: observedCodes) { event in
            if event.code == Self.barrierCode {
                barrier.signal()
                return
            }
            received.withLock { $0.append(event) }
        }

        body()
        terminal.feed(text: "\u{1b}]\(Self.barrierCode);barrier\u{7}")
        #expect(barrier.wait(timeout: .now() + 2) == .success)
        withExtendedLifetime(observation) {}
        return received.withLock { $0 }
    }

    @Test func exactSpellingRequired() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 20, rows: 2)
        terminal.silentLog = true

        let events = observeEvents(on: terminal) {
            terminal.feed(text: "\u{1b}]7577;hello\u{7}")
            terminal.feed(text: "\u{1b}]7577;world\u{1b}\\")
            terminal.feed(text: "\u{1b}]07577;leading-zero\u{7}")
            terminal.feed(text: "\u{1b}]0007577;leading-zeros\u{1b}\\")
            terminal.feed(text: "\u{1b}]7577\u{7}")
            terminal.feed(text: "\u{1b}]7577\u{1b}\\")
            terminal.feed(text: "\u{1b}]\u{0}7577;nul-prefix\u{7}")
            terminal.feed(text: "\u{1b}]\u{0}7577;nul-prefix-st\u{1b}\\")
            terminal.feed(text: "\u{1b}]7\u{0}577;nul-in-code\u{7}")
            terminal.feed(text: "\u{1b}]7577;after\u{7}")
        }

        #expect(events.map { String(decoding: $0.payload, as: UTF8.self) } == ["hello", "world", "after"])
    }

    @Test func c1OscStartIsRefusedFor7577() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 40, rows: 2)
        terminal.silentLog = true

        let events = observeEvents(on: terminal) {
            // In ground state, 0x9d takes the print fast path. Enter non-ground
            // states first so 0x9d genuinely triggers .oscStart.
            // 1. After ESC, terminated by BEL.
            terminal.feed(byteArray: [0x1b, 0x9d] + Array("7577;c1-after-esc-bel\u{7}".utf8))
            // 2. After ESC, terminated by 7-bit ST.
            terminal.feed(byteArray: [0x1b, 0x9d] + Array("7577;c1-after-esc-st\u{1b}\\".utf8))
            // 3. Inside CSI, terminated by BEL.
            terminal.feed(byteArray: Array("\u{1b}[".utf8) + [0x9d] + Array("7577;c1-in-csi-bel\u{7}".utf8))
            // 4. Inside CSI, terminated by 7-bit ST.
            terminal.feed(byteArray: Array("\u{1b}[".utf8) + [0x9d] + Array("7577;c1-in-csi-st\u{1b}\\".utf8))
            // 5. After a pending ST from an earlier OSC 7577.
            terminal.feed(byteArray: Array("\u{1b}]7577;pending\u{1b}".utf8) + [0x9d] + Array("7577;c1-after-pending-st\u{7}".utf8))
            // 6. After ESC, terminated by 8-bit C1 ST (0x9c).
            terminal.feed(byteArray: [0x1b, 0x9d] + Array("7577;c1-both".utf8) + [0x9c])
            // 7-bit OSC start immediately afterwards succeeds.
            terminal.feed(text: "\u{1b}]7577;valid-7bit\u{7}")
        }

        #expect(events.map { String(decoding: $0.payload, as: UTF8.self) } == ["valid-7bit"])
        // All 0x9d sequences must have been parsed as OSCs rather than printed to the screen.
        TerminalTestHarness.assertCursor(terminal.buffer, col: 0, row: 0)
        for row in 0..<2 {
            TerminalTestHarness.assertLineText(terminal.buffer, terminal: terminal, row: row, equals: "")
        }
    }

    @Test func strictTerminatorEnforcementAndFollowingCsi() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 20, rows: 2)
        terminal.silentLog = true

        let events = observeEvents(on: terminal) {
            // ESC not followed by '\': must drop OSC 7577 and execute ESC [31m normally.
            terminal.feed(text: "\u{1b}]7577;hello\u{1b}[31mR")
            // 8-bit C1 ST (0x9c): must not deliver OSC 7577, and following text prints normally.
            terminal.feed(byteArray: Array("\u{1b}]7577;c1-st".utf8) + [0x9c] + Array("OK".utf8))
            // CAN (0x18) and SUB (0x1a) abort without dispatching.
            terminal.feed(text: "\u{1b}]7577;aborted-can\u{18}")
            terminal.feed(text: "\u{1b}]7577;aborted-sub\u{1a}")
            // Valid UTF-8 containing 0x9c continuation byte ('Ü' = 0xc3 0x9c) stays part of payload.
            terminal.feed(byteArray: Array("\u{1b}]7577;caf".utf8) + [0xc3, 0x9c, 0x07])
        }

        #expect(events.map(\.payload) == [Array("caf".utf8) + [0xc3, 0x9c]])

        let redCell = TerminalTestHarness.charData(buffer: terminal.buffer, row: 0, col: 0)
        #expect(redCell != nil)
        if let redCell {
            #expect(terminal.getCharacter(for: redCell) == "R")
            #expect(redCell.attribute.fg == .ansi256(code: 1))
        }
        #expect(String(decoding: terminal.getBufferAsData(), as: UTF8.self).hasPrefix("ROK\n"))
    }

    @Test func stSplitAcrossFeedsAtEveryByteBoundary() {
        for terminator in ["\u{1b}\\", "\u{7}"] {
            let bytes = Array(("\u{1b}]7577;hello" + terminator).utf8)
            for split in 0...bytes.count {
                let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 20, rows: 2)
                var syncReceived: [[UInt8]] = []
                terminal.registerOscHandler(code: 7577) { payload in
                    syncReceived.append(Array(payload))
                }

                let events = observeEvents(on: terminal) {
                    terminal.feed(buffer: bytes[..<split])
                    if split < bytes.count {
                        // Synchronous handler proves nothing dispatched before the full terminator.
                        #expect(syncReceived.isEmpty)
                    }
                    terminal.feed(buffer: bytes[split...])
                    #expect(syncReceived == [Array("hello".utf8)])
                }

                #expect(events.map(\.payload) == [Array("hello".utf8)])
            }
        }
    }

    @Test func bytesIn0x80To0x9fStayPayloadAcrossSplitFeedsAndAfterC0() {
        let payloads: [[UInt8]] = [
            Array("a".utf8) + [0x85] + Array("b".utf8),
            Array("a".utf8) + [0x85, 0x9b] + Array("31mb".utf8),
            Array("a".utf8) + [0x00, 0x85] + Array("b".utf8),
            Array("a".utf8) + [0x00, 0x85, 0x9b, 0x9d] + Array("b".utf8),
        ]

        for payload in payloads {
            let full = Array("\u{1b}]7577;".utf8) + payload + [0x07]
            for split in 0...full.count {
                let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 20, rows: 3)
                terminal.silentLog = true

                var syncReceived: [[UInt8]] = []
                terminal.registerOscHandler(code: 7577) { data in
                    syncReceived.append(Array(data))
                }

                let events = observeEvents(on: terminal) {
                    terminal.feed(buffer: full[..<split])
                    terminal.feed(buffer: full[split...])
                }

                #expect(syncReceived == [payload])
                #expect(events.map(\.payload) == [payload])
                // NEL (0x85) must not move the cursor and no payload text may print on screen.
                TerminalTestHarness.assertCursor(terminal.buffer, col: 0, row: 0)
                for row in 0..<3 {
                    TerminalTestHarness.assertLineText(terminal.buffer, terminal: terminal, row: row, equals: "")
                }
            }
        }
    }

    @Test func everyByteAfterPendingStRecoversForNextReport() {
        for byte in UInt8.min...UInt8.max {
            let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 20, rows: 2)
            terminal.silentLog = true

            let events = observeEvents(on: terminal) {
                terminal.feed(text: "\u{1b}]7577;first\u{1b}")
                terminal.feed(byteArray: [byte])
                terminal.feed(text: "\u{1b}]7577;second\u{7}")
            }

            let expected = byte == 0x5c ? ["first", "second"] : ["second"]
            #expect(events.map { String(decoding: $0.payload, as: UTF8.self) } == expected)
        }
    }

    @Test func payloadSizeBoundariesAndRecovery() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 20, rows: 2)
        terminal.silentLog = true

        let specFloorPayload = String(repeating: "a", count: 2048)
        let maxPayload = String(repeating: "b", count: 8192)
        let overByOnePayload = String(repeating: "c", count: 8193)
        let hundredKBPayload = String(repeating: "d", count: 100 * 1024)

        let events = observeEvents(on: terminal) {
            terminal.feed(text: "\u{1b}]7577;\(specFloorPayload)\u{7}")
            terminal.feed(text: "\u{1b}]7577;\(maxPayload)\u{1b}\\")
            terminal.feed(text: "\u{1b}]7577;\(overByOnePayload)\u{7}")
            terminal.feed(text: "\u{1b}]7577;\(hundredKBPayload)\u{1b}\\")
            terminal.feed(text: "\u{1b}]7577;recovered\u{7}")
        }

        #expect(events.count == 3)
        #expect(events.map { String(decoding: $0.payload, as: UTF8.self) } == [
            specFloorPayload,
            maxPayload,
            "recovered",
        ])
    }

    @Test func splitPrefixHitsStreamingCapAndDoesNotMutateInto7501() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 20, rows: 2)
        terminal.silentLog = true
        let parser = EscapeSequenceParser()

        var dispatchedCodes: [Int] = []
        parser.oscHandlers[7501] = { _ in dispatchedCodes.append(7501) }
        parser.oscHandlers[7577] = { _ in dispatchedCodes.append(7577) }

        let events = observeEvents(on: terminal, codes: [7501, 7577]) {
            let chunk1 = Array("\u{1b}]75".utf8)
            let chunk2 = Array("77;".utf8)
            let chunk3 = Array(repeating: UInt8(ascii: "a"), count: 10 * 1024)
            let chunk4 = Array("state=working\u{7}".utf8)

            parser.parse(data: chunk1[...], terminal)
            parser.parse(data: chunk2[...], terminal)
            parser.parse(data: chunk3[...], terminal)

            #expect(parser._oscLimitExceeded)
            #expect(parser._osc.count <= 9)
            #expect(parser._osc.starts(with: Array("7577;".utf8)))

            // Subsequent mixed C0 + text bytes reuse the same storage buffer without reallocating.
            let bufferAddress = parser._osc.withUnsafeBufferPointer { $0.baseAddress }
            let mixed = Array("\u{0}x\u{0}y\u{0}z".utf8)
            parser.parse(data: mixed[...], terminal)
            #expect(parser._osc.withUnsafeBufferPointer { $0.baseAddress } == bufferAddress)
            #expect(parser._osc.count == 9)
            #expect(parser._osc.starts(with: Array("7577;".utf8)))

            parser.parse(data: chunk4[...], terminal)
            #expect(!parser._oscLimitExceeded)
            #expect(parser._osc.isEmpty)

            let valid = Array("\u{1b}]7577;after-cap\u{7}".utf8)
            parser.parse(data: valid[...], terminal)
        }

        #expect(dispatchedCodes == [7577])
        #expect(terminal.programStatusRecords.isEmpty)
        #expect(events.map(\.code) == [7577])
        #expect(events.map { String(decoding: $0.payload, as: UTF8.self) } == ["after-cap"])
    }

    @Test func oversizedProgramResumeEndsAtC1StAndKeepsFollowingText() {
        let prefix = Array("\u{1b}]7577;".utf8)
        let tails: [[UInt8]] = [[], [0xc3, 0x9c], [0xe2, 0x9c, 0x93], [0xf0, 0x9c, 0x80, 0x80]]
        for discardedTail in tails {
            let payload = prefix + Array(repeating: UInt8(ascii: "x"), count: 9000)
            let discarded = payload + discardedTail + Array("DISCARD".utf8)
            let input = discarded + [0x9c] + Array("VISIBLE".utf8)
            let splits = [0, 8197, 8198, payload.count, payload.count + 1,
                          discarded.count, discarded.count + 1, input.count]
            for split in splits {
                let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 20, rows: 2)
                terminal.silentLog = true

                let events = observeEvents(on: terminal, codes: [7501, 7577]) {
                    terminal.feed(buffer: input[..<split])
                    terminal.feed(buffer: input[split...])
                    terminal.feed(text: "\u{1b}]7577;ok\u{7}")
                }

                #expect(events.map(\.code) == [7577])
                #expect(events.map { String(decoding: $0.payload, as: UTF8.self) } == ["ok"])
                #expect(String(decoding: terminal.getBufferAsData(), as: UTF8.self).hasPrefix("VISIBLE\n"))
            }
        }
    }

    @Test func embeddedC0BytesArePreservedAndCountedTowardCap() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 20, rows: 2)
        terminal.silentLog = true

        let exactCapWithC0 = [UInt8](repeating: 0x00, count: 8192)
        let overCapWithC0 = [UInt8](repeating: 0x00, count: 8193)

        let events = observeEvents(on: terminal) {
            terminal.feed(byteArray: Array("\u{1b}]7577;".utf8) + [0x61, 0x00, 0x62, 0x07])
            terminal.feed(byteArray: Array("\u{1b}]7577;".utf8) + [0x61, 0x09, 0x0a, 0x0d, 0x62, 0x1b, 0x5c])
            terminal.feed(byteArray: Array("\u{1b}]7577;".utf8) + exactCapWithC0 + [0x07])
            terminal.feed(byteArray: Array("\u{1b}]7577;".utf8) + overCapWithC0 + [0x07])
            terminal.feed(text: "\u{1b}]7577;tail\u{7}")
        }

        #expect(events.map(\.payload) == [
            [0x61, 0x00, 0x62],
            [0x61, 0x09, 0x0a, 0x0d, 0x62],
            exactCapWithC0,
            Array("tail".utf8),
        ])
    }

    @Test func largeOtherOscSequencesRemainUncappedBy7577Limit() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 20, rows: 2)
        terminal.silentLog = true

        let largeOsc52 = "c;" + String(repeating: "A", count: 16 * 1024)
        let largeOsc1337 = "File=inline=0:" + String(repeating: "B", count: 16 * 1024)

        let events = observeEvents(on: terminal, codes: [52, 1337]) {
            terminal.feed(text: "\u{1b}]52;\(largeOsc52)\u{7}")
            terminal.feed(text: "\u{1b}]1337;\(largeOsc1337)\u{1b}\\")
        }

        #expect(events.count == 2)
        #expect(events[0].code == 52)
        #expect(events[0].payload == Array(largeOsc52.utf8))
        #expect(events[1].code == 1337)
        #expect(events[1].payload == Array(largeOsc1337.utf8))
    }
}
