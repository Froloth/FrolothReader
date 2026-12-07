import ImageIO
import FrolothLaTeX
import FrolothMarkdown
import FrolothMarkdownImage
import SwiftUI
import UniformTypeIdentifiers

@MainActor
public enum NativeReaderBitmap {
    public enum Kind: String, Sendable { case table, mermaid, math }

    public static func renderedPNG(
        source: String, kind: Kind, table: ReadingBlock? = nil, images: [String: NativeReaderImageFile] = [:],
        resources: NativeReaderResources = .standard
    ) async -> Data? {
        guard !source.isEmpty else { return nil }
        let block: ReadingBlock?
        if kind == .table, table == nil {
            block = await Task.detached(priority: .userInitiated) {
                firstTable(in: ReadingBlocks(markdown: source) { _ in nil }.blocks)
            }.value
        } else {
            block = table
        }
        let renderer = NativeReaderRenderer(
            typography: .init(), baseSize: 17, locale: .current, colorScheme: .light,
            fontContext: EnvironmentValues().fontResolutionContext, images: images,
            displayScale: 2, codeHighlights: NativeReaderCodeHighlights(), resources: resources
        )
        let drawing: Drawing
        if let overlay = kind == .mermaid ? renderer.mermaidOverlay(source) : nil,
           case let .mermaid(diagram) = overlay.content {
            drawing = diagramDrawing(diagram, size: overlay.size)
        } else if kind == .math, case let .parsed(node) = MathParser.parse(source),
                  let math = NativeReaderMath(size: 22) {
            let box = math.layout(node, display: true)
            drawing = Drawing(size: CGSize(width: box.width, height: box.ascent + box.descent)) { context, _ in
                context.translateBy(x: 0, y: box.ascent)
                context.scaleBy(x: 1, y: -1)
                context.setFillColor(gray(0.08))
                context.textMatrix = .identity
                box.draw(context, .zero)
            }
        } else if let block, case let .table(grid) = block.kind,
                  case let .table(layout) = renderer.tableOverlay(grid, source: block.range, available: 680).content {
            drawing = Drawing(size: layout.size) { context, _ in draw(layout, in: context) }
        } else {
            drawing = sourceDrawing(source)
        }
        guard let bitmap = drawing.image() else { return nil }
        return await Task.detached(priority: .userInitiated) { png(bitmap) }.value
    }

    private static func diagramDrawing(_ diagram: NativeReaderMermaid, size: CGSize) -> Drawing {
        Drawing(size: size) { context, bounds in
            let painter = NativeReaderMermaidPainter(
                context: context, text: diagram.text, ink: gray(0.12), muted: gray(0.35),
                accent: CGColor(srgbRed: 0.14, green: 0.30, blue: 0.44, alpha: 1),
                paper: gray(1), raised: gray(0.94)
            )
            switch diagram.layout {
            case let .flowchart(layout): painter.draw(layout, in: bounds)
            case let .sequence(layout): painter.draw(layout, in: bounds)
            }
        }
    }

