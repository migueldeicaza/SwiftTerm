//
//  LocalProcess.swift
//  
// This file contains the supporting infrastructure to run local processes that can be connected
// to a Termianl
//
//  Created by Miguel de Icaza on 4/5/20.
//
#if !SWIFTTERM_EMBEDDED
// Android apps, like iOS ones, do not spawn local processes on a PTY.
#if !os(WASI) && !os(iOS) && !os(Windows) && !os(Android)
import Foundation
import Dispatch
#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif

private struct WeakLocalProcessReference {
    weak var value: LocalProcess?
}

private struct WeakLocalProcessDelegateReference {
    weak var value: LocalProcessDelegate?
}

private enum LocalProcessPhase {
    case idle
    case starting
    case running
    case pausedForHandoff
    case terminating
    case exited
    case windingDown
}

/// Coordinates FIFO queued delivery onto `LocalProcess.dispatchQueue` with
/// backpressure and deadlock-free synchronous draining when `pauseForHandoff()`
/// is invoked directly on `dispatchQueue` (e.g., `DispatchQueue.main`).
private final class QueuedDeliveryCoordinator: @unchecked Sendable {
    private let condition = NSCondition()
    private var pending: [(id: UInt64, bytes: [UInt8])] = []
    private var nextID: UInt64 = 1
    private var completedID: UInt64 = 0
    private var inProgressID: UInt64?
    private var scheduled = false
    private var cancelled = false
    private var pipelineStopped = false

    func resetForLaunch() {
        condition.lock()
        cancelled = false
        pipelineStopped = false
        condition.unlock()
    }

    func cancelAll() {
        condition.lock()
        cancelled = true
        pending.removeAll()
        condition.broadcast()
        condition.unlock()
    }

    func markPipelineStopped() {
        condition.lock()
        pipelineStopped = true
        condition.broadcast()
        condition.unlock()
    }

    func enqueueAndWait(
        _ bytes: [UInt8],
        on queue: DispatchQueue,
        deliver: @escaping @Sendable (ArraySlice<UInt8>) -> Void
    ) {
        condition.lock()
        if cancelled {
            condition.unlock()
            return
        }
        let id = nextID
        nextID &+= 1
        pending.append((id, bytes))
        let shouldSchedule = !scheduled
        scheduled = true
        condition.broadcast()
        condition.unlock()

        if shouldSchedule {
            queue.async { [self] in
                self.flush(deliver: deliver)
            }
        }

        condition.lock()
        while completedID < id && !cancelled {
            condition.wait()
        }
        condition.unlock()
    }

    func flush(deliver: (ArraySlice<UInt8>) -> Void) {
        while true {
            condition.lock()
            guard !pending.isEmpty else {
                scheduled = false
                condition.unlock()
                return
            }
            let item = pending.removeFirst()
            inProgressID = item.id
            condition.unlock()

            deliver(item.bytes[...])

            condition.lock()
            if completedID < item.id {
                completedID = item.id
            }
            if inProgressID == item.id {
                inProgressID = nil
            }
            condition.broadcast()
            condition.unlock()
        }
    }

    var isInDeliveryCallback: Bool {
        condition.lock()
        defer { condition.unlock() }
        return inProgressID != nil
    }

    /// Must be called on `dispatchQueue` (and NOT from inside `dataReceived`).
    /// Pumps all already-queued and in-flight ring batches on the current
    /// thread until `pipeline` stops, avoiding the ABBA deadlock between
    /// `waitUntilStopped()` and `dispatchQueue.sync`.
    func shutdownPreservingDescriptorOnDeliveryQueue(
        pipeline: TerminalIOPipeline,
        deliver: (ArraySlice<UInt8>) -> Void
    ) -> Bool {
        condition.lock()
        pipelineStopped = false
        condition.unlock()

        let (canWait, preserved, alreadyStopped) = pipeline.beginShutdownPreservingDescriptor { [weak self] in
            self?.markPipelineStopped()
        }
        assert(canWait, "A pipeline worker cannot wait for its own completion")

        if canWait && !alreadyStopped {
            while true {
                flush(deliver: deliver)
                condition.lock()
                if pipelineStopped || pipeline.isStopped {
                    condition.unlock()
                    break
                }
                if !pending.isEmpty {
                    condition.unlock()
                    continue
                }
                condition.wait()
                condition.unlock()
            }
        }
        flush(deliver: deliver)
        pipeline.clearSink()
        return preserved
    }
}

/// Reaps one child without allowing its PID to become reusable before a concurrent signal.
private final class LocalProcessChildReaper: @unchecked Sendable {
    let pid: pid_t

    private let lock = NSLock()
    private var signalAllowed = true

    init(pid: pid_t) {
        self.pid = pid
    }

    func signal(_ signal: Int32) {
        lock.lock()
        defer { lock.unlock() }
        guard signalAllowed else { return }
        kill(pid, signal)
    }

#if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
    /// Non-blocking check for whether the child has already exited and is
    /// awaiting reap (e.g., if it exited while `childMonitor` was cancelled
    /// during a paused handoff).
    func pollExited() -> Bool {
        var info = siginfo_t()
        var waitResult: Int32
        repeat {
            waitResult = waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT)
        } while waitResult == -1 && errno == EINTR
        if waitResult == 0 {
            return info.si_signo == SIGCHLD
        }
        return errno == ECHILD
    }

    func wait() -> Int32? {
        // Two callers can wait concurrently. Both observe with waitid; the
        // lock serializes the reap, and the caller that loses the race gets nil.
        // Observe exit without reaping. The zombie keeps its PID reserved
        // until the lock protects both the final waitpid and signalAllowed.
        var info = siginfo_t()
        var waitResult: Int32
        repeat {
            waitResult = waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT)
        } while waitResult == -1 && errno == EINTR

        lock.lock()
        guard waitResult == 0 else {
            // The PID is no longer known to refer to this child. Do not send
            // a later signal to a PID that the kernel can reuse.
            signalAllowed = false
            lock.unlock()
            return nil
        }
        defer {
            signalAllowed = false
            lock.unlock()
        }

        var status: Int32 = 0
        var waitedPID: pid_t
        repeat {
            waitedPID = waitpid(pid, &status, 0)
        } while waitedPID == -1 && errno == EINTR
        return waitedPID == pid ? status : nil
    }
#else
    func wait() -> Int32? {
        // No waitid with WNOWAIT: waitpid reaps before this lock can disable
        // signaling. This leaves a slightly wider PID reuse window.
        var status: Int32 = 0
        var waitedPID: pid_t
        repeat {
            waitedPID = waitpid(pid, &status, 0)
        } while waitedPID == -1 && errno == EINTR

        lock.lock()
        signalAllowed = false
        lock.unlock()
        return waitedPID == pid ? status : nil
    }
#endif
}

