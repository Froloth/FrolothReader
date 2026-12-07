import FrolothMarkdown

#if os(iOS)
import UIKit

extension NativeReaderTableLayout {
    /// The cell at a point of the table.
    func cell(at point: CGPoint) -> Cell? {
        cells.first { $0.frame.contains(point) }
    }

    /// The frames of the cells that a rectangle of the grid holds. The rectangle holds every merged cell that
    /// it touches, so these are the cells that the copy has. A missing cell leaves a gap.
    func frames(of range: ReadingTableCellRange) -> [CGRect] {
        cells.filter { range.contains($0.gridRange) }.map(\.frame)
    }

    /// The rectangle that a selection from one cell to another cell marks. See `ReadingTableCellRange.resolving`.
    func range(
        from first: NativeReaderTableSelection.Cell, to second: NativeReaderTableSelection.Cell
    ) -> ReadingTableCellRange {
        .resolving(from: (first.row, first.column), to: (second.row, second.column), cells: cells.map(\.gridRange))
    }
}

extension NativeReaderTableLayout.Cell {
    /// The grid positions of the cell.
    var gridRange: ReadingTableCellRange {
        ReadingTableCellRange(rows: rows.lowerBound...(rows.upperBound - 1),
                              columns: columns.lowerBound...(columns.upperBound - 1))
    }
}

/// Marks selected cells. Cells that fill a rectangle get one outline, and cells with a gap between them
/// (a missing cell of a short row) get one outline each, so the mark shows the cells that the copy has.
final class NativeReaderTableMarker: UIView {
    private let shape = CAShapeLayer()

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isHidden = true
        accessibilityElementsHidden = true
        layer.addSublayer(shape)
    }

    required init?(coder: NSCoder) { nil }

    func hide() { isHidden = true }

    func show(frames: [CGRect], color: UIColor, outlined: Bool = true) {
        let box = frames.reduce(CGRect.null) { $0.union($1) }
        guard !box.isNull else { return hide() }
        frame = box
        let area = frames.reduce(0) { $0 + $1.width * $1.height }
        let isFilled = area >= box.width * box.height - 0.5
        let path = UIBezierPath()
        for cell in isFilled ? [box] : frames {
            path.append(UIBezierPath(roundedRect: cell.offsetBy(dx: -box.minX, dy: -box.minY).insetBy(dx: 1, dy: 1),
                                     cornerRadius: 3))
        }
        shape.frame = bounds
        shape.path = path.cgPath
        shape.fillColor = color.withAlphaComponent(0.18).cgColor
        shape.strokeColor = outlined ? color.cgColor : nil
        shape.lineWidth = 2
        isHidden = false
    }
}

extension NativeReaderText {
    /// The table and the cell of the table that show this text.
    fileprivate var tableOwner: (table: NativeReaderTableView, cell: Int)? {
        var cell: NativeReaderTableCellView?
        for view in sequence(first: self as UIView, next: \.superview) {
            if cell == nil, let box = view as? NativeReaderTableCellView { cell = box }
            if let cell, let table = view as? NativeReaderTableView { return (table, cell.index) }
        }
        return nil
    }

    /// Ends the selection of the text and its edit menu.
    func collapseSelection() {
        selectedRange = NSRange(location: selection.location, length: 0)
        resignFirstResponder()
    }
}

/// The edit menu of a cell adds Copy Source and Copy Image for the whole item and the actions that select
/// cells and the table. A code block gets the first two. The item actions follow Copy, and the table actions
/// follow them. They come before the other system actions, because a small iPhone shows four actions on a page
/// and the actions on later pages are easy to miss.
/// A change of the selection tells the reader to end or to mark a table selection.
extension NativeReaderLinkDelegate {
    func textView(
        _ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]
    ) -> UIMenu? {
        guard let text = textView as? NativeReaderText else { return nil }
        let owner = text.tableOwner
        let item = text.formulaItem(at: range) ?? text.copyOverlay?.copyItem
        guard owner != nil || item != nil else { return nil }
        let (copy, others) = Self.separatingCopy(from: suggestedActions)
        var actions: [UIMenuElement] = item.map { text.copyCommands(for: $0).map(\.action) } ?? []
        if let owner { actions += owner.table.selectionActions(for: owner.cell, from: text) }
        return UIMenu(children: copy + [UIMenu(options: .displayInline, children: actions)] + others)
    }

    /// The system Copy action, and the other suggested actions without it. When no Copy is there,
    /// all actions are the others.
    private static func separatingCopy(from elements: [UIMenuElement]) -> ([UIMenuElement], [UIMenuElement]) {
        var copy: [UIMenuElement] = []
        func isCopy(_ element: UIMenuElement) -> Bool {
            if let command = element as? UICommand {
                return command.action == #selector(UIResponderStandardEditActions.copy(_:))
            }
            return (element as? UIAction)?.identifier.rawValue.lowercased().hasSuffix("copy") == true
        }
        func others(in elements: [UIMenuElement]) -> [UIMenuElement] {
            elements.compactMap { element in
                if isCopy(element) {
                    copy.append(element)
                    return nil
                }
                guard let menu = element as? UIMenu else { return element }
                let children = others(in: menu.children)
                return children.isEmpty ? nil : menu.replacingChildren(children)
            }
        }
        let rest = others(in: elements)
        return (copy, rest)
    }

    func textViewDidChangeSelection(_ textView: UITextView) {
        guard let text = textView as? NativeReaderText, let tables = text.reader?.tables else { return }
        if text.reader?.host?.articleText === text {
            tables.articleSelectionChanged(text)
        } else {
            tables.cellSelectionChanged(text)
        }
    }
}
#endif
