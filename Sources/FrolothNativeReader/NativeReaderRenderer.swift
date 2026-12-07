import CoreText
import FrolothMarkdown
import FrolothMarkdownImage
import SwiftUI

#if os(macOS)
import AppKit
#else
import UIKit
#endif

final class NativeReaderRenderer {
    typealias InlineStyle = NativeReaderInlineStyle
    typealias Flow = NativeReaderFlow

    let resources: NativeReaderResources
    let typography: NativeReaderTypography
    let locale: Locale
    let colorScheme: ColorScheme
    let fontContext: Font.Context
    let baseSize: CGFloat
    private let ink: NativeReaderColor
    private let mutedInk: NativeReaderColor
    private let accent: NativeReaderColor
    private let paper: NativeReaderColor
    let raisedPaper: NativeReaderColor
    let codeHighlights: NativeReaderCodeHighlights
    lazy var codePalette = makeCodePalette()
    private let images: [String: NativeReaderImageFile]
    let displayScale: CGFloat
    private var imagePaths: Set<String> = []
    private var fonts: [NativeReaderFontKey: CTFont] = [:]
    private var paragraphs: [NativeReaderParagraphKey: NSParagraphStyle] = [:]
    lazy var linePattern = #/[^\r\n\u{2028}\u{2029}]+/#
    lazy var wordPattern = #/[^\s]+/#
    var mathBitmapBytes = 0

    init(
        typography: NativeReaderTypography, baseSize: CGFloat, locale: Locale, colorScheme: ColorScheme,
        fontContext: Font.Context,
        images: [String: NativeReaderImageFile], displayScale: CGFloat, codeHighlights: NativeReaderCodeHighlights,
        resources: NativeReaderResources = .standard
    ) {
        self.resources = resources
        self.typography = typography
        self.baseSize = baseSize
        self.locale = locale
        self.colorScheme = colorScheme
        self.fontContext = fontContext
        self.images = images
        self.displayScale = max(1, displayScale)
        self.codeHighlights = codeHighlights
        ink = resources.color(.text)
        mutedInk = resources.color(.secondaryText)
        accent = resources.color(.accent)
        paper = resources.color(.background)
        raisedPaper = resources.color(.raisedBackground)
    }

    private func append(
        _ blocks: [ReadingBlock], into result: NSMutableAttributedString, flow: Flow, marker: String? = nil
    ) {
        for (index, block) in blocks.enumerated() {
            append(block, into: result, flow: flow, marker: index == 0 ? marker : nil)
        }
    }

    private func append(
        _ block: ReadingBlock, into result: NSMutableAttributedString, flow: Flow, marker: String?
    ) {
        var flow = flow
        let style = InlineStyle(bold: flow.header, fixedTypography: flow.fixedTypography)
        let text: NSAttributedString
        switch block.kind {
        case let .heading(level, children):
            var heading = style
            heading.scale = [1.6, 1.4, 1.25, 1.15, 1.05, 1][min(max(level, 1), 6) - 1]
            heading.bold = true
            heading.muted = level == 6
            let headingText = inlines(children, style: heading, flow: flow, marker: marker)
            appendParagraph(headingText, for: block.range, heading: level, into: result, flow: flow, marker: marker)
            return
        case let .paragraph(children), let .plain(children):
            text = paragraphText(children, caption: block.imageCaption, style: style, flow: flow, marker: marker)
        case let .quote(blocks):
            flow.quoteDepth += 1
            append(blocks, into: result, flow: flow, marker: marker)
            return
        case let .list(list):
            appendLeadingMarker(marker, into: result, flow: flow)
            append(list, into: result, flow: flow)
            return
        case let .code(code):
            if code.language?.lowercased() == "mermaid", let overlay = mermaidOverlay(code.text) {
                appendOverlay(overlay, range: block.range, into: result, flow: flow, marker: marker)
                return
            }
            let display = NSAttributedString(string: code.text,
                                             attributes: attributes(InlineStyle(monospaced: true), source: block.range))
            appendOverlay(codeOverlay(display, language: code.language, source: block.range), range: block.range,
                          into: result, flow: flow, marker: marker)
            return
        case let .preformatted(children):
            let display = inlines(children, style: InlineStyle(monospaced: true), flow: flow, marker: nil)
            appendOverlay(codeOverlay(display, language: nil, source: block.range), range: block.range,
                          into: result, flow: flow, marker: marker)
            return
        case let .math(tex):
            text = math(tex, source: block.range, style: style, display: true,
                        width: overlayWidth(in: flow, marker: marker))
            flow.alignment = .center
        case let .table(table):
            let overlay = tableOverlay(table, source: block.range,
                                       available: flow.width == nil ? 0 : overlayWidth(in: flow))
            appendOverlay(overlay, range: block.range, into: result, flow: flow, marker: marker)
            return
        case .rule:
            text = rule(fixedTypography: flow.fixedTypography)
        }
        appendParagraph(text, for: block.range, into: result, flow: flow, marker: marker)
    }

