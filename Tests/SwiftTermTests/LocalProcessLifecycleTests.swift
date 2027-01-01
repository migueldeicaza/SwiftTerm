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

final class LocalProcessLifecycleTests: XCTestCase {
    func testUncheckedLaunchFailureNotifiesDelegateAndBlocksRelaunchUntilDelivery() {
        let queue = DispatchQueue(label: "SwiftTerm.launch-failure")
        queue.suspend()
        let terminated = expectation(description: "failed launch reported")
        let delegate = LifecycleDelegate()
        let terminationCount = Locked(0)
        delegate.onTermination = { terminationCount.withLock { $0 += 1 } }
        let failures = Locked<[LocalProcessError]>([])
        delegate.onFailure = { error in failures.withLock { $0.append(error) }; terminated.fulfill() }
        let process = LocalProcess(delegate: delegate, dispatchQueue: queue, duplicateDescriptor: { _ in
            errno = EMFILE
            return -1
        })
        process.startProcess(executable: "/bin/sleep", args: ["30"])
        XCTAssertFalse(process.running)
        XCTAssertTrue(process.windingDown)
        XCTAssertEqual(process.childfd, -1)
        if case .failure(.alreadyRunning) = process.startProcessChecked(executable: "/bin/true") {} else {
            XCTFail("The pending failure callback must block a new launch")
        }
        queue.resume()
        wait(for: [terminated], timeout: 5)
        XCTAssertFalse(process.windingDown)
        queue.sync {}
        XCTAssertEqual(terminationCount.withLock { $0 }, 0)
        XCTAssertEqual(failures.withLock { $0 }, [.writeChannelFailed(EMFILE)])
    }

    func testHeadlessLaunchFailureDoesNotInvokeOnEnd() {
        let queue = DispatchQueue(label: "SwiftTerm.headless-launch-failure")
        let failed = expectation(description: "headless failure reported")
        let errors = Locked<[LocalProcessError]>([])
        let endings = Locked(0)
        let terminal = HeadlessTerminal(queue: queue, onLaunchFailure: { error in
            errors.withLock { $0.append(error) }
            failed.fulfill()
        }, onEnd: { _ in endings.withLock { $0 += 1 } })
        terminal.process = LocalProcess(delegate: terminal, dispatchQueue: queue, duplicateDescriptor: { _ in
            errno = EMFILE
            return -1
        })
        terminal.process.startProcess(executable: "/bin/sh", args: ["-c", "exit 0"])
        wait(for: [failed], timeout: 5)
        queue.sync {}
        XCTAssertEqual(errors.withLock { $0 }, [.writeChannelFailed(EMFILE)])
        XCTAssertEqual(endings.withLock { $0 }, 0)
    }

    func testCheckedDescriptorFailureReturnsErrorWithoutTerminationCallback() {
        let delegate = LifecycleDelegate()
        let queue = DispatchQueue(label: "SwiftTerm.checked-failure")
        let terminations = Locked(0)
        delegate.onTermination = { terminations.withLock { $0 += 1 } }
        var failOnce = true
        let process = LocalProcess(delegate: delegate, dispatchQueue: queue, duplicateDescriptor: { fd in
            if failOnce { failOnce = false; errno = EMFILE; return -1 }
            return dup(fd)
        })
        if case .failure(.writeChannelFailed(EMFILE)) = process.startProcessChecked(executable: "/bin/sh", args: ["-c", "exit 0"]) {} else {
            XCTFail("Descriptor failure must be returned")
        }
        queue.sync {}
        XCTAssertEqual(terminations.withLock { $0 }, 0)
        XCTAssertFalse(process.running)
        XCTAssertFalse(process.windingDown)
        XCTAssertEqual(process.childfd, -1)
        let terminated = expectation(description: "successful relaunch terminated")
        delegate.onTermination = { terminations.withLock { $0 += 1 }; terminated.fulfill() }
        if case .failure(let error) = process.startProcessChecked(executable: "/bin/sh", args: ["-c", "exit 0"]) {
            XCTFail("Relaunch failed: \(error)")
        }
        wait(for: [terminated], timeout: 5)
        queue.sync {}
        XCTAssertEqual(terminations.withLock { $0 }, 1)
        XCTAssertEqual(delegate.exitCode, 0)
    }

    func testForkptyPublishesExactPIDAndNormalizedExitCode() {
        let terminated = expectation(description: "process terminated")
        let delegate = LifecycleDelegate()
        delegate.onTermination = { terminated.fulfill() }
        let process = LocalProcess(
            delegate: delegate,
            dispatchQueue: DispatchQueue(label: "SwiftTerm.LocalProcessLifecycle.exit"))

        // The child blocks on read until the test has captured its PID;
        // reading shellPid after an instantly-exiting child races the reaper
        // retiring it.
        process.startProcess(
            executable: "/bin/sh",
            args: ["-c", "read line; exit 7"],
            environment: nil,
            execName: "sh")

        let pid = process.shellPid
        XCTAssertGreaterThan(pid, 0)
        process.send(data: ArraySlice("\n".utf8))
        wait(for: [terminated], timeout: 5)
        XCTAssertEqual(delegate.exitCode, 7)
        XCTAssertFalse(process.running)
        XCTAssertEqual(process.shellPid, 0)
        XCTAssertEqual(kill(pid, 0), -1)
        XCTAssertEqual(errno, ESRCH)
    }

