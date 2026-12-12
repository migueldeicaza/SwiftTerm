#if os(macOS)
import Foundation
import Testing

@testable import SwiftTerm

/// Collects what a child prints; the first delivery holds the main queue so later reads queue up behind it.
private final class SlowFirstReader: LocalProcessDelegate {
    var received: [UInt8] = []
    private var held = false

    func processTerminated(_ source: LocalProcess, exitCode: Int32?) {}

    func dataReceived(slice: ArraySlice<UInt8>) {
        if !held {
            held = true
            Thread.sleep(forTimeInterval: 0.2)
        }
        received.append(contentsOf: slice)
    }

    func getWindowSize() -> winsize {
        winsize(ws_row: 24, ws_col: 80, ws_xpixel: 0, ws_ypixel: 0)
    }
}

@MainActor
final class LocalProcessCoalesceTests {

    @Test("Output written a line at a time arrives whole and in order while the main queue is busy")
    func lineAtATimeOutputArrivesWholeAndInOrder() async throws {
        let count = 20_000
        let expected = Array((1...count).map { "\($0)\n" }.joined().utf8)
        let reader = SlowFirstReader()
        let process = LocalProcess(delegate: reader)
        // Output processing off: under load the kernel's newline translation can repeat a carriage return.
        process.startProcess(executable: "/bin/sh", args: ["-c", "stty -opost && exec seq 1 \(count)"])

        let deadline = Date().addingTimeInterval(30)
        while reader.received.count < expected.count && Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        #expect(reader.received.count == expected.count)
        #expect(reader.received == expected)
    }
}
#endif
