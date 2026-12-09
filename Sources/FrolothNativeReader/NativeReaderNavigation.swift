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

/// The view that holds the article and its overlays.
@MainActor
protocol NativeReaderNavigating: AnyObject {
    var navigation: NativeReaderNavigation { get }
    var display: (any NativeReaderDisplay)? { get }
    var articleText: NativeReaderText { get }
    var headerInset: CGFloat { get }
    /// The part of the article that shows below the bars, in the coordinates of the article text.
    var readingRect: CGRect { get }
    /// Scrolls the article so that `top` is the first line below the bars.
    func scrollArticle(to top: CGFloat)
    /// Places the overlays now and gives the one at a position of the article text.
    func overlay(at offset: Int) -> NativeReaderOverlayScrollView?
    /// The height of the article with its top and bottom spacing, as the scroll view measures it.
    var articleHeight: CGFloat { get }
    /// Hides the article and its overlays while the reader places a position.
    var isArticleHidden: Bool { get set }
    /// Makes the scroll range follow text that was laid out outside the viewport.
    func updateScrollRange()
    /// Whether the reader is currently tracking a touch/gesture or decelerating.
    var isUserScrolling: Bool { get }
}

extension NativeReaderNavigating {
    var isUserScrolling: Bool { false }
}

/// Link activation, footnote scrolling and keyboard focus for the article and the text of its overlays.
@MainActor
final class NativeReaderNavigation {
    private enum Alignment { case top, visible, center, heading }

    /// A run of the article, or a run of overlay text with the article position of its slot.
    struct Target {
        let offset: Int
        let text: NSAttributedString?
        var range: NSRange
        let value: NSObject
        let url: URL?
        let original: Bool
    }

    weak var host: (any NativeReaderNavigating)?
    var actions: NativeReaderActions?
    /// The translation of the installed text, or `nil` while the reader shows the original.
    var translation: NativeReaderTranslation?
    private var links: [Target]?
    private var headingTargets: [(id: Int, target: Target)]?
    private var focus: Int?
    private weak var focusView: NativeReaderText?
    #if os(iOS)
    private(set) lazy var tables = NativeReaderTableSelection(navigation: self)
    #endif

    /// Call when the article text changes.
    func reset() {
        #if os(iOS)
        tables.clear()
        #endif
        clearFocus()
        links = nil
        headingTargets = nil
    }

    func activate(_ url: URL, original: Bool) {
        if let anchor = NativeReaderLink.anchor(of: url) {
            guard let host, let target = Self.targets(.readerAnchor, in: host.articleText.displayedText)
                .first(where: { $0.value as? String == anchor }) else { return }
            reveal(target, alignment: .top)
            actions?.log("reader.footnote result=ok")
        } else if NativeReaderLink.accepts(url) {
            actions?.open(url, original)
        }
    }

    func clearFocus() {
        #if os(macOS)
        focusView?.showFocus(nil)
        #endif
        focusView = nil
        focus = nil
    }

    /// Moves the focus to the next or previous link. It returns `false` after the last link in that direction.
    func moveFocus(forward: Bool) -> Bool {
        guard let host else { return false }
        let links = self.links ?? Self.targets(.link, in: host.articleText.displayedText)
        self.links = links
        var next = focus.map { forward ? $0 + 1 : $0 - 1 }
        if next == nil {
            let visible = visibleOffsets(in: host.articleText)
            next = forward ? links.firstIndex { $0.offset >= visible.lowerBound }
                : links.lastIndex { $0.offset < visible.upperBound }
        }
        clearFocus()
        guard let next, links.indices.contains(next) else { return false }
        focus = next
        focusView = reveal(links[next], alignment: .visible)
        #if os(macOS)
        focusView?.showFocus(links[next].range)
        #endif
        return true
    }

    func activateFocus() -> Bool {
        guard let focus, let link = links?[focus], let url = link.url else { return false }
        activate(url, original: link.original)
        return true
    }

    private func visibleOffsets(in article: NativeReaderText) -> Range<Int> {
        guard let layout = article.textLayoutManager, let content = layout.textContentManager,
              let viewport = layout.textViewportLayoutController.viewportRange else { return 0..<Int.max }
        let lower = content.offset(from: layout.documentRange.location, to: viewport.location)
        return lower..<max(lower, content.offset(from: layout.documentRange.location, to: viewport.endLocation))
    }

    private func headings(in article: NSAttributedString) -> [(id: Int, target: Target)] {
        if let headingTargets { return headingTargets }
        let result = Self.targets(.readerHeading, in: article).compactMap { target -> (Int, Target)? in
            let text = target.text ?? article
            guard let source = text.attribute(.readerSpeechSource, at: target.range.location,
                                              effectiveRange: nil) as? NSValue else { return nil }
            return (source.rangeValue.location, target)
        }
        headingTargets = result
        return result
    }

