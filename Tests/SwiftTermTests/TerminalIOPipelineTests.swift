//
//  TerminalIOPipelineTests.swift
//  SwiftTermTests
//
//  Exercises the gather/parse pty read pipeline against a real openpty()
//  pair: integrity, EOF, backpressure, shutdown, latency, and bridging.
//
#if !os(iOS) && !os(Windows)
import Foundation
import Testing
@testable import SwiftTerm

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

private enum PipelineDescriptorTestError: Error {
    case couldNotCreateTemporaryFile(String)
    case couldNotOpenFile(String, Int32)
}

// Serialized: these tests assert scheduling-dependent properties (delivery
// latency, producer stalls), so they should not also compete with each other.
// They still run in parallel with other suites, which is why the assertions
// below are written to hold even on a fully loaded machine.
@Suite(.serialized)
final class TerminalIOPipelineTests {
    /// How long a wait may last before it counts as a hang. A wait ends as
    /// soon as its condition holds, so this costs a passing test nothing. Keep
    /// it far above the slowest healthy run: under Thread Sanitizer a CI
    /// machine can stop a thread for seconds.
    private static let hangLimit: TimeInterval = 60

    @Test func controllerHasCheckedSendableConformance() {
        func requireSendable<T: Sendable>(_: T.Type) {}
        requireSendable(TerminalIOPipeline.self)
    }

    @Test func localProcessDirectDeliveryArrivesOffMainAndInOrder() throws {
        let payload = Self.printablePattern(byteCount: 256 * 1024)
        let path = try Self.writeTemporaryPayload(payload)
        defer { try? FileManager.default.removeItem(atPath: path) }

        // By default LocalProcess drops output that the delegate has not taken
        // 0.5 s after the child exits. A preempted parse thread can exceed
        // that, so the tests that expect all the output raise `drainTimeout`.
        let queue = DispatchQueue(label: "swiftterm-localprocess-direct-delivery-test")
        let capture = BorrowedLocalProcessCapture()
        let process = LocalProcess(
            delegate: capture,
            dispatchQueue: queue,
            directDelivery: true)

        process.drainTimeout = Self.hangLimit
        process.startProcess(executable: "/bin/cat", args: [path])

        let received = capture.waitForBytes(payload.count, timeout: Self.hangLimit)
        #expect(received, "received \(capture.receivedData().count) of \(payload.count) bytes, terminated: \(capture.didTerminate)")
        guard received else {
            process.terminate()
            return
        }
        #expect(capture.receivedData() == payload)
        #expect(capture.deliveryCount > 0)
        #expect(capture.borrowedDeliveryCount > 0)
        #expect(capture.allDeliveriesOffMain)
        #expect(capture.waitForTermination(timeout: Self.hangLimit))
        queue.sync {}
    }

    @Test func localProcessDefaultDeliveryUsesProvidedQueue() throws {
        let payload = Self.printablePattern(byteCount: 128 * 1024)
        let path = try Self.writeTemporaryPayload(payload)
        defer { try? FileManager.default.removeItem(atPath: path) }

        let key = DispatchSpecificKey<String>()
        let queue = DispatchQueue(label: "swiftterm-localprocess-default-delivery-test")
        queue.setSpecific(key: key, value: "expected")

        let capture = LocalProcessCapture(queueKey: key, expectedQueueValue: "expected")
        let process = LocalProcess(
            delegate: capture,
            dispatchQueue: queue)

        process.drainTimeout = Self.hangLimit
        process.startProcess(executable: "/bin/cat", args: [path])

        let received = capture.waitForBytes(payload.count, timeout: Self.hangLimit)
        #expect(received, "received \(capture.receivedData().count) of \(payload.count) bytes, terminated: \(capture.didTerminate)")
        guard received else {
            process.terminate()
            return
        }
        #expect(capture.receivedData() == payload)
        #expect(capture.deliveryCount > 0)
        #expect(capture.allDeliveriesOnExpectedQueue)
        #expect(capture.waitForTermination(timeout: Self.hangLimit))
        queue.sync {}
    }

    @Test func hostLoggingOwnsBytesAfterSlotReuse() throws {
        let payload = Self.printablePattern(byteCount: 512 * 1024 + 317)
        let path = try Self.writeTemporaryPayload(payload)
        let logDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("swiftterm-host-log-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: logDirectory,
            withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(atPath: path)
            try? FileManager.default.removeItem(at: logDirectory)
        }

        let capture = BorrowedLocalProcessCapture()
        let process = LocalProcess(
            delegate: capture,
            directDelivery: true)
        process.setHostLogging(directory: logDirectory.path)
        process.drainTimeout = Self.hangLimit
        process.startProcess(executable: "/bin/cat", args: [path])

        #expect(capture.waitForBytes(payload.count, timeout: Self.hangLimit))
        #expect(capture.waitForTermination(timeout: Self.hangLimit))
        #expect(capture.borrowedDeliveryCount > 0)

        let logFiles = try FileManager.default.contentsOfDirectory(
            at: logDirectory,
            includingPropertiesForKeys: nil)
            .sorted {
                let left = Int($0.lastPathComponent.dropFirst("log-".count)) ?? 0
                let right = Int($1.lastPathComponent.dropFirst("log-".count)) ?? 0
                return left < right
            }
        var logged = Data()
        for file in logFiles {
            logged.append(try Data(contentsOf: file))
        }
        #expect(Array(logged) == payload)
    }

    @Test func localProcessNilDeliveryUsesPrivateSerialQueue() throws {
        let payload = Self.printablePattern(byteCount: 128 * 1024)
        let path = try Self.writeTemporaryPayload(payload)
        defer { try? FileManager.default.removeItem(atPath: path) }

        let key = DispatchSpecificKey<String>()
        let capture = LocalProcessCapture(queueKey: key, expectedQueueValue: "expected")
        let process = LocalProcess(delegate: capture)
        process.dispatchQueue.setSpecific(key: key, value: "expected")

        #expect(process.dispatchQueue !== DispatchQueue.main)
        process.drainTimeout = Self.hangLimit
        process.startProcess(executable: "/bin/cat", args: [path])

        let received = capture.waitForBytes(payload.count, timeout: Self.hangLimit)
        #expect(received, "received \(capture.receivedData().count) of \(payload.count) bytes, terminated: \(capture.didTerminate)")
        guard received else {
            process.terminate()
            return
        }
        #expect(capture.receivedData() == payload)
        #expect(capture.deliveryCount > 0)
        #expect(capture.allDeliveriesOffMain)
        #expect(capture.allDeliveriesOnExpectedQueue)
        #expect(capture.waitForTermination(timeout: Self.hangLimit))
        process.dispatchQueue.sync {}
    }

