#if !SWIFTTERM_EMBEDDED
/// A rectangle in top-row-first pixel coordinates.
public struct TerminalKittyPlaceholderRect: Sendable, Equatable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double
}

/// The visible part of a virtual image in one terminal cell.
public struct TerminalKittyPlaceholderPlacement: Sendable, Equatable {
    public let imageId: UInt32
    public let token: UInt64
    public let insertionOrder: UInt64
    public let source: TerminalKittyPlaceholderRect
    public let destination: TerminalKittyPlaceholderRect
}

private extension KittyGraphicsRenderPlacement {
    var virtualPlacementDescriptor: KittyVirtualPlacementDescriptor {
        KittyVirtualPlacementDescriptor(
            placementId: placementId,
            columns: geometry.columns,
            rows: geometry.rows,
            source: visibleSource,
            pixelOffsetX: pixelOffsetX,
            pixelOffsetY: pixelOffsetY)
    }
}

extension Terminal {
    /// Resolve visible Unicode placeholders and crop aspect-fit virtual images
    /// to their cells. Call while holding terminalLock. Use a Kitty snapshot
    /// made under that same lock so image and text state agree.
    public func visibleKittyPlaceholderPlacements(
        snapshot: KittyGraphicsRenderSnapshot, cellWidth: Int, cellHeight: Int
    ) -> [TerminalKittyPlaceholderPlacement] {
        guard cellWidth > 0, cellHeight > 0 else { return [] }
        let records = Dictionary(grouping: snapshot.placements.filter(\.isVirtual), by: \.imageId)
        guard !records.isEmpty else { return [] }
        let cellSize = (width: cellWidth, height: cellHeight)
        var result: [TerminalKittyPlaceholderPlacement] = []
        forEachVisibleKittyPlaceholder { row, placeholder in
            guard let candidates = records[placeholder.imageId],
                  let record = placeholder.firstMatchingVirtualPlacement(
                      in: candidates,
                      descriptor: \.virtualPlacementDescriptor),
                  snapshot.imagesById[record.imageId] != nil,
                  let clip = placeholder.clippedRects(
                      viewportRow: row,
                      placement: record.virtualPlacementDescriptor,
                      cellSize: cellSize) else {
                return true
            }
            result.append(TerminalKittyPlaceholderPlacement(
                imageId: record.imageId,
                token: record.token,
                insertionOrder: record.insertionOrder,
                source: clip.source,
                destination: clip.destination))
            return true
        }
        return result
    }
}
#endif
