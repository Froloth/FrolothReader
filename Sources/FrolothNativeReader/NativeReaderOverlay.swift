import CoreText
import FrolothMarkdown

#if os(macOS)
import AppKit
typealias NativeReaderPlatformImage = NSImage
public typealias NativeReaderPlatformView = NSView
typealias NativeReaderPlatformTextView = NSTextView
#else
import UIKit.UIGestureRecognizerSubclass
typealias NativeReaderPlatformImage = UIImage
public typealias NativeReaderPlatformView = UIView
typealias NativeReaderPlatformTextView = UITextView
#endif

struct NativeReaderOverlay {
    struct Code {
        let text: String
        let language: String?
        let display: NSAttributedString
        let colors: NativeReaderCodeColors?
    }
    enum Content {
        case code(Code)
        case table(NativeReaderTableLayout)
        case image(NativeReaderImageView.Content)
        case mermaid(NativeReaderMermaid)
        case math(NativeReaderPlatformImage)

        var needsImageVisibility: Bool {
            switch self {
            case .image, .table: true
            case .code, .mermaid, .math: false
            }
        }
    }

    static let codePadding = CGSize(width: 12, height: 8)
    let content: Content
    let size: CGSize
    let background: NativeReaderColor?
    @MainActor
    func makeView() -> NativeReaderOverlayScrollView {
        let frame = CGRect(origin: .zero, size: size)
        let view: NativeReaderPlatformView
        switch content {
        case let .code(code):
            view = code.makeView(frame: frame)
        case let .table(table):
            view = table.makeView()
        case let .image(image):
            let imageView = NativeReaderImageView(frame: frame, content: image)
            return NativeReaderOverlayScrollView(content: imageView, background: background, imageLink: image.link)
        case let .mermaid(diagram):
            view = diagram.makeView(frame: frame)
        case let .math(image):
            #if os(macOS)
            let imageView = NSImageView(frame: CGRect(origin: .zero, size: image.size))
            imageView.image = image
            imageView.imageScaling = .scaleAxesIndependently
            imageView.setAccessibilityElement(false)
            #else
            let imageView = UIImageView(image: image)
            imageView.frame = CGRect(origin: .zero, size: image.size)
            #endif
            // A display formula centers in the width of its slot. A wider one scrolls.
            imageView.frame.origin.x = max(0, (frame.width - image.size.width) / 2)
            let canvas = NativeReaderCanvas(frame: frame)
            canvas.addSubview(imageView)
            view = canvas
        }
        return NativeReaderOverlayScrollView(content: view, background: background)
    }
}

// The slot is also the handoff for U7. Its UTF-16 position represents the entire UTF-8 source range.
final class NativeReaderOverlaySlot: NSTextAttachment {
    #if os(iOS)
    // Readers of `image`, such as TextKit 1 drawing, get a transparent image. TextKit 2 drawing gets nil (below).
    private nonisolated static let blank = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { _ in }
    #endif

    let overlay: NativeReaderOverlay
    let sourceRange: Range<Int>
    let resources: NativeReaderResources

    init(overlay: NativeReaderOverlay, width: CGFloat, sourceRange: Range<Int>, resources: NativeReaderResources) {
        self.overlay = overlay
        self.sourceRange = sourceRange
        self.resources = resources
        super.init(data: nil, ofType: nil)
        allowsTextAttachmentView = false
        #if os(macOS)
        image = NSImage(size: CGSize(width: 1, height: 1), flipped: false) { _ in true }
        #else
        image = Self.blank
        #endif
        bounds = CGRect(x: 0, y: 0, width: min(width, overlay.size.width), height: overlay.size.height)
    }

    required init?(coder: NSCoder) { nil }

    /// The view of the overlay, with the Copy Source menu action of its item.
    @MainActor
    func makeView() -> NativeReaderOverlayScrollView {
        let view = overlay.makeView()
        view.installCopy(overlay.content.copyItem(range: sourceRange), resources: resources)
        return view
    }

    // TextKit draws the image over the whole slot on the CPU whenever it draws the line. The overlay draws
    // the contents, so the slot draws nothing.
    override func image(
        for bounds: CGRect, attributes: [NSAttributedString.Key: Any] = [:], location: any NSTextLocation,
        textContainer: NSTextContainer?
    ) -> NativeReaderPlatformImage? { nil }