    @Test func queuedDelegateCanTerminateWithoutDeadlock() throws {
        let payload = Self.printablePattern(byteCount: 64 * 1024)
        let path = try Self.writeTemporaryPayload(payload)
        defer { try? FileManager.default.removeItem(atPath: path) }

        let queue = DispatchQueue(label: "swiftterm-localprocess-terminate-callback-test")
        let capture = TerminatingLocalProcessCapture()
        let process = LocalProcess(delegate: capture, dispatchQueue: queue)
        capture.attach(process)

        process.startProcess(executable: "/bin/cat", args: [path])

        #expect(capture.waitForCallbackReturn(timeout: Self.hangLimit))
        #expect(capture.waitForTermination(timeout: Self.hangLimit))
        #expect(!process.running)
    }

    @Test func integrityAndOrdering() throws {
        let payload = Self.countingPattern(byteCount: 16 * 1024 * 1024)
        let pty = try Self.makeRawPty()
        let capture = PipelineCapture()
        let pipeline = TerminalIOPipeline(fd: pty.master, delegate: capture)
        pipeline.start()

        let writer = PtyWriter(fd: pty.slave, payload: payload, chunkSizes: Self.randomChunkSizes(count: 1024))
        writer.start()

        #expect(capture.waitForEOF(timeout: Self.hangLimit))
        #expect(writer.waitUntilDone(timeout: Self.hangLimit))
        #expect(capture.receivedBytes == payload.count)
        #expect(capture.receivedData() == payload)
        #expect(pipeline.waitUntilStopped(timeout: Self.hangLimit))
    }

    @Test func integrityAndLastPartialBatch() throws {
        let payload = Self.countingPattern(byteCount: 2 * 65_536 + 317)
        let pty = try Self.makeRawPty()
        let capture = PipelineCapture()
        let pipeline = TerminalIOPipeline(fd: pty.master, delegate: capture)
        pipeline.start()

        let writer = PtyWriter(
            fd: pty.slave,
            payload: payload,
            chunkSizes: Self.randomChunkSizes(count: 128))
        writer.start()

        #expect(capture.waitForEOF(timeout: Self.hangLimit))
        #expect(writer.waitUntilDone(timeout: Self.hangLimit))
        #expect(capture.receivedBytes == payload.count)
        #expect(capture.receivedData() == payload)
        #expect(capture.deliveryCount > 0)
        #expect(pipeline.waitUntilStopped(timeout: Self.hangLimit))
    }

    @Test func eofAfterLastBatch() throws {
        let payload = Array("last batch before eof".utf8)
        let pty = try Self.makeRawPty()
        let capture = PipelineCapture()
        let pipeline = TerminalIOPipeline(fd: pty.master, delegate: capture)
        pipeline.start()

        let writer = PtyWriter(fd: pty.slave, payload: payload, chunkSizes: [payload.count])
        writer.start()

        #expect(capture.waitForEOF(timeout: Self.hangLimit))
        #expect(capture.receivedData() == payload)
        #expect(writer.waitUntilDone(timeout: Self.hangLimit))
        #expect(pipeline.waitUntilStopped(timeout: Self.hangLimit))
    }

    @Test func delegateBackpressureStallsProducerWithoutLoss() throws {
        // 512 KiB with a 50 ms delegate delay: at the ideal 64 KiB batch size
        // that is 8 batches (>= 400 ms, proving the producer was stalled by the
        // blocked delegate). Even fully starved into 1 KiB batches it is 512
        // batches (~26 s), safely under the timeout.
        let payload = Self.countingPattern(byteCount: 512 * 1024)
        let pty = try Self.makeRawPty()
        let capture = PipelineCapture(delayPerBatch: 0.05)
        let pipeline = TerminalIOPipeline(fd: pty.master, delegate: capture)
        pipeline.start()

        let writer = PtyWriter(fd: pty.slave, payload: payload, chunkSizes: [65_536])
        let start = ContinuousClock.now
        writer.start()

        #expect(capture.waitForEOF(timeout: Self.hangLimit))
        let elapsed = start.duration(to: .now)
        #expect(writer.waitUntilDone(timeout: Self.hangLimit))
        #expect(capture.receivedData() == payload)
        #expect(elapsed > .milliseconds(200))
        #expect(pipeline.waitUntilStopped(timeout: Self.hangLimit))
    }

    @Test func shutdownWakesIdlePipeline() throws {
        let pty = try Self.makeRawPty()
        let capture = PipelineCapture()
        let pipeline = TerminalIOPipeline(fd: pty.master, delegate: capture)
        pipeline.start()

        Thread.sleep(forTimeInterval: 0.02)
        let start = ContinuousClock.now
        pipeline.shutdown()

        #expect(pipeline.waitUntilStopped(timeout: Self.hangLimit))
        // Shutdown is permanent, synchronous, and idempotent.
        pipeline.shutdown()
        #expect(pipeline.waitUntilStopped(timeout: 0.01))
        let elapsed = start.duration(to: .now)
        #expect(elapsed < .seconds(5))
        #expect(!capture.didReachEOF)
        close(pty.slave)
    }

    @Test func shutdownWakesBusyPipeline() throws {
        let payload = Self.countingPattern(byteCount: 8 * 1024 * 1024)
        let pty = try Self.makeRawPty()
        let capture = PipelineCapture(delayPerBatch: 0.01)
        let pipeline = TerminalIOPipeline(fd: pty.master, delegate: capture)
        pipeline.start()

        let writer = PtyWriter(fd: pty.slave, payload: payload, chunkSizes: [65_536])
        writer.start()
        #expect(capture.waitForBytes(1, timeout: Self.hangLimit))

        pipeline.shutdown()

        #expect(pipeline.waitUntilStopped(timeout: Self.hangLimit))
        #expect(writer.waitUntilDone(timeout: Self.hangLimit))
        #expect(capture.deliveryCount > 0)
        #expect(!capture.didReachEOF)
    }

    @Test func boundedDrainReadsPendingPTYBytesBeforeShutdown() throws {
        let payload = Self.countingPattern(byteCount: 512 * 1024)
        let pty = try Self.makeRawPty()
        let capture = PipelineCapture(delayPerBatch: 0.005)
        let pipeline = TerminalIOPipeline(fd: pty.master, delegate: capture)
        pipeline.start()

        let writer = PtyWriter(
            fd: pty.slave,
            payload: payload,
            chunkSizes: [65_536],
            closeWhenDone: false)
        writer.start()
        #expect(writer.waitUntilDone(timeout: Self.hangLimit))

        #expect(pipeline.drainAvailableAndShutdown(timeout: Self.hangLimit))

        #expect(capture.receivedData() == payload)
        #expect(!capture.didReachEOF)
        #expect(pipeline.waitUntilStopped(timeout: Self.hangLimit))
        writer.closeFd()
    }

