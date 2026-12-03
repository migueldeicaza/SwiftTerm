//
//  ProcessExitMonitor.swift
//  SwiftTerm
//
//  Observes exit and controls signaling for processes adopted across an
//  SCM_RIGHTS PTY handoff (where the process is no longer a direct child of
//  this process, so waitid()/waitpid() fail with ECHILD).
//

#if !SWIFTTERM_EMBEDDED
#if !os(WASI) && !os(iOS) && !os(Windows) && !os(Android)
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif

/// Kernel start timestamp of a process (`proc_bsdinfo.pbi_start_tvsec` / `usec`
/// on Darwin).
///
/// Pairing a PID with its kernel start time proves that the PID still refers to
/// the exact same process instance across an `SCM_RIGHTS` handoff and before
/// calling `kill()`, even when `launchd` is the parent and can reap the PID.
public struct ProcessStartTime: Codable, Hashable, Sendable {
    public let seconds: UInt64
    public let microseconds: UInt64

    public init(seconds: UInt64, microseconds: UInt64) {
        self.seconds = seconds
        self.microseconds = microseconds
    }

    /// Reads the live process's start timestamp, or `nil` if the PID no longer
    /// exists or cannot be inspected on this platform.
    public static func current(for pid: pid_t) -> ProcessStartTime? {
#if os(macOS)
        guard pid > 0 else {
            return nil
        }
        var info = proc_bsdinfo()
        let expected = Int32(MemoryLayout<proc_bsdinfo>.stride)
        let bytes = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, expected)
        guard bytes == expected else {
            return nil
        }
        return ProcessStartTime(
            seconds: info.pbi_start_tvsec,
            microseconds: info.pbi_start_tvusec
        )
#else
        return nil
#endif
    }

    /// Reads the current parent PID (`pbi_ppid`) of `pid`, or `nil` if gone or
    /// unsupported on this platform.
    public static func parentPID(of pid: pid_t) -> pid_t? {
#if os(macOS)
        guard pid > 0 else {
            return nil
        }
        var info = proc_bsdinfo()
        let expected = Int32(MemoryLayout<proc_bsdinfo>.stride)
        let bytes = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, expected)
        guard bytes == expected else {
            return nil
        }
        return pid_t(info.pbi_ppid)
#else
        return nil
#endif
    }
}

/// Snapshot returned by ``LocalProcess/pauseForHandoff()``.
///
/// Ownership of `childfd` stays with ``LocalProcess`` until
/// ``LocalProcess/commitHandoff(reapIfOwned:)`` is called after the receiving
/// process acknowledges receipt.
public struct LocalProcessHandoffState: Sendable, Equatable {
    public let childfd: Int32
    public let shellPid: pid_t
    public let startTime: ProcessStartTime?
    public let isAdopted: Bool

    public init(childfd: Int32, shellPid: pid_t, startTime: ProcessStartTime?, isAdopted: Bool) {
        self.childfd = childfd
        self.shellPid = shellPid
        self.startTime = startTime
        self.isAdopted = isAdopted
    }
}

/// Thread-safe exit observer and signal gate for an adopted shell process.
///
/// On macOS, uses `kqueue` `EVFILT_PROC` with `NOTE_EXIT | NOTE_EXITSTATUS`,
/// which works on any process owned by the same UID — even after XNU reparents
/// the process to `launchd` (PID 1) — and delivers the `wait(2)`-compatible
/// exit status in `kevent.data`. Combining it with ``ProcessStartTime`` closes
/// the PID-reuse window across handoff and before signaling.
final class AdoptedProcessExitMonitor: @unchecked Sendable {
    private struct State {
        var signalAllowed = true
        var started = false
        var stopped = false
        var wakeWriteFD: Int32 = -1
    }

    let pid: pid_t
    let startTime: ProcessStartTime?

    private let state = Locked(State())
    private let signalLock = NSLock()

    init(pid: pid_t, startTime: ProcessStartTime?) {
        self.pid = pid
        self.startTime = startTime
    }

