//
//  ImageStripes.swift
//  SwiftTerm
//
//  Draws each row of an inline image or a Sixel image into its own backing-scale bitmap.
//
#if !SWIFTTERM_EMBEDDED
#if os(macOS) || os(iOS) || os(visionOS) || os(macCatalyst)
import CoreGraphics
import Foundation

/// Draws individual terminal rows of an inline or Sixel image into upright
/// backing-scale bitmaps.
enum ImageStripes {
    /// Maximum texture width or height supported by Apple GPU Metal textures.
    /// Stripes larger than this would fail texture creation and disappear, so
    /// oversized requests are rejected rather than clamped.
    static let maximumTextureDimension = 16_384

    /// Returns whether a stripe bitmap for `boxWidth` × `maxStripeHeight` at
    /// `scale` fits within ``maximumTextureDimension`` and byte-count bounds.
    static func canAllocate(boxWidth: CGFloat, maxStripeHeight: CGFloat, scale: CGFloat) -> Bool {
        backingDimensions(width: boxWidth, height: maxStripeHeight, scale: scale) != nil
    }

    /// Computes the aggregate RGBA byte size of all stripes for a display box of
    /// `boxWidth` × `boxHeight` sliced into `rows` rows of height `cellHeight` at `scale`.
    static func totalStripeBytes(
        boxWidth: CGFloat,
        boxHeight: CGFloat,
        cellHeight: CGFloat,
        rows: Int,
        scale: CGFloat
    ) -> Int? {
        guard rows > 0,
              boxWidth.isFinite, boxHeight.isFinite, cellHeight.isFinite, scale.isFinite,
              boxWidth > 0, boxHeight > 0, cellHeight > 0, scale > 0 else {
            return nil
        }
        let maxStripeHeight = min(cellHeight, boxHeight)
        guard let fullDims = backingDimensions(width: boxWidth, height: maxStripeHeight, scale: scale) else {
            return nil
        }
        var totalHeight = 0
        for row in 0..<rows {
            let rowTop = CGFloat(row) * cellHeight
            let stripeHeight = min(cellHeight, boxHeight - rowTop)
            guard stripeHeight > 0 else { continue }
            guard let dims = backingDimensions(width: boxWidth, height: stripeHeight, scale: scale) else {
                return nil
            }
            let (nextH, hOverflow) = totalHeight.addingReportingOverflow(dims.height)
            guard !hOverflow else { return nil }
            totalHeight = nextH
        }
        let (totalBytes, overflow) = fullDims.bytesPerRow.multipliedReportingOverflow(by: totalHeight)
        guard !overflow else { return nil }
        return totalBytes
    }

    /// Returns a stripe backing scale `<= requestedScale` such that every stripe
    /// fits within ``maximumTextureDimension`` (16,384 px) and aggregate stripe
    /// memory across all `rows` stays within `maximumTotalBytes`.
    static func effectiveScale(
        boxWidth: CGFloat,
        boxHeight: CGFloat,
        cellHeight: CGFloat,
        rows: Int,
        requestedScale: CGFloat,
        maximumTotalBytes: Int
    ) -> CGFloat? {
        guard rows > 0, maximumTotalBytes > 0,
              boxWidth.isFinite, boxHeight.isFinite, cellHeight.isFinite, requestedScale.isFinite,
              boxWidth > 0, boxHeight > 0, cellHeight > 0, requestedScale > 0 else {
            return nil
        }
        let maxStripeHeight = min(cellHeight, boxHeight)
        let maxDim = CGFloat(maximumTextureDimension)
        var scale = min(requestedScale, maxDim / boxWidth, maxDim / maxStripeHeight)
        let estimatedTotalArea = Double(boxWidth) * Double(boxHeight) * 4.0
        if estimatedTotalArea > 0 {
            let budgetScale = CGFloat(sqrt(Double(maximumTotalBytes) / estimatedTotalArea))
            if budgetScale.isFinite && budgetScale > 0 {
                scale = min(scale, budgetScale)
            }
        }
        guard scale.isFinite, scale > 0 else { return nil }
        for _ in 0..<8 {
            if let totalBytes = totalStripeBytes(
                boxWidth: boxWidth,
                boxHeight: boxHeight,
                cellHeight: cellHeight,
                rows: rows,
                scale: scale),
               totalBytes <= maximumTotalBytes {
                return scale
            }
            scale *= 0.95
            guard scale > 0 else { return nil }
        }
        return nil
    }

