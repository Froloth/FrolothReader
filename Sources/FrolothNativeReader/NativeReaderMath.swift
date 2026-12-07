import CoreText
import Foundation
import FrolothLaTeX

/// Core Text glyphs with their positions relative to the surrounding text's baseline.
struct NativeReaderMathBox {
    var width: CGFloat = 0
    var ascent: CGFloat = 0
    var descent: CGFloat = 0
    var draw: (CGContext, CGPoint) -> Void = { _, _ in }

    struct Placement {
        let box: NativeReaderMathBox
        let origin: CGPoint
    }

    func at(_ horizontal: CGFloat = 0, _ vertical: CGFloat = 0) -> Placement {
        Placement(box: self, origin: CGPoint(x: horizontal, y: vertical))
    }

    static func group(_ items: [Placement]) -> Self {
        Self(
            width: items.reduce(0) { max($0, $1.origin.x + $1.box.width) },
            ascent: items.reduce(0) { max($0, $1.origin.y + $1.box.ascent) },
            descent: items.reduce(0) { max($0, $1.box.descent - $1.origin.y) }
        ) { context, origin in
            for item in items {
                item.box.draw(context, CGPoint(x: origin.x + item.origin.x, y: origin.y + item.origin.y))
            }
        }
    }

    static func row(_ boxes: [Self]) -> Self {
        var offset: CGFloat = 0
        return group(boxes.map { box in
            let left = offset
            offset = max(0, offset + box.width)
            return box.at(left)
        })
    }

    static func rule(width: CGFloat, thickness: CGFloat) -> Self {
        Self(width: width, ascent: thickness) { context, origin in
            context.fill(CGRect(origin: origin, size: CGSize(width: width, height: thickness)))
        }
    }

    func stretched(x horizontal: CGFloat = 1, y vertical: CGFloat = 1) -> Self {
        Self(width: width * horizontal, ascent: ascent * vertical, descent: descent * vertical) { context, origin in
            context.saveGState()
            context.translateBy(x: origin.x, y: origin.y)
            context.scaleBy(x: horizontal, y: vertical)
            draw(context, .zero)
            context.restoreGState()
        }
    }
}

struct NativeReaderMath {
    fileprivate typealias Box = NativeReaderMathBox

    fileprivate struct Style {
        var display: Bool
        var level = 0
        var variant: MathNode.Font?
        var cramped = false

        var script: Self {
            var result = self
            result.level = min(2, level + 1)
            result.display = false
            return result
        }

        var fraction: Self {
            guard display else { return script }
            var result = self
            result.display = false
            return result
        }
    }

    private let metrics: NativeReaderMathFont
    private let size: CGFloat

    init?(size: CGFloat) {
        guard let metrics = NativeReaderMathFont.system else { return nil }
        self.metrics = metrics
        self.size = size
    }

    func layout(_ node: MathNode, display: Bool) -> NativeReaderMathBox {
        box(node, Style(display: display))
    }

    private func em(_ style: Style) -> CGFloat { size * metrics.scale(level: style.level) }

    private func value(_ metric: NativeReaderMathFont.Metric, _ style: Style) -> CGFloat {
        metrics[metric] * em(style)
    }

