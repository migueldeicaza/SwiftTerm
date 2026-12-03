//
//  TerminalStateSnapshot.swift
//  SwiftTerm
//
//  100% lossless, versioned binary snapshot of complete `Terminal` emulator
//  state for zero-loss process migration, hot reload, and daemon handoff.
//

#if !SWIFTTERM_EMBEDDED
import Foundation

/// Errors thrown while decoding or restoring a ``TerminalStateSnapshot``.
public enum TerminalStateSnapshotError: Error, Equatable, Sendable {
    case invalidMagic
    case unsupportedVersion(UInt32)
    case truncated
    case invalidData(String)
}

/// Complete, lossless snapshot of a ``Terminal`` instance's emulator state.
///
/// Captures both normal and alternate screen buffers (including scrollback,
/// packed cells, styles, graphemes, OSC 8 hyperlinks, wrap causes, BiDi state,
/// render line modes, OSC 133 semantic marks, and OSC 22 pointer shapes),
/// cursors and saved cursors, margins, tab stops, charsets, all DEC/xterm/Kitty
/// mode flags, palette and default color overrides, Kitty graphics images,
/// placements, animations, and pending chunked transmissions, OSC 7/6/7501
/// metadata, and mid-escape-sequence VT/UTF-8 parser state.
public struct TerminalStateSnapshot: Sendable, Equatable {
    public static let currentFormatVersion: UInt32 = 1

    // MARK: - Grid & Buffer Selection

    public var cols: Int
    public var rows: Int
    var tabStopWidth: Int
    var scrollbackLimit: Int
    public var isAlternateBuffer: Bool
    var userScrolling: Bool

    // MARK: - Deduplicated Cell Tables

    var styles: [Attribute]
    var graphemes: [[UInt32]]
    var hyperlinks: [String]

    // MARK: - Buffers

    var normalBuffer: BufferSnapshot
    var altBuffer: BufferSnapshot

    // MARK: - Modes & Attributes

    var curAttr: Attribute
    var cursorStyle: CursorStyle
    var cursorBlink: Bool
    var cursorHidden: Bool
    var applicationKeypad: Bool
    var applicationCursor: Bool
    var reverseColors: Bool
    var keyboardModeNormal: KeyboardModeSnapshot
    var keyboardModeAlt: KeyboardModeSnapshot
    var sendFocus: Bool
    var reportedFocusState: Bool
    var currentBidiState: BidiPresentationState
    var bidiArrowKeySwap: Bool
    var savedPrivateModes: [Int: Bool]
    var originMode: Bool
    var marginMode: Bool
    var insertMode: Bool
    var wraparound: Bool
    var keyboardActionMode: Bool
    var sendReceiveMode: Bool
    var backarrowKeyMode: Bool
    var characterProtectionModeRaw: UInt8
    var characterProtection: Bool
    var bracketedPasteMode: Bool
    var alternateScrollMode: Bool
    var synchronizedOutputActive: Bool
    var colorSchemeUpdatesEnabled: Bool
    var colorSchemeIsLight: Bool
    var visibilityReportsEnabled: Bool
    var reportedVisibility: TerminalVisibility
    var inBandSizeReportsEnabled: Bool
    var kittyPasteEventsEnabled: Bool
    var reverseWraparound: Bool
    var reverseWraparoundExtended: Bool
    var allow80To132: Bool
    var noClearOnColumnChange: Bool
    var lineFeedMode: Bool
    var smoothScroll: Bool
    var mouseMode: Terminal.MouseMode
    var mouseProtocolRaw: UInt8
    var mouseShiftCapture: Bool
    var xtermTitleSetUtf: Bool
    var xtermTitleSetHex: Bool
    var xtermTitleQueryUtf: Bool
    var xtermTitleQueryHex: Bool
    var conformanceRaw: UInt8
    var send8bit: Bool
    var reportedOnlyDecModes: [Int]
    var reportedOnlyAttributeChangeExtent: Int
    var coldMoreFix: Bool
    var coldForegroundOverrideHost: Color?
    var coldForegroundOverrideOsc: Color?
    var coldBackgroundOverrideHost: Color?
    var coldBackgroundOverrideOsc: Color?
    var gCharsetKeys: [UInt8?]
    var activeCharsetKey: UInt8?
    var gcharset: Int
    var gLevel: UInt8

    // MARK: - Colors & Palette

    var installedColors: [Color]
    var defaultAnsiColors: [Color]
    var ansiColors: [Color]
    var foregroundColor: Color
    var backgroundColor: Color
    var cursorColor: Color?

    // MARK: - Metadata, Hyperlinks & OSC 7501

    public var terminalTitle: String
    public var iconTitle: String
    var terminalTitleStack: [String]
    var terminalIconStack: [String]
    public var hostCurrentDirectory: String?
    public var hostCurrentDocument: String?
    var activeHyperlink: String?
    public var programStatusRecords: [TerminalProgramStatus]

    // MARK: - Kitty Graphics

    var kittyGraphics: KittyGraphicsSnapshot

    // MARK: - Mid-Escape-Sequence Parser & Print State

    var parserState: ParserSnapshot

    // MARK: - Sub-Structures

    struct KeyboardModeSnapshot: Sendable, Equatable {
        var flags: KittyKeyboardFlags
        var stack: [KittyKeyboardFlags]
    }

    struct CellRun: Sendable, Equatable {
        var count: UInt32
        var rawCell: UInt64
    }

    struct LineSnapshot: Sendable, Equatable {
        var wrapCause: BufferLine.WrapCause
        var bidiState: BidiPresentationState
        var renderMode: BufferLine.RenderLineMode
        var semanticMarks: [SemanticMark]
        var semanticHardContinuationGroup: UInt64?
        var cellCount: Int
        var runs: [CellRun]
    }

    struct BufferSnapshot: Sendable, Equatable {
        var cols: Int
        var rows: Int
        var hasScrollback: Bool
        var scrollback: Int?
        var linesTop: Int
        var x: Int
        var y: Int
        var yBase: Int
        var yDisp: Int
        var xDisp: Int
        var xBase: Int
        var pendingWrap: Bool
        var scrollTop: Int
        var scrollBottom: Int
        var marginLeft: Int
        var marginRight: Int
        var tabStops: [Bool]
        var savedX: Int
        var savedY: Int
        var savedAttr: Attribute
        var savedCharsetKey: UInt8?
        var savedOriginMode: Bool
        var savedMarginMode: Bool
        var savedCharacterProtection: Bool
        var savedPendingWrap: Bool
        var semanticContent: SemanticContent
        var semanticInput: SemanticInputState
        var semanticClickMode: SemanticPromptClickMode
        var semanticUsesSpecialCursorKeys: Bool
        var semanticGroupCounter: UInt64
        var activeSemanticGroupID: UInt64
        var semanticPromptStartRowIndex: Int?
        var mousePointerShapes: [MousePointerShape?]
        var lines: [LineSnapshot]
    }

    struct KittyAnimationFrameSnapshot: Sendable, Equatable {
        var rgba: [UInt8]
        var gapMilliseconds: UInt32
    }

    struct KittyAnimationSnapshot: Sendable, Equatable {
        var frames: [KittyAnimationFrameSnapshot]
        var currentIndex: Int
        var playbackStateRaw: UInt8
        var maxLoops: UInt32
        var currentLoop: UInt32
        var frameShownAtNanoseconds: UInt64?
    }

    struct KittyImageSnapshot: Sendable, Equatable {
        var id: UInt32
        var rgba: [UInt8]
        var width: Int
        var height: Int
        var byteSize: Int
        var lastAccessTick: UInt64
        var imageNumber: UInt32?
        var contentGeneration: UInt64
        var transient: Bool
        var animation: KittyAnimationSnapshot?
    }

    struct KittyPlacementSnapshot: Sendable, Equatable {
        var token: UInt64
        var imageId: UInt32
        var clientPlacementId: UInt32
        var placementId: UInt32
        var parentImageId: UInt32?
        var parentPlacementId: UInt32?
        var parentPlacementIsAnonymous: Bool
        var parentOffsetH: Int
        var parentOffsetV: Int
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
        var insertionOrder: UInt64
    }

    struct KittyScreenSnapshot: Sendable, Equatable {
        var images: [KittyImageSnapshot]
        var imageNumbers: [(UInt32, UInt32)]
        var nextImplicitImageId: UInt32
        var nextPlacementId: UInt32
        var placements: [KittyPlacementSnapshot]
        var totalImageBytes: Int
        var nextImageAccessTick: UInt64
        var generation: UInt64
        var nextToken: UInt64
        var nextInsertionOrder: UInt64

