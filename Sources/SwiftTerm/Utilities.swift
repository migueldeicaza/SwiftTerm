//
//  Utilities.swift
//  SwiftTerm
//
//  Created by Miguel de Icaza on 3/4/20.
//  Copyright © 2020 Miguel de Icaza. All rights reserved.
//

#if !SWIFTTERM_EMBEDDED
import Foundation
#endif

struct UnicodeUtil {
    enum IndicConjunctBreak: UInt8 {
        case none
        case consonant
        case linker
        case extend
    }
    /**
     * Returns the number of expected bytes on a well-formed UTF8 string based on the first byte of the sequence,
     * or -1 for a byte that cannot start a sequence (a continuation byte, an overlong lead byte C0 or C1,
     * or a lead byte above F4).
     */
    @inline(__always)
    static func expectedSizeFromFirstByte (_ b: UInt8) -> Int
    {
        // Comparisons, not a table: a static array costs an access check and
        // a bounds check for each character on the print path.
        if b < 0x80 {
            return 1
        }
        if b < 0xC2 {
            return -1
        }
        if b < 0xE0 {
            return 2
        }
        if b < 0xF0 {
            return 3
        }
        return b < 0xF5 ? 4 : -1
    }
    
    struct LH {
        var lo: UInt32
        var hi: UInt32
    }
    private static let combining: [LH] = [
        LH (lo:0x0300, hi: 0x036F), LH (lo: 0x0483, hi: 0x0486), LH (lo: 0x0488, hi: 0x0489),
        LH (lo:0x0591, hi: 0x05BD), LH (lo: 0x05BF, hi: 0x05BF), LH (lo: 0x05C1, hi: 0x05C2),
        LH (lo:0x05C4, hi: 0x05C5), LH (lo: 0x05C7, hi: 0x05C7), LH (lo: 0x0600, hi: 0x0603),
        LH (lo:0x0610, hi: 0x0615), LH (lo: 0x064B, hi: 0x065E), LH (lo: 0x0670, hi: 0x0670),
        LH (lo:0x06D6, hi: 0x06E4), LH (lo: 0x06E7, hi: 0x06E8), LH (lo: 0x06EA, hi: 0x06ED),
        LH (lo:0x070F, hi: 0x070F), LH (lo: 0x0711, hi: 0x0711), LH (lo: 0x0730, hi: 0x074A),
        LH (lo:0x07A6, hi: 0x07B0), LH (lo: 0x07EB, hi: 0x07F3), LH (lo: 0x0901, hi: 0x0902),
        LH (lo:0x093C, hi: 0x093C), LH (lo: 0x0941, hi: 0x0948), LH (lo: 0x094D, hi: 0x094D),
        LH (lo:0x0951, hi: 0x0954), LH (lo: 0x0962, hi: 0x0963), LH (lo: 0x0981, hi: 0x0981),
        LH (lo:0x09BC, hi: 0x09BC), LH (lo: 0x09C1, hi: 0x09C4), LH (lo: 0x09CD, hi: 0x09CD),
        LH (lo:0x09E2, hi: 0x09E3), LH (lo: 0x0A01, hi: 0x0A02), LH (lo: 0x0A3C, hi: 0x0A3C),
        LH (lo:0x0A41, hi: 0x0A42), LH (lo: 0x0A47, hi: 0x0A48), LH (lo: 0x0A4B, hi: 0x0A4D),
        LH (lo:0x0A70, hi: 0x0A71), LH (lo: 0x0A81, hi: 0x0A82), LH (lo: 0x0ABC, hi: 0x0ABC),
        LH (lo:0x0AC1, hi: 0x0AC5), LH (lo: 0x0AC7, hi: 0x0AC8), LH (lo: 0x0ACD, hi: 0x0ACD),
        LH (lo:0x0AE2, hi: 0x0AE3), LH (lo: 0x0B01, hi: 0x0B01), LH (lo: 0x0B3C, hi: 0x0B3C),
        LH (lo:0x0B3F, hi: 0x0B3F), LH (lo: 0x0B41, hi: 0x0B43), LH (lo: 0x0B4D, hi: 0x0B4D),
        LH (lo:0x0B56, hi: 0x0B56), LH (lo: 0x0B82, hi: 0x0B82), LH (lo: 0x0BC0, hi: 0x0BC0),
        LH (lo:0x0BCD, hi: 0x0BCD), LH (lo: 0x0C3E, hi: 0x0C40), LH (lo: 0x0C46, hi: 0x0C48),
        LH (lo:0x0C4A, hi: 0x0C4D), LH (lo: 0x0C55, hi: 0x0C56), LH (lo: 0x0CBC, hi: 0x0CBC),
        LH (lo:0x0CBF, hi: 0x0CBF), LH (lo: 0x0CC6, hi: 0x0CC6), LH (lo: 0x0CCC, hi: 0x0CCD),
        LH (lo:0x0CE2, hi: 0x0CE3), LH (lo: 0x0D41, hi: 0x0D43), LH (lo: 0x0D4D, hi: 0x0D4D),
        LH (lo:0x0DCA, hi: 0x0DCA), LH (lo: 0x0DD2, hi: 0x0DD4), LH (lo: 0x0DD6, hi: 0x0DD6),
        LH (lo:0x0E31, hi: 0x0E31), LH (lo: 0x0E34, hi: 0x0E3A), LH (lo: 0x0E47, hi: 0x0E4E),
        LH (lo:0x0EB1, hi: 0x0EB1), LH (lo: 0x0EB4, hi: 0x0EB9), LH (lo: 0x0EBB, hi: 0x0EBC),
        LH (lo:0x0EC8, hi: 0x0ECD), LH (lo: 0x0F18, hi: 0x0F19), LH (lo: 0x0F35, hi: 0x0F35),
        LH (lo:0x0F37, hi: 0x0F37), LH (lo: 0x0F39, hi: 0x0F39), LH (lo: 0x0F71, hi: 0x0F7E),
        LH (lo:0x0F80, hi: 0x0F84), LH (lo: 0x0F86, hi: 0x0F87), LH (lo: 0x0F90, hi: 0x0F97),
        LH (lo:0x0F99, hi: 0x0FBC), LH (lo: 0x0FC6, hi: 0x0FC6), LH (lo: 0x102D, hi: 0x1030),
        LH (lo:0x1032, hi: 0x1032), LH (lo: 0x1036, hi: 0x1037), LH (lo: 0x1039, hi: 0x1039),
        LH (lo:0x1058, hi: 0x1059), LH (lo: 0x1160, hi: 0x11FF), LH (lo: 0x135F, hi: 0x135F),
        LH (lo:0x1712, hi: 0x1714), LH (lo: 0x1732, hi: 0x1734), LH (lo: 0x1752, hi: 0x1753),
        LH (lo:0x1772, hi: 0x1773), LH (lo: 0x17B4, hi: 0x17B5), LH (lo: 0x17B7, hi: 0x17BD),
        LH (lo:0x17C6, hi: 0x17C6), LH (lo: 0x17C9, hi: 0x17D3), LH (lo: 0x17DD, hi: 0x17DD),
        LH (lo:0x180B, hi: 0x180D), LH (lo: 0x18A9, hi: 0x18A9), LH (lo: 0x1920, hi: 0x1922),
        LH (lo:0x1927, hi: 0x1928), LH (lo: 0x1932, hi: 0x1932), LH (lo: 0x1939, hi: 0x193B),
        LH (lo:0x1A17, hi: 0x1A18), LH (lo: 0x1B00, hi: 0x1B03), LH (lo: 0x1B34, hi: 0x1B34),
        LH (lo:0x1B36, hi: 0x1B3A), LH (lo: 0x1B3C, hi: 0x1B3C), LH (lo: 0x1B42, hi: 0x1B42),
        LH (lo:0x1B6B, hi: 0x1B73), LH (lo: 0x1DC0, hi: 0x1DCA), LH (lo: 0x1DFE, hi: 0x1DFF),
        LH (lo:0x200B, hi: 0x200F), LH (lo: 0x202A, hi: 0x202E), LH (lo: 0x2060, hi: 0x2063),
        LH (lo:0x206A, hi: 0x206F), LH (lo: 0x20D0, hi: 0x20EF), LH (lo: 0x302A, hi: 0x302F),
        LH (lo:0x3099, hi: 0x309A), LH (lo: 0xA806, hi: 0xA806), LH (lo: 0xA80B, hi: 0xA80B),
        LH (lo:0xA825, hi: 0xA826), LH (lo: 0xFB1E, hi: 0xFB1E), LH (lo: 0xFE00, hi: 0xFE0F),
        LH (lo:0xFE20, hi: 0xFE23), LH (lo: 0xFEFF, hi: 0xFEFF), LH (lo: 0xFFF9, hi: 0xFFFB),
        LH (lo:0x10A01, hi: 0x10A03), LH (lo: 0x10A05, hi: 0x10A06), LH (lo: 0x10A0C, hi: 0x10A0F),
        LH (lo:0x10A38, hi: 0x10A3A), LH (lo: 0x10A3F, hi: 0x10A3F), LH (lo: 0x1D167, hi: 0x1D169),
        LH (lo:0x1D173, hi: 0x1D182), LH (lo: 0x1D185, hi: 0x1D18B), LH (lo: 0x1D1AA, hi: 0x1D1AD),
        LH (lo:0x1D242, hi: 0x1D244), LH (lo: 0xE0001, hi: 0xE0001), LH (lo: 0xE0020, hi: 0xE007F),
        LH (lo:0xE0100, hi: 0xE01EF)
    ]
    
