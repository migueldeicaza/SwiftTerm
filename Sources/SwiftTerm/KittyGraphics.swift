//
//  KittyGraphics.swift
//  SwiftTerm
//
//

#if !SWIFTTERM_EMBEDDED
import Foundation
#if os(WASI)
import WASILibc
#elseif canImport(Musl)
// The Swift Static Linux SDK builds against musl, where the C library module
// is `Musl` and `Glibc` does not exist.
import Musl
#elseif canImport(Android)
// Bionic, as the Swift Android SDK names it; Android has no `Glibc`.
import Android
#elseif canImport(Glibc)
import Glibc
#elseif os(Windows)
import WinSDK
#else
import Darwin
#endif
#if canImport(Accelerate)
import Accelerate
#endif
#if canImport(Compression)
import Compression
#endif
#if canImport(CoreGraphics)
import CoreGraphics
#endif
#if canImport(ImageIO)
import ImageIO
#endif
#if canImport(PNG)
import PNG
#endif
#if canImport(LZ77)
import LZ77
#endif

// Android's Bionic has no POSIX shared memory (`shm_open`).
#if !os(Windows) && !os(WASI) && !os(Android)
@_silgen_name("shm_open")
private func swiftShmOpen(_ name: UnsafePointer<CChar>, _ oflag: Int32, _ mode: mode_t) -> Int32
#endif

#if canImport(PNG)
private struct KittyPngDataSource: PNG.BytestreamSource {
    let bytes: [UInt8]
    var offset = 0

    mutating func read(count: Int) -> [UInt8]? {
        guard count >= 0, offset <= bytes.count - count else { return nil }
        defer { offset += count }
        return Array(bytes[offset..<(offset + count)])
    }
}
#endif

struct KittyPlacementKey: Hashable {
    let imageId: UInt32
    let placementId: UInt32
    let isAnonymous: Bool

    init(imageId: UInt32, placementId: UInt32, isAnonymous: Bool = false) {
        self.imageId = imageId
        self.placementId = placementId
        self.isAnonymous = isAnonymous
    }
}

struct KittyPlacementRecord {
    let token: UInt64
    let imageId: UInt32
    let clientPlacementId: UInt32
    let placementId: UInt32
    let parentImageId: UInt32?
    let parentPlacementId: UInt32?
    let parentPlacementIsAnonymous: Bool
    let parentOffsetH: Int
    let parentOffsetV: Int
    var pixelOffsetX: Int
    var pixelOffsetY: Int
    var col: Int
    var row: Int
    var cols: Int
    var rows: Int
    var zIndex: Int
    var isVirtual: Bool
    var isAlternateBuffer: Bool
    var sourceX: Int
    var sourceY: Int
    var sourceWidth: Int
    var sourceHeight: Int
    let insertionOrder: UInt64
    /// Client-requested columns (`0` when omitted).
    var requestedCols: Int = 0
    /// Client-requested rows (`0` when omitted).
    var requestedRows: Int = 0
    /// Original unclipped row count for a clipped `r=`-only placement (`0` when unclipped).
    var unclippedRows: Int = 0
    /// Cumulative cell rows clipped off the top for a clipped `c=`-only placement (`0` when unclipped).
    var clippedTopRows: Int = 0
    /// Original unclipped vertical pixel offset before first clip.
    var unclippedOffsetY: Int = 0
    /// Original unclipped source Y before first clip.
    var unclippedSourceY: Int = 0
    /// Original unclipped source width before first clip (`0` when unclipped).
    var unclippedSourceWidth: Int = 0
    /// Original unclipped source height before first clip (`0` when unclipped).
    var unclippedSourceHeight: Int = 0

    var key: KittyPlacementKey {
        KittyPlacementKey(
            imageId: imageId,
            placementId: placementId,
            isAnonymous: clientPlacementId == 0)
    }
}

struct KittyGraphicsControl {
    let action: Character
    var suppressResponses: Int
    let format: Int
    let transmission: Character
    let width: Int
    let height: Int
    let cropX: Int
    let cropY: Int
    let cropWidth: Int
    let cropHeight: Int
    let dataSize: Int
    let dataOffset: Int
    let imageId: UInt32?
    let imageNumber: UInt32?
    let placementId: UInt32?
    let parentImageId: UInt32?
    let parentPlacementId: UInt32?
    let offsetH: Int
    let offsetV: Int
    let pixelOffsetX: Int
    let pixelOffsetY: Int
    let unicodePlaceholder: Int
    let zIndex: Int
    let more: Int
    let compression: Character?
    let columns: Int
    let rows: Int
    let cursorPolicy: Int
    let deleteMode: Character?
    let usage: UInt32
    let invalidControl: Bool
}

enum KittyGraphicsPayload {
    case rgba(bytes: [UInt8], width: Int, height: Int)
}

struct KittyGraphicsImage {
    var payload: KittyGraphicsPayload
    var byteSize: Int
    var lastAccessTick: UInt64
    var imageNumber: UInt32?
    var contentGeneration: UInt64
    var transient: Bool
    var animation: KittyGraphicsAnimation?
}

struct KittyGraphicsAnimationFrame {
    var rgba: [UInt8]
    var gapMilliseconds: UInt32
}

struct KittyGraphicsAnimation {
    enum PlaybackState {
        case stopped
        case runningWait
        case running
    }

    var frames: [KittyGraphicsAnimationFrame]
    var currentIndex: Int = 0
    var playbackState: PlaybackState = .stopped
    var maxLoops: UInt32 = 0
    var currentLoop: UInt32 = 0
    var frameShownAtNanoseconds: UInt64? = nil
}

struct KittyGraphicsPending {
    var control: KittyGraphicsControl
    /// Decoded bytes of all chunks received so far.
    var data = Data()
    var overflowed: Bool = false
    /// Set when any chunk is invalid base64; the error reply is sent on the final chunk.
    var invalidData: Bool = false
}

struct KittyVirtualPlacementEntry: Equatable {
    let key: KittyPlacementKey
    let zIndex: Int32
    let insertionOrder: UInt64

    func precedes(_ other: KittyVirtualPlacementEntry) -> Bool {
        if zIndex != other.zIndex { return zIndex < other.zIndex }
        return insertionOrder < other.insertionOrder
    }
}

struct KittyPlaceholderOrigin: Equatable {
    let row: Int
    let col: Int
}

final class KittyGraphicsScreenState {
    var imagesById: [UInt32: KittyGraphicsImage] = [:]
    var imageNumbers: [UInt32: UInt32] = [:]
    var nextImplicitImageId: UInt32 = 0x8000_0000
    var nextPlacementId: UInt32 = 1
    var placementsByKey: [KittyPlacementKey: KittyPlacementRecord] = [:]
    /// Virtual placement entries per image, kept sorted in render order
    /// `(Int32(clamping: zIndex), insertionOrder)` and mutated in place so
    /// animation visibility checks and `p=` replacements avoid O(N) copies.
    var virtualPlacementsByImage: [UInt32: [KittyVirtualPlacementEntry]] = [:]
    var nonVirtualPlacementCount: Int = 0
    /// Number of non-virtual root placements (`!isVirtual && parentImageId == nil`),
    /// maintained in place so scroll and trim paths skip `placementsByKey` in O(1)
    /// when only virtual placements or relative children are present.
    var rootNonVirtualPlacementCount: Int = 0
    var relativePlacementCount: Int {
        max(0, nonVirtualPlacementCount - rootNonVirtualPlacementCount)
    }
    /// Relative placement count threshold at which `pruneHiddenVirtualChildrenIfNeeded`
    /// runs its next buffer scan (`0` means the default `kittyMaxHiddenVirtualChildren + 1`).
    var nextHiddenVirtualChildPruneAt: Int = 0
    var totalImageBytes: Int = 0
    var nextImageAccessTick: UInt64 = 1
    var generation: UInt64 = 0
    var nextToken: UInt64 = 1
    var nextInsertionOrder: UInt64 = 1
    /// Animated image IDs that were visible on the most recent non-synchronized
    /// visibility pass. Preserved across synchronized output (`?2026h`..`?2026l`)
    /// and used to grant one short retry when an image first becomes hidden.
    var lastVisibleAnimatedImageIds: Set<UInt32> = []
    /// Animated image IDs that just received a placement (`a=p`) and should
    /// get one short initial retry when their placeholders arrive in a later feed.
    var newlyPlacedAnimatedImageIds: Set<UInt32> = []
    /// Set when an animation tick ran during synchronized output so
    /// `endSynchronizedOutput()` triggers an immediate visibility re-check.
    var needsVisibilityCheckAfterSyncOutput = false
    /// Earlier pending hidden-animation check deadline, preserved across
    /// commands so repeated `a=p` calls cannot keep pushing the check later.
    var pendingHiddenPollDeadline: UInt64? = nil
    /// Screen-relative placeholder origins (`row - yDisp`, `col`) of virtual parents
    /// seen on the last snapshot, used to bump `generation` and invalidate views when
    /// a virtual parent's placeholder cells move.
    var lastPlaceholderOrigins: [KittyPlacementKey: KittyPlaceholderOrigin] = [:]
    /// Virtual parents whose placeholder cell appeared on the scrollback row about to
    /// be recycled in `Terminal.scroll`, inspected in `trimKittyPlacementRows()`.
    var pendingEvictedVirtualParents: Set<KittyPlacementKey> = []

