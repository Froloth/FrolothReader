import CoreText
import FrolothMarkdown
import FrolothMarkdownImage
import QuartzCore
import SwiftUI
import UniformTypeIdentifiers

#if os(macOS)
import AppKit
#else
import UIKit
#endif

public struct NativeReaderImageFile: Equatable, Sendable {
    public let id: String
    public let resolveFile: @Sendable () -> URL?
    public let intrinsicSize: CGSize
    public let isSVG: Bool
    public let modificationDate: Date?

    /// Use an identity scoped to the document. Resolve the authorized local file at the time of use.
    public init?(id: String, intrinsicSize: CGSize, isSVG: Bool, modificationDate: Date?,
                 resolveFile: @escaping @Sendable () -> URL?) {
        guard intrinsicSize.width.isFinite, intrinsicSize.height.isFinite,
              intrinsicSize.width > 0, intrinsicSize.height > 0 else { return nil }
        self.id = id
        self.intrinsicSize = intrinsicSize
        self.isSVG = isSVG
        self.modificationDate = modificationDate
        self.resolveFile = resolveFile
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.intrinsicSize == rhs.intrinsicSize
            && lhs.isSVG == rhs.isSVG && lhs.modificationDate == rhs.modificationDate
    }
}

private actor NativeReaderImageDecoding {
    static let shared = NativeReaderImageDecoding()

    func decode(_ file: NativeReaderImageFile, width: Int) -> MarkdownImageDecoder.Image? {
        guard let url = file.resolveFile(), url.isFileURL else { return nil }
        if file.isSVG {
            return NativeReaderSVG.rasterize(url, width: width).map { .init(stillImage: $0) }
        }
        return MarkdownImageDecoder.decode(at: url, targetPixelWidth: width)
    }
}

final class NativeReaderImageView: NativeReaderCanvas {
    struct Content {
        let file: NativeReaderImageFile
        let targetPixelWidth: Int
        let alt: String
        let link: URL?
        let placeholder: NSAttributedString
    }
    private let content: Content
    private let pixels = CALayer()
    private var decoding: Task<Void, Never>?
    private var visible = false
    weak var display: (any NativeReaderDisplay)?

    init(frame: CGRect, content: Content) {
        self.content = content
        super.init(frame: frame)
        pixels.frame = bounds
        pixels.contentsGravity = .resizeAspect
        #if os(macOS)
        layer?.addSublayer(pixels)
        #else
        layer.addSublayer(pixels)
        // The text slot supplies the ordered image element, even before this view is mounted.
        accessibilityElementsHidden = true
        isUserInteractionEnabled = false
        #endif
    }

    required init?(coder: NSCoder) { nil }

    func setVisible(_ visible: Bool) {
        guard self.visible != visible else { return }
        self.visible = visible
        if visible {
            decoding = Task { [weak self, content] in
                let result = await NativeReaderImageDecoding.shared.decode(
                    content.file, width: content.targetPixelWidth
                )
                guard !Task.isCancelled else { return }
                guard let result else {
                    let interval = self?.display?.beginReaderInterval("imagePlaceholder")
                    defer { interval?() }
                    self?.showPlaceholder()
                    return
                }
                var first = true
                repeat {
                    for frame in result.frames {
                        guard !Task.isCancelled, self != nil else { return }
                        self?.show(frame.image, first: first)
                        first = false
                        if result.frames.count == 1 { return }
                        do { try await Task.sleep(for: .seconds(frame.delay)) } catch { return }
                    }
                } while !Task.isCancelled
            }
        } else {
            decoding?.cancel()
            decoding = nil
            pixels.contents = nil
        }
    }

    private func show(_ image: CGImage, first: Bool) {
        let interval = first ? display?.beginReaderInterval("installImage") : nil
        defer { interval?() }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pixels.contents = image
        CATransaction.commit()
    }

    private func showPlaceholder() {
        if subviews.isEmpty { addSubview(NativeReaderOverlayText.make(content.placeholder, frame: bounds)) }
    }
}

struct NativeReaderTextEdit {
    let range: NSRange
    let text: NSAttributedString

    func move(_ offset: Int) -> Int {
        if offset < range.location { return offset }
        if offset >= NSMaxRange(range) { return offset + text.length - range.length }
        return min(offset, range.location + max(0, text.length - 1))
    }

    static func apply(_ edits: [Self], to storage: NSTextStorage) {
        storage.beginEditing()
        for edit in edits.reversed() { storage.replaceCharacters(in: edit.range, with: edit.text) }
        storage.endEditing()
    }
}

struct NativeReaderTextAnchor {
    let offset: Int
    let distance: CGFloat

    @MainActor
    init?(in view: NativeReaderPlatformTextView, near viewportTop: CGFloat) {
        guard let layout = view.textLayoutManager, let content = layout.textContentManager,
              let viewport = layout.textViewportLayoutController.viewportRange else { return nil }
        var line: (offset: Int, y: CGFloat)?
        let options: NSTextLayoutFragment.EnumerationOptions = [.ensuresLayout, .ensuresExtraLineFragment]
        layout.enumerateTextLayoutFragments(from: viewport.location, options: options) { fragment in
            let top = fragment.layoutFragmentFrame.minY
            guard fragment.layoutFragmentFrame.maxY > viewportTop else { return true }
            let start = content.offset(from: layout.documentRange.location, to: fragment.rangeInElement.location)
            if let first = fragment.textLineFragments.first(where: { top + $0.typographicBounds.maxY > viewportTop }) {
                line = (start + first.characterRange.location, top + first.typographicBounds.minY)
            } else {
                line = (start, top)
            }
            return false
        }
        guard let line else { return nil }
        offset = line.offset
        distance = viewportTop - line.y
    }