    // This is the list of emoji that uses two columns - notice that this is not a
    // list of all emoji, it explicitly excludes those that fit in a single column.
    //
    // That said, this is probably the wrong approach, as it might be possible that
    // the various emoji could have different sizes depending on the font - so I
    // should probably compute whether the character overflows given the current font
    // this would adjust correctly over time and be more resilient.
    private static let twoColumnEmoji: [LH] = [
        // ⌚, ⌛
        LH (lo: 0x231a, hi: 0x231b),
        // assorted playback
        LH (lo: 0x23e9, hi: 0x23f0),
        // ⏳
        LH (lo: 0x23f3, hi: 0x23f3),
        // Ⓜ
        LH (lo: 0x24c2, hi: 0x24c2),
        // ◽, ◾
        LH (lo: 0x25fd, hi: 0x25fe),
        // ☔, ☕
        LH (lo: 0x2614, hi: 0x2615),
        // religious and political symbols:
        LH (lo: 0x2626, hi: 0x2626),
        LH (lo: 0x262a, hi: 0x262a),
        LH (lo: 0x262c, hi: 0x262c),
        LH (lo: 0x262e, hi: 0x262f),
        LH (lo: 0x2638, hi: 0x2638),
        // zodiac signs
        LH (lo: 0x2648, hi: 0x2653),
        // ♿
        LH (lo: 0x267f, hi: 0x267f),
        // ⚓
        LH (lo: 0x2693, hi: 0x2693),
        // ⚡
        LH (lo: 0x26a1, hi: 0x26a1),
        // ⚧
        LH (lo: 0x26a7, hi: 0x26a7),
        // ⚪, ⚫
        LH (lo: 0x26aa, hi: 0x26ab),
        // balls
        LH (lo: 0x26bd, hi: 0x26be),
        // snowman, clouds
        LH (lo: 0x26c4, hi: 0x26c5),
        // another zodiac looking sign
        LH (lo: 0x26ce, hi: 0x26ce),
        // ⛔
        LH (lo: 0x26d4, hi: 0x26d4),
        // ⛪
        LH (lo: 0x26ea, hi: 0x26ea),
        //
        LH (lo: 0x26f2, hi: 0x26f5),
        // ⛺
        LH (lo: 0x26fa, hi: 0x26fa),
        // ⛽
        LH (lo: 0x26fd, hi: 0x26fd),
        // ✅
        LH (lo: 0x2705, hi: 0x2705),
        // ✊, ✋
        LH (lo: 0x270a, hi: 0x270b),
        // ✝️, ✡️
        LH (lo: 0x271d, hi: 0x271d),
        LH (lo: 0x2721, hi: 0x2721),
        // ✨
        LH (lo: 0x2728, hi: 0x2728),
        // ❌
        LH (lo: 0x274c, hi: 0x274c),
        // ❎
        LH (lo: 0x274e, hi: 0x274e),
        //
        LH (lo: 0x2753, hi: 0x2755),
        // 
        LH (lo: 0x2757, hi: 0x2757),
        LH (lo: 0x2795, hi: 0x2797),
        LH (lo: 0x27b0, hi: 0x27b0),
        LH (lo: 0x27bf, hi: 0x27bf),
        LH (lo: 0x2b05, hi: 0x2b07),
        LH (lo: 0x2b1b, hi: 0x2b1c),
        LH (lo: 0x2b50, hi: 0x2b50),
        LH (lo: 0x2b55, hi: 0x2b55),
        LH (lo: 0x3030, hi: 0x3030),
        LH (lo: 0x303d, hi: 0x303d),
        LH (lo: 0x3297, hi: 0x3297),
        LH (lo: 0x3299, hi: 0x3299),
        LH (lo: 0x1f004, hi: 0x1f004),
        LH (lo: 0x1f0cf, hi: 0x1f0cf),
        LH (lo: 0x1f170, hi: 0x1f189),
        
        LH (lo: 0x1f18e, hi: 0x1f19a),
        // boxed letters
        LH (lo: 0x1f1e6, hi: 0x1f1ff),
        
        LH (lo: 0x1f201, hi: 0x1f202),
        LH (lo: 0x1f21a, hi: 0x1f21a),
        LH (lo: 0x1f22f, hi: 0x1f22f),
        LH (lo: 0x1f232, hi: 0x1f23a),

        LH (lo: 0x1f250, hi: 0x1f251),

        LH (lo: 0x1f300, hi: 0x1f321),

        LH (lo: 0x1f324, hi: 0x1f393),
        LH (lo: 0x1f396, hi: 0x1f397),
        LH (lo: 0x1f399, hi: 0x1f39b),
        LH (lo: 0x1f39e, hi: 0x1f3f0),
        LH (lo: 0x1f3f3, hi: 0x1f3f5),
        LH (lo: 0x1f3f7, hi: 0x1f4fd),
        LH (lo: 0x1f4ff, hi: 0x1f53d),
        LH (lo: 0x1f549, hi: 0x1f54e),
        LH (lo: 0x1f550, hi: 0x1f567),
        LH (lo: 0x1f56f, hi: 0x1f570),
        LH (lo: 0x1f573, hi: 0x1f57a),
        LH (lo: 0x1f587, hi: 0x1f587),
        LH (lo: 0x1f58a, hi: 0x1f58d),
        LH (lo: 0x1f590, hi: 0x1f590),
        LH (lo: 0x1f595, hi: 0x1f596),
        LH (lo: 0x1f5a4, hi: 0x1f5a5),
        LH (lo: 0x1f5a8, hi: 0x1f5a8),
        LH (lo: 0x1f5b1, hi: 0x1f5b2),
        LH (lo: 0x1f5bc, hi: 0x1f5bc),
        LH (lo: 0x1f5c2, hi: 0x1f5c4),
        LH (lo: 0x1f5d1, hi: 0x1f5d3),
        LH (lo: 0x1f5dc, hi: 0x1f5de),
        LH (lo: 0x1f5e1, hi: 0x1f5e1),
        LH (lo: 0x1f5e3, hi: 0x1f5e3),
        LH (lo: 0x1f5e8, hi: 0x1f5e8),
        LH (lo: 0x1f5ef, hi: 0x1f5ef),
        LH (lo: 0x1f5f3, hi: 0x1f5f3),
        LH (lo: 0x1f5fa, hi: 0x1f64f),
        LH (lo: 0x1f680, hi: 0x1f6c5),
        LH (lo: 0x1f6cb, hi: 0x1f6d2),
        LH (lo: 0x1f6d5, hi: 0x1f6d7),
        LH (lo: 0x1f6dc, hi: 0x1f6e5),
        LH (lo: 0x1f6e9, hi: 0x1f6e9),
        LH (lo: 0x1f6eb, hi: 0x1f6ec),
        LH (lo: 0x1f6f0, hi: 0x1f6f0),
        LH (lo: 0x1f6f3, hi: 0x1f6fc),
        LH (lo: 0x1f7e0, hi: 0x1f7eb),
        LH (lo: 0x1f7f0, hi: 0x1f7f0),
        LH (lo: 0x1f90c, hi: 0x1f93a),
        LH (lo: 0x1f93c, hi: 0x1f945),
        LH (lo: 0x1f947, hi: 0x1f9ff),
        LH (lo: 0x1fa70, hi: 0x1fa7c),
        LH (lo: 0x1fa80, hi: 0x1fa88),
        LH (lo: 0x1fa90, hi: 0x1fabd),
        LH (lo: 0x1fabf, hi: 0x1fac5),
        LH (lo: 0x1face, hi: 0x1fadb),
        LH (lo: 0x1fae0, hi: 0x1fae8),
        LH (lo: 0x1fabf, hi: 0x1fac5),
        LH (lo: 0x1face, hi: 0x1fadb),
        LH (lo: 0x1fae0, hi: 0x1fae8),
        LH (lo: 0x1faf0, hi: 0x1faf8),


]
    