    @Test func boundedDrainReturnsWhenDelegateIsBlocked() throws {
        let payload = Array("blocked delegate".utf8)
        let pty = try Self.makeRawPty()
        let capture = BlockingPipelineCapture()
        let pipeline = TerminalIOPipeline(fd: pty.master, delegate: capture)
        pipeline.start()

        let written = payload.withUnsafeBytes { bytes in
            write(pty.slave, bytes.baseAddress, bytes.count)
        }
        #expect(written == payload.count)
        #expect(capture.waitUntilEntered(timeout: Self.hangLimit))

        let drainResult = Locked<Bool?>(nil)
        let drainReturned = DispatchSemaphore(value: 0)
        let drainThread = Thread {
            let stopped = pipeline.drainAvailableAndShutdown(timeout: 0.05)
            drainResult.withLock { $0 = stopped }
            drainReturned.signal()
        }
        drainThread.name = "swiftterm-test-bounded-drain"
        drainThread.start()

        #expect(drainReturned.wait(timeout: .now() + Self.hangLimit) == .success)
        #expect(drainResult.withLock { $0 } == false)
        capture.release()
        #expect(pipeline.waitUntilStopped(timeout: Self.hangLimit))
        close(pty.slave)
    }

    @Test func drainAfterEOFReturnsImmediately() throws {
        let payload = Array("last output before eof".utf8)
        let pty = try Self.makeRawPty()
        let capture = PipelineCapture()
        let pipeline = TerminalIOPipeline(fd: pty.master, delegate: capture)
        pipeline.start()

        let writer = PtyWriter(
            fd: pty.slave,
            payload: payload,
            chunkSizes: [payload.count])
        writer.start()

        #expect(capture.waitForEOF(timeout: Self.hangLimit))
        #expect(writer.waitUntilDone(timeout: Self.hangLimit))
        #expect(capture.receivedData() == payload)

        let start = ContinuousClock.now
        #expect(pipeline.drainAvailableAndShutdown(timeout: Self.hangLimit))
        let elapsed = start.duration(to: .now)

        // A drain that missed the end of the stream would use its whole timeout.
        #expect(elapsed < .seconds(Self.hangLimit / 2))
        #expect(pipeline.waitUntilStopped(timeout: Self.hangLimit))
    }

    @Test func releasingOwnerStopsIdleWorkers() throws {
        let pty = try Self.makeRawPty()
        let capture = PipelineCapture()
        weak var releasedPipeline: TerminalIOPipeline?

        do {
            var pipeline: TerminalIOPipeline? = TerminalIOPipeline(
                fd: pty.master,
                delegate: capture)
            releasedPipeline = pipeline
            pipeline?.start()
            Thread.sleep(forTimeInterval: 0.02)
            pipeline = nil
        }

        // Worker Thread closures retain only the low-level worker. They must
        // not keep the public owner alive and prevent its shutdown fallback.
        #expect(releasedPipeline == nil)
        close(pty.slave)
    }

    @Test func startupFailureInvalidatesBeforeCloseAndShutdownCompletion() throws {
        // Break caught: start() closes the primary and publishes zero workers
        // before pipelineDidReachEOF runs. A concurrent shutdown then completes
        // and clears the sink while invalidation is still pending.
        let pty = try Self.makeRawPty()
        let capture = EOFBlockingPipelineCapture()
        let identity = try descriptorIdentity(pty.master)
        // Open the unrelated file while the primary is live so this descriptor
        // cannot land on the former primary number. Only the reservation
        // returned by F_DUPFD_CLOEXEC below may be closed before teardown.
        let unrelatedPath = try Self.makeUnrelatedTemporaryFile()
        let unrelated = try Self.openOwnedFile(unrelatedPath)
        let unrelatedIdentity = try descriptorIdentity(unrelated)
        var reserved: Int32 = -1
        var startDone: ThreadCompletion?
        var shutdownDone: ThreadCompletion?
        defer {
            capture.releaseEOF()
            if let startDone {
                _ = startDone.wait(timeout: Self.hangLimit)
            }
            if let shutdownDone {
                _ = shutdownDone.wait(timeout: Self.hangLimit)
            }
            if reserved >= 0 {
                close(reserved)
            }
            close(unrelated)
            close(pty.slave)
            try? FileManager.default.removeItem(atPath: unrelatedPath)
        }

        do {
            let pipeline = TerminalIOPipeline(
                fd: pty.master,
                delegate: capture,
                prepareDescriptor: { _ in false })

            let startCompletion = ThreadCompletion()
            startDone = startCompletion
            let startThread = Thread {
                pipeline.start()
                startCompletion.signal()
            }
            startThread.name = "swiftterm-test-startup-failure-start"
            startThread.start()

            let eofEntered = capture.waitForEOFEntry(timeout: Self.hangLimit)
            #expect(eofEntered)
            let primaryValidWhilePaused = descriptorRefersToSameOpenFile(
                pty.master,
                as: identity)
            #expect(primaryValidWhilePaused)
            let stoppedWhilePaused = pipeline.waitUntilStopped(timeout: 0.05)
            #expect(!stoppedWhilePaused)
            let eofCountWhilePaused = capture.eofCount
            #expect(eofCountWhilePaused == 1)

            let stopCompletion = ThreadCompletion()
            shutdownDone = stopCompletion
            let shutdownThread = Thread {
                pipeline.shutdown()
                stopCompletion.signal()
            }
            shutdownThread.name = "swiftterm-test-startup-failure-shutdown"
            shutdownThread.start()

            let shutdownFinishedEarly = stopCompletion.wait(timeout: 0.2)
            #expect(!shutdownFinishedEarly)
            let primaryStillValid = descriptorRefersToSameOpenFile(
                pty.master,
                as: identity)
            #expect(primaryStillValid)
            let eofCountAfterShutdownStarted = capture.eofCount
            #expect(eofCountAfterShutdownStarted == 1)

            capture.releaseEOF()
            let startFinished = startCompletion.wait(timeout: Self.hangLimit)
            let shutdownFinished = stopCompletion.wait(timeout: Self.hangLimit)
            #expect(startFinished)
            #expect(shutdownFinished)

            let finalEOFCount = capture.eofCount
            #expect(finalEOFCount == 1)
            let callbackReturned = capture.waitForEOFCallbackReturn(timeout: Self.hangLimit)
            #expect(callbackReturned)
            let stopped = pipeline.waitUntilStopped(timeout: Self.hangLimit)
            #expect(stopped)
            let primaryClosed = !descriptorRefersToSameOpenFile(
                pty.master,
                as: identity)
            #expect(primaryClosed)

            reserved = try reserveDescriptor(at: pty.master, from: unrelated)
            let currentReservation = try descriptorIdentity(reserved)
            #expect(currentReservation == unrelatedIdentity)

            // Repeated shutdown, drain and deferred destruction must not close
            // the reservation that now occupies the former primary slot.
            pipeline.shutdown()
            let drained = pipeline.drainAvailableAndShutdown(timeout: 0.2)
            #expect(drained)
            pipeline.shutdown()
            let stoppedAgain = pipeline.waitUntilStopped(timeout: Self.hangLimit)
            #expect(stoppedAgain)
            let reservationSurvived = try descriptorIdentity(reserved) == currentReservation
            #expect(reservationSurvived)
        }

        let reservationAfterDestruction = try descriptorIdentity(reserved)
        #expect(reservationAfterDestruction == unrelatedIdentity)
    }

