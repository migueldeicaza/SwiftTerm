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
@Suite(.serialized)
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

    @Test func all35ShapesMapToStableCachedCursors() {
        let view = makeView()
        #expect(MousePointerShape.allCases.count == 35)
        for shape in MousePointerShape.allCases {
            view.feed(text: "\(esc)]22;\(shape.rawValue)\(esc)\\")
            #expect(view.currentMousePointerShape == shape)
            let first = view.pointerCursor(modifiers: [])
            let second = view.pointerCursor(modifiers: [])
            #expect(first === second)
            #expect(first.image.size.width > 0 && first.image.size.height > 0)
        }
        // Verify key standard system cursor mappings.
        view.feed(text: "\(esc)]22;default\(esc)\\")
        #expect(view.pointerCursor(modifiers: []) === NSCursor.arrow)
        view.feed(text: "\(esc)]22;context-menu\(esc)\\")
        #expect(view.pointerCursor(modifiers: []) === NSCursor.contextualMenu)
        view.feed(text: "\(esc)]22;alias\(esc)\\")
        #expect(view.pointerCursor(modifiers: []) === NSCursor.dragLink)
        view.feed(text: "\(esc)]22;copy\(esc)\\")
        #expect(view.pointerCursor(modifiers: []) === NSCursor.dragCopy)
        view.feed(text: "\(esc)]22;grab\(esc)\\")
        #expect(view.pointerCursor(modifiers: []) === NSCursor.openHand)
        view.feed(text: "\(esc)]22;grabbing\(esc)\\")
        #expect(view.pointerCursor(modifiers: []) === NSCursor.closedHand)
        view.feed(text: "\(esc)]22;vertical-text\(esc)\\")
        #expect(view.pointerCursor(modifiers: []) === NSCursor.iBeamCursorForVerticalLayout)
        view.feed(text: "\(esc)]22;not-allowed\(esc)\\")
        #expect(view.pointerCursor(modifiers: []) === NSCursor.operationNotAllowed)
        view.feed(text: "\(esc)]22;no-drop\(esc)\\")
        #expect(view.pointerCursor(modifiers: []) === NSCursor.operationNotAllowed)
    }

    @Test func osc22SelectsShapesAndRestoresThemWithoutMouseTracking() throws {
        let view = makeView()
        view.feed(text: "\(esc)]22;pointer\(esc)\\")
        #expect(view.currentMousePointerShape == .pointer)
        #expect(view.pointerCursor(modifiers: []) === NSCursor.pointingHand)
        view.feed(text: "\(esc)]22;>none\(esc)\\")
        let hidden = view.pointerCursor(modifiers: [])
        #expect(view.currentMousePointerShape == .hidden)
        #expect(hidden !== NSCursor.arrow && hidden !== NSCursor.iBeam)
        #expect(view.pointerCursor(modifiers: []) === hidden)
        let image = try #require(hidden.image.tiffRepresentation)
        let bitmap = try #require(NSBitmapImageRep(data: image))
        #expect(bitmap.pixelsWide > 0 && bitmap.pixelsHigh > 0)
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                #expect(bitmap.colorAt(x: x, y: y)?.alphaComponent == 0)
            }
        }
        view.feed(text: "\(esc)]22;<\(esc)\\")
        #expect(view.pointerCursor(modifiers: []) === NSCursor.pointingHand)
        view.feed(text: "\(esc)]22;\(esc)\\")
        #expect(view.currentMousePointerShape == nil)
        #expect(view.pointerCursor(modifiers: []) === NSCursor.iBeam)
    }

    @Test func osc22RespectsLocalSelectionAndScreenSwitches() {
        let view = makeView()
        view.feed(text: "\(esc)[?1003h\(esc)]22;none\(esc)\\")
        let hidden = view.pointerCursor(modifiers: [])
        #expect(view.pointerCursor(modifiers: .shift) === NSCursor.iBeam)
        view.feed(text: "\(esc)[>1s")
        #expect(view.pointerCursor(modifiers: .shift) === hidden)
        view.feed(text: "\(esc)[?1049h")
        #expect(view.currentMousePointerShape == nil)
        #expect(view.pointerCursor(modifiers: []) === NSCursor.arrow)
        view.feed(text: "\(esc)]22;pointer\(esc)\\")
        #expect(view.currentMousePointerShape == .pointer)
        view.feed(text: "\(esc)[?1049l")
        #expect(view.currentMousePointerShape == .hidden)
        view.feed(text: "\(esc)[?1049h")
        #expect(view.currentMousePointerShape == nil)
        view.feed(text: "\(esc)[?1049l")
        view.resetToInitialState()
        #expect(view.currentMousePointerShape == nil)
    }

    @Test func resetMousePointerShapesAndProcessTerminationClearTheShape() {
        let view = LocalProcessTerminalView(frame: CGRect(x: 0, y: 0, width: 400, height: 200))
        view.heldModifierFlags = { [] }
        view.feed(text: "\(esc)]22;none\(esc)\\")
        #expect(view.currentMousePointerShape == .hidden)

        view.resetMousePointerShapes()
        #expect(view.currentMousePointerShape == nil)

        view.feed(text: "\(esc)]22;none\(esc)\\")
        #expect(view.currentMousePointerShape == .hidden)
        view.processTerminated(view.process, exitCode: 1)
        #expect(view.currentMousePointerShape == nil)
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

    @Test func osc22UpdatesAStationaryPointerAndFullResetRestoresIt() {
        let view = makeView()
        let window = showInWindow(view)
        defer {
            window.orderOut(nil)
            NSCursor.arrow.set()
        }
        NSCursor.iBeam.set()
        view.feed(text: "\(esc)]22;none\(esc)\\")
        view.eventQueue.drain()
        #expect(NSCursor.current === view.pointerCursor(modifiers: []))
        #expect(view.currentMousePointerShape == .hidden)
        view.resetToInitialState()
        view.eventQueue.drain()
        #expect(NSCursor.current === NSCursor.iBeam)
    }

    @Test func osc22DoesNotHideThePointerOutsideItsView() {
        let view = makeView()
        let window = showInWindow(view)
        defer { window.orderOut(nil) }
        view.pointerLocationInTopmostWindow = { _ in nil }
        NSCursor.arrow.set()
        view.feed(text: "\(esc)]22;none\(esc)\\")
        view.eventQueue.drain()
        #expect(view.currentMousePointerShape == .hidden)
        #expect(NSCursor.current === NSCursor.arrow)
    }

    @Test func shiftAndOptionPreviewLocalSelectionOverOsc22WithoutTracking() {
        let view = makeView()
        let window = showInWindow(view)
        defer {
            window.orderOut(nil)
            NSCursor.arrow.set()
        }
        // Even before OSC 22, Option previews crosshair for block selection.
        #expect(view.followsPointerFlags)
        #expect(view.pointerCursor(modifiers: .option) === NSCursor.crosshair)
        view.refreshPointer(modifiers: .option)
        #expect(NSCursor.current === NSCursor.crosshair)
        view.refreshPointer(modifiers: [])
        #expect(NSCursor.current === NSCursor.iBeam)

        view.feed(text: "\(esc)]22;none\(esc)\\")
        view.eventQueue.drain()
        let hidden = view.pointerCursor(modifiers: [])
        #expect(view.followsPointerFlags)
        #expect(view.pointerCursor(modifiers: .shift) === NSCursor.iBeam)
        #expect(view.pointerCursor(modifiers: .option) === NSCursor.crosshair)

        view.refreshPointer(modifiers: .shift)
        #expect(NSCursor.current === NSCursor.iBeam)
        view.refreshPointer(modifiers: .option)
        #expect(NSCursor.current === NSCursor.crosshair)
        view.refreshPointer(modifiers: [])
        #expect(NSCursor.current === hidden)

        view.feed(text: "\(esc)]22;\(esc)\\")
        view.eventQueue.drain()
        #expect(view.followsPointerFlags)
    }

    @Test func shiftOptionPreviewsCrosshairWhileTrackingUnlessShiftCaptured() {
        let view = makeView()
        view.feed(text: "\(esc)[?1003h\(esc)]22;none\(esc)\\")
        let hidden = view.pointerCursor(modifiers: [])
        #expect(view.pointerCursor(modifiers: .option) === hidden)
        #expect(view.pointerCursor(modifiers: .shift) === NSCursor.iBeam)
        #expect(view.pointerCursor(modifiers: [.shift, .option]) === NSCursor.crosshair)

        view.feed(text: "\(esc)[>1s")
        #expect(view.pointerCursor(modifiers: .shift) === hidden)
        #expect(view.pointerCursor(modifiers: [.shift, .option]) === hidden)
    }

    @Test func plainClickDoesNotFlashIBeamButSelectionDragDoes() throws {
        let view = makeView()
        let window = showInWindow(view)
        defer {
            window.orderOut(nil)
            NSCursor.arrow.set()
        }
        view.feed(text: "hello world\r\nsecond line\(esc)]22;none\(esc)\\")
        view.eventQueue.drain()
        let hidden = view.pointerCursor(modifiers: [])
        #expect(NSCursor.current === hidden)

        let start = CGPoint(x: 20, y: view.frame.height - 20)
        let moved = CGPoint(x: 120, y: view.frame.height - 20)
        let down = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: start, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1,
            clickCount: 1, pressure: 1))
        let drag = try #require(NSEvent.mouseEvent(
            with: .leftMouseDragged, location: moved, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 2,
            clickCount: 1, pressure: 1))
        let up = try #require(NSEvent.mouseEvent(
            with: .leftMouseUp, location: moved, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 3,
            clickCount: 1, pressure: 0))

        // Plain mouseDown without crossing drag threshold keeps hidden cursor.
        view.mouseDown(with: down)
        #expect(view.pointerCursor(modifiers: []) === hidden)
        #expect(NSCursor.current === hidden)

        // Crossing drag threshold reveals I-beam.
        view.mouseDragged(with: drag)
        #expect(view.pointerCursor(modifiers: []) === NSCursor.iBeam)
        #expect(NSCursor.current === NSCursor.iBeam)

        // mouseUp returns to hidden cursor.
        view.mouseUp(with: up)
        #expect(view.pointerCursor(modifiers: []) === hidden)
        #expect(NSCursor.current === hidden)
    }

    @Test func optionDragDuringTrackingPromotesToLocalCrosshairAndRestoresOsc22() throws {
        let view = makeView()
        let window = showInWindow(view)
        defer {
            window.orderOut(nil)
            NSCursor.arrow.set()
        }
        view.feed(text: "0123456789\r\nabcdefghij\(esc)[?1003h\(esc)[?1006h\(esc)]22;none\(esc)\\")
        view.eventQueue.drain()
        let hidden = view.pointerCursor(modifiers: [])
        #expect(NSCursor.current === hidden)

        let start = CGPoint(x: 20, y: view.frame.height - 20)
        let moved = CGPoint(x: 120, y: view.frame.height - 40)
        let down = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: start, modifierFlags: .option, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1,
            clickCount: 1, pressure: 1))
        let drag = try #require(NSEvent.mouseEvent(
            with: .leftMouseDragged, location: moved, modifierFlags: .option, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 2,
            clickCount: 1, pressure: 1))
        let up = try #require(NSEvent.mouseEvent(
            with: .leftMouseUp, location: moved, modifierFlags: .option, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 3,
            clickCount: 1, pressure: 0))

        view.mouseDown(with: down)
        #expect(view.pointerCursor(modifiers: []) === hidden)

        view.mouseDragged(with: drag)
        #expect(view.pointerCursor(modifiers: []) === NSCursor.crosshair)
        #expect(NSCursor.current === NSCursor.crosshair)

        view.mouseUp(with: up)
        #expect(view.pointerCursor(modifiers: []) === hidden)
        #expect(NSCursor.current === hidden)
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

    @Test func theViewFollowsModifierFlagsWhileActiveInAWindow() {
        let view = makeView()
        view.feed(text: "\(esc)[?1000h")
        view.eventQueue.drain()
        #expect(!view.followsPointerFlags)

        let window = showInWindow(view)
        defer { window.orderOut(nil) }
        #expect(view.followsPointerFlags)

        view.feed(text: "\(esc)[?1000l")
        view.eventQueue.drain()
        #expect(view.followsPointerFlags)

        view.allowMouseReporting = false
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

    /// A host's own control over the terminal, a sibling of the view, keeps the
    /// pointer it set when AppKit sends the terminal a cursor update there.
    @Test func aCursorUpdateUnderACoveringViewLeavesThePointerAlone() throws {
        let view = makeView()
        let window = showInWindow(view)
        defer {
            window.orderOut(nil)
            NSCursor.arrow.set()
        }
        window.contentView?.addSubview(NSView(frame: CGRect(x: 0, y: 0, width: 100, height: 50)))

        NSCursor.arrow.set()
        try cursorUpdate(of: view, at: CGPoint(x: 10, y: 10))
        #expect(NSCursor.current === NSCursor.arrow)

        try cursorUpdate(of: view, at: CGPoint(x: 200, y: 100))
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

    @Test func changingLinkHighlightModeRefreshesStationaryPointerOverLink() throws {
        let view = makeView()
        let window = showInWindow(view)
        defer {
            window.orderOut(nil)
            NSCursor.arrow.set()
        }
        view.feed(text: "\u{1b}]8;;https://example.com\u{7}link\u{1b}]8;;\u{7}")
        let cell = try #require(view.cellDimension)
        let linkPoint = view.convert(CGPoint(x: cell.width * 1.5, y: view.bounds.maxY - cell.height / 2), to: nil)
        view.pointerLocationInTopmostWindow = { _ in linkPoint }
        NSCursor.iBeam.set()

        view.linkHighlightMode = .hover
        #expect(NSCursor.current === NSCursor.pointingHand)

        view.linkHighlightMode = .alwaysWithModifier
        #expect(NSCursor.current === NSCursor.iBeam)

        view.linkHighlightMode = .always
        #expect(NSCursor.current === NSCursor.pointingHand)

        view.linkHighlightMode = .hoverWithModifier
        #expect(NSCursor.current === NSCursor.iBeam)
    }

    @Test func togglingEnableOsc8HyperlinksRefreshesStationaryPointerOverLink() throws {
        let view = makeView()
        let window = showInWindow(view)
        defer {
            window.orderOut(nil)
            NSCursor.arrow.set()
        }
        view.feed(text: "\u{1b}]8;;https://example.com\u{7}link\u{1b}]8;;\u{7}")
        let cell = try #require(view.cellDimension)
        let linkPoint = view.convert(CGPoint(x: cell.width * 1.5, y: view.bounds.maxY - cell.height / 2), to: nil)
        view.pointerLocationInTopmostWindow = { _ in linkPoint }
        view.heldModifierFlags = { .command }
        NSCursor.iBeam.set()

        view.refreshPointer()
        #expect(NSCursor.current === NSCursor.pointingHand)
        let initialHighlight = view.linkHighlightRange
        #expect(initialHighlight != nil)

        // Assigning the unchanged value must not clear hover state.
        view.enableOsc8Hyperlinks = true
        #expect(view.linkHighlightRange == initialHighlight)

        view.enableOsc8Hyperlinks = false
        #expect(NSCursor.current === NSCursor.iBeam)

        view.enableOsc8Hyperlinks = true
        #expect(NSCursor.current === NSCursor.pointingHand)
    }

    @Test func directoryChangeAndShellResolutionRefreshStationaryPointer() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let dirWithFile = root.appendingPathComponent("with-file", isDirectory: true)
        let srcDir = dirWithFile.appendingPathComponent("src", isDirectory: true)
        let emptyDir = root.appendingPathComponent("empty", isDirectory: true)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: emptyDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("ok".utf8).write(to: srcDir.appendingPathComponent("main.txt"))

        func flushMainQueue() async {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
        }

        let view = makeView()
        let window = showInWindow(view)
        defer {
            window.orderOut(nil)
            NSCursor.arrow.set()
        }
        view.feed(text: "src/main.txt:12")
        let cell = try #require(view.cellDimension)
        let linkPoint = view.convert(CGPoint(x: cell.width * 2, y: view.bounds.maxY - cell.height / 2), to: nil)
        view.pointerLocationInTopmostWindow = { _ in linkPoint }
        view.heldModifierFlags = { .command }
        NSCursor.arrow.set()

        // OSC 7 points to the directory with src/main.txt, but shell resolution is off.
        view.feed(text: "\(esc)]7;file://\(dirWithFile.path)\u{07}")
        await flushMainQueue()
        #expect(NSCursor.current === NSCursor.iBeam)

        // Turning resolvesLinksAgainstShellDirectory on updates the stationary pointer immediately.
        view.resolvesLinksAgainstShellDirectory = true
        #expect(NSCursor.current === NSCursor.pointingHand)

        // Moving the shell to an empty directory updates the stationary pointer back to I-beam.
        view.feed(text: "\(esc)]7;file://\(emptyDir.path)\u{07}")
        await flushMainQueue()
        #expect(NSCursor.current === NSCursor.iBeam)

        // Moving back restores the pointing hand.
        view.feed(text: "\(esc)]7;file://\(dirWithFile.path)\u{07}")
        await flushMainQueue()
        #expect(NSCursor.current === NSCursor.pointingHand)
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

    @Test func cursorRectsExcludeVisibleFindBarAndLegacyScroller() throws {
        let view = makeView()
        let window = showInWindow(view)
        defer {
            window.orderOut(nil)
            NSCursor.arrow.set()
        }
        view.scrollerStyle = .legacy
        view.feed(text: "\(esc)]22;none\(esc)\\")
        view.eventQueue.drain()

        let showFind = NSMenuItem()
        showFind.tag = Int(NSFindPanelAction.showFindPanel.rawValue)
        view.performFindPanelAction(showFind)
        window.contentView?.layoutSubtreeIfNeeded()

        let bar = try #require(view.subviews.first { $0 is TerminalFindBarView })
        let scroller = try #require(view.subviews.first { $0 is NSScroller })
        #expect(!bar.isHidden && !bar.frame.isEmpty)
        #expect(!scroller.isHidden && !scroller.frame.isEmpty)

        let rects = view.pointerCursorRects()
        #expect(!rects.isEmpty)
        for rect in rects {
            #expect(rect.intersection(bar.frame).isEmpty)
            #expect(rect.intersection(scroller.frame).isEmpty)
        }
        // A point over the terminal text area is covered by one of the cursor rects.
        let textPoint = CGPoint(x: 10, y: 10)
        #expect(rects.contains { $0.contains(textPoint) })
    }

    @Test func cursorRectsCoverCoreGraphicsCaretView() throws {
        let view = makeView()
        try view.setUseMetal(false)
        let window = showInWindow(view)
        defer {
            window.orderOut(nil)
            NSCursor.arrow.set()
        }
        view.feed(text: "hello\(esc)]22;none\(esc)\\")
        view.eventQueue.drain()
        window.contentView?.layoutSubtreeIfNeeded()

        let caret = try #require(view.caretView)
        #expect(caret.superview === view)
        #expect(!caret.isHidden && !caret.frame.isEmpty)

        let caretCenter = CGPoint(x: caret.frame.midX, y: caret.frame.midY)
        let rects = view.pointerCursorRects()
        #expect(rects.contains { $0.contains(caretCenter) })
    }

    @Test func resignKeyClearsStuckSelectionDragAndRestoresOsc22Cursor() throws {
        let view = makeView()
        let window = showInWindow(view)
        defer {
            window.orderOut(nil)
            NSCursor.arrow.set()
        }
        view.feed(text: "hello world\(esc)]22;none\(esc)\\")
        view.eventQueue.drain()
        let hidden = view.pointerCursor(modifiers: [])

        let start = CGPoint(x: 20, y: view.frame.height - 20)
        let moved = CGPoint(x: 120, y: view.frame.height - 20)
        let down = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: start, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1,
            clickCount: 1, pressure: 1))
        let drag = try #require(NSEvent.mouseEvent(
            with: .leftMouseDragged, location: moved, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 2,
            clickCount: 1, pressure: 1))

        view.mouseDown(with: down)
        view.mouseDragged(with: drag)
        #expect(view.pointerCursor(modifiers: []) === NSCursor.iBeam)

        // Simulate lost mouseUp when the window resigns key status.
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        #expect(view.pointerCursor(modifiers: []) === hidden)
        #expect(NSCursor.current === hidden)
    }

    @Test func theFindBarButtonsShowTheArrow() throws {
        let view = makeView()
        let window = showInWindow(view)
        defer {
            window.orderOut(nil)
            NSCursor.arrow.set()
        }
        let showFind = NSMenuItem()
        showFind.tag = Int(NSFindPanelAction.showFindPanel.rawValue)
        view.performFindPanelAction(showFind)
        window.contentView?.layoutSubtreeIfNeeded()
        let bar = try #require(view.subviews.first { $0 is TerminalFindBarView })
        window.resetCursorRects()
        let buttons = buttons(in: bar)
        try #require(!buttons.isEmpty)

        for button in buttons {
            NSCursor.iBeam.set()
            try cursorUpdate(of: button, at: CGPoint(x: button.bounds.midX, y: button.bounds.midY))
            #expect(NSCursor.current === NSCursor.arrow, "\(button.toolTip ?? "")")
        }

        // The search field keeps the I-beam over its text.
        let field = try #require(searchField(in: bar))
        NSCursor.arrow.set()
        try cursorUpdate(of: field, at: CGPoint(x: field.bounds.midX, y: field.bounds.midY))
        #expect(NSCursor.current === NSCursor.iBeam)

        let text = CGPoint(x: 10, y: 10)
        try #require(!bar.frame.contains(text))
        NSCursor.arrow.set()
        try cursorUpdate(of: view, at: text)
        #expect(NSCursor.current === NSCursor.iBeam)
    }

    /// Sends `view` the cursor update AppKit sends when the pointer enters a
    /// cursor rect at `point`, in the view's coordinates.
    private func cursorUpdate(of view: NSView, at point: CGPoint) throws {
        let window = try #require(view.window)
        let event = try #require(NSEvent.mouseEvent(
            with: .mouseMoved, location: view.convert(point, to: nil), modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil,
            eventNumber: 1, clickCount: 0, pressure: 0))
        view.cursorUpdate(with: event)
    }

    private func buttons(in view: NSView) -> [NSButton] {
        view.subviews.flatMap { subview -> [NSButton] in
            if subview is NSSearchField {
                return []
            }
            if let button = subview as? NSButton {
                return [button]
            }
            return buttons(in: subview)
        }
    }
}
#endif
