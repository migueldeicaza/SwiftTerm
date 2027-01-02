#if os(macOS)
import Foundation
@testable import SwiftTerm
import Testing

@MainActor
@Suite("TerminalView recent semantic prompts")
struct SemanticPromptSnapshotTests {
    private let prompt = "\u{1b}]133;A\u{7}"
    private let secondary = "\u{1b}]133;A;k=s\u{7}"
    private let input = "\u{1b}]133;B\u{7}"
    private let output = "\u{1b}]133;C\u{7}"
    private let end = "\u{1b}]133;D;0\u{7}"

    private func makeView(scrollback: Int = 60) -> TerminalView {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 640, height: 320),
                                options: TerminalOptions(scrollback: scrollback))
        view.resize(cols: 12, rows: 4)
        return view
    }

    private func command(_ text: String, emits result: String = "") -> String {
        prompt + "$ " + input + text + "\r\n" + output + result + end
    }

    private func feed(_ view: TerminalView, _ stream: String, until text: String) throws {
        view.feed(text: stream)
        let deadline = Date(timeIntervalSinceNow: 5)
        while Date() < deadline {
            let rows = view.terminalContentSnapshot(region: .viewport)?.rows
            if rows?.contains(where: { $0.text == text }) == true { return }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        try #require(Bool(false), "Terminal parser did not reach \(text)")
    }

    @Test func copiesOnlyMarkedPromptsAndRevealsEitherWrappedDuplicate() throws {
        let view = makeView()
        let text = "echo 0123456789"
        try feed(view, "$ " + text + "\r\n"
                 + command(text, emits: "first\r\n\r\nagain\r\n")
                 + command(text, emits: "second\r\n") + prompt + "ready", until: "ready")
        let prompts = view.recentSemanticPrompts(maximumRows: .max)
        #expect(prompts.map(\.promptText) == ["$ ", "$ ", "ready"])
        #expect(prompts.map(\.inputText) == [text, text, ""])
        #expect(prompts.map(\.outputRowCount) == [2, 1, 0])
        #expect(view.recentSemanticPrompts(maximumRows: 0).isEmpty)
        #expect(view.recentSemanticPrompts(maximumRows: .min).isEmpty)
        #expect(view.recentSemanticPrompts(maximumRows: 1).map(\.promptText) == ["ready"])

        let first = try #require(prompts.first)
        let next = try #require(prompts.dropFirst().first)
        #expect(first.anchor != next.anchor)
        #expect(view.revealSemanticPrompt(first.anchor))
        #expect(view.terminalStateSnapshot().viewportRow == 2)
        #expect(view.revealSemanticPrompt(next.anchor))
        #expect(view.terminalStateSnapshot().viewportRow == 7)
    }

    @Test func retainsAnEmptyPromptAndCopiesWideAndMultilineInput() throws {
        let view = makeView()
        let firstLine = "界e\u{301}"
        try feed(view, prompt + input + firstLine + "\u{1b}[2Cx\r\n" + secondary + "> "
                 + input + "second\r\n" + prompt + "ready", until: "ready")
        let entry = try #require(view.recentSemanticPrompts(maximumRows: 30).first)
        #expect(entry.promptText.isEmpty)
        #expect(entry.inputText == firstLine + "  x\nsecond")
        #expect(entry.outputRowCount == 0)
    }

    @Test func aJoiningMarkKeepsInputAfterDirectCursorMotion() throws {
        let view = makeView()
        let moveToSecondRow = "\u{1b}[2;1H"
        let joinPrompt = "\u{1b}]133;P;k=s\u{7}"
        try feed(view, prompt + "$ " + input + "first" + moveToSecondRow
                 + joinPrompt + "> " + input + "second", until: "> second")
        #expect(view.recentSemanticPrompts(maximumRows: 30).map(\.inputText) == ["first\nsecond"])
    }

    @Test(arguments: [
        ("erased\r\norphan", ["orphan"]),
        ("0123456789orphan", ["orphan"]),
        ("0123456789orphan-row12tail", ["orphan-row12", "tail"]),
    ])
    func deletingAPromptDoesNotAttachItsContinuationToThePreviousPrompt(
        text: String, survivingRows: [String]
    ) throws {
        let view = makeView()
        view.resize(cols: 12, rows: 5)
        let lastRow = try #require(survivingRows.last)
        try feed(view, command("first") + prompt + "$ " + input + text, until: lastRow)
        let original = view.recentSemanticPrompts(maximumRows: 30)
        #expect(original.map(\.inputText) == ["first", text.replacingOccurrences(of: "\r\n", with: "\n")])

        let deletePrompt = "\u{1b}[2;1H\u{1b}[M"
        let moveToFourthRow = "\u{1b}[4;1H"
        try feed(view, deletePrompt + moveToFourthRow + prompt + "ready", until: "ready")

        let rows = try #require(view.terminalContentSnapshot(region: .viewport)?.rows)
        #expect(Array(rows.dropFirst().prefix(survivingRows.count).map(\.text)) == survivingRows)
        #expect(!rows[1].isWrapped)
        #expect(rows[2].isWrapped == (survivingRows.count > 1))
        #expect(view.recentSemanticPrompts(maximumRows: 30).map(\.inputText) == ["first", ""])
    }

    @Test func rejectsATrimmedOccurrenceWithoutMovingAndFindsTheSurvivor() throws {
        let view = makeView(scrollback: 5)
        try feed(view, command("same", emits: "first\r\n")
                 + command("same", emits: "second\r\n")
                 + "plain\r\nplain\r\nplain\r\nready\r\n", until: "ready")
        let prompts = view.recentSemanticPrompts(maximumRows: 30)
        #expect(prompts.count == 2)
        let expired = try #require(prompts.first)
        let survivor = try #require(prompts.last)
        try feed(view, "next\r\n", until: "next")
        let currentTop = view.terminalStateSnapshot().viewportRow
        #expect(!view.revealSemanticPrompt(expired.anchor))
        #expect(view.terminalStateSnapshot().viewportRow == currentTop)
        #expect(view.revealSemanticPrompt(survivor.anchor))
        #expect(view.terminalStateSnapshot().viewportRow == 1)
    }

    @Test func rejectsReferencesFromAnotherViewAndBeforeAReset() throws {
        let view = makeView()
        try feed(view, command("same", emits: "first"), until: "first")
        let original = try #require(view.recentSemanticPrompts(maximumRows: 30).first)
        let other = makeView()
        try feed(other, command("same", emits: "first"), until: "first")
        #expect(!other.revealSemanticPrompt(original.anchor))

        view.resetToInitialState()
        try feed(view, command("same", emits: "reset"), until: "reset")
        #expect(!view.revealSemanticPrompt(original.anchor))
        let replacement = try #require(view.recentSemanticPrompts(maximumRows: 30).first)
        #expect(original.anchor != replacement.anchor)
        #expect(view.revealSemanticPrompt(replacement.anchor))
    }

    @Test func anAmbiguousOpeningMarkCannotIdentifyAPrompt() throws {
        let view = makeView()
        try feed(view, command("one", emits: "out\r\n") + prompt + "ready", until: "ready")
        let original = try #require(view.recentSemanticPrompts(maximumRows: 30).first)

        // Model a copied mark. A single group must never resolve to two rows.
        try view.withTerminal { terminal in
            let lines = terminal.buffer.lines
            let mark = try #require(lines[0].semanticMarks.first { $0.kind == .initial })
            lines[1].setSemanticMark(kind: .initial, column: 0, group: mark.group)
        }

        #expect(view.recentSemanticPrompts(maximumRows: 30).map(\.promptText) == ["ready"])
        let top = view.terminalStateSnapshot().viewportRow
        #expect(!view.revealSemanticPrompt(original.anchor))
        #expect(view.terminalStateSnapshot().viewportRow == top)
    }

    @Test func retainsAnAnchorAcrossWidthReflowAndIgnoresTheAlternateScreen() throws {
        let view = makeView()
        try feed(view, command("first", emits: "this output wraps onto several terminal rows\r\n")
                 + command("same") + "plain\r\nplain\r\nplain\r\nready\r\n", until: "ready")
        let original = try #require(view.recentSemanticPrompts(maximumRows: 30).last)
        #expect(view.revealSemanticPrompt(original.anchor))
        let originalRow = view.terminalStateSnapshot().viewportRow
        view.resize(cols: 24, rows: 4)
        let resized = try #require(view.recentSemanticPrompts(maximumRows: 30).last)
        #expect(resized.anchor == original.anchor)
        #expect(view.revealSemanticPrompt(original.anchor))
        let state = view.terminalStateSnapshot()
        #expect(state.viewportRow != originalRow)
        #expect(state.visibleRows.first?.text == "$ same")

        try feed(view, "\u{1b}[?1049hfull screen", until: "full screen")
        let alternateTop = view.terminalStateSnapshot().viewportRow
        #expect(view.recentSemanticPrompts(maximumRows: 30).isEmpty)
        #expect(!view.revealSemanticPrompt(original.anchor))
        #expect(view.terminalStateSnapshot().viewportRow == alternateTop)
    }
}
#endif
