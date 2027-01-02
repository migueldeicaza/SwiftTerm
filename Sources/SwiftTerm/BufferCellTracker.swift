//
//  BufferCellTracker.swift
//  SwiftTerm
//

/// Follows objects, for example images, that are at cells of a buffer while its rows change.
///
/// Absolute row numbers are not valid after a resize: reflow adds and removes rows, and rows
/// can leave the buffer at the top or at the bottom. Add the objects before the change, give
/// the tracker to ``Buffer/resize(newCols:newRows:tracker:)``, and get the new cells from
/// ``positions(in:)``. A change that does not reflow does not need to know the tracker.
final class BufferCellTracker {
    /// A cell of a row that is in the buffer. Reflow changes it when it moves the text.
    private struct Cell {
        var line: BufferLine
        var col: Int
        /// Reflow removed the row at the bottom of the buffer.
        var isRemovedAtBottom = false
    }

    private struct Object {
        let firstCell: Int
        /// The distance from `firstCell` to the first row of the object. It is not zero only
        /// for an object that starts outside the buffer.
        let rowOffset: Int
        /// The last row that the object covers. It finds an object whose first rows left the
        /// buffer at the top.
        let lastCell: Int
        let rowsAboveLast: Int
        let col: Int
    }

    private enum ProtectedAnchor {
        case object(Int)
        case cell(Int)
    }

    /// A vertical row span anchored to a tracked placement or virtual-parent placeholder
    /// cell. Used while shrinking a scrollback buffer so rows covered by images are not
    /// discarded as unused.
    private struct ProtectedSpan {
        let anchor: ProtectedAnchor
        let startOffset: Int
        let endOffset: Int
    }

    private var objects: [Object] = []
    private var cells: [Cell] = []
    private var cellsOfLine: [ObjectIdentifier: [Int]] = [:]
    private var protectedSpans: [ProtectedSpan] = []
    /// Maximum number of rows below an anchor cell that any protected span can reach.
    /// Bounds how far above `minRow` `maxProtectedRow` needs to inspect `buffer.lines`.
    private var maxProtectedUpwardReach: Int = 0

    /// Adds an object that covers `rowCount` rows from the absolute row `row`. The buffer must
    /// have lines. Returns the index of the added object.
    @discardableResult
    func addObject (row: Int, col: Int, rowCount: Int, in buffer: Buffer) -> Int
    {
        let bufferEnd = buffer.lines.count - 1
        let firstRow = min (max (row, 0), bufferEnd)
        let span = max (rowCount, 1)
        let end = row.addingReportingOverflow (span - 1)
        let lastRow = min (max (end.overflow ? Int.max : end.partialValue, firstRow), bufferEnd)
        let firstCell = addCell (line: buffer.lines [firstRow], col: row == firstRow ? col : 0)
        let lastCell = addCell (line: buffer.lines [lastRow], col: 0)
        let rowOffsetSub = row.subtractingReportingOverflow (firstRow)
        let rowOffset = rowOffsetSub.overflow ? Int.min : rowOffsetSub.partialValue
        let aboveSub = lastRow.subtractingReportingOverflow (row)
        let rowsAboveLast = aboveSub.overflow ? Int.max : aboveSub.partialValue
        let objectIndex = objects.count
        objects.append (Object (firstCell: firstCell, rowOffset: rowOffset,
                                lastCell: lastCell, rowsAboveLast: rowsAboveLast, col: col))
        return objectIndex
    }

    /// Tracks a single buffer cell (such as a virtual placement's placeholder origin) so
    /// protected spans anchored to it follow reflow.
    func addAnchorCell (row: Int, col: Int, in buffer: Buffer) -> Int
    {
        let bufferEnd = buffer.lines.count - 1
        let clampedRow = min (max (row, 0), bufferEnd)
        return addCell (line: buffer.lines [clampedRow], col: col)
    }

    /// Protects the vertical span `[offsetV, offsetV + rowCount)` relative to `objectIndex`.
    func protectSpan (forObject objectIndex: Int, offsetV: Int = 0, rowCount: Int)
    {
        let span = max (rowCount, 1)
        let endAdd = offsetV.addingReportingOverflow (span - 1)
        let endOffset = endAdd.overflow ? (offsetV >= 0 ? Int.max : Int.min) : endAdd.partialValue
        protectedSpans.append (ProtectedSpan (anchor: .object (objectIndex),
                                              startOffset: offsetV,
                                              endOffset: endOffset))
        let object = objects [objectIndex]
        let firstReachAdd = object.rowOffset.addingReportingOverflow (endOffset)
        let firstReach = firstReachAdd.overflow
            ? (endOffset >= 0 ? Int.max : 0)
            : max (0, firstReachAdd.partialValue)
        let lastReachSub = endOffset.subtractingReportingOverflow (object.rowsAboveLast)
        let lastReach = lastReachSub.overflow
            ? (endOffset >= 0 ? Int.max : 0)
            : max (0, lastReachSub.partialValue)
        maxProtectedUpwardReach = max (maxProtectedUpwardReach, max (firstReach, lastReach))
    }

