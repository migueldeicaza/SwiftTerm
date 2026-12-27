#if os(macOS)
import AppKit
import Testing
@testable import SwiftTerm

@MainActor
struct MacLinkCursorPolicyTests {
    @Test func blockedFileKeepsTheTextCursor() throws {
        let view = TerminalView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
        view.feed(text: "\u{1b}]8;;\(missing.absoluteString)\u{7}x\u{1b}]8;;https://example.test\u{7}y\u{1b}]8;;\u{7}")
        let cell = try #require(view.cellDimension)
        let y = view.bounds.maxY - cell.height / 2
        let filePoint = NSPoint(x: cell.width / 2, y: y)
        let webPoint = NSPoint(x: cell.width * 1.5, y: y)

        #expect(view.pointerCursor(at: filePoint, modifiers: .command) === NSCursor.iBeam)
        #expect(view.pointerCursor(at: webPoint, modifiers: .command) === NSCursor.pointingHand)
    }

    /// A host that opens some links itself shows the hand over them, and
    /// keeps the default answer for the others.
    @Test func anOverrideDecidesForEachLink() throws {
        let view = FileOpeningTerminalView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
        view.feed(text: "\u{1b}]8;;\(missing.absoluteString)\u{7}x\u{1b}]8;;https:///no-host\u{7}y\u{1b}]8;;\u{7}")
        let cell = try #require(view.cellDimension)
        let y = view.bounds.maxY - cell.height / 2
        let filePoint = NSPoint(x: cell.width / 2, y: y)
        let blockedPoint = NSPoint(x: cell.width * 1.5, y: y)

        #expect(view.pointerCursor(at: filePoint, modifiers: .command) === NSCursor.pointingHand)
        #expect(view.asked.last == missing.absoluteString)
        #expect(view.pointerCursor(at: blockedPoint, modifiers: .command) === NSCursor.iBeam)

        // While OSC 8 links are off, a click does nothing, so no hand shows,
        // and the view does not ask.
        view.enableOsc8Hyperlinks = false
        let asked = view.asked.count
        #expect(view.pointerCursor(at: filePoint, modifiers: .command) === NSCursor.iBeam)
        #expect(view.asked.count == asked)
    }

    /// An implicit link shows the hand only in the modes that underline it
    /// under the pointer, and the explicit-only path keeps the text pointer.
    @Test func implicitLinkFollowsTheHighlightMode() throws {
        let view = TerminalView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        view.feed(text: "https://example.com/path")
        let cell = try #require(view.cellDimension)
        let point = NSPoint(x: cell.width * 2, y: view.bounds.maxY - cell.height / 2)

        view.linkHighlightMode = .hoverWithModifier
        #expect(view.pointerCursor(at: point, modifiers: .command) === NSCursor.pointingHand)
        #expect(view.linkHighlightRange != nil)
        #expect(view.pointerCursor(at: point, modifiers: []) === NSCursor.iBeam)
        #expect(view.linkHighlightRange == nil)

        view.linkHighlightMode = .hover
        #expect(view.pointerCursor(at: point, modifiers: []) === NSCursor.pointingHand)

        view.linkHighlightMode = .always
        #expect(view.pointerCursor(at: point, modifiers: .command) === NSCursor.iBeam)
        #expect(view.linkHighlightRange == nil)
    }

    @Test func osc22NoneAndSelectionDragCoexistWithLinkCursor() throws {
        let view = TerminalView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        view.feed(text: "https://example.com/path\u{1b}]22;none\u{1b}\\")
        let cell = try #require(view.cellDimension)
        let point = NSPoint(x: cell.width * 2, y: view.bounds.maxY - cell.height / 2)
        let hidden = view.pointerCursor(modifiers: [])

        // In default hoverWithModifier mode, OSC 22 none stays hidden without Command,
        // and shows pointingHand when Command makes a click open the link.
        view.linkHighlightMode = .hoverWithModifier
        #expect(view.pointerCursor(at: point, modifiers: []) === hidden)
        #expect(view.pointerCursor(at: point, modifiers: .command) === NSCursor.pointingHand)

        // During an active local selection drag, the selection cursor wins over link hover.
        view.didSelectionDrag = true
        #expect(view.pointerCursor(at: point, modifiers: .command) === NSCursor.iBeam)
        view.didSelectionDrag = false
    }
}

/// Opens local files itself, as a host that resolves them on a remote host
/// does, and leaves the other links to the default answer.
final class FileOpeningTerminalView: TerminalView {
    var asked: [String] = []

    override func pointerShowsHand(overLink link: String, isExplicit: Bool) -> Bool {
        asked.append(link)
        if link.hasPrefix("file:") {
            return true
        }
        return super.pointerShowsHand(overLink: link, isExplicit: isExplicit)
    }
}
#endif
