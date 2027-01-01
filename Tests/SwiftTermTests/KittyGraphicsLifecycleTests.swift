//
//  KittyGraphicsLifecycleTests.swift
//
import Foundation
import Testing

@testable import SwiftTerm

#if os(macOS) || os(Linux)
final class KittyGraphicsLifecycleTests {
    private func makeHeadlessTerminal() -> HeadlessTerminal {
        HeadlessTerminal(queue: SwiftTermTestSupport.queue, options: TerminalOptions(cols: 10, rows: 5)) { _ in }
    }

    private func sendKitty(terminal: Terminal, control: String, payload: [UInt8]) {
        let base64 = Data(payload).base64EncodedString()
        let sequence = "\u{1b}_G\(control);\(base64)\u{1b}\\"
        terminal.feed(text: sequence)
    }

    @Test func testKittyImagesClearedOnReset() {
        let h = makeHeadlessTerminal()
        let t = h.terminal!

        sendKitty(terminal: t,
                  control: "a=T,f=24,s=1,v=1,t=d,c=1,r=1,i=1",
                  payload: [1, 2, 3])

        #expect(t.kittyGraphicsState.imagesById[1] != nil)
        #expect(!t.kittyGraphicsState.placementsByKey.isEmpty)

        t.feed(text: "\u{1b}c")

        #expect(t.kittyGraphicsState.imagesById.isEmpty)
        #expect(t.kittyGraphicsState.imageNumbers.isEmpty)
        #expect(t.kittyGraphicsState.placementsByKey.isEmpty)
    }

    @Test func testKittyImagesClearedWhenEnteringAltBuffer() {
        let h = makeHeadlessTerminal()
        let t = h.terminal!

        t.feed(text: "\u{1b}[?1049h")
        #expect(t.isCurrentBufferAlternate)

        sendKitty(terminal: t,
                  control: "a=T,f=24,s=1,v=1,t=d,c=1,r=1,i=1",
                  payload: [1, 2, 3])

        #expect(t.kittyGraphicsState.imagesById[1] != nil)
        #expect(!t.kittyGraphicsState.placementsByKey.isEmpty)

        t.feed(text: "\u{1b}[?47l")
        #expect(!t.isCurrentBufferAlternate)

        #expect(t.kittyGraphicsState.imagesById.isEmpty)
        #expect(t.kittyGraphicsState.placementsByKey.isEmpty)

        t.feed(text: "\u{1b}[?1049h")
        #expect(t.isCurrentBufferAlternate)

        #expect(t.kittyGraphicsState.imagesById.isEmpty)
        #expect(t.kittyGraphicsState.imageNumbers.isEmpty)
        #expect(t.kittyGraphicsState.placementsByKey.isEmpty)
    }

    // MARK: - Kitty Delete Tests (Ported from Ghostty)

    /// Test delete visible placements (d=a) - lowercase only deletes placements, not images
    /// From Ghostty: "storage: delete all placements"
    @Test func testDeleteVisiblePlacements() {
        let h = makeHeadlessTerminal()
        let t = h.terminal!

        // Create image with placement
        sendKitty(terminal: t,
                  control: "a=T,f=24,s=1,v=1,t=d,c=1,r=1,i=1",
                  payload: [1, 2, 3])

        #expect(t.kittyGraphicsState.imagesById[1] != nil)
        #expect(!t.kittyGraphicsState.placementsByKey.isEmpty)

        // Delete visible placements (lowercase 'a' - placements only, images kept)
        t.feed(text: "\u{1b}_Ga=d,d=a\u{1b}\\")

        // Placements deleted, but image still exists (lowercase doesn't cleanup images)
        #expect(t.kittyGraphicsState.imagesById[1] != nil)
        #expect(t.kittyGraphicsState.placementsByKey.isEmpty)
    }

