import Testing
@testable import SwiftTerm

#if os(macOS)
import AppKit

private final class MouseMotionCapturingDelegate: TerminalViewDelegate {
    var sentData: [[UInt8]] = []
    var openedLinks: [String] = []

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func send(source: TerminalView, data: ArraySlice<UInt8>) { sentData.append(Array(data)) }
    func scrolled(source: TerminalView, position: Double) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    func requestOpenLink(source: TerminalView, link: String, params: [String : String]) {
        openedLinks.append(link)
    }
}

private final class ResponseDroppingTerminalView: TerminalView {
    private let responses = Locked([[UInt8]]())

    nonisolated var droppedResponses: [[UInt8]] {
        responses.withLock { $0 }
    }

    nonisolated override func send(source: Terminal, data: ArraySlice<UInt8>) {
        responses.withLock { $0.append(Array(data)) }
    }
}

private final class MouseModeChangingDragView: TerminalView {
    var receivedPrimaryDrag = false

    override func mouseDragged(with event: NSEvent) {
        receivedPrimaryDrag = true
        // This makes the old right-button dispatch lose mouse tracking before
        // the primary handler takes the terminal lock again.
        feed(text: "\u{1b}[?1002l\u{1b}[?1003l")
        super.mouseDragged(with: event)
    }
}

private final class OtherMouseFallbackView: NSView {
    var downEvents = 0
    var draggedEvents = 0
    var upEvents = 0

    override func otherMouseDown(with event: NSEvent) {
        downEvents += 1
    }

    override func otherMouseDragged(with event: NSEvent) {
        draggedEvents += 1
    }

    override func otherMouseUp(with event: NSEvent) {
        upEvents += 1
    }
}
#elseif os(iOS) || os(visionOS)
import UIKit
#endif

struct MouseTrackingTests {
    private let esc = "\u{1b}"

#if os(macOS)
    @Test @MainActor func copiedMouseModeTracksProtocolChanges() {
        let view = TerminalView(frame: .zero)
        #expect(view.currentMouseMode == .off)
        view.feed(text: "\(esc)[?1000h")
        #expect(view.currentMouseMode == .vt200)
        view.feed(text: "\(esc)[?1002h")
        #expect(view.currentMouseMode == .buttonEventTracking)
        view.feed(text: "\(esc)[?1003h")
        #expect(view.currentMouseMode == .anyEvent)
        view.resetToInitialState()
        #expect(view.currentMouseMode == .off)
    }

