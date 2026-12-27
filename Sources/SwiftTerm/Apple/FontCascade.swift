//
//  FontCascade.swift
//
// Builds CoreText cascade lists (`kCTFontCascadeListAttribute`) for ordered
// user-configured fallback fonts across all four terminal font styles.
//
#if !SWIFTTERM_EMBEDDED
#if os(macOS) || os(iOS) || os(visionOS)
import Foundation
import CoreText

#if os(macOS)
import AppKit
#else
import UIKit
#endif

enum FontCascade {
    struct ResolvedFaces {
        /// The caller-supplied base faces (unmodified, preserving any
        /// caller-supplied descriptor attributes including cascade lists).
        let baseNormal: TTFont
        let baseBold: TTFont
        let baseItalic: TTFont
        let baseBoldItalic: TTFont
        /// The active faces used for rendering (with `fallbackFonts` attached
        /// when non-empty).
        let normal: TTFont
        let bold: TTFont
        let italic: TTFont
        let boldItalic: TTFont
        /// Un-cascaded primary faces that styled cascade lists may resolve to
        /// (e.g. `primaryNormal` in `bold`'s cascade). Empty when no user
        /// cascade was attached.
        let unCascadedPrimaryFaces: [CTFont]
        let cascadeSignature: UInt64
    }

    /// Descriptor attribute dictionary that clears any existing
    /// `kCTFontCascadeListAttribute` without substituting the font face.
    private nonisolated(unsafe) static let emptyCascadeDescriptor: CTFontDescriptor =
        CTFontDescriptorCreateWithAttributes([
            kCTFontCascadeListAttribute: [] as CFArray
        ] as CFDictionary)

    /// Derives the four styled primary faces from `baseFont` and attaches the
    /// ordered `fallbackFonts` cascade list to each face when non-empty.
    static func buildFaces(from baseFont: TTFont, fallbackFonts: [TTFont]) -> ResolvedFaces {
        if fallbackFonts.isEmpty {
            let primary = deriveStyledFaces(from: baseFont)
            let signature = callerCascadeSignature(
                normal: primary.normal,
                bold: primary.bold,
                italic: primary.italic,
                boldItalic: primary.boldItalic)
            return ResolvedFaces(
                baseNormal: primary.normal,
                baseBold: primary.bold,
                baseItalic: primary.italic,
                baseBoldItalic: primary.boldItalic,
                normal: primary.normal,
                bold: primary.bold,
                italic: primary.italic,
                boldItalic: primary.boldItalic,
                unCascadedPrimaryFaces: [],
                cascadeSignature: signature)
        }

        let cleanBase = strippingCascadeList(from: baseFont)
        let working = deriveStyledFaces(from: cleanBase)
        let original = deriveStyledFaces(from: baseFont)
        return attachCascade(
            preservedBaseNormal: baseFont,
            preservedBaseBold: original.bold,
            preservedBaseItalic: original.italic,
            preservedBaseBoldItalic: original.boldItalic,
            cleanNormal: working.normal,
            cleanBold: working.bold,
            cleanItalic: working.italic,
            cleanBoldItalic: working.boldItalic,
            fallbackFonts: fallbackFonts)
    }

    /// Attaches the ordered `fallbackFonts` cascade list to four explicitly
    /// provided faces when non-empty.
    static func buildFaces(normal: TTFont,
                           bold: TTFont,
                           italic: TTFont,
                           boldItalic: TTFont,
                           fallbackFonts: [TTFont]) -> ResolvedFaces {
        if fallbackFonts.isEmpty {
            let signature = callerCascadeSignature(
                normal: normal,
                bold: bold,
                italic: italic,
                boldItalic: boldItalic)
            return ResolvedFaces(
                baseNormal: normal,
                baseBold: bold,
                baseItalic: italic,
                baseBoldItalic: boldItalic,
                normal: normal,
                bold: bold,
                italic: italic,
                boldItalic: boldItalic,
                unCascadedPrimaryFaces: [],
                cascadeSignature: signature)
        }

        return attachCascade(
            preservedBaseNormal: normal,
            preservedBaseBold: bold,
            preservedBaseItalic: italic,
            preservedBaseBoldItalic: boldItalic,
            cleanNormal: strippingCascadeList(from: normal),
            cleanBold: strippingCascadeList(from: bold),
            cleanItalic: strippingCascadeList(from: italic),
            cleanBoldItalic: strippingCascadeList(from: boldItalic),
            fallbackFonts: fallbackFonts)
    }

