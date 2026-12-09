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

struct NativeReaderFlow {
    var indent: CGFloat = 0
    var quoteDepth = 0
    var compact = false
    var fixedTypography = false
    var header = false
    var alignment: NSTextAlignment = .natural
    var width: CGFloat?
    var imageWidth: CGFloat?
}

extension NSAttributedString.Key {
    static let readerFixedTypography = NSAttributedString.Key("NativeReaderFixedTypography")
    /// The UTF-8 source range of a run as an `NSValue` range (ADR-0001 decision 7).
    static let readerSource = NSAttributedString.Key("NativeReaderSource")
    /// The name that a footnote link scrolls to.
    static let readerAnchor = NSAttributedString.Key("NativeReaderAnchor")
    /// Marks the link to the original page. It always opens in the browser.
    static let readerOriginal = NSAttributedString.Key("NativeReaderOriginal")
}

/// Footnote links stay inside the reader. They use a scheme that no app opens.
enum NativeReaderLink {
    private static let anchorScheme = "x-frolothreader-anchor"

    static func accepts(_ url: URL) -> Bool {
        ["http", "https"].contains(url.scheme?.lowercased() ?? "") && url.host()?.isEmpty == false
    }

    static func url(anchor: String) -> URL? {
        var components = URLComponents()
        components.scheme = anchorScheme
        components.path = anchor
        return components.url
    }

    static func anchor(of url: URL) -> String? {
        guard url.scheme == anchorScheme else { return nil }
        return URLComponents(url: url, resolvingAgainstBaseURL: false)?.path
    }
}

extension NativeReaderOverlayScrollView {
    func installImageLinkGesture() {
        guard imageLink != nil else { return }
        #if os(macOS)
        addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(activateImageLink)))
        #else
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(activateImageLink)))
        #endif
    }

    @objc private func activateImageLink() {
        guard let imageLink else { return }
        reader?.activate(imageLink, original: false)
    }
}

/// What the reader needs from the document and the app to copy Markdown and to open links.
public struct NativeReaderActions {
    let blocks: ReadingBlocks
    let resources: NativeReaderResources
    let headingInset: CGFloat
    let copy: @MainActor (NativeReaderCopyRequest) -> Void
    let logRender: @Sendable (String, ContinuousClock.Instant) -> Void
    let log: (String) -> Void
    let open: (URL, Bool) -> Void

    public init(
        blocks: ReadingBlocks, resources: NativeReaderResources = .standard, headingInset: CGFloat = 0,
        copy: @escaping @MainActor (NativeReaderCopyRequest) -> Void,
        logRender: @escaping @Sendable (String, ContinuousClock.Instant) -> Void = { _, _ in },
        log: @escaping (String) -> Void = { _ in }, open: @escaping (URL, Bool) -> Void
    ) {
        self.blocks = blocks
        self.resources = resources
        self.headingInset = headingInset
        self.copy = copy
        self.logRender = logRender
        self.log = log
        self.open = open
    }
}

public enum NativeReaderCopyRequest {
    /// Markdown of the selection. The host wraps it as a quote and writes it as plain text and Markdown.
    case quote(String)
    /// The original source of an item. The host writes it as plain text.
    case source(String)
    /// The text on screen while the reader shows a translation. The host writes it as plain text only.
    case plainText(String)
    case imageFile(NativeReaderImageFile)
    case rendered(String, NativeReaderBitmap.Kind)
}

extension NativeReaderRenderer {
    /// A footnote is the target of its references. It ends with one return link for each reference.
    func appendFootnote(_ footnote: ReadingFootnote, into result: NSMutableAttributedString, flow: Flow) {
        let start = result.length
        appendItem(footnote.blocks, marker: "\(footnote.number).", into: result, flow: flow)
        guard result.length > start else { return }
        result.addAttribute(.readerAnchor, value: footnote.anchor, range: NSRange(location: start, length: 1))
        let returns = NSMutableAttributedString()
        for (index, anchor) in footnote.backReferences.enumerated() {
            var style = InlineStyle(link: true)
            style.url = NativeReaderLink.url(anchor: anchor)
            returns.append(NSAttributedString(string: " ", attributes: attributes(InlineStyle())))
            // The variation selector keeps the arrow a text glyph on iPhone.
            returns.append(NSAttributedString(string: "↩\u{FE0E}", attributes: attributes(style)))
            if index > 0 {
                style.baseline = 0.35
                style.scale = 0.75
                returns.append(NSAttributedString(string: "\(index + 1)", attributes: attributes(style)))
            }
        }
        let end = result.length - 1
        if let style = result.attribute(.paragraphStyle, at: end, effectiveRange: nil) {
            returns.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: returns.length))
        }
        result.insert(returns, at: end)
    }
}

