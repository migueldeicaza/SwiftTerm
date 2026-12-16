//
//  EscapeSequenceParser.swift
//  SwiftTerm
//
//  Created by Miguel de Icaza on 3/28/19.
//  Copyright © 2019 Miguel de Icaza. All rights reserved.
//
// The state machien has been extended to allow ":" in the CSI Param state to initiate a new
// parameter value.   This is strictly not part of the spec, but necessary to parse the
// color scheme CSI [ 48:2:R:G:B m sequence which uses ":" instead of the more common ";"
//
// Alternative approaches:
//   * only allow ":" as a CsiParam if the first param is a 48/38.
//   * create an additiona "ignoredBuffer" that is passed to functions interested in those,
//     and this could be one of those.   Would be a little stricter, and probably better

#if !SWIFTTERM_EMBEDDED
import Foundation
#endif
#if canImport(os) && !SWIFTTERM_EMBEDDED
import os
#endif

enum ParserState : UInt8 {
    case ground = 0
    case escape
    case escapeIntermediate
    case csiEntry
    case csiParam
    case csiIntermediate
    case csiIgnore
    case sosPmApcString
    case oscString
    case apcString
    case dcsEntry
    case dcsParam
    case dcsIgnore
    case dcsIntermediate
    case dcsPassthrough
    /// OSC 7501 or OSC 7577 ended with ESC and needs the next byte to complete ST.
    case strictOscEscape
}

typealias cstring = [UInt8]

class ParsingState {
    var position: Int
    var code: UInt8
    var currentState: ParserState
    var print: Int
    var dcs: Int
    var osc: cstring
    var apc: cstring
    var collect: cstring
    var parameters: [Int32]
    var abort: Bool
    
    init ()
    {
        position = 0
        code = 0
        currentState = .ground
        print = 0
        dcs = 0
        osc = []
        apc = []
        collect = []
        parameters = []
        abort = false
    }
}

enum ParserAction : UInt8 {
    case ignore = 0
    case error
    case print
    case execute
    case oscStart
    case oscPut
    case oscEnd
    case csiDispatch
    case param
    case collect
    case escDispatch
    case clear
    case dcsHook
    case dcsPut
    case dcsUnhook
    /// The transition table does not produce this action. This case makes all
    /// four-bit values valid before `decode` reinterprets one as an action.
    case reserved
}

extension ParserAction {
    /// Decodes the action nibble from a transition-table entry.
    @inline(__always)
    static func decode (_ raw: UInt8) -> ParserAction {
        assert (ParserAction (rawValue: raw) != nil)
        return unsafeBitCast (raw, to: ParserAction.self)
    }
}

final class TransitionTable: Sendable {
    // data is packed like this:
    // currentState << 8 | characterCode  -->  action << 4 | nextState
    let table: [UInt8]
    
    fileprivate init (_ table: [UInt8])
    {
        self.table = table
    }

    subscript (idx: Int) -> UInt8 {
        table [idx]
    }
}

fileprivate struct TransitionTableBuilder {
    var table: [UInt8]

    init (len: Int)
    {
        table = Array.init (repeating: 0, count: len)
    }
    
    mutating func add (code: UInt8, state: ParserState, action: ParserAction, next: ParserState)
    {
        let v = (UInt8 (action.rawValue) << 4) | next.rawValue
        table [(Int (state.rawValue) << 8) | Int(code)] = v
    }
    
    mutating func add (codes: [UInt8], state: ParserState, action: ParserAction, next: ParserState)
    {
        for c in codes {
            add (code: c, state: state, action: action, next: next)
        }
    }
}

protocol  DcsHandler {
    func hook (collect: cstring, parameters: CsiParameters,  flag: UInt8)
    func put (data : ArraySlice<UInt8>)
    func unhook ()
}

/// One OSC sequence observed at the parser boundary.
///
/// The payload is an owned copy. It stays valid after parser dispatch returns.
public struct TerminalOscEvent: Equatable, Sendable {
    /// The numeric OSC command.
    public let code: Int

    /// The bytes after the OSC command and separator.
    public let payload: [UInt8]

    /// The cursor position when the parser receives this OSC sequence.
    public let cursor: Position

    public init(
        code: Int,
        payload: [UInt8],
        cursor: Position = Position(col: 0, row: 0)
    ) {
        self.code = code
        self.payload = payload
        self.cursor = cursor
    }
}

/// Keeps one OSC event observation active.
///
/// Retain this value for as long as events are required. Deinitialization calls
/// ``cancel()``. Cancellation is idempotent. A delivery that already passed
/// its cancellation check can finish, but cancellation suppresses later
/// queued deliveries.
public final class TerminalOscObservation: Sendable {
    private let cancellation: @Sendable () -> Void

    fileprivate init(cancellation: @escaping @Sendable () -> Void) {
        self.cancellation = cancellation
    }

    /// Stops this observation.
    public func cancel() {
        cancellation()
    }

    deinit {
        cancellation()
    }
}

/// Copies parser events and sends them on a serial queue.
final class TerminalOscEventDispatcher: @unchecked Sendable {
    private struct Registration: Sendable {
        let id: UInt64
        /// The OSC codes to observe, or nil for every code.
        let codes: Set<Int>?
        let handler: @Sendable (TerminalOscEvent) -> Void

        func accepts(_ code: Int) -> Bool {
            codes?.contains(code) ?? true
        }
    }

    private struct State {
        var nextID: UInt64 = 0
        var registrations: [Registration] = []
    }

#if SWIFTTERM_EMBEDDED
    private var state = State()
#else
    private let state = Locked(State())
    /// The number of registrations, so that `publish` can skip the lock
    /// when there are no observers. Change it only while `state` is locked.
    private let registrationCount = LockedCount()
    private let deliveryQueue = TerminalCallbackQueue(label: "org.tirania.SwiftTerm.osc-events")
#endif

    func observe(
        codes: Set<Int>? = nil,
        _ handler: @escaping @Sendable (TerminalOscEvent) -> Void
    ) -> TerminalOscObservation {
#if SWIFTTERM_EMBEDDED
        let id = state.nextID
        state.nextID &+= 1
        state.registrations.append(Registration(id: id, codes: codes, handler: handler))
        return TerminalOscObservation { [self] in cancel(id: id) }
#else
        let id = state.withLock { state in
            let id = state.nextID
            state.nextID &+= 1
            state.registrations.append(Registration(id: id, codes: codes, handler: handler))
            registrationCount.store(state.registrations.count)
            return id
        }

        return TerminalOscObservation { [weak self] in
            self?.cancel(id: id)
        }
#endif
    }

    func publish(code: Int, payload: ArraySlice<UInt8>, cursor: Position) {
        // Copy the payload only for the observers of this code.
#if SWIFTTERM_EMBEDDED
        let registrations = state.registrations.filter { $0.accepts(code) }
#else
        guard registrationCount.value > 0 else { return }
        let registrations = state.withLock { $0.registrations.filter { $0.accepts(code) } }
#endif
        guard !registrations.isEmpty else { return }
        let event = TerminalOscEvent(code: code, payload: Array(payload), cursor: cursor)

#if SWIFTTERM_EMBEDDED
        for registration in registrations {
            if state.registrations.contains(where: { $0.id == registration.id }) {
                registration.handler(event)
            }
        }
#else
        let deliver: @Sendable () -> Void = { [self] in
            for registration in registrations {
                let isActive = state.withLock { state in
                    state.registrations.contains { $0.id == registration.id }
                }
                if isActive {
                    registration.handler(event)
                }
            }
        }
#if os(WASI)
        deliveryQueue.async(byteCount: event.payload.count, execute: deliver)
#else
        deliveryQueue.async(execute: deliver)
#endif
#endif
    }

    private func cancel(id: UInt64) {
#if SWIFTTERM_EMBEDDED
        state.registrations.removeAll { $0.id == id }
#else
        state.withLock { state in
            state.registrations.removeAll { $0.id == id }
            registrationCount.store(state.registrations.count)
        }
#endif
    }

#if os(WASI) && !SWIFTTERM_EMBEDDED
    func clearHostEvents() { deliveryQueue.clear() }
    func takeHostEventOverflow() -> Bool { deliveryQueue.takeOverflow() }
    func pollHostEvents() -> Bool { deliveryQueue.poll() }
#endif

    func clearEmbeddedOscObservers() {
#if SWIFTTERM_EMBEDDED
        state.registrations.removeAll()
#endif
    }
}

/// The engine that drives the parsing of the data stream for the terminal.
///
/// It is used by the ``Terminal`` to interpret the sequence of bytes coming, and
/// it is possible for users to hook up Operating System Command handlers (OSC -
/// they begin with the two byte sequence ESC and ]).   These are typically used
/// to implement custom communication channels.
///
final class EscapeSequenceParser {
#if canImport(os) && !SWIFTTERM_EMBEDDED
    private static let profileLog = OSLog(subsystem: "org.tirania.SwiftTerm", category: "ParserProfile")
    private static let profileEnabled = ProcessInfo.processInfo.environment["SWIFTTERM_PROFILE"] == "1"
#endif
    
    static func r (low: UInt8, high: UInt8) -> [UInt8]
    {
        let c = high-low
        var ret = [UInt8]()
        for x in 0..<c {
            ret.append(low + x)
        }
        return ret;
    }
    
    static func rinclusive (low: ParserState, high: ParserState)-> [ParserState]
    {
        let c = high.rawValue-low.rawValue
        var ret = [ParserState]()
        for x in 0...c {
            ret.append(ParserState (rawValue: low.rawValue + x)!)
        }
        return ret;
    }
    
