import Testing
@testable import SwiftTerm

private final class MousePointerDelegate: TerminalDelegate {
    var supported: Set<MousePointerShape> = Set(MousePointerShape.allCases)
    var responses: [String] = []
    var rawResponses: [[UInt8]] = []
    var changes: [MousePointerShape?] = []

    func supportsMousePointerShape(source: Terminal, shape: MousePointerShape) -> Bool {
        supported.contains(shape)
    }

    func mousePointerShapeChanged(source: Terminal) {
        changes.append(source.mousePointerShape)
    }

    func send(source: Terminal, data: ArraySlice<UInt8>) {
        rawResponses.append(Array(data))
        responses.append(String(decoding: data, as: UTF8.self))
    }
}

struct MousePointerShapeTests {
    private let esc = "\u{1b}"

    private func makeTerminal() -> (Terminal, MousePointerDelegate) {
        let delegate = MousePointerDelegate()
        return (Terminal(delegate: delegate), delegate)
    }

    @Test func enumHasAll35ShapesAndAll22Aliases() {
        #expect(MousePointerShape.allCases.count == 35)
        for shape in MousePointerShape.allCases {
            let bytes = Array(shape.rawValue.utf8)
            #expect(MousePointerShape.named(bytes[...]) == shape)
            #expect(MousePointerShape.named(shape.rawValue[...]) == shape)
        }
        let aliases: [(String, MousePointerShape)] = [
            ("left_ptr", .defaultShape),
            ("question_arrow", .help),
            ("hand", .pointer),
            ("left_ptr_watch", .progress),
            ("watch", .wait),
            ("cross", .crosshair),
            ("xterm", .text),
            ("dnd-link", .alias),
            ("dnd-copy", .copy),
            ("dnd-move", .move),
            ("dnd-no-drop", .noDrop),
            ("hand1", .grab),
            ("right_side", .eResize),
            ("top_side", .nResize),
            ("top_right_corner", .neResize),
            ("top_left_corner", .nwResize),
            ("bottom_side", .sResize),
            ("bottom_right_corner", .seResize),
            ("bottom_left_corner", .swResize),
            ("left_side", .wResize),
            ("fleur", .allScroll),
            ("crossed_circle", .notAllowed),
        ]
        #expect(aliases.count == 22)
        for (alias, expected) in aliases {
            let bytes = Array(alias.utf8)
            #expect(MousePointerShape.named(bytes[...]) == expected)
            #expect(MousePointerShape.named(alias[...]) == expected)
        }
    }

    @Test func queriesReportOnlyShapesImplementedByTheHost() {
        let (terminal, delegate) = makeTerminal()
        terminal.feed(text: "\(esc)]22;?none,text,pointer,crosshair,default,unknown\(esc)\\")
        #expect(delegate.responses == ["\(esc)]22;1,1,1,1,1,0\(esc)\\"])
        delegate.supported = []
        terminal.feed(text: "\(esc)]22;?none,text\u{7}\(esc)]22;none\u{7}")
        #expect(delegate.responses.last == "\(esc)]22;0,0\u{7}")
        #expect(terminal.mousePointerShape == nil)
        #expect(delegate.changes.isEmpty)
    }

