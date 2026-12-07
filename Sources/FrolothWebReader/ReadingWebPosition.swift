extension WebReaderScripts {
    public static let webReaderPositionScript = """
            (() => {
                const body = document.body;
                let inset = parseFloat(getComputedStyle(body).getPropertyValue('--reader-header')) || 0;
                const travel = () => document.documentElement.scrollHeight - innerHeight;
                const range = () => Math.max(0, travel() - inset);
                let timer;
                let scrolled = false;
                let placedOffset;
                let headerOffset;
                let wasInBody = false;
                let lastProgress;
                const article = document.querySelector('article');
                const updateHeader = (distance = scrollY) => {
                    const offset = Math.min(inset, Math.max(0, distance));
                    if (offset === headerOffset) return;
                    headerOffset = offset;
                    webkit.messageHandlers.readerHeaderOffset.postMessage(offset);
                };
                const fractionAt = (offset, span) => span ? Math.max(0, Math.min(1, (offset - inset) / span)) : 0;
                const updateProgress = (offset = scrollY) => {
                    const span = range();
                    // null hides the ribbon while the whole document fits the viewport.
                    const fraction = span > 0 ? fractionAt(offset, span) : null;
                    if (fraction === lastProgress) return;
                    lastProgress = fraction;
                    webkit.messageHandlers.readerScrollProgress.postMessage(fraction);
                };
                const place = offset => {
                    // WebKit can update scrollY after the script that requested the scroll returns.
                    placedOffset = Math.max(0, Math.min(travel(), offset));
                    scrollTo({top: placedOffset, behavior: 'instant'});
                };
                window.webReaderSetHeaderInset = height => {
                    if (height === inset) return;
                    const offset = scrollY === 0 ? 0 : Math.max(0, scrollY - inset + height);
                    inset = height;
                    body.style.setProperty('--reader-header', inset + 'px');
                    place(offset);
                    updateHeader(placedOffset);
                    updateProgress(placedOffset);
                };
                const headings = Array.from(article.querySelectorAll('[id^="heading-"]'));
                const idOf = node => Number(node.id.slice('heading-'.length));
                window.webReaderCurrentHeading = top => {
                    const current = headings.findLast(node => node.getBoundingClientRect().top <= top + 1);
                    return current ? idOf(current) : null;
                };
                // The reader sets the distance from the top of the page to the first line that it shows.
                let headingTop = 0;
                let reportedHeading;
                let selectedHeading;
                let selectedOffset;
                let headingTimer;
                // At the end, the section that shows last is current, and so is a section that a jump selected
                // while the page could not scroll far enough to put its heading at the top.
                const currentSection = (offset = scrollY) => {
                    if (selectedHeading !== undefined && Math.abs(offset - selectedOffset) <= 1) {
                        return selectedHeading;
                    }
                    selectedHeading = undefined;
                    if (range() > 0 && offset >= travel() - 1) return idOf(headings[headings.length - 1]);
                    return window.webReaderCurrentHeading(headingTop);
                };
                // The message body is the heading number, or null above the first heading. It repeats only
                // when the section changes.
                const reportHeading = (offset = scrollY) => {
                    headingTimer = undefined;
                    const id = currentSection(offset);
                    if (id === reportedHeading) return;
                    reportedHeading = id;
                    webkit.messageHandlers.readerCurrentHeading?.postMessage(id);
                };
                const scheduleHeading = () => {
                    if (!headings.length || headingTimer !== undefined) return;
                    headingTimer = setTimeout(() => reportHeading(), 0);
                };
                window.webReaderSetHeadingTop = top => {
                    headingTop = top;
                    scheduleHeading();
                };
                const onResize = () => {
                    updateProgress();
                    scheduleHeading();
                };
                const sizes = new ResizeObserver(onResize);
                sizes.observe(article);
                sizes.observe(body);
                addEventListener('resize', onResize);
                window.webReaderShowHeading = (id, top) => {
                    const node = document.getElementById('heading-' + id);
                    if (!node) return;
                    scrolled = true;
                    clearTimeout(timer);
                    body.style.setProperty('--reader-position-visibility', 'visible');
                    place(scrollY + node.getBoundingClientRect().top - top);
                    wasInBody = placedOffset > inset;
                    updateHeader(placedOffset);
                    updateProgress(placedOffset);
                    selectedHeading = id;
                    selectedOffset = placedOffset;
                    headingTop = top;
                    clearTimeout(headingTimer);
                    reportHeading(placedOffset);
                    const fraction = fractionAt(placedOffset, range());
                    webkit.messageHandlers.readingPosition.postMessage(fraction);
                };
                window.webReaderRestoreReadingPosition = fraction => {
                    body.style.setProperty('--reader-position-visibility', 'visible');
                    if (scrolled || scrollY !== 0) return false;
                    if (fraction > 0) place(inset + range() * fraction);
                    const distance = placedOffset ?? scrollY;
                    wasInBody = distance > inset;
                    updateHeader(distance);
                    updateProgress(distance);
                    return true;
                };
                addEventListener('scroll', () => {
                    updateHeader();
                    updateProgress();
                    scheduleHeading();
                    // WebKit can deliver the restored offset later and round it to a pixel.
                    if (Math.abs(scrollY - placedOffset) <= 1) return;
                    placedOffset = undefined;
                    scrolled = true;
                    const inBody = scrollY > inset;
                    if (!inBody && !wasInBody) return;
                    wasInBody = inBody;
                    clearTimeout(timer);
                    timer = setTimeout(() => {
                        const fraction = fractionAt(scrollY, range());
                        webkit.messageHandlers.readingPosition.postMessage(fraction);
                    }, 250);
                }, { passive: true });
            })();
            """
}