    static let NonAsciiPrintable : UInt8 = 0xa0
    
    static func buildVt500TransitionTable () -> TransitionTable
    {
        var table = TransitionTableBuilder(len: 4095)
        let states = rinclusive(low: .ground, high: .dcsPassthrough)
        
        // table with default transition
        for state in states {
            for code in 0...NonAsciiPrintable {
                table.add(code: code, state: state, action: .error, next: .ground)
            }
        }
        
        // printables
        let printables = r (low: 0x20, high: 0x7f)
        let executables = r (low: 0x00, high: 0x19) + r (low: 0x1c, high: 0x20)
        table.add (codes: printables, state: .ground, action: .print, next: .ground)
        
        // global anywhere rules
        for state in states {
            table.add (codes: [0x18, 0x1a, 0x99, 0x9a], state: state, action: .execute, next: .ground)
            table.add (codes: r (low: 0x80, high: 0x90), state: state, action: .execute, next: .ground)
            table.add (codes: r (low: 0x90, high: 0x98), state: state, action: .execute, next: .ground)
            table.add (code: 0x9c, state: state, action: .ignore, next: .ground) // ST as terminator
            table.add (code: 0x1b, state: state, action: .clear, next: .escape)  // ESC
            table.add (code: 0x9d, state: state, action: .oscStart, next: .oscString)  // OSC
            table.add (codes: [0x98, 0x9e], state: state, action: .ignore, next: .sosPmApcString)
            table.add (code: 0x9f, state: state, action: .oscStart, next: .apcString)
            table.add (code: 0x9b, state: state, action: .clear, next: .csiEntry)  // CSI
            table.add (code: 0x90, state: state, action: .clear, next: .dcsEntry)  // DCS
        }
        // rules for executable and 0x7f
        table.add (codes: executables, state: .ground, action: .execute, next: .ground)
        table.add (codes: executables, state: .escape, action: .execute, next: .escape)
        table.add (code: 0x7f, state: .escape, action: .ignore, next: .escape)
        table.add (codes: executables, state: .oscString, action: .ignore, next: .oscString)
        table.add (codes: executables, state: .apcString, action: .ignore, next: .apcString)
        table.add (codes: executables, state: .csiEntry, action: .execute, next: .csiEntry)
        table.add (code: 0x7f, state: .csiEntry, action: .ignore, next: .csiEntry)
        table.add (codes: executables, state: .csiParam, action: .execute, next: .csiParam)
        table.add (code: 0x7f, state: .csiParam, action: .ignore, next: .csiParam)
        table.add (codes: executables, state: .csiIgnore, action: .execute, next: .csiIgnore)
        table.add (codes: executables, state: .csiIntermediate, action: .execute, next: .csiIntermediate)
        table.add (code: 0x7f, state: .csiIntermediate, action: .ignore, next: .csiIntermediate)
        table.add (codes: executables, state: .escapeIntermediate, action: .execute, next: .escapeIntermediate)
        table.add (code: 0x7f, state: .escapeIntermediate, action: .ignore, next: .escapeIntermediate)
        // osc
        table.add (code: 0x5d, state: .escape, action: .oscStart, next: .oscString)
        table.add (codes: printables, state: .oscString, action: .oscPut, next: .oscString)
        table.add (code: 0x7f, state: .oscString, action: .oscPut, next: .oscString)
        table.add (codes: [0x1b, 0x18, 0x1a, 0x07], state: .oscString, action: .oscEnd, next: .ground)
        // Keep C1 ST as payload in the table. The `oscPut` action decides
        // whether a 0x9c byte ends the sequence or is a UTF-8 continuation
        // byte, so the hot parse loop needs no per-byte test for it.
        table.add (code: 0x9c, state: .oscString, action: .oscPut, next: .oscString)
        table.add (codes: r (low: 0x1c, high: 0x20), state: .oscString, action: .ignore, next: .oscString)
        // apc
        table.add (code: 0x5f, state: .escape, action: .oscStart, next: .apcString)
        table.add (codes: printables, state: .apcString, action: .oscPut, next: .apcString)
        table.add (code: 0x7f, state: .apcString, action: .oscPut, next: .apcString)
        table.add (codes: [0x1b, 0x18, 0x1a, 0x07], state: .apcString, action: .oscEnd, next: .ground)
        table.add (code: 0x9c, state: .apcString, action: .oscPut, next: .apcString)
        table.add (codes: r (low: 0x1c, high: 0x20), state: .apcString, action: .ignore, next: .apcString)
        // sos/pm does nothing
        table.add (codes: [0x58, 0x5e], state: .escape, action: .ignore, next: .sosPmApcString)
        table.add (codes: printables, state: .sosPmApcString, action: .ignore, next: .sosPmApcString)
        table.add (codes: executables, state: .sosPmApcString, action: .ignore, next: .sosPmApcString)
        table.add (code: 0x9c, state: .sosPmApcString, action: .ignore, next: .ground)
        table.add (code: 0x7f, state: .sosPmApcString, action: .ignore, next: .sosPmApcString)
        // csi entries
        table.add (code: 0x5b, state: .escape, action: .clear, next: .csiEntry)
        table.add (codes: r (low: 0x40, high: 0x7f), state: .csiEntry, action: .csiDispatch, next: .ground)
        table.add (codes: r (low: 0x30, high: 0x3a), state: .csiEntry, action: .param, next: .csiParam)
        table.add (code: 0x3b, state: .csiEntry, action: .param, next: .csiParam)
        table.add (codes: [0x3c, 0x3d, 0x3e, 0x3f], state: .csiEntry, action: .collect, next: .csiParam)
        table.add (codes: r (low: 0x30, high: 0x3a), state: .csiParam, action: .param, next: .csiParam)
        table.add (code: 0x3b, state: .csiParam, action: .param, next: .csiParam)
        table.add (codes: r (low: 0x40, high: 0x7f), state: .csiParam, action: .csiDispatch, next: .ground)
        table.add (codes: [0x3c, 0x3d, 0x3e, 0x3f], state: .csiParam, action: .ignore, next: .csiIgnore)
        
        // csi for ":"
        table.add (code: 0x3a, state: .csiParam, action: .param, next: .csiParam)
        table.add (codes: r (low: 0x20, high: 0x40), state: .csiIgnore, action: .ignore, next: .csiIgnore)
        table.add (code: 0x7f, state: .csiIgnore, action: .ignore, next: .csiIgnore)
        table.add (codes: r (low: 0x40, high: 0x7f), state: .csiIgnore, action: .ignore, next: .ground)
        //table.Add (code: 0x3a, state: .CsiEntry, action: .Ignore, next: .CsiIgnore)
        table.add (codes: r (low: 0x20, high: 0x30), state: .csiEntry, action: .collect, next: .csiIntermediate)
        table.add (codes: r (low: 0x20, high: 0x30), state: .csiIntermediate, action: .collect, next: .csiIntermediate)
        table.add (codes: r (low: 0x30, high: 0x40), state: .csiIntermediate, action: .ignore, next: .csiIgnore)
        table.add (codes: r (low: 0x40, high: 0x7f), state: .csiIntermediate, action: .csiDispatch, next: .ground)
        table.add (codes: r (low: 0x20, high: 0x30), state: .csiParam, action: .collect, next: .csiIntermediate)
        // escIntermediate
        table.add (codes: r (low: 0x20, high: 0x30), state: .escape, action: .collect, next: .escapeIntermediate)
        table.add (codes: r (low: 0x20, high: 0x30), state: .escapeIntermediate, action: .collect, next: .escapeIntermediate)
        table.add (codes: r (low: 0x30, high: 0x7f), state: .escapeIntermediate, action: .escDispatch, next: .ground)
        table.add (codes: r (low: 0x30, high: 0x50), state: .escape, action: .escDispatch, next: .ground)
        table.add (codes: r (low: 0x51, high: 0x58), state: .escape, action: .escDispatch, next: .ground)
        table.add (codes: [0x59, 0x5a, 0x5c], state: .escape, action: .escDispatch, next: .ground)
        table.add (codes: r (low: 0x60, high: 0x7f), state: .escape, action: .escDispatch, next: .ground)
        // dcs entry
        table.add (code: 0x50, state: .escape, action: .clear, next: .dcsEntry)
        table.add (codes: executables, state: .dcsEntry, action: .ignore, next: .dcsEntry)
        table.add (code: 0x7f, state: .dcsEntry, action: .ignore, next: .dcsEntry)
        table.add (codes: r (low: 0x1c, high: 0x20), state: .dcsEntry, action: .ignore, next: .dcsEntry)
        table.add (codes: r (low: 0x20, high: 0x30), state: .dcsEntry, action: .collect, next: .dcsIntermediate)
        table.add (code: 0x3a, state: .dcsEntry, action: .ignore, next: .dcsIgnore)
        table.add (codes: r (low: 0x30, high: 0x3a), state: .dcsEntry, action: .param, next: .dcsParam)
        table.add (code: 0x3b, state: .dcsEntry, action: .param, next: .dcsParam)
        table.add (codes: [0x3c, 0x3d, 0x3e, 0x3f], state: .dcsEntry, action: .collect, next: .dcsParam)
        table.add (codes: executables, state: .dcsIgnore, action: .ignore, next: .dcsIgnore)
        table.add (codes: r (low: 0x20, high: 0x80), state: .dcsIgnore, action: .ignore, next: .dcsIgnore)
        table.add (codes: r (low: 0x1c, high: 0x20), state: .dcsIgnore, action: .ignore, next: .dcsIgnore)
        table.add (codes: executables, state: .dcsParam, action: .ignore, next: .dcsParam)
        table.add (code: 0x7f, state: .dcsParam, action: .ignore, next: .dcsParam)
        table.add (codes: r (low: 0x1c, high: 0x20), state: .dcsParam, action: .ignore, next: .dcsParam)
        table.add (codes: r (low: 0x30, high: 0x3a), state: .dcsParam, action: .param, next: .dcsParam)
        table.add (code: 0x3b, state: .dcsParam, action: .param, next: .dcsParam)
        table.add (codes: [0x3a, 0x3c, 0x3d, 0x3e, 0x3f], state: .dcsParam, action: .ignore, next: .dcsIgnore)
        table.add (codes: r (low: 0x20, high: 0x30), state: .dcsParam, action: .collect, next: .dcsIntermediate)
        table.add (codes: executables, state: .dcsIntermediate, action: .ignore, next: .dcsIntermediate)
        table.add (code: 0x7f, state: .dcsIntermediate, action: .ignore, next: .dcsIntermediate)
        table.add (codes: r (low: 0x1c, high: 0x20), state: .dcsIntermediate, action: .ignore, next: .dcsIntermediate)
        table.add (codes: r (low: 0x20, high: 0x30), state: .dcsIntermediate, action: .collect, next: .dcsIntermediate)
        table.add (codes: r (low: 0x30, high: 0x40), state: .dcsIntermediate, action: .ignore, next: .dcsIgnore)
        table.add (codes: r (low: 0x40, high: 0x7f), state: .dcsIntermediate, action: .dcsHook, next: .dcsPassthrough)
        table.add (codes: r (low: 0x40, high: 0x7f), state: .dcsParam, action: .dcsHook, next: .dcsPassthrough)
        table.add (codes: r (low: 0x40, high: 0x7f), state: .dcsEntry, action: .dcsHook, next: .dcsPassthrough)
        table.add (codes: executables, state: .dcsPassthrough, action: .dcsPut, next: .dcsPassthrough)
        table.add (codes: printables, state: .dcsPassthrough, action: .dcsPut, next: .dcsPassthrough)
        table.add (code: 0x7f, state: .dcsPassthrough, action: .ignore, next: .dcsPassthrough)
        table.add (codes: [0x1b, 0x9c], state: .dcsPassthrough, action: .dcsUnhook, next: .ground)
        table.add (code: NonAsciiPrintable, state: .oscString, action: .oscPut, next: .oscString)
        table.add (code: NonAsciiPrintable, state: .apcString, action: .oscPut, next: .apcString)
        // Use a separate state so normal input needs no pending-ST check.
        for code in UInt8(0)...NonAsciiPrintable {
            table.add(code: code, state: .strictOscEscape,
                      action: .escDispatch, next: .ground)
        }
        return TransitionTable(table.table)
    }
    
