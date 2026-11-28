//
//  MacPointerCursorTests.swift
//
//  The pointer over a macOS TerminalView: the I-beam for selecting text, the
//  arrow while the application receives the mouse, and the I-beam again while
//  Shift bypasses mouse reporting.
//

#if os(macOS)
import AppKit
import Metal
import Testing

@testable import SwiftTerm

@MainActor
struct MacPointerCursorTests {
    private let esc = "\u{1b}"

    private func makeView() -> TerminalView {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 400, height: 200))
        // Not the real keys: a Shift that the user holds must not change a result.
        view.heldModifierFlags = { [] }
        return view
    }

    @Test func plainOutputShowsTheIBeam() {
        let view = makeView()
        view.feed(text: "$ ls")
        #expect(view.pointerCursor(modifiers: []) === NSCursor.iBeam)
    }

    @Test func mouseReportingShowsTheArrow() {
        let view = makeView()
        view.feed(text: "\(esc)[?1000h\(esc)[?1006h")
        #expect(view.pointerCursor(modifiers: []) === NSCursor.arrow)
    }

    @Test func shiftShowsTheIBeamWhileItBypassesReporting() {
        let view = makeView()
        view.feed(text: "\(esc)[?1002h\(esc)[?1006h")
        #expect(view.pointerCursor(modifiers: .shift) === NSCursor.iBeam)

        view.feed(text: "\(esc)[>1s")
        #expect(view.pointerCursor(modifiers: .shift) === NSCursor.arrow)
    }

    @Test func turningReportingOffBringsBackTheIBeam() {
        let view = makeView()
        view.feed(text: "\(esc)[?1003h")
        #expect(view.pointerCursor(modifiers: []) === NSCursor.arrow)

        view.feed(text: "\(esc)[?1003l")
        #expect(view.pointerCursor(modifiers: []) === NSCursor.iBeam)
    }

    @Test func disallowedReportingShowsTheIBeam() {
        let view = makeView()
        view.feed(text: "\(esc)[?1000h")
        view.allowMouseReporting = false
        #expect(view.pointerCursor(modifiers: []) === NSCursor.iBeam)
    }

    @Test func cursorUpdateSetsTheArrowWhileReporting() throws {
        let view = makeView()
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.contentView = view
        view.feed(text: "\(esc)[?1003h\(esc)[?1006h")
        let event = try #require(NSEvent.mouseEvent(
            with: .mouseMoved, location: CGPoint(x: 10, y: 10), modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil,
            eventNumber: 1, clickCount: 0, pressure: 0))

        NSCursor.iBeam.set()
        view.cursorUpdate(with: event)
        #expect(NSCursor.current === NSCursor.arrow)

        view.feed(text: "\(esc)[?1003l")
        view.cursorUpdate(with: event)
        #expect(NSCursor.current === NSCursor.iBeam)
    }

    @Test func shiftEscapeNotifiesTheViewOnlyWhenItChanges() {
        let view = makeView()
        view.feed(text: "\(esc)[?1002h")
        let posts = view.eventQueue.posts

        view.feed(text: "\(esc)[>1s")
        #expect(view.eventQueue.posts == posts + 1)

        view.feed(text: "\(esc)[>1s")
        #expect(view.eventQueue.posts == posts + 1)
    }

    /// A visible window off screen holding the view, with the pointer placed
    /// over the view, since a test cannot move the real pointer.
    private func showInWindow(_ view: TerminalView) -> NSWindow {
        let window = NSWindow(contentRect: CGRect(x: -30_000, y: -30_000, width: 400, height: 200),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let content = NSView(frame: CGRect(x: 0, y: 0, width: 400, height: 200))
        window.contentView = content
        content.addSubview(view)
        view.pointerLocationInTopmostWindow = { _ in CGPoint(x: 10, y: 10) }
        window.orderFrontRegardless()
        return window
    }

    @Test func mouseModeChangeUpdatesThePointerAtOnce() {
        let view = makeView()
        let window = showInWindow(view)
        defer { window.orderOut(nil) }
        NSCursor.iBeam.set()

        view.feed(text: "\(esc)[?1000h\(esc)[?1006h")
        view.eventQueue.drain()
        #expect(NSCursor.current === NSCursor.arrow)

        view.feed(text: "\(esc)[?1000l")
        view.eventQueue.drain()
        #expect(NSCursor.current === NSCursor.iBeam)
    }

    @Test func allowMouseReportingUpdatesThePointerAtOnce() {
        let view = makeView()
        let window = showInWindow(view)
        defer { window.orderOut(nil) }
        NSCursor.iBeam.set()
        view.feed(text: "\(esc)[?1000h")
        view.eventQueue.drain()
        #expect(NSCursor.current === NSCursor.arrow)

        view.allowMouseReporting = false
        #expect(NSCursor.current === NSCursor.iBeam)
    }

    @Test func shiftUpdatesThePointerOfTheViewUnderIt() {
        let view = makeView()
        let window = showInWindow(view)
        defer { window.orderOut(nil) }
        view.feed(text: "\(esc)[?1002h")
        view.eventQueue.drain()

        view.refreshPointer(modifiers: .shift)
        #expect(NSCursor.current === NSCursor.iBeam)

        view.refreshPointer(modifiers: [])
        #expect(NSCursor.current === NSCursor.arrow)
    }

    @Test func aHiddenViewLeavesThePointerAlone() {
        let view = makeView()
        let window = showInWindow(view)
        defer { window.orderOut(nil) }
        NSCursor.iBeam.set()
        view.feed(text: "\(esc)[?1000h")
        view.eventQueue.drain()
        #expect(NSCursor.current === NSCursor.arrow)

        view.isHidden = true
        view.feed(text: "\(esc)[?1000l")
        view.eventQueue.drain()
        #expect(NSCursor.current === NSCursor.arrow)
    }

    @Test func theViewFollowsShiftOnlyWhileReportingInAWindow() {
        let view = makeView()
        view.feed(text: "\(esc)[?1000h")
        view.eventQueue.drain()
        #expect(!view.followsPointerFlags)

        let window = showInWindow(view)
        defer { window.orderOut(nil) }
        #expect(view.followsPointerFlags)

        view.feed(text: "\(esc)[?1000l")
        view.eventQueue.drain()
        #expect(!view.followsPointerFlags)

        view.feed(text: "\(esc)[?1000h")
        view.eventQueue.drain()
        view.allowMouseReporting = false
        #expect(!view.followsPointerFlags)

        view.allowMouseReporting = true
        #expect(view.followsPointerFlags)
        view.removeFromSuperview()
        #expect(!view.followsPointerFlags)
    }

    @Test func closingTheViewStopsFollowingShift() {
        let view = makeView()
        let window = showInWindow(view)
        defer { window.orderOut(nil) }
        view.feed(text: "\(esc)[?1000h")
        view.eventQueue.drain()
        #expect(view.followsPointerFlags)

        #expect(view.updateUiClosed())
        #expect(!view.followsPointerFlags)
    }

    @Test func shiftEscapeUpdatesThePointerAtOnce() {
        let view = makeView()
        let window = showInWindow(view)
        defer { window.orderOut(nil) }
        view.feed(text: "\(esc)[?1002h")
        view.eventQueue.drain()
        view.refreshPointer(modifiers: .shift)
        #expect(NSCursor.current === NSCursor.iBeam)

        view.feed(text: "\(esc)[>1s")
        view.eventQueue.drain()
        #expect(NSCursor.current === NSCursor.arrow)
    }

    @Test func aWindowOrderedOutLeavesThePointerAlone() {
        let view = makeView()
        let window = showInWindow(view)
        window.orderOut(nil)
        NSCursor.iBeam.set()

        view.feed(text: "\(esc)[?1000h")
        view.eventQueue.drain()
        #expect(NSCursor.current === NSCursor.iBeam)
    }

    private final class HandPointerView: TerminalView {
        override func pointerCursor(modifiers: NSEvent.ModifierFlags) -> NSCursor {
            .pointingHand
        }
    }

    @Test func aSubclassChoosesThePointer() {
        let view = HandPointerView(frame: CGRect(x: 0, y: 0, width: 400, height: 200))
        let window = showInWindow(view)
        defer { window.orderOut(nil) }
        NSCursor.iBeam.set()

        view.allowMouseReporting = false
        #expect(NSCursor.current === NSCursor.pointingHand)
    }

    @Test func aCoveredViewLeavesThePointerAlone() {
        let view = makeView()
        let window = showInWindow(view)
        defer { window.orderOut(nil) }
        window.contentView?.addSubview(NSView(frame: view.frame))
        NSCursor.iBeam.set()

        view.feed(text: "\(esc)[?1000h")
        view.eventQueue.drain()
        #expect(NSCursor.current === NSCursor.iBeam)
    }

    @Test func theFindBarLeavesThePointerAlone() throws {
        let view = makeView()
        let window = showInWindow(view)
        defer { window.orderOut(nil) }
        let showFind = NSMenuItem()
        showFind.tag = Int(NSFindPanelAction.showFindPanel.rawValue)
        view.performFindPanelAction(showFind)
        window.contentView?.layoutSubtreeIfNeeded()
        let bar = try #require(view.subviews.first { $0 is TerminalFindBarView })
        let field = try #require(searchField(in: bar))
        let center = field.convert(CGPoint(x: field.bounds.midX, y: field.bounds.midY), to: nil)
        view.pointerLocationInTopmostWindow = { _ in center }
        NSCursor.iBeam.set()

        view.feed(text: "\(esc)[?1000h")
        view.eventQueue.drain()
        view.refreshPointer(modifiers: [])
        #expect(NSCursor.current === NSCursor.iBeam)

        let text = CGPoint(x: 10, y: 10)
        try #require(!bar.frame.contains(text))
        view.pointerLocationInTopmostWindow = { _ in view.convert(text, to: nil) }
        view.refreshPointer(modifiers: [])
        #expect(NSCursor.current === NSCursor.arrow)
    }

    @Test func movingOntoTheFindBarRemovesTheHoverUnderline() throws {
        let view = makeView()
        let window = showInWindow(view)
        defer { window.orderOut(nil) }
        view.linkHighlightMode = .hover
        view.feed(text: "https://example.com/path")
        let cell = try #require(view.cellDimension)
        let link = view.convert(CGPoint(x: cell.width * 2, y: view.bounds.maxY - cell.height / 2), to: nil)
        view.mouseMoved(with: try mouseMove(to: link, in: window))
        #expect(view.linkHighlightRange != nil)

        let showFind = NSMenuItem()
        showFind.tag = Int(NSFindPanelAction.showFindPanel.rawValue)
        view.performFindPanelAction(showFind)
        window.contentView?.layoutSubtreeIfNeeded()
        let bar = try #require(view.subviews.first { $0 is TerminalFindBarView })
        let field = try #require(searchField(in: bar))
        let center = field.convert(CGPoint(x: field.bounds.midX, y: field.bounds.midY), to: nil)
        view.mouseMoved(with: try mouseMove(to: center, in: window))
        #expect(view.linkHighlightRange == nil)
    }

    private func mouseMove(to location: CGPoint, in window: NSWindow) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(
            with: .mouseMoved, location: location, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil,
            eventNumber: 1, clickCount: 0, pressure: 0))
    }

    @Test func shiftOverComposedTextShowsTheIBeam() throws {
        let view = makeView()
        let window = showInWindow(view)
        defer { window.orderOut(nil) }
        view.feed(text: "\(esc)[?1002h")
        view.eventQueue.drain()
        view.setMarkedText("\u{304B}", selectedRange: NSRange(location: 1, length: 0),
                           replacementRange: NSRange(location: NSNotFound, length: 0))
        let overlay = try #require(view.subviews.first { $0 is DictationOverlayTextView })
        let center = overlay.convert(CGPoint(x: overlay.bounds.midX, y: overlay.bounds.midY), to: nil)
        view.pointerLocationInTopmostWindow = { _ in center }
        NSCursor.arrow.set()

        view.refreshPointer(modifiers: .shift)
        #expect(NSCursor.current === NSCursor.iBeam)
    }

    @Test(.enabled(if: MetalTerminalRenderer.shaderLibraryIsAvailable && MTLCreateSystemDefaultDevice() != nil))
    func theMetalSurfaceCountsAsTheText() throws {
        let view = makeView()
        try view.setUseMetal(true)
        let window = showInWindow(view)
        defer { window.orderOut(nil) }
        NSCursor.iBeam.set()

        view.feed(text: "\(esc)[?1000h")
        view.eventQueue.drain()
        #expect(NSCursor.current === NSCursor.arrow)
    }

    private func searchField(in view: NSView) -> NSSearchField? {
        if let field = view as? NSSearchField {
            return field
        }
        return view.subviews.lazy.compactMap { searchField(in: $0) }.first
    }

    @Test func aViewInAnotherWindowLeavesThePointerAlone() {
        let view = makeView()
        let window = showInWindow(view)
        defer { window.orderOut(nil) }
        view.pointerLocationInTopmostWindow = { _ in nil }
        NSCursor.iBeam.set()

        view.feed(text: "\(esc)[?1000h")
        view.eventQueue.drain()
        #expect(NSCursor.current === NSCursor.iBeam)
    }
}
#endif
