//
//  IOSRenderLoopTests.swift
//  SwiftTermTests
//
//  The iOS terminal view draws Metal frames into a CAMetalLayer it owns, on
//  the render loop, as macOS does (io-gaps.md G1, WO-F4). These pin what runs
//  where, the pause while nothing can see the view, and moving between
//  windows.
//

#if os(iOS) || os(visionOS)
import MetalKit
import UIKit
import Testing
@testable import SwiftTerm

@MainActor
@Suite(.serialized)
struct IOSRenderLoopTests {
    nonisolated static var metalIsUsable: Bool {
        MetalTerminalRenderer.shaderLibraryIsAvailable
    }

    private let frame = CGRect(x: 0, y: 0, width: 390, height: 300)

    private func makeWindow() -> UIWindow {
        let window = UIWindow(frame: frame)
        window.isHidden = false
        return window
    }

    private func makeWindowedView() -> (UIWindow, TerminalView) {
        let window = makeWindow()
        let view = TerminalView(frame: frame)
        window.addSubview(view)
        view.layoutIfNeeded()
        return (window, view)
    }

    private func close(_ view: TerminalView, _ window: UIWindow) {
        #expect(view.updateUiClosed())
        view.removeFromSuperview()
        window.isHidden = true
    }

    private func drainMainQueue() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async {
                continuation.resume()
            }
        }
    }

    /// Keeps the main thread busy, without turning its run loop, until
    /// `condition` holds or `timeout` passes. Anything that happens meanwhile
    /// happened on another thread.
    private func spinMainThread(timeout: TimeInterval = 2,
                                until condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
        }
        return condition()
    }

    @Test(.enabled(if: IOSRenderLoopTests.metalIsUsable))
    func layerSurfaceIsTheDefaultAndRunsTheLoop() throws {
        let (window, view) = makeWindowedView()
        defer { close(view, window) }

        try view.setUseMetal(true)

        #expect(view.usesMetalLayerSurface)
        #expect(view.metalView is TerminalMetalLayerView)
        #expect(view.isUsingRenderLoop)
    }

    /// The frame tick on main only captures the view state and signals the
    /// loop: the frame is prepared and submitted while main is still busy.
    @Test(.enabled(if: IOSRenderLoopTests.metalIsUsable))
    func framesAreDrawnWhileTheMainThreadIsBusy() throws {
        let (window, view) = makeWindowedView()
        defer { close(view, window) }
        try view.setUseMetal(true)
        view.feed(text: "drawn off the main thread\r\n")
        view.renderOwner.resetMetalCounters()

        view.frameTick()

        #expect(spinMainThread { view.renderOwner.completedMetalRenders > 0 })
    }

    /// The `MTKView` surface stays selectable, and it draws only when the main
    /// run loop turns: the same busy main thread gets no frame.
    @Test(.enabled(if: IOSRenderLoopTests.metalIsUsable))
    func mtkViewSurfaceDrawsOnlyFromTheMainRunLoop() throws {
        let (window, view) = makeWindowedView()
        defer { close(view, window) }
        try view.setUsesMetalLayerSurface(false)
        try view.setUseMetal(true)
        #expect(view.metalView is MTKView)
        #expect(!view.isUsingRenderLoop)
        view.feed(text: "drawn by the view system\r\n")
        view.renderOwner.resetMetalCounters()

        view.frameTick()

        #expect(!spinMainThread(timeout: 0.3) { view.renderOwner.completedMetalRenders > 0 })
    }

    /// Switching the surface while Metal runs rebuilds it in place and starts
    /// or stops the loop with it.
    @Test(.enabled(if: IOSRenderLoopTests.metalIsUsable))
    func switchingTheSurfaceRebuildsItInPlace() throws {
        let (window, view) = makeWindowedView()
        defer { close(view, window) }
        try view.setUseMetal(true)

        try view.setUsesMetalLayerSurface(false)
        #expect(view.isUsingMetalRenderer)
        #expect(view.metalView is MTKView)
        #expect(!view.isUsingRenderLoop)

        try view.setUsesMetalLayerSurface(true)
        #expect(view.metalView is TerminalMetalLayerView)
        #expect(view.isUsingRenderLoop)
        #expect(view.subviews.filter { $0 is MetalRenderTarget }.count == 1)
    }

    @Test(.enabled(if: IOSRenderLoopTests.metalIsUsable))
    func turningMetalOffStopsTheLoop() throws {
        let (window, view) = makeWindowedView()
        defer { close(view, window) }

        for _ in 0..<4 {
            try view.setUseMetal(true)
            #expect(view.isUsingRenderLoop)
            try view.setUseMetal(false)
            #expect(!view.isUsingMetalRenderer)
            #expect(!view.isUsingRenderLoop)
            #expect(view.metalView == nil)
        }
    }

    /// Leaving the window stops the loop; joining another starts it again,
    /// and frames reach the new window.
    @Test(.enabled(if: IOSRenderLoopTests.metalIsUsable))
    func movingToAnotherWindowRestartsTheLoop() throws {
        let (first, view) = makeWindowedView()
        let second = makeWindow()
        defer {
            close(view, second)
            first.isHidden = true
        }
        try view.setUseMetal(true)

        view.removeFromSuperview()
        #expect(!view.isUsingRenderLoop)

        second.addSubview(view)
        view.layoutIfNeeded()
        #expect(view.isUsingRenderLoop)
        view.feed(text: "in the second window\r\n")
        view.renderOwner.resetMetalCounters()
        view.frameTick()
        #expect(spinMainThread { view.renderOwner.completedMetalRenders > 0 })
    }

    /// The background notification pauses the loop and waits for the GPU
    /// before it returns, since iOS terminates an app that submits GPU work
    /// in the background. A frame asked for just before draws nothing, nor
    /// does output arriving later, until the app comes back.
    @Test(.enabled(if: IOSRenderLoopTests.metalIsUsable))
    func backgroundPausesFramesAndForegroundResumes() async throws {
        let (window, view) = makeWindowedView()
        defer { close(view, window) }
        try view.setUseMetal(true)
        let center = NotificationCenter.default

        for line in 0..<200 {
            view.feed(text: "before the background \(line)\r\n")
        }
        view.renderLoop?.signal()

        center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        #expect(view.frameDriver.isVisibilitySuspended)
        #expect(view.renderLoop?.isPaused == true)
        let rendersAtBackground = view.renderOwner.completedMetalRenders
        view.renderLoop?.resetCounters()

        for line in 0..<50 {
            view.feed(text: "while in the background \(line)\r\n")
        }
        await drainMainQueue()
        await drainMainQueue()
        try await Task.sleep(for: .milliseconds(100))
        #expect(view.renderLoop?.currentCounters.frames == 0)
        #expect(view.renderOwner.completedMetalRenders == rendersAtBackground)

        center.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        await drainMainQueue()
        #expect(!view.frameDriver.isVisibilitySuspended)
        #expect(spinMainThread { (view.renderLoop?.currentCounters.frames ?? 0) > 0 })
    }

    /// A resize reaches the screen with a drawable of the new size in the
    /// layout's Core Animation transaction. Drawn on the render loop instead,
    /// it is presented outside that transaction: the previous drawable is
    /// shown stretched to the new bounds, and a rotation waits for it.
    @Test(.enabled(if: IOSRenderLoopTests.metalIsUsable))
    func aResizeDrawsTheNewSizeDuringLayout() throws {
        let (window, view) = makeWindowedView()
        defer { close(view, window) }
        try view.setUseMetal(true)
        let surface = try #require(view.metalView as? TerminalMetalLayerView)
        view.layoutIfNeeded()
        let rendersBefore = view.renderOwner.completedMetalRenders

        view.frame.size = CGSize(width: 300, height: 390)
        view.layoutIfNeeded()

        #expect(view.renderOwner.completedMetalRenders == rendersBefore + 1)
        #expect(surface.bounds.size == view.bounds.size)
        #expect(surface.renderDrawableSize ==
                CGSize(width: 300 * surface.renderContentsScale, height: 390 * surface.renderContentsScale))
        #expect(surface.metalLayer.presentsWithTransaction == false)
    }

    /// A host can resize the view while the app is in the background. The
    /// layout must not draw then: the new size reaches the screen with the
    /// first frame after the app comes back.
    @Test(.enabled(if: IOSRenderLoopTests.metalIsUsable))
    func aResizeInTheBackgroundDrawsNothingUntilForeground() async throws {
        let (window, view) = makeWindowedView()
        defer { close(view, window) }
        try view.setUseMetal(true)
        view.layoutIfNeeded()
        let center = NotificationCenter.default
        center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        await drainMainQueue()
        #expect(view.frameDriver.isVisibilitySuspended)
        let rendersBefore = view.renderOwner.completedMetalRenders
        view.renderLoop?.resetCounters()

        view.frame.size = CGSize(width: 300, height: 390)
        view.layoutIfNeeded()
        await drainMainQueue()

        #expect(view.renderOwner.completedMetalRenders == rendersBefore)
        #expect(view.renderLoop?.currentCounters.frames == 0)

        center.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        await drainMainQueue()
        #expect(spinMainThread { (view.renderLoop?.currentCounters.frames ?? 0) > 0 })
    }

    /// The caret view leaves the hierarchy while the cursor is hidden, so a
    /// surface rebuilt then must still go below the caret and the progress bar.
    @Test(.enabled(if: IOSRenderLoopTests.metalIsUsable))
    func aSurfaceRebuiltWithTheCursorHiddenStaysBelowTheOverlays() throws {
        let (window, view) = makeWindowedView()
        defer { close(view, window) }
        view.feed(text: "\u{1b}[?25l")
        view.updateCursorPosition()
        #expect(view.caretView?.superview == nil)

        try view.setUseMetal(true)

        let surface = try #require(view.metalView)
        let bar = try #require(view.subviews.first { $0 is TerminalProgressBarView })
        #expect(view.subviews.first === surface)
        #expect(view.subviews.firstIndex(of: surface)! < view.subviews.firstIndex(of: bar)!)
    }

    /// Out of a window the loop is stopped, and an immediate frame request
    /// falls back to a tick on main, which must not draw while hidden.
    @Test(.enabled(if: IOSRenderLoopTests.metalIsUsable))
    func anImmediateFrameOutOfAWindowDrawsNothing() async throws {
        let (window, view) = makeWindowedView()
        defer { close(view, window) }
        try view.setUseMetal(true)
        view.removeFromSuperview()
        #expect(view.frameDriver.isVisibilitySuspended)
        #expect(view.renderOwner.waitForMetalIdle())
        let rendersBefore = view.renderOwner.completedMetalRenders

        view.feed(text: "while detached\r\n")
        view.requestImmediateFrame()
        await drainMainQueue()
        await drainMainQueue()
        #expect(view.renderOwner.waitForMetalIdle())

        #expect(view.renderOwner.completedMetalRenders == rendersBefore)
        window.addSubview(view)
    }

    /// `MTKView` asks for draws from UIKit's display cycle, which can run in
    /// the background; those must not reach the GPU.
    @Test(.enabled(if: IOSRenderLoopTests.metalIsUsable))
    func mtkViewDrawsNothingInTheBackground() async throws {
        let (window, view) = makeWindowedView()
        defer { close(view, window) }
        try view.setUseMetal(true)
        try view.setUsesMetalLayerSurface(false)
        let mtkView = try #require(view.metalView as? MTKView)
        let center = NotificationCenter.default
        center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        let rendersBefore = view.renderOwner.completedMetalRenders

        mtkView.draw()
        #expect(view.renderOwner.waitForMetalIdle())

        #expect(view.renderOwner.completedMetalRenders == rendersBefore)

        center.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        await drainMainQueue()
        var drawn = false
        for _ in 0..<200 where !drawn {
            try await Task.sleep(for: .milliseconds(10))
            drawn = view.renderOwner.completedMetalRenders > rendersBefore
        }
        #expect(drawn)
    }

    /// The render loop can draw before the surface's first layout, so the
    /// drawable must be at the host's scale from the start.
    @Test(.enabled(if: IOSRenderLoopTests.metalIsUsable))
    func theLayerDrawableStartsAtTheHostScale() throws {
        let (window, view) = makeWindowedView()
        defer { close(view, window) }
        try view.setUseMetal(true)
        let surface = try #require(view.metalView as? TerminalMetalLayerView)
        let scale = view.backingScaleFactor()

        #expect(surface.renderContentsScale == scale)
        #expect(surface.renderDrawableSize ==
                CGSize(width: surface.bounds.width * scale, height: surface.bounds.height * scale))
    }

    @Test(.enabled(if: IOSRenderLoopTests.metalIsUsable))
    func aLayoutWithoutResizeLeavesTheFrameToTheLoop() throws {
        let (window, view) = makeWindowedView()
        defer { close(view, window) }
        try view.setUseMetal(true)
        view.layoutIfNeeded()
        let rendersBefore = view.renderOwner.completedMetalRenders

        view.setNeedsLayout()
        view.layoutIfNeeded()

        #expect(view.renderOwner.completedMetalRenders == rendersBefore)
    }

    /// A rotation or the keyboard resizes the layer without changing its
    /// scale, and the drawable has to follow, at the scale the host draws at.
    @Test func layerDrawableFollowsResizeAtTheHostScale() {
        let window = makeWindow()
        defer { window.isHidden = true }
        let surface = TerminalMetalLayerView(frame: CGRect(x: 0, y: 0, width: 100, height: 50))
        surface.hostContentsScale = 2
        window.addSubview(surface)
        surface.layoutIfNeeded()
        #expect(surface.metalLayer.contentsScale == 2)
        #expect(surface.renderDrawableSize == CGSize(width: 200, height: 100))
        #expect(surface.renderGeometry.drawableSize == CGSize(width: 200, height: 100))

        surface.frame = CGRect(x: 0, y: 0, width: 300, height: 80)
        surface.layoutIfNeeded()
        #expect(surface.renderDrawableSize == CGSize(width: 600, height: 160))
        #expect(surface.renderGeometry.bounds.size == CGSize(width: 300, height: 80))
    }

    private final class RecordingDelegate: TerminalViewDelegate {
        var rangeChangedCount = 0
        var scrolledCount = 0
        var sizeChangedCount = 0

        func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) { sizeChangedCount += 1 }
        func setTerminalTitle(source: TerminalView, title: String) {}
        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
        func send(source: TerminalView, data: ArraySlice<UInt8>) {}
        func scrolled(source: TerminalView, position: Double) { scrolledCount += 1 }
        func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
        func bell(source: TerminalView) {}
        func clipboardCopy(source: TerminalView, content: Data) {}
        func clipboardRead(source: TerminalView) -> Data? { nil }
        func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
        func rangeChanged(source: TerminalView, startY: Int, endY: Int) { rangeChangedCount += 1 }
    }

    /// Closing the view right after a resize must drop the resize frame's
    /// deferred side effects rather than calling the delegate after shutdown.
    @Test(.enabled(if: IOSRenderLoopTests.metalIsUsable))
    func closingAfterAResizeDropsDeferredSideEffects() async throws {
        let (window, view) = makeWindowedView()
        defer {
            _ = view.updateUiClosed()
            view.removeFromSuperview()
            window.isHidden = true
        }
        try view.setUseMetal(true)
        view.notifyUpdateChanges = true
        let delegate = RecordingDelegate()
        view.terminalDelegate = delegate
        view.layoutIfNeeded()
        for i in 0..<40 {
            view.feed(text: "line \(i)\r\n")
        }
        delegate.rangeChangedCount = 0
        delegate.scrolledCount = 0
        delegate.sizeChangedCount = 0

        view.frame.size = CGSize(width: 300, height: 390)
        view.layoutIfNeeded()
        #expect(delegate.sizeChangedCount == 1)
        #expect(view.updateUiClosed())

        await drainMainQueue()
        await drainMainQueue()
        #expect(delegate.sizeChangedCount == 1)
        #expect(delegate.rangeChangedCount == 0)
        #expect(delegate.scrolledCount == 0)
    }

    /// Same renderer, same snapshot: the two surfaces must produce the same
    /// pixels, and something other than the background.
    @Test(.enabled(if: IOSRenderLoopTests.metalIsUsable))
    func layerAndMTKViewSurfacesDrawTheSamePixels() {
        let result = TerminalView.compareMetalSurfaces()
        #expect(result.unavailableReason == nil)
        #expect(result.nonUniformPixels > 0)
        #expect(result.differingPixels == 0)
    }
}
#endif
