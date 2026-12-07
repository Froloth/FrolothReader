extension WebReaderScripts {
    static let savedLinks = """
    const saved = new Map(Object.entries(originals));
    document.addEventListener('click', event => {
        const link = event.target.closest?.('a[href]');
        if (!link) return;
        if (link.matches('[data-footnote-ref], [data-footnote-backref]')) {
            const id = decodeURIComponent(link.getAttribute('href').slice(1));
            const target = document.getElementById(id);
            if (!target) return;
            event.preventDefault();
            target.scrollIntoView();
            webkit.messageHandlers.readerLink.postMessage('');
        } else if (link.matches('.saved-original, .saved-link')) {
            event.preventDefault();
            const prefix = link.matches('.saved-link') ? '' : 'original:';
            webkit.messageHandlers.readerLink.postMessage(prefix + link.href);
        }
    });
    for (const link of document.querySelectorAll('article a[href]')) {
        if (!saved.has(link.href)) continue;
        link.classList.add('saved-link');
        const original = document.createElement('a');
        original.href = link.href;
        original.className = 'saved-original';
        original.setAttribute('aria-label', saved.get(link.href));
        original.title = saved.get(link.href);
        original.textContent = '↗\u{FE0E}';
        link.after(original);
    }
    """
}
