import Testing
@testable import SwiftTerm

struct KittyModifiedSpecialKeyTests {
    private func encode(_ key: KittyFunctionalKey, _ modifiers: KittyKeyboardModifiers,
                        _ type: KittyKeyboardEventType, _ flags: KittyKeyboardFlags) -> String? {
        let encoder = KittyKeyboardEncoder(flags: flags, applicationCursor: false,
                                           applicationKeypad: false, backspaceSendsControlH: false)
        return encoder.encode(KittyKeyEvent(key: .functional(key), modifiers: modifiers, eventType: type,
                                            text: nil, shiftedKey: nil, baseLayoutKey: nil))
            .map { String(decoding: $0, as: UTF8.self) }
    }

    private let keys: [(KittyFunctionalKey, Int, String)] =
        [(.enter, 13, "\r"), (.tab, 9, "\t"), (.backspace, 127, "\u{7f}")]
    private let modifiers: [(KittyKeyboardModifiers, Int)] = [(.shift, 2), (.alt, 3), (.ctrl, 5)]

    // T1
    @Test func escapePressKeepsItsModifiers() {
        for (modifier, value) in modifiers + [(.capsLock, 65)] {
            #expect(encode(.escape, modifier, .press, .reportEvents) == "\u{1b}[27;\(value)u")
            #expect(encode(.escape, modifier, .repeatPress, .reportEvents) == "\u{1b}[27;\(value):2u")
            #expect(encode(.escape, modifier, .release, .reportEvents) == "\u{1b}[27;\(value):3u")
        }
    }

    // T2
    @Test func enterTabBackspaceKeepTheirModifiers() {
        for (key, code, _) in keys {
            for (modifier, value) in modifiers {
                #expect(encode(key, modifier, .press, .reportEvents) == "\u{1b}[\(code);\(value)u")
                #expect(encode(key, modifier, .repeatPress, .reportEvents) == "\u{1b}[\(code);\(value):2u")
                #expect(encode(key, modifier, .release, .reportEvents) == nil)
            }
        }
    }

    // T3
    @Test func enterTabBackspaceStayLegacyWithoutRealModifiers() {
        for flags in [KittyKeyboardFlags.disambiguate, .reportEvents, [.disambiguate, .reportEvents]] {
            for (key, _, legacy) in keys {
                for modifier in [[], .capsLock, .numLock] as [KittyKeyboardModifiers] {
                    #expect(encode(key, modifier, .press, flags) == legacy)
                    #expect(encode(key, modifier, .repeatPress, flags) == legacy)
                    #expect(encode(key, modifier, .release, flags) == nil)
                }
            }
        }
    }

    // T4
    @Test func alternatesAloneKeepsLegacyBytes() {
        #expect(encode(.escape, .shift, .press, .reportAlternates) == "\u{1b}")
        #expect(encode(.escape, .alt, .press, .reportAlternates) == "\u{1b}\u{1b}")
        #expect(encode(.enter, .shift, .press, .reportAlternates) == "\r")
        #expect(encode(.tab, .shift, .press, .reportAlternates) == "\u{1b}[Z")
        #expect(encode(.backspace, .ctrl, .press, .reportAlternates) == "\u{08}")
    }
}
