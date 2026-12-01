//
//  KittyTransmissionTests.swift
//
#if os(macOS)
import Testing
import Foundation
import Darwin

@testable import SwiftTerm

final class KittyTransmissionTests {
    @_silgen_name("shm_open")
    private static func swiftShmOpen(_ name: UnsafePointer<CChar>, _ oflag: Int32, _ mode: mode_t) -> Int32

    private func makeHeadlessTerminal(
        localMediaPolicy: KittyGraphicsConfiguration.LocalMediaPolicy = .all,
        trustedTemporaryDirectory: URL? = nil
    ) -> HeadlessTerminal {
        let kitty = KittyGraphicsConfiguration(
            localMediaPolicy: localMediaPolicy,
            trustedTemporaryDirectory: trustedTemporaryDirectory)
        let options = TerminalOptions(cols: 10, rows: 5, kittyGraphics: kitty)
        return HeadlessTerminal(queue: SwiftTermTests.queue, options: options) { _ in }
    }

    private func sendKitty(terminal: Terminal, control: String, payload: Data) {
        let base64 = payload.base64EncodedString()
        let sequence = "\u{1b}_G\(control);\(base64)\u{1b}\\"
        terminal.feed(text: sequence)
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("swiftterm-kitty-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writePngData(to url: URL) throws {
        let base64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/xcAAwMCAO6V2yEAAAAASUVORK5CYII="
        guard let data = Data(base64Encoded: base64) else {
            Issue.record("failed to decode png data")
            return
        }
        try data.write(to: url)
    }

    private static func createSharedMemory(name: String, bytes: [UInt8]) -> (ok: Bool, errorCode: Int32) {
        let fd = name.withCString { KittyTransmissionTests.swiftShmOpen($0, O_CREAT | O_EXCL | O_RDWR, 0o600) }
        guard fd >= 0 else {
            return (false, errno)
        }
        defer { close(fd) }

        guard ftruncate(fd, off_t(bytes.count)) == 0 else {
            _ = name.withCString { shm_unlink($0) }
            return (false, errno)
        }

        guard let map = mmap(nil, bytes.count, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0),
              map != MAP_FAILED else {
            _ = name.withCString { shm_unlink($0) }
            return (false, errno)
        }
        defer { munmap(map, bytes.count) }

        bytes.withUnsafeBytes { buf in
            if let base = buf.baseAddress {
                memcpy(map, base, bytes.count)
            }
        }
        return (true, 0)
    }

    private static func sharedMemoryAvailable() -> Bool {
        let name = "/st-\(UUID().uuidString.prefix(12))"
        let bytes: [UInt8] = [0]
        let result = createSharedMemory(name: name, bytes: bytes)
        if result.ok {
            _ = name.withCString { shm_unlink($0) }
        }
        return result.ok
    }

    @Test func testKittyLocalMediaDisabledByDefault() throws {
        let h = HeadlessTerminal(queue: SwiftTermTests.queue, options: TerminalOptions(cols: 10, rows: 5)) { _ in }
        let t = h.terminal!
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("tty-graphics-protocol-default.data")
        try Data([1, 2, 3]).write(to: fileURL)

        sendKitty(terminal: t, control: "f=24,s=1,v=1,t=f,i=1", payload: Data(fileURL.path.utf8))
        #expect(t.kittyGraphicsState.imagesById[1] == nil)

        sendKitty(terminal: t, control: "f=24,s=1,v=1,t=t,i=2", payload: Data(fileURL.path.utf8))
        #expect(t.kittyGraphicsState.imagesById[2] == nil)
        #expect(FileManager.default.fileExists(atPath: fileURL.path))
    }

    @Test func testKittyTemporaryFileNameRejected() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let h = makeHeadlessTerminal(localMediaPolicy: [.temporaryFiles], trustedTemporaryDirectory: dir)
        let t = h.terminal!

        let fileURL = dir.appendingPathComponent("image.data")
        try Data([1, 2, 3]).write(to: fileURL)

        sendKitty(terminal: t,
                  control: "f=24,s=1,v=1,t=t,i=1",
                  payload: Data(fileURL.path.utf8))

        #expect(t.kittyGraphicsState.imagesById[1] == nil)
        #expect(FileManager.default.fileExists(atPath: fileURL.path))
    }

