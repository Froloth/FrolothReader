import FrolothMermaid
import CoreGraphics

extension NativeReaderMermaidPainter {
    @MainActor
    func draw(_ layout: SequenceLayout, in dirty: CGRect) {
        for block in layout.blocks where block.frame.cgRect.intersects(dirty) { draw(block) }
        for participant in layout.participants {
            for segment in participant.lifeline {
                line([segment.start.cgPoint, segment.end.cgPoint], color: muted, dash: [4, 4])
            }
        }
        for activation in layout.activations where activation.frame.cgRect.intersects(dirty) {
            box(activation.frame.path(radius: 2), fill: raised, border: accent)
        }
        for message in layout.messages { draw(message) }
        for note in layout.notes where note.frame.cgRect.intersects(dirty) {
            box(note.frame.path(radius: 4), fill: raised, border: muted)
            label(note.label, .note)
        }
        for block in layout.blocks where block.frame.cgRect.intersects(dirty) {
            drawLabels(for: block)
        }
        for participant in layout.participants {
            draw(participant.header, kind: participant.kind)
            if let footer = participant.footer { draw(footer, kind: participant.kind) }
        }
    }

    private func draw(_ block: SequenceLayout.Block) {
        let outline = block.frame.path(radius: 3)
        box(outline, fill: raised, border: muted)
        if case let .rect(tint) = block.kind {
            // Blend explicit Mermaid highlighting with the reader's paper to retain label contrast.
            let color = CGColor(red: Double(tint.red) / 255, green: Double(tint.green) / 255,
                                blue: Double(tint.blue) / 255, alpha: min(tint.alpha, 0.16))
            fill(outline, color: color)
        }
        for section in block.sections {
            if let divider = section.divider {
                line([divider.start.cgPoint, divider.end.cgPoint], color: muted, dash: [4, 4])
            }
        }
    }

    private func drawLabels(for block: SequenceLayout.Block) {
        if let keyword = block.keyword { label(keyword, .blockLabel, background: raised) }
        for section in block.sections {
            if let title = section.label { label(title, .blockLabel, background: raised) }
        }
    }

    private func draw(_ message: SequenceLayout.Message) {
        line(message.path.points.map(\.cgPoint), color: accent, width: 1.5,
             dash: message.dotted ? [4, 4] : [])
        draw(message.startHead)
        draw(message.endHead)
        label(message.label, .message, background: paper)
        if let frame = message.numberFrame, let number = message.number {
            let path = frame.path(radius: frame.size.height / 2)
            box(path, fill: raised, border: accent)
            label(number, .sequenceNumber)
        }
    }

    private func draw(_ arrow: MermaidArrowhead<SequenceDiagram.Head>) {
        let head: Head = switch arrow.kind {
        case .none: .none
        case .arrow: .arrow
        case .cross: .cross
        case .open: .open
        case .halfTop: .halfTop
        case .halfBottom: .halfBottom
        case .stickTop: .stickTop
        case .stickBottom: .stickBottom
        }
        arrowhead(head, at: arrow.tip.cgPoint, angle: arrow.angle)
    }

    @MainActor
    private func draw(_ header: SequenceLayout.ParticipantHeader, kind: SequenceDiagram.ParticipantKind) {
        box(header.frame.path(radius: header.cornerRadius), fill: raised, border: accent)
        if let frame = header.symbolFrame { symbol(symbolName(kind), in: frame.cgRect) }
        label(header.label, .participant)
    }

    private func box(_ outline: CGPath, fill color: CGColor, border: CGColor) {
        fill(outline, color: color)
        stroke(outline, color: border)
    }

    private func symbolName(_ kind: SequenceDiagram.ParticipantKind) -> String {
        switch kind {
        case .participant: "rectangle"
        case .actor: "figure.stand"
        case .boundary: "circle.lefthalf.filled"
        case .control: "arrow.circlepath"
        case .entity: "circle"
        case .database: "cylinder"
        case .collections: "square.on.square"
        case .queue: "line.3.horizontal"
        }
    }
}