    /// True when `candidate` is one of the primary faces (either directly or
    /// resolved via a styled face's cascade to an un-cascaded primary face).
    static func isPrimaryFace(_ candidate: CTFont,
                              normal: CTFont,
                              bold: CTFont,
                              italic: CTFont,
                              boldItalic: CTFont,
                              unCascadedPrimaryFaces: [CTFont]) -> Bool {
        if CFEqual(candidate, normal) || CFEqual(candidate, bold)
            || CFEqual(candidate, italic) || CFEqual(candidate, boldItalic) {
            return true
        }
        guard !unCascadedPrimaryFaces.isEmpty else {
            return false
        }
        for face in unCascadedPrimaryFaces {
            if CFEqual(candidate, face) {
                return true
            }
        }
        // CoreText can materialize a cascaded primary face without the empty
        // `kCTFontCascadeListAttribute` that `strippingCascadeList` attached.
        // Only perform the normalized comparison when PostScript name and size
        // match one of our un-cascaded primary faces.
        let candidateSize = CTFontGetSize(candidate)
        let candidateName = CTFontCopyPostScriptName(candidate) as String
        for face in unCascadedPrimaryFaces {
            if CTFontGetSize(face) == candidateSize,
               (CTFontCopyPostScriptName(face) as String) == candidateName {
                let normalizedCandidate = CTFontCreateCopyWithAttributes(
                    candidate, 0, nil, emptyCascadeDescriptor)
                let normalizedPrimary = CTFontCreateCopyWithAttributes(
                    face, 0, nil, emptyCascadeDescriptor)
                if CFEqual(normalizedCandidate, normalizedPrimary) {
                    return true
                }
            }
        }
        return false
    }

    private struct StyledFaces {
        let normal: TTFont
        let bold: TTFont
        let italic: TTFont
        let boldItalic: TTFont
    }

    private struct DescriptorIdentity: Hashable {
        let descriptor: CTFontDescriptor
        private let cfHash: CFHashCode

        init(_ descriptor: CTFontDescriptor) {
            self.descriptor = descriptor
            self.cfHash = CFHash(descriptor)
        }

        static func == (lhs: DescriptorIdentity, rhs: DescriptorIdentity) -> Bool {
            CFEqual(lhs.descriptor, rhs.descriptor)
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(cfHash)
        }
    }

    private static func deriveStyledFaces(from baseFont: TTFont) -> StyledFaces {
#if os(macOS)
        let bold = NSFontManager.shared.convert(baseFont, toHaveTrait: [.boldFontMask])
        let italic = NSFontManager.shared.convert(baseFont, toHaveTrait: [.italicFontMask])
        let boldItalic = NSFontManager.shared.convert(baseFont, toHaveTrait: [.italicFontMask, .boldFontMask])
        return StyledFaces(normal: baseFont, bold: bold, italic: italic, boldItalic: boldItalic)
#else
        let bold: UIFont
        if let boldDescriptor = baseFont.fontDescriptor.withSymbolicTraits([.traitBold]) {
            bold = UIFont(descriptor: boldDescriptor, size: 0)
        } else {
            bold = baseFont
        }

        let italic: UIFont
        if let italicDescriptor = baseFont.fontDescriptor.withSymbolicTraits([.traitItalic]) {
            italic = UIFont(descriptor: italicDescriptor, size: 0)
        } else {
            italic = baseFont
        }

        let boldItalic: UIFont
        if let boldItalicDescriptor = baseFont.fontDescriptor.withSymbolicTraits([.traitItalic, .traitBold]) {
            boldItalic = UIFont(descriptor: boldItalicDescriptor, size: 0)
        } else if italic != baseFont {
            boldItalic = italic
        } else if bold != baseFont {
            boldItalic = bold
        } else {
            boldItalic = baseFont
        }
        return StyledFaces(normal: baseFont, bold: bold, italic: italic, boldItalic: boldItalic)
#endif
    }

    /// Removes any existing `kCTFontCascadeListAttribute` using
    /// `CTFontCreateCopyWithAttributes` so unregistered/in-memory fonts keep
    /// their underlying `CGFont` and are never substituted for a default font.
    private static func strippingCascadeList(from font: TTFont) -> TTFont {
        let ctFont = font as CTFont
        let descriptor = CTFontCopyFontDescriptor(ctFont)
        guard CTFontDescriptorCopyAttribute(descriptor, kCTFontCascadeListAttribute) != nil else {
            return font
        }
        let originalName = CTFontCopyPostScriptName(ctFont) as String
        let stripped = CTFontCreateCopyWithAttributes(ctFont, 0, nil, emptyCascadeDescriptor)
        let strippedName = CTFontCopyPostScriptName(stripped) as String
        guard strippedName == originalName else {
            return font
        }
        return stripped as TTFont
    }

