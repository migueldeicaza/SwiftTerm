//
//  RenderDomainDrawableWaitTests.swift
//  SwiftTermTests
//
//  `nextDrawable()` blocks up to a second when a layer's drawables are scarce,
//  as in a full-screen window. The render loop once waited for it inside the
//  render domain, and every keystroke's cursor blink reset and every
//  diagnostics read waited on the main thread behind it.
//

import Foundation
import Testing
@testable import SwiftTerm

#if os(macOS) && canImport(MetalKit)
import AppKit
import Metal
import QuartzCore

/// A detached surface whose drawable arrives only when the test opens the gate.
private final class GatedSurface: MetalRenderSurface, @unchecked Sendable {
    private let inner: any MetalRenderSurface
    let entered = DispatchSemaphore(value: 0)
    private let gate = DispatchSemaphore(value: 0)
    private struct Counts {
        var acquisitions = 0
        var gateTimedOut = false
    }
    private let counts = Locked(Counts())

    /// Calls to ``acquireDrawableFrame()``.
    var acquisitions: Int { counts.withLock { $0.acquisitions } }
    /// True when a drawable request stopped waiting before ``open()``: the
    /// test's main thread did not get there while the request waited.
    var gateTimedOut: Bool { counts.withLock { $0.gateTimedOut } }

    init(inner: any MetalRenderSurface) {
        self.inner = inner
    }

    func open() {
        gate.signal()
    }

    func acquireDrawableFrame() -> MetalDrawableFrame? {
        counts.withLock { $0.acquisitions += 1 }
        entered.signal()
        // Bounded, so a regression fails the test instead of hanging it. The
        // bound is not the measurement: see `gateTimedOut`.
        if gate.wait(timeout: .now() + 10) != .success {
            counts.withLock { $0.gateTimedOut = true }
        }
        return inner.acquireDrawableFrame()
    }
}

/// A layer view that hands the renderer the gated surface.
@MainActor
private final class GatedTarget: MetalRenderTarget {
    let layerView: TerminalMetalLayerView
    let surface: GatedSurface

    init(layerView: TerminalMetalLayerView) throws {
        self.layerView = layerView
        surface = GatedSurface(inner: try #require(layerView.detachedRenderSurface))
    }

    var renderDevice: MTLDevice? {
        get { layerView.renderDevice }
        set { layerView.renderDevice = newValue }
    }
    var renderPixelFormat: MTLPixelFormat { layerView.renderPixelFormat }
    var renderDrawableSize: CGSize {
        get { layerView.renderDrawableSize }
        set { layerView.renderDrawableSize = newValue }
    }
    var renderBounds: CGRect { layerView.renderBounds }
    var renderContentsScale: CGFloat {
        get { layerView.renderContentsScale }
        set { layerView.renderContentsScale = newValue }
    }
    var renderGeometry: MetalSurfaceGeometry { layerView.renderGeometry }
    var detachedRenderSurface: (any MetalRenderSurface)? { surface }
    func acquireDrawableFrame() -> MetalDrawableFrame? { layerView.acquireDrawableFrame() }
    var needsExternalDrawCall: Bool { true }
    func requestDisplay() {}
}

@Suite("RenderDomainDrawableWait")
@MainActor
struct RenderDomainDrawableWaitTests {
    @Test func mainThreadUsesDoNotWaitForTheRenderLoopsDrawable() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 120))
        view.feed(text: "hello")
        let layerView = TerminalMetalLayerView(frame: view.bounds)
        layerView.renderDevice = device
        let target = try GatedTarget(layerView: layerView)
        target.renderContentsScale = 1
        target.renderDrawableSize = view.bounds.size
        let renderer = try MetalTerminalRenderer(target: target)
        renderer.waitForCompletionAfterCommit = true
        let owner = view.renderOwner
        owner.installMetalRenderer(renderer, needsExternalDraw: true)
        defer { _ = owner.removeMetalRenderer() }
        #expect(owner.refreshMetalSnapshot(viewState: FrameViewState(view: view)))

        let rendered = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            owner.renderMetal()
            rendered.signal()
        }
        // The render loop now waits for a drawable.
        #expect(target.surface.entered.wait(timeout: .now() + 5) == .success)

        owner.resetMetalCursorBlinkAfterInput()
        _ = owner.completedMetalRenders
        _ = owner.metalProfileCounters
        #expect(owner.hasMetalRenderer)
        #expect(owner.metalNeedsExternalDraw)
        _ = view.diagnostics

        // No wall-clock limit: if those calls had waited for the render
        // domain, they returned only after the gate gave up.
        target.surface.open()
        #expect(rendered.wait(timeout: .now() + 15) == .success)
        #expect(!target.surface.gateTimedOut,
                "the main thread waited for the render loop's drawable")
        // The drawable acquired outside the render domain is the one drawn.
        #expect(owner.completedMetalRenders == 1)
    }

    /// A frame that cannot draw must not wait in `nextDrawable()` for a
    /// drawable it would discard.
    @Test func noDrawableIsRequestedForAFrameThatCannotDraw() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 120))
        view.feed(text: "hello")
        let layerView = TerminalMetalLayerView(frame: view.bounds)
        layerView.renderDevice = device
        let target = try GatedTarget(layerView: layerView)
        target.renderContentsScale = 1
        target.renderDrawableSize = view.bounds.size
        target.surface.open()
        let renderer = try MetalTerminalRenderer(target: target)
        renderer.waitForCompletionAfterCommit = true
        let owner = view.renderOwner
        owner.installMetalRenderer(renderer, needsExternalDraw: true)
        defer { _ = owner.removeMetalRenderer() }

        // No snapshot is prepared.
        owner.renderMetal()
        #expect(target.surface.acquisitions == 0)
        #expect(owner.completedMetalRenders == 0)

        // With a snapshot, the same call draws.
        #expect(owner.refreshMetalSnapshot(viewState: FrameViewState(view: view)))
        owner.renderMetal()
        #expect(target.surface.acquisitions == 1)
        #expect(owner.completedMetalRenders == 1)
    }
}
#endif
