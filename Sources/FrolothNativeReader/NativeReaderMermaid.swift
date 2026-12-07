import CoreText
import FrolothMermaid

#if os(macOS)
import AppKit
#else
import UIKit
#endif

extension NativeReaderRenderer {
    func mermaidOverlay(_ source: String) -> NativeReaderOverlay? {
        guard case let .parsed(diagram) = MermaidParser.parse(source) else { return nil }

        let text = NativeReaderMermaidText(
            regular: attributes(InlineStyle(scale: 0.88, fixedTypography: true)),
            small: attributes(InlineStyle(scale: 0.76, fixedTypography: true)),
            strong: attributes(InlineStyle(scale: 0.88, bold: true, fixedTypography: true))
        )
        guard case let .success(layout) = MermaidLayouter.layout(diagram, measure: text.measure) else { return nil }
        let drawing = NativeReaderMermaid(layout: layout, text: text, resources: resources)
        return NativeReaderOverlay(content: .mermaid(drawing),
                                   size: CGSize(width: ceil(layout.size.width), height: ceil(layout.size.height)),
                                   background: resources.color(.background))
    }
}

struct NativeReaderMermaidText {
    let regular: [NSAttributedString.Key: Any]
    let small: [NSAttributedString.Key: Any]
    let strong: [NSAttributedString.Key: Any]

    private func line(_ string: String, role: MermaidTextRole) -> CTLine {
        var attributes = switch role {
        case .nodeLabel, .message, .note: regular
        case .edgeLabel, .sequenceNumber: small
        case .participant, .subgraphTitle, .blockLabel: strong
        }
        attributes.removeValue(forKey: .foregroundColor)
        attributes[NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String)] = true
        return CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: attributes))
    }

    func measure(_ string: String, _ role: MermaidTextRole) -> MermaidSize {
        // An empty line still reserves the height of the label font.
        let line = line(string.isEmpty ? " " : string, role: role)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let width = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
        return MermaidSize(width: ceil(width) + 2, height: ceil(ascent) + ceil(descent + max(0, leading)))
    }

    func draw(_ label: MermaidLabel, role: MermaidTextRole, in context: CGContext, color: CGColor) {
        let matrix = context.textMatrix
        let position = context.textPosition
        context.saveGState()
        context.setFillColor(color)
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        for row in label.lines where !row.text.isEmpty {
            let line = line(row.text, role: role)
            var ascent: CGFloat = 0
            CTLineGetTypographicBounds(line, &ascent, nil, nil)
            context.textPosition = CGPoint(x: row.frame.minX + 1, y: row.frame.minY + ceil(ascent))
            CTLineDraw(line, context)
        }
        context.restoreGState()
        context.textMatrix = matrix
        context.textPosition = position
    }
}

struct NativeReaderMermaid {
    let layout: MermaidLayout
    let text: NativeReaderMermaidText
    let resources: NativeReaderResources
    var accessibilityLabel: String {
        switch layout {
        case .flowchart: resources.text("Mermaid flowchart")
        case .sequence: resources.text("Mermaid sequence diagram")
        }
    }

    @MainActor
    func makeView(frame: CGRect) -> NativeReaderPlatformView {
        NativeReaderMermaidView(frame: frame, diagram: self)
    }
}

private final class NativeReaderMermaidView: NativeReaderCanvas {
    let diagram: NativeReaderMermaid

    init(frame: CGRect, diagram: NativeReaderMermaid) {
        self.diagram = diagram
        super.init(frame: frame)
        #if os(macOS)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(diagram.accessibilityLabel)
        #else
        isOpaque = false
        contentMode = .redraw
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: NativeReaderMermaidView, _) in
            view.setNeedsDisplay()
        }
        #endif
    }

    required init?(coder: NSCoder) { nil }

    #if os(macOS)
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
    #endif

    override func draw(_ dirtyRect: CGRect) {
        #if os(macOS)
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        #else
        guard let context = UIGraphicsGetCurrentContext() else { return }
        #endif
        let painter = NativeReaderMermaidPainter(
            context: context, text: diagram.text, ink: color(.text), muted: color(.secondaryText),
            accent: color(.accent), paper: color(.background), raised: color(.raisedBackground)
        )
        switch diagram.layout {
        case let .flowchart(layout): painter.draw(layout, in: dirtyRect)
        case let .sequence(layout): painter.draw(layout, in: dirtyRect)
        }
    }

    private func color(_ role: NativeReaderResources.Role) -> CGColor {
        let token = diagram.resources.color(role)
        #if os(macOS)
        return token.cgColor
        #else
        return token.resolvedColor(with: traitCollection).cgColor
        #endif
    }
}