        static func == (lhs: KittyScreenSnapshot, rhs: KittyScreenSnapshot) -> Bool {
            lhs.images == rhs.images &&
                lhs.imageNumbers.count == rhs.imageNumbers.count &&
                zip(lhs.imageNumbers, rhs.imageNumbers).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 } &&
                lhs.nextImplicitImageId == rhs.nextImplicitImageId &&
                lhs.nextPlacementId == rhs.nextPlacementId &&
                lhs.placements == rhs.placements &&
                lhs.totalImageBytes == rhs.totalImageBytes &&
                lhs.nextImageAccessTick == rhs.nextImageAccessTick &&
                lhs.generation == rhs.generation &&
                lhs.nextToken == rhs.nextToken &&
                lhs.nextInsertionOrder == rhs.nextInsertionOrder
        }
    }

    struct KittyControlSnapshot: Sendable, Equatable {
        var actionScalar: UInt32
        var suppressResponses: Int
        var format: Int
        var transmissionScalar: UInt32
        var width: Int
        var height: Int
        var cropX: Int
        var cropY: Int
        var cropWidth: Int
        var cropHeight: Int
        var dataSize: Int
        var dataOffset: Int
        var imageId: UInt32?
        var imageNumber: UInt32?
        var placementId: UInt32?
        var parentImageId: UInt32?
        var parentPlacementId: UInt32?
        var offsetH: Int
        var offsetV: Int
        var pixelOffsetX: Int
        var pixelOffsetY: Int
        var unicodePlaceholder: Int
        var zIndex: Int
        var more: Int
        var compressionScalar: UInt32?
        var columns: Int
        var rows: Int
        var cursorPolicy: Int
        var deleteModeScalar: UInt32?
        var usage: UInt32
        var invalidControl: Bool
    }

    struct KittyPendingSnapshot: Sendable, Equatable {
        var control: KittyControlSnapshot
        var base64Payload: [UInt8]
        var overflowed: Bool
    }

    struct KittyGraphicsSnapshot: Sendable, Equatable {
        var activeIsAlternate: Bool
        var nextGeneration: UInt64
        var primary: KittyScreenSnapshot
        var alternate: KittyScreenSnapshot
        var pending: KittyPendingSnapshot?
    }

    enum ActiveDcsSnapshot: Sendable, Equatable {
        case none
        case xtgettcap(bytes: [UInt8]?)
        case decrqss(bytes: [UInt8]?)
        case sixel(bytes: [UInt8], invalid: Bool)
    }

    struct ParserSnapshot: Sendable, Equatable {
        var utf8PutbackBuffer: [UInt8]
        var cursorStartsNewGrapheme: Bool
        var semanticScanStateRaw: UInt8
        var semanticScanInPaste: Bool
        var semanticScanParams: [UInt8]
        var currentStateRaw: UInt8
        var oscBuffer: [UInt8]
        var oscLimitExceeded: Bool
        var oscIgnoredPrefixBytes: Bool
        var oscStartedWithC1: Bool
        var apcBuffer: [UInt8]
        var apcLimitExceeded: Bool
        var csiParams: [Int]
        var csiColonMask: UInt64
        var parameterLimitExceeded: Bool
        var collectBuffer: [UInt8]
        var activeDcs: ActiveDcsSnapshot
    }
}

// MARK: - Binary Encoding & Decoding

extension TerminalStateSnapshot {
    private static let magic: [UInt8] = Array("SWTSNAP1".utf8)
    private static let maxArrayCount = 2_000_000
    private static let maxBlobBytes = 256 * 1024 * 1024

    /// Encodes this snapshot to a compact, versioned little-endian binary blob.
    public func encode() -> Data {
        var w = SnapshotBinaryWriter()
        w.writeRawBytes(Self.magic)
        w.writeUInt32(Self.currentFormatVersion)

        // 1. Grid & buffer selection
        w.writeInt32(cols)
        w.writeInt32(rows)
        w.writeInt32(tabStopWidth)
        w.writeInt32(scrollbackLimit)
        w.writeBool(isAlternateBuffer)
        w.writeBool(userScrolling)

        // 2. Deduplicated tables
        w.writeUInt32(UInt32(styles.count))
        for style in styles { w.writeAttribute(style) }

        w.writeUInt32(UInt32(graphemes.count))
        for scalars in graphemes {
            w.writeUInt32(UInt32(scalars.count))
            for s in scalars { w.writeUInt32(s) }
        }

        w.writeUInt32(UInt32(hyperlinks.count))
        for link in hyperlinks { w.writeString(link) }

        // 3. Buffers
        w.writeBuffer(normalBuffer)
        w.writeBuffer(altBuffer)

        // 4. Modes & attributes
        w.writeAttribute(curAttr)
        w.writeUInt8(Self.encodeCursorStyle(cursorStyle))
        w.writeBool(cursorBlink)
        w.writeBool(cursorHidden)
        w.writeBool(applicationKeypad)
        w.writeBool(applicationCursor)
        w.writeBool(reverseColors)
        w.writeKeyboardMode(keyboardModeNormal)
        w.writeKeyboardMode(keyboardModeAlt)
        w.writeBool(sendFocus)
        w.writeBool(reportedFocusState)
        w.writeBidiState(currentBidiState)
        w.writeBool(bidiArrowKeySwap)

        let sortedSavedModes = savedPrivateModes.sorted { $0.key < $1.key }
        w.writeUInt32(UInt32(sortedSavedModes.count))
        for (k, v) in sortedSavedModes {
            w.writeInt32(k)
            w.writeBool(v)
        }

        w.writeBool(originMode)
        w.writeBool(marginMode)
        w.writeBool(insertMode)
        w.writeBool(wraparound)
        w.writeBool(keyboardActionMode)
        w.writeBool(sendReceiveMode)
        w.writeBool(backarrowKeyMode)
        w.writeUInt8(characterProtectionModeRaw)
        w.writeBool(characterProtection)
        w.writeBool(bracketedPasteMode)
        w.writeBool(alternateScrollMode)
        w.writeBool(synchronizedOutputActive)
        w.writeBool(colorSchemeUpdatesEnabled)
        w.writeBool(colorSchemeIsLight)
        w.writeBool(visibilityReportsEnabled)
        w.writeInt32(reportedVisibility.rawValue)
        w.writeBool(inBandSizeReportsEnabled)
        w.writeBool(kittyPasteEventsEnabled)
        w.writeBool(reverseWraparound)
        w.writeBool(reverseWraparoundExtended)
        w.writeBool(allow80To132)
        w.writeBool(noClearOnColumnChange)
        w.writeBool(lineFeedMode)
        w.writeBool(smoothScroll)
        w.writeUInt8(Self.encodeMouseMode(mouseMode))
        w.writeUInt8(mouseProtocolRaw)
        w.writeBool(mouseShiftCapture)
        w.writeBool(xtermTitleSetUtf)
        w.writeBool(xtermTitleSetHex)
        w.writeBool(xtermTitleQueryUtf)
        w.writeBool(xtermTitleQueryHex)
        w.writeUInt8(conformanceRaw)
        w.writeBool(send8bit)

        w.writeUInt32(UInt32(reportedOnlyDecModes.count))
        for mode in reportedOnlyDecModes { w.writeInt32(mode) }
        w.writeInt32(reportedOnlyAttributeChangeExtent)
        w.writeBool(coldMoreFix)
        w.writeOptionalColor(coldForegroundOverrideHost)
        w.writeOptionalColor(coldForegroundOverrideOsc)
        w.writeOptionalColor(coldBackgroundOverrideHost)
        w.writeOptionalColor(coldBackgroundOverrideOsc)

        w.writeUInt32(UInt32(gCharsetKeys.count))
        for key in gCharsetKeys { w.writeOptionalUInt8(key) }
        w.writeOptionalUInt8(activeCharsetKey)
        w.writeInt32(gcharset)
        w.writeUInt8(gLevel)

        // 5. Colors & palette
        w.writeColorArray(installedColors)
        w.writeColorArray(defaultAnsiColors)
        w.writeColorArray(ansiColors)
        w.writeColor(foregroundColor)
        w.writeColor(backgroundColor)
        w.writeOptionalColor(cursorColor)

        // 6. Metadata, hyperlinks & OSC 7501
        w.writeString(terminalTitle)
        w.writeString(iconTitle)
        w.writeStringArray(terminalTitleStack)
        w.writeStringArray(terminalIconStack)
        w.writeOptionalString(hostCurrentDirectory)
        w.writeOptionalString(hostCurrentDocument)
        w.writeOptionalString(activeHyperlink)
        w.writeUInt32(UInt32(programStatusRecords.count))
        for rec in programStatusRecords { w.writeProgramStatus(rec) }

        // 7. Kitty graphics
        w.writeKittyGraphics(kittyGraphics)

        // 8. Parser & print state
        w.writeParser(parserState)

        return w.data
    }

