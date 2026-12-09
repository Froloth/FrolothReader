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

extension NativeReaderNavigating {
    /// The scroll geometry of the article in the terms of the stored position (ADR-0001 decision 6).
    var scroll: ReadingScroll {
        ReadingScroll(contentHeight: articleHeight, viewportHeight: readingRect.height)
    }

    /// The offset in body coordinates. It is negative while any header is above the body.
    var scrollOffset: CGFloat { readingRect.minY }
}

extension NativeReaderTextAnchor {
    /// The line at the top of the reading area.
    @MainActor
    init?(topOf host: any NativeReaderNavigating, inset: CGFloat = 0) {
        let article = host.articleText
        let top = host.readingRect.minY + inset - article.textOrigin.y
        guard let layout = article.textLayoutManager, let content = layout.textContentManager,
              let fragment = layout.textLayoutFragment(for: CGPoint(x: 1, y: top + 1)),
              fragment.state == .layoutAvailable else {
            self.init(in: article, near: top)
            return
        }
        let frame = fragment.layoutFragmentFrame
        let start = content.offset(from: layout.documentRange.location, to: fragment.rangeInElement.location)
        let lines = fragment.textLineFragments
        let line = lines.first { frame.minY + $0.typographicBounds.maxY > top } ?? lines.last
        self.init(offset: start + (line?.characterRange.location ?? 0),
                  distance: top - frame.minY - (line?.typographicBounds.minY ?? 0))
    }

    func moved(by edits: [NativeReaderTextEdit]) -> Self {
        Self(offset: edits.reversed().reduce(offset) { $1.move($0) }, distance: distance)
    }

    init(offset: Int, distance: CGFloat) {
        self.offset = offset
        self.distance = distance
    }
}

/// Restores the saved reading position, keeps the top line when the article is laid out again, and saves
/// the position while the reader scrolls. The stored value is the ratio of the web reader (`ReadingScroll`).
///
/// TextKit 2 estimates the height of text that it has not laid out, and a ratio of an estimated height
/// names another line each time the estimate changes. When a position needs that height, the article
/// is laid out from its start in short steps. At the top, TextKit can draw just the viewport.
/// - A saved ratio is placed when the entire article is laid out. The article is hidden until then.
/// - After the text or its width changes, the line that was at the top is placed when the text before it
///   is laid out. Later steps lay out text below it, which does not move it.
/// - An image that arrives is an edit that keeps the top line itself (`NativeReaderHost.patch`).
@MainActor
public final class NativeReaderPosition {
    public init() {}

    /// The notification of an app that closes or leaves the screen.
    #if os(macOS)
    public static let closing = NSApplication.willTerminateNotification
    #else
    public static let closing = UIApplication.didEnterBackgroundNotification
    #endif
    private static let stepLength = 2_000
    /// The time that one layout step may take. Tests shorten it to check what a step must reach.
    static var layoutBudget = Duration.milliseconds(8)
    /// The lighter budget for idle background layout after scrolling settles.
    static var deferredLayoutBudget = Duration.milliseconds(3)
    private static let deferredStepDelay = Duration.milliseconds(16)
    /// The web reader reports its position this long after the last scroll event.
    private static let reportDelay = Duration.milliseconds(250)

    private weak var host: (any NativeReaderNavigating)?
    private var store: (any NativeReaderPositionStore)?
    private weak var header: (any NativeReaderPositionDelegate)?
    private var headings: [ReadingHeading] = []
    private var awaitsSaved = true
    /// The saved ratio that the reader has not shown yet.
    private var restoring: Double?
    private var pendingHeading: Int?
    /// The heading that the last jump selected, and where the jump left the reader. A jump near the end of
    /// the article cannot put its heading at the top, so the selection stays current until the reader moves.
    private var jumped: (id: Int, documentOffset: CGFloat)?
    /// The line that the reader keeps at the top. It is `nil` at the top of the article.
    private var topLine: NativeReaderTextAnchor?
    private var topLineIsPlaced = true
    private var topLineIsStale = false
    /// The UTF-16 length of the article text that is laid out from its start.
    private var laidOut = 0
    private var width: CGFloat = 0
    private var offset: CGFloat = 0
    private var isMoving = false
    private var stepIsScheduled = false
    private var reportTimer: Task<Void, Never>?
    private var reportsWhenLaidOut = false
    private var lastHeaderState: (offset: CGFloat, height: CGFloat, viewport: CGFloat)?