/// Mutable process resources that must change as one lifecycle transaction.
private struct LocalProcessSessionState {
    var generation: UInt64 = 0
    var phase: LocalProcessPhase = .idle
    var childfd: Int32 = -1
    var shellPid: pid_t = 0
    var terminateRequestedDuringStart = false
    var reaper: LocalProcessChildReaper?
    var ownedWaiterActive = false
    var pendingExitDuringHandoff: (reaped: Bool, status: Int32?)?
    var adoptedMonitor: AdoptedProcessExitMonitor?
    var processStartTime: ProcessStartTime?
    var pipeline: TerminalIOPipeline?
    var writeChannel: DispatchIO?
#if os(macOS)
    var childMonitor: DispatchSourceProcess?
#endif
    var drainTimeout: TimeInterval = 0.5
    var killEscalationDelay: TimeInterval = 0.5
    var loggingDirectory: String?
    var logFileCounter = 0
    var debugIO = false
    var totalRead = 0

    /// The primary descriptor while it is published, else nil. Every
    /// invalidation takes the session lock before the descriptor closes,
    /// so a caller can use this number only while it holds the lock.
    var publishedPrimary: Int32? {
        guard phase == .running || phase == .terminating, childfd >= 0 else {
            return nil
        }
        return childfd
    }
}

private struct LocalProcessCounters {
    var sendCount = 0
    var totalWritten = 0
}

/// Failures reported by checked process launch and PTY writes.
public enum LocalProcessError: Error, Equatable, Sendable {
    case alreadyRunning
    case notRunning
    case forkFailed(Int32)
    case writeChannelFailed(Int32)
    case writeFailed(code: Int32, bytesWritten: Int)
    case descriptorDuplicationFailed(Int32)
}

/// Delegate that is invoked by the ``LocalProcess`` class in response to various
/// process-related events.
public protocol LocalProcessDelegate: AnyObject {
    /// This method is invoked on the delegate when the process has exited.
    /// Use a serial `dispatchQueue` so data and termination callbacks stay ordered.
    /// - Parameter source: the local process that terminated
    /// - Parameter exitCode: the normalized exit status from 0 through 255, or nil when the process ended because of a signal, the wait failed
    func processTerminated (_ source: LocalProcess, exitCode: Int32?)

    /// Reports an unchecked launch failure on the delivery queue.
    /// No processTerminated callback follows this failure.
    func processFailedToStart(_ source: LocalProcess, error: LocalProcessError)

    /// This method is invoked when data has been received from the local process that should be send to the terminal for processing.
    func dataReceived (slice: ArraySlice<UInt8>)

    /// This method should return the window size to report to the local process.
    func getWindowSize () -> winsize
}

public extension LocalProcessDelegate {
    /// Show the failure without treating it as a child exit.
    func processFailedToStart(_ source: LocalProcess, error: LocalProcessError) {
        dataReceived(slice: Array("\r\nProcess launch failed: \(error)\r\n".utf8)[...])
    }
}

/// Receives process bytes that are valid only for the duration of the call.
/// Implementations must parse the bytes synchronously.
protocol LocalProcessBorrowedDataDelegate: AnyObject {
    func dataReceivedBorrowed(_ bytes: Span<UInt8>)

    // Lifetime checks that are intentionally not valid Swift:
    // storedBytes = bytes
    // Task { use(bytes) }
}

/**
 * This class provides the capabilities to launch a local Unix process, and connect it to a `Terminal`
 * class or subclass.
 *
 * The `MacLocalTerminalView` is an example of this, it is a subclass of the
 * `MacTerminalView` NSView, and it connects that view to the local system, providing a complete
 * terminal emulator connected to running local commands.
 *
 * When you create an instance of `LocalProcess`, you provide a delegate that is used to notify
 * your application when data is received from the lcoal process, to request the desired window size
 * that you would like to give to the child process, and when the process terminates.
 *
 * Once you create this instance, you can start a child process by calling the `startProcess` method
 * which will start the process.   You can then send data to this underlying process using the
 * `send(data:)` method, and you will receive the output on the provided delegate with the
 * `dataReceived(slice:)` method.
 *
 * Received data is dispatched via the queue that you provide in the LocalProcess constructor. If you do
 * not provide a queue, LocalProcess creates a private serial queue. Pass `DispatchQueue.main` explicitly
 * when the delegate must receive callbacks on the main queue.
 *
 * The `terminate` call will send the `SIGTERM` signal to the child process.
 *
 * The `shellPid` property has the PID for the child process, and this can be used to send signals
 * to it using the `kill` API.
 *
 * The `childfd` property has the Unix file descriptor for the primary side of the created pseudo-terminal.
 * To operate on that descriptor, use `duplicatePrimaryDescriptor()` or `updateWindowSize(_:)`.
 *
 * This implementation uses forkpty for pseudo-terminal support.
 */
public class LocalProcess {
    private let session = Locked(LocalProcessSessionState())
    private let duplicateDescriptor: (Int32) -> Int32
    private let duplicatePrimary: (Int32) -> Int32
    private let preparePipelineDescriptor: @Sendable (Int32) -> Bool
    private let counters = Locked(LocalProcessCounters())
    private let delegateReference = Locked(WeakLocalProcessDelegateReference())

    /// The current primary pseudo-terminal descriptor, or `-1` when inactive.
    ///
    /// This is a snapshot. When the child exits, the descriptor closes and
    /// the kernel can give the number to an unrelated file at any time, so
    /// do not pass it to a system call. Use `duplicatePrimaryDescriptor()`
    /// to get a descriptor you own, or `updateWindowSize(_:)` to resize.
    public var childfd: Int32 { session.withLock { $0.childfd } }

    /// The current child process identifier, or zero when inactive.
    ///
    /// During teardown this becomes zero while `running` is still true, so
    /// check for a positive value before passing it to `kill` — `kill(0, sig)`
    /// signals the caller's own process group.
    public var shellPid: pid_t { session.withLock { $0.shellPid } }

    /// Bounds the output drain between child exit and the termination callback.
    /// A timed-out drain can drop output that has not yet been delivered, and
    /// with direct delivery it can leave one `dataReceived` still in flight
    /// when `processTerminated` is delivered.
    public var drainTimeout: TimeInterval {
        get { session.withLock { $0.drainTimeout } }
        set { session.withLock { $0.drainTimeout = newValue } }
    }

    /// Sets the delay before deinitialization escalates from SIGTERM to SIGKILL.
    public var killEscalationDelay: TimeInterval {
        get { session.withLock { $0.killEscalationDelay } }
        set { session.withLock { $0.killEscalationDelay = newValue } }
    }

    /// Returns the active PTY special bytes used by the paste filter.
    ///
    /// This reads the settings for each call because the child process can
    /// change them with `tcsetattr()` at any time. It returns `nil` when no PTY
    /// is active or when the settings cannot be read.
    public func terminalControlBytesForPaste() -> Set<UInt8>? {
        session.withLock { state in
            guard let primary = state.publishedPrimary else { return nil }
            return PseudoTerminalHelpers.terminalControlBytesForPaste(
                masterPtyDescriptor: primary)
        }
    }

    var debugIO: Bool {
        get { session.withLock { $0.debugIO } }
        set { session.withLock { $0.debugIO = newValue } }
    }

