#if !SWIFTTERM_EMBEDDED && (os(macOS) || os(iOS) || os(visionOS))
import Foundation

/// Copied display text and output count for a retained primary OSC 133 prompt.
/// Prompt and input text require a retained link to the opening mark.
public struct SemanticPromptSnapshot: Sendable {
    /// An opaque reference to one prompt occurrence in one buffer lifetime.
    public struct Anchor: Hashable, Sendable {
        fileprivate let lifetime: UUID
        fileprivate let group: UInt64
    }

    public let anchor: Anchor
    /// Text marked as the primary prompt, which may be empty.
    public fileprivate(set) var promptText = ""
    /// Text currently marked as shell input, which may still be editable.
    /// Rows without marked input are omitted. Soft wraps are joined, and a
    /// hard break between rows that contribute input adds one newline.
    public fileprivate(set) var inputText = ""
    /// Number of physical rows with at least one cell marked as output.
    /// Unwritten rows between output lines do not contribute to this count.
    public fileprivate(set) var outputRowCount = 0
}

extension TerminalView {
    /// Copies primary OSC 133 prompt entries in oldest-first order from the
    /// last `maximumRows` physical rows of the active primary buffer.
    ///
    /// The limit includes the live screen. Zero or less returns an empty list.
    /// A prompt whose opening mark is outside the scanned rows is omitted.
    /// Opening marks duplicated within the scanned rows are skipped. A
    /// duplicate elsewhere in the buffer can still prevent reveal. The
    /// alternate screen returns an empty list.
    public func recentSemanticPrompts(maximumRows: Int) -> [SemanticPromptSnapshot] {
        guard terminal != nil else { return [] }
        return withTerminal { terminal in
            guard !terminal.isCurrentBufferAlternate else { return [] }
            return terminal.buffer.recentSemanticPrompts(maximumRows: maximumRows)
        }
    }

    /// Scrolls to a retained prompt, clamping to the last viewport as needed.
    /// Returns false and leaves the viewport unchanged when the reference
    /// does not resolve to exactly one opening mark in the active buffer.
    @discardableResult
    public func revealSemanticPrompt(_ anchor: SemanticPromptSnapshot.Anchor) -> Bool {
        guard terminal != nil else { return false }
        return scrollToResolvedRow { terminal in
            guard !terminal.isCurrentBufferAlternate else { return nil }
            return terminal.buffer.semanticPromptRow(for: anchor)
        }
    }
}

private extension Buffer {
    func recentSemanticPrompts(maximumRows: Int) -> [SemanticPromptSnapshot] {
        let lower = lines.count - min(lines.count, max(0, maximumRows))
        var entries: [SemanticPromptSnapshot] = []
        var entry: SemanticPromptSnapshot?
        var previousOwnsInput = false
        for row in lower..<lines.count {
            let line = lines[row]
            let group = entry?.anchor.group
            let belongsToEntry = line.semanticHardContinuationGroup.map { $0 == group } ?? true
            let boundary = line.semanticHistoryBoundary(after: group)
            let column = min(line.count, boundary?.column ?? line.count)
            let ownsInput = line.semanticHistoryOwnsInput(
                group: group, joiningGroup: joiningMarkGroup(at: row), previousOwnsInput: previousOwnsInput)
            if belongsToEntry {
                entry?.include(line, columns: 0..<column, ownsInput: ownsInput)
            }
            previousOwnsInput = ownsInput
            guard !belongsToEntry || boundary != nil else { continue }
            if let entry { entries.append(entry) }
            entry = boundary.flatMap { semanticPrompt(openedBy: $0) }
            entry?.include(line, columns: column..<line.count, ownsInput: true)
            previousOwnsInput = entry != nil
        }
        if let entry { entries.append(entry) }
        return unambiguousSemanticPrompts(entries)
    }