    @Test func startupFailureEOFCallbackCanShutDown() throws {
        // Break caught: start() calls the EOF callback while it still counts
        // two workers, on a thread that is not a worker. A shutdown() from
        // the callback then waits for itself and start() never returns.
        let pty = try Self.makeRawPty()
        defer { close(pty.slave) }
        let capture = ShutdownOnEOFCapture()
        let pipeline = TerminalIOPipeline(
            fd: pty.master,
            delegate: capture,
            prepareDescriptor: { _ in false })
        capture.pipeline = pipeline

        let startDone = ThreadCompletion()
        let startThread = Thread {
            pipeline.start()
            startDone.signal()
        }
        startThread.name = "swiftterm-test-startup-failure-shutdown-in-eof"
        startThread.start()

        let returned = startDone.wait(timeout: Self.hangLimit)
        #expect(returned)
        #expect(capture.eofCount == 1)
        #expect(pipeline.waitUntilStopped(timeout: Self.hangLimit))
    }

    @Test func shutdownBeforeStartClosesOwnedPrimaryOnlyOnce() throws {
        // Break caught: repeated shutdown or deferred destruction closes a
        // descriptor that reused the primary's old number.
        let pty = try Self.makeRawPty()
        let capture = PipelineCapture()
        let identity = try descriptorIdentity(pty.master)
        let unrelatedPath = try Self.makeUnrelatedTemporaryFile()
        let unrelated = try Self.openOwnedFile(unrelatedPath)
        let unrelatedIdentity = try descriptorIdentity(unrelated)
        var reserved: Int32 = -1
        defer {
            if reserved >= 0 {
                close(reserved)
            }
            close(unrelated)
            close(pty.slave)
            try? FileManager.default.removeItem(atPath: unrelatedPath)
        }

        do {
            let pipeline = TerminalIOPipeline(fd: pty.master, delegate: capture)
            pipeline.shutdown()
            pipeline.shutdown()
            let primaryClosed = !descriptorRefersToSameOpenFile(
                pty.master,
                as: identity)
            #expect(primaryClosed)

            reserved = try reserveDescriptor(at: pty.master, from: unrelated)
            let currentReservation = try descriptorIdentity(reserved)
            #expect(currentReservation == unrelatedIdentity)

            pipeline.shutdown()
            let drained = pipeline.drainAvailableAndShutdown(timeout: 0.2)
            #expect(drained)
            pipeline.shutdown()
            let stopped = pipeline.waitUntilStopped(timeout: Self.hangLimit)
            #expect(stopped)
            let reservationSurvived = try descriptorIdentity(reserved) == currentReservation
            #expect(reservationSurvived)
        }

        let reservationAfterDestruction = try descriptorIdentity(reserved)
        #expect(reservationAfterDestruction == unrelatedIdentity)
        let didReachEOF = capture.didReachEOF
        #expect(!didReachEOF)
    }

    @Test func drainBeforeStartClosesOwnedPrimaryOnlyOnce() throws {
        // Break caught: drain/shutdown before workers start closes the primary
        // more than once or closes a later reservation at its old number.
        let pty = try Self.makeRawPty()
        let capture = PipelineCapture()
        let identity = try descriptorIdentity(pty.master)
        let unrelatedPath = try Self.makeUnrelatedTemporaryFile()
        let unrelated = try Self.openOwnedFile(unrelatedPath)
        let unrelatedIdentity = try descriptorIdentity(unrelated)
        var reserved: Int32 = -1
        defer {
            if reserved >= 0 {
                close(reserved)
            }
            close(unrelated)
            close(pty.slave)
            try? FileManager.default.removeItem(atPath: unrelatedPath)
        }

        do {
            let pipeline = TerminalIOPipeline(fd: pty.master, delegate: capture)
            let firstDrain = pipeline.drainAvailableAndShutdown(timeout: 0.5)
            #expect(firstDrain)
            let primaryClosed = !descriptorRefersToSameOpenFile(
                pty.master,
                as: identity)
            #expect(primaryClosed)

            reserved = try reserveDescriptor(at: pty.master, from: unrelated)
            let currentReservation = try descriptorIdentity(reserved)
            #expect(currentReservation == unrelatedIdentity)

            let secondDrain = pipeline.drainAvailableAndShutdown(timeout: 0.2)
            #expect(secondDrain)
            pipeline.shutdown()
            let stopped = pipeline.waitUntilStopped(timeout: Self.hangLimit)
            #expect(stopped)
            let reservationSurvived = try descriptorIdentity(reserved) == currentReservation
            #expect(reservationSurvived)
        }

        let reservationAfterDestruction = try descriptorIdentity(reserved)
        #expect(reservationAfterDestruction == unrelatedIdentity)
        let didReachEOF = capture.didReachEOF
        #expect(!didReachEOF)
    }

    /// The 3 ms delay lets the gather thread find the pty empty and wait for
    /// less than `idleGapNs`, but for longer than `warmupNs`.
    @Test(arguments: [0, 0.003])
    func interactiveTrickleIsDeliveredImmediately(writeDelay: TimeInterval) throws {
        // The property: a tiny write is delivered on its own, without the
        // pipeline waiting for more input or for EOF. The slave stays open, so
        // if the trickle fast path were broken this would time out rather than
        // flake under load (no wall-clock assertion on purpose).
        let payload = Array("hello".utf8)
        let pty = try Self.makeRawPty()
        let capture = PipelineCapture()
        let pipeline = TerminalIOPipeline(fd: pty.master, delegate: capture)
        pipeline.start()

        let writer = PtyWriter(fd: pty.slave, payload: payload, chunkSizes: [payload.count], closeWhenDone: false)
        Thread.sleep(forTimeInterval: writeDelay)
        writer.start()

        #expect(capture.waitForBytes(payload.count, timeout: Self.hangLimit))
        #expect(!capture.didReachEOF)
        #expect(capture.receivedData() == payload)
        // The first read after idle never waits to coalesce with more.
        #expect(pipeline.coalescingNaps == 0)

        writer.closeFd()
        #expect(capture.waitForEOF(timeout: Self.hangLimit))
        #expect(writer.waitUntilDone(timeout: Self.hangLimit))
        #expect(pipeline.waitUntilStopped(timeout: Self.hangLimit))
    }

