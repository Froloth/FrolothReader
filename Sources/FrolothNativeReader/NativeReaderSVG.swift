import CoreGraphics
import Foundation
import FrolothMarkdownImage
import SwiftDraw

public enum NativeReaderSVG {
    private nonisolated static let maxEdge: CGFloat = 2_048

    private final class SizeBox: NSObject {
        let size: CGSize

        init(_ size: CGSize) { self.size = size }
    }

    // NSCache synchronizes access from the metadata workers. Byte keys also cover file replacements.
    private nonisolated(unsafe) static let sizes: NSCache<NSData, SizeBox> = {
        let cache = NSCache<NSData, SizeBox>()
        cache.countLimit = 128
        cache.totalCostLimit = 2 * 1_024 * 1_024
        return cache
    }()

    public nonisolated static func intrinsicSize(at file: URL) -> CGSize? {
        guard let data = MarkdownImageDecoder.svgData(at: file) else { return nil }
        let key = data as NSData
        if let cached = sizes.object(forKey: key) { return cached.size }
        guard let size = parse(data)?.size else { return nil }
        sizes.setObject(SizeBox(size), forKey: key, cost: data.count)
        return size
    }

    private nonisolated static func parse(_ data: Data) -> SVG? {
        // The data initializer has no base URL and the XML parser leaves external entity resolution off.
        guard let xml = String(data: data, encoding: .utf8), !xml.contains("\0"), !xml.contains("<!ENTITY"),
              let svg = SVG(data: data, options: .disableFilters),
              svg.size.width.isFinite, svg.size.height.isFinite,
              svg.size.width > 0, svg.size.height > 0 else { return nil }
        return svg
    }

    nonisolated static func rasterize(_ file: URL, width: Int) -> CGImage? {
        guard width > 0, let data = MarkdownImageDecoder.svgData(at: file),
              let svg = parse(data), !Task.isCancelled else { return nil }
        let size = svg.size
        let scale = min(CGFloat(width) / size.width, maxEdge / max(size.width, size.height))
        let pixelWidth = min(width, max(1, Int(ceil(size.width * scale))))
        let pixelHeight = max(1, Int(ceil(size.height * scale)))
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: pixelWidth, height: pixelHeight,
                                      bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.translateBy(x: 0, y: CGFloat(pixelHeight))
        context.scaleBy(x: scale, y: -scale)
        context.draw(svg)
        return context.makeImage()
    }
}