    func unambiguousSemanticPrompts(_ entries: [SemanticPromptSnapshot]) -> [SemanticPromptSnapshot] {
        var seen: Set<SemanticPromptSnapshot.Anchor> = []
        let duplicates = Set(entries.compactMap { seen.insert($0.anchor).inserted ? nil : $0.anchor })
        return entries.filter { !duplicates.contains($0.anchor) }
    }

    func semanticPrompt(openedBy mark: SemanticMark) -> SemanticPromptSnapshot? {
        guard mark.kind == .initial else { return nil }
        let anchor = SemanticPromptSnapshot.Anchor(lifetime: semanticGroupSequence.lifetime, group: mark.group)
        return SemanticPromptSnapshot(anchor: anchor)
    }

    func semanticPromptRow(for anchor: SemanticPromptSnapshot.Anchor) -> Int? {
        guard anchor.lifetime == semanticGroupSequence.lifetime else { return nil }
        var match: Int?
        for row in 0..<lines.count where lines[row].semanticHistoryOpeningMark?.group == anchor.group {
            guard match == nil else { return nil }
            match = row
        }
        return match
    }
}

private extension SemanticPromptSnapshot {
    mutating func include(_ line: BufferLine, columns: Range<Int>, ownsInput: Bool) {
        let row = SemanticPromptRow(line, columns: columns, ownsInput: ownsInput)
        Self.append(row.promptText, to: &promptText, softWrapped: line.isWrapped)
        Self.append(row.inputText, to: &inputText, softWrapped: line.isWrapped)
        if row.hasOutput { outputRowCount += 1 }
    }

    static func append(_ part: String, to text: inout String, softWrapped: Bool) {
        guard !part.isEmpty else { return }
        if !text.isEmpty && !softWrapped { text.append("\n") }
        text.append(part)
    }
}

private struct SemanticPromptRow {
    var promptText = ""
    var inputText = ""
    var hasOutput = false

    init(_ line: BufferLine, columns: Range<Int>, ownsInput: Bool) {
        var promptColumns: ClosedRange<Int>?
        var inputColumns: ClosedRange<Int>?
        for column in columns {
            switch line.packedView(at: column).semanticContent {
            case .prompt(.initial) where ownsInput:
                promptColumns = (promptColumns?.lowerBound ?? column)...column
            case .input where ownsInput:
                inputColumns = (inputColumns?.lowerBound ?? column)...column
            case .output:
                hasOutput = true
            default:
                break
            }
        }
        promptText = line.semanticHistoryText(in: promptColumns, role: .prompt(.initial))
        inputText = line.semanticHistoryText(in: inputColumns, role: .input)
    }
}

private extension BufferLine {
    var semanticHistoryOpeningMark: SemanticMark? {
        semanticMarks.first { $0.kind == .initial && $0.group != 0 }
    }

    func semanticHistoryBoundary(after group: UInt64?) -> SemanticMark? {
        semanticHistoryOpeningMark ?? semanticMarks.first {
            $0.kind == .secondary && $0.group != 0 && $0.group != group
        }
    }

    func semanticHistoryOwnsInput(group: UInt64?, joiningGroup: UInt64?, previousOwnsInput: Bool) -> Bool {
        guard let group else { return false }
        if let epoch = semanticHardContinuationGroup { return epoch == group }
        if let joiningGroup { return joiningGroup == group }
        // A wrap only proves ownership when the preceding row was also owned.
        return isWrapped && previousOwnsInput
    }

    func semanticHistoryText(in columns: ClosedRange<Int>?, role: SemanticContent) -> String {
        guard let columns else { return "" }
        return terminalReplacingNulls(terminalRowText(
            cellCount: count, trimRight: false, startCol: columns.lowerBound, endCol: columns.upperBound + 1,
            logicalCode: { packedView(at: $0).code },
            width: { Int(packedView(at: $0).width) },
            text: {
                let cell = packedView(at: $0)
                return cell.semanticContent == role ? cell.getText() : " "
            }))
    }
}
#endif