    /// The heading of the section at the top of the reading area. It is `nil` above the first heading.
    /// At the end of the scroll range, the section that shows last is the current one, because a short last
    /// section cannot reach the top line.
    func currentHeading(atEnd: Bool = false) -> Int? {
        guard let host, host.scrollOffset + (actions?.headingInset ?? 0) + 1 >= host.articleText.textOrigin.y
        else { return nil }
        let headings = headings(in: host.articleText.displayedText)
        if atEnd { return headings.last?.id }
        let inset = (actions?.headingInset ?? 0) + 1
        guard let line = NativeReaderTextAnchor(topOf: host, inset: inset) else { return nil }
        return headings.last { $0.target.offset <= line.offset }?.id
    }

    func showHeading(_ id: Int) {
        guard let host, let match = headings(in: host.articleText.displayedText).first(where: { $0.id == id })
        else { return }
        reveal(match.target, alignment: .heading)
    }

    func revealSpeech(_ range: NSRange) {
        reveal(Target(offset: range.location, text: nil, range: range, value: NSNull(), url: nil, original: false),
               alignment: .center)
    }

    /// Scrolls a target into view and gives the text view that shows it.
    @discardableResult
    private func reveal(_ target: Target, alignment: Alignment) -> NativeReaderText? {
        guard let host else { return nil }
        let article = host.articleText
        let inArticle = target.text == nil ? target.range : NSRange(location: target.offset, length: 1)
        #if os(iOS)
        // The scroll range of the text view is an estimate until the text before the target is laid out.
        article.layOut(through: inArticle)
        #endif
        // Positions far from the viewport are estimates until their text is laid out, so place the target twice.
        for _ in 0..<2 {
            guard let frame = article.frame(of: inArticle) else { return nil }
            scroll(to: frame, alignment: alignment, in: host)
        }
        guard let text = target.text else { return article }
        guard let overlay = host.overlay(at: target.offset), let view = overlay.readerText(showing: text),
              let frame = view.frame(of: target.range) else { return nil }
        overlay.reveal(frame, in: view)
        scroll(to: view.convert(frame, to: article), alignment: alignment, in: host)
        return view
    }

    private func scroll(to frame: CGRect, alignment: Alignment, in host: any NativeReaderNavigating) {
        let margin: CGFloat = 12
        let visible = host.readingRect.insetBy(dx: 0, dy: margin)
        if alignment == .heading {
            host.scrollArticle(to: frame.minY - (actions?.headingInset ?? 0))
        } else if alignment == .center, frame.height < visible.height {
            host.scrollArticle(to: frame.midY - host.readingRect.height / 2)
        } else if alignment != .visible || frame.minY < visible.minY || frame.maxY > visible.maxY {
            host.scrollArticle(to: frame.minY - margin)
        }
    }

    /// The runs that carry `key`, in reading order. The text of a table or a code block follows its slot.
    static func targets(_ key: NSAttributedString.Key, in article: NSAttributedString) -> [Target] {
        var result: [Target] = []
        func scan(_ text: NSAttributedString, slot: Int?) {
            text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { values, range, _ in
                if let value = values[key] as? NSObject {
                    if let last = result.indices.last, result[last].text === (slot == nil ? nil : text),
                       NSMaxRange(result[last].range) == range.location, result[last].value.isEqual(value) {
                        result[last].range.length += range.length
                    } else {
                        result.append(Target(offset: slot ?? range.location, text: slot == nil ? nil : text,
                                             range: range, value: value, url: values[.link] as? URL,
                                             original: values[.readerOriginal] != nil))
                    }
                }
                if let nested = values[.attachment] as? NativeReaderOverlaySlot {
                    for inner in nested.overlay.texts { scan(inner, slot: slot ?? range.location) }
                }
            }
        }
        scan(article, slot: nil)
        return result
    }
}

extension NativeReaderOverlay {
    /// The texts that the overlay shows, in reading order.
    var texts: [NSAttributedString] {
        switch content {
        case let .code(code): [code.display]
        case let .table(table): [table.caption] + table.cells.map(\.text)
        case .image, .mermaid, .math: []
        }
    }
}

extension NativeReaderPlatformView {
    func readerText(showing content: NSAttributedString) -> NativeReaderText? {
        func find(in view: NativeReaderPlatformView) -> NativeReaderText? {
            if let text = view as? NativeReaderText, text.content === content { return text }
            #if os(iOS)
            // A table creates the text of a cell far from the viewport only when it is asked for.
            (view as? NativeReaderTableView)?.mountCell(showing: content)
            #endif
            return view.subviews.lazy.compactMap(find).first
        }
        return find(in: self)
    }
}

extension NativeReaderOverlayScrollView {
    /// Scrolls sideways until a frame of one of the texts shows.
    func reveal(_ frame: CGRect, in text: NativeReaderText) {
        #if os(macOS)
        guard let document = documentView else { return }
        let target = text.convert(frame, to: document)
        let width = document.frame.width
        #else
        let target = text.convert(frame, to: self)
        let width = contentSize.width
        #endif
        guard target.minX < horizontalOffset || target.maxX > horizontalOffset + bounds.width else { return }
        horizontalOffset = min(max(0, target.minX - 12), max(0, width - bounds.width))
    }
}