    @Test func saturatedStreamBridgesIntoLargeBatches() throws {
        let payload = Self.countingPattern(byteCount: 4 * 1024 * 1024)
        let pty = try Self.makeRawPty()
        let capture = PipelineCapture()
        let pipeline = TerminalIOPipeline(fd: pty.master, delegate: capture)
        pipeline.start()

        let writer = PtyWriter(fd: pty.slave, payload: payload, chunkSizes: [65_536])
        writer.start()

        #expect(capture.waitForEOF(timeout: Self.hangLimit))
        #expect(writer.waitUntilDone(timeout: Self.hangLimit))
        #expect(capture.receivedData() == payload)
        // Bridging is what carries a batch past the ~1 KiB-per-read kernel tty
        // cap (the inner gather loop alone stops at the first EAGAIN). Assert
        // on the largest batch: the mean collapses when the gather thread is
        // preempted by parallel test suites, but a saturated stream must
        // produce at least one well-bridged batch even on a loaded machine.
        let largest = capture.maxBatchSize
        print("saturated stream: mean batch \(Int(capture.meanBatchSize)) bytes, max \(largest) bytes")
#if canImport(Darwin)
        #expect(largest >= 8_192)
#else
        #expect(largest > 2_048)
#endif
        #expect(pipeline.waitUntilStopped(timeout: Self.hangLimit))
    }

    /// A line-buffered program: thousands of tiny writes back to back. Each
    /// lands as its own small read unless the gather thread coalesces them.
    @Test func sustainedTinyWritesCoalesceIntoFewerBatches() throws {
        let chunk = 8
        let writes = 100_000
        let payload = Self.printablePattern(byteCount: chunk * writes)
        let pty = try Self.makeRawPty()
        let capture = PipelineCapture()
        let pipeline = TerminalIOPipeline(fd: pty.master, delegate: capture)
        pipeline.start()

        let writer = PtyWriter(fd: pty.slave, payload: payload, chunkSizes: [chunk])
        writer.start()

        #expect(capture.waitForEOF(timeout: Self.hangLimit))
        #expect(writer.waitUntilDone(timeout: Self.hangLimit))
        #expect(capture.receivedData() == payload)
        // How much coalescing gathers depends on scheduling, so the count is
        // reported rather than asserted; that it happened at all is not.
        print("tiny writes: \(capture.deliveryCount) batches for \(writes) writes, mean \(Int(capture.meanBatchSize)) bytes, \(pipeline.coalescingNaps) naps")
        #expect(pipeline.coalescingNaps > 0)
        #expect(pipeline.waitUntilStopped(timeout: Self.hangLimit))
    }

    // MARK: When the gather thread naps

    private static let streamStart: UInt64 = 1_000_000_000_000

    /// A coalescer whose input has flowed for `duration`: a batch every 10 µs,
    /// each after a 2 µs wait. Returns it at the start of the next batch.
    private static func streaming(for duration: UInt64) -> (coalescer: TerminalIOCoalescer, now: UInt64) {
        var coalescer = TerminalIOCoalescer()
        var now = streamStart
        coalescer.beginBatch(at: now, afterIdle: .max)
        while now - streamStart < duration {
            now += 10_000
            coalescer.published(bridged: false)
            coalescer.beginBatch(at: now, afterIdle: 2_000)
        }
        return (coalescer, now)
    }

    @Test func firstReadAfterIdleIsNeverHeld() {
        var fresh = TerminalIOCoalescer()
        fresh.beginBatch(at: Self.streamStart, afterIdle: .max)
        let heldFresh = fresh.shouldNap(total: 5, now: Self.streamStart + 5_000)
        #expect(!heldFresh)

        var coalescer = Self.streaming(for: 10_000_000).coalescer
        let now = Self.streamStart + 60_000_000
        coalescer.beginBatch(at: now, afterIdle: 50_000_000)
        let heldAfterIdle = coalescer.shouldNap(total: 5, now: now + 5_000)
        #expect(!heldAfterIdle)
    }

    /// The gather thread reads before it waits, so the first batch can be
    /// empty. The wait that follows belongs to no stream, however short it is.
    @Test func waitingForTheFirstInputDoesNotWarmAStream() {
        var coalescer = TerminalIOCoalescer()
        coalescer.beginBatch(at: Self.streamStart, afterIdle: .max)
        let heldEmpty = coalescer.shouldNap(total: 0, now: Self.streamStart + 5_000)
        #expect(!heldEmpty)

        let wait: UInt64 = 3_000_000
        #expect(wait >= TerminalIOCoalescer.warmupNs && wait < TerminalIOCoalescer.idleGapNs)
        let now = Self.streamStart + wait
        coalescer.beginBatch(at: now, afterIdle: wait)
        let heldFirst = coalescer.shouldNap(total: 5, now: now + 5_000)
        #expect(!heldFirst)
    }

    /// An echo, or any burst shorter than the warm-up, goes out as before.
    @Test func aStreamNapsOnlyOnceWarm() {
        let young = Self.streaming(for: TerminalIOCoalescer.warmupNs - 100_000)
        var youngCoalescer = young.coalescer
        let heldYoung = youngCoalescer.shouldNap(total: 40, now: young.now + 5_000)
        #expect(!heldYoung)

        let warm = Self.streaming(for: TerminalIOCoalescer.warmupNs)
        var warmCoalescer = warm.coalescer
        let heldWarm = warmCoalescer.shouldNap(total: 40, now: warm.now + 5_000)
        #expect(heldWarm)
    }

    /// Waiting for input, not the time between batches, ends a stream: a batch
    /// that took long to fill, as a bridged one can, leaves the stream warm.
    @Test func onlyAnIdleWaitEndsAStream() {
        let stream = Self.streaming(for: 5_000_000)
        var coalescer = stream.coalescer
        let afterSlowBatch = stream.now + 3_000_000
        coalescer.beginBatch(at: afterSlowBatch, afterIdle: 0)
        let heldAfterSlowBatch = coalescer.shouldNap(total: 40, now: afterSlowBatch + 5_000)
        #expect(heldAfterSlowBatch)

        let afterPause = afterSlowBatch + 2_000_000
        coalescer.beginBatch(at: afterPause, afterIdle: TerminalIOCoalescer.idleGapNs)
        let heldAfterPause = coalescer.shouldNap(total: 40, now: afterPause + 5_000)
        #expect(!heldAfterPause)
    }

