import FrolothMarkdown

#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct NativeReaderTableLayout {
    struct Entry {
        let placement: ReadingTable.Placement
        let text: NSAttributedString
        let headerAxis: ReadingTableRow.HeaderAxis?

        var columns: Range<Int> { placement.column..<(placement.column + placement.columnSpan) }
        var rows: Range<Int> { placement.row..<(placement.row + placement.rowSpan) }
    }

    struct Cell {
        let text: NSAttributedString
        let frame: CGRect
        let headerAxis: ReadingTableRow.HeaderAxis?
        let rows: Range<Int>
        let columns: Range<Int>
    }

    static let padding = CGSize(width: 9, height: 6)
    let cells: [Cell]
    let headerIndices: [Int]
    let caption: NSAttributedString
    let captionHeight: CGFloat
    let rowCount: Int
    let columnCount: Int
    let size: CGSize
    let resources: NativeReaderResources
    let headerBackground: NativeReaderColor
    let border: NativeReaderColor
    /// The UTF-8 source range of the table. It names the table in the reader's selection.
    let source: Range<Int>

    init(
        entries: [Entry], rowCount: Int, available: CGFloat, fontSize: CGFloat, caption: NSAttributedString,
        headerBackground: NativeReaderColor, border: NativeReaderColor, source: Range<Int> = 0..<0,
        resources: NativeReaderResources, measure: (NSAttributedString) -> (word: CGFloat, line: CGFloat)
    ) {
        self.resources = resources
        self.source = source
        self.caption = caption
        self.headerBackground = headerBackground
        self.border = border
        self.rowCount = rowCount
        columnCount = entries.map(\.columns.upperBound).max() ?? 1
        let padding = Self.padding
        let minimum = Array(repeating: ceil(fontSize) + padding.width * 2, count: columnCount)
        let captionText = (columns: 0..<columnCount, text: caption)
        let texts = entries.map { (columns: $0.columns, text: $0.text) } + [captionText]
        let measured = texts.map { (columns: $0.columns, widths: measure($0.text)) }
        let wordWidths = measured.map {
            ReadingTableGrid.Requirement($0.columns, size: $0.widths.word + padding.width * 2)
        }
        let lineWidths = measured.map {
            ReadingTableGrid.Requirement($0.columns, size: $0.widths.line + padding.width * 2)
        }
        let minimums = ReadingTableGrid.tracks(minimum, fitting: wordWidths)
        let preferred = ReadingTableGrid.tracks(minimums, fitting: lineWidths)
        let widths = ReadingTableGrid.columnWidths(minimum: minimums, preferred: preferred, available: available)
        let columnOffsets = ReadingTableGrid.offsets(widths)
        let gridWidth = widths.reduce(0, +)
        let minimumHeights = Array(repeating: ceil(fontSize) + padding.height * 2, count: rowCount)
        let rowHeights = entries.map { entry in
            let spanWidth = columnOffsets[entry.columns.upperBound] - columnOffsets[entry.columns.lowerBound]
            let height = NativeReaderOverlayText.height(entry.text, width: spanWidth - padding.width * 2)
            return ReadingTableGrid.Requirement(entry.rows, size: height + padding.height * 2)
        }
        let height = caption.length > 0
            ? NativeReaderOverlayText.height(caption, width: gridWidth - padding.width * 2) + padding.height
            : 0
        captionHeight = height
        let heights = ReadingTableGrid.tracks(minimumHeights, fitting: rowHeights)
        let rowOffsets = ReadingTableGrid.offsets(heights).map { $0 + height }
        headerIndices = entries.indices.filter { entries[$0].headerAxis != nil }
        cells = entries.map { entry in
            let left = columnOffsets[entry.columns.lowerBound]
            let top = rowOffsets[entry.rows.lowerBound]
            let frame = CGRect(x: left, y: top, width: columnOffsets[entry.columns.upperBound] - left,
                               height: rowOffsets[entry.rows.upperBound] - top)
            return Cell(text: entry.text, frame: frame, headerAxis: entry.headerAxis,
                        rows: entry.rows, columns: entry.columns)
        }
        size = CGSize(width: gridWidth, height: max(rowOffsets.last ?? 0, ceil(fontSize)))
    }

    /// Whether `other` draws the same table, so a mounted view of this layout can show it.
    func matchesContent(of other: Self) -> Bool {
        size == other.size && caption == other.caption && cells.count == other.cells.count
            && zip(cells, other.cells).allSatisfy { $0.frame == $1.frame && $0.text == $1.text }
    }

    @MainActor
    func makeView() -> NativeReaderPlatformView {
        let grid = NativeReaderTableView(layout: self)
        if caption.length > 0 {
            let frame = CGRect(x: Self.padding.width, y: 0,
                               width: size.width - Self.padding.width * 2, height: captionHeight)
            grid.addSubview(NativeReaderOverlayText.make(caption, frame: frame))
        }
        for (index, cell) in cells.enumerated() {
            let fill = cell.headerAxis != nil ? headerBackground : nil
            let box = NativeReaderTableCellView(frame: cell.frame, fill: fill, border: border, index: index)
            grid.addSubview(box)
            grid.addCell(cell, view: box)
        }
        #if os(macOS)
        grid.finishAccessibility()
        #endif
        return grid
    }

    /// Adds the text of a cell inside the padding of its box.
    @MainActor
    static func mountText(of cell: Cell, in box: NativeReaderPlatformView) {
        guard cell.text.length > 0 else { return }
        let frame = box.bounds.insetBy(dx: padding.width, dy: padding.height)
        box.addSubview(NativeReaderOverlayText.make(cell.text, frame: frame))
    }
}