    static func bisearch (rune: UInt32, table: [LH], max _max: Int) -> Int
    {
        var min = 0
        var mid = 0
        var max = _max

        if rune < table [0].lo || rune > table [max].hi {
            return 0
        }
        while max >= min {
            mid = (min + max) / 2
            if (rune > table [mid].hi) {
                min = mid + 1
            } else if rune < table [mid].lo {
                max = mid - 1
            } else {
                return 1
            }
        }
        return 0
    }

    static func isRegionalIndicator(_ scalar: UnicodeScalar) -> Bool {
        return isRegionalIndicator(scalar.value)
    }

    @inline(__always)
    static func isRegionalIndicator(_ value: UInt32) -> Bool {
        return value >= 0x1F1E6 && value <= 0x1F1FF
    }

    /// Same result as Unicode.Scalar.Properties.isVariationSelector without
    /// the property-trie lookup. Variation_Selector is a closed set: the
    /// Mongolian free variation selectors, VS1-16, and VS17-256.
    @inline(__always)
    static func isVariationSelector (_ value: UInt32) -> Bool {
        // Plain comparisons: range patterns call the generic `~=` on the print path.
        if value < 0x180B {
            return false
        }
        return (value >= 0xFE00 && value <= 0xFE0F)
            || (value <= 0x180F && value != 0x180E)
            || (value >= 0xE0100 && value <= 0xE01EF)
    }