    @Test func pushUnsupportedPlaceholderAndPopRestoresBelow() {
        let (terminal, delegate) = makeTerminal()
        delegate.supported = [.pointer]
        terminal.feed(text: "\(esc)]22;=pointer\(esc)\\")
        #expect(terminal.mousePointerShape == .pointer)
        #expect(delegate.changes == [.pointer])

        // Pushing an unsupported shape pushes a nil placeholder and notifies once.
        terminal.feed(text: "\(esc)]22;>grab\(esc)\\")
        #expect(terminal.mousePointerShape == nil)
        #expect(terminal.buffer.mousePointerShapes.count == 2)
        #expect(delegate.changes == [.pointer, nil])

        // __current__ replies 0 when top is a nil placeholder.
        terminal.feed(text: "\(esc)]22;?__current__\(esc)\\")
        #expect(delegate.responses.last == "\(esc)]22;0\(esc)\\")

        // Pushing another unsupported shape keeps active shape nil without duplicate notification.
        terminal.feed(text: "\(esc)]22;>wait\(esc)\\")
        #expect(terminal.mousePointerShape == nil)
        #expect(terminal.buffer.mousePointerShapes.count == 3)
        #expect(delegate.changes == [.pointer, nil])

        // Popping wait leaves grab placeholder (still nil, no notification).
        terminal.feed(text: "\(esc)]22;<\(esc)\\")
        #expect(terminal.mousePointerShape == nil)
        #expect(delegate.changes == [.pointer, nil])

        // Popping grab placeholder restores pointer.
        terminal.feed(text: "\(esc)]22;<\(esc)\\")
        #expect(terminal.mousePointerShape == .pointer)
        #expect(delegate.changes == [.pointer, nil, .pointer])
    }

    @Test func multiPushDepthAndMixedSupportedUnsupported() {
        let (terminal, delegate) = makeTerminal()
        delegate.supported = [.pointer, .hidden]
        terminal.feed(text: "\(esc)]22;>pointer,grab,none\(esc)\\")
        #expect(terminal.buffer.mousePointerShapes.count == 3)
        #expect(terminal.mousePointerShape == .hidden)

        terminal.feed(text: "\(esc)]22;<\(esc)\\")
        #expect(terminal.buffer.mousePointerShapes.count == 2)
        #expect(terminal.mousePointerShape == nil)

        terminal.feed(text: "\(esc)]22;<\(esc)\\")
        #expect(terminal.buffer.mousePointerShapes.count == 1)
        #expect(terminal.mousePointerShape == .pointer)

        terminal.feed(text: "\(esc)]22;<\(esc)\\")
        #expect(terminal.buffer.mousePointerShapes.isEmpty)
        #expect(terminal.mousePointerShape == nil)
    }

    @Test func emptyPushPushesNilPlaceholderAndPopRestoresBelow() {
        let (terminal, delegate) = makeTerminal()
        terminal.feed(text: "\(esc)]22;>pointer\(esc)\\\(esc)]22;>\(esc)\\")
        #expect(terminal.buffer.mousePointerShapes.count == 2)
        #expect(terminal.mousePointerShape == nil)
        terminal.feed(text: "\(esc)]22;<\(esc)\\")
        #expect(terminal.mousePointerShape == .pointer)
        #expect(delegate.changes == [.pointer, nil, .pointer])
    }

    @Test func emptySetReplacesOnlyTopAndIsNoOpOnEmptyStack() {
        let (terminal, delegate) = makeTerminal()
        // Empty set on empty stack does nothing and does not notify.
        terminal.feed(text: "\(esc)]22;\(esc)\\\(esc)]22;=\(esc)\\\(esc)]22\(esc)\\")
        #expect(terminal.buffer.mousePointerShapes.isEmpty)
        #expect(terminal.mousePointerShape == nil)
        #expect(delegate.changes.isEmpty)

        // Empty set replaces only top entry, preserving entries below.
        terminal.feed(text: "\(esc)]22;>pointer\(esc)\\\(esc)]22;>none\(esc)\\")
        #expect(terminal.buffer.mousePointerShapes.count == 2)
        terminal.feed(text: "\(esc)]22;\(esc)\\")
        #expect(terminal.buffer.mousePointerShapes.count == 2)
        #expect(terminal.mousePointerShape == nil)
        terminal.feed(text: "\(esc)]22;<\(esc)\\")
        #expect(terminal.mousePointerShape == .pointer)
        #expect(terminal.buffer.mousePointerShapes.count == 1)

        // Explicit `=` empty set and bare `OSC 22 ST` also replace only the top.
        terminal.feed(text: "\(esc)]22;>crosshair\(esc)\\\(esc)]22;=\(esc)\\")
        #expect(terminal.buffer.mousePointerShapes.count == 2)
        #expect(terminal.mousePointerShape == nil)
        terminal.feed(text: "\(esc)]22;=text\(esc)\\\(esc)]22\(esc)\\")
        #expect(terminal.buffer.mousePointerShapes.count == 2)
        #expect(terminal.mousePointerShape == nil)
        terminal.feed(text: "\(esc)]22;<\(esc)\\")
        #expect(terminal.mousePointerShape == .pointer)
    }

