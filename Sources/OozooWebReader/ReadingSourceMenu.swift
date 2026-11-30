extension WebReaderScripts {
    /// The Copy menu of the web reader. The page has no Copy button. A context menu on a code block, diagram,
    /// formula or table opens one transient menu outside the article. The page CSP blocks inline scripts,
    /// so the app injects this script. The page data is the JSON in `#reader-copy-items`:
    /// the labels, and for each element with `data-copy`, its `kind` and its original `source`.
    ///
    /// - A code block has one action: Copy. It posts the source to `copySource` as a `String`.
    /// - A table, a diagram and a formula have Copy Source (`copySource`) and Copy Image
    ///   (`copyImage`, `{kind: 'table' | 'mermaid' | 'math', source}`).
    /// - A local image has Copy Image (`copyImage`, `{kind: 'image', source}`, the address of the image). The system
    ///   menu of an image cannot read the pixels of an address of the app. A click on the link of a linked image
    ///   still opens the link.
    /// - A placeholder of an unavailable image that is not in a link has Copy, for the Markdown of the image.
    /// - A link, any other image, a button and a context menu on selected text keep the system menu.
    ///
    /// A page with no table, code or formula has the same script data, so a page of images has the menu.
    static func sourceCopyMenuScript(origin: WebReaderImageOrigin) -> String {
        "\(copyMenu)('\(origin.prefix)');"
    }

    private static let copyMenu = #"""
    (prefix => {
        const article = document.querySelector('article');
        const store = document.getElementById('reader-copy-items');
        if (!article || !store) return;
        let data;
        try { data = JSON.parse(store.textContent); } catch { return; }
        const labels = data.labels;
        const entryOf = element => data.items[Number(element.dataset.copy)];
        const nativeSelector = 'a[href], img, video, audio, button, input, select, textarea';
        const localImage = source => source.startsWith(prefix) && /^[^/?#]+$/.test(source.slice(prefix.length));
        // The wrapper receives the hold before WebKit's image preview or Live Text takes the gesture.
        for (const image of article.querySelectorAll('img')) {
            if (!localImage(image.getAttribute('src') ?? '')) continue;
            const wrapper = document.createElement('span');
            wrapper.className = 'reader-image-copy';
            image.replaceWith(wrapper);
            wrapper.append(image);
        }
        let menu = null;
        let owner = null;
        let current = null;
        let press = null;
        let ignoreClickUntil = 0;
        let openScroll = [0, 0];
        const elementOf = node => (node instanceof Element ? node : node?.parentElement);
        const itemAt = node => {
            const item = elementOf(node)?.closest('[data-copy]');
            return item && article.contains(item) && entryOf(item) ? item : null;
        };
        const isNative = node => !!elementOf(node)?.closest(nativeSelector);
        const imageAt = node => {
            const element = elementOf(node);
            const image = element?.closest('img') ?? element?.closest('.reader-image-copy')?.querySelector('img');
            const source = image?.getAttribute('src') ?? '';
            if (!image || !article.contains(image) || !localImage(source)) return null;
            return {element: image, entry: {kind: 'image', source}};
        };
        // The markup of a placeholder has no mark. It is the `n`th placeholder of the page and of the data.
        const placeholders = [...article.querySelectorAll('.unavailable')];
        const placeholderAt = node => {
            const element = elementOf(node)?.closest('.unavailable');
            const source = data.placeholders?.[placeholders.indexOf(element)];
            const matches = placeholders.length === data.placeholders?.length;
            return matches && source ? {element, entry: {kind: 'text', source}} : null;
        };
        // The element and the entry of what a context menu on `node` copies, or null for the system menu.
        const targetAt = node => {
            const image = imageAt(node);
            if (image) return image;
            if (isNative(node)) return null;
            const placeholder = placeholderAt(node);
            if (placeholder) return placeholder;
            const item = itemAt(node);
            return item ? {element: item, entry: entryOf(item)} : null;
        };
        // A context menu on selected text keeps the system menu, so the quote Copy stays available.
        const inSelection = event => {
            const selection = getSelection();
            if (!selection || selection.isCollapsed || !selection.rangeCount) return false;
            if (!selection.containsNode(event.target, true)) return false;
            const caret = document.caretRangeFromPoint?.(event.clientX, event.clientY);
            if (!caret) return false;
            for (let index = 0; index < selection.rangeCount; index++) {
                if (selection.getRangeAt(index).isPointInRange(caret.startContainer, caret.startOffset)) return true;
            }
            return false;
        };
        const close = restoreFocus => {
            if (!menu) return;
            const hadFocus = menu.contains(document.activeElement);
            const previous = owner;
            menu.remove();
            menu = null;
            owner = null;
            current = null;
            if (restoreFocus && hadFocus && previous?.isConnected && previous.tabIndex >= 0) {
                previous.focus({preventScroll: true});
            }
        };
        const activate = action => {
            if (!menu || !current) return;
            const entry = current;
            close(true);
            if (action === 'image' && entry.kind !== 'text') {
                webkit.messageHandlers.copyImage?.postMessage({kind: entry.kind, source: entry.source});
            } else if (action !== 'image') {
                webkit.messageHandlers.copySource.postMessage(entry.source);
            }
        };
        const open = (target, x, y, aboveFinger) => {
            close(false);
            const entry = target.entry;
            const actions = entry.kind === 'text' ? [['copy', labels.copy]]
                : entry.kind === 'image' ? [['image', labels.image]]
                : [['source', labels.source], ['image', labels.image]];
            menu = document.createElement('div');
            menu.id = 'reader-copy-menu';
            menu.setAttribute('role', 'menu');
            owner = target.element;
            current = entry;
            for (const [action, label] of actions) {
                const button = document.createElement('button');
                button.type = 'button';
                button.setAttribute('role', 'menuitem');
                button.setAttribute('aria-label', label);
                button.dataset.action = action;
                button.textContent = label;
                menu.append(button);
            }
            // The menu keeps the selection and the focus of the page until an item is chosen.
            menu.addEventListener('mousedown', event => event.preventDefault());
            menu.addEventListener('click', event => {
                const button = event.target.closest?.('[role="menuitem"]');
                if (!button) return;
                event.preventDefault();
                activate(button.dataset.action);
            });
            document.body.append(menu);
            const rect = menu.getBoundingClientRect();
            const margin = 8;
            const above = y - rect.height - 24;
            const top = aboveFinger ? (above >= margin ? above : y + 24) : y;
            menu.style.left = Math.max(margin, Math.min(x, innerWidth - rect.width - margin)) + 'px';
            menu.style.top = Math.max(margin, Math.min(top, innerHeight - rect.height - margin)) + 'px';
            openScroll = [scrollX, scrollY];
            menu.firstElementChild.focus({preventScroll: true});
        };
        const outside = event => !!menu && !menu.contains(event.target);
        const cancelPress = () => {
            if (press) clearTimeout(press.timer);
            press = null;
        };

        document.addEventListener('contextmenu', event => {
            cancelPress();
            const target = targetAt(event.target);
            if (!target || inSelection(event)) {
                close(false);
                return;
            }
            event.preventDefault();
            open(target, event.clientX, event.clientY, false);
        });
        // Click, touch, scroll, resize and focus elsewhere dismiss the menu.
        for (const type of ['pointerdown', 'mousedown', 'focusin']) {
            window.addEventListener(type, event => { if (outside(event)) close(false); }, true);
        }
        for (const type of ['touchstart', 'wheel']) {
            const options = {capture: true, passive: true};
            window.addEventListener(type, event => { if (outside(event)) close(false); }, options);
        }
        window.addEventListener('click', event => {
            if (performance.now() < ignoreClickUntil) {
                // The click that follows a long press must not open the link of a linked image.
                if (elementOf(event.target)?.closest('a[href]')) {
                    event.preventDefault();
                    event.stopImmediatePropagation();
                }
                return;
            }
            if (outside(event)) close(false);
        }, true);
        // A scroll event can arrive after the menu opened, for a scroll that came before it. Only a scroll that
        // moved the page since then dismisses the menu.
        window.addEventListener('scroll', event => {
            if (!outside(event)) return;
            if (event.target === document && scrollX === openScroll[0] && scrollY === openScroll[1]) return;
            close(false);
        }, true);
        window.addEventListener('resize', () => close(false));
        window.addEventListener('keydown', event => {
            if (menu) {
                const items = [...menu.querySelectorAll('[role="menuitem"]')];
                const index = items.indexOf(document.activeElement);
                if (event.key === 'Escape') {
                    event.preventDefault();
                    close(true);
                } else if (event.key === 'Tab') {
                    close(true);
                } else if (['ArrowDown', 'ArrowUp', 'Home', 'End'].includes(event.key)) {
                    event.preventDefault();
                    const step = event.key === 'ArrowDown' ? 1 : -1;
                    const next = event.key === 'Home' ? 0 : event.key === 'End' ? items.length - 1
                        : (Math.max(index, 0) + step + items.length) % items.length;
                    items[next]?.focus({preventScroll: true});
                }
                return;
            }
            // The menu key, Shift-F10 and Control-Return open the menu of the focused item, or of the item
            // that holds the selection.
            const active = document.activeElement;
            const onItem = !!active && active !== document.body && active.matches('[data-copy]');
            const opens = event.key === 'ContextMenu' || (event.key === 'F10' && event.shiftKey)
                || (event.key === 'Enter' && event.ctrlKey && onItem);
            if (!opens) return;
            const origin = active && active !== document.body ? active : getSelection()?.focusNode;
            const item = itemAt(origin);
            if (!item || isNative(origin)) return;
            event.preventDefault();
            const rect = item.getBoundingClientRect();
            open({element: item, entry: entryOf(item)}, Math.max(rect.left, 0) + 12, Math.max(rect.top, 0) + 12, false);
        }, true);

        // A long press opens the menu where the system opens no menu and starts no text selection.
        document.addEventListener('touchstart', event => {
            cancelPress();
            const target = event.touches.length === 1 ? targetAt(event.target) : null;
            if (!target) return;
            const touch = event.touches[0];
            const timer = setTimeout(() => {
                const pressed = press;
                press = null;
                if (!pressed || !getSelection()?.isCollapsed) return;
                ignoreClickUntil = performance.now() + 700;
                open(pressed.target, pressed.x, pressed.y, true);
            }, 600);
            press = {target, x: touch.clientX, y: touch.clientY, timer};
        }, {passive: true});
        document.addEventListener('touchmove', event => {
            const touch = event.touches[0];
            if (press && touch && Math.hypot(touch.clientX - press.x, touch.clientY - press.y) > 10) cancelPress();
        }, {passive: true});
        for (const type of ['touchend', 'touchcancel']) {
            document.addEventListener(type, cancelPress, {passive: true});
        }
    })
    """#
}