final class NativeReaderTableCellView: NativeReaderCanvas {
    private let fill: NativeReaderColor?
    private let border: NativeReaderColor

    /// The index of the cell in the layout.
    let index: Int

    init(frame: CGRect, fill: NativeReaderColor?, border: NativeReaderColor, index: Int) {
        self.fill = fill
        self.border = border
        self.index = index
        super.init(frame: frame)
        #if os(macOS)
        layer?.borderWidth = 0.5
        #else
        backgroundColor = fill
        layer.borderWidth = 0.5
        updateBorder()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: NativeReaderTableCellView, _) in
            view.updateBorder()
        }
        #endif
    }

    required init?(coder: NSCoder) { nil }

    #if os(macOS)
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = fill?.cgColor
        layer?.borderColor = border.withAlphaComponent(0.22).cgColor
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
    #else
    private func updateBorder() {
        layer.borderColor = border.resolvedColor(with: traitCollection).withAlphaComponent(0.22).cgColor
    }
    #endif
}

#if os(iOS)
/// Creates the text of the cells near the viewport first, and the text of the other cells in short turns.
/// In the iOS Simulator profile, the text views of the 101 cells in one table held the main thread
/// for 82–96 ms while the document opened.
/// The cell elements for VoiceOver come from the layout, so they do not wait for the text views.
final class NativeReaderTableView: NativeReaderCanvas, @preconcurrency UIEditMenuInteractionDelegate {
    private let grid: NativeReaderTableLayout
    private var pending: [(cell: NativeReaderTableLayout.Cell, box: NativeReaderPlatformView)] = []
    private var fillScheduled = false
    /// Marks the selected cells or the selected table.
    private let marker = NativeReaderTableMarker()
    /// Takes the taps while cells or a table are selected, so that a tap picks a cell and never follows a link.
    private var shield: UIView?
    private lazy var menu = UIEditMenuInteraction(delegate: self)

