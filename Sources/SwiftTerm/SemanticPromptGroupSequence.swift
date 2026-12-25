#if !SWIFTTERM_EMBEDDED && (os(macOS) || os(iOS) || os(visionOS))
import Foundation
#endif

/// Numbers prompt groups within a buffer lifetime. Zero denotes no group.
struct SemanticPromptGroupSequence {
#if !SWIFTTERM_EMBEDDED && (os(macOS) || os(iOS) || os(visionOS))
    let lifetime = UUID()
#endif
    private(set) var current: UInt64 = 0

    mutating func advance() -> UInt64 {
        current &+= 1
        if current == 0 { current = 1 }
        return current
    }
}
