//
//  KittyVirtualParentTests.swift
//
import Foundation
import Testing

@testable import SwiftTerm

#if os(macOS) || os(Linux)
/// A relative placement whose parent is virtual gets its position from the visible
/// placeholder cells of the parent (issue 975).
final class KittyVirtualParentTests {
    private let placeholder = "\u{1b}[38;5;1m\u{10EEEE}\u{0305}\u{0305}\u{1b}[39m"

    /// Image 1 has a virtual placement (`p=1`). Image 2 is 3 columns to the right of it.
    private func makeTerminal(cols: Int = 20, rows: Int = 10, scrollback: Int = 100) -> HeadlessTerminal {
        let h = HeadlessTerminal(queue: SwiftTermTestSupport.queue,
                                 options: TerminalOptions(cols: cols, rows: rows, scrollback: scrollback)) { _ in }
        h.terminal.feed(text: "\u{1b}_Ga=t,f=24,s=1,v=1,i=1,q=2;/wAA\u{1b}\\")
        h.terminal.feed(text: "\u{1b}_Ga=p,U=1,i=1,p=1,c=1,r=1,q=2\u{1b}\\")
        h.terminal.feed(text: "\u{1b}_Ga=T,f=24,s=1,v=1,i=2,p=1,P=1,Q=1,H=3,c=1,r=1,C=1,q=2;AAD/\u{1b}\\")
        return h
    }

    /// The screen row and column of `imageId`, or nil if the snapshot does not have it.
    private func placementPosition(_ t: Terminal, imageId: UInt32 = 2) -> [Int]? {
        t.kittyGraphicsRenderSnapshot().placements.first { $0.imageId == imageId }
            .map { [$0.geometry.row, $0.geometry.column] }
    }

    @Test func placeholderAwayFromCreationCell() {
        let h = makeTerminal()
        h.terminal.feed(text: "\u{1b}[6;5H" + placeholder)
        #expect(placementPosition(h.terminal) == [5, 7])
    }

    @Test func placeholderWrittenAtNewCell() {
        let h = makeTerminal()
        h.terminal.feed(text: "\u{1b}[6;5H" + placeholder + "\u{1b}[6;5H \u{1b}[8;2H" + placeholder)
        #expect(placementPosition(h.terminal) == [7, 4])
    }

    @Test(arguments: ["\u{1b}[4S", "\u{1b}[10;1H\n\n\n\n", "\u{1b}[3;1H\u{1b}[4M"], [false, true])
    func scrollRegionUp(sequence: String, alternate: Bool) {
        let h = HeadlessTerminal(queue: SwiftTermTestSupport.queue,
                                 options: TerminalOptions(cols: 20, rows: 10, scrollback: 100)) { _ in }
        let t = h.terminal!
        if alternate { t.feed(text: "\u{1b}[?1049h") }
        t.feed(text: "\u{1b}[2;10r\u{1b}[9;1H")
        t.feed(text: "\u{1b}_Ga=t,f=24,s=1,v=1,i=1,q=2;/wAA\u{1b}\\\u{1b}_Ga=p,U=1,i=1,p=1,c=1,r=1,q=2\u{1b}\\")
        t.feed(text: "\u{1b}_Ga=T,f=24,s=1,v=1,i=2,p=1,P=1,Q=1,H=3,c=1,r=1,C=1,q=2;AAD/\u{1b}\\" + placeholder)
        #expect(placementPosition(t) == [8, 3])
        t.feed(text: sequence)
        #expect(placementPosition(t) == [4, 3])
        t.feed(text: "\u{1b}[1;1H")
        t.resize(cols: 20, rows: 7)
        #expect(placementPosition(t) == [4, 3])
    }

    @Test(arguments: ["\u{1b}[1T", "\u{1b}[2;1H\u{1b}M", "\u{1b}[2;1H\u{1b}[1L"], [false, true])
    func scrollRegionDown(sequence: String, alternate: Bool) {
        let h = HeadlessTerminal(queue: SwiftTermTestSupport.queue,
                                 options: TerminalOptions(cols: 20, rows: 10, scrollback: 100)) { _ in }
        let t = h.terminal!
        if alternate { t.feed(text: "\u{1b}[?1049h") }
        t.feed(text: "\u{1b}[2;10r\u{1b}[9;1H")
        t.feed(text: "\u{1b}_Ga=t,f=24,s=1,v=1,i=1,q=2;/wAA\u{1b}\\\u{1b}_Ga=p,U=1,i=1,p=1,c=1,r=1,q=2\u{1b}\\")
        t.feed(text: "\u{1b}_Ga=T,f=24,s=1,v=1,i=2,p=1,P=1,Q=1,H=3,c=1,r=1,C=1,q=2;AAD/\u{1b}\\" + placeholder)
        #expect(placementPosition(t) == [8, 3])
        t.feed(text: sequence)
        #expect(placementPosition(t) == [9, 3])
    }

    /// A program writes its status line again below each line of output. The creation cell
    /// leaves the scrollback, but the placeholder stays on the screen.
    @Test func childStaysWhenCreationCellLeavesScrollback() {
        let h = makeTerminal(scrollback: 5)
        for line in 0..<40 { h.terminal.feed(text: "\r\u{1b}[Kline \(line)\r\n" + placeholder) }
        #expect(placementPosition(h.terminal) == [9, 3])
    }

    /// The child is not drawn without a visible placeholder, but it comes back with it.
    @Test func childComesBackWithPlaceholder() {
        let h = makeTerminal()
        #expect(placementPosition(h.terminal) == nil)
        h.terminal.feed(text: "\u{1b}[6;5H" + placeholder)
        #expect(placementPosition(h.terminal) == [5, 7])
        h.terminal.feed(text: "\u{1b}[6;5H ")
        #expect(placementPosition(h.terminal) == nil)
        h.terminal.feed(text: "\u{1b}[2;1H" + placeholder)
        #expect(placementPosition(h.terminal) == [1, 3])
    }

    /// The origin is the smallest row and the smallest column, also if they are in two cells.
    @Test func originIsTopLeftOfAllPlaceholders() {
        let h = makeTerminal()
        h.terminal.feed(text: "\u{1b}[3;9H" + placeholder + "\u{1b}[6;5H" + placeholder)
        #expect(placementPosition(h.terminal) == [2, 7])
    }

    /// Renderers cache rows by the generation and Core Graphics repaints `updateRange`.
    /// Moving a child updates both so rows whose text did not change are redrawn.
    @Test func movedChildChangesGenerationAndMarksFullScreen() {
        let h = makeTerminal()
        let t = h.terminal!
        t.feed(text: "\u{1b}[6;5H" + placeholder)
        let before = t.kittyGraphicsRenderSnapshot().storageGeneration
        t.clearUpdateRange()
        t.feed(text: "\u{1b}[6;5H \u{1b}[8;2H" + placeholder)
        #expect(t.getUpdateRange().map { [$0.startY, $0.endY] } == [5, 7])
        let after = t.kittyGraphicsRenderSnapshot().storageGeneration
        #expect(after != before)
        let full = t.getUpdateRange()
        #expect(full != nil)
        #expect(full.map { $0.startY == 0 && $0.endY >= t.rows - 1 } == true)
    }