    var sendCount: Int { counters.withLock { $0.sendCount } }
    var total: Int { counters.withLock { $0.totalWritten } }
    
    // Queue used to send the data received from the local process
    let dispatchQueue: DispatchQueue
    let directDelivery: Bool
    private let deliveryQueueKey = DispatchSpecificKey<UInt8>()
    private let deliveryCoordinator: QueuedDeliveryCoordinator?

    let writeQueue = DispatchQueue(label: "swiftterm-writer")
    /// Lets dispatch handlers find the process without capturing a
    /// non-Sendable owner or forming a retain cycle.
    private let lifecycleReference = Locked(WeakLocalProcessReference())
    
    /**
     * Initializes the LocalProcess runner and communication with the host happens via the provided
     * `LocalProcessDelegate` instance.
     * - Parameter delegate: the delegate that will receive events or request data from your application
     * - Parameter dispatchQueue: this is the queue that will be used to post data received from the
     * child process when calling the `send(dataReceived:)` delegate method. If the value is `nil`,
     * LocalProcess creates a private serial queue. Pass `DispatchQueue.main` explicitly when required.
     * - Parameter directDelivery: when true, data received by the IO pipeline is delivered inline on the
     * pipeline parse thread instead of synchronously hopping to `dispatchQueue`.
     */
    public convenience init (delegate: LocalProcessDelegate, dispatchQueue: DispatchQueue? = nil, directDelivery: Bool = false) {
        // The write alias must not leak into later child processes. The
        // explicit argument also selects the designated initializer.
        self.init(delegate: delegate, dispatchQueue: dispatchQueue, directDelivery: directDelivery,
                  duplicateDescriptor: { fcntl($0, F_DUPFD_CLOEXEC, 0) })
    }

    // Separate descriptor acquisition so launch failure can be tested without
    // exhausting the host process descriptor table.
    init(delegate: LocalProcessDelegate, dispatchQueue: DispatchQueue? = nil,
         directDelivery: Bool = false,
         duplicateDescriptor: @escaping (Int32) -> Int32 = { fcntl($0, F_DUPFD_CLOEXEC, 0) },
         duplicatePrimary: @escaping (Int32) -> Int32 = { fcntl($0, F_DUPFD_CLOEXEC, 0) },
         preparePipelineDescriptor: @escaping @Sendable (Int32) -> Bool
            = TerminalIOPipeline.defaultPrepareDescriptor) {
        self.duplicateDescriptor = duplicateDescriptor
        self.duplicatePrimary = duplicatePrimary
        self.preparePipelineDescriptor = preparePipelineDescriptor
        self.dispatchQueue = Self.effectiveDeliveryQueue(dispatchQueue)
        self.directDelivery = directDelivery
        self.deliveryCoordinator = directDelivery ? nil : QueuedDeliveryCoordinator()
        self.dispatchQueue.setSpecific(key: deliveryQueueKey, value: 1)
        delegateReference.withLock { $0.value = delegate }
        lifecycleReference.withLock { $0.value = self }
    }

    /// Returns the queue used for queued process delivery.
    ///
    /// `HeadlessTerminal` resolves this once and passes the same queue to its
    /// `LocalProcess`. This keeps input registration and process output in one
    /// FIFO domain when the caller does not supply a queue.
    static func effectiveDeliveryQueue(_ queue: DispatchQueue?) -> DispatchQueue {
        queue ?? DispatchQueue(label: "org.swiftterm.local-process.delivery")
    }
    
    /**
     * Sends the array slice to the local process using DispatchIO
     * - Parameter data: The range of bytes to send to the child process
     */
    public func send (data: ArraySlice<UInt8>) {
        send(data: data) { result in
            if case .failure(.writeFailed(let code, _)) = result {
                print("Error writing data to the child, errno=\(code)")
            }
        }
    }

    /// Duplicates the published primary for the caller, or reports no
    /// publication.
    ///
    /// A successful descriptor is caller-owned and close-on-exec; close it
    /// exactly once. `.success(nil)` means no primary is published and is
    /// not proof that the child exited. Publication, the duplication syscall
    /// and its failing errno are checked under the same session lock that
    /// invalidates the primary, so this never touches a reused number.
    ///
    /// The duplicate refers to the same open file as the primary that
    /// `LocalProcess` reads from:
    /// - File status flags are shared. The reader needs `O_NONBLOCK`; do not
    ///   clear it with `F_SETFL`.
    /// - Do not read from it. Bytes you read do not reach the terminal.
    /// - While it is open, the pseudo-terminal stays open after the session
    ///   ends, and processes that still use it get no hangup. Close it when
    ///   you are done, at the latest in `processTerminated`.
    ///
    /// Use it for calls such as `tcgetattr`, `tcgetpgrp` or `ptsname`.
    public func duplicatePrimaryDescriptor() -> Result<Int32?, LocalProcessError> {
        session.withLock { state -> Result<Int32?, LocalProcessError> in
            // Publication, the syscall and its errno share this lock with
            // every primary invalidation, so a retired number is never
            // re-duplicated and a completed duplicate stays owned.
            guard let primary = state.publishedPrimary else { return .success(nil) }
            let descriptor = duplicatePrimary(primary)
            guard descriptor >= 0 else {
                return .failure(.descriptorDuplicationFailed(errno))
            }
            return .success(descriptor)
        }
    }

    /// Writes owned bytes to the PTY and completes exactly once. Success is
    /// the number of bytes written, not the number consumed by the child.
    /// The completion can run before this method returns when inactive or
    /// empty; other completions run on the writer queue. Await each completion
    /// before sending the next block to bound queued input memory.
    public func send(data: ArraySlice<UInt8>,
                     completion: @escaping @Sendable (Result<Int, LocalProcessError>) -> Void) {
        guard let sendState = session.withLock({ state -> (channel: DispatchIO, debug: Bool)? in
            guard state.phase == .running || state.phase == .terminating,
                  let channel = state.writeChannel else { return nil }
            return (channel, state.debugIO)
        }) else {
            completion(.failure(.notRunning))
            return
        }
        guard !data.isEmpty else {
            completion(.success(0))
            return
        }
        let copy = counters.withLock { state -> Int in
            defer { state.sendCount += 1 }
            return state.sendCount
        }
        let counters = counters
        let session = session
        data.withUnsafeBytes { ptr in
            let bytes = DispatchData(bytes: ptr)
            let count = bytes.count
            if sendState.debug {
                print("[SEND-\(copy)] Queuing data to client: \(data) ")
            }
            sendState.channel.write(offset: 0, data: bytes, queue: writeQueue) { done, remaining, error in
                // DispatchIO reports errors in its final (done) callback.
                // It will not enqueue the handler again after that callback.
                guard done else { return }
                let written = error == 0 ? count : max(0, count - (remaining?.count ?? count))
                let totalWritten = counters.withLock { state -> Int in
                    state.totalWritten += written
                    return state.totalWritten
                }
                if session.withLock({ $0.debugIO }) {
                    print("[SEND-\(copy)] completed bytes=\(totalWritten)")
                }
                if error == 0 {
                    completion(.success(written))
                } else {
                    completion(.failure(.writeFailed(code: error, bytesWritten: written)))
                }
            }
        }
    }
    /// Indicates if the child process is currently running. This stays true
    /// while the final output drain runs after the child has exited, and while
    /// paused during a two-phase handoff; see `windingDown` for the window that
    /// follows exit.
    public var running: Bool {
        session.withLock {
            $0.phase == .running || $0.phase == .pausedForHandoff || $0.phase == .terminating || $0.phase == .exited
        }
    }

