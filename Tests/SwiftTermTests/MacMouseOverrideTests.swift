//
//  MacMouseOverrideTests.swift
//
//  A subclass in another module can override the pointer handlers that send
//  mouse reports. This file imports SwiftTerm without @testable on purpose:
//  it only compiles while mouseMoved and scrollWheel stay open.
//
import Foundation
import Testing

import SwiftTerm

#if os(macOS)
import AppKit

private final class OverrideCapturingDelegate: TerminalViewDelegate {
    var sent: [[UInt8]] = []

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func send(source: TerminalView, data: ArraySlice<UInt8>) { sent.append(Array(data)) }
    func scrolled(source: TerminalView, position: Double) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}

private final class PointerObservingTerminalView: TerminalView {
    var moved = 0
    var wheeled = 0
    var reportsWhileHandling = 0
    private var handling = false

    override func mouseMoved(with event: NSEvent) {
        moved += 1
        handling = true
        super.mouseMoved(with: event)
        handling = false
    }

    override func scrollWheel(with event: NSEvent) {
        wheeled += 1
        handling = true
        super.scrollWheel(with: event)
        handling = false
    }

    nonisolated override func send(source: Terminal, data: ArraySlice<UInt8>) {
        MainActor.assumeIsolated {
            if handling { reportsWhileHandling += 1 }
        }
        super.send(source: source, data: data)
    }
}

@MainActor
struct MacMouseOverrideTests {
    private func makeView() -> (PointerObservingTerminalView, NSWindow, OverrideCapturingDelegate) {
        let view = PointerObservingTerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.contentView = view
        let delegate = OverrideCapturingDelegate()
        view.terminalDelegate = delegate
        return (view, window, delegate)
    }

    private func drainMainQueue() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    @Test func subclassSeesMotionAndItsReport() async throws {
        let (view, window, delegate) = makeView()
        view.feed(text: "\u{1b}[?1003h\u{1b}[?1006h")
        let move = try #require(NSEvent.mouseEvent(
            with: .mouseMoved, location: CGPoint(x: 20, y: 20), modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil,
            eventNumber: 1, clickCount: 0, pressure: 0
        ))
        view.mouseMoved(with: move)
        await drainMainQueue()
        #expect(view.moved == 1)
        #expect(view.reportsWhileHandling == 1)
        #expect(delegate.sent.count == 1)
    }

    @Test func subclassSeesWheelAndItsReport() async throws {
        let (view, _, delegate) = makeView()
        view.feed(text: "\u{1b}[?1000h\u{1b}[?1006h")
        let cg = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line,
                                      wheelCount: 1, wheel1: 1, wheel2: 0, wheel3: 0))
        cg.location = CGPoint(x: 10, y: 10)
        let wheel = try #require(NSEvent(cgEvent: cg))
        view.scrollWheel(with: wheel)
        await drainMainQueue()
        #expect(view.wheeled == 1)
        #expect(view.reportsWhileHandling == 1)
        #expect(delegate.sent.count == 1)
        #expect(String(decoding: delegate.sent.first ?? [], as: UTF8.self).hasPrefix("\u{1b}[<64;"))
    }
}
#endif