    @MainActor
    func position(after edits: [NativeReaderTextEdit], in view: NativeReaderPlatformTextView) -> CGFloat? {
        let newOffset = edits.reversed().reduce(offset) { $1.move($0) }
        guard let layout = view.textLayoutManager, let content = layout.textContentManager,
              let location = content.location(layout.documentRange.location, offsetBy: newOffset) else { return nil }
        layout.ensureLayout(for: NSTextRange(location: location))
        guard let fragment = layout.textLayoutFragment(for: location) else { return nil }
        let relativeOffset = content.offset(from: fragment.rangeInElement.location, to: location)
        let line = fragment.textLineFragments.first { NSLocationInRange(relativeOffset, $0.characterRange) }
        return fragment.layoutFragmentFrame.minY + (line?.typographicBounds.minY ?? 0) + distance
    }
}

extension NativeReaderOverlayScrollView {
    func showImages(in viewport: CGRect?, display: (any NativeReaderDisplay)? = nil) {
        if let display { imageDisplay = display }
        imageViewport = viewport
        refreshImageVisibility()
    }

    func refreshImageVisibility() {
        let viewport = imageViewport.flatMap { window == nil ? nil : $0.intersection(convert(bounds, to: nil)) }
        for subview in subviews { showImages(in: subview, viewport: viewport) }
    }

    private func showImages(in view: NativeReaderPlatformView, viewport: CGRect?) {
        if let overlay = view as? NativeReaderOverlayScrollView {
            overlay.showImages(in: viewport, display: imageDisplay)
            return
        }
        if let image = view as? NativeReaderImageView {
            image.display = imageDisplay
            image.setVisible(viewport?.intersects(image.convert(image.bounds, to: nil)) == true)
            return
        }
        (view as? NativeReaderTableView)?.mountCells(near: viewport)
        let clipped = view.clipsToBounds
            ? viewport.map { $0.intersection(view.convert(view.bounds, to: nil)) } : viewport
        for subview in view.subviews { showImages(in: subview, viewport: clipped) }
    }
}

struct NativeReaderImageSection: Sendable {
    enum Content: Sendable {
        case block(ReadingBlock)
        case footnote(ReadingFootnote)
    }

    let content: Content
    let paths: Set<String>
    var range: NSRange
    var endsArticle = false
}

extension NativeReaderRenderer {
    func paragraphText(
        _ children: [ReadingInline], caption: ReadingBlock.ImageCaption?, style: InlineStyle,
        flow: Flow, marker: String?
    ) -> NSAttributedString {
        guard let caption, let start = children.firstIndex(where: { $0.range.lowerBound >= caption.start }) else {
            return inlines(children, style: style, flow: flow, marker: marker)
        }
        let images = children[..<start].filter { $0.kind != .lineBreak && $0.kind != .softBreak }
        let result = inlines(images, style: style, flow: flow, marker: nil)
        if !images.isEmpty { result.append(NSAttributedString(string: "\u{2028}", attributes: attributes(style))) }
        let scale = CTFontGetSize(Font.caption.resolve(in: fontContext).ctFont)
            / CTFontGetSize(Font.body.resolve(in: fontContext).ctFont)
        let captionStyle = InlineStyle(scale: scale, muted: true, fixedTypography: true)
        let run = inlines(Array(children[start...]), style: captionStyle, flow: flow, marker: nil)
        if caption.repeatsImageDescription {
            run.addAttribute(.readerRepeatedImageCaption, value: true, range: NSRange(location: 0, length: run.length))
        }
        result.append(run)
        return result
    }
    private var footnoteSeparator: NSAttributedString {
        let result = NSMutableAttributedString()
        paragraph(rule(), into: result, flow: Flow())
        return result
    }

    func render(
        _ model: ReadingBlocks, width: CGFloat
    ) -> (text: NSAttributedString, sections: [NativeReaderImageSection]) {
        let result = NSMutableAttributedString()
        var sections: [NativeReaderImageSection] = []
        func add(_ section: NativeReaderImageSection.Content) {
            let start = result.length
            let paths = append(section, into: result, width: width)
            if !paths.isEmpty {
                let range = NSRange(location: start, length: result.length - start)
                sections.append(NativeReaderImageSection(content: section, paths: paths, range: range))
            }
        }
        for block in model.blocks { add(.block(block)) }
        if !model.footnotes.isEmpty {
            result.append(footnoteSeparator)
            for footnote in model.footnotes { add(.footnote(footnote)) }
        }
        if let last = sections.indices.last, NSMaxRange(sections[last].range) == result.length {
            sections[last].endsArticle = true
            sections[last].range.length -= 1
        }
        if result.length > 0 { result.deleteCharacters(in: NSRange(location: result.length - 1, length: 1)) }
        return (NSAttributedString(attributedString: result), sections)
    }
}
