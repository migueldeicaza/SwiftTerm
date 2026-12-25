import Testing
@testable import SwiftTerm

/// DECCRA in origin mode, the default parameters of the rectangle commands,
/// and DECFI in the pending-wrap position.
final class RectangleAndColumnTests {
    let esc = "\u{1b}"

    private func row(_ terminal: Terminal, _ y: Int, _ count: Int) -> String {
        String((0..<count).map { x -> Character in
            let c = terminal.getCharacter(col: x, row: y) ?? " "
            return c == "\u{0}" ? " " : c
        })
    }

    @Test func deccraDestinationFollowsOriginMode() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 20, rows: 10)
        terminal.feed(text: "abcdefgh\r\nijklmnop\r\nqrstuvwx\r\nyz012345\r\nABCDEFGH\r\nIJKLMNOP")
        terminal.feed(text: "\(esc)[?69h\(esc)[2;9s\(esc)[2;9r\(esc)[?6h")
        terminal.feed(text: "\(esc)[1;1;3;3;1;4;4;1$v")
        terminal.feed(text: "\(esc)[?69l\(esc)[r\(esc)[?6l")
        #expect(row(terminal, 3, 8) == "yz012345")
        #expect(row(terminal, 4, 8) == "ABCDjklH")
        #expect(row(terminal, 5, 8) == "IJKLrstP")
    }

    /// A copy of the 2x2 block at the top left to row 3, column 5.
    @Test(arguments: [
        "1;1;2;2;1;3;5;1",
        "1;1;2;2;1;3;5",
        "1;1;2;2;;3;5",
        ";;2;2;;3;5;",
    ])
    func deccraUsesEveryParameterItGets(_ parameters: String) {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 8, rows: 4)
        terminal.feed(text: "abcdefgh\r\nijklmnop\r\nqrstuvwx\r\nyz012345")
        terminal.feed(text: "\(esc)[\(parameters)$v")
        #expect(row(terminal, 0, 8) == "abcdefgh")
        #expect(row(terminal, 1, 8) == "ijklmnop")
        #expect(row(terminal, 2, 8) == "qrstabwx")
        #expect(row(terminal, 3, 8) == "yz01ij45")
    }

    /// Without a bottom and a right the source ends at the last row and column.
    @Test(arguments: [
        "2;3;;;1;1;1;1",
        "2;3;0;0;1;1;1;1",
        "2;3",
    ])
    func deccraSourceDefaultsToTheEndOfThePage(_ parameters: String) {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 4, rows: 3)
        terminal.feed(text: "abcd\r\nefgh\r\nijkl")
        terminal.feed(text: "\(esc)[\(parameters)$v")
        #expect(row(terminal, 0, 4) == "ghcd")
        #expect(row(terminal, 1, 4) == "klgh")
        #expect(row(terminal, 2, 4) == "ijkl")
    }

    /// An empty parameter is 0, and 0 selects the default, as in xterm.
    @Test(arguments: [
        "2;3$z", "2;3;;$z", "2;3;0;0$z",
        "2;3${", "2;3;;${", "2;3;0;0${",
        "32;2;3$x", "32;2;3;;$x", "32;2;3;0;0$x",
    ])
    func emptyBottomAndRightSelectTheEndOfThePage(_ command: String) {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 4, rows: 3)
        terminal.feed(text: "abcd\r\nefgh\r\nijkl")
        terminal.feed(text: "\(esc)[\(command)")
        #expect(row(terminal, 0, 4) == "abcd")
        #expect(row(terminal, 1, 4) == "ef  ")
        #expect(row(terminal, 2, 4) == "ij  ")
    }

    @Test func decfiInThePendingWrapPositionScrolls() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 20, rows: 5)
        terminal.feed(text: "\(esc)[1;20Hx\(esc)9")
        #expect(row(terminal, 0, 20) == String(repeating: " ", count: 18) + "x ")
        #expect(terminal.buffer.x == 19)
    }
}
