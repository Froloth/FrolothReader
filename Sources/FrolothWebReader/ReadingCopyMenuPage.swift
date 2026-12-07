import Foundation
import FrolothMarkdown

struct CopyMenuLabels: Encodable {
    let copy: String
    let source: String
    let image: String
}

/// The Copy menu of one web reader page: its labels, and what each `pre`, `table` and inline math span copies.
struct CopyMenu {
    let labels: CopyMenuLabels
    let blocks: [ReadingWebCopyItem?]
    let inlineCodes: [ReadingWebCopyItem?]
    let placeholders: [ReadingWebCopyItem?]
}

struct PreparedContent {
    let content: String
    /// The JSON of `#reader-copy-items`. A web reader page always has it, also a page without items.
    let data: String?
    let copyImages: Set<WebReaderCopyImage>
}

private struct Tag {
    enum Name: String {
        case pre
        case table
        case code
        case placeholder = "span class=\"unavailable\""
    }

    enum Role {
        case block(Int)
        case inline(Int)
        case placeholder(Int)
        case other
    }

    let name: Name
    let isClosing: Bool
    let range: Range<String.Index>
    var role = Role.other
}

extension WebReaderTemplate {
    /// Wraps each `<table>` in a scroll container with its "Select Table" control, and marks each item that has
    /// a Copy menu with `data-copy`, the index of its entry in the page's JSON. The marked items are each `pre`
    /// and `table`, and each inline math span, in document order. A `pre` and a `table` are also focusable.
    /// The JSON also lists the Markdown of each placeholder of an unavailable image, in document order.
    /// If the HTML has another number of items than the model, or if the text of an inline math span differs from
    /// the model, no item of that kind is marked, because a menu must never copy the source of another item.
    static func prepare(_ content: String, selectTableLabel: String?, menu: CopyMenu?) -> PreparedContent {
        let control = selectTableLabel.map {
            "<button type=\"button\" class=\"select-table\" aria-label=\"\(ReadingMarkdown.escape($0))\"></button>"
        } ?? ""
        let tags = scanTags(in: content)
        let slots = Slots(tags: tags, content: content, menu: menu)
        var entries: [ReadingWebCopyItem] = []
        var placeholders: [String] = []
        var result = ""
        var wrapped: [Bool] = []
        var end = content.startIndex
        for tag in tags {
            result += content[end..<tag.range.lowerBound]
            end = tag.range.upperBound
            let literal = content[end...].first == ">"
            if tag.name == .table, tag.isClosing {
                result += content[tag.range]
                if wrapped.popLast() == true, literal {
                    result += ">" + "</div>"
                    end = content.index(after: end)
                }
                continue
            }
            if tag.name == .table {
                wrapped.append(literal)
                if literal { result += control + "<div class=\"table-scroll\">" }
            }
            result += content[tag.range]
            // A placeholder keeps its HTML. The script finds it by its position among the placeholders.
            if case let .placeholder(number) = tag.role {
                placeholders.append(slots.item(for: .placeholder(number))?.source ?? "")
                continue
            }
            guard let item = slots.item(for: tag.role) else { continue }
            result += " data-copy=\"\(entries.count)\""
            if case .block = tag.role { result += " tabindex=\"0\"" }
            entries.append(item)
        }
        result += content[end...]
        // A page without such items still has the data, because its local images have a menu.
        guard let menu else { return PreparedContent(content: result, data: nil, copyImages: []) }
        let images = entries.filter { $0.kind != .text }.map {
            WebReaderCopyImage(kind: $0.kind.rawValue, source: $0.source)
        }
        return PreparedContent(content: result, data: copyJSON(menu.labels, entries, placeholders),
                               copyImages: Set(images))
    }

    /// The items of the model for the tags of one page. A kind whose tags do not match the model has no items.
    private struct Slots {
        var blocks: [ReadingWebCopyItem?] = []
        var inlineCodes: [ReadingWebCopyItem?] = []
        var placeholders: [ReadingWebCopyItem?] = []