    private func line(_ text: String, _ style: Style, inkAtBaseline: Bool = false) -> Box {
        let values: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): metrics.font(size: em(style)),
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: values))
        let advance = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        let left = ink.isNull ? 0 : max(0, -ink.minX)
        let rise = inkAtBaseline && !ink.isNull ? -ink.minY : 0
        return Box(width: left + max(advance, ink.isNull ? 0 : ink.maxX),
                   ascent: ink.isNull ? 0 : max(0, ink.maxY + rise),
                   descent: ink.isNull ? 0 : max(0, -ink.minY - rise)) { context, origin in
            context.textPosition = CGPoint(x: origin.x + left, y: origin.y + rise)
            CTLineDraw(line, context)
        }
    }

    private func vertical(_ text: String, height: CGFloat, _ style: Style) -> Box {
        let font = metrics.font(size: em(style))
        guard let glyph = metrics.verticalGlyph(text, reaching: height / em(style)) else {
            return line(text, style)
        }
        var glyphID = glyph
        let ink = CTFontGetBoundingRectsForGlyphs(font, .default, &glyphID, nil, 1)
        let advance = CTFontGetAdvancesForGlyphs(font, .default, &glyphID, nil, 1)
        let left = max(0, -ink.minX)
        let glyphBox = Box(width: left + max(advance, ink.maxX),
                           ascent: max(0, ink.maxY), descent: max(0, -ink.minY)) { context, origin in
            var glyphID = glyph
            var position = CGPoint(x: origin.x + left, y: origin.y)
            context.textPosition = .zero
            CTFontDrawGlyphs(font, &glyphID, &position, 1, context)
        }
        // Some tall groups exceed the largest vertical variant in the system font.
        return glyphBox.stretched(y: max(1, height / max(1, ink.height)))
    }

    private func onAxis(_ box: Box, _ style: Style) -> Box {
        .group([box.at(0, value(.axisHeight, style) - (box.ascent - box.descent) / 2)])
    }

    // Each parser node selects its own layout.
    // swiftlint:disable:next cyclomatic_complexity
    private func box(_ node: MathNode, _ style: Style) -> Box {
        switch node {
        case let .row(nodes):
            return row(nodes, style)
        case let .symbol(text, kind):
            let variant = style.variant ?? (kind == .identifier ? .italic : .upright)
            return line(variant.mathGlyphs(text), style)
        case let .text(text):
            return line(text, style)
        case let .mathOperator(text, large, _):
            return large ? onAxis(vertical(text, height: style.display ? em(style) * metrics.displayOperatorHeight : 0,
                                          style), style) : line(text, style)
        case let .space(units):
            return Box(width: CGFloat(units) * em(style) / 18)
        case .style:
            return Box()
        case let .font(variant, body):
            var styled = style
            styled.variant = variant
            return box(body, styled)
        case let .scripts(base, superscript, subscriptNode):
            return scripts(base, upper: superscript, lower: subscriptNode, style)
        case let .fraction(numerator, denominator, hasRule):
            return fraction(numerator, denominator, hasRule: hasRule, style)
        case let .radical(index, radicand):
            return radical(index, radicand, style)
        case let .delimited(left, body, right):
            let body = box(body, style)
            let axis = value(.axisHeight, style)
            let height = 2 * max(body.ascent - axis, body.descent + axis)
            let fences = [left, right].map { $0.map { onAxis(vertical($0, height: height, style), style) } ?? Box() }
            return .row([fences[0], body, fences[1]])
        case let .accent(mark, stretchy, body):
            return accent(mark, stretchy: stretchy, body: box(body, style), style)
        case let .grid(rows, alignment):
            return grid(rows, alignment: alignment, style)
        }
    }
}

private extension NativeReaderMath {
    enum Atom { case ordinary, binary, relation, opening, closing, punctuation, function, inner }

    func atom(_ node: MathNode) -> Atom {
        switch node {
        case .symbol(_, .binaryOperator): .binary
        case .symbol(_, .relation): .relation
        case .symbol(_, .openingDelimiter): .opening
        case .symbol(_, .closingDelimiter): .closing
        case .symbol(_, .punctuation): .punctuation
        case .mathOperator: .function
        case .fraction, .delimited, .grid: .inner
        case let .scripts(base, _, _), let .font(_, base): atom(base)
        default: .ordinary
        }
    }

    func spacing(_ left: Atom, _ right: Atom, _ style: Style) -> CGFloat {
        let units: CGFloat
        switch (left, right) {
        case (.opening, _), (_, .closing), (_, .punctuation): units = 0
        case (.relation, _), (_, .relation): units = style.level == 0 ? 5 : 0
        case (.binary, _), (_, .binary): units = style.level == 0 ? 4 : 0
        case (.function, .ordinary), (.ordinary, .function), (.closing, .function): units = 3
        case (.punctuation, _), (.inner, .ordinary), (.ordinary, .inner): units = style.level == 0 ? 3 : 0
        default: units = 0
        }
        return units * em(style) / 18
    }

    struct RowAtom {
        let node: MathNode
        let atom: Atom
        let style: Style
        let spacer: CGFloat
    }

