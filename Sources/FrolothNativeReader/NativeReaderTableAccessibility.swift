import FrolothMarkdown

#if os(iOS)
import UIKit

final class NativeReaderTableAccessibility: NativeReaderAccessibleElement, UIAccessibilityContainerDataTable {
    fileprivate let grid: NativeReaderTableLayout
    private let translation: NativeReaderTranslation?
    private lazy var cells = grid.cells.map {
        NativeReaderTableCellElement(container: self, cell: $0, language: translation?.language(of: $0.text))
    }

    /// `translation` is the translation that the reader shows. It gives the language of each text.
    init(
        view: NativeReaderText, run: NativeReaderAccessibleRun, grid: NativeReaderTableLayout,
        translation: NativeReaderTranslation? = nil
    ) {
        self.grid = grid
        self.translation = translation
        super.init(view: view, run: run, language: translation?.language(of: grid.caption))
        let caption = NativeReaderAccessibleRun.spokenText(
            in: grid.caption, range: NSRange(location: 0, length: grid.caption.length)
        )
        if !caption.isEmpty { accessibilityLabel = caption }
        isAccessibilityElement = false
        accessibilityContainerType = .dataTable
    }

    override var accessibilityElements: [Any]? {
        get { cells }
        set {}
    }
    func accessibilityHeaderElements(forColumn column: Int) -> [any UIAccessibilityContainerDataTableCell]? {
        grid.headers(on: .column, at: column).map { cells[$0] }
    }

    func accessibilityHeaderElements(forRow row: Int) -> [any UIAccessibilityContainerDataTableCell]? {
        grid.headers(on: .row, at: row).map { cells[$0] }
    }

    func accessibilityRowCount() -> Int { grid.rowCount }
    func accessibilityColumnCount() -> Int { grid.columnCount }
    func accessibilityDataTableCellElement(
        forRow row: Int, column: Int
    ) -> (any UIAccessibilityContainerDataTableCell)? {
        grid.cellIndex(row: row, column: column).map { cells[$0] }
    }

    func frame(of cell: CGRect) -> CGRect {
        let table = accessibilityFrameInContainerSpace
        return cell.offsetBy(dx: table.minX - overlayOffset, dy: table.minY)
    }

    func reveal(_ cell: CGRect) {
        guard let host = view as? NativeReaderHost else { return }
        let frame = frame(of: cell)
        let verticalTarget = CGRect(x: host.bounds.midX, y: frame.minY, width: 1, height: frame.height)
        host.scrollRectToVisible(verticalTarget, animated: false)
        host.overlay(at: run.range.location)?.scrollRectToVisible(cell, animated: false)
    }
}

private final class NativeReaderTableCellElement: UIAccessibilityElement, UIAccessibilityContainerDataTableCell {
    private let cell: NativeReaderTableLayout.Cell
    private let baseTraits: UIAccessibilityTraits
    private let linkActions: [UIAccessibilityCustomAction]

    init(container: NativeReaderTableAccessibility, cell: NativeReaderTableLayout.Cell, language: String?) {
        self.cell = cell
        baseTraits = cell.headerAxis != nil ? [.staticText, .header] : .staticText
        let runs = NativeReaderAccessibleRun.runs(in: cell.text, resources: container.grid.resources)
        linkActions = runs.compactMap { run -> UIAccessibilityCustomAction? in
            guard run.link != nil else { return nil }
            return UIAccessibilityCustomAction(name: run.label) { [weak container] _ in
                guard let view = container?.view else { return false }
                return run.activate(in: view)
            }
        }
        super.init(accessibilityContainer: container)
        accessibilityLabel = NativeReaderAccessibleRun.spokenText(
            in: cell.text, range: NSRange(location: 0, length: cell.text.length)
        )
        accessibilityLanguage = language
    }

    private var table: NativeReaderTableAccessibility? { accessibilityContainer as? NativeReaderTableAccessibility }
    private var selection: NativeReaderTableSelection? { table?.view?.reader?.tables }
    private var position: NativeReaderTableSelection.Cell {
        .init(row: cell.rows.lowerBound, column: cell.columns.lowerBound)
    }

    override var accessibilityTraits: UIAccessibilityTraits {
        get {
            guard let source = table?.grid.source, selection?.contains(position, in: source) == true else {
                return baseTraits
            }
            return baseTraits.union(.selected)
        }
        set {}
    }

    /// The links of the cell, then the actions that select cells, extend the selection and copy it.
    override var accessibilityCustomActions: [UIAccessibilityCustomAction]? {
        get { linkActions + selectionActions }
        set {}
    }

    private var selectionActions: [UIAccessibilityCustomAction] {
        guard let grid = table?.grid, let selection else { return [] }
        let source = grid.source
        let position = position
        var actions: [UIAccessibilityCustomAction] = []
        if selection.hasCells(in: source) {
            actions.append(UIAccessibilityCustomAction(name: grid.resources.text("Extend Selection to Here")) { _ in
                selection.extend(table: source, to: position, in: grid)
                return true
            })
        } else {
            actions.append(UIAccessibilityCustomAction(name: grid.resources.text("Select Cells")) { _ in
                selection.beginCells(table: source, at: position, in: grid)
                return true
            })
        }
        actions.append(UIAccessibilityCustomAction(name: grid.resources.text("Select Table")) { _ in
            selection.selectTable(source)
            return true
        })
        if selection.current?.table == source {
            actions.append(UIAccessibilityCustomAction(name: grid.resources.text("Copy Selection")) { _ in
                selection.copyCurrent()
            })
        }
        // Copy Source and Copy Image take the whole table, from any cell.
        let whole = NativeReaderCopyItem(range: source, imageKind: .table)
        actions += whole.commands { [weak table] in table?.view?.reader }.map(\.accessibilityAction)
        return actions
    }

    override var accessibilityFrame: CGRect {
        get {
            guard let table = accessibilityContainer as? NativeReaderTableAccessibility,
                  let view = table.view else { return .zero }
            return UIAccessibility.convertToScreenCoordinates(table.frame(of: cell.frame), in: view)
        }
        set {}
    }

    override func accessibilityElementDidBecomeFocused() {
        (accessibilityContainer as? NativeReaderTableAccessibility)?.reveal(cell.frame)
    }

    override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        (accessibilityContainer as? NativeReaderTableAccessibility)?.accessibilityScroll(direction) ?? false
    }

    func accessibilityRowRange() -> NSRange { NSRange(cell.rows) }
    func accessibilityColumnRange() -> NSRange { NSRange(cell.columns) }
}
#endif