    /// Same result as Unicode.Scalar.Properties.isEmojiModifier without the
    /// property-trie lookup. Emoji_Modifier is exactly the five skin tones.
    @inline(__always)
    static func isEmojiModifier (_ value: UInt32) -> Bool {
        return value >= 0x1F3FB && value <= 0x1F3FF
    }

    /// True when the generated Unicode Emoji data gives the scalar the
    /// Emoji_Modifier_Base property.
    @inline(__always)
    static func isEmojiModifierBase (_ value: UInt32) -> Bool {
        let table = UnicodeWidthData.emojiModifierBase
        return bisearch(rune: value, table: table, max: table.count - 1) != 0
    }

    /// Same result as Unicode.Scalar.Properties.canonicalCombiningClass !=
    /// .notReordered without the property-trie lookup, whose runtime-sized
    /// Properties value forces stack probes into every caller. The generated
    /// table lists the ranges with a nonzero canonical combining class; the
    /// lowest is U+0300, so ASCII and Latin-1 return without searching.
    @inline(__always)
    static func isCombining (_ value: UInt32) -> Bool {
        if value < 0x0300 {
            return false
        }
        let table = UnicodeWidthData.nonzeroCombiningClass
        return bisearch(rune: value, table: table, max: table.count - 1) != 0
    }