    func row(_ nodes: [MathNode], _ initial: Style) -> Box {
        var style = initial
        var atoms: [RowAtom] = []
        var spacer: CGFloat = 0
        for node in nodes {
            switch node {
            case let .style(requested):
                style.display = requested == .display
            case let .space(units):
                spacer += CGFloat(units) * em(style) / 18
            default:
                atoms.append(RowAtom(node: node, atom: atom(node), style: style, spacer: spacer))
                spacer = 0
            }
        }
        var previous: Atom?
        var boxes: [Box] = []
        for index in atoms.indices {
            let item = atoms[index]
            let next = atoms.indices.contains(index + 1) ? atoms[index + 1].atom : nil
            let unary = previous == nil || next == nil || [.opening, .binary, .relation, .function, .punctuation]
                .contains(previous) || [.closing, .relation, .punctuation].contains(next)
            let kind = item.atom == .binary && unary ? .ordinary : item.atom
            let gap = previous.map { spacing($0, kind, item.style) } ?? 0
            boxes.append(Box(width: item.spacer + gap))
            boxes.append(box(item.node, item.style))
            previous = kind
        }
        var result = Box.row(boxes)
        result.width += max(0, spacer)
        return result
    }

    func fraction(_ numerator: MathNode, _ denominator: MathNode, hasRule: Bool, _ style: Style) -> Box {
        var lowerStyle = style.fraction
        lowerStyle.cramped = true
        let top = box(numerator, style.fraction)
        let bottom = box(denominator, lowerStyle)
        let axis = value(.axisHeight, style)
        let thickness = value(.fractionRule, style)
        var rise: CGFloat
        var drop: CGFloat
        if hasRule {
            let upperGap = value(style.display ? .displayNumeratorGap : .numeratorGap, style)
            let lowerGap = value(style.display ? .displayDenominatorGap : .denominatorGap, style)
            rise = max(value(style.display ? .displayNumeratorShift : .numeratorShift, style),
                       axis + thickness / 2 + upperGap + top.descent)
            drop = max(value(style.display ? .displayDenominatorShift : .denominatorShift, style),
                       bottom.ascent + lowerGap + thickness / 2 - axis)
        } else {
            rise = value(style.display ? .displayStackRise : .stackRise, style)
            drop = value(style.display ? .displayStackDrop : .stackDrop, style)
            let gap = value(style.display ? .displayStackGap : .stackGap, style)
            let extra = max(0, gap - rise - drop + top.descent + bottom.ascent) / 2
            rise += extra
            drop += extra
        }
        let width = max(top.width, bottom.width) + em(style) * 0.2
        let bar = Box.rule(width: width, thickness: hasRule ? thickness : 0)
        return .group([top.at((width - top.width) / 2, rise), bottom.at((width - bottom.width) / 2, -drop),
                       bar.at(0, axis - thickness / 2)])
    }

    func radical(_ index: MathNode?, _ radicand: MathNode, _ style: Style) -> Box {
        var cramped = style
        cramped.cramped = true
        let body = box(radicand, cramped)
        let thickness = value(.radicalRule, style)
        let top = body.ascent + value(style.display ? .displayRadicalGap : .radicalGap, style) + thickness
        let sign = vertical("√", height: top + body.descent, style)
        let signY = top - sign.ascent
        let overlap = min(sign.width / 2, thickness)
        let gap = em(style) * 0.06
        var items: [Box.Placement] = []
        var offset: CGFloat = 0
        if let index {
            let degree = box(index, style.script.script)
            offset = max(0, degree.width + value(.radicalAfterDegree, style))
            // Keep the degree clear of the radical's left hook.
            let bottom = top - (sign.ascent + sign.descent) * (1 - metrics.degreeRaise) + em(style) * 0.12
            items.append(degree.at(0, bottom + degree.descent))
        }
        items.append(sign.at(offset, signY))
        let rule = Box.rule(width: body.width + gap * 2 + overlap, thickness: thickness)
        items.append(rule.at(offset + sign.width - overlap, top - thickness))
        items.append(body.at(offset + sign.width + gap))
        return .group(items)
    }

