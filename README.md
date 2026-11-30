# OozooReader

Two Swift reader libraries built on [OozooMarkdown](https://github.com/oozoofrog/OozooMarkdown). Add only the product your app needs.

| Product | Rendering engine | Platform |
| --- | --- | --- |
| `OozooWebReader` | Offline `WKWebView` with custom-scheme image loading, copy menus, and reading position sync | iOS 26+ / macOS 26+ (manifest); source uses iOS 16+ / macOS 13+ APIs |
| `OozooNativeReader` | Native TextKit 2 surface, CoreText typesetting, SwiftDraw SVG, and attachment overlays | iOS 26+ / macOS 26+ |

Use Swift 6.2 or later. The package manifest targets iOS 26 and macOS 26 because `OozooNativeReader` relies on iOS 26 / macOS 26 SwiftUI typography APIs (`Font.Context` / `resolve(in:)`).

## OozooWebReader

Render Markdown or prepared article HTML in an offline `WKWebView`.

```swift
import OozooWebReader

func articlePage(markdown: String, origin: WebReaderImageOrigin) -> String {
    WebReaderTemplate.render(markdown: markdown, origin: origin, theme: .init(fontSize: 18)).html
}
```

### Host integration

1. Choose a custom scheme and host with `WebReaderImageOrigin` and create a `WebReaderImageHandler` whose closure resolves authorized URLs to bytes and a MIME type.
2. Implement `WebReaderDelegate`, keep one `WebReaderSession` alive per view, and create the `WKWebView` with `session.configuration(images:)`.
3. Call `session.load(html:in:)` for a single page or `session.update(in:fontSize:headerInset:active:)` to track font size, header inset, and foreground state. Call `cancel()` at teardown.
4. Supply colors, font size, and localized labels through `WebReaderTheme` and `WebReaderLabels`.
5. Handle reading position, links, selection, and copy requests in `WebReaderDelegate`.
6. Use `WebReaderScripts` to navigate headings, collect speech text, and highlight the active paragraph.

## OozooNativeReader

A native Markdown reader using TextKit 2 for selection geometry, CoreText for typesetting, and SwiftDraw for SVG. Tables, code, equations, diagrams, and images occupy text attachment slots with viewport-mounted overlays.

### Host integration

1. Build `ReadingBlocks` from Markdown and supply `[String: NativeReaderImageFile]` keyed by model path.
2. Create a `NativeReaderPosition` and `NativeReaderCodeHighlights`, opening the position with `NativeReaderPositionStore` and `NativeReaderPositionDelegate`.
3. Create a `NativeReaderRenderConfiguration` and call its synchronous `render` method off the main actor.
4. Display the result with `NativeReaderSurface`, passing `NativeReaderResources` for semantic colors and localized labels, and handle links and `NativeReaderCopyRequest` in the host.
5. Supply a new model revision for translated blocks preserving original UTF-8 ranges, and call `show(headings:)` and `flush(waiting:)` as needed. Use `NativeReaderBitmap.renderedPNG` to export tables, formulas, or diagrams independently of viewport size.

## Tests

Run `swift test --no-parallel` from this directory on macOS.