    func testInstantExitDeliversDataBeforeTermination() {
        let terminated = expectation(description: "process terminated")
        let events = Locked<[String]>([])
        let delegate = LifecycleDelegate()
        delegate.onData = {
            events.withLock { $0.append("data") }
        }
        delegate.onTermination = {
            events.withLock { $0.append("termination") }
            terminated.fulfill()
        }
        let process = LocalProcess(
            delegate: delegate,
            dispatchQueue: DispatchQueue(label: "SwiftTerm.LocalProcessLifecycle.instant-exit"))

        process.startProcess(
            executable: "/bin/sh",
            args: ["-c", "printf hello"],
            environment: nil,
            execName: "sh")

        wait(for: [terminated], timeout: 5)
        XCTAssertEqual(delegate.receivedData, Array("hello".utf8))
        let deliveredEvents = events.withLock { $0 }
        XCTAssertEqual(deliveredEvents.last, "termination")
        XCTAssertTrue(deliveredEvents.dropLast().allSatisfy { $0 == "data" })
    }

    func testTerminateSignalsAndReapsExactChildBeforeRelaunch() {
        let firstTermination = expectation(description: "first child terminated")
        let secondTermination = expectation(description: "replacement child terminated")
        let delegate = LifecycleDelegate()
        let terminationCount = Locked(0)
        delegate.onTermination = {
            let count = terminationCount.withLock { value in
                value += 1
                return value
            }
            if count == 1 {
                firstTermination.fulfill()
            } else {
                secondTermination.fulfill()
            }
        }
        let process = LocalProcess(
            delegate: delegate,
            dispatchQueue: DispatchQueue(label: "SwiftTerm.LocalProcessLifecycle.relaunch"))

        process.startProcess(
            executable: "/bin/sleep",
            args: ["30"],
            environment: nil,
            execName: "sleep")
        let firstPID = process.shellPid
        XCTAssertEqual(kill(firstPID, SIGSTOP), 0)
        process.terminate()
        process.startProcess(
            executable: "/usr/bin/true",
            environment: nil,
            execName: "true")

        XCTAssertEqual(process.shellPid, firstPID)
        XCTAssertEqual(kill(firstPID, SIGCONT), 0)
        wait(for: [firstTermination], timeout: 5)
        XCTAssertEqual(kill(firstPID, 0), -1)
        XCTAssertEqual(errno, ESRCH)
        XCTAssertNil(delegate.exitCode)

        process.startProcess(
            executable: "/usr/bin/true",
            environment: nil,
            execName: "true")
        wait(for: [secondTermination], timeout: 5)
        XCTAssertEqual(terminationCount.withLock { $0 }, 2)
    }

    func testReapedChildDrainsOutputBeforeCallbackDrivenRelaunch() throws {
        let payload = Data(repeating: 0x78, count: 256 * 1024)
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("SwiftTerm-LocalProcess-\(UUID().uuidString)")
        try payload.write(to: fileURL)
        defer { try? FileManager.default.removeItem(at: fileURL) }

        let secondTermination = expectation(description: "replacement child terminated")
        let delegate = LifecycleDelegate(dataDelay: 0.001)
        let process = LocalProcess(
            delegate: delegate,
            dispatchQueue: DispatchQueue(label: "SwiftTerm.LocalProcessLifecycle.drain"))
        let terminationCount = Locked(0)
        let byteCountAtFirstTermination = Locked(0)
        delegate.onTermination = {
            let count = terminationCount.withLock { value in
                value += 1
                return value
            }
            if count == 1 {
                byteCountAtFirstTermination.withLock {
                    $0 = delegate.receivedByteCount
                }
                process.startProcess(
                    executable: "/usr/bin/true",
                    environment: nil,
                    execName: "true")
            } else {
                secondTermination.fulfill()
            }
        }

        process.startProcess(
            executable: "/bin/cat",
            args: [fileURL.path],
            environment: nil,
            execName: "cat")

        wait(for: [secondTermination], timeout: 10)
        XCTAssertEqual(byteCountAtFirstTermination.withLock { $0 }, payload.count)
        XCTAssertEqual(delegate.receivedByteCount, payload.count)
        XCTAssertEqual(terminationCount.withLock { $0 }, 2)
    }

    func testDirectChildExitDoesNotWaitForDescendantPTYClosure() throws {
        let markerURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("SwiftTerm-descendant-\(UUID().uuidString)")
        try Data().write(to: markerURL)
        defer { try? FileManager.default.removeItem(at: markerURL) }

        let firstTermination = expectation(description: "direct child terminated")
        let secondTermination = expectation(description: "replacement child terminated")
        let delegate = LifecycleDelegate()
        let process = LocalProcess(
            delegate: delegate,
            dispatchQueue: DispatchQueue(label: "SwiftTerm.LocalProcessLifecycle.descendant"))
        let terminationCount = Locked(0)
        delegate.onTermination = {
            let count = terminationCount.withLock { value in
                value += 1
                return value
            }
            if count == 1 {
                firstTermination.fulfill()
                process.startProcess(
                    executable: "/usr/bin/true",
                    environment: nil,
                    execName: "true")
            } else {
                secondTermination.fulfill()
            }
        }

        process.startProcess(
            executable: "/bin/sh",
            args: ["-c", "while test -e '\(markerURL.path)'; do sleep 0.1; done &"],
            environment: nil,
            execName: "sh")

        wait(for: [firstTermination, secondTermination], timeout: 5)
        XCTAssertEqual(terminationCount.withLock { $0 }, 2)
    }