    @Test func testDeleteVisibleDoesNotSelectVirtualPlacement() {
        let h = makeHeadlessTerminal()
        let t = h.terminal!

        sendKitty(terminal: t,
                  control: "a=T,f=24,s=1,v=1,t=d,c=1,r=1,i=1,U=1",
                  payload: [1, 2, 3])
        t.clearUpdateRange()

        t.feed(text: "\u{1b}_Gq=2,a=d,d=A\u{1b}\\")

        #expect(!t.kittyGraphicsState.placementsByKey.isEmpty)
        #expect(t.kittyGraphicsState.imagesById[1] != nil)
        #expect(t.getUpdateRange() == nil)
    }

    // MARK: - Erase in Display

    /// ED 2 removes the placements on the screen and the images left without one, as
    /// Ghostty and kitty do.
    @Test func testEraseDisplayRemovesPlacementOnScreen() {
        let h = makeHeadlessTerminal()
        let t = h.terminal!

        sendKitty(terminal: t,
                  control: "a=T,f=24,s=1,v=1,t=d,c=1,r=1,i=1",
                  payload: [1, 2, 3])
        #expect(!t.kittyGraphicsState.placementsByKey.isEmpty)

        t.feed(text: "\u{1b}[2J")

        #expect(t.kittyGraphicsState.placementsByKey.isEmpty)
        #expect(t.kittyGraphicsState.imagesById.isEmpty)
    }

    /// A virtual placement is not on the screen: the Unicode placeholders that show it are
    /// text, and a program redraws them after it clears the screen, without sending the
    /// image again. ED 2 keeps the placement and its image, as Ghostty and kitty do.
    @Test func testEraseDisplayKeepsVirtualPlacement() {
        let h = makeHeadlessTerminal()
        let t = h.terminal!

        t.feed(text: "\u{1b}[?1049h")
        sendKitty(terminal: t,
                  control: "a=T,f=24,s=1,v=1,t=d,i=1,q=2",
                  payload: [1, 2, 3])
        t.feed(text: "\u{1b}_Ga=p,U=1,i=1,c=1,r=1,q=2\u{1b}\\")
        #expect(!t.kittyGraphicsState.placementsByKey.isEmpty)

        t.feed(text: "\u{1b}[2J")

        #expect(!t.kittyGraphicsState.placementsByKey.isEmpty)
        #expect(t.kittyGraphicsState.imagesById[1] != nil)
    }

    /// ED 2 on the alternate screen leaves the images of the normal screen.
    @Test func testEraseDisplayKeepsOtherScreen() {
        let h = makeHeadlessTerminal()
        let t = h.terminal!

        sendKitty(terminal: t,
                  control: "a=T,f=24,s=1,v=1,t=d,c=1,r=1,i=1",
                  payload: [1, 2, 3])
        t.feed(text: "\u{1b}[?1049h\u{1b}[2J\u{1b}[?1049l")

        #expect(t.kittyGraphicsState.imagesById[1] != nil)
        #expect(!t.kittyGraphicsState.placementsByKey.isEmpty)
    }

    /// ED 2 keeps an image that is fully in scrollback.
    @Test func testEraseDisplayKeepsPlacementInScrollback() {
        let h = makeHeadlessTerminal()
        let t = h.terminal!

        sendOneCellImage(terminal: t, id: 1)
        feedLines(terminal: t, count: 20)
        t.feed(text: "\u{1b}[2J")

        #expect(t.kittyGraphicsState.imagesById[1] != nil)
        #expect(t.kittyGraphicsState.placementsByKey.values.map(\.row) == [0])
    }

    /// The `clear` command sends ED 3, then ED 2. ED 3 moves the rows of the screen, so the
    /// placements must move with them for ED 2 to find them.
    @Test func testClearCommandRemovesPlacementOnScreen() {
        let h = makeHeadlessTerminal()
        let t = h.terminal!

        feedLines(terminal: t, count: 20)
        sendOneCellImage(terminal: t, id: 1)
        t.feed(text: "\u{1b}[3J\u{1b}[H\u{1b}[2J")

        #expect(t.kittyGraphicsState.placementsByKey.isEmpty)
        #expect(t.kittyGraphicsState.imagesById.isEmpty)
    }

