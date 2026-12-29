import Testing
@testable import SwiftTerm

/// XTSAVE (`CSI ? Pm s`) and XTRESTORE (`CSI ? Pm r`).
final class PrivateModeSaveRestoreTests {
    private let esc = "\u{1b}"

    /// The DECRQM answer for a DEC private mode: 1 is set, 2 is reset.
    private func report(_ mode: Int, _ terminal: Terminal, _ delegate: TerminalTestDelegate) -> String? {
        terminal.feed(text: "\(esc)[?\(mode)$p")
        return delegate.sentData.last.map { String(decoding: $0, as: UTF8.self) }
    }

    private static let modes = [
        1, 4, 5, 6, 7, 9, 12, 25, 40, 45, 66, 67, 69, 95,
        1000, 1002, 1003, 1004, 1005, 1006, 1007, 1015, 1016, 1045,
    ]

    @Test(arguments: modes)
    func restoreReturnsToTheSavedValue(mode: Int) {
        let (terminal, delegate) = TerminalTestHarness.makeTerminal(cols: 20, rows: 5)
        terminal.feed(text: "\(esc)[?\(mode)h\(esc)[?\(mode)s\(esc)[?\(mode)l")
        #expect(report(mode, terminal, delegate) == "\(esc)[?\(mode);2$y")
        terminal.feed(text: "\(esc)[?\(mode)r")
        #expect(report(mode, terminal, delegate) == "\(esc)[?\(mode);1$y")

        terminal.feed(text: "\(esc)[?\(mode)l\(esc)[?\(mode)s\(esc)[?\(mode)h")
        #expect(report(mode, terminal, delegate) == "\(esc)[?\(mode);1$y")
        terminal.feed(text: "\(esc)[?\(mode)r")
        #expect(report(mode, terminal, delegate) == "\(esc)[?\(mode);2$y")
    }

    /// Without a save, and after RIS discards the save, the initial value returns.
    @Test(arguments: modes)
    func restoreWithoutASaveGivesTheInitialValue(mode: Int) {
        let (terminal, delegate) = TerminalTestHarness.makeTerminal(cols: 20, rows: 5)
        let initial = report(mode, terminal, delegate)
        for value in ["h", "l"] {
            terminal.feed(text: "\(esc)[?\(mode)\(value)\(esc)[?\(mode)r")
            #expect(report(mode, terminal, delegate) == initial)
            terminal.feed(text: "\(esc)[?\(mode)\(value)\(esc)[?\(mode)s\(esc)c")
            terminal.feed(text: "\(esc)[?\(mode)\(value)\(esc)[?\(mode)r")
            #expect(report(mode, terminal, delegate) == initial)
        }
    }

    /// The tracking modes share one state, so a restore must not depend on the
    /// order of the parameters.
    @Test(arguments: ["1000;1002;1003", "1003;1002;1000", "1002", "1000", "1001"])
    func mouseTrackingIsSavedAsOneState(list: String) {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 20, rows: 5)
        terminal.feed(text: "\(esc)[?1002h\(esc)[?\(list)s\(esc)[?1003h\(esc)[?\(list)r")
        #expect(terminal.mouseMode == .buttonEventTracking)
        terminal.feed(text: "\(esc)[?1002l\(esc)[?\(list)s\(esc)[?1003h\(esc)[?\(list)r")
        #expect(terminal.mouseMode == .off)
    }

    @Test(arguments: ["1005;1006;1015;1016", "1016;1015;1006;1005", "1006"])
    func mouseEncodingIsSavedAsOneState(list: String) {
        let (terminal, delegate) = TerminalTestHarness.makeTerminal(cols: 20, rows: 5)
        terminal.feed(text: "\(esc)[?1006h\(esc)[?\(list)s\(esc)[?1016h\(esc)[?\(list)r")
        #expect(report(1006, terminal, delegate) == "\(esc)[?1006;1$y")
    }

    /// As xterm and Ghostty, a restore of DECOM homes the cursor.
    @Test func restoreOfOriginModeHomesTheCursor() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 12, rows: 6)
        terminal.feed(text: "\(esc)[2;4r\(esc)[?6h\(esc)[?6s\(esc)[?6l\(esc)[3;3H\(esc)[?6r")
        #expect(terminal.buffer.x == 0 && terminal.buffer.y == 1)
        terminal.feed(text: "\(esc)[?6l\(esc)[?6s\(esc)[?6h\(esc)[2;3H\(esc)[?6r")
        #expect(terminal.buffer.x == 0 && terminal.buffer.y == 0)
    }

    /// As for DECRST 69, the margins go back to the screen edges.
    @Test func restoreOfMarginModeOffResetsTheMargins() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 12, rows: 6)
        terminal.feed(text: "\(esc)[?69s\(esc)[?69h\(esc)[3;8s\(esc)[?69r")
        #expect(!terminal.marginMode)
        #expect(terminal.buffer.marginLeft == 0 && terminal.buffer.marginRight == 11)
    }
}