    /// Sends `sig` to the monitored process if it has not yet exited and still
    /// matches its recorded kernel start time.
    @discardableResult
    func signal(_ sig: Int32) -> Bool {
        signalLock.lock()
        defer { signalLock.unlock() }

        let allowed = state.withLock { $0.signalAllowed }
        guard allowed, pid > 0 else {
            return false
        }
        if let expectedStart = startTime {
            guard ProcessStartTime.current(for: pid) == expectedStart else {
                state.withLock { $0.signalAllowed = false }
                return false
            }
        }
        return kill(pid, sig) == 0
    }

    /// Cancels monitoring without signaling or delivering an exit callback.
    func cancel() {
        let wakeFD = state.withLock { s -> Int32 in
            s.stopped = true
            let fd = s.wakeWriteFD
            s.wakeWriteFD = -1
            return fd
        }
        if wakeFD >= 0 {
            var byte: UInt8 = 1
            _ = write(wakeFD, &byte, 1)
        }
    }

    /// Marks the process as exited (disabling future `signal()` calls) and
    /// cancels the background monitor thread.
    func markExitedAndCancel() {
        signalLock.lock()
        let wakeFD = state.withLock { s -> Int32 in
            s.signalAllowed = false
            s.stopped = true
            let fd = s.wakeWriteFD
            s.wakeWriteFD = -1
            return fd
        }
        signalLock.unlock()
        if wakeFD >= 0 {
            var byte: UInt8 = 1
            _ = write(wakeFD, &byte, 1)
        }
    }

