//
//  KittyGraphicsSnapshot.swift
//  SwiftTerm
//

#if !SWIFTTERM_EMBEDDED
import Foundation

/// The three Kitty graphics layers relative to cell backgrounds and text.
enum KittyGraphicsRenderLayer: Sendable, Equatable {
    /// Kitty reserves the lower half of the signed z-index range for images
    /// that must stay behind cell backgrounds.
    static let backgroundThreshold = Int32.min / 2

    case belowBackground
    case belowText
    case aboveText

    init(zIndex: Int32) {
        if zIndex < Self.backgroundThreshold {
            self = .belowBackground
        } else if zIndex < 0 {
            self = .belowText
        } else {
            self = .aboveText
        }
    }
}

/// A pixel rectangle in a Kitty graphics image.
public struct KittyGraphicsPixelRect: Sendable, Hashable {
    public let x: Int
    public let y: Int
    public let width: Int
    public let height: Int

    public init(x: Int, y: Int, width: Int, height: Int) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

/// Resolved screen-cell geometry for a Kitty graphics placement.
public struct KittyGraphicsCellGeometry: Sendable, Hashable {
    public let column: Int
    public let row: Int
    public let columns: Int
    public let rows: Int

    public init(column: Int, row: Int, columns: Int, rows: Int) {
        self.column = column
        self.row = row
        self.columns = columns
        self.rows = rows
    }
}

/// Immutable decoded image data for a renderer.
public struct KittyGraphicsRenderImage: Sendable, Hashable {
    /// The protocol image ID.
    public let imageId: UInt32
    /// The protocol image number, if the client supplied one.
    public let imageNumber: UInt32?
    /// The image width in pixels.
    public let width: Int
    /// The image height in pixels.
    public let height: Int
    /// Canonical, row-major, straight-alpha RGBA8 pixels.
    ///
    /// An array, not `Data`, so that a snapshot shares the terminal's decoded
    /// pixels by reference. A `Data(...)` conversion here would copy every
    /// pixel of every live image on every frame. The payload is immutable once
    /// decoded, and `contentGeneration` tells a consumer when it changed, so
    /// sharing is safe.
    public let rgba: [UInt8]
    /// A cache generation that changes when the displayed pixels change.
    public let contentGeneration: UInt64

    public init(
        imageId: UInt32,
        imageNumber: UInt32?,
        width: Int,
        height: Int,
        rgba: [UInt8],
        contentGeneration: UInt64
    ) {
        self.imageId = imageId
        self.imageNumber = imageNumber
        self.width = width
        self.height = height
        self.rgba = rgba
        self.contentGeneration = contentGeneration
    }
}

/// Immutable placement geometry for a renderer.
public struct KittyGraphicsRenderPlacement: Sendable, Hashable {
    /// A terminal-assigned stable token. Anonymous placements also have a token.
    public let token: UInt64
    /// The client placement ID, or zero for an anonymous placement.
    public let placementId: UInt32
    /// The image to use for this placement.
    public let imageId: UInt32
    /// The visible source crop in top-row-first image pixels.
    public let visibleSource: KittyGraphicsPixelRect
    /// Destination cells relative to the current viewport.
    public let geometry: KittyGraphicsCellGeometry
    /// The horizontal offset in protocol pixels.
    public let pixelOffsetX: Int
    /// The vertical offset in protocol pixels.
    public let pixelOffsetY: Int
    /// Exact destination width in protocol pixels when columns were omitted, or `0` to fill `geometry.columns`.
    public let pixelWidth: Int
    /// Exact destination height in protocol pixels when rows were omitted, or `0` to fill `geometry.rows`.
    public let pixelHeight: Int
    /// The protocol z-index.
    public let zIndex: Int32
    /// `true` when Unicode placeholder cells control the visible regions.
    public let isVirtual: Bool
    /// A stable order for placements that have the same z-index.
    public let insertionOrder: UInt64

    public init(
        token: UInt64,
        placementId: UInt32,
        imageId: UInt32,
        visibleSource: KittyGraphicsPixelRect,
        geometry: KittyGraphicsCellGeometry,
        pixelOffsetX: Int,
        pixelOffsetY: Int,
        pixelWidth: Int = 0,
        pixelHeight: Int = 0,
        zIndex: Int32,
        isVirtual: Bool,
        insertionOrder: UInt64
    ) {
        self.token = token
        self.placementId = placementId
        self.imageId = imageId
        self.visibleSource = visibleSource
        self.geometry = geometry
        self.pixelOffsetX = pixelOffsetX
        self.pixelOffsetY = pixelOffsetY
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.zIndex = zIndex
        self.isVirtual = isVirtual
        self.insertionOrder = insertionOrder
    }
}

/// Immutable Kitty graphics renderer input.
public struct KittyGraphicsRenderSnapshot: Sendable, Hashable {
    /// A cache generation that changes after a storage or placement mutation.
    public let storageGeneration: UInt64
    /// The stored images for the active screen, keyed by image ID.
    public let imagesById: [UInt32: KittyGraphicsRenderImage]
    /// Placements sorted by z-index and insertion order.
    public let placements: [KittyGraphicsRenderPlacement]
    /// Cell width in protocol pixels used to compute placement geometry, or `0` when unknown.
    public let cellWidth: Int
    /// Cell height in protocol pixels used to compute placement geometry, or `0` when unknown.
    public let cellHeight: Int

    public init(
        storageGeneration: UInt64,
        imagesById: [UInt32: KittyGraphicsRenderImage],
        placements: [KittyGraphicsRenderPlacement],
        cellWidth: Int = 0,
        cellHeight: Int = 0
    ) {
        self.storageGeneration = storageGeneration
        self.imagesById = imagesById
        self.placements = placements
        self.cellWidth = cellWidth
        self.cellHeight = cellHeight
    }
}

#endif // !SWIFTTERM_EMBEDDED