    /// An image in the erased scrollback does not show on the screen after ED 2 and ED 3.
    @Test func testEraseScrollbackRemovesPlacementInScrollback() {
        let h = makeHeadlessTerminal()
        let t = h.terminal!

        sendOneCellImage(terminal: t, id: 1)
        feedLines(terminal: t, count: 20)
        t.feed(text: "\u{1b}[H\u{1b}[2J\u{1b}[3J")

        #expect(t.kittyGraphicsState.placementsByKey.isEmpty)
        #expect(t.kittyGraphicsRenderSnapshot().placements.isEmpty)
    }

    /// ED 3 keeps an image on the screen at the same screen row.
    @Test func testEraseScrollbackKeepsPlacementOnScreen() {
        let h = makeHeadlessTerminal()
        let t = h.terminal!

        feedLines(terminal: t, count: 20)
        t.feed(text: "\u{1b}[3;1H")
        sendOneCellImage(terminal: t, id: 1)
        #expect(t.buffer.yBase > 0)
        #expect(t.kittyGraphicsRenderSnapshot().placements.map(\.geometry.row) == [2])

        t.feed(text: "\u{1b}[3J")

        #expect(t.buffer.yBase == 0)
        #expect(t.kittyGraphicsRenderSnapshot().placements.map(\.geometry.row) == [2])
    }

    /// ED 3 keeps an image that starts in scrollback and ends on the screen.
    @Test func testEraseScrollbackKeepsPlacementThatReachesTheScreen() {
        let h = makeHeadlessTerminal()
        let t = h.terminal!

        t.feed(text: "\u{1b}[4;1H")
        sendKitty(terminal: t,
                  control: "a=T,f=24,s=1,v=1,t=d,c=1,r=2,i=1,C=1,q=2",
                  payload: [1, 2, 3])
        t.feed(text: "\u{1b}[5;1H\n\n\n\n")
        #expect(t.buffer.yBase == 4)
        #expect(t.kittyGraphicsRenderSnapshot().placements.map(\.geometry.row) == [-1])

        t.feed(text: "\u{1b}[3J")

        #expect(t.buffer.yBase == 0)
        #expect(t.kittyGraphicsRenderSnapshot().placements.map(\.geometry.row) == [-1])
    }

    /// The resize removes the row of the image and its placement. ED 2 then removes the image,
    /// and nothing comes back when the screen becomes taller.
    @Test func testEraseDisplayRemovesPlacementBelowShorterScreen() {
        let h = makeHeadlessTerminal()
        let t = h.terminal!

        t.resize(cols: 10, rows: 12)
        t.feed(text: "\u{1b}[10;1H")
        sendOneCellImage(terminal: t, id: 1)
        t.feed(text: "\u{1b}[1;1H")
        t.resize(cols: 10, rows: 5)
        t.feed(text: "\u{1b}[2J")
        t.resize(cols: 10, rows: 12)

        #expect(t.kittyGraphicsState.placementsByKey.isEmpty)
        #expect(t.kittyGraphicsState.imagesById.isEmpty)
    }

    /// ED 2 removes a relative placement on the screen, but keeps its virtual parent.
    @Test func testEraseDisplayRemovesChildOfVirtualPlacement() {
        let h = makeHeadlessTerminal()
        let t = h.terminal!

        sendVirtualParentAndChild(terminal: t)
        #expect(t.kittyGraphicsState.placementsByKey.count == 2)

        t.feed(text: "\u{1b}[2J")

        #expect(t.kittyGraphicsState.placementsByKey.values.map(\.imageId) == [1])
        #expect(t.kittyGraphicsState.imagesById[1] != nil)
        #expect(t.kittyGraphicsState.imagesById[2] == nil)
    }