    static func isEmojiVs16Base (rune: UnicodeScalar) -> Bool
    {
        if UnicodeWidthData.emojiVs16Base.isEmpty {
            return false
        }
        return bisearch(rune: rune.value, table: UnicodeWidthData.emojiVs16Base, max: UnicodeWidthData.emojiVs16Base.count - 1) != 0
    }

    @inline(__always)
    static func graphemeProperties(_ value: UInt32) -> UInt8 {
        UnicodeWidthData.graphemeProperties(value)
    }

    @inline(__always)
    static func isGraphemePrepend(_ value: UInt32) -> Bool {
        graphemeProperties(value) & UnicodeWidthData.graphemePrependMask != 0
    }

    /// The mutually exclusive Grapheme_Cluster_Break class in bits 0 to 2:
    /// zero, one of the five Hangul classes, or Control.
    @inline(__always)
    static func graphemeClass(properties: UInt8) -> UInt8 {
        properties & UnicodeWidthData.graphemeClassMask
    }

    @inline(__always)
    static func isHangulGraphemeComponent(properties: UInt8) -> Bool {
        let value = graphemeClass(properties: properties)
        return value != 0 && value <= UnicodeWidthData.graphemeClassHangulMax
    }

    @inline(__always)
    static func indicConjunctBreak(_ value: UInt32) -> IndicConjunctBreak {
        indicConjunctBreak(properties: graphemeProperties(value))
    }