    /// True while an exit or launch-failure callback awaits delivery.
    /// A new launch is not admitted until this window closes.
    public var windingDown: Bool {
        session.withLock { $0.phase == .windingDown }
    }

    deinit {
#if os(macOS)
        let resources = session.withLock { state -> (
            pipeline: TerminalIOPipeline?,
            writeChannel: DispatchIO?,
            reaper: LocalProcessChildReaper?,
            adoptedMonitor: AdoptedProcessExitMonitor?,
            monitor: DispatchSourceProcess?,
            pausedChildFd: Int32,
            killEscalationDelay: TimeInterval
        ) in
            let resources = (
                state.pipeline,
                state.writeChannel,
                state.reaper,
                state.adoptedMonitor,
                state.childMonitor,
                state.phase == .pausedForHandoff ? state.childfd : -1,
                state.killEscalationDelay
            )
            state = LocalProcessSessionState()
            return resources
        }
#else
        let resources = session.withLock { state -> (
            pipeline: TerminalIOPipeline?,
            writeChannel: DispatchIO?,
            reaper: LocalProcessChildReaper?,
            adoptedMonitor: AdoptedProcessExitMonitor?,
            pausedChildFd: Int32,
            killEscalationDelay: TimeInterval
        ) in
            let resources = (
                state.pipeline,
                state.writeChannel,
                state.reaper,
                state.adoptedMonitor,
                state.phase == .pausedForHandoff ? state.childfd : -1,
                state.killEscalationDelay
            )
            state = LocalProcessSessionState()
            return resources
        }
#endif

        deliveryCoordinator?.cancelAll()
        dispatchQueue.setSpecific(key: deliveryQueueKey, value: nil)

        // Keep the master open until the child reaps. Closing after a write
        // reaches the kernel can discard bytes the slave has not read yet.
        if let pipeline = resources.pipeline {
            // A synchronous join can deadlock when the last owner releases the
            // process on the delivery queue while parsing waits in queue.sync.
            DispatchQueue.global(qos: .utility).async {
                pipeline.shutdown()
            }
        }
        if resources.pausedChildFd >= 0 {
            close(resources.pausedChildFd)
        }
#if os(macOS)
        // Deinit cancels the source before detached reaping. The exit event may
        // not have fired, and reaping while the source is armed can crash when
        // libdispatch tries to re-arm the vanished knote.
        resources.monitor?.cancel()
#endif

        if let reaper = resources.reaper {
            reaper.signal(SIGTERM)
            DispatchQueue.global(qos: .utility).asyncAfter(
                deadline: .now() + resources.killEscalationDelay
            ) {
                reaper.signal(SIGKILL)
            }
            let writeChannel = resources.writeChannel
            Self.startChildWaiter {
                _ = reaper.wait()
                // A descendant can keep the slave open after this child exits.
                // End any blocked writes once the graceful attempt is over.
                writeChannel?.close(flags: .stop)
            }
        } else if let adoptedMonitor = resources.adoptedMonitor {
            adoptedMonitor.signal(SIGTERM)
            let writeChannel = resources.writeChannel
            DispatchQueue.global(qos: .utility).asyncAfter(
                deadline: .now() + resources.killEscalationDelay
            ) {
                adoptedMonitor.signal(SIGKILL)
                adoptedMonitor.markExitedAndCancel()
                writeChannel?.close(flags: .stop)
            }
        } else {
            resources.writeChannel?.close(flags: .stop)
        }
    }

    /// Starts a dedicated waiter so a blocking waitpid does not occupy a
    /// shared libdispatch worker.
    private static func startChildWaiter(_ body: @escaping @Sendable () -> Void) {
        let thread = Thread(block: body)
        thread.name = "swiftterm-child-reaper"
        thread.start()
    }

    static func exitCode(fromWaitStatus status: Int32?) -> Int32? {
        guard let status, status & 0x7f == 0 else { return nil }
        return (status >> 8) & 0xff
    }

    private func childDidExit(
        generation: UInt64,
        status: Int32?,
        reaper: LocalProcessChildReaper? = nil
    ) {
        let drain = session.withLock { state -> (
            generation: UInt64,
            pipeline: TerminalIOPipeline?,
            adoptedMonitor: AdoptedProcessExitMonitor?,
            timeout: TimeInterval
        )? in
            let matches = (state.generation == generation)
                || (reaper != nil && state.reaper === reaper)
            guard matches else {
                return nil
            }
            if state.phase == .pausedForHandoff {
                // Record the exit so `resumeAfterAbortedHandoff()` or a
                // failing `pauseForHandoff()` delivers `processTerminated`
                // with the real status instead of losing it or leaving a zombie.
                state.pendingExitDuringHandoff = (reaped: reaper != nil, status: status)
                if reaper != nil {
                    state.ownedWaiterActive = false
                }
                return nil
            }
            guard state.phase == .running || state.phase == .terminating else {
                return nil
            }
            state.phase = .exited
            state.shellPid = 0
            state.childfd = -1
            if reaper != nil {
                state.ownedWaiterActive = false
            }
            state.pendingExitDuringHandoff = nil
            let adoptedMonitor = state.adoptedMonitor
            state.adoptedMonitor = nil
            state.processStartTime = nil
            // Keep the pipeline published during the drain. The receive path
            // uses identity to accept every buffered batch from this pipeline.
            return (state.generation, state.pipeline, adoptedMonitor, state.drainTimeout)
        }
        guard let drain else { return }

        drain.adoptedMonitor?.markExitedAndCancel()
        _ = drain.pipeline?.drainAvailableAndShutdown(timeout: drain.timeout)
        let exitCode = Self.exitCode(fromWaitStatus: status)

        let teardown = session.withLock { state -> (
            accepted: Bool,
            writeChannel: DispatchIO?
        ) in
            guard state.generation == drain.generation, state.phase == .exited else {
                return (false, nil)
            }
            state.pipeline = nil
            state.reaper = nil
            state.ownedWaiterActive = false
            let writeChannel = state.writeChannel
            state.writeChannel = nil
            state.phase = .windingDown
            return (true, writeChannel)
        }
        guard teardown.accepted else { return }
        teardown.writeChannel?.close(flags: .stop)

        let lifecycleReference = lifecycleReference
        let finalGeneration = drain.generation
        dispatchQueue.async {
            lifecycleReference.withLock { $0.value }?.finishTermination(
                generation: finalGeneration,
                exitCode: exitCode)
        }
    }

