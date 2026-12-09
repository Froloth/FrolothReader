# FrolothReader

FrolothReader provides two read-only Markdown reader libraries for Apple platforms built on [FrolothMarkdown](https://github.com/Froloth/FrolothMarkdown). `FrolothWebReader` renders pages in an offline `WKWebView`, and `FrolothNativeReader` renders pages with TextKit 2 and CoreText.

Parsing for Markdown, LaTeX, code syntax, and Mermaid stays in `FrolothMarkdown`. `FrolothReader` handles layout, drawing, text selection, copy menus, heading navigation, and scroll position sync. Neither module is a text editor.

`Package.swift` declares iOS 26+ and macOS 26+ because `FrolothNativeReader` uses the iOS 26 and macOS 26 SwiftUI font APIs `Font.Context` and `Font.resolve(in:)`. `FrolothWebReader` source uses only iOS 16+ and macOS 13+ APIs. The package builds with Swift 6.2, includes 10 tests, and uses the MIT license.

## Architecture boundary

```text
Markdown / HTML
      │
      ▼
┌────────────────────────────────────────────────────────────┐
│ FrolothMarkdown (parsing & models, no UIKit/AppKit/WebKit) │
│   ReadingMarkdown · ReadingBlocks · LaTeX · Syntax · ...   │
└───────────────────────────┬────────────────────────────────┘
                            │
           ┌────────────────┴────────────────┐
           ▼                                 ▼
┌─────────────────────┐          ┌──────────────────────────┐
│  FrolothWebReader   │          │   FrolothNativeReader    │
│ Offline WKWebView   │          │ TextKit 2 + CoreText     │
│ Custom-scheme images│          │ SwiftDraw SVG + Overlays │
│ Position & copy UI  │          │ Position & copy UI       │
└─────────────────────┘          └──────────────────────────┘
```

| Product | Rendering engine | Platform |
| --- | --- | --- |
| `FrolothWebReader` | Offline `WKWebView` with custom-scheme image loading, copy menus, and reading position sync | iOS 26+ and macOS 26+ in manifest; source uses iOS 16+ and macOS 13+ APIs |
| `FrolothNativeReader` | Native TextKit 2 view, CoreText typesetting, SwiftDraw SVG, and attachment overlays | iOS 26+ and macOS 26+ |

## Installation

Add `FrolothReader` to your `Package.swift` and link only the reader product your app needs:

```swift
dependencies: [
    .package(url: "https://github.com/Froloth/FrolothReader.git", from: "0.4.0")
],
targets: [
    .target(
        name: "YourTarget",
        dependencies: [
            .product(name: "FrolothWebReader", package: "FrolothReader"),
            // or:
            // .product(name: "FrolothNativeReader", package: "FrolothReader"),
        ]
    )
]
```

## Quick start

### `FrolothWebReader`

Render Markdown into an offline `WKWebView` page with a custom image origin:

```swift
import FrolothWebReader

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

### `FrolothNativeReader`

Build a `ReadingBlocks` model and render a frozen `NativeReaderRenderedArticle` off the main actor:

```swift
import FrolothMarkdown
import FrolothNativeReader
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

## Host integration

### `FrolothWebReader`
1. Create a `WebReaderImageOrigin` and `WebReaderImageHandler` to serve authorized local images over a custom scheme.
2. Implement `WebReaderDelegate`, hold one `WebReaderSession` per view, and build the `WKWebView` with `session.configuration(images:)`.
3. Call `session.load(html:in:)` or `session.update(in:fontSize:headerInset:active:)`, and `session.cancel()` on teardown.
4. Customize colors and localized strings with `WebReaderTheme` and `WebReaderLabels`. Use `WebReaderScripts` for heading navigation and speech highlighting.

### `FrolothNativeReader`
1. Build `ReadingBlocks` from Markdown and provide `[String: NativeReaderImageFile]` keyed by model path.
2. Create `NativeReaderPosition` and `NativeReaderCodeHighlights`, and connect `NativeReaderPositionStore` and `NativeReaderPositionDelegate`.
3. Render `NativeReaderRenderConfiguration.render(_:images:codeHighlights:)` off the main actor.
4. Display the result in `NativeReaderSurface` with `NativeReaderResources`, `NativeReaderActions`, and `NativeReaderHeader`. Use `NativeReaderBitmap.renderedPNG` to export tables, formulas, or diagrams independently of viewport size.

## Testing

Run the test suite on macOS with Swift 6.2 or later:

```sh
swift test --no-parallel
```

## Related

- [FrolothMarkdown](https://github.com/Froloth/FrolothMarkdown) provides Swift libraries for GFM, LaTeX, code syntax, Mermaid, and document images.
- [FrolothHTML](https://github.com/Froloth/FrolothHTML) is a zero-dependency pure Swift HTML5 parser, Readability article extractor, and HTML-to-Markdown converter.
- [Devlog: Building Ribbonpage in 12 Days](https://oozoofrog.dev/blog/ribbonpage-12-day-devlog-en/)

## License

MIT. See [LICENSE](LICENSE).
