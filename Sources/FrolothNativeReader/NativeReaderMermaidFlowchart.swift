import CoreGraphics
import FrolothMermaid

extension NativeReaderMermaidPainter {
    @MainActor
    func draw(_ layout: FlowchartLayout, in dirty: CGRect) {
        let nodes = layout.nodes.map { ($0, $0.outline) }
        let groups = layout.subgraphs.map { ($0, $0.frame.path(radius: $0.cornerRadius)) }
        let outlines = Dictionary(uniqueKeysWithValues: nodes.map { ($0.0.id, $0.1) }
                                  + groups.map { ($0.0.id, $0.1) })
        let obstacles = nodes.map { ($0.0.id, $0.0.frame.cgRect) }
            + groups.map { ($0.0.id, $0.0.title.frame.cgRect) }
        let canvas = CGRect(x: 0, y: 0, width: layout.size.width, height: layout.size.height)

        for (group, path) in groups where group.frame.cgRect.intersects(dirty) {
            fill(path, color: raised)
            stroke(path, color: muted, dash: [4, 4])
        }
        for edge in layout.edges where edge.stroke != .invisible {
            draw(edge, outlines: outlines, obstacles: obstacles, canvas: canvas)
        }
        for (node, path) in nodes where node.frame.cgRect.intersects(dirty) {
            if node.shape != .text {
                fill(path, color: node.shape == .filledCircle ? raised : paper)
                stroke(path, color: accent, width: 1.35)
                decorate(node)
            }
            if let media = node.media, let frame = node.mediaFrame {
                switch media {
                case .icon: symbol("square.dashed", in: frame.cgRect)
                case .image: symbol("photo", in: frame.cgRect)
                }
            }
            label(node.label, .nodeLabel, background: node.shape == .text ? paper : nil)
        }
        for (group, _) in groups where group.title.frame.cgRect.intersects(dirty) {
            label(group.title, .subgraphTitle, background: raised)
        }
        for edge in layout.edges where edge.stroke != .invisible {
            if let title = edge.label, title.frame.cgRect.intersects(dirty) {
                label(title, .edgeLabel, background: paper)
            }
        }
    }

    private func draw(
        _ edge: FlowchartLayout.Edge, outlines: [String: CGPath], obstacles: [(String, CGRect)], canvas: CGRect
    ) {
        var points = edge.path.points.map(\.cgPoint)
        guard points.count > 1 else { return }
        let last = points.count - 1
        let start = points[0]
        let end = points[last]
        points[0] = outlines[edge.sourceID]?.connection(at: start, from: points[1]) ?? start
        points[last] = outlines[edge.destinationID]?.connection(at: end, from: points[last - 1]) ?? end
        if points.count > 2 {
            let blockers = obstacles.compactMap { id, frame in
                id == edge.sourceID || id == edge.destinationID ? nil : frame
            }
            let destination = approach(from: points[last - 1], to: points[last],
                                       outline: outlines[edge.destinationID], avoiding: blockers, in: canvas)
            let source = approach(from: points[1], to: points[0],
                                  outline: outlines[edge.sourceID], avoiding: blockers, in: canvas)
            points.replaceSubrange((last - 1)...last, with: destination)
            points.replaceSubrange(0...1, with: source.reversed())
        }
        line(points, color: accent, width: edge.stroke == .thick ? 3 : 1.5,
             dash: edge.stroke == .dotted ? [2, 4] : [])
        let lastPoint = points.count - 1
        draw(edge.startHead.kind, at: points[0], from: points[1])
        draw(edge.endHead.kind, at: points[lastPoint], from: points[lastPoint - 1])
    }

    private func approach(
        from anchor: CGPoint, to tip: CGPoint, outline: CGPath?, avoiding obstacles: [CGRect], in canvas: CGRect
    ) -> [CGPoint] {
        let direct = [anchor, tip]
        guard let outline else { return direct }
        let blocked = obstacles.filter { $0.crosses(anchor, tip) }
        guard !blocked.isEmpty else { return direct }

        // Layout connects an inner node to its group's border. Route that segment around any sibling in its way.
        let target = outline.boundingBoxOfPath
        let occupied = blocked.reduce(target) { $0.union($1) }.insetBy(dx: -6, dy: -6)
        let candidates = [
            [anchor, CGPoint(x: anchor.x, y: occupied.minY), CGPoint(x: target.midX, y: occupied.minY),
             CGPoint(x: target.midX, y: target.minY)],
            [anchor, CGPoint(x: anchor.x, y: occupied.maxY), CGPoint(x: target.midX, y: occupied.maxY),
             CGPoint(x: target.midX, y: target.maxY)],
            [anchor, CGPoint(x: occupied.minX, y: anchor.y), CGPoint(x: occupied.minX, y: target.midY),
             CGPoint(x: target.minX, y: target.midY)],
            [anchor, CGPoint(x: occupied.maxX, y: anchor.y), CGPoint(x: occupied.maxX, y: target.midY),
             CGPoint(x: target.maxX, y: target.midY)]
        ]
        var best = direct
        var bestLength = CGFloat.infinity
        for candidate in candidates where candidate.allSatisfy({ canvas.contains($0) }) {
            let legs = zip(candidate, candidate.dropFirst())
            guard !legs.contains(where: { start, end in obstacles.contains { $0.crosses(start, end) } }) else {
                continue
            }
            let length = legs.reduce(CGFloat.zero) { sum, leg in sum + hypot(leg.0.x - leg.1.x, leg.0.y - leg.1.y) }
            if length < bestLength {
                bestLength = length
                best = candidate
            }
        }
        if best.count > 2 {
            best[3] = outline.connection(at: best[3], from: best[2])
        }
        return best
    }

