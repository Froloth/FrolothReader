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

#if os(macOS)
final class NativeReaderArticleText: NativeReaderText {
    var onLayout: (() -> Void)?
    weak var display: (any NativeReaderDisplay)?
    weak var mountedOverlays: NativeReaderMountedOverlays?
    let articleAccessibility = NativeReaderAccessibility()

    override func accessibilityChildren() -> [Any]? {
        articleAccessibility.children(of: self, overlays: mountedOverlays)
    }

    override func layout() {
        let interval = display?.beginReaderInterval("textKitLayout")
        defer { interval?() }
        super.layout()
        onLayout?()
    }

    override func draw(_ dirtyRect: NSRect) {
        let interval = display?.beginReaderInterval("textKitDraw")
        defer { interval?() }
        super.draw(dirtyRect)
    }
}

final class NativeReaderArticleScroll: NSScrollView {
    var onScroll: (() -> Void)?
    weak var display: (any NativeReaderDisplay)?

    override func reflectScrolledClipView(_ clipView: NSClipView) {
        let interval = display?.beginReaderInterval("reflectScroll")
        defer { interval?() }
        super.reflectScrolledClipView(clipView)
        onScroll?()
    }
}

final class NativeReaderOverlayLayer: NativeReaderCanvas {
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }
}

final class NativeReaderHost: NativeReaderCanvas, NativeReaderNavigating {
    let navigation = NativeReaderNavigation()
    let textView = NativeReaderArticleText(usingTextLayoutManager: true)
    var articleText: NativeReaderText { textView }
    var articleAccessibility: NativeReaderAccessibility { textView.articleAccessibility }
    private let scrollView = NativeReaderArticleScroll()
    private let overlayLayer = NativeReaderOverlayLayer(frame: .zero)
    private let overlays: NativeReaderMountedOverlays
    weak var display: (any NativeReaderDisplay)? {
        didSet {
            textView.display = display
            scrollView.display = display
        }
    }
    private var updatePending = false
    private(set) var isUserScrolling = false
    nonisolated(unsafe) private var scrollObservers: [NSObjectProtocol] = []

    deinit {
        for observer in scrollObservers { NotificationCenter.default.removeObserver(observer) }
    }
    var headerInset: CGFloat = 0 {
        didSet {
            guard headerInset != oldValue else { return }
            let top = readingRect.minY
            scrollView.contentInsets.top = headerInset
            scrollArticle(to: top <= -oldValue ? -headerInset : top)
        }
    }
    var position: NativeReaderPosition? {
        didSet { position?.attach(self) }
    }

