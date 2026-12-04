#if !SWIFTTERM_EMBEDDED
import Foundation
import XCTest

@testable import SwiftTerm

private final class SnapshotTestDelegate: TerminalDelegate {
    var responses: [String] = []
    var titles: [String] = []
    var directories: [String?] = []

    func send(source: Terminal, data: ArraySlice<UInt8>) {
        responses.append(String(decoding: data, as: UTF8.self))
    }

    func setTerminalTitle(source: Terminal, title: String) {
        titles.append(title)
    }

    func hostCurrentDirectoryUpdated(source: Terminal) {
        directories.append(source.hostCurrentDirectory)
    }

    func supportsMousePointerShape(source: Terminal, shape: MousePointerShape) -> Bool {
        true
    }
}

final class TerminalStateSnapshotTests: XCTestCase {
    private func makeTerminal(cols: Int = 80, rows: Int = 24, scrollback: Int = 500) -> (Terminal, SnapshotTestDelegate) {
        let delegate = SnapshotTestDelegate()
        var options = TerminalOptions.default
        options.cols = cols
        options.rows = rows
        options.scrollback = scrollback
        let terminal = Terminal(delegate: delegate, options: options)
        return (terminal, delegate)
    }

    func testFullRichStateRoundTripsBitIdentically() throws {
        let (termA, delegateA) = makeTerminal(cols: 40, rows: 10, scrollback: 200)
        _ = delegateA

        // 1. Produce scrollback lines, wrapped lines, CJK wide chars, multi-scalar graphemes,
        //    SGR truecolor + curly colored underline + protected text + OSC 8 hyperlinks + OSC 133 prompts.
        var script = ""
        for i in 0..<25 {
            script += "\u{1b}]133;A;cl=line\u{7}$ \u{1b}]133;B\u{7}cmd-\(i)\u{1b}]133;C\u{7}\r\n"
            script += "output-line-\(i) 漢字 👨‍👩‍👧‍👦 \u{1b}[1;3;4:3;58;2;255;128;0;38;2;10;200;50;48;5;236mstyled\u{1b}[0m\r\n"
            script += "\u{1b}]133;D;0\u{7}"
        }
        // Long soft-wrapped line at screen edge
        script += String(repeating: "W", count: 55) + "\r\n"
        // Protected text via DECSCA
        script += "\u{1b}[1\"qPROTECTED\u{1b}[0\"q normal\r\n"
        // Double-width line (DECDWL)
        script += "\u{1b}#6WIDE LINE\r\n"
        // OSC 8 closed hyperlink + still-active hyperlink
        script += "\u{1b}]8;id=doc;https://example.com/a\u{7}ClickMe\u{1b}]8;;\u{7} "
        script += "\u{1b}]8;id=open;https://example.com/live\u{7}OpenStart"
        // Custom tab stops & scroll/LR margins & saved cursor on normal buffer
        script += "\u{1b}[3;8r"
        script += "\u{1b}[?69h\u{1b}[4;35s"
        script += "\u{1b}[5;10H\u{1b}H\u{1b}7"
        // Titles + title stack + OSC 7 CWD + OSC 6 document
        script += "\u{1b}]2;OuterTitle\u{7}\u{1b}[22;0t\u{1b}]2;InnerTitle\u{7}"
        script += "\u{1b}]1;IconTitle\u{7}"
        script += "\u{1b}]7;file://host/Users/dev/project\u{7}"
        script += "\u{1b}]6;file://host/Users/dev/project/README.md\u{7}"
        // Palette + default color overrides
        script += "\u{1b}]4;5;rgb:1111/2222/3333\u{7}"
        script += "\u{1b}]10;rgb:aaaa/bbbb/cccc\u{7}"
        script += "\u{1b}]11;rgb:0101/0202/0303\u{7}"
        script += "\u{1b}]12;rgb:ffff/0000/8888\u{7}"
        // OSC 7501 program status (root + child)
        script += "\u{1b}]7501;state=working:app=claude:progress=42:title=QnVpbGRpbmc=\u{1b}\\"
        script += "\u{1b}]7501;id=sub1:state=blocked:kind=permission:msg=QWxsb3c/\u{1b}\\"
        // OSC 22 mouse pointer stack on normal screen
        script += "\u{1b}]22;>pointer,crosshair\u{7}"
        // Kitty keyboard stack on normal screen
        script += "\u{1b}[>1u\u{1b}[>5u"
        // Charsets: G0 = DEC line drawing ('0'), G1 = British ('A')
        script += "\u{1b}(0\u{1b})A"
        // Enter alternate screen, set modes, draw TUI content
        script += "\u{1b}[?1049h"
        script += "\u{1b}[?1h\u{1b}=\u{1b}[?1003h\u{1b}[?1006h\u{1b}[>1s\u{1b}[?2004h\u{1b}[?1004h\u{1b}[?67h\u{1b}[?5h\u{1b}[4h"
        script += "\u{1b}[>3u\u{1b}[>7u"
        script += "\u{1b}[?25l"
        script += "\u{1b}[6 q" // steady bar cursor
        script += "\u{1b}]22;>grab\u{7}"
        script += "\u{1b}[2;5H\u{1b}[38;2;250;50;100mALT-TUI-SCREEN"

        // Add a Kitty graphics image & placement on alternate screen (2x2 RGBA = 16 bytes)
        let pixels = Data([UInt8](repeating: 0xAA, count: 16)).base64EncodedString()
        script += "\u{1b}_Ga=T,f=32,s=2,v=2,i=42,p=7,c=2,r=2;\(pixels)\u{1b}\\"

        termA.feed(text: script)

        // Capture -> encode -> decode -> restore into fresh Terminal B
        let snapA = termA.captureStateSnapshot()
        let encoded = try snapA.encode()
        let decoded = try TerminalStateSnapshot.decode(from: encoded)
        XCTAssertEqual(decoded, snapA)

        let (termB, delegateB) = makeTerminal(cols: 80, rows: 24, scrollback: 100)
        try termB.restoreStateSnapshot(decoded)
        let snapB = termB.captureStateSnapshot()

        // Complete structural equality!
        XCTAssertEqual(snapB, snapA)
        XCTAssertEqual(termB.cols, 40)
        XCTAssertEqual(termB.rows, 10)
        XCTAssertTrue(termB.isCurrentBufferAlternate)
        XCTAssertEqual(termB.terminalTitle, "InnerTitle")
        XCTAssertEqual(termB.hostCurrentDirectory, "file://host/Users/dev/project")
        XCTAssertEqual(termB.hostCurrentDocument, "file://host/Users/dev/project/README.md")
        XCTAssertEqual(termB.mouseMode, .anyEvent)
        XCTAssertTrue(termB.mouseShiftCapture)
        XCTAssertTrue(termB.bracketedPasteMode)
        XCTAssertTrue(termB.applicationCursor)
        XCTAssertTrue(termB.backarrowKeyMode)
        XCTAssertEqual(termB.keyboardEnhancementFlags.rawValue, 7)
        XCTAssertEqual(termB.mousePointerShape, .grab)
        XCTAssertEqual(termB.programStatusRecords.count, 2)
        XCTAssertEqual(termB.programStatus(id: "sub1")?.effectiveApp, "claude")
        XCTAssertEqual(termB.kittyGraphicsState.alternate.imagesById[42]?.byteSize, 16)
        XCTAssertEqual(delegateB.titles.last, "InnerTitle")

        // Verify live continuation after restore:
        // 1) Active hyperlink continues seamlessly onto newly printed cells
        // 2) Leaving alt screen restores exact normal buffer, cursor, margins, pointer shape, Kitty keyboard stack!
        let followUp = "Tail\u{1b}]8;;\u{7}\u{1b}[?1049l\u{1b}[<u"
        termA.feed(text: followUp)
        termB.feed(text: followUp)
        XCTAssertEqual(termB.captureStateSnapshot(), termA.captureStateSnapshot())
        XCTAssertFalse(termB.isCurrentBufferAlternate)
        XCTAssertEqual(termB.mousePointerShape, .crosshair)
        XCTAssertEqual(termB.keyboardEnhancementFlags.rawValue, 1)
        _ = delegateA
        _ = delegateB
    }

