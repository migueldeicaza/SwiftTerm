import Foundation
import Testing

@testable import SwiftTerm

@Suite(.serialized)
struct KittyGraphicsParityTests {
    private func fixture(_ name: String) throws -> Data {
        let url = try #require(Bundle.module.url(
            forResource: name,
            withExtension: nil,
            subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    private func send(
        _ terminal: Terminal,
        control: String,
        payload: [UInt8] = []
    ) {
        let encoded = Data(payload).base64EncodedString()
        terminal.feed(text: "\u{1b}_G\(control);\(encoded)\u{1b}\\")
    }

    private func response(_ delegate: TerminalTestDelegate) -> [UInt8]? {
        delegate.sentData.last
    }

    @Test func exactResponsesAndQuietCoercion() {
        let (terminal, delegate) = TerminalTestHarness.makeTerminal()
        send(terminal, control: "a=t,f=24,s=1,v=1,i=7,p=3", payload: [1, 2, 3])
        #expect(response(delegate) == Array("\u{1b}_Gi=7,p=3;OK\u{1b}\\".utf8))

        delegate.clearSentData()
        send(terminal, control: "a=t,f=24,s=1,v=1,i=8,q=1", payload: [1])
        #expect(response(delegate) == Array("\u{1b}_Gi=8;ENODATA: insufficient data\u{1b}\\".utf8) ||
                response(delegate) == Array("\u{1b}_Gi=8;EINVAL: bad payload\u{1b}\\".utf8))

        delegate.clearSentData()
        send(terminal, control: "a=t,f=24,s=1,v=1,i=9,q=3", payload: [1])
        #expect(delegate.sentData.isEmpty)
    }