    /// Starts observing `pid` on a dedicated background thread and invokes
    /// `onExit` at most once with the raw `wait(2)`-compatible exit status (or
    /// `nil` when unknown / already reaped).
    func start(onExit: @escaping @Sendable (Int32?) -> Void) {
#if os(macOS)
        let admitted = state.withLock { s -> Bool in
            guard !s.started, !s.stopped else {
                return false
            }
            s.started = true
            return true
        }
        guard admitted else {
            return
        }

        let thread = Thread { [self] in
            self.runKqueueLoop(onExit: onExit)
        }
        thread.name = "swiftterm-adopted-exit-monitor-\(pid)"
        thread.qualityOfService = .utility
        thread.start()
#else
        // Non-macOS adopted monitoring falls back to PTY EOF in LocalProcess.
        _ = onExit
#endif
    }

#if os(macOS)
    private func runKqueueLoop(onExit: @escaping @Sendable (Int32?) -> Void) {
        let kq = Darwin.kqueue()
        guard kq >= 0 else {
            state.withLock { $0.signalAllowed = false }
            deliverIfActive(status: nil, onExit: onExit)
            return
        }
        _ = DescriptorFlags.setCloseOnExec(kq)
        defer { Darwin.close(kq) }

        var pipeFDs: [Int32] = [-1, -1]
        guard Darwin.pipe(&pipeFDs) == 0 else {
            state.withLock { $0.signalAllowed = false }
            deliverIfActive(status: nil, onExit: onExit)
            return
        }
        let wakeRead = pipeFDs[0]
        let wakeWrite = pipeFDs[1]
        _ = DescriptorFlags.setCloseOnExec(wakeRead)
        _ = DescriptorFlags.setCloseOnExec(wakeWrite)
        _ = fcntl(wakeRead, F_SETFL, O_NONBLOCK)
        _ = fcntl(wakeWrite, F_SETFL, O_NONBLOCK)

        let stillActive = state.withLock { s -> Bool in
            if s.stopped {
                return false
            }
            s.wakeWriteFD = wakeWrite
            return true
        }
        defer {
            state.withLock { s in
                if s.wakeWriteFD == wakeWrite {
                    s.wakeWriteFD = -1
                }
            }
            Darwin.close(wakeRead)
            Darwin.close(wakeWrite)
        }
        guard stillActive else {
            return
        }

        // Verify start time before arming EVFILT_PROC to catch pre-handoff PID reuse.
        if let expectedStart = startTime {
            if let currentStart = ProcessStartTime.current(for: pid), currentStart != expectedStart {
                state.withLock { $0.signalAllowed = false }
                deliverIfActive(status: nil, onExit: onExit)
                return
            }
        }

        var changes = [
            Darwin.kevent(
                ident: UInt(wakeRead),
                filter: Int16(EVFILT_READ),
                flags: UInt16(EV_ADD | EV_ENABLE | EV_CLEAR),
                fflags: 0,
                data: 0,
                udata: nil
            ),
            Darwin.kevent(
                ident: UInt(pid),
                filter: Int16(EVFILT_PROC),
                flags: UInt16(EV_ADD | EV_ENABLE | EV_ONESHOT),
                fflags: UInt32(NOTE_EXIT) | UInt32(NOTE_EXITSTATUS),
                data: 0,
                udata: nil
            )
        ]

        var regResults = [Darwin.kevent(), Darwin.kevent()]
        var immediate = timespec(tv_sec: 0, tv_nsec: 0)
        var regCount: Int32
        repeat {
            regCount = kevent(kq, &changes, Int32(changes.count), &regResults, Int32(regResults.count), &immediate)
        } while regCount == -1 && errno == EINTR

        if regCount == -1 {
            // ESRCH means the target process already exited.
            state.withLock { $0.signalAllowed = false }
            deliverIfActive(status: nil, onExit: onExit)
            return
        }

        if regCount > 0 {
            for index in 0..<Int(regCount) {
                let ev = regResults[index]
                if ev.filter == Int16(EVFILT_READ), Int32(ev.ident) == wakeRead {
                    return
                }
                if ev.filter == Int16(EVFILT_PROC) {
                    if (ev.flags & UInt16(EV_ERROR)) != 0 {
                        state.withLock { $0.signalAllowed = false }
                        deliverIfActive(status: nil, onExit: onExit)
                        return
                    }
                    handleProcExitEvent(ev, onExit: onExit)
                    return
                }
            }
        }

        // Verify start time once more after EVFILT_PROC is armed.
        if let expectedStart = startTime {
            if let currentStart = ProcessStartTime.current(for: pid), currentStart != expectedStart {
                state.withLock { $0.signalAllowed = false }
                deliverIfActive(status: nil, onExit: onExit)
                return
            }
        }

        var event = Darwin.kevent()
        while true {
            if state.withLock({ $0.stopped }) {
                return
            }
            let count = kevent(kq, nil, 0, &event, 1, nil)
            if count == -1 {
                if errno == EINTR {
                    continue
                }
                return
            }
            guard count > 0 else {
                continue
            }
            if event.filter == Int16(EVFILT_READ), Int32(event.ident) == wakeRead {
                return
            }
            if event.filter == Int16(EVFILT_PROC) {
                handleProcExitEvent(event, onExit: onExit)
                return
            }
        }
    }

    private func handleProcExitEvent(_ event: Darwin.kevent, onExit: @escaping @Sendable (Int32?) -> Void) {
        if state.withLock({ $0.stopped }) {
            return
        }
        signalLock.lock()
        state.withLock { $0.signalAllowed = false }
        signalLock.unlock()

        let status: Int32? = (event.fflags & UInt32(NOTE_EXITSTATUS)) != 0
            ? Int32(truncatingIfNeeded: event.data)
            : nil
        deliverIfActive(status: status, onExit: onExit)
    }

    private func deliverIfActive(status: Int32?, onExit: @escaping @Sendable (Int32?) -> Void) {
        let shouldDeliver = state.withLock { s -> Bool in
            guard !s.stopped else {
                return false
            }
            s.stopped = true
            s.signalAllowed = false
            return true
        }
        if shouldDeliver {
            onExit(status)
        }
    }
#endif
}
#endif
#endif // !SWIFTTERM_EMBEDDED
