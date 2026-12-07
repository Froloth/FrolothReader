import FrolothCodeSyntax
import Synchronization

#if os(macOS)
import AppKit
#else
import UIKit
#endif

public final class NativeReaderCodeHighlights: Sendable {
    public init() {}

    @MainActor
    final class Block {
        private let text: String
        private let language: String
        private(set) var runs: [CodeSyntaxHighlighter.Token]?
        private lazy var classification = Task.detached(priority: .userInitiated) { [text, language] in
            CodeSyntaxHighlighter.tokens(in: text, language: language)
        }

        nonisolated init(text: String, language: String) {
            self.text = text
            self.language = language
        }

        nonisolated func matches(text: String, language: String) -> Bool {
            self.language == language && self.text.compare(text, options: .literal) == .orderedSame
        }

        func load() async -> [CodeSyntaxHighlighter.Token] {
            let result = await classification.value
            runs = result
            return result
        }
    }

    // The coordinator scopes the source ranges to one immutable article.
    private let blocks = Mutex<[Range<Int>: Block]>([:])

    func block(text: String, language: String, source: Range<Int>) -> Block {
        blocks.withLock { blocks in
            if let block = blocks[source], block.matches(text: text, language: language) { return block }
            let block = Block(text: text, language: language)
            blocks[source] = block
            return block
        }
    }
}

struct NativeReaderCodeColors {
    typealias Palette = [CodeSyntaxHighlighter.Kind: [NSAttributedString.Key: Any]]

    let block: NativeReaderCodeHighlights.Block
    let palette: Palette

    @MainActor
    func apply(to view: NativeReaderText) {
        if let runs = block.runs {
            apply(runs, to: view)
        } else {
            Task { [weak view] in
                let runs = await block.load()
                if let view { apply(runs, to: view) }
            }
        }
    }

    @MainActor
    private func apply(_ runs: [CodeSyntaxHighlighter.Token], to view: NativeReaderText) {
        guard !runs.isEmpty else { return }
        #if os(macOS)
        guard let storage = view.textStorage else { return }
        #else
        let storage = view.textStorage
        #endif
        // Preserve the text and its Markdown selection source while updating the visible runs.
        storage.beginEditing()
        for run in runs {
            if let attributes = palette[run.kind] { storage.addAttributes(attributes, range: run.range) }
        }
        storage.endEditing()
    }
}

extension NativeReaderOverlay.Code {
    @MainActor
    func makeView(frame: CGRect) -> NativeReaderPlatformView {
        let view = NativeReaderCanvas(frame: frame)
        let padding = NativeReaderOverlay.codePadding
        let textFrame = frame.insetBy(dx: padding.width, dy: padding.height)
        let text = NativeReaderOverlayText.make(display, frame: textFrame)
        if let reader = text as? NativeReaderText { colors?.apply(to: reader) }
        view.addSubview(text)
        return view
    }
}

extension NativeReaderRenderer {
    func makeCodePalette() -> NativeReaderCodeColors.Palette {
        var palette: NativeReaderCodeColors.Palette = [:]
        let kinds: [CodeSyntaxHighlighter.Kind] = [.keyword, .comment, .number, .string]
        for style in kinds {
            let inline = InlineStyle(bold: style == .keyword, italic: style == .comment, monospaced: true)
            var values = attributes(inline)
            let role: NativeReaderResources.Role = switch style {
            case .keyword: .accent
            case .comment: .secondaryText
            case .string: .string
            case .number: .number
            }
            values[.foregroundColor] = resources.color(role)
            palette[style] = values
        }
        return palette
    }

    func codeOverlay(_ text: NSAttributedString, language: String?, source: Range<Int>) -> NativeReaderOverlay {
        let display = NSMutableAttributedString(attributedString: text)
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byClipping
        display.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: display.length))
        let measure = NSMutableAttributedString(attributedString: display)
        let code = display.string
        if code.isEmpty || code.hasSuffix("\n") || code.hasSuffix("\u{2028}") {
            measure.append(NSAttributedString(string: " ", attributes: attributes(InlineStyle(monospaced: true))))
        }
        let padding = NativeReaderOverlay.codePadding
        let width = max(1, NativeReaderOverlayText.width(measure, matching: linePattern))
        let height = NativeReaderOverlayText.height(measure, width: width)
        let size = CGSize(width: width + padding.width * 2, height: height + padding.height * 2)
        let colors = language.map {
            NativeReaderCodeColors(block: codeHighlights.block(text: code, language: $0, source: source),
                                   palette: codePalette)
        }
        let content = NativeReaderOverlay.Code(text: code, language: language, display: display, colors: colors)
        return NativeReaderOverlay(content: .code(content), size: size, background: raisedPaper)
    }
}