    /// Decodes a snapshot from a versioned binary blob produced by ``encode()``.
    public static func decode(from data: Data) throws -> TerminalStateSnapshot {
        var r = SnapshotBinaryReader(data: data)
        let magic = try r.readRawBytes(count: Self.magic.count)
        guard magic == Self.magic else {
            throw TerminalStateSnapshotError.invalidMagic
        }
        let version = try r.readUInt32()
        guard version == Self.currentFormatVersion else {
            throw TerminalStateSnapshotError.unsupportedVersion(version)
        }

        // 1. Grid & buffer selection
        let cols = try r.readInt32()
        let rows = try r.readInt32()
        guard cols >= 1 && cols <= 4096 && rows >= 1 && rows <= 4096 else {
            throw TerminalStateSnapshotError.invalidData("invalid dimensions \(cols)x\(rows)")
        }
        let tabStopWidth = try r.readInt32()
        let scrollbackLimit = try r.readInt32()
        let isAlternateBuffer = try r.readBool()
        let userScrolling = try r.readBool()

        // 2. Deduplicated tables
        let styleCount = try r.readBoundedCount(max: Int(UInt16.max) + 1)
        var styles: [Attribute] = []
        styles.reserveCapacity(styleCount)
        for _ in 0..<styleCount { styles.append(try r.readAttribute()) }

        let graphemeCount = try r.readBoundedCount(max: Self.maxArrayCount)
        var graphemes: [[UInt32]] = []
        graphemes.reserveCapacity(graphemeCount)
        for _ in 0..<graphemeCount {
            let scalarCount = try r.readBoundedCount(max: 256)
            var scalars: [UInt32] = []
            scalars.reserveCapacity(scalarCount)
            for _ in 0..<scalarCount { scalars.append(try r.readUInt32()) }
            graphemes.append(scalars)
        }

        let hyperlinkCount = try r.readBoundedCount(max: Int(UInt16.max) + 1)
        var hyperlinks: [String] = []
        hyperlinks.reserveCapacity(hyperlinkCount)
        for _ in 0..<hyperlinkCount { hyperlinks.append(try r.readString()) }

        // 3. Buffers
        let normalBuffer = try r.readBuffer()
        let altBuffer = try r.readBuffer()

        // 4. Modes & attributes
        let curAttr = try r.readAttribute()
        let cursorStyle = try Self.decodeCursorStyle(try r.readUInt8())
        let cursorBlink = try r.readBool()
        let cursorHidden = try r.readBool()
        let applicationKeypad = try r.readBool()
        let applicationCursor = try r.readBool()
        let reverseColors = try r.readBool()
        let keyboardModeNormal = try r.readKeyboardMode()
        let keyboardModeAlt = try r.readKeyboardMode()
        let sendFocus = try r.readBool()
        let reportedFocusState = try r.readBool()
        let currentBidiState = try r.readBidiState()
        let bidiArrowKeySwap = try r.readBool()

        let savedModeCount = try r.readBoundedCount(max: 4096)
        var savedPrivateModes: [Int: Bool] = [:]
        savedPrivateModes.reserveCapacity(savedModeCount)
        for _ in 0..<savedModeCount {
            let k = try r.readInt32()
            let v = try r.readBool()
            savedPrivateModes[k] = v
        }

        let originMode = try r.readBool()
        let marginMode = try r.readBool()
        let insertMode = try r.readBool()
        let wraparound = try r.readBool()
        let keyboardActionMode = try r.readBool()
        let sendReceiveMode = try r.readBool()
        let backarrowKeyMode = try r.readBool()
        let characterProtectionModeRaw = try r.readUInt8()
        let characterProtection = try r.readBool()
        let bracketedPasteMode = try r.readBool()
        let alternateScrollMode = try r.readBool()
        let synchronizedOutputActive = try r.readBool()
        let colorSchemeUpdatesEnabled = try r.readBool()
        let colorSchemeIsLight = try r.readBool()
        let visibilityReportsEnabled = try r.readBool()
        let reportedVisRaw = try r.readInt32()
        guard let reportedVisibility = TerminalVisibility(rawValue: reportedVisRaw) else {
            throw TerminalStateSnapshotError.invalidData("invalid TerminalVisibility \(reportedVisRaw)")
        }
        let inBandSizeReportsEnabled = try r.readBool()
        let kittyPasteEventsEnabled = try r.readBool()
        let reverseWraparound = try r.readBool()
        let reverseWraparoundExtended = try r.readBool()
        let allow80To132 = try r.readBool()
        let noClearOnColumnChange = try r.readBool()
        let lineFeedMode = try r.readBool()
        let smoothScroll = try r.readBool()
        let mouseMode = try Self.decodeMouseMode(try r.readUInt8())
        let mouseProtocolRaw = try r.readUInt8()
        let mouseShiftCapture = try r.readBool()
        let xtermTitleSetUtf = try r.readBool()
        let xtermTitleSetHex = try r.readBool()
        let xtermTitleQueryUtf = try r.readBool()
        let xtermTitleQueryHex = try r.readBool()
        let conformanceRaw = try r.readUInt8()
        let send8bit = try r.readBool()

        let reportedDecCount = try r.readBoundedCount(max: 1024)
        var reportedOnlyDecModes: [Int] = []
        reportedOnlyDecModes.reserveCapacity(reportedDecCount)
        for _ in 0..<reportedDecCount { reportedOnlyDecModes.append(try r.readInt32()) }
        let reportedOnlyAttributeChangeExtent = try r.readInt32()
        let coldMoreFix = try r.readBool()
        let coldForegroundOverrideHost = try r.readOptionalColor()
        let coldForegroundOverrideOsc = try r.readOptionalColor()
        let coldBackgroundOverrideHost = try r.readOptionalColor()
        let coldBackgroundOverrideOsc = try r.readOptionalColor()

        let gCount = try r.readBoundedCount(max: 16)
        guard gCount == 4 else {
            throw TerminalStateSnapshotError.invalidData("expected 4 gCharsets, got \(gCount)")
        }
        var gCharsetKeys: [UInt8?] = []
        for _ in 0..<gCount { gCharsetKeys.append(try r.readOptionalUInt8()) }
        let activeCharsetKey = try r.readOptionalUInt8()
        let gcharset = try r.readInt32()
        let gLevel = try r.readUInt8()

        // 5. Colors & palette
        let installedColors = try r.readColorArray(maxCount: 256)
        let defaultAnsiColors = try r.readColorArray(maxCount: 256)
        let ansiColors = try r.readColorArray(maxCount: 256)
        let foregroundColor = try r.readColor()
        let backgroundColor = try r.readColor()
        let cursorColor = try r.readOptionalColor()

        // 6. Metadata, hyperlinks & OSC 7501
        let terminalTitle = try r.readString()
        let iconTitle = try r.readString()
        let terminalTitleStack = try r.readStringArray(maxCount: 1024)
        let terminalIconStack = try r.readStringArray(maxCount: 1024)
        let hostCurrentDirectory = try r.readOptionalString()
        let hostCurrentDocument = try r.readOptionalString()
        let activeHyperlink = try r.readOptionalString()

        let statusCount = try r.readBoundedCount(max: 1024)
        var programStatusRecords: [TerminalProgramStatus] = []
        programStatusRecords.reserveCapacity(statusCount)
        for _ in 0..<statusCount { programStatusRecords.append(try r.readProgramStatus()) }

        // 7. Kitty graphics
        let kittyGraphics = try r.readKittyGraphics()

        // 8. Parser & print state
        let parserState = try r.readParser()

        return TerminalStateSnapshot(
            cols: cols,
            rows: rows,
            tabStopWidth: tabStopWidth,
            scrollbackLimit: scrollbackLimit,
            isAlternateBuffer: isAlternateBuffer,
            userScrolling: userScrolling,
            styles: styles,
            graphemes: graphemes,
            hyperlinks: hyperlinks,
            normalBuffer: normalBuffer,
            altBuffer: altBuffer,
            curAttr: curAttr,
            cursorStyle: cursorStyle,
            cursorBlink: cursorBlink,
            cursorHidden: cursorHidden,
            applicationKeypad: applicationKeypad,
            applicationCursor: applicationCursor,
            reverseColors: reverseColors,
            keyboardModeNormal: keyboardModeNormal,
            keyboardModeAlt: keyboardModeAlt,
            sendFocus: sendFocus,
            reportedFocusState: reportedFocusState,
            currentBidiState: currentBidiState,
            bidiArrowKeySwap: bidiArrowKeySwap,
            savedPrivateModes: savedPrivateModes,
            originMode: originMode,
            marginMode: marginMode,
            insertMode: insertMode,
            wraparound: wraparound,
            keyboardActionMode: keyboardActionMode,
            sendReceiveMode: sendReceiveMode,
            backarrowKeyMode: backarrowKeyMode,
            characterProtectionModeRaw: characterProtectionModeRaw,
            characterProtection: characterProtection,
            bracketedPasteMode: bracketedPasteMode,
            alternateScrollMode: alternateScrollMode,
            synchronizedOutputActive: synchronizedOutputActive,
            colorSchemeUpdatesEnabled: colorSchemeUpdatesEnabled,
            colorSchemeIsLight: colorSchemeIsLight,
            visibilityReportsEnabled: visibilityReportsEnabled,
            reportedVisibility: reportedVisibility,
            inBandSizeReportsEnabled: inBandSizeReportsEnabled,
            kittyPasteEventsEnabled: kittyPasteEventsEnabled,
            reverseWraparound: reverseWraparound,
            reverseWraparoundExtended: reverseWraparoundExtended,
            allow80To132: allow80To132,
            noClearOnColumnChange: noClearOnColumnChange,
            lineFeedMode: lineFeedMode,
            smoothScroll: smoothScroll,
            mouseMode: mouseMode,
            mouseProtocolRaw: mouseProtocolRaw,
            mouseShiftCapture: mouseShiftCapture,
            xtermTitleSetUtf: xtermTitleSetUtf,
            xtermTitleSetHex: xtermTitleSetHex,
            xtermTitleQueryUtf: xtermTitleQueryUtf,
            xtermTitleQueryHex: xtermTitleQueryHex,
            conformanceRaw: conformanceRaw,
            send8bit: send8bit,
            reportedOnlyDecModes: reportedOnlyDecModes,
            reportedOnlyAttributeChangeExtent: reportedOnlyAttributeChangeExtent,
            coldMoreFix: coldMoreFix,
            coldForegroundOverrideHost: coldForegroundOverrideHost,
            coldForegroundOverrideOsc: coldForegroundOverrideOsc,
            coldBackgroundOverrideHost: coldBackgroundOverrideHost,
            coldBackgroundOverrideOsc: coldBackgroundOverrideOsc,
            gCharsetKeys: gCharsetKeys,
            activeCharsetKey: activeCharsetKey,
            gcharset: gcharset,
            gLevel: gLevel,
            installedColors: installedColors,
            defaultAnsiColors: defaultAnsiColors,
            ansiColors: ansiColors,
            foregroundColor: foregroundColor,
            backgroundColor: backgroundColor,
            cursorColor: cursorColor,
            terminalTitle: terminalTitle,
            iconTitle: iconTitle,
            terminalTitleStack: terminalTitleStack,
            terminalIconStack: terminalIconStack,
            hostCurrentDirectory: hostCurrentDirectory,
            hostCurrentDocument: hostCurrentDocument,
            activeHyperlink: activeHyperlink,
            programStatusRecords: programStatusRecords,
            kittyGraphics: kittyGraphics,
            parserState: parserState
        )
    }

