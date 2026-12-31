import Foundation
import Testing
@testable import SwiftTerm

/// Verifies that a full reset (RIS, `ESC c`, and direct `resetToInitialState()`)
/// resets input/mouse/focus/wrap/scroll modes, palette, titles, document URI,
/// progress reports, active selections, UTF-8 putback, and parser state.
@Suite("Full reset terminal state parity")
struct FullResetStateTests {
    private let esc = "\u{1b}"

    private final class TrackingDelegate: TerminalDelegate {
        var sentData: [[UInt8]] = []
        var titles: [String] = []
        var iconTitles: [String] = []
        var documentUpdates: [String?] = []
        var directoryUpdates: [String?] = []
        var progressReports: [Terminal.ProgressReport] = []
        var colorChanges: [Int?] = []
        var selectionChangeCount = 0

        func send(source: Terminal, data: ArraySlice<UInt8>) {
            sentData.append(Array(data))
        }

        func setTerminalTitle(source: Terminal, title: String) {
            titles.append(title)
        }

        func setTerminalIconTitle(source: Terminal, title: String) {
            iconTitles.append(title)
        }

        func hostCurrentDocumentUpdated(source: Terminal) {
            documentUpdates.append(source.hostCurrentDocument)
        }

        func hostCurrentDirectoryUpdated(source: Terminal) {
            directoryUpdates.append(source.hostCurrentDirectory)
        }

        func progressReport(source: Terminal, report: Terminal.ProgressReport) {
            progressReports.append(report)
        }

        func colorChanged(source: Terminal, idx: Int?) {
            colorChanges.append(idx)
        }

        func selectionChanged(source: Terminal) {
            selectionChangeCount += 1
        }

        func isProcessTrusted(source: Terminal) -> Bool {
            true
        }
    }

    private func report(_ mode: Int, _ terminal: Terminal, _ delegate: TrackingDelegate) -> String? {
        terminal.feed(text: "\(esc)[?\(mode)$p")
        return delegate.sentData.last.map { String(decoding: $0, as: UTF8.self) }
    }

    private func triggerReset(_ terminal: Terminal, viaParser: Bool) {
        if viaParser {
            terminal.feed(text: "\(esc)c")
        } else {
            terminal.resetToInitialState()
        }
    }

    private static let decModes: [Int] = [
        1, 4, 5, 6, 7, 9, 12, 25, 40, 41, 45, 66, 67, 69, 95,
        1000, 1002, 1003, 1004, 1005, 1006, 1007, 1015, 1016, 1045,
        2004, 2026, 2031, 2033, 2048,
    ]

    @Test("RIS resets every supported DEC private mode to its default", arguments: [true, false])
    func risResetsAllDecPrivateModes(viaParser: Bool) {
        let delegate = TrackingDelegate()
        let terminal = Terminal(delegate: delegate, options: TerminalOptions(cols: 20, rows: 6))

        for mode in Self.decModes {
            let initial = report(mode, terminal, delegate)
            let toggle = (initial == "\(esc)[?\(mode);1$y") ? "l" : "h"
            terminal.feed(text: "\(esc)[?\(mode)\(toggle)")
            #expect(report(mode, terminal, delegate) != initial, "mode \(mode) should change before reset")

            triggerReset(terminal, viaParser: viaParser)
            #expect(report(mode, terminal, delegate) == initial, "mode \(mode) should return to initial after reset")
        }
    }

    @Test(
        "RIS resets mouse coordinate encoding to X10",
        arguments: [1005, 1006, 1015, 1016]
    )
    func risResetsMouseEncodingToX10(encodingMode: Int) {
        let delegate = TrackingDelegate()
        let terminal = Terminal(delegate: delegate, options: TerminalOptions(cols: 40, rows: 10))

        terminal.feed(text: "\(esc)[?1000h\(esc)[?\(encodingMode)h")
        #expect(report(encodingMode, terminal, delegate) == "\(esc)[?\(encodingMode);1$y")

        terminal.feed(text: "\(esc)c")
        #expect(terminal.mouseMode == .off)
        #expect(!terminal.isPixelMouseProtocol)
        #expect(report(encodingMode, terminal, delegate) == "\(esc)[?\(encodingMode);2$y")

        // Enabling only mouse tracking after RIS must use X10 encoding, not the old encoding.
        terminal.feed(text: "\(esc)[?1000h")
        delegate.sentData.removeAll()
        let flags = terminal.encodeButton(button: 0, release: false, shift: false, meta: false, control: false)
        terminal.sendEvent(buttonFlags: flags, x: 2, y: 3)

        #expect(delegate.sentData.count == 1)
        #expect(delegate.sentData[0] == [0x1b, UInt8(ascii: "["), UInt8(ascii: "M"), 32, 35, 36])
    }