    @Test @MainActor func appKitMouseButtonsUseTerminalButtonOrder() throws {
        let view = TerminalView(frame: .zero)
        for (appKitButton, terminalButton) in [(0, 0), (1, 2), (2, 1)] {
            let event = try #require(NSEvent.mouseEvent(
                with: .leftMouseDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: 0, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1
            ))
            let cgEvent = try #require(event.cgEvent)
            cgEvent.setIntegerValueField(.mouseEventButtonNumber, value: Int64(appKitButton))
            let buttonEvent = try #require(NSEvent(cgEvent: cgEvent))
            #expect(view.encodeMouseEvent(with: buttonEvent) == terminalButton)
            #expect(view.encodeMouseEvent(with: buttonEvent, overwriteRelease: true)
                == (3 | (terminalButton << 8)))
        }
    }

    @MainActor private func waitForTerminalViewCallbacks() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    @MainActor private func waitForSentData(from delegate: MouseMotionCapturingDelegate) async {
        let deadline = ContinuousClock.now + .seconds(5)
        while delegate.sentData.isEmpty, ContinuousClock.now < deadline {
            await Task.yield()
        }
    }

    @MainActor private func makeMouseReportingView()
        -> (
            view: TerminalView,
            window: NSWindow,
            delegate: MouseMotionCapturingDelegate,
            fallback: OtherMouseFallbackView
        )
    {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        let fallback = OtherMouseFallbackView(frame: view.frame)
        fallback.addSubview(view)
        let window = NSWindow(
            contentRect: view.frame, styleMask: .borderless,
            backing: .buffered, defer: false
        )
        window.contentView = fallback
        let delegate = MouseMotionCapturingDelegate()
        view.terminalDelegate = delegate
        return (view, window, delegate, fallback)
    }

    @MainActor private func appKitMouseEvent(
        _ type: NSEvent.EventType,
        buttonNumber: Int,
        at point: CGPoint,
        in window: NSWindow,
        modifiers: NSEvent.ModifierFlags = []
    ) throws -> NSEvent {
        let event = try #require(NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: modifiers, timestamp: 0,
            windowNumber: window.windowNumber, context: nil,
            eventNumber: 1, clickCount: 1, pressure: 1
        ))
        let cgEvent = try #require(event.cgEvent)
        cgEvent.setIntegerValueField(.mouseEventButtonNumber, value: Int64(buttonNumber))
        return try #require(NSEvent(cgEvent: cgEvent))
    }

    @Test @MainActor func middleButtonReportsDownDragAndUpInSGRMode() async throws {
        let (view, window, delegate, fallback) = makeMouseReportingView()
        view.feed(text: "\(esc)[?1002h\(esc)[?1006h")
        await waitForTerminalViewCallbacks()

        let downPoint = CGPoint(x: 1.5 * view.cellDimension.width,
                                y: view.bounds.maxY - 1.5 * view.cellDimension.height)
        let dragPoint = CGPoint(x: 4.5 * view.cellDimension.width,
                                y: view.bounds.maxY - 0.5 * view.cellDimension.height)
        let downHit = view.calculateMouseHit(at: downPoint).grid
        let dragHit = view.calculateMouseHit(at: dragPoint).grid

        view.otherMouseDown(with: try appKitMouseEvent(.otherMouseDown, buttonNumber: 2,
                                                       at: downPoint, in: window))
        view.otherMouseDragged(with: try appKitMouseEvent(.otherMouseDragged, buttonNumber: 2,
                                                          at: dragPoint, in: window))
        view.otherMouseUp(with: try appKitMouseEvent(.otherMouseUp, buttonNumber: 2,
                                                     at: dragPoint, in: window))
        await waitForSentData(from: delegate)
        await waitForTerminalViewCallbacks()

        let expected = "\(esc)[<1;\(downHit.col + 1);\(downHit.row + 1)M"
            + "\(esc)[<33;\(dragHit.col + 1);\(dragHit.row + 1)M"
            + "\(esc)[<1;\(dragHit.col + 1);\(dragHit.row + 1)m"
        #expect(String(decoding: delegate.sentData.flatMap { $0 }, as: UTF8.self) == expected)
        #expect(fallback.downEvents == 0)
        #expect(fallback.draggedEvents == 0)
        #expect(fallback.upEvents == 0)
    }

    @Test @MainActor func disabledMouseReportingDoesNotReportMiddleButton() async throws {
        let (view, window, delegate, fallback) = makeMouseReportingView()
        view.allowMouseReporting = false
        view.feed(text: "\(esc)[?1002h\(esc)[?1006h")
        await waitForTerminalViewCallbacks()

        let point = CGPoint(x: 1.5 * view.cellDimension.width,
                            y: view.bounds.maxY - 1.5 * view.cellDimension.height)
        view.otherMouseDown(with: try appKitMouseEvent(.otherMouseDown, buttonNumber: 2,
                                                       at: point, in: window))
        view.otherMouseDragged(with: try appKitMouseEvent(.otherMouseDragged, buttonNumber: 2,
                                                          at: point, in: window))
        view.otherMouseUp(with: try appKitMouseEvent(.otherMouseUp, buttonNumber: 2,
                                                     at: point, in: window))
        await waitForTerminalViewCallbacks()

        #expect(delegate.sentData.isEmpty)
        #expect(fallback.downEvents == 1)
        #expect(fallback.draggedEvents == 1)
        #expect(fallback.upEvents == 1)
    }

    @Test @MainActor func shiftBypassDoesNotReportMiddleButton() async throws {
        let (view, window, delegate, fallback) = makeMouseReportingView()
        view.feed(text: "\(esc)[?1002h\(esc)[?1006h")
        await waitForTerminalViewCallbacks()

        let point = CGPoint(x: 1.5 * view.cellDimension.width,
                            y: view.bounds.maxY - 1.5 * view.cellDimension.height)
        view.otherMouseDown(with: try appKitMouseEvent(.otherMouseDown, buttonNumber: 2,
                                                       at: point, in: window, modifiers: .shift))
        view.otherMouseDragged(with: try appKitMouseEvent(.otherMouseDragged, buttonNumber: 2,
                                                          at: point, in: window, modifiers: .shift))
        view.otherMouseUp(with: try appKitMouseEvent(.otherMouseUp, buttonNumber: 2,
                                                     at: point, in: window, modifiers: .shift))
        await waitForTerminalViewCallbacks()

        #expect(delegate.sentData.isEmpty)
        #expect(fallback.downEvents == 1)
        #expect(fallback.draggedEvents == 1)
        #expect(fallback.upEvents == 1)
    }

    @Test @MainActor func vt200ModeDoesNotReportMiddleButtonDrag() async throws {
        let (view, window, delegate, fallback) = makeMouseReportingView()
        view.feed(text: "\(esc)[?1000h\(esc)[?1006h")
        await waitForTerminalViewCallbacks()

        let point = CGPoint(x: 1.5 * view.cellDimension.width,
                            y: view.bounds.maxY - 1.5 * view.cellDimension.height)
        view.otherMouseDragged(with: try appKitMouseEvent(.otherMouseDragged, buttonNumber: 2,
                                                          at: point, in: window))
        await waitForTerminalViewCallbacks()

        #expect(delegate.sentData.isEmpty)
        #expect(fallback.downEvents == 0)
        #expect(fallback.draggedEvents == 1)
        #expect(fallback.upEvents == 0)
    }

    @Test @MainActor func x10ModeReportsMiddleButtonPressOnly() async throws {
        let (view, window, delegate, fallback) = makeMouseReportingView()
        view.feed(text: "\(esc)[?9h\(esc)[?1006h")
        await waitForTerminalViewCallbacks()

        let point = CGPoint(x: 1.5 * view.cellDimension.width,
                            y: view.bounds.maxY - 1.5 * view.cellDimension.height)
        let hit = view.calculateMouseHit(at: point).grid
        view.otherMouseDown(with: try appKitMouseEvent(.otherMouseDown, buttonNumber: 2,
                                                       at: point, in: window))
        view.otherMouseUp(with: try appKitMouseEvent(.otherMouseUp, buttonNumber: 2,
                                                     at: point, in: window))
        await waitForSentData(from: delegate)
        await waitForTerminalViewCallbacks()

        let expected = "\(esc)[<1;\(hit.col + 1);\(hit.row + 1)M"
        #expect(String(decoding: delegate.sentData.flatMap { $0 }, as: UTF8.self) == expected)
        #expect(fallback.downEvents == 0)
        #expect(fallback.draggedEvents == 0)
        #expect(fallback.upEvents == 1)
    }

    @Test(arguments: [3, 4]) @MainActor
    func higherOtherMouseButtonsAreNotMouseReports(buttonNumber: Int) async throws {
        let (view, window, delegate, fallback) = makeMouseReportingView()
        view.feed(text: "\(esc)[?1002h\(esc)[?1006h")
        await waitForTerminalViewCallbacks()

        let point = CGPoint(x: 1.5 * view.cellDimension.width,
                            y: view.bounds.maxY - 1.5 * view.cellDimension.height)
        view.otherMouseDown(with: try appKitMouseEvent(.otherMouseDown, buttonNumber: buttonNumber,
                                                       at: point, in: window))
        view.otherMouseDragged(with: try appKitMouseEvent(.otherMouseDragged, buttonNumber: buttonNumber,
                                                          at: point, in: window))
        view.otherMouseUp(with: try appKitMouseEvent(.otherMouseUp, buttonNumber: buttonNumber,
                                                     at: point, in: window))
        await waitForTerminalViewCallbacks()

        #expect(delegate.sentData.isEmpty)
        #expect(fallback.downEvents == 1)
        #expect(fallback.draggedEvents == 1)
        #expect(fallback.upEvents == 1)
    }

    @Test(arguments: [1002, 1003]) @MainActor
    func rightButtonDragDoesNotUsePrimaryDragHandler(mode: Int) async throws {
        let view = MouseModeChangingDragView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        let window = NSWindow(
            contentRect: view.frame, styleMask: .borderless,
            backing: .buffered, defer: false
        )
        window.contentView = view
        let delegate = MouseMotionCapturingDelegate()
        view.terminalDelegate = delegate
        view.feed(text: String(repeating: "row\r\n", count: 100))

        func mouseEvent(_ type: NSEvent.EventType, at point: CGPoint) throws -> NSEvent {
            let event = try #require(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: 1
            ))
            if type == .leftMouseDown || type == .leftMouseUp { return event }
            let cgEvent = try #require(event.cgEvent)
            cgEvent.setIntegerValueField(.mouseEventButtonNumber, value: 1)
            return try #require(NSEvent(cgEvent: cgEvent))
        }

        let pressPoint = CGPoint(x: 1.5 * view.cellDimension.width,
                                 y: view.bounds.maxY - 1.5 * view.cellDimension.height)
        let leftRelease = try mouseEvent(.leftMouseUp, at: pressPoint)
        view.mouseDown(with: try mouseEvent(.leftMouseDown, at: pressPoint))
        defer { view.mouseUp(with: leftRelease) }
        view.feed(text: "\(esc)[?\(mode)h\(esc)[?1006h")

        let dragPoint = CGPoint(x: 5.5 * view.cellDimension.width,
                                y: view.bounds.maxY + 4 * view.cellDimension.height)
        let drag = try mouseEvent(.rightMouseDragged, at: dragPoint)
        view.rightMouseDragged(with: drag)
        await waitForTerminalViewCallbacks()

        let expected = "\(esc)[<34;6;1M"
        #expect(String(decoding: delegate.sentData.flatMap { $0 }, as: UTF8.self) == expected)
        #expect(!view.receivedPrimaryDrag)
        #expect(!view.didSelectionDrag)
        #expect(!view.selectionActive)

        view.feed(text: "\(esc)[?\(mode)l")
        view.rightMouseDragged(with: drag)
        view.rightMouseUp(with: try mouseEvent(.rightMouseUp, at: dragPoint))
        await waitForTerminalViewCallbacks()
        #expect(String(decoding: delegate.sentData.flatMap { $0 }, as: UTF8.self) == expected)
        #expect(!view.receivedPrimaryDrag)
        #expect(!view.didSelectionDrag)
        #expect(!view.selectionActive)
    }

    @Test @MainActor func tripleClickDragExtendsByCompleteRows() {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        let window = NSWindow(
            contentRect: view.frame,
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.contentView = view

        let seedPoint = CGPoint(
            x: 3.5 * view.cellDimension.width,
            y: view.frame.height - 1.5 * view.cellDimension.height
        )
        let dragPoint = CGPoint(
            x: 5.5 * view.cellDimension.width,
            y: view.frame.height - 3.5 * view.cellDimension.height
        )
        let seedRow = view.calculateMouseHit(at: seedPoint).grid.row
        let dragRow = view.calculateMouseHit(at: dragPoint).grid.row
        let down = NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: seedPoint,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 3,
            pressure: 1
        )!
        let drag = NSEvent.mouseEvent(
            with: .leftMouseDragged,
            location: dragPoint,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 2,
            clickCount: 3,
            pressure: 1
        )!

        view.mouseDown(with: down)
        #expect(view.withTerminal { _ in view.selection.selectionMode } == .row)

        view.mouseDragged(with: drag)

        let range = view.withTerminal { terminal in
            (view.selection.start, view.selection.end, terminal.cols)
        }
        #expect(range.0 == Position(col: 0, row: seedRow))
        #expect(range.1 == Position(col: range.2 - 1, row: dragRow))
    }

    @Test @MainActor func currentMouseModeFollowsTheProgram() async {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        #expect(view.currentMouseMode == .off)

        view.feed(text: "\(esc)[?1000h")
        await waitForTerminalViewCallbacks()
        #expect(view.currentMouseMode == .vt200)

        view.feed(text: "\(esc)[?1003h")
        await waitForTerminalViewCallbacks()
        #expect(view.currentMouseMode == .anyEvent)

        view.feed(text: "\(esc)[?1003l")
        await waitForTerminalViewCallbacks()
        #expect(view.currentMouseMode == .off)
    }

    @Test @MainActor func trackingAreaAvoidsMouseMovedOnTahoe() async {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        view.feed(text: "\(esc)[?1003h")
        await waitForTerminalViewCallbacks()

        guard let tracking = view.tracking else {
            Issue.record("All-motion mouse reporting should install a tracking area")
            return
        }

        if #available(macOS 26, *) {
            #expect(!tracking.options.contains(.mouseMoved))
        } else {
            #expect(tracking.options.contains(.mouseMoved))
        }
    }

    @Test @MainActor func commandReleaseDeregistersUnusedMouseTracking() {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        view.commandActive = true
        view.startTracking()
        #expect(view.tracking != nil)

        view.turnOffUrlPreview()
        #expect(view.tracking == nil)
    }

    @Test @MainActor func typedInputBypassesResponseOverride() {
        let view = ResponseDroppingTerminalView(
            frame: CGRect(x: 0, y: 0, width: 320, height: 160)
        )
        let delegate = MouseMotionCapturingDelegate()
        view.terminalDelegate = delegate
        view.feed(text: "\(esc)]133;A;cl=line\u{07}>\(esc)]133;B\u{07}hi")

        view.send(data: [0x0d][...])

        #expect(delegate.sentData == [[0x0d]])
        #expect(view.droppedResponses.isEmpty)
        #expect(view.withTerminal { $0.buffer.semanticInput } == .submitted)
    }

    /// Acceptance 7 / R6: `allowMouseReporting` governs mouse reports and
    /// must not gate arrow-key emission from a semantic prompt click.
    @Test @MainActor func disabledMouseReportingStillRoutesSemanticPromptClicks() async {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        let window = NSWindow(
            contentRect: view.frame,
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.contentView = view
        let delegate = MouseMotionCapturingDelegate()
        view.terminalDelegate = delegate
        view.allowMouseReporting = false
        view.feed(text: "\(esc)]133;A;cl=line\u{07}>\(esc)]133;B\u{07}hi")

        let point = CGPoint(
            x: 1.5 * view.cellDimension.width,
            y: view.frame.height - 0.5 * view.cellDimension.height
        )
        let down = NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: point,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 1
        )!
        let up = NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: point,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 2,
            clickCount: 1,
            pressure: 0
        )!

        view.mouseDown(with: down)
        view.mouseUp(with: up)
        await waitForTerminalViewCallbacks()

        #expect(!delegate.sentData.isEmpty)
    }

    @Test @MainActor func commandClickOnLinkStillReportsRelease() async throws {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.contentView = view
        let delegate = MouseMotionCapturingDelegate()
        view.terminalDelegate = delegate
        view.feed(text: "\(esc)[?1000h\(esc)[?1006h\(esc)]8;;https://example.com\u{07}link\(esc)]8;;\u{07}")

        let point = CGPoint(
            x: 1.5 * view.cellDimension.width,
            y: view.frame.height - 0.5 * view.cellDimension.height
        )
        func click(_ type: NSEvent.EventType, _ number: Int) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [.command],
                timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: number, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0
            ))
        }

        view.mouseDown(with: try click(.leftMouseDown, 1))
        view.mouseUp(with: try click(.leftMouseUp, 2))
        await waitForTerminalViewCallbacks()

        // The application got the press, so it must get the release too.
        let reports = delegate.sentData.map { String(decoding: $0, as: UTF8.self) }
        #expect(delegate.openedLinks == ["https://example.com"])
        #expect(reports.filter { $0.hasSuffix("M") }.count == 1)
        #expect(reports.filter { $0.hasSuffix("m") }.count == 1)
    }

    @Test @MainActor func mouseUpRoutesOnlyWithArmedPrompt() async {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.contentView = view
        let delegate = MouseMotionCapturingDelegate()
        view.terminalDelegate = delegate
        view.feed(text: "plain terminal output")

        func click(count: Int) -> (NSEvent, NSEvent) {
            let screenRow = view.withTerminal { $0.buffer.y }
            let point = CGPoint(x: 1.5 * view.cellDimension.width,
                                y: view.frame.height - (CGFloat(screenRow) + 0.5) * view.cellDimension.height)
            let down = NSEvent.mouseEvent(with: .leftMouseDown, location: point,
                                          modifierFlags: [], timestamp: 0,
                                          windowNumber: window.windowNumber, context: nil,
                                          eventNumber: 1, clickCount: count, pressure: 1)!
            let up = NSEvent.mouseEvent(with: .leftMouseUp, location: point,
                                        modifierFlags: [], timestamp: 0,
                                        windowNumber: window.windowNumber, context: nil,
                                        eventNumber: 2, clickCount: count, pressure: 0)!
            return (down, up)
        }

        let (d1, u1) = click(count: 1)
        view.mouseDown(with: d1)
        view.mouseUp(with: u1)
        await waitForTerminalViewCallbacks()
        #expect(delegate.sentData.isEmpty)

        // The same click routes after a prompt is armed.
        view.feed(text: "\(esc)]133;A;cl=line\u{07}>\(esc)]133;B\u{07}hi")
        let (d2, u2) = click(count: 1)
        view.mouseDown(with: d2)
        view.mouseUp(with: u2)
        await waitForTerminalViewCallbacks()
        #expect(!delegate.sentData.isEmpty)
    }

    @Test @MainActor func shiftSelectionDoesNotBecomeSemanticPromptClick() async {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        let window = NSWindow(
            contentRect: view.frame,
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.contentView = view
        let delegate = MouseMotionCapturingDelegate()
        view.terminalDelegate = delegate
        view.feed(text: "\(esc)]133;A;cl=line\u{07}>\(esc)]133;B\u{07}hi")

        let point = CGPoint(
            x: 2.5 * view.cellDimension.width,
            y: view.frame.height - 0.5 * view.cellDimension.height
        )
        let down = NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: point,
            modifierFlags: .shift,
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 1
        )!
        let up = NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: point,
            modifierFlags: .shift,
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 2,
            clickCount: 1,
            pressure: 0
        )!

        view.mouseDown(with: down)
        view.mouseUp(with: up)
        await waitForTerminalViewCallbacks()

        #expect(!view.withTerminal { _ in view.selection.active })
        #expect(delegate.sentData.isEmpty)
    }

    @Test @MainActor func requiredShiftModifierRoutesSemanticPromptClick() async {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        let window = NSWindow(
            contentRect: view.frame,
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.contentView = view
        let delegate = MouseMotionCapturingDelegate()
        view.terminalDelegate = delegate
        view.withTerminal { $0.semanticPromptClickBehavior = .requireModifier(.shift) }
        view.feed(text: "\(esc)]133;A;cl=line\u{07}>\(esc)]133;B\u{07}hi")

        let point = CGPoint(
            x: 1.5 * view.cellDimension.width,
            y: view.frame.height - 0.5 * view.cellDimension.height
        )
        let down = NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: point,
            modifierFlags: .shift,
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 1
        )!
        let up = NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: point,
            modifierFlags: .shift,
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 2,
            clickCount: 1,
            pressure: 0
        )!

        view.mouseDown(with: down)
        view.mouseUp(with: up)
        await waitForTerminalViewCallbacks()

        #expect(!delegate.sentData.isEmpty)
    }

    @Test @MainActor func clickThatClearsSelectionMovesPromptCursor() async {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.contentView = view
        let delegate = MouseMotionCapturingDelegate()
        view.terminalDelegate = delegate
        view.feed(text: "\(esc)]133;A;cl=line\u{07}>\(esc)]133;B\u{07}hi")
        view.withTerminal { _ in view.selection.select(row: 0) }

        let point = CGPoint(x: 1.5 * view.cellDimension.width,
                            y: view.frame.height - 0.5 * view.cellDimension.height)
        let down = NSEvent.mouseEvent(with: .leftMouseDown, location: point,
                                      modifierFlags: [], timestamp: 0,
                                      windowNumber: window.windowNumber, context: nil,
                                      eventNumber: 1, clickCount: 1, pressure: 1)!
        let up = NSEvent.mouseEvent(with: .leftMouseUp, location: point,
                                    modifierFlags: [], timestamp: 0,
                                    windowNumber: window.windowNumber, context: nil,
                                    eventNumber: 2, clickCount: 1, pressure: 0)!

        view.mouseDown(with: down)
        view.mouseUp(with: up)
        await waitForTerminalViewCallbacks()

        #expect(!view.withTerminal { _ in view.selection.active })
        #expect(!delegate.sentData.isEmpty)
    }

    @Test @MainActor func enabledPolicyDoesNotStealCommandOrControlClick() async {
        for modifier: NSEvent.ModifierFlags in [.command, .control] {
            let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
            let window = NSWindow(contentRect: view.frame, styleMask: .borderless,
                                  backing: .buffered, defer: false)
            window.contentView = view
            let delegate = MouseMotionCapturingDelegate()
            view.terminalDelegate = delegate
            view.feed(text: "\(esc)]133;A;cl=line\u{07}>\(esc)]133;B\u{07}hi")

            let point = CGPoint(x: 1.5 * view.cellDimension.width,
                                y: view.frame.height - 0.5 * view.cellDimension.height)
            let down = NSEvent.mouseEvent(with: .leftMouseDown, location: point,
                                          modifierFlags: modifier, timestamp: 0,
                                          windowNumber: window.windowNumber, context: nil,
                                          eventNumber: 1, clickCount: 1, pressure: 1)!
            let up = NSEvent.mouseEvent(with: .leftMouseUp, location: point,
                                        modifierFlags: modifier, timestamp: 0,
                                        windowNumber: window.windowNumber, context: nil,
                                        eventNumber: 2, clickCount: 1, pressure: 0)!

            view.mouseDown(with: down)
            view.mouseUp(with: up)
            await waitForTerminalViewCallbacks()

            #expect(delegate.sentData.isEmpty)
        }
    }

    @Test @MainActor func selectionDragDoesNotOpenLinkAndClearsDragState() async {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        let window = NSWindow(
            contentRect: view.frame,
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.contentView = view
        let delegate = MouseMotionCapturingDelegate()
        view.terminalDelegate = delegate
        view.linkHighlightMode = .always
        view.feed(
            text: "\(esc)]8;;https://example.com\(esc)\\link\(esc)]8;;\(esc)\\\r\n" +
                  "\(esc)]133;A;cl=line\u{07}>\(esc)]133;B\u{07}hi"
        )

        let linkPoint = CGPoint(
            x: 1.5 * view.cellDimension.width,
            y: view.frame.height - 0.5 * view.cellDimension.height
        )
        let linkUp = NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: linkPoint,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 0
        )!
        view.didSelectionDrag = true
        view.mouseUp(with: linkUp)

        #expect(delegate.openedLinks.isEmpty)
        #expect(!view.didSelectionDrag)

        let linkDown = NSEvent.mouseEvent(with: .leftMouseDown, location: linkPoint,
                                          modifierFlags: [], timestamp: 0,
                                          windowNumber: window.windowNumber, context: nil,
                                          eventNumber: 2, clickCount: 1, pressure: 1)!
        view.mouseDown(with: linkDown)
        view.mouseUp(with: linkUp)
        #expect(delegate.openedLinks == ["https://example.com"])

        let promptPoint = CGPoint(
            x: 1.5 * view.cellDimension.width,
            y: view.frame.height - 1.5 * view.cellDimension.height
        )
        let promptDown = NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: promptPoint,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 2,
            clickCount: 1,
            pressure: 1
        )!
        let promptUp = NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: promptPoint,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 3,
            clickCount: 1,
            pressure: 0
        )!
        view.mouseDown(with: promptDown)
        view.mouseUp(with: promptUp)
        await waitForTerminalViewCallbacks()

        #expect(!delegate.sentData.isEmpty)
    }

    @Test @MainActor func laterClicksSelectWordAndRowAfterFirstClickRoutes() async {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.contentView = view
        let delegate = MouseMotionCapturingDelegate()
        view.terminalDelegate = delegate
        view.feed(text: "\(esc)]133;A;cl=line\u{07}>\(esc)]133;B\u{07}hello")
        let point = CGPoint(x: 3.5 * view.cellDimension.width,
                            y: view.frame.height - 0.5 * view.cellDimension.height)

        var firstClickData: [[UInt8]] = []
        for clickCount in 1...3 {
            let down = NSEvent.mouseEvent(with: .leftMouseDown, location: point,
                                          modifierFlags: [], timestamp: Double(clickCount),
                                          windowNumber: window.windowNumber, context: nil,
                                          eventNumber: clickCount * 2 - 1,
                                          clickCount: clickCount, pressure: 1)!
            let up = NSEvent.mouseEvent(with: .leftMouseUp, location: point,
                                        modifierFlags: [], timestamp: Double(clickCount),
                                        windowNumber: window.windowNumber, context: nil,
                                        eventNumber: clickCount * 2,
                                        clickCount: clickCount, pressure: 0)!
            view.mouseDown(with: down)
            view.mouseUp(with: up)
            if clickCount == 1 {
                await waitForTerminalViewCallbacks()
                #expect(!delegate.sentData.isEmpty)
                firstClickData = delegate.sentData
            } else if clickCount == 2 {
                #expect(view.withTerminal { _ in view.selection.active })
                #expect(view.withTerminal { _ in view.selection.getSelectedText() } == "hello")
            }
        }
        await waitForTerminalViewCallbacks()

        #expect(delegate.sentData == firstClickData)
        #expect(view.withTerminal { _ in view.selection.active })
        #expect(view.withTerminal { _ in view.selection.selectionMode } == .row)
    }

    @Test @MainActor func sameCellPointerJitterStillRoutesPromptClick() async {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.contentView = view
        let delegate = MouseMotionCapturingDelegate()
        view.terminalDelegate = delegate
        view.feed(text: "\(esc)]133;A;cl=line\u{07}>\(esc)]133;B\u{07}hello")
        let press = CGPoint(x: 2.5 * view.cellDimension.width,
                            y: view.frame.height - 0.5 * view.cellDimension.height)
        let jitter = CGPoint(x: press.x + 1, y: press.y)
        let down = NSEvent.mouseEvent(with: .leftMouseDown, location: press,
                                      modifierFlags: [], timestamp: 0,
                                      windowNumber: window.windowNumber, context: nil,
                                      eventNumber: 1, clickCount: 1, pressure: 1)!
        let drag = NSEvent.mouseEvent(with: .leftMouseDragged, location: jitter,
                                      modifierFlags: [], timestamp: 0,
                                      windowNumber: window.windowNumber, context: nil,
                                      eventNumber: 2, clickCount: 1, pressure: 1)!
        let up = NSEvent.mouseEvent(with: .leftMouseUp, location: jitter,
                                    modifierFlags: [], timestamp: 0,
                                    windowNumber: window.windowNumber, context: nil,
                                    eventNumber: 3, clickCount: 1, pressure: 0)!

        view.mouseDown(with: down)
        view.mouseDragged(with: drag)
        #expect(!view.withTerminal { _ in view.selection.active })
        view.mouseUp(with: up)
        await waitForTerminalViewCallbacks()

        #expect(!view.withTerminal { _ in view.selection.active })
        #expect(!delegate.sentData.isEmpty)
    }

    @Test @MainActor func outputScrollDoesNotTurnStationaryClickIntoDrag() {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.contentView = view
        let delegate = MouseMotionCapturingDelegate()
        view.terminalDelegate = delegate
        view.linkHighlightMode = .always
        let linkLine = "\(esc)]8;;https://example.com\(esc)\\link\(esc)]8;;\(esc)\\\r\n"
        let rowCount = view.withTerminal { $0.rows }
        view.feed(text: String(repeating: linkLine, count: rowCount + 2))

        let point = CGPoint(x: 1.5 * view.cellDimension.width,
                            y: view.frame.height - 0.5 * view.cellDimension.height)
        let down = NSEvent.mouseEvent(with: .leftMouseDown, location: point,
                                      modifierFlags: [], timestamp: 0,
                                      windowNumber: window.windowNumber, context: nil,
                                      eventNumber: 1, clickCount: 1, pressure: 1)!
        let drag = NSEvent.mouseEvent(with: .leftMouseDragged, location: point,
                                      modifierFlags: [], timestamp: 0,
                                      windowNumber: window.windowNumber, context: nil,
                                      eventNumber: 2, clickCount: 1, pressure: 1)!
        let up = NSEvent.mouseEvent(with: .leftMouseUp, location: point,
                                    modifierFlags: [], timestamp: 0,
                                    windowNumber: window.windowNumber, context: nil,
                                    eventNumber: 3, clickCount: 1, pressure: 0)!

        view.mouseDown(with: down)
        let firstYDisp = view.withTerminal { $0.displayBuffer.yDisp }
        view.feed(text: linkLine)
        #expect(view.withTerminal { $0.displayBuffer.yDisp } > firstYDisp)
        view.mouseDragged(with: drag)
        #expect(!view.withTerminal { _ in view.selection.active })
        view.mouseUp(with: up)

        #expect(!view.withTerminal { _ in view.selection.active })
        #expect(delegate.openedLinks == ["https://example.com"])
    }

    @Test @MainActor func dragAcrossCellsSelectsWithoutRoutingPromptClick() async {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.contentView = view
        let delegate = MouseMotionCapturingDelegate()
        view.terminalDelegate = delegate
        view.feed(text: "\(esc)]133;A;cl=line\u{07}>\(esc)]133;B\u{07}hello")
        let press = CGPoint(x: 2.5 * view.cellDimension.width,
                            y: view.frame.height - 0.5 * view.cellDimension.height)
        let release = CGPoint(x: 4.5 * view.cellDimension.width, y: press.y)
        let down = NSEvent.mouseEvent(with: .leftMouseDown, location: press,
                                      modifierFlags: [], timestamp: 0,
                                      windowNumber: window.windowNumber, context: nil,
                                      eventNumber: 1, clickCount: 1, pressure: 1)!
        let drag = NSEvent.mouseEvent(with: .leftMouseDragged, location: release,
                                      modifierFlags: [], timestamp: 0,
                                      windowNumber: window.windowNumber, context: nil,
                                      eventNumber: 2, clickCount: 1, pressure: 1)!
        let up = NSEvent.mouseEvent(with: .leftMouseUp, location: release,
                                    modifierFlags: [], timestamp: 0,
                                    windowNumber: window.windowNumber, context: nil,
                                    eventNumber: 3, clickCount: 1, pressure: 0)!

        view.mouseDown(with: down)
        view.mouseDragged(with: drag)
        view.mouseUp(with: up)
        await waitForTerminalViewCallbacks()

        #expect(view.withTerminal { _ in view.selection.active })
        #expect(view.withTerminal { _ in view.selection.start.col } == 2)
        #expect(view.withTerminal { _ in view.selection.end.col } == 4)
        #expect(delegate.sentData.isEmpty)

        // A release in another cell also selects when AppKit sends no drag event.
        let secondDown = NSEvent.mouseEvent(with: .leftMouseDown, location: press,
                                            modifierFlags: [], timestamp: 1,
                                            windowNumber: window.windowNumber, context: nil,
                                            eventNumber: 4, clickCount: 1, pressure: 1)!
        let secondUp = NSEvent.mouseEvent(with: .leftMouseUp, location: release,
                                          modifierFlags: [], timestamp: 1,
                                          windowNumber: window.windowNumber, context: nil,
                                          eventNumber: 5, clickCount: 1, pressure: 0)!
        view.mouseDown(with: secondDown)
        view.mouseUp(with: secondUp)
        await waitForTerminalViewCallbacks()

        #expect(view.withTerminal { _ in view.selection.active })
        #expect(view.withTerminal { _ in view.selection.start.col } == 2)
        #expect(view.withTerminal { _ in view.selection.end.col } == 4)
        #expect(delegate.sentData.isEmpty)
    }

    @Test @MainActor func singleClickRoutesOnMouseUp() async {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.contentView = view
        let delegate = MouseMotionCapturingDelegate()
        view.terminalDelegate = delegate
        view.feed(text: "\(esc)]133;A;cl=line\u{07}>\(esc)]133;B\u{07}hi")
        let point = CGPoint(x: 1.5 * view.cellDimension.width,
                            y: view.frame.height - 0.5 * view.cellDimension.height)
        let down = NSEvent.mouseEvent(with: .leftMouseDown, location: point,
                                      modifierFlags: [], timestamp: 0,
                                      windowNumber: window.windowNumber, context: nil,
                                      eventNumber: 1, clickCount: 1, pressure: 1)!
        let up = NSEvent.mouseEvent(with: .leftMouseUp, location: point,
                                    modifierFlags: [], timestamp: 0,
                                    windowNumber: window.windowNumber, context: nil,
                                    eventNumber: 2, clickCount: 1, pressure: 0)!

        view.mouseDown(with: down)
        view.mouseUp(with: up)
        await waitForTerminalViewCallbacks()
        #expect(!delegate.sentData.isEmpty)
    }

    @Test @MainActor func mouseModeEnabledBeforeReleaseReportsReleaseOnly() async {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.contentView = view
        let delegate = MouseMotionCapturingDelegate()
        view.terminalDelegate = delegate
        view.feed(text: "\(esc)]133;A;cl=line\u{07}>\(esc)]133;B\u{07}hi")
        let point = CGPoint(x: 1.5 * view.cellDimension.width,
                            y: view.frame.height - 0.5 * view.cellDimension.height)
        let down = NSEvent.mouseEvent(with: .leftMouseDown, location: point,
                                      modifierFlags: [], timestamp: 0,
                                      windowNumber: window.windowNumber, context: nil,
                                      eventNumber: 1, clickCount: 1, pressure: 1)!
        let up = NSEvent.mouseEvent(with: .leftMouseUp, location: point,
                                    modifierFlags: [], timestamp: 0,
                                    windowNumber: window.windowNumber, context: nil,
                                    eventNumber: 2, clickCount: 1, pressure: 0)!

        view.mouseDown(with: down)
        view.feed(text: "\(esc)[?1000h\(esc)[?1006h")
        view.mouseUp(with: up)
        await waitForSentData(from: delegate)

        let sent = delegate.sentData.map { String(bytes: $0, encoding: .utf8) ?? "" }
        #expect(sent.count == 1)
        #expect(sent.first?.hasPrefix("\(esc)[<0;") == true)
        #expect(sent.first?.hasSuffix("m") == true)
    }

    @Test @MainActor func shiftBypassedPressStillReportsUnshiftedRelease() async {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.contentView = view
        let delegate = MouseMotionCapturingDelegate()
        view.terminalDelegate = delegate
        view.feed(text: "\(esc)]133;A;cl=line\u{07}>\(esc)]133;B\u{07}hi" +
                                 "\(esc)[?1000h\(esc)[?1006h")
        let point = CGPoint(x: 1.5 * view.cellDimension.width,
                            y: view.frame.height - 0.5 * view.cellDimension.height)
        let down = NSEvent.mouseEvent(with: .leftMouseDown, location: point,
                                      modifierFlags: .shift, timestamp: 0,
                                      windowNumber: window.windowNumber, context: nil,
                                      eventNumber: 1, clickCount: 1, pressure: 1)!
        let up = NSEvent.mouseEvent(with: .leftMouseUp, location: point,
                                    modifierFlags: [], timestamp: 0,
                                    windowNumber: window.windowNumber, context: nil,
                                    eventNumber: 2, clickCount: 1, pressure: 0)!

        view.mouseDown(with: down)
        view.mouseUp(with: up)
        await waitForSentData(from: delegate)

        let sent = delegate.sentData.map { String(bytes: $0, encoding: .utf8) ?? "" }
        #expect(sent.count == 1)
        #expect(sent.first?.hasPrefix("\(esc)[<0;") == true)
        #expect(sent.first?.hasSuffix("m") == true)
    }

    @Test @MainActor func reportedPressCannotFallThroughToSemanticRelease() async {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.contentView = view
        let delegate = MouseMotionCapturingDelegate()
        view.terminalDelegate = delegate
        view.feed(text: "\(esc)]133;A;cl=line\u{07}>\(esc)]133;B\u{07}hi" +
                                 "\(esc)[?1000h\(esc)[?1006h")
        let point = CGPoint(x: 1.5 * view.cellDimension.width,
                            y: view.frame.height - 0.5 * view.cellDimension.height)
        let down = NSEvent.mouseEvent(with: .leftMouseDown, location: point,
                                      modifierFlags: [], timestamp: 0,
                                      windowNumber: window.windowNumber, context: nil,
                                      eventNumber: 1, clickCount: 1, pressure: 1)!
        let up = NSEvent.mouseEvent(with: .leftMouseUp, location: point,
                                    modifierFlags: [], timestamp: 0,
                                    windowNumber: window.windowNumber, context: nil,
                                    eventNumber: 2, clickCount: 1, pressure: 0)!

        view.mouseDown(with: down)
        await waitForTerminalViewCallbacks()
        delegate.sentData.removeAll()
        view.feed(text: "\(esc)[?1000l")
        view.mouseUp(with: up)
        await waitForTerminalViewCallbacks()

        #expect(delegate.sentData.isEmpty)
    }

    @Test @MainActor func TahoeFallbackForwardsWindowMouseMovedEvents() async {
        guard #available(macOS 26, *) else { return }

        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 320, height: 160),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.contentView = view
        let wasAcceptingMouseMovedEvents = window.acceptsMouseMovedEvents

        let delegate = MouseMotionCapturingDelegate()
        view.terminalDelegate = delegate
        view.feed(text: "\(esc)[?1003h\(esc)[?1006h")
        await waitForTerminalViewCallbacks()
        #expect(window.acceptsMouseMovedEvents)

        let event = NSEvent.mouseEvent(
            with: .mouseMoved,
            location: CGPoint(x: 20, y: 20),
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 0,
            pressure: 0
        )!
        TerminalView.dispatchWindowMouseMovedForTesting(event, window: window)
        await waitForTerminalViewCallbacks()

        #expect(!delegate.sentData.isEmpty)

        view.feed(text: "\(esc)[?1003l")
        await waitForTerminalViewCallbacks()
        #expect(window.acceptsMouseMovedEvents == wasAcceptingMouseMovedEvents)
    }

    @Test @MainActor func TahoeFallbackIgnoresOutOfBoundsMouseMoved() async {
        guard #available(macOS 26, *) else { return }

        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 320, height: 160),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.contentView = view

        let delegate = MouseMotionCapturingDelegate()
        view.terminalDelegate = delegate
        view.feed(text: "\(esc)[?1003h\(esc)[?1006h")
        await waitForTerminalViewCallbacks()

        // `acceptsMouseMovedEvents` delivers mouseMoved to the first responder regardless
        // of the pointer's location, so a move outside the view must not be reported.
        let outside = NSEvent.mouseEvent(
            with: .mouseMoved,
            location: CGPoint(x: 1000, y: 1000),
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 0,
            pressure: 0
        )!
        view.mouseMoved(with: outside)
        #expect(delegate.sentData.isEmpty)

        // A move inside the view is still reported.
        let inside = NSEvent.mouseEvent(
            with: .mouseMoved,
            location: CGPoint(x: 20, y: 20),
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 2,
            clickCount: 0,
            pressure: 0
        )!
        view.mouseMoved(with: inside)
        await waitForTerminalViewCallbacks()
        #expect(!delegate.sentData.isEmpty)
    }

    @Test @MainActor func TahoeFallbackDoesNotClobberHostDisablingMouseMoved() async {
        guard #available(macOS 26, *) else { return }

        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 320, height: 160),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.contentView = view
        // The host has its own reason to want mouse-moved events on.
        window.acceptsMouseMovedEvents = true

        view.feed(text: "\(esc)[?1003h")
        await waitForTerminalViewCallbacks()
        #expect(window.acceptsMouseMovedEvents)

        // The host disables it while the terminal is still tracking.
        window.acceptsMouseMovedEvents = false

        // Ending the terminal's fallback must respect the host's choice, not force the
        // captured original value back on.
        view.feed(text: "\(esc)[?1003l")
        await waitForTerminalViewCallbacks()
        #expect(!window.acceptsMouseMovedEvents)
    }

    @Test @MainActor func TahoeFallbackSharesWindowMouseMovedSettingAcrossTerminalViews() async {
        guard #available(macOS 26, *) else { return }

        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 320, height: 160),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        let container = NSView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        let firstView = TerminalView(frame: CGRect(x: 0, y: 0, width: 160, height: 160))
        let secondView = TerminalView(frame: CGRect(x: 160, y: 0, width: 160, height: 160))
        container.addSubview(firstView)
        container.addSubview(secondView)
        window.contentView = container
        let wasAcceptingMouseMovedEvents = window.acceptsMouseMovedEvents

        firstView.feed(text: "\(esc)[?1003h")
        secondView.feed(text: "\(esc)[?1003h")
        await waitForTerminalViewCallbacks()
        #expect(window.acceptsMouseMovedEvents)

        firstView.feed(text: "\(esc)[?1003l")
        await waitForTerminalViewCallbacks()
        #expect(window.acceptsMouseMovedEvents)

        secondView.feed(text: "\(esc)[?1003l")
        await waitForTerminalViewCallbacks()
        #expect(window.acceptsMouseMovedEvents == wasAcceptingMouseMovedEvents)
    }

    @Test @MainActor func dragMotionForwardedInButtonEventTracking() async {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        let window = NSWindow(
            contentRect: view.frame,
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.contentView = view
        let delegate = MouseMotionCapturingDelegate()
        view.terminalDelegate = delegate
        view.feed(text: "\(esc)[?1002h\(esc)[?1006h")

        let event = NSEvent.mouseEvent(
            with: .leftMouseDragged,
            location: CGPoint(
                x: 5.5 * view.cellDimension.width,
                y: view.frame.height - 3.5 * view.cellDimension.height
            ),
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 1
        )!

        view.mouseDragged(with: event)
        await waitForTerminalViewCallbacks()

        let sentString = String(bytes: delegate.sentData.flatMap { $0 }, encoding: .utf8)
        #expect(sentString == "\(esc)[<32;6;4M")
    }

    @Test @MainActor func dragMotionForwardedInAnyEventMode() async {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        let window = NSWindow(
            contentRect: view.frame,
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.contentView = view
        let delegate = MouseMotionCapturingDelegate()
        view.terminalDelegate = delegate
        view.feed(text: "\(esc)[?1003h\(esc)[?1006h")

        let event = NSEvent.mouseEvent(
            with: .leftMouseDragged,
            location: CGPoint(
                x: 5.5 * view.cellDimension.width,
                y: view.frame.height - 3.5 * view.cellDimension.height
            ),
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 1
        )!

        view.mouseDragged(with: event)
        await waitForTerminalViewCallbacks()

        let sentString = String(bytes: delegate.sentData.flatMap { $0 }, encoding: .utf8)
        #expect(sentString == "\(esc)[<32;6;4M")
    }

    @Test @MainActor func calculateMouseHitHandlesNonFiniteAndExtremePoints() {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        let (cols, lineCount) = view.withTerminal { ($0.cols, $0.displayBuffer.lines.count) }
        let badPoints: [CGPoint] = [
            CGPoint(x: CGFloat.nan, y: CGFloat.nan),
            CGPoint(x: CGFloat.infinity, y: -CGFloat.infinity),
            CGPoint(x: -CGFloat.infinity, y: CGFloat.infinity),
            CGPoint(x: CGFloat.greatestFiniteMagnitude, y: -CGFloat.greatestFiniteMagnitude),
        ]
        for point in badPoints {
            let hit = view.calculateMouseHit(at: point)
            #expect(hit.grid.col >= 0 && hit.grid.col < cols)
            #expect(hit.grid.row >= 0 && hit.grid.row < lineCount)
        }

        view.cellDimension = CGSize(width: CGFloat(0), height: CGFloat.nan)
        let degenerateHit = view.calculateMouseHit(at: CGPoint(x: 40, y: 40))
        #expect(degenerateHit.grid.col == 0 && degenerateHit.grid.row == 0)

        view.cellDimension = nil
        let nilDimensionHit = view.calculateMouseHit(at: CGPoint(x: 40, y: 40))
        #expect(nilDimensionHit.grid.col == 0 && nilDimensionHit.grid.row == 0)

        let renderView = TerminalRenderView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        let maxCell = Int(Int32.max) - 1
        for point in badPoints {
            let cell = renderView.cell(at: point)
            #expect(cell.column >= 0 && cell.column <= maxCell)
            #expect(cell.row >= 0 && cell.row <= maxCell)
        }
    }

    @Test @MainActor func nonFiniteMouseEventsDoNotStartOrExtendSelectionAndPreserveReleaseReporting() async throws {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        let window = NSWindow(
            contentRect: view.frame,
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.contentView = view
        let delegate = MouseMotionCapturingDelegate()
        view.terminalDelegate = delegate
        view.feed(text: "hello world from swiftterm")

        let nanPoint = CGPoint(x: CGFloat.nan, y: CGFloat.nan)
        let validPoint = CGPoint(
            x: 6.5 * view.cellDimension.width,
            y: view.frame.height - 0.5 * view.cellDimension.height
        )
        let dragPoint = CGPoint(
            x: 10.5 * view.cellDimension.width,
            y: view.frame.height - 0.5 * view.cellDimension.height
        )

        func makeEvent(_ type: NSEvent.EventType, at point: CGPoint, clickCount: Int = 1, number: Int) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: number, clickCount: clickCount, pressure: type == .leftMouseUp ? 0 : 1
            ))
        }

        // 1. A non-finite double-click must not start a selection, and subsequent
        // finite drag/release of that dropped press must not select or report.
        view.mouseDown(with: try makeEvent(.leftMouseDown, at: nanPoint, clickCount: 2, number: 1))
        #expect(!view.withTerminal { _ in view.selection.active })
        view.mouseDragged(with: try makeEvent(.leftMouseDragged, at: dragPoint, number: 2))
        view.mouseUp(with: try makeEvent(.leftMouseUp, at: dragPoint, number: 3))
        #expect(!view.withTerminal { _ in view.selection.active })

        // 2. After a valid press, non-finite drag and release must not fabricate a
        // selection to column 0, and mouseUp's defer still clears drag state.
        view.mouseDown(with: try makeEvent(.leftMouseDown, at: validPoint, number: 4))
        view.mouseDragged(with: try makeEvent(.leftMouseDragged, at: nanPoint, number: 5))
        #expect(!view.withTerminal { _ in view.selection.active })
        view.mouseUp(with: try makeEvent(.leftMouseUp, at: nanPoint, number: 6))
        #expect(!view.withTerminal { _ in view.selection.active })
        #expect(!view.didSelectionDrag)

        // 3. In SGR button-tracking mode, a dropped non-finite press must not emit
        // unmatched drag/release reports, while a valid press + non-finite release
        // must still emit the release report so apps don't stay stuck pressed.
        view.feed(text: "\(esc)[?1002h\(esc)[?1006h")
        delegate.sentData.removeAll()

        view.mouseDown(with: try makeEvent(.leftMouseDown, at: nanPoint, number: 7))
        view.mouseDragged(with: try makeEvent(.leftMouseDragged, at: dragPoint, number: 8))
        view.mouseUp(with: try makeEvent(.leftMouseUp, at: dragPoint, number: 9))
        await waitForTerminalViewCallbacks()
        #expect(delegate.sentData.isEmpty)

        view.mouseDown(with: try makeEvent(.leftMouseDown, at: validPoint, number: 10))
        view.mouseUp(with: try makeEvent(.leftMouseUp, at: nanPoint, number: 11))
        await waitForTerminalViewCallbacks()
        let sent = String(bytes: delegate.sentData.flatMap { $0 }, encoding: .utf8) ?? ""
        #expect(sent.contains("\(esc)[<0;7;1M"))
        #expect(sent.contains("\(esc)[<0;7;1m"))
    }