    private static func encodeCursorStyle(_ style: CursorStyle) -> UInt8 {
        switch style {
        case .blinkBlock: return 0
        case .steadyBlock: return 1
        case .blinkUnderline: return 2
        case .steadyUnderline: return 3
        case .blinkBar: return 4
        case .steadyBar: return 5
        }
    }

    private static func decodeCursorStyle(_ raw: UInt8) throws -> CursorStyle {
        switch raw {
        case 0: return .blinkBlock
        case 1: return .steadyBlock
        case 2: return .blinkUnderline
        case 3: return .steadyUnderline
        case 4: return .blinkBar
        case 5: return .steadyBar
        default: throw TerminalStateSnapshotError.invalidData("invalid CursorStyle \(raw)")
        }
    }

    private static func encodeMouseMode(_ mode: Terminal.MouseMode) -> UInt8 {
        switch mode {
        case .off: return 0
        case .x10: return 1
        case .vt200: return 2
        case .buttonEventTracking: return 3
        case .anyEvent: return 4
        }
    }

    private static func decodeMouseMode(_ raw: UInt8) throws -> Terminal.MouseMode {
        switch raw {
        case 0: return .off
        case 1: return .x10
        case 2: return .vt200
        case 3: return .buttonEventTracking
        case 4: return .anyEvent
        default: throw TerminalStateSnapshotError.invalidData("invalid MouseMode \(raw)")
        }
    }
}

// MARK: - Binary Writer

private struct SnapshotBinaryWriter {
    var data = Data()

    mutating func writeRawBytes(_ bytes: [UInt8]) {
        data.append(contentsOf: bytes)
    }

    mutating func writeUInt8(_ value: UInt8) {
        data.append(value)
    }

    mutating func writeBool(_ value: Bool) {
        data.append(value ? 1 : 0)
    }

    mutating func writeOptionalUInt8(_ value: UInt8?) {
        if let value {
            writeBool(true)
            writeUInt8(value)
        } else {
            writeBool(false)
        }
    }

