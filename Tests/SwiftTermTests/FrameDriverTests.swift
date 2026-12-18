#if os(macOS)
import AppKit
import Foundation
import Testing

@testable import SwiftTerm

private final class ScrollRecordingDelegate: TerminalViewDelegate {
    var positions: [Double] = []

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func send(source: TerminalView, data: ArraySlice<UInt8>) {}
    func scrolled(source: TerminalView, position: Double) { positions.append(position) }
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    func requestOpenLink(source: TerminalView, link: String, params: [String : String]) {}
}

@MainActor
struct FrameDriverTests {
    private func requireSendable<T: Sendable>(_ type: T.Type) {}

    private func drainMainQueue() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async {
                continuation.resume()
            }
        }
    }

    @Test func producerSignalIsCheckedSendable() {
        requireSendable(FrameDriverSignal.self)
    }

    @Test func eventsPublishedBeforeConfigurationAreDelivered() async {
        let dirtySignal = FrameDriverSignal()
        let shutdownSignal = FrameDriverSignal()
        let dirtyDeliveries = Locked(0)
        let shutdownDeliveries = Locked(0)

        dirtySignal.markDirty()
        shutdownSignal.requestShutdown()
        dirtySignal.configure { dirtyDeliveries.withLock { $0 += 1 } }
        shutdownSignal.configure { shutdownDeliveries.withLock { $0 += 1 } }
        await drainMainQueue()

        #expect(dirtyDeliveries.withLock { $0 } == 1)
        #expect(shutdownDeliveries.withLock { $0 } == 1)
    }

    @Test func backgroundDirtyFloodPublishesOneFrame() async {
        let source = ManualTickSource()
        let driver = FrameDriver(tickSource: source)
        let signal = driver.signal
        var tickCount = 0
        driver.onTick = { tickCount += 1 }

        await Task.detached {
            for _ in 0..<1_000 {
                signal.markDirty()
            }
        }.value
        await drainMainQueue()

        #expect(tickCount == 1)
        #expect(source.startCount == 1)
        driver.shutdown()
    }

    @Test func backgroundImmediateRequestsCoalesce() async {
        let source = ManualTickSource()
        let driver = FrameDriver(tickSource: source)
        let signal = driver.signal
        var tickCount = 0
        driver.onTick = { tickCount += 1 }

        // Keep the main actor occupied until the producer queue publishes the
        // full burst. Awaiting a producer task lets the main actor consume
        // events during the burst, so the result depends on scheduler timing.
        let producerQueue = DispatchQueue(
            label: "swiftterm-frame-driver-immediate-producer-test")
        producerQueue.sync {
            for _ in 0..<100 {
                signal.requestImmediateTick()
            }
        }
        #expect(tickCount == 0)
        await drainMainQueue()

        #expect(tickCount == 1)
        #expect(source.startCount == 1)
        driver.shutdown()
    }

    @Test func backgroundShutdownRejectsLaterDirtyWork() async {
        let source = ManualTickSource()
        let driver = FrameDriver(tickSource: source)
        let signal = driver.signal
        var tickCount = 0
        driver.onTick = { tickCount += 1 }

        signal.markDirty()
        await drainMainQueue()
        #expect(tickCount == 1)

        await Task.detached {
            signal.requestShutdown()
            signal.markDirty()
            signal.requestImmediateTick()
        }.value
        await drainMainQueue()
        source.tick()

        #expect(tickCount == 1)
        #expect(!source.isRunning)
    }

    @Test func markDirtyFloodConsumesOnePendingTick() async {
        let source = ManualTickSource()
        let driver = FrameDriver(tickSource: source)
        var tickCount = 0
        driver.onTick = { tickCount += 1 }

        for _ in 0..<1_000 {
            driver.markDirty()
        }
        await drainMainQueue()

        #expect(source.isRunning)
        #expect(source.startCount == 1)
        source.tick()
        source.tick()
        #expect(tickCount == 1)
        driver.invalidate()
    }

    @Test func idlePauseAndDirtyResume() async {
        let source = ManualTickSource()
        let driver = FrameDriver(tickSource: source)
        var tickCount = 0
        driver.onTick = { tickCount += 1 }

        driver.markDirty()
        await drainMainQueue()
        source.tick()
        for _ in 0..<FrameDriver.idleTickLimit {
            source.tick()
        }

        #expect(!source.isRunning)
        #expect(source.stopCount == 1)
        driver.markDirty()
        await drainMainQueue()
        #expect(source.isRunning)
        #expect(source.startCount == 2)
        source.tick()
        #expect(tickCount == 2)
        driver.invalidate()
    }

    @Test func immediateTickRequestsCoalesce() async {
        let source = ManualTickSource()
        let driver = FrameDriver(tickSource: source)
        var tickCount = 0
        driver.onTick = { tickCount += 1 }

        for _ in 0..<100 {
            driver.requestImmediateTick()
        }
        #expect(tickCount == 0)
        await drainMainQueue()

        #expect(tickCount == 1)
        #expect(source.startCount == 1)
        driver.invalidate()
    }

    /// io-gaps.md G4, WO-C6: the first frame after idle must not wait for the
    /// next vsync. Marking dirty while paused starts the link *and* ticks.
    @Test func markDirtyWhilePausedTicksImmediately() async {
        let source = ManualTickSource()
        let driver = FrameDriver(tickSource: source)
        var tickCount = 0
        driver.onTick = { tickCount += 1 }

        driver.markDirty()
        await drainMainQueue()

        // The tick came from the resume block, not from the tick source: no
        // one has called source.tick() yet.
        #expect(tickCount == 1)
        #expect(source.isRunning)

        // And the link is then driven normally.
        driver.markDirty()
        source.tick()
        #expect(tickCount == 2)
        driver.invalidate()
    }

    @Test func markDirtyWhileRunningWaitsForDisplayTick() async {
        let source = ManualTickSource()
        let driver = FrameDriver(tickSource: source)
        var tickCount = 0
        var now: UInt64 = 1_000_000_000
        driver.nowUptimeNs = { now }
        driver.onTick = { tickCount += 1 }

        driver.markDirty()
        await drainMainQueue()
        #expect(tickCount == 1)
        #expect(source.isRunning)

        now += 20_000_000
        driver.markDirty()
        await drainMainQueue()
        #expect(tickCount == 1)

        source.tick()
        #expect(tickCount == 2)
        driver.shutdown()
    }

    /// A running tick source consumes pending events at its next tick, so a
    /// dirty mark then publishes no main-actor task. Stopping it delivers a
    /// mark recorded since its last tick, and only then.
    @Test func dirtyMarksWhileTheLinkRunsPublishNoTask() async {
        let signal = FrameDriverSignal()
        let deliveries = Locked(0)
        signal.configure { deliveries.withLock { $0 += 1 } }

        signal.setLinkRunning(true)
        signal.setLinkRunning(false)
        await drainMainQueue()
        #expect(deliveries.withLock { $0 } == 0)

        signal.setLinkRunning(true)
        await Task.detached {
            for _ in 0..<1_000 {
                signal.markDirty()
            }
        }.value
        await drainMainQueue()
        #expect(deliveries.withLock { $0 } == 0)

        signal.setLinkRunning(false)
        await drainMainQueue()
        #expect(deliveries.withLock { $0 } == 1)
    }

    /// Only a dirty mark can wait for the running source's tick: an immediate
    /// tick and shutdown still publish their delivery.
    @Test func immediateTicksAndShutdownStillPublishWhileTheLinkRuns() async {
        let immediateSignal = FrameDriverSignal()
        let shutdownSignal = FrameDriverSignal()
        let immediateDeliveries = Locked(0)
        let shutdownDeliveries = Locked(0)
        immediateSignal.configure { immediateDeliveries.withLock { $0 += 1 } }
        shutdownSignal.configure { shutdownDeliveries.withLock { $0 += 1 } }
        immediateSignal.setLinkRunning(true)
        shutdownSignal.setLinkRunning(true)

        await Task.detached {
            immediateSignal.requestImmediateTick()
            shutdownSignal.requestShutdown()
        }.value
        await drainMainQueue()

        #expect(immediateDeliveries.withLock { $0 } == 1)
        #expect(shutdownDeliveries.withLock { $0 } == 1)
    }

    /// A pty flood into a running driver costs the main actor no task per
    /// batch: the tick draws what the marks recorded. Once the source idles
    /// out, the next mark hops to main again to resume it.
    @Test func runningSourceConsumesAFloodWithoutDeliveries() async {
        let source = ManualTickSource()
        let driver = FrameDriver(tickSource: source)
        let signal = driver.signal
        var tickCount = 0
        var now: UInt64 = 1_000_000_000
        driver.nowUptimeNs = { now }
        driver.onTick = { tickCount += 1 }

        driver.markDirty()
        await drainMainQueue()
        #expect(tickCount == 1)
        #expect(source.isRunning)
        let deliveriesWhileIdle = driver.currentCounters.deliveries

        await Task.detached {
            for _ in 0..<1_000 {
                signal.markDirty()
            }
        }.value
        await drainMainQueue()
        #expect(driver.currentCounters.deliveries == deliveriesWhileIdle)
        #expect(tickCount == 1)

        source.tick()
        #expect(tickCount == 2)

        // An immediate tick does not wait for the source.
        await Task.detached { signal.requestImmediateTick() }.value
        await drainMainQueue()
        #expect(tickCount == 3)
        #expect(driver.currentCounters.deliveries == deliveriesWhileIdle + 1)

        for _ in 0..<FrameDriver.idleTickLimit { source.tick() }
        #expect(!source.isRunning)

        now += 20_000_000
        await Task.detached { signal.markDirty() }.value
        await drainMainQueue()
        #expect(driver.currentCounters.deliveries == deliveriesWhileIdle + 2)
        #expect(source.isRunning)
        #expect(tickCount == 4)
        driver.shutdown()
    }

    /// A view update waits for the running source like a dirty mark: a flood
    /// of them publishes no task, and stopping the source delivers them once.
    @Test func viewUpdatesWhileTheLinkRunsPublishNoTask() async {
        let signal = FrameDriverSignal()
        let deliveries = Locked(0)
        signal.configure { deliveries.withLock { $0 += 1 } }

        signal.setLinkRunning(true)
        await Task.detached {
            for _ in 0..<1_000 {
                signal.requestViewUpdate()
            }
        }.value
        await drainMainQueue()
        #expect(deliveries.withLock { $0 } == 0)

        signal.setLinkRunning(false)
        await drainMainQueue()
        #expect(deliveries.withLock { $0 } == 1)
    }

    /// The tick that consumes a view update applies it once, before it draws.
    @Test func runningSourceAppliesViewUpdatesBeforeItDraws() async {
        let source = ManualTickSource()
        let driver = FrameDriver(tickSource: source)
        let signal = driver.signal
        var calls: [String] = []
        driver.onViewUpdate = { calls.append("update") }
        driver.onTick = { calls.append("tick") }

        driver.markDirty()
        await drainMainQueue()
        #expect(calls == ["tick"])
        #expect(source.isRunning)
        let deliveries = driver.currentCounters.deliveries

        await Task.detached {
            for _ in 0..<1_000 {
                signal.requestViewUpdate()
            }
        }.value
        await drainMainQueue()
        #expect(driver.currentCounters.deliveries == deliveries)
        #expect(calls == ["tick"])

        source.tick()
        #expect(calls == ["tick", "update", "tick"])
        driver.shutdown()
    }

    /// A suspended driver draws nothing, but still applies view updates: the
    /// delegate learns of a scroll while its terminal is hidden.
    @Test func suspendedDriverStillAppliesViewUpdates() async {
        let source = ManualTickSource()
        let driver = FrameDriver(tickSource: source)
        var updates = 0
        var tickCount = 0
        driver.onViewUpdate = { updates += 1 }
        driver.onTick = { tickCount += 1 }

        driver.setVisibilityOnMain(visible: false)
        await Task.detached { [signal = driver.signal] in
            signal.requestViewUpdate()
        }.value
        await drainMainQueue()
        #expect(updates == 1)
        #expect(tickCount == 0)
        #expect(!source.isRunning)
        driver.shutdown()
    }

    /// A program that wraps every frame in synchronized output ends it
    /// thousands of times a second. Each end, and each cursor style change,
    /// used to queue its own main-queue block; with the main thread asleep
    /// each block cost a run-loop wakeup inside the parse lock. They now
    /// reach the view through the frame signal, once, with the latest values.
    @Test func synchronizedOutputEndsAndCursorStylesHopToMainOnce() async {
        let view = TerminalView(
            frame: .zero,
            font: nil,
            options: TerminalOptions(cols: 20, rows: 4, scrollback: 20))
        let delegate = ScrollRecordingDelegate()
        view.terminalDelegate = delegate
        await drainMainQueue()
        let hops = view.diagnostics.mainHops
        delegate.positions = []

        var text = ""
        for line in 0..<100 {
            text += "\u{1b}[?2026h\u{1b}[\(line % 2 == 0 ? 2 : 6) qline \(line)\r\n\u{1b}[?2026l"
        }
        text += "\u{1b}[4 q"
        view.feed(text: text)
        await drainMainQueue()

        #expect(view.diagnostics.mainHops == hops)
        #expect(delegate.positions == [1])
        #expect(view.caretView.style == .steadyUnderline)
        view.frameDriver.shutdown()
    }

    /// The Kitty animation timer runs on a background queue while the
    /// terminal is idle. When it moves an animation to a new frame, the view
    /// must wake its frame driver, or the new frame stays invisible until an
    /// unrelated redraw.
    @Test func kittyAnimationTimerWakesTheFrameDriver() async throws {
        let view = TerminalView(
            frame: .zero,
            font: nil,
            options: TerminalOptions(cols: 20, rows: 4, scrollback: 20))
        let terminal = try #require(view.terminal)
        func kitty(_ control: String, _ payload: [UInt8] = []) -> String {
            "\u{1b}_G\(control);\(Data(payload).base64EncodedString())\u{1b}\\"
        }
        // The 60 s gaps keep the real timer out of this test.
        view.feed(text: kitty("a=T,f=32,s=1,v=1,i=1,c=1,r=1,C=1,q=2", [230, 50, 50, 255])
            + kitty("a=f,f=32,s=1,v=1,i=1,z=60000,X=1,q=2", [50, 120, 240, 255])
            + kitty("a=a,i=1,r=1,z=60000,q=2")
            + kitty("a=a,i=1,s=3,v=1,q=2"))
        await drainMainQueue()
        view.frameDriver.resetCounters()

        let serial = terminal.terminalLock.withLock { terminal.kittyAnimationTimerSerial }
        let afterGap = TerminalEventTime.now().uptimeNanoseconds + 61_000_000_000
        func fireOnBackgroundQueue(serial: UInt64) async {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                DispatchQueue.global().async {
                    terminal.fireKittyAnimationTimer(serial: serial, monotonicNanoseconds: afterGap)
                    done.resume()
                }
            }
        }

        // A superseded timer does not change a frame and does not wake the driver.
        await fireOnBackgroundQueue(serial: serial &- 1)
        await drainMainQueue()
        #expect(view.frameDriver.currentCounters.deliveries == 0)

        // The current timer moves to frame 2 and wakes the driver one time.
        await fireOnBackgroundQueue(serial: serial)
        await drainMainQueue()
        #expect(view.frameDriver.currentCounters.deliveries == 1)

        // Stop the animation, so that no 60 s timer item stays on the queue.
        view.feed(text: kitty("a=a,i=1,s=1,q=2"))
        await drainMainQueue()
        view.frameDriver.shutdown()
    }

    /// Programs such as vim send OSC 112 (reset the cursor color) many times
    /// a second. Each OSC 12 and OSC 112 used to queue its own main-queue
    /// block. They now reach the view through the frame signal, once, with
    /// the latest color.
    @Test func cursorColorChangesHopToMainOnce() async {
        let view = TerminalView(
            frame: .zero,
            font: nil,
            options: TerminalOptions(cols: 20, rows: 4, scrollback: 20))
        await drainMainQueue()
        let hops = view.diagnostics.mainHops

        var text = ""
        for line in 0..<100 {
            text += "\u{1b}]12;#\(line % 2 == 0 ? "ff0000" : "00ff00")\u{07}line \(line)\r\n\u{1b}]112\u{07}"
        }
        text += "\u{1b}]12;#123456\u{07}"
        view.feed(text: text)
        await drainMainQueue()

        #expect(view.diagnostics.mainHops == hops)
        #expect(!view.cursorColorIsDefault)
        let expected = TTColor.make(color: Color(red: 0x1212, green: 0x3434, blue: 0x5656))
        #expect(view.caretView.caretColor == expected)

        view.feed(text: "\u{1b}]112\u{07}")
        await drainMainQueue()
        #expect(view.diagnostics.mainHops == hops)
        #expect(view.cursorColorIsDefault)
        #expect(view.caretView.caretColor == view.caretView.defaultCaretColor)
        view.frameDriver.shutdown()
    }

    /// A mark recorded while the source ran, and not yet ticked, must survive
    /// the source stopping for any reason. Hiding the terminal stops it without
    /// a tick; becoming visible again must draw that mark.
    @Test func markRecordedWhileRunningSurvivesSuspension() async {
        let source = ManualTickSource()
        let driver = FrameDriver(tickSource: source)
        var tickCount = 0
        var now: UInt64 = 1_000_000_000
        driver.nowUptimeNs = { now }
        driver.onTick = { tickCount += 1 }

        driver.markDirty()
        await drainMainQueue()
        #expect(tickCount == 1)
        #expect(source.isRunning)

        driver.markDirty()
        driver.setVisibilityOnMain(visible: false)
        #expect(!source.isRunning)
        await drainMainQueue()
        #expect(tickCount == 1)

        now += 20_000_000
        driver.setVisibilityOnMain(visible: true)
        #expect(source.isRunning)
        #expect(tickCount == 2)
        driver.shutdown()
    }

    /// The same for a view leaving its window, which is how a mobile view
    /// stops its source.
    @Test func markRecordedWhileRunningSurvivesWindowDetach() async {
        let source = ManualTickSource()
        let driver = FrameDriver(tickSource: source)
        var tickCount = 0
        var now: UInt64 = 1_000_000_000
        driver.nowUptimeNs = { now }
        driver.onTick = { tickCount += 1 }

        driver.markDirty()
        await drainMainQueue()
        #expect(tickCount == 1)

        driver.markDirty()
        driver.setWindowAttachedOnMain(false)
        #expect(!source.isRunning)
        await drainMainQueue()

        now += 20_000_000
        driver.setWindowAttachedOnMain(true)
        #expect(source.isRunning)
        #expect(tickCount == 2)
        driver.shutdown()
    }

    /// The resume tick is rate limited, so a producer that pauses and wakes the
    /// link repeatedly cannot drive frames faster than the display.
    @Test func resumeTicksAreRateLimited() async {
        let source = ManualTickSource()
        let driver = FrameDriver(tickSource: source)
        var tickCount = 0
        driver.onTick = { tickCount += 1 }
        // Frozen clock: the limit is what is under test, not the machine's
        // ability to run two statements inside 16 ms.
        driver.nowUptimeNs = { 1_000_000_000 }

        driver.markDirty()
        await drainMainQueue()
        #expect(tickCount == 1)

        // Idle the link out, then wake it again inside one frame period. The
        // resume runs, but the tick it would carry is suppressed.
        for _ in 0..<FrameDriver.idleTickLimit { source.tick() }
        #expect(!source.isRunning)

        driver.markDirty()
        await drainMainQueue()
        #expect(source.isRunning)
        #expect(tickCount == 1)

        // The frame still happens, at the display's cadence.
        source.tick()
        #expect(tickCount == 2)
        driver.invalidate()
    }

    /// io-gaps.md G8b: a terminal nobody can see produces no ticks. Covers
    /// occlusion, miniaturisation and application hiding alike — each of those
    /// notifications lands on the same decision.
    @Test func suspendedVisibilityStopsTicking() async {
        let source = ManualTickSource()
        let driver = FrameDriver(tickSource: source)
        var tickCount = 0
        driver.onTick = { tickCount += 1 }

        driver.markDirty()
        await drainMainQueue()
        #expect(tickCount == 1)
        #expect(source.isRunning)

        driver.setVisibilityOnMain(visible: false)
        #expect(driver.isVisibilitySuspended)
        #expect(!source.isRunning)

        // A flood while hidden must not restart the link.
        for _ in 0..<100 { driver.markDirty() }
        await drainMainQueue()
        #expect(!source.isRunning)
        #expect(tickCount == 1)

        driver.invalidate()
    }

    @Test func visibilitySuspensionCanBeDisabled() async {
        let source = ManualTickSource()
        let driver = FrameDriver(tickSource: source)
        var tickCount = 0
        driver.onTick = { tickCount += 1 }

        driver.setVisibilitySuspensionEnabledOnMain(false)
        driver.setVisibilityOnMain(visible: false)
        #expect(!driver.isVisibilitySuspended)

        driver.markDirty()
        await drainMainQueue()
        #expect(source.isRunning)
        #expect(tickCount == 1)

        driver.setVisibilitySuspensionEnabledOnMain(true)
        #expect(driver.isVisibilitySuspended)
        #expect(!source.isRunning)
        driver.invalidate()
    }

    /// Becoming visible again resumes, and the first tick draws the state that
    /// accumulated while hidden.
    @Test func becomingVisibleResumesAndDrawsCurrentState() async {
        let source = ManualTickSource()
        let driver = FrameDriver(tickSource: source)
        var tickCount = 0
        driver.onTick = { tickCount += 1 }

        driver.setVisibilityOnMain(visible: false)
        driver.markDirty()
        await drainMainQueue()
        #expect(tickCount == 0)

        driver.setVisibilityOnMain(visible: true)
        await drainMainQueue()
        #expect(source.isRunning)
        // One frame covers everything that changed while hidden: the driver
        // coalesces to a dirty flag, not a queue of pending frames.
        #expect(tickCount == 1)

        driver.invalidate()
    }

    /// Visible-again with nothing pending must not draw. Resume goes through
    /// the dirty flag rather than forcing a frame.
    @Test func becomingVisibleWithNothingDirtyDoesNotDraw() async {
        let source = ManualTickSource()
        let driver = FrameDriver(tickSource: source)
        var tickCount = 0
        driver.onTick = { tickCount += 1 }

        driver.setVisibilityOnMain(visible: false)
        driver.setVisibilityOnMain(visible: true)
        await drainMainQueue()

        #expect(tickCount == 0)
        #expect(!source.isRunning)
        driver.invalidate()
    }

    /// Window removal is reversible and combines with application visibility.
    /// Neither input can resume the driver while the other remains hidden.
    @Test func windowAttachmentCombinesWithApplicationVisibility() async {
        let source = ManualTickSource()
        let driver = FrameDriver(tickSource: source)
        var tickCount = 0
        driver.onTick = { tickCount += 1 }

        driver.setWindowAttachedOnMain(false)
        driver.markDirty()
        await drainMainQueue()
        #expect(driver.isVisibilitySuspended)
        #expect(!source.isRunning)
        #expect(tickCount == 0)

        driver.setVisibilityOnMain(visible: false)
        driver.setWindowAttachedOnMain(true)
        #expect(driver.isVisibilitySuspended)
        #expect(tickCount == 0)

        driver.setVisibilityOnMain(visible: true)
        #expect(!driver.isVisibilitySuspended)
        #expect(source.isRunning)
        #expect(tickCount == 1)

        driver.setWindowAttachedOnMain(false)
        #expect(!source.isRunning)
        driver.markDirty()
        await drainMainQueue()
        #expect(!source.isRunning)
        driver.setWindowAttachedOnMain(true)
        #expect(source.isRunning)
        source.tick()
        #expect(tickCount == 2)
        driver.invalidate()
    }

    @Test func visibilityCallbackUsesEffectiveSuspensionState() {
        let source = ManualTickSource()
        let driver = FrameDriver(tickSource: source)
        var values: [Bool] = []
        driver.onVisibilityChanged = { values.append($0) }

        driver.setVisibilityOnMain(visible: false)
        driver.setVisibilityOnMain(visible: false)
        driver.setVisibilityOnMain(visible: true)
        driver.setWindowAttachedOnMain(false)
        driver.setWindowAttachedOnMain(true)

        #expect(values == [false, true, false, true])
        driver.invalidate()
    }

    @Test func visibilityCallbackStillPublishesWhenSuspensionIsDisabled() {
        let source = ManualTickSource()
        let driver = FrameDriver(tickSource: source)
        var values: [Bool] = []
        driver.onVisibilityChanged = { values.append($0) }

        driver.setVisibilitySuspensionEnabledOnMain(false)
        driver.setVisibilityOnMain(visible: false)

        #expect(values == [false])
        #expect(!driver.isVisibilitySuspended)
        driver.invalidate()
    }

    @Test func noTickAfterInvalidate() async {
        let source = ManualTickSource()
        let driver = FrameDriver(tickSource: source)
        var tickCount = 0
        driver.onTick = { tickCount += 1 }

        driver.invalidate()
        driver.markDirty()
        driver.requestImmediateTick()
        await drainMainQueue()
        source.tick()

        #expect(tickCount == 0)
        #expect(!source.isRunning)
    }

    /// The feed path wraps the parse of a chunk in a hold. Starting the hold
    /// wakes a paused driver early so the tick source starts while parsing runs,
    /// without drawing prematurely. What the parse marks on the way then reaches
    /// the driver once at `endHoldAndMarkDirty()`: one immediate frame, and
    /// nothing left for the link's first tick.
    @Test func marksDuringAHoldReachThePausedDriverOnce() async {
        let source = ManualTickSource()
        let driver = FrameDriver(tickSource: source)
        let signal = driver.signal
        var frames = 0
        var viewUpdates = 0
        driver.onTick = { frames += 1 }
        driver.onViewUpdate = { viewUpdates += 1 }

        signal.beginHold()
        signal.markDirty()          // a scroll
        signal.requestViewUpdate()  // the end of a synchronized update
        await drainMainQueue()
        #expect(frames == 0)
        #expect(viewUpdates == 0)
        #expect(source.isRunning)

        // A tick that arrives before the parse finishes does not draw early.
        source.tick()
        #expect(frames == 0)

        signal.endHoldAndMarkDirty()
        await drainMainQueue()
        #expect(frames == 1)
        #expect(viewUpdates == 1)
        #expect(source.isRunning)

        source.tick()
        #expect(frames == 1)
        driver.shutdown()
    }

    /// When a short parse (such as a keystroke echo) finishes before the
    /// early-resume task reaches the main actor, the dirty mark coalesces into
    /// that single delivery and draws immediately.
    @Test func fastParseCoalescesIntoEarlyResumeDelivery() async {
        let source = ManualTickSource()
        let driver = FrameDriver(tickSource: source)
        let signal = driver.signal
        var frames = 0
        var viewUpdates = 0
        driver.onTick = { frames += 1 }
        driver.onViewUpdate = { viewUpdates += 1 }

        signal.withDirtyHold {
            signal.markDirty()
            signal.requestViewUpdate()
        }
        await drainMainQueue()

        #expect(driver.currentCounters.deliveries == 1)
        #expect(frames == 1)
        #expect(viewUpdates == 1)
        #expect(source.isRunning)

        source.tick()
        #expect(frames == 1)
        driver.shutdown()
    }

    /// Two concurrent feed threads whose holds always overlap must still wake
    /// a paused driver as soon as any hold finishes, instead of waiting for
    /// `holds` to reach zero.
    @Test func overlappingHoldsStillWakePausedDriver() async {
        let source = ManualTickSource()
        let driver = FrameDriver(tickSource: source)
        let signal = driver.signal
        var frames = 0
        driver.onTick = { frames += 1 }

        // Thread A and Thread B both enter holds while paused.
        signal.beginHold()
        signal.beginHold()
        await drainMainQueue()
        #expect(frames == 0)
        #expect(source.isRunning)

        // Thread A finishes while Thread B is still parsing (`holds` drops 2 -> 1).
        signal.endHoldAndMarkDirty()
        await drainMainQueue()
        #expect(frames == 1)

        // Thread B finishes; the running link draws on its next tick.
        signal.endHoldAndMarkDirty()
        await drainMainQueue()
        #expect(frames == 1)
        source.tick()
        #expect(frames == 2)
        driver.shutdown()
    }

    /// A hold does not keep back an immediate tick, and marks made while the
    /// link runs still wait for its tick.
    @Test func holdKeepsBackOnlyWhatCanWait() async {
        let source = ManualTickSource()
        let driver = FrameDriver(tickSource: source)
        let signal = driver.signal
        var frames = 0
        driver.onTick = { frames += 1 }

        signal.beginHold()
        signal.requestImmediateTick()
        await drainMainQueue()
        #expect(frames == 1)

        signal.markDirty()
        signal.endHoldAndMarkDirty()
        await drainMainQueue()
        #expect(frames == 1)
        source.tick()
        #expect(frames == 2)
        driver.shutdown()
    }

    /// A view whose frames come from a manual tick source, and their count.
    private func manuallyTickedView() -> (TerminalView, ManualTickSource, FrameDriver, Locked<Int>) {
        let view = TerminalView(
            frame: .zero,
            font: nil,
            options: TerminalOptions(cols: 20, rows: 4, scrollback: 20))
        view.frameDriver.invalidate()
        let source = ManualTickSource()
        let driver = FrameDriver(tickSource: source)
        let frames = Locked(0)
        driver.onTick = { [weak view] in
            frames.withLock { $0 += 1 }
            view?.frameTick()
        }
        driver.onViewUpdate = { [weak view] in
            view?.applyPendingViewUpdates()
        }
        view.frameDriver = driver
        return (view, source, driver, frames)
    }

    /// Feeds `text`, marks the driver as the feed path marks the view's own,
    /// and runs the display link for a few ticks.
    private func feedAndTick(_ text: String, _ view: TerminalView, _ source: ManualTickSource,
                             _ driver: FrameDriver) async {
        view.feed(text: text)
        driver.markDirty()
        await drainMainQueue()
        for _ in 0..<4 {
            source.tick()
            await drainMainQueue()
        }
    }

    /// The view's `NSScroller` subview.
    private func scroller(in view: TerminalView) throws -> NSScroller {
        try #require(view.subviews.compactMap { $0 as? NSScroller }.first)
    }

    /// Output that scrolls draws once. The frame that drew the scroll used to
    /// call `updateScroller()` from its side effects, which marks the driver
    /// dirty: a second frame, with nothing new on it, for every scroll.
    @Test func scrolledOutputDrawsOneFrame() async throws {
        let (view, source, driver, frames) = manuallyTickedView()
        let scroller = try scroller(in: view)
        await feedAndTick("one\r\ntwo\r\nthree\r\nfour", view, source, driver)
        #expect(!scroller.isEnabled)
        frames.withLock { $0 = 0 }

        await feedAndTick("\r\nfive", view, source, driver)

        #expect(frames.withLock { $0 } == 1)
        #expect(scroller.isEnabled)
        driver.invalidate()
    }

    /// A synchronized update draws once. Its end used to call
    /// `updateScroller()` from the view update, with the same second frame.
    @Test func synchronizedUpdateDrawsOneFrame() async throws {
        let (view, source, driver, frames) = manuallyTickedView()
        let scroller = try scroller(in: view)
        await feedAndTick("one\r\ntwo\r\nthree\r\nfour", view, source, driver)
        #expect(!scroller.isEnabled)
        frames.withLock { $0 = 0 }

        view.feed(text: "\u{1b}[?2026h\r\nfive\u{1b}[?2026l")
        driver.signal.requestViewUpdate()
        await drainMainQueue()
        for _ in 0..<4 {
            source.tick()
            await drainMainQueue()
        }

        #expect(frames.withLock { $0 } == 1)
        #expect(scroller.isEnabled)
        driver.invalidate()
    }

    /// A live-resize queued size change draws once and updates the scroller
    /// on that frame rather than triggering a follow-up frame via `updateScroller()`.
    @Test func queuedResizeDrawsOneFrame() async throws {
        let (view, source, driver, frames) = manuallyTickedView()
        let scroller = try scroller(in: view)
        await feedAndTick("one\r\ntwo\r\nthree\r\nfour\r\nfive", view, source, driver)
        frames.withLock { $0 = 0 }

        let targetSize = CGSize(
            width: view.cellDimension.width * 24,
            height: view.cellDimension.height * 6)
        view.queueSizeChange(newSize: targetSize)
        await drainMainQueue()
        for _ in 0..<4 {
            source.tick()
            await drainMainQueue()
        }

        #expect(frames.withLock { $0 } == 1)
        #expect(!scroller.isEnabled)
        driver.invalidate()
    }

    /// Switching to the alternate buffer updates the scroller on the frame
    /// that draws the buffer switch instead of scheduling a second frame.
    @Test func alternateBufferSwitchDrawsOneFrame() async throws {
        let (view, source, driver, frames) = manuallyTickedView()
        let scroller = try scroller(in: view)
        await feedAndTick("one\r\ntwo\r\nthree\r\nfour\r\nfive", view, source, driver)
        #expect(scroller.isEnabled)
        frames.withLock { $0 = 0 }

        await feedAndTick("\u{1b}[?1049h", view, source, driver)

        #expect(frames.withLock { $0 } == 1)
        #expect(!scroller.isEnabled)
        driver.invalidate()
    }

    /// When `drawFrameOnUnhide` defers side effects for a resize and a newer
    /// `frameTick` resizes again before that task runs, the deferred task must
    /// not overwrite the scroller with the superseded size's state.
    @Test func deferredUnhideSideEffectsKeepCurrentScrollerState() async throws {
        let (view, source, driver, _) = manuallyTickedView()
        let scroller = try scroller(in: view)
        await feedAndTick("one\r\ntwo\r\nthree\r\nfour\r\nfive", view, source, driver)
        #expect(scroller.isEnabled)

        // Step 1: Unhiding applies queued size A (3 rows, scroller enabled)
        // and schedules its side effects on a later main-actor turn.
        let sizeA = CGSize(
            width: view.cellDimension.width * 20,
            height: view.cellDimension.height * 3)
        view.queueSizeChange(newSize: sizeA)
        view.drawFrameOnUnhide()

        // Step 2: Before that deferred Task runs, a newer frame applies size B
        // (6 rows, all 5 lines fit so scroller is disabled) immediately.
        let sizeB = CGSize(
            width: view.cellDimension.width * 20,
            height: view.cellDimension.height * 6)
        view.queueSizeChange(newSize: sizeB)
        view.frameTick()
        #expect(!scroller.isEnabled)

        // Step 3: Let the deferred unhide Task run; it must keep size B's
        // scroller state rather than restoring size A's enabled scroller.
        await drainMainQueue()
        #expect(!scroller.isEnabled)
        driver.invalidate()
    }

    @Test func synchronizedOutputTickLeavesSnapshotUntouched() async throws {
        let view = TerminalView(
            frame: .zero,
            font: nil,
            options: TerminalOptions(cols: 20, rows: 4, scrollback: 20))
        view.frameDriver.invalidate()

        let source = ManualTickSource()
        let driver = FrameDriver(tickSource: source)
        driver.onTick = { [weak view] in
            view?.frameTick()
        }
        view.frameDriver = driver

        // The sync-output valve must not open in the middle of this test: it
        // asserts the snapshot stays frozen *while* 2026 is set, and a 1 s
        // default is easily reached when suites run in parallel.
        view.withTerminal { $0.synchronizedOutputTimeoutSeconds = 60 }
        view.feed(text: "stable")
        await drainMainQueue()
        source.tick()
        let captured = view.renderOwner.inspection()
        let capturedText = try #require(captured.rowTexts.first)
        let revision = try #require(captured.rowRevisions.first)

        view.feed(text: "\u{1b}[?2026h-mutated")
        await drainMainQueue()
        source.tick()

        let frozen = view.renderOwner.inspection()
        #expect(frozen.rowTexts.first == capturedText)
        #expect(frozen.rowRevisions.first == revision)
        view.feed(text: "\u{1b}[?2026l")
        driver.invalidate()
    }
}
#endif