    /// Signature for a synchronous OSC override. The slice is borrowed and is
    /// valid only for the duration of the call.
    typealias OscHandler = (ArraySlice<UInt8>) -> ()
    
    /// Maps an integer code to a custom OSC handler that will be invoked when this value is
    /// found. Custom handlers are checked before built-in handlers, allowing overrides.
    ///
    /// Register these through the terminal rather than reaching for the parser,
    /// which is no longer accessible from outside the module:
    /// ```
    /// terminal.registerOscHandler (code: 123) { [weak self] data in
    ///     guard let cmd = String (bytes: data, encoding: .utf8) else { return }
    ///     print ("The parameters to my OSC handler are: \(cmd)")
    /// }
    /// ```
    var oscHandlers: [Int:OscHandler] = [:]

    var activeDcsHandler: DcsHandler? = nil
    var dcsHandlerFactory: ((cstring, UInt8, CsiParameters) -> DcsHandler?)? = nil

    var initialState: ParserState = .ground
    var currentState: ParserState = .ground
    
    // buffers over several calls
    var _osc: cstring
    var _oscLimitExceeded: Bool
    var _oscIgnoredPrefixBytes = false
    var _oscStartedWithC1 = false
    var _apc: cstring
    var _apcLimitExceeded: Bool
    var _pars: CsiParameterStorage
    /// Bit `i` is set when CSI parameters `i` and `i + 1` use `:`.
    var _parsColonMask: UInt64
    var _collect: cstring
    var _parameterLimitExceeded: Bool
    // REP (CSI Ps b) repeats a graphic character only when its sequence comes
    // right after that character in the data stream, as xterm. The parse loop
    // keeps these in locals; they carry the state from one call to the next.
    var _lastInputWasGraphic = false
    var _sequenceFollowsGraphic = false
    /// Whether the REP being dispatched follows a graphic character.
    var repeatFollowsGraphic = false
    let maximumOscBytes: Int
    private var didResetDuringParse = false
    private var resetSerial = 0
    private var parseDepth = 0
    
    private static let sharedVt500Table = EscapeSequenceParser.buildVt500TransitionTable()

    /// CSI and DCS parameter values use the same 16-bit saturating range as Ghostty.
    static let maximumParameterValue = Int(UInt16.max)

    /// Sequences beyond this limit are dropped instead of growing parser state without bound.
    static let maximumParameterCount = 24
    /// Maximum bytes accepted for one untrusted OSC sequence.
    ///
    /// This default permits large payloads such as clipboard and inline-file commands.
    static let maximumOscBytes = 65 * 1024 * 1024
    private enum StrictOscKind: UInt8 {
        case none = 0
        case programStatus = 1
        case programResume = 2
    }

    // Leave room for the two-byte OSC and two-byte ST framing. BEL and C1
    // framing use the same lower cap, as permitted by the protocol.
    static let maximumProgramStatusOscBytes = 4092

    private static func isProgramStatusOsc(_ bytes: [UInt8]) -> Bool {
        bytes.count >= 5 && bytes[0] == 55 && bytes[1] == 53
            && bytes[2] == 48 && bytes[3] == 49 && bytes[4] == 59
    }

    // The protocol sets a minimum of 2048 bytes. The parser accepts a body of
    // 8192 bytes maximum, plus the five-byte "7577;" prefix.
    static let maximumProgramResumeOscBytes = 5 + 8192

    private static func isProgramResumeOsc(_ bytes: [UInt8]) -> Bool {
        bytes.count >= 5 && bytes[0] == 55 && bytes[1] == 53
            && bytes[2] == 55 && bytes[3] == 55 && bytes[4] == 59
    }

    private static func isStrictFramedOsc(_ bytes: [UInt8]) -> Bool {
        isProgramStatusOsc(bytes) || isProgramResumeOsc(bytes)
    }

    @inline(never)
    private static func strictOscKindSlow(
        osc: [UInt8],
        appending range: Range<Int>,
        from data: Span<UInt8>
    ) -> StrictOscKind {
        if osc.count >= 5 {
            if isProgramStatusOsc(osc) { return .programStatus }
            if isProgramResumeOsc(osc) { return .programResume }
            return .none
        }
        guard osc.count + range.count >= 5 else { return .none }
        @inline(__always)
        func byteAt(_ index: Int) -> UInt8 {
            index < osc.count ? osc[index] : data[range.lowerBound + index - osc.count]
        }
        guard byteAt(1) == 53, byteAt(4) == 59 else { return .none }
        let b2 = byteAt(2)
        let b3 = byteAt(3)
        if b2 == 48 && b3 == 49 { return .programStatus }
        if b2 == 55 && b3 == 55 { return .programResume }
        return .none
    }
    /// An oversized OSC must not pin its peak allocation for the terminal's
    /// lifetime after the sequence ends.
    static let maximumRetainedOscBytes = 1024 * 1024
    /// Kitty-compatible upper bound for one APC sequence.
    static let maximumApcBytes = 65 * 1024 * 1024
    /// An APC accumulator up to this size keeps its capacity between sequences,
    /// which avoids a reallocation for every graphics command. A larger one
    /// releases its storage instead: a single oversized sequence would
    /// otherwise pin up to `maximumApcBytes` for the life of the terminal.
    static let maximumRetainedApcBytes = 1024 * 1024

    /// Clears the APC accumulator, releasing storage that is too large to keep.
    @inline(__always)
    static func resetApc (_ apc: inout cstring, _ limitExceeded: inout Bool)
    {
        if limitExceeded || apc.capacity > maximumRetainedApcBytes {
            apc = []
        } else if !apc.isEmpty {
            apc.removeAll (keepingCapacity: true)
        }
        limitExceeded = false
    }

    /// Clears the OSC accumulator and releases large retained storage.
    @inline(__always)
    static func resetOsc (_ osc: inout cstring, _ limitExceeded: inout Bool)
    {
        if limitExceeded || osc.capacity > maximumRetainedOscBytes {
            osc = []
        } else if !osc.isEmpty {
            osc.removeAll (keepingCapacity: true)
        }
        limitExceeded = false
    }
    let table: TransitionTable
    
    init (maximumOscBytes: Int = EscapeSequenceParser.maximumOscBytes)
    {
        table = EscapeSequenceParser.sharedVt500Table
        self.maximumOscBytes = max (0, maximumOscBytes)
        _osc = []
        _oscLimitExceeded = false
        _apc = []
        _apcLimitExceeded = false
        _pars = CsiParameterStorage()
        _pars.reset()
        _parsColonMask = 0
        _collect = []
        _parameterLimitExceeded = false
    }

