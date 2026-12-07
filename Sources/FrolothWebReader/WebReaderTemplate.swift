import Foundation
import FrolothMarkdown

public enum WebReaderTemplate {
    public enum Style: Sendable {
        case document, print, desktop
        case reader(headerInset: Double, awaitingPosition: Bool)
    }

    /// Converts Markdown using only the image addresses supplied by the host.
    public static func render(
        markdown: String, baseURL: URL? = nil, language: String? = nil, origin: WebReaderImageOrigin,
        theme: WebReaderTheme, style: Style = .reader(headerInset: 0, awaitingPosition: false),
        labels: WebReaderLabels = .init(), imageURL: (String) -> URL? = { _ in nil }
    ) -> (html: String, copyImages: Set<WebReaderCopyImage>) {
        var available: Set<String> = []
        let article = ReadingMarkdown.html(markdown, baseURL: baseURL, omittingImages: false) { path in
            guard let url = imageURL(path), origin.contains(url) else {
                return .html("<span class=\"unavailable\">\(ReadingMarkdown.escape(labels.missingImage))</span>")
            }
            available.insert(path)
            return .address(url.absoluteString)
        }
        let model = ReadingBlocks(markdown: markdown, baseURL: baseURL) { path in
            .init(path: path, isAvailable: available.contains(path))
        }
        return render(content: "<article>\(article.text)</article>", language: language, origin: origin,
                      theme: theme, style: style, labels: labels, model: model)
    }

    /// Wraps trusted, sanitized body HTML. Interactive pages use an article element and its matching Markdown model.
    public static func render(
        content: String, language: String? = nil, origin: WebReaderImageOrigin, theme: WebReaderTheme,
        style: Style, labels: WebReaderLabels = .init(), model: ReadingBlocks? = nil
    ) -> (html: String, copyImages: Set<WebReaderCopyImage>) {
        let css: String
        var menu: CopyMenu?
        var selectTable: String?
        switch style {
        case .document: css = ""
        case .print: css = printCSS
        case .desktop: css = macReaderCSS
        case let .reader(headerInset, awaitingPosition):
            var rules = webReaderCSS + "\nbody { --reader-header: \(headerInset)px; }"
            if awaitingPosition { rules += "\narticle { visibility: var(--reader-position-visibility, hidden); }" }
            #if os(macOS)
            rules += "\n" + macReaderCSS
            #endif
            css = rules
            selectTable = labels.selectTable
            let copyLabels = CopyMenuLabels(copy: labels.copy, source: labels.copySource, image: labels.copyImage)
            menu = CopyMenu(labels: copyLabels,
                            blocks: model?.webCopyBlocks ?? [], inlineCodes: model?.webCopyInlineCodes ?? [],
                            placeholders: model?.webCopyPlaceholders ?? [])
        }
        return pageHTML(theme: theme, content: content, language: language, origin: origin,
                        additionalCSS: css, selectTableLabel: selectTable, menu: menu)
    }

    private static let webReaderCSS = """
    /* The label is the accessible name. The text comes from it, so no selection or copy reaches it. */
    .select-table {
        display: block; margin: .6em 0 0 auto; min-block-size: 44px; padding: 0 .6em; border: 0;
        background: none; color: var(--accent); font: .8em system-ui, sans-serif;
        -webkit-user-select: none; user-select: none; -webkit-touch-callout: none;
    }
    .select-table::before { content: attr(aria-label); }
    .select-table:focus-visible { outline: 2px solid currentColor; outline-offset: -2px; border-radius: 6px; }
    .select-table + .table-scroll { margin-block-start: 0; }
    /* The Copy menu of a code block, diagram, formula or table. It is built when a context menu opens,
       and it is outside the article, so a selection never contains its label. */
    [data-copy] { -webkit-tap-highlight-color: transparent; }
    [data-copy]:focus-visible { outline: 2px solid var(--accent); outline-offset: 2px; }
    .reader-image-copy { display: inline-block; position: relative; max-width: 100%; line-height: 0;
                         -webkit-touch-callout: none; -webkit-user-select: none; user-select: none; }
    .reader-image-copy::after { content: ""; position: absolute; inset: 0; }
    .reader-image-copy > img { pointer-events: none; }
    #reader-copy-menu {
        position: fixed; left: 0; top: 0; z-index: 2147483647; display: flex; flex-direction: column;
        min-inline-size: 160px; padding: 4px; border: 1px solid var(--muted); border-radius: 12px;
        background: var(--raised); color: var(--ink); box-shadow: 0 6px 24px rgba(0, 0, 0, .28);
        font: 17px system-ui, sans-serif; -webkit-user-select: none; user-select: none;
        -webkit-touch-callout: none;
    }
    #reader-copy-menu button {
        display: block; min-block-size: 44px; padding: 0 14px; border: 0; border-radius: 8px;
        background: none; color: inherit; font: inherit; text-align: start; cursor: default;
    }
    #reader-copy-menu button:hover { background: var(--paper); }
    #reader-copy-menu button:focus-visible { outline: 2px solid var(--accent); outline-offset: -2px; }
    body { padding-inline: 22px; padding-block-start: calc(1em + var(--reader-header)); }
    .saved-original { opacity: 1; }
    /* Intrinsic width preserves 1 source pixel per CSS pixel until the image reaches the content width. */
    article > p > .image-caption {
        display: block; color: var(--muted); font: .7059em/1.4 system-ui, sans-serif;
    }
    article > p > .image-caption:not(:first-child) { margin-block-start: .35em; }
    """