    @inline(__always)
    static func indicConjunctBreak(properties: UInt8) -> IndicConjunctBreak {
        switch properties & UnicodeWidthData.incbMask {
        case UnicodeWidthData.incbConsonantValue:
            return .consonant
        case UnicodeWidthData.incbLinkerValue:
            return .linker
        case UnicodeWidthData.incbExtendValue:
            return .extend
        default:
            return .none
        }
    }

    /// True for General_Category=Mc. This answers a terminal-width question —
    /// wcwidth widens a grapheme that carries a spacing mark — and is not the
    /// Grapheme_Cluster_Break=SpacingMark set that the grapheme join test reads.
    static func isSpacingMarkWidth (_ value: UInt32) -> Bool {
        let table = UnicodeWidthData.spacingMarkWidth
        if table.isEmpty { return false }
        return bisearch(rune: value, table: table, max: table.count - 1) != 0
    }

    /// True for canonical combining class 9.
    static func isVirama (_ value: UInt32) -> Bool {
        let table = UnicodeWidthData.virama
        if table.isEmpty { return false }
        return bisearch(rune: value, table: table, max: table.count - 1) != 0
    }

    /// Stands in for a scalar whose exact value cannot change a grapheme join
    /// answer. Printable ASCII carries no break property, is not a regional
    /// indicator and is not a zero-width joiner, so every such scalar
    /// classifies a pair identically. A caller that knows the previous cell
    /// holds printable ASCII passes this instead of reading the byte back.
    static let graphemeNeutralScalar: UInt32 = 0x41

    /// The terminal boundary policy for two adjacent scalars. This follows
    /// UAX #29 with the documented UTS #51 emoji-modifier tailoring.
    enum GraphemeJoin {
        /// The pair always breaks. No segmentation needed.
        case breaks
        /// The pair always joins. No segmentation needed.
        case joins
        /// A rule that reads more than this pair decides: GB11 needs the
        /// Extended_Pictographic before a ZWJ run, GB12 and GB13 need the
        /// count of preceding regional indicators, and GB9c needs the Indic
        /// syllable behind the linker.
        case undecided
    }

    /// Classifies the boundary between `previous` and a non-emoji-modifier
    /// `incoming` scalar from the generated property byte of each.
    ///
    /// `Terminal.handlePrintSlow` runs this for every scalar it prints, so the
    /// answer that ordinary text gets — `.breaks` — costs two table reads and
    /// no allocation. Only `.undecided` reaches the String-building path that
    /// asks the standard library to segment the pair.
    ///
    /// Keep the emoji-modifier rule out of this function. With Apple Swift 6.4,
    /// that rule increased the SIL inliner cost from 122 to 138 while the first
    /// batch call had a benefit of 127. The compiler then left the calls out of
    /// line. The batch decoder rejects emoji modifiers, and `joinWithPrevious`
    /// handles the rule before it calls this function.
    @inline(__always)
    static func graphemeJoinNonEmojiModifier(
        previous: UInt32, previousProperties: UInt8,
        incoming: UInt32, incomingProperties: UInt8,
        incomingWidth: Int
    ) -> GraphemeJoin
    {
        // Ordinary text: neither scalar carries a property that any rule reads.
        // Regional indicators are the one pair left, because GB12 and GB13 key
        // on a range rather than on a property.
        if incomingProperties == 0 && previousProperties == 0 && incomingWidth > 0 {
            if isRegionalIndicator(incoming) {
                return isRegionalIndicator(previous) ? .undecided : .breaks
            }
            return .breaks
        }
        // GB4 and GB5 come before every rule below: a control character
        // breaks on both sides, whatever the other scalar is.
        if graphemeClass(properties: previousProperties) ==
            UnicodeWidthData.graphemeClassControl ||
           graphemeClass(properties: incomingProperties) ==
            UnicodeWidthData.graphemeClassControl {
            return .breaks
        }
        // GB9 and GB9a: Extend, ZWJ and SpacingMark continue any cluster.
        let continuation = UnicodeWidthData.graphemeExtendMask |
            UnicodeWidthData.graphemeSpacingMarkMask
        if incomingProperties & continuation != 0 {
            return .joins
        }
        // GB9b: Prepend joins whatever printable scalar follows it.
        if previousProperties & UnicodeWidthData.graphemePrependMask != 0 {
            return .joins
        }
        // GB6, GB7 and GB8: the Hangul syllable rules.
        let incomingHangul = graphemeClass(properties: incomingProperties)
        if incomingHangul != 0 {
            let previousHangul = graphemeClass(properties: previousProperties)
            let row = UInt8(truncatingIfNeeded:
                UnicodeWidthData.hangulJoinRows >> (UInt64(previousHangul) << 3))
            return row & (1 << incomingHangul) != 0 ? .joins : .breaks
        }
        // GB11: the scalar after an emoji ZWJ sequence.
        if previous == 0x200D {
            return .undecided
        }
        // GB12 and GB13: regional indicators pair into a flag.
        if isRegionalIndicator(incoming) {
            return isRegionalIndicator(previous) ? .undecided : .breaks
        }
        // GB9c: an Indic conjunct needs a linker behind the incoming
        // consonant, which `Terminal.combinedGraphemeScalars` walks back for.
        if incomingProperties & UnicodeWidthData.incbMask ==
            UnicodeWidthData.incbConsonantValue {
            let previousBreak = previousProperties & UnicodeWidthData.incbMask
            if previousBreak == UnicodeWidthData.incbLinkerValue ||
               previousBreak == UnicodeWidthData.incbExtendValue {
                return .undecided
            }
            return .breaks
        }
        // What is left is a zero-width scalar with no break property, such as a
        // spacing mark that UAX #29 excludes from GB9a. The property byte
        // cannot tell those apart from a mark this table has not classified,
        // so let the standard library decide.
        return incomingWidth == 0 ? .undecided : .breaks
    }