    func testDirectDeliveryRelaunchWaitsForQueuedTermination() {
        let deliveryQueue = DispatchQueue(
            label: "SwiftTerm.LocalProcessLifecycle.direct-order")
        let dataEntered = expectation(description: "direct data delivery entered")
        let queueBlocked = expectation(description: "delivery queue blocked")
        let firstTermination = expectation(description: "first termination delivered")
        let replacementData = expectation(description: "replacement data delivered")
        let secondTermination = expectation(description: "replacement termination delivered")
        let releaseData = DispatchSemaphore(value: 0)
        let unblockQueue = DispatchSemaphore(value: 0)
        let events = Locked<[String]>([])
        let delegate = LifecycleDelegate()
        let process = LocalProcess(
            delegate: delegate,
            dispatchQueue: deliveryQueue,
            directDelivery: true)
        let terminationCount = Locked(0)
        delegate.onData = {
            dataEntered.fulfill()
            releaseData.wait()
        }
        delegate.onTermination = {
            let count = terminationCount.withLock { value in
                value += 1
                return value
            }
            if count == 1 {
                events.withLock { $0.append("termination") }
                firstTermination.fulfill()
                delegate.onData = {
                    events.withLock { $0.append("data") }
                    replacementData.fulfill()
                }
                process.startProcess(
                    executable: "/bin/sh",
                    args: ["-c", "printf replacement"],
                    environment: nil,
                    execName: "sh")
            } else {
                secondTermination.fulfill()
            }
        }

        process.startProcess(
            executable: "/bin/sh",
            args: ["-c", "printf held"],
            environment: nil,
            execName: "sh")
        wait(for: [dataEntered], timeout: 5)
        defer {
            releaseData.signal()
            unblockQueue.signal()
        }

        XCTAssertTrue(waitUntil(timeout: 5) { process.shellPid == 0 })
        deliveryQueue.async {
            queueBlocked.fulfill()
            unblockQueue.wait()
        }
        wait(for: [queueBlocked], timeout: 5)
        releaseData.signal()

        XCTAssertTrue(waitUntil(timeout: 5) { !process.running })
        XCTAssertTrue(process.windingDown)
        process.startProcess(
            executable: "/bin/sh",
            args: ["-c", "printf premature"],
            environment: nil,
            execName: "sh")
        XCTAssertEqual(process.shellPid, 0)
        XCTAssertTrue(events.withLock { $0.isEmpty })

        unblockQueue.signal()
        wait(
            for: [firstTermination, replacementData, secondTermination],
            timeout: 10)
        XCTAssertEqual(events.withLock { $0.first }, "termination")
        XCTAssertEqual(terminationCount.withLock { $0 }, 2)
    }

    func testReapedChildRetiresPublicHandlesBeforeSlowOutputDrain() {
        let dataEntered = expectation(description: "data delivery entered")
        let terminated = expectation(description: "termination delivered")
        let releaseData = DispatchSemaphore(value: 0)
        let delegate = LifecycleDelegate()
        let process = LocalProcess(
            delegate: delegate,
            dispatchQueue: DispatchQueue(
                label: "SwiftTerm.LocalProcessLifecycle.retired-handles"),
            directDelivery: true)
        delegate.onData = {
            dataEntered.fulfill()
            releaseData.wait()
        }
        delegate.onTermination = { terminated.fulfill() }

        process.startProcess(
            executable: "/bin/sh",
            args: ["-c", "printf buffered-output"],
            environment: nil,
            execName: "sh")
        wait(for: [dataEntered], timeout: 5)
        defer { releaseData.signal() }

        XCTAssertTrue(waitUntil(timeout: 5) { process.shellPid == 0 })
        XCTAssertEqual(process.childfd, -1)
        XCTAssertTrue(process.running)

        process.startProcess(
            executable: "/usr/bin/true",
            environment: nil,
            execName: "true")
        XCTAssertEqual(process.shellPid, 0)

        releaseData.signal()
        wait(for: [terminated], timeout: 5)
        XCTAssertFalse(process.running)
    }

    func testDeinitTerminatesAndReapsChild() {
        let delegate = LifecycleDelegate()
        weak var releasedProcess: LocalProcess?
        var pid: pid_t = 0

        func startAndReleaseProcess() {
            let process = LocalProcess(
                delegate: delegate,
                dispatchQueue: DispatchQueue(label: "SwiftTerm.LocalProcessLifecycle.deinit"))
            process.startProcess(
                executable: "/bin/sleep",
                args: ["30"],
                environment: nil,
                execName: "sleep")
            pid = process.shellPid
            releasedProcess = process
        }
#if canImport(ObjectiveC)
        autoreleasepool(invoking: startAndReleaseProcess)
#else
        startAndReleaseProcess()
#endif

        XCTAssertNil(releasedProcess)
        XCTAssertTrue(waitUntil(timeout: 5, interval: 0.01) {
            kill(pid, 0) == -1 && errno == ESRCH
        })
    }

