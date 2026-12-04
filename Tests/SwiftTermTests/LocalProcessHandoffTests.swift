#if os(macOS) || os(Linux)
#if os(macOS)
import Darwin
#elseif canImport(Musl)
import Musl
#else
import Glibc
#endif
import Foundation
import XCTest

@testable import SwiftTerm

private final class HandoffTestDelegate: LocalProcessDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var outputBuffer = Data()
    private var onOutputChange: (() -> Void)?
    private var onExitHandler: ((Int32?) -> Void)?

    func setOnOutput(_ handler: @escaping () -> Void) {
        lock.lock()
        onOutputChange = handler
        lock.unlock()
    }

    func setOnExit(_ handler: @escaping (Int32?) -> Void) {
        lock.lock()
        onExitHandler = handler
        lock.unlock()
    }

    var outputString: String {
        lock.lock()
        defer { lock.unlock() }
        return String(decoding: outputBuffer, as: UTF8.self)
    }

    func waitForOutput(containing needle: String, timeout: TimeInterval = 5.0) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if outputString.contains(needle) {
                return true
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        return outputString.contains(needle)
    }

    func processTerminated(_ source: LocalProcess, exitCode: Int32?) {
        lock.lock()
        let handler = onExitHandler
        lock.unlock()
        handler?(exitCode)
    }

    func dataReceived(slice: ArraySlice<UInt8>) {
        lock.lock()
        outputBuffer.append(contentsOf: slice)
        let handler = onOutputChange
        lock.unlock()
        handler?()
    }

    func getWindowSize() -> winsize {
        winsize(ws_row: 24, ws_col: 80, ws_xpixel: 0, ws_ypixel: 0)
    }
}

final class LocalProcessHandoffTests: XCTestCase {
    func testPauseAndResumeRollbackPreservesLiveShell() {
        let delegate = HandoffTestDelegate()
        let exited = expectation(description: "shell exited after rollback")
        var observedExitCode: Int32?
        delegate.setOnExit { code in
            observedExitCode = code
            exited.fulfill()
        }

        let process = LocalProcess(delegate: delegate)
        let result = process.startProcessChecked(executable: "/bin/sh", args: ["-s"])
        guard case .success = result else {
            return XCTFail("Expected shell start to succeed: \(result)")
        }

        let originalPid = process.shellPid
        process.send(data: Array("echo BEFORE_PAUSE\n".utf8)[...])
        XCTAssertTrue(delegate.waitForOutput(containing: "BEFORE_PAUSE"))

        guard let paused = process.pauseForHandoff() else {
            return XCTFail("Expected pauseForHandoff to return state")
        }
        XCTAssertEqual(paused.shellPid, originalPid)
        XCTAssertGreaterThanOrEqual(paused.childfd, 0)
        XCTAssertFalse(paused.isAdopted)
        XCTAssertTrue(process.running)

        // Simulate aborted handoff: resume must keep the shell alive.
        process.resumeAfterAbortedHandoff()
        XCTAssertEqual(process.shellPid, originalPid)

        process.send(data: Array("echo AFTER_RESUME; exit 17\n".utf8)[...])
        XCTAssertTrue(delegate.waitForOutput(containing: "AFTER_RESUME"))

        wait(for: [exited], timeout: 5)
        XCTAssertEqual(observedExitCode, 17)
    }