    private static func resized(_ font: TTFont, to pointSize: CGFloat) -> TTFont {
        let ctFont = font as CTFont
        if CTFontGetSize(ctFont) == pointSize {
            return font
        }
        return CTFontCreateCopyWithAttributes(ctFont, pointSize, nil, nil) as TTFont
    }

    /// Returns a `CTFontDescriptor` identifying `font` (including variations,
    /// feature settings, URL, size, etc.), with any `kCTFontCascadeListAttribute`
    /// omitted so cascade entries compare and hash on the concrete face itself.
    private static func cascadeDescriptor(for font: TTFont) -> CTFontDescriptor {
        let ctFont = font as CTFont
        let descriptor = CTFontCopyFontDescriptor(ctFont)
        guard CTFontDescriptorCopyAttribute(descriptor, kCTFontCascadeListAttribute) != nil else {
            return descriptor
        }
        let attributes = CTFontDescriptorCopyAttributes(descriptor) as NSDictionary
        let mutable = NSMutableDictionary(dictionary: attributes)
        mutable.removeObject(forKey: kCTFontCascadeListAttribute as String)
        return CTFontDescriptorCreateWithAttributes(mutable as CFDictionary)
    }

    private static func callerCascadeDescriptors(of font: TTFont) -> [CTFontDescriptor] {
        let descriptor = CTFontCopyFontDescriptor(font as CTFont)
        return (CTFontDescriptorCopyAttribute(descriptor, kCTFontCascadeListAttribute) as? [CTFontDescriptor]) ?? []
    }

    private static func deduplicatedCascade(for primaryFace: TTFont,
                                            candidates: [TTFont],
                                            trailingDescriptors: [CTFontDescriptor] = []) -> [CTFontDescriptor] {
        var seen: Set<DescriptorIdentity> = [DescriptorIdentity(cascadeDescriptor(for: primaryFace))]
        var descriptors: [CTFontDescriptor] = []
        descriptors.reserveCapacity(candidates.count + trailingDescriptors.count)
        for candidate in candidates {
            let descriptor = cascadeDescriptor(for: candidate)
            if seen.insert(DescriptorIdentity(descriptor)).inserted {
                descriptors.append(descriptor)
            }
        }
        for descriptor in trailingDescriptors {
            if seen.insert(DescriptorIdentity(descriptor)).inserted {
                descriptors.append(descriptor)
            }
        }
        return descriptors
    }

    private static func applyingCascade(_ descriptors: [CTFontDescriptor], to face: TTFont) -> TTFont {
        guard !descriptors.isEmpty else {
            return face
        }
        let cascadeAttr = CTFontDescriptorCreateWithAttributes([
            kCTFontCascadeListAttribute: descriptors as CFArray
        ] as CFDictionary)
        return CTFontCreateCopyWithAttributes(face as CTFont, 0, nil, cascadeAttr) as TTFont
    }

    private static func deduplicatedFaces(_ faces: [TTFont]) -> [CTFont] {
        var seen: Set<DescriptorIdentity> = []
        var result: [CTFont] = []
        result.reserveCapacity(faces.count)
        for face in faces {
            if seen.insert(DescriptorIdentity(cascadeDescriptor(for: face))).inserted {
                result.append(face as CTFont)
            }
        }
        return result
    }