    @inline(__always)
    static func appendingParameterDigit(_ code: UInt8, to currentValue: Int) -> Int {
        let digit = Int(code) - 48
        if currentValue > (maximumParameterValue - digit) / 10 {
            return maximumParameterValue
        }
        return currentValue * 10 + digit
    }

    // MARK: - Dispatch Methods

    func dispatchExecute(code: UInt8, _ terminal: Terminal) {
        switch code {
        case 7:    terminal.tdel?.bell(source: terminal)
        case 8:    terminal.cmdBackspace()
        case 9:    terminal.cmdTab()
        case 10:   terminal.cmdLineFeed()
        case 11:   terminal.cmdLineFeedBasic()
        case 12:   terminal.cmdLineFeedBasic()
        case 13:   terminal.cmdCarriageReturn()
        case 14:   terminal.cmdShiftOut()
        case 15:   terminal.cmdShiftIn()
        case 0x84: terminal.cmdIndex()
        case 0x85: terminal.cmdNextLine()
        case 0x88: terminal.cmdTabSet()
        default:   terminal.log ("SwiftTerm: Unknown EXECUTE code")
        }
    }

    func dispatchCsi(code: UInt8, pars: CsiParameters, collect: cstring, _ terminal: Terminal) {
        switch code {
        case 0x40:                                              // @
            if collect.isEmpty {
                terminal.cmdInsertChars(pars, collect)
            } else if collect == [32] {
                terminal.cmdScrollColumns(pars, left: true)     // SL
            }
        case 0x41:                                              // A
            if collect.isEmpty {
                terminal.cmdCursorUp(pars, collect)
            } else if collect == [32] {
                terminal.cmdScrollColumns(pars, left: false)    // SR
            }
        case 0x42: terminal.cmdCursorDown(pars, collect)        // B
        case 0x43: terminal.cmdCursorForward(pars, collect)     // C
        case 0x44: terminal.cmdCursorBackward(pars, collect)    // D
        case 0x45: terminal.cmdCursorNextLine(pars, collect)    // E
        case 0x46: terminal.cmdCursorPrecedingLine(pars, collect) // F
        case 0x47: terminal.cmdCursorCharAbsolute(pars, collect) // G
        case 0x48: terminal.cmdCursorPosition(pars, collect)    // H
        case 0x49: terminal.cmdCursorForwardTab(pars, collect)  // I
        case 0x4a: terminal.cmdEraseInDisplay(pars, collect)    // J
        case 0x4b: terminal.cmdEraseInLine(pars, collect)       // K
        case 0x4c: terminal.cmdInsertLines(pars, collect)       // L
        case 0x4d: terminal.cmdDeleteLines(pars, collect)       // M
        case 0x50: terminal.cmdDeleteChars(pars, collect)       // P
        case 0x53:                                              // S
            if collect == [32] {
                terminal.cmdSelectPresentationDirection(pars, collect) // SPD
            } else {
                terminal.cmdScrollUp(pars, collect)
            }
        case 0x54: terminal.csiT(pars, collect)                 // T
        case 0x58: terminal.cmdEraseChars(pars, collect)        // X
        case 0x5a: terminal.cmdCursorBackwardTab(pars, collect) // Z
        case 0x60: terminal.cmdCharPosAbsolute(pars, collect)   // `
        case 0x61: terminal.cmdHPositionRelative(pars, collect) // a
        case 0x62: // b
            // After a control or another sequence there is nothing to repeat.
            if repeatFollowsGraphic {
                terminal.cmdRepeatPrecedingCharacter(pars, collect)
            }
        case 0x63: terminal.cmdSendDeviceAttributes(pars, collect) // c
        case 0x64: terminal.cmdLinePosAbsolute(pars, collect)   // d
        case 0x65: terminal.cmdVPositionRelative(pars, collect) // e
        case 0x66: terminal.cmdHVPosition(pars, collect)        // f
        case 0x67: terminal.cmdTabClear(pars, collect)          // g
        case 0x68: terminal.cmdSetMode(pars, collect)           // h
        case 0x6b:                                              // k
            if collect == [32] {
                terminal.cmdSelectCharacterPath(pars, collect) // SCP
            }
        case 0x6c: terminal.cmdResetMode(pars, collect)         // l
        case 0x6d: terminal.cmdCsiM(pars, collect)              // m
        case 0x6e: terminal.cmdDeviceStatus(pars, collect)      // n
        case 0x70: terminal.csiPHandler(pars, collect)          // p
        case 0x71:                                              // q
            if collect == [UInt8(ascii: ">")] {
                terminal.cmdXTVERSION(pars, collect)
            } else if collect.count == 1 && collect[0] == UInt8(ascii: "\"") {
                terminal.cmdSelectCharacterProtection(pars)
            } else {
                terminal.cmdSetCursorStyle(pars, collect)
            }
        case 0x72:                                              // r
            if collect == [UInt8(ascii: "?")] {
                terminal.cmdRestorePrivateModes(pars)
            } else {
                terminal.cmdSetScrollRegion(pars, collect)
            }
        case 0x73:                                              // s
            // Plain CSI s is overloaded between save-cursor and DECSLRM, and
            // CSI > Ps s is XTSHIFTESCAPE. Sequences with any other intermediate
            // must not be routed to either save-cursor or DECSLRM.
            if collect == [UInt8 (ascii: ">")] {
                terminal.cmdSetShiftEscape(pars)
            } else if collect == [UInt8(ascii: "?")] {
                terminal.cmdSavePrivateModes(pars)
            } else if collect.isEmpty {
                if terminal.marginMode {
                    terminal.cmdSetMargins(pars, collect)
                } else {
                    terminal.cmdSaveCursor(pars, collect)
                }
            }
        case 0x74: terminal.csit(pars, collect)                 // t
        case 0x75: terminal.cmdCsiU(pars, collect)              // u
        case 0x76: terminal.csiCopyRectangularArea(pars, collect) // v
        case 0x78: terminal.csiX(pars, collect)                 // x (DECFRA)
        case 0x79: terminal.cmdDECRQCRA(pars, collect)          // y
        case 0x7a: terminal.csiZ(pars, collect)                 // z (DECERA)
        case 0x7b: terminal.csiOpenBrace(pars, collect)         // {
        case 0x7c:                                              // |
            if collect == [UInt8(ascii: "*")] {
                terminal.cmdSetLinesPerScreen(pars)             // DECSNLS
            }
        case 0x7d: terminal.csiCloseBrace(pars, collect)        // }
        case 0x7e:                                              // ~
            // DECDC is CSI Pn ' ~. Other intermediates, such as DECSSDT
            // (CSI Ps $ ~), must not delete columns.
            if collect == [UInt8(ascii: "'")] {
                terminal.cmdDeleteColumns(pars, collect)
            }
        default:
            let ch = Character(UnicodeScalar(code))
            terminal.log ("SwiftTerm: Unknown CSI Code (collect=\(collect) code=\(ch) pars=\(pars))")
        }
    }

    func dispatchEsc(collect: cstring, code: UInt8, _ terminal: Terminal) {
        if collect.isEmpty {
            // Single-character ESC sequences
            switch code {
            case 0x36: terminal.columnIndex(back: true)         // 6
            case 0x37: terminal.cmdSaveCursor(.empty, [])           // 7
            case 0x38: terminal.cmdRestoreCursor(.empty, [])        // 8
            case 0x39: terminal.columnIndex(back: false)        // 9
            case 0x44: terminal.cmdIndex()                      // D
            case 0x45: terminal.cmdNextLine()                   // E
            case 0x48: terminal.cmdTabSet()                     // H
            case 0x4d: terminal.reverseIndex()                  // M
            case 0x5a: terminal.cmdSendDeviceAttributes(.empty, []) // Z (DECID)
            case 0x56: terminal.cmdProtectedArea(start: true)   // V (SPA)
            case 0x57: terminal.cmdProtectedArea(start: false)  // W (EPA)
            case 0x3d: terminal.cmdKeypadApplicationMode()      // =
            case 0x3e: terminal.cmdKeypadNumericMode()          // >
            case 0x63: terminal.cmdReset()                      // c
            case 0x6e: terminal.setgLevel(2)                    // n
            case 0x6f: terminal.setgLevel(3)                    // o
            case 0x7c: terminal.setgLevel(3)                    // |
            case 0x7d: terminal.setgLevel(2)                    // }
            case 0x7e: terminal.setgLevel(1)                    // ~
            case 0x5c: break                                    // \ (ST terminator, no-op)
            default:
                terminal.log ("SwiftTerm: Unknown ESC Code: ESC + \(Character(Unicode.Scalar (code))) txt=\(collect)")
            }
        } else if collect.count == 1 {
            let prefix = collect[0]
            switch prefix {
            case 0x25: // "%" prefix
                switch code {
                case 0x40, 0x47: terminal.cmdSelectDefaultCharset() // %@ or %G
                default: terminal.log ("SwiftTerm: Unknown ESC Code: ESC + \(Character(Unicode.Scalar (code))) txt=\(collect)")
                }
            case 0x23: // "#" prefix
                switch code {
                case 0x33: terminal.cmdSetDoubleHeightTop()     // #3
                case 0x34: terminal.cmdSetDoubleHeightBottom()  // #4
                case 0x35: terminal.cmdSingleWidthSingleHeight() // #5
                case 0x36: terminal.cmdDoubleWidthSingleHeight() // #6
                case 0x38: terminal.cmdScreenAlignmentPattern() // #8
                default: terminal.log ("SwiftTerm: Unknown ESC Code: ESC + \(Character(Unicode.Scalar (code))) txt=\(collect)")
                }
            case 0x20: // " " prefix
                switch code {
                case 0x47: terminal.cmdSet8BitControls()        // space + G
                case 0x46: terminal.cmdSet7BitControls()        // space + F
                default: terminal.log ("SwiftTerm: Unknown ESC Code: ESC + \(Character(Unicode.Scalar (code))) txt=\(collect)")
                }
            case 0x28, 0x29, 0x2a, 0x2b, 0x2d, 0x2e, 0x2f: // ( ) * + - . /
                // Charset designation
                if CharSets.all.keys.contains(code) {
                    terminal.selectCharset([prefix, code])
                } else {
                    terminal.log ("SwiftTerm: Unknown ESC Code: ESC + \(Character(Unicode.Scalar (code))) txt=\(collect)")
                }
            default:
                terminal.log ("SwiftTerm: Unknown ESC Code: ESC + \(Character(Unicode.Scalar (code))) txt=\(collect)")
            }
        } else {
            terminal.log ("SwiftTerm: Unknown ESC Code: ESC + \(Character(Unicode.Scalar (code))) txt=\(collect)")
        }
    }