    func testDeinitEscalatesWhenChildIgnoresTermination() {
        let ready = expectation(description: "signal traps installed")
        let delegate = LifecycleDelegate()
        delegate.onData = { ready.fulfill() }
        weak var releasedProcess: LocalProcess?
        var process: LocalProcess? = LocalProcess(
            delegate: delegate,
            dispatchQueue: DispatchQueue(label: "SwiftTerm.LocalProcessLifecycle.deinit-escalation"))
        process?.startProcess(
            executable: "/bin/sh",
            args: ["-c", "trap '' HUP TERM; echo ready; while :; do :; done"],
            environment: nil,
            execName: "sh")
        let pid = process?.shellPid ?? 0
        releasedProcess = process

        wait(for: [ready], timeout: 5)
        process = nil

        XCTAssertNil(releasedProcess)
        XCTAssertTrue(waitUntil(timeout: 5, interval: 0.01) {
            kill(pid, 0) == -1 && errno == ESRCH
        })
    }

    func testStartProcessWhileRunningIsRefused() {
        let terminated = expectation(description: "process terminated")
        let terminationCount = Locked(0)
        let delegate = LifecycleDelegate()
        delegate.onTermination = {
            terminationCount.withLock { $0 += 1 }
            terminated.fulfill()
        }
        let process = LocalProcess(
            delegate: delegate,
            dispatchQueue: DispatchQueue(label: "SwiftTerm.LocalProcessLifecycle.second-start"))

        process.startProcess(
            executable: "/bin/sleep",
            args: ["30"],
            environment: nil,
            execName: "sleep")
        let pid = process.shellPid
        process.startProcess(
            executable: "/bin/sh",
            args: ["-c", "printf unexpected"],
            environment: nil,
            execName: "sh")

        XCTAssertEqual(process.shellPid, pid)
        XCTAssertTrue(process.running)
        process.terminate()
        wait(for: [terminated], timeout: 5)
        XCTAssertEqual(terminationCount.withLock { $0 }, 1)
        XCTAssertTrue(delegate.receivedData.isEmpty)
    }

    func testTwoConcurrentInstancesGetTheirOwnExitCodes() {
        let firstTerminated = expectation(description: "first process terminated")
        let secondTerminated = expectation(description: "second process terminated")
        let firstDelegate = LifecycleDelegate()
        let secondDelegate = LifecycleDelegate()
        firstDelegate.onTermination = { firstTerminated.fulfill() }
        secondDelegate.onTermination = { secondTerminated.fulfill() }
        let firstProcess = LocalProcess(
            delegate: firstDelegate,
            dispatchQueue: DispatchQueue(label: "SwiftTerm.LocalProcessLifecycle.concurrent.first"))
        let secondProcess = LocalProcess(
            delegate: secondDelegate,
            dispatchQueue: DispatchQueue(label: "SwiftTerm.LocalProcessLifecycle.concurrent.second"))

        firstProcess.startProcess(
            executable: "/bin/sh",
            args: ["-c", "printf first; exit 3"],
            environment: nil,
            execName: "sh")
        secondProcess.startProcess(
            executable: "/bin/sh",
            args: ["-c", "printf second; exit 5"],
            environment: nil,
            execName: "sh")

        wait(for: [firstTerminated, secondTerminated], timeout: 5)
        XCTAssertEqual(firstDelegate.exitCode, 3)
        XCTAssertEqual(secondDelegate.exitCode, 5)
        XCTAssertEqual(firstDelegate.receivedData, Array("first".utf8))
        XCTAssertEqual(secondDelegate.receivedData, Array("second".utf8))
    }