    private static func pageHTML(
        theme: WebReaderTheme, content: String, language: String?, origin: WebReaderImageOrigin,
        additionalCSS: String, selectTableLabel: String? = nil,
        menu: CopyMenu? = nil
    ) -> (html: String, copyImages: Set<WebReaderCopyImage>) {
        let css = """
        \(theme.colorsCSS)
        body { max-width: 660px; margin: auto; padding: 1em; background: var(--paper); color: var(--ink);
               font: \(theme.fontSize)px/1.6 ui-serif, Georgia, serif; overflow-wrap: anywhere; }
        header { color: var(--muted); font-size: .9em; border-bottom: 1px solid var(--muted); padding-bottom: 1em; }
        header h1 { color: var(--ink); margin: 0 0 .3em; }
        h1, h2, h3, h4, h5, h6 { line-height: 1.2; }
        a { color: var(--accent); }
        .saved-original { margin-inline: .22em; font-size: .8em; opacity: .75; }
        :target, .speaking { background: var(--raised); }
        img { max-width: 100%; height: auto; }
        pre, table, .unavailable { background: var(--raised); }
        code { font-family: ui-monospace, monospace; }
        pre { padding: .7em; overflow: auto; white-space: pre; }
        table { border-collapse: collapse; }
        .table-scroll { overflow: auto; margin-block: 1em; }
        th, td { border: 1px solid var(--muted); padding: .3em .6em;
                 overflow-wrap: normal; word-break: keep-all; }
        li:has(> input[type="checkbox"]:first-child) { list-style-type: none; }
        li:has(> input[type="checkbox"]:first-child) > p:nth-child(2) { display: inline; }
        li > input[type="checkbox"] {
          inline-size: 1em; block-size: 1em; margin: 0 .25em 0 0; vertical-align: -.12em;
          accent-color: var(--accent);
        }
        blockquote { margin-inline: 0; border-inline-start: .2em solid var(--muted); padding-inline-start: 1em; }
        \(additionalCSS)
        """
        let prepared = Self.prepare(content, selectTableLabel: selectTableLabel, menu: menu)
        let copyItems = prepared.data.map {
            // WebKit drops script elements when page JavaScript is disabled in the reader.
            "<div hidden id=\"reader-copy-items\">\($0)</div>"
        } ?? ""
        let langAttr = language.map { " lang=\"\(ReadingMarkdown.escape($0))\"" } ?? ""
        let html = """
        <!doctype html><html\(langAttr)><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta http-equiv="Content-Security-Policy"
          content="default-src 'none'; img-src \(origin.scheme):; style-src 'unsafe-inline';
          base-uri 'none'; form-action 'none'">
        <style>\(css)</style></head><body>\(prepared.content)\(copyItems)</body></html>
        """
        return (html, prepared.copyImages)
    }

    private static let macReaderCSS = """
    :root { background: var(--paper); overflow-anchor: none; }
    .byline { display: flex; flex-wrap: wrap; gap: 0 .8em; }
    .byline span { max-width: 100%; }
    :root.webReader-scrolled::after {
        content: ""; position: fixed; inset: 0 0 auto; height: 12px; z-index: 1; pointer-events: none;
        background: linear-gradient(var(--paper), transparent);
    }
    .saved-original { opacity: 1; }
    a:focus-visible { outline: 2px solid currentColor; outline-offset: 2px; border-radius: 2px; }
    """

    private static let printCSS = """
    :root { color-scheme: light; --paper: #fff; --ink: #222; --muted: #444; --accent: #264c39; --raised: #eee; }
    html { -webkit-text-size-adjust: none; scrollbar-width: none; }
    body { padding: 0; }
    :root:lang(zh-Hans) body, :root:lang(zh) body { font-family: Georgia, "Songti SC", "PingFang SC", serif; }
    :root:lang(zh-Hant) body { font-family: Georgia, "Songti TC", "PingFang TC", serif; }
    :root:lang(ja) body { font-family: Georgia, "Hiragino Mincho ProN", "Hiragino Sans", serif; }
    :root:lang(ko) body { font-family: Georgia, "AppleMyungjo", "Apple SD Gothic Neo", serif; }
    img { max-height: 680px; object-fit: contain; }
    pre { white-space: pre-wrap; overflow-wrap: anywhere; }
    .table-scroll { overflow: hidden; }
    table { width: 100%; table-layout: fixed; }
    th, td { padding-inline: 0; overflow-wrap: anywhere; word-break: normal; }
    """
}