    func dispatchOsc(code: Int, data: ArraySlice<UInt8>,
                     terminator: UInt8 = 0x1b, _ terminal: Terminal) {
        // Publish at encounter time. If a synchronous override performs a
        // nested feed, the outer event stays before the nested event.
        terminal.publishOscEvent(code: code, payload: data)

        // Check user-registered handlers first (allows override)
        if let handler = oscHandlers[code] {
            handler(data)
            return
        }

        switch code {
        case 0:    terminal.setTitle(text: terminalStringUTF8(data) ?? "")
        case 1:    terminal.setIconTitle(text: terminalStringUTF8(data) ?? "")
        case 2:    terminal.setTitle(text: terminalStringUTF8(data) ?? "")
        case 4:    terminal.oscChangeOrQueryColorIndex(data)
        case 6:    terminal.oscSetCurrentDocument(data)
        case 7:    terminal.oscSetCurrentDirectory(data)
        case 8:    terminal.oscHyperlink(data)
        case 9:
            if !terminal.oscProgressReport(data) {
                terminal.oscNotificationITerm2(data)
            }
        case 10:   terminal.oscSetColors(data, startAt: 0)
        case 11:   terminal.oscSetColors(data, startAt: 1)
        case 12:   terminal.oscSetColors(data, startAt: 2)
        case 22:   terminal.oscMousePointerShape(data, terminator: terminator)
        case 52:   terminal.oscClipboard(data)
        case 104:  terminal.oscResetColor(data)
        case 110:  terminal.oscResetDynamicColor(foreground: true)
        case 111:  terminal.oscResetDynamicColor(foreground: false)
        case 112:  terminal.cursorColor = nil
        case 133:  terminal.oscSemanticPrompt(data)
        case 777:  terminal.oscNotification(data)
        case 1337: terminal.osciTerm2(data)
        case 5522: terminal.oscKittyClipboard(data)
        case 7501: terminal.oscProgramStatus(data, terminator: terminator)
        case 7577: break // The parser sends OSC 7577 to observers only. It has no built-in handler.
        default:
            terminal.log ("SwiftTerm: Unknown OSC code: \(code)")
        }
    }

    func dispatchApc(command: UInt8, content: ArraySlice<UInt8>, _ terminal: Terminal) {
        switch command {
        case 0x47: terminal.handleKittyGraphics(content)  // G
        default:
            if let scalar = UnicodeScalar(Int(command)) {
                terminal.log ("SwiftTerm: Unknown APC code: \(Character(scalar))")
            } else {
                terminal.log ("SwiftTerm: Unknown APC code: \(command)")
            }
        }
    }

    func dispatchDcs(collect: cstring, code: UInt8, pars: CsiParameters, _ terminal: Terminal) -> DcsHandler? {
        if let handler = dcsHandlerFactory?(collect, code, pars) {
            return handler
        }

        // Match on collect + code
        if collect == [0x24] && code == 0x71 {  // "$q"
            return Terminal.DECRQSS(terminal: terminal)
        } else if collect == [0x2b] && code == 0x71 {  // "+q" - XTGETTCAP
            // Like Ghostty, the DCS parameters are ignored here.
            return Terminal.XTGETTCAP(terminal: terminal)
        }
#if !SWIFTTERM_EMBEDDED
        if collect.isEmpty && code == 0x71 {  // "q"
            return SixelDcsHandler(terminal: terminal)
        }
#endif
        return nil
    }
    
    func reset (_ terminal: Terminal)
    {
        if parseDepth > 0 {
            didResetDuringParse = true
            resetSerial &+= 1
        }
        currentState = initialState
        _osc = []
        _oscLimitExceeded = false
        _oscIgnoredPrefixBytes = false
        _oscStartedWithC1 = false
        _apc = []
        _apcLimitExceeded = false
        _pars.reset()
        _parsColonMask = 0
        _collect = []
        _parameterLimitExceeded = false
        _lastInputWasGraphic = false
        _sequenceFollowsGraphic = false
        activeDcsHandler = nil
        terminal.printStateReset()
    }

    var logFileCounter = 1
    func dump (_ data: ArraySlice<UInt8>)
    {
#if !SWIFTTERM_EMBEDDED
        let dir = "/tmp"
        let path = dir + "/log-\(logFileCounter)"
        do {
            let dataCopy = Data (data)
            try dataCopy.write(to: URL.init(fileURLWithPath: path))
            logFileCounter += 1
        } catch {
            // Ignore write error
            //print ("Got error while logging data dump to \(path)")
        }
#endif
    }
    
    /// Resets the parser buffers that end an OSC, APC or DCS string.
    ///
    /// The `oscPut` and `oscEnd` actions both end a sequence, so they share
    /// this tail. It takes the parse-loop buffers as `inout` parameters so
    /// that the loop does not have to capture them.
    func endStringSequence(
        osc: inout [UInt8],
        oscLimitExceeded: inout Bool,
        apc: inout [UInt8],
        apcLimitExceeded: inout Bool,
        pars: inout CsiParameterStorage,
        parsColonMask: inout UInt64,
        collect: inout cstring,
        parameterLimitExceeded: inout Bool,
        dcs: inout Int,
        _ terminal: Terminal)
    {
        EscapeSequenceParser.resetOsc (&osc, &oscLimitExceeded)
        EscapeSequenceParser.resetApc (&apc, &apcLimitExceeded)
        pars.reset()
        parsColonMask = 0
        if !collect.isEmpty { collect.removeAll (keepingCapacity: true) }
        parameterLimitExceeded = false
        dcs = -1
        terminal.printStateReset()
    }

    /// The length of the CSI sequence at `start` (ESC included) when it is one
    /// the parse loop may take in a single pass, else 0: ESC [, an optional
    /// private prefix (< = > ?), digits with ; or : separators (no : first,
    /// fewer separators than the parameter limit), intermediates (0x20-0x2f),
    /// and a final byte (0x40-0x7e), all within `data`.
    @inline(__always)
    static func simpleCsiLength(_ data: Span<UInt8>, at start: Int) -> Int {
        var j = start + 1
        guard j < data.count, data[j] == 0x5b else { return 0 }
        j += 1
        guard j < data.count else { return 0 }
        if data[j] >= 0x3c && data[j] <= 0x3f {
            j += 1
        } else if data[j] == 0x3a {
            return 0
        }
        var separators = 0
        while j < data.count {
            let byte = data[j]
            if byte >= 0x30 && byte <= 0x3b {
                if byte >= 0x3a {
                    separators += 1
                    if separators >= maximumParameterCount { return 0 }
                }
                j += 1
            } else {
                break
            }
        }
        while j < data.count && data[j] >= 0x20 && data[j] <= 0x2f {
            j += 1
        }
        guard j < data.count, data[j] >= 0x40 && data[j] <= 0x7e else { return 0 }
        return j - start + 1
    }

    /// Collects and dispatches the CSI sequence at `start`, `length` bytes that
    /// ``simpleCsiLength(_:at:)`` measured, into the buffers the table's clear
    /// has just emptied, as the table's collect and parameter actions would.
    /// Out of line, so the parse loop compiles as it did before for every byte
    /// that doesn't get here.
    @inline(never)
    func dispatchWholeCsi(_ data: Span<UInt8>, at start: Int, length: Int,
                          pars: inout CsiParameterStorage, parsColonMask: inout UInt64,
                          collect: inout cstring, _ terminal: Terminal)
    {
        let final = start + length - 1
        var j = start + 2
        while j < final {
            let byte = data[j]
            if byte >= 0x30 && byte <= 0x39 {
                pars.accumulateDigit(byte)
            } else if byte == 0x3b || byte == 0x3a {
                if byte == 0x3a {
                    parsColonMask |= UInt64(1) << UInt64(pars.count - 1)
                }
                pars.append(0)
            } else {
                collect.append(byte)
            }
            j += 1
        }
        let code = data[final]
        // cmdCharAttributes is the only reader of separator type.
        if code == 0x6d { _parsColonMask = parsColonMask }
        pars.withView { view in
            dispatchCsi(code: code, pars: view, collect: collect, terminal)
        }
    }