    @MainActor
    static func enumerate(in text: NSAttributedString, _ body: (Int, NativeReaderOverlaySlot) -> Void) {
        text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            if let slot = value as? NativeReaderOverlaySlot { body(range.location, slot) }
        }
    }

    @MainActor
    static func frame(at offset: Int, in manager: NSTextLayoutManager) -> CGRect? {
        guard let location = manager.textContentManager?.location(manager.documentRange.location, offsetBy: offset),
              let fragment = manager.textLayoutFragment(for: location), fragment.state == .layoutAvailable else {
            return nil
        }
        let frame = fragment.frameForTextAttachment(at: location)
        guard !frame.isEmpty else { return nil }
        return frame.offsetBy(dx: fragment.layoutFragmentFrame.minX, dy: fragment.layoutFragmentFrame.minY)
    }
}

extension NativeReaderRenderer {
    func overlayWidths(_ text: NSAttributedString) -> (word: CGFloat, line: CGFloat) {
        let line = NativeReaderOverlayText.width(text, matching: linePattern)
        let word = text.string.contains(where: \.isWhitespace)
            ? NativeReaderOverlayText.width(text, matching: wordPattern) : line
        return (word, line)
    }
}

enum NativeReaderOverlayText {
    static func width(_ text: NSAttributedString, matching pattern: Regex<Substring>) -> CGFloat {
        let string = text.string
        return string.matches(of: pattern).reduce(0) { width, match in
            let range = NSRange(match.range, in: string)
            let attributes = text.attributes(at: range.location, effectiveRange: nil)
            let paragraph = attributes[.paragraphStyle] as? NSParagraphStyle
            let indent = max(paragraph?.headIndent ?? 0, paragraph?.firstLineHeadIndent ?? 0)
            var measured: CGFloat = 0
            text.enumerateAttribute(.attachment, in: range) { attachment, run, _ in
                if let attachment = attachment as? NSTextAttachment {
                    measured += attachment.bounds.width
                } else {
                    let line = CTLineCreateWithAttributedString(text.attributedSubstring(from: run))
                    measured += CTLineGetTypographicBounds(line, nil, nil, nil)
                }
            }
            return max(width, ceil(measured + indent) + 2)
        }
    }

    static func height(_ text: NSAttributedString, width: CGFloat) -> CGFloat {
        let size = CGSize(width: max(1, width), height: .greatestFiniteMagnitude)
        #if os(macOS)
        let rect = text.boundingRect(with: size, options: [.usesLineFragmentOrigin, .usesFontLeading])
        #else
        let rect = text.boundingRect(with: size, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        #endif
        return ceil(rect.height) + 2
    }

    @MainActor
    static func make(_ content: NSAttributedString, frame: CGRect) -> NativeReaderPlatformView {
        let text = NativeReaderText.overlay(showing: content)
        text.frame = CGRect(origin: .zero, size: frame.size)
        text.isEditable = false
        text.isSelectable = true
        #if os(macOS)
        text.drawsBackground = false
        text.isHorizontallyResizable = false
        text.isVerticallyResizable = false
        text.textContainerInset = .zero
        text.textContainer?.lineFragmentPadding = 0
        text.textContainer?.widthTracksTextView = true
        text.textStorage?.setAttributedString(content)
        #else
        text.backgroundColor = .clear
        text.isScrollEnabled = false
        text.textContainerInset = .zero
        text.textContainer.lineFragmentPadding = 0
        text.attributedText = content
        #endif

        var nested: [(Int, NativeReaderOverlaySlot)] = []
        NativeReaderOverlaySlot.enumerate(in: content) { nested.append(($0, $1)) }
        guard !nested.isEmpty, let manager = text.textLayoutManager else {
            text.frame = frame
            return text
        }

        // Nested slots are siblings of the cell's text view, so the entire cell stays one selection surface.
        let canvas = NativeReaderCanvas(frame: frame)
        canvas.addSubview(text)
        #if os(iOS)
        text.layoutIfNeeded()
        #endif
        manager.ensureLayout(for: manager.documentRange)
        for (offset, slot) in nested {
            guard let rect = NativeReaderOverlaySlot.frame(at: offset, in: manager) else { continue }
            let view = slot.makeView()
            view.place(in: rect)
            canvas.addSubview(view)
        }
        return canvas
    }
}

#if os(macOS)
class NativeReaderCanvas: NSView {
    override var isFlipped: Bool { true }

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }
}

final class NativeReaderOverlayScrollView: NSScrollView {
    let imageLink: URL?
    /// What the copy actions of the item copy. It is `nil` for an item without one.
    var copyItem: NativeReaderCopyItem?
    weak var imageDisplay: (any NativeReaderDisplay)?
    private var wheelIsHorizontal: Bool?
    var imageViewport: CGRect?
    init(content: NSView, background: NSColor?, imageLink: URL? = nil) {
        self.imageLink = imageLink
        super.init(frame: content.frame)
        documentView = content
        if let background { backgroundColor = background }
        drawsBackground = background != nil
        scrollerStyle = .overlay
        autohidesScrollers = true
        horizontalScrollElasticity = .none
        verticalScrollElasticity = .none
        installImageLinkGesture()
    }