    private static func lowerBound(
        in list: [KittyVirtualPlacementEntry],
        for entry: KittyVirtualPlacementEntry
    ) -> Int {
        var low = 0
        var high = list.count
        while low < high {
            let mid = low + (high - low) / 2
            if list[mid].precedes(entry) {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return low
    }

    private static func insertEntry(
        _ entry: KittyVirtualPlacementEntry,
        into list: inout [KittyVirtualPlacementEntry]
    ) {
        if let last = list.last, !entry.precedes(last) {
            list.append(entry)
        } else {
            let index = lowerBound(in: list, for: entry)
            list.insert(entry, at: index)
        }
    }

    private static func removeEntry(
        _ entry: KittyVirtualPlacementEntry,
        from list: inout [KittyVirtualPlacementEntry]
    ) {
        let index = lowerBound(in: list, for: entry)
        if index < list.count && list[index].key == entry.key {
            list.remove(at: index)
        } else if let fallback = list.firstIndex(where: { $0.key == entry.key }) {
            list.remove(at: fallback)
        }
    }

    func insertPlacement(_ record: KittyPlacementRecord, for key: KittyPlacementKey) {
        if let previous = placementsByKey[key] {
            unindexPlacement(previous, for: key)
        }
        placementsByKey[key] = record
        if record.isVirtual {
            let entry = KittyVirtualPlacementEntry(
                key: key,
                zIndex: Int32(clamping: record.zIndex),
                insertionOrder: record.insertionOrder)
            Self.insertEntry(entry, into: &virtualPlacementsByImage[record.imageId, default: []])
        } else {
            nonVirtualPlacementCount += 1
            if record.parentImageId == nil {
                rootNonVirtualPlacementCount += 1
            }
        }
    }

    @discardableResult
    func removePlacement(for key: KittyPlacementKey) -> KittyPlacementRecord? {
        guard let removed = placementsByKey.removeValue(forKey: key) else { return nil }
        unindexPlacement(removed, for: key)
        return removed
    }

    func removePlacements(for keys: Set<KittyPlacementKey>) {
        guard !keys.isEmpty else { return }
        if keys.count == 1, let only = keys.first {
            _ = removePlacement(for: only)
            return
        }
        var affectedVirtualImages = Set<UInt32>()
        for key in keys {
            guard let removed = placementsByKey.removeValue(forKey: key) else { continue }
            if removed.isVirtual {
                affectedVirtualImages.insert(removed.imageId)
            } else {
                nonVirtualPlacementCount = max(0, nonVirtualPlacementCount - 1)
                if removed.parentImageId == nil {
                    rootNonVirtualPlacementCount = max(0, rootNonVirtualPlacementCount - 1)
                }
            }
        }
        for imageId in affectedVirtualImages {
            guard let dictIndex = virtualPlacementsByImage.index(forKey: imageId) else { continue }
            virtualPlacementsByImage.values[dictIndex].removeAll { keys.contains($0.key) }
            if virtualPlacementsByImage.values[dictIndex].isEmpty {
                virtualPlacementsByImage.remove(at: dictIndex)
            }
        }
    }

    private func unindexPlacement(_ record: KittyPlacementRecord, for key: KittyPlacementKey) {
        if record.isVirtual {
            guard let dictIndex = virtualPlacementsByImage.index(forKey: record.imageId) else {
                return
            }
            let entry = KittyVirtualPlacementEntry(
                key: key,
                zIndex: Int32(clamping: record.zIndex),
                insertionOrder: record.insertionOrder)
            Self.removeEntry(entry, from: &virtualPlacementsByImage.values[dictIndex])
            if virtualPlacementsByImage.values[dictIndex].isEmpty {
                virtualPlacementsByImage.remove(at: dictIndex)
            }
        } else {
            nonVirtualPlacementCount = max(0, nonVirtualPlacementCount - 1)
            if record.parentImageId == nil {
                rootNonVirtualPlacementCount = max(0, rootNonVirtualPlacementCount - 1)
            }
        }
    }

    func clearPlacements() {
        placementsByKey.removeAll()
        virtualPlacementsByImage.removeAll()
        nonVirtualPlacementCount = 0
        rootNonVirtualPlacementCount = 0
        nextHiddenVirtualChildPruneAt = 0
    }
}

final class KittyGraphicsState {
    let primary = KittyGraphicsScreenState()
    let alternate = KittyGraphicsScreenState()
    var activeIsAlternate = false
    var nextGeneration: UInt64 = 1
    /// Most recent valid cell pixel size observed on non-timer paths (delegate
    /// query or pixel geometry update). Read on the animation timer path to
    /// avoid calling back into `TerminalDelegate.cellSizeInPixels` while
    /// holding `terminalLock`.
    var lastKnownCellSize: (width: Int, height: Int)?
    /// Set when an animation check inside a `parse` batch sees a hidden
    /// animation (for example `a=p,U=1` before its placeholders in the same
    /// feed), so the outermost parse performs one re-check after finishing.
    var needsVisibilityCheckAfterParse = false
    /// The chunks of a `m=1` transmission that is still in progress.
    ///
    /// A transmission belongs to the byte stream, not to a screen: an
    /// application can enter or leave the alternate screen between two chunks.
    /// Per-screen storage would send the rest of the chunks to the other
    /// screen and leave these behind, to be prepended to an unrelated
    /// transmission when the application comes back.
    var pending: KittyGraphicsPending?

    var active: KittyGraphicsScreenState {
        activeIsAlternate ? alternate : primary
    }

    // Internal compatibility accessors for existing semantic tests.
    var imagesById: [UInt32: KittyGraphicsImage] {
        get { active.imagesById }
        set { active.imagesById = newValue }
    }
    var imageNumbers: [UInt32: UInt32] {
        get { active.imageNumbers }
        set { active.imageNumbers = newValue }
    }
    var placementsByKey: [KittyPlacementKey: KittyPlacementRecord] {
        get { active.placementsByKey }
        set { active.placementsByKey = newValue }
    }
    var nextImageId: UInt32 {
        get { active.nextImplicitImageId }
        set { active.nextImplicitImageId = newValue }
    }
    var nextPlacementId: UInt32 {
        get { active.nextPlacementId }
        set { active.nextPlacementId = newValue }
    }
    var totalImageBytes: Int {
        get { active.totalImageBytes }
        set { active.totalImageBytes = newValue }
    }
    var nextImageAccessTick: UInt64 {
        get { active.nextImageAccessTick }
        set { active.nextImageAccessTick = newValue }
    }
}

extension Terminal {
    static let kittyMaxApcBytes = 65 * 1024 * 1024
    /// Maximum number of hidden relative children of virtual placements (whose
    /// virtual root currently has no placeholder cell in the buffer) retained
    /// per screen before evicting the oldest ones.
    static let kittyMaxHiddenVirtualChildren = 256
    /// Headroom pruned when `kittyMaxHiddenVirtualChildren` is exceeded so
    /// creating many hidden children amortizes buffer scans.
    private static let kittyHiddenVirtualChildPruneBatch = 64

    /// Complete set of ImageIO raster type identifiers that SwiftTerm decodes.
    /// SwiftTerm rejects every other container type, including SVG, PDF, EPS,
    /// PSD, DICOM, and camera RAW formats.
    static let allowedRasterImageTypes: Set<String> = [
        "public.png",
        "public.jpeg",
        "com.compuserve.gif",
        "public.tiff",
        "com.microsoft.bmp",
        "org.webmproject.webp",
        "public.heic",
        "public.heif",
        "public.avif",
        "public.jpeg-xl",
        "public.jpeg-2000",
        "com.microsoft.ico",
        "com.apple.icns",
    ]

    private var kittyMaxImageBytesLimit: Int {
        options.kittyGraphics.maximumImageBytes
    }

    private static func kittyBase64ByteLimit(forRawBytes rawBytes: Int) -> Int {
        guard rawBytes > 0 else { return 0 }
        let triplets = (rawBytes / 3) + (rawBytes % 3 == 0 ? 0 : 1)
        let (encoded, overflow) = triplets.multipliedReportingOverflow(by: 4)
        return overflow ? Int.max : encoded
    }

    /// Returns the maximum decoded byte count for one chunked `m=1` transfer.
    /// Raw uncompressed transfers (`a != f`) use the smaller of the per-screen
    /// storage budget and the byte size that `s`, `v`, and `f` declare.
    /// Compressed streams (`o=z`) add headroom above that base cap, `a=f`
    /// frames use the storage cap, and `f=100` PNG transfers allow up to
    /// `2 * storageCap + 64 KiB` (for 16-bit PNGs and container headers),
    /// always bounded by `maximumImageBytes`.
    func kittyMaxPendingRawBytesLimit(for control: KittyGraphicsControl) -> Int {
        let storageCap = min(kittyMaxImageBytesLimit, max(0, clampedKittyImageCacheLimitBytes()))
        guard storageCap > 0 else { return 0 }

        if control.format == 100 {
            // A 16-bit RGBA PNG can be up to ~2x its stored 8-bit RGBA size,
            // plus container headers and color profiles on small budgets.
            let (doubleStorage, mulOverflow) = storageCap.multipliedReportingOverflow(by: 2)
            let (withHeaders, addOverflow) = doubleStorage.addingReportingOverflow(64 * 1024)
            return (mulOverflow || addOverflow)
                ? kittyMaxImageBytesLimit
                : min(kittyMaxImageBytesLimit, withHeaders)
        }

        if control.compression != nil {
            let baseCap: Int
            if control.action != "f", let expected = kittyExpectedDataSize(control: control) {
                baseCap = min(storageCap, expected)
            } else {
                baseCap = storageCap
            }
            // Leave headroom above baseCap so weaker zlib encoders do not hit EFBIG.
            let headroom = (baseCap / 4) + 1024
            let (withHeadroom, overflow) = baseCap.addingReportingOverflow(headroom)
            return overflow ? kittyMaxImageBytesLimit : min(kittyMaxImageBytesLimit, withHeadroom)
        }

        if control.action == "f" {
            return storageCap
        }

        guard let expected = kittyExpectedDataSize(control: control) else {
            return storageCap
        }
        return min(storageCap, expected)
    }

    /// Returns the maximum base64 byte count corresponding to
    /// `kittyMaxPendingRawBytesLimit(for:)`.
    func kittyMaxPendingBase64BytesLimit(for control: KittyGraphicsControl) -> Int {
        Self.kittyBase64ByteLimit(forRawBytes: kittyMaxPendingRawBytesLimit(for: control))
    }

    private var kittyMaxImageDimensionLimit: Int {
        options.kittyGraphics.maximumImageDimension
    }

    private var kittyMaxPlacementCellsLimit: Int {
        options.kittyGraphics.maximumPlacementCells
    }

    private var kittyGraphicsStore: KittyGraphicsScreenState {
        kittyGraphicsState.activeIsAlternate = isCurrentBufferAlternate
        return kittyGraphicsState.active
    }

    /// Recompute `hasKittyPlacements` from both screens.
    ///
    /// Call this after any change that can empty or fill `placementsByKey`.
    /// The scrolling paths read the flag once per scrolled line, so it must
    /// never report `false` while a placement is still stored.
    func updateHasKittyPlacements() {
        hasKittyPlacements = !kittyGraphicsState.primary.placementsByKey.isEmpty
            || !kittyGraphicsState.alternate.placementsByKey.isEmpty
    }

    private func nextKittyGeneration() -> UInt64 {
        nextKittyGeneration(for: kittyGraphicsStore)
    }

    @discardableResult
    private func nextKittyGeneration(for store: KittyGraphicsScreenState) -> UInt64 {
        let result = kittyGraphicsState.nextGeneration
        kittyGraphicsState.nextGeneration &+= 1
        if kittyGraphicsState.nextGeneration == 0 {
            kittyGraphicsState.nextGeneration = 1
        }
        store.generation = result
        return result
    }

    func handleKittyGraphics(_ data: ArraySlice<UInt8>) {
        guard options.kittyGraphics.storageLimitBytesPerScreen > 0,
              data.count <= Terminal.kittyMaxApcBytes else {
            return
        }
        kittyGraphicsState.activeIsAlternate = isCurrentBufferAlternate
        let (control, payload) = parseKittyGraphicsControl(data)
        if control.invalidControl {
            if var pending = kittyGraphicsState.pending {
                kittyGraphicsState.pending = nil
                if control.suppressResponses > pending.control.suppressResponses {
                    pending.control.suppressResponses = control.suppressResponses
                }
                sendKittyError(control: pending.control, message: "EINVAL: invalid control data")
            } else {
                sendKittyError(control: control, message: "EINVAL: invalid control data")
            }
            return
        }

        if control.imageId != nil && control.imageNumber != nil {
            sendKittyError(control: control, message: "EINVAL: image ID and number are mutually exclusive")
            return
        }

        if control.action == "d" || control.action == "D" {
            kittyGraphicsState.pending = nil
        }

        if control.more == 1 {
            if kittyGraphicsState.pending == nil {
                // Ghostty invalidates an explicitly identified retransmission as
                // soon as its first chunk arrives. A later abort must not expose
                // the old pixels or placements again.
                if (control.action == "t" || control.action == "T"),
                   let imageId = control.imageId {
                    removeKittyImage(imageId: imageId)
                }
                var pending = KittyGraphicsPending(control: control)
                appendKittyChunk(payload, to: &pending)
                kittyGraphicsState.pending = pending
            } else {
                guard var pending = kittyGraphicsState.pending else {
                    return
                }
                // Transfer ownership before append so Data can grow in place.
                kittyGraphicsState.pending = nil
                if control.suppressResponses > pending.control.suppressResponses {
                    pending.control.suppressResponses = control.suppressResponses
                }
                appendKittyChunk(payload, to: &pending)
                kittyGraphicsState.pending = pending
            }
            return
        }

        if var pending = kittyGraphicsState.pending {
            kittyGraphicsState.pending = nil
            if control.suppressResponses > pending.control.suppressResponses {
                pending.control.suppressResponses = control.suppressResponses
            }
            appendKittyChunk(payload, to: &pending)
            if pending.overflowed {
                sendKittyError(control: pending.control, message: "EFBIG: payload too large")
                return
            }
            processKittyGraphics(
                control: pending.control,
                payload: .decoded(pending.invalidData ? nil : pending.data))
            return
        }

        processKittyGraphics(control: control, payload: .base64(payload))
    }

    /// Returns the exact decoded byte count for a valid base64 slice, or `nil`
    /// if its length or trailing padding cannot be valid base64.
    private static func kittyDecodedBase64ByteCount(_ payload: ArraySlice<UInt8>) -> Int? {
        let count = payload.count
        guard count > 0 else { return 0 }
        let remainder = count % 4
        if remainder == 1 {
            return nil
        }
        if remainder != 0 {
            if payload[payload.index(before: payload.endIndex)] == UInt8(ascii: "=") {
                return nil
            }
            return (count / 4) * 3 + (remainder - 1)
        }
        let lastIndex = payload.index(before: payload.endIndex)
        let secondLastIndex = payload.index(before: lastIndex)
        let lastIsPad = payload[lastIndex] == UInt8(ascii: "=")
        let padding = lastIsPad ? (payload[secondLastIndex] == UInt8(ascii: "=") ? 2 : 1) : 0
        return (count / 4) * 3 - padding
    }

    /// Decodes one chunk and appends its bytes to `pending`.
    ///
    /// Kitty and Ghostty decode each chunk independently as it arrives, so
    /// clients may pad (or omit padding on) individual chunks without corrupting
    /// the combined stream or counting per-chunk padding against the size limit.
    private func appendKittyChunk(_ payload: ArraySlice<UInt8>, to pending: inout KittyGraphicsPending) {
        guard !pending.overflowed, !pending.invalidData else { return }
        guard let expectedDecodedBytes = Self.kittyDecodedBase64ByteCount(payload) else {
            pending.data = Data()
            pending.invalidData = true
            return
        }
        let maxPendingRawBytes = kittyMaxPendingRawBytesLimit(for: pending.control)
        guard pending.data.count <= maxPendingRawBytes,
              expectedDecodedBytes <= maxPendingRawBytes - pending.data.count else {
            pending.data = Data()
            pending.overflowed = true
            return
        }
        guard let chunk = decodeKittyBase64Payload(payload) else {
            pending.data = Data()
            pending.invalidData = true
            return
        }
        guard chunk.count <= maxPendingRawBytes - pending.data.count else {
            pending.data = Data()
            pending.overflowed = true
            return
        }
        pending.data.append(chunk)
    }

    func parseKittyGraphicsControl(_ data: ArraySlice<UInt8>) -> (KittyGraphicsControl, ArraySlice<UInt8>) {
        let separator = data.firstIndex(of: UInt8(ascii: ";"))
        let controlBytes: ArraySlice<UInt8>
        let payload: ArraySlice<UInt8>
        if let separator = separator {
            controlBytes = data[data.startIndex..<separator]
            payload = data[(separator+1)..<data.endIndex]
        } else {
            controlBytes = data
            payload = data[data.endIndex..<data.endIndex]
        }

        var charValues: [UInt8: UInt8] = [:]
        var signedValues: [UInt8: Int32] = [:]
        var uintValues: [UInt8: UInt32] = [:]
        var invalidControl = false

        var start = controlBytes.startIndex
        while start < controlBytes.endIndex {
            let end = controlBytes[start..<controlBytes.endIndex].firstIndex(of: UInt8(ascii: ",")) ?? controlBytes.endIndex
            let chunk = controlBytes[start..<end]
            if let eq = chunk.firstIndex(of: UInt8(ascii: "=")),
               chunk.distance(from: chunk.startIndex, to: eq) == 1 {
                let key = chunk[chunk.startIndex]
                let valueBytes = chunk[(eq + 1)..<chunk.endIndex]
                let isLetterKey = (key >= UInt8(ascii: "a") && key <= UInt8(ascii: "z")) ||
                    (key >= UInt8(ascii: "A") && key <= UInt8(ascii: "Z"))
                if isLetterKey, !valueBytes.isEmpty {
                    switch key {
                    case UInt8(ascii: "a"), UInt8(ascii: "t"), UInt8(ascii: "o"), UInt8(ascii: "d"):
                        if valueBytes.count == 1,
                           let value = valueBytes.first,
                           (value >= UInt8(ascii: "a") && value <= UInt8(ascii: "z")) ||
                           (value >= UInt8(ascii: "A") && value <= UInt8(ascii: "Z")) {
                            charValues[key] = value
                        } else {
                            invalidControl = true
                        }
                    case UInt8(ascii: "z"), UInt8(ascii: "H"), UInt8(ascii: "V"):
                        if valueBytes.count <= 11,
                           let raw = String(bytes: valueBytes, encoding: .ascii),
                           let value = Int32(raw) {
                            signedValues[key] = value
                        } else {
                            invalidControl = true
                        }
                    case UInt8(ascii: "q"), UInt8(ascii: "f"), UInt8(ascii: "s"), UInt8(ascii: "v"),
                         UInt8(ascii: "x"), UInt8(ascii: "y"), UInt8(ascii: "w"), UInt8(ascii: "h"),
                         UInt8(ascii: "i"), UInt8(ascii: "I"), UInt8(ascii: "p"), UInt8(ascii: "P"),
                         UInt8(ascii: "Q"), UInt8(ascii: "X"), UInt8(ascii: "Y"), UInt8(ascii: "U"),
                         UInt8(ascii: "m"), UInt8(ascii: "c"), UInt8(ascii: "r"), UInt8(ascii: "C"),
                         UInt8(ascii: "S"), UInt8(ascii: "O"), UInt8(ascii: "N"):
                        if valueBytes.count <= 11,
                           valueBytes.allSatisfy({ $0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9") }),
                           let raw = String(bytes: valueBytes, encoding: .ascii),
                           let value = UInt32(raw) {
                            uintValues[key] = value
                        } else {
                            invalidControl = true
                        }
                    default:
                        // Unknown single-letter key: ignore for forward compatibility.
                        break
                    }
                } else {
                    invalidControl = true
                }
            } else if !chunk.isEmpty {
                invalidControl = true
            }
            start = end == controlBytes.endIndex ? end : end + 1
        }

        func signedValue(_ key: UInt8, default value: Int = 0) -> Int {
            guard let raw = signedValues[key] else { return value }
            return Int(raw)
        }

        func intValue(_ key: UInt8, default value: Int = 0) -> Int {
            guard let raw = uintValues[key] else { return value }
            return Int(clamping: raw)
        }

        func uintValue(_ key: UInt8) -> UInt32? {
            guard let value = uintValues[key], value > 0 else { return nil }
            return value
        }

        func charValue(_ key: UInt8, default value: Character) -> Character {
            guard let raw = charValues[key] else { return value }
            return Character(UnicodeScalar(raw))
        }

        func optionalCharValue(_ key: UInt8) -> Character? {
            guard let raw = charValues[key] else { return nil }
            return Character(UnicodeScalar(raw))
        }

        let action = charValue(UInt8(ascii: "a"), default: "t")
        let quietValue = intValue(UInt8(ascii: "q"), default: 0)
        let suppressResponses = quietValue == 0 ? 0 : (quietValue == 1 ? 1 : 2)
        let format = intValue(UInt8(ascii: "f"), default: 32)
        let transmission = charValue(UInt8(ascii: "t"), default: "d")
        let width = intValue(UInt8(ascii: "s"), default: 0)
        let height = intValue(UInt8(ascii: "v"), default: 0)
        let cropX = intValue(UInt8(ascii: "x"), default: 0)
        let cropY = intValue(UInt8(ascii: "y"), default: 0)
        let cropWidth = intValue(UInt8(ascii: "w"), default: 0)
        let cropHeight = intValue(UInt8(ascii: "h"), default: 0)
        let imageId = uintValue(UInt8(ascii: "i"))
        let imageNumber = uintValue(UInt8(ascii: "I"))
        let placementId = uintValue(UInt8(ascii: "p"))
        let parentImageId = uintValue(UInt8(ascii: "P"))
        let parentPlacementId = uintValue(UInt8(ascii: "Q"))
        let offsetH = signedValue(UInt8(ascii: "H"), default: 0)
        let offsetV = signedValue(UInt8(ascii: "V"), default: 0)
        let pixelOffsetX = intValue(UInt8(ascii: "X"), default: 0)
        let pixelOffsetY = intValue(UInt8(ascii: "Y"), default: 0)
        let unicodePlaceholder = intValue(UInt8(ascii: "U"), default: 0)
        let zIndex = signedValue(UInt8(ascii: "z"), default: 0)
        var more = intValue(UInt8(ascii: "m"), default: 0) > 0 ? 1 : 0
        let compression = optionalCharValue(UInt8(ascii: "o"))
        let columns = intValue(UInt8(ascii: "c"), default: 0)
        let rows = intValue(UInt8(ascii: "r"), default: 0)
        let cursorPolicy = intValue(UInt8(ascii: "C"), default: 0)
        let deleteMode = optionalCharValue(UInt8(ascii: "d"))
        let dataSize = intValue(UInt8(ascii: "S"), default: 0)
        let dataOffset = intValue(UInt8(ascii: "O"), default: 0)
        let usage = uintValues[UInt8(ascii: "N")] ?? 0

        if transmission != "d" {
            more = 0
        }

        let control = KittyGraphicsControl(action: action,
                                           suppressResponses: suppressResponses,
                                           format: format,
                                           transmission: transmission,
                                           width: width,
                                           height: height,
                                           cropX: cropX,
                                           cropY: cropY,
                                           cropWidth: cropWidth,
                                           cropHeight: cropHeight,
                                           dataSize: dataSize,
                                           dataOffset: dataOffset,
                                           imageId: imageId,
                                           imageNumber: imageNumber,
                                           placementId: placementId,
                                           parentImageId: parentImageId,
                                           parentPlacementId: parentPlacementId,
                                           offsetH: offsetH,
                                           offsetV: offsetV,
                                           pixelOffsetX: pixelOffsetX,
                                           pixelOffsetY: pixelOffsetY,
                                           unicodePlaceholder: unicodePlaceholder,
                                           zIndex: zIndex,
                                           more: more,
                                           compression: compression,
                                           columns: columns,
                                           rows: rows,
                                           cursorPolicy: cursorPolicy,
                                           deleteMode: deleteMode,
                                           usage: usage,
                                           invalidControl: invalidControl)
        return (control, payload)
    }

    private enum KittyGraphicsPayloadInput {
        case base64(ArraySlice<UInt8>)
        case decoded(Data?)
    }

    private func processKittyGraphics(control: KittyGraphicsControl, payload: KittyGraphicsPayloadInput) {
        if control.imageId != nil && control.imageNumber != nil {
            sendKittyError(control: control, message: "EINVAL: image ID and number are mutually exclusive")
            return
        }
        switch control.action {
        case "q":
            handleKittyQuery(control: control, payload: payload)
        case "t", "T":
            handleKittyTransmit(control: control, payload: payload, display: control.action == "T")
        case "p":
            handleKittyPut(control: control)
        case "d", "D":
            handleKittyDelete(control: control)
        case "f":
            handleKittyAnimationFrame(control: control, payload: payload)
        case "a":
            handleKittyAnimationControl(control: control)
        case "c":
            handleKittyAnimationComposition(control: control)
        default:
            sendKittyError(control: control, message: "EINVAL: unsupported action")
        }
    }

    /// Answers a support query (`a=q`).
    ///
    /// This has to honour the transmission medium in `t=`. It used to always decode
    /// the payload as direct (`t=d`) pixel data, which made every query for a
    /// file-based medium fail: clients probe with `a=q,t=f,f=32,s=1,v=1` whose
    /// payload is a *file path*, so checking its length against the `1 x 1 x 4`
    /// bytes implied by `f=32,s=1,v=1` rejected it as `EINVAL: bad payload`.
    /// Clients read that as "this terminal cannot do file transfers" and fall back
    /// to sending every frame inline through the pty - orders of magnitude more
    /// data, all of it parsed and decompressed on the thread that feeds the
    /// terminal.
    ///
    /// A query loads the image without storing it. Temporary files and shared
    /// memory must still be removed after reading, as required by `t=`.
    private func handleKittyQuery(control: KittyGraphicsControl, payload: KittyGraphicsPayloadInput) {
        guard control.imageId != nil else {
            sendKittyError(control: control, message: "EINVAL: image ID required")
            return
        }
        let result = loadKittyPayload(control: control, payload: payload)
        guard result.payload != nil else {
            sendKittyError(control: control, message: result.errorMessage ?? "EINVAL: invalid data")
            return
        }
        sendKittyOk(control: control, imageId: control.imageId, imageNumber: control.imageNumber, placementId: control.placementId)
    }

    private static func takeRootPixels(from image: inout KittyGraphicsImage) -> [UInt8] {
        switch image.payload {
        case .rgba(let bytes, let width, let height):
            image.payload = .rgba(bytes: [], width: width, height: height)
            return bytes
        }
    }

    private static func takeAnimation(from image: inout KittyGraphicsImage) -> KittyGraphicsAnimation? {
        let animation = image.animation
        image.animation = nil
        return animation
    }

    private static func takeFirstFramePixels(from animation: inout KittyGraphicsAnimation) -> [UInt8] {
        let bytes = animation.frames[0].rgba
        animation.frames[0].rgba = []
        return bytes
    }

    private static func makeKittyBackgroundCanvas(
        width: Int,
        height: Int,
        red: UInt8,
        green: UInt8,
        blue: UInt8,
        alpha: UInt8
    ) -> [UInt8] {
        let rowBytes = width * 4
        let totalBytes = rowBytes * height
        if red == green && green == blue && blue == alpha {
            return [UInt8](repeating: red, count: totalBytes)
        }
        var row: [UInt8] = []
        row.reserveCapacity(rowBytes)
        for _ in 0..<width {
            row.append(red)
            row.append(green)
            row.append(blue)
            row.append(alpha)
        }
        var canvas: [UInt8] = []
        canvas.reserveCapacity(totalBytes)
        for _ in 0..<height {
            canvas.append(contentsOf: row)
        }
        return canvas
    }

    private func kittyImageMetadata(
        in store: KittyGraphicsScreenState,
        imageId: UInt32
    ) -> (width: Int, height: Int, frameCount: Int)? {
        guard let image = store.imagesById[imageId],
              case .rgba(_, let width, let height) = image.payload else {
            return nil
        }
        return (width, height, image.animation?.frames.count ?? 1)
    }

    private func resolveExistingKittyImageId(control: KittyGraphicsControl) -> UInt32? {
        let store = kittyGraphicsStore
        if let imageId = control.imageId, store.imagesById[imageId] != nil {
            return imageId
        }
        if let number = control.imageNumber,
           let imageId = store.imageNumbers[number],
           store.imagesById[imageId] != nil {
            return imageId
        }
        return nil
    }

    private func handleKittyAnimationFrame(control: KittyGraphicsControl, payload: KittyGraphicsPayloadInput) {
        // Phase 1: validate and reserve storage before detaching or mutating store state.
        guard let imageId = resolveExistingKittyImageId(control: control) else {
            sendKittyError(control: control, message: control.imageId == nil && control.imageNumber == nil
                ? "EINVAL: image ID or number required"
                : "ENOENT: image not found")
            return
        }
        let loaded = loadKittyPayload(control: control, payload: payload)
        guard let payload = loaded.payload else {
            sendKittyError(control: control, message: loaded.errorMessage ?? "EINVAL: invalid data")
            return
        }
        guard case .rgba(let frameBytes, let frameWidth, let frameHeight) = payload else {
            sendKittyError(control: control, message: "EINVAL: invalid data")
            return
        }
        let store = kittyGraphicsStore
        guard let (imageWidth, imageHeight, existingFrameCount) = kittyImageMetadata(
            in: store, imageId: imageId) else {
            sendKittyError(control: control, message: "EINVAL: invalid data")
            return
        }
        guard frameWidth <= imageWidth, frameHeight <= imageHeight else {
            sendKittyError(control: control, message: "EINVAL: frame dimensions exceed image")
            return
        }

        let requested = control.rows
        let frameNumber = requested == 0 || requested > existingFrameCount + 1
            ? existingFrameCount + 1
            : requested
        let isAppending = frameNumber == existingFrameCount + 1
        let baseFrame = control.columns
        if isAppending {
            if baseFrame > 0 && baseFrame > existingFrameCount {
                sendKittyError(control: control, message: "EINVAL: base frame not found")
                return
            }
            guard reserveKittyStorageBytes(
                imageWidth * imageHeight * 4,
                excludingImageId: imageId) else {
                sendKittyError(control: control, message: "ENOSPC: animation frame storage full")
                return
            }
        }

        let overwrite = control.pixelOffsetX == 1
        let isFullFrameOverwrite = overwrite
            && control.cropX == 0
            && control.cropY == 0
            && frameWidth == imageWidth
            && frameHeight == imageHeight
            && frameBytes.count == imageWidth * imageHeight * 4

        // Phase 2: tight detach -> mutate/compose -> re-insert scope.
        guard var image = store.imagesById.removeValue(forKey: imageId) else {
            sendKittyError(control: control, message: "ENOENT: image not found")
            return
        }
        var animation: KittyGraphicsAnimation
        if let existing = Self.takeAnimation(from: &image) {
            animation = existing
        } else {
            let rootBytes = Self.takeRootPixels(from: &image)
            animation = KittyGraphicsAnimation(frames: [
                KittyGraphicsAnimationFrame(rgba: rootBytes, gapMilliseconds: 0)
            ])
        }

        var needsRedraw = false
        if isAppending {
            var canvas: [UInt8]
            if isFullFrameOverwrite {
                canvas = frameBytes
            } else {
                if baseFrame > 0 {
                    canvas = animation.frames[baseFrame - 1].rgba
                } else {
                    let background = UInt32(truncatingIfNeeded: control.pixelOffsetY)
                    let red = UInt8(truncatingIfNeeded: background >> 24)
                    let green = UInt8(truncatingIfNeeded: background >> 16)
                    let blue = UInt8(truncatingIfNeeded: background >> 8)
                    let alpha = UInt8(truncatingIfNeeded: background)
                    canvas = Self.makeKittyBackgroundCanvas(
                        width: imageWidth,
                        height: imageHeight,
                        red: red,
                        green: green,
                        blue: blue,
                        alpha: alpha)
                }
                composeKittyPixels(
                    destination: &canvas,
                    destinationWidth: imageWidth,
                    destinationHeight: imageHeight,
                    source: frameBytes,
                    sourceWidth: frameWidth,
                    sourceHeight: frameHeight,
                    destinationX: control.cropX,
                    destinationY: control.cropY,
                    overwrite: overwrite)
            }
            let gap: UInt32 = control.zIndex > 0
                ? UInt32(control.zIndex)
                : (control.zIndex < 0 ? 0 : 40)
            animation.frames.append(KittyGraphicsAnimationFrame(
                rgba: canvas, gapMilliseconds: gap))
            image.byteSize += canvas.count
            store.totalImageBytes += canvas.count
        } else {
            let index = frameNumber - 1
            if control.zIndex != 0 {
                animation.frames[index].gapMilliseconds = control.zIndex > 0
                    ? UInt32(control.zIndex) : 0
            }
            if isFullFrameOverwrite {
                animation.frames[index].rgba = frameBytes
            } else {
                if index == 0 {
                    _ = Self.takeRootPixels(from: &image)
                }
                composeKittyPixels(
                    destination: &animation.frames[index].rgba,
                    destinationWidth: imageWidth,
                    destinationHeight: imageHeight,
                    source: frameBytes,
                    sourceWidth: frameWidth,
                    sourceHeight: frameHeight,
                    destinationX: control.cropX,
                    destinationY: control.cropY,
                    overwrite: overwrite)
            }
            if index == animation.currentIndex {
                image.contentGeneration = nextKittyGeneration()
                animation.frameShownAtNanoseconds = nil
                needsRedraw = true
            }
        }

        let shouldScheduleTimer = animation.playbackState != .stopped
        image.payload = .rgba(
            bytes: animation.frames[0].rgba,
            width: imageWidth,
            height: imageHeight)
        image.animation = animation
        store.imagesById[imageId] = image

        // Phase 3: post-commit side effects with `image` back in `store.imagesById`.
        if needsRedraw {
            updateFullScreen()
        }
        _ = nextKittyGeneration()
        if shouldScheduleTimer {
            scheduleKittyAnimationTimer()
        }
        sendKittyOk(
            control: control,
            imageId: imageId,
            imageNumber: control.imageNumber,
            placementId: control.placementId,
            frame: UInt32(frameNumber))
    }

    private func handleKittyAnimationControl(control: KittyGraphicsControl) {
        guard let resolved = resolveExistingKittyImage(control: control) else {
            sendKittyError(control: control, message: control.imageId == nil && control.imageNumber == nil
                ? "EINVAL: image ID or number required"
                : "ENOENT: image not found")
            return
        }
        var image = resolved.image
        guard case .rgba(let rootBytes, _, _) = image.payload else { return }
        var animation = image.animation ?? KittyGraphicsAnimation(frames: [
            KittyGraphicsAnimationFrame(rgba: rootBytes, gapMilliseconds: 0)
        ])
        let frame = control.rows
        if frame > 0 && frame <= animation.frames.count && control.zIndex != 0 {
            animation.frames[frame - 1].gapMilliseconds = control.zIndex > 0
                ? UInt32(control.zIndex) : 0
        }
        let current = control.columns
        if current > 0 && current <= animation.frames.count {
            animation.currentIndex = current - 1
            animation.frameShownAtNanoseconds = nil
            image.contentGeneration = nextKittyGeneration()
            updateFullScreen()
        }
        if control.height > 0 {
            animation.maxLoops = UInt32(control.height - 1)
        }
        let previousState = animation.playbackState
        switch control.width {
        case 1:
            animation.playbackState = .stopped
        case 2:
            animation.playbackState = .runningWait
        case 3:
            animation.playbackState = .running
        default:
            break
        }
        if control.width >= 1 && control.width <= 3 {
            animation.currentLoop = 0
            if previousState == .stopped && animation.playbackState != .stopped {
                animation.frameShownAtNanoseconds = nil
            }
        }
        image.animation = animation
        kittyGraphicsState.imagesById[resolved.imageId] = image
        _ = nextKittyGeneration()
        if animation.playbackState != .stopped {
            scheduleKittyAnimationTimer()
        }
    }

    private func handleKittyAnimationComposition(control: KittyGraphicsControl) {
        // Phase 1: validate before detaching or mutating store state.
        guard let imageId = resolveExistingKittyImageId(control: control) else {
            sendKittyError(control: control, message: control.imageId == nil && control.imageNumber == nil
                ? "EINVAL: image ID or number required"
                : "ENOENT: image not found")
            return
        }
        let store = kittyGraphicsStore
        guard let (imageWidth, imageHeight, frameCount) = kittyImageMetadata(
            in: store, imageId: imageId) else {
            sendKittyError(control: control, message: "EINVAL: image data incomplete")
            return
        }
        let destinationFrame = control.columns
        let sourceFrame = control.rows
        guard sourceFrame > 0, sourceFrame <= frameCount else {
            sendKittyError(control: control, message: "ENOENT: source frame not found")
            return
        }
        guard destinationFrame > 0, destinationFrame <= frameCount else {
            sendKittyError(control: control, message: "ENOENT: destination frame not found")
            return
        }
        let width = control.cropWidth > 0 ? control.cropWidth : imageWidth
        let height = control.cropHeight > 0 ? control.cropHeight : imageHeight
        let sourceX = control.pixelOffsetX
        let sourceY = control.pixelOffsetY
        guard control.cropX >= 0, control.cropY >= 0,
              control.cropX <= imageWidth - width,
              control.cropY <= imageHeight - height else {
            sendKittyError(control: control, message: "EINVAL: destination rectangle out of bounds")
            return
        }
        guard sourceX >= 0, sourceY >= 0,
              sourceX <= imageWidth - width,
              sourceY <= imageHeight - height else {
            sendKittyError(control: control, message: "EINVAL: source rectangle out of bounds")
            return
        }
        if sourceFrame == destinationFrame,
           kittyRectanglesOverlap(
            x1: sourceX, y1: sourceY, x2: control.cropX, y2: control.cropY,
            width: width, height: height) {
            sendKittyError(control: control, message: "EINVAL: source and destination rectangles overlap")
            return
        }

        // Phase 2: tight detach -> compose -> re-insert scope.
        guard var image = store.imagesById.removeValue(forKey: imageId) else {
            sendKittyError(control: control, message: "ENOENT: image not found")
            return
        }
        let overwrite = control.cursorPolicy != 0
        let srcIndex = sourceFrame - 1
        let dstIndex = destinationFrame - 1
        var needsRedraw = false

        if frameCount == 1 {
            // Handles both root-only images (`image.animation == nil`) and
            // 1-frame animations created by `a=f,r=1`, collapsing `animation`
            // back to `nil`.
            var rootBytes: [UInt8]
            if var animation = Self.takeAnimation(from: &image) {
                _ = Self.takeRootPixels(from: &image)
                rootBytes = Self.takeFirstFramePixels(from: &animation)
            } else {
                rootBytes = Self.takeRootPixels(from: &image)
            }
            composeKittyCanvasPixelsInPlace(
                canvas: &rootBytes,
                canvasWidth: imageWidth,
                width: width,
                height: height,
                sourceX: sourceX,
                sourceY: sourceY,
                destinationX: control.cropX,
                destinationY: control.cropY,
                overwrite: overwrite)
            image.payload = .rgba(
                bytes: rootBytes,
                width: imageWidth,
                height: imageHeight)
            image.animation = nil
            image.contentGeneration = nextKittyGeneration()
            needsRedraw = true
        } else if var animation = Self.takeAnimation(from: &image) {
            if dstIndex == 0 {
                _ = Self.takeRootPixels(from: &image)
            }
            if srcIndex == dstIndex {
                composeKittyCanvasPixelsInPlace(
                    canvas: &animation.frames[dstIndex].rgba,
                    canvasWidth: imageWidth,
                    width: width,
                    height: height,
                    sourceX: sourceX,
                    sourceY: sourceY,
                    destinationX: control.cropX,
                    destinationY: control.cropY,
                    overwrite: overwrite)
            } else if overwrite
                && width == imageWidth
                && height == imageHeight
                && sourceX == 0
                && sourceY == 0
                && control.cropX == 0
                && control.cropY == 0 {
                animation.frames[dstIndex].rgba = animation.frames[srcIndex].rgba
            } else {
                let source = animation.frames[srcIndex].rgba
                composeKittyCanvasPixels(
                    destination: &animation.frames[dstIndex].rgba,
                    source: source,
                    canvasWidth: imageWidth,
                    width: width,
                    height: height,
                    sourceX: sourceX,
                    sourceY: sourceY,
                    destinationX: control.cropX,
                    destinationY: control.cropY,
                    overwrite: overwrite)
            }
            if dstIndex == 0 {
                image.payload = .rgba(
                    bytes: animation.frames[0].rgba,
                    width: imageWidth,
                    height: imageHeight)
            }
            if dstIndex == animation.currentIndex {
                image.contentGeneration = nextKittyGeneration()
                needsRedraw = true
            }
            image.animation = animation
        }
        store.imagesById[imageId] = image

        // Phase 3: post-commit side effects with `image` back in `store.imagesById`.
        if needsRedraw {
            updateFullScreen()
        }
        _ = nextKittyGeneration()
        sendKittyOk(
            control: control,
            imageId: imageId,
            imageNumber: control.imageNumber,
            placementId: control.placementId)
    }

    private func resolveExistingKittyImage(
        control: KittyGraphicsControl
    ) -> (imageId: UInt32, image: KittyGraphicsImage)? {
        if let imageId = control.imageId,
           let image = kittyGraphicsState.imagesById[imageId] {
            return (imageId, image)
        }
        if let number = control.imageNumber,
           let imageId = kittyGraphicsState.imageNumbers[number],
           let image = kittyGraphicsState.imagesById[imageId] {
            return (imageId, image)
        }
        return nil
    }

    private func handleKittyTransmit(control: KittyGraphicsControl, payload: KittyGraphicsPayloadInput, display: Bool) {
        if let imageId = control.imageId {
            removeKittyImage(imageId: imageId)
        }
        let payloadResult = loadKittyPayload(control: control, payload: payload)
        if let errorMessage = payloadResult.errorMessage {
            sendKittyError(control: control, message: errorMessage)
            return
        }
        guard let payload = payloadResult.payload else {
            sendKittyError(control: control, message: "EINVAL: bad payload")
            return
        }
        handleKittyTransmitPayload(control: control, payload: payload, display: display)
    }

    private func handleKittyTransmitPayload(control: KittyGraphicsControl, payload: KittyGraphicsPayload, display: Bool) {
        let resolved = resolveKittyImageId(control: control)
        if let error = resolved.errorMessage {
            sendKittyError(control: control, message: error)
            return
        }

        if let id = resolved.imageId {
            guard storeKittyImage(
                payload: payload,
                imageId: id,
                imageNumber: resolved.imageNumber,
                transient: (control.usage & 1) != 0) else {
                sendKittyError(control: control, message: "ENOMEM: out of memory")
                return
            }
        }

        var displayed = true
        if display {
            displayed = displayKittyImage(payload: payload, control: control, imageId: resolved.imageId, imageNumber: resolved.imageNumber)
        }

        if resolved.shouldReply && displayed {
            sendKittyOk(control: control, imageId: resolved.imageId, imageNumber: resolved.imageNumber, placementId: control.placementId)
        }
    }

    private func handleKittyPut(control: KittyGraphicsControl) {
        let resolved = resolveKittyImageForDisplay(control: control)
        guard let image = resolved.image else {
            sendKittyError(control: control, message: "ENOENT: image not found")
            return
        }

        let displayed = displayKittyImage(payload: image.payload, control: control, imageId: resolved.imageId, imageNumber: resolved.imageNumber)

        if resolved.shouldReply && displayed {
            sendKittyOk(control: control, imageId: resolved.imageId, imageNumber: resolved.imageNumber, placementId: control.placementId)
        }
    }

    private func handleKittyDelete(control: KittyGraphicsControl) {
        let mode = control.deleteMode ?? "a"
        let freesData = String(mode).uppercased() == String(mode)
        var selectedImageIds = Set<UInt32>()
        switch String(mode).lowercased() {
        case "a":
            let cellSize = currentKittyCellSize()
            let store = kittyGraphicsStore
            selectedImageIds = deletePlacementsByPosition(
                cellSize: cellSize,
                includeScrollbackPlaceholders: true,
                deleteWhenUnresolved: true
            ) { record, position in
                recordIntersectsScreen(record, at: position, in: store, cellSize: cellSize)
            }
        case "i":
            guard let imageId = control.imageId else { return }
            selectedImageIds.insert(imageId)
            deletePlacementsByImageId(imageId: imageId, placementId: control.placementId)
        case "n":
            guard let imageNumber = control.imageNumber else { return }
            if let imageId = kittyGraphicsState.imageNumbers[imageNumber] {
                selectedImageIds.insert(imageId)
            }
            deletePlacementsByImageNumber(imageNumber: imageNumber, placementId: control.placementId)
        case "c":
            let rowAdd = buffer.y.addingReportingOverflow(buffer.yBase)
            guard !rowAdd.overflow else { return }
            let cellSize = currentKittyCellSize()
            let store = kittyGraphicsStore
            let colIndex = buffer.x
            let rowIndex = rowAdd.partialValue
            selectedImageIds = deletePlacementsByPosition(cellSize: cellSize) { record, position in
                recordIntersectsCell(record, at: position, col: colIndex, row: rowIndex, in: store, cellSize: cellSize)
            }
        case "p":
            guard control.cropX > 0, control.cropY > 0 else { return }
            let rowAdd = (control.cropY - 1).addingReportingOverflow(buffer.yBase)
            guard !rowAdd.overflow else { return }
            let cellSize = currentKittyCellSize()
            let store = kittyGraphicsStore
            let colIndex = control.cropX - 1
            let rowIndex = rowAdd.partialValue
            selectedImageIds = deletePlacementsByPosition(cellSize: cellSize) { record, position in
                recordIntersectsCell(record, at: position, col: colIndex, row: rowIndex, in: store, cellSize: cellSize)
            }
        case "q":
            guard control.cropX > 0, control.cropY > 0 else { return }
            let rowAdd = (control.cropY - 1).addingReportingOverflow(buffer.yBase)
            guard !rowAdd.overflow else { return }
            let cellSize = currentKittyCellSize()
            let store = kittyGraphicsStore
            let colIndex = control.cropX - 1
            let rowIndex = rowAdd.partialValue
            let zIndex = control.zIndex
            selectedImageIds = deletePlacementsByPosition(cellSize: cellSize) { record, position in
                record.zIndex == zIndex &&
                    recordIntersectsCell(record, at: position, col: colIndex, row: rowIndex, in: store, cellSize: cellSize)
            }
        case "x":
            guard control.cropX > 0 else { return }
            let cellSize = currentKittyCellSize()
            let store = kittyGraphicsStore
            let colIndex = control.cropX - 1
            selectedImageIds = deletePlacementsByPosition(cellSize: cellSize) { record, position in
                recordIntersectsColumn(record, at: position, col: colIndex, in: store, cellSize: cellSize)
            }
        case "y":
            guard control.cropY > 0 else { return }
            let rowAdd = (control.cropY - 1).addingReportingOverflow(buffer.yBase)
            guard !rowAdd.overflow else { return }
            let cellSize = currentKittyCellSize()
            let store = kittyGraphicsStore
            let rowIndex = rowAdd.partialValue
            selectedImageIds = deletePlacementsByPosition(cellSize: cellSize) { record, position in
                recordIntersectsRow(record, at: position, row: rowIndex, in: store, cellSize: cellSize)
            }
        case "z":
            selectedImageIds = imageIdsForPlacements { !$0.isVirtual && $0.zIndex == control.zIndex }
            deletePlacementsWithZIndex(control.zIndex)
        case "r":
            guard control.cropY > 0, control.cropX <= control.cropY else { return }
            let minId = UInt32(clamping: max(0, control.cropX))
            let maxId = UInt32(clamping: control.cropY)
            selectedImageIds = Set(kittyGraphicsState.imagesById.keys.filter { $0 >= minId && $0 <= maxId })
            deletePlacementsByImageIdRange(minId: minId, maxId: maxId)
        case "f":
            deleteKittyAnimationFrame(control: control, freesData: freesData)
            return
        default:
            return
        }
        selectedImageIds.formUnion(removeOrphanedKittyPlacements())
        if freesData {
            cleanupUnusedKittyImages(imageIds: selectedImageIds)
        }
    }

    private func deleteKittyAnimationFrame(
        control: KittyGraphicsControl,
        freesData: Bool
    ) {
        guard let resolved = resolveExistingKittyImage(control: control) else { return }
        guard var animation = resolved.image.animation,
              animation.frames.count > 1 else {
            if freesData { removeKittyImage(imageId: resolved.imageId) }
            return
        }
        let requested = max(1, min(control.rows, animation.frames.count))
        let index = requested - 1
        let removed = animation.frames.remove(at: index)
        var image = resolved.image
        image.byteSize = max(0, image.byteSize - removed.rgba.count)
        kittyGraphicsState.totalImageBytes = max(
            0, kittyGraphicsState.totalImageBytes - removed.rgba.count)
        if animation.frames.count == 1 {
            let root = animation.frames[0]
            if case .rgba(_, let width, let height) = image.payload {
                image.payload = .rgba(bytes: root.rgba, width: width, height: height)
            }
            image.animation = nil
        } else {
            if index < animation.currentIndex {
                animation.currentIndex -= 1
            } else if animation.currentIndex >= animation.frames.count {
                animation.currentIndex = animation.frames.count - 1
            }
            animation.frameShownAtNanoseconds = nil
            image.animation = animation
        }
        image.contentGeneration = nextKittyGeneration()
        kittyGraphicsState.imagesById[resolved.imageId] = image
        _ = nextKittyGeneration()
        updateFullScreen()
    }

    private func resolveKittyImageId(control: KittyGraphicsControl) -> (imageId: UInt32?, imageNumber: UInt32?, shouldReply: Bool, errorMessage: String?) {
        if let number = control.imageNumber {
            var newId: UInt32 = 1
            while newId != 0 && kittyGraphicsState.imagesById[newId] != nil {
                newId &+= 1
            }
            if newId == 0 { newId = 1 }
            return (newId, number, true, nil)
        }

        if let id = control.imageId {
            return (id, nil, true, nil)
        }

        var id = kittyGraphicsState.nextImageId
        while id == 0 || kittyGraphicsState.imagesById[id] != nil {
            id &+= 1
        }
        kittyGraphicsState.nextImageId = id &+ 1
        return (id, nil, false, nil)
    }

    private func resolveKittyImageForDisplay(control: KittyGraphicsControl) -> (image: KittyGraphicsImage?, imageId: UInt32?, imageNumber: UInt32?, shouldReply: Bool) {
        if let number = control.imageNumber, let imageId = kittyGraphicsState.imageNumbers[number], let image = updateKittyImageAccess(imageId: imageId) {
            return (image, imageId, number, control.suppressResponses == 0)
        }
        if let imageId = control.imageId, let image = updateKittyImageAccess(imageId: imageId) {
            return (image, imageId, nil, control.suppressResponses == 0)
        }
        return (nil, nil, nil, control.suppressResponses == 0)
    }

    private func decodeKittyPayload(control: KittyGraphicsControl, payload: KittyGraphicsPayloadInput) -> KittyGraphicsPayload? {
        decodeKittyPayloadDetailed(
            control: control, payload: payload).payload
    }

    private func decodeKittyPayloadDetailed(
        control: KittyGraphicsControl,
        payload: KittyGraphicsPayloadInput
    ) -> (payload: KittyGraphicsPayload?, errorMessage: String?) {
        let decoded: Data
        switch payload {
        case .decoded(let data):
            guard let data, !data.isEmpty,
                  data.count <= kittyMaxImageBytesLimit else {
                return (nil, "EINVAL: invalid data")
            }
            decoded = data
        case .base64(let bytes):
            guard !bytes.isEmpty,
                  let expectedDecoded = Self.kittyDecodedBase64ByteCount(bytes),
                  expectedDecoded <= kittyMaxImageBytesLimit,
                  let data = decodeKittyBase64Payload(bytes),
                  !data.isEmpty,
                  data.count <= kittyMaxImageBytesLimit else {
                return (nil, "EINVAL: invalid data")
            }
            decoded = data
        }
        if control.format != 0 && control.format != 24 &&
            control.format != 32 && control.format != 100 {
            return (nil, "EINVAL: unsupported format")
        }
        if control.format != 100 {
            guard control.width > 0, control.height > 0 else {
                return (nil, "EINVAL: dimensions required")
            }
            let bytesPerPixel = control.format == 24 ? 3 : 4
            guard validateKittyRawDimensions(width: control.width, height: control.height, bytesPerPixel: bytesPerPixel) else {
                return (nil, "EINVAL: dimensions too large")
            }
        }
        let rawData: Data
        if let compression = control.compression {
            guard compression == "z" else { return (nil, "EINVAL: unsupported format") }
            guard let inflated = decompressZlib(decoded, limit: kittyInflateLimit(control: control)),
                  inflated.count <= kittyMaxImageBytesLimit else {
                return (nil, "EINVAL: decompression failed")
            }
            rawData = inflated
        } else {
            rawData = decoded
        }
        if control.format != 100 {
            let bytesPerPixel = control.format == 24 ? 3 : 4
            let expected = control.width * control.height * bytesPerPixel
            if rawData.count < expected {
                return (nil, "ENODATA: insufficient data")
            }
            if rawData.count > expected {
                if control.action != "f" {
                    return (nil, "EINVAL: invalid data")
                }
            }
        }
        guard let payload = decodeKittyPayloadData(control: control, rawData: rawData) else {
            return (nil, "EINVAL: invalid data")
        }
        return (payload, nil)
    }

    private func cropRgba(bytes: [UInt8], width: Int, height: Int, x: Int, y: Int, w: Int, h: Int) -> (bytes: [UInt8], width: Int, height: Int)? {
        let startX = max(0, min(x, width))
        let startY = max(0, min(y, height))
        let maxWidth = width - startX
        let maxHeight = height - startY
        let cropWidth = max(0, min(w > 0 ? w : maxWidth, maxWidth))
        let cropHeight = max(0, min(h > 0 ? h : maxHeight, maxHeight))

        if cropWidth == width && cropHeight == height && startX == 0 && startY == 0 {
            return (bytes, width, height)
        }
        if cropWidth <= 0 || cropHeight <= 0 {
            return nil
        }

        var cropped = [UInt8](repeating: 0, count: cropWidth * cropHeight * 4)
        let srcRowBytes = width * 4
        let dstRowBytes = cropWidth * 4
        for row in 0..<cropHeight {
            let srcIndex = (startY + row) * srcRowBytes + startX * 4
            let dstIndex = row * dstRowBytes
            cropped.replaceSubrange(dstIndex..<(dstIndex + dstRowBytes), with: bytes[srcIndex..<(srcIndex + dstRowBytes)])
        }
        return (cropped, cropWidth, cropHeight)
    }

    /// Decode image bytes with the core decoder. WASI supports PNG.
    public func decodeTerminalImage(_ data: TerminalData) -> (bytes: [UInt8], width: Int, height: Int)? {
        decodePngToRgba(data)
    }

    /// Read IHDR before invoking a decoder that can allocate from its dimensions.
    func validateKittyPNGHeader(
        _ data: Data,
        maxDimension: Int? = nil,
        maxPixelBytes: Int? = nil
    ) -> Bool {
        let signature: [UInt8] = [137, 80, 78, 71, 13, 10, 26, 10]
        guard data.count >= 33, data.starts(with: signature) else { return false }
        let header = Array(data.prefix(33))
        guard header[8..<16].elementsEqual([0, 0, 0, 13, 73, 72, 68, 82]) else { return false }
        func word(_ offset: Int) -> UInt32 {
            (UInt32(header[offset]) << 24) | (UInt32(header[offset + 1]) << 16)
                | (UInt32(header[offset + 2]) << 8) | UInt32(header[offset + 3])
        }
        guard let width = Int(exactly: word(16)), let height = Int(exactly: word(20)) else { return false }
        let depth = Int(header[24])
        let channels: Int
        switch (header[25], depth) {
        case (0, 1), (0, 2), (0, 4), (0, 8), (0, 16): channels = 1
        case (2, 8), (2, 16): channels = 3
        case (3, 1), (3, 2), (3, 4), (3, 8): channels = 1
        case (4, 8), (4, 16): channels = 2
        case (6, 8), (6, 16): channels = 4
        default: return false
        }
        // Apply the existing per-buffer limit to samples and RGBA8 output.
        // This checks the larger buffer, not total peak decoder memory.
        let bytesPerPixel = max(4, (channels * depth + 7) / 8)
        return validateKittyRawDimensions(
            width: width,
            height: height,
            bytesPerPixel: bytesPerPixel,
            maxDimension: maxDimension,
            maxPixelBytes: maxPixelBytes)
    }

    #if canImport(ImageIO) && canImport(CoreGraphics)
    private static let kittyIndexedPaletteIndices = Data(0...255)

    private static func decodeIndexedCGImageToRgba(
        _ image: CGImage,
        width: Int,
        height: Int
    ) -> [UInt8]? {
        #if canImport(Accelerate)
        guard let colorSpace = image.colorSpace,
              colorSpace.model == .indexed,
              image.bitsPerComponent == 8,
              image.bitsPerPixel == 8,
              image.alphaInfo == .none,
              !image.bitmapInfo.contains(.floatComponents),
              image.decode == nil,
              !image.isMask else {
            return nil
        }
        let srcBytesPerRow = image.bytesPerRow
        guard srcBytesPerRow >= width,
              let rawData = image.dataProvider?.data else {
            return nil
        }
        let requiredBytes = (height - 1) * srcBytesPerRow + width
        guard CFDataGetLength(rawData) >= requiredBytes,
              let srcBase = CFDataGetBytePtr(rawData) else {
            return nil
        }
        // Convert the 256-entry palette once through Core Graphics so sRGB,
        // gAMA, cHRM, ICC profiles, and out-of-range index clamping match
        // CGContext.draw bit-for-bit without per-pixel ColorSync overhead.
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue |
            CGImageAlphaInfo.premultipliedLast.rawValue
        var lut = [Pixel_F](repeating: 0, count: 256)
        guard let paletteProvider = CGDataProvider(data: kittyIndexedPaletteIndices as CFData),
              let paletteImage = CGImage(
                  width: 256,
                  height: 1,
                  bitsPerComponent: 8,
                  bitsPerPixel: 8,
                  bytesPerRow: 256,
                  space: colorSpace,
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                  provider: paletteProvider,
                  decode: nil,
                  shouldInterpolate: false,
                  intent: image.renderingIntent),
              let paletteContext = CGContext(
                  data: &lut,
                  width: 256,
                  height: 1,
                  bitsPerComponent: 8,
                  bytesPerRow: 256 * 4,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: bitmapInfo) else {
            return nil
        }
        paletteContext.interpolationQuality = .none
        paletteContext.draw(paletteImage, in: CGRect(x: 0, y: 0, width: 256, height: 1))

        let dstBytesPerRow = width * 4
        var output = [UInt8](repeating: 0, count: height * dstBytesPerRow)
        let error: vImage_Error = output.withUnsafeMutableBytes { dstRaw in
            guard let dstBase = dstRaw.baseAddress else {
                return kvImageNullPointerArgument
            }
            var srcBuf = vImage_Buffer(
                data: UnsafeMutableRawPointer(mutating: srcBase),
                height: vImagePixelCount(height),
                width: vImagePixelCount(width),
                rowBytes: srcBytesPerRow)
            var dstBuf = vImage_Buffer(
                data: dstBase,
                height: vImagePixelCount(height),
                width: vImagePixelCount(width),
                rowBytes: dstBytesPerRow)
            return vImageLookupTable_Planar8toPlanarF(
                &srcBuf,
                &dstBuf,
                &lut,
                vImage_Flags(kvImageDoNotTile))
        }
        guard error == kvImageNoError else {
            return nil
        }
        return output
        #else
        return nil
        #endif
    }
    #endif

    func decodePngToRgba(_ data: Data) -> (bytes: [UInt8], width: Int, height: Int)? {
        #if canImport(ImageIO) && canImport(CoreGraphics)
        if data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]), !validateKittyPNGHeader(data) {
            return nil
        }
        let imageOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, imageOptions),
              let dimensions = validatedKittyImageDimensions(source),
              let image = CGImageSourceCreateImageAtIndex(source, 0, imageOptions) else {
            return nil
        }
        let width = image.width
        let height = image.height
        guard width == dimensions.width, height == dimensions.height else {
            return nil
        }
        if let indexedOutput = Self.decodeIndexedCGImageToRgba(image, width: width, height: height) {
            return (indexedOutput, width, height)
        }
        let bytesPerPixel = 4
        let bytesPerRow = width * bytesPerPixel
        var output = [UInt8](repeating: 0, count: height * bytesPerRow)
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue |
            CGImageAlphaInfo.premultipliedLast.rawValue
        guard let context = CGContext(data: &output,
                                      width: width,
                                      height: height,
                                      bitsPerComponent: 8,
                                      bytesPerRow: bytesPerRow,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: bitmapInfo) else {
            return nil
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        // Core Graphics renders into premultiplied RGBA. The terminal core and
        // both renderers use canonical straight-alpha RGBA.
        let needsUnpremultiply: Bool
        switch image.alphaInfo {
        case .none, .noneSkipLast, .noneSkipFirst:
            needsUnpremultiply = false
        default:
            needsUnpremultiply = true
        }
        if needsUnpremultiply {
            #if canImport(Accelerate)
            output.withUnsafeMutableBytes { raw in
                guard let base = raw.baseAddress else {
                    return
                }
                var buf = vImage_Buffer(
                    data: base,
                    height: vImagePixelCount(height),
                    width: vImagePixelCount(width),
                    rowBytes: bytesPerRow)
                let error = vImageUnpremultiplyData_RGBA8888(
                    &buf,
                    &buf,
                    vImage_Flags(kvImageDoNotTile))
                precondition(error == kvImageNoError, "vImageUnpremultiplyData_RGBA8888 failed: \(error)")
            }
            #else
            for index in stride(from: 0, to: output.count, by: 4) {
                let alpha = Int(output[index + 3])
                if alpha == 0 {
                    output[index] = 0
                    output[index + 1] = 0
                    output[index + 2] = 0
                } else if alpha < 255 {
                    for component in index..<(index + 3) {
                        output[component] = UInt8(min(255, (Int(output[component]) * 255 + alpha / 2) / alpha))
                    }
                }
            }
            #endif
        }
        return (output, width, height)
        #elseif canImport(PNG)
        guard validateKittyPNGHeader(data) else { return nil }
        var source = KittyPngDataSource(bytes: Array(data))
        guard let image = try? PNG.Image.decompress(stream: &source),
              validateKittyDimensions(width: image.size.x, height: image.size.y) else {
            return nil
        }
        let pixels = image.unpack(as: PNG.RGBA<UInt8>.self)
        var output: [UInt8] = []
        output.reserveCapacity(pixels.count * 4)
        for pixel in pixels {
            output.append(pixel.r)
            output.append(pixel.g)
            output.append(pixel.b)
            output.append(pixel.a)
        }
        return (output, image.size.x, image.size.y)
        #else
        return nil
        #endif
    }

    private func loadKittyPayload(control: KittyGraphicsControl, payload: KittyGraphicsPayloadInput) -> (payload: KittyGraphicsPayload?, errorMessage: String?) {
        switch control.transmission {
        case "d":
            return decodeKittyPayloadDetailed(
                control: control, payload: payload)
        case "f":
            guard options.kittyGraphics.localMediaPolicy.contains(.regularFiles) else {
                return (nil, "EINVAL: unsupported medium")
            }
            return loadKittyFilePayload(control: control, payload: payload, temporary: false)
        case "t":
            guard options.kittyGraphics.localMediaPolicy.contains(.temporaryFiles),
                  options.kittyGraphics.trustedTemporaryDirectory != nil else {
                return (nil, "EINVAL: unsupported medium")
            }
            return loadKittyFilePayload(control: control, payload: payload, temporary: true)
        case "s":
            guard options.kittyGraphics.localMediaPolicy.contains(.sharedMemory) else {
                return (nil, "EINVAL: unsupported medium")
            }
            return loadKittySharedMemoryPayload(control: control, payload: payload)
        default:
            return (nil, "EINVAL: unsupported medium")
        }
    }

    private func decodeKittyPayloadData(control: KittyGraphicsControl, rawData: Data) -> KittyGraphicsPayload? {
        guard rawData.count <= kittyMaxImageBytesLimit else {
            return nil
        }

        switch control.format {
        case 100:
            guard let decoded = decodePngToRgba(rawData) else { return nil }
            return .rgba(bytes: decoded.bytes, width: decoded.width, height: decoded.height)
        case 24:
            guard validateKittyRawDimensions(width: control.width, height: control.height, bytesPerPixel: 3) else {
                return nil
            }
            let expected = control.width * control.height * 3
            guard rawData.count >= expected else {
                return nil
            }
            var rgba = [UInt8]()
            rgba.reserveCapacity(control.width * control.height * 4)
            var idx = rawData.startIndex
            let end = rawData.index(rawData.startIndex, offsetBy: expected)
            while idx < end {
                let r = rawData[idx]
                let g = rawData[rawData.index(after: idx)]
                let b = rawData[rawData.index(idx, offsetBy: 2)]
                rgba.append(r)
                rgba.append(g)
                rgba.append(b)
                rgba.append(255)
                idx = rawData.index(idx, offsetBy: 3)
            }
            return .rgba(bytes: rgba, width: control.width, height: control.height)
        case 0, 32:
            guard validateKittyRawDimensions(width: control.width, height: control.height, bytesPerPixel: 4) else {
                return nil
            }
            let expected = control.width * control.height * 4
            guard rawData.count >= expected else {
                return nil
            }
            return .rgba(
                bytes: Array(rawData.prefix(expected)),
                width: control.width,
                height: control.height)
        default:
            return nil
        }
    }

    /// Decodes the base64 payload of a single Kitty graphics sequence.
    /// An empty payload decodes to empty `Data`. Trailing `=` padding may be
    /// omitted (as `kitten icat` does with Go's `base64.RawStdEncoding`), while
    /// malformed lengths (`4n + 1`) and misplaced or partial padding are rejected.
    private func decodeKittyBase64Payload(_ payload: ArraySlice<UInt8>) -> Data? {
        guard !payload.isEmpty else { return Data() }
        let remainder = payload.count % 4
        guard remainder != 1 else { return nil }
        var paddingCount = 0
        for byte in payload {
            if byte == UInt8(ascii: "=") {
                paddingCount += 1
                if paddingCount > 2 {
                    return nil
                }
                continue
            }
            if paddingCount > 0 {
                return nil
            }
            guard (byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z")) ||
                  (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "z")) ||
                  (byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9")) ||
                  byte == UInt8(ascii: "+") || byte == UInt8(ascii: "/") else {
                return nil
            }
        }
        if remainder != 0 {
            guard paddingCount == 0 else { return nil }
            var padded = Data()
            padded.reserveCapacity(payload.count + (4 - remainder))
            padded.append(contentsOf: payload)
            padded.append(contentsOf: repeatElement(UInt8(ascii: "="), count: 4 - remainder))
            return Data(base64Encoded: padded, options: [])
        }
        return Data(base64Encoded: Data(payload), options: [])
    }

    private func decompressKittyData(_ data: Data, control: KittyGraphicsControl) -> Data? {
        guard let compression = control.compression else {
            return data
        }
        guard compression == "z" else {
            return nil
        }
        guard let inflated = decompressZlib(data, limit: kittyInflateLimit(control: control)),
              inflated.count <= kittyMaxImageBytesLimit else {
            return nil
        }
        return inflated
    }

    private func validateKittyDimensions(
        width: Int,
        height: Int,
        maxDimension: Int? = nil
    ) -> Bool {
        let dimensionLimit = maxDimension ?? kittyMaxImageDimensionLimit
        guard width > 0, height > 0, dimensionLimit > 0 else {
            return false
        }
        return width <= dimensionLimit && height <= dimensionLimit
    }

    private func validateKittyRawDimensions(
        width: Int,
        height: Int,
        bytesPerPixel: Int,
        maxDimension: Int? = nil,
        maxPixelBytes: Int? = nil
    ) -> Bool {
        guard bytesPerPixel > 0,
              validateKittyDimensions(width: width, height: height, maxDimension: maxDimension) else {
            return false
        }
        let byteLimit = maxPixelBytes ?? kittyMaxImageBytesLimit
        guard byteLimit > 0 else { return false }
        let (pixelCount, overflow) = Int64(width).multipliedReportingOverflow(by: Int64(height))
        guard !overflow else { return false }
        let limit = Int64(byteLimit) / Int64(bytesPerPixel)
        return pixelCount <= limit
    }

    #if canImport(ImageIO)
    /// Estimates the decoded bytes per pixel that ImageIO allocates for a
    /// raster image, based on its color model, alpha channel, bit depth, and
    /// floating-point sample flag.
    static func estimatedDecodedBytesPerPixel(from props: [CFString: Any]) -> Int? {
        let depth = (props[kCGImagePropertyDepth] as? NSNumber)?.intValue ?? 8
        let isFloat = (props[kCGImagePropertyIsFloat] as? NSNumber)?.boolValue ?? false
        guard depth > 0, depth <= 64 else {
            return nil
        }
        let hasAlpha = (props[kCGImagePropertyHasAlpha] as? NSNumber)?.boolValue ?? false
        let baseChannels: Int
        if let colorModel = props[kCGImagePropertyColorModel] as? String {
            if colorModel == (kCGImagePropertyColorModelGray as String) {
                baseChannels = 1
            } else if colorModel == (kCGImagePropertyColorModelRGB as String)
                || colorModel == (kCGImagePropertyColorModelLab as String) {
                baseChannels = 3
            } else {
                baseChannels = 4
            }
        } else {
            baseChannels = 4
        }
        let channels = baseChannels + (hasAlpha ? 1 : 0)
        let rawBytesPerChannel = max(1, (depth + 7) / 8)
        let bytesPerChannel = isFloat ? max(4, rawBytesPerChannel) : rawBytesPerChannel
        return max(4, channels * bytesPerChannel)
    }

    /// Check format allowlist and metadata for every ImageIO container before creating its bitmap.
    func validatedKittyImageDimensions(
        _ source: CGImageSource,
        maxDimension: Int? = nil,
        maxPixelBytes: Int? = nil
    ) -> (width: Int, height: Int)? {
        guard let type = CGImageSourceGetType(source) as String?,
              Self.allowedRasterImageTypes.contains(type) else {
            return nil
        }
        let metadataOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, metadataOptions) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int,
              let bytesPerPixel = Self.estimatedDecodedBytesPerPixel(from: props),
              validateKittyRawDimensions(
                width: width,
                height: height,
                bytesPerPixel: bytesPerPixel,
                maxDimension: maxDimension,
                maxPixelBytes: maxPixelBytes) else {
            return nil
        }
        return (width, height)
    }
    #endif

    #if !os(Windows) && !os(WASI)
    private func decodeKittyLocalName(_ payload: KittyGraphicsPayloadInput) -> String? {
        let bytes: Data
        switch payload {
        case .base64(let encoded):
            guard encoded.count <= Self.kittyBase64ByteLimit(forRawBytes: Int(PATH_MAX) - 1),
                  let decoded = decodeKittyBase64Payload(encoded) else {
                return nil
            }
            bytes = decoded
        case .decoded(let decoded):
            guard let decoded else { return nil }
            bytes = decoded
        }
        guard !bytes.isEmpty, bytes.count < Int(PATH_MAX),
              !bytes.contains(0) else { return nil }
        return String(data: bytes, encoding: .utf8)
    }
    #endif

    private func loadKittyFilePayload(control: KittyGraphicsControl, payload: KittyGraphicsPayloadInput, temporary: Bool) -> (payload: KittyGraphicsPayload?, errorMessage: String?) {
        #if os(Windows) || os(WASI)
        return (nil, "ENOTSUP: unsupported transmission")
        #else
        guard let path = decodeKittyLocalName(payload),
              let resolved = resolveKittyRealPath(path), isKittySafePath(resolved),
              let data = readKittyFileData(path: resolved, temporary: temporary,
                                           offset: control.dataOffset,
                                           size: kittyLocalReadSize(control, name: path)) else {
            return (nil, "EINVAL: bad payload")
        }
        return decodeKittyLocalData(data, control: control)
        #endif
    }

    private func loadKittySharedMemoryPayload(control: KittyGraphicsControl, payload: KittyGraphicsPayloadInput) -> (payload: KittyGraphicsPayload?, errorMessage: String?) {
        #if os(Windows) || os(WASI) || os(Android)
        return (nil, "ENOTSUP: unsupported transmission")
        #else
        guard let name = decodeKittyLocalName(payload),
              Terminal.isPlausibleSharedMemoryName(name) else {
            return (nil, "EINVAL: bad payload")
        }
        let decodedSize = kittyExpectedDataSize(control: control)
        if control.format != 100, decodedSize == nil {
            return (nil, "EINVAL: bad payload")
        }
        let fd = name.withCString { swiftShmOpen($0, O_RDONLY, 0) }
        guard fd >= 0 else { return (nil, "EINVAL: bad payload") }
        defer { close(fd) }
        guard let data = readKittySharedMemory(fd: fd,
                                               expectedSize: control.compression == nil ? decodedSize : nil,
                                               offset: control.dataOffset,
                                               size: kittyLocalReadSize(control, name: name)) else {
            return (nil, "EINVAL: bad payload")
        }
        let result = decodeKittyLocalData(data, control: control)
        if result.payload != nil {
            _ = name.withCString { shm_unlink($0) }
        }
        return result
        #endif
    }

    private func kittyLocalReadSize(_ control: KittyGraphicsControl, name: String) -> Int {
        // The kitten icat 0.45 support probe puts the byte count of the
        // name in S, although the source contains only one RGB pixel.
        if control.action == "q", control.transmission == "t" || control.transmission == "s",
           control.format == 24, control.width == 1, control.height == 1,
           control.compression == nil, control.dataOffset == 0,
           control.dataSize == name.utf8.count, control.dataSize > 3 {
            return 3
        }
        return control.dataSize
    }

    private func decodeKittyLocalData(_ data: Data, control: KittyGraphicsControl) -> (payload: KittyGraphicsPayload?, errorMessage: String?) {
        guard let rawData = decompressKittyData(data, control: control),
              let payload = decodeKittyPayloadData(control: control, rawData: rawData) else {
            return (nil, "EINVAL: bad payload")
        }
        return (payload, nil)
    }

    private func kittyExpectedDataSize(control: KittyGraphicsControl) -> Int? {
        switch control.format {
        case 100:
            return nil
        case 24:
            guard validateKittyRawDimensions(width: control.width, height: control.height, bytesPerPixel: 3) else {
                return nil
            }
            return control.width * control.height * 3
        case 0, 32:
            guard validateKittyRawDimensions(width: control.width, height: control.height, bytesPerPixel: 4) else {
                return nil
            }
            return control.width * control.height * 4
        default:
            return nil
        }
    }

    #if !os(Windows) && !os(WASI)
    private func resolveKittyRealPath(_ path: String) -> String? {
        guard let resolved = path.withCString({ realpath($0, nil) }) else { return nil }
        defer { free(resolved) }
        return String(validatingCString: resolved)
    }

    private func isKittySafePath(_ path: String) -> Bool {
        if path.hasPrefix("/proc/") || path.hasPrefix("/sys/") {
            return false
        }
        if path.hasPrefix("/dev/") && !path.hasPrefix("/dev/shm/") {
            return false
        }
        return true
    }

    // Start at the trusted directory. Do not follow a symlink if a path
    // component changes after realpath. Keep the parent open for unlinkat.
    private func openKittyTemporaryParent(_ path: String) -> (fd: Int32, name: String)? {
        guard let configured = options.kittyGraphics.trustedTemporaryDirectory,
              configured.isFileURL, !configured.path.isEmpty,
              let root = resolveKittyRealPath(configured.path) else { return nil }
        let prefix = root == "/" ? root : root + "/"
        guard path.utf8.starts(with: prefix.utf8) else { return nil }
        // Clients such as tg put the marker in a subdirectory. A marker in
        // the trusted root must not authorize removal of all files below it.
        let relativePath = String(decoding: path.utf8.dropFirst(prefix.utf8.count), as: UTF8.self)
        guard relativePath.contains("tty-graphics-protocol") else { return nil }
        let components = relativePath.utf8.split(separator: UInt8(ascii: "/"))
        guard let last = components.last else { return nil }
        let name = String(decoding: last, as: UTF8.self)

        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        var parent = open(root, flags)
        guard parent >= 0 else { return nil }
        for component in components.dropLast() {
            let next = openat(parent, String(decoding: component, as: UTF8.self), flags)
            close(parent)
            guard next >= 0 else { return nil }
            parent = next
        }
        return (parent, name)
    }

    private func readKittyFileData(path: String, temporary: Bool, offset: Int, size: Int) -> Data? {
        let parent: Int32
        let name: String
        if temporary {
            guard let entry = openKittyTemporaryParent(path) else { return nil }
            (parent, name) = entry
        } else {
            (parent, name) = (AT_FDCWD, path)
        }
        defer { if temporary { close(parent) } }

        var entry = stat()
        guard fstatat(parent, name, &entry, AT_SYMLINK_NOFOLLOW) == 0,
              entry.st_mode & S_IFMT == S_IFREG else { return nil }
        let fd = openat(parent, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG,
              st.st_dev == entry.st_dev, st.st_ino == entry.st_ino else { return nil }
        defer {
            // Leave a replacement file alone if the name changed during the read.
            if temporary, fstatat(parent, name, &entry, AT_SYMLINK_NOFOLLOW) == 0,
               entry.st_dev == st.st_dev, entry.st_ino == st.st_ino {
                _ = unlinkat(parent, name, 0)
            }
        }

        guard let length = Int(exactly: st.st_size), offset < length else { return nil }
        let available = length - offset
        let count = size > 0 ? size : available
        guard count <= available, count <= kittyMaxImageBytesLimit else { return nil }
        return readKittyBytes(fd: fd, offset: offset, count: count)
    }

    private func readKittyBytes(fd: Int32, offset: Int, count: Int) -> Data? {
        var data = Data(count: count)
        let complete = data.withUnsafeMutableBytes { buffer -> Bool in
            guard let base = buffer.baseAddress else { return false }
            var done = 0
            while done < count {
                let n = pread(fd, base.advanced(by: done), count - done, off_t(offset + done))
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { return false }
                done += n
            }
            return true
        }
        return complete ? data : nil
    }
    #endif

    #if !os(Windows) && !os(WASI) && !os(Android)
    /// Terminal output can request removal of an object. Check its name
    /// before opening it, including the forms that Darwin accepts without a slash.
    static func isPlausibleSharedMemoryName(_ name: String) -> Bool {
        #if canImport(Darwin)
        let maxLength = 31   // PSHMNAMLEN
        #else
        let maxLength = name.hasPrefix("/") ? 256 : 255
        #endif
        guard !name.isEmpty, name.utf8.count <= maxLength, !name.utf8.contains(0) else { return false }
        let hasSlash = name.hasPrefix("/")
        let body = name.dropFirst(hasSlash ? 1 : 0)
        let lower = body.lowercased()
        guard !body.isEmpty, !lower.hasPrefix("apple."), !lower.hasPrefix("com.apple.") else { return false }

        if hasSlash {
            return !body.utf8.contains(UInt8(ascii: "/"))
        }
        if body.hasPrefix("icat-") {
            let suffix = body.dropFirst(5)
            return !suffix.isEmpty && suffix.allSatisfy {
                $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_")
            }
        }
        #if canImport(Darwin)
        // App groups use group.identifier or TEAMID.identifier and one object name.
        let parts = body.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[1].isEmpty,
              let dot = parts[0].firstIndex(of: ".") else { return false }
        let prefix = parts[0][..<dot]
        let identifier = parts[0][parts[0].index(after: dot)...]
        guard !prefix.isEmpty, !identifier.isEmpty, identifier.allSatisfy({
            $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-")
        }) else { return false }
        return prefix == "group" || prefix.allSatisfy { $0.isASCII && ($0.isUppercase || $0.isNumber) }
        #else
        return false
        #endif
    }

    private func readKittySharedMemory(fd: Int32, expectedSize: Int?, offset: Int, size: Int) -> Data? {
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_uid == geteuid(),
              let length = Int(exactly: st.st_size), offset < length else { return nil }
        // The OS can round the object up to a page. Limit the bytes we copy,
        // and count from O even when the raw pixel dimensions supply the size.
        let available = length - offset
        let count = size > 0 ? min(size, available) : (expectedSize ?? available)
        guard count <= available, count <= kittyMaxImageBytesLimit else { return nil }

        #if os(Linux)
        // A concurrent truncate can cause SIGBUS with a file-backed mapping.
        return readKittyBytes(fd: fd, offset: offset, count: count)
        #else
        // Darwin shared memory requires mmap. Map only the requested pages.
        let pageOffset = offset % Int(getpagesize())
        let mapSize = pageOffset + count
        guard let map = mmap(nil, mapSize, PROT_READ, MAP_SHARED, fd, off_t(offset - pageOffset)),
              map != MAP_FAILED else { return nil }
        defer { munmap(map, mapSize) }
        return Data(bytes: map.advanced(by: pageOffset), count: count)
        #endif
    }
    #endif

    private func displayKittyImage(payload: KittyGraphicsPayload, control: KittyGraphicsControl, imageId: UInt32?, imageNumber: UInt32?) -> Bool {
        guard let imageId else { return false }
        let isVirtual = control.unicodePlaceholder != 0
        if isVirtual && (control.parentImageId != nil || control.parentPlacementId != nil) {
            sendKittyError(control: control, message: "EINVAL: virtual placement cannot refer to a parent")
            return false
        }
        let origin = resolveKittyPlacementOrigin(control: control)
        if let errorMessage = origin.errorMessage {
            sendKittyError(control: control, message: errorMessage)
            return false
        }
        if let parentImageId = control.parentImageId,
           let parentPlacementId = control.parentPlacementId,
           parentImageId == imageId,
           parentPlacementId == control.placementId {
            sendKittyError(control: control, message: "EINVAL: placement cannot be its own parent")
            return false
        }

        let imageSize: (width: Int, height: Int)
        switch payload {
        case .rgba(_, let width, let height):
            imageSize = (width, height)
        }

        let sourceX = max(0, min(control.cropX, imageSize.width))
        let sourceY = max(0, min(control.cropY, imageSize.height))
        let availableWidth = imageSize.width - sourceX
        let availableHeight = imageSize.height - sourceY
        let sourceWidth = max(0, min(control.cropWidth > 0 ? control.cropWidth : availableWidth, availableWidth))
        let sourceHeight = max(0, min(control.cropHeight > 0 ? control.cropHeight : availableHeight, availableHeight))
        guard sourceWidth > 0, sourceHeight > 0 else {
            sendKittyError(control: control, message: "EINVAL: invalid source rectangle")
            return false
        }

        let maxCells = kittyMaxPlacementCellsLimit
        guard maxCells > 0,
              control.columns <= maxCells,
              control.rows <= maxCells else {
            sendKittyError(control: control, message: "EINVAL: placement dimensions too large")
            return false
        }

        let cellSize = currentKittyCellSize()
        let rawOffsetX = max(0, control.pixelOffsetX)
        let rawOffsetY = max(0, control.pixelOffsetY)
        let metrics = kittyPlacementMetrics(
            requestedCols: control.columns,
            requestedRows: control.rows,
            unclippedRows: 0,
            clippedTopRows: 0,
            unclippedOffsetY: 0,
            unclippedSourceWidth: 0,
            unclippedSourceHeight: 0,
            rawOffsetX: rawOffsetX,
            rawOffsetY: rawOffsetY,
            fallbackCols: max(1, control.columns),
            fallbackRows: max(1, control.rows),
            sourceWidth: sourceWidth,
            sourceHeight: sourceHeight,
            cellSize: cellSize)
        guard metrics.cols <= maxCells, metrics.rows <= maxCells else {
            sendKittyError(control: control, message: "EINVAL: placement dimensions too large")
            return false
        }
        let grid = (cols: metrics.cols, rows: metrics.rows)

        if let placementId = control.placementId {
            removeKittyPlacement(imageId: imageId, placementId: placementId)
        }
        let internalPlacementId = control.placementId ?? nextKittyPlacementId(imageId: imageId)
        let placementCol = origin.col ?? buffer.x
        let placementRow = origin.row ?? (buffer.y + buffer.yBase)
        registerKittyPlacement(
            imageId: imageId,
            placementId: internalPlacementId,
            parentImageId: control.parentImageId,
            parentPlacementId: origin.parentPlacementId,
            parentPlacementIsAnonymous: origin.parentPlacementIsAnonymous,
            parentOffsetH: control.offsetH,
            parentOffsetV: control.offsetV,
            pixelOffsetX: rawOffsetX,
            pixelOffsetY: rawOffsetY,
            col: placementCol,
            row: placementRow,
            cols: grid.cols,
            rows: grid.rows,
            zIndex: control.zIndex,
            isVirtual: isVirtual,
            clientPlacementId: control.placementId ?? 0,
            sourceX: sourceX,
            sourceY: sourceY,
            sourceWidth: sourceWidth,
            sourceHeight: sourceHeight,
            requestedCols: control.columns,
            requestedRows: control.rows)

        if let animation = kittyGraphicsState.imagesById[imageId]?.animation,
           animation.playbackState != .stopped {
            kittyGraphicsState.active.newlyPlacedAnimatedImageIds.insert(imageId)
            scheduleKittyAnimationTimer()
        }

        if !isVirtual && !origin.isRelative && control.cursorPolicy != 1 {
            let colAdd = placementCol.addingReportingOverflow(grid.cols)
            let targetColumn = colAdd.overflow ? Int.max : colAdd.partialValue
            let wraps = targetColumn >= cols
            let baseRows = max(0, grid.rows - 1)
            let rowAdd = baseRows.addingReportingOverflow(wraps ? 1 : 0)
            let rowsToMove = rowAdd.overflow ? Int.max : rowAdd.partialValue
            let maximumMoves = rows + max(0, buffer.scrollBottom - buffer.y)
            for _ in 0..<min(rowsToMove, maximumMoves) {
                cmdIndex()
            }
            buffer.x = wraps ? 0 : targetColumn
            restrictCursor()
        }
        updateFullScreen()
        return true
    }

    private func resolveKittyPlacementOrigin(control: KittyGraphicsControl) -> (
        col: Int?, row: Int?, isRelative: Bool,
        parentPlacementId: UInt32?, parentPlacementIsAnonymous: Bool,
        errorMessage: String?
    ) {
        guard let parentImageId = control.parentImageId else {
            return (nil, nil, false, nil, false, nil)
        }
        guard kittyGraphicsState.imagesById[parentImageId] != nil else {
            return (nil, nil, true, nil, false, "ENOPARENT: parent image not found")
        }
        let candidates = kittyGraphicsState.placementsByKey.filter {
            $0.key.imageId == parentImageId && $0.value.isAlternateBuffer == isCurrentBufferAlternate
        }
        let key: KittyPlacementKey
        if let requested = control.parentPlacementId {
            key = KittyPlacementKey(imageId: parentImageId, placementId: requested)
            guard kittyGraphicsState.placementsByKey[key] != nil else {
                return (nil, nil, true, nil, false, "ENOPARENT: parent placement not found")
            }
        } else {
            guard let selected = candidates.min(by: { lhs, rhs in
                let lhsExternal = lhs.value.clientPlacementId > 0
                let rhsExternal = rhs.value.clientPlacementId > 0
                if lhsExternal != rhsExternal { return lhsExternal }
                if lhs.value.clientPlacementId != rhs.value.clientPlacementId {
                    return lhs.value.clientPlacementId < rhs.value.clientPlacementId
                }
                return lhs.value.insertionOrder < rhs.value.insertionOrder
            }) else {
                return (nil, nil, true, nil, false, "ENOPARENT: parent placement not found")
            }
            key = selected.key
        }

        let child = control.imageId.flatMap { imageId in
            control.placementId.map { KittyPlacementKey(imageId: imageId, placementId: $0) }
        }
        if let child, child == key {
                return (nil, nil, true, nil, false, "EINVAL: placement cannot be its own parent")
        }
        var ancestor = key
        var depth = 1
        while let record = kittyGraphicsState.placementsByKey[ancestor],
              let nextImageId = record.parentImageId,
              let nextPlacementId = record.parentPlacementId {
            if depth >= 8 {
                return (nil, nil, true, nil, false, "ETOODEEP: parent chain too deep")
            }
            ancestor = KittyPlacementKey(
                imageId: nextImageId,
                placementId: nextPlacementId,
                isAnonymous: record.parentPlacementIsAnonymous)
            if let child, ancestor == child {
                return (nil, nil, true, nil, false, "ECYCLE: parent chain creates a cycle")
            }
            guard kittyGraphicsState.placementsByKey[ancestor] != nil else {
                return (nil, nil, true, nil, false, "ENOENT: parent chain ancestor not found")
            }
            depth += 1
        }
        let parentPosition: (row: Int, col: Int)
        if kittyGraphicsState.placementsByKey[ancestor]?.isVirtual == true {
            // A program can create a relative placement before it writes the
            // virtual parent's placeholder cells, so no visible placeholder is required.
            parentPosition = (row: buffer.y + buffer.yBase, col: buffer.x)
        } else {
            var resolved: [KittyPlacementKey: (row: Int, col: Int)] = [:]
            var visiting: Set<KittyPlacementKey> = []
            guard let resolvedParent = resolveKittyPlacementPosition(
                for: key,
                placeholderOrigins: [:],
                resolved: &resolved,
                visiting: &visiting) else {
                return (nil, nil, true, nil, false, "ENOPARENT: parent placement not found")
            }
            parentPosition = resolvedParent
        }
        let colAdd = parentPosition.col.addingReportingOverflow(control.offsetH)
        let rowAdd = parentPosition.row.addingReportingOverflow(control.offsetV)
        guard !colAdd.overflow, !rowAdd.overflow else {
            return (nil, nil, true, nil, false, "EINVAL: placement offset overflow")
        }
        return (colAdd.partialValue, rowAdd.partialValue, true, key.placementId, key.isAnonymous, nil)
    }

    private func nextKittyPlacementId(imageId: UInt32) -> UInt32 {
        let state = kittyGraphicsState
        while true {
            let id = state.nextPlacementId
            state.nextPlacementId &+= 1
            guard id != 0 else { continue }
            let key = KittyPlacementKey(
                imageId: imageId,
                placementId: id,
                isAnonymous: true)
            if state.placementsByKey[key] == nil {
                return id
            }
        }
    }

    /// Returns the keys of all virtual placements in `store` that are referenced
    /// as a direct parent by at least one placement on `isAlternate`, or `nil` if
    /// none exist (O(1) fast path when either virtual or non-virtual placements
    /// are absent).
    private func kittyVirtualParentsWithChildren(
        in store: KittyGraphicsScreenState,
        isAlternate: Bool
    ) -> Set<KittyPlacementKey>? {
        guard !store.virtualPlacementsByImage.isEmpty,
              store.relativePlacementCount > 0 else { return nil }
        var virtualParents: Set<KittyPlacementKey>?
        for record in store.placementsByKey.values {
            guard !record.isVirtual,
                  record.isAlternateBuffer == isAlternate,
                  let parentImageId = record.parentImageId,
                  let parentPlacementId = record.parentPlacementId else { continue }
            let parentKey = KittyPlacementKey(
                imageId: parentImageId,
                placementId: parentPlacementId,
                isAnonymous: record.parentPlacementIsAnonymous)
            if let parent = store.placementsByKey[parentKey],
               parent.isVirtual,
               parent.isAlternateBuffer == isAlternate {
                if virtualParents == nil { virtualParents = [] }
                virtualParents!.insert(parentKey)
            }
        }
        return virtualParents
    }

    /// Walks `record`'s parent chain and returns its root key if that root is a
    /// virtual placement, or `nil` otherwise.
    private func virtualRootAncestor(
        of record: KittyPlacementRecord,
        in store: KittyGraphicsScreenState
    ) -> KittyPlacementKey? {
        guard let firstParentImageId = record.parentImageId,
              let firstParentPlacementId = record.parentPlacementId else {
            return nil
        }
        var currentKey = KittyPlacementKey(
            imageId: firstParentImageId,
            placementId: firstParentPlacementId,
            isAnonymous: record.parentPlacementIsAnonymous)
        var depth = 0
        while depth < 16, let current = store.placementsByKey[currentKey] {
            if current.isVirtual {
                return currentKey
            }
            guard let nextImageId = current.parentImageId,
                  let nextPlacementId = current.parentPlacementId else {
                return nil
            }
            currentKey = KittyPlacementKey(
                imageId: nextImageId,
                placementId: nextPlacementId,
                isAnonymous: current.parentPlacementIsAnonymous)
            depth += 1
        }
        return nil
    }

    /// Returns the winning virtual placement key for `placeholder` in render order
    /// using `store.virtualPlacementsByImage` and the shared `matchesVirtualPlacement`
    /// check, caching placement cell dimensions in `metricsCache`.
    private func matchingVirtualPlacementKey(
        for placeholder: KittyPlaceholderCell,
        in store: KittyGraphicsScreenState,
        isAlternate: Bool,
        cellSize: (width: Int, height: Int)?,
        metricsCache: inout [KittyPlacementKey: (cols: Int, rows: Int)]
    ) -> KittyPlacementKey? {
        guard store.imagesById[placeholder.imageId] != nil,
              let entries = store.virtualPlacementsByImage[placeholder.imageId] else {
            return nil
        }
        for entry in entries {
            guard let record = store.placementsByKey[entry.key],
                  record.isAlternateBuffer == isAlternate else { continue }
            if placeholder.placementId != 0 && record.clientPlacementId != placeholder.placementId {
                continue
            }
            let dims: (cols: Int, rows: Int)
            if let cached = metricsCache[entry.key] {
                dims = cached
            } else {
                let metrics = kittyPlacementMetrics(for: record, in: store, cellSize: cellSize)
                dims = (cols: metrics.cols, rows: metrics.rows)
                metricsCache[entry.key] = dims
            }
            if placeholder.matchesVirtualPlacement(
                placementId: record.clientPlacementId,
                columns: dims.cols,
                rows: dims.rows) {
                return entry.key
            }
        }
        return nil
    }

    /// Returns the smallest visible row and smallest visible column among the
    /// placeholder cells of each virtual placement that has relative children,
    /// scanning `rows` rows starting at `top`.
    private func kittyPlaceholderOrigins(
        top: Int,
        in buffer: Buffer,
        cellSize: (width: Int, height: Int)?
    ) -> [KittyPlacementKey: KittyPlaceholderOrigin] {
        let startRow = max(0, top)
        let rowEndAdd = top.addingReportingOverflow(max(0, rows))
        let endRow = rowEndAdd.overflow ? buffer.lines.count : rowEndAdd.partialValue
        return kittyPlaceholderOrigins(
            in: buffer,
            rows: startRow..<endRow,
            store: kittyGraphicsState.active,
            isAlternate: isCurrentBufferAlternate,
            cellSize: cellSize)
    }

    /// Returns the smallest row and smallest column among the placeholder cells
    /// in `rowRange` for each virtual parent in `targetParents` (or every virtual
    /// placement with relative children when `targetParents` is `nil`).
    ///
    /// Matches Ghostty's semantics (all matching placeholder cells of the
    /// virtual placement count, even cells in aspect-fit margins). Scans
    /// logical buffer columns; on BiDi-reordered rows, Apple renderers decode
    /// placeholders by visual column (known limitation).
    private func kittyPlaceholderOrigins(
        in buffer: Buffer,
        rows rowRange: Range<Int>,
        store: KittyGraphicsScreenState,
        isAlternate: Bool,
        targetParents: Set<KittyPlacementKey>? = nil,
        stopWhenAllFound: Bool = false,
        fullLineWidth: Bool = false,
        includeCutCursorLine: Bool = false,
        cellSize: (width: Int, height: Int)?
    ) -> [KittyPlacementKey: KittyPlaceholderOrigin] {
        let virtualParents: Set<KittyPlacementKey>
        if let targetParents {
            guard !targetParents.isEmpty else { return [:] }
            virtualParents = targetParents
        } else {
            guard let discovered = kittyVirtualParentsWithChildren(
                in: store, isAlternate: isAlternate) else { return [:] }
            virtualParents = discovered
        }

        let targetImageIds = Set(virtualParents.map(\.imageId))
        var metricsCache: [KittyPlacementKey: (cols: Int, rows: Int)] = [:]
        var result: [KittyPlacementKey: KittyPlaceholderOrigin] = [:]
        let handlePlaceholder: (Int, KittyPlaceholderCell) -> Bool = { row, placeholder in
            guard targetImageIds.contains(placeholder.imageId),
                  let key = self.matchingVirtualPlacementKey(
                      for: placeholder,
                      in: store,
                      isAlternate: isAlternate,
                      cellSize: cellSize,
                      metricsCache: &metricsCache),
                  virtualParents.contains(key) else {
                return true
            }
            if let existing = result[key] {
                result[key] = KittyPlaceholderOrigin(
                    row: min(existing.row, row),
                    col: min(existing.col, placeholder.col))
            } else {
                result[key] = KittyPlaceholderOrigin(row: row, col: placeholder.col)
                if stopWhenAllFound && result.count == virtualParents.count {
                    return false
                }
            }
            return true
        }
        forEachKittyPlaceholder(
            in: buffer,
            rows: rowRange,
            colLimit: fullLineWidth ? Int.max : nil,
            handlePlaceholder)
        if includeCutCursorLine,
           let cutLine = buffer.restorableCursorLine {
            let cutRow = buffer.yBase + buffer.y
            if rowRange.contains(cutRow) {
                forEachKittyPlaceholder(in: cutLine, row: cutRow, colLimit: nil) { placeholder in
                    _ = handlePlaceholder(cutRow, placeholder)
                    return true
                }
            }
        }
        return result
    }

    private func resolveKittyPlacementPosition(for key: KittyPlacementKey,
                                               placeholderOrigins: [KittyPlacementKey: KittyPlaceholderOrigin],
                                               resolved: inout [KittyPlacementKey: (row: Int, col: Int)],
                                               visiting: inout Set<KittyPlacementKey>) -> (row: Int, col: Int)? {
        if let cached = resolved[key] {
            return cached
        }
        guard let record = kittyGraphicsState.placementsByKey[key],
              record.isAlternateBuffer == isCurrentBufferAlternate else {
            return nil
        }
        if visiting.contains(key) {
            return nil
        }
        visiting.insert(key)

        var base: (row: Int, col: Int)?
        if record.isVirtual {
            base = placeholderOrigins[key].map { (row: $0.row, col: $0.col) }
        } else {
            base = (row: record.row, col: record.col)
        }

        if let parentImageId = record.parentImageId,
           let parentPlacementId = record.parentPlacementId {
            let parentKey = KittyPlacementKey(
                imageId: parentImageId,
                placementId: parentPlacementId,
                isAnonymous: record.parentPlacementIsAnonymous)
            if let parentPos = resolveKittyPlacementPosition(for: parentKey,
                                                             placeholderOrigins: placeholderOrigins,
                                                             resolved: &resolved,
                                                             visiting: &visiting) {
                let rowAdd = parentPos.row.addingReportingOverflow(record.parentOffsetV)
                let colAdd = parentPos.col.addingReportingOverflow(record.parentOffsetH)
                if !rowAdd.overflow && !colAdd.overflow {
                    base = (row: rowAdd.partialValue, col: colAdd.partialValue)
                } else {
                    base = nil
                }
            } else {
                base = nil
            }
        }

        visiting.remove(key)
        if let base {
            resolved[key] = base
        }
        return base
    }

    private func resolvedKittyPlacementPosition(
        for key: KittyPlacementKey,
        record: KittyPlacementRecord,
        in store: KittyGraphicsScreenState,
        isAlternate: Bool,
        placeholderOrigins: [KittyPlacementKey: KittyPlaceholderOrigin],
        resolved: inout [KittyPlacementKey: (row: Int, col: Int)]
    ) -> (row: Int, col: Int)? {
        if record.parentImageId != nil && record.parentPlacementId != nil {
            var visiting = Set<KittyPlacementKey>()
            return resolveKittyPlacementPosition(
                for: key,
                placeholderOrigins: placeholderOrigins,
                resolved: &resolved,
                visiting: &visiting)
        }
        guard record.isAlternateBuffer == isAlternate else { return nil }
        return (row: record.row, col: record.col)
    }

    private struct KittyPlacementMetrics {
        let cols: Int
        let rows: Int
        let offsetX: Int
        let offsetY: Int
        let displayedWidth: Int
        let displayedHeight: Int
        let snapshotPixelWidth: Int
        let snapshotPixelHeight: Int
    }

    private func currentKittyCellSize() -> (width: Int, height: Int)? {
        if hasExplicitPixelGeometry, let pixelGeometry,
           pixelGeometry.cellWidth > 0, pixelGeometry.cellHeight > 0 {
            let size = (pixelGeometry.cellWidth, pixelGeometry.cellHeight)
            kittyGraphicsState.lastKnownCellSize = size
            return size
        }
        if let cellSize = tdel?.cellSizeInPixels(source: self),
           cellSize.width > 0, cellSize.height > 0 {
            kittyGraphicsState.lastKnownCellSize = cellSize
            return cellSize
        }
        if let pixelGeometry, pixelGeometry.cellWidth > 0, pixelGeometry.cellHeight > 0 {
            let size = (pixelGeometry.cellWidth, pixelGeometry.cellHeight)
            kittyGraphicsState.lastKnownCellSize = size
            return size
        }
        return nil
    }

    /// Returns the last known cell pixel size without invoking
    /// `TerminalDelegate.cellSizeInPixels(source:)`, keeping the background
    /// animation timer free of delegate callbacks while `terminalLock` is held.
    private func cachedKittyCellSize() -> (width: Int, height: Int)? {
        if hasExplicitPixelGeometry, let pixelGeometry,
           pixelGeometry.cellWidth > 0, pixelGeometry.cellHeight > 0 {
            return (pixelGeometry.cellWidth, pixelGeometry.cellHeight)
        }
        if let lastKnown = kittyGraphicsState.lastKnownCellSize,
           lastKnown.width > 0, lastKnown.height > 0 {
            return lastKnown
        }
        if let pixelGeometry, pixelGeometry.cellWidth > 0, pixelGeometry.cellHeight > 0 {
            return (pixelGeometry.cellWidth, pixelGeometry.cellHeight)
        }
        return nil
    }

    private func saturatingMultiply(_ a: Int, _ b: Int) -> Int {
        let (product, overflow) = a.multipliedReportingOverflow(by: b)
        if overflow {
            return (a < 0) == (b < 0) ? Int.max : Int.min
        }
        return product
    }

    private func kittyImageDimensions(
        imageId: UInt32,
        in store: KittyGraphicsScreenState
    ) -> (width: Int, height: Int)? {
        guard let image = store.imagesById[imageId] else { return nil }
        switch image.payload {
        case .rgba(_, let width, let height):
            return (width, height)
        }
    }

    private func resolvedSourceRect(
        for record: KittyPlacementRecord,
        imageSize: (width: Int, height: Int)?
    ) -> (x: Int, y: Int, width: Int, height: Int)? {
        if let imageSize {
            let sourceX = max(0, min(record.sourceX, imageSize.width))
            let sourceY = max(0, min(record.sourceY, imageSize.height))
            let availableWidth = imageSize.width - sourceX
            let availableHeight = imageSize.height - sourceY
            let sourceWidth = max(0, min(record.sourceWidth > 0 ? record.sourceWidth : availableWidth, availableWidth))
            let sourceHeight = max(0, min(record.sourceHeight > 0 ? record.sourceHeight : availableHeight, availableHeight))
            guard sourceWidth > 0, sourceHeight > 0 else { return nil }
            return (sourceX, sourceY, sourceWidth, sourceHeight)
        }
        guard record.sourceWidth > 0, record.sourceHeight > 0 else { return nil }
        return (max(0, record.sourceX), max(0, record.sourceY), record.sourceWidth, record.sourceHeight)
    }

    private func kittyPlacementMetrics(
        requestedCols: Int,
        requestedRows: Int,
        unclippedRows: Int,
        clippedTopRows: Int,
        unclippedOffsetY: Int,
        unclippedSourceWidth: Int,
        unclippedSourceHeight: Int,
        rawOffsetX: Int,
        rawOffsetY: Int,
        fallbackCols: Int,
        fallbackRows: Int,
        sourceWidth: Int,
        sourceHeight: Int,
        cellSize: (width: Int, height: Int)?
    ) -> KittyPlacementMetrics {
        guard let cellSize, cellSize.width > 0, cellSize.height > 0 else {
            return KittyPlacementMetrics(
                cols: max(1, requestedCols > 0 ? requestedCols : fallbackCols),
                rows: max(1, requestedRows > 0 ? requestedRows : fallbackRows),
                offsetX: 0,
                offsetY: 0,
                displayedWidth: 0,
                displayedHeight: 0,
                snapshotPixelWidth: 0,
                snapshotPixelHeight: 0)
        }
        let cellW = cellSize.width
        let cellH = cellSize.height
        let srcW = max(1, sourceWidth)
        let srcH = max(1, sourceHeight)
        let offsetX = min(max(0, rawOffsetX), max(0, cellW - 1))
        let offsetY = min(max(0, rawOffsetY), max(0, cellH - 1))

        if requestedCols > 0 && requestedRows > 0 {
            let w = max(1, saturatingMultiply(requestedCols, cellW) - offsetX)
            let h = max(1, saturatingMultiply(requestedRows, cellH) - offsetY)
            return KittyPlacementMetrics(
                cols: requestedCols,
                rows: requestedRows,
                offsetX: offsetX,
                offsetY: offsetY,
                displayedWidth: w,
                displayedHeight: h,
                snapshotPixelWidth: 0,
                snapshotPixelHeight: 0)
        }
        if requestedCols > 0 {
            let w = max(1, saturatingMultiply(requestedCols, cellW) - offsetX)
            let h: Int
            let effectiveOffsetY: Int
            if clippedTopRows > 0 && unclippedSourceWidth > 0 && unclippedSourceHeight > 0 {
                let fullHDouble = (Double(w) * Double(unclippedSourceHeight) / Double(unclippedSourceWidth)).rounded(.up)
                let fullH = (fullHDouble.isFinite && fullHDouble >= 1) ? Int(clamping: Int64(fullHDouble)) : 1
                let origOffsetY = min(max(0, unclippedOffsetY), max(0, cellH - 1))
                let clippedPx = max(0, saturatingMultiply(clippedTopRows, cellH) - origOffsetY)
                h = max(1, fullH - clippedPx)
                effectiveOffsetY = 0
            } else {
                let hDouble = (Double(w) * Double(srcH) / Double(srcW)).rounded(.up)
                h = (hDouble.isFinite && hDouble >= 1) ? Int(clamping: Int64(hDouble)) : 1
                effectiveOffsetY = offsetY
            }
            let derivedRows = ceil((Double(h) + Double(effectiveOffsetY)) / Double(cellH))
            let rows = (derivedRows.isFinite && derivedRows >= 1)
                ? Int(clamping: Int64(derivedRows))
                : max(1, fallbackRows)
            return KittyPlacementMetrics(
                cols: requestedCols,
                rows: rows,
                offsetX: offsetX,
                offsetY: offsetY,
                displayedWidth: w,
                displayedHeight: h,
                snapshotPixelWidth: 0,
                snapshotPixelHeight: h)
        }
        if requestedRows > 0 {
            let h = max(1, saturatingMultiply(requestedRows, cellH) - offsetY)
            let w: Int
            if unclippedRows > 0 && unclippedSourceWidth > 0 && unclippedSourceHeight > 0 {
                let origOffsetY = min(max(0, unclippedOffsetY), max(0, cellH - 1))
                let unclippedH = max(1, saturatingMultiply(unclippedRows, cellH) - origOffsetY)
                let wDouble = (Double(unclippedH) * Double(unclippedSourceWidth) / Double(unclippedSourceHeight)).rounded(.up)
                w = (wDouble.isFinite && wDouble >= 1) ? Int(clamping: Int64(wDouble)) : 1
            } else {
                let wDouble = (Double(h) * Double(srcW) / Double(srcH)).rounded(.up)
                w = (wDouble.isFinite && wDouble >= 1) ? Int(clamping: Int64(wDouble)) : 1
            }
            let derivedCols = ceil((Double(w) + Double(offsetX)) / Double(cellW))
            let cols = (derivedCols.isFinite && derivedCols >= 1)
                ? Int(clamping: Int64(derivedCols))
                : max(1, fallbackCols)
            return KittyPlacementMetrics(
                cols: cols,
                rows: requestedRows,
                offsetX: offsetX,
                offsetY: offsetY,
                displayedWidth: w,
                displayedHeight: h,
                snapshotPixelWidth: w,
                snapshotPixelHeight: 0)
        }
        let w = srcW
        let h = srcH
        let derivedCols = ceil((Double(w) + Double(offsetX)) / Double(cellW))
        let derivedRows = ceil((Double(h) + Double(offsetY)) / Double(cellH))
        let cols = (derivedCols.isFinite && derivedCols >= 1)
            ? Int(clamping: Int64(derivedCols))
            : max(1, fallbackCols)
        let rows = (derivedRows.isFinite && derivedRows >= 1)
            ? Int(clamping: Int64(derivedRows))
            : max(1, fallbackRows)
        return KittyPlacementMetrics(
            cols: cols,
            rows: rows,
            offsetX: offsetX,
            offsetY: offsetY,
            displayedWidth: w,
            displayedHeight: h,
            snapshotPixelWidth: w,
            snapshotPixelHeight: h)
    }

    private func kittyPlacementMetrics(
        for record: KittyPlacementRecord,
        in store: KittyGraphicsScreenState,
        cellSize: (width: Int, height: Int)?
    ) -> KittyPlacementMetrics {
        let imageSize = kittyImageDimensions(imageId: record.imageId, in: store)
        let source = resolvedSourceRect(for: record, imageSize: imageSize)
        return kittyPlacementMetrics(
            requestedCols: record.requestedCols,
            requestedRows: record.requestedRows,
            unclippedRows: record.unclippedRows,
            clippedTopRows: record.clippedTopRows,
            unclippedOffsetY: record.unclippedOffsetY,
            unclippedSourceWidth: record.unclippedSourceWidth,
            unclippedSourceHeight: record.unclippedSourceHeight,
            rawOffsetX: record.pixelOffsetX,
            rawOffsetY: record.pixelOffsetY,
            fallbackCols: max(1, record.cols),
            fallbackRows: max(1, record.rows),
            sourceWidth: source?.width ?? max(1, record.sourceWidth),
            sourceHeight: source?.height ?? max(1, record.sourceHeight),
            cellSize: cellSize)
    }

    func kittyPixelGeometryDidChange() {
        if let pixelGeometry, pixelGeometry.cellWidth > 0, pixelGeometry.cellHeight > 0 {
            kittyGraphicsState.lastKnownCellSize = (pixelGeometry.cellWidth, pixelGeometry.cellHeight)
        }
        guard hasKittyPlacements else { return }
        if !kittyGraphicsState.primary.placementsByKey.isEmpty {
            let gen = kittyGraphicsState.nextGeneration
            kittyGraphicsState.nextGeneration &+= 1
            if kittyGraphicsState.nextGeneration == 0 {
                kittyGraphicsState.nextGeneration = 1
            }
            kittyGraphicsState.primary.generation = gen
        }
        if !kittyGraphicsState.alternate.placementsByKey.isEmpty {
            let gen = kittyGraphicsState.nextGeneration
            kittyGraphicsState.nextGeneration &+= 1
            if kittyGraphicsState.nextGeneration == 0 {
                kittyGraphicsState.nextGeneration = 1
            }
            kittyGraphicsState.alternate.generation = gen
        }
        updateFullScreen()
    }

    /// Move root placements for an in-place scroll region. Virtual
    /// placements follow placeholder cells, and relative placements follow
    /// their parent, so this method does not move either kind directly.
    func scrollKittyPlacementsInMargins(
        top: Int,
        bottom: Int,
        left: Int,
        right: Int,
        delta: Int
    ) {
        let store = kittyGraphicsStore
        guard store.rootNonVirtualPlacementCount > 0 else { return }
        let cellSize = currentKittyCellSize()
        var removals = Set<KittyPlacementKey>()
        var contentChanged = false
        for (key, original) in store.placementsByKey {
            guard !original.isVirtual, original.parentImageId == nil else { continue }
            let imageSize = kittyImageDimensions(imageId: original.imageId, in: store)
            guard let source = resolvedSourceRect(for: original, imageSize: imageSize) else {
                continue
            }
            let metrics = kittyPlacementMetrics(
                requestedCols: original.requestedCols,
                requestedRows: original.requestedRows,
                unclippedRows: original.unclippedRows,
                clippedTopRows: original.clippedTopRows,
                unclippedOffsetY: original.unclippedOffsetY,
                unclippedSourceWidth: original.unclippedSourceWidth,
                unclippedSourceHeight: original.unclippedSourceHeight,
                rawOffsetX: original.pixelOffsetX,
                rawOffsetY: original.pixelOffsetY,
                fallbackCols: max(1, original.cols),
                fallbackRows: max(1, original.rows),
                sourceWidth: source.width,
                sourceHeight: source.height,
                cellSize: cellSize)
            let spanCols = max(1, metrics.cols)
            let spanRows = max(1, metrics.rows)
            let placementRight = min(original.col + spanCols - 1, cols - 1)
            let placementBottom = original.row + spanRows - 1
            guard original.row >= top, placementBottom <= bottom,
                  original.col >= left, placementRight <= right else { continue }

            var record = original
            let newRow = record.row + delta
            let topClip = max(0, top - newRow)
            let bottomClip = max(0, newRow + spanRows - 1 - bottom)
            if topClip >= spanRows || bottomClip >= spanRows {
                removals.insert(key)
                contentChanged = true
                continue
            }
            let srcX = source.x
            var srcY = source.y
            let srcW = source.width
            var srcH = source.height
            var curSpan = spanRows
            var curDisplayedH = metrics.displayedHeight
            var curOffsetY = metrics.offsetY

            if topClip > 0 {
                if record.requestedCols > 0 && record.requestedRows == 0 {
                    // c=-only placement: track cumulative top-clipped rows so a scaled-up
                    // image shrinks by exactly topClip rows per scroll (matching text).
                    if let cellSize {
                        if record.clippedTopRows == 0 {
                            record.unclippedSourceY = srcY
                            record.unclippedSourceWidth = srcW
                            record.unclippedSourceHeight = srcH
                            record.unclippedOffsetY = record.pixelOffsetY
                        }
                        record.clippedTopRows += topClip
                        let w = max(1, saturatingMultiply(record.requestedCols, cellSize.width) - metrics.offsetX)
                        let fullHDouble = (Double(w) * Double(record.unclippedSourceHeight) / Double(record.unclippedSourceWidth)).rounded(.up)
                        let fullH = (fullHDouble.isFinite && fullHDouble >= 1) ? Int(clamping: Int64(fullHDouble)) : 1
                        let origOffsetY = min(max(0, record.unclippedOffsetY), max(0, cellSize.height - 1))
                        let totalClippedPx = max(0, saturatingMultiply(record.clippedTopRows, cellSize.height) - origOffsetY)
                        if totalClippedPx >= fullH {
                            removals.insert(key)
                            contentChanged = true
                            continue
                        }
                        let cropDouble = (Double(record.unclippedSourceHeight) * Double(totalClippedPx) / Double(fullH)).rounded(.down)
                        let cropFromOrig = min(
                            max(0, record.unclippedSourceHeight - 1),
                            max(0, cropDouble.isFinite ? Int(clamping: Int64(cropDouble)) : 0))
                        srcY = record.unclippedSourceY + cropFromOrig
                        srcH = max(1, record.unclippedSourceHeight - cropFromOrig)
                        curDisplayedH = max(1, fullH - totalClippedPx)
                    } else {
                        let crop = srcH * topClip / max(1, curSpan)
                        if crop >= srcH {
                            removals.insert(key)
                            contentChanged = true
                            continue
                        }
                        srcY += crop
                        srcH = max(1, srcH - crop)
                    }
                    record.sourceX = srcX
                    record.sourceY = srcY
                    record.sourceWidth = srcW
                    record.sourceHeight = srcH
                    record.pixelOffsetY = 0
                    curOffsetY = 0
                    curSpan = max(1, curSpan - topClip)
                    record.rows = curSpan
                    record.row = top
                    contentChanged = true
                } else if record.requestedCols == 0 && record.requestedRows == 0 {
                    // Native-size placement: 1:1 display pixels to source pixels.
                    let crop: Int
                    if let cellSize, curDisplayedH > 0 {
                        let clipped = max(0, saturatingMultiply(topClip, cellSize.height) - curOffsetY)
                        let cropDouble = (Double(clipped) * Double(srcH) / Double(curDisplayedH)).rounded(.up)
                        crop = max(1, cropDouble.isFinite ? Int(clamping: Int64(cropDouble)) : srcH)
                        curDisplayedH = max(0, curDisplayedH - clipped)
                    } else {
                        crop = srcH * topClip / max(1, curSpan)
                    }
                    if crop >= srcH {
                        removals.insert(key)
                        contentChanged = true
                        continue
                    }
                    srcY += crop
                    srcH -= crop
                    record.sourceX = srcX
                    record.sourceY = srcY
                    record.sourceWidth = srcW
                    record.sourceHeight = srcH
                    record.pixelOffsetY = 0
                    curOffsetY = 0
                    curSpan = max(1, curSpan - topClip)
                    record.rows = curSpan
                    record.row = top
                    contentChanged = true
                } else {
                    // Explicit r= (or c= and r=): keep scale-invariant unclipped aspect ratio
                    // for r=-only placements so font zoom never distorts clipped width.
                    if record.requestedCols == 0 && record.unclippedRows == 0 {
                        record.unclippedRows = record.requestedRows
                        record.unclippedOffsetY = record.pixelOffsetY
                        record.unclippedSourceY = srcY
                        record.unclippedSourceWidth = srcW
                        record.unclippedSourceHeight = srcH
                    }
                    let rawCrop: Int
                    if let cellSize, curDisplayedH > 0 {
                        let clipped = max(0, saturatingMultiply(topClip, cellSize.height) - curOffsetY)
                        let cropDouble = (Double(srcH) * Double(clipped) / Double(curDisplayedH)).rounded(.down)
                        rawCrop = cropDouble.isFinite ? Int(clamping: Int64(cropDouble)) : srcH
                        curDisplayedH = max(0, curDisplayedH - clipped)
                    } else {
                        rawCrop = srcH * topClip / max(1, curSpan)
                    }
                    let crop = min(max(0, rawCrop), max(0, srcH - 1))
                    srcY += crop
                    srcH = max(1, srcH - crop)
                    record.sourceX = srcX
                    record.sourceY = srcY
                    record.sourceWidth = srcW
                    record.sourceHeight = srcH
                    record.pixelOffsetY = 0
                    curOffsetY = 0
                    record.requestedRows = max(1, record.requestedRows - topClip)
                    curSpan = max(1, curSpan - topClip)
                    record.rows = curSpan
                    record.row = top
                    contentChanged = true
                }
            } else {
                record.row = newRow
                contentChanged = contentChanged || newRow != original.row
            }
            if bottomClip > 0 {
                if bottomClip >= curSpan {
                    removals.insert(key)
                    contentChanged = true
                    continue
                }
                if record.requestedCols == 0 && record.requestedRows > 0 && record.unclippedRows == 0 {
                    record.unclippedRows = record.requestedRows
                    record.unclippedOffsetY = record.pixelOffsetY
                    record.unclippedSourceY = srcY
                    record.unclippedSourceWidth = srcW
                    record.unclippedSourceHeight = srcH
                }
                let remainingRows = curSpan - bottomClip
                let newSourceHeight: Int
                if let cellSize, curDisplayedH > 0 {
                    let newDisplayedHeight = max(0, saturatingMultiply(remainingRows, cellSize.height) - curOffsetY)
                    if newDisplayedHeight <= 0 {
                        removals.insert(key)
                        contentChanged = true
                        continue
                    }
                    let hDouble = (Double(srcH) * Double(newDisplayedHeight) / Double(curDisplayedH)).rounded(.down)
                    newSourceHeight = max(1, hDouble.isFinite ? Int(clamping: Int64(hDouble)) : 1)
                } else {
                    newSourceHeight = max(1, srcH * remainingRows / max(1, curSpan))
                }
                srcH = min(newSourceHeight, srcH)
                record.sourceX = srcX
                record.sourceY = srcY
                record.sourceWidth = srcW
                record.sourceHeight = srcH
                if record.requestedRows > 0 {
                    record.requestedRows = max(1, record.requestedRows - bottomClip)
                } else if record.requestedCols > 0 {
                    // Bottom-clipped c=-only placement now fills its remaining cell rows.
                    record.requestedRows = max(1, remainingRows)
                    record.clippedTopRows = 0
                }
                record.rows = max(1, remainingRows)
                contentChanged = true
            }
            store.placementsByKey[key] = record
        }
        if !removals.isEmpty {
            _ = removePlacementRecords { record in
                removals.contains(record.key)
            }
            _ = removeOrphanedKittyPlacements()
        } else if contentChanged {
            _ = nextKittyGeneration()
        }
    }

    /// Runs `change`, which can add, remove or reflow rows of `buffer`, and then moves each
    /// placement of that screen to the new row and column of its text.
    ///
    /// A placement goes away with its text when the rows that it covers leave the buffer. The
    /// images stay, as they do when the scrollback buffer recycles a row.
    ///
    /// - Parameter change: Gives its argument to `Buffer.resize`, if it resizes the buffer.
    func keepKittyPlacementsOnText(in buffer: Buffer, _ change: (BufferCellTracker?) -> Void) {
        let isAlternate = buffer === altBuffer
        let store = isAlternate ? kittyGraphicsState.alternate : kittyGraphicsState.primary
        guard !store.placementsByKey.isEmpty, buffer.lines.count > 0 else {
            change(nil)
            return
        }

        // Relative placements follow their parents, and virtual placements (along
        // with their relative descendants) follow their Unicode placeholder cells.
        // Only buffers with scrollback prune children when their last placeholder
        // leaves the buffer; buffers without scrollback keep them hidden.
        let cellSize = currentKittyCellSize()
        let canPruneVirtualChildren = buffer.hasScrollback && (buffer.scrollback ?? 0) > 0
        let virtualParents = canPruneVirtualChildren
            ? kittyVirtualParentsWithChildren(in: store, isAlternate: isAlternate)
            : nil
        let originsBefore: [KittyPlacementKey: KittyPlaceholderOrigin]
        if let virtualParents {
            originsBefore = kittyPlaceholderOrigins(
                in: buffer,
                rows: 0..<buffer.lines.count,
                store: store,
                isAlternate: isAlternate,
                targetParents: virtualParents,
                stopWhenAllFound: true,
                fullLineWidth: true,
                includeCutCursorLine: true,
                cellSize: cellSize)
        } else {
            originsBefore = [:]
        }
        let presentBefore = Set(originsBefore.keys)

        let protectRows = buffer.preservesOccupiedRowsOnResize
        var keys: [KittyPlacementKey] = []
        var rootObjectIndices: [KittyPlacementKey: Int] = [:]
        var tracker: BufferCellTracker?
        let ensureTracker: () -> BufferCellTracker = {
            if let existing = tracker { return existing }
            let created = BufferCellTracker()
            tracker = created
            return created
        }

        for (key, record) in store.placementsByKey where !record.isVirtual && record.parentImageId == nil {
            let rowSpan = kittyPlacementMetrics(for: record, in: store, cellSize: cellSize).rows
            let activeTracker = ensureTracker()
            let objectIndex = activeTracker.addObject(row: record.row, col: record.col, rowCount: rowSpan, in: buffer)
            keys.append(key)
            if protectRows {
                rootObjectIndices[key] = objectIndex
                activeTracker.protectSpan(forObject: objectIndex, offsetV: 0, rowCount: rowSpan)
            }
        }

        if protectRows && store.relativePlacementCount > 0 {
            var virtualAnchorCells: [KittyPlacementKey: Int] = [:]
            for (_, record) in store.placementsByKey where !record.isVirtual && record.parentImageId != nil {
                guard let rootAnchor = kittyPlacementRootAnchor(
                    for: record,
                    in: store,
                    isAlternate: isAlternate,
                    placeholderOrigins: originsBefore) else {
                    continue
                }
                let rowSpan = kittyPlacementMetrics(for: record, in: store, cellSize: cellSize).rows
                switch rootAnchor {
                case .normalRoot(let rootKey, let offsetV):
                    if let objectIndex = rootObjectIndices[rootKey] {
                        ensureTracker().protectSpan(forObject: objectIndex, offsetV: offsetV, rowCount: rowSpan)
                    }
                case .virtualRoot(let rootKey, let origin, let offsetV):
                    let activeTracker = ensureTracker()
                    let cellIndex = virtualAnchorCells[rootKey] ?? {
                        let created = activeTracker.addAnchorCell(row: origin.row, col: origin.col, in: buffer)
                        virtualAnchorCells[rootKey] = created
                        return created
                    }()
                    activeTracker.protectSpan(forCell: cellIndex, offsetV: offsetV, rowCount: rowSpan)
                }
            }
        }

        change(tracker)

        var lost = Set<KittyPlacementKey>()
        var moved = false
        if let tracker {
            for (key, cell) in zip(keys, tracker.positions(in: buffer)) {
                guard let record = store.placementsByKey[key] else { continue }
                guard let cell else {
                    lost.insert(key)
                    continue
                }
                if record.row != cell.row || record.col != cell.col {
                    store.placementsByKey[key]?.row = cell.row
                    store.placementsByKey[key]?.col = cell.col
                    moved = true
                }
            }
        }
        if moved {
            nextKittyGeneration(for: store)
        }

        let lostVirtualParents: Set<KittyPlacementKey>
        if !presentBefore.isEmpty {
            let presentAfter = Set(kittyPlaceholderOrigins(
                in: buffer,
                rows: 0..<buffer.lines.count,
                store: store,
                isAlternate: isAlternate,
                targetParents: presentBefore,
                stopWhenAllFound: true,
                fullLineWidth: true,
                includeCutCursorLine: true,
                cellSize: cellSize).keys)
            lostVirtualParents = presentBefore.subtracting(presentAfter)
        } else {
            lostVirtualParents = []
        }

        guard !lost.isEmpty || !lostVirtualParents.isEmpty else { return }

        // The other screen can be the active one, see `resizeNormalBufferToCurrentGridIfNeeded`.
        kittyGraphicsState.activeIsAlternate = isAlternate
        defer { kittyGraphicsState.activeIsAlternate = isCurrentBufferAlternate }
        if !lost.isEmpty {
            removeKittyPlacementsOutsideBuffer(lost)
        }
        if !lostVirtualParents.isEmpty {
            removeChildrenOfVirtualParents(lostVirtualParents)
        }
    }

    private enum KittyPlacementRootAnchor {
        case normalRoot(KittyPlacementKey, offsetV: Int)
        case virtualRoot(KittyPlacementKey, KittyPlaceholderOrigin, offsetV: Int)
    }

    /// Walks a relative placement's parent chain in `store` and returns its root
    /// anchor and cumulative vertical offset, or `nil` if the chain is broken,
    /// cyclic, overflows, or rooted at a virtual placement with no visible
    /// placeholder origin.
    private func kittyPlacementRootAnchor(
        for record: KittyPlacementRecord,
        in store: KittyGraphicsScreenState,
        isAlternate: Bool,
        placeholderOrigins: [KittyPlacementKey: KittyPlaceholderOrigin]
    ) -> KittyPlacementRootAnchor? {
        guard record.isAlternateBuffer == isAlternate,
              let firstParentImageId = record.parentImageId,
              let firstParentPlacementId = record.parentPlacementId else {
            return nil
        }
        var totalOffsetV = record.parentOffsetV
        var currentKey = KittyPlacementKey(
            imageId: firstParentImageId,
            placementId: firstParentPlacementId,
            isAnonymous: record.parentPlacementIsAnonymous)
        var visited: Set<KittyPlacementKey> = [record.key]
        var depth = 0
        while depth < 16, let current = store.placementsByKey[currentKey],
              current.isAlternateBuffer == isAlternate {
            if !visited.insert(currentKey).inserted {
                return nil
            }
            if current.isVirtual {
                guard let origin = placeholderOrigins[currentKey] else { return nil }
                return .virtualRoot(currentKey, origin, offsetV: totalOffsetV)
            }
            guard let nextImageId = current.parentImageId,
                  let nextPlacementId = current.parentPlacementId else {
                return .normalRoot(currentKey, offsetV: totalOffsetV)
            }
            let sum = totalOffsetV.addingReportingOverflow(current.parentOffsetV)
            if sum.overflow { return nil }
            totalOffsetV = sum.partialValue
            currentKey = KittyPlacementKey(
                imageId: nextImageId,
                placementId: nextPlacementId,
                isAnonymous: current.parentPlacementIsAnonymous)
            depth += 1
        }
        return nil
    }

    /// Removes the placements `keys`, whose rows left the buffer, and their relative placements.
    private func removeKittyPlacementsOutsideBuffer(_ keys: Set<KittyPlacementKey>) {
        _ = removePlacementRecords { record in
            !record.isVirtual && keys.contains(record.key)
        }
        _ = removeOrphanedKittyPlacements()
    }

    /// Removes relative placements rooted at any virtual placement in `parents`
    /// while keeping the virtual placements themselves.
    private func removeChildrenOfVirtualParents(_ parents: Set<KittyPlacementKey>) {
        let store = kittyGraphicsState.active
        _ = removePlacementRecords { record in
            guard !record.isVirtual,
                  let root = virtualRootAncestor(of: record, in: store) else { return false }
            return parents.contains(root)
        }
        _ = removeOrphanedKittyPlacements()
    }

    /// Inspects the single scrollback row about to be recycled when the full
    /// scrollback trims a line, recording any virtual parent with children that
    /// appeared on that row so `trimKittyPlacementRows()` only scans the rest of
    /// the buffer when a placeholder cell actually leaves scrollback.
    func noteKittyRowLeavingBuffer(_ line: BufferLine) {
        let store = kittyGraphicsStore
        guard !store.virtualPlacementsByImage.isEmpty,
              store.relativePlacementCount > 0 else { return }
        // Check whether this row carries any placeholder base scalar (U+10EEEE)
        // before touching `placementsByKey` or allocating sets.
        var hasPlaceholder = false
        for col in line.usedColumnRange {
            if line.packedView(at: col).code == Int32(KittyPlaceholder.baseScalar) {
                hasPlaceholder = true
                break
            }
        }
        guard hasPlaceholder else { return }

        let isAlternate = isCurrentBufferAlternate
        guard let virtualParents = kittyVirtualParentsWithChildren(
            in: store, isAlternate: isAlternate) else { return }
        let targetImageIds = Set(virtualParents.map(\.imageId))
        var metricsCache: [KittyPlacementKey: (cols: Int, rows: Int)] = [:]
        var cellSize: (width: Int, height: Int)?
        var resolvedCellSize = false
        forEachKittyPlaceholder(in: line, row: 0, colLimit: nil) { placeholder in
            guard targetImageIds.contains(placeholder.imageId) else { return true }
            if !resolvedCellSize {
                cellSize = currentKittyCellSize()
                resolvedCellSize = true
            }
            if let key = matchingVirtualPlacementKey(
                for: placeholder,
                in: store,
                isAlternate: isAlternate,
                cellSize: cellSize,
                metricsCache: &metricsCache),
               virtualParents.contains(key) {
                store.pendingEvictedVirtualParents.insert(key)
            }
            return true
        }
    }

    /// Translate absolute row anchors when the bounded scrollback buffer
    /// recycles its oldest row, and prune relative children of any virtual
    /// parent whose last placeholder cell was on that recycled row.
    func trimKittyPlacementRows() {
        let store = kittyGraphicsStore
        guard store.rootNonVirtualPlacementCount > 0 || !store.pendingEvictedVirtualParents.isEmpty else {
            return
        }
        let cellSize = currentKittyCellSize()
        if store.rootNonVirtualPlacementCount > 0 {
            var removals = Set<KittyPlacementKey>()
            var moved = false
            for (key, original) in store.placementsByKey {
                guard !original.isVirtual, original.parentImageId == nil else { continue }
                let rowSpan = kittyPlacementMetrics(for: original, in: store, cellSize: cellSize).rows
                var record = original
                record.row -= 1
                if record.row + max(1, rowSpan) <= 0 {
                    removals.insert(key)
                } else {
                    store.placementsByKey[key] = record
                    moved = true
                }
            }
            if !removals.isEmpty {
                removeKittyPlacementsOutsideBuffer(removals)
            } else if moved {
                _ = nextKittyGeneration()
            }
        }

        if !store.pendingEvictedVirtualParents.isEmpty {
            let evicted = store.pendingEvictedVirtualParents
            store.pendingEvictedVirtualParents.removeAll()
            let surviving = Set(kittyPlaceholderOrigins(
                in: buffer,
                rows: 0..<buffer.lines.count,
                store: store,
                isAlternate: isCurrentBufferAlternate,
                targetParents: evicted,
                stopWhenAllFound: true,
                fullLineWidth: true,
                includeCutCursorLine: true,
                cellSize: cellSize).keys)
            let lostVirtualParents = evicted.subtracting(surviving)
            if !lostVirtualParents.isEmpty {
                removeChildrenOfVirtualParents(lostVirtualParents)
            }
        }
    }

    /// Caps the number of relative placements rooted at virtual parents that
    /// have no placeholder cell in the active buffer, evicting the oldest ones
    /// first so hidden children cannot accumulate without bound.
    private func pruneHiddenVirtualChildrenIfNeeded(
        in store: KittyGraphicsScreenState,
        keeping newlyInsertedKey: KittyPlacementKey
    ) {
        let limit = Self.kittyMaxHiddenVirtualChildren
        let relativeCount = store.relativePlacementCount
        let threshold = max(limit + 1, store.nextHiddenVirtualChildPruneAt)
        guard !store.virtualPlacementsByImage.isEmpty,
              relativeCount >= threshold else {
            return
        }
        let isAlternate = isCurrentBufferAlternate
        var virtualChildren: [(key: KittyPlacementKey, root: KittyPlacementKey, order: UInt64)] = []
        var virtualParents = Set<KittyPlacementKey>()
        for (key, record) in store.placementsByKey {
            guard !record.isVirtual,
                  record.isAlternateBuffer == isAlternate,
                  let root = virtualRootAncestor(of: record, in: store) else { continue }
            virtualChildren.append((key: key, root: root, order: record.insertionOrder))
            virtualParents.insert(root)
        }
        guard virtualChildren.count > limit else {
            store.nextHiddenVirtualChildPruneAt = max(
                limit + 1,
                relativeCount + Self.kittyHiddenVirtualChildPruneBatch)
            return
        }
        let cellSize = currentKittyCellSize()
        let presentParents = Set(kittyPlaceholderOrigins(
            in: buffer,
            rows: 0..<buffer.lines.count,
            store: store,
            isAlternate: isAlternate,
            targetParents: virtualParents,
            stopWhenAllFound: true,
            fullLineWidth: true,
            includeCutCursorLine: true,
            cellSize: cellSize).keys)
        var hiddenChildren = virtualChildren.filter { !presentParents.contains($0.root) }
        guard hiddenChildren.count > limit else {
            let remainingHeadroom = max(1, limit - hiddenChildren.count + 1)
            store.nextHiddenVirtualChildPruneAt = max(
                limit + 1,
                relativeCount + min(Self.kittyHiddenVirtualChildPruneBatch, remainingHeadroom))
            return
        }
        var parentOf: [KittyPlacementKey: KittyPlacementKey] = [:]
        var childCount: [KittyPlacementKey: Int] = [:]
        for (key, record) in store.placementsByKey {
            guard !record.isVirtual,
                  record.isAlternateBuffer == isAlternate,
                  let parentImageId = record.parentImageId,
                  let parentPlacementId = record.parentPlacementId else { continue }
            let parentKey = KittyPlacementKey(
                imageId: parentImageId,
                placementId: parentPlacementId,
                isAnonymous: record.parentPlacementIsAnonymous)
            parentOf[key] = parentKey
            childCount[parentKey, default: 0] += 1
        }

        // Protect the newly inserted placement and every ancestor on its chain.
        var protectedKeys: Set<KittyPlacementKey> = [newlyInsertedKey]
        var walkKey = newlyInsertedKey
        var walkDepth = 0
        while walkDepth < 16, let parentKey = parentOf[walkKey] {
            if !protectedKeys.insert(parentKey).inserted { break }
            walkKey = parentKey
            walkDepth += 1
        }

        hiddenChildren.sort { $0.order < $1.order }
        let target = max(0, limit - Self.kittyHiddenVirtualChildPruneBatch)
        let excess = hiddenChildren.count - target
        var orderIndexByKey: [KittyPlacementKey: Int] = [:]
        orderIndexByKey.reserveCapacity(hiddenChildren.count)
        for (index, entry) in hiddenChildren.enumerated() {
            orderIndexByKey[entry.key] = index
        }
        // Evict only leaves (placements with no remaining descendants), oldest
        // first, so evicting one child never cascades through its subtree.
        var toRemove = Set<KittyPlacementKey>()
        toRemove.reserveCapacity(excess)
        var scanIndex = 0
        while toRemove.count < excess && scanIndex < hiddenChildren.count {
            let key = hiddenChildren[scanIndex].key
            if toRemove.contains(key) || protectedKeys.contains(key) || (childCount[key] ?? 0) > 0 {
                scanIndex += 1
                continue
            }
            toRemove.insert(key)
            if let parentKey = parentOf[key] {
                let remaining = max(0, (childCount[parentKey] ?? 0) - 1)
                childCount[parentKey] = remaining
                if remaining == 0, let parentIndex = orderIndexByKey[parentKey], parentIndex < scanIndex {
                    scanIndex = parentIndex
                    continue
                }
            }
            scanIndex += 1
        }
        if !toRemove.isEmpty {
            _ = removePlacementRecords { toRemove.contains($0.key) }
            _ = removeOrphanedKittyPlacements()
        }
        store.nextHiddenVirtualChildPruneAt = max(
            limit + 1,
            store.relativePlacementCount + Self.kittyHiddenVirtualChildPruneBatch)
    }

    func registerKittyPlacement(imageId: UInt32,
                                placementId: UInt32,
                                parentImageId: UInt32?,
                                parentPlacementId: UInt32?,
                                parentPlacementIsAnonymous: Bool = false,
                                parentOffsetH: Int,
                                parentOffsetV: Int,
                                pixelOffsetX: Int,
                                pixelOffsetY: Int,
                                col: Int,
                                row: Int,
                                cols: Int,
                                rows: Int,
                                zIndex: Int,
                                isVirtual: Bool,
                                clientPlacementId: UInt32? = nil,
                                sourceX: Int = 0,
                                sourceY: Int = 0,
                                sourceWidth: Int = 0,
                                sourceHeight: Int = 0,
                                requestedCols: Int = 0,
                                requestedRows: Int = 0) {
        let resolvedClientPlacementId = clientPlacementId ?? placementId
        let key = KittyPlacementKey(
            imageId: imageId,
            placementId: placementId,
            isAnonymous: resolvedClientPlacementId == 0)
        let store = kittyGraphicsStore
        let token = store.nextToken
        store.nextToken &+= 1
        let insertionOrder = store.nextInsertionOrder
        store.nextInsertionOrder &+= 1
        let record = KittyPlacementRecord(token: token,
                                          imageId: imageId,
                                          clientPlacementId: resolvedClientPlacementId,
                                          placementId: placementId,
                                          parentImageId: parentImageId,
                                          parentPlacementId: parentPlacementId,
                                          parentPlacementIsAnonymous: parentPlacementIsAnonymous,
                                          parentOffsetH: parentOffsetH,
                                          parentOffsetV: parentOffsetV,
                                          pixelOffsetX: pixelOffsetX,
                                          pixelOffsetY: pixelOffsetY,
                                          col: col,
                                          row: row,
                                          cols: cols,
                                          rows: rows,
                                          zIndex: zIndex,
                                          isVirtual: isVirtual,
                                          isAlternateBuffer: isCurrentBufferAlternate,
                                          sourceX: sourceX,
                                          sourceY: sourceY,
                                          sourceWidth: sourceWidth,
                                          sourceHeight: sourceHeight,
                                          insertionOrder: insertionOrder,
                                          requestedCols: requestedCols,
                                          requestedRows: requestedRows)
        // Through the screen state, not through the forwarding property on
        // KittyGraphicsState: the forwarder is a computed get/set pair, so a
        // subscript assignment through it copies the whole dictionary.
        kittyGraphicsState.active.insertPlacement(record, for: key)
        if !isVirtual && parentImageId != nil {
            pruneHiddenVirtualChildrenIfNeeded(in: store, keeping: key)
        }
        hasKittyPlacements = true
        _ = nextKittyGeneration()
    }

    private func removeKittyPlacement(imageId: UInt32, placementId: UInt32) {
        if placementId > 0 {
            let store = kittyGraphicsState.active
            let key = KittyPlacementKey(imageId: imageId, placementId: placementId, isAnonymous: false)
            guard let removed = store.removePlacement(for: key) else { return }
            if store.nextHiddenVirtualChildPruneAt > 0 {
                store.nextHiddenVirtualChildPruneAt = min(
                    store.nextHiddenVirtualChildPruneAt,
                    store.relativePlacementCount + Self.kittyHiddenVirtualChildPruneBatch)
            }
            updateHasKittyPlacements()
            if removed.isAlternateBuffer == isCurrentBufferAlternate {
                updateFullScreen()
            }
            nextKittyGeneration(for: store)
            return
        }
        _ = removePlacementRecords { record in
            record.imageId == imageId && record.clientPlacementId == placementId
        }
    }

    private func sendKittyOk(
        control: KittyGraphicsControl,
        imageId: UInt32?,
        imageNumber: UInt32?,
        placementId: UInt32?,
        frame: UInt32? = nil
    ) {
        if control.suppressResponses != 0 || (imageId == nil && imageNumber == nil) {
            return
        }
        var parts: [String] = []
        if let id = imageId {
            parts.append("i=\(id)")
        }
        if let number = imageNumber {
            parts.append("I=\(number)")
        }
        if let placement = placementId {
            parts.append("p=\(placement)")
        }
        if let frame, frame > 0 {
            parts.append("r=\(frame)")
        }
        var controlData = "G"
        if !parts.isEmpty {
            controlData += parts.joined(separator: ",")
        }
        sendResponse(cc.APC, "\(controlData);OK", cc.ST)
    }

    private func sendKittyError(control: KittyGraphicsControl, message: String) {
#if DEBUG
        let diagnostic = "SwiftTerm Kitty: \(message) " +
            "(a=\(control.action), t=\(control.transmission), " +
            "i=\(control.imageId.map(String.init) ?? "none"), " +
            "s=\(control.width), v=\(control.height), q=\(control.suppressResponses))\n"
        if let data = diagnostic.data(using: .utf8) {
            FileHandle.standardError.write(data)
        }
#endif
        if control.suppressResponses >= 2 || (control.imageId == nil && control.imageNumber == nil) {
            return
        }
        var parts: [String] = []
        if let id = control.imageId {
            parts.append("i=\(id)")
        }
        if let number = control.imageNumber {
            parts.append("I=\(number)")
        }
        if let placement = control.placementId {
            parts.append("p=\(placement)")
        }
        let controlData = "G" + parts.joined(separator: ",")
        // A later failure (frame size, storage, placement) must not reveal
        // whether a local source existed or how much data we could read.
        let isLocal = control.transmission == "f" || control.transmission == "t" || control.transmission == "s"
        let reply = isLocal ? "EINVAL: bad payload" : message
        sendResponse(cc.APC, "\(controlData);\(reply)", cc.ST)
    }

    func clearAllKittyImages() {
        kittyGraphicsState.pending = nil
        resetKittyGraphicsStore(kittyGraphicsState.primary)
        resetKittyGraphicsStore(kittyGraphicsState.alternate)
        hasKittyPlacements = false
        updateRange(startLine: buffer.scrollTop, endLine: buffer.scrollBottom)
    }

    /// Removes the placements on the screen rows, then each image of this screen that has no
    /// placement, as Ghostty does for a full-screen erase. Placements in scrollback, virtual
    /// placements, and the other screen stay.
    ///
    /// A relative placement goes when it is on the screen, as in kitty. Its parent can stay,
    /// because the parent is virtual or in scrollback.
    func clearKittyImagesOnScreen() {
        let store = kittyGraphicsStore
        guard !store.placementsByKey.isEmpty else {
            cleanupUnusedKittyImages()
            return
        }
        let cellSize = currentKittyCellSize()
        let screenTop = buffer.yBase
        // `eraseEntireDisplay()` has already cleared the screen rows, so only
        // scrollback (`0..<screenTop`) can still hold placeholder cells. A child
        // whose virtual parent still has placeholders in scrollback stays unless
        // the child itself reaches onto the erased screen.
        let origins = kittyPlaceholderOrigins(
            in: buffer,
            rows: 0..<screenTop,
            store: store,
            isAlternate: isCurrentBufferAlternate,
            fullLineWidth: true,
            cellSize: cellSize)
        var resolved: [KittyPlacementKey: (row: Int, col: Int)] = [:]
        // Only the rows decide: after DECCOLM, a placement can start past the right edge.
        // There is no test for the last row: a relative placement can be below it, and it must
        // not show when the screen becomes taller.
        _ = removePlacementRecords { record in
            guard !record.isVirtual else { return false }
            guard let position = resolvedKittyPlacementPosition(
                for: record.key,
                record: record,
                in: store,
                isAlternate: isCurrentBufferAlternate,
                placeholderOrigins: origins,
                resolved: &resolved) else { return true }
            let rowSpan = kittyPlacementMetrics(for: record, in: store, cellSize: cellSize).rows
            return saturatingSpanEnd(origin: position.row, length: rowSpan) >= screenTop
        }
        _ = removeOrphanedKittyPlacements()
        cleanupUnusedKittyImages()
    }

    /// Removes the placements that are fully in the first `count` rows of the active buffer,
    /// and moves the others up by `count` rows. ED 3 calls this before trimming those rows.
    ///
    /// The images stay, as they do when the scrollback buffer recycles a row.
    /// A child of a virtual placement is removed only if its virtual root had a
    /// placeholder cell in the trimmed scrollback rows (`0..<count`) and no
    /// placeholder cell remains on the screen (`count..<buffer.lines.count`).
    func eraseKittyPlacementsInScrollback(rowCount count: Int) {
        let store = kittyGraphicsStore
        guard count > 0, !store.placementsByKey.isEmpty else { return }
        let cellSize = currentKittyCellSize()
        let lostVirtualParents: Set<KittyPlacementKey>
        if buffer.hasScrollback && (buffer.scrollback ?? 0) > 0,
           let virtualParents = kittyVirtualParentsWithChildren(
               in: store, isAlternate: isCurrentBufferAlternate) {
            let trimmed = Set(kittyPlaceholderOrigins(
                in: buffer,
                rows: 0..<count,
                store: store,
                isAlternate: isCurrentBufferAlternate,
                targetParents: virtualParents,
                stopWhenAllFound: true,
                fullLineWidth: true,
                cellSize: cellSize).keys)
            if trimmed.isEmpty {
                lostVirtualParents = []
            } else {
                let surviving = Set(kittyPlaceholderOrigins(
                    in: buffer,
                    rows: count..<buffer.lines.count,
                    store: store,
                    isAlternate: isCurrentBufferAlternate,
                    targetParents: trimmed,
                    stopWhenAllFound: true,
                    fullLineWidth: true,
                    includeCutCursorLine: true,
                    cellSize: cellSize).keys)
                lostVirtualParents = trimmed.subtracting(surviving)
            }
        } else {
            lostVirtualParents = []
        }
        var resolved: [KittyPlacementKey: (row: Int, col: Int)] = [:]
        // The position of a relative placement comes from its parent, so find the placements
        // to remove before the anchors move.
        _ = removePlacementRecords { record in
            guard !record.isVirtual else { return false }
            if let virtualRoot = virtualRootAncestor(of: record, in: store) {
                return lostVirtualParents.contains(virtualRoot)
            }
            guard let position = resolvedKittyPlacementPosition(
                for: record.key,
                record: record,
                in: store,
                isAlternate: isCurrentBufferAlternate,
                placeholderOrigins: [:],
                resolved: &resolved) else { return false }
            let rowSpan = kittyPlacementMetrics(for: record, in: store, cellSize: cellSize).rows
            return saturatingSpanEnd(origin: position.row, length: rowSpan) < count
        }
        _ = removeOrphanedKittyPlacements()

        var moved = false
        for (key, record) in store.placementsByKey where !record.isVirtual && record.parentImageId == nil {
            store.placementsByKey[key]?.row = record.row - count
            moved = true
        }
        if moved {
            _ = nextKittyGeneration()
        }
    }

    private func resetKittyGraphicsStore(_ store: KittyGraphicsScreenState) {
        store.imagesById.removeAll()
        store.imageNumbers.removeAll()
        store.clearPlacements()
        store.lastVisibleAnimatedImageIds.removeAll()
        store.newlyPlacedAnimatedImageIds.removeAll()
        store.needsVisibilityCheckAfterSyncOutput = false
        store.pendingHiddenPollDeadline = nil
        store.lastPlaceholderOrigins.removeAll()
        store.pendingEvictedVirtualParents.removeAll()
        store.totalImageBytes = 0
        store.nextImageAccessTick = 1
        store.nextImplicitImageId = 0x8000_0000
        store.generation = kittyGraphicsState.nextGeneration
        kittyGraphicsState.nextGeneration &+= 1
        if kittyGraphicsState.nextGeneration == 0 {
            kittyGraphicsState.nextGeneration = 1
        }
    }

    func clearKittyImages(in buffer: Buffer, isAlternateBuffer: Bool) {
        kittyGraphicsState.activeIsAlternate = isAlternateBuffer
        _ = removePlacementRecords { record in
            record.isAlternateBuffer == isAlternateBuffer
        }
        cleanupUnusedKittyImages()
        kittyGraphicsState.activeIsAlternate = isCurrentBufferAlternate
    }

    private func deletePlacementsByPosition(
        cellSize: (width: Int, height: Int)?,
        includeScrollbackPlaceholders: Bool = false,
        deleteWhenUnresolved: Bool = false,
        _ predicate: (KittyPlacementRecord, (row: Int, col: Int)) -> Bool
    ) -> Set<UInt32> {
        let store = kittyGraphicsState.active
        var origins = kittyPlaceholderOrigins(top: buffer.yBase, in: buffer, cellSize: cellSize)
        if includeScrollbackPlaceholders, buffer.yBase > 0,
           let allVirtualParents = kittyVirtualParentsWithChildren(
               in: store, isAlternate: isCurrentBufferAlternate) {
            let missing = allVirtualParents.subtracting(origins.keys)
            if !missing.isEmpty {
                let scrollbackOrigins = kittyPlaceholderOrigins(
                    in: buffer,
                    rows: 0..<buffer.yBase,
                    store: store,
                    isAlternate: isCurrentBufferAlternate,
                    targetParents: missing,
                    fullLineWidth: true,
                    cellSize: cellSize)
                for (key, origin) in scrollbackOrigins {
                    origins[key] = origin
                }
            }
        }
        let isAlternate = isCurrentBufferAlternate
        var resolved: [KittyPlacementKey: (row: Int, col: Int)] = [:]
        var selectedImageIds = Set<UInt32>()
        _ = removePlacementRecords { record in
            guard !record.isVirtual else { return false }
            guard let position = resolvedKittyPlacementPosition(
                for: record.key,
                record: record,
                in: store,
                isAlternate: isAlternate,
                placeholderOrigins: origins,
                resolved: &resolved) else {
                if deleteWhenUnresolved {
                    selectedImageIds.insert(record.imageId)
                    return true
                }
                return false
            }
            guard predicate(record, position) else { return false }
            selectedImageIds.insert(record.imageId)
            return true
        }
        return selectedImageIds
    }

    private func deletePlacementsByImageId(imageId: UInt32, placementId: UInt32?) {
        _ = removePlacementRecords { record in
            guard record.imageId == imageId else { return false }
            if let placementId = placementId {
                return record.clientPlacementId == placementId
            }
            return true
        }
    }

    private func deletePlacementsByImageNumber(imageNumber: UInt32, placementId: UInt32?) {
        guard let imageId = kittyGraphicsState.imageNumbers[imageNumber] else {
            return
        }
        deletePlacementsByImageId(imageId: imageId, placementId: placementId)
    }

    private func deletePlacementsByImageIdRange(minId: UInt32, maxId: UInt32) {
        _ = removePlacementRecords { record in
            record.imageId >= minId && record.imageId <= maxId
        }
    }

    private func deletePlacementsWithZIndex(_ zIndex: Int) {
        _ = removePlacementRecords { record in
            !record.isVirtual && record.zIndex == zIndex
        }
    }

    private func removePlacementRecords(_ predicate: (KittyPlacementRecord) -> Bool) -> Set<KittyPlacementKey> {
        // `clearKittyImages(in:isAlternateBuffer:)` and
        // `keepKittyPlacementsOnText(in:_:)` point the state at
        // the other screen around this call, so read `active` rather than the
        // `kittyGraphicsStore` accessor, which would point it back.
        let store = kittyGraphicsState.active
        var removed = Set<KittyPlacementKey>()
        var needsFullRedraw = false
        for (key, record) in store.placementsByKey where predicate(record) {
            removed.insert(key)
            if record.isAlternateBuffer == isCurrentBufferAlternate {
                needsFullRedraw = true
            }
        }
        store.removePlacements(for: removed)
        if !removed.isEmpty {
            if store.nextHiddenVirtualChildPruneAt > 0 {
                store.nextHiddenVirtualChildPruneAt = min(
                    store.nextHiddenVirtualChildPruneAt,
                    store.relativePlacementCount + Self.kittyHiddenVirtualChildPruneBatch)
            }
            updateHasKittyPlacements()
        }
        if needsFullRedraw {
            updateFullScreen()
        }
        if !removed.isEmpty {
            nextKittyGeneration(for: store)
        }
        return removed
    }

    private func saturatingSpanEnd(origin: Int, length: Int) -> Int {
        let span = max(1, length) - 1
        let sum = origin.addingReportingOverflow(span)
        return sum.overflow ? Int.max : sum.partialValue
    }

    private func recordIntersectsCell(
        _ record: KittyPlacementRecord,
        at position: (row: Int, col: Int),
        col: Int,
        row: Int,
        in store: KittyGraphicsScreenState,
        cellSize: (width: Int, height: Int)?
    ) -> Bool {
        let metrics = kittyPlacementMetrics(for: record, in: store, cellSize: cellSize)
        let left = position.col
        let top = position.row
        let right = saturatingSpanEnd(origin: left, length: metrics.cols)
        let bottom = saturatingSpanEnd(origin: top, length: metrics.rows)
        return col >= left && col <= right && row >= top && row <= bottom
    }

    private func recordIntersectsRow(
        _ record: KittyPlacementRecord,
        at position: (row: Int, col: Int),
        row: Int,
        in store: KittyGraphicsScreenState,
        cellSize: (width: Int, height: Int)?
    ) -> Bool {
        let metrics = kittyPlacementMetrics(for: record, in: store, cellSize: cellSize)
        let top = position.row
        let bottom = saturatingSpanEnd(origin: top, length: metrics.rows)
        return row >= top && row <= bottom
    }

    private func recordIntersectsColumn(
        _ record: KittyPlacementRecord,
        at position: (row: Int, col: Int),
        col: Int,
        in store: KittyGraphicsScreenState,
        cellSize: (width: Int, height: Int)?
    ) -> Bool {
        let metrics = kittyPlacementMetrics(for: record, in: store, cellSize: cellSize)
        let left = position.col
        let right = saturatingSpanEnd(origin: left, length: metrics.cols)
        return col >= left && col <= right
    }

    private func kittyPlacementIntersectsRect(
        position: (row: Int, col: Int),
        metrics: KittyPlacementMetrics,
        minRow: Int,
        maxRow: Int,
        minCol: Int,
        maxCol: Int
    ) -> Bool {
        let left = position.col
        let top = position.row
        let right = saturatingSpanEnd(origin: left, length: metrics.cols)
        let bottom = saturatingSpanEnd(origin: top, length: metrics.rows)
        return right >= minCol && left <= maxCol && bottom >= minRow && top <= maxRow
    }

    private func recordIntersectsScreen(
        _ record: KittyPlacementRecord,
        at position: (row: Int, col: Int),
        in store: KittyGraphicsScreenState,
        cellSize: (width: Int, height: Int)?
    ) -> Bool {
        let metrics = kittyPlacementMetrics(for: record, in: store, cellSize: cellSize)
        return kittyPlacementIntersectsRect(
            position: position,
            metrics: metrics,
            minRow: buffer.yBase,
            maxRow: buffer.yBase + rows - 1,
            minCol: 0,
            maxCol: cols - 1)
    }

    private func imageIdsForPlacements(
        _ predicate: (KittyPlacementRecord) -> Bool
    ) -> Set<UInt32> {
        Set(kittyGraphicsState.placementsByKey.values.lazy.filter(predicate).map(\.imageId))
    }

    /// Remove relative descendants whose parent no longer exists. The return
    /// value identifies images that an uppercase selector can reclaim.
    private func removeOrphanedKittyPlacements() -> Set<UInt32> {
        var removedImageIds = Set<UInt32>()
        while true {
            let placements = kittyGraphicsState.active.placementsByKey
            // The images that carry at least one client placement, so that the
            // "any placement of this image" case below is a lookup instead of a
            // scan of every placement.
            var imagesWithClientPlacement = Set<UInt32>()
            for (key, record) in placements where record.clientPlacementId > 0 {
                imagesWithClientPlacement.insert(key.imageId)
            }
            let orphanKeys: Set<KittyPlacementKey> = Set(
                placements.compactMap { element -> KittyPlacementKey? in
                let (key, record) = element
                guard let parentImageId = record.parentImageId else { return nil }
                let parentPlacementId = record.parentPlacementId ?? 0
                if parentPlacementId > 0 {
                    let parent = KittyPlacementKey(
                        imageId: parentImageId,
                        placementId: parentPlacementId,
                        isAnonymous: record.parentPlacementIsAnonymous)
                    return placements[parent] == nil ? key : nil
                }
                return imagesWithClientPlacement.contains(parentImageId) ? nil : key
            })
            if orphanKeys.isEmpty { break }
            for key in orphanKeys {
                if let record = placements[key] {
                    removedImageIds.insert(record.imageId)
                }
            }
            _ = removePlacementRecords { orphanKeys.contains($0.key) }
        }
        return removedImageIds
    }

    private func cleanupUnusedKittyImages() {
        let used = collectUsedKittyImageIds()
        let unusedIds = kittyGraphicsState.imagesById.keys.filter { !used.contains($0) }
        for id in unusedIds {
            removeKittyImage(imageId: id)
        }
    }

    private func cleanupUnusedKittyImages(imageIds: Set<UInt32>) {
        let used = collectUsedKittyImageIds()
        for id in imageIds where !used.contains(id) {
            removeKittyImage(imageId: id)
        }
    }

    private func storeKittyImage(
        payload: KittyGraphicsPayload,
        imageId: UInt32,
        imageNumber: UInt32?,
        transient: Bool
    ) -> Bool {
        let byteSize = kittyPayloadByteSize(payload)
        guard reserveKittyStorageBytes(byteSize, excludingImageId: imageId) else {
            return false
        }
        let lastAccessTick = nextKittyImageAccessTick()
        if let existing = kittyGraphicsState.imagesById[imageId] {
            kittyGraphicsState.totalImageBytes = max(0, kittyGraphicsState.totalImageBytes - existing.byteSize)
            deletePlacementsByImageId(imageId: imageId, placementId: nil)
            removeKittyImageNumbers(for: imageId)
        }
        let contentGeneration = nextKittyGeneration()
        kittyGraphicsState.imagesById[imageId] = KittyGraphicsImage(payload: payload,
                                                                   byteSize: byteSize,
                                                                   lastAccessTick: lastAccessTick,
                                                                   imageNumber: imageNumber,
                                                                   contentGeneration: contentGeneration,
                                                                   transient: transient,
                                                                   animation: nil)
        kittyGraphicsState.totalImageBytes += byteSize
        if let number = imageNumber {
            kittyGraphicsState.imageNumbers[number] = imageId
        }
        return true
    }

    private func updateKittyImageAccess(imageId: UInt32) -> KittyGraphicsImage? {
        guard var image = kittyGraphicsState.imagesById[imageId] else {
            return nil
        }
        image.lastAccessTick = nextKittyImageAccessTick()
        kittyGraphicsState.imagesById[imageId] = image
        return image
    }

    private func kittyPayloadByteSize(_ payload: KittyGraphicsPayload) -> Int {
        switch payload {
        case .rgba(let bytes, _, _):
            return bytes.count
        }
    }

    private func nextKittyImageAccessTick() -> UInt64 {
        let tick = kittyGraphicsState.nextImageAccessTick
        kittyGraphicsState.nextImageAccessTick &+= 1
        return tick
    }

    private func reserveKittyStorageBytes(
        _ bytes: Int,
        excludingImageId: UInt32?
    ) -> Bool {
        let limit = clampedKittyImageCacheLimitBytes()
        guard bytes <= limit else { return false }
        guard kittyGraphicsState.totalImageBytes <= limit - bytes else {
            let used = collectUsedKittyImageIds()
            let oldestIds = kittyGraphicsState.imagesById
                .filter { $0.key != excludingImageId }
                .sorted { lhs, rhs in
                    if lhs.value.transient != rhs.value.transient {
                        return lhs.value.transient
                    }
                    let lhsUsed = used.contains(lhs.key)
                    let rhsUsed = used.contains(rhs.key)
                    if lhsUsed != rhsUsed {
                        return !lhsUsed
                    }
                    return lhs.value.lastAccessTick < rhs.value.lastAccessTick
                }
                .map { $0.key }
            for id in oldestIds {
                removeKittyImage(imageId: id)
                if kittyGraphicsState.totalImageBytes <= limit - bytes {
                    return true
                }
            }
            return false
        }
        return true
    }

    private func clampedKittyImageCacheLimitBytes() -> Int {
        Int(options.kittyGraphics.storageLimitBytesPerScreen)
    }

    private func removeKittyImage(imageId: UInt32) {
        deletePlacementsByImageId(imageId: imageId, placementId: nil)
        guard let removed = kittyGraphicsState.imagesById.removeValue(forKey: imageId) else {
            return
        }
        kittyGraphicsState.totalImageBytes = max(0, kittyGraphicsState.totalImageBytes - removed.byteSize)
        removeKittyImageNumbers(for: imageId)
        _ = nextKittyGeneration()
    }

    private func removeKittyImageNumbers(for imageId: UInt32) {
        let numbers = kittyGraphicsState.imageNumbers.filter { $0.value == imageId }.map { $0.key }
        for number in numbers {
            kittyGraphicsState.imageNumbers.removeValue(forKey: number)
        }
    }

    private func collectUsedKittyImageIds() -> Set<UInt32> {
        Set(kittyGraphicsState.placementsByKey.values.map(\.imageId))
    }

    func composeKittyPixels(
        destination: inout [UInt8],
        destinationWidth: Int,
        destinationHeight: Int,
        source: [UInt8],
        sourceWidth: Int,
        sourceHeight: Int,
        destinationX: Int,
        destinationY: Int,
        overwrite: Bool
    ) {
        guard destinationX < destinationWidth, destinationY < destinationHeight else { return }
        let startX = max(0, destinationX)
        let startY = max(0, destinationY)
        let sourceStartX = max(0, -destinationX)
        let sourceStartY = max(0, -destinationY)
        let copyWidth = min(sourceWidth - sourceStartX, destinationWidth - startX)
        let copyHeight = min(sourceHeight - sourceStartY, destinationHeight - startY)
        guard copyWidth > 0, copyHeight > 0 else { return }
        Self.composeKittyRect(
            destination: &destination,
            destinationStrideBytes: destinationWidth * 4,
            destinationOffsetBytes: (startY * destinationWidth + startX) * 4,
            source: source,
            sourceStrideBytes: sourceWidth * 4,
            sourceOffsetBytes: (sourceStartY * sourceWidth + sourceStartX) * 4,
            width: copyWidth,
            height: copyHeight,
            overwrite: overwrite)
    }

    func composeKittyCanvasPixels(
        destination: inout [UInt8],
        source: [UInt8],
        canvasWidth: Int,
        width: Int,
        height: Int,
        sourceX: Int,
        sourceY: Int,
        destinationX: Int,
        destinationY: Int,
        overwrite: Bool
    ) {
        guard width > 0, height > 0 else { return }
        let strideBytes = canvasWidth * 4
        Self.composeKittyRect(
            destination: &destination,
            destinationStrideBytes: strideBytes,
            destinationOffsetBytes: (destinationY * canvasWidth + destinationX) * 4,
            source: source,
            sourceStrideBytes: strideBytes,
            sourceOffsetBytes: (sourceY * canvasWidth + sourceX) * 4,
            width: width,
            height: height,
            overwrite: overwrite)
    }

    func composeKittyCanvasPixelsInPlace(
        canvas: inout [UInt8],
        canvasWidth: Int,
        width: Int,
        height: Int,
        sourceX: Int,
        sourceY: Int,
        destinationX: Int,
        destinationY: Int,
        overwrite: Bool
    ) {
        guard width > 0, height > 0 else { return }
        precondition(!kittyRectanglesOverlap(
            x1: sourceX, y1: sourceY,
            x2: destinationX, y2: destinationY,
            width: width, height: height))
        let strideBytes = canvasWidth * 4
        let rowBytes = width * 4
        let destinationOffsetBytes = (destinationY * canvasWidth + destinationX) * 4
        let sourceOffsetBytes = (sourceY * canvasWidth + sourceX) * 4
        let destinationEnd = destinationOffsetBytes + (height - 1) * strideBytes + rowBytes
        let sourceEnd = sourceOffsetBytes + (height - 1) * strideBytes + rowBytes
        precondition(destinationOffsetBytes >= 0 && destinationEnd <= canvas.count)
        precondition(sourceOffsetBytes >= 0 && sourceEnd <= canvas.count)

        if overwrite {
            canvas.withUnsafeMutableBytes { raw in
                guard let base = raw.baseAddress else { return }
                for row in 0..<height {
                    let rowOffset = row * strideBytes
                    let dstRow = base + destinationOffsetBytes + rowOffset
                    let srcRow = UnsafeRawPointer(base + sourceOffsetBytes + rowOffset)
                    dstRow.copyMemory(from: srcRow, byteCount: rowBytes)
                }
            }
            return
        }

        #if canImport(Accelerate)
        Self.blendKittyRectInPlaceWithAccelerate(
            canvas: &canvas,
            strideBytes: strideBytes,
            destinationOffsetBytes: destinationOffsetBytes,
            sourceOffsetBytes: sourceOffsetBytes,
            width: width,
            height: height)
        #else
        Self.blendKittyRectInPlaceWithSpan(
            canvas: &canvas,
            strideBytes: strideBytes,
            destinationOffsetBytes: destinationOffsetBytes,
            sourceOffsetBytes: sourceOffsetBytes,
            rowBytes: rowBytes,
            height: height)
        #endif
    }

    private static func composeKittyRect(
        destination: inout [UInt8],
        destinationStrideBytes: Int,
        destinationOffsetBytes: Int,
        source: [UInt8],
        sourceStrideBytes: Int,
        sourceOffsetBytes: Int,
        width: Int,
        height: Int,
        overwrite: Bool
    ) {
        let rowBytes = width * 4
        guard rowBytes > 0, height > 0 else { return }
        let destinationEnd = destinationOffsetBytes + (height - 1) * destinationStrideBytes + rowBytes
        let sourceEnd = sourceOffsetBytes + (height - 1) * sourceStrideBytes + rowBytes
        precondition(destinationOffsetBytes >= 0 && destinationEnd <= destination.count)
        precondition(sourceOffsetBytes >= 0 && sourceEnd <= source.count)

        if overwrite {
            if rowBytes == destinationStrideBytes && rowBytes == sourceStrideBytes {
                let totalBytes = rowBytes * height
                destination.replaceSubrange(
                    destinationOffsetBytes..<(destinationOffsetBytes + totalBytes),
                    with: source[sourceOffsetBytes..<(sourceOffsetBytes + totalBytes)])
            } else {
                for row in 0..<height {
                    let dstStart = destinationOffsetBytes + row * destinationStrideBytes
                    let srcStart = sourceOffsetBytes + row * sourceStrideBytes
                    destination.replaceSubrange(
                        dstStart..<(dstStart + rowBytes),
                        with: source[srcStart..<(srcStart + rowBytes)])
                }
            }
            return
        }

        #if canImport(Accelerate)
        blendKittyRectWithAccelerate(
            destination: &destination,
            destinationStrideBytes: destinationStrideBytes,
            destinationOffsetBytes: destinationOffsetBytes,
            source: source,
            sourceStrideBytes: sourceStrideBytes,
            sourceOffsetBytes: sourceOffsetBytes,
            width: width,
            height: height)
        #else
        blendKittyRectWithSpan(
            destination: &destination,
            destinationStrideBytes: destinationStrideBytes,
            destinationOffsetBytes: destinationOffsetBytes,
            source: source,
            sourceStrideBytes: sourceStrideBytes,
            sourceOffsetBytes: sourceOffsetBytes,
            rowBytes: rowBytes,
            height: height)
        #endif
    }

    #if canImport(Accelerate)
    private static let kittyRgbaToArgbPermuteMap: [UInt8] = [3, 0, 1, 2]
    private static let kittyArgbToRgbaPermuteMap: [UInt8] = [1, 2, 3, 0]

    static func blendKittyRectWithAccelerate(
        destination: inout [UInt8],
        destinationStrideBytes: Int,
        destinationOffsetBytes: Int,
        source: [UInt8],
        sourceStrideBytes: Int,
        sourceOffsetBytes: Int,
        width: Int,
        height: Int
    ) {
        let rowBytes = width * 4
        guard rowBytes > 0, height > 0 else { return }
        let destinationEnd = destinationOffsetBytes + (height - 1) * destinationStrideBytes + rowBytes
        let sourceEnd = sourceOffsetBytes + (height - 1) * sourceStrideBytes + rowBytes
        precondition(destinationOffsetBytes >= 0 && destinationEnd <= destination.count)
        precondition(sourceOffsetBytes >= 0 && sourceEnd <= source.count)

        destination.withUnsafeMutableBytes { dstRaw in
            source.withUnsafeBytes { srcRaw in
                guard let dstBase = dstRaw.baseAddress, let srcBase = srcRaw.baseAddress else { return }
                blendKittyRectWithAcceleratePointers(
                    destination: dstBase + destinationOffsetBytes,
                    destinationStrideBytes: destinationStrideBytes,
                    source: srcBase + sourceOffsetBytes,
                    sourceStrideBytes: sourceStrideBytes,
                    width: width,
                    height: height)
            }
        }
    }

    static func blendKittyRectInPlaceWithAccelerate(
        canvas: inout [UInt8],
        strideBytes: Int,
        destinationOffsetBytes: Int,
        sourceOffsetBytes: Int,
        width: Int,
        height: Int
    ) {
        let rowBytes = width * 4
        guard rowBytes > 0, height > 0 else { return }
        let destinationEnd = destinationOffsetBytes + (height - 1) * strideBytes + rowBytes
        let sourceEnd = sourceOffsetBytes + (height - 1) * strideBytes + rowBytes
        precondition(destinationOffsetBytes >= 0 && destinationEnd <= canvas.count)
        precondition(sourceOffsetBytes >= 0 && sourceEnd <= canvas.count)

        canvas.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            blendKittyRectWithAcceleratePointers(
                destination: base + destinationOffsetBytes,
                destinationStrideBytes: strideBytes,
                source: UnsafeRawPointer(base + sourceOffsetBytes),
                sourceStrideBytes: strideBytes,
                width: width,
                height: height)
        }
    }

    private static func blendKittyRectWithAcceleratePointers(
        destination: UnsafeMutableRawPointer,
        destinationStrideBytes: Int,
        source: UnsafeRawPointer,
        sourceStrideBytes: Int,
        width: Int,
        height: Int
    ) {
        let rowBytes = width * 4
        let stripeRows = min(height, 64)
        let flags = vImage_Flags(width * height < 16_384 ? kvImageDoNotTile : kvImageNoFlags)
        var srcScratch = [UInt8](repeating: 0, count: stripeRows * rowBytes)
        srcScratch.withUnsafeMutableBytes { scratchRaw in
            guard let scratchBase = scratchRaw.baseAddress else { return }
            var y = 0
            while y < height {
                let rows = min(stripeRows, height - y)
                var srcBuf = vImage_Buffer(
                    data: UnsafeMutableRawPointer(mutating: source + y * sourceStrideBytes),
                    height: vImagePixelCount(rows),
                    width: vImagePixelCount(width),
                    rowBytes: sourceStrideBytes)
                var scratchBuf = vImage_Buffer(
                    data: scratchBase,
                    height: vImagePixelCount(rows),
                    width: vImagePixelCount(width),
                    rowBytes: rowBytes)
                var dstBuf = vImage_Buffer(
                    data: destination + y * destinationStrideBytes,
                    height: vImagePixelCount(rows),
                    width: vImagePixelCount(width),
                    rowBytes: destinationStrideBytes)
                var err = vImagePermuteChannels_ARGB8888(
                    &srcBuf, &scratchBuf, kittyRgbaToArgbPermuteMap, flags)
                precondition(err == kvImageNoError, "vImagePermuteChannels_ARGB8888(src) failed: \(err)")
                err = vImagePermuteChannels_ARGB8888(
                    &dstBuf, &dstBuf, kittyRgbaToArgbPermuteMap, flags)
                precondition(err == kvImageNoError, "vImagePermuteChannels_ARGB8888(dst) failed: \(err)")
                err = vImageAlphaBlend_ARGB8888(&scratchBuf, &dstBuf, &dstBuf, flags)
                precondition(err == kvImageNoError, "vImageAlphaBlend_ARGB8888 failed: \(err)")
                err = vImagePermuteChannels_ARGB8888(
                    &dstBuf, &dstBuf, kittyArgbToRgbaPermuteMap, flags)
                precondition(err == kvImageNoError, "vImagePermuteChannels_ARGB8888(out) failed: \(err)")
                y += rows
            }
        }
    }
    #endif

    @available(macOS 26.0, iOS 26.0, tvOS 26.0, visionOS 26.0, watchOS 26.0, *)
    static func blendKittyRectWithSpan(
        destination: inout [UInt8],
        destinationStrideBytes: Int,
        destinationOffsetBytes: Int,
        source: [UInt8],
        sourceStrideBytes: Int,
        sourceOffsetBytes: Int,
        rowBytes: Int,
        height: Int
    ) {
        guard rowBytes > 0, height > 0 else { return }
        let destinationEnd = destinationOffsetBytes + (height - 1) * destinationStrideBytes + rowBytes
        let sourceEnd = sourceOffsetBytes + (height - 1) * sourceStrideBytes + rowBytes
        precondition(destinationOffsetBytes >= 0 && destinationEnd <= destination.count)
        precondition(sourceOffsetBytes >= 0 && sourceEnd <= source.count)

        var dst = destination.mutableSpan
        let src = source.span
        for row in 0..<height {
            var dstIndex = destinationOffsetBytes + row * destinationStrideBytes
            var srcIndex = sourceOffsetBytes + row * sourceStrideBytes
            let rowEnd = srcIndex + rowBytes
            while srcIndex < rowEnd {
                let sourceAlpha = UInt32(src[srcIndex &+ 3])
                if sourceAlpha == 0 {
                    if dst[dstIndex &+ 3] == 0 {
                        dst[dstIndex] = 0
                        dst[dstIndex &+ 1] = 0
                        dst[dstIndex &+ 2] = 0
                    }
                    srcIndex &+= 4
                    dstIndex &+= 4
                    continue
                }
                let destinationAlpha = UInt32(dst[dstIndex &+ 3])
                if sourceAlpha == 255 || destinationAlpha == 0 {
                    dst[dstIndex] = src[srcIndex]
                    dst[dstIndex &+ 1] = src[srcIndex &+ 1]
                    dst[dstIndex &+ 2] = src[srcIndex &+ 2]
                    dst[dstIndex &+ 3] = src[srcIndex &+ 3]
                    srcIndex &+= 4
                    dstIndex &+= 4
                    continue
                }
                let inverseSourceAlpha = 255 &- sourceAlpha
                let sourceWeight = sourceAlpha &* 255
                let destinationWeight = destinationAlpha &* inverseSourceAlpha
                let outputAlphaNumerator = sourceWeight &+ destinationWeight
                let halfNumerator = outputAlphaNumerator >> 1
                dst[dstIndex] = UInt8(truncatingIfNeeded:
                    (UInt32(src[srcIndex]) &* sourceWeight
                        &+ UInt32(dst[dstIndex]) &* destinationWeight
                        &+ halfNumerator) / outputAlphaNumerator)
                dst[dstIndex &+ 1] = UInt8(truncatingIfNeeded:
                    (UInt32(src[srcIndex &+ 1]) &* sourceWeight
                        &+ UInt32(dst[dstIndex &+ 1]) &* destinationWeight
                        &+ halfNumerator) / outputAlphaNumerator)
                dst[dstIndex &+ 2] = UInt8(truncatingIfNeeded:
                    (UInt32(src[srcIndex &+ 2]) &* sourceWeight
                        &+ UInt32(dst[dstIndex &+ 2]) &* destinationWeight
                        &+ halfNumerator) / outputAlphaNumerator)
                dst[dstIndex &+ 3] = UInt8(truncatingIfNeeded: (outputAlphaNumerator &+ 127) / 255)
                srcIndex &+= 4
                dstIndex &+= 4
            }
        }
    }

    @available(macOS 26.0, iOS 26.0, tvOS 26.0, visionOS 26.0, watchOS 26.0, *)
    static func blendKittyRectInPlaceWithSpan(
        canvas: inout [UInt8],
        strideBytes: Int,
        destinationOffsetBytes: Int,
        sourceOffsetBytes: Int,
        rowBytes: Int,
        height: Int
    ) {
        guard rowBytes > 0, height > 0 else { return }
        let destinationEnd = destinationOffsetBytes + (height - 1) * strideBytes + rowBytes
        let sourceEnd = sourceOffsetBytes + (height - 1) * strideBytes + rowBytes
        precondition(destinationOffsetBytes >= 0 && destinationEnd <= canvas.count)
        precondition(sourceOffsetBytes >= 0 && sourceEnd <= canvas.count)

        var span = canvas.mutableSpan
        for row in 0..<height {
            let rowOffset = row * strideBytes
            var dstIndex = destinationOffsetBytes + rowOffset
            var srcIndex = sourceOffsetBytes + rowOffset
            let rowEnd = srcIndex + rowBytes
            while srcIndex < rowEnd {
                let sourceAlpha = UInt32(span[srcIndex &+ 3])
                if sourceAlpha == 0 {
                    if span[dstIndex &+ 3] == 0 {
                        span[dstIndex] = 0
                        span[dstIndex &+ 1] = 0
                        span[dstIndex &+ 2] = 0
                    }
                    srcIndex &+= 4
                    dstIndex &+= 4
                    continue
                }
                let destinationAlpha = UInt32(span[dstIndex &+ 3])
                if sourceAlpha == 255 || destinationAlpha == 0 {
                    span[dstIndex] = span[srcIndex]
                    span[dstIndex &+ 1] = span[srcIndex &+ 1]
                    span[dstIndex &+ 2] = span[srcIndex &+ 2]
                    span[dstIndex &+ 3] = span[srcIndex &+ 3]
                    srcIndex &+= 4
                    dstIndex &+= 4
                    continue
                }
                let inverseSourceAlpha = 255 &- sourceAlpha
                let sourceWeight = sourceAlpha &* 255
                let destinationWeight = destinationAlpha &* inverseSourceAlpha
                let outputAlphaNumerator = sourceWeight &+ destinationWeight
                let halfNumerator = outputAlphaNumerator >> 1
                span[dstIndex] = UInt8(truncatingIfNeeded:
                    (UInt32(span[srcIndex]) &* sourceWeight
                        &+ UInt32(span[dstIndex]) &* destinationWeight
                        &+ halfNumerator) / outputAlphaNumerator)
                span[dstIndex &+ 1] = UInt8(truncatingIfNeeded:
                    (UInt32(span[srcIndex &+ 1]) &* sourceWeight
                        &+ UInt32(span[dstIndex &+ 1]) &* destinationWeight
                        &+ halfNumerator) / outputAlphaNumerator)
                span[dstIndex &+ 2] = UInt8(truncatingIfNeeded:
                    (UInt32(span[srcIndex &+ 2]) &* sourceWeight
                        &+ UInt32(span[dstIndex &+ 2]) &* destinationWeight
                        &+ halfNumerator) / outputAlphaNumerator)
                span[dstIndex &+ 3] = UInt8(truncatingIfNeeded: (outputAlphaNumerator &+ 127) / 255)
                srcIndex &+= 4
                dstIndex &+= 4
            }
        }
    }

    private func kittyRectanglesOverlap(
        x1: Int, y1: Int, x2: Int, y2: Int, width: Int, height: Int
    ) -> Bool {
        x1 < x2 + width && x2 < x1 + width && y1 < y2 + height && y2 < y1 + height
    }

    /// Advances active-screen animations with a monotonic timestamp.
    ///
    /// SwiftTerm schedules Kitty animations automatically. Do not add a second
    /// production timer. Use this method for deterministic tests or for an
    /// integration that intentionally supplies the animation clock.
    ///
    /// Call this method while you hold ``terminalLock``. Use one clock epoch for
    /// all calls.
    ///
    /// - Parameter now: A monotonic time in nanoseconds.
    /// - Returns: The next frame or visibility-check deadline in the same clock
    ///   epoch, or `nil` when no animation needs a timer.
    @discardableResult
    public func kittyGraphicsAdvanceAnimations(
        monotonicNanoseconds now: UInt64
    ) -> UInt64? {
        advanceKittyAnimationsLocked(monotonicNanoseconds: now).nextDeadline
    }

    private enum KittyAnimationStep {
        case advance(index: Int, loop: UInt32)
        case waitingForFrames
        case finished(completedLoop: UInt32)
    }

    private static func nextKittyAnimationStep(
        for animation: KittyGraphicsAnimation
    ) -> KittyAnimationStep {
        guard animation.playbackState != .stopped,
              animation.maxLoops == 0 || animation.currentLoop < animation.maxLoops else {
            return .finished(completedLoop: animation.currentLoop)
        }
        guard animation.frames.count > 1 else {
            return animation.playbackState == .runningWait
                ? .waitingForFrames
                : .finished(completedLoop: animation.currentLoop)
        }
        guard animation.frames.contains(where: { $0.gapMilliseconds > 0 }) else {
            return .waitingForFrames
        }
        var index = animation.currentIndex
        var loop = animation.currentLoop
        let count = animation.frames.count
        for _ in 0..<count {
            let candidate = (index + 1) % count
            if candidate == 0 {
                if animation.playbackState == .runningWait {
                    return .waitingForFrames
                }
                loop &+= 1
                if animation.maxLoops > 0 && loop >= animation.maxLoops {
                    return .finished(completedLoop: loop)
                }
            }
            index = candidate
            if animation.frames[index].gapMilliseconds > 0 {
                if index == animation.currentIndex && animation.maxLoops == 0 {
                    return .waitingForFrames
                }
                return .advance(index: index, loop: loop)
            }
        }
        return .finished(completedLoop: animation.currentLoop)
    }

    private static func kittyAnimationNeedsSchedule(
        _ step: KittyAnimationStep,
        currentLoop: UInt32
    ) -> Bool {
        switch step {
        case .advance:
            return true
        case .waitingForFrames:
            return false
        case .finished(let completedLoop):
            return completedLoop > currentLoop
        }
    }

    private static func kittyAnimationNeedsVisibleAnchor(
        _ step: KittyAnimationStep,
        animation: KittyGraphicsAnimation,
        now: UInt64
    ) -> Bool {
        guard case .waitingForFrames = step,
              animation.playbackState == .runningWait else {
            return false
        }
        guard let shown = animation.frameShownAtNanoseconds else {
            return true
        }
        return now < shown
    }

    private func placedAnimatedKittyImageIds(
        candidateImageIds: Set<UInt32>,
        in store: KittyGraphicsScreenState,
        isAlternate: Bool
    ) -> Set<UInt32> {
        var placedImageIds = Set<UInt32>()
        if store.nonVirtualPlacementCount > 0 {
            for record in store.placementsByKey.values {
                guard !record.isVirtual,
                      record.isAlternateBuffer == isAlternate,
                      candidateImageIds.contains(record.imageId),
                      !placedImageIds.contains(record.imageId) else {
                    continue
                }
                let imageSize = kittyImageDimensions(imageId: record.imageId, in: store)
                guard resolvedSourceRect(for: record, imageSize: imageSize) != nil else {
                    continue
                }
                placedImageIds.insert(record.imageId)
            }
        }
        for imageId in candidateImageIds where !placedImageIds.contains(imageId) {
            guard let entries = store.virtualPlacementsByImage[imageId] else { continue }
            let imageSize = kittyImageDimensions(imageId: imageId, in: store)
            for entry in entries {
                guard let record = store.placementsByKey[entry.key],
                      record.isAlternateBuffer == isAlternate,
                      resolvedSourceRect(for: record, imageSize: imageSize) != nil else {
                    continue
                }
                placedImageIds.insert(imageId)
                break
            }
        }
        return placedImageIds
    }

    private func classifyAnimatedKittyImages(
        candidateImageIds: Set<UInt32>,
        in store: KittyGraphicsScreenState,
        isAlternate: Bool
    ) -> (visible: Set<UInt32>, hidden: Set<UInt32>) {
        let activeBuffer = displayBuffer
        let viewportTop = max(0, activeBuffer.yDisp)
        let viewportEndAdd = activeBuffer.yDisp.addingReportingOverflow(max(0, rows))
        let viewportBottomExclusive = min(
            viewportEndAdd.overflow ? Int.max : viewportEndAdd.partialValue,
            activeBuffer.lines.count)
        let hasViewport = rows > 0 && cols > 0 && viewportTop < viewportBottomExclusive
        let cellSize = hasViewport ? cachedKittyCellSize() : nil

        var placedImageIds = Set<UInt32>()
        var visibleImageIds = Set<UInt32>()
        var virtualImageIds = Set<UInt32>()
        var placeholderOrigins: [KittyPlacementKey: KittyPlaceholderOrigin]?
        var resolved: [KittyPlacementKey: (row: Int, col: Int)] = [:]

        if store.nonVirtualPlacementCount > 0 {
            for (key, record) in store.placementsByKey {
                guard !record.isVirtual,
                      record.isAlternateBuffer == isAlternate,
                      candidateImageIds.contains(record.imageId) else {
                    continue
                }
                let imageSize = kittyImageDimensions(imageId: record.imageId, in: store)
                guard resolvedSourceRect(for: record, imageSize: imageSize) != nil else {
                    continue
                }
                placedImageIds.insert(record.imageId)
                guard hasViewport, !visibleImageIds.contains(record.imageId) else { continue }
                if record.parentImageId != nil && placeholderOrigins == nil {
                    placeholderOrigins = kittyPlaceholderOrigins(
                        in: activeBuffer,
                        rows: viewportTop..<viewportBottomExclusive,
                        store: store,
                        isAlternate: isAlternate,
                        cellSize: cellSize)
                }
                guard let position = resolvedKittyPlacementPosition(
                    for: key,
                    record: record,
                    in: store,
                    isAlternate: isAlternate,
                    placeholderOrigins: placeholderOrigins ?? [:],
                    resolved: &resolved) else {
                    continue
                }
                let metrics = kittyPlacementMetrics(for: record, in: store, cellSize: cellSize)
                if kittyPlacementIntersectsRect(
                    position: position,
                    metrics: metrics,
                    minRow: viewportTop,
                    maxRow: viewportBottomExclusive - 1,
                    minCol: 0,
                    maxCol: cols - 1) {
                    visibleImageIds.insert(record.imageId)
                }
            }
        }

        for imageId in candidateImageIds where !visibleImageIds.contains(imageId) {
            guard let entries = store.virtualPlacementsByImage[imageId] else { continue }
            let imageSize = kittyImageDimensions(imageId: imageId, in: store)
            for entry in entries {
                guard let record = store.placementsByKey[entry.key],
                      record.isAlternateBuffer == isAlternate,
                      resolvedSourceRect(for: record, imageSize: imageSize) != nil else {
                    continue
                }
                placedImageIds.insert(imageId)
                if hasViewport {
                    virtualImageIds.insert(imageId)
                }
                break
            }
        }

        if !virtualImageIds.isEmpty && hasViewport {
            forEachVisibleKittyPlaceholder { viewportRow, placeholder in
                guard virtualImageIds.contains(placeholder.imageId),
                      let entries = store.virtualPlacementsByImage[placeholder.imageId] else {
                    return true
                }
                let imageSize = kittyImageDimensions(imageId: placeholder.imageId, in: store)
                for entry in entries {
                    guard let record = store.placementsByKey[entry.key],
                          record.isAlternateBuffer == isAlternate else {
                        continue
                    }
                    if placeholder.placementId != 0 && record.clientPlacementId != placeholder.placementId {
                        continue
                    }
                    guard let source = resolvedSourceRect(for: record, imageSize: imageSize) else {
                        continue
                    }
                    let metrics = kittyPlacementMetrics(for: record, in: store, cellSize: cellSize)
                    guard placeholder.matchesVirtualPlacement(
                        placementId: record.clientPlacementId,
                        columns: metrics.cols,
                        rows: metrics.rows) else {
                        continue
                    }
                    // First matching virtual placement in render order wins (matches renderer).
                    if let cellSize {
                        let descriptor = KittyVirtualPlacementDescriptor(
                            placementId: record.clientPlacementId,
                            columns: metrics.cols,
                            rows: metrics.rows,
                            source: KittyGraphicsPixelRect(
                                x: source.x, y: source.y,
                                width: source.width, height: source.height),
                            pixelOffsetX: metrics.offsetX,
                            pixelOffsetY: metrics.offsetY)
                        if placeholder.clippedRects(
                            viewportRow: viewportRow,
                            placement: descriptor,
                            cellSize: cellSize) == nil {
                            break
                        }
                    }
                    visibleImageIds.insert(placeholder.imageId)
                    virtualImageIds.remove(placeholder.imageId)
                    return !virtualImageIds.isEmpty
                }
                return true
            }
        }

        return (visible: visibleImageIds, hidden: placedImageIds.subtracting(visibleImageIds))
    }

    private func advanceKittyAnimationsLocked(
        monotonicNanoseconds now: UInt64
    ) -> (nextDeadline: UInt64?, changed: Bool) {
        let isAlternate = isCurrentBufferAlternate
        kittyGraphicsState.activeIsAlternate = isAlternate
        let store = kittyGraphicsState.active
        guard !store.placementsByKey.isEmpty else {
            store.lastVisibleAnimatedImageIds.removeAll()
            store.newlyPlacedAnimatedImageIds.removeAll()
            store.needsVisibilityCheckAfterSyncOutput = false
            store.pendingHiddenPollDeadline = nil
            return (nil, false)
        }

        var candidateSteps: [UInt32: KittyAnimationStep] = [:]
        for (imageId, image) in store.imagesById {
            guard let animation = image.animation else { continue }
            let step = Self.nextKittyAnimationStep(for: animation)
            if Self.kittyAnimationNeedsSchedule(step, currentLoop: animation.currentLoop) ||
               Self.kittyAnimationNeedsVisibleAnchor(step, animation: animation, now: now) {
                candidateSteps[imageId] = step
            }
        }
        guard !candidateSteps.isEmpty else {
            store.lastVisibleAnimatedImageIds.removeAll()
            store.newlyPlacedAnimatedImageIds.removeAll()
            store.needsVisibilityCheckAfterSyncOutput = false
            store.pendingHiddenPollDeadline = nil
            return (nil, false)
        }

        let previousVisible = store.lastVisibleAnimatedImageIds
        let newlyPlaced = store.newlyPlacedAnimatedImageIds
        let visibleImageIds: Set<UInt32>
        let hiddenImageIds: Set<UInt32>
        if synchronizedOutputActive {
            // Preserve the last known visibility while synchronized output is
            // active so an erase-and-rewrite repaint does not pause placeholders,
            // and re-check as soon as synchronized output ends.
            store.needsVisibilityCheckAfterSyncOutput = true
            let placed = placedAnimatedKittyImageIds(
                candidateImageIds: Set(candidateSteps.keys),
                in: store,
                isAlternate: isAlternate)
            visibleImageIds = placed.intersection(previousVisible)
            hiddenImageIds = placed.subtracting(visibleImageIds)
        } else {
            store.needsVisibilityCheckAfterSyncOutput = false
            let classified = classifyAnimatedKittyImages(
                candidateImageIds: Set(candidateSteps.keys),
                in: store,
                isAlternate: isAlternate)
            visibleImageIds = classified.visible
            hiddenImageIds = classified.hidden
            store.lastVisibleAnimatedImageIds = visibleImageIds
            if parseDepth == 0 {
                store.newlyPlacedAnimatedImageIds.removeAll()
            }
        }

        var nextDeadline: UInt64?
        var hasHiddenAnimation = false
        var hasNewlyHiddenAnimation = false
        var changed = false

        for imageId in hiddenImageIds {
            guard let step = candidateSteps[imageId] else { continue }
            switch step {
            case .advance:
                hasHiddenAnimation = true
                if !synchronizedOutputActive &&
                   (previousVisible.contains(imageId) || newlyPlaced.contains(imageId)) {
                    hasNewlyHiddenAnimation = true
                }
            case .waitingForFrames:
                break
            case .finished(let completedLoop):
                guard var image = store.imagesById[imageId],
                      var animation = image.animation,
                      completedLoop > animation.currentLoop else {
                    continue
                }
                if animation.frameShownAtNanoseconds == nil {
                    animation.frameShownAtNanoseconds = now
                } else if let shown = animation.frameShownAtNanoseconds, now < shown {
                    animation.frameShownAtNanoseconds = now
                }
                let shown = animation.frameShownAtNanoseconds ?? now
                let gap = UInt64(animation.frames[animation.currentIndex].gapMilliseconds) * 1_000_000
                let deadline = shown &+ gap
                if now >= deadline {
                    animation.currentLoop = completedLoop
                } else {
                    nextDeadline = min(nextDeadline ?? deadline, deadline)
                }
                image.animation = animation
                store.imagesById[imageId] = image
            }
        }

        for imageId in visibleImageIds {
            guard let step = candidateSteps[imageId],
                  var image = store.imagesById[imageId],
                  var animation = image.animation else {
                continue
            }
            var imageChanged = false
            if animation.frameShownAtNanoseconds == nil {
                animation.frameShownAtNanoseconds = now
            } else if let shown = animation.frameShownAtNanoseconds, now < shown {
                // A deterministic clock can restart at a lower epoch. Re-anchor
                // without advancing, as Ghostty does after a clock restart.
                animation.frameShownAtNanoseconds = now
            }

            let shown = animation.frameShownAtNanoseconds ?? now
            let gap = UInt64(animation.frames[animation.currentIndex].gapMilliseconds) * 1_000_000
            var deadline = shown &+ gap
            if now >= deadline {
                switch step {
                case .advance(let index, let loop):
                    let frameChanged = index != animation.currentIndex
                    animation.currentIndex = index
                    animation.currentLoop = loop
                    animation.frameShownAtNanoseconds = now
                    deadline = now &+ UInt64(animation.frames[index].gapMilliseconds) * 1_000_000
                    if frameChanged {
                        changed = true
                        imageChanged = true
                    }
                case .finished(let completedLoop):
                    animation.currentLoop = completedLoop
                case .waitingForFrames:
                    break
                }
            }
            let postStep = Self.nextKittyAnimationStep(for: animation)
            if deadline > now,
               Self.kittyAnimationNeedsSchedule(postStep, currentLoop: animation.currentLoop) {
                nextDeadline = min(nextDeadline ?? deadline, deadline)
            }
            if imageChanged {
                image.contentGeneration = nextKittyGeneration()
            }
            image.animation = animation
            store.imagesById[imageId] = image
        }
        if !hiddenImageIds.isEmpty && parseDepth > 0 && !synchronizedOutputActive {
            kittyGraphicsState.needsVisibilityCheckAfterParse = true
        }
        if hasHiddenAnimation {
            let interval = hasNewlyHiddenAnimation
                ? Self.kittyHiddenAnimationFirstRetryIntervalNanoseconds
                : Self.kittyHiddenAnimationPollIntervalNanoseconds
            let poll = now &+ interval
            let clampedPoll = poll < now ? UInt64.max : poll
            let effectivePoll: UInt64
            if let existing = store.pendingHiddenPollDeadline, existing > now {
                let horizon = now &+ Self.kittyHiddenAnimationPollIntervalNanoseconds
                let clampedHorizon = horizon < now ? UInt64.max : horizon
                if existing <= clampedHorizon {
                    effectivePoll = min(existing, clampedPoll)
                } else {
                    effectivePoll = clampedPoll
                }
            } else {
                effectivePoll = clampedPoll
            }
            store.pendingHiddenPollDeadline = effectivePoll
            nextDeadline = min(nextDeadline ?? effectivePoll, effectivePoll)
        } else {
            store.pendingHiddenPollDeadline = nil
        }
        if changed {
            updateFullScreen()
        }
        return (nextDeadline, changed)
    }

    /// Advances the animations to `now` and arms the timer for the next
    /// deadline. Call with ``terminalLock`` held.
    ///
    /// - Returns: `true` when an animation moved to a new frame.
    @discardableResult
    private func scheduleKittyAnimationTimer(
        monotonicNanoseconds now: UInt64 = TerminalEventTime.now().uptimeNanoseconds
    ) -> Bool {
        kittyAnimationTimerSerial &+= 1
        let serial = kittyAnimationTimerSerial
        let (deadline, changed) = advanceKittyAnimationsLocked(monotonicNanoseconds: now)
        if let deadline {
            // The work item re-arms itself for as long as an animation is running,
            // so it must not keep the terminal alive: a looping animation would
            // otherwise pin the terminal, both buffers and every decoded image for
            // the lifetime of the process after the view goes away.
            let workItem = TerminalEventWorkItem { [weak self] in
                guard let self else { return }
                self.fireKittyAnimationTimer(
                    serial: serial,
                    monotonicNanoseconds: TerminalEventTime.now().uptimeNanoseconds)
            }
            let armed = Self.kittyAnimationTimerDeadline(nextDeadline: deadline, now: now)
            scheduleEventTimer(.kittyAnimation,
                deadline: .init(uptimeNanoseconds: armed), execute: workItem)
        }
        return changed
    }

    /// The shortest interval between two fires of the animation timer: one
    /// frame at 120 Hz. No display shows frames faster.
    static let kittyAnimationMinimumTimerIntervalNanoseconds: UInt64 = 8_000_000

    /// Short initial re-check interval used once when a previously visible
    /// animation first becomes hidden, so a brief erase-and-rewrite repaint
    /// without synchronized output does not stall for the full 250 ms poll.
    static let kittyHiddenAnimationFirstRetryIntervalNanoseconds: UInt64 = 32_000_000

    /// How often the animation timer re-checks hidden animated images so they
    /// resume shortly after scrolling into view or receiving new placeholders.
    static let kittyHiddenAnimationPollIntervalNanoseconds: UInt64 = 250_000_000

    /// Returns the time to arm the animation timer for `nextDeadline`.
    ///
    /// A program can set a frame gap of 1 ms. Without a floor, the timer then
    /// fires 1000 times a second and marks the full screen dirty each time.
    /// The floor applies to the timer only. The stored frame gaps do not
    /// change, so ``kittyGraphicsAdvanceAnimations(monotonicNanoseconds:)``
    /// with a caller-supplied clock is not affected.
    static func kittyAnimationTimerDeadline(nextDeadline: UInt64, now: UInt64) -> UInt64 {
        let floor = now &+ kittyAnimationMinimumTimerIntervalNanoseconds
        // On overflow of the floor, use the deadline as it is.
        return floor < now ? nextDeadline : max(nextDeadline, floor)
    }

    func fireKittyAnimationTimer(serial: UInt64, monotonicNanoseconds now: UInt64) {
        let delegate: TerminalDelegate? = terminalLock.withLock {
            guard kittyAnimationTimerSerial == serial else { return nil }
            return scheduleKittyAnimationTimer(monotonicNanoseconds: now) ? tdel : nil
        }
        delegate?.kittyGraphicsAnimationFrameChanged(source: self)
    }

    /// Invalidates the previous screen's timer and starts the active screen's
    /// animation schedule, if it has a running placed image.
    func kittyGraphicsDidActivateScreen() {
        scheduleKittyAnimationTimer()
    }

    /// Re-checks animation visibility after synchronized output ends when an
    /// animation tick ran while the screen was mid-repaint.
    func kittyGraphicsDidEndSynchronizedOutput() {
        guard hasKittyPlacements else { return }
        let store = kittyGraphicsStore
        guard store.needsVisibilityCheckAfterSyncOutput else { return }
        store.needsVisibilityCheckAfterSyncOutput = false
        scheduleKittyAnimationTimer()
    }

    /// Re-checks animation visibility once when the outermost parse finishes
    /// after an in-parse command (such as `a=p,U=1` preceding its placeholders
    /// in the same feed) observed a hidden animated image.
    @inline(__always)
    func reconcileKittyAnimationsAfterParse() {
        guard hasKittyPlacements, kittyGraphicsState.needsVisibilityCheckAfterParse else { return }
        kittyGraphicsState.needsVisibilityCheckAfterParse = false
        scheduleKittyAnimationTimer()
    }

    /// Returns immutable Kitty graphics state for the active screen.
    ///
    /// Call this method while you hold ``terminalLock``. The returned value is
    /// `Sendable`. You can render it on another thread after you release the
    /// lock.
    ///
    /// The snapshot shares immutable pixel array storage with the terminal.
    /// Do not keep old snapshots for long periods because they keep their pixel
    /// arrays alive.
    ///
    /// - Returns: Images and resolved placements for the active screen.
    public func kittyGraphicsRenderSnapshot() -> KittyGraphicsRenderSnapshot {
        let isAlternate = isCurrentBufferAlternate
        kittyGraphicsState.activeIsAlternate = isAlternate
        let store = kittyGraphicsState.active
        if store.imagesById.isEmpty && store.placementsByKey.isEmpty {
            return KittyGraphicsRenderSnapshot(
                storageGeneration: store.generation,
                imagesById: [:],
                placements: [])
        }
        var images: [UInt32: KittyGraphicsRenderImage] = [:]
        images.reserveCapacity(store.imagesById.count)

        for (imageId, image) in store.imagesById {
            let root: (bytes: [UInt8], width: Int, height: Int)
            switch image.payload {
            case .rgba(let bytes, let width, let height):
                root = (bytes, width, height)
            }
            let decoded: (bytes: [UInt8], width: Int, height: Int)
            if let animation = image.animation,
               animation.currentIndex >= 0,
               animation.currentIndex < animation.frames.count {
                decoded = (animation.frames[animation.currentIndex].rgba, root.width, root.height)
            } else {
                decoded = root
            }
            images[imageId] = KittyGraphicsRenderImage(
                imageId: imageId,
                imageNumber: image.imageNumber,
                width: decoded.width,
                height: decoded.height,
                rgba: decoded.bytes,
                contentGeneration: image.contentGeneration)
        }

        let cellSize = currentKittyCellSize()
        let origins = kittyPlaceholderOrigins(top: buffer.yDisp, in: buffer, cellSize: cellSize)
        if origins.isEmpty {
            if !store.lastPlaceholderOrigins.isEmpty {
                store.lastPlaceholderOrigins.removeAll()
                nextKittyGeneration(for: store)
                updateFullScreen()
            }
        } else {
            let relativeOrigins = origins.mapValues {
                KittyPlaceholderOrigin(row: $0.row - buffer.yDisp, col: $0.col)
            }
            if relativeOrigins != store.lastPlaceholderOrigins {
                store.lastPlaceholderOrigins = relativeOrigins
                nextKittyGeneration(for: store)
                updateFullScreen()
            }
        }
        var resolved: [KittyPlacementKey: (row: Int, col: Int)] = [:]
        var placements: [KittyGraphicsRenderPlacement] = []
        placements.reserveCapacity(store.placementsByKey.count)
        for (key, record) in store.placementsByKey {
            guard let image = images[record.imageId],
                  let position = resolvedKittyPlacementPosition(
                      for: key,
                      record: record,
                      in: store,
                      isAlternate: isAlternate,
                      placeholderOrigins: origins,
                      resolved: &resolved),
                  let source = resolvedSourceRect(
                      for: record,
                      imageSize: (width: image.width, height: image.height)) else {
                continue
            }

            let metrics = kittyPlacementMetrics(
                requestedCols: record.requestedCols,
                requestedRows: record.requestedRows,
                unclippedRows: record.unclippedRows,
                clippedTopRows: record.clippedTopRows,
                unclippedOffsetY: record.unclippedOffsetY,
                unclippedSourceWidth: record.unclippedSourceWidth,
                unclippedSourceHeight: record.unclippedSourceHeight,
                rawOffsetX: record.pixelOffsetX,
                rawOffsetY: record.pixelOffsetY,
                fallbackCols: max(1, record.cols),
                fallbackRows: max(1, record.rows),
                sourceWidth: source.width,
                sourceHeight: source.height,
                cellSize: cellSize)
            let rowDiff = position.row.subtractingReportingOverflow(buffer.yDisp)
            let visibleRow = rowDiff.overflow
                ? (position.row < 0 ? Int.min : Int.max)
                : rowDiff.partialValue
            let placement = KittyGraphicsRenderPlacement(
                token: record.token,
                placementId: record.clientPlacementId,
                imageId: record.imageId,
                visibleSource: KittyGraphicsPixelRect(
                    x: source.x, y: source.y,
                    width: source.width, height: source.height),
                geometry: KittyGraphicsCellGeometry(
                    column: position.col,
                    row: visibleRow,
                    columns: metrics.cols,
                    rows: metrics.rows),
                pixelOffsetX: metrics.offsetX,
                pixelOffsetY: metrics.offsetY,
                pixelWidth: metrics.snapshotPixelWidth,
                pixelHeight: metrics.snapshotPixelHeight,
                zIndex: Int32(clamping: record.zIndex),
                isVirtual: record.isVirtual,
                insertionOrder: record.insertionOrder)
            placements.append(placement)
        }
        placements.sort {
            if $0.zIndex != $1.zIndex { return $0.zIndex < $1.zIndex }
            return $0.insertionOrder < $1.insertionOrder
        }
        return KittyGraphicsRenderSnapshot(
            storageGeneration: store.generation,
            imagesById: images,
            placements: placements,
            cellWidth: cellSize?.width ?? 0,
            cellHeight: cellSize?.height ?? 0)
    }

    /// The largest inflated payload that can still be used, which bounds the
    /// buffer `decompressZlib` is allowed to allocate. Anything larger is
    /// rejected immediately after the inflate - by the exact-size check for the
    /// raw formats, or by the per-screen storage budget - so decompressing it
    /// first only lets a small compressed payload force a large allocation.
    private func kittyInflateLimit(control: KittyGraphicsControl) -> Int {
        let storageLimit = min(kittyMaxImageBytesLimit,
                               max(0, clampedKittyImageCacheLimitBytes()))
        guard let expected = kittyExpectedDataSize(control: control) else {
            // PNG. The compressed file is smaller than the pixels it decodes
            // to, so the storage budget bounds it.
            return storageLimit
        }
        // Frame data can carry more than the frame rectangle, so it only gets
        // the looser of the two bounds.
        return control.action == "f" ? max(expected, storageLimit)
                                     : min(expected, storageLimit)
    }

    private func decompressZlib(_ data: Data, limit: Int) -> Data? {
#if canImport(Compression)
        // Apple's COMPRESSION_ZLIB decodes the raw DEFLATE member. Validate
        // and remove the RFC 1950 wrapper here, then verify its Adler-32.
        guard data.count >= 6 else { return nil }
        let cmf = data[data.startIndex]
        let flg = data[data.index(after: data.startIndex)]
        guard cmf & 0x0f == 8,
              cmf >> 4 <= 7,
              (Int(cmf) << 8 | Int(flg)) % 31 == 0,
              flg & 0x20 == 0 else { return nil }
        let checksumStart = data.index(data.endIndex, offsetBy: -4)
        let expectedChecksum = data[checksumStart..<data.endIndex].reduce(UInt32(0)) {
            ($0 << 8) | UInt32($1)
        }
        let deflateStart = data.index(data.startIndex, offsetBy: 2)
        let deflate = data[deflateStart..<checksumStart]
        guard !deflate.isEmpty else { return nil }

        let maximumCapacity = min(kittyMaxImageBytesLimit, max(0, limit))
        guard maximumCapacity > 0 else { return nil }
        var capacity = min(maximumCapacity, max(64 * 1024, deflate.count * 2))
        while capacity > 0 {
            var output = [UInt8](repeating: 0, count: capacity)
            let outputCapacity = output.count
            let produced = deflate.withUnsafeBytes { source in
                output.withUnsafeMutableBytes { destination in
                    compression_decode_buffer(
                        destination.bindMemory(to: UInt8.self).baseAddress!,
                        outputCapacity,
                        source.bindMemory(to: UInt8.self).baseAddress!,
                        deflate.count,
                        nil,
                        COMPRESSION_ZLIB)
                }
            }
            guard produced > 0 else { return nil }
            if produced < capacity || capacity == maximumCapacity {
                output.removeSubrange(produced..<output.count)
                guard kittyAdler32(output) == expectedChecksum else { return nil }
                return Data(output)
            }
            capacity = min(maximumCapacity, capacity * 2)
        }
        return nil
#else
        #if canImport(LZ77)
        var inflator = LZ77.Inflator(format: .zlib)
        do {
            guard try inflator.push(Array(data)[...]) == nil else { return nil }
            let output = inflator.pull()
            guard output.count <= min(kittyMaxImageBytesLimit, max(0, limit)) else {
                return nil
            }
            return Data(output)
        } catch {
            return nil
        }
        #else
        return nil
        #endif
#endif
    }

    private func kittyAdler32(_ bytes: [UInt8]) -> UInt32 {
        let modulus: UInt32 = 65_521
        var a: UInt32 = 1
        var b: UInt32 = 0
        for byte in bytes {
            a = (a + UInt32(byte)) % modulus
            b = (b + a) % modulus
        }
        return (b << 16) | a
    }
}

#endif // !SWIFTTERM_EMBEDDED
