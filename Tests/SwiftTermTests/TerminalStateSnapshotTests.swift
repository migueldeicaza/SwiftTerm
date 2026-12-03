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
        let encoded = snapA.encode()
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
        let encoded = termA.captureStateSnapshot().encode()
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
            let blob = termA.captureStateSnapshot().encode()
            let decoded = try TerminalStateSnapshot.decode(from: blob)

            let (termB, delegateB) = makeTerminal(cols: 40, rows: 8)
            try termB.restoreStateSnapshot(decoded)
            termB.feed(buffer: bytes[k...])

            let combinedResponses = delegateA.responses + delegateB.responses
            XCTAssertEqual(combinedResponses, refResponses, "Response mismatch at split byte \(k)")
            XCTAssertEqual(termB.captureStateSnapshot(), refSnapshot, "Snapshot mismatch at split byte \(k)")
        }
    }

    func testCorruptedAndTruncatedBlobsThrowCleanErrors() {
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
        let full = term.captureStateSnapshot().encode()
        // Truncate at several points and verify clean .truncated / .invalidData error (never crash).
        for cut in [8, 12, 20, full.count / 2, full.count - 1] {
            XCTAssertThrowsError(try TerminalStateSnapshot.decode(from: full.prefix(cut)))
        }
    }
}
#endif
