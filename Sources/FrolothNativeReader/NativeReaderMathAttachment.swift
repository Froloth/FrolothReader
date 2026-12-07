import CoreText
import FrolothLaTeX
import SwiftUI

#if os(macOS)
import AppKit
#else
import UIKit
#endif

extension NativeReaderMathBox {
    func attachment(
        width available: CGFloat, displayScale: CGFloat, color: NativeReaderColor, scheme: ColorScheme, source: String
    ) -> (NSTextAttachment, Int)? {
        let pad: CGFloat = 1
        let fit = min(1, available / (width + 2 * pad))
        let size = CGSize(width: (width + 2 * pad) * fit, height: (ascent + descent + 2 * pad) * fit)
        // Keep unusually tall or wide formulae within the same bitmap allocation limit.
        let scale = min(displayScale, 4096 / max(size.width, size.height))
        guard let context = CGContext(
            data: nil, width: Int(ceil(size.width * scale)), height: Int(ceil(size.height * scale)),
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        context.scaleBy(x: scale * fit, y: scale * fit)
        context.setFillColor(Self.resolve(color, scheme))
        context.textMatrix = .identity
        draw(context, CGPoint(x: pad, y: descent + pad))
        guard let bitmap = context.makeImage() else { return nil }

        let attachment = NSTextAttachment(data: nil, ofType: nil)
        attachment.allowsTextAttachmentView = false
        #if os(macOS)
        let image = NSImage(cgImage: bitmap, size: size)
        image.accessibilityDescription = source
        attachment.image = image
        #else
        attachment.image = UIImage(cgImage: bitmap, scale: scale, orientation: .up)
        #endif
        attachment.bounds = CGRect(x: 0, y: -(descent + pad) * fit, width: size.width, height: size.height)
        return (attachment, bitmap.bytesPerRow * bitmap.height)
    }

    private static func resolve(_ color: NativeReaderColor, _ scheme: ColorScheme) -> CGColor {
        #if os(macOS)
        let appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        var resolved: CGColor?
        appearance?.performAsCurrentDrawingAppearance { resolved = color.cgColor }
        return resolved ?? color.cgColor
        #else
        let traits = UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light)
        return color.resolvedColor(with: traits).cgColor
        #endif
    }
}

extension NativeReaderRenderer {
    func math(
        _ tex: String, source: Range<Int>, style: InlineStyle, display: Bool, width: CGFloat
    ) -> NSAttributedString {
        let formula = resources.text("Formula", locale: locale)
        var values = attributes(style, source: source)
        values[.readerFormula] = formula
        let size = baseSize * typography.textSizeScale * style.scale
        if case let .parsed(node) = MathParser.parse(tex), let typesetter = NativeReaderMath(size: size),
           let color = values[.foregroundColor] as? NativeReaderColor,
           let (attachment, bytes) = typesetter.layout(node, display: display).attachment(
               width: display ? .infinity : width, displayScale: displayScale,
               color: color, scheme: colorScheme, source: formula
           ) {
            mathBitmapBytes += bytes
            // The display formula scrolls horizontally when it is wider than
            // its slot. Without a measured width (table cell measurement), it stays an inline attachment.
            if display, width < .greatestFiniteMagnitude, let image = attachment.image {
                let size = CGSize(width: max(width, attachment.bounds.width), height: attachment.bounds.height)
                let overlay = NativeReaderOverlay(content: .math(image), size: size, background: nil)
                let slot = NativeReaderOverlaySlot(overlay: overlay, width: width, sourceRange: source,
                                                   resources: resources)
                return NSAttributedString(attachment: slot, attributes: values)
            }
            return NSAttributedString(attachment: attachment, attributes: values)
        }
        var fallback = style
        fallback.monospaced = true
        fallback.code = !display
        var fallbackAttributes = attributes(fallback, source: source)
        fallbackAttributes[.readerFormula] = formula
        let literal = NSAttributedString(string: tex, attributes: fallbackAttributes)
        if display, width < .greatestFiniteMagnitude {
            let overlay = codeOverlay(literal, language: nil, source: source)
            let slot = NativeReaderOverlaySlot(overlay: overlay, width: width, sourceRange: source,
                                                   resources: resources)
            return NSAttributedString(attachment: slot, attributes: fallbackAttributes)
        }
        return literal
    }
}