    /// Reflow moves the placeholder cells, and the child follows them across narrower and wider resizes.
    @Test func childFollowsPlaceholderThroughReflow() {
        let h = makeTerminal(cols: 20, rows: 10, scrollback: 100)
        let t = h.terminal!
        t.feed(text: String(repeating: "x", count: 25) + placeholder + "end\r\n")
        func placeholderCell() -> [Int]? {
            for row in 0..<t.buffer.lines.count {
                let line = t.buffer.lines[row]
                for col in 0..<min(t.cols, line.count) {
                    if line.packedView(at: col).code == Int32(KittyPlaceholder.baseScalar) {
                        return [row - t.buffer.yDisp, col]
                    }
                }
            }
            return nil
        }

        let initial = placeholderCell()
        #expect(initial == [1, 5])
        #expect(placementPosition(t) == [1, 8])

        t.resize(cols: 10, rows: 10)
        let narrow = placeholderCell()
        #expect(narrow == [2, 5])
        #expect(placementPosition(t) == [2, 8])

        t.resize(cols: 40, rows: 10)
        let wide = placeholderCell()
        #expect(wide == [0, 25])
        #expect(placementPosition(t) == [0, 28])
    }

    /// Scrolling the viewport back reveals placeholders in scrollback and uses the first visible row
    /// when top rows of a multi-row placeholder are above `yDisp`.
    @Test func childFollowsScrolledBackViewport() {
        let h = HeadlessTerminal(queue: SwiftTermTestSupport.queue,
                                 options: TerminalOptions(cols: 20, rows: 5, scrollback: 50)) { _ in }
        let t = h.terminal!
        t.feed(text: "\u{1b}_Ga=t,f=24,s=1,v=1,i=1,q=2;/wAA\u{1b}\\")
        t.feed(text: "\u{1b}_Ga=p,U=1,i=1,p=1,c=1,r=2,q=2\u{1b}\\")
        t.feed(text: "\u{1b}_Ga=T,f=24,s=1,v=1,i=2,p=1,P=1,Q=1,H=3,c=1,r=1,C=1,q=2;AAD/\u{1b}\\")
        // Two-row placeholder at buffer rows 0 and 1, col 2.
        let row0 = "\u{1b}[38;5;1m\u{10EEEE}\u{0305}\u{0305}\u{1b}[39m"
        let row1 = "\u{1b}[38;5;1m\u{10EEEE}\u{030D}\u{0305}\u{1b}[39m"
        t.feed(text: "\u{1b}[1;3H" + row0 + "\u{1b}[2;3H" + row1 + "\u{1b}[5;1H")
        for line in 0..<10 { t.feed(text: "\r\nline \(line)") }
        // At bottom (`yDisp == yBase == 10`): placeholders are scrolled off.
        #expect(placementPosition(t) == nil)
        #expect(t.kittyGraphicsState.placementsByKey.count == 2)

        // Scroll to row 0: both rows visible, origin is buffer row 0 -> screen row 0.
        t.buffer.yDisp = 0
        #expect(placementPosition(t) == [0, 5])

        // Scroll to row 1: only row 1 visible, origin is first visible row -> screen row 0.
        t.buffer.yDisp = 1
        #expect(placementPosition(t) == [0, 5])

        // Scroll to row 2: no placeholder visible -> hidden again, still kept.
        t.buffer.yDisp = 2
        #expect(placementPosition(t) == nil)
        #expect(t.kittyGraphicsState.placementsByKey.count == 2)
    }

    /// A chain (virtual parent -> child -> grandchild) follows the virtual parent's placeholders,
    /// including when created before any placeholder is written.
    @Test func multiLevelChainFollowsVirtualRoot() {
        let h = makeTerminal()
        let t = h.terminal!
        // Add grandchild (image 3) relative to child (image 2, p=1), before any placeholder exists.
        t.feed(text: "\u{1b}_Ga=T,f=24,s=1,v=1,i=3,p=1,P=2,Q=1,H=2,V=1,c=1,r=1,C=1,q=2;AP8A\u{1b}\\")
        #expect(t.kittyGraphicsState.placementsByKey.count == 3)
        #expect(placementPosition(t, imageId: 2) == nil)
        #expect(placementPosition(t, imageId: 3) == nil)

        t.feed(text: "\u{1b}[4;3H" + placeholder)
        #expect(placementPosition(t, imageId: 2) == [3, 5])
        #expect(placementPosition(t, imageId: 3) == [4, 7])

        // Erase placeholder -> both child and grandchild vanish from snapshot but stay stored.
        t.feed(text: "\u{1b}[4;3H ")
        #expect(placementPosition(t, imageId: 2) == nil)
        #expect(placementPosition(t, imageId: 3) == nil)
        #expect(t.kittyGraphicsState.placementsByKey.count == 3)

        // Rewrite placeholder at new cell -> both return at updated positions.
        t.feed(text: "\u{1b}[2;2H" + placeholder)
        #expect(placementPosition(t, imageId: 2) == [1, 4])
        #expect(placementPosition(t, imageId: 3) == [2, 6])
    }

    /// Two virtual placements of the same image (`p=1` 1x1 at `z=0`, `p=2` 2x2 at `z=1`):
    /// underline color selects `p=2`; `placementId == 0` picks first by `(zIndex, insertionOrder)`
    /// whose dimensions cover the placeholder cell.
    @Test func twoVirtualPlacementsOfOneImageSelectByUnderlineColorZOrderAndBounds() {
        let h = HeadlessTerminal(queue: SwiftTermTestSupport.queue,
                                 options: TerminalOptions(cols: 20, rows: 10, scrollback: 20)) { _ in }
        let t = h.terminal!
        t.feed(text: "\u{1b}_Ga=t,f=24,s=1,v=1,i=1,q=2;/wAA\u{1b}\\")
        t.feed(text: "\u{1b}_Ga=p,U=1,i=1,p=1,c=1,r=1,z=0,q=2\u{1b}\\")
        t.feed(text: "\u{1b}_Ga=p,U=1,i=1,p=2,c=2,r=2,z=1,q=2\u{1b}\\")
        // Image 2 is child of p=1; image 3 is child of p=2.
        t.feed(text: "\u{1b}_Ga=T,f=24,s=1,v=1,i=2,p=1,P=1,Q=1,H=3,c=1,r=1,C=1,q=2;AAD/\u{1b}\\")
        t.feed(text: "\u{1b}_Ga=T,f=24,s=1,v=1,i=3,p=1,P=1,Q=2,H=4,c=1,r=1,C=1,q=2;AP8A\u{1b}\\")

        // Explicit underline color p=2 at row 2, col 1 -> only child of p=2 appears.
        let p2Cell = "\u{1b}[38;5;1m\u{1b}[58;5;2m\u{10EEEE}\u{0305}\u{0305}\u{1b}[39;59m"
        t.feed(text: "\u{1b}[3;2H" + p2Cell)
        #expect(placementPosition(t, imageId: 2) == nil)
        #expect(placementPosition(t, imageId: 3) == [2, 5])

        // No underline color (`placementId == 0`) at (0, 0) on row 5, col 3 -> matches p=1 (z=0).
        let p0Row0Col0 = "\u{1b}[38;5;1m\u{10EEEE}\u{0305}\u{0305}\u{1b}[39m"
        t.feed(text: "\u{1b}[6;4H" + p0Row0Col0)
        #expect(placementPosition(t, imageId: 2) == [5, 6])
        #expect(placementPosition(t, imageId: 3) == [2, 5])

        // Erase p=2's explicit cell; write `placementId == 0` with placeholderCol=1 (0x030D)
        // at row 7, col 5: p=1 is only 1x1 so it cannot cover col 1, falling through to p=2 (2x2).
        let p0Row0Col1 = "\u{1b}[38;5;1m\u{10EEEE}\u{0305}\u{030D}\u{1b}[39m"
        t.feed(text: "\u{1b}[3;2H \u{1b}[8;6H" + p0Row0Col1)
        #expect(placementPosition(t, imageId: 2) == [5, 6])
        #expect(placementPosition(t, imageId: 3) == [7, 9])
    }