    @Test func emptyQueryRepliesZero() {
        let (terminal, delegate) = makeTerminal()
        terminal.feed(text: "\(esc)]22;?\(esc)\\")
        #expect(delegate.responses == ["\(esc)]22;0\(esc)\\"])
    }

    @Test func aliasesResolveAndCurrentUsesCanonicalName() {
        let (terminal, delegate) = makeTerminal()
        terminal.feed(text: "\(esc)]22;xterm\(esc)\\")
        #expect(terminal.mousePointerShape == .text)

        terminal.feed(text: "\(esc)]22;?left_ptr,fleur\(esc)\\")
        #expect(delegate.responses.last == "\(esc)]22;1,1\(esc)\\")

        terminal.feed(text: "\(esc)]22;hand\(esc)\\\(esc)]22;?__current__\(esc)\\")
        #expect(terminal.mousePointerShape == .pointer)
        #expect(delegate.responses.last == "\(esc)]22;pointer\(esc)\\")
    }

    @Test func invalidBytesDoNotDropValidSiblings() {
        let (terminal, delegate) = makeTerminal()
        // Query with uppercase, space, and invalid UTF-8 byte 0xff alongside valid names.
        var queryBytes: [UInt8] = Array("\(esc)]22;?Pointer,po inter,".utf8)
        queryBytes.append(contentsOf: [0xff, 0xfe])
        queryBytes.append(contentsOf: ",text,zoom-in\(esc)\\".utf8)
        terminal.feed(buffer: queryBytes[...])
        #expect(delegate.responses == ["\(esc)]22;0,0,0,1,1\(esc)\\"])

        // Push with invalid UTF-8 and valid sibling pushes placeholders and valid shape.
        var pushBytes: [UInt8] = Array("\(esc)]22;>Pointer,".utf8)
        pushBytes.append(contentsOf: [0xff])
        pushBytes.append(contentsOf: ",zoom-in\(esc)\\".utf8)
        terminal.feed(buffer: pushBytes[...])
        #expect(terminal.buffer.mousePointerShapes == [nil, nil, .zoomIn])
        #expect(terminal.mousePointerShape == .zoomIn)
    }

    @Test func oversizedPayloadIsIgnored() {
        let (terminal, delegate) = makeTerminal()
        terminal.feed(text: "\(esc)]22;pointer\(esc)\\")
        let hugeQuery = "?" + Array(repeating: "a", count: 4096).joined()
        #expect(hugeQuery.utf8.count == 4097)
        terminal.feed(text: "\(esc)]22;\(hugeQuery)\(esc)\\")
        #expect(delegate.responses.isEmpty)

        let hugePush = ">" + Array(repeating: "none", count: 1025).joined(separator: ",")
        #expect(hugePush.utf8.count > 4096)
        terminal.feed(text: "\(esc)]22;\(hugePush)\(esc)\\")
        #expect(terminal.mousePointerShape == .pointer)
        #expect(terminal.buffer.mousePointerShapes.count == 1)
    }

    @Test func setWithMultipleNamesDoesNothing() {
        let (terminal, delegate) = makeTerminal()
        terminal.feed(text: "\(esc)]22;pointer\(esc)\\")
        terminal.feed(text: "\(esc)]22;text,none\(esc)\\\(esc)]22;=text,none\(esc)\\")
        #expect(terminal.mousePointerShape == .pointer)
        #expect(delegate.changes == [.pointer])
    }