    @Test func aNapThatBringsNothingEndsTheBatch() {
        let stream = Self.streaming(for: 5_000_000)
        var coalescer = stream.coalescer
        let now = stream.now
        let heldEmpty = coalescer.shouldNap(total: 0, now: now + 5_000)
        #expect(!heldEmpty)
        let heldFirst = coalescer.shouldNap(total: 40, now: now + 5_000)
        #expect(heldFirst)
        let heldGrown = coalescer.shouldNap(total: 300, now: now + 30_000)
        #expect(heldGrown)
        let heldUnchanged = coalescer.shouldNap(total: 300, now: now + 55_000)
        #expect(!heldUnchanged)

        coalescer.beginBatch(at: now + 60_000, afterIdle: 2_000)
        let heldNext = coalescer.shouldNap(total: 40, now: now + 70_000)
        #expect(heldNext)
    }

    @Test func aBatchIsHeldNoLongerThanItsBound() {
        let stream = Self.streaming(for: 5_000_000)
        var coalescer = stream.coalescer
        let now = stream.now
        let hold = TerminalIOCoalescer.holdNs
        let heldInside = coalescer.shouldNap(total: 40, now: now + hold - 100_000)
        #expect(heldInside)
        let heldAtBound = coalescer.shouldNap(total: 80, now: now + hold)
        #expect(!heldAtBound)
    }

    /// In a stream of large writes a small read is the tail of one of them:
    /// holding it back would join it to the next, so it goes out as before.
    @Test func aSmallReadAfterABridgedBatchIsNotHeld() {
        let stream = Self.streaming(for: 5_000_000)
        var coalescer = stream.coalescer
        var now = stream.now
        coalescer.published(bridged: true)
        coalescer.beginBatch(at: now, afterIdle: 2_000)
        let heldTail = coalescer.shouldNap(total: 300, now: now + 5_000)
        #expect(!heldTail)

        coalescer.published(bridged: false)
        now += 30_000
        coalescer.beginBatch(at: now, afterIdle: 2_000)
        let heldAfterSmall = coalescer.shouldNap(total: 40, now: now + 5_000)
        #expect(heldAfterSmall)
    }

    /// A batch gathered by napping ends at the bridge threshold rather than
    /// bridging; one that never napped bridges as before.
    @Test func aNappedBatchEndsAtTheBridge() {
        let stream = Self.streaming(for: 5_000_000)
        var coalescer = stream.coalescer
        #expect(!coalescer.batchNapped)
        let held = coalescer.shouldNap(total: 900, now: stream.now + 5_000)
        #expect(held)
        #expect(coalescer.batchNapped)

        coalescer.beginBatch(at: stream.now + 30_000, afterIdle: 2_000)
        #expect(!coalescer.batchNapped)
    }

    /// Ends a batch whose last nap, taken at `total` bytes, brought `yield`.
    private static func nappedBatch(
        _ coalescer: inout TerminalIOCoalescer, at now: UInt64, total: Int = 100, yield: Int
    ) -> Bool {
        coalescer.beginBatch(at: now, afterIdle: 2_000)
        let held = coalescer.shouldNap(total: total, now: now + 5_000)
        coalescer.endNappedBatch(total: total + yield, now: now + 30_000)
        return held
    }

    /// A writer that fills the pty within every nap, like `cat`, or a machine
    /// too busy to wake on time, stops the stream napping for a while.
    @Test func twoSaturatingNapsInARowBackOff() {
        let stream = Self.streaming(for: 5_000_000)
        var coalescer = stream.coalescer
        var now = stream.now
        let full = TerminalIOCoalescer.saturatingNapBytes
        let first = Self.nappedBatch(&coalescer, at: now, yield: full)
        now += 40_000
        let second = Self.nappedBatch(&coalescer, at: now, yield: full)
        #expect(first && second)

        now += 40_000
        coalescer.beginBatch(at: now, afterIdle: 2_000)
        let heldInBackoff = coalescer.shouldNap(total: 100, now: now + 5_000)
        #expect(!heldInBackoff)

        now += TerminalIOCoalescer.backoffNs
        coalescer.beginBatch(at: now, afterIdle: 2_000)
        let heldAfterBackoff = coalescer.shouldNap(total: 100, now: now + 5_000)
        #expect(heldAfterBackoff)
    }

    /// `seq` sometimes fills the pty in one nap when it is preempted; one at a
    /// time never stops the stream napping.
    @Test func aLoneSaturatingNapIsForgiven() {
        let stream = Self.streaming(for: 5_000_000)
        var coalescer = stream.coalescer
        var now = stream.now
        let full = TerminalIOCoalescer.saturatingNapBytes
        for _ in 0..<4 {
            _ = Self.nappedBatch(&coalescer, at: now, yield: full)
            now += 40_000
            _ = Self.nappedBatch(&coalescer, at: now, yield: 200)
            now += 40_000
        }
        coalescer.beginBatch(at: now, afterIdle: 2_000)
        let held = coalescer.shouldNap(total: 100, now: now + 5_000)
        #expect(held)
    }

    /// An idle terminal starts over: a new stream is not held to the backoff
    /// of the one before it, only to the warm-up.
    @Test func goingIdleClearsTheBackoff() {
        let stream = Self.streaming(for: 5_000_000)
        var coalescer = stream.coalescer
        var now = stream.now
        let full = TerminalIOCoalescer.saturatingNapBytes
        _ = Self.nappedBatch(&coalescer, at: now, yield: full)
        now += 40_000
        _ = Self.nappedBatch(&coalescer, at: now, yield: full)

        now += 2_000_000
        coalescer.beginBatch(at: now, afterIdle: TerminalIOCoalescer.idleGapNs)
        coalescer.published(bridged: false)
        now += TerminalIOCoalescer.warmupNs
        coalescer.beginBatch(at: now, afterIdle: 2_000)
        let held = coalescer.shouldNap(total: 100, now: now + 5_000)
        #expect(held)
    }

    private static func makeRawPty() throws -> (master: Int32, slave: Int32) {
        var master: Int32 = -1
        var slave: Int32 = -1
        guard openpty(&master, &slave, nil, nil, nil) == 0 else {
            throw POSIXError(.init(rawValue: errno) ?? .EIO)
        }

        var terminalSettings = termios()
        if tcgetattr(slave, &terminalSettings) == 0 {
            cfmakeraw(&terminalSettings)
            _ = tcsetattr(slave, TCSANOW, &terminalSettings)
        }
        return (master, slave)
    }

    private static func makeUnrelatedTemporaryFile() throws -> String {
        let path = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("swiftterm-pipeline-reservation-\(UUID().uuidString).dat")
            .path
        guard FileManager.default.createFile(
            atPath: path,
            contents: Data("reserved".utf8)) else {
            throw PipelineDescriptorTestError.couldNotCreateTemporaryFile(path)
        }
        return path
    }