    private func appendParagraph(
        _ text: NSAttributedString, for source: Range<Int>, heading: Int? = nil,
        into result: NSMutableAttributedString, flow: Flow, marker: String?
    ) {
        var semantic: [NSAttributedString.Key: Any] = [.readerSpeechSource: NSValue(range: NSRange(source))]
        semantic[.readerHeading] = heading
        paragraph(text, into: result, flow: flow, marker: marker, semantic: semantic)
    }

    private func appendLeadingMarker(_ marker: String?, into result: NSMutableAttributedString, flow: Flow) {
        if let marker { paragraph(NSAttributedString(), into: result, flow: flow, marker: marker) }
    }

    func rule(fixedTypography: Bool = false) -> NSAttributedString {
        NSAttributedString(string: "────────",
                           attributes: attributes(InlineStyle(muted: true, fixedTypography: fixedTypography)))
    }

    private func append(_ list: ReadingList, into result: NSMutableAttributedString, flow: Flow) {
        var itemFlow = flow
        itemFlow.compact = list.isTight
        for (offset, item) in list.items.enumerated() {
            let bullet = list.isOrdered ? "\(list.start + offset)." : "•"
            let marker: String
            switch item.task {
            case .checked: marker = list.isOrdered ? bullet + " ☑" : "☑"
            case .unchecked: marker = list.isOrdered ? bullet + " ☐" : "☐"
            case nil: marker = bullet
            }
            appendItem(item.blocks, marker: marker, into: result, flow: itemFlow)
        }
    }

    func appendItem(
        _ blocks: [ReadingBlock], marker: String, into result: NSMutableAttributedString, flow: Flow
    ) {
        var itemFlow = flow
        itemFlow.indent += baseSize * 1.6
        if blocks.isEmpty {
            paragraph(NSAttributedString(), into: result, flow: itemFlow, marker: marker)
        } else {
            append(blocks, into: result, flow: itemFlow, marker: marker)
        }
    }

    func paragraph(
        _ text: NSAttributedString, into result: NSMutableAttributedString, flow: Flow, marker: String? = nil,
        semantic: [NSAttributedString.Key: Any] = [:]
    ) {
        let prefix = NSMutableAttributedString()
        if flow.quoteDepth > 0 {
            prefix.append(quotePrefix(flow))
        }
        if let marker {
            prefix.append(listMarker(marker, fixedTypography: flow.fixedTypography))
        }

        let hasPrefix = prefix.length > 0
        let firstLine = marker == nil ? flow.indent : max(0, flow.indent - baseSize * 1.6)
        let indent = hasPrefix ? max(flow.indent, firstLine + prefix.size().width) + baseSize * 0.2 : flow.indent
        let key = NativeReaderParagraphKey(alignment: flow.alignment, fixedTypography: flow.fixedTypography,
                                           compact: flow.compact, firstLine: firstLine, indent: indent,
                                           hasPrefix: hasPrefix)
        let paragraph = paragraphs[key] ?? key.style(typography: typography, baseSize: baseSize)
        paragraphs[key] = paragraph
        var defaultAttributes = attributes(InlineStyle(fixedTypography: flow.fixedTypography))
        if hasPrefix {
            prefix.append(NSAttributedString(string: "\t", attributes: defaultAttributes))
        }

        let start = result.length
        result.append(prefix)
        result.append(text)
        var values = semantic
        values[.paragraphStyle] = paragraph
        result.addAttributes(values, range: NSRange(location: start, length: result.length - start))
        defaultAttributes[.paragraphStyle] = paragraph
        result.append(NSAttributedString(string: "\n", attributes: defaultAttributes))
    }