    func testMidChunkedKittyGraphicsTransmissionRoundTrips() throws {
        let (termRef, _) = makeTerminal(cols: 40, rows: 10)
        let (termA, _) = makeTerminal(cols: 40, rows: 10)
        let (termB, _) = makeTerminal(cols: 40, rows: 10)

        let rawPixels = Data((0..<64).map { UInt8($0 &* 3) }) // 4x4 RGBA
        let b64 = rawPixels.base64EncodedString()
        let splitIdx = b64.index(b64.startIndex, offsetBy: b64.count / 2)
        let chunk1 = "\u{1b}_Ga=T,f=32,s=4,v=4,i=99,m=1;\(b64[..<splitIdx])\u{1b}\\"
        let chunk2 = "\u{1b}_Gm=0;\(b64[splitIdx...])\u{1b}\\"

        termRef.feed(text: chunk1)
        termRef.feed(text: chunk2)

        termA.feed(text: chunk1)
        let encoded = try termA.captureStateSnapshot().encode()
        let decoded = try TerminalStateSnapshot.decode(from: encoded)
        try termB.restoreStateSnapshot(decoded)
        termB.feed(text: chunk2)

        XCTAssertEqual(termB.captureStateSnapshot(), termRef.captureStateSnapshot())
        XCTAssertNotNil(termB.kittyGraphicsState.primary.imagesById[99])
    }