    private var isHidden: Bool { awaitsSaved || restoring != nil || !topLineIsPlaced }
    private var needsImmediateLayout: Bool {
        pendingHeading != nil || (restoring ?? 0) > 0 || !topLineIsPlaced
    }
    private var canRunDeferredLayout: Bool {
        reportsWhenLaidOut && reportTimer == nil && host?.isUserScrolling != true
    }
    private var needsFullLayout: Bool {
        needsImmediateLayout || canRunDeferredLayout
    }

    func attach(_ host: any NativeReaderNavigating) {
        self.host = host
        host.isArticleHidden = isHidden
    }

    /// Reads the saved position of the document. The article stays hidden until it is known.
    public func open(_ store: any NativeReaderPositionStore, header: any NativeReaderPositionDelegate) async {
        self.store = store
        self.header = header
        lastHeaderState = nil
        header.setHeadings(headings)
        header.setHeadingJump { [weak self] id in
            self?.pendingHeading = id
            self?.jumped = nil
            self?.header?.setCurrentHeading(id)
            self?.step()
        }
        updateHeading()
        guard awaitsSaved else { return }
        let saved = await store.load()
        guard awaitsSaved else { return }
        awaitsSaved = false
        restoring = saved
        step()
    }

    /// Call before the article text changes, while the lines on screen are still the lines of the old text.
    /// `text` is the new text when it shows another model of the article, such as its translation.
    func textWillChange(replacingWith text: NSAttributedString? = nil) {
        updateTopLine()
        if let text, let host, let line = topLine {
            topLine = line.remapped(from: host.articleText.displayedText, to: text)
        }
    }

    /// The UTF-8 source offset of the text at the top of the reading area, or `nil` before it is shown.
    func visibleSourceOffset() -> Int? {
        guard let host, !isHidden else { return nil }
        guard let line = NativeReaderTextAnchor(topOf: host) else { return 0 }
        return host.articleText.displayedText.readerSourceOffset(from: line.offset)
    }

    /// Call after the article text changed. `edits` are the changes of an edit that kept the top line itself.
    func textChanged(by edits: [NativeReaderTextEdit]? = nil) {
        if let edits {
            topLine = topLine?.moved(by: edits)
            offset = host?.scrollOffset ?? offset
        } else {
            topLineIsPlaced = topLine == nil
        }
        layOutAgain()
        lastHeaderState = nil
        step()
    }

    /// Runs a scroll that is not the reader's, so that it neither moves the top line nor saves a position.
    func keepingPosition(_ scroll: () -> Void) {
        isMoving = true
        scroll()
        isMoving = false
    }

    /// Explicit navigation takes over even when the saved position has yet to be shown.
    func navigate(_ reveal: () -> Void) {
        pendingHeading = nil
        jumped = nil
        awaitsSaved = false
        restoring = nil
        topLineIsPlaced = true
        host?.isArticleHidden = false
        reveal()
        scrolled()
        updateTopLine()
    }

    /// Call when the scroll view may have moved.
    func scrolled() {
        // While the width differs from the laid-out width, TextKit moves the viewport, not the reader.
        guard let host, !isMoving, containerWidth(of: host) == width else { return }
        let current = host.scrollOffset
        guard current != offset else { return }
        let wasInBody = offset > 0
        offset = current
        guard !isHidden, current > 0 || wasInBody else { return }
        topLineIsStale = true
        scheduleReport()
    }

