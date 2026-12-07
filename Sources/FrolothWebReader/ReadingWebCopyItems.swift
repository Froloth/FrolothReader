import FrolothMarkdown

/// An item of the web reader that has a Copy menu (request, 2026-11-27).
struct ReadingWebCopyItem: Sendable, Equatable {
    enum Kind: String, Sendable {
        /// A code block or a raw HTML `pre`. Its menu has one Copy action for the text.
        case text
        /// A table. Its menu copies the source or a rendered image.
        case table
        /// A Mermaid diagram.
        case mermaid
        /// Display math or inline math.
        case math
    }

    let kind: Kind
    let source: String
}

extension ReadingBlocks {
    /// The original sources in the order that their blocks appear in the web reader.
    public var copyControlSources: [String?] {
        webCopyBlocks.map { $0?.source }
    }

    /// One entry for each `pre` and each `table` of the reader's HTML, in the order of `copyControlSources`.
    /// An item without a source, such as an empty `pre`, has `nil`.
    var webCopyBlocks: [ReadingWebCopyItem?] {
        var result: [ReadingWebCopyItem?] = []
        func visit(_ blocks: [ReadingBlock]) {
            for block in blocks {
                switch block.kind {
                case let .code(code):
                    let kind: ReadingWebCopyItem.Kind = code.language?.lowercased() == "mermaid" ? .mermaid : .text
                    result.append(item(kind, copySource(of: block)))
                case .preformatted:
                    result.append(item(.text, copySource(of: block)))
                case .math:
                    result.append(item(.math, copySource(of: block)))
                case let .table(table):
                    result.append(item(.table, copySource(of: block)))
                    visit((table.caption ?? []) + table.rows.flatMap { $0.cells.flatMap(\.blocks) })
                case let .list(list):
                    for entry in list.items { visit(entry.blocks) }
                case let .quote(children):
                    visit(children)
                case .heading, .paragraph, .plain, .rule:
                    break
                }
            }
        }
        visit(blocks)
        for footnote in footnotes { visit(footnote.blocks) }
        return result
    }

    /// One entry for each `<code>` element of the reader's HTML that is not inside a `pre`, in document order.
    /// Inline math has its TeX. A code span has `nil`. The HTML renders inline math as a code span.
    var webCopyInlineCodes: [ReadingWebCopyItem?] {
        var result: [ReadingWebCopyItem?] = []
        forEachInline { inline in
            switch inline.kind {
            case .code, .styled(.code, _):
                result.append(nil)
                return true
            case let .math(tex):
                result.append(ReadingWebCopyItem(kind: .math, source: tex))
                return true
            default:
                return false
            }
        }
        return result
    }

    /// One entry for each placeholder of an image that the reader cannot show, in document order. The entry has
    /// the Markdown of the image, so that the reference and the description stay copyable.
    /// The HTML renders the placeholder as `<span class="unavailable">`.
    var webCopyPlaceholders: [ReadingWebCopyItem?] {
        var result: [ReadingWebCopyItem?] = []
        forEachInline { inline in
            guard case let .image(image) = inline.kind, image.showsPlaceholder else { return false }
            result.append(item(.text, markdown(in: inline.range)))
            return true
        }
        return result
    }

    /// Visits the inlines outside `pre` elements in document order, as the reader's HTML lists them.
    /// `visit` returns `true` to skip the children of an inline.
    private func forEachInline(_ visit: (ReadingInline) -> Bool) {
        func visitInlines(_ inlines: [ReadingInline]) {
            for inline in inlines where !visit(inline) {
                switch inline.kind {
                case let .styled(_, children), let .link(_, children): visitInlines(children)
                default: break
                }
            }
        }
        func visitBlocks(_ blocks: [ReadingBlock]) {
            for block in blocks {
                switch block.kind {
                case let .heading(_, inlines), let .paragraph(inlines), let .plain(inlines):
                    visitInlines(inlines)
                case let .table(table):
                    visitBlocks((table.caption ?? []) + table.rows.flatMap { $0.cells.flatMap(\.blocks) })
                case let .list(list):
                    for entry in list.items { visitBlocks(entry.blocks) }
                case let .quote(children):
                    visitBlocks(children)
                case .code, .preformatted, .math, .rule:
                    break
                }
            }
        }
        visitBlocks(blocks)
        for footnote in footnotes { visitBlocks(footnote.blocks) }
    }

    private func item(_ kind: ReadingWebCopyItem.Kind, _ source: String?) -> ReadingWebCopyItem? {
        source.flatMap { $0.isEmpty ? nil : ReadingWebCopyItem(kind: kind, source: $0) }
    }
}