    /// An anonymous virtual placement has `clientPlacementId == 0` and an internal `placementId`
    /// (typically 1). It must not match a placeholder cell whose underline color specifies `p=1`,
    /// and must match a placeholder cell with no underline color (`placementId == 0`).
    @Test func anonymousVirtualPlacementDoesNotMatchExplicitUnderlinePlacementId() {
        let h = HeadlessTerminal(queue: SwiftTermTestSupport.queue,
                                 options: TerminalOptions(cols: 20, rows: 10, scrollback: 20)) { _ in }
        let t = h.terminal!
        t.feed(text: "\u{1b}_Ga=t,f=24,s=1,v=1,i=1,q=2;/wAA\u{1b}\\")
        // Omit `p=` -> anonymous virtual placement (internal placementId == 1, clientPlacementId == 0).
        t.feed(text: "\u{1b}_Ga=p,U=1,i=1,c=1,r=1,q=2\u{1b}\\")
        let virtualRecord = t.kittyGraphicsState.placementsByKey.values.first { $0.isVirtual }
        #expect(virtualRecord?.clientPlacementId == 0)
        #expect(virtualRecord?.placementId == 1)
        // Attach child to image 1 without Q= (resolves to the anonymous virtual placement).
        t.feed(text: "\u{1b}_Ga=T,f=24,s=1,v=1,i=2,p=1,P=1,H=3,c=1,r=1,C=1,q=2;AAD/\u{1b}\\")

        // Underline color specifies placementId == 1 -> must NOT match the anonymous placement.
        let explicitP1 = "\u{1b}[38;5;1m\u{1b}[58;5;1m\u{10EEEE}\u{0305}\u{0305}\u{1b}[39;59m"
        t.feed(text: "\u{1b}[4;3H" + explicitP1)
        #expect(placementPosition(t, imageId: 2) == nil)

        // Default underline color (placementId == 0) -> MUST match the anonymous placement.
        t.feed(text: "\u{1b}[6;5H" + placeholder)
        #expect(placementPosition(t, imageId: 2) == [5, 7])
    }

    // MARK: - Delete commands by position

    /// For a normal parent + relative child moved by `SU 4`, positional delete commands use the
    /// resolved position rather than the stale creation row.
    @Test func positionalDeleteUsesResolvedPositionForNormalParentChild() {
        let h = HeadlessTerminal(queue: SwiftTermTestSupport.queue,
                                 options: TerminalOptions(cols: 20, rows: 10, scrollback: 20)) { _ in }
        let t = h.terminal!
        t.feed(text: "\u{1b}[2;10r\u{1b}[9;1H")
        t.feed(text: "\u{1b}_Ga=T,f=24,s=1,v=1,i=1,p=1,c=1,r=1,C=1,q=2;/wAA\u{1b}\\")
        t.feed(text: "\u{1b}_Ga=T,f=24,s=1,v=1,i=2,p=1,P=1,Q=1,H=3,c=1,r=1,C=1,z=5,q=2;AAD/\u{1b}\\")
        t.feed(text: "\u{1b}[4S")
        // Parent is now at (row 4, col 0), child is at (row 4, col 3).
        #expect(placementPosition(t, imageId: 2) == [4, 3])

        // Old creation cell (1-based x=4, y=9) must NOT delete the child.
        t.feed(text: "\u{1b}_Ga=d,d=p,x=4,y=9,q=2\u{1b}\\")
        #expect(placementPosition(t, imageId: 2) == [4, 3])

        // Wrong z-index at new cell must NOT delete the child.
        t.feed(text: "\u{1b}_Ga=d,d=q,x=4,y=5,z=1,q=2\u{1b}\\")
        #expect(placementPosition(t, imageId: 2) == [4, 3])

        // New cell (1-based x=4, y=5) deletes the child and keeps the parent.
        t.feed(text: "\u{1b}_Ga=d,d=p,x=4,y=5,q=2\u{1b}\\")
        #expect(placementPosition(t, imageId: 2) == nil)
        #expect(t.kittyGraphicsState.placementsByKey.values.map(\.imageId) == [1])
    }

    /// Positional deletes (`d=p/P`, `d=c`, `d=q`, `d=x`, `d=y`) act on the resolved cell of a
    /// virtual parent's child, while keeping hidden children that have no visible placeholder.
    @Test func positionalDeleteUsesResolvedPositionForVirtualParentChild() {
        // d=p / d=P on resolved cell vs creation cell.
        do {
            let h = makeTerminal()
            let t = h.terminal!
            t.feed(text: "\u{1b}[6;5H" + placeholder)
            #expect(placementPosition(t, imageId: 2) == [5, 7])
            // Creation cell (col 3, row 0 -> 1-based x=4, y=1) does nothing.
            t.feed(text: "\u{1b}_Ga=d,d=p,x=4,y=1,q=2\u{1b}\\")
            #expect(placementPosition(t, imageId: 2) == [5, 7])
            // Resolved cell (col 7, row 5 -> 1-based x=8, y=6) with uppercase P deletes placement + image.
            t.feed(text: "\u{1b}_Ga=d,d=P,x=8,y=6,q=2\u{1b}\\")
            #expect(t.kittyGraphicsState.placementsByKey.values.map(\.imageId) == [1])
            #expect(t.kittyGraphicsState.imagesById[2] == nil)
        }

        // d=c (cursor), d=x (column), d=y (row), d=q (cell + z-index).
        let cases: [(setup: String, miss: String, hit: String)] = [
            ("\u{1b}[6;5H" + placeholder + "\u{1b}[1;4H", "\u{1b}_Ga=d,d=c,q=2\u{1b}\\", "\u{1b}[6;8H\u{1b}_Ga=d,d=c,q=2\u{1b}\\"),
            ("\u{1b}[6;5H" + placeholder, "\u{1b}_Ga=d,d=x,x=4,q=2\u{1b}\\", "\u{1b}_Ga=d,d=x,x=8,q=2\u{1b}\\"),
            ("\u{1b}[6;5H" + placeholder, "\u{1b}_Ga=d,d=y,y=1,q=2\u{1b}\\", "\u{1b}_Ga=d,d=y,y=6,q=2\u{1b}\\"),
            ("\u{1b}[6;5H" + placeholder, "\u{1b}_Ga=d,d=q,x=8,y=6,z=7,q=2\u{1b}\\", "\u{1b}_Ga=d,d=q,x=8,y=6,z=0,q=2\u{1b}\\")
        ]
        for testCase in cases {
            let h = makeTerminal()
            let t = h.terminal!
            t.feed(text: testCase.setup)
            t.feed(text: testCase.miss)
            #expect(placementPosition(t, imageId: 2) == [5, 7])
            t.feed(text: testCase.hit)
            #expect(t.kittyGraphicsState.placementsByKey.values.map(\.imageId) == [1])
        }

        // Without a visible placeholder, coordinate deletes (c/p/q/x/y) keep the hidden child,
        // while d=a / d=A deletes it (consistent with ED 2) and keeps the virtual parent.
        let h = makeTerminal()
        let t = h.terminal!
        t.feed(text: "\u{1b}[1;4H")
        t.feed(text: "\u{1b}_Ga=d,d=c,q=2\u{1b}\\")
        t.feed(text: "\u{1b}_Ga=d,d=p,x=4,y=1,q=2\u{1b}\\")
        t.feed(text: "\u{1b}_Ga=d,d=q,x=4,y=1,z=0,q=2\u{1b}\\")
        t.feed(text: "\u{1b}_Ga=d,d=x,x=4,q=2\u{1b}\\")
        t.feed(text: "\u{1b}_Ga=d,d=y,y=1,q=2\u{1b}\\")
        #expect(t.kittyGraphicsState.placementsByKey.count == 2)

        t.feed(text: "\u{1b}_Ga=d,d=A,q=2\u{1b}\\")
        #expect(t.kittyGraphicsState.placementsByKey.values.map(\.imageId) == [1])
        #expect(t.kittyGraphicsState.imagesById[1] != nil)
        #expect(t.kittyGraphicsState.imagesById[2] == nil)
    }