    private func finishTermination(generation: UInt64, exitCode: Int32?) {
        let shouldDeliver = session.withLock { state -> Bool in
            guard state.generation == generation,
                  state.phase == .windingDown else {
                return false
            }
            state.phase = .idle
            return true
        }
        guard shouldDeliver else { return }
        let delegate = delegateReference.withLock { $0.value }
        delegate?.processTerminated(self, exitCode: exitCode)
    }
    
    /**
     * Launches a child process inside a pseudo-terminal
     * - Parameter executable: The executable to launch inside the pseudo terminal, defaults to /bin/bash
     * - Parameter args: an array of strings that is passed as the arguments to the underlying process
     * - Parameter environment: an array of environment variables to pass to the child process, if this is null, this picks a good set of defaults from `Terminal.getEnvironmentVariables`.
     * - Parameter execName: If provided, this is used as the Unix argv[0] parameter, otherwise, the executable is used as the args [0], this is used when the intent is to set a different process name than the file that backs it.
     *
     * A fork or input-channel failure is reported on the delivery queue through
     * `processFailedToStart` with a typed error.
     * The call is silently ignored while a previous session is still active,
     * which includes the `windingDown` window after `running` turns false.
     * To relaunch, call this from inside `processTerminated`, or wait until
     * both `running` and `windingDown` are false.
     */
    public func startProcess(executable: String = "/bin/bash", args: [String] = [], environment: [String]? = nil, execName: String? = nil, currentDirectory: String? = nil)
     {
        _ = startProcessWithForkpty(executable: executable, args: args, environment: environment, execName: execName, currentDirectory: currentDirectory, notifyLaunchFailure: true)
    }

    /// Starts a PTY session and reports busy, fork, or input-channel failure.
    /// Success means the PTY and I/O channels exist. An exec failure is still
    /// reported through processTerminated with exit code 127.
    @discardableResult
    public func startProcessChecked(executable: String = "/bin/bash", args: [String] = [], environment: [String]? = nil, execName: String? = nil, currentDirectory: String? = nil) -> Result<Void, LocalProcessError> {
        startProcessWithForkpty(executable: executable, args: args, environment: environment, execName: execName, currentDirectory: currentDirectory)
    }

    private func finishLaunchFailure(_ error: LocalProcessError, notify: Bool) {
        let generation = session.withLock { state -> UInt64 in
            state.terminateRequestedDuringStart = false
            state.generation &+= 1
            state.phase = notify ? .windingDown : .idle
            return state.generation
        }
        guard notify else { return }
        let reference = lifecycleReference
        dispatchQueue.async {
            guard let process = reference.withLock({ $0.value }) else { return }
            let deliver = process.session.withLock { state -> Bool in
                guard state.generation == generation, state.phase == .windingDown else { return false }
                state.phase = .idle
                return true
            }
            if deliver {
                process.delegateReference.withLock { $0.value }?.processFailedToStart(process, error: error)
            }
        }
    }

    private func startProcessWithForkpty(executable: String, args: [String], environment: [String]?, execName: String?, currentDirectory: String?, notifyLaunchFailure: Bool = false) -> Result<Void, LocalProcessError> {
        let admitted = session.withLock { state -> Bool in
            guard state.phase == .idle else { return false }
            state.phase = .starting
            return true
        }
        guard admitted else { return .failure(.alreadyRunning) }

        let delegate = delegateReference.withLock { $0.value }
        var size = delegate?.getWindowSize () ?? winsize()
    
        var shellArgs = args
        if let firstArgName = execName {
            shellArgs.insert (firstArgName, at: 0)
        } else {
            shellArgs.insert(executable, at: 0)
        }
        
        var env: [String]
        if environment == nil {
            env = Terminal.getEnvironmentVariables(termName: "xterm-256color")
        } else {
            env = environment!
        }

        guard let (shellPid, childfd) = PseudoTerminalHelpers.fork(
            andExec: executable,
            args: shellArgs,
            env: env,
            currentDirectory: currentDirectory,
            desiredWindowSize: &size
        ) else {
            let failure = errno
            finishLaunchFailure(.forkFailed(failure), notify: notifyLaunchFailure)
            return .failure(.forkFailed(failure))
        }

        // Mark the primary non-blocking before constructing DispatchIO. On
        // Darwin, DispatchIO snapshots the open file description's flags at
        // creation and restores them when closed — which would strip O_NONBLOCK
        // from a live peer's TerminalIOPipeline after an SCM_RIGHTS handoff.
        let initialFlags = fcntl(childfd, F_GETFL, 0)
        if initialFlags >= 0 && (initialFlags & O_NONBLOCK) == 0 {
            _ = fcntl(childfd, F_SETFL, initialFlags | O_NONBLOCK)
        }

        let writeFd = duplicateDescriptor(childfd)
        guard writeFd >= 0 else {
            let failure = errno
            close(childfd)
            let reaper = LocalProcessChildReaper(pid: shellPid)
            reaper.signal(SIGKILL)
            Self.startChildWaiter { _ = reaper.wait() }
            finishLaunchFailure(.writeChannelFailed(failure), notify: notifyLaunchFailure)
            return .failure(.writeChannelFailed(failure))
        }
        let writeChannel = DispatchIO(type: .stream, fileDescriptor: writeFd, queue: writeQueue) { _ in
            close(writeFd)
        }

        let startTime = ProcessStartTime.current(for: shellPid)
        let launch = session.withLock { state -> (
            generation: UInt64,
            reaper: LocalProcessChildReaper,
            terminateRequested: Bool
        ) in
            state.generation &+= 1
            // Honor a terminate() that raced this launch during .starting:
            // the child is published already terminating and is signaled
            // below, once the exit trigger is armed.
            let terminateRequested = state.terminateRequestedDuringStart
            state.terminateRequestedDuringStart = false
            state.phase = terminateRequested ? .terminating : .running
            state.shellPid = shellPid
            state.childfd = childfd
            state.writeChannel = writeChannel
            state.processStartTime = startTime
            let reaper = LocalProcessChildReaper(pid: shellPid)
            state.reaper = reaper
            state.ownedWaiterActive = false
            state.pendingExitDuringHandoff = nil
            state.adoptedMonitor = nil
            return (state.generation, reaper, terminateRequested)
        }

        deliveryCoordinator?.resetForLaunch()
        let pipeline = TerminalIOPipeline(
            fd: childfd, delegate: self, prepareDescriptor: preparePipelineDescriptor)
        session.withLock { $0.pipeline = pipeline }
        pipeline.start()

        armOwnedExitMonitoring(generation: launch.generation, shellPid: shellPid, reaper: launch.reaper)

        if launch.terminateRequested {
            launch.reaper.signal(SIGTERM)
        }
        return .success(())
    }