    private static func openOwnedFile(_ path: String) throws -> Int32 {
        let fd = open(path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else {
            throw PipelineDescriptorTestError.couldNotOpenFile(path, errno)
        }
        return fd
    }

    private static func countingPattern(byteCount: Int) -> [UInt8] {
        // The period is prime, so blocks swapped at a read or slot boundary
        // (a power of two) do not match. Appending whole periods keeps large
        // payloads cheap in a debug build under Thread Sanitizer.
        let period = Array(0..<UInt8(251))
        var result: [UInt8] = []
        result.reserveCapacity(byteCount + period.count)
        while result.count < byteCount {
            result.append(contentsOf: period)
        }
        result.removeLast(result.count - byteCount)
        return result
    }

    private static func printablePattern(byteCount: Int) -> [UInt8] {
        let alphabet = Array("SwiftTerm-LocalProcess-direct-delivery-0123456789-".utf8)
        var result: [UInt8] = []
        result.reserveCapacity(byteCount)
        while result.count < byteCount {
            result.append(contentsOf: alphabet.prefix(byteCount - result.count))
        }
        return result
    }

    private static func writeTemporaryPayload(_ payload: [UInt8]) throws -> String {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("swiftterm-localprocess-\(UUID().uuidString).txt")
        try Data(payload).write(to: url, options: .atomic)
        return url.path
    }

    private static func randomChunkSizes(count: Int) -> [Int] {
        var seed: UInt64 = 0x5eed
        var result: [Int] = []
        result.reserveCapacity(count)
        for _ in 0..<count {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            result.append(Int(seed % 65_521) + 1)
        }
        return result
    }
}

private class LocalProcessCapture: LocalProcessDelegate {
    private let condition = NSCondition()
    private let queueKey: DispatchSpecificKey<String>?
    private let expectedQueueValue: String?
    private var received: [UInt8] = []
    private var deliveryThreadsWereMain: [Bool] = []
    private var deliveryQueueMatches: [Bool] = []
    private var terminated = false

    init(queueKey: DispatchSpecificKey<String>? = nil, expectedQueueValue: String? = nil) {
        self.queueKey = queueKey
        self.expectedQueueValue = expectedQueueValue
    }

    var deliveryCount: Int {
        condition.lock()
        let count = deliveryThreadsWereMain.count
        condition.unlock()
        return count
    }

    var allDeliveriesOffMain: Bool {
        condition.lock()
        let values = deliveryThreadsWereMain
        condition.unlock()
        return !values.isEmpty && values.allSatisfy { !$0 }
    }

    var allDeliveriesOnExpectedQueue: Bool {
        condition.lock()
        let values = deliveryQueueMatches
        condition.unlock()
        return !values.isEmpty && values.allSatisfy { $0 }
    }

    func processTerminated(_ source: LocalProcess, exitCode: Int32?) {
        condition.lock()
        terminated = true
        condition.broadcast()
        condition.unlock()
    }

    func dataReceived(slice: ArraySlice<UInt8>) {
        record(Array(slice))
    }

    fileprivate func record(_ bytes: [UInt8]) {
        condition.lock()
        received.append(contentsOf: bytes)
        deliveryThreadsWereMain.append(Thread.isMainThread)
        if let queueKey, let expectedQueueValue {
            deliveryQueueMatches.append(DispatchQueue.getSpecific(key: queueKey) == expectedQueueValue)
        }
        condition.broadcast()
        condition.unlock()
    }

    func getWindowSize() -> winsize {
        winsize(ws_row: 24, ws_col: 80, ws_xpixel: 640, ws_ypixel: 384)
    }

    func receivedData() -> [UInt8] {
        condition.lock()
        let copy = received
        condition.unlock()
        return copy
    }

    var didTerminate: Bool {
        condition.lock()
        defer { condition.unlock() }
        return terminated
    }

    /// Termination follows the last delivery, so a short count is final then.
    func waitForBytes(_ count: Int, timeout: TimeInterval) -> Bool {
        _ = wait(timeout: timeout) {
            self.received.count >= count || self.terminated
        }
        return receivedData().count >= count
    }

    func waitForTermination(timeout: TimeInterval) -> Bool {
        wait(timeout: timeout) {
            self.terminated
        }
    }

    private func wait(timeout: TimeInterval, predicate: () -> Bool) -> Bool {
        let limit = Date().addingTimeInterval(timeout)
        condition.lock()
        while !predicate() {
            if !condition.wait(until: limit) {
                condition.unlock()
                return false
            }
        }
        condition.unlock()
        return true
    }
}

private final class BorrowedLocalProcessCapture:
    LocalProcessCapture, LocalProcessBorrowedDataDelegate
{
    private let borrowedCount = Locked(0)

    var borrowedDeliveryCount: Int {
        borrowedCount.withLock { $0 }
    }

    func dataReceivedBorrowed(_ bytes: Span<UInt8>) {
        borrowedCount.withLock { $0 += 1 }
        record(bytes.copiedBytes())
    }
}

private struct WeakTestLocalProcessReference {
    weak var value: LocalProcess?
}

private final class TerminatingLocalProcessCapture: LocalProcessDelegate {
    private let process = Locked(WeakTestLocalProcessReference())
    private let condition = NSCondition()
    private var callbackReturned = false
    private var terminated = false

    func attach(_ process: LocalProcess) {
        self.process.withLock { $0.value = process }
    }

    func processTerminated(_ source: LocalProcess, exitCode: Int32?) {
        condition.lock()
        terminated = true
        condition.broadcast()
        condition.unlock()
    }

    func dataReceived(slice: ArraySlice<UInt8>) {
        let process = process.withLock { $0.value }
        process?.terminate()

        condition.lock()
        callbackReturned = true
        condition.broadcast()
        condition.unlock()
    }

    func getWindowSize() -> winsize {
        winsize(ws_row: 24, ws_col: 80, ws_xpixel: 640, ws_ypixel: 384)
    }

    func waitForCallbackReturn(timeout: TimeInterval) -> Bool {
        wait(timeout: timeout) { callbackReturned }
    }

    func waitForTermination(timeout: TimeInterval) -> Bool {
        wait(timeout: timeout) { terminated }
    }

    private func wait(timeout: TimeInterval, predicate: () -> Bool) -> Bool {
        let limit = Date().addingTimeInterval(timeout)
        condition.lock()
        while !predicate() {
            if !condition.wait(until: limit) {
                condition.unlock()
                return false
            }
        }
        condition.unlock()
        return true
    }
}

private final class PipelineCapture: TerminalIOPipelineDelegate {
    private let condition = NSCondition()
    private let delayPerBatch: TimeInterval
    private var received: [UInt8] = []
    private var batchSizes: [Int] = []
    private var deliveries = 0
    private(set) var didReachEOF = false

