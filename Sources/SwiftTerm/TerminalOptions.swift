//
//  TerminalOptions.swift
//  SwiftTerm
//
//  Created by Miguel de Icaza on 2/29/20.
//  Copyright © 2020 Miguel de Icaza. All rights reserved.
//

import Foundation

/// Configuration option for the desired cursor style, this style can also be overwritten by the application
/// inside the terminal, and the UI control can choose to honor this request.
public enum CursorStyle: CaseIterable {
    case blinkBlock
    case steadyBlock
    case blinkUnderline
    case steadyUnderline
    case blinkBar
    case steadyBar

    // Beyond CaseIterable, the declaration deliberately gains no protocol
    // conformances (Codable, CustomStringConvertible...): clients may have
    // added those retroactively, and a library-provided conformance would
    // collide with theirs. Only members are added below.

    /// A stable, machine-readable name for the style, suitable for persisting
    /// settings; the inverse of ``init(tagName:)``
    public var tagName: String {
        switch self {
        case .blinkBlock: return "blinkBlock"
        case .steadyBlock: return "steadyBlock"
        case .blinkUnderline: return "blinkUnderline"
        case .steadyUnderline: return "steadyUnderline"
        case .blinkBar: return "blinkBar"
        case .steadyBar: return "steadyBar"
        }
    }

    /// A human-readable name for the style, for use in user interfaces
    public var displayName: String {
        switch self {
        case .blinkBlock: return "Blinking Block"
        case .steadyBlock: return "Steady Block"
        case .blinkUnderline: return "Blinking Underline"
        case .steadyUnderline: return "Steady Underline"
        case .blinkBar: return "Blinking Bar"
        case .steadyBar: return "Steady Bar"
        }
    }

    /// Creates a cursor style from the stable name returned by ``tagName``
    public init? (tagName: String) {
        guard let match = CursorStyle.allCases.first (where: { $0.tagName == tagName }) else {
            return nil
        }
        self = match
    }

    public static func from (string: String) -> CursorStyle? {
        return CursorStyle (tagName: string)
    }
}

/// Width to assign to individual (unpaired) Regional Indicator symbols (U+1F1E6–U+1F1FF).
/// Combined flag pairs (e.g. 🇺🇸) are always rendered as width 2 regardless of this setting.
public enum RegionalIndicatorWidth: Sendable {
    /// Width 2: matches kitty, Ghostty, iTerm2, and the Python wcwidth >= 0.5.2 library.
    /// This is the default and preserves SwiftTerm's existing behavior.
    case wide
    /// Width 1: matches system wcwidth() on macOS/Linux, Alacritty, WezTerm, Windows Terminal,
    /// and the Unicode East Asian Width property (Neutral). Use this when running inside tmux
    /// or other multiplexers that use wcwidth() for cursor positioning.
    case narrow
}

/// Configuration for the Kitty graphics protocol.
///
/// The default configuration permits direct payloads only. Keep local media
/// disabled for a remote or untrusted session.
public struct KittyGraphicsConfiguration: Sendable, Equatable {
    /// Local transmission media that a terminal instance accepts.
    public struct LocalMediaPolicy: OptionSet, Sendable, Equatable {
        public let rawValue: UInt8

        public init(rawValue: UInt8) {
            self.rawValue = rawValue
        }

        /// Permit `t=f` regular-file transmission.
        public static let regularFiles = LocalMediaPolicy(rawValue: 1 << 0)
        /// Permit `t=t` temporary-file transmission.
        public static let temporaryFiles = LocalMediaPolicy(rawValue: 1 << 1)
        /// Permit `t=s` POSIX shared-memory transmission.
        public static let sharedMemory = LocalMediaPolicy(rawValue: 1 << 2)
        /// Permit all local transmission media.
        public static let all: LocalMediaPolicy = [.regularFiles, .temporaryFiles, .sharedMemory]
    }