    private func armOwnedExitMonitoring(generation: UInt64, shellPid: pid_t, reaper: LocalProcessChildReaper) {
#if os(macOS)
        if reaper.pollExited() {
            let lifecycleReference = lifecycleReference
            Self.startChildWaiter {
                let status = reaper.wait()
                let process = lifecycleReference.withLock { $0.value }
                process?.childDidExit(generation: generation, status: status, reaper: reaper)
            }
            return
        }
        let childMonitor: DispatchSourceProcess? = DispatchSource.makeProcessSource(
            identifier: shellPid, eventMask: .exit, queue: dispatchQueue)
        session.withLock { $0.childMonitor = childMonitor }
        if let childMonitor {
            // Install the handler before activating the source. NOTE_EXIT is
            // delivered at most once. If a fast child's event arrives before
            // the handler is set, it is dropped and never delivered again.
            // Also resume the pre-10.12 source because it starts suspended.
            let lifecycleReference = lifecycleReference
            childMonitor.setEventHandler {
                Self.startChildWaiter {
                    let status = reaper.wait()
                    let process = lifecycleReference.withLock { $0.value }
                    let monitor = process?.session.withLock { state -> DispatchSourceProcess? in
                        guard state.generation == generation else { return nil }
                        let monitor = state.childMonitor
                        state.childMonitor = nil
                        return monitor
                    }
                    // Normal exit reaps first, then cancels the source. Reaping
                    // destroys the knote that the process source watches.
                    monitor?.cancel()
                    process?.childDidExit(generation: generation, status: status, reaper: reaper)
                }
            }
            if #available(macOS 10.12, *) {
                childMonitor.activate()
            } else {
                childMonitor.resume()
            }
        } else {
            // Fallback if DispatchSource could not be created (e.g., child exited
            // concurrently with makeProcessSource).
            let lifecycleReference = lifecycleReference
            Self.startChildWaiter {
                let status = reaper.wait()
                let process = lifecycleReference.withLock { $0.value }
                process?.childDidExit(generation: generation, status: status, reaper: reaper)
            }
        }
#else
        let shouldStart = session.withLock { state -> Bool in
            guard state.reaper === reaper, !state.ownedWaiterActive else { return false }
            state.ownedWaiterActive = true
            return true
        }
        guard shouldStart else { return }
        let lifecycleReference = lifecycleReference
        Self.startChildWaiter {
            let status = reaper.wait()
            let process = lifecycleReference.withLock { $0.value }
            process?.childDidExit(generation: generation, status: status, reaper: reaper)
        }
#endif
    }

    private func armAdoptedExitMonitoring(generation: UInt64, shellPid: pid_t, startTime: ProcessStartTime?) {
        let monitor = AdoptedProcessExitMonitor(pid: shellPid, startTime: startTime)
        session.withLock { $0.adoptedMonitor = monitor }
        let lifecycleReference = lifecycleReference
        monitor.start { status in
            lifecycleReference.withLock { $0.value }?.childDidExit(
                generation: generation,
                status: status)
        }
    }

    /// Pauses PTY reading and exit monitoring for a two-phase `SCM_RIGHTS`
    /// handoff without closing `childfd` and without signaling or reaping the
    /// child process.
    ///
    /// Every byte already read by `TerminalIOPipeline` is delivered to the
    /// delegate before this method returns. After this returns non-nil, the
    /// caller must finish with either ``commitHandoff(reapIfOwned:)`` (once
    /// the peer acknowledges receipt) or ``resumeAfterAbortedHandoff()`` on
    /// failure.
    ///
    /// Must not be called from `dataReceived(slice:)` or from a pipeline worker
    /// thread; doing so returns `nil` immediately without disturbing the
    /// running process.
    public func pauseForHandoff() -> LocalProcessHandoffState? {
        if let coordinator = deliveryCoordinator,
           DispatchQueue.getSpecific(key: deliveryQueueKey) != nil,
           coordinator.isInDeliveryCallback {
            return nil
        }
        let paused = session.withLock { state -> (
            generation: UInt64,
            pipeline: TerminalIOPipeline?,
            childfd: Int32,
            shellPid: pid_t,
            startTime: ProcessStartTime?,
            isAdopted: Bool,
            adoptedMonitor: AdoptedProcessExitMonitor?,
            childMonitor: AnyObject?
        )? in
            guard state.phase == .running, state.childfd >= 0, state.shellPid > 0 else {
                return nil
            }
            if state.pipeline?.isCurrentWorker == true {
                return nil
            }
            state.phase = .pausedForHandoff
            let adoptedMonitor = state.adoptedMonitor
            state.adoptedMonitor = nil
#if os(macOS)
            let childMonitor: AnyObject? = state.childMonitor
            state.childMonitor = nil
#else
            let childMonitor: AnyObject? = nil
#endif
            // Keep `state.pipeline` published while it drains already-read
            // ring slots so `pipeline(_:received:)` delivers them cleanly.
            return (
                state.generation,
                state.pipeline,
                state.childfd,
                state.shellPid,
                state.processStartTime,
                state.reaper == nil,
                adoptedMonitor,
                childMonitor
            )
        }
        guard let paused else { return nil }

#if os(macOS)
        (paused.childMonitor as? DispatchSourceProcess)?.cancel()
#endif
        paused.adoptedMonitor?.cancel()

        let preserved: Bool
        if let pipeline = paused.pipeline {
            if let coordinator = deliveryCoordinator,
               DispatchQueue.getSpecific(key: deliveryQueueKey) != nil {
                let delegateReference = delegateReference
                preserved = coordinator.shutdownPreservingDescriptorOnDeliveryQueue(pipeline: pipeline) { slice in
                    delegateReference.withLock { $0.value }?.dataReceived(slice: slice)
                }
            } else {
                preserved = pipeline.shutdownPreservingDescriptor()
            }
        } else {
            preserved = true
        }
        guard preserved else {
            // The stream closed its descriptor on EOF concurrently. Re-enter
            // normal exit handling instead of dropping `reaper` so the child
            // is reaped and `processTerminated` fires cleanly.
            enum AbortedPauseAction {
                case none
                case deliverExit(generation: UInt64, status: Int32?)
                case reapOwned(generation: UInt64, reaper: LocalProcessChildReaper, startWaiter: Bool)
                case monitorAdopted(generation: UInt64, shellPid: pid_t, startTime: ProcessStartTime?)
            }
            let action = session.withLock { state -> AbortedPauseAction in
                guard state.generation == paused.generation, state.phase == .pausedForHandoff else {
                    return .none
                }
                state.pipeline = nil
                state.childfd = -1
                if let pending = state.pendingExitDuringHandoff {
                    state.pendingExitDuringHandoff = nil
                    state.phase = .running
                    return .deliverExit(generation: state.generation, status: pending.status)
                }
                if let reaper = state.reaper {
                    state.phase = .running
                    let startWaiter = !state.ownedWaiterActive
                    state.ownedWaiterActive = true
                    return .reapOwned(generation: state.generation, reaper: reaper, startWaiter: startWaiter)
                }
                state.phase = .running
                return .monitorAdopted(
                    generation: state.generation,
                    shellPid: state.shellPid,
                    startTime: state.processStartTime
                )
            }
            switch action {
            case .none:
                break
            case .deliverExit(let generation, let status):
                childDidExit(generation: generation, status: status)
            case .reapOwned(let generation, let reaper, let startWaiter):
                if startWaiter {
                    let lifecycleReference = lifecycleReference
                    Self.startChildWaiter {
                        let status = reaper.wait()
                        lifecycleReference.withLock { $0.value }?.childDidExit(
                            generation: generation,
                            status: status,
                            reaper: reaper)
                    }
                }
            case .monitorAdopted(let generation, let shellPid, let startTime):
#if os(macOS)
                armAdoptedExitMonitoring(generation: generation, shellPid: shellPid, startTime: startTime)
#else
                childDidExit(generation: generation, status: nil)
#endif
            }
            return nil
        }

        let startTime = paused.startTime ?? ProcessStartTime.current(for: paused.shellPid)
        session.withLock { state in
            guard state.generation == paused.generation, state.phase == .pausedForHandoff else {
                return
            }
            state.pipeline = nil
            state.processStartTime = startTime
        }
        return LocalProcessHandoffState(
            childfd: paused.childfd,
            shellPid: paused.shellPid,
            startTime: startTime,
            isAdopted: paused.isAdopted
        )
    }

    /// Resumes PTY reading and exit monitoring after a failed or aborted
    /// two-phase handoff, leaving the running shell untouched.
    public func resumeAfterAbortedHandoff() {
        let resumed = session.withLock { state -> (
            generation: UInt64,
            childfd: Int32,
            shellPid: pid_t,
            reaper: LocalProcessChildReaper?,
            startTime: ProcessStartTime?,
            pendingExit: (reaped: Bool, status: Int32?)?
        )? in
            guard state.phase == .pausedForHandoff, state.childfd >= 0, state.shellPid > 0 else {
                return nil
            }
            state.generation &+= 1
            state.phase = .running
            let pending = state.pendingExitDuringHandoff
            state.pendingExitDuringHandoff = nil
            return (
                state.generation,
                state.childfd,
                state.shellPid,
                state.reaper,
                state.processStartTime,
                pending
            )
        }
        guard let resumed else { return }

        deliveryCoordinator?.resetForLaunch()
        let pipeline = TerminalIOPipeline(
            fd: resumed.childfd, delegate: self, prepareDescriptor: preparePipelineDescriptor)
        session.withLock { $0.pipeline = pipeline }
        pipeline.start()

        if let pendingExit = resumed.pendingExit {
            childDidExit(generation: resumed.generation, status: pendingExit.status)
            return
        }

        if let reaper = resumed.reaper {
            armOwnedExitMonitoring(generation: resumed.generation, shellPid: resumed.shellPid, reaper: reaper)
        } else {
            armAdoptedExitMonitoring(generation: resumed.generation, shellPid: resumed.shellPid, startTime: resumed.startTime)
        }
    }

    /// Completes a two-phase handoff after the receiving process acknowledges
    /// receipt of the transferred descriptor.
    ///
    /// Closes this process's copies of the PTY descriptor without sending
    /// `SIGTERM`/`SIGHUP`, and returns the instance to `.idle` so it may be
    /// reused for a future `startProcess` or `attachAdopted` call. When
    /// `reapIfOwned` is `true` and this process is the kernel parent of the
    /// shell, starts a silent background `waitpid` reaper (unless one is
    /// already waiting or has already reaped) so the child never remains a
    /// zombie if it exits while this process stays alive.
    public func commitHandoff(reapIfOwned: Bool = true) {
        let committed = session.withLock { state -> (
            childfd: Int32,
            writeChannel: DispatchIO?,
            reaper: LocalProcessChildReaper?,
            alreadyReaping: Bool
        )? in
            guard state.phase == .pausedForHandoff else {
                return nil
            }
            let alreadyReaping = state.ownedWaiterActive || (state.pendingExitDuringHandoff?.reaped == true)
            let result = (state.childfd, state.writeChannel, state.reaper, alreadyReaping)
            state.generation &+= 1
            state.phase = .idle
            state.childfd = -1
            state.shellPid = 0
            state.reaper = nil
            state.ownedWaiterActive = false
            state.pendingExitDuringHandoff = nil
            state.adoptedMonitor = nil
            state.processStartTime = nil
            state.pipeline = nil
            state.writeChannel = nil
#if os(macOS)
            state.childMonitor = nil
#endif
            return result
        }
        guard let committed else { return }

        committed.writeChannel?.close(flags: .stop)
        if committed.childfd >= 0 {
            close(committed.childfd)
        }
        if reapIfOwned, !committed.alreadyReaping, let reaper = committed.reaper {
            Self.startChildWaiter {
                _ = reaper.wait()
            }
        }
    }

    /// Attaches this `LocalProcess` to an already-running shell whose PTY
    /// master descriptor was received via `SCM_RIGHTS`.
    ///
    /// On `.success`, `LocalProcess` takes ownership of `childfd`. On
    /// `.failure`, the caller remains responsible for closing `childfd`.
    /// Exit status is observed with `kqueue` `EVFILT_PROC`
    /// (`NOTE_EXIT | NOTE_EXITSTATUS`) on macOS, so exit codes remain accurate
    /// even after XNU reparents the shell to `launchd` (PID 1).
    @discardableResult
    public func attachAdopted(
        childfd: Int32,
        shellPid: pid_t,
        startTime: ProcessStartTime? = nil,
        sendWinch: Bool = false
    ) -> Result<Void, LocalProcessError> {
        guard childfd >= 0, shellPid > 0 else {
            return .failure(.notRunning)
        }
        let admitted = session.withLock { state -> Bool in
            guard state.phase == .idle else { return false }
            state.phase = .starting
            return true
        }
        guard admitted else { return .failure(.alreadyRunning) }

        _ = DescriptorFlags.setCloseOnExec(childfd)
        // Ensure O_NONBLOCK is set before constructing DispatchIO so closing
        // the write channel during a later chained handoff never strips
        // O_NONBLOCK from the shared open file description.
        let adoptedFlags = fcntl(childfd, F_GETFL, 0)
        if adoptedFlags >= 0 && (adoptedFlags & O_NONBLOCK) == 0 {
            _ = fcntl(childfd, F_SETFL, adoptedFlags | O_NONBLOCK)
        }
        let writeFd = duplicateDescriptor(childfd)
        guard writeFd >= 0 else {
            let failure = errno
            finishLaunchFailure(.writeChannelFailed(failure), notify: false)
            return .failure(.writeChannelFailed(failure))
        }
        let writeChannel = DispatchIO(type: .stream, fileDescriptor: writeFd, queue: writeQueue) { _ in
            close(writeFd)
        }

        let delegate = delegateReference.withLock { $0.value }
        var size = delegate?.getWindowSize() ?? winsize()
        if size.ws_col > 0 && size.ws_row > 0 {
            _ = PseudoTerminalHelpers.setWinSize(masterPtyDescriptor: childfd, windowSize: &size)
        }

        let resolvedStartTime = startTime ?? ProcessStartTime.current(for: shellPid)
        let launch = session.withLock { state -> (
            generation: UInt64,
            terminateRequested: Bool
        ) in
            state.generation &+= 1
            let terminateRequested = state.terminateRequestedDuringStart
            state.terminateRequestedDuringStart = false
            state.phase = terminateRequested ? .terminating : .running
            state.shellPid = shellPid
            state.childfd = childfd
            state.writeChannel = writeChannel
            state.reaper = nil
            state.ownedWaiterActive = false
            state.pendingExitDuringHandoff = nil
            state.processStartTime = resolvedStartTime
            return (state.generation, terminateRequested)
        }

        deliveryCoordinator?.resetForLaunch()
        let pipeline = TerminalIOPipeline(
            fd: childfd, delegate: self, prepareDescriptor: preparePipelineDescriptor)
        session.withLock { $0.pipeline = pipeline }
        pipeline.start()

        armAdoptedExitMonitoring(generation: launch.generation, shellPid: shellPid, startTime: resolvedStartTime)

        if sendWinch {
            let fgGroup = tcgetpgrp(childfd)
            if fgGroup > 0 {
                _ = kill(-fgGroup, SIGWINCH)
            }
            if fgGroup != shellPid {
                let monitor = session.withLock { $0.adoptedMonitor }
                _ = monitor?.signal(SIGWINCH)
            }
        }

        if launch.terminateRequested {
            let monitor = session.withLock { $0.adoptedMonitor }
            _ = monitor?.signal(SIGTERM)
        }
        return .success(())
    }

    /// Sends `SIGTERM` to the child process.
    ///
    /// The session stays occupied until the child actually exits: `running`
    /// remains true, `startProcess` is refused, and `processTerminated` is
    /// delivered once the child has been reaped and its final output drained.
    /// A child that ignores `SIGTERM` therefore keeps the session occupied
    /// indefinitely; send `SIGKILL` via `shellPid` to force it, or release
    /// the instance, whose deinitializer escalates after `killEscalationDelay`.
    public func terminate() {
        let target = session.withLock { state -> (reaper: LocalProcessChildReaper?, adopted: AdoptedProcessExitMonitor?) in
            switch state.phase {
            case .starting:
                // The fork is in flight and there is no PID to signal yet.
                // Remember the request; the launch path signals once the
                // child is published.
                state.terminateRequestedDuringStart = true
                return (nil, nil)
            case .running:
                state.phase = .terminating
                return (state.reaper, state.adoptedMonitor)
            case .terminating:
                return (state.reaper, state.adoptedMonitor)
            default:
                return (nil, nil)
            }
        }
        if let reaper = target.reaper {
            reaper.signal(SIGTERM)
        } else {
            _ = target.adopted?.signal(SIGTERM)
        }
    }
    
    /**
     * Use this method to toggle the logging of data coming from the host, or pass nil to stop
     * - Parameter directory: location where the log files will be stored.
     */
    public func setHostLogging (directory: String?)
    {
        session.withLock { state in
            state.loggingDirectory = directory
            state.logFileCounter = 0
        }
    }

    /// Applies a window size only while the published pty descriptor is live.
    /// EOF and teardown take the same session lock before invalidating it.
    @discardableResult
    public func updateWindowSize(_ size: inout winsize) -> Bool {
        session.withLock { state in
            guard let primary = state.publishedPrimary else { return false }
            return PseudoTerminalHelpers.setWinSize(
                masterPtyDescriptor: primary, windowSize: &size) == 0
        }
    }
}