    // Each inline model case provides its attributes.
    // swiftlint:disable:next cyclomatic_complexity
    func inlines(
        _ children: [ReadingInline], style: InlineStyle, flow: Flow, marker: String?
    ) -> NSMutableAttributedString {
        let result = NSMutableAttributedString()
        for child in children {
            var style = style
            var anchor: String?
            let text: String
            switch child.kind {
            case let .text(value): text = value
            case .softBreak: text = " "
            case .lineBreak: text = "\u{2028}"
            case let .code(value):
                text = value
                style.monospaced = true
                style.code = true
            case let .math(tex):
                result.append(math(tex, source: child.range, style: style, display: false,
                                   width: overlayWidth(in: flow, marker: marker)))
                continue
            case let .styled(kind, children):
                result.append(inlines(children, style: styled(kind, from: style), flow: flow, marker: marker))
                continue
            case let .link(url, label):
                style.link = true
                style.url = url
                result.append(inlines(label, style: style, flow: flow, marker: marker))
                continue
            case let .image(image):
                result.append(imageText(image, range: child.range, flow: flow, marker: marker, style: style))
                continue
            case let .footnoteReference(reference):
                text = String(reference.number)
                style = styled(.superscript, from: style)
                style.url = NativeReaderLink.url(anchor: reference.target)
                anchor = reference.anchor
            }
            var values = attributes(style, source: child.range)
            values[.readerAnchor] = anchor
            if anchor != nil { values[.foregroundColor] = accent }
            result.append(NSAttributedString(string: text, attributes: values))
        }
        return result
    }
}

extension NativeReaderRenderer {
    private func styled(_ kind: ReadingInline.Style, from original: InlineStyle) -> InlineStyle {
        var style = original
        switch kind {
        case .emphasis: style.italic = true
        case .strong: style.bold = true
        case .strikethrough: style.struck = true
        case .code:
            style.monospaced = true
            style.code = true
        case .superscript, .subscript:
            style.baseline += style.scale * (kind == .superscript ? 0.35 : -0.2)
            style.scale *= 0.75
        }
        return style
    }

    func attributes(_ style: InlineStyle, source: Range<Int>? = nil) -> [NSAttributedString.Key: Any] {
        let size = baseSize * typography.textSizeScale
        let family = style.fixedTypography ? NativeReaderTypography(family: .sansSerif) : typography
        let key = NativeReaderFontKey(size: size * style.scale, usesSerif: family.family == .serif && !style.monospaced,
                                      bold: style.bold, italic: style.italic, monospaced: style.monospaced)
        let font = fonts[key] ?? family.font(size: key.size, bold: key.bold, italic: key.italic,
                                             monospaced: key.monospaced, context: fontContext)
        fonts[key] = font
        var attributes: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: style.link ? accent : (style.muted ? mutedInk : ink)
        ]
        if style.struck { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if style.link { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if style.code || style.fixedTypography { attributes[.readerFixedTypography] = true }
        if style.code { attributes[.backgroundColor] = raisedPaper }
        if style.baseline != 0 { attributes[.baselineOffset] = size * style.baseline }
        if let url = style.url { attributes[.link] = url }
        if let source {
            attributes[.readerSource] = NSValue(range: NSRange(location: source.lowerBound, length: source.count))
        }
        return attributes
    }
}

extension NativeReaderRenderer {
    func render(_ section: NativeReaderImageSection.Content, width: CGFloat) -> (NSAttributedString, Set<String>) {
        let result = NSMutableAttributedString()
        let paths = append(section, into: result, width: width)
        return (result, paths)
    }

    func append(_ section: NativeReaderImageSection.Content, into result: NSMutableAttributedString,
                width: CGFloat) -> Set<String> {
        let flow = Flow(width: width)
        imagePaths.removeAll(keepingCapacity: true)
        switch section {
        case let .block(block): append(block, into: result, flow: flow, marker: nil)
        case let .footnote(footnote): appendFootnote(footnote, into: result, flow: flow)
        }
        return imagePaths
    }