    mutating func writeUInt16(_ value: UInt16) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    mutating func writeUInt32(_ value: UInt32) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    mutating func writeInt32(_ value: Int) {
        var le = Int32(clamping: value).littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    mutating func writeUInt64(_ value: UInt64) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    mutating func writeOptionalInt32(_ value: Int?) {
        if let value {
            writeBool(true)
            writeInt32(value)
        } else {
            writeBool(false)
        }
    }

    mutating func writeOptionalUInt32(_ value: UInt32?) {
        if let value {
            writeBool(true)
            writeUInt32(value)
        } else {
            writeBool(false)
        }
    }

    mutating func writeOptionalUInt64(_ value: UInt64?) {
        if let value {
            writeBool(true)
            writeUInt64(value)
        } else {
            writeBool(false)
        }
    }

    mutating func writeBytes(_ bytes: [UInt8]) {
        writeUInt32(UInt32(bytes.count))
        if !bytes.isEmpty {
            data.append(contentsOf: bytes)
        }
    }

    mutating func writeString(_ string: String) {
        let utf8 = Array(string.utf8)
        writeBytes(utf8)
    }

    mutating func writeOptionalString(_ string: String?) {
        if let string {
            writeBool(true)
            writeString(string)
        } else {
            writeBool(false)
        }
    }

    mutating func writeStringArray(_ strings: [String]) {
        writeUInt32(UInt32(strings.count))
        for s in strings { writeString(s) }
    }

    mutating func writeColor(_ color: Color) {
        writeUInt16(color.red)
        writeUInt16(color.green)
        writeUInt16(color.blue)
    }

    mutating func writeOptionalColor(_ color: Color?) {
        if let color {
            writeBool(true)
            writeColor(color)
        } else {
            writeBool(false)
        }
    }

    mutating func writeColorArray(_ colors: [Color]) {
        writeUInt32(UInt32(colors.count))
        for c in colors { writeColor(c) }
    }

    mutating func writeAttributeColor(_ color: Attribute.Color) {
        switch color {
        case .defaultColor:
            writeUInt8(0)
        case .defaultInvertedColor:
            writeUInt8(1)
        case .ansi256(let code):
            writeUInt8(2)
            writeUInt8(code)
        case .trueColor(let r, let g, let b):
            writeUInt8(3)
            writeUInt8(r)
            writeUInt8(g)
            writeUInt8(b)
        }
    }

    mutating func writeAttribute(_ attr: Attribute) {
        writeAttributeColor(attr.fg)
        writeAttributeColor(attr.bg)
        writeUInt8(attr.style.rawValue)
        writeUInt8(attr.underlineStyle.rawValue)
        if let ulColor = attr.underlineColor {
            writeBool(true)
            writeAttributeColor(ulColor)
        } else {
            writeBool(false)
        }
    }

    mutating func writeBidiState(_ state: BidiPresentationState) {
        var bits: UInt8 = 0
        if state.supportMode == .explicit { bits |= 1 << 0 }
        if state.autodetectDirection { bits |= 1 << 1 }
        if state.fallbackDirection == .rightToLeft { bits |= 1 << 2 }
        if state.boxMirroring { bits |= 1 << 3 }
        writeUInt8(bits)
    }

    mutating func writeKeyboardMode(_ mode: TerminalStateSnapshot.KeyboardModeSnapshot) {
        writeInt32(mode.flags.rawValue)
        writeUInt32(UInt32(mode.stack.count))
        for item in mode.stack { writeInt32(item.rawValue) }
    }

    mutating func writeSemanticPromptKind(_ kind: SemanticPromptKind) {
        switch kind {
        case .initial: writeUInt8(0)
        case .right: writeUInt8(1)
        case .continuation: writeUInt8(2)
        case .secondary: writeUInt8(3)
        }
    }

    mutating func writeSemanticContent(_ content: SemanticContent) {
        switch content {
        case .none:
            writeUInt8(0)
        case .prompt(let kind):
            writeUInt8(1)
            writeSemanticPromptKind(kind)
        case .input:
            writeUInt8(2)
        case .output:
            writeUInt8(3)
        }
    }

    mutating func writeSemanticInputState(_ state: SemanticInputState) {
        switch state {
        case .idle: writeUInt8(0)
        case .prompt: writeUInt8(1)
        case .armed: writeUInt8(2)
        case .submitted: writeUInt8(3)
        }
    }

    mutating func writeSemanticClickMode(_ mode: SemanticPromptClickMode) {
        switch mode {
        case .none: writeUInt8(0)
        case .clickEventsAbsolute: writeUInt8(1)
        case .clickEventsRelative: writeUInt8(2)
        case .cursorKeys(let cursorMode):
            switch cursorMode {
            case .line: writeUInt8(3)
            case .multiple: writeUInt8(4)
            case .conservativeVertical: writeUInt8(5)
            case .smartVertical: writeUInt8(6)
            }
        }
    }

    mutating func writeRenderLineMode(_ mode: BufferLine.RenderLineMode) {
        switch mode {
        case .single: writeUInt8(0)
        case .doubleWidth: writeUInt8(1)
        case .doubledTop: writeUInt8(2)
        case .doubledDown: writeUInt8(3)
        }
    }

    mutating func writeBuffer(_ buf: TerminalStateSnapshot.BufferSnapshot) {
        writeInt32(buf.cols)
        writeInt32(buf.rows)
        writeBool(buf.hasScrollback)
        writeOptionalInt32(buf.scrollback)
        writeInt32(buf.linesTop)
        writeInt32(buf.x)
        writeInt32(buf.y)
        writeInt32(buf.yBase)
        writeInt32(buf.yDisp)
        writeInt32(buf.xDisp)
        writeInt32(buf.xBase)
        writeBool(buf.pendingWrap)
        writeInt32(buf.scrollTop)
        writeInt32(buf.scrollBottom)
        writeInt32(buf.marginLeft)
        writeInt32(buf.marginRight)

        writeUInt32(UInt32(buf.tabStops.count))
        for stop in buf.tabStops { writeBool(stop) }

        writeInt32(buf.savedX)
        writeInt32(buf.savedY)
        writeAttribute(buf.savedAttr)
        writeOptionalUInt8(buf.savedCharsetKey)
        writeBool(buf.savedOriginMode)
        writeBool(buf.savedMarginMode)
        writeBool(buf.savedCharacterProtection)
        writeBool(buf.savedPendingWrap)

        writeSemanticContent(buf.semanticContent)
        writeSemanticInputState(buf.semanticInput)
        writeSemanticClickMode(buf.semanticClickMode)
        writeBool(buf.semanticUsesSpecialCursorKeys)
        writeUInt64(buf.semanticGroupCounter)
        writeUInt64(buf.activeSemanticGroupID)
        writeOptionalInt32(buf.semanticPromptStartRowIndex)

        writeUInt32(UInt32(buf.mousePointerShapes.count))
        for shape in buf.mousePointerShapes {
            writeOptionalString(shape?.rawValue)
        }

        writeUInt32(UInt32(buf.lines.count))
        for line in buf.lines {
            writeUInt8(line.wrapCause.rawValue)
            writeBidiState(line.bidiState)
            writeRenderLineMode(line.renderMode)
            writeUInt32(UInt32(line.semanticMarks.count))
            for mark in line.semanticMarks {
                writeSemanticPromptKind(mark.kind)
                writeInt32(mark.column)
                writeUInt64(mark.group)
            }
            writeOptionalUInt64(line.semanticHardContinuationGroup)
            writeInt32(line.cellCount)
            writeUInt32(UInt32(line.runs.count))
            for run in line.runs {
                writeUInt32(run.count)
                writeUInt64(run.rawCell)
            }
        }
    }

    mutating func writeProgramStatus(_ rec: TerminalProgramStatus) {
        writeString(rec.id)
        writeString(rec.state.rawValue)
        writeOptionalString(rec.kind?.rawValue)
        writeOptionalInt32(rec.progress)
        writeOptionalString(rec.app)
        writeOptionalString(rec.effectiveApp)
        writeOptionalString(rec.title)
        writeOptionalString(rec.message)
    }

    mutating func writeKittyScreen(_ screen: TerminalStateSnapshot.KittyScreenSnapshot) {
        writeUInt32(UInt32(screen.images.count))
        for img in screen.images {
            writeUInt32(img.id)
            writeBytes(img.rgba)
            writeInt32(img.width)
            writeInt32(img.height)
            writeInt32(img.byteSize)
            writeUInt64(img.lastAccessTick)
            writeOptionalUInt32(img.imageNumber)
            writeUInt64(img.contentGeneration)
            writeBool(img.transient)
            if let anim = img.animation {
                writeBool(true)
                writeUInt32(UInt32(anim.frames.count))
                for f in anim.frames {
                    writeBytes(f.rgba)
                    writeUInt32(f.gapMilliseconds)
                }
                writeInt32(anim.currentIndex)
                writeUInt8(anim.playbackStateRaw)
                writeUInt32(anim.maxLoops)
                writeUInt32(anim.currentLoop)
                writeOptionalUInt64(anim.frameShownAtNanoseconds)
            } else {
                writeBool(false)
            }
        }

        writeUInt32(UInt32(screen.imageNumbers.count))
        for (num, id) in screen.imageNumbers {
            writeUInt32(num)
            writeUInt32(id)
        }
        writeUInt32(screen.nextImplicitImageId)
        writeUInt32(screen.nextPlacementId)

        writeUInt32(UInt32(screen.placements.count))
        for p in screen.placements {
            writeUInt64(p.token)
            writeUInt32(p.imageId)
            writeUInt32(p.clientPlacementId)
            writeUInt32(p.placementId)
            writeOptionalUInt32(p.parentImageId)
            writeOptionalUInt32(p.parentPlacementId)
            writeBool(p.parentPlacementIsAnonymous)
            writeInt32(p.parentOffsetH)
            writeInt32(p.parentOffsetV)
            writeInt32(p.pixelOffsetX)
            writeInt32(p.pixelOffsetY)
            writeInt32(p.col)
            writeInt32(p.row)
            writeInt32(p.cols)
            writeInt32(p.rows)
            writeInt32(p.zIndex)
            writeBool(p.isVirtual)
            writeBool(p.isAlternateBuffer)
            writeInt32(p.sourceX)
            writeInt32(p.sourceY)
            writeInt32(p.sourceWidth)
            writeInt32(p.sourceHeight)
            writeUInt64(p.insertionOrder)
        }

        writeInt32(screen.totalImageBytes)
        writeUInt64(screen.nextImageAccessTick)
        writeUInt64(screen.generation)
        writeUInt64(screen.nextToken)
        writeUInt64(screen.nextInsertionOrder)
    }

    mutating func writeKittyGraphics(_ kg: TerminalStateSnapshot.KittyGraphicsSnapshot) {
        writeBool(kg.activeIsAlternate)
        writeUInt64(kg.nextGeneration)
        writeKittyScreen(kg.primary)
        writeKittyScreen(kg.alternate)
        if let pending = kg.pending {
            writeBool(true)
            let c = pending.control
            writeUInt32(c.actionScalar)
            writeInt32(c.suppressResponses)
            writeInt32(c.format)
            writeUInt32(c.transmissionScalar)
            writeInt32(c.width)
            writeInt32(c.height)
            writeInt32(c.cropX)
            writeInt32(c.cropY)
            writeInt32(c.cropWidth)
            writeInt32(c.cropHeight)
            writeInt32(c.dataSize)
            writeInt32(c.dataOffset)
            writeOptionalUInt32(c.imageId)
            writeOptionalUInt32(c.imageNumber)
            writeOptionalUInt32(c.placementId)
            writeOptionalUInt32(c.parentImageId)
            writeOptionalUInt32(c.parentPlacementId)
            writeInt32(c.offsetH)
            writeInt32(c.offsetV)
            writeInt32(c.pixelOffsetX)
            writeInt32(c.pixelOffsetY)
            writeInt32(c.unicodePlaceholder)
            writeInt32(c.zIndex)
            writeInt32(c.more)
            writeOptionalUInt32(c.compressionScalar)
            writeInt32(c.columns)
            writeInt32(c.rows)
            writeInt32(c.cursorPolicy)
            writeOptionalUInt32(c.deleteModeScalar)
            writeUInt32(c.usage)
            writeBool(c.invalidControl)
            writeBytes(pending.base64Payload)
            writeBool(pending.overflowed)
        } else {
            writeBool(false)
        }
    }

    mutating func writeParser(_ p: TerminalStateSnapshot.ParserSnapshot) {
        writeBytes(p.utf8PutbackBuffer)
        writeBool(p.cursorStartsNewGrapheme)
        writeUInt8(p.semanticScanStateRaw)
        writeBool(p.semanticScanInPaste)
        writeBytes(p.semanticScanParams)
        writeUInt8(p.currentStateRaw)
        writeBytes(p.oscBuffer)
        writeBool(p.oscLimitExceeded)
        writeBool(p.oscIgnoredPrefixBytes)
        writeBool(p.oscStartedWithC1)
        writeBytes(p.apcBuffer)
        writeBool(p.apcLimitExceeded)
        writeUInt32(UInt32(p.csiParams.count))
        for v in p.csiParams { writeInt32(v) }
        writeUInt64(p.csiColonMask)
        writeBool(p.parameterLimitExceeded)
        writeBytes(p.collectBuffer)

        switch p.activeDcs {
        case .none:
            writeUInt8(0)
        case .xtgettcap(let bytes):
            writeUInt8(1)
            if let bytes {
                writeBool(true)
                writeBytes(bytes)
            } else {
                writeBool(false)
            }
        case .decrqss(let bytes):
            writeUInt8(2)
            if let bytes {
                writeBool(true)
                writeBytes(bytes)
            } else {
                writeBool(false)
            }
        case .sixel(let bytes, let invalid):
            writeUInt8(3)
            writeBytes(bytes)
            writeBool(invalid)
        }
    }
}

// MARK: - Binary Reader

private struct SnapshotBinaryReader {
    let data: Data
    var offset: Int = 0