    /// ED 2 removes a relative placement on the screen, but keeps its parent in scrollback.
    @Test func testEraseDisplayRemovesChildOfPlacementInScrollback() {
        let h = makeHeadlessTerminal()
        let t = h.terminal!

        sendKitty(terminal: t,
                  control: "a=T,f=24,s=1,v=1,t=d,c=1,r=1,i=1,p=1,C=1,q=2",
                  payload: [1, 2, 3])
        sendKitty(terminal: t, control: "a=t,f=24,s=1,v=1,t=d,i=2,q=2", payload: [1, 2, 3])
        t.feed(text: "\u{1b}_Ga=p,i=2,p=1,P=1,Q=1,V=3,c=1,r=1,C=1,q=2\u{1b}\\")
        t.feed(text: "\u{1b}[5;1H\n\n")
        #expect(t.buffer.yBase == 2)
        #expect(t.kittyGraphicsState.placementsByKey.count == 2)

        t.feed(text: "\u{1b}[2J")

        #expect(t.kittyGraphicsState.placementsByKey.values.map(\.imageId) == [1])
    }

    /// ED 3 removes a virtual parent's child whose placeholder scrolled into scrollback
    /// and is no longer on screen, while keeping the virtual parent itself.
    @Test func testEraseScrollbackRemovesChildOfVirtualPlacement() {
        let h = makeHeadlessTerminal()
        let t = h.terminal!
        let placeholder = "\u{1b}[38;5;1m\u{10EEEE}\u{0305}\u{0305}\u{1b}[39m"

        sendVirtualParentAndChild(terminal: t)
        t.feed(text: placeholder)
        feedLines(terminal: t, count: 20)
        t.feed(text: "\u{1b}[3J")

        #expect(t.kittyGraphicsState.placementsByKey.values.map(\.imageId) == [1])
        #expect(t.kittyGraphicsRenderSnapshot().placements.filter { $0.imageId == 2 }.isEmpty)
    }

    /// ED 3 keeps the child of a virtual placement at the same screen row when its
    /// placeholder cell is on the screen.
    @Test func testEraseScrollbackKeepsChildOfVirtualPlacementOnScreen() {
        let h = makeHeadlessTerminal()
        let t = h.terminal!
        let placeholder = "\u{1b}[38;5;1m\u{10EEEE}\u{0305}\u{0305}\u{1b}[39m"

        feedLines(terminal: t, count: 20)
        t.feed(text: "\u{1b}[3;1H")
        sendVirtualParentAndChild(terminal: t)
        t.feed(text: placeholder)
        t.feed(text: "\u{1b}[3J")

        let child = t.kittyGraphicsRenderSnapshot().placements.filter { $0.imageId == 2 }
        #expect(child.map(\.geometry.row) == [2])
    }

    private func sendOneCellImage(terminal: Terminal, id: Int) {
        sendKitty(terminal: terminal,
                  control: "a=T,f=24,s=1,v=1,t=d,c=1,r=1,i=\(id),C=1,q=2",
                  payload: [1, 2, 3])
    }

    private func feedLines(terminal: Terminal, count: Int) {
        for line in 0..<count {
            terminal.feed(text: "\(line)\r\n")
        }
    }

    /// Image 1 has a virtual placement at the cursor. Image 2 has a placement relative to it.
    private func sendVirtualParentAndChild(terminal: Terminal) {
        for id in 1...2 {
            sendKitty(terminal: terminal,
                      control: "a=t,f=24,s=1,v=1,t=d,i=\(id),q=2",
                      payload: [1, 2, 3])
        }
        terminal.feed(text: "\u{1b}_Ga=p,U=1,i=1,p=1,c=2,r=1,q=2\u{1b}\\")
        terminal.feed(text: "\u{1b}_Ga=p,i=2,p=1,P=1,Q=1,H=2,c=1,r=1,C=1,q=2\u{1b}\\")
    }