    /// Maximum total decoded bytes stored in the Kitty graphics cache.
    ///
    /// A value of zero disables storing keyed Kitty images while still
    /// permitting delete, query, and unkeyed display commands.
    public var storageLimitBytes: UInt32
    /// Local transmission media that the host permits. Direct payloads do not need permission.
    public var localMediaPolicy: LocalMediaPolicy
    /// Maximum width or height in pixels that SwiftTerm accepts for one Kitty image.
    ///
    /// The default is `10_000` pixels (matching Kitty and Ghostty). A value of
    /// zero rejects all image payloads.
    public var maximumImageDimension: Int {
        get { storage?.maximumImageDimension ?? Self.defaultMaximumImageDimension }
        set { updateStorage(maximumImageDimension: max(0, newValue)) }
    }
    /// Maximum raw or decoded byte size that SwiftTerm accepts for one Kitty image.
    ///
    /// The default is `400 MiB` (`400 * 1024 * 1024`, matching Kitty and Ghostty).
    /// A value of zero rejects all image payloads.
    public var maximumImageBytes: Int {
        get { storage?.maximumImageBytes ?? Self.defaultMaximumImageBytes }
        set { updateStorage(maximumImageBytes: max(0, newValue)) }
    }
    /// Maximum grid columns or rows that SwiftTerm accepts for one Kitty
    /// placement (`c=` or `r=`).
    ///
    /// The default is `4_096` cells. Desktop hosts can raise this limit for
    /// larger placement spans. A value of zero rejects all placements.
    public var maximumPlacementCells: Int {
        get { storage?.maximumPlacementCells ?? Self.defaultMaximumPlacementCells }
        set { updateStorage(maximumPlacementCells: max(0, newValue)) }
    }
    /// Maximum total stripe backing pixels (`width × height`) that SwiftTerm
    /// allocates for one non-virtual Kitty placement.
    ///
    /// The default is `16_777_216` pixels (`4096 × 4096`, `64 MiB` at 4 bytes
    /// per pixel). Desktop hosts with larger memory budgets can raise this
    /// limit to place larger images. A value of zero rejects all non-virtual
    /// placements.
    public var maximumPlacementStripePixels: Int {
        get { storage?.maximumPlacementStripePixels ?? Self.defaultMaximumPlacementStripePixels }
        set { updateStorage(maximumPlacementStripePixels: max(0, newValue)) }
    }
    /// A trusted directory for `t=t` temporary files.
    ///
    /// SwiftTerm rejects temporary-file transmission when this value is `nil`.
    public var trustedTemporaryDirectory: URL? {
        get { storage?.trustedTemporaryDirectory }
        set { updateStorage(trustedTemporaryDirectory: .some(newValue)) }
    }

    private static let defaultMaximumImageDimension = 10_000
    private static let defaultMaximumImageBytes = 400 * 1024 * 1024
    private static let defaultMaximumPlacementCells = 4_096
    private static let defaultMaximumPlacementStripePixels = 16_777_216

    /// Boxing `trustedTemporaryDirectory` and the cold Kitty limits in a
    /// single reference keeps `TerminalOptions` small. `nil` represents all defaults.
    private var storage: Storage?

    private final class Storage: Sendable {
        let trustedTemporaryDirectory: URL?
        let maximumImageDimension: Int
        let maximumImageBytes: Int
        let maximumPlacementCells: Int
        let maximumPlacementStripePixels: Int

        init(
            trustedTemporaryDirectory: URL?,
            maximumImageDimension: Int,
            maximumImageBytes: Int,
            maximumPlacementCells: Int,
            maximumPlacementStripePixels: Int
        ) {
            self.trustedTemporaryDirectory = trustedTemporaryDirectory
            self.maximumImageDimension = maximumImageDimension
            self.maximumImageBytes = maximumImageBytes
            self.maximumPlacementCells = maximumPlacementCells
            self.maximumPlacementStripePixels = maximumPlacementStripePixels
        }
    }