    func testByteByByteMidEscapeSequenceAndUTF8SplitsAreLossless() throws {
        // Rich byte stream exercising UTF-8 multi-byte chars, CSI SGR with colons,
        // OSC 2 title, OSC 8 hyperlink, OSC 7501 status, DCS DECRQSS, DCS XTGETTCAP,
        // and APC Kitty graphics.
        let tinyPixel = Data([255, 0, 128, 255]).base64EncodedString()
        let payloadString =
            "Aé中👨‍👩‍👧" +
            "\u{1b}[38:2:12:34:56;4:3mX" +
            "\u{1b}]2;MidSplit\u{7}" +
            "\u{1b}]8;;https://t.io\u{7}L\u{1b}]8;;\u{7}" +
            "\u{1b}]7501;state=done:app=sh\u{1b}\\" +
            "\u{1b}P$qm\u{1b}\\" +
            "\u{1b}P+q544E\u{1b}\\" +
            "\u{1b}_Ga=T,f=32,s=1,v=1,i=5;\(tinyPixel)\u{1b}\\" +
            "\u{1b}[0mEND"

        let bytes = Array(payloadString.utf8)
        let (termRef, delegateRef) = makeTerminal(cols: 40, rows: 8)
        termRef.feed(buffer: bytes[...])
        let refSnapshot = termRef.captureStateSnapshot()
        let refResponses = delegateRef.responses
        XCTAssertGreaterThanOrEqual(refResponses.count, 2, "Expected DECRQSS and XTGETTCAP responses")

        // Split at EVERY SINGLE byte offset!
        for k in 1..<bytes.count {
            let (termA, delegateA) = makeTerminal(cols: 40, rows: 8)
            termA.feed(buffer: bytes[0..<k])
            let blob = try termA.captureStateSnapshot().encode()
            let decoded = try TerminalStateSnapshot.decode(from: blob)

            let (termB, delegateB) = makeTerminal(cols: 40, rows: 8)
            try termB.restoreStateSnapshot(decoded)
            termB.feed(buffer: bytes[k...])

            let combinedResponses = delegateA.responses + delegateB.responses
            XCTAssertEqual(combinedResponses, refResponses, "Response mismatch at split byte \(k)")
            XCTAssertEqual(termB.captureStateSnapshot(), refSnapshot, "Snapshot mismatch at split byte \(k)")
        }
    }

