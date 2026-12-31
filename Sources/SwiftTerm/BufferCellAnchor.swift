//
//  BufferCellAnchor.swift
//  SwiftTerm
//

#if !SWIFTTERM_EMBEDDED
/// A cell that stays with its text while the rows of a buffer change.
///
/// Absolute row numbers are not valid after a resize: reflow adds and removes rows, and rows
/// can leave the buffer at the top or at the bottom. Make an anchor before the change with
/// ``Buffer/makeCellAnchor(row:col:rowCount:reflowingTo:)`` and find its new cell after the
/// change with ``Buffer/resolveCellAnchors(_:)``.
struct BufferCellAnchor {
    enum Position {
        /// A cell of a row that reflow does not change. `rowOffset` is not zero only for a
        /// row outside the lines that the buffer holds.
        case row(line: BufferLine, rowOffset: Int, col: Int)
        /// A cell offset in the text of a wrapped line that starts at `firstLine`. Reflow
        /// keeps the first line object of each wrapped line.
        ///
        /// `nextLine` is the row after the wrapped line, and `cellsToEnd` is the distance from
        /// the cell to the end of the text. They find the cell when only the start of the
        /// wrapped line left the buffer.
        case text(firstLine: BufferLine, offset: Int, nextLine: BufferLine?, cellsToEnd: Int)
    }

    let position: Position
    /// The last row that the object at this cell covers. It finds an object whose first rows
    /// left the buffer at the top.
    let lastLine: BufferLine
    /// The distance from `lastLine` up to the row of the cell.
    let rowsAboveLastLine: Int
    let col: Int
}

extension Buffer {
    /// - Parameters:
    ///   - row: The absolute row of the cell.
    ///   - rowCount: The number of rows of the object at this cell.
    ///   - newCols: The width of the resize that follows, or `nil` if no reflow follows.
    /// - Returns: `nil` if the buffer has no lines.
    func makeCellAnchor (row: Int, col: Int, rowCount: Int, reflowingTo newCols: Int?) -> BufferCellAnchor?
    {
        guard lines.count > 0 else { return nil }
        let rowInBuffer = min (max (row, 0), lines.count - 1)
        let end = row.addingReportingOverflow (max (rowCount, 1) - 1)
        let lastRow = min (max (end.overflow ? Int.max : end.partialValue, rowInBuffer), lines.count - 1)
        var position = BufferCellAnchor.Position.row (
            line: lines [rowInBuffer], rowOffset: row - rowInBuffer, col: col)
        if let newCols, row == rowInBuffer,
           let text = reflowedTextPosition (row: row, col: col, newCols: newCols) {
            position = text
        }
        return BufferCellAnchor (position: position, lastLine: lines [lastRow],
                                 rowsAboveLastLine: lastRow - row, col: col)
    }

    /// Returns the position of the cell in the text of its wrapped line, or `nil` if a resize
    /// to `newCols` does not reflow this line.
    private func reflowedTextPosition (row: Int, col: Int, newCols: Int) -> BufferCellAnchor.Position?
    {
        guard isReflowEnabled, newCols != cols else { return nil }
        var firstRow = row
        while firstRow > 0 && lines [firstRow].isWrapped {
            firstRow -= 1
        }
        var lastRow = row
        while lastRow + 1 < lines.count && lines [lastRow + 1].isWrapped {
            lastRow += 1
        }
        // Reflow does not change the line with the cursor.
        if (firstRow...lastRow).contains (yBase + y) {
            return nil
        }
        if firstRow == lastRow && (newCols > cols || lines [row].getTrimmedLength () <= newCols) {
            return nil
        }
        var offset = col
        var length = 0
        for current in firstRow...lastRow {
            if current == row {
                offset += length
            }
            length += wrappedRowLength (current)
        }
        return .text (firstLine: lines [firstRow], offset: offset,
                      nextLine: lastRow + 1 < lines.count ? lines [lastRow + 1] : nil,
                      cellsToEnd: length - offset)
    }

    /// Returns the new cell of each anchor, or `nil` for an anchor whose row left the buffer.
    func resolveCellAnchors (_ anchors: [BufferCellAnchor]) -> [(row: Int, col: Int)?]
    {
        var rowOfLine: [ObjectIdentifier: Int] = [:]
        for anchor in anchors {
            rowOfLine [ObjectIdentifier (anchor.lastLine)] = -1
            switch anchor.position {
            case .row (let line, _, _):
                rowOfLine [ObjectIdentifier (line)] = -1
            case .text (let firstLine, _, let nextLine, _):
                rowOfLine [ObjectIdentifier (firstLine)] = -1
                if let nextLine {
                    rowOfLine [ObjectIdentifier (nextLine)] = -1
                }
            }
        }
        for row in 0..<lines.count {
            let id = ObjectIdentifier (lines [row])
            if rowOfLine [id] != nil {
                rowOfLine [id] = row
            }
        }
        func currentRow (_ line: BufferLine) -> Int? {
            guard let row = rowOfLine [ObjectIdentifier (line)], row >= 0 else { return nil }
            return row
        }
        return anchors.map { anchor in
            switch anchor.position {
            case .row (let line, let rowOffset, let col):
                if let row = currentRow (line) {
                    return (row + rowOffset, col)
                }
            case .text (let firstLine, let offset, let nextLine, let cellsToEnd):
                if let row = currentRow (firstLine) {
                    return cell (textOffset: offset, firstRow: row)
                }
                if let nextLine, let nextRow = currentRow (nextLine),
                   let cell = cell (cellsToEnd: cellsToEnd, nextRow: nextRow) {
                    return cell
                }
            }
            // The first rows left the buffer at the top, but the last row did not. A
            // continuation row can have other text now, so it does not give a position.
            guard let lastRow = currentRow (anchor.lastLine), !anchor.lastLine.isWrapped else {
                return nil
            }
            return (lastRow - anchor.rowsAboveLastLine, anchor.col)
        }
    }

    /// Finds the cell at `textOffset` in the wrapped line that starts at `firstRow`.
    private func cell (textOffset: Int, firstRow: Int) -> (row: Int, col: Int)
    {
        var row = firstRow
        var col = textOffset
        while row + 1 < lines.count && lines [row + 1].isWrapped {
            let length = wrappedRowLength (row)
            if col < length {
                break
            }
            col -= length
            row += 1
        }
        return (row, min (col, cols - 1))
    }

    /// Finds the cell at `cellsToEnd` before the end of the wrapped line that ends above
    /// `nextRow`, or returns `nil` if this cell is not in the buffer.
    private func cell (cellsToEnd: Int, nextRow: Int) -> (row: Int, col: Int)?
    {
        var row = nextRow - 1
        var remaining = cellsToEnd
        while row >= 0 {
            let length = wrappedRowLength (row)
            if remaining <= length {
                return (row, min (length - remaining, cols - 1))
            }
            guard lines [row].isWrapped else { break }
            remaining -= length
            row -= 1
        }
        return nil
    }

    /// The number of cells of text in a row, as reflow counts them.
    private func wrappedRowLength (_ row: Int) -> Int
    {
        let nextLine = row + 1 < lines.count && lines [row + 1].isWrapped ? lines [row + 1] : nil
        return getWrappedLineTrimmedLength (lines [row], nextLine, cols)
    }
}
#endif