    private mutating func updateStorage(
        trustedTemporaryDirectory: URL?? = nil,
        maximumImageDimension: Int? = nil,
        maximumImageBytes: Int? = nil,
        maximumPlacementCells: Int? = nil,
        maximumPlacementStripePixels: Int? = nil
    ) {
        let dir = trustedTemporaryDirectory ?? self.trustedTemporaryDirectory
        let dim = maximumImageDimension ?? self.maximumImageDimension
        let bytes = maximumImageBytes ?? self.maximumImageBytes
        let cells = maximumPlacementCells ?? self.maximumPlacementCells
        let stripePixels = maximumPlacementStripePixels ?? self.maximumPlacementStripePixels
        if dir == nil
            && dim == Self.defaultMaximumImageDimension
            && bytes == Self.defaultMaximumImageBytes
            && cells == Self.defaultMaximumPlacementCells
            && stripePixels == Self.defaultMaximumPlacementStripePixels {
            storage = nil
        } else {
            storage = Storage(
                trustedTemporaryDirectory: dir,
                maximumImageDimension: dim,
                maximumImageBytes: bytes,
                maximumPlacementCells: cells,
                maximumPlacementStripePixels: stripePixels)
        }
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.storageLimitBytes == rhs.storageLimitBytes
            && lhs.localMediaPolicy == rhs.localMediaPolicy
            && lhs.trustedTemporaryDirectory == rhs.trustedTemporaryDirectory
            && lhs.maximumImageDimension == rhs.maximumImageDimension
            && lhs.maximumImageBytes == rhs.maximumImageBytes
            && lhs.maximumPlacementCells == rhs.maximumPlacementCells
            && lhs.maximumPlacementStripePixels == rhs.maximumPlacementStripePixels
    }

    /// Creates a Kitty graphics configuration.
    ///
    /// - Parameters:
    ///   - storageLimitBytes: Maximum total decoded bytes stored in the Kitty
    ///     image cache. A value of zero disables storing keyed images.
    ///   - localMediaPolicy: The local transmission media to accept.
    ///   - trustedTemporaryDirectory: The directory for temporary-file
    ///     transmission.
    ///   - maximumImageDimension: Maximum width or height in pixels per image.
    ///   - maximumImageBytes: Maximum raw or decoded byte size per image.
    ///   - maximumPlacementCells: Maximum grid columns or rows per placement.
    ///   - maximumPlacementStripePixels: Maximum total stripe backing pixels
    ///     allocated for one non-virtual placement.
    public init(
        storageLimitBytes: UInt32 = 320 * 1024 * 1024,
        localMediaPolicy: LocalMediaPolicy = [],
        trustedTemporaryDirectory: URL? = nil,
        maximumImageDimension: Int = 10_000,
        maximumImageBytes: Int = 400 * 1024 * 1024,
        maximumPlacementCells: Int = 4_096,
        maximumPlacementStripePixels: Int = 16_777_216
    ) {
        self.storageLimitBytes = storageLimitBytes
        self.localMediaPolicy = localMediaPolicy
        let dim = max(0, maximumImageDimension)
        let bytes = max(0, maximumImageBytes)
        let cells = max(0, maximumPlacementCells)
        let stripePixels = max(0, maximumPlacementStripePixels)
        if trustedTemporaryDirectory == nil
            && dim == Self.defaultMaximumImageDimension
            && bytes == Self.defaultMaximumImageBytes
            && cells == Self.defaultMaximumPlacementCells
            && stripePixels == Self.defaultMaximumPlacementStripePixels {
            self.storage = nil
        } else {
            self.storage = Storage(
                trustedTemporaryDirectory: trustedTemporaryDirectory,
                maximumImageDimension: dim,
                maximumImageBytes: bytes,
                maximumPlacementCells: cells,
                maximumPlacementStripePixels: stripePixels)
        }
    }
}