    required init?(coder: NSCoder) { nil }

    override func reflectScrolledClipView(_ clipView: NSClipView) {
        super.reflectScrolledClipView(clipView)
        refreshImageVisibility()
    }

    func place(in frame: CGRect) {
        if self.frame != frame { self.frame = frame }
        let scrolls = (documentView?.frame.width ?? 0) > frame.width
        if hasHorizontalScroller != scrolls { hasHorizontalScroller = scrolls }
    }

    /// Keyboard and VoiceOver users open the context menu of the item with the Show Menu action.
    override func accessibilityPerformShowMenu() -> Bool {
        guard let menu else { return false }
        menu.popUp(positioning: nil, at: CGPoint(x: bounds.midX, y: bounds.midY), in: self)
        return true
    }

    var horizontalOffset: CGFloat {
        get { contentView.bounds.minX }
        set {
            contentView.scroll(to: CGPoint(x: newValue, y: 0))
            reflectScrolledClipView(contentView)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        let horizontal = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
        if event.phase == .began { wheelIsHorizontal = horizontal }
        let canScroll = hasHorizontalScroller && (wheelIsHorizontal ?? horizontal)
        if canScroll {
            super.scrollWheel(with: event)
        } else {
            enclosingScrollView?.scrollWheel(with: event)
        }
        if event.phase == .cancelled || event.momentumPhase == .ended
            || (event.phase.isEmpty && event.momentumPhase.isEmpty) { wheelIsHorizontal = nil }
    }
}
#else
typealias NativeReaderCanvas = UIView

final class NativeReaderOverlayScrollView: UIScrollView {
    let imageLink: URL?
    /// What the copy actions of the item copy. It is `nil` for an item without one.
    var copyItem: NativeReaderCopyItem?
    weak var imageDisplay: (any NativeReaderDisplay)?
    var imageViewport: CGRect?
    init(content: UIView, background: UIColor?, imageLink: URL? = nil) {
        self.imageLink = imageLink
        super.init(frame: content.frame)
        // The article exposes the overlay at its text slot for the lifetime of the document.
        accessibilityElementsHidden = true
        addSubview(content)
        contentSize = content.frame.size
        backgroundColor = background
        showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        isDirectionalLockEnabled = true

        let contentPopBlocker = NativeReaderOverlayContentPopBlocker()
        contentPopBlocker.cancelsTouchesInView = false
        contentPopBlocker.delaysTouchesEnded = false
        addGestureRecognizer(contentPopBlocker)
        installImageLinkGesture()
    }

    required init?(coder: NSCoder) { nil }
    override func layoutSubviews() {
        super.layoutSubviews()
        refreshImageVisibility()
    }

    func place(in frame: CGRect) {
        if self.frame != frame { self.frame = frame }
        let scrolls = contentSize.width > frame.width
        if showsHorizontalScrollIndicator != scrolls { showsHorizontalScrollIndicator = scrolls }
    }

    var horizontalOffset: CGFloat {
        get { contentOffset.x }
        set { contentOffset.x = min(max(0, newValue), max(0, contentSize.width - bounds.width)) }
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard super.point(inside: point, with: event) else { return false }
        guard let article = superview as? NativeReaderHost else { return true }
        return !article.isNearSelectionHandle(convert(point, to: article.textInputView))
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === panGestureRecognizer {
            let velocity = panGestureRecognizer.velocity(in: self)
            return contentSize.width > bounds.width && abs(velocity.x) > abs(velocity.y)
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }
}

private final class NativeReaderOverlayContentPopBlocker: UIGestureRecognizer {
    override func shouldBeRequiredToFail(by other: UIGestureRecognizer) -> Bool {
        guard let overlay = view as? NativeReaderOverlayScrollView,
              overlay.contentSize.width > overlay.bounds.width else { return false }
        let controllers = sequence(first: overlay as UIResponder, next: \.next).lazy.compactMap {
            $0 as? UIViewController
        }
        let navigation = controllers.compactMap { ($0 as? UINavigationController) ?? $0.navigationController }.first
        return other === navigation?.interactiveContentPopGestureRecognizer
    }

    // Recognize the touch even at a scroll boundary. Only the content pop waits for this recognizer.
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if state == .possible { state = .began }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        state = .ended
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        state = .cancelled
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
}
#endif