extension NSAttributedString {
    /// The recorded position of one end of a selected range. Text without a source, such as a list marker,
    /// is skipped toward the inside of the range.
    func readerEdge(of range: NSRange, isEnd: Bool) -> ReadingSelectionEdge? {
        var edge: ReadingSelectionEdge?
        enumerateAttribute(.readerSource, in: range, options: isEnd ? [.reverse] : []) { value, run, stop in
            guard let source = (value as? NSValue)?.rangeValue else { return }
            var whole = NSRange()
            _ = attribute(.readerSource, at: run.location, longestEffectiveRange: &whole,
                          in: NSRange(location: 0, length: length))
            edge = ReadingSelectionEdge(
                source: source.location..<NSMaxRange(source), text: attributedSubstring(from: whole).string,
                offset: (isEnd ? NSMaxRange(run) : run.location) - whole.location
            )
            stop.pointee = true
        }
        return edge
    }
}

@MainActor
enum NativeReaderCopy {
    /// Puts the Markdown of the selection on the pasteboard, as plain text and as Markdown. A translation puts
    /// the text on screen as plain text only. It returns `false` when the original has nothing to copy.
    static func copy(from view: NativeReaderText) -> Bool {
        let range = view.selection
        guard range.length > 0, let reader = view.reader, let actions = reader.actions else { return false }
        let text = view.displayedText
        if reader.translation != nil {
            let visible = NativeReaderAccessibleRun.visibleText(in: text, range: range, blocks: actions.blocks)
            // A selection without text, such as one image, copies nothing. The text view must not copy it as rich text.
            if !visible.isEmpty { actions.copy(.plainText(visible)) }
            return true
        }
        guard let start = text.readerEdge(of: range, isEnd: false),
              let end = text.readerEdge(of: range, isEnd: true) else { return false }
        let markdown = actions.blocks.markdown(from: start, to: end)
        guard !markdown.isEmpty else { return false }
        actions.copy(.quote(markdown))
        return true
    }
}

#if os(iOS)
/// The table cells or the table that the reader marks for copy on iPhone.
///
/// A cell is named by its row and column in the table, so cells with the same text stay apart.
/// A table is named by its UTF-8 source range. The state lives here, and not in the table view,
/// because the reader unmounts the view of a table that scrolls out of sight.
@MainActor
final class NativeReaderTableSelection {
    struct Cell: Equatable {
        let row: Int
        let column: Int
    }

    struct Current: Equatable {
        let table: Range<Int>
        var anchor: Cell
        var head: Cell
        /// The whole table is selected, as the article text selects its slot.
        var isWholeTable: Bool
        /// The rectangle that the cells of the anchor and the head mark. It holds every merged cell that it touches.
        var cells: ReadingTableCellRange
    }

    enum State: Equatable {
        case none
        case cells(ReadingTableCellRange)
        /// `isActive` is `true` for a table that the user selected. The table also shows as selected
        /// when a longer selection of the article passes it, and then it has no menu of its own.
        case table(isActive: Bool)
    }

    private struct WeakView {
        weak var view: NativeReaderTableView?
    }

    private(set) var current: Current?
    private var covered: Set<Range<Int>> = []
    private var views: [Range<Int>: WeakView] = [:]
    private weak var navigation: NativeReaderNavigation?
    private var resources: NativeReaderResources { navigation?.actions?.resources ?? .standard }

    init(navigation: NativeReaderNavigation) {
        self.navigation = navigation
    }

    func attach(_ view: NativeReaderTableView, table: Range<Int>) {
        views[table] = WeakView(view: view)
    }

    func state(for table: Range<Int>) -> State {
        if let current, current.table == table {
            return current.isWholeTable ? .table(isActive: true) : .cells(current.cells)
        }
        return covered.contains(table) ? .table(isActive: false) : .none
    }

    func contains(_ cell: Cell, in table: Range<Int>) -> Bool {
        switch state(for: table) {
        case .none: false
        case .table: true
        case let .cells(range): range.rows.contains(cell.row) && range.columns.contains(cell.column)
        }
    }

    func hasCells(in table: Range<Int>) -> Bool {
        if case .cells = state(for: table) { return true }
        return false
    }

    // MARK: - Changes

    /// Starts a range of cells at one cell. Tapping another cell then extends it.
    func beginCells(table: Range<Int>, at cell: Cell, in layout: NativeReaderTableLayout) {
        let previous = tablesShown
        current = Current(table: table, anchor: cell, head: cell, isWholeTable: false,
                          cells: layout.range(from: cell, to: cell))
        collapseArticleSelection()
        refresh(previous.union([table]))
        announceCells()
    }

    func extend(table: Range<Int>, to cell: Cell, in layout: NativeReaderTableLayout) {
        guard var range = current, range.table == table, !range.isWholeTable else { return }
        range.head = cell
        range.cells = layout.range(from: range.anchor, to: cell)
        current = range
        refresh([table])
        announceCells()
    }

    /// Selects the whole table. The slot of the table in the article text takes the selection,
    /// so the system copy command puts the original table source on the pasteboard.
    func selectTable(_ table: Range<Int>) {
        let previous = tablesShown
        let origin = Cell(row: 0, column: 0)
        current = Current(table: table, anchor: origin, head: origin, isWholeTable: true,
                          cells: ReadingTableCellRange(rows: 0...0, columns: 0...0))
        covered = [table]
        if let article = navigation?.host?.articleText, let slot = Self.slot(of: table, in: article) {
            article.becomeFirstResponder()
            article.selectedRange = slot
        }
        refresh(previous.union([table]))
        UIAccessibility.post(notification: .announcement, argument: resources.text("Table selected"))
    }

