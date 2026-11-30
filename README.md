# OozooReader

Two read-only Markdown reader libraries for Apple platforms — an offline `WKWebView` reader and a native TextKit 2 / CoreText reader — built on [OozooMarkdown](https://github.com/oozoofrog/OozooMarkdown).

- **Two products, one parsing layer**: pick `OozooWebReader` (offline `WKWebView`) or `OozooNativeReader` (TextKit 2 + CoreText + SwiftDraw SVG + viewport-mounted overlays).
- **Strict parsing vs. rendering boundary**: Markdown, LaTeX, syntax, and Mermaid parsing stay in `OozooMarkdown`; `OozooReader` only handles layout, drawing, and reading interaction.
- **Read-only by design**: built for reading, selection, copy menus, heading navigation, and scroll position sync — not text editing.
- **Platform requirements**: `Package.swift` declares iOS 26+ / macOS 26+ because `OozooNativeReader` uses iOS 26 / macOS 26 SwiftUI typography APIs (`Font.Context` / `Font.resolve(in:)`). `OozooWebReader`'s source itself only requires iOS 16+ / macOS 13+ APIs.
- **Swift 6.2 · 10 tests · MIT licensed**.

## Architecture Boundary

```text
Markdown / HTML
      │
      ▼
┌──────────────────────────────────────────────────────────┐
│ OozooMarkdown (parsing & models, no UIKit/AppKit/WebKit) │
│  ReadingMarkdown · ReadingBlocks · LaTeX · Syntax · ...  │
└───────────────────────────┬──────────────────────────────┘
                            │
           ┌────────────────┴────────────────┐
           ▼                                 ▼
┌─────────────────────┐          ┌──────────────────────────┐
│   OozooWebReader    │          │    OozooNativeReader     │
│ Offline WKWebView   │          │ TextKit 2 + CoreText     │
│ Custom-scheme images│          │ SwiftDraw SVG + Overlays │
│ Position & copy UI  │          │ Position & copy UI       │
└─────────────────────┘          └──────────────────────────┘
```

| Product | Rendering engine | Platform |
| --- | --- | --- |
| `OozooWebReader` | Offline `WKWebView` with custom-scheme image loading, copy menus, and reading position sync | iOS 26+ / macOS 26+ (manifest); source uses iOS 16+ / macOS 13+ APIs |
| `OozooNativeReader` | Native TextKit 2 surface, CoreText typesetting, SwiftDraw SVG, and attachment overlays | iOS 26+ / macOS 26+ |

## Installation

Add `OozooReader` to your `Package.swift` and link only the reader product your app needs:

```swift
dependencies: [
    .package(url: "https://github.com/oozoofrog/OozooReader.git", from: "0.1.0")
],
targets: [
    .target(
        name: "YourTarget",
        dependencies: [
            .product(name: "OozooWebReader", package: "OozooReader"),
            // or:
            // .product(name: "OozooNativeReader", package: "OozooReader"),
        ]
    )
]
```

## Quick Start

### `OozooWebReader`

Render Markdown into an offline `WKWebView` page with a custom image origin:

```swift
import OozooWebReader

func makeArticleHTML(markdown: String) -> String? {
    guard let origin = WebReaderImageOrigin(scheme: "reader-img", host: "article") else { return nil }
    let page = WebReaderTemplate.render(
        markdown: markdown,
        origin: origin,
        theme: WebReaderTheme(fontSize: 18)
    )
    return page.html
}
```

### `OozooNativeReader`

Build a `ReadingBlocks` model and render a frozen `NativeReaderRenderedArticle` off the main actor:

```swift
import OozooMarkdown
import OozooNativeReader
import SwiftUI

func renderArticle(markdown: String, fontContext: Font.Context, width: CGFloat) -> NativeReaderRenderedArticle {
    let blocks = ReadingBlocks(markdown: markdown) { _ in nil }
    let configuration = NativeReaderRenderConfiguration(
        typography: NativeReaderTypography(),
        baseSize: NativeReaderTypography.defaultBodySize,
        locale: .current,
        colorScheme: .light,
        fontContext: fontContext,
        width: width,
        displayScale: 2
    )
    return configuration.render(blocks, images: [:], codeHighlights: NativeReaderCodeHighlights())
}
```

## Host Integration

### `OozooWebReader`
1. Create a `WebReaderImageOrigin` and `WebReaderImageHandler` to serve authorized local images over a custom scheme.
2. Implement `WebReaderDelegate`, hold one `WebReaderSession` per view, and build the `WKWebView` with `session.configuration(images:)`.
3. Call `session.load(html:in:)` or `session.update(in:fontSize:headerInset:active:)`, and `session.cancel()` on teardown.
4. Customize colors and localized strings via `WebReaderTheme` and `WebReaderLabels`; use `WebReaderScripts` for heading navigation and speech highlighting.

### `OozooNativeReader`
1. Build `ReadingBlocks` from Markdown and provide `[String: NativeReaderImageFile]` keyed by model path.
2. Create `NativeReaderPosition` and `NativeReaderCodeHighlights`, wiring `NativeReaderPositionStore` and `NativeReaderPositionDelegate`.
3. Render `NativeReaderRenderConfiguration.render(_:images:codeHighlights:)` off the main actor.
4. Display the result in `NativeReaderSurface` with `NativeReaderResources`, `NativeReaderActions`, and `NativeReaderHeader`. Use `NativeReaderBitmap.renderedPNG` to export tables, formulas, or diagrams independently of viewport size.

## Testing

Run the test suite on macOS with Swift 6.2 or later:

```sh
swift test --no-parallel
```

## Related

- [OozooMarkdown](https://github.com/oozoofrog/OozooMarkdown) — Modular Swift libraries for GFM, LaTeX, code syntax, Mermaid, and document images.
- [OozooHTML](https://github.com/oozoofrog/OozooHTML) — Zero-dependency pure Swift HTML5 parser, Readability article extractor, and HTML-to-Markdown converter.
- [Devlog: Building Ribbonpage in 12 Days](https://oozoofrog.dev/blog/ribbonpage-12-day-devlog-en/)

## License

MIT. See [LICENSE](LICENSE).