    /// Call when the size of the article view may have changed, to continue the layout.
    func advance() {
        guard let host, !stepIsScheduled, host.articleText.displayedText.length > 0 else { return }
        guard isHidden || (needsFullLayout && !isLaidOut(host)) || containerWidth(of: host) != width else { return }
        stepIsScheduled = true
        let delay: Duration = needsImmediateLayout || isHidden || containerWidth(of: host) != width
            ? .milliseconds(1) : Self.deferredStepDelay
        // The pause lets input and drawing run between steps.
        Task { [weak self] in
            try? await Task.sleep(for: delay, tolerance: .zero)
            self?.stepIsScheduled = false
            self?.step()
        }
    }

    func updateHeader() {
        guard let header, let host, !isHidden else { return }
        let scrollOffset = host.scrollOffset
        let viewport = host.readingRect.height
        let height = host.articleHeight
        if let last = lastHeaderState, last.offset == scrollOffset, last.height == height, last.viewport == viewport {
            return
        }
        lastHeaderState = (scrollOffset, height, viewport)
        header.updateScroll(scrollOffset + host.headerInset)
        guard !host.readingRect.isEmpty else { return }
        header.updateProgress(ReadingScroll(contentHeight: height, viewportHeight: viewport).progress(at: scrollOffset))
        updateHeading()
    }

    /// Saves a position that still waits for its delay, for a reader that closes.
    /// `waiting` returns after the file is written.
    public func flush(waiting: Bool = false) {
        if let host, pendingHeading != nil || (!isHidden && (reportTimer != nil || reportsWhenLaidOut)) {
            let interval = host.display?.beginReaderInterval("savePositionLayout")
            defer { interval?() }
            keepingPosition {
                layOut(host, until: nil)
                host.updateScrollRange()
            }
            place(in: host)
            report()
        }
        guard waiting else { return }
        store?.flush()

    }

    private func containerWidth(of host: any NativeReaderNavigating) -> CGFloat {
        host.articleText.textLayoutManager?.textContainer?.size.width ?? 0
    }

    private func isLaidOut(_ host: any NativeReaderNavigating) -> Bool {
        laidOut >= host.articleText.displayedText.length
    }

    private func layOutAgain() {
        laidOut = 0
        // The same line has another ratio in the new layout.
        if topLine != nil { reportsWhenLaidOut = true }
    }

    private func updateTopLine() {
        guard topLineIsStale, let host, !isHidden else { return }
        topLineIsStale = false
        topLine = host.scrollOffset > 0 ? NativeReaderTextAnchor(topOf: host) : nil
    }

    private func step() {
        guard let host, host.readingRect.height > 0, host.articleText.displayedText.length > 0 else { return }
        let width = containerWidth(of: host)
        guard width > 0 else { return }
        let interval = host.display?.beginReaderInterval(restoring == nil ? "positionLayout" : "restorePosition")
        defer { interval?() }
        if width != self.width {
            // Another width breaks every line again.
            if self.width > 0 {
                updateTopLine()
                topLineIsPlaced = topLine == nil
            }
            self.width = width
            layOutAgain()
        }
        scrolled()
        updateTopLine()
        let laidOutBefore = laidOut
        if needsFullLayout, !isLaidOut(host) {
            let budget = needsImmediateLayout ? Self.layoutBudget : Self.deferredLayoutBudget
            // TextKit moves the viewport when text above it gets its real height. `place` puts it back.
            keepingPosition {
                // Lay out at least past the top line in this step, so a text replacement such as a translation
                // revision places it at once instead of showing the estimated layout for a frame.
                let minimumEnd = topLineIsPlaced
                    ? 0
                    : min(host.articleText.displayedText.length, (topLine?.offset ?? 0) + Self.stepLength)
                layOut(host, minimumEnd: minimumEnd, until: ContinuousClock.now + budget)
                host.updateScrollRange()
            }
        }
        place(in: host, laidOutBefore: laidOutBefore)
        if needsFullLayout, !isLaidOut(host) {
            advance()
        } else if reportsWhenLaidOut, !isHidden, isLaidOut(host) {
            report()
        }
        updateHeading()
    }

