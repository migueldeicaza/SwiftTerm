/// Native mouse pointer shapes understood by OSC 22.
///
/// Includes all 34 standard Kitty/W3C CSS pointer shapes plus `hidden` (CSS
/// `none`), which is an extension. Applications must query support before using
/// `none`: hosts without a native pointer implementation advertise no shapes.
public enum MousePointerShape: String, CaseIterable, Sendable {
    case defaultShape = "default"
    case contextMenu = "context-menu"
    case help, pointer, progress, wait, cell, crosshair, text
    case verticalText = "vertical-text"
    case alias, copy, move
    case noDrop = "no-drop"
    case notAllowed = "not-allowed"
    case grab, grabbing
    case allScroll = "all-scroll"
    case colResize = "col-resize", rowResize = "row-resize"
    case nResize = "n-resize", eResize = "e-resize", sResize = "s-resize", wResize = "w-resize"
    case neResize = "ne-resize", nwResize = "nw-resize", seResize = "se-resize", swResize = "sw-resize"
    case ewResize = "ew-resize", nsResize = "ns-resize"
    case neswResize = "nesw-resize", nwseResize = "nwse-resize"
    case zoomIn = "zoom-in", zoomOut = "zoom-out"
    /// CSS `none`. This is an extension to the Kitty list.
    case hidden = "none"

    /// Resolves a canonical CSS name or xterm/foot alias from raw UTF-8 bytes.
    ///
    /// Returns `nil` if `bytes` is empty or contains any byte outside ASCII
    /// `a-z`, `0-9`, `_`, and `-`.
    public static func named(_ bytes: ArraySlice<UInt8>) -> MousePointerShape? {
        guard !bytes.isEmpty, bytes.count <= 20 else { return nil }
        for byte in bytes {
            let valid = (0x61...0x7a).contains(byte)
                || (0x30...0x39).contains(byte)
                || byte == 0x5f
                || byte == 0x2d
            if !valid { return nil }
        }
        return lookupValidatedASCII(String(decoding: bytes, as: UTF8.self))
    }

    /// Resolves a canonical CSS name or xterm/foot alias from a substring.
    public static func named(_ name: Substring) -> MousePointerShape? {
        let utf8 = name.utf8
        guard !utf8.isEmpty, utf8.count <= 20 else { return nil }
        for byte in utf8 {
            let valid = (0x61...0x7a).contains(byte)
                || (0x30...0x39).contains(byte)
                || byte == 0x5f
                || byte == 0x2d
            if !valid { return nil }
        }
        return lookupValidatedASCII(String(name))
    }

    private static func lookupValidatedASCII(_ name: String) -> MousePointerShape? {
        if let canonical = MousePointerShape(rawValue: name) {
            return canonical
        }
        switch name {
        case "left_ptr": return .defaultShape
        case "question_arrow": return .help
        case "hand": return .pointer
        case "left_ptr_watch": return .progress
        case "watch": return .wait
        case "cross": return .crosshair
        case "xterm": return .text
        case "dnd-link": return .alias
        case "dnd-copy": return .copy
        case "dnd-move": return .move
        case "dnd-no-drop": return .noDrop
        case "hand1": return .grab
        case "right_side": return .eResize
        case "top_side": return .nResize
        case "top_right_corner": return .neResize
        case "top_left_corner": return .nwResize
        case "bottom_side": return .sResize
        case "bottom_right_corner": return .seResize
        case "bottom_left_corner": return .swResize
        case "left_side": return .wResize
        case "fleur": return .allScroll
        case "crossed_circle": return .notAllowed
        default: return nil
        }
    }
}

extension Terminal {
    private static let maximumOsc22PayloadBytes = 4096
    private static let maximumPointerShapeStackDepth = 16

    /// The application's pointer shape for the active screen, or nil when the
    /// host should use its usual pointer. Read while holding `terminalLock`.
    public var mousePointerShape: MousePointerShape? {
        buffer.mousePointerShapes.last ?? nil
    }

