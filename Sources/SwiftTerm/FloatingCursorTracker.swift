//
//  FloatingCursorTracker.swift
//  SwiftTerm
//
//  Platform-independent movement accumulation for the iOS floating cursor
//  (spacebar software trackpad) and held-button pointer drag motion filtering.
//

#if !SWIFTTERM_EMBEDDED
import Foundation

/// Tracks software-trackpad (floating cursor) drags on iOS and translates
/// pointer deltas into discrete horizontal and vertical cursor-key steps.
///
/// Horizontal and vertical travel are accumulated independently so diagonal
/// drags preserve both axes' remainders, while strongly single-axis drags
/// suppress minor cross-axis thumb wobble (preventing accidental Up/Down
/// shell-history jumps while scrubbing horizontally).
struct FloatingCursorTracker: Equatable {
    struct Steps: Equatable {
        /// Positive moves right, negative moves left.
        let horizontal: Int
        /// Positive moves down, negative moves up.
        let vertical: Int

        static let zero = Steps(horizontal: 0, vertical: 0)
    }

    static let defaultHorizontalStep: Double = 6.0
    static let defaultVerticalStep: Double = 14.0
    static let maxStepsPerUpdate: Int = 8
    /// When movement along one axis is at least this multiple of the other axis
    /// and the minor-axis delta is below half a step, the minor-axis jitter is
    /// not accumulated.
    static let axisDominanceRatio: Double = 2.0

    private(set) var isActive: Bool = false
    private(set) var movedVertically: Bool = false
    private var lastX: Double = 0
    private var lastY: Double = 0
    private var remainderX: Double = 0
    private var remainderY: Double = 0
    private var netX: Double = 0
    private var maxAbsNetX: Double = 0
    private var netY: Double = 0

    mutating func begin(x: Double, y: Double) {
        guard x.isFinite, y.isFinite else {
            end()
            return
        }
        isActive = true
        movedVertically = false
        lastX = x
        lastY = y
        remainderX = 0
        remainderY = 0
        netX = 0
        maxAbsNetX = 0
        netY = 0
    }

    mutating func update(
        x: Double,
        y: Double,
        horizontalStep: Double = Self.defaultHorizontalStep,
        verticalStep: Double = Self.defaultVerticalStep,
        requireVerticalDominance: Bool = true
    ) -> Steps {
        guard isActive,
              x.isFinite, y.isFinite,
              horizontalStep.isFinite, horizontalStep > 0,
              verticalStep.isFinite, verticalStep > 0 else {
            return .zero
        }

        let dx = x - lastX
        let dy = y - lastY
        lastX = x
        lastY = y

        let absDx = abs(dx)
        let absDy = abs(dy)
        netX += dx
        maxAbsNetX = max(maxAbsNetX, abs(netX))
        netY += dy

        let suppressY = absDx >= absDy * Self.axisDominanceRatio && absDy < verticalStep * 0.5
        let suppressX = absDy >= absDx * Self.axisDominanceRatio && absDx < horizontalStep * 0.5
        let verticalAllowed = !requireVerticalDominance
            || movedVertically
            || abs(netY) >= maxAbsNetX * Self.axisDominanceRatio

        if !suppressX {
            if (dx > 0 && remainderX < 0) || (dx < 0 && remainderX > 0) {
                remainderX = 0
            }
            remainderX += dx
        }

        if !verticalAllowed {
            remainderY = 0
        } else if !suppressY {
            if (dy > 0 && remainderY < 0) || (dy < 0 && remainderY > 0) {
                remainderY = 0
            }
            remainderY += dy
        }

        let rawHorizontal = Int(remainderX / horizontalStep)
        let horizontal = max(-Self.maxStepsPerUpdate, min(Self.maxStepsPerUpdate, rawHorizontal))
        if rawHorizontal != 0 {
            if abs(rawHorizontal) > Self.maxStepsPerUpdate {
                remainderX = 0
            } else {
                remainderX -= Double(horizontal) * horizontalStep
            }
        }

        let rawVertical = verticalAllowed ? Int(remainderY / verticalStep) : 0
        let vertical = max(-Self.maxStepsPerUpdate, min(Self.maxStepsPerUpdate, rawVertical))
        if rawVertical != 0 {
            if abs(rawVertical) > Self.maxStepsPerUpdate {
                remainderY = 0
            } else {
                remainderY -= Double(vertical) * verticalStep
            }
            movedVertically = true
        }

        // Clear accumulated drift on the inactive axis so scrubbing horizontally
        // across a shell prompt never builds up vertical drift into Up/Down
        // history navigation (and vice versa).
        if horizontal != 0 && vertical == 0 {
            remainderY = 0
        } else if vertical != 0 && horizontal == 0 {
            remainderX = 0
        }

        return Steps(horizontal: horizontal, vertical: vertical)
    }

    mutating func end() {
        isActive = false
        movedVertically = false
        lastX = 0
        lastY = 0
        remainderX = 0
        remainderY = 0
        netX = 0
        maxAbsNetX = 0
        netY = 0
    }
}

/// Deduplicates held-button drag motion reports by grid cell (or by device
/// pixel when SGR pixel reporting is active).
struct PointerDragMotionFilter: Equatable {
    private(set) var lastCell: Position?
    private(set) var lastPixels: Position?

    mutating func reset() {
        lastCell = nil
        lastPixels = nil
    }

    mutating func recordPress(cell: Position, pixels: Position) {
        lastCell = cell
        lastPixels = pixels
    }

    /// Returns true if the move changed the reported coordinate and updates
    /// the last-reported position.
    mutating func shouldReportMove(cell: Position, pixels: Position, isPixelProtocol: Bool) -> Bool {
        if isPixelProtocol {
            if lastPixels == pixels {
                return false
            }
        } else {
            if lastCell == cell {
                return false
            }
        }
        lastCell = cell
        lastPixels = pixels
        return true
    }
}
#endif // !SWIFTTERM_EMBEDDED