    mutating func readRawBytes(count: Int) throws -> [UInt8] {
        guard count >= 0, offset <= data.count - count else {
            throw TerminalStateSnapshotError.truncated
        }
        let slice = data[offset..<(offset + count)]
        offset += count
        return Array(slice)
    }

    mutating func readUInt8() throws -> UInt8 {
        guard offset < data.count else { throw TerminalStateSnapshotError.truncated }
        let value = data[offset]
        offset += 1
        return value
    }

    mutating func readBool() throws -> Bool {
        let b = try readUInt8()
        guard b <= 1 else { throw TerminalStateSnapshotError.invalidData("invalid bool \(b)") }
        return b == 1
    }

    mutating func readOptionalUInt8() throws -> UInt8? {
        try readBool() ? try readUInt8() : nil
    }

    mutating func readUInt16() throws -> UInt16 {
        guard offset <= data.count - 2 else { throw TerminalStateSnapshotError.truncated }
        let value: UInt16 = data.withUnsafeBytes { raw in
            var v: UInt16 = 0
            withUnsafeMutableBytes(of: &v) { dst in
                dst.copyBytes(from: raw[offset..<(offset + 2)])
            }
            return UInt16(littleEndian: v)
        }
        offset += 2
        return value
    }

    mutating func readUInt32() throws -> UInt32 {
        guard offset <= data.count - 4 else { throw TerminalStateSnapshotError.truncated }
        let value: UInt32 = data.withUnsafeBytes { raw in
            var v: UInt32 = 0
            withUnsafeMutableBytes(of: &v) { dst in
                dst.copyBytes(from: raw[offset..<(offset + 4)])
            }
            return UInt32(littleEndian: v)
        }
        offset += 4
        return value
    }

    mutating func readInt32() throws -> Int {
        Int(Int32(bitPattern: try readUInt32()))
    }

    mutating func readUInt64() throws -> UInt64 {
        guard offset <= data.count - 8 else { throw TerminalStateSnapshotError.truncated }
        let value: UInt64 = data.withUnsafeBytes { raw in
            var v: UInt64 = 0
            withUnsafeMutableBytes(of: &v) { dst in
                dst.copyBytes(from: raw[offset..<(offset + 8)])
            }
            return UInt64(littleEndian: v)
        }
        offset += 8
        return value
    }

    mutating func readOptionalInt32() throws -> Int? {
        try readBool() ? try readInt32() : nil
    }

    mutating func readOptionalUInt32() throws -> UInt32? {
        try readBool() ? try readUInt32() : nil
    }

    mutating func readOptionalUInt64() throws -> UInt64? {
        try readBool() ? try readUInt64() : nil
    }

    mutating func readBoundedCount(max limit: Int) throws -> Int {
        let raw = Int(try readUInt32())
        guard raw >= 0 && raw <= limit else {
            throw TerminalStateSnapshotError.invalidData("count \(raw) exceeds limit \(limit)")
        }
        return raw
    }

    mutating func readBytes(max: Int = 256 * 1024 * 1024) throws -> [UInt8] {
        let count = try readBoundedCount(max: max)
        return try readRawBytes(count: count)
    }

    mutating func readString(max: Int = 16 * 1024 * 1024) throws -> String {
        let bytes = try readBytes(max: max)
        guard let str = String(bytes: bytes, encoding: .utf8) else {
            throw TerminalStateSnapshotError.invalidData("invalid UTF-8 string")
        }
        return str
    }

    mutating func readOptionalString() throws -> String? {
        try readBool() ? try readString() : nil
    }

    mutating func readStringArray(maxCount: Int) throws -> [String] {
        let count = try readBoundedCount(max: maxCount)
        var result: [String] = []
        result.reserveCapacity(count)
        for _ in 0..<count { result.append(try readString()) }
        return result
    }

    mutating func readColor() throws -> Color {
        let r = try readUInt16()
        let g = try readUInt16()
        let b = try readUInt16()
        return Color(red: r, green: g, blue: b)
    }

    mutating func readOptionalColor() throws -> Color? {
        try readBool() ? try readColor() : nil
    }

    mutating func readColorArray(maxCount: Int) throws -> [Color] {
        let count = try readBoundedCount(max: maxCount)
        var colors: [Color] = []
        colors.reserveCapacity(count)
        for _ in 0..<count { colors.append(try readColor()) }
        return colors
    }

    mutating func readAttributeColor() throws -> Attribute.Color {
        let tag = try readUInt8()
        switch tag {
        case 0: return .defaultColor
        case 1: return .defaultInvertedColor
        case 2: return .ansi256(code: try readUInt8())
        case 3:
            let r = try readUInt8()
            let g = try readUInt8()
            let b = try readUInt8()
            return .trueColor(red: r, green: g, blue: b)
        default:
            throw TerminalStateSnapshotError.invalidData("invalid Attribute.Color tag \(tag)")
        }
    }

    mutating func readAttribute() throws -> Attribute {
        let fg = try readAttributeColor()
        let bg = try readAttributeColor()
        let style = CharacterStyle(rawValue: try readUInt8())
        let ulRaw = try readUInt8()
        guard let ulStyle = UnderlineStyle(rawValue: ulRaw) else {
            throw TerminalStateSnapshotError.invalidData("invalid UnderlineStyle \(ulRaw)")
        }
        let ulColor = try readBool() ? try readAttributeColor() : nil
        return Attribute(fg: fg, bg: bg, style: style, underlineStyle: ulStyle, underlineColor: ulColor)
    }

    mutating func readBidiState() throws -> BidiPresentationState {
        let bits = try readUInt8()
        return BidiPresentationState(
            supportMode: (bits & (1 << 0)) != 0 ? .explicit : .implicit,
            autodetectDirection: (bits & (1 << 1)) != 0,
            fallbackDirection: (bits & (1 << 2)) != 0 ? .rightToLeft : .leftToRight,
            boxMirroring: (bits & (1 << 3)) != 0
        )
    }

    mutating func readKeyboardMode() throws -> TerminalStateSnapshot.KeyboardModeSnapshot {
        let flags = KittyKeyboardFlags(rawValue: try readInt32())
        let count = try readBoundedCount(max: 64)
        var stack: [KittyKeyboardFlags] = []
        stack.reserveCapacity(count)
        for _ in 0..<count { stack.append(KittyKeyboardFlags(rawValue: try readInt32())) }
        return TerminalStateSnapshot.KeyboardModeSnapshot(flags: flags, stack: stack)
    }

    mutating func readSemanticPromptKind() throws -> SemanticPromptKind {
        switch try readUInt8() {
        case 0: return .initial
        case 1: return .right
        case 2: return .continuation
        case 3: return .secondary
        case let v: throw TerminalStateSnapshotError.invalidData("invalid SemanticPromptKind \(v)")
        }
    }

    mutating func readSemanticContent() throws -> SemanticContent {
        switch try readUInt8() {
        case 0: return .none
        case 1: return .prompt(try readSemanticPromptKind())
        case 2: return .input
        case 3: return .output
        case let v: throw TerminalStateSnapshotError.invalidData("invalid SemanticContent \(v)")
        }
    }

