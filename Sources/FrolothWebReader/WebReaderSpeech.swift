public extension WebReaderScripts {
    private static let speechBlocks = "article p, article li, article h1, article h2, article h3, "
        + "article h4, article h5, article h6"

    static let speechTextScript = """
    Array.from(document.querySelectorAll('\(speechBlocks)'), node => {
        if (node.closest('pre, table, .footnotes')) return '';
        const copy = node.cloneNode(true);
        copy.querySelectorAll('img, .unavailable, [data-footnote-ref], .saved-original, ul, ol, p, pre, table')
            .forEach(child => child.remove());
        return copy.textContent.trim();
    })
    """

    static func speechHighlightScript(index: Int) -> String {
        """
        (() => {
            document.querySelector('.speaking')?.classList.remove('speaking');
            const paragraph = document.querySelectorAll('\(speechBlocks)')[\(index)];
            paragraph?.classList.add('speaking');
            paragraph?.scrollIntoView({block: 'center'});
        })();
        """
    }
}
