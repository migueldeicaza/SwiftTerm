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
}
#endif