    init(delayPerBatch: TimeInterval = 0) {
        self.delayPerBatch = delayPerBatch
    }

    var receivedBytes: Int {
        condition.lock()
        let count = received.count
        condition.unlock()
        return count
    }

    var meanBatchSize: Double {
        condition.lock()
        let sizes = batchSizes
        condition.unlock()
        guard !sizes.isEmpty else {
            return 0
        }
        return Double(sizes.reduce(0, +)) / Double(sizes.count)
    }

    var maxBatchSize: Int {
        condition.lock()
        let largest = batchSizes.max() ?? 0
        condition.unlock()
        return largest
    }

    var deliveryCount: Int {
        condition.lock()
        let count = deliveries
        condition.unlock()
        return count
    }

    func receivedData() -> [UInt8] {
        condition.lock()
        let copy = received
        condition.unlock()
        return copy
    }

    func waitForBytes(_ count: Int, timeout: TimeInterval) -> Bool {
        wait(timeout: timeout) {
            self.received.count >= count
        }
    }

    func waitForEOF(timeout: TimeInterval) -> Bool {
        wait(timeout: timeout) {
            self.didReachEOF
        }
    }

    func pipeline(_ pipeline: TerminalIOPipeline, received data: Span<UInt8>) {
        // Not copiedBytes(): its loop over each byte dominates the large
        // transfers in a debug build under Thread Sanitizer.
        record(data.withUnsafeBufferPointer { Array($0) })
    }

    private func record(_ data: [UInt8]) {
        if delayPerBatch > 0 {
            Thread.sleep(forTimeInterval: delayPerBatch)
        }
        condition.lock()
        received.append(contentsOf: data)
        batchSizes.append(data.count)
        deliveries += 1
        condition.broadcast()
        condition.unlock()
    }

    func pipelineDidReachEOF(_ pipeline: TerminalIOPipeline) {
        condition.lock()
        didReachEOF = true
        condition.broadcast()
        condition.unlock()
    }

    private func wait(timeout: TimeInterval, predicate: () -> Bool) -> Bool {
        let limit = Date().addingTimeInterval(timeout)
        condition.lock()
        while !predicate() {
            if !condition.wait(until: limit) {
                condition.unlock()
                return false
            }
        }
        condition.unlock()
        return true
    }
}

private final class BlockingPipelineCapture: TerminalIOPipelineDelegate {
    private let entered = DispatchSemaphore(value: 0)
    private let resume = DispatchSemaphore(value: 0)

    func pipeline(_ pipeline: TerminalIOPipeline, received data: Span<UInt8>) {
        entered.signal()
        resume.wait()
    }

    func pipelineDidReachEOF(_ pipeline: TerminalIOPipeline) {}

    func waitUntilEntered(timeout: TimeInterval) -> Bool {
        entered.wait(timeout: .now() + timeout) == .success
    }

    func release() {
        resume.signal()
    }
}

/// Shuts the pipeline down from its EOF callback.
private final class ShutdownOnEOFCapture: TerminalIOPipelineDelegate, @unchecked Sendable {
    weak var pipeline: TerminalIOPipeline?
    private let count = Locked(0)

    var eofCount: Int { count.withLock { $0 } }

    func pipeline(_ pipeline: TerminalIOPipeline, received data: Span<UInt8>) {}

    func pipelineDidReachEOF(_ pipeline: TerminalIOPipeline) {
        count.withLock { $0 += 1 }
        pipeline.shutdown()
    }
}

private final class EOFBlockingPipelineCapture: TerminalIOPipelineDelegate {
    private let condition = NSCondition()
    private var entries = 0
    private var entered = false
    private var released = false
    private var returned = false

    var eofCount: Int {
        condition.lock()
        let count = entries
        condition.unlock()
        return count
    }

    func pipeline(_ pipeline: TerminalIOPipeline, received data: Span<UInt8>) {
        // The startup-failure path must not deliver bytes.
    }

    func pipelineDidReachEOF(_ pipeline: TerminalIOPipeline) {
        condition.lock()
        entries += 1
        entered = true
        condition.broadcast()
        while !released {
            condition.wait()
        }
        returned = true
        condition.broadcast()
        condition.unlock()
    }

    func waitForEOFEntry(timeout: TimeInterval) -> Bool {
        wait(timeout: timeout) { self.entered }
    }

    func waitForEOFCallbackReturn(timeout: TimeInterval) -> Bool {
        wait(timeout: timeout) { self.returned }
    }

    func releaseEOF() {
        condition.lock()
        released = true
        condition.broadcast()
        condition.unlock()
    }

    private func wait(timeout: TimeInterval, predicate: () -> Bool) -> Bool {
        let limit = Date().addingTimeInterval(timeout)
        condition.lock()
        while !predicate() {
            if !condition.wait(until: limit) {
                condition.unlock()
                return false
            }
        }
        condition.unlock()
        return true
    }
}

/// Thread creation transfers this helper. `condition` protects its mutable
/// completion and descriptor-close state; payload configuration is immutable.
private final class PtyWriter: @unchecked Sendable {
    private let condition = NSCondition()
    private let fd: Int32
    private let payload: [UInt8]
    private let chunkSizes: [Int]
    private let closeWhenDone: Bool
    private var closed = false
    private var done = false

    init(fd: Int32, payload: [UInt8], chunkSizes: [Int], closeWhenDone: Bool = true) {
        self.fd = fd
        self.payload = payload
        self.chunkSizes = chunkSizes
        self.closeWhenDone = closeWhenDone
    }

    func closeFd() {
        condition.lock()
        let shouldClose = !closed
        closed = true
        condition.unlock()
        if shouldClose {
            close(fd)
        }
    }

    func start() {
        Thread {
            self.writeAll()
        }.start()
    }

    func waitUntilDone(timeout: TimeInterval) -> Bool {
        let limit = Date().addingTimeInterval(timeout)
        condition.lock()
        while !done {
            if !condition.wait(until: limit) {
                condition.unlock()
                return false
            }
        }
        condition.unlock()
        return true
    }

    private func writeAll() {
        var offset = 0
        var chunkIndex = 0
        payload.withUnsafeBytes { rawPointer in
            guard let base = rawPointer.baseAddress else {
                return
            }
            while offset < payload.count {
                let chunkSize = chunkSizes[chunkIndex % chunkSizes.count]
                chunkIndex += 1
                let remaining = payload.count - offset
                let requested = min(chunkSize, remaining)
                let n = write(fd, base.advanced(by: offset), requested)
                if n > 0 {
                    offset += n
                    continue
                }
                if n < 0 && errno == EINTR {
                    continue
                }
                break
            }
        }
        if closeWhenDone {
            closeFd()
        }
        condition.lock()
        done = true
        condition.broadcast()
        condition.unlock()
    }
}
#endif