    func testNextProcessDoesNotInheritPreviousPTYWriteDescriptor() throws {
        let firstTerminated = expectation(description: "first process terminated")
        let secondTerminated = expectation(description: "descriptor probe terminated")
        let firstDelegate = LifecycleDelegate()
        let secondDelegate = LifecycleDelegate()
        firstDelegate.onTermination = { firstTerminated.fulfill() }
        secondDelegate.onTermination = { secondTerminated.fulfill() }
        let first = LocalProcess(delegate: firstDelegate)
        let second = LocalProcess(delegate: secondDelegate)
        defer {
            first.terminate()
            second.terminate()
        }
        first.startProcess(
            executable: "/bin/sh",
            args: ["-c", "read line; printf 'echo:%s' \"$line\""])
        let master = first.childfd
        XCTAssertGreaterThanOrEqual(master, 0)
        // Embedders protect the public master; the private write channel must
        // not leak an alias when another terminal forks and execs.
        XCTAssertEqual(fcntl(master, F_SETFD, FD_CLOEXEC), 0)
        var identity = stat()
        XCTAssertEqual(fstat(master, &identity), 0)
#if os(macOS)
        let descriptorDirectory = "/dev/fd"
#else
        let descriptorDirectory = "/proc/self/fd"
        // Swift's Glibc/Musl overlays do not expose the TIOCGPTN ioctl macro.
        let tiocgptn = UInt(0x80045430)
        var masterPTYNumber = UInt32.max
        XCTAssertEqual(ioctl(master, tiocgptn, &masterPTYNumber), 0)
#endif
        let aliases = try FileManager.default.contentsOfDirectory(atPath: descriptorDirectory)
            .compactMap(Int32.init)
            .filter { descriptor in
                var candidate = stat()
                guard fstat(descriptor, &candidate) == 0,
                      candidate.st_dev == identity.st_dev,
                      candidate.st_ino == identity.st_ino,
                      candidate.st_rdev == identity.st_rdev else {
                    return false
                }
#if os(Linux)
                var candidatePTYNumber = UInt32.max
                guard ioctl(descriptor, tiocgptn, &candidatePTYNumber) == 0,
                      candidatePTYNumber == masterPTYNumber else {
                    return false
                }
#endif
                return true
            }
        XCTAssertGreaterThanOrEqual(aliases.count, 2, "Both PTY descriptors must still be live")
        second.startProcess(
            executable: "/bin/sh",
            args: ["-c", """
                for fd in \(aliases.map(String.init).joined(separator: " ")); do
                    if test -t "$fd"; then
                        printf 'inherited PTY: %s' "$fd"
                        exit 1
                    fi
                done
                printf isolated
                """, "descriptor-probe"])
        wait(for: [secondTerminated], timeout: 5)
        XCTAssertEqual(secondDelegate.exitCode, 0)
        XCTAssertEqual(String(decoding: secondDelegate.receivedData, as: UTF8.self), "isolated")

        first.send(data: ArraySlice("still-connected\n".utf8))
        wait(for: [firstTerminated], timeout: 5)
        XCTAssertEqual(firstDelegate.exitCode, 0)
        XCTAssertTrue(String(decoding: firstDelegate.receivedData, as: UTF8.self)
            .contains("echo:still-connected"))
    }

    func testCheckedLaunchWriteAndResize() throws {
        let delegate = LifecycleDelegate()
        let terminated = expectation(description: "checked child exited")
        delegate.onTermination = { terminated.fulfill() }
        let process = LocalProcess(delegate: delegate)
        let launched = process.startProcessChecked(executable: "/bin/sh", args: ["-c", "read line; stty size"])
        if case .failure(.forkFailed(let code)) = launched,
           code == EPERM || code == EACCES || code == ENXIO {
            throw XCTSkip("PTY launch is unavailable in this environment: errno \(code)")
        }
        try launched.get()
        if case .failure(.alreadyRunning) = process.startProcessChecked(executable: "/bin/sh") {
            // The active session must remain unchanged.
        } else {
            XCTFail("A second launch must report an active session")
        }
        var size = winsize(ws_row: 47, ws_col: 91, ws_xpixel: 0, ws_ypixel: 0)
        XCTAssertTrue(process.updateWindowSize(&size))
        let written = expectation(description: "input write completed")
        let result = Locked<Result<Int, LocalProcessError>?>(nil)
        process.send(data: ArraySlice("\n".utf8)) { value in
            result.withLock { $0 = value }
            written.fulfill()
        }
        wait(for: [written, terminated], timeout: 5)
        XCTAssertEqual(try result.withLock { try $0?.get() }, 1)
        XCTAssertTrue(String(decoding: delegate.receivedData, as: UTF8.self).contains("47 91"))
        XCTAssertFalse(process.updateWindowSize(&size))
    }

    func testCompletionReportsInactiveProcess() {
        let delegate = LifecycleDelegate()
        let process = LocalProcess(delegate: delegate)
        let completed = expectation(description: "inactive write completed")
        let result = Locked<Result<Int, LocalProcessError>?>(nil)
        process.send(data: [1, 2, 3]) { value in
            result.withLock { $0 = value }
            completed.fulfill()
        }
        wait(for: [completed], timeout: 1)
        XCTAssertEqual(result.withLock { $0 }, .failure(.notRunning))
    }