    // MARK: - Scrollback preservation (ED 2 / d=a) & pruning

    /// ED 2 (Ctrl-L) and d=a / d=A must keep a relative child whose virtual parent's
    /// placeholder is in scrollback, so scrolling back still shows the child.
    @Test func eraseDisplayAndDeleteVisibleKeepScrollbackVirtualChild() {
        for command in ["\u{1b}[2J", "\u{1b}_Ga=d,d=a,q=2\u{1b}\\", "\u{1b}_Ga=d,d=A,q=2\u{1b}\\"] {
            let h = makeTerminal(rows: 5, scrollback: 50)
            let t = h.terminal!
            t.feed(text: placeholder + "\r\n")
            for line in 0..<15 { t.feed(text: "line \(line)\r\n") }
            #expect(t.buffer.yBase > 0)

            t.feed(text: command)
            #expect(t.kittyGraphicsState.placementsByKey.count == 2)
            #expect(t.kittyGraphicsState.imagesById[2] != nil)

            t.buffer.yDisp = 0
            #expect(placementPosition(t, imageId: 2) == [0, 3])
        }
    }

    /// If a virtual parent's placeholder is in scrollback but its child reaches onto the
    /// active screen via a positive vertical offset, ED 2 and d=a delete the child.
    @Test func eraseDisplayAndDeleteVisibleRemoveScrollbackVirtualChildReachingScreen() {
        for command in ["\u{1b}[2J", "\u{1b}_Ga=d,d=a,q=2\u{1b}\\"] {
            let h = HeadlessTerminal(queue: SwiftTermTestSupport.queue,
                                     options: TerminalOptions(cols: 20, rows: 5, scrollback: 50)) { _ in }
            let t = h.terminal!
            t.feed(text: "\u{1b}_Ga=t,f=24,s=1,v=1,i=1,q=2;/wAA\u{1b}\\")
            t.feed(text: "\u{1b}_Ga=p,U=1,i=1,p=1,c=1,r=1,q=2\u{1b}\\")
            t.feed(text: "\u{1b}_Ga=T,f=24,s=1,v=1,i=2,p=1,P=1,Q=1,H=3,V=2,c=1,r=1,C=1,q=2;AAD/\u{1b}\\")
            // Put placeholder on row 0, then scroll 1 line so placeholder is at yBase - 1 (row 0)
            // and child (V=2) is at buffer row 2, which is inside the active screen (yBase = 1).
            t.feed(text: placeholder + "\u{1b}[5;1H\r\n")
            #expect(t.buffer.yBase == 1)

            t.feed(text: command)
            #expect(t.kittyGraphicsState.placementsByKey.values.map(\.imageId) == [1])
        }
    }

    /// For a 2-row virtual placement scrolling off the top of full scrollback, the child stays
    /// while the second placeholder row is still in scrollback and is pruned when the last
    /// placeholder row is evicted.
    @Test func multiRowVirtualParentChildPrunedWhenLastPlaceholderLeavesScrollback() {
        let h = HeadlessTerminal(queue: SwiftTermTestSupport.queue,
                                 options: TerminalOptions(cols: 20, rows: 5, scrollback: 5)) { _ in }
        let t = h.terminal!
        t.feed(text: "\u{1b}_Ga=t,f=24,s=1,v=1,i=1,q=2;/wAA\u{1b}\\")
        t.feed(text: "\u{1b}_Ga=p,U=1,i=1,p=1,c=1,r=2,q=2\u{1b}\\")
        t.feed(text: "\u{1b}_Ga=T,f=24,s=1,v=1,i=2,p=1,P=1,Q=1,H=3,c=1,r=1,C=1,q=2;AAD/\u{1b}\\")
        let row0 = "\u{1b}[38;5;1m\u{10EEEE}\u{0305}\u{0305}\u{1b}[39m"
        let row1 = "\u{1b}[38;5;1m\u{10EEEE}\u{030D}\u{0305}\u{1b}[39m"
        t.feed(text: row0 + "\r\n" + row1 + "\r\n")
        // Total capacity is 10 rows (5 screen + 5 scrollback). Push row 0 off the top, keeping row 1.
        for line in 0..<8 { t.feed(text: "line \(line)\r\n") }
        #expect(t.kittyGraphicsState.placementsByKey.count == 2)
        // Push row 1 off the top as well -> child is pruned, virtual parent stays.
        t.feed(text: "evict row 1\r\n")
        #expect(t.kittyGraphicsState.placementsByKey.values.map(\.imageId) == [1])
    }

    /// `clearScrollback()` and shorter resizes prune a virtual parent's child when its last
    /// placeholder leaves the buffer, and keep it when a placeholder remains in the buffer.
    @Test func clearScrollbackAndResizePruneChildWhenPlaceholderLeavesBuffer() {
        // clearScrollback: placeholder in scrollback -> pruned; placeholder on screen -> kept.
        do {
            let h = makeTerminal(rows: 5, scrollback: 50)
            let t = h.terminal!
            t.feed(text: placeholder + "\r\n")
            for line in 0..<10 { t.feed(text: "line \(line)\r\n") }
            #expect(t.kittyGraphicsState.placementsByKey.count == 2)
            t.clearScrollback()
            #expect(t.kittyGraphicsState.placementsByKey.values.map(\.imageId) == [1])
        }
        do {
            let h = makeTerminal(rows: 5, scrollback: 50)
            let t = h.terminal!
            for line in 0..<10 { t.feed(text: "line \(line)\r\n") }
            t.feed(text: "\u{1b}[2;1H" + placeholder)
            t.clearScrollback()
            #expect(t.kittyGraphicsState.placementsByKey.count == 2)
            #expect(placementPosition(t, imageId: 2) == [1, 3])
        }
        // Shorter resize dropping row 8 (only placeholder) -> pruned.
        do {
            let h = makeTerminal(rows: 10, scrollback: 50)
            let t = h.terminal!
            t.feed(text: "\u{1b}[9;1H" + placeholder + "\u{1b}[1;1H")
            #expect(placementPosition(t, imageId: 2) == [8, 3])
            t.resize(cols: 20, rows: 5)
            #expect(t.kittyGraphicsState.placementsByKey.values.map(\.imageId) == [1])
        }
    }