    func clear() {
        guard current != nil else { return }
        let previous = tablesShown
        let wasWhole = current?.isWholeTable == true
        current = nil
        if wasWhole { collapseArticleSelection() }
        refresh(previous)
    }

    /// Puts the Markdown of the selection on the pasteboard and ends it.
    /// A translation puts the text of the cells on screen as plain text only.
    @discardableResult
    func copyCurrent() -> Bool {
        guard let current, let actions = navigation?.actions else { return false }
        if navigation?.translation != nil {
            guard let article = navigation?.host?.articleText, let slot = Self.slot(of: current.table, in: article),
                  let value = article.displayedText.attribute(.attachment, at: slot.location, effectiveRange: nil),
                  case let .table(grid) = (value as? NativeReaderOverlaySlot)?.overlay.content else { return false }
            let text = grid.visibleText(cells: current.isWholeTable ? nil : current.cells)
            guard !text.isEmpty else { return false }
            actions.copy(.plainText(text))
            clear()
            return true
        }
        let markdown = current.isWholeTable
            ? actions.blocks.tableMarkdown(table: current.table)
            : actions.blocks.tableMarkdown(table: current.table, cells: current.cells)
        guard let markdown, !markdown.isEmpty else { return false }
        actions.copy(.quote(markdown))
        clear()
        return true
    }

    // MARK: - System selection

    /// Follows the selection of the article. A selection of the slot of the selected table keeps it.
    /// Any other selection ends it, and a selection that passes tables marks them as selected.
    func articleSelectionChanged(_ article: NativeReaderText) {
        let range = article.selection
        let previous = tablesShown
        var passed: Set<Range<Int>> = []
        if range.length > 0 {
            article.displayedText.enumerateAttribute(.attachment, in: range) { value, _, _ in
                if let slot = value as? NativeReaderOverlaySlot { passed.insert(slot.sourceRange) }
            }
        }
        covered = passed
        if let current {
            let keeps = current.isWholeTable
                ? range == Self.slot(of: current.table, in: article) : range.length == 0
            if !keeps { self.current = nil }
        }
        refresh(previous.union(tablesShown))
    }

    /// A selection of text in a cell replaces the marked cells.
    func cellSelectionChanged(_ text: NativeReaderText) {
        guard text.selection.length > 0, current != nil else { return }
        clear()
    }

    // MARK: - Helpers

    private var tablesShown: Set<Range<Int>> {
        covered.union(current.map { [$0.table] } ?? [])
    }

    private func refresh(_ tables: Set<Range<Int>>) {
        for table in tables { views[table]?.view?.refreshSelection() }
    }

    private func collapseArticleSelection() {
        guard let article = navigation?.host?.articleText, article.selection.length > 0 else { return }
        article.selectedRange = NSRange(location: article.selection.location, length: 0)
    }

    private func announceCells() {
        guard let current else { return }
        let range = current.cells
        let message = resources.text("\(range.rows.count) × \(range.columns.count) cells selected")
        UIAccessibility.post(notification: .announcement, argument: message)
    }

    private static func slot(of table: Range<Int>, in article: NativeReaderText) -> NSRange? {
        var result: NSRange?
        NativeReaderOverlaySlot.enumerate(in: article.displayedText) { offset, slot in
            if slot.sourceRange == table { result = NSRange(location: offset, length: 1) }
        }
        return result
    }

    // MARK: - Menu

    /// The menu of a table that has a selection.
    func menu(for table: Range<Int>) -> UIMenu? {
        guard let current, current.table == table else { return nil }
        var actions: [UIMenuElement] = []
        if !current.isWholeTable {
            actions.append(UIAction(title: resources.text("Tap a Cell to Extend"), attributes: .disabled) { _ in })
        }
        let copyImage = UIImage(systemName: "doc.on.doc")
        actions.append(UIAction(title: resources.text("Copy"), image: copyImage) { [weak self] _ in
            self?.copyCurrent()
        })
        // Copy Source and Copy Image take the whole table, whatever cells the selection holds.
        let whole = NativeReaderCopyItem(range: table, imageKind: .table)
        actions += whole.commands { [weak self] in self?.navigation }.map(\.action)
        if !current.isWholeTable {
            let image = UIImage(systemName: "tablecells")
            actions.append(UIAction(title: resources.text("Select Table"), image: image) { [weak self] _ in
                self?.selectTable(table)
                self?.views[table]?.view?.presentMenu()
            })
        }
        let clearImage = UIImage(systemName: "xmark")
        actions.append(UIAction(title: resources.text("Clear Selection"), image: clearImage) { [weak self] _ in
            self?.clear()
        })
        return UIMenu(children: actions)
    }
}
#endif