    private static func sourceDrawing(_ source: String) -> Drawing {
        // Unsupported diagram and formula syntax is displayed as source in the reader, too.
        let text = NSAttributedString(string: source, attributes: [
            .font: PlatformFont.monospacedSystemFont(ofSize: 16, weight: .regular),
            .foregroundColor: NativeReaderColor.black
        ])
        let frame = text.boundingRect(with: CGSize(width: 720, height: CGFloat.greatestFiniteMagnitude),
                                      options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        return Drawing(size: CGSize(width: ceil(frame.width) + 1, height: ceil(frame.height) + 1)) { _, bounds in
            text.draw(with: bounds, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        }
    }

    nonisolated public static func firstTable(in blocks: [ReadingBlock]) -> ReadingBlock? {
        for block in blocks {
            switch block.kind {
            case .table: return block
            case let .quote(children):
                if let table = firstTable(in: children) { return table }
            case let .list(list):
                for item in list.items {
                    if let table = firstTable(in: item.blocks) { return table }
                }
            default: break
            }
        }
        return nil
    }

    private static func draw(_ layout: NativeReaderTableLayout, in context: CGContext) {
        let padding = NativeReaderTableLayout.padding
        if layout.caption.length > 0 {
            drawText(layout.caption, in: CGRect(x: padding.width, y: 0, width: layout.size.width - 2 * padding.width,
                                                height: layout.captionHeight))
        }
        for cell in layout.cells {
            if cell.headerAxis != nil {
                context.setFillColor(gray(0.94))
                context.fill(cell.frame)
            }
            context.setStrokeColor(gray(0.72))
            context.setLineWidth(0.75)
            context.stroke(cell.frame)
            drawText(cell.text, in: cell.frame.insetBy(dx: padding.width, dy: padding.height))
        }
    }

    private static func drawText(_ text: NSAttributedString, in frame: CGRect) {
        let prepared = NSMutableAttributedString(attributedString: text)
        NativeReaderOverlaySlot.enumerate(in: text) { offset, slot in
            let overlay = slot.overlay
            let attachment = NSTextAttachment()
            attachment.bounds = slot.bounds
            if case let .math(image) = overlay.content {
                attachment.image = image
            } else {
                guard let bitmap = attachmentBitmap(for: overlay) else { return }
                #if os(macOS)
                attachment.image = NSImage(cgImage: bitmap, size: slot.bounds.size)
                #else
                attachment.image = UIImage(cgImage: bitmap)
                #endif
            }
            prepared.addAttribute(.attachment, value: attachment, range: NSRange(location: offset, length: 1))
        }
        prepared.draw(with: frame, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
    }

    private static func attachmentBitmap(for overlay: NativeReaderOverlay) -> CGImage? {
        switch overlay.content {
        case let .image(content):
            guard let url = content.file.resolveFile(), url.isFileURL else { return nil }
            return bitmap(at: url, width: content.targetPixelWidth)
        case let .mermaid(diagram):
            return diagramDrawing(diagram, size: overlay.size).image(margin: 0)
        case let .table(layout):
            return Drawing(size: layout.size) { context, _ in draw(layout, in: context) }.image(margin: 0)
        case let .code(code):
            let padding = NativeReaderOverlay.codePadding
            return Drawing(size: overlay.size) { _, bounds in
                drawText(code.display, in: bounds.insetBy(dx: padding.width, dy: padding.height))
            }.image(margin: 0)
        case .math:
            return nil
        }
    }

    private static func gray(_ value: CGFloat) -> CGColor { CGColor(gray: value, alpha: 1) }

    nonisolated public static func bitmap(at file: URL, width: Int) -> CGImage? {
        if file.pathExtension.lowercased() == "svg" { return NativeReaderSVG.rasterize(file, width: width) }
        return MarkdownImageDecoder.decode(at: file, targetPixelWidth: width)?.frames.first?.image
    }

    nonisolated public static func png(_ image: CGImage) -> Data? {
        let bytes = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(target, image, nil)
        return CGImageDestinationFinalize(target) ? bytes as Data : nil
    }

    private struct Drawing {
        let size: CGSize
        let paint: (CGContext, CGRect) -> Void

        @MainActor func image(margin: CGFloat = 8) -> CGImage? {
            let width = ceil(size.width) + 2 * margin
            let height = ceil(size.height) + 2 * margin
            guard width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
            // Reduce resolution for large tables and graphs while keeping every row and node in frame.
            let scale = min(2, 16_384 / max(width, height), sqrt(10_000_000 / (width * height)))
            guard scale > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: nil, width: Int(ceil(width * scale)), height: Int(ceil(height * scale)),
                                          bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            context.scaleBy(x: scale, y: scale)
            context.setFillColor(gray(1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.translateBy(x: margin, y: height - margin)
            context.scaleBy(x: 1, y: -1)
            #if os(macOS)
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
                paint(context, CGRect(origin: .zero, size: size))
            }
            #else
            UIGraphicsPushContext(context)
            defer { UIGraphicsPopContext() }
            UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
                paint(context, CGRect(origin: .zero, size: size))
            }
            #endif
            return context.makeImage()
        }
    }

    #if os(macOS)
    private typealias PlatformFont = NSFont
    #else
    private typealias PlatformFont = UIFont
    #endif
}