    private func imageText(
        _ image: ReadingImage, range: Range<Int>, flow: Flow, marker: String?, style: InlineStyle
    ) -> NSAttributedString {
        var muted = style
        muted.url = image.link ?? style.url
        muted.link = muted.url != nil
        muted.muted = true
        let label = resources.text("Image unavailable", locale: locale)
        var placeholderAttributes = attributes(muted, source: range)
        placeholderAttributes[.readerImageAlt] = image.alt.isEmpty ? label : image.alt
        let placeholder = NSAttributedString(string: label, attributes: placeholderAttributes)
        guard let path = image.path else { return placeholder }
        imagePaths.insert(path)
        guard let file = images[path] else { return placeholder }
        var flow = flow
        flow.width = flow.imageWidth ?? flow.width
        let width = overlayWidth(in: flow, marker: marker)
        let size = MarkdownImageDecoder.displaySize(for: file.intrinsicSize, fitting: width)
        let content = NativeReaderImageView.Content(file: file,
                                                   targetPixelWidth: max(1, Int(ceil(size.width * displayScale))),
                                                   alt: image.alt, link: style.url, placeholder: placeholder)
        let overlay = NativeReaderOverlay(content: .image(content), size: size, background: nil)
        let slot = NativeReaderOverlaySlot(overlay: overlay, width: width, sourceRange: range, resources: resources)
        return NSAttributedString(attachment: slot, attributes: attributes(style, source: range))
    }

    private func quotePrefix(_ flow: Flow) -> NSAttributedString {
        NSAttributedString(string: String(repeating: "│ ", count: flow.quoteDepth),
                           attributes: attributes(InlineStyle(muted: true, fixedTypography: flow.fixedTypography)))
    }

    private func listMarker(_ marker: String, fixedTypography: Bool) -> NSAttributedString {
        NSAttributedString(string: marker + " ",
                           attributes: attributes(InlineStyle(muted: true, fixedTypography: fixedTypography)))
    }

    private func overlayWidth(in flow: Flow, marker: String? = nil) -> CGFloat {
        guard let width = flow.width else { return .greatestFiniteMagnitude }
        let quote = flow.quoteDepth > 0 ? quotePrefix(flow).size().width : 0
        let markerWidth = marker.map { listMarker($0, fixedTypography: flow.fixedTypography).size().width } ?? 0
        let firstLine = marker == nil ? flow.indent : max(0, flow.indent - baseSize * 1.6)
        let prefix = quote + markerWidth
        let indent = max(flow.indent, firstLine + prefix) + (prefix > 0 ? baseSize * 0.2 : 0)
        return max(1, width - indent - 1)
    }

    private func appendOverlay(
        _ overlay: NativeReaderOverlay, range: Range<Int>, into result: NSMutableAttributedString,
        flow: Flow, marker: String?
    ) {
        appendLeadingMarker(marker, into: result, flow: flow)
        let slot = NativeReaderOverlaySlot(overlay: overlay, width: overlayWidth(in: flow), sourceRange: range,
                                           resources: resources)
        let text = NSAttributedString(attachment: slot, attributes: attributes(InlineStyle(), source: range))
        paragraph(text, into: result, flow: flow)
    }

    func tableOverlay(_ table: ReadingTable, source: Range<Int>, available: CGFloat) -> NativeReaderOverlay {
        let imageWidth = max(1, available - NativeReaderTableLayout.padding.width * 2)
        let captionFlow = Flow(fixedTypography: true, header: true, imageWidth: imageWidth)
        let caption = tableText(table.caption ?? [], flow: captionFlow)
        let cells = zip(table.rows, table.placements).flatMap { row, placements in
            let headerAxis = row.headerAxis
            return zip(row.cells, placements).map { cell, placement in
                let flow = Flow(fixedTypography: true, header: cell.isHeader,
                                alignment: textAlignment(cell.alignment), imageWidth: imageWidth)
                return NativeReaderTableLayout.Entry(placement: placement, text: tableText(cell.blocks, flow: flow),
                                                     headerAxis: cell.isHeader ? headerAxis : nil)
            }
        }
        let layout = NativeReaderTableLayout(entries: cells, rowCount: table.rows.count, available: available,
                                             fontSize: baseSize * typography.textSizeScale, caption: caption,
                                             headerBackground: raisedPaper, border: mutedInk, source: source,
                                             resources: resources,
                                             measure: overlayWidths)
        return NativeReaderOverlay(content: .table(layout), size: layout.size, background: paper)
    }

    private func tableText(_ blocks: [ReadingBlock], flow: Flow) -> NSAttributedString {
        let result = NSMutableAttributedString()
        append(blocks, into: result, flow: flow)
        removeFinalNewline(from: result)
        return result
    }

    private func removeFinalNewline(from result: NSMutableAttributedString) {
        if result.length > 0 { result.deleteCharacters(in: NSRange(location: result.length - 1, length: 1)) }
    }
}