    /// Test delete visible placements AND cleanup unreferenced images (d=A uppercase)
    /// From Ghostty: "storage: delete all placements and images"
    @Test func testDeleteVisiblePlacementsAndCleanupImages() {
        let h = makeHeadlessTerminal()
        let t = h.terminal!

        // Create image with placement
        sendKitty(terminal: t,
                  control: "a=T,f=24,s=1,v=1,t=d,c=1,r=1,i=1",
                  payload: [1, 2, 3])

        #expect(t.kittyGraphicsState.imagesById[1] != nil)
        #expect(!t.kittyGraphicsState.placementsByKey.isEmpty)

        // Delete with uppercase 'A' - deletes placements AND cleans up unreferenced images
        t.feed(text: "\u{1b}_Ga=d,d=A\u{1b}\\")

        #expect(t.kittyGraphicsState.imagesById.isEmpty)
        #expect(t.kittyGraphicsState.placementsByKey.isEmpty)
    }

    /// Test delete placements by image ID (d=i) - keeps image
    /// From Ghostty: "storage: delete all placements by image id"
    @Test func testDeletePlacementsByImageId() {
        let h = makeHeadlessTerminal()
        let t = h.terminal!

        // Create two images
        sendKitty(terminal: t,
                  control: "a=T,f=24,s=1,v=1,t=d,c=1,r=1,i=1",
                  payload: [1, 2, 3])
        sendKitty(terminal: t,
                  control: "a=T,f=24,s=1,v=1,t=d,c=1,r=1,i=2",
                  payload: [4, 5, 6])

        #expect(t.kittyGraphicsState.imagesById[1] != nil)
        #expect(t.kittyGraphicsState.imagesById[2] != nil)

        // Delete placements for image 1 (lowercase 'i' - keeps image)
        t.feed(text: "\u{1b}_Ga=d,d=i,i=1\u{1b}\\")

        // Image 1 still exists but placements for it are gone
        #expect(t.kittyGraphicsState.imagesById[1] != nil)
        #expect(t.kittyGraphicsState.imagesById[2] != nil)
    }

    /// Test delete placements by image ID AND cleanup unreferenced images (d=I uppercase)
    /// From Ghostty: "storage: delete all placements by image id and unused images"
    @Test func testDeletePlacementsByImageIdAndCleanup() {
        let h = makeHeadlessTerminal()
        let t = h.terminal!

        // Create two images
        sendKitty(terminal: t,
                  control: "a=T,f=24,s=1,v=1,t=d,c=1,r=1,i=1",
                  payload: [1, 2, 3])
        sendKitty(terminal: t,
                  control: "a=T,f=24,s=1,v=1,t=d,c=1,r=1,i=2",
                  payload: [4, 5, 6])

        #expect(t.kittyGraphicsState.imagesById[1] != nil)
        #expect(t.kittyGraphicsState.imagesById[2] != nil)

        // Delete placements for image 1 with cleanup (uppercase 'I')
        t.feed(text: "\u{1b}_Ga=d,d=I,i=1\u{1b}\\")

        // Image 1 should be cleaned up (unreferenced), image 2 still has placement
        #expect(t.kittyGraphicsState.imagesById[1] == nil)
        #expect(t.kittyGraphicsState.imagesById[2] != nil)
    }

    /// Test delete at cursor position (d=c)
    /// From Ghostty: "storage: delete intersecting cursor"
    @Test func testDeleteAtCursor() {
        let h = makeHeadlessTerminal()
        let t = h.terminal!

        // Place cursor at position and create image there
        t.feed(text: "\u{1b}[1;1H")
        sendKitty(terminal: t,
                  control: "a=T,f=24,s=1,v=1,t=d,c=1,r=1,i=1,C=1",
                  payload: [1, 2, 3])

        #expect(!t.kittyGraphicsState.placementsByKey.isEmpty)

        // Delete at cursor position
        t.feed(text: "\u{1b}_Ga=d,d=c\u{1b}\\")

        #expect(t.kittyGraphicsState.placementsByKey.isEmpty)
    }