    @Test func replyTerminatorMatchesRequestAndStays7Bit() {
        let (terminal, delegate) = makeTerminal()
        // Turn on 8-bit controls (S8C1T: ESC SP G).
        terminal.feed(text: "\(esc) G")
        #expect(terminal.cc.send8bit)

        // BEL request -> 7-bit introducer + BEL reply.
        terminal.feed(text: "\(esc)]22;?text\u{7}")
        #expect(delegate.rawResponses.last == Array("\(esc)]22;1\u{7}".utf8))

        // ESC \ request -> 7-bit introducer + ESC \ reply.
        terminal.feed(text: "\(esc)]22;?text\(esc)\\")
        #expect(delegate.rawResponses.last == Array("\(esc)]22;1\(esc)\\".utf8))

        // C1 ST (0x9c) request -> 7-bit introducer + ESC \ reply.
        var c1Request = Array("\(esc)]22;?text".utf8)
        c1Request.append(0x9c)
        terminal.feed(buffer: c1Request[...])
        #expect(delegate.rawResponses.last == Array("\(esc)]22;1\(esc)\\".utf8))
    }

    @Test func setPushPopAndResetPreserveThePreviousPointer() {
        let (terminal, delegate) = makeTerminal()
        terminal.feed(text: "\(esc)]22;pointer\(esc)\\\(esc)]22;>none\(esc)\\")
        #expect(terminal.mousePointerShape == .hidden)
        terminal.feed(text: "\(esc)]22;?__current__,__default__,__grabbed__\(esc)\\")
        #expect(delegate.responses.last == "\(esc)]22;none,text,default\(esc)\\")
        terminal.feed(text: "\(esc)]22;<ignored\(esc)\\")
        #expect(terminal.mousePointerShape == .pointer)
        terminal.feed(text: "\(esc)]22;=text\(esc)\\\(esc)]22;unknown\(esc)\\")
        #expect(terminal.mousePointerShape == .text)
        terminal.feed(text: "\(esc)]22;\(esc)\\\(esc)]22;<\(esc)\\")
        #expect(terminal.mousePointerShape == nil)
        #expect(delegate.changes == [.pointer, .hidden, .pointer, .text, nil])
    }

    @Test func pointerStacksAreIndependentOfMouseTrackingAndScreenContents() {
        let (terminal, delegate) = makeTerminal()
        defer { withExtendedLifetime(delegate) {} }
        terminal.feed(text: "\(esc)]22;pointer\(esc)\\\(esc)[?1049h")
        #expect(terminal.mousePointerShape == nil)
        terminal.feed(text: "\(esc)]22;none\(esc)\\\(esc)[?1003h\(esc)[?1003l\(esc)[2J")
        #expect(terminal.mousePointerShape == .hidden)
        // 1049l clears the alternate screen's pointer stack.
        terminal.feed(text: "\(esc)[?1049l")
        #expect(terminal.mousePointerShape == .pointer)
        terminal.feed(text: "\(esc)[?1049h")
        #expect(terminal.mousePointerShape == nil)

        // 1047l also clears the alternate screen's pointer stack.
        terminal.feed(text: "\(esc)]22;>none\(esc)\\\(esc)[?1047l")
        #expect(terminal.mousePointerShape == .pointer)
        terminal.feed(text: "\(esc)[?1047h")
        #expect(terminal.mousePointerShape == nil)
        terminal.feed(text: "\(esc)[?1047l")

        // Mode 47 keeps the alternate stack across 47l/47h.
        terminal.feed(text: "\(esc)[?47h\(esc)]22;>none\(esc)\\\(esc)[?47l")
        #expect(terminal.mousePointerShape == .pointer)
        terminal.feed(text: "\(esc)[?47h")
        #expect(terminal.mousePointerShape == .hidden)

        // Entering 1049h clears any residual alt stack left behind by mode 47.
        terminal.feed(text: "\(esc)[?47l\(esc)[?1049h")
        #expect(terminal.mousePointerShape == nil)

        terminal.feed(text: "\(esc)c")
        #expect(terminal.mousePointerShape == nil)
        terminal.feed(text: "\(esc)[?1049h")
        #expect(terminal.mousePointerShape == nil)
    }