/// Configuration for inline image decoding and rendering (OSC 1337
/// `File=inline=1` and Sixel display bounds).
///
/// The defaults protect embedded terminals from pixel-bomb and stripe-allocation
/// denial of service. Desktop apps can raise these limits to match their memory
/// budget.
public struct InlineImageConfiguration: Sendable, Equatable {
    /// Maximum source image width or height in pixels before decoding.
    /// A value of zero disables OSC 1337 inline image decoding.
    public var maximumPixelDimension: Int {
        get { storage?.maximumPixelDimension ?? Self.defaultMaximumPixelDimension }
        set { updateStorage(maximumPixelDimension: max(0, newValue)) }
    }
    /// Maximum decoded RGBA byte budget for one inline image (`width * height * 4`).
    /// The default is `64 MiB` (`16_777_216` pixels). A value of zero disables
    /// OSC 1337 inline image decoding.
    public var maximumDecodedBytes: Int {
        get { storage?.maximumDecodedBytes ?? Self.defaultMaximumDecodedBytes }
        set { updateStorage(maximumDecodedBytes: max(0, newValue)) }
    }
    /// Maximum rendered width or height in points. This limit also caps explicit
    /// `Npx` requests. The default is `4_096` points.
    public var maximumDisplayDimension: Int {
        get { storage?.maximumDisplayDimension ?? Self.defaultMaximumDisplayDimension }
        set { updateStorage(maximumDisplayDimension: max(0, newValue)) }
    }
    /// Maximum terminal rows (stripes) that one inline image can span in the
    /// buffer. The default is `512` rows.
    public var maximumDisplayRows: Int {
        get { storage?.maximumDisplayRows ?? Self.defaultMaximumDisplayRows }
        set { updateStorage(maximumDisplayRows: max(0, newValue)) }
    }
    /// Maximum explicit column or row count that OSC 1337 accepts in cell-unit
    /// size requests. The default is `200` cells.
    public var maximumExplicitColumns: Int {
        get { storage?.maximumExplicitColumns ?? Self.defaultMaximumExplicitColumns }
        set { updateStorage(maximumExplicitColumns: max(0, newValue)) }
    }
    /// Downsamples JPEG and HEIC/HEIF inline images whose decoded RGBA size
    /// exceeds `maximumDecodedBytes` (up to `4x` the budget, capped at 400 MiB)
    /// when their source dimensions stay within `maximumPixelDimension`.
    /// Non-subsampled formats such as PNG always obey `maximumDecodedBytes`.
    /// The default is `true`.
    public var downsampleOversizedImages: Bool {
        get { storage?.downsampleOversizedImages ?? Self.defaultDownsampleOversizedImages }
        set { updateStorage(downsampleOversizedImages: newValue) }
    }

    private static let defaultMaximumPixelDimension = 10_000
    private static let defaultMaximumDecodedBytes = 64 * 1024 * 1024
    private static let defaultMaximumDisplayDimension = 4_096
    private static let defaultMaximumDisplayRows = 512
    private static let defaultMaximumExplicitColumns = 200
    private static let defaultDownsampleOversizedImages = true

    /// Boxes the cold limits behind a single pointer so `TerminalOptions` stays
    /// compact. `nil` represents all defaults.
    private var storage: Storage?

    private final class Storage: Sendable {
        let maximumPixelDimension: Int
        let maximumDecodedBytes: Int
        let maximumDisplayDimension: Int
        let maximumDisplayRows: Int
        let maximumExplicitColumns: Int
        let downsampleOversizedImages: Bool

