//
//  TerminalExternalFrame.swift
//  SwiftTerm
//
//  The input of `TerminalRenderView`: terminal state that comes from a
//  source other than a local `Terminal`, for example a terminal that runs in
//  another process or on another machine.
//

#if !SWIFTTERM_EMBEDDED
#if os(macOS) || os(iOS) || os(visionOS)
import Foundation
import CoreGraphics

/// A selection in the line numbering of a `TerminalExternalFrame`.
public struct TerminalExternalSelection: Equatable, Sendable {
    /// The anchor of the selection.
    public var start: Position
    /// The end of the selection. As with `SelectionService`, the highlight
    /// stops before this column, except that an end in the last column
    /// includes that column.
    public var end: Position

    /// Creates a selection from `start` to `end`, in the line numbering of
    /// the frame.
    public init (start: Position, end: Position) {
        self.start = start
        self.end = end
    }
}

/// A highlighted link span on one line, using the same line numbering as
/// `TerminalExternalFrame.topLine`.
public struct TerminalExternalLinkRange: Equatable, Sendable {
    /// The line number in the numbering of the frame.
    public var line: Int
    /// The half-open logical column range on `line` (the columns in the line's
    /// cells, not visual columns; convert pointer hits with
    /// ``TerminalRenderView/logicalColumn(forVisualColumn:row:)``).
    public var range: Range<Int>

    /// Creates a link highlight span on `line` covering logical columns `range`.
    public init (line: Int, range: Range<Int>) {
        self.line = line
        self.range = range
    }
}

/// One slice of an inline image (Sixel or iTerm2 `File=`) on one line, as
/// `TerminalView` attaches them: the slice is drawn at `column`, from the top
/// of the row, at `size`.
///
/// Keep the same object while the slice does not change: the renderers cache
/// their textures by image identity.
public final class TerminalExternalImage: @unchecked Sendable {
    /// The image of this slice: the part of the full image on this line.
    public let image: TTImage
    /// The column where the slice starts.
    public let column: Int
    /// The size of the slice, in points. The renderers draw the slice at this
    /// size. It can have a fraction: 41 device pixels are 20.5 points on a
    /// display with two pixels per point.
    public let size: CGSize
    /// The width of the slice, rounded to whole points. Use ``size`` for the
    /// exact width.
    public let width: Int
    /// The height of the slice, rounded to whole points. Use ``size`` for the
    /// exact height.
    public let height: Int
    /// Cached upright CGImage extracted once at initialization so per-frame
    /// snapshots do not reconvert `TTImage` on every frame.
    let cgImage: CGImage?

    /// Creates the slice of an image on one line, with its exact size in
    /// points. To draw each image pixel on one device pixel, divide the size
    /// of the slice in device pixels by the scale of the display.
    public init (image: TTImage, column: Int, size: CGSize) {
        self.image = image
        self.column = column
        self.size = size
        // Zero when the value is not finite or does not fit in an `Int`.
        self.width = Int(exactly: size.width.rounded()) ?? 0
        self.height = Int(exactly: size.height.rounded()) ?? 0
        self.cgImage = TerminalView.cgImage(from: image)
    }

    /// Creates the slice of an image on one line, with a size in whole points.
    /// Use ``init(image:column:size:)`` when the size has a fraction.
    public convenience init (image: TTImage, column: Int, width: Int, height: Int) {
        self.init(image: image, column: column, size: CGSize(width: width, height: height))
    }
}

/// The state of one frame.
///
/// Line numbers can use any increasing numbering (for example absolute line
/// numbers that never repeat). `topLine`, the cursor and the selection use
/// the same numbering.
public struct TerminalExternalFrame: Sendable {
    /// The number of columns of the grid.
    public var columns: Int
    /// The number of visible rows.
    public var rows: Int
    /// The line number of the first visible row.
    public var topLine: Int
    /// The line number of the cursor. A cursor outside the visible rows is
    /// not drawn.
    public var cursorLine: Int
    /// The column of the cursor.
    public var cursorColumn: Int
    /// Whether the program shows the cursor (DECTCEM).
    public var cursorVisible: Bool
    /// The shape of the cursor and whether it blinks.
    public var cursorStyle: CursorStyle
    /// Whether the terminal shows its alternate screen.
    public var isAlternateBuffer: Bool
    /// The 256-color palette. Build it with `makePalette` from the theme.
    public var palette: [Color]
    /// The selected text, or nil when there is no selection.
    public var selection: TerminalExternalSelection?
    /// The terminal's `maximumBidiParagraphRows`: a wrapped paragraph with
    /// more rows is drawn without bidi reordering, as in a local terminal.
    public var maximumBidiParagraphRows: Int = TerminalOptions.default.maximumBidiParagraphRows
    /// Inline image slices (Sixel and iTerm2) by line number. Only the lines
    /// that the view shows are read.
    public var images: [Int: [TerminalExternalImage]] = [:]
    /// Kitty graphics, as `Terminal.kittyGraphicsRenderSnapshot()` returns
    /// them, with placement rows relative to `topLine`. Images that the
    /// placements use but that are missing from `imagesById` are not drawn.
    public var kitty: KittyGraphicsRenderSnapshot?

    /// Creates a frame. ``images``, ``kitty`` and
    /// ``maximumBidiParagraphRows`` keep their default values.
    public init (columns: Int, rows: Int, topLine: Int, cursorLine: Int, cursorColumn: Int,
                 cursorVisible: Bool, cursorStyle: CursorStyle, isAlternateBuffer: Bool,
                 palette: [Color], selection: TerminalExternalSelection? = nil)
    {
        self.columns = columns
        self.rows = rows
        self.topLine = topLine
        self.cursorLine = cursorLine
        self.cursorColumn = cursorColumn
        self.cursorVisible = cursorVisible
        self.cursorStyle = cursorStyle
        self.isAlternateBuffer = isAlternateBuffer
        self.palette = palette
        self.selection = selection
    }

    /// Builds the 256-color palette from the 16 ANSI colors, as a local
    /// `Terminal` does with `installPalette`. The defaults match a `Terminal`
    /// created with `TerminalOptions.default`.
    public static func makePalette (ansiColors: [Color]? = nil,
                                    strategy: Ansi256PaletteStrategy = TerminalOptions.default.ansi256PaletteStrategy,
                                    foreground: Color? = nil,
                                    background: Color? = nil) -> [Color]
    {
        let initial = ansiColors?.count == 16 ? ansiColors! : Color.terminalAppColors
        return Color.setupDefaultAnsiColors(initialColors: initial, strategy: strategy,
                                            backgroundColor: background,
                                            foregroundColor: foreground)
    }
}

/// Provides frames to a `TerminalRenderView`.
@MainActor
public protocol TerminalExternalFrameSource: AnyObject {
    /// Called on the main thread once for each frame that the view draws.
    ///
    /// Call `body` once with the frame, the store that owns the lines, and a
    /// function that returns the line for a line number, or nil when the
    /// line is not available (it then draws blank). Hold the lock that
    /// protects the store and its lines while `body` runs.
    ///
    /// The view also asks for lines just outside the visible rows: bidi
    /// layout needs the whole soft-wrapped paragraph of each visible row.
    /// Return nil for lines that the source does not have; the paragraph
    /// then starts or ends at the last line it has.
    func withFrame (_ body: (TerminalExternalFrame, TerminalRowStore, (Int) -> BufferLine?) -> Void)
}

#endif
#endif // !SWIFTTERM_EMBEDDED