        init(tags: [Tag], content: String, menu: CopyMenu?) {
            guard let menu else { return }
            var spans: [Tag] = []
            var counts = (blocks: 0, inlines: 0, placeholders: 0)
            for tag in tags {
                switch tag.role {
                case .block: counts.blocks += 1
                case .inline: counts.inlines += 1; spans.append(tag)
                case .placeholder: counts.placeholders += 1
                case .other: break
                }
            }
            if menu.blocks.count == counts.blocks { blocks = menu.blocks }
            if menu.placeholders.count == counts.placeholders { placeholders = menu.placeholders }
            guard menu.inlineCodes.count == counts.inlines else { return }
            let matches = zip(spans, menu.inlineCodes).allSatisfy { span, item in
                item.map { WebReaderTemplate.codeText(after: span, in: content) == $0.source } ?? true
            }
            if matches { inlineCodes = menu.inlineCodes }
        }

        func item(for role: Tag.Role) -> ReadingWebCopyItem? {
            switch role {
            case let .block(number): number < blocks.count ? blocks[number] : nil
            case let .inline(number): number < inlineCodes.count ? inlineCodes[number] : nil
            case let .placeholder(number): number < placeholders.count ? placeholders[number] : nil
            case .other: nil
            }
        }
    }

    /// The opening tags of `pre` and `table` (blocks), of `code` outside a `pre` (inline spans) and of an image
    /// placeholder, with their numbers in document order. It also returns the closing tags of `table`.
    private static func scanTags(in content: String) -> [Tag] {
        var counts = (blocks: 0, inlines: 0, placeholders: 0)
        var preDepth = 0
        var tags: [Tag] = []
        for match in content.matches(of: #/<(/?)(pre|table|code|span class="unavailable")(?=[\s>])/#) {
            guard let name = Tag.Name(rawValue: String(match.output.2)) else { continue }
            var tag = Tag(name: name, isClosing: !match.output.1.isEmpty, range: match.range)
            switch (name, tag.isClosing) {
            case (.pre, false), (.table, false):
                tag.role = .block(counts.blocks)
                counts.blocks += 1
                preDepth += name == .pre ? 1 : 0
            case (.pre, true):
                preDepth = max(0, preDepth - 1)
                continue
            case (.code, false) where preDepth == 0:
                tag.role = .inline(counts.inlines)
                counts.inlines += 1
            case (.placeholder, false):
                tag.role = .placeholder(counts.placeholders)
                counts.placeholders += 1
            case (.table, true):
                break
            default:
                continue
            }
            tags.append(tag)
        }
        return tags
    }

    /// The text of the `<code>` element that starts at `tag`, as the model reads it.
    fileprivate static func codeText(after tag: Tag, in content: String) -> String? {
        guard let open = content[tag.range.upperBound...].firstIndex(of: ">"),
              let close = content[open...].firstRange(of: "</code>") else { return nil }
        return String(content[content.index(after: open)..<close.lowerBound])
            .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&amp;", with: "&")
    }

    private struct Entry: Encodable {
        let kind: String
        let source: String
    }

    private struct Payload: Encodable {
        let labels: CopyMenuLabels
        let items: [Entry]
        let placeholders: [String]
    }

    /// JSON for a `script` element. `<`, `>` and `&` are escaped, so no source can end the element.
    private static func copyJSON(
        _ labels: CopyMenuLabels, _ entries: [ReadingWebCopyItem], _ placeholders: [String]
    ) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let items = entries.map { Entry(kind: $0.kind.rawValue, source: $0.source) }
        let payload = Payload(labels: labels, items: items, placeholders: placeholders)
        guard let data = try? encoder.encode(payload),
              let json = String(data: data, encoding: .utf8) else { return nil }
        return json.replacingOccurrences(of: "<", with: "\\u003c").replacingOccurrences(of: ">", with: "\\u003e")
            .replacingOccurrences(of: "&", with: "\\u0026")
    }
}