        init(
            maximumPixelDimension: Int,
            maximumDecodedBytes: Int,
            maximumDisplayDimension: Int,
            maximumDisplayRows: Int,
            maximumExplicitColumns: Int,
            downsampleOversizedImages: Bool
        ) {
            self.maximumPixelDimension = maximumPixelDimension
            self.maximumDecodedBytes = maximumDecodedBytes
            self.maximumDisplayDimension = maximumDisplayDimension
            self.maximumDisplayRows = maximumDisplayRows
            self.maximumExplicitColumns = maximumExplicitColumns
            self.downsampleOversizedImages = downsampleOversizedImages
        }
    }

    private mutating func updateStorage(
        maximumPixelDimension: Int? = nil,
        maximumDecodedBytes: Int? = nil,
        maximumDisplayDimension: Int? = nil,
        maximumDisplayRows: Int? = nil,
        maximumExplicitColumns: Int? = nil,
        downsampleOversizedImages: Bool? = nil
    ) {
        let pixelDim = maximumPixelDimension ?? self.maximumPixelDimension
        let decodedBytes = maximumDecodedBytes ?? self.maximumDecodedBytes
        let displayDim = maximumDisplayDimension ?? self.maximumDisplayDimension
        let displayRows = maximumDisplayRows ?? self.maximumDisplayRows
        let explicitCols = maximumExplicitColumns ?? self.maximumExplicitColumns
        let downsample = downsampleOversizedImages ?? self.downsampleOversizedImages
        if pixelDim == Self.defaultMaximumPixelDimension
            && decodedBytes == Self.defaultMaximumDecodedBytes
            && displayDim == Self.defaultMaximumDisplayDimension
            && displayRows == Self.defaultMaximumDisplayRows
            && explicitCols == Self.defaultMaximumExplicitColumns
            && downsample == Self.defaultDownsampleOversizedImages {
            storage = nil
        } else {
            storage = Storage(
                maximumPixelDimension: pixelDim,
                maximumDecodedBytes: decodedBytes,
                maximumDisplayDimension: displayDim,
                maximumDisplayRows: displayRows,
                maximumExplicitColumns: explicitCols,
                downsampleOversizedImages: downsample)
        }
    }

    public static let `default` = InlineImageConfiguration()

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.maximumPixelDimension == rhs.maximumPixelDimension
            && lhs.maximumDecodedBytes == rhs.maximumDecodedBytes
            && lhs.maximumDisplayDimension == rhs.maximumDisplayDimension
            && lhs.maximumDisplayRows == rhs.maximumDisplayRows
            && lhs.maximumExplicitColumns == rhs.maximumExplicitColumns
            && lhs.downsampleOversizedImages == rhs.downsampleOversizedImages
    }

    public init(
        maximumPixelDimension: Int = 10_000,
        maximumDecodedBytes: Int = 64 * 1024 * 1024,
        maximumDisplayDimension: Int = 4_096,
        maximumDisplayRows: Int = 512,
        maximumExplicitColumns: Int = 200,
        downsampleOversizedImages: Bool = true
    ) {
        let pixelDim = max(0, maximumPixelDimension)
        let decodedBytes = max(0, maximumDecodedBytes)
        let displayDim = max(0, maximumDisplayDimension)
        let displayRows = max(0, maximumDisplayRows)
        let explicitCols = max(0, maximumExplicitColumns)
        if pixelDim == Self.defaultMaximumPixelDimension
            && decodedBytes == Self.defaultMaximumDecodedBytes
            && displayDim == Self.defaultMaximumDisplayDimension
            && displayRows == Self.defaultMaximumDisplayRows
            && explicitCols == Self.defaultMaximumExplicitColumns
            && downsampleOversizedImages == Self.defaultDownsampleOversizedImages {
            self.storage = nil
        } else {
            self.storage = Storage(
                maximumPixelDimension: pixelDim,
                maximumDecodedBytes: decodedBytes,
                maximumDisplayDimension: displayDim,
                maximumDisplayRows: displayRows,
                maximumExplicitColumns: explicitCols,
                downsampleOversizedImages: downsampleOversizedImages)
        }
    }
}

