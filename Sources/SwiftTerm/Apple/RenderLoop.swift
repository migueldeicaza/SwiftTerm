//
//  RenderLoop.swift
//  SwiftTerm
//
//  A dedicated thread that prepares and draws terminal frames.
//
//  The main thread pays about 6 ms per frame on the Metal path, essentially
//  all of it building row data (io-gaps.md G1). That cost is CPU work rather
//  than a blocked wait, so moving it off main genuinely frees the main thread
//  instead of relocating a stall — and once it is off main, blocking for a
//  drawable costs the main thread nothing either.
//
//  This type is deliberately small. It owns a thread, a semaphore and a
//  coalescing flag, and it knows nothing about terminals or Metal.
//

#if !SWIFTTERM_EMBEDDED
#if os(macOS) || os(iOS) || os(visionOS) || os(macCatalyst)
import Foundation

/// Counters describing how the render loop behaved over a measurement window.
struct RenderLoopCounters: Sendable {
    /// Calls to `signal`.
    var signals = 0
    /// Frames the loop actually ran.
    var frames = 0
    /// Signals that arrived while one was already pending and were folded into
    /// it. A large value means the producer is outrunning the renderer, which
    /// is the intended behaviour under a flood, not a fault.
    var coalesced = 0
}

/// Runs a callback on a dedicated high-priority thread, one frame at a time.
///
/// Signals coalesce: several `signal()` calls before the loop wakes produce one
/// frame, so a flood cannot queue work faster than it can be drawn.
final class RenderLoop: Sendable {
    /// Renders one frame. Called on the render thread, never re-entrantly, and
    /// always with `frameLock` held.
    ///
    private let onRender: @Sendable () -> Void

    /// Serialises a frame against structural changes made on the main thread:
    /// enabling or disabling Metal, rebinding the surface after a display
    /// change, a synchronous draw for a screenshot.
    ///
    /// **Never take this while holding the terminal lock.** The render thread
    /// takes them in the order frameLock -> terminalLock, so the reverse order
    /// on main deadlocks. Structural operations hold neither when they start.
    let frameLock = NSLock()

    private let semaphore = DispatchSemaphore(value: 0)
    private struct ControlState {
        var pending = false
        var stopped = false
        var paused = false
        var thread: Thread?
        var counters = RenderLoopCounters()
    }
    private let control = Locked(ControlState())

    init (onRender: @escaping @Sendable () -> Void) {
        self.onRender = onRender
    }

    deinit {
        invalidate()
    }

    /// Starts the render thread. Idempotent.
    func start () {
        let control = control
        let semaphore = semaphore
        let frameLock = frameLock
        let onRender = onRender
        let thread = Thread {
            Self.run(
                control: control,
                semaphore: semaphore,
                frameLock: frameLock,
                onRender: onRender)
        }
        thread.name = "org.tirania.SwiftTerm.render"
        // The frame deadline is the display's, the same class of deadline the
        // main thread runs at. Anything lower and a busy machine drops frames
        // that the main-thread path would have produced.
        thread.qualityOfService = .userInteractive
        let shouldStart = control.withLock { state in
            guard state.thread == nil, !state.stopped else { return false }
            state.thread = thread
            return true
        }
        guard shouldStart else { return }
        thread.start()
    }

    /// Asks for one frame. Safe from any thread, including the render thread.
    func signal () {
        let shouldWake = control.withLock { state in
            state.counters.signals += 1
            guard !state.stopped else { return false }
            let wasPending = state.pending
            state.pending = true
            if wasPending {
                state.counters.coalesced += 1
            }
            return !wasPending && !state.paused
        }

        // Only the transition from clean to pending posts, so the semaphore
        // never accumulates a backlog of frames to catch up on.
        if shouldWake {
            semaphore.signal()
        }
    }

    /// Stops the loop permanently and waits for any frame in flight to finish.
    ///
    /// Waiting matters: the caller is usually tearing down the surface the
    /// in-flight frame is drawing into.
    func invalidate () {
        let stop = control.withLock { state -> (shouldStop: Bool, isWorker: Bool) in
            guard !state.stopped else { return (false, false) }
            state.stopped = true
            state.pending = false
            return (true, state.thread === Thread.current)
        }
        guard stop.shouldStop else { return }

        semaphore.signal()
        // The loop drops frameLock between frames and takes it again only
        // after re-checking `stopped`, so acquiring it here means no frame is
        // running and none will start.
        if !stop.isWorker {
            frameLock.lock()
            frameLock.unlock()
        }

        control.withLock { $0.thread = nil }
    }

    /// Holds frames back until ``resume()`` and waits for any frame in flight
    /// to finish. A signal while paused is kept and drawn on resume.
    ///
    /// iOS terminates an app that submits GPU work in the background, so the
    /// view pauses the loop before its background notification returns.
    /// Must not be called on the render thread or while holding the terminal
    /// lock — see ``frameLock``.
    func pause () {
        let shouldWait = control.withLock { state -> Bool in
            state.paused = true
            return !state.stopped && state.thread != nil
        }
        guard shouldWait else { return }
        frameLock.lock()
        frameLock.unlock()
    }

    /// Lets frames through again, drawing one if a signal arrived while paused.
    func resume () {
        let shouldWake = control.withLock { state -> Bool in
            guard state.paused else { return false }
            state.paused = false
            return state.pending && !state.stopped
        }
        if shouldWake {
            semaphore.signal()
        }
    }

    var isPaused: Bool {
        control.withLock { $0.paused }
    }

    var isRunning: Bool {
        control.withLock { $0.thread != nil && !$0.stopped }
    }

    var currentCounters: RenderLoopCounters {
        control.withLock { $0.counters }
    }

    func resetCounters () {
        control.withLock { $0.counters = RenderLoopCounters() }
    }

    private enum Step { case render, skip, stop }

    private static func run (
        control: Locked<ControlState>,
        semaphore: DispatchSemaphore,
        frameLock: NSLock,
        onRender: @Sendable () -> Void
    ) {
        while true {
            semaphore.wait()

            let step = control.withLock { state -> Step in
                guard !state.stopped else { return .stop }
                guard !state.paused else { return .skip }
                // `resume()` can post a wake that a frame already covered.
                guard state.pending else { return .skip }
                // Cleared before the frame, not after: a change arriving while
                // this frame is being drawn must schedule the next one.
                state.pending = false
                return .render
            }
            if step == .stop { return }
            if step == .skip { continue }

            frameLock.lock()
            // `pause()` can land between the check above and this lock; it
            // then waits on this lock, so the frame must not start.
            let recheck = control.withLock { state -> Step in
                if state.stopped { return .stop }
                if state.paused {
                    state.pending = true
                    return .skip
                }
                state.counters.frames += 1
                return .render
            }
            if recheck != .render {
                frameLock.unlock()
                if recheck == .stop { return }
                continue
            }
            autoreleasepool {
                onRender()
            }
            frameLock.unlock()
        }
    }
}
#endif

#endif // !SWIFTTERM_EMBEDDED