    func testDeinitAllowsQueuedInputToDrainBeforeEscalation() throws {
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent("swiftterm-drain-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: destination) }
        let delegate = LifecycleDelegate()
        var process: LocalProcess? = LocalProcess(delegate: delegate)
        process!.killEscalationDelay = 5
        try process!.startProcessChecked(executable: "/bin/sh", args: ["-c",
            "trap '' HUP TERM; stty -echo raw; printf ready; sleep 0.2; dd bs=1 count=65536 of='\(destination.path)' 2>/dev/null"
        ]).get()
        let pid = process!.shellPid
        defer { _ = kill(-pid, SIGKILL) }
        XCTAssertTrue(waitUntil(timeout: 5, interval: 0.01) { delegate.receivedByteCount >= 5 })
        let payload = [UInt8](repeating: 65, count: 65536)
        let completed = expectation(description: "queued input drained")
        let result = Locked<Result<Int, LocalProcessError>?>(nil)
        process!.send(data: payload[...]) { value in
            result.withLock { $0 = value }
            completed.fulfill()
        }
        process = nil
        wait(for: [completed], timeout: 4)
        XCTAssertEqual(try result.withLock { try $0?.get() }, payload.count)
        XCTAssertTrue(waitUntil(timeout: 4, interval: 0.01) {
            (try? Data(contentsOf: destination).count) == payload.count
        })
        XCTAssertEqual(try Data(contentsOf: destination), Data(payload))
    }

    func testDeinitStopsBlockedWriteAfterReapWithDescendantHoldingSlave() throws {
        let delegate = LifecycleDelegate()
        var process: LocalProcess? = LocalProcess(delegate: delegate)
        try process!.startProcessChecked(executable: "/bin/sh", args: ["-c",
            "stty -echo raw; exec 9<&0; /bin/sh -c 'trap \"\" HUP TERM; while :; do sleep 1; done' & printf '%s\\n' $!; while :; do :; done"
        ]).get()
        let group = process!.shellPid
        defer { _ = kill(-group, SIGKILL) }
        XCTAssertTrue(waitUntil(timeout: 5, interval: 0.01) {
            delegate.receivedData.contains(10)
        })
        let text = String(decoding: delegate.receivedData, as: UTF8.self)
        let descendant = try XCTUnwrap(Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)), "Child output: \(text)")
        let completed = expectation(description: "write cancelled after parent reap")
        let result = Locked<Result<Int, LocalProcessError>?>(nil)
        process!.send(data: Array(repeating: UInt8(65), count: 8 * 1024 * 1024)[...]) { value in
            result.withLock { $0 = value }
            completed.fulfill()
        }
        process = nil
        wait(for: [completed], timeout: 5)
        XCTAssertEqual(kill(descendant, 0), 0, "The descendant must still hold the slave during this check")
        if case .failure(.writeFailed) = result.withLock({ $0 }) {} else {
            XCTFail("The blocked write must fail after child reap")
        }
    }

    func testPendingWriteCompletesWhenProcessIsReleased() throws {
        let ready = expectation(description: "child no longer reads input")
        let delegate = LifecycleDelegate()
        let notified = Locked(false)
        delegate.onData = {
            let first = notified.withLock { value -> Bool in
                guard !value else { return false }
                value = true
                return true
            }
            if first { ready.fulfill() }
        }
        var process: LocalProcess? = LocalProcess(delegate: delegate)
        let launched = process!.startProcessChecked(executable: "/bin/sh", args: [
            "-c", "stty -echo raw; printf ready; while :; do :; done"])
        if case .failure(.forkFailed(let code)) = launched,
           code == EPERM || code == EACCES || code == ENXIO {
            throw XCTSkip("PTY launch is unavailable in this environment: errno \(code)")
        }
        try launched.get()
        wait(for: [ready], timeout: 5)
        let completed = expectation(description: "stopped write completed")
        let result = Locked<Result<Int, LocalProcessError>?>(nil)
        process!.send(data: Array(repeating: UInt8(65), count: 8 * 1024 * 1024)[...]) { value in
            result.withLock { $0 = value }
            completed.fulfill()
        }
        process = nil
        wait(for: [completed], timeout: 5)
        if case .failure(.writeFailed(let code, let written)) = result.withLock({ $0 }) {
            XCTAssertNotEqual(code, 0)
            XCTAssertLessThan(written, 8 * 1024 * 1024)
        } else {
            XCTFail("A stopped pending write must report failure")
        }
    }

    func testCtrlCInterruptsCatWithDefaultSignals() throws {
        try checkCtrlCInterruptsCat(blocked: false, ignored: false)
    }

    func testCtrlCInterruptsCatWithInheritedBlockedSIGINT() throws {
        try checkCtrlCInterruptsCat(blocked: true, ignored: false)
    }

    func testCtrlCInterruptsCatWithInheritedIgnoredSIGINT() throws {
        try checkCtrlCInterruptsCat(blocked: false, ignored: true)
    }

    func testLookupInPathStartsProgramByName() {
        XCTAssertEqual(exitCode(of: "sh", args: ["-c", "exit 7"], lookupInPath: true), 7)
        XCTAssertEqual(exitCode(of: "sh", args: ["-c", "exit 7"]), 127,
                       "By default, the executable must be a path")
    }

    func testLookupInPathSearchesTheRightDirectories() throws {
        let name = "swiftterm-lookup-test"
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let bin = root.appendingPathComponent("bin")
        let later = root.appendingPathComponent("later")
        let plain = root.appendingPathComponent("plain")
        let directory = root.appendingPathComponent("directory")
        for url in [bin, later, plain, directory.appendingPathComponent(name)] {
            try files.createDirectory(at: url, withIntermediateDirectories: true)
        }
        for (url, mode, code) in [(bin, 0o755, 7), (later, 0o755, 8), (plain, 0o644, 9)] {
            let program = url.appendingPathComponent(name)
            try Data("#!/bin/sh\nexit \(code)\n".utf8).write(to: program)
            try files.setAttributes([.posixPermissions: mode], ofItemAtPath: program.path)
        }

        XCTAssertEqual(exitCode(
            of: name, environment: ["PATH=\(directory.path):\(plain.path):\(bin.path):\(later.path)"], lookupInPath: true), 7,
            "The first executable file must be used, not a directory or a file that is not executable")
        XCTAssertEqual(exitCode(
            of: name, environment: ["PATH=bin"], currentDirectory: root.path, lookupInPath: true), 7,
            "A relative entry starts at the child's directory")
        XCTAssertEqual(exitCode(
            of: name, environment: ["PATH=/nonexistent:"], currentDirectory: bin.path, lookupInPath: true), 7,
            "An empty entry is the child's directory")
        XCTAssertEqual(exitCode(
            of: name, environment: ["PATH=/nonexistent"], currentDirectory: bin.path, lookupInPath: true), 127,
            "A name that is not in PATH must not run from the child's directory")
        XCTAssertEqual(exitCode(
            of: "./\(name)", environment: ["PATH=/nonexistent"], currentDirectory: bin.path, lookupInPath: true), 7,
            "A name with a slash is a path")
        XCTAssertEqual(exitCode(
            of: "sh", args: ["-c", "exit 7"], environment: ["PATH=bin:/bin"], currentDirectory: "", lookupInPath: true), 7,
            "An empty directory leaves the child where it is")

        // The default environment has no PATH.
        let path = getenv("PATH").map { String(cString: $0) }
        defer { if let path { setenv("PATH", path, 1) } else { unsetenv("PATH") } }
        setenv("PATH", bin.path, 1)
        XCTAssertEqual(exitCode(of: name, lookupInPath: true), 7,
                       "Without a PATH for the child, the PATH of this process is used")
        unsetenv("PATH")
        XCTAssertEqual(exitCode(of: "sh", args: ["-c", "exit 7"], lookupInPath: true), 7,
                       "Without any PATH, the system directories are used")
    }

    func testLookupInPathGivesTheChildThePathThatWasSearched() throws {
        let files = FileManager.default
        let bin = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: bin) }
        try files.createDirectory(at: bin, withIntermediateDirectories: true)
        // Like npm, which starts with "#!/usr/bin/env node": env must find the
        // helper in the PATH of the child.
        let helper = "swiftterm-lookup-helper"
        let name = "swiftterm-lookup-env-test"
        for (program, script) in [(helper, "#!/bin/sh\nexit 7\n"), (name, "#!/usr/bin/env \(helper)\n")] {
            let url = bin.appendingPathComponent(program)
            try Data(script.utf8).write(to: url)
            try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }

        let path = getenv("PATH").map { String(cString: $0) }
        defer { if let path { setenv("PATH", path, 1) } else { unsetenv("PATH") } }
        setenv("PATH", "\(bin.path):/usr/bin:/bin", 1)
        XCTAssertEqual(exitCode(of: name, lookupInPath: true), 7,
                       "Without a PATH for the child, the child must get the PATH that was searched")
        XCTAssertEqual(exitCode(of: bin.appendingPathComponent(name).path, lookupInPath: true), 7,
                       "A program given as a path must get the same PATH")
        XCTAssertEqual(exitCode(of: bin.appendingPathComponent(name).path), 127,
                       "Without the option, the environment of the child must not change")

        let printPath = ["-c", "test \"$PATH\" = /usr/bin:/bin && exit 7"]
        XCTAssertEqual(exitCode(
            of: "sh", args: printPath, environment: ["PATH=/usr/bin:/bin"], lookupInPath: true), 7,
            "A PATH that the caller sets for the child must not change")
    }

    private func exitCode(
        of executable: String,
        args: [String] = [],
        environment: [String]? = nil,
        currentDirectory: String? = nil,
        lookupInPath: Bool? = nil
    ) -> Int32? {
        let terminated = expectation(description: "\(executable) terminated")
        let delegate = LifecycleDelegate()
        delegate.onTermination = { terminated.fulfill() }
        let process = LocalProcess(
            delegate: delegate,
            dispatchQueue: DispatchQueue(label: "SwiftTerm.LocalProcessLifecycle.lookup"))
        if let lookupInPath {
            process.startProcess(
                executable: executable,
                args: args,
                environment: environment,
                currentDirectory: currentDirectory,
                lookupInPath: lookupInPath)
        } else {
            process.startProcess(
                executable: executable,
                args: args,
                environment: environment,
                currentDirectory: currentDirectory)
        }
        withExtendedLifetime(process) { wait(for: [terminated], timeout: 5) }
        return delegate.exitCode
    }

    private func checkCtrlCInterruptsCat(blocked: Bool, ignored: Bool) throws {
        let delegate = LifecycleDelegate()
        let exited = Locked(false)
        delegate.onTermination = { exited.withLock { $0 = true } }
        let process = LocalProcess(delegate: delegate)
        defer { process.terminate() }

        // Change only the launching thread's mask. Restore the parent's
        // disposition immediately after fork, before the test waits for I/O.
        var mask = sigset_t()
        var previousMask = sigset_t()
        sigemptyset(&mask)
        if blocked { sigaddset(&mask, SIGINT) }
        XCTAssertEqual(pthread_sigmask(SIG_SETMASK, &mask, &previousMask), 0)
        var previousAction = sigaction()
        XCTAssertEqual(sigaction(SIGINT, nil, &previousAction), 0)
        _ = signal(SIGINT, ignored ? SIG_IGN : SIG_DFL)
        let launched = process.startProcessChecked(executable: "/bin/cat")
        XCTAssertEqual(sigaction(SIGINT, &previousAction, nil), 0)
        XCTAssertEqual(pthread_sigmask(SIG_SETMASK, &previousMask, nil), 0)
        try launched.get()

        let fd = process.childfd
        let pid = process.shellPid
        XCTAssertGreaterThan(pid, 0)
        XCTAssertTrue(waitUntil(timeout: 2) {
            tcgetpgrp(fd) == pid
        }, "Timed out waiting for child \(pid) to own the foreground PTY group; last value was \(tcgetpgrp(fd))")
        XCTAssertEqual(tcgetpgrp(fd), pid, "The child must own the foreground PTY group")
        var attributes = termios()
        XCTAssertEqual(tcgetattr(fd, &attributes), 0)
        XCTAssertNotEqual(attributes.c_lflag & tcflag_t(ISIG), 0)
        attributes.c_lflag &= ~tcflag_t(ECHO)
        withUnsafeMutableBytes(of: &attributes.c_cc) { $0[Int(VINTR)] = 3 }
        XCTAssertEqual(tcsetattr(fd, TCSANOW, &attributes), 0)
        process.send(data: Array("cat-ready\n".utf8)[...])
        XCTAssertTrue(waitUntil(timeout: 2) {
            String(decoding: delegate.receivedData, as: UTF8.self).contains("cat-ready")
        }, "Wait for cat to read and write, not for the PTY echo")
        process.send(data: [3])
        XCTAssertTrue(waitUntil(timeout: 1) { exited.withLock { $0 } },
                      "VINTR must interrupt cat even when the server blocks or ignores SIGINT")
        XCTAssertNil(delegate.exitCode)
    }

