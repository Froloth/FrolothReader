extension WebReaderScripts {
    public static let macReaderScript = """
    addEventListener('scroll', () => {
        document.documentElement.classList.toggle('webReader-scrolled', scrollY > 0);
    }, { passive: true });
    window.webReaderSetReadingSize = (size, topInset) => {
        if (parseFloat(getComputedStyle(document.body).fontSize) === size) return;
        const inset = parseFloat(getComputedStyle(document.body).getPropertyValue('--reader-header')) || 0;
        const range = Math.max(0, document.documentElement.scrollHeight - innerHeight - inset);
        const fraction = range ? (scrollY - inset) / range : 0;
        const body = document.body.getBoundingClientRect();
        let anchor;
        let top;
        if (fraction > 0) {
            for (let y = topInset + 8; y < Math.min(topInset + 80, innerHeight); y += 8) {
                const caret = document.caretRangeFromPoint(body.left + body.width * 0.25, y);
                if (caret?.startContainer.nodeType !== Node.TEXT_NODE) continue;
                const rect = caret.getBoundingClientRect();
                if (rect.bottom <= topInset || rect.top >= innerHeight) continue;
                anchor = caret;
                top = rect.top;
                break;
            }
        }
        document.body.style.fontSize = size + 'px';
        if (anchor) {
            scrollBy(0, anchor.getBoundingClientRect().top - top);
        } else if (fraction > 0) {
            scrollTo(0, inset + Math.max(0, document.documentElement.scrollHeight - innerHeight - inset) * fraction);
        }
    };
    """
}