    func testHandoffToAdoptedProcessPreservesIOExitCodeAndReapsZombieInLiveParent() {
        let delegateA = HandoffTestDelegate()
        let delegateB = HandoffTestDelegate()
        let exitedA = expectation(description: "source must NOT receive processTerminated")
        exitedA.isInverted = true
        delegateA.setOnExit { _ in exitedA.fulfill() }

        let exitedB = expectation(description: "adopted process exited with 42")
        var observedExitCode: Int32?
        delegateB.setOnExit { code in
            observedExitCode = code
            exitedB.fulfill()
        }

        var processA: LocalProcess? = LocalProcess(delegate: delegateA)
        let startResult = processA!.startProcessChecked(executable: "/bin/sh", args: ["-s"])
        guard case .success = startResult else {
            return XCTFail("Expected shell start to succeed: \(startResult)")
        }
        let shellPid = processA!.shellPid
        processA!.send(data: Array("export HANDOFF_TOKEN=kept; echo READY_A\n".utf8)[...])
        XCTAssertTrue(delegateA.waitForOutput(containing: "READY_A"))

        guard let paused = processA!.pauseForHandoff() else {
            return XCTFail("Expected pauseForHandoff to succeed")
        }

        // Duplicate FD as SCM_RIGHTS would across processes.
        let transferredFD = fcntl(paused.childfd, F_DUPFD_CLOEXEC, 0)
        XCTAssertGreaterThanOrEqual(transferredFD, 0)

        let processB = LocalProcess(delegate: delegateB)
        let attachResult = processB.attachAdopted(
            childfd: transferredFD,
            shellPid: paused.shellPid,
            startTime: paused.startTime,
            sendWinch: false
        )
        guard case .success = attachResult else {
            close(transferredFD)
            return XCTFail("Expected attachAdopted to succeed: \(attachResult)")
        }

        // Commit on A and release A — deinit must NOT send SIGTERM/SIGHUP.
        processA!.commitHandoff(reapIfOwned: true)
        XCTAssertFalse(processA!.running)
        XCTAssertEqual(processA!.childfd, -1)
        processA = nil

        // Shell must still be alive with the exact same PID and env variable.
        processB.send(data: Array("echo ADOPTED:$HANDOFF_TOKEN:$$; exit 42\n".utf8)[...])
        XCTAssertTrue(delegateB.waitForOutput(containing: "ADOPTED:kept:\(shellPid)"))

        wait(for: [exitedB], timeout: 5)
#if os(macOS)
        XCTAssertEqual(observedExitCode, 42)
#endif
        wait(for: [exitedA], timeout: 0.3)

        // Verify the silent reaper in the live parent reaped the child (no zombie).
        let deadline = Date().addingTimeInterval(2.0)
        var stillExists = true
        while Date() < deadline {
            if kill(shellPid, 0) == -1 && errno == ESRCH {
                stillExists = false
                break
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        XCTAssertFalse(stillExists, "Child PID \(shellPid) should be reaped cleanly with no zombie")
    }

    func testChainedHandoffPreservesShellAcrossThreeProcesses() {
        let delegateA = HandoffTestDelegate()
        let delegateB = HandoffTestDelegate()
        let delegateC = HandoffTestDelegate()

        let exitedC = expectation(description: "third process observed exit 7")
        var observedExitCode: Int32?
        delegateC.setOnExit { code in
            observedExitCode = code
            exitedC.fulfill()
        }

        var processA: LocalProcess? = LocalProcess(delegate: delegateA)
        guard case .success = processA!.startProcessChecked(executable: "/bin/sh", args: ["-s"]) else {
            return XCTFail("Failed to start shell")
        }
        processA!.send(data: Array("export CHAIN=ok; echo STEP1\n".utf8)[...])
        XCTAssertTrue(delegateA.waitForOutput(containing: "STEP1"))

        guard let pausedA = processA!.pauseForHandoff() else {
            return XCTFail("pauseA failed")
        }
        let fdB = fcntl(pausedA.childfd, F_DUPFD_CLOEXEC, 0)
        var processB: LocalProcess? = LocalProcess(delegate: delegateB)
        guard case .success = processB!.attachAdopted(
            childfd: fdB,
            shellPid: pausedA.shellPid,
            startTime: pausedA.startTime
        ) else {
            close(fdB)
            return XCTFail("attachB failed")
        }
        processA!.commitHandoff(reapIfOwned: true)
        processA = nil

        processB!.send(data: Array("echo STEP2:$CHAIN\n".utf8)[...])
        XCTAssertTrue(delegateB.waitForOutput(containing: "STEP2:ok"))

        guard let pausedB = processB!.pauseForHandoff() else {
            return XCTFail("pauseB failed")
        }
        XCTAssertTrue(pausedB.isAdopted)
        let fdC = fcntl(pausedB.childfd, F_DUPFD_CLOEXEC, 0)
        let processC = LocalProcess(delegate: delegateC)
        guard case .success = processC.attachAdopted(
            childfd: fdC,
            shellPid: pausedB.shellPid,
            startTime: pausedB.startTime
        ) else {
            close(fdC)
            return XCTFail("attachC failed")
        }
        processB!.commitHandoff(reapIfOwned: false)
        processB = nil

        processC.send(data: Array("echo STEP3:$CHAIN; exit 7\n".utf8)[...])
        XCTAssertTrue(delegateC.waitForOutput(containing: "STEP3:ok"))

        wait(for: [exitedC], timeout: 5)
#if os(macOS)
        XCTAssertEqual(observedExitCode, 7)
#endif
    }

    func testTerminateAdoptedProcessSignalsAndReportsNilExitCode() {
        let delegateA = HandoffTestDelegate()
        let delegateB = HandoffTestDelegate()
        let exitedB = expectation(description: "adopted process terminated by SIGTERM")
        var observedExitCode: Int32? = 99
        delegateB.setOnExit { code in
            observedExitCode = code
            exitedB.fulfill()
        }

        var processA: LocalProcess? = LocalProcess(delegate: delegateA)
        guard case .success = processA!.startProcessChecked(executable: "/bin/sleep", args: ["30"]) else {
            return XCTFail("Failed to start sleep")
        }
        guard let paused = processA!.pauseForHandoff() else {
            return XCTFail("pauseForHandoff failed")
        }
        let fdB = fcntl(paused.childfd, F_DUPFD_CLOEXEC, 0)
        let processB = LocalProcess(delegate: delegateB)
        guard case .success = processB.attachAdopted(
            childfd: fdB,
            shellPid: paused.shellPid,
            startTime: paused.startTime
        ) else {
            close(fdB)
            return XCTFail("attachAdopted failed")
        }
        processA!.commitHandoff(reapIfOwned: true)
        processA = nil

        processB.terminate()
        wait(for: [exitedB], timeout: 5)
        XCTAssertNil(observedExitCode)
    }

    /// Finding 1: Calling `pauseForHandoff()` on `DispatchQueue.main` when
    /// `directDelivery == false` must drain already-read ring slots on the
    /// main thread without deadlocking in `waitUntilStopped()`.
    func testPauseForHandoffOnMainQueueWithQueuedDeliveryDoesNotDeadlock() {
        XCTAssertTrue(Thread.isMainThread)
        let delegate = HandoffTestDelegate()
        let exited = expectation(description: "shell exited after main-queue pause/resume")
        var observedExitCode: Int32?
        delegate.setOnExit { code in
            observedExitCode = code
            exited.fulfill()
        }

        let process = LocalProcess(delegate: delegate, dispatchQueue: .main, directDelivery: false)
        guard case .success = process.startProcessChecked(executable: "/bin/sh", args: ["-s"]) else {
            return XCTFail("Failed to start shell")
        }

        // Stream bursts of output so the parse thread is actively delivering on DispatchQueue.main.
        process.send(data: Array("i=0; while [ $i -lt 500 ]; do echo LINE_$i; i=$((i+1)); done; echo BURST_DONE\n".utf8)[...])
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))

        // Must complete promptly on main thread with zero deadlock.
        guard let paused = process.pauseForHandoff() else {
            return XCTFail("Expected pauseForHandoff on main queue to succeed")
        }
        XCTAssertGreaterThanOrEqual(paused.childfd, 0)

        process.resumeAfterAbortedHandoff()
        XCTAssertTrue(delegate.waitForOutput(containing: "BURST_DONE"))

        process.send(data: Array("exit 11\n".utf8)[...])
        wait(for: [exited], timeout: 5)
        XCTAssertEqual(observedExitCode, 11)
    }