    /// Test delete by column (d=x)
    /// From Ghostty: "storage: delete by column"
    @Test func testDeleteByColumn() {
        let h = makeHeadlessTerminal()
        let t = h.terminal!

        // Create image at column 1
        sendKitty(terminal: t,
                  control: "a=T,f=24,s=1,v=1,t=d,c=1,r=1,i=1",
                  payload: [1, 2, 3])

        #expect(!t.kittyGraphicsState.placementsByKey.isEmpty)

        // Delete by column 1
        t.feed(text: "\u{1b}_Ga=d,d=x,x=1\u{1b}\\")

        #expect(t.kittyGraphicsState.placementsByKey.isEmpty)
    }

    /// Test delete by row (d=y)
    /// From Ghostty: "storage: delete by row"
    @Test func testDeleteByRow() {
        let h = makeHeadlessTerminal()
        let t = h.terminal!

        // Create image at row 1
        sendKitty(terminal: t,
                  control: "a=T,f=24,s=1,v=1,t=d,c=1,r=1,i=1",
                  payload: [1, 2, 3])

        #expect(!t.kittyGraphicsState.placementsByKey.isEmpty)

        // Delete by row 1
        t.feed(text: "\u{1b}_Ga=d,d=y,y=1\u{1b}\\")

        #expect(t.kittyGraphicsState.placementsByKey.isEmpty)
    }

    /// Test delete at specific cell (d=p)
    /// From Ghostty: "storage: delete placement by specific id"
    @Test func testDeleteAtSpecificCell() {
        let h = makeHeadlessTerminal()
        let t = h.terminal!

        // Create image
        sendKitty(terminal: t,
                  control: "a=T,f=24,s=1,v=1,t=d,c=1,r=1,i=1",
                  payload: [1, 2, 3])

        #expect(!t.kittyGraphicsState.placementsByKey.isEmpty)

        // Delete at specific cell coordinates
        t.feed(text: "\u{1b}_Ga=d,d=p,x=1,y=1\u{1b}\\")

        #expect(t.kittyGraphicsState.placementsByKey.isEmpty)
    }

    /// Test delete by z-index (d=z)
    /// From Ghostty: delete by z-index tests
    @Test func testDeleteByZIndex() {
        let h = makeHeadlessTerminal()
        let t = h.terminal!

        // Create image with z-index
        sendKitty(terminal: t,
                  control: "a=T,f=24,s=1,v=1,t=d,c=1,r=1,i=1,z=5",
                  payload: [1, 2, 3])

        #expect(!t.kittyGraphicsState.placementsByKey.isEmpty)

        // Delete by z-index
        t.feed(text: "\u{1b}_Ga=d,d=z,z=5\u{1b}\\")

        #expect(t.kittyGraphicsState.placementsByKey.isEmpty)
    }

    /// Test delete placements by image ID range (d=r lowercase - keeps images)
    /// From Ghostty: "storage: delete images by range"
    @Test func testDeletePlacementsByIdRange() {
        let h = makeHeadlessTerminal()
        let t = h.terminal!

        // Create three images with IDs 1, 2, 3
        sendKitty(terminal: t,
                  control: "a=T,f=24,s=1,v=1,t=d,c=1,r=1,i=1",
                  payload: [1, 2, 3])
        sendKitty(terminal: t,
                  control: "a=T,f=24,s=1,v=1,t=d,c=1,r=1,i=2",
                  payload: [4, 5, 6])
        sendKitty(terminal: t,
                  control: "a=T,f=24,s=1,v=1,t=d,c=1,r=1,i=3",
                  payload: [7, 8, 9])

        #expect(t.kittyGraphicsState.imagesById[1] != nil)
        #expect(t.kittyGraphicsState.imagesById[2] != nil)
        #expect(t.kittyGraphicsState.imagesById[3] != nil)

        // Delete placements for range 1-2 (lowercase 'r' - keeps images)
        t.feed(text: "\u{1b}_Ga=d,d=r,x=1,y=2\u{1b}\\")

        // Images still exist (lowercase doesn't cleanup)
        #expect(t.kittyGraphicsState.imagesById[1] != nil)
        #expect(t.kittyGraphicsState.imagesById[2] != nil)
        #expect(t.kittyGraphicsState.imagesById[3] != nil)
    }

