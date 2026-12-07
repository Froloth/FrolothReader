/// A table, diagram or formula that the page offers to copy as an image.
public struct WebReaderCopyImage: Hashable, Sendable {
    /// `table`, `mermaid` or `math`.
    public let kind: String
    public let source: String

    public init(kind: String, source: String) {
        self.kind = kind
        self.source = source
    }
}
