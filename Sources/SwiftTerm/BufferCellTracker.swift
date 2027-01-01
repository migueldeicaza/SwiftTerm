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

    private var objects: [Object] = []
    private var cells: [Cell] = []
    private var cellsOfLine: [ObjectIdentifier: [Int]] = [:]

    /// Adds an object that covers `rowCount` rows from the absolute row `row`. The buffer must
    /// have lines.
    func addObject (row: Int, col: Int, rowCount: Int, in buffer: Buffer)
    {
        let bufferEnd = buffer.lines.count - 1
        let firstRow = min (max (row, 0), bufferEnd)
        let end = row.addingReportingOverflow (max (rowCount, 1) - 1)
        let lastRow = min (max (end.overflow ? Int.max : end.partialValue, firstRow), bufferEnd)
        let firstCell = addCell (line: buffer.lines [firstRow], col: row == firstRow ? col : 0)
        let lastCell = addCell (line: buffer.lines [lastRow], col: 0)
        objects.append (Object (firstCell: firstCell, rowOffset: row - firstRow,
                                lastCell: lastCell, rowsAboveLast: lastRow - row, col: col))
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