    private static func attachCascade(preservedBaseNormal: TTFont,
                                      preservedBaseBold: TTFont,
                                      preservedBaseItalic: TTFont,
                                      preservedBaseBoldItalic: TTFont,
                                      cleanNormal: TTFont,
                                      cleanBold: TTFont,
                                      cleanItalic: TTFont,
                                      cleanBoldItalic: TTFont,
                                      fallbackFonts: [TTFont]) -> ResolvedFaces {
        let targetSize = cleanNormal.pointSize
        let fallbackVariants: [StyledFaces] = fallbackFonts.map { fallback in
            let resizedFallback = resized(strippingCascadeList(from: fallback), to: targetSize)
            return deriveStyledFaces(from: resizedFallback)
        }

        // Preserve any caller-supplied cascade list on the base font(s) by
        // appending it after the configured `fallbackFonts`. If trait
        // conversion dropped `preservedBaseNormal`'s caller cascade on styled
        // faces, inherit `normalCallerCascade` so all four styles stay aligned.
        let normalCallerCascade = callerCascadeDescriptors(of: preservedBaseNormal)
        let boldCallerCascade = callerCascadeDescriptors(of: preservedBaseBold)
        let italicCallerCascade = callerCascadeDescriptors(of: preservedBaseItalic)
        let boldItalicCallerCascade = callerCascadeDescriptors(of: preservedBaseBoldItalic)

        // Normal: [F1_normal, F2_normal, ..., callerCascade...]
        let normalDescriptors = deduplicatedCascade(
            for: cleanNormal,
            candidates: fallbackVariants.map(\.normal),
            trailingDescriptors: normalCallerCascade)

        // Bold: [primaryNormal (if != primaryBold), F1_bold, F1_normal, ..., callerCascade...]
        var boldCandidates: [TTFont] = [cleanNormal]
        boldCandidates.reserveCapacity(1 + fallbackVariants.count * 2)
        for variant in fallbackVariants {
            boldCandidates.append(variant.bold)
            boldCandidates.append(variant.normal)
        }
        let boldDescriptors = deduplicatedCascade(
            for: cleanBold,
            candidates: boldCandidates,
            trailingDescriptors: boldCallerCascade.isEmpty ? normalCallerCascade : boldCallerCascade)

        // Italic: [primaryNormal (if != primaryItalic), F1_italic, F1_normal, ..., callerCascade...]
        var italicCandidates: [TTFont] = [cleanNormal]
        italicCandidates.reserveCapacity(1 + fallbackVariants.count * 2)
        for variant in fallbackVariants {
            italicCandidates.append(variant.italic)
            italicCandidates.append(variant.normal)
        }
        let italicDescriptors = deduplicatedCascade(
            for: cleanItalic,
            candidates: italicCandidates,
            trailingDescriptors: italicCallerCascade.isEmpty ? normalCallerCascade : italicCallerCascade)

        // BoldItalic: [primaryBold, primaryItalic, primaryNormal (distinct), F1_boldItalic, ..., callerCascade...]
        var boldItalicCandidates: [TTFont] = [cleanBold, cleanItalic, cleanNormal]
        boldItalicCandidates.reserveCapacity(3 + fallbackVariants.count * 4)
        for variant in fallbackVariants {
            boldItalicCandidates.append(variant.boldItalic)
            boldItalicCandidates.append(variant.bold)
            boldItalicCandidates.append(variant.italic)
            boldItalicCandidates.append(variant.normal)
        }
        let boldItalicDescriptors = deduplicatedCascade(
            for: cleanBoldItalic,
            candidates: boldItalicCandidates,
            trailingDescriptors: boldItalicCallerCascade.isEmpty ? normalCallerCascade : boldItalicCallerCascade)

        let normal = applyingCascade(normalDescriptors, to: cleanNormal)
        let bold = applyingCascade(boldDescriptors, to: cleanBold)
        let italic = applyingCascade(italicDescriptors, to: cleanItalic)
        let boldItalic = applyingCascade(boldItalicDescriptors, to: cleanBoldItalic)

        let fallbackInputDescriptors = fallbackVariants.map { cascadeDescriptor(for: $0.normal) }
        let signature = computeCascadeSignature(
            tag: 1,
            targetSize: targetSize,
            inputDescriptors: fallbackInputDescriptors,
            styleDescriptorLists: [normalDescriptors, boldDescriptors, italicDescriptors, boldItalicDescriptors])

        let primaryFaces = deduplicatedFaces([cleanNormal, cleanBold, cleanItalic, cleanBoldItalic])

        return ResolvedFaces(
            baseNormal: preservedBaseNormal,
            baseBold: preservedBaseBold,
            baseItalic: preservedBaseItalic,
            baseBoldItalic: preservedBaseBoldItalic,
            normal: normal,
            bold: bold,
            italic: italic,
            boldItalic: boldItalic,
            unCascadedPrimaryFaces: primaryFaces,
            cascadeSignature: signature)
    }

    /// Computes a non-zero signature when `fallbackFonts` is empty but any of
    /// the caller-supplied faces carries a custom `kCTFontCascadeListAttribute`.
    /// Returns `0` when no caller-supplied cascade list is present.
    private static func callerCascadeSignature(normal: TTFont,
                                               bold: TTFont,
                                               italic: TTFont,
                                               boldItalic: TTFont) -> UInt64 {
        let faces = [normal, bold, italic, boldItalic]
        var lists: [[CTFontDescriptor]] = []
        var hasAnyCascade = false
        for face in faces {
            let desc = CTFontCopyFontDescriptor(face as CTFont)
            if let raw = CTFontDescriptorCopyAttribute(desc, kCTFontCascadeListAttribute) as? [CTFontDescriptor],
               !raw.isEmpty {
                lists.append(raw)
                hasAnyCascade = true
            } else {
                lists.append([])
            }
        }
        guard hasAnyCascade else {
            return 0
        }
        return computeCascadeSignature(
            tag: 2,
            targetSize: normal.pointSize,
            inputDescriptors: [],
            styleDescriptorLists: lists)
    }