    // MARK: - Children of other parents, and other paths that drop rows

    /// Adds image 5 with a virtual placement, and its child, image 6, 4 columns to the right.
    private func addSecondParent(_ t: Terminal) {
        t.feed(text: "\u{1b}_Ga=t,f=24,s=1,v=1,i=5,q=2;/wAA\u{1b}\\")
        t.feed(text: "\u{1b}_Ga=p,U=1,i=5,p=1,c=1,r=1,q=2\u{1b}\\")
        t.feed(text: "\u{1b}_Ga=T,f=24,s=1,v=1,i=6,p=1,P=5,Q=1,H=4,c=1,r=1,C=1,q=2;AAD/\u{1b}\\")
    }

    private let secondPlaceholder = "\u{1b}[38;5;5m\u{10EEEE}\u{0305}\u{0305}\u{1b}[39m"

    private func placedImages(_ t: Terminal) -> [UInt32] {
        t.kittyGraphicsState.primary.placementsByKey.values.map(\.imageId).sorted()
    }

    /// The row that leaves the full scrollback removes the descendants of its own virtual
    /// parent only. The child of a parent with a later placeholder stays.
    @Test func droppedRowRemovesOnlyDescendantsOfItsOwnParent() {
        let h = makeTerminal(rows: 5, scrollback: 5)
        let t = h.terminal!
        addSecondParent(t)
        // Image 3 is a grandchild of image 1.
        t.feed(text: "\u{1b}_Ga=T,f=24,s=1,v=1,i=3,p=1,P=2,Q=1,H=1,c=1,r=1,C=1,q=2;AP8A\u{1b}\\")
        t.feed(text: placeholder + "\r\n" + secondPlaceholder + "\r\n")
        for line in 0..<7 { t.feed(text: "line \(line)\r\n") }
        #expect(placedImages(t) == [1, 2, 3, 5, 6])
        t.feed(text: "\r\n")
        #expect(placedImages(t) == [1, 5, 6])
        t.feed(text: "\r\n")
        #expect(placedImages(t) == [1, 5])
    }

    /// With a status line below the scroll region, a full scrollback drops its oldest row by
    /// a different path. The child of the status line must stay at its row.
    @Test func partialRegionRemovesChildWhenItsRowLeavesScrollback() {
        let h = makeTerminal(rows: 5, scrollback: 5)
        let t = h.terminal!
        addSecondParent(t)
        t.feed(text: placeholder + "\u{1b}[5;1H" + secondPlaceholder + "\u{1b}[1;4r\u{1b}[4;1H")
        for _ in 0..<5 { t.feed(text: "\r\n") }
        #expect(t.buffer.lines.isFull)
        #expect(placedImages(t) == [1, 2, 5, 6])
        t.feed(text: "\r\n")
        #expect(placedImages(t) == [1, 5, 6])
        #expect(placementPosition(t, imageId: 6) == [4, 4])
    }

    /// ED 2 and d=a remove a child that is on the screen. The virtual parent stays, and a new
    /// placeholder does not bring the child back.
    @Test(arguments: ["\u{1b}[2J", "\u{1b}_Ga=d,d=a,q=2\u{1b}\\"])
    func eraseDisplayAndDeleteVisibleRemoveChildOnScreen(command: String) {
        let h = makeTerminal()
        let t = h.terminal!
        t.feed(text: "\u{1b}[6;5H" + placeholder)
        #expect(placementPosition(t) == [5, 7])
        t.feed(text: command)
        #expect(placedImages(t) == [1])
        t.feed(text: "\u{1b}[3;1H" + placeholder)
        #expect(placementPosition(t) == nil)
    }

    /// A smaller scrollback removes the child only if the placeholder row leaves the buffer.
    @Test func smallerScrollbackRemovesChildWithItsPlaceholder() {
        let h = makeTerminal(rows: 5, scrollback: 50)
        let t = h.terminal!
        addSecondParent(t)
        t.feed(text: placeholder + "\r\n")
        for line in 0..<10 { t.feed(text: "line \(line)\r\n") }
        t.feed(text: secondPlaceholder)
        t.changeScrollback(20)
        #expect(placedImages(t) == [1, 2, 5, 6])
        t.changeScrollback(2)
        #expect(placedImages(t) == [1, 5, 6])
        #expect(placementPosition(t, imageId: 6) == [4, 4])
    }

    /// The alternate screen has its own placements. Output and an erase there do not change the
    /// child on the normal screen.
    @Test func childOnNormalScreenStaysAfterAlternateScreen() {
        let h = makeTerminal()
        let t = h.terminal!
        t.feed(text: "\u{1b}[6;5H" + placeholder)
        #expect(placementPosition(t) == [5, 7])
        t.feed(text: "\u{1b}[?1049h\u{1b}[2;2H" + placeholder)
        #expect(placementPosition(t) == nil)
        t.feed(text: "\u{1b}[2J\u{1b}[10;1H" + String(repeating: "\n", count: 30) + "\u{1b}[?1049l")
        #expect(placementPosition(t) == [5, 7])
    }

    // MARK: - Animated hidden child

