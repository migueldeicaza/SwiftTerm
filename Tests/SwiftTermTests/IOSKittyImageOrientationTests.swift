#if os(iOS)
import Testing
import UIKit

@testable import SwiftTerm

/// Kitty images under the Core Graphics renderer.
@Suite(.serialized)
@MainActor
struct IOSKittyImageOrientationTests {
    private static let size = CGSize(width: 320, height: 160)

    /// Transmits a 4x4 image, red above blue, shown in 8 columns and 4 rows.
    private func image(_ keys: String) -> String {
        let red: [UInt8] = [255, 0, 0, 255], blue: [UInt8] = [0, 0, 255, 255]
        let rgba = (0..<16).flatMap { $0 < 8 ? red : blue }
        return "\u{1b}_G\(keys),f=32,s=4,v=4,i=7,c=8,r=4,q=2;\(Data(rgba).base64EncodedString())\u{1b}\\"
    }

    /// Average rows of the red and the blue pixels, counted from the top.
    private func meanRows(_ text: String) throws -> (red: Double, blue: Double) {
        let view = TerminalView(frame: CGRect(origin: .zero, size: Self.size))
        view.feed(text: text)
        let viewState = try #require(view.captureFrameViewState())
        _ = try #require(view.prepareFrame(viewState: viewState))

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let drawn = UIGraphicsImageRenderer(size: Self.size, format: format).image { _ in view.draw(view.bounds) }
        let cgImage = try #require(drawn.cgImage)
        let width = cgImage.width, height = cgImage.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        try bytes.withUnsafeMutableBytes { raw in
            let context = try #require(CGContext(
                data: raw.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        }

        var red: [Int] = [], blue: [Int] = []
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                if bytes[i] > 180, bytes[i + 1] < 90, bytes[i + 2] < 80 { red.append(y) }
                if bytes[i + 2] > 180, bytes[i + 1] < 90, bytes[i] < 80 { blue.append(y) }
            }
        }
        try #require(!red.isEmpty && !blue.isEmpty)
        return (Double(red.reduce(0, +)) / Double(red.count), Double(blue.reduce(0, +)) / Double(blue.count))
    }

    @Test func placedImageDrawsTopRowsAtTheTop() throws {
        let rows = try meanRows(image("a=T"))
        #expect(rows.red < rows.blue, "red drawn at row \(rows.red), blue at row \(rows.blue)")
    }

    @Test func placeholderImageDrawsTopRowsAtTheTop() throws {
        var text = image("a=T,U=1") + "\u{1b}[38;5;7m"
        // The row's diacritic is enough: the columns count up from the first cell.
        for row in ["\u{305}", "\u{30D}", "\u{30E}", "\u{310}"] {
            text += String(repeating: "\u{10EEEE}\(row)", count: 8) + "\r\n"
        }
        let rows = try meanRows(text)
        #expect(rows.red < rows.blue, "red drawn at row \(rows.red), blue at row \(rows.blue)")
    }
}
#endif