struct NativeReaderMermaidPainter {
    let context: CGContext
    let text: NativeReaderMermaidText
    let ink: CGColor
    let muted: CGColor
    let accent: CGColor
    let paper: CGColor
    let raised: CGColor

    func label(_ label: MermaidLabel, _ role: MermaidTextRole, background: CGColor? = nil) {
        if let background {
            let frame = label.frame.cgRect.insetBy(dx: -3, dy: -1)
            fill(CGPath(roundedRect: frame, cornerWidth: 3, cornerHeight: 3, transform: nil), color: background)
        }
        text.draw(label, role: role, in: context, color: ink)
    }

    func fill(_ path: CGPath, color: CGColor) {
        context.setFillColor(color)
        context.addPath(path)
        context.fillPath()
    }

    func stroke(_ path: CGPath, color: CGColor, width: CGFloat = 1, dash: [CGFloat] = []) {
        context.setStrokeColor(color)
        context.setLineWidth(width)
        context.setLineJoin(.round)
        context.setLineCap(.round)
        context.setLineDash(phase: 0, lengths: dash)
        context.addPath(path)
        context.strokePath()
    }

    func line(_ points: [CGPoint], color: CGColor, width: CGFloat = 1, dash: [CGFloat] = []) {
        let path = CGMutablePath()
        path.addLines(between: points)
        stroke(path, color: color, width: width, dash: dash)
    }

    @MainActor
    func symbol(_ name: String, in frame: CGRect) {
        #if os(macOS)
        guard let color = NSColor(cgColor: ink) else { return }
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(paletteColors: [color]))?
            .draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        #else
        UIImage(systemName: name)?.withTintColor(UIColor(cgColor: ink), renderingMode: .alwaysOriginal).draw(in: frame)
        #endif
    }

    func arrowhead(_ head: Head, at tip: CGPoint, angle: Double) {
        guard head != .none else { return }
        context.saveGState()
        context.translateBy(x: tip.x, y: tip.y)
        context.rotate(by: angle)
        let top = CGPoint(x: -8, y: -4)
        let bottom = CGPoint(x: -8, y: 4)
        switch head {
        case .none: break
        case .arrow, .halfTop, .halfBottom:
            let path = CGMutablePath()
            path.addLines(between: [head == .halfBottom ? CGPoint(x: -8, y: 0) : top, .zero,
                                    head == .halfTop ? CGPoint(x: -8, y: 0) : bottom])
            path.closeSubpath()
            fill(path, color: accent)
        case .open: line([top, .zero, bottom], color: accent, width: 1.5)
        case .stickTop: line([top, .zero], color: accent, width: 1.5)
        case .stickBottom: line([bottom, .zero], color: accent, width: 1.5)
        case .cross:
            line([top, CGPoint(x: -1, y: 4)], color: accent, width: 1.5)
            line([bottom, CGPoint(x: -1, y: -4)], color: accent, width: 1.5)
        case .circle:
            let path = CGPath(ellipseIn: CGRect(x: -8, y: -4, width: 8, height: 8), transform: nil)
            fill(path, color: paper)
            stroke(path, color: accent, width: 1.5)
        }
        context.restoreGState()
    }

    enum Head {
        case none, arrow, circle, cross, open, halfTop, halfBottom, stickTop, stickBottom
    }
}

extension MermaidRect {
    var cgRect: CGRect { CGRect(x: minX, y: minY, width: size.width, height: size.height) }

    func path(radius: CGFloat) -> CGPath {
        CGPath(roundedRect: cgRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }
}

extension MermaidPoint {
    var cgPoint: CGPoint { CGPoint(x: x, y: y) }
}
