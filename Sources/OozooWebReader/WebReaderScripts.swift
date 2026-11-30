public enum WebReaderScripts {
    /// The reader's user script: "Select Table", the quote Copy of a selection, and the Copy menu of an item.
    public static func selectionCopyScript(origin: WebReaderImageOrigin) -> String {
        quoteCopyScript + "\n" + sourceCopyMenuScript(origin: origin)
    }

    private static let quoteCopyScript = """
    // The "Select Table" button selects the table after it. The page's CSP blocks inline handlers.
    document.addEventListener('click', event => {
        const button = event.target instanceof Element ? event.target.closest('button.select-table') : null;
        const table = button?.nextElementSibling?.querySelector('table');
        if (!table) return;
        event.preventDefault();
        const range = document.createRange();
        range.selectNode(table);
        const selection = getSelection();
        selection.removeAllRanges();
        selection.addRange(range);
    });
    document.addEventListener('copy', () => {
        const selection = getSelection();
        if (!selection?.rangeCount || selection.isCollapsed) return;
        const range = selection.getRangeAt(0);
        if (!document.querySelector('article')?.contains(range.commonAncestorContainer)) return;
        const container = document.createElement('div');
        container.append(range.cloneContents());
        let ancestor = range.commonAncestorContainer;
        if (ancestor.nodeType === Node.TEXT_NODE) ancestor = ancestor.parentElement;
        const wrappers = 'A,EM,STRONG,CODE,PRE,LI,OL,UL,BLOCKQUOTE,DEL';
        for (; ancestor && ancestor.tagName !== 'ARTICLE'; ancestor = ancestor.parentElement) {
            if (!ancestor.matches(wrappers)) continue;
            const wrapper = ancestor.cloneNode(false);
            wrapper.append(...container.childNodes);
            container.append(wrapper);
        }
        container.querySelectorAll('.saved-original, .select-table').forEach(node => node.remove());
        container.querySelectorAll('.reader-image-copy').forEach(node => node.replaceWith(...node.childNodes));
        // The reader marks an item that has a Copy menu. The quote carries no such marks.
        container.querySelectorAll('[data-copy]').forEach(node => {
            node.removeAttribute('data-copy');
            node.removeAttribute('tabindex');
        });
        const html = container.innerHTML;
        if (!html.trim()) return;
        // Let WebKit copy the selection first. Swift can then replace it with a Markdown quote.
        setTimeout(() => webkit.messageHandlers.copyQuote.postMessage({html}), 0);
    });
    """
}