    func scripts(_ node: MathNode, upper: MathNode?, lower: MathNode?, _ style: Style) -> Box {
        let base = box(node, style)
        let top = upper.map { box($0, style.script) }
        var lowerStyle = style.script
        lowerStyle.cramped = true
        let bottom = lower.map { box($0, lowerStyle) }
        if case let .mathOperator(_, _, limits) = node,
           limits == .aboveAndBelow || (limits == .display && style.display) {
            return limitsBox(base, top: top, bottom: bottom, style)
        }
        let shift = value(style.cramped ? .crampedSuperscriptShift : .superscriptShift, style)
        let drop = value(.subscriptShift, style)
        let rise = max(shift, base.ascent - value(.superscriptDropMax, style),
                       (top?.descent ?? 0) + value(.superscriptBottomMin, style))
        var depth = max(drop, base.descent + value(.subscriptDropMin, style),
                        (bottom?.ascent ?? 0) - value(.subscriptTopMax, style))
        if let top, let bottom {
            depth = max(depth, value(.scriptGap, style) + top.descent + bottom.ascent - rise)
        }
        var items = [base.at()]
        if let top { items.append(top.at(base.width, rise)) }
        if let bottom { items.append(bottom.at(base.width, -depth)) }
        var result = Box.group(items)
        result.width += value(.spaceAfterScript, style)
        return result
    }

    func limitsBox(_ base: Box, top: Box?, bottom: Box?, _ style: Style) -> Box {
        let width = max(base.width, top?.width ?? 0, bottom?.width ?? 0)
        var items = [base.at((width - base.width) / 2)]
        if let top {
            let rise = max(value(.upperLimitRise, style), value(.upperLimitGap, style) + top.descent)
            items.append(top.at((width - top.width) / 2, base.ascent + rise))
        }
        if let bottom {
            let drop = max(value(.lowerLimitDrop, style), value(.lowerLimitGap, style) + bottom.ascent)
            items.append(bottom.at((width - bottom.width) / 2, -base.descent - drop))
        }
        return .group(items)
    }

    func accent(_ mark: String, stretchy: Bool, body: Box, _ style: Style) -> Box {
        let gap = em(style) * 0.05
        var glyph = line(mark == "⃗" ? "→" : mark, mark == "⃗" ? style.script : style, inkAtBaseline: true)
        if stretchy && mark == "¯" {
            glyph = .rule(width: body.width, thickness: value(.fractionRule, style))
        } else if stretchy {
            glyph = glyph.stretched(x: max(1, body.width / max(1, glyph.width)))
        }
        let width = max(body.width, glyph.width)
        return .group([body.at((width - body.width) / 2), glyph.at((width - glyph.width) / 2, body.ascent + gap)])
    }

    func grid(_ rows: [[MathNode]], alignment: MathNode.GridAlignment, _ style: Style) -> Box {
        var cellStyle = style
        cellStyle.display = alignment == .alternatingTrailingLeading && style.level == 0
        let cells = rows.map { $0.map { box($0, cellStyle) } }
        let columnCount = cells.map(\.count).max() ?? 0
        var columns = Array(repeating: CGFloat.zero, count: columnCount)
        for row in cells {
            for (column, cell) in row.enumerated() { columns[column] = max(columns[column], cell.width) }
        }
        var items: [Box.Placement] = []
        let unit = em(style)
        var baseline: CGFloat = 0
        for row in cells {
            let ascent = max(unit * 0.7, row.map(\.ascent).max() ?? 0)
            let descent = max(unit * 0.25, row.map(\.descent).max() ?? 0)
            baseline -= ascent
            var columnStart: CGFloat = 0
            for (column, cell) in row.enumerated() {
                let extra = columns[column] - cell.width
                let offset = switch alignment {
                case .centered: extra / 2
                case .leading: CGFloat.zero
                case .alternatingTrailingLeading: column.isMultiple(of: 2) ? extra : 0
                }
                items.append(cell.at(columnStart + offset, baseline))
                let gap: CGFloat = alignment == .alternatingTrailingLeading && column.isMultiple(of: 2) ? 0.28 : 0.8
                columnStart += columns[column] + unit * gap
            }
            baseline -= descent + unit * 0.2
        }
        return onAxis(.group(items), style)
    }
}