extension LocalProcess: TerminalIOPipelineDelegate {
    func pipeline(_ pipeline: TerminalIOPipeline, received data: Span<UInt8>) {
        let delivery = session.withLock { state
            -> (debugTotal: Int?, logPath: String?)? in
            guard state.pipeline === pipeline else { return nil }
            let debugTotal: Int?
            if state.debugIO {
                state.totalRead += data.count
                debugTotal = state.totalRead
            } else {
                debugTotal = nil
            }
            let logPath: String?
            if let directory = state.loggingDirectory {
                logPath = directory + "/log-\(state.logFileCounter)"
                state.logFileCounter += 1
            } else {
                logPath = nil
            }
            return (debugTotal, logPath)
        }
        guard let delivery else { return }
        if let debugTotal = delivery.debugTotal {
            print("[READ] count=\(data.count) received from host total=\(debugTotal)")
        }

        if let path = delivery.logPath {
            let ownedData = Data(data.copiedBytes())
            do {
                try ownedData.write(to: URL(fileURLWithPath: path))
            } catch {
                print("Got error while logging data dump to \(path): \(error)")
            }
        }

        let delegate = delegateReference.withLock { $0.value }
        if directDelivery,
           let borrowedDelegate = delegate as? LocalProcessBorrowedDataDelegate {
            borrowedDelegate.dataReceivedBorrowed(data)
            return
        }

        // Queued and compatibility delivery must own the bytes before this
        // callback returns and the ring slot becomes reusable.
        let copy = data.copiedBytes()
        if directDelivery {
            delegate?.dataReceived(slice: copy[...])
        } else if let coordinator = deliveryCoordinator {
            let delegateReference = delegateReference
            coordinator.enqueueAndWait(copy, on: dispatchQueue) { slice in
                delegateReference.withLock { $0.value }?.dataReceived(slice: slice)
            }
        } else {
            let delegateReference = delegateReference
            dispatchQueue.sync {
                let delegate = delegateReference.withLock { $0.value }
                delegate?.dataReceived(slice: copy[...])
            }
        }
    }