    /// Classifies the boundary between `previous` and any `incoming` scalar:
    /// the UTS #51 emoji-modifier rule, then
    /// ``graphemeJoinNonEmojiModifier(previous:previousProperties:incoming:incomingProperties:incomingWidth:)``.
    ///
    /// UTS #51 defines an emoji modifier sequence as an emoji modifier base
    /// followed immediately by an emoji modifier. A standalone modifier must
    /// remain visible.
    @inline(__always)
    static func graphemeJoin(
        previous: UInt32, incoming: UInt32, incomingProperties: UInt8,
        incomingWidth: Int
    ) -> GraphemeJoin
    {
        if isEmojiModifier(incoming) {
            return isEmojiModifierBase(previous) ? .joins : .breaks
        }
        return graphemeJoinNonEmojiModifier(
            previous: previous,
            previousProperties: graphemeProperties(previous),
            incoming: incoming, incomingProperties: incomingProperties,
            incomingWidth: incomingWidth)
    }

    /// True when the terminal makes a narrow cell wide after `incoming`
    /// joins it: a scalar with a column width, or a spacing mark that is not
    /// an Indic linker or a virama. The variation selectors and narrow
    /// regional indicators have rules of their own.
    @inline(__always)
    static func widensJoinedCell(incoming: UInt32, properties: UInt8, width: Int) -> Bool {
        width > 0 || (isSpacingMarkWidth(incoming) &&
                      indicConjunctBreak(properties: properties) != .linker &&
                      !isVirama(incoming))
    }

    /// True when the terminal makes a narrow cell wide as `incoming` joins it
    /// after the scalar `previous`: VS16 after an emoji VS16 base, or a scalar
    /// that ``widensJoinedCell(incoming:properties:width:)`` accepts. Narrow
    /// regional indicators have a rule of their own.
    static func widensJoinedCell(previous: UInt32, incoming: Unicode.Scalar) -> Bool {
        switch incoming.value {
        case 0xFE0F:
            return Unicode.Scalar(previous).map { isEmojiVs16Base(rune: $0) } ?? false
        case 0xFE0E:
            return false
        default:
            return widensJoinedCell(incoming: incoming.value,
                                    properties: graphemeProperties(incoming.value),
                                    width: columnWidth(rune: incoming))
        }
    }