    func testCorruptedAndTruncatedBlobsThrowCleanErrors() throws {
        XCTAssertThrowsError(try TerminalStateSnapshot.decode(from: Data())) { error in
            XCTAssertEqual(error as? TerminalStateSnapshotError, .truncated)
        }
        XCTAssertThrowsError(try TerminalStateSnapshot.decode(from: Data("BADMAGIC1234".utf8))) { error in
            XCTAssertEqual(error as? TerminalStateSnapshotError, .invalidMagic)
        }
        var badVersion = Data("SWTSNAP1".utf8)
        var v: UInt32 = 999
        withUnsafeBytes(of: &v) { badVersion.append(contentsOf: $0) }
        XCTAssertThrowsError(try TerminalStateSnapshot.decode(from: badVersion)) { error in
            XCTAssertEqual(error as? TerminalStateSnapshotError, .unsupportedVersion(999))
        }

        let (term, _) = makeTerminal(cols: 20, rows: 5)
        term.feed(text: "Hello world\r\n")
        let full = try term.captureStateSnapshot().encode()
        // Truncate at several points and verify clean .truncated / .invalidData error (never crash).
        for cut in [8, 12, 20, full.count / 2, full.count - 1] {
            XCTAssertThrowsError(try TerminalStateSnapshot.decode(from: full.prefix(cut)))
        }
    }

    /// Finding 6: Corrupt or mismatched snapshots must throw before mutating
    /// the target terminal instead of trapping out of range on next render/tab.
    func testMalformedSnapshotsThrowWithoutMutatingTerminal() throws {
        let (src, _) = makeTerminal(cols: 20, rows: 6)
        src.feed(text: "Hello\r\n")
        let base = src.captureStateSnapshot()

        let (target, _) = makeTerminal(cols: 12, rows: 4)
        target.feed(text: "KEEP_ME")
        let originalTargetSnap = target.captureStateSnapshot()

        // 1. Fewer lines than rows
        var fewLines = base
        fewLines.normalBuffer.lines = Array(fewLines.normalBuffer.lines.prefix(2))
        XCTAssertThrowsError(try target.restoreStateSnapshot(fewLines))
        XCTAssertEqual(target.captureStateSnapshot(), originalTargetSnap)

        // 2. tabStops shorter than cols
        var shortTabs = base
        shortTabs.normalBuffer.tabStops = Array(repeating: false, count: 5)
        XCTAssertThrowsError(try target.restoreStateSnapshot(shortTabs))
        XCTAssertEqual(target.captureStateSnapshot(), originalTargetSnap)

        // 3. Per-line cellCount shorter than buffer cols
        var shortLine = base
        shortLine.normalBuffer.lines[0].cellCount = 3
        shortLine.normalBuffer.lines[0].runs = [
            TerminalStateSnapshot.CellRun(count: 3, rawCell: PackedCell().rawValue)
        ]
        XCTAssertThrowsError(try target.restoreStateSnapshot(shortLine))
        XCTAssertEqual(target.captureStateSnapshot(), originalTargetSnap)

        // 4. Buffer dimensions mismatch top-level snapshot
        var wrongDims = base
        wrongDims.normalBuffer.cols = 30
        XCTAssertThrowsError(try target.restoreStateSnapshot(wrongDims))
        XCTAssertEqual(target.captureStateSnapshot(), originalTargetSnap)

        // 5. Kitty image RGBA byte count mismatch
        var badKitty = base
        badKitty.kittyGraphics.primary.images = [
            TerminalStateSnapshot.KittyImageSnapshot(
                id: 1,
                rgba: [0, 1, 2], // should be 2*2*4 = 16
                width: 2,
                height: 2,
                byteSize: 16,
                lastAccessTick: 1,
                imageNumber: nil,
                contentGeneration: 1,
                transient: false,
                animation: nil
            )
        ]
        XCTAssertThrowsError(try target.restoreStateSnapshot(badKitty))
        XCTAssertEqual(target.captureStateSnapshot(), originalTargetSnap)

        // 6. Kitty animation frame size mismatch & out-of-range currentIndex
        var badKittyAnim = base
        badKittyAnim.kittyGraphics.primary.images = [
            TerminalStateSnapshot.KittyImageSnapshot(
                id: 1,
                rgba: [UInt8](repeating: 0, count: 16),
                width: 2,
                height: 2,
                byteSize: 16,
                lastAccessTick: 1,
                imageNumber: nil,
                contentGeneration: 1,
                transient: false,
                animation: TerminalStateSnapshot.KittyAnimationSnapshot(
                    frames: [TerminalStateSnapshot.KittyAnimationFrameSnapshot(rgba: [1, 2], gapMilliseconds: 40)],
                    currentIndex: 0,
                    playbackStateRaw: 2,
                    maxLoops: 0,
                    currentLoop: 0,
                    frameShownAtNanoseconds: nil
                )
            )
        ]
        XCTAssertThrowsError(try target.restoreStateSnapshot(badKittyAnim))
        XCTAssertEqual(target.captureStateSnapshot(), originalTargetSnap)
    }