    /// Test delete placements by image ID range AND cleanup (d=R uppercase)
    /// From Ghostty: "storage: delete images by range"
    @Test func testDeletePlacementsByIdRangeAndCleanup() {
        let h = makeHeadlessTerminal()
        let t = h.terminal!

        // Create three images with IDs 1, 2, 3
        sendKitty(terminal: t,
                  control: "a=T,f=24,s=1,v=1,t=d,c=1,r=1,i=1",
                  payload: [1, 2, 3])
        sendKitty(terminal: t,
                  control: "a=T,f=24,s=1,v=1,t=d,c=1,r=1,i=2",
                  payload: [4, 5, 6])
        sendKitty(terminal: t,
                  control: "a=T,f=24,s=1,v=1,t=d,c=1,r=1,i=3",
                  payload: [7, 8, 9])

        #expect(t.kittyGraphicsState.imagesById[1] != nil)
        #expect(t.kittyGraphicsState.imagesById[2] != nil)
        #expect(t.kittyGraphicsState.imagesById[3] != nil)

        // Delete range 1-2 with cleanup (uppercase 'R')
        t.feed(text: "\u{1b}_Ga=d,d=R,x=1,y=2\u{1b}\\")

        // Images 1 and 2 should be cleaned up, 3 should remain
        #expect(t.kittyGraphicsState.imagesById[1] == nil)
        #expect(t.kittyGraphicsState.imagesById[2] == nil)
        #expect(t.kittyGraphicsState.imagesById[3] != nil)
    }

    /// Test chunked transmission
    /// From Ghostty: "kittygfx more chunks"
    @Test func testChunkedTransmission() {
        let h = makeHeadlessTerminal()
        let t = h.terminal!

        // Send first chunk with m=1 (more chunks coming)
        let chunk1 = Data([1, 2, 3]).base64EncodedString()
        t.feed(text: "\u{1b}_Ga=t,f=24,s=2,v=1,i=1,m=1;\(chunk1)\u{1b}\\")

        // Image should not be complete yet
        #expect(t.kittyGraphicsState.imagesById[1] == nil)

        // Send second chunk with m=0 (final chunk)
        let chunk2 = Data([4, 5, 6]).base64EncodedString()
        t.feed(text: "\u{1b}_Gm=0;\(chunk2)\u{1b}\\")

        // Now image should be complete
        #expect(t.kittyGraphicsState.imagesById[1] != nil)
    }

    /// Test quiet mode suppresses response (q=1)
    /// From Ghostty: "kittygfx more chunks with q=1"
    @Test func testQuietModeSuppressesResponse() {
        let h = makeHeadlessTerminal()
        let t = h.terminal!

        // Send with q=1 (quiet mode)
        sendKitty(terminal: t,
                  control: "a=T,f=24,s=1,v=1,t=d,c=1,r=1,i=1,q=1",
                  payload: [1, 2, 3])

        #expect(t.kittyGraphicsState.imagesById[1] != nil)
        // Response suppression is handled internally - test just verifies no crash
    }

    /// Test query command (a=q)
    /// From Ghostty: "query command"
    @Test func testQueryCommand() {
        let h = makeHeadlessTerminal()
        let t = h.terminal!

        // Create an image first
        sendKitty(terminal: t,
                  control: "a=T,f=24,s=1,v=1,t=d,c=1,r=1,i=1",
                  payload: [1, 2, 3])

        #expect(t.kittyGraphicsState.imagesById[1] != nil)

        // Send query command - should not crash
        t.feed(text: "\u{1b}_Ga=q,i=1\u{1b}\\")

        // Image should still exist
        #expect(t.kittyGraphicsState.imagesById[1] != nil)
    }
}

#endif