    /// An animated child of a virtual parent must not advance or trigger redraws while hidden
    /// (no visible placeholder), keeps a hidden visibility-poll deadline, and resumes when a
    /// placeholder becomes visible again.
    @Test func hiddenAnimatedChildPausesAndResumesWithPlaceholder() {
        let h = HeadlessTerminal(queue: SwiftTermTestSupport.queue,
                                 options: TerminalOptions(cols: 20, rows: 10, scrollback: 20)) { _ in }
        let t = h.terminal!
        let red = Data([255, 0, 0, 255]).base64EncodedString()
        let green = Data([0, 255, 0, 255]).base64EncodedString()
        let blue = Data([0, 0, 255, 255]).base64EncodedString()

        t.feed(text: "\u{1b}_Ga=t,f=32,s=1,v=1,i=1,q=2;\(red)\u{1b}\\")
        t.feed(text: "\u{1b}_Ga=p,U=1,i=1,p=1,c=1,r=1,q=2\u{1b}\\")
        // Image 2: animated child of virtual parent 1 (two frames, 40 ms gap, running).
        t.feed(text: "\u{1b}_Ga=T,f=32,s=1,v=1,i=2,p=1,P=1,Q=1,H=3,c=1,r=1,C=1,q=2;\(green)\u{1b}\\")
        t.feed(text: "\u{1b}_Ga=f,f=32,s=1,v=1,i=2,z=40,q=2;\(blue)\u{1b}\\")
        t.feed(text: "\u{1b}_Ga=a,i=2,r=1,z=40,q=2\u{1b}\\")
        t.feed(text: "\u{1b}_Ga=a,i=2,s=3,q=2\u{1b}\\")

        // Hidden (no placeholder yet): advancing animations keeps a poll deadline without
        // advancing frames, bumping generation, or dirtying the screen.
        t.clearUpdateRange()
        let genHidden = t.kittyGraphicsState.primary.generation
        #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: 1_000_000) != nil)
        #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: 100_000_000) != nil)
        #expect(t.kittyGraphicsState.imagesById[2]?.animation?.currentIndex == 0)
        #expect(t.kittyGraphicsState.primary.generation == genHidden)
        #expect(t.getUpdateRange() == nil)

        // Show placeholder -> child becomes visible and animation runs at its 40 ms cadence.
        t.feed(text: "\u{1b}[4;2H" + placeholder)
        #expect(placementPosition(t, imageId: 2) == [3, 4])
        let d1 = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: 200_000_000)
        #expect(d1 == 240_000_000)
        let d2 = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: 240_000_000)
        #expect(d2 == 280_000_000)
        #expect(t.kittyGraphicsState.imagesById[2]?.animation?.currentIndex == 1)

        // Hide placeholder -> animation pauses (no frame advance, no generation bump, no redraw)
        // while keeping a hidden visibility-check deadline.
        t.feed(text: "\u{1b}[4;2H ")
        _ = t.kittyGraphicsRenderSnapshot()
        t.clearUpdateRange()
        let genPaused = t.kittyGraphicsState.primary.generation
        #expect(t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: 300_000_000) == 332_000_000)
        #expect(t.kittyGraphicsState.imagesById[2]?.animation?.currentIndex == 1)
        #expect(t.kittyGraphicsState.primary.generation == genPaused)
        #expect(t.getUpdateRange() == nil)

        // Show placeholder again -> animation resumes and advances to the next frame.
        t.feed(text: "\u{1b}[6;2H" + placeholder)
        #expect(placementPosition(t, imageId: 2) == [5, 4])
        let d3 = t.kittyGraphicsAdvanceAnimations(monotonicNanoseconds: 400_000_000)
        #expect(d3 == 440_000_000)
        #expect(t.kittyGraphicsState.imagesById[2]?.animation?.currentIndex == 0)

        // Stop the animation so no timer stays queued.
        t.feed(text: "\u{1b}_Ga=a,i=2,s=1,q=2\u{1b}\\")
    }

    /// If a placeholder is erased, the animation timer fires while hidden, and the placeholder
    /// is rewritten at the exact same cell before any snapshot runs, the armed hidden-poll
    /// timer must resume the animation when it next fires.
    @Test func animatedChildRestartsTimerWhenRedrawnAtSameCellWithoutHiddenSnapshot() {
        let h = HeadlessTerminal(queue: SwiftTermTestSupport.queue,
                                 options: TerminalOptions(cols: 20, rows: 10, scrollback: 20)) { _ in }
        let t = h.terminal!
        let red = Data([255, 0, 0, 255]).base64EncodedString()
        let green = Data([0, 255, 0, 255]).base64EncodedString()
        let blue = Data([0, 0, 255, 255]).base64EncodedString()

        t.feed(text: "\u{1b}_Ga=t,f=32,s=1,v=1,i=1,q=2;\(red)\u{1b}\\")
        t.feed(text: "\u{1b}_Ga=p,U=1,i=1,p=1,c=1,r=1,q=2\u{1b}\\")
        // 60 s gap keeps the real timer out of this deterministic test.
        t.feed(text: "\u{1b}_Ga=T,f=32,s=1,v=1,i=2,p=1,P=1,Q=1,H=3,c=1,r=1,C=1,q=2;\(green)\u{1b}\\")
        t.feed(text: "\u{1b}_Ga=f,f=32,s=1,v=1,i=2,z=60000,q=2;\(blue)\u{1b}\\")
        t.feed(text: "\u{1b}_Ga=a,i=2,r=1,z=60000,q=2\u{1b}\\")
        t.feed(text: "\u{1b}_Ga=a,i=2,s=3,q=2\u{1b}\\")

        // Show placeholder at (row 3, col 1) and run a visibility check so it is classified visible.
        t.feed(text: "\u{1b}[4;2H" + placeholder)
        #expect(placementPosition(t, imageId: 2) == [3, 4])
        let baseNow = TerminalEventTime.now().uptimeNanoseconds
        t.fireKittyAnimationTimer(serial: t.kittyAnimationTimerSerial, monotonicNanoseconds: baseNow)
        #expect(t.kittyGraphicsState.primary.lastVisibleAnimatedImageIds.contains(2))
        let serial1 = t.kittyAnimationTimerSerial

        // Erase placeholder and fire the timer BEFORE any snapshot occurs.
        t.feed(text: "\u{1b}[4;2H ")
        let now1 = baseNow + 61_000_000_000
        t.fireKittyAnimationTimer(serial: serial1, monotonicNanoseconds: now1)
        #expect(t.kittyGraphicsState.imagesById[2]?.animation?.currentIndex == 0)
        #expect(t.kittyGraphicsState.primary.pendingHiddenPollDeadline != nil)
        let serialWhilePaused = t.kittyAnimationTimerSerial

        // Redraw placeholder at the EXACT same cell (row 3, col 1) and fire the hidden-poll timer.
        t.feed(text: "\u{1b}[4;2H" + placeholder)
        #expect(placementPosition(t, imageId: 2) == [3, 4])
        t.fireKittyAnimationTimer(serial: serialWhilePaused, monotonicNanoseconds: now1 + 32_000_000)
        #expect(t.kittyGraphicsState.imagesById[2]?.animation?.currentIndex == 1)
        #expect(t.kittyGraphicsState.primary.pendingHiddenPollDeadline == nil)

        // Stop the animation so no 60 s timer stays queued.
        t.feed(text: "\u{1b}_Ga=a,i=2,s=1,q=2\u{1b}\\")
    }

    /// An animated child pauses when output scrolls its placeholder off the screen, and
    /// resumes when the user scrolls back to the placeholder.
    @Test func animatedChildRestartsWhenViewportScrollsBack() {
        let h = HeadlessTerminal(queue: SwiftTermTestSupport.queue,
                                 options: TerminalOptions(cols: 20, rows: 5, scrollback: 50)) { _ in }
        let t = h.terminal!
        t.feed(text: "\u{1b}_Ga=t,f=24,s=1,v=1,i=1,q=2;/wAA\u{1b}\\")
        t.feed(text: "\u{1b}_Ga=p,U=1,i=1,p=1,c=1,r=1,q=2\u{1b}\\" + placeholder)
        // A 60 s gap keeps the real timer out of this test.
        t.feed(text: "\u{1b}_Ga=T,f=24,s=1,v=1,i=2,p=1,P=1,Q=1,H=3,c=1,r=1,C=1,q=2;AAD/\u{1b}\\")
        t.feed(text: "\u{1b}_Ga=f,f=24,s=1,v=1,i=2,z=60000,q=2;AP8A\u{1b}\\")
        t.feed(text: "\u{1b}_Ga=a,i=2,r=1,z=60000,q=2\u{1b}\\\u{1b}_Ga=a,i=2,s=3,q=2\u{1b}\\")
        #expect(placementPosition(t) == [0, 3])

        for line in 0..<10 { t.feed(text: "\r\nline \(line)") }
        #expect(placementPosition(t) == nil)
        let later = TerminalEventTime.now().uptimeNanoseconds + 61_000_000_000
        t.fireKittyAnimationTimer(serial: t.kittyAnimationTimerSerial, monotonicNanoseconds: later)
        #expect(t.kittyGraphicsState.imagesById[2]?.animation?.currentIndex == 0)
        #expect(t.kittyGraphicsState.primary.pendingHiddenPollDeadline != nil)

        t.buffer.yDisp = 0
        #expect(placementPosition(t) == [0, 3])
        t.fireKittyAnimationTimer(serial: t.kittyAnimationTimerSerial, monotonicNanoseconds: later + 32_000_000)
        #expect(t.kittyGraphicsState.imagesById[2]?.animation?.currentIndex == 1)
        #expect(t.kittyGraphicsState.primary.pendingHiddenPollDeadline == nil)

        // Stop the animation so that no 60 s timer stays queued.
        t.feed(text: "\u{1b}_Ga=a,i=2,s=1,q=2\u{1b}\\")
    }

    // MARK: - ED 3, narrow/widen resize, no-scrollback buffers, and hidden-child cap

    /// ED 3 (`CSI 3 J`) must keep a child whose placeholder has not been written yet (matching
    /// `clearScrollback()`), while still removing a child whose only placeholder was in the
    /// erased scrollback.
    @Test func eraseScrollbackKeepsUnwrittenPlaceholderChildAndRemovesTrimmedPlaceholderChild() {
        // Unwritten placeholder: build scrollback first, then send virtual parent + child,
        // then CSI 3 J, then write the placeholder.
        do {
            let h = HeadlessTerminal(queue: SwiftTermTestSupport.queue,
                                     options: TerminalOptions(cols: 20, rows: 5, scrollback: 50)) { _ in }
            let t = h.terminal!
            for line in 0..<10 { t.feed(text: "line \(line)\r\n") }
            #expect(t.buffer.yBase > 0)
            t.feed(text: "\u{1b}_Ga=t,f=24,s=1,v=1,i=1,q=2;/wAA\u{1b}\\")
            t.feed(text: "\u{1b}_Ga=p,U=1,i=1,p=1,c=1,r=1,q=2\u{1b}\\")
            t.feed(text: "\u{1b}_Ga=T,f=24,s=1,v=1,i=2,p=1,P=1,Q=1,H=3,c=1,r=1,C=1,q=2;AAD/\u{1b}\\")

            t.feed(text: "\u{1b}[3J")
            #expect(placedImages(t) == [1, 2])
            t.feed(text: "\u{1b}[2;2H" + placeholder)
            #expect(placementPosition(t, imageId: 2) == [1, 4])
        }

        // Placeholder only in erased scrollback -> removed; second parent's placeholder on screen -> kept.
        do {
            let h = makeTerminal(rows: 5, scrollback: 50)
            let t = h.terminal!
            addSecondParent(t)
            t.feed(text: placeholder + "\r\n")
            for line in 0..<10 { t.feed(text: "line \(line)\r\n") }
            t.feed(text: "\u{1b}[2;1H" + secondPlaceholder)
            #expect(t.buffer.yBase > 0)

            t.feed(text: "\u{1b}[3J")
            #expect(placedImages(t) == [1, 5, 6])
            #expect(placementPosition(t, imageId: 6) == [1, 4])
        }
    }

    /// Narrowing the window below a placeholder column and widening back keeps the child
    /// on both the alternate screen (full stored line width) and the normal screen's cursor
    /// line (restorable cut tail).
    @Test func narrowAndWidenKeepsChildPastNarrowWidth() {
        // Alternate screen: placeholder at column 15 (1-based col 16).
        do {
            let h = HeadlessTerminal(queue: SwiftTermTestSupport.queue,
                                     options: TerminalOptions(cols: 20, rows: 10, scrollback: 50)) { _ in }
            let t = h.terminal!
            t.feed(text: "\u{1b}[?1049h")
            t.feed(text: "\u{1b}_Ga=t,f=24,s=1,v=1,i=1,q=2;/wAA\u{1b}\\")
            t.feed(text: "\u{1b}_Ga=p,U=1,i=1,p=1,c=1,r=1,q=2\u{1b}\\")
            t.feed(text: "\u{1b}_Ga=T,f=24,s=1,v=1,i=2,p=1,P=1,Q=1,H=3,c=1,r=1,C=1,q=2;AAD/\u{1b}\\")
            t.feed(text: "\u{1b}[3;16H" + placeholder)
            #expect(placementPosition(t) == [2, 18])

            t.resize(cols: 12, rows: 10)
            #expect(placementPosition(t) == nil)
            #expect(t.kittyGraphicsState.alternate.placementsByKey.values.map(\.imageId).sorted() == [1, 2])

            t.resize(cols: 20, rows: 10)
            #expect(placementPosition(t) == [2, 18])
        }

        // Normal screen cursor line: placeholder at column 15 cut off into the restorable tail.
        do {
            let h = makeTerminal(cols: 20, rows: 10, scrollback: 50)
            let t = h.terminal!
            t.feed(text: "\u{1b}[1;16H" + placeholder)
            #expect(placementPosition(t) == [0, 18])

            t.resize(cols: 12, rows: 10)
            #expect(placementPosition(t) == nil)
            #expect(placedImages(t) == [1, 2])

            // Narrow further without writing to the cursor line -> cut tail still protects the child.
            t.resize(cols: 10, rows: 10)
            #expect(placedImages(t) == [1, 2])

            t.resize(cols: 20, rows: 10)
            #expect(placementPosition(t) == [0, 18])
        }
    }

    /// Buffers without scrollback (the alternate screen, or a normal buffer with `scrollback: 0`)
    /// must not prune virtual-parent children on full-screen line feeds or shorter resizes;
    /// they stay hidden and reappear when the placeholder is written again.
    @Test(arguments: [true, false])
    func bufferWithoutScrollbackKeepsChildHiddenAcrossLineFeedAndShorterResize(alternate: Bool) {
        let h = HeadlessTerminal(queue: SwiftTermTestSupport.queue,
                                 options: TerminalOptions(cols: 20, rows: 5, scrollback: alternate ? 50 : 0)) { _ in }
        let t = h.terminal!
        if alternate { t.feed(text: "\u{1b}[?1049h") }
        t.feed(text: "\u{1b}_Ga=t,f=24,s=1,v=1,i=1,q=2;/wAA\u{1b}\\")
        t.feed(text: "\u{1b}_Ga=p,U=1,i=1,p=1,c=1,r=1,q=2\u{1b}\\")
        t.feed(text: "\u{1b}_Ga=T,f=24,s=1,v=1,i=2,p=1,P=1,Q=1,H=3,c=1,r=1,C=1,q=2;AAD/\u{1b}\\")

        // Place placeholder on row 1, then send a line feed on the last row.
        t.feed(text: "\u{1b}[1;1H" + placeholder + "\u{1b}[5;1H\n")
        #expect(placementPosition(t) == nil)
        // Rewriting the placeholder brings the child back.
        t.feed(text: "\u{1b}[4;1H" + placeholder)
        #expect(placementPosition(t) == [3, 3])

        // Resizing shorter drops row 4; the child stays hidden and returns with a new placeholder.
        t.feed(text: "\u{1b}[1;1H")
        t.resize(cols: 20, rows: 2)
        #expect(placementPosition(t) == nil)
        t.feed(text: "\u{1b}[2;1H" + placeholder)
        #expect(placementPosition(t) == [1, 3])
    }

    /// Hidden children of virtual parents (no placeholder in the buffer) are bounded by
    /// `Terminal.kittyMaxHiddenVirtualChildren`, evicting the oldest hidden children while
    /// preserving visible children and the most recently added hidden children.
    @Test func hiddenVirtualChildrenAreCappedEvictingOldestFirst() {
        let h = makeTerminal(cols: 20, rows: 10, scrollback: 20)
        let t = h.terminal!
        // Make image 2 (child of virtual parent 1) visible on screen.
        t.feed(text: "\u{1b}[1;1H" + placeholder)
        #expect(placementPosition(t, imageId: 2) == [0, 3])

        // Create a second virtual parent (image 10) with NO placeholder, and attach more than
        // `kittyMaxHiddenVirtualChildren` hidden children (placement IDs 1...totalHidden).
        t.feed(text: "\u{1b}_Ga=t,f=24,s=1,v=1,i=10,q=2;/wAA\u{1b}\\")
        t.feed(text: "\u{1b}_Ga=p,U=1,i=10,p=1,c=1,r=1,q=2\u{1b}\\")
        t.feed(text: "\u{1b}_Ga=t,f=24,s=1,v=1,i=11,q=2;AAD/\u{1b}\\")

        let limit = Terminal.kittyMaxHiddenVirtualChildren
        let totalHidden = limit + 100
        for pid in 1...totalHidden {
            t.feed(text: "\u{1b}_Ga=p,i=11,p=\(pid),P=10,Q=1,H=2,c=1,r=1,C=1,q=2\u{1b}\\")
        }

        let hiddenPlacementIds = t.kittyGraphicsState.primary.placementsByKey.values
            .filter { $0.imageId == 11 }
            .map(\.clientPlacementId)
        #expect(hiddenPlacementIds.count <= limit)
        #expect(!hiddenPlacementIds.contains(1))
        #expect(hiddenPlacementIds.contains(UInt32(totalHidden)))
        // Visible child (image 2) was not evicted.
        #expect(placementPosition(t, imageId: 2) == [0, 3])
    }

    /// Evicting excess hidden children must only remove leaves (no remaining descendants)
    /// and never evict an ancestor of the newly inserted child, so a parent with many
    /// grandchildren cannot wipe out its whole group.
    @Test func hiddenVirtualChildCapEvictsLeavesOnlyAndKeepsAncestors() {
        let h = makeTerminal(cols: 20, rows: 10, scrollback: 20)
        let t = h.terminal!
        // Image 1 is virtual parent (no placeholder); image 2 (p=1) is its direct child.
        // Attach 400 grandchildren (image 3, p=1...400) relative to image 2 (p=1).
        t.feed(text: "\u{1b}_Ga=t,f=24,s=1,v=1,i=3,q=2;AP8A\u{1b}\\")
        let limit = Terminal.kittyMaxHiddenVirtualChildren
        let totalGrandchildren = 400
        for pid in 1...totalGrandchildren {
            t.feed(text: "\u{1b}_Ga=p,i=3,p=\(pid),P=2,Q=1,H=1,c=1,r=1,C=1,q=2\u{1b}\\")
        }

        let store = t.kittyGraphicsState.primary
        let nonVirtual = store.placementsByKey.values.filter { !$0.isVirtual }
        let grandchildIds = Set(nonVirtual.filter { $0.imageId == 3 }.map(\.clientPlacementId))
        // The parent child (image 2, p=1) and newest grandchild survive; oldest grandchild was evicted.
        #expect(nonVirtual.contains { $0.imageId == 2 && $0.clientPlacementId == 1 })
        #expect(grandchildIds.contains(UInt32(totalGrandchildren)))
        #expect(!grandchildIds.contains(1))
        #expect(nonVirtual.count <= limit)
        #expect(nonVirtual.count >= limit - 64)

        // Writing the virtual parent's placeholder shows both image 2 and the newest grandchild.
        t.feed(text: "\u{1b}[3;2H" + placeholder)
        let snapshot = t.kittyGraphicsRenderSnapshot().placements
        let parentPos = snapshot.first { $0.imageId == 2 && $0.placementId == 1 }
            .map { [$0.geometry.row, $0.geometry.column] }
        let newestPos = snapshot.first { $0.imageId == 3 && $0.placementId == UInt32(totalGrandchildren) }
            .map { [$0.geometry.row, $0.geometry.column] }
        #expect(parentPos == [2, 4])
        #expect(newestPos == [2, 5])
    }

    /// Replacing or moving a visible child when more than `kittyMaxHiddenVirtualChildren`
    /// visible children exist must keep `nextHiddenVirtualChildPruneAt` above the current
    /// count instead of resetting it to 0 and forcing a full scrollback scan on every move.
    @Test func movingVisibleChildrenAboveCapPreservesPruneThreshold() {
        let h = makeTerminal(cols: 20, rows: 10, scrollback: 200)
        let t = h.terminal!
        t.feed(text: "\u{1b}[1;1H" + placeholder)
        t.feed(text: "\u{1b}_Ga=t,f=24,s=1,v=1,i=3,q=2;AP8A\u{1b}\\")

        let visibleCount = Terminal.kittyMaxHiddenVirtualChildren + 50
        for pid in 1...visibleCount {
            t.feed(text: "\u{1b}_Ga=p,i=3,p=\(pid),P=1,Q=1,H=1,c=1,r=1,C=1,q=2\u{1b}\\")
        }

        let store = t.kittyGraphicsState.primary
        let initialThreshold = store.nextHiddenVirtualChildPruneAt
        #expect(initialThreshold > store.relativePlacementCount)

        // Repeatedly move placement p=1 via a=p (hits removeKittyPlacement) and delete/re-add
        // p=2 via a=d,d=i (hits removePlacementRecords). Neither should reset the threshold to 0.
        for step in 1...20 {
            let hOffset = (step % 5) + 1
            t.feed(text: "\u{1b}_Ga=p,i=3,p=1,P=1,Q=1,H=\(hOffset),c=1,r=1,C=1,q=2\u{1b}\\")
            #expect(store.nextHiddenVirtualChildPruneAt == initialThreshold)
        }
        t.feed(text: "\u{1b}_Ga=d,d=i,i=3,p=2,q=2\u{1b}\\")
        #expect(store.nextHiddenVirtualChildPruneAt == initialThreshold)
        t.feed(text: "\u{1b}_Ga=p,i=3,p=2,P=1,Q=1,H=4,c=1,r=1,C=1,q=2\u{1b}\\")
        #expect(store.nextHiddenVirtualChildPruneAt == initialThreshold)

        // Verify p=1 moved to its last offset (20 % 5 + 1 = 1) and all visible children remain.
        let p1 = t.kittyGraphicsRenderSnapshot().placements.first { $0.imageId == 3 && $0.placementId == 1 }
        #expect(p1?.geometry.column == 1)
        #expect(store.placementsByKey.values.filter { $0.imageId == 3 }.count == visibleCount)

        // Deleting all visible placements clamps the threshold back down so subsequent hidden
        // children are still capped at `kittyMaxHiddenVirtualChildren`.
        t.feed(text: "\u{1b}_Ga=d,d=a,q=2\u{1b}\\")
        #expect(store.nextHiddenVirtualChildPruneAt <= Terminal.kittyMaxHiddenVirtualChildren)
    }
}
#endif