    /// Finding 8: Inline Sixel/iTerm2 raster images stored on `BufferLine.images`
    /// must round-trip losslessly across capture, encode, decode, and restore.
    func testInlineRasterImagesRoundTripLosslessly() throws {
        let (termA, _) = makeTerminal(cols: 40, rows: 10)
        let rgba: [UInt8] = (0..<(4 * 6 * 4)).map { UInt8(($0 * 7) & 0xff) }
        let raster = try XCTUnwrap(TerminalRasterImage(id: 77, width: 4, height: 6, rgba: rgba))
        termA.terminalLock.withLock {
            termA.insertRasterImage(raster, cellWidth: 2, cellHeight: 3)
        }

        let beforePlacements = termA.terminalLock.withLock { termA.rasterImagePlacements() }
        XCTAssertEqual(beforePlacements.count, 2)

        let encoded = try termA.captureStateSnapshot().encode()
        let decoded = try TerminalStateSnapshot.decode(from: encoded)

        let (termB, _) = makeTerminal(cols: 40, rows: 10)
        try termB.restoreStateSnapshot(decoded)

        let afterPlacements = termB.terminalLock.withLock { termB.rasterImagePlacements() }
        XCTAssertEqual(afterPlacements.count, beforePlacements.count)
        XCTAssertEqual(afterPlacements[0].image.id, 77)
        XCTAssertEqual(afterPlacements[0].image.width, 4)
        XCTAssertEqual(afterPlacements[0].image.height, 6)
        XCTAssertEqual(afterPlacements[0].image.rgba, rgba)
        XCTAssertTrue(afterPlacements[0].image === afterPlacements[1].image, "Stripes must share deduplicated asset")
        XCTAssertEqual(termB.allRasterImages().count, 1)
    }