    /// True when the tail of an accumulated OSC or APC payload is an incomplete
    /// UTF-8 scalar, so the next byte is a continuation byte rather than a
    /// C1 string terminator.
    static func stringExpectsUTF8Continuation(_ payload: [UInt8]) -> Bool {
        var continuationCount = 0
        for byte in payload.reversed() {
            if byte >= 0x80 && byte <= 0xbf {
                continuationCount += 1
                if continuationCount == 3 { return false }
                continue
            }
            let expectedSize = UnicodeUtil.expectedSizeFromFirstByte(byte)
            guard expectedSize > 1 else { return false }
            return continuationCount < expectedSize - 1
        }
        return false
    }

    /// Splits an accumulated OSC payload into its code and content, and
    /// dispatches it. Takes the payload as a parameter so that the parse loop
    /// does not have to capture its accumulation buffer.
    @inline(never)
    func dispatchAccumulatedOsc(_ osc: [UInt8], limitExceeded: Bool,
                                ignoredPrefixBytes: Bool = false,
                                startedWithC1: Bool = false,
                                terminator: UInt8 = 0x1b, _ terminal: Terminal) {
        guard !limitExceeded, !osc.isEmpty else { return }
        let oscCode: Int?
        let content: ArraySlice<UInt8>
        if let index = osc.firstIndex(of: UInt8(ascii: ";")) {
            oscCode = EscapeSequenceParser.parseDecimal(osc[..<index])
            content = osc[osc.index(after: index)...]
        } else {
            oscCode = EscapeSequenceParser.parseDecimal(osc[...])
            content = []
        }
        if let oscCode {
            if oscCode == 7501 {
                guard !ignoredPrefixBytes, Self.isProgramStatusOsc(osc),
                      osc.count <= Self.maximumProgramStatusOscBytes else { return }
            } else if oscCode == 7577 {
                guard !ignoredPrefixBytes,
                      !startedWithC1,
                      Self.isProgramResumeOsc(osc),
                      osc.count <= Self.maximumProgramResumeOscBytes,
                      terminator == 0x07 || terminator == 0x1b else { return }
            }
            dispatchOsc(code: oscCode, data: content, terminator: terminator, terminal)
        }
    }

    @inline(never)
    private func startOsc(_ osc: inout [UInt8], _ limitExceeded: inout Bool) {
        Self.resetOsc(&osc, &limitExceeded)
    }

    // After the strict OSC size limit, keep the code prefix and up to four tail
    // bytes in existing storage so C1 ST stays distinct from UTF-8 continuations.
    @inline(never)
    private static func retainDroppedOscTail(
        _ range: Range<Int>,
        data: Span<UInt8>,
        kind: StrictOscKind,
        to osc: inout [UInt8]
    ) {
        guard !range.isEmpty else { return }
        let rangeKeep = min(4, range.count)
        let oscKeep = min(osc.count, 4 - rangeKeep)
        let oscTailStart = osc.count - oscKeep
        let t0: UInt8 = oscKeep > 0 ? osc[oscTailStart] : 0
        let t1: UInt8 = oscKeep > 1 ? osc[oscTailStart + 1] : 0
        let t2: UInt8 = oscKeep > 2 ? osc[oscTailStart + 2] : 0

        osc.removeAll(keepingCapacity: true)
        if osc.capacity < 9 {
            osc.reserveCapacity(9)
        }
        osc.append(55)
        osc.append(53)
        if kind == .programStatus {
            osc.append(48)
            osc.append(49)
        } else {
            osc.append(55)
            osc.append(55)
        }
        osc.append(59)
        if oscKeep > 0 { osc.append(t0) }
        if oscKeep > 1 { osc.append(t1) }
        if oscKeep > 2 { osc.append(t2) }
        for index in (range.upperBound - rangeKeep)..<range.upperBound {
            osc.append(data[index])
        }
    }

    @inline(__always)
    private func appendOscBytes(
        _ range: Range<Int>,
        data: Span<UInt8>,
        to osc: inout [UInt8],
        _ oscLimitExceeded: inout Bool,
        _ terminal: Terminal)
    {
        @inline(__always)
        func appendBytes(_ range: Range<Int>, to output: inout [UInt8]) {
            output.reserveCapacity(output.count + range.count)
            for index in range {
                output.append(data[index])
            }
        }
        @inline(__always)
        func strictOscKindAfterAppending(_ range: Range<Int>, to osc: [UInt8]) -> StrictOscKind {
            if osc.isEmpty {
                guard !range.isEmpty, data[range.lowerBound] == UInt8(ascii: "7") else { return .none }
            } else {
                guard osc[0] == UInt8(ascii: "7") else { return .none }
            }
            return EscapeSequenceParser.strictOscKindSlow(osc: osc, appending: range, from: data)
        }

        if oscLimitExceeded {
            if EscapeSequenceParser.isProgramStatusOsc(osc) {
                EscapeSequenceParser.retainDroppedOscTail(range, data: data, kind: .programStatus, to: &osc)
            } else if EscapeSequenceParser.isProgramResumeOsc(osc) {
                EscapeSequenceParser.retainDroppedOscTail(range, data: data, kind: .programResume, to: &osc)
            }
            return
        }
        // Inspect the prefix before allocation. Keep one append for
        // other OSC commands, including a prefix split across feeds.
        let strictKind = strictOscKindAfterAppending(range, to: osc)
        let limit = strictKind == .none
            ? maximumOscBytes
            : min(maximumOscBytes, strictKind == .programStatus
                ? EscapeSequenceParser.maximumProgramStatusOscBytes
                : EscapeSequenceParser.maximumProgramResumeOscBytes)
        let remaining = limit - osc.count
        if range.count > remaining {
            oscLimitExceeded = true
            if strictKind != .none {
                EscapeSequenceParser.retainDroppedOscTail(range, data: data, kind: strictKind, to: &osc)
            } else if remaining > 0 {
                appendBytes(range.lowerBound..<(range.lowerBound + remaining), to: &osc)
            }
            #if DEBUG
            terminal.log ("SwiftTerm: OSC sequence exceeded the maximum size of \(limit) bytes and was dropped")
            #endif
            return
        }
        appendBytes(range, to: &osc)
    }

    @inline(never)
    private func consumeLeadingOscBytes(
        _ data: Span<UInt8>,
        from start: Int,
        osc: inout [UInt8],
        limitExceeded: inout Bool,
        _ terminal: Terminal
    ) -> Int {
        var i = start
        let end = data.count
        while i < end, data[i] >= 0x80, data[i] < 0xa0, data[i] != 0x9c,
              limitExceeded || EscapeSequenceParser.isStrictFramedOsc(osc)
                  || EscapeSequenceParser.stringExpectsUTF8Continuation(osc) {
            appendOscBytes(i..<(i + 1), data: data, to: &osc, &limitExceeded, terminal)
            i += 1
        }
        return i
    }

    @inline(never)
    private func appendIgnoredOscByte(_ data: Span<UInt8>, at index: Int,
                                      osc: inout [UInt8], limitExceeded: inout Bool,
                                      _ terminal: Terminal) -> Int {
        guard Self.isStrictFramedOsc(osc) else { return 0 }
        var end = index + 1
        // Keep following 0x80-0x9f bytes (except C1 ST 0x9c) in the OSC payload
        // so chunk splits and embedded C0 bytes match single-feed scanning.
        while end < data.count {
            let byte = data[end]
            guard byte >= 0x80, byte < 0xa0, byte != 0x9c else { break }
            end += 1
        }
        appendOscBytes(index..<end, data: data,
                       to: &osc, &limitExceeded, terminal)
        return end - index
    }

    // Keep string scanning outside the per-byte parser loop.
    @inline(never)
    private func consumeOscRun(_ data: Span<UInt8>, from i: Int,
                               osc: inout [UInt8], limitExceeded: inout Bool,
                               ignoredPrefixBytes: Bool, startedWithC1: Bool,
                               _ terminal: Terminal) -> (Int, Bool) {
        var j: Int
        var c1Terminated = false
        if limitExceeded && !EscapeSequenceParser.isStrictFramedOsc(osc) {
            // Preserve the discard mode of other OSC commands.
            j = ByteRunScanner.firstC0Byte(in: data, from: i)
        } else {
            // One pass finds the run boundary, which is either a C0
            // byte or a C1 ST byte that ends the sequence.
            var appendedThrough = i
            var searchStart = i
            while true {
                j = ByteRunScanner.firstC0OrByte(0x9c, in: data, from: searchStart)
                guard j < data.count, data[j] == 0x9c else { break }
                appendOscBytes(appendedThrough..<j, data: data, to: &osc, &limitExceeded, terminal)
                appendedThrough = j
                guard (limitExceeded && !EscapeSequenceParser.isStrictFramedOsc(osc))
                        || EscapeSequenceParser.stringExpectsUTF8Continuation(osc)
                else {
                    c1Terminated = true
                    break
                }
                appendOscBytes(j..<(j + 1), data: data, to: &osc, &limitExceeded, terminal)
                appendedThrough = j + 1
                searchStart = j + 1
                if limitExceeded && !EscapeSequenceParser.isStrictFramedOsc(osc) {
                    j = ByteRunScanner.firstC0Byte(in: data, from: searchStart)
                    break
                }
            }
            appendOscBytes(appendedThrough..<j, data: data, to: &osc, &limitExceeded, terminal)
        }
        if c1Terminated {
            dispatchAccumulatedOsc(osc, limitExceeded: limitExceeded,
                                   ignoredPrefixBytes: ignoredPrefixBytes,
                                   startedWithC1: startedWithC1,
                                   terminator: 0x9c, terminal)
        }
        return (j, c1Terminated)
    }