    mutating func readSemanticInputState() throws -> SemanticInputState {
        switch try readUInt8() {
        case 0: return .idle
        case 1: return .prompt
        case 2: return .armed
        case 3: return .submitted
        case let v: throw TerminalStateSnapshotError.invalidData("invalid SemanticInputState \(v)")
        }
    }

    mutating func readSemanticClickMode() throws -> SemanticPromptClickMode {
        switch try readUInt8() {
        case 0: return .none
        case 1: return .clickEventsAbsolute
        case 2: return .clickEventsRelative
        case 3: return .cursorKeys(.line)
        case 4: return .cursorKeys(.multiple)
        case 5: return .cursorKeys(.conservativeVertical)
        case 6: return .cursorKeys(.smartVertical)
        case let v: throw TerminalStateSnapshotError.invalidData("invalid SemanticPromptClickMode \(v)")
        }
    }

    mutating func readRenderLineMode() throws -> BufferLine.RenderLineMode {
        switch try readUInt8() {
        case 0: return .single
        case 1: return .doubleWidth
        case 2: return .doubledTop
        case 3: return .doubledDown
        case let v: throw TerminalStateSnapshotError.invalidData("invalid RenderLineMode \(v)")
        }
    }

    mutating func readBuffer() throws -> TerminalStateSnapshot.BufferSnapshot {
        let cols = try readInt32()
        let rows = try readInt32()
        guard cols >= 1 && cols <= 4096 && rows >= 1 && rows <= 4096 else {
            throw TerminalStateSnapshotError.invalidData("invalid buffer dimensions \(cols)x\(rows)")
        }
        let hasScrollback = try readBool()
        let scrollback = try readOptionalInt32()
        let linesTop = try readInt32()
        let x = try readInt32()
        let y = try readInt32()
        let yBase = try readInt32()
        let yDisp = try readInt32()
        let xDisp = try readInt32()
        let xBase = try readInt32()
        let pendingWrap = try readBool()
        let scrollTop = try readInt32()
        let scrollBottom = try readInt32()
        let marginLeft = try readInt32()
        let marginRight = try readInt32()

        let tabStopCount = try readBoundedCount(max: 4096)
        var tabStops: [Bool] = []
        tabStops.reserveCapacity(tabStopCount)
        for _ in 0..<tabStopCount { tabStops.append(try readBool()) }

        let savedX = try readInt32()
        let savedY = try readInt32()
        let savedAttr = try readAttribute()
        let savedCharsetKey = try readOptionalUInt8()
        let savedOriginMode = try readBool()
        let savedMarginMode = try readBool()
        let savedCharacterProtection = try readBool()
        let savedPendingWrap = try readBool()

        let semanticContent = try readSemanticContent()
        let semanticInput = try readSemanticInputState()
        let semanticClickMode = try readSemanticClickMode()
        let semanticUsesSpecialCursorKeys = try readBool()
        let semanticGroupCounter = try readUInt64()
        let activeSemanticGroupID = try readUInt64()
        let semanticPromptStartRowIndex = try readOptionalInt32()

        let pointerCount = try readBoundedCount(max: 64)
        var mousePointerShapes: [MousePointerShape?] = []
        mousePointerShapes.reserveCapacity(pointerCount)
        for _ in 0..<pointerCount {
            if let raw = try readOptionalString() {
                guard let shape = MousePointerShape(rawValue: raw) else {
                    throw TerminalStateSnapshotError.invalidData("invalid MousePointerShape \(raw)")
                }
                mousePointerShapes.append(shape)
            } else {
                mousePointerShapes.append(nil)
            }
        }

        let lineCount = try readBoundedCount(max: 2_000_000)
        var lines: [TerminalStateSnapshot.LineSnapshot] = []
        lines.reserveCapacity(lineCount)
        for _ in 0..<lineCount {
            let wrapRaw = try readUInt8()
            guard let wrapCause = BufferLine.WrapCause(rawValue: wrapRaw) else {
                throw TerminalStateSnapshotError.invalidData("invalid WrapCause \(wrapRaw)")
            }
            let bidiState = try readBidiState()
            let renderMode = try readRenderLineMode()
            let markCount = try readBoundedCount(max: 32)
            var marks: [SemanticMark] = []
            marks.reserveCapacity(markCount)
            for _ in 0..<markCount {
                let kind = try readSemanticPromptKind()
                let col = try readInt32()
                let group = try readUInt64()
                marks.append(SemanticMark(kind: kind, column: col, group: group))
            }
            let hardGroup = try readOptionalUInt64()
            let cellCount = try readInt32()
            guard cellCount >= 0 && cellCount <= 4096 else {
                throw TerminalStateSnapshotError.invalidData("invalid cellCount \(cellCount)")
            }
            let runCount = try readBoundedCount(max: 4096)
            var runs: [TerminalStateSnapshot.CellRun] = []
            runs.reserveCapacity(runCount)
            var totalCells = 0
            for _ in 0..<runCount {
                let count = try readUInt32()
                let rawCell = try readUInt64()
                totalCells += Int(count)
                guard totalCells <= cellCount else {
                    throw TerminalStateSnapshotError.invalidData("cell runs exceed cellCount")
                }
                runs.append(TerminalStateSnapshot.CellRun(count: count, rawCell: rawCell))
            }
            guard totalCells == cellCount else {
                throw TerminalStateSnapshotError.invalidData("cell runs total \(totalCells) != cellCount \(cellCount)")
            }
            lines.append(TerminalStateSnapshot.LineSnapshot(
                wrapCause: wrapCause,
                bidiState: bidiState,
                renderMode: renderMode,
                semanticMarks: marks,
                semanticHardContinuationGroup: hardGroup,
                cellCount: cellCount,
                runs: runs
            ))
        }

        return TerminalStateSnapshot.BufferSnapshot(
            cols: cols,
            rows: rows,
            hasScrollback: hasScrollback,
            scrollback: scrollback,
            linesTop: linesTop,
            x: x,
            y: y,
            yBase: yBase,
            yDisp: yDisp,
            xDisp: xDisp,
            xBase: xBase,
            pendingWrap: pendingWrap,
            scrollTop: scrollTop,
            scrollBottom: scrollBottom,
            marginLeft: marginLeft,
            marginRight: marginRight,
            tabStops: tabStops,
            savedX: savedX,
            savedY: savedY,
            savedAttr: savedAttr,
            savedCharsetKey: savedCharsetKey,
            savedOriginMode: savedOriginMode,
            savedMarginMode: savedMarginMode,
            savedCharacterProtection: savedCharacterProtection,
            savedPendingWrap: savedPendingWrap,
            semanticContent: semanticContent,
            semanticInput: semanticInput,
            semanticClickMode: semanticClickMode,
            semanticUsesSpecialCursorKeys: semanticUsesSpecialCursorKeys,
            semanticGroupCounter: semanticGroupCounter,
            activeSemanticGroupID: activeSemanticGroupID,
            semanticPromptStartRowIndex: semanticPromptStartRowIndex,
            mousePointerShapes: mousePointerShapes,
            lines: lines
        )
    }

    mutating func readProgramStatus() throws -> TerminalProgramStatus {
        let id = try readString()
        let stateRaw = try readString()
        guard let state = TerminalProgramStatusState(rawValue: stateRaw) else {
            throw TerminalStateSnapshotError.invalidData("invalid TerminalProgramStatusState \(stateRaw)")
        }
        let kind: TerminalProgramStatusKind?
        if let kindRaw = try readOptionalString() {
            guard let parsed = TerminalProgramStatusKind(rawValue: kindRaw) else {
                throw TerminalStateSnapshotError.invalidData("invalid TerminalProgramStatusKind \(kindRaw)")
            }
            kind = parsed
        } else {
            kind = nil
        }
        let progress = try readOptionalInt32()
        let app = try readOptionalString()
        let effectiveApp = try readOptionalString()
        let title = try readOptionalString()
        let message = try readOptionalString()
        return TerminalProgramStatus(
            id: id,
            state: state,
            kind: kind,
            progress: progress,
            app: app,
            effectiveApp: effectiveApp,
            title: title,
            message: message
        )
    }