    /// Finding 9: Restoring mid-synchronized-output (?2026h) re-arms the
    /// watchdog timer, and restoring a running Kitty animation re-arms its timer.
    func testRestoreRearmsSynchronizedOutputWatchdogAndKittyAnimation() throws {
        // 1. Synchronized output watchdog re-arming
        let (termA, _) = makeTerminal(cols: 40, rows: 10)
        termA.feed(text: "\u{1b}[?2026hFROZEN")
        XCTAssertTrue(termA.synchronizedOutputActive)

        let blob = try termA.captureStateSnapshot().encode()
        let decoded = try TerminalStateSnapshot.decode(from: blob)

        let (termB, _) = makeTerminal(cols: 40, rows: 10)
        termB.synchronizedOutputTimeoutSeconds = 0.05
        try termB.restoreStateSnapshot(decoded)
        XCTAssertTrue(termB.synchronizedOutputActive)

        let deadline = Date().addingTimeInterval(2.0)
        while termB.synchronizedOutputActive && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        XCTAssertFalse(termB.synchronizedOutputActive, "Watchdog must unfreeze restored ?2026h state")

        // 2. Running Kitty animation timer re-arming
        let (animA, _) = makeTerminal(cols: 40, rows: 10)
        let frame1 = Data([255, 0, 0, 255]).base64EncodedString()
        let frame2 = Data([0, 255, 0, 255]).base64EncodedString()
        // Transmit 1x1 image (id=7), add second frame with 20ms gap, start running (s=3).
        animA.feed(text: "\u{1b}_Ga=T,f=32,s=1,v=1,i=7,c=1,r=1;\(frame1)\u{1b}\\")
        animA.feed(text: "\u{1b}_Ga=f,f=32,s=1,v=1,i=7,z=20;\(frame2)\u{1b}\\")
        animA.feed(text: "\u{1b}_Ga=a,i=7,s=3,z=20,v=1;\u{1b}\\")

        let animBlob = try animA.captureStateSnapshot().encode()
        let animDecoded = try TerminalStateSnapshot.decode(from: animBlob)

        let (animB, _) = makeTerminal(cols: 40, rows: 10)
        try animB.restoreStateSnapshot(animDecoded)
        let initialGeneration = animB.kittyGraphicsState.primary.imagesById[7]?.contentGeneration

        let animDeadline = Date().addingTimeInterval(2.0)
        var advanced = false
        while Date() < animDeadline {
            if let gen = animB.kittyGraphicsState.primary.imagesById[7]?.contentGeneration,
               gen != initialGeneration {
                advanced = true
                break
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        XCTAssertTrue(advanced, "Restored running Kitty animation timer must advance frames")
    }

    /// Finding 10: Encoder and decoder must enforce identical limits and reject
    /// out-of-Int32 values instead of silently clamping or emitting undecodable data.
    func testEncodeEnforcesDecoderLimitsAndRejectsInt32Overflow() throws {
        let (term, _) = makeTerminal(cols: 20, rows: 5)
        let base = term.captureStateSnapshot()

        // 1. Out-of-Int32 range must throw instead of silently clamping.
        var overflow = base
        overflow.scrollbackLimit = Int(Int32.max) + 1
        XCTAssertThrowsError(try overflow.encode())

        // 2. Exceeding keyboard stack limit must throw on encode.
        var deepStack = base
        deepStack.keyboardModeNormal.stack = Array(
            repeating: KittyKeyboardFlags(rawValue: 1),
            count: TerminalStateSnapshot.Limits.maxKeyboardStackDepth + 1
        )
        XCTAssertThrowsError(try deepStack.encode())

        // 3. Exceeding semantic marks limit per line must throw on encode.
        var manyMarks = base
        manyMarks.normalBuffer.lines[0].semanticMarks = Array(
            repeating: SemanticMark(kind: .initial, column: 0, group: 1),
            count: TerminalStateSnapshot.Limits.maxSemanticMarksPerLine + 1
        )
        XCTAssertThrowsError(try manyMarks.encode())
    }

#if os(macOS)
    /// Finding 7: Restoring a differently-sized snapshot into a laid-out
    /// `TerminalView` reconciles the terminal grid to match the view bounds.
    @MainActor
    func testAppleTerminalViewRestoreReconcilesGridSizeToBounds() throws {
        let (src, _) = makeTerminal(cols: 120, rows: 40)
        src.feed(text: "WIDE_SNAPSHOT_CONTENT\r\n")
        let encoded = try src.captureStateSnapshot().encode()
        let decoded = try TerminalStateSnapshot.decode(from: encoded)

        let view = TerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 360))
        view.layoutSubtreeIfNeeded()
        let expectedDims = view.terminalDimensions
        XCTAssertNotEqual(expectedDims.cols, 120)

        try view.restoreStateSnapshot(decoded)
        let actualDims = view.terminalDimensions
        XCTAssertEqual(actualDims.cols, expectedDims.cols)
        XCTAssertEqual(actualDims.rows, expectedDims.rows)
    }
#endif
}
#endif