    /// Computes backing pixel dimensions for a point-sized stripe at `scale`,
    /// rejecting non-finite, non-positive, oversized, or overflowing sizes.
    static func backingDimensions(width: CGFloat, height: CGFloat, scale: CGFloat) -> (width: Int, height: Int, bytesPerRow: Int)? {
        guard width.isFinite, height.isFinite, scale.isFinite,
              width > 0, height > 0, scale > 0 else {
            return nil
        }
        let rawWidth = width * scale
        let rawHeight = height * scale
        guard rawWidth.isFinite, rawHeight.isFinite, rawWidth > 0, rawHeight > 0 else {
            return nil
        }
        let pixelWidth = Int(ceil(rawWidth))
        let pixelHeight = Int(ceil(rawHeight))
        guard pixelWidth > 0, pixelHeight > 0,
              pixelWidth <= maximumTextureDimension,
              pixelHeight <= maximumTextureDimension else {
            return nil
        }
        let (bytesPerRow, rowOverflow) = pixelWidth.multipliedReportingOverflow(by: 4)
        let (_, totalOverflow) = bytesPerRow.multipliedReportingOverflow(by: pixelHeight)
        guard !rowOverflow, !totalOverflow else {
            return nil
        }
        return (pixelWidth, pixelHeight, bytesPerRow)
    }

    /// Draws one row of an inline image box into an upright `CGImage` at `scale`.
    ///
    /// - Parameters:
    ///   - image: Upright source `CGImage`.
    ///   - boxWidth: Total display box width in points.
    ///   - imageRect: Top-down destination rect of `image` inside the full display box, in points.
    ///   - rowTop: Top-down vertical offset of this row within the full display box, in points.
    ///   - stripeHeight: Display height of this row in points (`min(cellHeight, boxHeight - rowTop)`).
    ///   - scale: Backing pixel scale factor (pixels per point).
    /// - Returns: An upright `CGImage` for this row, or `nil` if `imageRect` does not
    ///   intersect this row (empty letterbox row) or if the bitmap exceeds limits.
    static func draw(
        _ image: CGImage,
        boxWidth: CGFloat,
        imageRect: CGRect,
        rowTop: CGFloat,
        stripeHeight: CGFloat,
        scale: CGFloat
    ) -> CGImage? {
        guard rowTop.isFinite,
              imageRect.minX.isFinite, imageRect.minY.isFinite,
              imageRect.width.isFinite, imageRect.height.isFinite,
              imageRect.width > 0, imageRect.height > 0 else {
            return nil
        }
        // Skip empty rows in a letterboxed box while letting callers still advance the cursor.
        guard imageRect.minY < rowTop + stripeHeight, imageRect.maxY > rowTop else {
            return nil
        }
        guard let dims = backingDimensions(width: boxWidth, height: stripeHeight, scale: scale) else {
            return nil
        }
        guard let context = CGContext(
            data: nil,
            width: dims.width,
            height: dims.height,
            bitsPerComponent: 8,
            bytesPerRow: dims.bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        context.interpolationQuality = .high
        // Draw the full upright image into the Y-up stripe context rather than
        // pre-cropping per row, so downscaling filter kernels stay consistent
        // across stripe boundaries.
        let bitmapHeightPt = CGFloat(dims.height) / scale
        context.scaleBy(x: scale, y: scale)
        let drawRect = CGRect(
            x: imageRect.minX,
            y: bitmapHeightPt - (imageRect.maxY - rowTop),
            width: imageRect.width,
            height: imageRect.height)
        context.draw(image, in: drawRect)
        return context.makeImage()
    }
}
#endif
#endif