    private struct FNVHasher {
        var state: UInt64 = 0xcbf29ce484222325
        private let prime: UInt64 = 0x100000001b3

        @inline(__always)
        mutating func mixByte(_ byte: UInt8) {
            state ^= UInt64(byte)
            state &*= prime
        }

        @inline(__always)
        mutating func mixUInt64(_ value: UInt64) {
            var v = value
            for _ in 0..<8 {
                mixByte(UInt8(truncatingIfNeeded: v))
                v >>= 8
            }
        }

        @inline(__always)
        mutating func mixString(_ string: String) {
            mixUInt64(UInt64(string.utf8.count))
            for byte in string.utf8 {
                mixByte(byte)
            }
            mixByte(0xff)
        }

        mutating func mixDescriptor(_ descriptor: CTFontDescriptor) {
            mixByte(0x01)
            let attributes = CTFontDescriptorCopyAttributes(descriptor) as NSDictionary
            mixObject(attributes)
            // `CTFontDescriptorCopyAttributes` can omit attributes such as
            // variation coordinates or feature settings on some fonts even
            // when `CTFontDescriptorCopyAttribute` / `CFEqual` see them.
            let extraKeys: [CFString] = [
                kCTFontNameAttribute,
                kCTFontVariationAttribute,
                kCTFontFeatureSettingsAttribute,
                kCTFontURLAttribute,
                kCTFontMatrixAttribute,
            ]
            for key in extraKeys {
                if let value = CTFontDescriptorCopyAttribute(descriptor, key) {
                    mixString(key as String)
                    mixObject(value)
                } else {
                    mixByte(0x00)
                }
            }
            mixUInt64(UInt64(CFHash(descriptor)))
            mixByte(0xfd)
        }

        mutating func mixObject(_ value: Any) {
            let cfObj = value as AnyObject
            let typeID = CFGetTypeID(cfObj)
            if typeID == CTFontDescriptorGetTypeID() {
                mixDescriptor(cfObj as! CTFontDescriptor)
            } else if let str = value as? String {
                mixByte(0x02)
                mixString(str)
            } else if let num = value as? NSNumber {
                mixByte(0x03)
                if CFNumberIsFloatType(num as CFNumber) {
                    mixByte(0x01)
                    mixUInt64(num.doubleValue.bitPattern)
                } else {
                    mixByte(0x02)
                    mixUInt64(UInt64(bitPattern: num.int64Value))
                }
            } else if let url = value as? URL {
                mixByte(0x04)
                mixString(url.absoluteString)
            } else if let data = value as? Data {
                mixByte(0x05)
                mixUInt64(UInt64(data.count))
                for byte in data {
                    mixByte(byte)
                }
            } else if let dict = value as? NSDictionary {
                mixByte(0x06)
                let entries: [(String, Any, Any)] = dict.allKeys.compactMap { key in
                    guard let val = dict.object(forKey: key) else { return nil }
                    return (String(describing: key), key, val)
                }.sorted { $0.0 < $1.0 }
                mixUInt64(UInt64(entries.count))
                for (keyDesc, keyObj, val) in entries {
                    mixString(keyDesc)
                    if let keyNum = keyObj as? NSNumber {
                        mixObject(keyNum)
                    }
                    mixObject(val)
                }
            } else if let array = value as? NSArray {
                mixByte(0x07)
                mixUInt64(UInt64(array.count))
                for element in array {
                    mixObject(element)
                }
            } else {
                mixByte(0x08)
                mixUInt64(UInt64(CFHash(cfObj)))
                mixString(String(describing: value))
            }
        }
    }

    private static func computeCascadeSignature(tag: UInt8,
                                                targetSize: CGFloat,
                                                inputDescriptors: [CTFontDescriptor],
                                                styleDescriptorLists: [[CTFontDescriptor]]) -> UInt64 {
        var hasher = FNVHasher()
        hasher.mixByte(tag)
        hasher.mixUInt64(Double(targetSize).bitPattern)
        hasher.mixUInt64(UInt64(inputDescriptors.count))
        for desc in inputDescriptors {
            hasher.mixDescriptor(desc)
        }
        for list in styleDescriptorLists {
            hasher.mixUInt64(UInt64(list.count))
            for desc in list {
                hasher.mixDescriptor(desc)
            }
            hasher.mixByte(0xfe)
        }
        return hasher.state == 0 ? 1 : hasher.state
    }
}

#endif
#endif // !SWIFTTERM_EMBEDDED