    init(overlays: NativeReaderMountedOverlays) {
        self.overlays = overlays
        super.init(frame: .zero)
        navigation.host = self
        textView.mountedOverlays = overlays
        textView.prepareArticle()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        // The reader pane starts below the window toolbar and supplies its own scroll inset.
        scrollView.automaticallyAdjustsContentInsets = false
        textView.drawsBackground = false
        textView.isEditable = false
        textView.isSelectable = true
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.lineFragmentPadding = 0
        scrollView.documentView = textView
        addSubview(scrollView)
        overlayLayer.clipsToBounds = true
        scrollView.contentView.addSubview(overlayLayer, positioned: .above, relativeTo: textView)
        scrollView.onScroll = { [weak self] in
            self?.scheduleOverlays()
            self?.position?.scrolled()
        }
        let center = NotificationCenter.default
        scrollObservers = [
            center.addObserver(forName: NSScrollView.willStartLiveScrollNotification, object: scrollView,
                               queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.isUserScrolling = true }
            },
            center.addObserver(forName: NSScrollView.didEndLiveScrollNotification, object: scrollView,
                               queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isUserScrolling = false
                    self?.position?.advance()
                }
            }
        ]
        textView.onLayout = { [weak self] in self?.scheduleOverlays() }
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        let interval = display?.beginReaderInterval("hostLayout")
        defer { interval?() }
        super.layout()
        scrollView.frame = bounds
        scheduleOverlays()
        position?.advance()
    }
    var articleHeight: CGFloat { textView.frame.height }
    // A view without opacity still lays out its viewport, which a hidden view does not.
    var isArticleHidden: Bool {
        get { scrollView.alphaValue == 0 }
        set {
            guard newValue != isArticleHidden else { return }
            scrollView.alphaValue = newValue ? 0 : 1
            if !newValue { scheduleOverlays() }
        }
    }
    func updateScrollRange() {
        textView.textLayoutManager?.textViewportLayoutController.layoutViewport()
        textView.layoutSubtreeIfNeeded()
    }

    func scheduleOverlays() {
        guard !updatePending else { return }
        updatePending = true
        DispatchQueue.main.async { [weak self] in
            self?.updatePending = false
            guard let self else { return }
            self.position?.updateHeader()
            self.updateOverlays()
            self.display?.trackNative(in: self) { [weak self] in
                guard let self else { return false }
                return self.window != nil && !self.isArticleHidden && !self.readingRect.isEmpty
                    && self.articleText.displayedText.length > 0
                    && self.articleText.textLayoutManager?.textViewportLayoutController.viewportRange != nil
            }
        }
    }
    private func updateOverlays() {
        // Restoration can lay out transient viewports before revealing the saved one.
        guard !isArticleHidden else { return }
        let interval = display?.beginReaderInterval("mountOverlays")
        defer { interval?() }
        overlayLayer.frame = scrollView.contentView.bounds
        overlays.update(in: textView, layer: overlayLayer, visible: textView.visibleRect,
                        origin: textView.textContainerOrigin, display: display)
    }

    /// Lays out the viewport and places the overlays and the header now, in the same turn as a text change,
    /// so kept overlays never show at their old positions over the new text.
    func syncOverlaysNow() {
        guard window != nil, !isArticleHidden else { return }
        textView.layoutSubtreeIfNeeded()
        textView.textLayoutManager?.textViewportLayoutController.layoutViewport()
        overlays.invalidateViewport()
        position?.updateHeader()
        updateOverlays()
    }
    var readingRect: CGRect { scrollView.contentView.bounds }
    func scrollArticle(to top: CGFloat) {
        let clip = scrollView.contentView
        let minimum = -headerInset
        let maximum = max(minimum, textView.frame.maxY - clip.bounds.height)
        clip.scroll(to: CGPoint(x: clip.bounds.minX, y: min(maximum, max(minimum, top))))
        scrollView.reflectScrolledClipView(clip)
    }
    func overlay(at offset: Int) -> NativeReaderOverlayScrollView? {
        textView.layoutSubtreeIfNeeded()
        textView.textLayoutManager?.textViewportLayoutController.layoutViewport()
        updateOverlays()
        return overlays.view(at: offset)
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            position?.flush()
            overlays.remove()
        } else {
            scheduleOverlays()
        }
    }
    func patch(_ edits: [NativeReaderTextEdit]) {
        guard let storage = textView.textStorage else { return }
        let clip = scrollView.contentView
        let anchor = NativeReaderTextAnchor(in: textView, near: clip.bounds.minY - textView.textContainerOrigin.y)
        position?.textWillChange()
        articleAccessibility.invalidate()
        NativeReaderTextEdit.apply(edits, to: storage)
        textView.layoutSubtreeIfNeeded()
        position?.keepingPosition {
            if let scrollTop = anchor?.position(after: edits, in: textView) {
                clip.scroll(to: CGPoint(x: clip.bounds.minX, y: scrollTop + textView.textContainerOrigin.y))
                scrollView.reflectScrolledClipView(clip)
            }
        }
        position?.textChanged(by: edits)
    }
}
#else
final class NativeReaderHost: NativeReaderText, NativeReaderNavigating {
    // `init(usingTextLayoutManager:)` does not run property initializers, so the value is made on first use.
    private(set) lazy var navigation = NativeReaderNavigation()
    var overlays: NativeReaderMountedOverlays?
    lazy var articleAccessibility = NativeReaderAccessibility()

    override var isAccessibilityElement: Bool {
        get { false }
        set {}
    }

    override var accessibilityElements: [Any]? {
        get {
            let header = headerView.flatMap { $0.isHidden ? nil : [$0] } ?? []
            return header + articleAccessibility.children(of: self, overlays: overlays)
        }
        set {}
    }
    weak var display: (any NativeReaderDisplay)?
    private var updatePending = false
    private(set) var isUserScrolling = false
    nonisolated(unsafe) private var scrollObservers: [NSObjectProtocol] = []

    deinit {
        for observer in scrollObservers { NotificationCenter.default.removeObserver(observer) }
    }
    weak var headerView: UIView? {
        didSet {
            if oldValue !== headerView, oldValue?.superview === self { oldValue?.removeFromSuperview() }
        }
    }
    var headerInset: CGFloat = 0 {
        didSet {
            guard headerInset != oldValue else { return }
            let top = readingRect.minY + headerInset - oldValue
            contentInset.top += headerInset - oldValue
            scrollArticle(to: top <= -oldValue ? -headerInset : top)
        }
    }
    /// The document header. It fills the space that `headerInset` reserves above the article.