/// Configuration options for the terminal at startup, these values are only read at startup
public struct TerminalOptions {
    /// Desired number of columns at startup (default 80)
    public var cols: Int
    /// Desired number of rows at startup (default 25)
    public var rows: Int
    /// Controls whether a Line-Feed character will also behave like a carriage return (true) or not (false).  defaults to false)
    public var convertEol: Bool
    /// Desired value for the terminal name, defaults to xterm-color
    public var termName: String
    /// The desired startup cursor style, this merely sets an internal variable, it is the view job to render it
    public var cursorStyle: CursorStyle
    /// Deprecated?   The new accessibility work will make this useless
    public var screenReaderMode: Bool
    /// Size of the scrollback buffer, defaults to 500 lines
    public var scrollback: Int
    /// Default size of the tabs, defaults to 8
    public var tabStopWidth: Int
    /// Whether to report that sixel support is present
    public var enableSixelReported:Bool
    /// Kitty graphics protocol policy and limits.
    public var kittyGraphics: KittyGraphicsConfiguration
    /// Inline image decoding and display limits (OSC 1337 and Sixel rendering).
    public var inlineImages: InlineImageConfiguration
    /// Strategy used to derive the 256-color palette from the base 16 colors.
    public var ansi256PaletteStrategy: Ansi256PaletteStrategy
    /// Width for individual Regional Indicator symbols. `.wide` (default) preserves existing
    /// behavior. `.narrow` matches system wcwidth() and avoids cursor divergence with tmux.
    public var regionalIndicatorWidth: RegionalIndicatorWidth
    /// BiDi state for new paragraphs after startup or reset.
    public var initialBidiState: BidiPresentationState
    /// Maximum rows that the renderer processes as one BiDi paragraph.
    public var maximumBidiParagraphRows: Int
    /// Initial state for terminal-wg left and right arrow swapping. The default
    /// is false, so the host or terminal application must opt in.
    public var initialBidiArrowKeySwap: Bool
    /// Maximum bytes accepted for one OSC sequence.
    /// Lower this limit to reduce memory exposure to untrusted OSC 1337 or OSC 52 payloads.
    public var maximumOscBytes: Int

    /// Default options
    public static let `default` = TerminalOptions.init(cols: 80,
                                                       rows: 25,
                                                       convertEol: false,
                                                       termName: "xterm-256color",
                                                       cursorStyle: .blinkBlock,
                                                       screenReaderMode: false,
                                                       scrollback: 500,
                                                       tabStopWidth: 8,
                                                       enableSixelReported: true,
                                                       kittyGraphics: KittyGraphicsConfiguration(),
                                                       inlineImages: InlineImageConfiguration(),
                                                       ansi256PaletteStrategy: .base16Lab,
                                                       regionalIndicatorWidth: .wide,
                                                       initialBidiState: .default,
                                                       maximumBidiParagraphRows: 500,
                                                       initialBidiArrowKeySwap: false,
                                                       maximumOscBytes: 65 * 1024 * 1024)