    /// Protects the vertical span `[offsetV, offsetV + rowCount)` relative to `cellIndex`.
    func protectSpan (forCell cellIndex: Int, offsetV: Int, rowCount: Int)
    {
        let span = max (rowCount, 1)
        let endAdd = offsetV.addingReportingOverflow (span - 1)
        let endOffset = endAdd.overflow ? (offsetV >= 0 ? Int.max : Int.min) : endAdd.partialValue
        protectedSpans.append (ProtectedSpan (anchor: .cell (cellIndex),
                                              startOffset: offsetV,
                                              endOffset: endOffset))
        if endOffset > maxProtectedUpwardReach {
            maxProtectedUpwardReach = endOffset
        }
    }

    /// Returns the highest row index in `minRow ..< buffer.lines.count` covered by any
    /// protected span, or `nil` if no protected span reaches `minRow`.
    ///
    /// Scans only the rows that can possibly anchor a span reaching `minRow`, avoiding a
    /// full scrollback scan per placement.
    func maxProtectedRow (in buffer: Buffer, minRow: Int) -> Int?
    {
        guard !protectedSpans.isEmpty, buffer.lines.count > 0, minRow < buffer.lines.count else {
            return nil
        }
        let upperBound = buffer.lines.count - 1
        let clampedMinRow = max (0, minRow)
        let scanStart: Int
        if maxProtectedUpwardReach >= clampedMinRow {
            scanStart = 0
        } else {
            scanStart = clampedMinRow - maxProtectedUpwardReach
        }

        // Collect only the line identities referenced by protected spans so `rowOfLine`
        // stays O(placements) even when a placement has a large vertical offset.
        var targetLines = Set<ObjectIdentifier> ()
        targetLines.reserveCapacity (protectedSpans.count)
        for span in protectedSpans {
            switch span.anchor {
            case .object (let objectIndex):
                let object = objects [objectIndex]
                let first = cells [object.firstCell]
                if !first.isRemovedAtBottom {
                    targetLines.insert (ObjectIdentifier (first.line))
                    if object.rowsAboveLast > 0 {
                        targetLines.insert (ObjectIdentifier (cells [object.lastCell].line))
                    }
                }
            case .cell (let cellIndex):
                let cell = cells [cellIndex]
                if !cell.isRemovedAtBottom {
                    targetLines.insert (ObjectIdentifier (cell.line))
                }
            }
        }
        guard !targetLines.isEmpty else { return nil }

        var rowOfLine: [ObjectIdentifier: Int] = [:]
        rowOfLine.reserveCapacity (targetLines.count)
        for row in stride (from: upperBound, through: scanStart, by: -1) {
            let id = ObjectIdentifier (buffer.lines [row])
            if targetLines.contains (id) {
                rowOfLine [id] = row
                if rowOfLine.count == targetLines.count {
                    break
                }
            }
        }
        guard !rowOfLine.isEmpty else { return nil }

        var highest: Int? = nil
        for span in protectedSpans {
            let anchorRow: Int
            switch span.anchor {
            case .object (let objectIndex):
                let object = objects [objectIndex]
                let first = cells [object.firstCell]
                if !first.isRemovedAtBottom, let row = rowOfLine [ObjectIdentifier (first.line)] {
                    let added = row.addingReportingOverflow (object.rowOffset)
                    anchorRow = added.overflow ? (object.rowOffset >= 0 ? Int.max : Int.min) : added.partialValue
                } else if !first.isRemovedAtBottom, object.rowsAboveLast > 0,
                          let lastRow = rowOfLine [ObjectIdentifier (cells [object.lastCell].line)] {
                    let sub = lastRow.subtractingReportingOverflow (object.rowsAboveLast)
                    anchorRow = min (sub.overflow ? Int.min : sub.partialValue, -1)
                } else {
                    continue
                }
            case .cell (let cellIndex):
                let cell = cells [cellIndex]
                guard !cell.isRemovedAtBottom, let row = rowOfLine [ObjectIdentifier (cell.line)] else {
                    continue
                }
                anchorRow = row
            }

            let startAdd = anchorRow.addingReportingOverflow (span.startOffset)
            let startRow = startAdd.overflow ? (span.startOffset >= 0 ? Int.max : Int.min) : startAdd.partialValue
            if startRow > upperBound {
                continue
            }
            let endAdd = anchorRow.addingReportingOverflow (span.endOffset)
            let endRow = endAdd.overflow ? (span.endOffset >= 0 ? Int.max : Int.min) : endAdd.partialValue
            if endRow < clampedMinRow {
                continue
            }
            let clampedEnd = min (endRow, upperBound)
            if let existing = highest {
                if clampedEnd > existing {
                    highest = clampedEnd
                }
            } else {
                highest = clampedEnd
            }
        }
        return highest
    }