    @Test func resetMousePointerShapesAndRisNotifyOnce() {
        let (terminal, delegate) = makeTerminal()
        terminal.feed(text: "\(esc)]22;pointer\(esc)\\\(esc)[?47h\(esc)]22;none\(esc)\\")
        delegate.changes.removeAll()

        // Direct reset empties both stacks and notifies once.
        terminal.resetMousePointerShapes()
        #expect(terminal.mousePointerShape == nil)
        #expect(delegate.changes == [nil])
        terminal.feed(text: "\(esc)[?47l")
        #expect(terminal.mousePointerShape == nil)
        #expect(delegate.changes == [nil])

        // RIS from an active alt screen with a non-nil normal screen notifies once (not twice).
        terminal.feed(text: "\(esc)]22;pointer\(esc)\\\(esc)[?1049h\(esc)]22;none\(esc)\\")
        delegate.changes.removeAll()
        terminal.feed(text: "\(esc)c")
        #expect(terminal.mousePointerShape == nil)
        #expect(delegate.changes == [nil])

        // RIS from an active alt screen whose active shape is nil (while normal has pointer)
        // does not emit a spurious normal-screen notification.
        terminal.feed(text: "\(esc)]22;pointer\(esc)\\\(esc)[?1049h")
        delegate.changes.removeAll()
        terminal.feed(text: "\(esc)c")
        #expect(terminal.mousePointerShape == nil)
        #expect(delegate.changes.isEmpty)
    }

    @Test func pushIsBoundedAndPlaceholdersCountAsEntries() {
        let (terminal, delegate) = makeTerminal()
        defer { withExtendedLifetime(delegate) {} }
        terminal.feed(text: "\(esc)]22;>pointer," + Array(repeating: "none", count: 16).joined(separator: ",") + "\(esc)\\")
        #expect(terminal.buffer.mousePointerShapes.count == 16)
        #expect(terminal.mousePointerShape == .hidden)
        // Pushing an unknown name evicts the bottom entry and pushes a nil placeholder on top.
        terminal.feed(text: "\(esc)]22;>bad\(esc)\\")
        #expect(terminal.buffer.mousePointerShapes.count == 16)
        #expect(terminal.mousePointerShape == nil)
        terminal.feed(text: "\(esc)]22;<\(esc)\\")
        #expect(terminal.buffer.mousePointerShapes.count == 15)
        #expect(terminal.mousePointerShape == .hidden)
        for _ in 0..<15 { terminal.feed(text: "\(esc)]22;<\(esc)\\") }
        #expect(terminal.buffer.mousePointerShapes.isEmpty)
        #expect(terminal.mousePointerShape == nil)
    }

    @Test func softResetAndOsc133ADoNotClearPointerShape() {
        let (terminal, delegate) = makeTerminal()
        defer { withExtendedLifetime(delegate) {} }
        terminal.feed(text: "\(esc)]22;pointer\(esc)\\")
        #expect(terminal.mousePointerShape == .pointer)

        // DECSTR (soft reset): CSI ! p
        terminal.feed(text: "\(esc)[!p")
        #expect(terminal.mousePointerShape == .pointer)

        // OSC 133;A (new shell prompt)
        terminal.feed(text: "\(esc)]133;A\(esc)\\")
        #expect(terminal.mousePointerShape == .pointer)
    }

    @Test func splitSequencesAndCustomOscHandlersKeepTheirBehavior() {
        let sequence = Array("\(esc)]22;>none\(esc)\\".utf8)
        for split in 1..<sequence.count {
            let (terminal, delegate) = makeTerminal()
            defer { withExtendedLifetime(delegate) {} }
            terminal.feed(buffer: sequence[..<split])
            // The existing OSC parser dispatches when it sees ST's ESC byte.
            if split < sequence.count - 1 { #expect(terminal.mousePointerShape == nil) }
            terminal.feed(buffer: sequence[split...])
            #expect(terminal.mousePointerShape == .hidden)
        }
        let (terminal, _) = makeTerminal()
        var overridden = false
        terminal.registerOscHandler(code: 22) { _ in overridden = true }
        terminal.feed(text: "\(esc)]22;none\(esc)\\")
        #expect(overridden && terminal.mousePointerShape == nil)
    }
}