  public init(cols: Int = Self.default.cols, rows: Int = Self.default.rows, convertEol: Bool = Self.default.convertEol, termName: String = Self.default.termName, cursorStyle: CursorStyle = Self.default.cursorStyle, screenReaderMode: Bool = Self.default.screenReaderMode, scrollback: Int = Self.default.scrollback, tabStopWidth: Int = Self.default.tabStopWidth,
              enableSixelReported: Bool = Self.default.enableSixelReported,
              kittyGraphics: KittyGraphicsConfiguration = Self.default.kittyGraphics,
              inlineImages: InlineImageConfiguration = Self.default.inlineImages,
              ansi256PaletteStrategy: Ansi256PaletteStrategy = Self.default.ansi256PaletteStrategy,
              regionalIndicatorWidth: RegionalIndicatorWidth = Self.default.regionalIndicatorWidth,
              initialBidiState: BidiPresentationState = Self.default.initialBidiState,
              maximumBidiParagraphRows: Int = Self.default.maximumBidiParagraphRows,
              initialBidiArrowKeySwap: Bool = Self.default.initialBidiArrowKeySwap,
              maximumOscBytes: Int = Self.default.maximumOscBytes) {
        self.cols = cols
        self.rows = rows
        self.convertEol = convertEol
        self.termName = termName
        self.cursorStyle = cursorStyle
        self.screenReaderMode = screenReaderMode
        self.scrollback = scrollback
        self.tabStopWidth = tabStopWidth
        self.enableSixelReported = enableSixelReported
        self.kittyGraphics = kittyGraphics
        self.inlineImages = inlineImages
        self.ansi256PaletteStrategy = ansi256PaletteStrategy
        self.regionalIndicatorWidth = regionalIndicatorWidth
        self.initialBidiState = initialBidiState
        self.maximumBidiParagraphRows = max(1, maximumBidiParagraphRows)
        self.initialBidiArrowKeySwap = initialBidiArrowKeySwap
        self.maximumOscBytes = maximumOscBytes
    }
}

extension TerminalOptions {
    /// The Kitty graphics storage limit, which is now part of ``kittyGraphics``.
    ///
    /// Local transmission media (`t=f`, `t=t` and `t=s`) are off until the host
    /// permits them through ``KittyGraphicsConfiguration/localMediaPolicy``,
    /// which this property cannot express.
    @available(*, deprecated,
               message: "Use kittyGraphics.storageLimitBytes. Local transmission media need kittyGraphics.localMediaPolicy.")
    public var kittyImageCacheLimitBytes: Int {
        get { Int(kittyGraphics.storageLimitBytes) }
        set { kittyGraphics.storageLimitBytes = UInt32(clamping: max(0, newValue)) }
    }

    /// Compatibility initializer for hosts that set `kittyImageCacheLimitBytes`.
    @available(*, deprecated,
               message: "Use init(kittyGraphics:). Local transmission media need kittyGraphics.localMediaPolicy.")
    public init(cols: Int = Self.default.cols, rows: Int = Self.default.rows,
                convertEol: Bool = Self.default.convertEol,
                termName: String = Self.default.termName,
                cursorStyle: CursorStyle = Self.default.cursorStyle,
                screenReaderMode: Bool = Self.default.screenReaderMode,
                scrollback: Int = Self.default.scrollback,
                tabStopWidth: Int = Self.default.tabStopWidth,
                enableSixelReported: Bool = Self.default.enableSixelReported,
                kittyImageCacheLimitBytes: Int,
                ansi256PaletteStrategy: Ansi256PaletteStrategy = Self.default.ansi256PaletteStrategy,
                regionalIndicatorWidth: RegionalIndicatorWidth = Self.default.regionalIndicatorWidth,
                initialBidiState: BidiPresentationState = Self.default.initialBidiState,
                maximumBidiParagraphRows: Int = Self.default.maximumBidiParagraphRows,
                initialBidiArrowKeySwap: Bool = Self.default.initialBidiArrowKeySwap) {
        self.init(cols: cols, rows: rows, convertEol: convertEol, termName: termName,
                  cursorStyle: cursorStyle, screenReaderMode: screenReaderMode,
                  scrollback: scrollback, tabStopWidth: tabStopWidth,
                  enableSixelReported: enableSixelReported,
                  kittyGraphics: KittyGraphicsConfiguration(
                    storageLimitBytes: UInt32(clamping: max(0, kittyImageCacheLimitBytes))),
                  ansi256PaletteStrategy: ansi256PaletteStrategy,
                  regionalIndicatorWidth: regionalIndicatorWidth,
                  initialBidiState: initialBidiState,
                  maximumBidiParagraphRows: maximumBidiParagraphRows,
                  initialBidiArrowKeySwap: initialBidiArrowKeySwap)
    }
}
