import FrolothMarkdown

#if os(macOS)
import AppKit

final class NativeReaderTableView: NativeReaderCanvas {
    private let grid: NativeReaderTableLayout
    private var cells: [NativeReaderPlatformView] = []

    init(layout: NativeReaderTableLayout) {
        grid = layout
        super.init(frame: CGRect(origin: .zero, size: layout.size))
    }

    required init?(coder: NSCoder) { nil }

    func addCell(_ cell: NativeReaderTableLayout.Cell, view: NativeReaderPlatformView) {
        // The cell elements below need the text views, so the Mac table creates every cell at once.
        NativeReaderTableLayout.mountText(of: cell, in: view)
        let label = NativeReaderAccessibleRun.spokenText(
            in: cell.text, range: NSRange(location: 0, length: cell.text.length)
        )
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.cell)
        view.setAccessibilityLabel(label)
        view.setAccessibilityRowIndexRange(NSRange(cell.rows))
        view.setAccessibilityColumnIndexRange(NSRange(cell.columns))
        if let text = view.readerText(showing: cell.text) {
            let runs = NativeReaderAccessibleRun.runs(in: cell.text, resources: grid.resources)
            let images = runs.compactMap { run -> Any? in
                guard case .image(.some) = run.kind else { return nil }
                let element = NativeReaderAccessibleElement(view: text, run: run)
                element.setAccessibilityParent(view)
                return element
            }
            if !images.isEmpty { view.setAccessibilityChildren((view.accessibilityChildren() ?? []) + images) }
        }
        cells.append(view)
    }

    func finishAccessibility() {
        let label = NativeReaderAccessibleRun.spokenText(
            in: grid.caption, range: NSRange(location: 0, length: grid.caption.length)
        )
        let name = label.isEmpty ? grid.resources.text("Table") : label
        setAccessibilityElement(true)
        setAccessibilityRole(.table)
        setAccessibilityEnabled(true)
        setAccessibilityLabel(name)
        setAccessibilityRowCount(grid.rowCount)
        setAccessibilityColumnCount(grid.columnCount)
        var cellsByRow: [Int: [NativeReaderPlatformView]] = [:]
        for (cell, view) in zip(grid.cells, cells) {
            cellsByRow[cell.rows.lowerBound, default: []].append(view)
        }
        let rows = (0..<grid.rowCount).map { index in
            let children = cellsByRow[index, default: []]
            let frame = children.reduce(CGRect.null) { $0.union($1.frame) }
            let row = element(role: .row, index: index, frame: frame.isNull ? .zero : frame)
            for child in children { child.setAccessibilityParent(row) }
            row.setAccessibilityChildren(children)
            row.setAccessibilityRowHeaderUIElements(grid.headers(on: .row, at: index).map { cells[$0] })
            return row
        }
        setAccessibilityColumnHeaderUIElements(grid.headers(on: .column).map { cells[$0] })
        setAccessibilityRowHeaderUIElements(grid.headers(on: .row).map { cells[$0] })
        setAccessibilityRows(rows)
        setAccessibilityChildren(rows)
        setAccessibilityColumns((0..<grid.columnCount).map { index in
            let column = element(role: .column, index: index, frame: bounds)
            let headers = grid.headers(on: .column, at: index).map { cells[$0] }
            column.setAccessibilityHeader(headers.first)
            return column
        })
    }

    /// The Mac table creates every cell when it is made.
    func mountCells(near viewport: CGRect?) {}

    override func accessibilityCell(forColumn column: Int, row: Int) -> Any? {
        grid.cellIndex(row: row, column: column).map { cells[$0] }
    }

    /// The language of the caption, or of the cell at `index`, while the reader shows a translation.
    /// The reader makes the table before it mounts it, so the table finds the translation when VoiceOver asks.
    fileprivate func language(ofCell index: Int? = nil) -> String? {
        guard let translation = reader?.translation else { return nil }
        guard let index else { return translation.language(of: grid.caption) }
        return grid.cells.indices.contains(index) ? translation.language(of: grid.cells[index].text) : nil
    }

    // AppKit has no protocol method for the language of an element. The table answers the language attribute
    // through the older method. The deprecation mark keeps the call to super quiet.
    @available(macOS, deprecated: 10.10)
    nonisolated override func accessibilityAttributeValue(_ attribute: NSAccessibility.Attribute) -> Any? {
        if attribute == .languageAttribute, let code = MainActor.assumeIsolated({ language() }) { return code }
        return super.accessibilityAttributeValue(attribute)
    }

    private func element(role: NSAccessibility.Role, index: Int, frame: CGRect) -> NSAccessibilityElement {
        let element = NSAccessibilityElement()
        element.setAccessibilityElement(true)
        element.setAccessibilityParent(self)
        element.setAccessibilityRole(role)
        element.setAccessibilityIndex(index)
        element.setAccessibilityFrameInParentSpace(frame)
        return element
    }
}

extension NativeReaderTableCellView {
    /// Gives the language of the cell text as `NativeReaderTableView` gives the language of its caption.
    @available(macOS, deprecated: 10.10)
    nonisolated override func accessibilityAttributeValue(_ attribute: NSAccessibility.Attribute) -> Any? {
        if attribute == .languageAttribute,
           let code = MainActor.assumeIsolated({ (superview as? NativeReaderTableView)?.language(ofCell: index) }) {
            return code
        }
        return super.accessibilityAttributeValue(attribute)
    }
}
#endif