    /// Empties both pointer-shape stacks and notifies the delegate if the
    /// active shape changes. Hold `terminalLock`, as for other direct terminal
    /// operations.
    public func resetMousePointerShapes() {
        let previous = mousePointerShape
        normalBuffer.mousePointerShapes.removeAll()
        altBuffer.mousePointerShapes.removeAll()
        if mousePointerShape != previous {
            tdel?.mousePointerShapeChanged(source: self)
        }
    }

    private func supportsMousePointerShape(_ shape: MousePointerShape) -> Bool {
        tdel?.supportsMousePointerShape(source: self, shape: shape) ?? false
    }

    func oscMousePointerShape(_ data: ArraySlice<UInt8>, terminator: UInt8) {
        guard data.count <= Self.maximumOsc22PayloadBytes else { return }

        let first = data.first
        let isQuery = first == UInt8(ascii: "?")
        let isPush = first == UInt8(ascii: ">")
        let isPop = first == UInt8(ascii: "<")
        let isExplicitSet = first == UInt8(ascii: "=")
        let payload = (isQuery || isPush || isPop || isExplicitSet) ? data.dropFirst() : data

        if isQuery {
            let items = payload.split(separator: UInt8(ascii: ","), omittingEmptySubsequences: false)
            var replies: [String] = []
            replies.reserveCapacity(items.count)
            for item in items {
                if item.elementsEqual("__current__".utf8) {
                    replies.append(mousePointerShape?.rawValue ?? "0")
                } else if item.elementsEqual("__default__".utf8) {
                    replies.append(supportsMousePointerShape(.text) ? "text" : "0")
                } else if item.elementsEqual("__grabbed__".utf8) {
                    replies.append(supportsMousePointerShape(.defaultShape) ? "default" : "0")
                } else if let shape = MousePointerShape.named(item), supportsMousePointerShape(shape) {
                    replies.append("1")
                } else {
                    replies.append("0")
                }
            }
            let ending = terminator == ControlCodes.BEL ? "\u{7}" : "\u{1b}\\"
            sendResponse("\u{1b}]22;" + replies.joined(separator: ",") + ending)
            return
        }

        let previous = mousePointerShape
        if isPop {
            _ = buffer.mousePointerShapes.popLast()
        } else if isPush {
            let items = payload.split(separator: UInt8(ascii: ","), omittingEmptySubsequences: false)
            let surviving: ArraySlice<ArraySlice<UInt8>>
            if items.count >= Self.maximumPointerShapeStackDepth {
                buffer.mousePointerShapes.removeAll(keepingCapacity: true)
                surviving = items.suffix(Self.maximumPointerShapeStackDepth)
            } else {
                surviving = items[...]
            }
            for item in surviving {
                let entry: MousePointerShape?
                if let shape = MousePointerShape.named(item), supportsMousePointerShape(shape) {
                    entry = shape
                } else {
                    entry = nil
                }
                if buffer.mousePointerShapes.count == Self.maximumPointerShapeStackDepth {
                    buffer.mousePointerShapes.removeFirst()
                }
                buffer.mousePointerShapes.append(entry)
            }
        } else if payload.isEmpty {
            if !buffer.mousePointerShapes.isEmpty {
                buffer.mousePointerShapes[buffer.mousePointerShapes.count - 1] = nil
            }
        } else if !payload.contains(UInt8(ascii: ",")),
                  let shape = MousePointerShape.named(payload),
                  supportsMousePointerShape(shape) {
            if buffer.mousePointerShapes.isEmpty {
                buffer.mousePointerShapes.append(shape)
            } else {
                buffer.mousePointerShapes[buffer.mousePointerShapes.count - 1] = shape
            }
        }

        if mousePointerShape != previous {
            tdel?.mousePointerShapeChanged(source: self)
        }
    }
}