    /// Lays out the article from `laidOut` until `deadline`, but at least to `minimumEnd`.
    private func layOut(
        _ host: any NativeReaderNavigating, minimumEnd: Int = 0, until deadline: ContinuousClock.Instant?
    ) {
        let article = host.articleText
        let length = article.displayedText.length
        guard let layout = article.textLayoutManager else { return }
        while laidOut < length {
            let end = min(length, laidOut + Self.stepLength)
            if let range = article.textRange(NSRange(location: laidOut, length: end - laidOut)) {
                layout.ensureLayout(for: range)
            }
            laidOut = end
            if laidOut >= minimumEnd, let deadline, ContinuousClock.now >= deadline { break }
        }
    }

    private func place(in host: any NativeReaderNavigating, laidOutBefore: Int = 0) {
        if let pendingHeading, isLaidOut(host) {
            navigate { host.navigation.showHeading(pendingHeading) }
            jumped = (pendingHeading, host.scrollOffset + host.headerInset)
            updateHeading()
            return
        }
        if let ratio = restoring {
            if !awaitsSaved, ratio == 0 || isLaidOut(host) {
                restoring = nil
                move(host, to: ratio == 0 ? -host.headerInset : host.scroll.offset(at: ratio))
                topLine = host.scrollOffset > 0 ? NativeReaderTextAnchor(topOf: host) : nil
                topLineIsPlaced = true
            }
        } else if let topLine {
            let isReached = laidOut > topLine.offset || isLaidOut(host)
            let laidOutAboveTopLine = laidOutBefore <= topLine.offset
            if (!topLineIsPlaced && isReached) || (topLineIsPlaced && laidOutAboveTopLine),
               let top = topLine.position(after: [], in: host.articleText) {
                move(host, to: top + host.articleText.textOrigin.y)
            }
            if isReached { topLineIsPlaced = true }
        }
        if host.isArticleHidden != isHidden {
            host.isArticleHidden = isHidden
            lastHeaderState = nil
        }
    }

    private func move(_ host: any NativeReaderNavigating, to top: CGFloat) {
        if abs(top - host.scrollOffset) >= 0.5 {
            keepingPosition { host.scrollArticle(to: top) }
        }
        offset = host.scrollOffset
    }

    private func scheduleReport() {
        reportTimer?.cancel()
        reportTimer = Task { [weak self] in
            try? await Task.sleep(for: Self.reportDelay)
            guard !Task.isCancelled, let self, let host = self.host else { return }
            self.reportTimer = nil
            if host.isUserScrolling {
                self.scheduleReport()
                return
            }
            self.updateTopLine()
            if self.isLaidOut(host) {
                self.report()
            } else {
                self.reportsWhenLaidOut = true
                self.advance()
            }
        }
    }

    /// Saves the position with the call of the web reader.
    private func report() {
        reportTimer?.cancel()
        reportTimer = nil
        reportsWhenLaidOut = false
        guard let host, let store else { return }
        let position = host.scroll.position(at: host.scrollOffset)
        store.save(position)
    }
}

extension NativeReaderPosition {
    /// Gives the contents the headings of the article. The titles then show the section at the top.
    public func show(headings: [ReadingHeading]) {
        self.headings = headings
        lastHeaderState = nil
        header?.setHeadings(headings)
        updateHeading()
    }

    /// Reports the section at the top of the reading area to the contents, which show it in the titles.
    /// A jump that waits for the layout has reported its heading already.
    func updateHeading() {
        guard let header, let host, !isHidden, pendingHeading == nil, !host.readingRect.isEmpty else { return }
        guard !headings.isEmpty else { return }
        if let jumped {
            // The header can grow to show the selected section while the document stays at the top.
            if abs(host.scrollOffset + host.headerInset - jumped.documentOffset) < 1.5 {
                header.setCurrentHeading(jumped.id)
                return
            }
            self.jumped = nil
        }
        let scroll = host.scroll
        let atEnd = scroll.range > 0 && isLaidOut(host) && host.scrollOffset >= scroll.range - 1
        header.setCurrentHeading(host.navigation.currentHeading(atEnd: atEnd))
    }
}