#if os(macOS)
    func testChildDoesNotInheritHostDescriptors() throws {
        // Inheritable, as every pipe(2) is on Darwin until its owner marks it
        // close-on-exec; another thread can be in that window at any fork.
        var descriptors: [Int32] = [-1, -1]
        XCTAssertEqual(pipe(&descriptors), 0)
        let reader = descriptors[0]
        var writer = descriptors[1]
        defer {
            close(reader)
            if writer >= 0 { close(writer) }
        }
        XCTAssertEqual(fcntl(writer, F_GETFD) & FD_CLOEXEC, 0)

        let delegate = LifecycleDelegate()
        let process = LocalProcess(
            delegate: delegate,
            dispatchQueue: DispatchQueue(label: "SwiftTerm.LocalProcessLifecycle.descriptors"))
        defer { process.terminate() }
        try process.startProcessChecked(
            executable: "/bin/sh",
            args: ["-c", "if [ -e /dev/fd/\(writer) ]; then echo INHERITED; fi; echo READY; read line"]
        ).get()
        XCTAssertTrue(waitUntil(timeout: 5) {
            String(decoding: delegate.receivedData, as: UTF8.self).contains("READY")
        })
        XCTAssertFalse(String(decoding: delegate.receivedData, as: UTF8.self).contains("INHERITED"))

        // Closing the host's writer must reach EOF while the child still runs:
        // a child holding a copy would keep the reader waiting as long as it lives.
        close(writer)
        writer = -1
        XCTAssertNotEqual(fcntl(reader, F_SETFL, fcntl(reader, F_GETFL) | O_NONBLOCK), -1)
        var byte: UInt8 = 0
        XCTAssertEqual(read(reader, &byte, 1), 0, "The PTY child must not hold the host's pipe writer")
        XCTAssertEqual(kill(process.shellPid, 0), 0)
    }