    var position: NativeReaderPosition? {
        didSet { position?.attach(self) }
    }
    var articleText: NativeReaderText { self }
    var isUserScrolling: Bool { isTracking || isDragging || isDecelerating }
    var readingRect: CGRect {
        var insets = adjustedContentInset
        insets.top -= headerInset
        return bounds.inset(by: insets)
    }
    // The text view takes over the height of newly laid-out text on a later turn, so read it at its source.
    var articleHeight: CGFloat {
        guard let usage = textLayoutManager?.usageBoundsForTextContainer else { return contentSize.height }
        return ceil(usage.maxY + textContainerInset.top + textContainerInset.bottom)
    }
    var isArticleHidden: Bool {
        get { alpha == 0 }
        set {
            guard newValue != isArticleHidden else { return }
            alpha = newValue ? 0 : 1
            if !newValue { scheduleOverlays() }
        }
    }
    func updateScrollRange() {
        layoutIfNeeded()
        let height = articleHeight
        if contentSize.height != height { contentSize.height = height }
    }

    override func layoutSubviews() {
        let interval = display?.beginReaderInterval("hostLayout")
        defer { interval?() }
        super.layoutSubviews()
        scheduleOverlays()
        position?.scrolled()
        position?.advance()
    }

    func scheduleOverlays() {
        guard !updatePending else { return }
        updatePending = true
        DispatchQueue.main.async { [weak self] in
            self?.updatePending = false
            guard let self else { return }
            self.position?.updateHeader()
            self.updateOverlays()
            self.display?.trackNative(in: self) { [weak self] in
                guard let self else { return false }
                return self.window != nil && !self.isArticleHidden && !self.readingRect.isEmpty
                    && self.articleText.displayedText.length > 0
                    && self.articleText.textLayoutManager?.textViewportLayoutController.viewportRange != nil
            }
        }
    }
    private func updateOverlays() {
        guard !isArticleHidden else { return }
        let interval = display?.beginReaderInterval("mountOverlays")
        defer { interval?() }
        overlays?.update(in: self, layer: self, visible: bounds, origin: textOrigin, display: display,
                         above: headerView)
    }

    /// Lays out the viewport and places the overlays and the header now, in the same turn as a text change,
    /// so kept overlays never show at their old positions over the new text.
    func syncOverlaysNow() {
        guard window != nil, !isArticleHidden else { return }
        layoutIfNeeded()
        textLayoutManager?.textViewportLayoutController.layoutViewport()
        overlays?.invalidateViewport()
        position?.updateHeader()
        updateOverlays()
    }
    func scrollArticle(to top: CGFloat) {
        let minimum = -adjustedContentInset.top
        let maximum = max(minimum, contentSize.height - bounds.height + adjustedContentInset.bottom)
        let offset = min(maximum, max(minimum, top + minimum + headerInset))
        setContentOffset(CGPoint(x: contentOffset.x, y: offset), animated: false)
    }
    func overlay(at offset: Int) -> NativeReaderOverlayScrollView? {
        layoutIfNeeded()
        textLayoutManager?.textViewportLayoutController.layoutViewport()
        updateOverlays()
        return overlays?.view(at: offset)
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            position?.flush()
            overlays?.remove()
        } else {
            scheduleOverlays()
        }
    }
    func patch(_ edits: [NativeReaderTextEdit]) {
        let anchor = NativeReaderTextAnchor(in: self, near: contentOffset.y - textContainerInset.top)
        position?.textWillChange()
        articleAccessibility.invalidate()
        NativeReaderTextEdit.apply(edits, to: textStorage)
        layoutIfNeeded()
        position?.keepingPosition {
            if let scrollTop = anchor?.position(after: edits, in: self) {
                let minimum = -adjustedContentInset.top
                let maximum = max(minimum, contentSize.height - bounds.height + adjustedContentInset.bottom)
                contentOffset.y = min(maximum, max(minimum, scrollTop + textContainerInset.top))
            }
        }
        position?.textChanged(by: edits)
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === panGestureRecognizer {
            let velocity = panGestureRecognizer.velocity(in: self)
            if abs(velocity.x) > abs(velocity.y) { return false }
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    func isNearSelectionHandle(_ point: CGPoint) -> Bool {
        guard isFirstResponder, let selection = selectedTextRange, !selection.isEmpty else { return false }
        // The end handle extends below its line (and the start handle above it) into neighboring slots.
        let hitRadius: CGFloat = 22
        return selectionRects(for: selection).contains { segment in
            let rect = segment.rect.applying(segment.transform)
            let rightToLeft = segment.writingDirection == .rightToLeft
            let startX = rightToLeft ? rect.maxX : rect.minX
            let endX = rightToLeft ? rect.minX : rect.maxX
            return (segment.containsStart && abs(point.x - startX) <= hitRadius
                    && abs(point.y - rect.minY) <= hitRadius)
                || (segment.containsEnd && abs(point.x - endX) <= hitRadius && abs(point.y - rect.maxY) <= hitRadius)
        }
    }
}
#endif