    mutating func readKittyScreen() throws -> TerminalStateSnapshot.KittyScreenSnapshot {
        let imgCount = try readBoundedCount(max: 16_384)
        var images: [TerminalStateSnapshot.KittyImageSnapshot] = []
        images.reserveCapacity(imgCount)
        for _ in 0..<imgCount {
            let id = try readUInt32()
            let rgba = try readBytes()
            let width = try readInt32()
            let height = try readInt32()
            let byteSize = try readInt32()
            let lastAccessTick = try readUInt64()
            let imageNumber = try readOptionalUInt32()
            let contentGeneration = try readUInt64()
            let transient = try readBool()
            var animation: TerminalStateSnapshot.KittyAnimationSnapshot? = nil
            if try readBool() {
                let frameCount = try readBoundedCount(max: 4096)
                var frames: [TerminalStateSnapshot.KittyAnimationFrameSnapshot] = []
                frames.reserveCapacity(frameCount)
                for _ in 0..<frameCount {
                    let fRgba = try readBytes()
                    let gap = try readUInt32()
                    frames.append(TerminalStateSnapshot.KittyAnimationFrameSnapshot(rgba: fRgba, gapMilliseconds: gap))
                }
                let currentIndex = try readInt32()
                let playbackStateRaw = try readUInt8()
                let maxLoops = try readUInt32()
                let currentLoop = try readUInt32()
                let frameShownAtNanoseconds = try readOptionalUInt64()
                animation = TerminalStateSnapshot.KittyAnimationSnapshot(
                    frames: frames,
                    currentIndex: currentIndex,
                    playbackStateRaw: playbackStateRaw,
                    maxLoops: maxLoops,
                    currentLoop: currentLoop,
                    frameShownAtNanoseconds: frameShownAtNanoseconds
                )
            }
            images.append(TerminalStateSnapshot.KittyImageSnapshot(
                id: id,
                rgba: rgba,
                width: width,
                height: height,
                byteSize: byteSize,
                lastAccessTick: lastAccessTick,
                imageNumber: imageNumber,
                contentGeneration: contentGeneration,
                transient: transient,
                animation: animation
            ))
        }

        let numCount = try readBoundedCount(max: 16_384)
        var imageNumbers: [(UInt32, UInt32)] = []
        imageNumbers.reserveCapacity(numCount)
        for _ in 0..<numCount {
            imageNumbers.append((try readUInt32(), try readUInt32()))
        }
        let nextImplicitImageId = try readUInt32()
        let nextPlacementId = try readUInt32()

        let placementCount = try readBoundedCount(max: 65_536)
        var placements: [TerminalStateSnapshot.KittyPlacementSnapshot] = []
        placements.reserveCapacity(placementCount)
        for _ in 0..<placementCount {
            placements.append(TerminalStateSnapshot.KittyPlacementSnapshot(
                token: try readUInt64(),
                imageId: try readUInt32(),
                clientPlacementId: try readUInt32(),
                placementId: try readUInt32(),
                parentImageId: try readOptionalUInt32(),
                parentPlacementId: try readOptionalUInt32(),
                parentPlacementIsAnonymous: try readBool(),
                parentOffsetH: try readInt32(),
                parentOffsetV: try readInt32(),
                pixelOffsetX: try readInt32(),
                pixelOffsetY: try readInt32(),
                col: try readInt32(),
                row: try readInt32(),
                cols: try readInt32(),
                rows: try readInt32(),
                zIndex: try readInt32(),
                isVirtual: try readBool(),
                isAlternateBuffer: try readBool(),
                sourceX: try readInt32(),
                sourceY: try readInt32(),
                sourceWidth: try readInt32(),
                sourceHeight: try readInt32(),
                insertionOrder: try readUInt64()
            ))
        }

        return TerminalStateSnapshot.KittyScreenSnapshot(
            images: images,
            imageNumbers: imageNumbers,
            nextImplicitImageId: nextImplicitImageId,
            nextPlacementId: nextPlacementId,
            placements: placements,
            totalImageBytes: try readInt32(),
            nextImageAccessTick: try readUInt64(),
            generation: try readUInt64(),
            nextToken: try readUInt64(),
            nextInsertionOrder: try readUInt64()
        )
    }

    mutating func readKittyGraphics() throws -> TerminalStateSnapshot.KittyGraphicsSnapshot {
        let activeIsAlternate = try readBool()
        let nextGeneration = try readUInt64()
        let primary = try readKittyScreen()
        let alternate = try readKittyScreen()
        var pending: TerminalStateSnapshot.KittyPendingSnapshot? = nil
        if try readBool() {
            let control = TerminalStateSnapshot.KittyControlSnapshot(
                actionScalar: try readUInt32(),
                suppressResponses: try readInt32(),
                format: try readInt32(),
                transmissionScalar: try readUInt32(),
                width: try readInt32(),
                height: try readInt32(),
                cropX: try readInt32(),
                cropY: try readInt32(),
                cropWidth: try readInt32(),
                cropHeight: try readInt32(),
                dataSize: try readInt32(),
                dataOffset: try readInt32(),
                imageId: try readOptionalUInt32(),
                imageNumber: try readOptionalUInt32(),
                placementId: try readOptionalUInt32(),
                parentImageId: try readOptionalUInt32(),
                parentPlacementId: try readOptionalUInt32(),
                offsetH: try readInt32(),
                offsetV: try readInt32(),
                pixelOffsetX: try readInt32(),
                pixelOffsetY: try readInt32(),
                unicodePlaceholder: try readInt32(),
                zIndex: try readInt32(),
                more: try readInt32(),
                compressionScalar: try readOptionalUInt32(),
                columns: try readInt32(),
                rows: try readInt32(),
                cursorPolicy: try readInt32(),
                deleteModeScalar: try readOptionalUInt32(),
                usage: try readUInt32(),
                invalidControl: try readBool()
            )
            let base64Payload = try readBytes()
            let overflowed = try readBool()
            pending = TerminalStateSnapshot.KittyPendingSnapshot(
                control: control,
                base64Payload: base64Payload,
                overflowed: overflowed
            )
        }
        return TerminalStateSnapshot.KittyGraphicsSnapshot(
            activeIsAlternate: activeIsAlternate,
            nextGeneration: nextGeneration,
            primary: primary,
            alternate: alternate,
            pending: pending
        )
    }

    mutating func readParser() throws -> TerminalStateSnapshot.ParserSnapshot {
        let utf8PutbackBuffer = try readBytes(max: 64)
        let cursorStartsNewGrapheme = try readBool()
        let semanticScanStateRaw = try readUInt8()
        let semanticScanInPaste = try readBool()
        let semanticScanParams = try readBytes(max: 1024)
        let currentStateRaw = try readUInt8()
        let oscBuffer = try readBytes()
        let oscLimitExceeded = try readBool()
        let oscIgnoredPrefixBytes = try readBool()
        let oscStartedWithC1 = try readBool()
        let apcBuffer = try readBytes()
        let apcLimitExceeded = try readBool()
        let paramCount = try readBoundedCount(max: EscapeSequenceParser.maximumParameterCount)
        var csiParams: [Int] = []
        csiParams.reserveCapacity(paramCount)
        for _ in 0..<paramCount { csiParams.append(try readInt32()) }
        let csiColonMask = try readUInt64()
        let parameterLimitExceeded = try readBool()
        let collectBuffer = try readBytes(max: 1024)

        let dcsTag = try readUInt8()
        let activeDcs: TerminalStateSnapshot.ActiveDcsSnapshot
        switch dcsTag {
        case 0:
            activeDcs = .none
        case 1:
            let hasBytes = try readBool()
            activeDcs = .xtgettcap(bytes: hasBytes ? try readBytes() : nil)
        case 2:
            let hasBytes = try readBool()
            activeDcs = .decrqss(bytes: hasBytes ? try readBytes() : nil)
        case 3:
            let bytes = try readBytes()
            let invalid = try readBool()
            activeDcs = .sixel(bytes: bytes, invalid: invalid)
        default:
            throw TerminalStateSnapshotError.invalidData("invalid ActiveDcs tag \(dcsTag)")
        }

        return TerminalStateSnapshot.ParserSnapshot(
            utf8PutbackBuffer: utf8PutbackBuffer,
            cursorStartsNewGrapheme: cursorStartsNewGrapheme,
            semanticScanStateRaw: semanticScanStateRaw,
            semanticScanInPaste: semanticScanInPaste,
            semanticScanParams: semanticScanParams,
            currentStateRaw: currentStateRaw,
            oscBuffer: oscBuffer,
            oscLimitExceeded: oscLimitExceeded,
            oscIgnoredPrefixBytes: oscIgnoredPrefixBytes,
            oscStartedWithC1: oscStartedWithC1,
            apcBuffer: apcBuffer,
            apcLimitExceeded: apcLimitExceeded,
            csiParams: csiParams,
            csiColonMask: csiColonMask,
            parameterLimitExceeded: parameterLimitExceeded,
            collectBuffer: collectBuffer,
            activeDcs: activeDcs
        )
    }
}
#endif // !SWIFTTERM_EMBEDDED