    @Test func testKittyTemporaryFileDeleted() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let h = makeHeadlessTerminal(localMediaPolicy: [.temporaryFiles], trustedTemporaryDirectory: dir)
        let t = h.terminal!

        let fileURL = dir.appendingPathComponent("tty-graphics-protocol-test.data")
        try Data([1, 2, 3]).write(to: fileURL)

        sendKitty(terminal: t,
                  control: "f=24,s=1,v=1,t=t,i=1",
                  payload: Data(fileURL.path.utf8))

        #expect(t.kittyGraphicsState.imagesById[1] != nil)
        #expect(!FileManager.default.fileExists(atPath: fileURL.path))
    }

    @Test func testKittyFileSymlinkBlockedByRealPath() throws {
        let h = makeHeadlessTerminal()
        let t = h.terminal!
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let linkURL = dir.appendingPathComponent("image-link.data")
        try FileManager.default.createSymbolicLink(at: linkURL, withDestinationURL: URL(fileURLWithPath: "/dev/null"))

        sendKitty(terminal: t,
                  control: "f=24,s=1,v=1,t=f,i=1",
                  payload: Data(linkURL.path.utf8))

        #expect(t.kittyGraphicsState.imagesById[1] == nil)
    }

    @Test func testKittyFileNullByteRejected() {
        let h = makeHeadlessTerminal()
        let t = h.terminal!
        let payload = Data([UInt8]("/tmp/tty-graphics-protocol".utf8) + [0] + [UInt8]("x".utf8))

        sendKitty(terminal: t,
                  control: "f=24,s=1,v=1,t=f,i=1",
                  payload: payload)

        #expect(t.kittyGraphicsState.imagesById[1] == nil)
    }

    @Test func testKittyFileOffsetAndSize() throws {
        let h = makeHeadlessTerminal()
        let t = h.terminal!
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("image.data")
        let bytes: [UInt8] = [10, 20, 30, 40, 50, 60]
        try Data(bytes).write(to: fileURL)

        sendKitty(terminal: t,
                  control: "f=24,s=1,v=1,t=f,i=1,O=3,S=3",
                  payload: Data(fileURL.path.utf8))

        guard let image = t.kittyGraphicsState.imagesById[1] else {
            Issue.record("image not loaded")
            return
        }
        switch image.payload {
        case .rgba(let bytes, let width, let height):
            #expect(width == 1)
            #expect(height == 1)
            #expect(bytes == [40, 50, 60, 255])
        case .png:
            Issue.record("unexpected png payload")
        }
    }

    @Test func testKittyPngFileLoad() throws {
        let h = makeHeadlessTerminal()
        let t = h.terminal!
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("tty-graphics-protocol-image.png")
        try writePngData(to: fileURL)

        sendKitty(terminal: t,
                  control: "f=100,t=f,i=1",
                  payload: Data(fileURL.path.utf8))

        guard let image = t.kittyGraphicsState.imagesById[1] else {
            Issue.record("image not loaded")
            return
        }
        switch image.payload {
        case .png:
            break
        case .rgba:
            Issue.record("expected png payload")
        }
    }

    @Test func testKittyDimensionLimitRejected() {
        let h = makeHeadlessTerminal()
        let t = h.terminal!

        let payload = Data("AAAA".utf8)
        sendKitty(terminal: t,
                  control: "f=24,s=10001,v=1,t=d,i=1",
                  payload: payload)

        #expect(t.kittyGraphicsState.imagesById[1] == nil)
    }

    @Test(.enabled(if: KittyTransmissionTests.sharedMemoryAvailable()))
    func testKittySharedMemoryLoad() throws {
        let h = makeHeadlessTerminal(localMediaPolicy: [.sharedMemory])
        let t = h.terminal!

        let name = "/st-\(UUID().uuidString.prefix(12))"
        let bytes: [UInt8] = [1, 2, 3]
        let createResult = Self.createSharedMemory(name: name, bytes: bytes)
        guard createResult.ok else {
            Issue.record("shm_open unavailable (errno=\(createResult.errorCode))")
            return
        }
        defer { _ = name.withCString { shm_unlink($0) } }

        sendKitty(terminal: t,
                  control: "f=24,s=1,v=1,t=s,i=1",
                  payload: Data(name.utf8))

        #expect(t.kittyGraphicsState.imagesById[1] != nil)

        let reopen = name.withCString { KittyTransmissionTests.swiftShmOpen($0, O_RDONLY, 0) }
        #expect(reopen < 0)
    }

    @Test(.enabled(if: KittyTransmissionTests.sharedMemoryAvailable()))
    func testKittySharedMemoryBoundsRejected() throws {
        let h = makeHeadlessTerminal(localMediaPolicy: [.sharedMemory])
        let t = h.terminal!

        let name = "/st-\(UUID().uuidString.prefix(12))"
        let bytes: [UInt8] = [1, 2, 3]
        let createResult = Self.createSharedMemory(name: name, bytes: bytes)
        guard createResult.ok else {
            Issue.record("shm_open unavailable (errno=\(createResult.errorCode))")
            return
        }
        defer { _ = name.withCString { shm_unlink($0) } }

        sendKitty(terminal: t,
                  control: "f=24,s=1,v=1,t=s,i=1,O=65536",
                  payload: Data(name.utf8))

        #expect(t.kittyGraphicsState.imagesById[1] == nil)
    }

    @Test func testKittySharedMemoryNameValidation() {
        #expect(Terminal.isPlausibleSharedMemoryName("/valid-name"))
        #expect(!Terminal.isPlausibleSharedMemoryName("no-leading-slash"))
        #expect(!Terminal.isPlausibleSharedMemoryName("/"))
        #expect(!Terminal.isPlausibleSharedMemoryName("/nested/slash"))
        #expect(!Terminal.isPlausibleSharedMemoryName("/" + String(repeating: "a", count: 31)))
    }

    @Test func testKittyInvalidTrustedTempDirectoryUrlIsRejected() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("tty-graphics-protocol-secret.data")
        try Data([1, 2, 3]).write(to: fileURL)

        for badUrl in [URL(string: "file://")!, URL(string: "https://example.com")!, dir.appendingPathComponent("does-not-exist")] {
            let h = makeHeadlessTerminal(localMediaPolicy: [.temporaryFiles],
                                         trustedTemporaryDirectory: badUrl)
            let t = h.terminal!
            sendKitty(terminal: t, control: "f=24,s=1,v=1,t=t,i=1", payload: Data(fileURL.path.utf8))
            #expect(t.kittyGraphicsState.imagesById[1] == nil)
            #expect(FileManager.default.fileExists(atPath: fileURL.path))
        }
    }

    @Test func testKittyFifoDoesNotBlockOrUnlink() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fifoURL = dir.appendingPathComponent("tty-graphics-protocol-fifo")
        let mkfifoResult = fifoURL.path.withCString { mkfifo($0, 0o600) }
        #expect(mkfifoResult == 0)

        let h = makeHeadlessTerminal(localMediaPolicy: [.regularFiles, .temporaryFiles],
                                     trustedTemporaryDirectory: dir)
        let t = h.terminal!

        // Both t=f and t=t must return immediately without blocking on the FIFO,
        // reject the payload, and leave the FIFO unlinked = false.
        sendKitty(terminal: t, control: "f=24,s=1,v=1,t=f,i=1", payload: Data(fifoURL.path.utf8))
        #expect(t.kittyGraphicsState.imagesById[1] == nil)
        #expect(FileManager.default.fileExists(atPath: fifoURL.path))

        sendKitty(terminal: t, control: "f=24,s=1,v=1,t=t,i=2", payload: Data(fifoURL.path.utf8))
        #expect(t.kittyGraphicsState.imagesById[2] == nil)
        #expect(FileManager.default.fileExists(atPath: fifoURL.path))
    }

    @Test func testKittyDevPathRejected() {
        let h = makeHeadlessTerminal()
        let t = h.terminal!
        let payload = Data("/dev/null".utf8)

        sendKitty(terminal: t,
                  control: "f=24,s=1,v=1,t=f,i=1",
                  payload: payload)

        #expect(t.kittyGraphicsState.imagesById[1] == nil)
    }
}
#endif