#elseif os(iOS) || os(visionOS)
    @Test @MainActor func calculateTapHitAndRenderViewCellHandleNonFiniteAndExtremePoints() {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        let (cols, lineCount) = view.withTerminal { ($0.cols, $0.displayBuffer.lines.count) }
        let badPoints: [CGPoint] = [
            CGPoint(x: CGFloat.nan, y: CGFloat.nan),
            CGPoint(x: CGFloat.infinity, y: -CGFloat.infinity),
            CGPoint(x: -CGFloat.infinity, y: CGFloat.infinity),
            CGPoint(x: CGFloat.greatestFiniteMagnitude, y: CGFloat.infinity),
        ]
        for point in badPoints {
            let hit = view.calculateTapHit(point: point)
            #expect(hit.grid.col >= 0 && hit.grid.col < cols)
            #expect(hit.grid.row >= 0 && hit.grid.row < lineCount)
        }

        let renderView = TerminalRenderView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        let maxCell = Int(Int32.max) - 1
        for point in badPoints {
            let cell = renderView.cell(at: point)
            #expect(cell.column >= 0 && cell.column <= maxCell)
            #expect(cell.row >= 0 && cell.row <= maxCell)
        }
    }
#endif

    @Test func sendButtonTrackingReturnsTrueForButtonEventTracking() {
        #expect(Terminal.MouseMode.buttonEventTracking.sendButtonTracking())
    }

    @Test func sendButtonTrackingReturnsTrueForAnyEvent() {
        #expect(Terminal.MouseMode.anyEvent.sendButtonTracking())
    }

    @Test func sendButtonTrackingReturnsFalseForOff() {
        #expect(!Terminal.MouseMode.off.sendButtonTracking())
    }

    @Test func sendButtonTrackingReturnsFalseForX10() {
        #expect(!Terminal.MouseMode.x10.sendButtonTracking())
    }

    @Test func sendButtonTrackingReturnsFalseForVt200() {
        #expect(!Terminal.MouseMode.vt200.sendButtonTracking())
    }

    @Test func sendMotionEventReturnsTrueOnlyForAnyEvent() {
        #expect(Terminal.MouseMode.anyEvent.sendMotionEvent())
        #expect(!Terminal.MouseMode.buttonEventTracking.sendMotionEvent())
        #expect(!Terminal.MouseMode.vt200.sendMotionEvent())
        #expect(!Terminal.MouseMode.x10.sendMotionEvent())
        #expect(!Terminal.MouseMode.off.sendMotionEvent())
    }

    @Test func sendButtonTrackingIsSupersetOfSendMotionEvent() {
        let allModes: [Terminal.MouseMode] = [
            .off,
            .x10,
            .vt200,
            .buttonEventTracking,
            .anyEvent,
        ]

        for mode in allModes where mode.sendMotionEvent() {
            #expect(mode.sendButtonTracking())
        }

        #expect(Terminal.MouseMode.buttonEventTracking.sendButtonTracking())
        #expect(!Terminal.MouseMode.buttonEventTracking.sendMotionEvent())
    }

    @Test func sendMotionInButtonEventTrackingProducesOutput() {
        let (terminal, delegate) = TerminalTestHarness.makeTerminal()
        terminal.feed(text: "\(esc)[?1002h\(esc)[?1006h")

        terminal.sendMotion(buttonFlags: 0, x: 10, y: 5, pixelX: 10, pixelY: 5)

        let sentString = String(bytes: delegate.sentData.flatMap { $0 }, encoding: .utf8)
        #expect(sentString == "\(esc)[<32;11;6M")
    }

    @Test func mouseModeSetByCSISequences() {
        let (terminal, _) = TerminalTestHarness.makeTerminal()
        #expect(terminal.mouseMode == .off)

        terminal.feed(text: "\(esc)[?1002h")
        #expect(terminal.mouseMode == .buttonEventTracking)

        terminal.feed(text: "\(esc)[?1002l")
        #expect(terminal.mouseMode == .off)

        terminal.feed(text: "\(esc)[?1003h")
        #expect(terminal.mouseMode == .anyEvent)

        terminal.feed(text: "\(esc)[?1003l")
        #expect(terminal.mouseMode == .off)

        terminal.feed(text: "\(esc)[?1000h")
        #expect(terminal.mouseMode == .vt200)
    }

    @Test func dragMotionNotForwardedWhenMouseModeOff() {
        let (terminal, _) = TerminalTestHarness.makeTerminal()

        #expect(terminal.mouseMode == .off)
        #expect(!terminal.mouseMode.sendButtonTracking())
    }

    @Test func dragMotionNotForwardedInVt200Mode() {
        let (terminal, _) = TerminalTestHarness.makeTerminal()
        terminal.feed(text: "\(esc)[?1000h")

        #expect(terminal.mouseMode == .vt200)
        #expect(!terminal.mouseMode.sendButtonTracking())
    }

    @Test func sgrMotionEncodingFormat() {
        let (terminal, delegate) = TerminalTestHarness.makeTerminal()
        terminal.feed(text: "\(esc)[?1002h\(esc)[?1006h")

        terminal.sendMotion(buttonFlags: 0, x: 0, y: 0, pixelX: 0, pixelY: 0)
        var sentString = String(bytes: delegate.sentData.flatMap { $0 }, encoding: .utf8)
        #expect(sentString == "\(esc)[<32;1;1M")

        delegate.clearSentData()
        terminal.sendMotion(buttonFlags: 1, x: 79, y: 23, pixelX: 79, pixelY: 23)
        sentString = String(bytes: delegate.sentData.flatMap { $0 }, encoding: .utf8)
        #expect(sentString == "\(esc)[<33;80;24M")
    }

    @Test func sgrPixelEncodingUsesOneBasedDevicePixelCoordinates() {
        let (terminal, delegate) = TerminalTestHarness.makeTerminal()
        terminal.feed(text: "\(esc)[?1002h\(esc)[?1006h\(esc)[?1016h")
        delegate.clearSentData()

        terminal.sendMotion(buttonFlags: 0, x: 0, y: 0, pixelX: 0, pixelY: 0)
        terminal.sendMotion(buttonFlags: 0, x: 0, y: 0, pixelX: 287, pixelY: 426)

        let responses = delegate.sentData.map {
            String(bytes: $0, encoding: .utf8) ?? ""
        }
        #expect(responses == [
            "\(esc)[<32;1;1M",
            "\(esc)[<32;288;427M",
        ])
    }

