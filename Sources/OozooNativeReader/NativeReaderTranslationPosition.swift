import Foundation

/// Gives the reading position to the translation, which requests the visible units first.
@MainActor
public final class NativeReaderVisibleSource {
    public init() {}

    public weak var position: NativeReaderPosition?

    /// The UTF-8 source offset of the text at the top of the reading area.
    public func offset() -> Int? { position?.visibleSourceOffset() }
}

extension NSAttributedString {
    /// The lowest source offset of the runs from `offset` to the end of its paragraph. List markers have no
    /// source, so the search continues past them. It returns `nil` when no run of the paragraph has a source.
    func readerSourceOffset(from offset: Int) -> Int? {
        guard length > 0 else { return nil }
        let start = min(max(0, offset), length - 1)
        let paragraph = (string as NSString).paragraphRange(for: NSRange(location: start, length: 0))
        var lowest: Int?
        enumerateAttribute(.readerSource, in: paragraph) { value, _, _ in
            guard let source = (value as? NSValue)?.rangeValue else { return }
            lowest = min(lowest ?? source.location, source.location)
        }
        return lowest
    }

    /// The start of the first paragraph whose source ends after `source`.
    func readerParagraphStart(after source: Int) -> Int? {
        var found: Int?
        enumerateAttribute(.readerSource, in: NSRange(location: 0, length: length)) { value, run, stop in
            guard let range = (value as? NSValue)?.rangeValue, NSMaxRange(range) > source else { return }
            found = run.location
            stop.pointee = true
        }
        guard let found else { return nil }
        return (string as NSString).paragraphRange(for: NSRange(location: found, length: 0)).location
    }
}

extension NativeReaderTextAnchor {
    /// The same paragraph in a text that shows another model of the article, such as its translation.
    /// The source ranges of both models are the same. A line inside a paragraph becomes the first line
    /// of the paragraph, because the lines of the other text break at other words.
    func remapped(from old: NSAttributedString, to new: NSAttributedString) -> Self {
        guard old.length > 0 else { return self }
        let start = min(offset, old.length - 1)
        let paragraph = (old.string as NSString).paragraphRange(for: NSRange(location: start, length: 0))
        guard let source = old.readerSourceOffset(from: paragraph.location),
              let target = new.readerParagraphStart(after: source) else { return self }
        return Self(offset: target, distance: offset == paragraph.location ? distance : 0)
    }
}