    init(layout: NativeReaderTableLayout) {
        grid = layout
        super.init(frame: CGRect(origin: .zero, size: layout.size))
        addSubview(marker)
        addInteraction(menu)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: NativeReaderTableView, _) in
            view.refreshSelection()
        }
    }

    required init?(coder: NSCoder) { nil }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { return }
        reader?.tables.attach(self, table: grid.source)
        refreshSelection()
    }

    /// Shows the selection that the reader keeps for this table.
    func refreshSelection() {
        let state = reader?.tables.state(for: grid.source) ?? .none
        let accent = grid.resources.color(.accent).resolvedColor(with: traitCollection)
        var isActive = false
        switch state {
        case .none:
            marker.hide()
        case let .cells(range):
            marker.show(frames: grid.frames(of: range), color: accent)
            isActive = true
        case let .table(active):
            marker.show(frames: [bounds], color: accent, outlined: active)
            isActive = active
        }
        if !marker.isHidden { bringSubviewToFront(marker) }
        if isActive, shield == nil {
            let view = UIView(frame: bounds)
            view.isAccessibilityElement = false
            view.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))))
            addSubview(view)
            shield = view
        } else if !isActive {
            shield?.removeFromSuperview()
            shield = nil
        }
        if let shield { bringSubviewToFront(shield) }
    }

    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        let cell = grid.cell(at: gesture.location(in: self))
        if let cell, case .cells = reader?.tables.state(for: grid.source) {
            reader?.tables.extend(table: grid.source, to: .init(row: cell.rows.lowerBound,
                                                                 column: cell.columns.lowerBound), in: grid)
        }
        presentMenu()
    }

    /// Shows the menu of the selection above the marked cells that are in view.
    func presentMenu() {
        guard window != nil, !marker.isHidden else { return }
        menu.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: menuTarget.origin))
    }

    private var menuTarget: CGRect {
        let visible = (superview as? UIScrollView)?.bounds ?? bounds
        let shown = marker.frame.intersection(visible)
        let target = shown.isNull || shown.isEmpty ? marker.frame : shown
        return CGRect(x: target.midX, y: target.minY, width: 1, height: 1)
    }

    func editMenuInteraction(
        _ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration,
        suggestedActions: [UIMenuElement]
    ) -> UIMenu? {
        reader?.tables.menu(for: grid.source)
    }

    func editMenuInteraction(
        _ interaction: UIEditMenuInteraction, targetRectFor configuration: UIEditMenuConfiguration
    ) -> CGRect {
        menuTarget
    }

    /// The actions that the menu of a cell adds for selecting cells or the table.
    func selectionActions(for index: Int, from text: NativeReaderText) -> [UIMenuElement] {
        let cell = grid.cells[index]
        let position = NativeReaderTableSelection.Cell(row: cell.rows.lowerBound, column: cell.columns.lowerBound)
        var actions: [UIMenuElement] = []
        actions.append(UIAction(title: grid.resources.text("Select Cells"),
                                image: UIImage(systemName: "rectangle.split.2x2")) { [weak self, weak text] _ in
            guard let self else { return }
            text?.collapseSelection()
            reader?.tables.beginCells(table: grid.source, at: position, in: grid)
            presentMenu(after: .milliseconds(300))
        })
        actions.append(UIAction(title: grid.resources.text("Select Table"),
                                image: UIImage(systemName: "tablecells")) { [weak self, weak text] _ in
            guard let self else { return }
            text?.collapseSelection()
            reader?.tables.selectTable(grid.source)
            presentMenu(after: .milliseconds(300))
        })
        return actions
    }

    private func presentMenu(after delay: DispatchTimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.presentMenu() }
    }

    func addCell(_ cell: NativeReaderTableLayout.Cell, view: NativeReaderPlatformView) {
        if cell.text.length > 0 { pending.append((cell, view)) }
    }

    /// Creates the cells that intersect a viewport in window coordinates, or lie within a quarter of
    /// the window height above or below it. The margin keeps a scrolled row from showing before its text.
    /// The image traversal calls this before it visits the cells, so their images show in the same pass.
    func mountCells(near viewport: CGRect?) {
        guard !pending.isEmpty, let viewport, !viewport.isEmpty, let window else { return }
        let area = convert(viewport, from: nil).insetBy(dx: 0, dy: -window.bounds.height / 4)
        pending.removeAll { entry in
            guard entry.cell.frame.intersects(area) else { return false }
            NativeReaderTableLayout.mountText(of: entry.cell, in: entry.box)
            return true
        }
        scheduleFill()
    }

    /// Creates the other cells in turns of up to 4 ms, one turn per frame, after the visible cells show.
    /// Without it, a fast scroll created the rows of a long table in its first frames and slowed them.
    private func scheduleFill() {
        guard !pending.isEmpty, !fillScheduled else { return }
        fillScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(16)) { [weak self] in
            guard let self else { return }
            fillScheduled = false
            guard window != nil, !pending.isEmpty else { return }
            let deadline = CACurrentMediaTime() + 0.004
            repeat {
                let entry = pending.removeFirst()
                NativeReaderTableLayout.mountText(of: entry.cell, in: entry.box)
            } while !pending.isEmpty && CACurrentMediaTime() < deadline
            scheduleFill()
        }
    }

    /// Creates the cell that shows a text, so that navigation can reach a link in a cell far from the viewport.
    func mountCell(showing content: NSAttributedString) {
        guard let index = pending.firstIndex(where: { $0.cell.text === content }) else { return }
        let entry = pending.remove(at: index)
        NativeReaderTableLayout.mountText(of: entry.cell, in: entry.box)
    }
}

#endif