#if os(macOS)
    @Test func terminalDevicePixelIndexScalesAndClampsCoordinates() {
        #expect(terminalDevicePixelIndex(pointOffset: 143.5, scale: 2, pixelCount: 2_790) == 287)
        #expect(terminalDevicePixelIndex(pointOffset: 213, scale: 2, pixelCount: 1_860) == 426)
        #expect(terminalDevicePixelIndex(pointOffset: -1, scale: 2, pixelCount: 1_860) == 0)
        #expect(terminalDevicePixelIndex(pointOffset: 930, scale: 2, pixelCount: 1_860) == 1_859)
    }
#endif

    @Test func encodeButtonScrollUp() {
        let (terminal, _) = TerminalTestHarness.makeTerminal()
        let flags = terminal.encodeButton(button: 4, release: false, shift: false, meta: false, control: false)
        #expect(flags == 64)
    }

    @Test func encodeButtonScrollDown() {
        let (terminal, _) = TerminalTestHarness.makeTerminal()
        let flags = terminal.encodeButton(button: 5, release: false, shift: false, meta: false, control: false)
        #expect(flags == 65)
    }

    @Test func encodeButtonScrollUpWithShift() {
        let (terminal, _) = TerminalTestHarness.makeTerminal()
        terminal.feed(text: "\(esc)[?1000h")
        let flags = terminal.encodeButton(button: 4, release: false, shift: true, meta: false, control: false)
        #expect(flags == 68)
    }

    @Test func encodeButtonScrollDownWithControl() {
        let (terminal, _) = TerminalTestHarness.makeTerminal()
        terminal.feed(text: "\(esc)[?1000h")
        let flags = terminal.encodeButton(button: 5, release: false, shift: false, meta: false, control: true)
        #expect(flags == 81)
    }

    @Test func encodeButtonScrollUpWithAllModifiers() {
        let (terminal, _) = TerminalTestHarness.makeTerminal()
        terminal.feed(text: "\(esc)[?1000h")
        let flags = terminal.encodeButton(button: 4, release: false, shift: true, meta: true, control: true)
        #expect(flags == 92)
    }

    @Test func encodeButtonIgnoresModifiersInX10Mode() {
        let (terminal, _) = TerminalTestHarness.makeTerminal()
        terminal.feed(text: "\(esc)[?9h")
        #expect(terminal.mouseMode == .x10)
        let flags = terminal.encodeButton(button: 4, release: false, shift: true, meta: true, control: true)
        #expect(flags == 64)
    }

    @Test func allNonOffMouseModesForwardScrollEvents() {
        let forwardingModes: [Terminal.MouseMode] = [.x10, .vt200, .buttonEventTracking, .anyEvent]
        for mode in forwardingModes {
            #expect(mode != .off, "Mode \(mode) should forward scroll events")
        }
        #expect(Terminal.MouseMode.off == .off)
    }

    @Test func mouseModeSetAndResetByCSISequences() {
        let (terminal, _) = TerminalTestHarness.makeTerminal()
        #expect(terminal.mouseMode == .off)

        terminal.feed(text: "\(esc)[?9h")
        #expect(terminal.mouseMode == .x10)

        terminal.feed(text: "\(esc)[?9l")
        #expect(terminal.mouseMode == .off)

        terminal.feed(text: "\(esc)[?1000h")
        #expect(terminal.mouseMode == .vt200)

        terminal.feed(text: "\(esc)[?1000l")
        #expect(terminal.mouseMode == .off)

        terminal.feed(text: "\(esc)[?1002h")
        #expect(terminal.mouseMode == .buttonEventTracking)

        terminal.feed(text: "\(esc)[?1002l")
        #expect(terminal.mouseMode == .off)

        terminal.feed(text: "\(esc)[?1003h")
        #expect(terminal.mouseMode == .anyEvent)

        terminal.feed(text: "\(esc)[?1003l")
        #expect(terminal.mouseMode == .off)
    }

    @Test func scrollUpSendEventProducesSgrOutput() {
        let (terminal, delegate) = TerminalTestHarness.makeTerminal()
        terminal.feed(text: "\(esc)[?1000h")
        terminal.feed(text: "\(esc)[?1006h")
        delegate.clearSentData()

        let buttonFlags = terminal.encodeButton(button: 4, release: false, shift: false, meta: false, control: false)
        #expect(buttonFlags == 64)
        terminal.sendEvent(buttonFlags: buttonFlags, x: 10, y: 5, pixelX: 10, pixelY: 5)

        let sentString = String(bytes: delegate.sentData.flatMap { $0 }, encoding: .utf8) ?? ""
        #expect(sentString == "\(esc)[<64;11;6M")
    }

    @Test func scrollDownSendEventProducesSgrOutput() {
        let (terminal, delegate) = TerminalTestHarness.makeTerminal()
        terminal.feed(text: "\(esc)[?1000h")
        terminal.feed(text: "\(esc)[?1006h")
        delegate.clearSentData()

        let buttonFlags = terminal.encodeButton(button: 5, release: false, shift: false, meta: false, control: false)
        #expect(buttonFlags == 65)
        terminal.sendEvent(buttonFlags: buttonFlags, x: 0, y: 0, pixelX: 0, pixelY: 0)

        let sentString = String(bytes: delegate.sentData.flatMap { $0 }, encoding: .utf8) ?? ""
        #expect(sentString == "\(esc)[<65;1;1M")
    }

    @Test func scrollUpWithShiftSendEventEncodesSgrOutput() {
        let (terminal, delegate) = TerminalTestHarness.makeTerminal()
        terminal.feed(text: "\(esc)[?1000h")
        terminal.feed(text: "\(esc)[?1006h")
        delegate.clearSentData()

        let buttonFlags = terminal.encodeButton(button: 4, release: false, shift: true, meta: false, control: false)
        #expect(buttonFlags == 68)
        terminal.sendEvent(buttonFlags: buttonFlags, x: 5, y: 3, pixelX: 5, pixelY: 3)

        let sentString = String(bytes: delegate.sentData.flatMap { $0 }, encoding: .utf8) ?? ""
        #expect(sentString == "\(esc)[<68;6;4M")
    }

    @Test func scrollEventUsesX10EncodingByDefault() {
        let (terminal, delegate) = TerminalTestHarness.makeTerminal()
        terminal.feed(text: "\(esc)[?1000h")
        delegate.clearSentData()

        let buttonFlags = terminal.encodeButton(button: 4, release: false, shift: false, meta: false, control: false)
        terminal.sendEvent(buttonFlags: buttonFlags, x: 10, y: 5, pixelX: 10, pixelY: 5)

        let sentBytes = delegate.sentData.flatMap { $0 }
        let expected: [UInt8] = [0x1b, UInt8(ascii: "["), UInt8(ascii: "M"), 96, 43, 38]
        #expect(sentBytes == expected)
    }

    @Test func multipleScrollLinesSendMultipleEvents() {
        let (terminal, delegate) = TerminalTestHarness.makeTerminal()
        terminal.feed(text: "\(esc)[?1000h")
        terminal.feed(text: "\(esc)[?1006h")
        delegate.clearSentData()

        let buttonFlags = terminal.encodeButton(button: 4, release: false, shift: false, meta: false, control: false)
        for _ in 0..<3 {
            terminal.sendEvent(buttonFlags: buttonFlags, x: 5, y: 3, pixelX: 5, pixelY: 3)
        }

        #expect(delegate.sentData.count == 3)
        for data in delegate.sentData {
            let sentString = String(bytes: data, encoding: .utf8) ?? ""
            #expect(sentString == "\(esc)[<64;6;4M")
        }
    }

    @Test func encodeButtonReleaseOverridesScrollValue() {
        let (terminal, _) = TerminalTestHarness.makeTerminal()
        let flags = terminal.encodeButton(button: 4, release: true, shift: false, meta: false, control: false)
        #expect(flags == 3)
    }

    @Test func scrollEventAtMaxCoordinates() {
        let (terminal, delegate) = TerminalTestHarness.makeTerminal(cols: 80, rows: 24)
        terminal.feed(text: "\(esc)[?1000h")
        terminal.feed(text: "\(esc)[?1006h")
        delegate.clearSentData()

        let buttonFlags = terminal.encodeButton(button: 5, release: false, shift: false, meta: false, control: false)
        terminal.sendEvent(buttonFlags: buttonFlags, x: 79, y: 23, pixelX: 79, pixelY: 23)

        let sentString = String(bytes: delegate.sentData.flatMap { $0 }, encoding: .utf8) ?? ""
        #expect(sentString == "\(esc)[<65;80;24M")
    }

    @Test func scrollEventAtOrigin() {
        let (terminal, delegate) = TerminalTestHarness.makeTerminal()
        terminal.feed(text: "\(esc)[?1003h")
        terminal.feed(text: "\(esc)[?1006h")
        delegate.clearSentData()

        let buttonFlags = terminal.encodeButton(button: 4, release: false, shift: false, meta: false, control: false)
        terminal.sendEvent(buttonFlags: buttonFlags, x: 0, y: 0, pixelX: 0, pixelY: 0)

        let sentString = String(bytes: delegate.sentData.flatMap { $0 }, encoding: .utf8) ?? ""
        #expect(sentString == "\(esc)[<64;1;1M")
    }

    @Test func xtshiftescapeDefaultsToOff() {
        let (terminal, _) = TerminalTestHarness.makeTerminal()
        #expect(terminal.mouseShiftCapture == false)
    }

    @Test func xtshiftescapeEnableAndDisable() {
        let (terminal, _) = TerminalTestHarness.makeTerminal()

        terminal.feed(text: "\(esc)[>1s")
        #expect(terminal.mouseShiftCapture == true)

        terminal.feed(text: "\(esc)[>0s")
        #expect(terminal.mouseShiftCapture == false)
    }

    @Test func xtshiftescapeMissingParameterDisables() {
        let (terminal, _) = TerminalTestHarness.makeTerminal()
        terminal.feed(text: "\(esc)[>1s")
        #expect(terminal.mouseShiftCapture == true)

        // Per xterm, `CSI > s` with no Ps is equivalent to Ps = 0.
        terminal.feed(text: "\(esc)[>s")
        #expect(terminal.mouseShiftCapture == false)
    }

    @Test func xtshiftescapeIgnoresUnknownParameter() {
        let (terminal, _) = TerminalTestHarness.makeTerminal()
        terminal.feed(text: "\(esc)[>1s")
        #expect(terminal.mouseShiftCapture == true)

        // Unknown Ps values must leave the current state untouched.
        terminal.feed(text: "\(esc)[>9s")
        #expect(terminal.mouseShiftCapture == true)
    }

    @Test func xtshiftescapeClearedByHardReset() {
        let (terminal, _) = TerminalTestHarness.makeTerminal()
        terminal.feed(text: "\(esc)[>1s")
        #expect(terminal.mouseShiftCapture == true)

        terminal.resetToInitialState()
        #expect(terminal.mouseShiftCapture == false)
    }

    @Test func csiSWithUnknownIntermediateDoesNotSaveCursor() {
        // Regression: CSI <intermediate> s with an intermediate other than '>'
        // must not be routed to save-cursor or DECSLRM.
        let (terminal, _) = TerminalTestHarness.makeTerminal()

        // Position cursor at (col 10, row 5) and send "CSI ? s". If misrouted to
        // save-cursor, this position would be saved.
        terminal.feed(text: "\(esc)[5;10H")
        terminal.feed(text: "\(esc)[?s")

        // Move somewhere else, then restore.
        terminal.feed(text: "\(esc)[1;1H")
        terminal.feed(text: "\(esc)[u")

        // Restore must fall back to the default saved position (0,0), not (9,4).
        #expect(terminal.buffer.x == 0)
        #expect(terminal.buffer.y == 0)
    }

    // MARK: - DECRST on encoding modes (1005/1006/1015/1016) must not stop tracking

    @Test func decrstEncodingModeKeepsTrackingEnabled() {
        // 1005/1006/1015/1016 select the coordinate encoding and are independent of
        // the tracking modes (9/1000-1003): resetting an encoding reverts how
        // coordinates are encoded, it must not turn tracking off (in xterm these are
        // separate state variables: extend_coords vs send_mouse_pos).
        for encodingMode in [1005, 1006, 1015, 1016] {
            let (terminal, _) = TerminalTestHarness.makeTerminal()
            terminal.feed(text: "\(esc)[?1003h")
            terminal.feed(text: "\(esc)[?\(encodingMode)h")
            terminal.feed(text: "\(esc)[?\(encodingMode)l")
            #expect(terminal.mouseMode == .anyEvent, "DECRST \(encodingMode) must not disable mouse tracking")
        }
    }

    @Test func decrstEncodingModeStillResetsEncoding() {
        // After ?1006l events are reported in the default X10 encoding again.
        let (terminal, delegate) = TerminalTestHarness.makeTerminal()
        terminal.feed(text: "\(esc)[?1000h")
        terminal.feed(text: "\(esc)[?1006h")
        terminal.feed(text: "\(esc)[?1006l")
        delegate.clearSentData()

        let buttonFlags = terminal.encodeButton(button: 4, release: false, shift: false, meta: false, control: false)
        terminal.sendEvent(buttonFlags: buttonFlags, x: 10, y: 5, pixelX: 10, pixelY: 5)

        let sentBytes = delegate.sentData.flatMap { $0 }
        let expected: [UInt8] = [0x1b, UInt8(ascii: "["), UInt8(ascii: "M"), 96, 43, 38]
        #expect(sentBytes == expected)
    }

    @Test func decrstEncodingModeReportedViaDecrqm() {
        // DECRQM after ?1006l: the encoding reports reset while tracking reports set.
        let (terminal, delegate) = TerminalTestHarness.makeTerminal()
        terminal.feed(text: "\(esc)[?1003h")
        terminal.feed(text: "\(esc)[?1006h")
        terminal.feed(text: "\(esc)[?1006l")
        delegate.clearSentData()

        terminal.feed(text: "\(esc)[?1006$p")
        terminal.feed(text: "\(esc)[?1003$p")

        let responses = delegate.sentData.map { String(bytes: $0, encoding: .utf8) ?? "" }
        #expect(responses == ["\(esc)[?1006;2$y", "\(esc)[?1003;1$y"])
    }

    @Test func moshStyleModeReassertKeepsTrackingAndSgrEncoding() {
        // mosh re-asserts mouse state on every resize/reattach repaint as
        // "CSI ?1003l ?1003h ?1004l ?1006l ?1006h"; the trailing ?1006l used to
        // disable tracking right after ?1003h re-enabled it, leaving mouse
        // reporting permanently off after the first resize.
        let (terminal, delegate) = TerminalTestHarness.makeTerminal()
        terminal.feed(text: "\(esc)[?1003h\(esc)[?1006h") // app enables mouse reporting
        terminal.feed(text: "\(esc)[?1003l\(esc)[?1003h\(esc)[?1004l\(esc)[?1006l\(esc)[?1006h")
        #expect(terminal.mouseMode == .anyEvent)
        delegate.clearSentData()

        // Events must still flow, SGR-encoded.
        let buttonFlags = terminal.encodeButton(button: 4, release: false, shift: false, meta: false, control: false)
        terminal.sendEvent(buttonFlags: buttonFlags, x: 10, y: 5, pixelX: 10, pixelY: 5)

        let sentString = String(bytes: delegate.sentData.flatMap { $0 }, encoding: .utf8) ?? ""
        #expect(sentString == "\(esc)[<64;11;6M")
    }

    @Test func decrstTrackingModeStillDisablesTracking() {
        // The tracking modes themselves still turn tracking off, also when an
        // encoding is active.
        let (terminal, _) = TerminalTestHarness.makeTerminal()
        terminal.feed(text: "\(esc)[?1003h")
        terminal.feed(text: "\(esc)[?1006h")
        terminal.feed(text: "\(esc)[?1003l")
        #expect(terminal.mouseMode == .off)
    }
}