    func pipelineDidReachEOF(_ pipeline: TerminalIOPipeline) {
        let fallbackGeneration = session.withLock { state -> UInt64? in
            guard state.pipeline === pipeline else { return nil }
            // When `pauseForHandoff()` is preserving `childfd`, do not clobber
            // `state.childfd`: `pauseForHandoff()` determines whether `fd` was
            // preserved and handles teardown if it was closed on EOF.
            guard state.phase != .pausedForHandoff else { return nil }
            // The worker closes the descriptor after this callback. Publish
            // invalidation while it still holds its descriptor.
            state.childfd = -1
#if !os(macOS)
            // On platforms without kqueue EVFILT_PROC, PTY EOF is the exit
            // signal for adopted processes. On macOS, AdoptedProcessExitMonitor
            // observes NOTE_EXIT | NOTE_EXITSTATUS authoritatively so a live
            // process closing stdio does not falsely terminate or race kqueue.
            if state.reaper == nil, state.phase == .running || state.phase == .terminating {
                return state.generation
            }
#endif
            return nil
        }
#if !os(macOS)
        if let generation = fallbackGeneration {
            let lifecycleReference = lifecycleReference
            DispatchQueue.global(qos: .utility).async {
                lifecycleReference.withLock { $0.value }?.childDidExit(
                    generation: generation,
                    status: nil)
            }
        }
#else
        _ = fallbackGeneration
#endif
    }
}
#endif

#endif // !SWIFTTERM_EMBEDDED