#endif

    private func waitUntil(
        timeout: TimeInterval,
        interval: TimeInterval = 0.001,
        condition: () -> Bool
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            Thread.sleep(forTimeInterval: interval)
        }
        return condition()
    }
}

private final class LifecycleDelegate: LocalProcessDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let dataDelay: TimeInterval
    private var storedExitCode: Int32?
    private var storedReceivedData: [UInt8] = []
    var onFailure: ((LocalProcessError) -> Void)?
    private var storedOnTermination: (() -> Void)?
    private var storedOnData: (() -> Void)?

    init(dataDelay: TimeInterval = 0) {
        self.dataDelay = dataDelay
    }

    var onTermination: (() -> Void)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storedOnTermination
        }
        set {
            lock.lock()
            storedOnTermination = newValue
            lock.unlock()
        }
    }

    var onData: (() -> Void)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storedOnData
        }
        set {
            lock.lock()
            storedOnData = newValue
            lock.unlock()
        }
    }

    var exitCode: Int32? {
        lock.lock()
        defer { lock.unlock() }
        return storedExitCode
    }

    var receivedByteCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return storedReceivedData.count
    }

    var receivedData: [UInt8] {
        lock.lock()
        defer { lock.unlock() }
        return storedReceivedData
    }

    func processFailedToStart(_ source: LocalProcess, error: LocalProcessError) {
        onFailure?(error)
    }

    func processTerminated(_ source: LocalProcess, exitCode: Int32?) {
        lock.lock()
        storedExitCode = exitCode
        let callback = storedOnTermination
        lock.unlock()
        callback?()
    }

    func dataReceived(slice: ArraySlice<UInt8>) {
        lock.lock()
        storedReceivedData.append(contentsOf: slice)
        let callback = storedOnData
        storedOnData = nil
        lock.unlock()
        callback?()
        if dataDelay > 0 {
            Thread.sleep(forTimeInterval: dataDelay)
        }
    }

    func getWindowSize() -> winsize {
        winsize(ws_row: 24, ws_col: 80, ws_xpixel: 640, ws_ypixel: 480)
    }
}
#endif