    private func draw(_ kind: Flowchart.Head, at tip: CGPoint, from adjacent: CGPoint) {
        let head: Head = switch kind {
        case .none: .none
        case .arrow: .arrow
        case .circle: .circle
        case .cross: .cross
        }
        arrowhead(head, at: tip, angle: atan2(tip.y - adjacent.y, tip.x - adjacent.x))
    }

    private func decorate(_ node: FlowchartLayout.Node) {
        let frame = node.frame.cgRect
        switch node.shape {
        case .doubleCircle, .framedCircle:
            let inner = frame.insetBy(dx: 4, dy: 4)
            stroke(CGPath(ellipseIn: inner, transform: nil), color: accent)
        case .crossedCircle:
            let radius = frame.width * 0.32
            for slope in [-radius, radius] {
                line([CGPoint(x: frame.midX - radius, y: frame.midY - slope),
                      CGPoint(x: frame.midX + radius, y: frame.midY + slope)], color: accent)
            }
        case .subroutine, .linedRectangle, .dividedRectangle, .windowPane, .taggedRectangle:
            let offsets: [CGFloat] = node.shape == .subroutine ? [5, frame.width - 5] : [5]
            for offset in offsets {
                line([CGPoint(x: frame.minX + offset, y: frame.minY),
                      CGPoint(x: frame.minX + offset, y: frame.maxY)], color: accent)
            }
        case .cylinder, .linedCylinder:
            let top = frame.minY + node.capHeight
            let lip = CGMutablePath()
            lip.move(to: CGPoint(x: frame.minX, y: top))
            lip.addQuadCurve(to: CGPoint(x: frame.maxX, y: top),
                             control: CGPoint(x: frame.midX, y: top + 2 * node.capHeight))
            stroke(lip, color: accent)
        default: break
        }
    }
}

private extension CGRect {
    func crosses(_ start: CGPoint, _ end: CGPoint) -> Bool {
        if contains(start) || contains(end) { return true }
        let deltaX = end.x - start.x
        let deltaY = end.y - start.y
        if deltaX != 0 {
            for boundary in [minX, maxX] {
                let time = (boundary - start.x) / deltaX
                if (0...1).contains(time), (minY...maxY).contains(start.y + time * deltaY) { return true }
            }
        }
        if deltaY != 0 {
            for boundary in [minY, maxY] {
                let time = (boundary - start.y) / deltaY
                if (0...1).contains(time), (minX...maxX).contains(start.x + time * deltaX) { return true }
            }
        }
        return false
    }
}