    @Test("RIS disables focus reporting while preserving current host focus state", arguments: [true, false])
    func risDisablesFocusReporting(viaParser: Bool) {
        let delegate = TrackingDelegate()
        let terminal = Terminal(delegate: delegate, options: TerminalOptions(cols: 20, rows: 6))

        terminal.setTerminalFocus(false)
        terminal.feed(text: "\(esc)[?1004h")
        #expect(delegate.sentData.last == Array("\(esc)[O".utf8))
        #expect(terminal.inputStateSnapshot().focusReportingEnabled)

        triggerReset(terminal, viaParser: viaParser)
        #expect(!terminal.inputStateSnapshot().focusReportingEnabled)
        #expect(report(1004, terminal, delegate) == "\(esc)[?1004;2$y")

        delegate.sentData.removeAll()
        terminal.setTerminalFocus(true)
        terminal.setTerminalFocus(false)
        #expect(delegate.sentData.isEmpty)

        // Re-enabling 1004 should still immediately report the live focus state (unfocused).
        terminal.feed(text: "\(esc)[?1004h")
        #expect(delegate.sentData.last == Array("\(esc)[O".utf8))
    }

    @Test("RIS resets 256-color palette and notifies only when modified", arguments: [true, false])
    func risResetsPaletteOnlyNotifyingWhenModified(viaParser: Bool) {
        let delegate = TrackingDelegate()
        let terminal = Terminal(delegate: delegate, options: TerminalOptions(cols: 20, rows: 6))
        let originalColor1 = terminal.ansiColors[1]

        // Reset with an unmodified palette must not emit a spurious colorChanged notification.
        triggerReset(terminal, viaParser: viaParser)
        #expect(delegate.colorChanges.isEmpty)

        // Modify palette entry 1 via OSC 4, then reset.
        terminal.feed(text: "\(esc)]4;1;rgb:11/22/33\u{07}")
        #expect(terminal.ansiColors[1] != originalColor1)
        delegate.colorChanges.removeAll()

        triggerReset(terminal, viaParser: viaParser)
        #expect(terminal.ansiColors[1] == originalColor1)
        #expect(delegate.colorChanges == [nil])
    }

    @Test("RIS clears titles, title stacks, and OSC 6 document URI with gated notifications", arguments: [true, false])
    func risClearsTitlesStacksAndDocument(viaParser: Bool) {
        let delegate = TrackingDelegate()
        let terminal = Terminal(delegate: delegate, options: TerminalOptions(cols: 20, rows: 6))

        // Unset titles/document must not emit notifications on reset.
        triggerReset(terminal, viaParser: viaParser)
        #expect(delegate.titles.isEmpty)
        #expect(delegate.iconTitles.isEmpty)
        #expect(delegate.documentUpdates.isEmpty)

        // Set window title, icon title, push both onto stacks, and set OSC 6 document.
        terminal.feed(text: "\(esc)]2;OuterTitle\u{07}\(esc)]1;OuterIcon\u{07}")
        terminal.feed(text: "\(esc)[22;0t")
        terminal.feed(text: "\(esc)]2;InnerTitle\u{07}\(esc)]1;InnerIcon\u{07}")
        terminal.feed(text: "\(esc)]6;file://localhost/tmp/readme.md\u{07}")

        #expect(terminal.terminalTitle == "InnerTitle")
        #expect(terminal.iconTitle == "InnerIcon")
        #expect(terminal.hostCurrentDocument == "file://localhost/tmp/readme.md")

        delegate.titles.removeAll()
        delegate.iconTitles.removeAll()
        delegate.documentUpdates.removeAll()

        triggerReset(terminal, viaParser: viaParser)
        #expect(terminal.terminalTitle.isEmpty)
        #expect(terminal.iconTitle.isEmpty)
        #expect(terminal.terminalTitleStack.isEmpty)
        #expect(terminal.terminalIconStack.isEmpty)
        #expect(terminal.hostCurrentDocument == nil)
        #expect(delegate.titles == [""])
        #expect(delegate.iconTitles == [""])
        #expect(delegate.documentUpdates == [nil])

        // Popping title/icon stack after RIS must be a no-op.
        delegate.titles.removeAll()
        delegate.iconTitles.removeAll()
        terminal.feed(text: "\(esc)[23;0t")
        #expect(delegate.titles.isEmpty)
        #expect(delegate.iconTitles.isEmpty)
    }