    /// The number of columns the terminal gives `character` when it writes it
    /// into a cell of its own, or 0 when it writes no cell for it (a zero-width
    /// or unprintable character, or a mark with no base). This follows the
    /// insert path of ``Terminal``, which builds the cell one scalar at a time.
    static func columnWidth(of character: Character, regionalIndicatorWidth: RegionalIndicatorWidth) -> Int {
        var width = 0
        var previous: UInt32 = 0
        for scalar in character.unicodeScalars {
            var scalarWidth = columnWidth(rune: scalar)
            if scalarWidth < 0 {
                continue
            }
            let narrowRegionalIndicator = regionalIndicatorWidth == .narrow && isRegionalIndicator(scalar)
            if narrowRegionalIndicator && scalarWidth == 2 {
                scalarWidth = 1
            }
            if width == 0 {
                width = scalarWidth
            } else if scalar.value == 0xFE0F || scalar.value == 0xFE0E {
                // The terminal drops a variation selector after a scalar that is not an emoji VS16 base.
                guard let base = Unicode.Scalar(previous), isEmojiVs16Base(rune: base) else {
                    continue
                }
                width = scalar.value == 0xFE0F ? 2 : 1
            } else if width == 1 && (narrowRegionalIndicator || widensJoinedCell(previous: previous, incoming: scalar)) {
                width = 2
            }
            if width > 0 {
                previous = scalar.value
            }
        }
        return width
    }

    /**
     * True for a lone symbol whose Unicode default presentation is text (Emoji=Yes,
     * Emoji_Presentation=No) and that carries no explicit variation selector.
     *
     * Renderers append U+FE0E (text variation selector) to such characters before shaping:
     * when the base font lacks a glyph, Core Text's font fallback on iOS resolves them to
     * Apple Color Emoji (e.g. U+2733 under SF Mono), rendering a full-color emoji where the
     * terminal should show a monochrome, foreground-tinted glyph. An explicit VS15 steers
     * the cascade to a text-presentation font instead, matching the Unicode default.
     *
     * Clusters that already carry a variation selector (VS15 or VS16) or any combining
     * scalar are left untouched — the stream made an explicit choice.
     */
    static func prefersTextPresentation (_ ch: Character) -> Bool
    {
        let scalars = ch.unicodeScalars
        guard scalars.count == 1, let scalar = scalars.first else {
            return false
        }
        // ASCII-range emoji bases (#, *, 0-9) always have text glyphs in the base font.
        guard scalar.value > 0xFF else {
            return false
        }
        let properties = scalar.properties
        return properties.isEmoji && !properties.isEmojiPresentation
    }

    /// The character as a shaping-ready string, with U+FE0E appended when
    /// `prefersTextPresentation` applies.
    static func textPresentationAdjusted (_ ch: Character) -> String
    {
        return prefersTextPresentation(ch) ? String(ch) + "\u{FE0E}" : String(ch)
    }

    /**
     * Number of column positions of a wide-character code.   This is used to measure runes as displayed by text-based terminals.
     * - Returns: The width in columns, 0 if the argument is the null character,
     *   -1 if the value is not printable, otherwise the number of columsn that the rune occupies.
     * - Parameter rune: a UnicodeScalar
     */
    @inline(__always)
    static func columnWidth (rune: UnicodeScalar) -> Int
    {
        if rune.value >= 0x20 && rune.value < 0x7F {
            return 1
        }
        return UnicodeWidthData.columnWidth (rune.value)
    }
}

#if !SWIFTTERM_EMBEDDED
extension String {
    /// Converts a UTF-16 `NSRange` (such as an `NSRegularExpression` match) to
    /// a `Unicode.Scalar`-aligned range in `self`.
    ///
    /// Unlike `Range(_:in:)`, which requires extended grapheme cluster
    /// boundaries on Linux (`swift-corelibs-foundation`) while allowing
    /// unaligned UTF-16 offsets on Darwin, this behaves identically across
    /// platforms: matches starting or ending inside a `Character` (for example
    /// after a Unicode `Prepend` scalar such as U+0600) succeed, while offsets
    /// that split a UTF-16 surrogate pair return `nil`.
    func scalarRange (for nsRange: NSRange) -> Range<String.Index>? {
        guard nsRange.location != NSNotFound,
              nsRange.location >= 0,
              nsRange.length >= 0
        else {
            return nil
        }
        let utf16 = self.utf16
        guard let startUTF16 = utf16.index(utf16.startIndex, offsetBy: nsRange.location, limitedBy: utf16.endIndex),
              let endUTF16 = utf16.index(startUTF16, offsetBy: nsRange.length, limitedBy: utf16.endIndex),
              let start = startUTF16.samePosition(in: unicodeScalars),
              let end = endUTF16.samePosition(in: unicodeScalars)
        else {
            return nil
        }
        return start..<end
    }
}
#endif