    /// Findings 2 & 3: If a shell exits while paused in `.pausedForHandoff`,
    /// `resumeAfterAbortedHandoff()` must reap it and report the real exit code.
    func testShellExitingWhilePausedIsReapedAndNotifiesOnResume() {
        let delegate = HandoffTestDelegate()
        let exited = expectation(description: "shell exit during pause delivered on resume")
        var observedExitCode: Int32?
        delegate.setOnExit { code in
            observedExitCode = code
            exited.fulfill()
        }

        let process = LocalProcess(delegate: delegate)
        guard case .success = process.startProcessChecked(
            executable: "/bin/sh",
            args: ["-c", "echo STARTED; sleep 0.2; exit 23"]
        ) else {
            return XCTFail("Failed to start shell")
        }
        let pid = process.shellPid
        XCTAssertTrue(delegate.waitForOutput(containing: "STARTED"))

        guard process.pauseForHandoff() != nil else {
            return XCTFail("Expected pauseForHandoff to succeed")
        }

        // Wait long enough for the child to exit while paused.
        RunLoop.current.run(until: Date().addingTimeInterval(0.45))

        process.resumeAfterAbortedHandoff()
        wait(for: [exited], timeout: 5)
        XCTAssertEqual(observedExitCode, 23)

        // Confirm no zombie remains.
        let deadline = Date().addingTimeInterval(2.0)
        var stillExists = true
        while Date() < deadline {
            if kill(pid, 0) == -1 && errno == ESRCH {
                stillExists = false
                break
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        XCTAssertFalse(stillExists, "Child PID \(pid) should be reaped with no zombie")
    }

    /// Finding 4: `LocalProcess` returns to `.idle` after `commitHandoff()`
    /// so the same instance can launch or adopt a new process.
    func testInstanceIsReusableAfterCommitHandoff() {
        let delegateA = HandoffTestDelegate()
        let delegateB = HandoffTestDelegate()
        let processA = LocalProcess(delegate: delegateA)

        guard case .success = processA.startProcessChecked(executable: "/bin/sh", args: ["-s"]) else {
            return XCTFail("First start failed")
        }
        processA.send(data: Array("echo FIRST\n".utf8)[...])
        XCTAssertTrue(delegateA.waitForOutput(containing: "FIRST"))

        guard let paused = processA.pauseForHandoff() else {
            return XCTFail("pauseForHandoff failed")
        }
        let fdB = fcntl(paused.childfd, F_DUPFD_CLOEXEC, 0)
        let processB = LocalProcess(delegate: delegateB)
        guard case .success = processB.attachAdopted(
            childfd: fdB,
            shellPid: paused.shellPid,
            startTime: paused.startTime
        ) else {
            close(fdB)
            return XCTFail("attachAdopted failed")
        }
        processA.commitHandoff(reapIfOwned: true)
        XCTAssertFalse(processA.running)

        // Terminate handed-off shell via B so it cleans up.
        let exitedB = expectation(description: "handed-off shell exited")
        delegateB.setOnExit { _ in exitedB.fulfill() }
        processB.send(data: Array("exit 0\n".utf8)[...])
        wait(for: [exitedB], timeout: 5)

        // Reuse processA directly — must NOT fail with .alreadyRunning.
        let exitedReuse = expectation(description: "reused process exited with 9")
        var reuseExitCode: Int32?
        delegateA.setOnExit { code in
            reuseExitCode = code
            exitedReuse.fulfill()
        }
        let reuseResult = processA.startProcessChecked(
            executable: "/bin/sh",
            args: ["-c", "echo REUSED; exit 9"]
        )
        guard case .success = reuseResult else {
            return XCTFail("Expected processA reuse to succeed after commitHandoff, got \(reuseResult)")
        }
        XCTAssertTrue(delegateA.waitForOutput(containing: "REUSED"))
        wait(for: [exitedReuse], timeout: 5)
        XCTAssertEqual(reuseExitCode, 9)
    }

#if os(macOS)
    /// Finding 5: On macOS, PTY EOF must not terminate an adopted process after
    /// 150 ms while the process is still alive; kqueue EVFILT_PROC must deliver
    /// the real exit code when the process actually exits.
    func testAdoptedProcessClosingStdioDoesNotFalselyTerminateBeforeExit() {
        let delegateA = HandoffTestDelegate()
        let delegateB = HandoffTestDelegate()
        let exitedB = expectation(description: "adopted process exited with 19 after closing stdio")
        var observedExitCode: Int32?
        var exitTimestamp: Date?
        delegateB.setOnExit { code in
            observedExitCode = code
            exitTimestamp = Date()
            exitedB.fulfill()
        }

        var processA: LocalProcess? = LocalProcess(delegate: delegateA)
        guard case .success = processA!.startProcessChecked(executable: "/bin/sh", args: ["-s"]) else {
            return XCTFail("Failed to start shell")
        }
        processA!.send(data: Array("echo READY_EOF_TEST\n".utf8)[...])
        XCTAssertTrue(delegateA.waitForOutput(containing: "READY_EOF_TEST"))

        guard let paused = processA!.pauseForHandoff() else {
            return XCTFail("pauseForHandoff failed")
        }
        let fdB = fcntl(paused.childfd, F_DUPFD_CLOEXEC, 0)
        let processB = LocalProcess(delegate: delegateB)
        guard case .success = processB.attachAdopted(
            childfd: fdB,
            shellPid: paused.shellPid,
            startTime: paused.startTime
        ) else {
            close(fdB)
            return XCTFail("attachAdopted failed")
        }
        processA!.commitHandoff(reapIfOwned: true)
        processA = nil

        // Close all PTY slave descriptors in the shell (triggering PTY EOF
        // immediately), then stay alive for 0.45s (> old 150 ms fallback) before exiting 19.
        let triggerTime = Date()
        processB.send(data: Array("exec </dev/null >/dev/null 2>&1; sleep 0.45; exit 19\n".utf8)[...])

        wait(for: [exitedB], timeout: 5)
        XCTAssertEqual(observedExitCode, 19, "Expected real kqueue exit code 19, not premature EOF nil")
        if let exitTimestamp {
            XCTAssertGreaterThanOrEqual(
                exitTimestamp.timeIntervalSince(triggerTime),
                0.35,
                "Process should not be reported exited before sleep completes"
            )
        }
    }
#endif

    /// Calling `pauseForHandoff()` from inside `dataReceived` (on either queued
    /// or direct delivery) must return `nil` immediately without re-entering
    /// `dataReceived` or deadlocking.
    func testPauseForHandoffFromInsideDataReceivedReturnsNilWithoutReentering() {
        for direct in [false, true] {
            let delegate = HandoffTestDelegate()
            let exited = expectation(description: "shell exited cleanly (direct=\(direct))")
            var observedExitCode: Int32?
            delegate.setOnExit { code in
                observedExitCode = code
                exited.fulfill()
            }

            let process = LocalProcess(
                delegate: delegate,
                dispatchQueue: direct ? nil : .main,
                directDelivery: direct
            )
            let stateLock = NSLock()
            var attempted = false
            var pausedResult: LocalProcessHandoffState?
            var reentered = false
            var insideCallback = false

            delegate.setOnOutput {
                stateLock.lock()
                if insideCallback {
                    reentered = true
                }
                insideCallback = true
                let shouldAttempt = !attempted
                if shouldAttempt {
                    attempted = true
                }
                stateLock.unlock()

                if shouldAttempt {
                    let result = process.pauseForHandoff()
                    stateLock.lock()
                    pausedResult = result
                    stateLock.unlock()
                }

                stateLock.lock()
                insideCallback = false
                stateLock.unlock()
            }

            guard case .success = process.startProcessChecked(
                executable: "/bin/sh",
                args: ["-c", "echo TRIGGER_REENTRY; echo SECOND_LINE; exit 13"]
            ) else {
                return XCTFail("Failed to start shell (direct=\(direct))")
            }

            wait(for: [exited], timeout: 5)
            stateLock.lock()
            let didAttempt = attempted
            let gotPaused = pausedResult
            let didReenter = reentered
            stateLock.unlock()

            XCTAssertTrue(didAttempt)
            XCTAssertNil(gotPaused, "pauseForHandoff inside dataReceived must return nil (direct=\(direct))")
            XCTAssertFalse(didReenter, "pauseForHandoff must not re-enter dataReceived (direct=\(direct))")
            XCTAssertEqual(observedExitCode, 13)
        }
    }

    /// Repeated pause/resume cycles followed by shell exit must keep a single
    /// active reaper and deliver the exact exit code (guards Finding 3).
    func testRepeatedPauseAndResumeCyclesPreserveExitCode() {
        let delegate = HandoffTestDelegate()
        let exited = expectation(description: "shell exited after repeated pause/resume cycles")
        var observedExitCode: Int32?
        delegate.setOnExit { code in
            observedExitCode = code
            exited.fulfill()
        }

        let process = LocalProcess(delegate: delegate)
        guard case .success = process.startProcessChecked(executable: "/bin/sh", args: ["-s"]) else {
            return XCTFail("Failed to start shell")
        }
        process.send(data: Array("echo CYCLE_START\n".utf8)[...])
        XCTAssertTrue(delegate.waitForOutput(containing: "CYCLE_START"))

        for cycle in 1...4 {
            guard process.pauseForHandoff() != nil else {
                return XCTFail("pauseForHandoff failed on cycle \(cycle)")
            }
            process.resumeAfterAbortedHandoff()
            process.send(data: Array("echo CYCLE_\(cycle)\n".utf8)[...])
            XCTAssertTrue(delegate.waitForOutput(containing: "CYCLE_\(cycle)"))
        }

        process.send(data: Array("exit 29\n".utf8)[...])
        wait(for: [exited], timeout: 5)
        XCTAssertEqual(observedExitCode, 29)
    }

    /// Racing `pauseForHandoff()` against immediate PTY EOF and child exit must
    /// always reap the child and deliver `processTerminated` with the real exit code.
    func testPauseRacingImmediateEOFAndExitNeverLosesExitOrLeavesZombie() {
        for iteration in 0..<8 {
            let delegate = HandoffTestDelegate()
            let exited = expectation(description: "exit delivered on iteration \(iteration)")
            var observedExitCode: Int32?
            delegate.setOnExit { code in
                observedExitCode = code
                exited.fulfill()
            }

            let process = LocalProcess(delegate: delegate)
            guard case .success = process.startProcessChecked(
                executable: "/bin/sh",
                args: ["-c", "exec </dev/null >/dev/null 2>&1; exit 31"]
            ) else {
                return XCTFail("Failed to start shell")
            }
            let pid = process.shellPid

            // Race pauseForHandoff against the immediate EOF/exit.
            if process.pauseForHandoff() != nil {
                process.resumeAfterAbortedHandoff()
            }

            wait(for: [exited], timeout: 5)
            XCTAssertEqual(observedExitCode, 31)

            let deadline = Date().addingTimeInterval(2.0)
            var stillExists = true
            while Date() < deadline {
                if kill(pid, 0) == -1 && errno == ESRCH {
                    stillExists = false
                    break
                }
                RunLoop.current.run(until: Date().addingTimeInterval(0.01))
            }
            XCTAssertFalse(stillExists, "Child PID \(pid) must be reaped with no zombie")
        }
    }
}
#endif
