---
name: frolothreader
description: Integrate FrolothReader's read-only Apple-platform Markdown readers (FrolothWebReader offline WKWebView and FrolothNativeReader TextKit 2 + CoreText) and build the FrolothHTML -> FrolothMarkdown (ReadingBlocks) -> FrolothReader pipeline with correct Swift 6.2 concurrency and custom-scheme image security.
---

# FrolothReader

Use this skill when adding or maintaining a read-only Markdown reader on iOS 26+ / macOS 26+ with `FrolothReader`, choosing between `FrolothWebReader` and `FrolothNativeReader`, or wiring the `FrolothHTML` -> `FrolothMarkdown` (`ReadingBlocks`) -> `FrolothReader` pipeline.

Read [docs/ai-reference.md](../../docs/ai-reference.md) for verified public API signatures and full examples, and [llms.txt](../../llms.txt) for a repository index.

## 1. Pick One Product

Link only the product you need in `Package.swift` (Swift 6.2, `.iOS(.v26), .macOS(.v26)`):

- **`FrolothWebReader`**: Offline `WKWebView` reader (`FrolothMarkdown` dependency only). Source uses iOS 16+ / macOS 13+ APIs even though the package manifest declares v26. Best for lightweight HTML/CSS layout, print/desktop templates, and WebKit selection.
- **`FrolothNativeReader`**: Native TextKit 2 + CoreText + SwiftDraw SVG reader (`FrolothMarkdown`, `FrolothMarkdownImage`, `FrolothLaTeX`, `FrolothMermaid`, `FrolothCodeSyntax`, `SwiftDraw`). Requires iOS 26+ / macOS 26+ (`Font.Context` and `Font.resolve(in:)`). Best for native scroll physics, interactive code/table/Mermaid overlays, translation anchor remapping, and `NativeReaderBitmap.renderedPNG(...)` export.

Neither product is a text editor; Markdown/LaTeX/Mermaid/syntax parsing stays in `FrolothMarkdown`.

## 2. Enforce Concurrency Boundaries

- **`FrolothWebReader`**:
  - `@MainActor`: `WebReaderDelegate`, `WebReaderSession`, `WebReaderImageHandler`, and `WebReaderScripts` view controls (`showHeading`, `setHeadingTop`, `setHeaderInset`, `setFontSize`).
  - Off-main-actor safe: `WebReaderTemplate.render(...)` and `Sendable` value types (`WebReaderTheme`, `WebReaderLabels`, `WebReaderImageOrigin`, `WebReaderImage`, `WebReaderCopyImage`).
  - Call `session.cancel()` and `webView.stopLoading()` on teardown.
- **`FrolothNativeReader`**:
  - Off `@MainActor`: construct `ReadingBlocks` (`FrolothMarkdown`) and call `NativeReaderRenderConfiguration.render(_:images:codeHighlights:)`.
  - Pass the frozen `NativeReaderRenderedArticle` (`@unchecked Sendable`) to `NativeReaderSurface` on `@MainActor`.
  - For a translated model, pass `translation: NativeReaderTranslation(...)` to `render(...)` off `@MainActor` (with `model` set to the revision). Copy then sends `NativeReaderCopyRequest.plainText`, VoiceOver speaks the translated language, and revisions replace the text in place without remounting unchanged overlays.
  - Keep `NativeReaderPosition`, `NativeReaderPositionDelegate`, `NativeReaderPositionStore`, `NativeReaderDisplay`, `NativeReaderVisibleSource`, `NativeReaderBitmap`, and internal `NativeReaderMountedOverlays` on `@MainActor`.

## 3. Configure Custom-Scheme Images (`FrolothWebReader`)

1. Construct `WebReaderImageOrigin(scheme:host:)` with a custom lowercase scheme (rejects `http`, `https`, `file`, `data`, `about`, `blob`, `javascript`).
2. Construct `WebReaderImageHandler(origin:resolve:)` on `@MainActor` (returns `nil` if `WKWebView.handlesURLScheme` already handles the scheme).
3. Build the `WKWebViewConfiguration` via `session.configuration(images:)` — this enforces `.nonPersistent()` storage, `allowsContentJavaScript = false`, and CSP `default-src 'none'; img-src <scheme>:; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'`.
4. Map image paths to URLs matching `origin` in `WebReaderTemplate.render(markdown:..., imageURL:)`; unmatched URLs become `<span class="unavailable">`.

## 4. End-to-End Pipeline (`FrolothHTML` -> `FrolothMarkdown` -> `FrolothReader`)

1. **`FrolothHTML`** (off `@MainActor`): `HTMLParser.parse(rawHTML)` -> `Readability.parse(document, url:)` -> `HTMLMarkdownConverter.convert(article.content, baseURL:).markdown`.
2. **`FrolothMarkdown`** (off `@MainActor`): `ReadingBlocks(markdown:baseURL:image:)` for native rendering (or pass Markdown straight to `WebReaderTemplate.render(markdown:...)` for web rendering).
3. **`FrolothReader`**:
   - Native: `NativeReaderRenderConfiguration.render(_:images:codeHighlights:)` off `@MainActor` -> `NativeReaderSurface` on `@MainActor`.
   - Web: `WebReaderTemplate.render(markdown:...)` -> `WebReaderSession.load(html:in:)` on `@MainActor`.

## 5. Verify Changes

Run tests on macOS without parallelism:

```sh
swift build
swift test --no-parallel
```