extension FlowchartLayout.Node {
    fileprivate var outline: CGPath {
        switch shape {
        case .rectangle, .subroutine, .linedRectangle, .windowPane, .dividedRectangle, .taggedRectangle, .text,
             .icon, .image, .browser, .console, .stackedRectangles, .fork:
            frame.path(radius: 0)
        case .rounded, .stadium, .delay, .cloud, .person, .leftBrace, .rightBrace, .braces:
            frame.path(radius: max(4, cornerRadius))
        case .circle, .doubleCircle, .smallCircle, .filledCircle, .framedCircle, .crossedCircle:
            CGPath(ellipseIn: frame.cgRect, transform: nil)
        case .diamond: polygon([(0.5, 0), (1, 0.5), (0.5, 1), (0, 0.5)])
        case .triangle: polygon([(0.5, 0), (1, 1), (0, 1)])
        case .flippedTriangle: polygon([(0, 0), (1, 0), (0.5, 1)])
        case .hexagon: polygon([(0.12, 0), (0.88, 0), (1, 0.5), (0.88, 1), (0.12, 1), (0, 0.5)])
        case .asymmetric: polygon([(0, 0), (1, 0), (1, 1), (0, 1), (0.12, 0.5)])
        case .parallelogram: polygon([(0.12, 0), (1, 0), (0.88, 1), (0, 1)])
        case .reverseParallelogram: polygon([(0, 0), (0.88, 0), (1, 1), (0.12, 1)])
        case .trapezoid, .bucket: polygon([(0.12, 0), (0.88, 0), (1, 1), (0, 1)])
        case .reverseTrapezoid: polygon([(0, 0), (1, 0), (0.88, 1), (0.12, 1)])
        case .card: polygon([(0.12, 0), (1, 0), (1, 1), (0, 1), (0, 0.18)])
        case .slopedRectangle: polygon([(0, 0.18), (1, 0), (1, 1), (0, 1)])
        case .notchedPentagon: polygon([(0, 0), (1, 0), (1, 0.82), (0.5, 1), (0, 0.82)])
        case .bowTieRectangle: polygon([(0, 0), (1, 0), (0.88, 0.5), (1, 1), (0, 1), (0.12, 0.5)])
        case .cylinder, .linedCylinder: cylinder
        case .horizontalCylinder, .display: frame.path(radius: frame.size.height / 2)
        case .dataStore: polygon([(0.1, 0), (1, 0), (0.9, 0.5), (1, 1), (0.1, 1), (0, 0.5)])
        case .hourglass: polygon([(0, 0), (1, 0), (0.5, 0.5), (1, 1), (0, 1), (0.5, 0.5)])
        case .folder: polygon([(0, 0), (0.36, 0), (0.46, 0.16), (1, 0.16), (1, 1), (0, 1)])
        case .bang: polygon([(0.5, 0), (0.62, 0.14), (0.88, 0.04), (0.86, 0.29), (1, 0.5),
                             (0.86, 0.71), (0.88, 0.96), (0.62, 0.86), (0.5, 1), (0.38, 0.86),
                             (0.12, 0.96), (0.14, 0.71), (0, 0.5), (0.14, 0.29), (0.12, 0.04), (0.38, 0.14)])
        case .bolt: polygon([(0.25, 0), (1, 0), (0.68, 0.4), (0.92, 0.4), (0.28, 1), (0.37, 0.6), (0, 0.6)])
        case .document, .linedDocument, .stackedDocuments, .taggedDocument: document()
        case .flag: document(wavyTop: true)
        }
    }

    private func polygon(_ vertices: [(CGFloat, CGFloat)]) -> CGPath {
        let path = CGMutablePath()
        path.addLines(between: vertices.map { positionX, positionY in
            CGPoint(x: frame.minX + positionX * frame.size.width, y: frame.minY + positionY * frame.size.height)
        })
        path.closeSubpath()
        return path
    }

    fileprivate var capHeight: CGFloat { min(6, frame.size.height / 6) }

    private var cylinder: CGPath {
        let path = CGMutablePath()
        let top = frame.minY + capHeight
        let bottom = frame.maxY - capHeight
        path.move(to: CGPoint(x: frame.minX, y: top))
        path.addQuadCurve(to: CGPoint(x: frame.maxX, y: top),
                          control: CGPoint(x: frame.midX, y: top - 2 * capHeight))
        path.addLine(to: CGPoint(x: frame.maxX, y: bottom))
        path.addQuadCurve(to: CGPoint(x: frame.minX, y: bottom),
                          control: CGPoint(x: frame.midX, y: bottom + 2 * capHeight))
        path.closeSubpath()
        return path
    }

    private func document(wavyTop: Bool = false) -> CGPath {
        let path = CGMutablePath()
        let fold = capHeight
        let top = frame.minY + (wavyTop ? fold : 0)
        let bottom = frame.maxY - fold
        path.move(to: CGPoint(x: frame.minX, y: top))
        path.addCurve(to: CGPoint(x: frame.maxX, y: top),
                      control1: CGPoint(x: frame.minX + frame.size.width / 3, y: top - (wavyTop ? 2 * fold : 0)),
                      control2: CGPoint(x: frame.maxX - frame.size.width / 3, y: top + (wavyTop ? 2 * fold : 0)))
        path.addLine(to: CGPoint(x: frame.maxX, y: bottom))
        path.addCurve(to: CGPoint(x: frame.minX, y: bottom),
                      control1: CGPoint(x: frame.maxX - frame.size.width / 3, y: bottom - 2 * fold),
                      control2: CGPoint(x: frame.minX + frame.size.width / 3, y: bottom + 2 * fold))
        path.closeSubpath()
        return path
    }
}

private extension CGPath {
    func connection(at tip: CGPoint, from adjacent: CGPoint) -> CGPoint {
        guard !contains(tip), tip != adjacent else { return tip }
        let bounds = boundingBoxOfPath
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let deltaX = tip.x - adjacent.x
        let deltaY = tip.y - adjacent.y
        // Keep the final segment on the layout's port line when it intersects the outline.
        let projection = ((center.x - tip.x) * deltaX + (center.y - tip.y) * deltaY)
            / (deltaX * deltaX + deltaY * deltaY)
        let port = CGPoint(x: tip.x + projection * deltaX, y: tip.y + projection * deltaY)
        var inside = port
        var outside = tip
        if !contains(inside) {
            guard contains(center) else { return tip }
            inside = center
            outside = adjacent
        }
        for _ in 0..<16 {
            let middle = CGPoint(x: (inside.x + outside.x) / 2, y: (inside.y + outside.y) / 2)
            if contains(middle) { inside = middle } else { outside = middle }
        }
        return outside
    }
}