    // Keep strict OSC framing and dispatch outside the per-byte parser loop.
    @inline(never)
    private func finishStrictOscSt(_ code: UInt8, osc: inout [UInt8],
                                   limitExceeded: inout Bool, _ terminal: Terminal) -> Bool {
        guard code == UInt8(ascii: "\\") else {
            EscapeSequenceParser.resetOsc(&osc, &limitExceeded)
            self.currentState = .escape
            return false
        }
        let pending = osc
        osc = []
        self.currentState = .ground
        dispatchAccumulatedOsc(pending, limitExceeded: false, terminal)
        return true
    }

    func parse (data: ArraySlice<UInt8>, _ terminal: Terminal)
    {
        parseBorrowed(data.span, terminal)
    }

    func parseBorrowed(_ data: Span<UInt8>, _ terminal: Terminal)
    {
        parseDepth += 1
        defer { parseDepth -= 1 }
        let resetSerialAtStart = resetSerial
#if canImport(os) && !SWIFTTERM_EMBEDDED
        let signpostID = OSSignpostID(log: EscapeSequenceParser.profileLog)
        if EscapeSequenceParser.profileEnabled {
            os_signpost(.begin, log: EscapeSequenceParser.profileLog, name: "Parser.Parse", signpostID: signpostID)
        }
        defer {
            if EscapeSequenceParser.profileEnabled {
                os_signpost(.end, log: EscapeSequenceParser.profileLog, name: "Parser.Parse", signpostID: signpostID)
            }
        }
#endif
        // One reference for the parse call. Print and line feed borrow it.
        var activeBuffer = terminal._buffer
        var code : UInt8 = 0
        var transition : UInt8 = 0
        var error = false
        var currentState = self.currentState.rawValue
        var print = -1
        var dcs = -1
        var osc = self._osc
        self._osc = []
        var oscLimitExceeded = self._oscLimitExceeded
        self._oscLimitExceeded = false
        var oscIgnoredPrefixBytes = self._oscIgnoredPrefixBytes
        self._oscIgnoredPrefixBytes = false
        var oscStartedWithC1 = self._oscStartedWithC1
        self._oscStartedWithC1 = false
        var apc = self._apc
        self._apc = []
        var apcLimitExceeded = self._apcLimitExceeded
        self._apcLimitExceeded = false
        var collect = self._collect
        self._collect = []
        var pars = self._pars
        self._pars = CsiParameterStorage()
        var parsColonMask = self._parsColonMask
        self._parsColonMask = 0
        var parameterLimitExceeded = self._parameterLimitExceeded
        let lastInputWasGraphic = self._lastInputWasGraphic
        var sequenceFollowsGraphic = self._sequenceFollowsGraphic
        let tableData = table.table
        var dcsHandler = activeDcsHandler

        func ownedSlice(_ range: Range<Int>) -> ArraySlice<UInt8> {
            let result = data.extracting(range).copiedBytes()
            return result[...]
        }

        // These helpers take the accumulation buffers as `inout` parameters
        // rather than capturing them. A nested function that captures a
        // mutable local boxes that local, and every access in the hot parse
        // loop then goes through a dynamic exclusivity check.
        func appendBytes(_ range: Range<Int>, to output: inout [UInt8]) {
            output.reserveCapacity(output.count + range.count)
            for index in range {
                output.append(data[index])
            }
        }

        func appendApcBytes(
            _ range: Range<Int>,
            to apc: inout [UInt8],
            _ apcLimitExceeded: inout Bool)
        {
            guard !apcLimitExceeded else { return }
            let remaining = EscapeSequenceParser.maximumApcBytes - apc.count
            if range.count > remaining {
                if remaining > 0 {
                    appendBytes(range.lowerBound..<(range.lowerBound + remaining), to: &apc)
                }
                apcLimitExceeded = true
                return
            }
            appendBytes(range, to: &apc)
        }

        //dump (data)
            
        // process input string
        var i = 0
        let end = data.count
        // A read from the host can end in the middle of a UTF-8 scalar in an OSC or APC payload, so this chunk starts with its continuation bytes.
        // The table would take 0x80-0x9f for C1 controls, abort the sequence and print the rest of its payload on screen.
        // Within a chunk the `oscPut` run already keeps them as payload, and 0x9c is routed there by the table, so the remaining continuation bytes are kept here.
        // These run once per chunk rather than in the loop: a per-byte check slows ordinary ESC and CSI input.
        if currentState == ParserState.oscString.rawValue, i < end, data[i] >= 0x80, data[i] < 0xa0 {
            i = consumeLeadingOscBytes(data, from: i, osc: &osc, limitExceeded: &oscLimitExceeded, terminal)
        } else if currentState == ParserState.apcString.rawValue {
            while i < end, data[i] >= 0x80, data[i] < 0xa0, data[i] != 0x9c, apcLimitExceeded || EscapeSequenceParser.stringExpectsUTF8Continuation(apc) {
                appendApcBytes(i..<(i + 1), to: &apc, &apcLimitExceeded)
                i += 1
            }
        }
        while i < end {
            code = data[i]

            // 1f..80 are printable ascii characters
            // c2..f3 are valid utf8 beginning of sequence elements, and most importantly,
            // does not cover 0x90 which is the DCS initiator in 8 bit mode.
            
            // The nice code is commented out, because this ends up consuming valid utf8 code when
            // we are in the middle of things (force a small reading buffer to see more easily)
            if currentState == ParserState.ground.rawValue && code > 0x1f  { // }(code > 0x1f && code < 0x80 || (code > 0xc2 && code < 0xf3)) {
                print = (~print != 0) ? print : i
                i = ByteRunScanner.firstC0Byte(in: data, from: i + 1)
                continue;
            }
            
            // shortcut for CSI params
            if currentState == ParserState.csiParam.rawValue && (code > 0x2f && code < 0x3a) {
                if !parameterLimitExceeded {
                    pars.accumulateDigit(code)
                }
                i += 1
                continue
            }
            
            // Normal transition and action loop
            transition = tableData [(Int(currentState) << 8) | Int (UInt8 ((code < 0xa0 ? code : EscapeSequenceParser.NonAsciiPrintable)))]
            let action = ParserAction.decode (transition >> 4)
            var consumed = 1
            switch action {
            case .print:
                print = (~print != 0) ? print : i
            case .execute:
                if ~print != 0 {
                    terminal.handlePrintBorrowed(data.extracting(print..<i), activeBuffer: &activeBuffer)
                    print = -1
                }
                if code >= 10 && code <= 12 {
                    // LF, VT, and FF are all a basic line feed.
                    terminal.cmdLineFeedBasic(activeBuffer: &activeBuffer)
                } else {
                    dispatchExecute(code: code, terminal)
                }
            case .ignore:
                if currentState == ParserState.oscString.rawValue {
                    // Keep these bytes and count them towards the strict OSC
                    // limit. Other OSC commands ignore them.
                    let kept = appendIgnoredOscByte(data, at: i, osc: &osc,
                                                    limitExceeded: &oscLimitExceeded, terminal)
                    if kept > 0 {
                        consumed = kept
                    } else {
                        oscIgnoredPrefixBytes = true
                    }
                }
                // handle leftover print or dcs chars
                if ~print != 0 {
                    terminal.handlePrintBorrowed(data.extracting(print..<i), activeBuffer: &activeBuffer)
                    print = -1
                } else if ~dcs != 0 {
                    dcsHandler?.put(data: ownedSlice(dcs..<i))
                    dcs = -1
                }
            case .error:
                let decodedCurrentState = ParserState (rawValue: currentState)!
                // chars higher than 0x9f are handled by this action
                // to keep the transition table small
                if code > 0x9f {
                    switch decodedCurrentState {
                    case .ground:
                        print = (~print != 0) ? print : i;
                    case .csiIgnore:
                        transition |= ParserState.csiIgnore.rawValue;
                    case .dcsIgnore:
                        transition |= ParserState.dcsIgnore.rawValue;
                    case .dcsPassthrough:
                        dcs = (~dcs != 0) ? dcs : i;
                        transition |= ParserState.dcsPassthrough.rawValue;
                        break;
                    default:
                        error = true;
                        break;
                    }
                } else {
                    error = true;
                }
                // if we end up here a real error happened
                if error {
                    let state = ParsingState ()
                    state.position = i
                    state.code = code
                    state.currentState = decodedCurrentState
                    state.print = print
                    state.dcs = dcs
                    state.osc = osc
                    state.apc = apc
                    state.collect = collect
                    terminal.log ("SwiftTerm: Parsing error, state: \(state)")
                    if state.abort {
                        return;
                    }
                    error = false;
                }
            case .csiDispatch:
                if !parameterLimitExceeded {
                    if code == 0x62 { repeatFollowsGraphic = sequenceFollowsGraphic }
                    // cmdCharAttributes is the only reader of separator type.
                    if code == 0x6d { _parsColonMask = parsColonMask }
                    pars.withView { view in
                        dispatchCsi(code: code, pars: view, collect: collect, terminal)
                    }
                }
            case .param:
                if code == 0x3b || code == 0x3a {
                    if pars.count >= EscapeSequenceParser.maximumParameterCount {
                        parameterLimitExceeded = true
                    } else if !parameterLimitExceeded {
                        if code == 0x3a {
                            parsColonMask |= UInt64(1) << UInt64(pars.count - 1)
                        }
                        pars.append (0)
                    }
                } else if !parameterLimitExceeded {
                    pars.accumulateDigit(code)
                }
            case .escDispatch:
                if currentState == ParserState.strictOscEscape.rawValue {
                    let complete = finishStrictOscSt(code, osc: &osc,
                                                     limitExceeded: &oscLimitExceeded, terminal)
                    let nextState = complete ? ParserState.ground : ParserState.escape
                    transition = (transition & 0xf0) | nextState.rawValue
                    consumed = complete ? 1 : 0
                } else {
                    dispatchEsc(collect: collect, code: code, terminal)
                }
            case .collect:
                collect.append (code)
            case .clear:
                // A sequence that starts in the ground state follows a graphic
                // character when text is pending, or when it starts this call
                // and the last call ended with text.
                if ~print != 0 {
                    terminal.handlePrintBorrowed(data.extracting(print..<i), activeBuffer: &activeBuffer)
                    print = -1
                    sequenceFollowsGraphic = true
                } else if currentState == ParserState.ground.rawValue {
                    sequenceFollowsGraphic = i == 0 && lastInputWasGraphic
                }
                EscapeSequenceParser.resetOsc (&osc, &oscLimitExceeded)
                oscIgnoredPrefixBytes = false
                oscStartedWithC1 = false
                EscapeSequenceParser.resetApc (&apc, &apcLimitExceeded)
                pars.reset()
                parsColonMask = 0
                if !collect.isEmpty { collect.removeAll (keepingCapacity: true) }
                parameterLimitExceeded = false
                dcs = -1
                terminal.printStateReset()
                // An ESC that starts a whole CSI sequence, as most SGR, cursor
                // and erase commands are, gets the rest of the table's actions
                // in one pass: the clear for the [ is the one just done, then
                // collect, parameter and dispatch, back to ground. In every
                // state whose ESC clears, it goes to escape, and escape's [
                // clears again into CSI entry, so the state before it doesn't
                // matter. Anything the table treats otherwise (controls inside,
                // a prefix after parameters, too many parameters, the end of
                // this chunk) goes on byte by byte from the escape state.
                if code == 0x1b {
                    let length = EscapeSequenceParser.simpleCsiLength(data, at: i)
                    if length > 0 {
                        if data[i + length - 1] == 0x62 { repeatFollowsGraphic = sequenceFollowsGraphic }
                        dispatchWholeCsi(data, at: i, length: length, pars: &pars,
                                         parsColonMask: &parsColonMask, collect: &collect, terminal)
                        transition = (transition & 0xf0) | ParserState.ground.rawValue
                        consumed = length
                    }
                }
            case .dcsHook:
                // A handler from an earlier, unterminated DCS must not survive
                // into this one, or it answers a sequence that is not its own.
                dcsHandler = nil
                if !parameterLimitExceeded {
                    pars.withView { view in
                        if let handler = dispatchDcs(collect: collect, code: code, pars: view, terminal) {
                            dcsHandler = handler
                            handler.hook(collect: collect, parameters: view, flag: code)
                        }
                    }
                }
            case .dcsPut:
                dcs = (~dcs != 0) ? dcs : i
            case .dcsUnhook:
                if let d = dcsHandler {
                    // The payload can already be flushed: a request split over
                    // several feeds pushes each block at the end of that block,
                    // and a request can have no payload at all. `unhook` must
                    // still run, or the sequence never gets its reply.
                    if ~dcs != 0 {
                        d.put(data: ownedSlice(dcs..<i))
                    }
                    d.unhook ()
                    dcsHandler = nil
                }
                if code == 0x1b {
                    transition |= ParserState.escape.rawValue
                }
                EscapeSequenceParser.resetOsc (&osc, &oscLimitExceeded)
                oscIgnoredPrefixBytes = false
                oscStartedWithC1 = false
                EscapeSequenceParser.resetApc (&apc, &apcLimitExceeded)
                pars.reset()
                parsColonMask = 0
                if !collect.isEmpty { collect.removeAll (keepingCapacity: true) }
                parameterLimitExceeded = false
                dcs = -1
                terminal.printStateReset()
            case .oscStart:
                if ~print != 0 {
                    terminal.handlePrintBorrowed(data.extracting(print..<i), activeBuffer: &activeBuffer)
                    print = -1
                }
                let nextState = transition & 15
                if nextState == ParserState.apcString.rawValue {
                    apc = []
                    apcLimitExceeded = false
                } else {
                    startOsc(&osc, &oscLimitExceeded)
                    oscIgnoredPrefixBytes = false
                    oscStartedWithC1 = code == 0x9d
                }
            case .oscPut:
                var j: Int
                var c1Terminated = false
                if currentState == ParserState.apcString.rawValue {
                    j = ByteRunScanner.firstC0Byte(in: data, from: i)
                    appendApcBytes(i..<j, to: &apc, &apcLimitExceeded)
                } else {
                    (j, c1Terminated) = consumeOscRun(data, from: i, osc: &osc,
                                                    limitExceeded: &oscLimitExceeded,
                                                    ignoredPrefixBytes: oscIgnoredPrefixBytes,
                                                    startedWithC1: oscStartedWithC1, terminal)
                    if c1Terminated {
                        endStringSequence(
                            osc: &osc,
                            oscLimitExceeded: &oscLimitExceeded,
                            apc: &apc,
                            apcLimitExceeded: &apcLimitExceeded,
                            pars: &pars,
                            parsColonMask: &parsColonMask,
                            collect: &collect,
                            parameterLimitExceeded: &parameterLimitExceeded,
                            dcs: &dcs,
                            terminal)
                        oscIgnoredPrefixBytes = false
                        oscStartedWithC1 = false
                        transition = (transition & 0xf0) | ParserState.ground.rawValue
                    }
                }
                consumed = c1Terminated ? j - i + 1 : j - i
            case .oscEnd:
                if currentState == ParserState.apcString.rawValue {
                    if !apcLimitExceeded && apc.count != 0 && code != ControlCodes.CAN && code != ControlCodes.SUB {
                        let command = apc[apc.startIndex]
                        let content = apc.count > 1 ? apc[(apc.startIndex+1)...] : ArraySlice<UInt8>()
                        dispatchApc(command: command, content: content, terminal)
                    }
                } else {
                    if code != ControlCodes.CAN && code != ControlCodes.SUB {
                        if code == 0x1b, !oscLimitExceeded,
                           !oscIgnoredPrefixBytes,
                           EscapeSequenceParser.isStrictFramedOsc(osc),
                           !(oscStartedWithC1 && EscapeSequenceParser.isProgramResumeOsc(osc)) {
                            transition = (transition & 0xf0) | ParserState.strictOscEscape.rawValue
                        } else {
                            dispatchAccumulatedOsc(osc, limitExceeded: oscLimitExceeded,
                                                   ignoredPrefixBytes: oscIgnoredPrefixBytes,
                                                   startedWithC1: oscStartedWithC1,
                                                   terminator: code, terminal)
                        }
                    }
                }
                if code == 0x1b {
                    if transition & 0x0f != ParserState.strictOscEscape.rawValue {
                        transition = (transition & 0xf0) | ParserState.escape.rawValue
                    }
                }
                if transition & 0x0f != ParserState.strictOscEscape.rawValue {
                    EscapeSequenceParser.resetOsc (&osc, &oscLimitExceeded)
                }
                oscIgnoredPrefixBytes = false
                oscStartedWithC1 = false
                EscapeSequenceParser.resetApc (&apc, &apcLimitExceeded)
                pars.reset()
                parsColonMask = 0
                if !collect.isEmpty { collect.removeAll (keepingCapacity: true) }
                parameterLimitExceeded = false
                dcs = -1
                terminal.printStateReset()
            case .reserved:
                break
            }
            currentState = transition & 15
            i += consumed
        }
        // push leftover pushable buffers to terminal
        if currentState == ParserState.ground.rawValue && (~print != 0) {
            terminal.handlePrintBorrowed(data.extracting(print..<end), activeBuffer: &activeBuffer)
        } else if currentState == ParserState.dcsPassthrough.rawValue && (~dcs != 0) && dcsHandler != nil {
            dcsHandler!.put(data: ownedSlice(dcs..<end))
        }
        // Text that ends this call can be repeated by a REP at the start of
        // the next, also after a reset earlier in this call.
        if end > 0 {
            _lastInputWasGraphic = currentState == ParserState.ground.rawValue && ~print != 0
        }
        _sequenceFollowsGraphic = sequenceFollowsGraphic
        if didResetDuringParse && resetSerial != resetSerialAtStart {
            if parseDepth == 1 {
                didResetDuringParse = false
            }
            return
        }

        // save non pushable buffers
        _osc = osc
        _oscLimitExceeded = oscLimitExceeded
        _oscIgnoredPrefixBytes = oscIgnoredPrefixBytes
        _oscStartedWithC1 = oscStartedWithC1
        _apc = apc
        _apcLimitExceeded = apcLimitExceeded
        _collect = collect
        _pars = pars
        _parsColonMask = parsColonMask
        _parameterLimitExceeded = parameterLimitExceeded
        
        // save active dcs handler reference
        activeDcsHandler = dcsHandler
        
        // save state
        
        self.currentState = ParserState (rawValue: currentState)!
        
    }
    
    /// Parses a complete decimal value, rejecting malformed input and integer overflow.
    static func parseDecimal (_ str: ArraySlice<UInt8>) -> Int?
    {
        guard !str.isEmpty else { return nil }

        var result = 0
        for x in str {
            guard x >= 48 && x <= 57 else { return nil }

            let digit = Int(x - 48)
            guard result <= (Int.max - digit) / 10 else {
                return nil
            }
            result = result * 10 + digit
        }
        return result
    }
}