    @Test("RIS clears live OSC 9;4 progress report and stays quiet when none is active", arguments: [true, false])
    func risClearsLiveProgressReport(viaParser: Bool) {
        let delegate = TrackingDelegate()
        let terminal = Terminal(delegate: delegate, options: TerminalOptions(cols: 20, rows: 6))

        // No progress report active -> RIS emits nothing.
        triggerReset(terminal, viaParser: viaParser)
        #expect(delegate.progressReports.isEmpty)

        // Start a report -> RIS emits a single `.remove`.
        terminal.feed(text: "\(esc)]9;4;1;55\u{07}")
        #expect(delegate.progressReports == [Terminal.ProgressReport(state: .set, progress: 55)])

        triggerReset(terminal, viaParser: viaParser)
        #expect(delegate.progressReports == [
            Terminal.ProgressReport(state: .set, progress: 55),
            Terminal.ProgressReport(state: .remove, progress: nil),
        ])

        // A second RIS emits nothing.
        triggerReset(terminal, viaParser: viaParser)
        #expect(delegate.progressReports.count == 2)
    }

    @Test("RIS clears active selections and notifies selectionChanged", arguments: [true, false])
    func risClearsActiveSelection(viaParser: Bool) {
        let delegate = TrackingDelegate()
        let terminal = Terminal(delegate: delegate, options: TerminalOptions(cols: 20, rows: 6))
        let selection = SelectionService(terminal: terminal)

        terminal.feed(text: "hello world")
        selection.setSoftStart(bufferPosition: Position(col: 0, row: 0))
        selection.shiftExtend(row: 0, col: 5)
        #expect(selection.active)
        let changesBefore = delegate.selectionChangeCount

        triggerReset(terminal, viaParser: viaParser)
        #expect(!selection.active)
        #expect(terminal.testingActiveSelectionCount == 0)
        #expect(delegate.selectionChangeCount > changesBefore)
    }

    @Test("Direct resetToInitialState mid-sequence and mid-UTF8 returns parser and decoder to ground")
    func directResetClearsPartialParserAndUtf8State() {
        let delegate = TrackingDelegate()
        let terminal = Terminal(delegate: delegate, options: TerminalOptions(cols: 20, rows: 6))

        // Feed leading bytes of a 3-byte UTF-8 sequence (e.g. '€' = E2 82 AC), then reset.
        terminal.feed(byteArray: [0xE2, 0x82])
        terminal.resetToInitialState()
        terminal.feed(text: "OK")
        TerminalTestHarness.assertLineText(terminal.buffer, row: 0, equals: "OK")

        // Feed an incomplete CSI sequence, then call resetToInitialState() directly.
        terminal.feed(text: "\(esc)[31")
        terminal.resetToInitialState()
        terminal.feed(text: "PLAIN")
        TerminalTestHarness.assertLineText(terminal.buffer, row: 0, equals: "PLAIN")
        #expect(terminal.getCharData(col: 0, row: 0)?.attribute == CharData.defaultAttr)
    }

    @Test("Delegate calling resetToInitialState during a parse keeps trailing incomplete sequences intact")
    func resetFromDelegateDuringParsePreservesTrailingIncompleteSequence() {
        final class ResettingTitleDelegate: TerminalDelegate {
            var didReset = false
            func send(source: Terminal, data: ArraySlice<UInt8>) {}
            func setTerminalTitle(source: Terminal, title: String) {
                if title == "a" && !didReset {
                    didReset = true
                    source.resetToInitialState()
                }
            }
        }

        let delegate = ResettingTitleDelegate()
        let terminal = Terminal(delegate: delegate, options: TerminalOptions(cols: 20, rows: 6))

        // Chunk 1 triggers setTerminalTitle("a") -> resetToInitialState(), followed
        // by an incomplete CSI sequence split across chunk 2.
        terminal.feed(text: "\(esc)]2;a\u{07}\(esc)[3")
        terminal.feed(text: "1mX")

        #expect(delegate.didReset)
        TerminalTestHarness.assertLineText(terminal.buffer, row: 0, equals: "X")
        #expect(terminal.getCharData(col: 0, row: 0)?.attribute.fg == .ansi256(code: 1))
    }

    /// The read from the host can end anywhere, so output that follows RIS must
    /// give the same screen however the bytes are split.
    @Test("Output after RIS does not depend on where the input is split", arguments: [
        "old\u{1b}c\u{1b}[31mX",
        "old\u{1b}c\u{1b}]2;title\u{07}X",
        "old\u{1b}c\u{1b}]2;title\u{1b}\\X",
        "old\u{1b}c\u{1b}_Zpayload\u{1b}\\X",
        "old\u{1b}c\u{1b}P$qm\u{1b}\\X",
        "old\u{1b}c\u{1b}(BX",
        "old\u{1b}c\u{e9}X",
        // RIS also ends a sequence that is still in progress.
        "old\u{1b}[3\u{1b}c\u{1b}[31mX",
        "old\u{1b}]2;title\u{1b}c\u{1b}[31mX",
        "old\u{1b}P$qm\u{1b}c\u{1b}[31mX",
    ])
    func outputAfterRisIsIndependentOfSplit(_ input: String) {
        func run(_ chunks: [ArraySlice<UInt8>]) -> (text: String, foreground: Attribute.Color?) {
            let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 20, rows: 6)
            for chunk in chunks {
                terminal.feed(buffer: chunk)
            }
            let text = terminal.buffer.lines[0].translateToString(trimRight: true)
            return (text, terminal.getCharData(col: 0, row: 0)?.attribute.fg)
        }

        let bytes = Array(input.utf8)
        let whole = run([bytes[...]])
        #expect(whole.text.hasSuffix("X"))
        #expect(!whole.text.contains("old"))
        for split in 1..<bytes.count {
            let result = run([bytes[..<split], bytes[split...]])
            #expect(result.text == whole.text, "split at byte \(split)")
            #expect(result.foreground == whole.foreground, "split at byte \(split)")
        }
    }

    @Test("A reset command outside a parse drops the incomplete sequence")
    func resetCommandOutsideParseDropsIncompleteSequence() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 20, rows: 6)
        terminal.feed(text: "\(esc)[3")
        terminal.cmdReset()
        terminal.feed(text: "1mX")
        TerminalTestHarness.assertLineText(terminal.buffer, row: 0, equals: "1mX")
    }

#if os(macOS)
    @MainActor
    @Test("TerminalView clears its live progress report and timer on RIS")
    func terminalViewClearsProgressReportOnRis() async {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 400, height: 240))
        view.schedulesProgressReportTimer = false

        view.feed(text: "\(esc)]9;4;1;45\u{07}")
        let deadline = ContinuousClock.now + .seconds(2)
        while view.currentProgressReport == nil && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(view.currentProgressReport == Terminal.ProgressReport(state: .set, progress: 45))

        view.feed(text: "\(esc)c")
        let clearDeadline = ContinuousClock.now + .seconds(2)
        while view.currentProgressReport != nil && ContinuousClock.now < clearDeadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(view.currentProgressReport == nil)
        #expect(view.progressReportTimer == nil)
    }
#endif
}