    private func addCell (line: BufferLine, col: Int) -> Int
    {
        cells.append (Cell (line: line, col: col))
        cellsOfLine [ObjectIdentifier (line), default: []].append (cells.count - 1)
        return cells.count - 1
    }

    /// Returns the cell of each object, in the order of the calls to `addObject`, or `nil` for
    /// an object whose rows left the buffer.
    func positions (in buffer: Buffer) -> [(row: Int, col: Int)?]
    {
        var rowOfCell = [Int?] (repeating: nil, count: cells.count)
        for row in 0..<buffer.lines.count {
            for cell in cellsOfLine [ObjectIdentifier (buffer.lines [row])] ?? [] {
                rowOfCell [cell] = row
            }
        }
        return objects.map { object in
            let first = cells [object.firstCell]
            if let row = rowOfCell [object.firstCell] {
                return (row + object.rowOffset, object.rowOffset == 0 ? first.col : object.col)
            }
            // The first row left the buffer. If it left at the top, the object can still cover
            // rows of the buffer, but it starts above them.
            guard !first.isRemovedAtBottom, object.rowsAboveLast > 0,
                  let lastRow = rowOfCell [object.lastCell] else {
                return nil
            }
            return (min (lastRow - object.rowsAboveLast, -1), object.col)
        }
    }

    // MARK: Reflow

    /// The offset of a cell in the text of a wrapped line.
    struct TextOffset {
        fileprivate let cell: Int
        fileprivate let offset: Int
    }

    /// Returns the text offsets of the cells in `rows`, which are the rows of one wrapped line.
    /// Call this before reflow moves the text. `length` returns the cells of text in a row.
    func textOffsets (in rows: [BufferLine], length: (Int) -> Int) -> [TextOffset]
    {
        var result: [TextOffset] = []
        var start = 0
        for (index, row) in rows.enumerated () {
            let rowLength = length (index)
            for cell in cellsOfLine [ObjectIdentifier (row)] ?? [] {
                // A cell to the right of the text keeps its distance from the end of the text.
                // Only the last row has such cells. A cell past the end of another row is one
                // that a narrower screen cut off.
                let col = cells [cell].col
                result.append (TextOffset (
                    cell: cell, offset: start + (index == rows.count - 1 ? col : min (col, rowLength))))
            }
            start += rowLength
        }
        return result
    }

    /// Moves cells to the rows that got their text. `lengths` has the cells of text in each row.
    ///
    /// The new column can be past the right edge, for a cell to the right of the text. A line
    /// that reflow does not change also keeps such a cell, and a wider screen shows it again.
    func move (_ offsets: [TextOffset], to rows: [BufferLine], lengths: [Int])
    {
        let lastRow = min (rows.count, lengths.count) - 1
        guard lastRow >= 0 else { return }
        for item in offsets {
            var row = 0
            var col = item.offset
            while row < lastRow && col >= lengths [row] {
                col -= lengths [row]
                row += 1
            }
            cellsOfLine [ObjectIdentifier (cells [item.cell].line)]?.removeAll { $0 == item.cell }
            cells [item.cell].line = rows [row]
            cells [item.cell].col = col
            cellsOfLine [ObjectIdentifier (rows [row]), default: []].append (item.cell)
        }
    }

    /// Reflow removed `line` at the bottom of the buffer. The rows that it made from the same
    /// wrapped line can stay, so the other cells of an object do not show this.
    func lineRemovedAtBottom (_ line: BufferLine)
    {
        for cell in cellsOfLine [ObjectIdentifier (line)] ?? [] {
            cells [cell].isRemovedAtBottom = true
        }
    }
}