    @Test func identifiersAreExclusiveBeforeMutation() {
        let (terminal, delegate) = TerminalTestHarness.makeTerminal()
        send(terminal, control: "a=t,f=24,s=1,v=1,i=7,I=8,p=9", payload: [1, 2, 3])
        #expect(response(delegate) == Array(
            "\u{1b}_Gi=7,I=8,p=9;EINVAL: image ID and number are mutually exclusive\u{1b}\\".utf8))
        #expect(terminal.kittyGraphicsRenderSnapshot().imagesById.isEmpty)
    }

    @Test func zeroLimitDisablesProtocolAndResponses() {
        let configuration = KittyGraphicsConfiguration(storageLimitBytesPerScreen: 0)
        let (terminal, delegate) = TerminalTestHarness.makeTerminal(kittyGraphics: configuration)
        send(terminal, control: "a=q,f=24,s=1,v=1,i=1", payload: [1, 2, 3])
        #expect(delegate.sentData.isEmpty)
        #expect(terminal.kittyGraphicsRenderSnapshot().imagesById.isEmpty)
    }

    @Test func strictBase64AndZeroFormat() {
        let (terminal, delegate) = TerminalTestHarness.makeTerminal()
        terminal.feed(text: "\u{1b}_Ga=t,f=24,s=1,v=1,i=1;AQ I=\u{1b}\\")
        #expect(terminal.kittyGraphicsRenderSnapshot().imagesById[1] == nil)

        delegate.clearSentData()
        send(terminal, control: "a=t,f=0,s=1,v=1,i=2", payload: [10, 20, 30, 40])
        #expect(Array(terminal.kittyGraphicsRenderSnapshot().imagesById[2]?.rgba ?? []) == [10, 20, 30, 40])
    }

    @Test func imageNumberAndImplicitIdsDoNotReplaceClientImages() {
        let (terminal, delegate) = TerminalTestHarness.makeTerminal()
        send(terminal, control: "a=t,f=24,s=1,v=1,i=1", payload: [1, 2, 3])
        delegate.clearSentData()
        send(terminal, control: "a=t,f=24,s=1,v=1,I=42", payload: [4, 5, 6])
        #expect(response(delegate) == Array("\u{1b}_Gi=2,I=42;OK\u{1b}\\".utf8))

        delegate.clearSentData()
        send(terminal, control: "a=t,f=24,s=1,v=1", payload: [7, 8, 9])
        let snapshot = terminal.kittyGraphicsRenderSnapshot()
        #expect(snapshot.imagesById[1] != nil)
        #expect(snapshot.imagesById[2] != nil)
        #expect(snapshot.imagesById.keys.contains { $0 >= 0x8000_0000 })
        #expect(delegate.sentData.isEmpty)
    }

    @Test func primaryAndAlternateStoresAreIndependent() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 5, rows: 3)
        send(terminal, control: "a=t,f=24,s=1,v=1,i=1", payload: [1, 2, 3])
        #expect(terminal.kittyGraphicsRenderSnapshot().imagesById[1] != nil)

        terminal.feed(text: "\u{1b}[?1049h")
        #expect(terminal.kittyGraphicsRenderSnapshot().imagesById.isEmpty)
        send(terminal, control: "a=t,f=24,s=1,v=1,i=2", payload: [4, 5, 6])
        #expect(terminal.kittyGraphicsRenderSnapshot().imagesById[2] != nil)

        terminal.feed(text: "\u{1b}[?47l")
        let primary = terminal.kittyGraphicsRenderSnapshot()
        #expect(primary.imagesById[1] != nil)
        #expect(primary.imagesById[2] == nil)
    }

    @Test func snapshotContainsAnonymousPlacementsInRenderOrder() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 10, rows: 5)
        send(terminal, control: "a=T,f=24,s=1,v=1,i=1,c=2,r=2,z=3,C=1", payload: [1, 2, 3])
        send(terminal, control: "a=p,i=1,c=1,r=1,z=-2,C=1")
        let snapshot = terminal.kittyGraphicsRenderSnapshot()
        #expect(snapshot.placements.count == 2)
        #expect(snapshot.placements[0].zIndex == -2)
        #expect(snapshot.placements[1].zIndex == 3)
        #expect(Set(snapshot.placements.map(\.token)).count == 2)
        #expect(snapshot.placements.allSatisfy { $0.placementId == 0 })
    }

    @Test func anonymousAndClientPlacementsUseDistinctKeys() throws {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 8, rows: 6)
        send(terminal, control: "a=T,f=24,s=1,v=1,i=1,p=1,C=1", payload: [1, 2, 3])
        terminal.feed(text: "\u{1b}[3;1H")
        send(terminal, control: "a=p,i=1,C=1")

        let before = terminal.kittyGraphicsRenderSnapshot()
        #expect(before.placements.count == 2)
        let anonymousToken = try #require(
            before.placements.first(where: { $0.placementId == 0 })?.token)
        #expect(before.placements.contains(where: { $0.placementId == 1 }))

        terminal.feed(text: "\u{1b}[5;1H")
        send(terminal, control: "a=p,i=1,p=1,C=1")
        let after = terminal.kittyGraphicsRenderSnapshot()
        #expect(after.placements.count == 2)
        #expect(after.placements.first(where: { $0.placementId == 0 })?.token == anonymousToken)
        #expect(after.placements.contains(where: { $0.placementId == 1 }))
    }

    @Test func csiScrollCommandsMovePlacementsAndBumpGeneration() throws {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 8, rows: 6)
        terminal.feed(text: "\u{1b}[2;5r\u{1b}[4;1H")
        send(terminal, control: "a=T,f=24,s=1,v=1,i=1,p=1,C=1", payload: [1, 2, 3])
        let initial = terminal.kittyGraphicsRenderSnapshot()
        #expect(try #require(initial.placements.first).geometry.row == 3)

        terminal.feed(text: "\u{1b}[2S")
        let scrolledUp = terminal.kittyGraphicsRenderSnapshot()
        #expect(try #require(scrolledUp.placements.first).geometry.row == 1)
        #expect(scrolledUp.storageGeneration > initial.storageGeneration)

        terminal.feed(text: "\u{1b}[1T")
        let scrolledDown = terminal.kittyGraphicsRenderSnapshot()
        #expect(try #require(scrolledDown.placements.first).geometry.row == 2)
        #expect(scrolledDown.storageGeneration > scrolledUp.storageGeneration)
    }

    @Test func survivingScrollbackTrimBumpsPlacementGeneration() throws {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 8, rows: 6)
        terminal.feed(text: "\u{1b}[3;1H")
        send(terminal, control: "a=T,f=24,s=1,v=1,i=1,p=1,C=1", payload: [1, 2, 3])
        let before = terminal.kittyGraphicsRenderSnapshot()

        terminal.trimKittyPlacementRows()
        let after = terminal.kittyGraphicsRenderSnapshot()
        #expect(try #require(after.placements.first).geometry.row == 1)
        #expect(after.storageGeneration > before.storageGeneration)
    }

    @Test func retransmissionRemovesPlacementsAndChangesGeneration() {
        let (terminal, _) = TerminalTestHarness.makeTerminal()
        send(terminal, control: "a=T,f=24,s=1,v=1,i=1,c=1,r=1,C=1", payload: [1, 2, 3])
        let before = terminal.kittyGraphicsRenderSnapshot()
        send(terminal, control: "a=t,f=24,s=1,v=1,i=1", payload: [4, 5, 6])
        let after = terminal.kittyGraphicsRenderSnapshot()
        #expect(after.placements.isEmpty)
        #expect(after.storageGeneration > before.storageGeneration)
        #expect(after.imagesById[1]!.contentGeneration > before.imagesById[1]!.contentGeneration)
    }

    @Test func animationFramesUseDeterministicTime() {
        let (terminal, delegate) = TerminalTestHarness.makeTerminal()
        send(terminal, control: "a=T,f=32,s=1,v=1,i=1,c=1,r=1,C=1", payload: [10, 20, 30, 255])
        delegate.clearSentData()
        send(terminal, control: "a=f,f=32,s=1,v=1,i=1,z=10,X=1", payload: [40, 50, 60, 255])
        #expect(response(delegate) == Array("\u{1b}_Gi=1,r=2;OK\u{1b}\\".utf8))

        delegate.clearSentData()
        send(terminal, control: "a=a,i=1,s=3,c=1,v=1")
        #expect(delegate.sentData.isEmpty)
        _ = terminal.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: 1_000_000)
        _ = terminal.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: 41_000_000)
        #expect(Array(terminal.kittyGraphicsRenderSnapshot().imagesById[1]!.rgba) == [40, 50, 60, 255])
    }

    @Test func animationOverwriteComposeAndFrameDelete() {
        let (terminal, _) = TerminalTestHarness.makeTerminal()
        send(terminal, control: "a=t,f=32,s=2,v=1,i=1", payload: [1, 2, 3, 255, 4, 5, 6, 255])
        send(terminal, control: "a=f,f=32,s=1,v=1,i=1,x=1,X=1", payload: [9, 8, 7, 255])
        send(terminal, control: "a=a,i=1,c=2")
        #expect(Array(terminal.kittyGraphicsRenderSnapshot().imagesById[1]!.rgba) ==
                [0, 0, 0, 0, 9, 8, 7, 255])

        terminal.feed(text: "\u{1b}_Ga=d,d=f,i=1,r=2\u{1b}\\")
        #expect(Array(terminal.kittyGraphicsRenderSnapshot().imagesById[1]!.rgba) ==
                [1, 2, 3, 255, 4, 5, 6, 255])
    }

    @Test func editingFrameOneReplacesRootWithoutExtraStorage() throws {
        let configuration = KittyGraphicsConfiguration(storageLimitBytesPerScreen: 8)
        let (terminal, _) = TerminalTestHarness.makeTerminal(kittyGraphics: configuration)
        send(terminal, control: "a=t,f=32,s=1,v=1,i=1", payload: [1, 2, 3, 255])
        send(terminal, control: "a=f,f=32,s=1,v=1,i=1,X=1", payload: [4, 5, 6, 255])
        #expect(terminal.kittyGraphicsState.totalImageBytes == 8)

        send(terminal, control: "a=f,f=32,s=1,v=1,i=1,r=1,X=1", payload: [7, 8, 9, 255])
        #expect(terminal.kittyGraphicsState.totalImageBytes == 8)
        terminal.feed(text: "\u{1b}_Ga=d,d=f,i=1,r=2\u{1b}\\")

        let root = try #require(terminal.kittyGraphicsRenderSnapshot().imagesById[1])
        #expect(Array(root.rgba) == [7, 8, 9, 255])
        #expect(terminal.kittyGraphicsState.totalImageBytes == 4)
    }

    @Test func screenSwitchRestartsActiveAnimationSchedule() throws {
        let (terminal, _) = TerminalTestHarness.makeTerminal()
        send(terminal, control: "a=T,f=32,s=1,v=1,i=1,p=1,C=1", payload: [1, 2, 3, 255])
        send(terminal, control: "a=f,f=32,s=1,v=1,i=1,z=60000,X=1", payload: [4, 5, 6, 255])
        send(terminal, control: "a=a,i=1,r=1,z=60000,s=3,c=1")
        let beforeSwitch = terminal.kittyAnimationTimerSerial

        terminal.feed(text: "\u{1b}[?1049h")
        let onAlternate = terminal.kittyAnimationTimerSerial
        terminal.feed(text: "\u{1b}[?1049l")
        let onPrimary = terminal.kittyAnimationTimerSerial
        #expect(onAlternate > beforeSwitch)
        #expect(onPrimary > onAlternate)

        _ = terminal.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: 1)
        _ = terminal.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: 60_000_000_001)
        let image = try #require(terminal.kittyGraphicsRenderSnapshot().imagesById[1])
        #expect(Array(image.rgba) == [4, 5, 6, 255])
    }

    @Test func compositionWorksOnRootFrameAndResponds() {
        let (terminal, delegate) = TerminalTestHarness.makeTerminal()
        send(terminal, control: "a=t,f=32,s=2,v=1,i=1",
             payload: [255, 0, 0, 255, 0, 255, 0, 255])
        delegate.clearSentData()
        send(terminal, control: "a=c,i=1,c=1,r=1,x=1,y=0,w=1,h=1,X=0,Y=0,C=1")
        #expect(response(delegate) == Array("\u{1b}_Gi=1;OK\u{1b}\\".utf8))
        #expect(Array(terminal.kittyGraphicsRenderSnapshot().imagesById[1]!.rgba) ==
                [255, 0, 0, 255, 255, 0, 0, 255])
    }

    @Test func finalChunkCanIncreaseQuietLevel() {
        let (terminal, delegate) = TerminalTestHarness.makeTerminal()
        send(terminal, control: "a=t,f=24,s=1,v=2,i=1,m=1", payload: [1, 2, 3])
        #expect(delegate.sentData.isEmpty)
        send(terminal, control: "m=0,q=2", payload: [4, 5, 6])
        #expect(delegate.sentData.isEmpty)
        #expect(terminal.kittyGraphicsRenderSnapshot().imagesById[1] != nil)
    }

    @Test func firstRetransmissionChunkInvalidatesOldImage() {
        let (terminal, _) = TerminalTestHarness.makeTerminal()
        send(terminal, control: "a=T,f=24,s=1,v=1,i=1,p=1,C=1", payload: [1, 2, 3])
        send(terminal, control: "a=t,f=24,s=1,v=2,i=1,m=1", payload: [4, 5, 6])
        let snapshot = terminal.kittyGraphicsRenderSnapshot()
        #expect(snapshot.imagesById[1] == nil)
        #expect(snapshot.placements.isEmpty)
    }

    @Test func failedRetransmissionDoesNotRestoreOldPixels() {
        let (terminal, delegate) = TerminalTestHarness.makeTerminal()
        send(terminal, control: "a=T,f=24,s=1,v=1,i=1,p=1,C=1", payload: [1, 2, 3])
        delegate.clearSentData()
        send(terminal, control: "a=t,f=24,s=1,v=1,i=1", payload: [4])
        #expect(response(delegate) == Array("\u{1b}_Gi=1;ENODATA: insufficient data\u{1b}\\".utf8))
        let snapshot = terminal.kittyGraphicsRenderSnapshot()
        #expect(snapshot.imagesById[1] == nil)
        #expect(snapshot.placements.isEmpty)
    }

    @Test func parentWithoutPlacementIdUsesPreferredPlacement() {
        let (terminal, delegate) = TerminalTestHarness.makeTerminal(cols: 8, rows: 6)
        send(terminal, control: "a=T,f=24,s=1,v=1,i=1,p=5,C=1", payload: [1, 2, 3])
        terminal.feed(text: "\u{1b}[3;1H")
        send(terminal, control: "a=p,i=1,p=2,C=1")
        delegate.clearSentData()
        send(terminal, control: "a=p,i=1,p=7,P=1,V=1,C=1")
        let child = terminal.kittyGraphicsRenderSnapshot().placements.first { $0.placementId == 7 }
        #expect(child?.geometry.row == 3)
        #expect(response(delegate) == Array("\u{1b}_Gi=1,p=7;OK\u{1b}\\".utf8))
    }

    @Test func relativePlacementCycleIsRejectedBeforeReplacement() {
        let (terminal, delegate) = TerminalTestHarness.makeTerminal()
        send(terminal, control: "a=T,f=24,s=1,v=1,i=1,p=1,C=1", payload: [1, 2, 3])
        send(terminal, control: "a=p,i=1,p=2,P=1,Q=1,C=1")
        delegate.clearSentData()
        send(terminal, control: "a=p,i=1,p=1,P=1,Q=2,C=1")
        #expect(response(delegate) == Array(
            "\u{1b}_Gi=1,p=1;ECYCLE: parent chain creates a cycle\u{1b}\\".utf8))
        #expect(terminal.kittyGraphicsRenderSnapshot().placements.count == 2)
    }

    @Test func uppercaseDeleteOnlyReclaimsSelectedUnusedImages() {
        let (terminal, delegate) = TerminalTestHarness.makeTerminal()
        send(terminal, control: "a=T,f=24,s=1,v=1,i=1,p=1,C=1", payload: [1, 2, 3])
        send(terminal, control: "a=t,f=24,s=1,v=1,i=2", payload: [4, 5, 6])
        delegate.clearSentData()
        terminal.feed(text: "\u{1b}_Ga=d,d=I,i=1,p=99\u{1b}\\")
        #expect(delegate.sentData.isEmpty)
        let snapshot = terminal.kittyGraphicsRenderSnapshot()
        #expect(snapshot.imagesById[1] != nil)
        #expect(snapshot.imagesById[2] != nil)
    }

    @Test func rangeDeleteDoesNotNormalizeInvertedBounds() {
        let (terminal, _) = TerminalTestHarness.makeTerminal()
        send(terminal, control: "a=T,f=24,s=1,v=1,i=2,p=1,C=1", payload: [1, 2, 3])
        terminal.feed(text: "\u{1b}_Ga=d,d=R,x=5,y=1\u{1b}\\")
        #expect(terminal.kittyGraphicsRenderSnapshot().imagesById[2] != nil)
    }

    @Test func ghosttyRawAndZlibFixturesDecodeToCanonicalRgba() throws {
        let (terminal, _) = TerminalTestHarness.makeTerminal()
        send(terminal, control: "a=t,f=24,s=20,v=15,i=1",
             payload: Array(try fixture("image-rgb-none-20x15-2147483647-raw.data")))
        send(terminal, control: "a=t,f=24,s=128,v=96,o=z,i=2",
             payload: Array(try fixture("image-rgb-zlib_deflate-128x96-2147483647-raw.data")))
        let snapshot = terminal.kittyGraphicsRenderSnapshot()
        let raw = try #require(snapshot.imagesById[1])
        let zlib = try #require(snapshot.imagesById[2])
        #expect(raw.rgba.count == 20 * 15 * 4)
        #expect(Array(raw.rgba.prefix(4)) == [0x0d, 0x1a, 0x1e, 0xff])
        #expect(Array(raw.rgba.suffix(4)) == [0xa0, 0xaf, 0x70, 0xff])
        #expect(zlib.rgba.count == 128 * 96 * 4)
        #expect(Array(zlib.rgba.prefix(4)) == [0x0b, 0x18, 0x1f, 0xff])
        #expect(Array(zlib.rgba.suffix(4)) == [0xa9, 0xb9, 0x85, 0xff])
    }

    @Test func ghosttyPngFixturesDecodeAtIngress() throws {
        let (terminal, _) = TerminalTestHarness.makeTerminal()
        send(terminal, control: "a=t,f=100,i=1",
             payload: Array(try fixture("image-png-none-50x76-2147483647-raw.data")))
        send(terminal, control: "a=t,f=100,i=2", payload: Array(try fixture("dog.png")))
        let snapshot = terminal.kittyGraphicsRenderSnapshot()
        let palette = try #require(snapshot.imagesById[1])
        let dog = try #require(snapshot.imagesById[2])
        #expect(palette.width == 50)
        #expect(palette.height == 76)
        #expect(palette.rgba.count == 50 * 76 * 4)
        #expect(dog.width == 500)
        #expect(dog.height == 306)
        #expect(dog.rgba.count == 500 * 306 * 4)
        #expect(Array(dog.rgba.prefix(4)) == [178, 174, 150, 255])
        #expect(Array(dog.rgba.suffix(4)) == [221, 177, 141, 255])
    }

    @Test func storageLimitRejectsOversizeAndEvictsTransientFirst() {
        let tiny = KittyGraphicsConfiguration(storageLimitBytesPerScreen: 3)
        let (rejected, rejectedDelegate) = TerminalTestHarness.makeTerminal(kittyGraphics: tiny)
        send(rejected, control: "a=t,f=32,s=1,v=1,i=1", payload: [1, 2, 3, 4])
        #expect(response(rejectedDelegate) == Array("\u{1b}_Gi=1;ENOMEM: out of memory\u{1b}\\".utf8))
        #expect(rejected.kittyGraphicsRenderSnapshot().imagesById.isEmpty)

        let bounded = KittyGraphicsConfiguration(storageLimitBytesPerScreen: 8)
        let (terminal, _) = TerminalTestHarness.makeTerminal(kittyGraphics: bounded)
        send(terminal, control: "a=T,f=32,s=1,v=1,i=1,p=1,C=1", payload: [1, 2, 3, 4])
        send(terminal, control: "a=t,f=32,s=1,v=1,i=2,N=1", payload: [5, 6, 7, 8])
        send(terminal, control: "a=t,f=32,s=1,v=1,i=3", payload: [9, 10, 11, 12])
        let snapshot = terminal.kittyGraphicsRenderSnapshot()
        #expect(snapshot.imagesById[1] != nil)
        #expect(snapshot.imagesById[2] == nil)
        #expect(snapshot.imagesById[3] != nil)
    }

    private final class AnimationFrameTrackingDelegate: TerminalDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private var _frameChangedCount = 0
        private var _observedTerminalLock = false
        private var semaphore: DispatchSemaphore?

        var frameChangedCount: Int {
            lock.lock()
            defer { lock.unlock() }
            return _frameChangedCount
        }

        var observedTerminalLock: Bool {
            lock.lock()
            defer { lock.unlock() }
            return _observedTerminalLock
        }

        func installSemaphore(_ sem: DispatchSemaphore?) {
            lock.lock()
            semaphore = sem
            lock.unlock()
        }

        func send(source: Terminal, data: ArraySlice<UInt8>) {}

        func kittyGraphicsAnimationFrameChanged(source: Terminal) {
            let lockHeld = source.terminalLock.isLockedByCurrentThread
            lock.lock()
            _frameChangedCount += 1
            _observedTerminalLock = _observedTerminalLock || lockHeld
            let sem = semaphore
            lock.unlock()
            sem?.signal()
        }
    }

    @Test func animationFrameAdvanceNotifiesDelegateOnlyWhenFrameChanges() throws {
        // Direct kittyGraphicsAdvanceAnimations updates frame RGBA and marks
        // screen damage under terminalLock without firing the timer-only delegate.
        let directDelegate = AnimationFrameTrackingDelegate()
        let directTerminal = Terminal(delegate: directDelegate, options: TerminalOptions())
        directTerminal.terminalLock.withLock {
            send(directTerminal, control: "a=T,f=32,s=1,v=1,i=1,c=1,r=1,C=1", payload: [230, 50, 50, 255])
            send(directTerminal, control: "a=f,f=32,s=1,v=1,i=1,z=60000,X=1", payload: [50, 120, 240, 255])
            send(directTerminal, control: "a=a,i=1,r=1,z=60000")
            send(directTerminal, control: "a=a,i=1,s=3,v=1")
            directTerminal.clearUpdateRange()
            _ = directTerminal.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: 1_000_000)
        }
        #expect(directDelegate.frameChangedCount == 0)
        #expect(directTerminal.terminalLock.withLock { directTerminal.getUpdateRange() } == nil)

        let directFrame2 = try directTerminal.terminalLock.withLock {
            _ = directTerminal.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: 60_001_000_000)
            let range = directTerminal.getUpdateRange()
            let image = try #require(directTerminal.kittyGraphicsRenderSnapshot().imagesById[1])
            send(directTerminal, control: "a=a,i=1,s=1")
            return (range, image)
        }
        #expect(directFrame2.0 != nil)
        #expect(Array(directFrame2.1.rgba) == [50, 120, 240, 255])
        #expect(directDelegate.frameChangedCount == 0)

        // Timer-driven advancement via fireKittyAnimationTimer notifies the
        // delegate only when a frame actually changes, never for stale serials,
        // never when stopped, and always after releasing terminalLock.
        let delegate = AnimationFrameTrackingDelegate()
        let terminal = Terminal(delegate: delegate, options: TerminalOptions())
        let initialSerial: UInt64 = terminal.terminalLock.withLock {
            send(terminal, control: "a=T,f=32,s=1,v=1,i=1,c=1,r=1,C=1", payload: [230, 50, 50, 255])
            send(terminal, control: "a=f,f=32,s=1,v=1,i=1,z=60000,X=1", payload: [50, 120, 240, 255])
            send(terminal, control: "a=a,i=1,r=1,z=60000")
            send(terminal, control: "a=a,i=1,s=3,v=1")
            return terminal.kittyAnimationTimerSerial
        }
        let anchor = TerminalEventTime.now().uptimeNanoseconds
        #expect(delegate.frameChangedCount == 0)

        // Before deadline: re-arms without frame change or delegate notification.
        terminal.fireKittyAnimationTimer(
            serial: initialSerial,
            monotonicNanoseconds: anchor + 30_000_000_000)
        #expect(delegate.frameChangedCount == 0)
        let serialAfterEarlyFire = terminal.terminalLock.withLock { terminal.kittyAnimationTimerSerial }
        #expect(serialAfterEarlyFire != initialSerial)

        // Stale serial past deadline: must not advance or notify.
        terminal.fireKittyAnimationTimer(
            serial: initialSerial,
            monotonicNanoseconds: anchor + 60_001_000_000)
        #expect(delegate.frameChangedCount == 0)
        let stillFrame1 = try terminal.terminalLock.withLock {
            try #require(terminal.kittyGraphicsRenderSnapshot().imagesById[1])
        }
        #expect(Array(stillFrame1.rgba) == [230, 50, 50, 255])

        // Current serial past deadline: advances to frame 2 and notifies outside terminalLock.
        terminal.terminalLock.withLock { terminal.clearUpdateRange() }
        terminal.fireKittyAnimationTimer(
            serial: serialAfterEarlyFire,
            monotonicNanoseconds: anchor + 60_001_000_000)
        #expect(delegate.frameChangedCount == 1)
        #expect(!delegate.observedTerminalLock)
        let (frame2Range, frame2, serialOnFrame2) = try terminal.terminalLock.withLock {
            (
                terminal.getUpdateRange(),
                try #require(terminal.kittyGraphicsRenderSnapshot().imagesById[1]),
                terminal.kittyAnimationTimerSerial
            )
        }
        #expect(frame2Range != nil)
        #expect(Array(frame2.rgba) == [50, 120, 240, 255])

        // Before frame 2 deadline: no spurious notification.
        terminal.fireKittyAnimationTimer(
            serial: serialOnFrame2,
            monotonicNanoseconds: anchor + 90_000_000_000)
        #expect(delegate.frameChangedCount == 1)

        // Past frame 2 deadline: wraps to frame 1 and notifies outside terminalLock.
        let serialBeforeWrap = terminal.terminalLock.withLock { terminal.kittyAnimationTimerSerial }
        terminal.fireKittyAnimationTimer(
            serial: serialBeforeWrap,
            monotonicNanoseconds: anchor + 120_002_000_000)
        #expect(delegate.frameChangedCount == 2)
        #expect(!delegate.observedTerminalLock)
        let frame1 = try terminal.terminalLock.withLock {
            try #require(terminal.kittyGraphicsRenderSnapshot().imagesById[1])
        }
        #expect(Array(frame1.rgba) == [230, 50, 50, 255])

        // Stopped animation must not notify when timer fires.
        let serialBeforeStop: UInt64 = terminal.terminalLock.withLock {
            send(terminal, control: "a=a,i=1,s=1")
            return terminal.kittyAnimationTimerSerial
        }
        terminal.fireKittyAnimationTimer(
            serial: serialBeforeStop,
            monotonicNanoseconds: anchor + 300_000_000_000)
        #expect(delegate.frameChangedCount == 2)
        #expect(!delegate.observedTerminalLock)
    }

    @Test func animationTimerNotifiesDelegateWhileIdle() throws {
        let delegate = AnimationFrameTrackingDelegate()
        let sem = DispatchSemaphore(value: 0)
        delegate.installSemaphore(sem)
        let terminal = Terminal(delegate: delegate, options: TerminalOptions())

        terminal.terminalLock.withLock {
            send(terminal, control: "a=T,f=32,s=1,v=1,i=42,c=1,r=1,C=1,q=2", payload: [230, 50, 50, 255])
            send(terminal, control: "a=f,f=32,s=1,v=1,i=42,z=25,X=1,q=2", payload: [50, 120, 240, 255])
            send(terminal, control: "a=a,i=42,r=1,z=25,q=2")
            send(terminal, control: "a=a,i=42,s=3,v=1,q=2")
        }

        // Terminal is now idle; wait for the background timer to advance a frame.
        let result = sem.wait(timeout: .now() + .seconds(2))
        terminal.terminalLock.withLock {
            send(terminal, control: "a=a,i=42,s=1,q=2")
        }
        delegate.installSemaphore(nil)

        #expect(result == .success)
        #expect(delegate.frameChangedCount >= 1)
        #expect(!delegate.observedTerminalLock)
    }

    @Test func animationTimerDeadlineHasMinimumInterval() {
        let floor = Terminal.kittyAnimationMinimumTimerIntervalNanoseconds
        let now: UInt64 = 1_000_000_000

        // A 1 ms gap is armed at the floor, not at 1 ms.
        #expect(Terminal.kittyAnimationTimerDeadline(
            nextDeadline: now + 1_000_000, now: now) == now + floor)
        // A deadline after the floor is not changed.
        #expect(Terminal.kittyAnimationTimerDeadline(
            nextDeadline: now + 300_000_000, now: now) == now + 300_000_000)
        // A clock value near the maximum does not wrap to an early deadline.
        #expect(Terminal.kittyAnimationTimerDeadline(
            nextDeadline: UInt64.max, now: UInt64.max - 1) == UInt64.max)
    }

    @Test func animationTimerLimitsNotificationRateForShortGaps() throws {
        let delegate = AnimationFrameTrackingDelegate()
        let firstNotification = DispatchSemaphore(value: 0)
        delegate.installSemaphore(firstNotification)
        let terminal = Terminal(delegate: delegate, options: TerminalOptions())
        let start = TerminalEventTime.now().uptimeNanoseconds
        terminal.terminalLock.withLock {
            send(terminal, control: "a=T,f=32,s=1,v=1,i=42,c=1,r=1,C=1,q=2", payload: [230, 50, 50, 255])
            send(terminal, control: "a=f,f=32,s=1,v=1,i=42,z=1,X=1,q=2", payload: [50, 120, 240, 255])
            send(terminal, control: "a=a,i=42,r=1,z=1,q=2")
            send(terminal, control: "a=a,i=42,s=3,v=1,q=2")
        }
        // Wait for the first notification, then let the timer run. A fixed
        // sleep alone does not make sure that the timer fired on a loaded
        // machine.
        let first = firstNotification.wait(timeout: .now() + .seconds(5))
        Thread.sleep(forTimeInterval: 0.2)
        // Measure the interval: the wait and the sleep can be much longer
        // than 200 ms, and the timer continues to fire until the stop command.
        let end: UInt64 = terminal.terminalLock.withLock {
            send(terminal, control: "a=a,i=42,s=1,q=2")
            return TerminalEventTime.now().uptimeNanoseconds
        }
        // A fire that passed the serial check before the stop command can
        // call the delegate a moment later. Let it complete before the count.
        Thread.sleep(forTimeInterval: 0.05)
        delegate.installSemaphore(nil)
        let count = delegate.frameChangedCount

        // 1 ms gaps without the floor give about one notification for each
        // millisecond. With the floor, the maximum is one for each interval.
        // Timers fire late, never early. The + 2 is for rounding and for one
        // notification that was in progress when the animation stopped.
        let elapsed = end &- start
        let maxExpected = Int(elapsed / Terminal.kittyAnimationMinimumTimerIntervalNanoseconds) + 2
        #expect(first == .success)
        #expect(count >= 1)
        #expect(count <= maxExpected)
    }

    @Test func animationControlAndFrameMutationsMarkScreenDirty() {
        let (terminal, _) = TerminalTestHarness.makeTerminal()
        send(terminal, control: "a=T,f=32,s=1,v=1,i=1,c=1,r=1,C=1", payload: [10, 20, 30, 255])
        send(terminal, control: "a=f,f=32,s=1,v=1,i=1,z=100,X=1", payload: [40, 50, 60, 255])

        // Explicit frame jump while stopped (a=a,c=2) must mark screen dirty.
        terminal.clearUpdateRange()
        send(terminal, control: "a=a,i=1,c=2")
        #expect(terminal.getUpdateRange() != nil)

        // Editing the currently displayed frame (a=f,r=2) must mark screen dirty.
        terminal.clearUpdateRange()
        send(terminal, control: "a=f,f=32,s=1,v=1,i=1,r=2,X=1", payload: [70, 80, 90, 255])
        #expect(terminal.getUpdateRange() != nil)

        // Composing onto the currently displayed frame (a=c,c=2,r=1) must mark screen dirty.
        terminal.clearUpdateRange()
        send(terminal, control: "a=c,i=1,c=2,r=1,C=1")
        #expect(terminal.getUpdateRange() != nil)
    }

    @Test func dynamicSizingReturnsExactPixelsForOmittedAxesAndZeroForExplicitAxes() throws {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 20, rows: 10)
        terminal.updatePixelGeometry(cellWidth: 10, cellHeight: 20)
        let pixels = [UInt8](repeating: 255, count: 30 * 50 * 4)
        send(terminal, control: "a=t,f=32,s=30,v=50,i=1", payload: pixels)

        // Native size (c=0, r=0): exact 30x50 pixels across 3x3 cells.
        send(terminal, control: "a=p,i=1,p=1,C=1")
        // Explicit c=2, omitted r: fill cols (0), exact aspect-ratio height ceil(20*50/30) = 34.
        send(terminal, control: "a=p,i=1,p=2,c=2,C=1")
        // Omitted c, explicit r=2: exact aspect-ratio width ceil(40*30/50) = 24, fill rows (0).
        send(terminal, control: "a=p,i=1,p=3,r=2,C=1")
        // Both explicit c=2, r=2: fill cells on both axes (0, 0).
        send(terminal, control: "a=p,i=1,p=4,c=2,r=2,C=1")

        let byId = Dictionary(
            uniqueKeysWithValues: terminal.kittyGraphicsRenderSnapshot().placements.map { ($0.placementId, $0) })

        let native = try #require(byId[1])
        #expect(native.geometry.columns == 3)
        #expect(native.geometry.rows == 3)
        #expect(native.pixelWidth == 30)
        #expect(native.pixelHeight == 50)

        let colsOnly = try #require(byId[2])
        #expect(colsOnly.geometry.columns == 2)
        #expect(colsOnly.geometry.rows == 2)
        #expect(colsOnly.pixelWidth == 0)
        #expect(colsOnly.pixelHeight == 34)

        let rowsOnly = try #require(byId[3])
        #expect(rowsOnly.geometry.columns == 3)
        #expect(rowsOnly.geometry.rows == 2)
        #expect(rowsOnly.pixelWidth == 24)
        #expect(rowsOnly.pixelHeight == 0)

        let bothExplicit = try #require(byId[4])
        #expect(bothExplicit.geometry.columns == 2)
        #expect(bothExplicit.geometry.rows == 2)
        #expect(bothExplicit.pixelWidth == 0)
        #expect(bothExplicit.pixelHeight == 0)
    }

    @Test func fontZoomAndScaleChangeRecomputeGridOffsetsAndBumpStorageGeneration() throws {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 20, rows: 12)
        terminal.updatePixelGeometry(cellWidth: 10, cellHeight: 20)
        let pixels = [UInt8](repeating: 255, count: 50 * 50 * 4)
        send(terminal, control: "a=t,f=32,s=50,v=50,i=1", payload: pixels)
        send(terminal, control: "a=p,i=1,p=1,X=15,Y=25,C=1")
        send(terminal, control: "a=p,i=1,p=2,c=2,r=2,C=1")

        let initial = terminal.kittyGraphicsRenderSnapshot()
        let initialNative = try #require(initial.placements.first { $0.placementId == 1 })
        #expect(initialNative.pixelOffsetX == 9)
        #expect(initialNative.pixelOffsetY == 19)
        #expect(initialNative.geometry.columns == 6)
        #expect(initialNative.geometry.rows == 4)
        #expect(initialNative.pixelWidth == 50)
        #expect(initialNative.pixelHeight == 50)

        // Zoom / scale up: raw X=15, Y=25 are now within the 20x40 cell, grid shrinks cleanly,
        // and storageGeneration bumps.
        terminal.updatePixelGeometry(cellWidth: 20, cellHeight: 40)
        let zoomedIn = terminal.kittyGraphicsRenderSnapshot()
        #expect(zoomedIn.storageGeneration != initial.storageGeneration)
        let zoomedInNative = try #require(zoomedIn.placements.first { $0.placementId == 1 })
        #expect(zoomedInNative.pixelOffsetX == 15)
        #expect(zoomedInNative.pixelOffsetY == 25)
        #expect(zoomedInNative.geometry.columns == 4)
        #expect(zoomedInNative.geometry.rows == 2)
        #expect(zoomedInNative.pixelWidth == 50)
        #expect(zoomedInNative.pixelHeight == 50)
        let zoomedInExplicit = try #require(zoomedIn.placements.first { $0.placementId == 2 })
        #expect(zoomedInExplicit.geometry.columns == 2)
        #expect(zoomedInExplicit.geometry.rows == 2)
        #expect(zoomedInExplicit.pixelWidth == 0)
        #expect(zoomedInExplicit.pixelHeight == 0)

        // Zoom down to 5x10: native-size image expands to 6 rows instead of losing bottom rows.
        terminal.updatePixelGeometry(cellWidth: 5, cellHeight: 10)
        let zoomedOut = terminal.kittyGraphicsRenderSnapshot()
        #expect(zoomedOut.storageGeneration != zoomedIn.storageGeneration)
        let zoomedOutNative = try #require(zoomedOut.placements.first { $0.placementId == 1 })
        #expect(zoomedOutNative.pixelOffsetX == 4)
        #expect(zoomedOutNative.pixelOffsetY == 9)
        #expect(zoomedOutNative.geometry.rows == 6)
        #expect(zoomedOutNative.pixelHeight == 50)
    }

    @Test func marginScrollTopClipRemovesExactCellPixelsForNativeImage() throws {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 20, rows: 10)
        terminal.updatePixelGeometry(cellWidth: 10, cellHeight: 20)
        let pixels = [UInt8](repeating: 255, count: 50 * 50 * 4)
        send(terminal, control: "a=T,f=32,s=50,v=50,i=1,p=1,C=1", payload: pixels)
        send(terminal, control: "a=p,i=1,p=2,Y=7,C=1")

        // Scroll 1 row off the top of margin rows 0...4.
        terminal.scrollKittyPlacementsInMargins(top: 0, bottom: 4, left: 0, right: 19, delta: -1)

        let byId = Dictionary(
            uniqueKeysWithValues: terminal.kittyGraphicsRenderSnapshot().placements.map { ($0.placementId, $0) })

        // 50 px native image on 20 px cells (3 rows) removes 20 px (not 16 px).
        let noOffset = try #require(byId[1])
        #expect(noOffset.visibleSource.y == 20)
        #expect(noOffset.visibleSource.height == 30)
        #expect(noOffset.pixelHeight == 30)
        #expect(noOffset.geometry.rows == 2)
        #expect(noOffset.pixelOffsetY == 0)

        // 50 px native image with Y=7 has 13 px in row 0, so top clip removes 13 px and clears Y.
        let withOffset = try #require(byId[2])
        #expect(withOffset.visibleSource.y == 13)
        #expect(withOffset.visibleSource.height == 37)
        #expect(withOffset.pixelHeight == 37)
        #expect(withOffset.geometry.rows == 2)
        #expect(withOffset.pixelOffsetY == 0)
    }

    @Test func marginScrollBottomClipWithRowsAndYOffsetPreservesDisplayedWidth() throws {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 20, rows: 10)
        terminal.updatePixelGeometry(cellWidth: 20, cellHeight: 20)
        let pixels = [UInt8](repeating: 255, count: 30 * 30 * 4)
        // Place at row 0..1 inside a 2-row margin (rows 0...1) with r=2, Y=10.
        // Displayed size is 30x30 px (2*20 - 10 = 30).
        send(terminal, control: "a=T,f=32,s=30,v=30,i=1,p=1,r=2,Y=10,C=1", payload: pixels)

        let before = try #require(terminal.kittyGraphicsRenderSnapshot().placements.first)
        #expect(before.pixelWidth == 30)
        #expect(before.pixelHeight == 0)
        #expect(before.pixelOffsetY == 10)

        // Scroll down 1 row inside margin 0...1 -> clips bottom row (remaining 1*20 - 10 = 10 px).
        terminal.scrollKittyPlacementsInMargins(top: 0, bottom: 1, left: 0, right: 19, delta: 1)

        let after = try #require(terminal.kittyGraphicsRenderSnapshot().placements.first)
        #expect(after.visibleSource.height == 10)
        #expect(after.geometry.rows == 1)
        #expect(after.pixelWidth == 30)
        #expect(after.pixelHeight == 0)
        #expect(after.pixelOffsetY == 10)
    }

    @Test func marginScrollClipOnSmallImageKeepsDisplayedWidthFixed() throws {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 20, rows: 15)
        terminal.updatePixelGeometry(cellWidth: 20, cellHeight: 20)
        let pixels = [UInt8](repeating: 255, count: 5 * 5 * 4)
        // 5x5 image at r=10 on 20 px cells -> 200x200 px displayed.
        send(terminal, control: "a=T,f=32,s=5,v=5,i=1,p=1,r=10,C=1", payload: pixels)
        send(terminal, control: "a=p,i=1,p=2,r=10,C=1")

        let before = try #require(terminal.kittyGraphicsRenderSnapshot().placements.first { $0.placementId == 1 })
        #expect(before.pixelWidth == 200)

        // Top clip 1 row on p=1 and bottom clip 1 row on p=2 (both inside rows 0...9).
        terminal.scrollKittyPlacementsInMargins(top: 0, bottom: 9, left: 0, right: 19, delta: -1)
        let afterTop = try #require(terminal.kittyGraphicsRenderSnapshot().placements.first { $0.placementId == 1 })
        #expect(afterTop.geometry.rows == 9)
        #expect(afterTop.pixelWidth == 200)

        // Reset a fresh 5x5 at r=10 and clip 1 row off the bottom.
        send(terminal, control: "a=p,i=1,p=3,r=10,C=1")
        terminal.scrollKittyPlacementsInMargins(top: 0, bottom: 9, left: 0, right: 19, delta: 1)
        let afterBottom = try #require(terminal.kittyGraphicsRenderSnapshot().placements.first { $0.placementId == 3 })
        #expect(afterBottom.geometry.rows == 9)
        #expect(afterBottom.pixelWidth == 200)

        // Finding 3: zooming the font after clipping an r=-only placement scales width
        // proportionally with cell height rather than distorting at a fixed pixel width.
        terminal.updatePixelGeometry(cellWidth: 40, cellHeight: 40)
        let afterZoom = try #require(terminal.kittyGraphicsRenderSnapshot().placements.first { $0.placementId == 1 })
        #expect(afterZoom.geometry.rows == 9)
        #expect(afterZoom.pixelWidth == 400)
    }

    @Test func marginScrollBottomClipOnScaledUpLowResImageDoesNotDeletePlacement() throws {
        // Finding 1: a 1x1 image scaled to r=4 clipped 1 row off the bottom must keep
        // sourceHeight >= 1 while 3 rows remain instead of rounding down to 0 and vanishing.
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 20, rows: 10)
        terminal.updatePixelGeometry(cellWidth: 10, cellHeight: 20)
        send(terminal, control: "a=T,f=32,s=1,v=1,i=1,p=1,r=4,C=1", payload: [255, 0, 0, 255])

        terminal.scrollKittyPlacementsInMargins(top: 0, bottom: 3, left: 0, right: 19, delta: 1)

        let surviving = try #require(terminal.kittyGraphicsRenderSnapshot().placements.first { $0.placementId == 1 })
        #expect(surviving.geometry.rows == 3)
        #expect(surviving.visibleSource.height == 1)
    }

    @Test func marginScrollTopClipOnColsOnlyPlacementShrinksByExactScrollRows() throws {
        // Finding 2: a 1x4 image placed with c=20 on 10x20 cells is 200x800 px (40 rows).
        // Scrolling 1 row off the top must remove 1 row (39 rows, 780 px), not 10 rows.
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 30, rows: 45)
        terminal.updatePixelGeometry(cellWidth: 10, cellHeight: 20)
        let pixels = [UInt8](repeating: 255, count: 1 * 4 * 4)
        send(terminal, control: "a=T,f=32,s=1,v=4,i=1,p=1,c=20,C=1", payload: pixels)

        let before = try #require(terminal.kittyGraphicsRenderSnapshot().placements.first)
        #expect(before.geometry.rows == 40)
        #expect(before.pixelHeight == 800)

        terminal.scrollKittyPlacementsInMargins(top: 0, bottom: 44, left: 0, right: 29, delta: -1)
        let after1 = try #require(terminal.kittyGraphicsRenderSnapshot().placements.first)
        #expect(after1.geometry.rows == 39)
        #expect(after1.pixelHeight == 780)
        #expect(after1.visibleSource.y == 0)

        for _ in 0..<9 {
            terminal.scrollKittyPlacementsInMargins(top: 0, bottom: 44, left: 0, right: 29, delta: -1)
        }
        let after10 = try #require(terminal.kittyGraphicsRenderSnapshot().placements.first)
        #expect(after10.geometry.rows == 30)
        #expect(after10.pixelHeight == 600)
        #expect(after10.visibleSource.y == 1)
        #expect(after10.visibleSource.height == 3)
    }

    @Test func cellSizeInPixelsOnlyHostDoesNotFreezeOnStaleMode2048Geometry() throws {
        // Finding 4: enabling Mode 2048 must not pin Kitty placements to an outdated
        // cellSizeInPixels value after the delegate reports a new cell size.
        let (terminal, delegate) = TerminalTestHarness.makeTerminal(cols: 20, rows: 10)
        delegate.cellSizeInPixelsValue = (width: 10, height: 20)
        terminal.feed(text: "\u{1b}[?2048h")

        let pixels = [UInt8](repeating: 255, count: 40 * 40 * 4)
        send(terminal, control: "a=T,f=32,s=40,v=40,i=1,p=1,C=1", payload: pixels)
        let before = terminal.kittyGraphicsRenderSnapshot()
        #expect(before.cellWidth == 10)
        #expect(before.cellHeight == 20)
        #expect(before.placements.first?.geometry.columns == 4)
        #expect(before.placements.first?.geometry.rows == 2)

        delegate.cellSizeInPixelsValue = (width: 20, height: 40)
        terminal.resize(cols: 20, rows: 10)
        let after = terminal.kittyGraphicsRenderSnapshot()
        #expect(after.cellWidth == 20)
        #expect(after.cellHeight == 40)
        #expect(after.placements.first?.geometry.columns == 2)
        #expect(after.placements.first?.geometry.rows == 1)
    }

    @Test func extremeCellPixelDimensionsDoNotTrap() throws {
        // Finding 5: Int.max cell pixel dimensions must saturate instead of trapping.
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 20, rows: 10)
        terminal.updatePixelGeometry(cellWidth: Int.max, cellHeight: Int.max)
        send(terminal, control: "a=T,f=32,s=2,v=2,i=1,p=1,c=2,r=2,C=1",
             payload: [UInt8](repeating: 255, count: 16))
        let snapshot = terminal.kittyGraphicsRenderSnapshot()
        #expect(snapshot.placements.count == 1)
        terminal.scrollKittyPlacementsInMargins(top: 0, bottom: 9, left: 0, right: 19, delta: -1)
    }
}
