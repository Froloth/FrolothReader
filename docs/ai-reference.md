# FrolothReader AI Technical Reference

Verified against `Package.swift`, `README.md`, `Sources/FrolothWebReader/`, and `Sources/FrolothNativeReader/`.

## 1. Package Overview & Platform Requirements

- **Swift tools version**: `6.2`
- **Declared platforms**: `.iOS(.v26)`, `.macOS(.v26)`
- **Dependencies**:
  - `FrolothMarkdown` (`https://github.com/Froloth/FrolothMarkdown.git`, `from: "0.3.1"`):
    - `FrolothWebReader` links `FrolothMarkdown` only.
    - `FrolothNativeReader` links `FrolothMarkdown`, `FrolothMarkdownImage`, `FrolothLaTeX`, `FrolothMermaid`, `FrolothCodeSyntax`.
  - `SwiftDraw` (`https://github.com/swhitty/SwiftDraw`, `from: "0.30.0"`): linked by `FrolothNativeReader` only.
- **Scope**: Read-only Markdown readers (layout, drawing, selection, copy menus, heading navigation, speech highlighting, scroll position sync). Parsing stays in `FrolothMarkdown`. Neither product is a text editor.

### Choosing a Product

Link **only** the product your target needs in `Package.swift`:

| Product | Engine | Dependencies | Platform Notes | Best For |
| --- | --- | --- | --- | --- |
| `FrolothWebReader` | Offline `WKWebView` with custom-scheme image serving and injected JS scripts | `FrolothMarkdown` | Manifest declares iOS 26+ / macOS 26+; source uses iOS 16+ / macOS 13+ APIs | Lightweight HTML/CSS rendering, print/desktop styles, WebKit-backed text selection |
| `FrolothNativeReader` | Native TextKit 2 (`NSTextView`/`UITextView`) + CoreText + SwiftDraw SVG + SwiftUI `NativeReaderSurface` | `FrolothMarkdown` (all 5 products) + `SwiftDraw` | Requires iOS 26+ / macOS 26+ (`Font.Context` and `Font.resolve(in:)`) | Native scroll physics, CoreText math/tables/Mermaid overlays, translation position remapping, PNG bitmap export |

---

## 2. Concurrency & Isolation Contracts

### `FrolothWebReader`

| Symbol | Isolation / Sendability | Usage Rule |
| --- | --- | --- |
| `WebReaderTemplate` (`render(...)`, `Style`) | Non-isolated / `Style: Sendable` | Safe to render Markdown or body HTML off the main actor. |
| `WebReaderTheme`, `WebReaderTheme.Colors`, `WebReaderLabels`, `WebReaderImageOrigin`, `WebReaderImage`, `WebReaderCopyImage` | `Sendable` value types | Safe to create and pass across actors. |
| `WebReaderDelegate` | `@MainActor` (`AnyObject`) | Conform on `@MainActor`. Receives events, lifecycle callbacks, saved-link label lookups, and async `readingPosition()`. |
| `WebReaderSession` | `@MainActor` (`NSObject`) | Hold one instance per `WKWebView` on `@MainActor`. Call `cancel()` on teardown. |
| `WebReaderImageHandler` | `@MainActor` (`WKURLSchemeHandler`) | Create on `@MainActor` and pass to `session.configuration(images:)`. |
| `WebReaderScripts` view controls (`showHeading`, `setHeadingTop`, `setHeaderInset`, `setFontSize`) | `@MainActor` | Call on `@MainActor` with the live `WKWebView`. |
| `WebReaderScripts` string builders (`selectionCopyScript(origin:)`, `webReaderPositionScript`, `macReaderScript`, `speechTextScript`, `speechHighlightScript(index:)`) | Non-isolated | Pure JS strings/builders. |

### `FrolothNativeReader`

**Primary rendering contract**: Build `ReadingBlocks` (`FrolothMarkdown`) and call `NativeReaderRenderConfiguration.render(_:images:codeHighlights:)` **off the main actor** (e.g., `Task.detached` or a background actor). The worker owns the renderer and mutable buffers and returns a frozen `NativeReaderRenderedArticle` (`@unchecked Sendable`). Pass that frozen article to `NativeReaderSurface` on `@MainActor`, which installs it into TextKit 2 storage.

| Symbol | Isolation / Sendability | Usage Rule |
| --- | --- | --- |
| `NativeReaderRenderConfiguration` | `Equatable, Sendable` | Capture `Font.Context` (`@Environment(\.fontResolutionContext)` or `EnvironmentValues().fontResolutionContext`), then run `render(_:images:codeHighlights:)` off `@MainActor`. |
| `NativeReaderRenderedArticle` | `@unchecked Sendable` | Immutable/frozen render output passed from background worker to `NativeReaderSurface` on `@MainActor`. Carries the `NativeReaderTranslation` it was rendered with (`translation`, `nil` for the original). |
| `NativeReaderTranslation` | `Sendable, Equatable` value | Pass to `render(_:images:codeHighlights:translation:)` off `@MainActor` when `blocks` is a translated model; read `language(of:)` / `isTranslated(range:)` anywhere (for example, for heading languages in the host's contents). |
| `NativeReaderTypography`, `NativeReaderImageFile`, `NativeReaderResources`, `NativeReaderCodeHighlights` | `Sendable` | Safe to pass into background renders and SwiftUI view state. Note `NativeReaderResources` compares by reference (`===`). |
| `NativeReaderSVG.intrinsicSize(at:)` | `nonisolated` | Thread-safe (`NSCache`-backed) SVG size probing off `@MainActor`. |
| `NativeReaderBitmap.firstTable(in:)`, `bitmap(at:width:)`, `png(_:)` | `nonisolated` | Safe off `@MainActor`. |
| `NativeReaderBitmap` (`renderedPNG(...)`) | `@MainActor` | Call from `@MainActor` (internal parsing/PNG encoding hops to `Task.detached`). |
| `NativeReaderSurface` (`View`), `NativeReaderPosition`, `NativeReaderPositionDelegate`, `NativeReaderPositionStore`, `NativeReaderDisplay`, `NativeReaderVisibleSource` | `@MainActor` | UI / scroll / heading / position state owned on `@MainActor`. |
| `NativeReaderActions.copy`, `NativeReaderHeader.install` / `replacingText` (iOS) | `@MainActor` closures | Invoked on `@MainActor`. `NativeReaderActions.logRender` is `@Sendable` (called from background image-patch workers). |
| `NativeReaderMountedOverlays` (internal) | `@MainActor` | Internal overlay mount coordinator inside `FrolothNativeReader`; must stay `@MainActor`-isolated. |

---

## 3. `FrolothWebReader` API & Custom-Scheme Image Setup

### Security & Custom-Scheme Rules

1. **`WebReaderImageOrigin(scheme:host:)`** validates:
   - `scheme` matches `#/[a-z][a-z0-9+.\-]*/#` and is **not** one of `http`, `https`, `file`, `data`, `about`, `blob`, `javascript`.
   - `host` matches `#/[a-z0-9]+(?:[.\-][a-z0-9]+)*/#`.
   - Matching URLs must have exact `scheme`, exact `host`, and no `user`, `password`, or `port`.
2. **`WebReaderImageHandler(origin:resolve:)`** returns `nil` if `WKWebView.handlesURLScheme(origin.scheme)` is `true`.
3. **`WebReaderImageHandler.configuration()`** (used internally by `WebReaderSession.configuration(images:reportFirstDraw:)`) enforces:
   - `configuration.websiteDataStore = .nonPersistent()`
   - `configuration.defaultWebpagePreferences.allowsContentJavaScript = false`
   - `configuration.setURLSchemeHandler(self, forURLScheme: origin.scheme)`
4. **`WebReaderTemplate`** injects a strict Content-Security-Policy meta tag:
   `default-src 'none'; img-src <origin.scheme>:; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'`
5. Any Markdown image whose `imageURL` closure returns `nil` or a URL outside `origin` is replaced with `<span class="unavailable">...</span>` using `labels.missingImage`.

### Public Signatures (`Sources/FrolothWebReader/`)

```swift
// Origin & local image handler
public struct WebReaderImageOrigin: Sendable {
    public let scheme: String
    public let host: String
    public init?(scheme: String, host: String)
}

public struct WebReaderImage: Sendable {
    public init(data: Data, mimeType: String)
}

@MainActor
public final class WebReaderImageHandler: NSObject, WKURLSchemeHandler {
    public let origin: WebReaderImageOrigin
    public init?(origin: WebReaderImageOrigin, resolve: @escaping (URL) -> WebReaderImage?)
    public func configuration() -> WKWebViewConfiguration
}

// Theme, labels, template
public struct WebReaderTheme: Sendable {
    public struct Colors: Sendable {
        public init(paper: UInt32, ink: UInt32, muted: UInt32, accent: UInt32, raised: UInt32)
    }
    public init(fontSize: Double, light: Colors = ..., dark: Colors = ...)
}

public struct WebReaderLabels: Sendable {
    public init(
        missingImage: String = "Image unavailable",
        selectTable: String = "Select Table",
        copy: String = "Copy",
        copySource: String = "Copy Source",
        copyImage: String = "Copy Image"
    )
}

public struct WebReaderCopyImage: Hashable, Sendable {
    public let kind: String   // "table", "mermaid", "math" (or "image" in script events)
    public let source: String
    public init(kind: String, source: String)
}

public enum WebReaderTemplate {
    public enum Style: Sendable {
        case document, print, desktop
        case reader(headerInset: Double, awaitingPosition: Bool)
    }

    public static func render(
        markdown: String, baseURL: URL? = nil, language: String? = nil,
        origin: WebReaderImageOrigin, theme: WebReaderTheme,
        style: Style = .reader(headerInset: 0, awaitingPosition: false),
        labels: WebReaderLabels = .init(),
        imageURL: (String) -> URL? = { _ in nil }
    ) -> (html: String, copyImages: Set<WebReaderCopyImage>)

    public static func render(
        content: String, language: String? = nil,
        origin: WebReaderImageOrigin, theme: WebReaderTheme,
        style: Style, labels: WebReaderLabels = .init(),
        model: ReadingBlocks? = nil
    ) -> (html: String, copyImages: Set<WebReaderCopyImage>)
}

// Session & delegate
public enum WebReaderEvent {
    case readingPosition(Double)
    case scrollProgress(Double?)
    case headerOffset(Double)
    case currentHeading(Int?)
    case link(URL, preferSaved: Bool)
    case footnote
    case copyQuote(html: String)
    case copySource(String)
    case copyImage(WebReaderCopyImage)
}

public enum WebReaderLifecycle {
    case firstDraw
    case render(WKWebView, fontSize: Double, headerInset: Double)
    case reloading
    case layoutChanged(WKWebView)
    case ready(WKWebView)
    case loadFailed(any Error)
    case processTerminated(WKWebView)
}

@MainActor
public protocol WebReaderDelegate: AnyObject {
    func receive(_ event: WebReaderEvent)
    func receive(_ event: WebReaderLifecycle)
    func readingPosition() async -> Double
    func originalLinkLabel(for url: URL) -> String?
}

@MainActor
public final class WebReaderSession: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    public private(set) var isReady: Bool
    public var hasNavigation: Bool { get }
    public init(delegate: any WebReaderDelegate)
    public func configuration(images: WebReaderImageHandler, reportFirstDraw: Bool = false) -> WKWebViewConfiguration
    public func update(in view: WKWebView, fontSize: Double, headerInset: Double, active: Bool)
    public func load(html: String, in view: WKWebView)
    public func cancel()
}

// Scripts & view controls
public enum WebReaderScripts {
    public static func selectionCopyScript(origin: WebReaderImageOrigin) -> String
    public static let webReaderPositionScript: String
    public static let macReaderScript: String
    public static let speechTextScript: String
    public static func speechHighlightScript(index: Int) -> String

    @MainActor public static func showHeading(_ id: Int, top: Double, in view: WKWebView)
    @MainActor public static func setHeadingTop(_ top: Double, in view: WKWebView)
    @MainActor public static func setHeaderInset(_ inset: Double, in view: WKWebView)
    @MainActor public static func setFontSize(_ size: Double, topInset: Double, in view: WKWebView)
}

// FrolothMarkdown extension in FrolothWebReader
extension ReadingBlocks {
    public var copyControlSources: [String?] { get }
}
```

### Custom-Scheme Setup Example (`FrolothWebReader`)

```swift
import Foundation
import FrolothWebReader
import WebKit

@MainActor
func makeWebReaderView(
    delegate: any WebReaderDelegate,
    resolveLocalImage: @escaping (URL) -> WebReaderImage?
) -> (WKWebView, WebReaderSession, WebReaderImageOrigin)? {
    guard let origin = WebReaderImageOrigin(scheme: "reader-img", host: "article"),
          let handler = WebReaderImageHandler(origin: origin, resolve: resolveLocalImage) else {
        return nil
    }
    let session = WebReaderSession(delegate: delegate)
    let config = session.configuration(images: handler, reportFirstDraw: true)
    let webView = WKWebView(frame: .zero, configuration: config)
    return (webView, session, origin)
}
// On teardown: session.cancel(); webView.stopLoading()
```

---

## 4. `FrolothNativeReader` API Reference

### Public Signatures (`Sources/FrolothNativeReader/`)

```swift
// Platform typealiases
#if os(macOS)
public typealias NativeReaderColor = NSColor
public typealias NativeReaderPlatformView = NSView
#else
public typealias NativeReaderColor = UIColor
public typealias NativeReaderPlatformView = UIView
#endif

// Typography & resources
public struct NativeReaderTypography: Equatable, Sendable {
    public enum Family: String, Sendable { case serif, sansSerif }
    public enum LineSpacing: String, Sendable { case narrow, normal, wide }
    public static let defaultBodySize: CGFloat // 17
    public init(family: Family = .serif, textSizeScale: CGFloat = 1, lineSpacing: LineSpacing = .normal)
}

public final class NativeReaderResources: Sendable, Equatable {
    public enum Role: Sendable { case text, secondaryText, accent, background, raisedBackground, number, string }
    public let color: @Sendable (Role) -> NativeReaderColor
    public let label: @Sendable (String.LocalizationValue, Locale) -> String
    public init(
        color: @escaping @Sendable (Role) -> NativeReaderColor,
        label: @escaping @Sendable (String.LocalizationValue, Locale) -> String = ...
    )
    public static let standard: NativeReaderResources
}

// Images, SVG, code syntax cache
public struct NativeReaderImageFile: Equatable, Sendable {
    public let id: String
    public let resolveFile: @Sendable () -> URL?
    public let intrinsicSize: CGSize
    public let isSVG: Bool
    public let modificationDate: Date?
    /// Returns nil unless intrinsicSize.width and .height are finite and > 0.
    public init?(
        id: String, intrinsicSize: CGSize, isSVG: Bool, modificationDate: Date?,
        resolveFile: @escaping @Sendable () -> URL?
    )
}

public enum NativeReaderSVG {
    public nonisolated static func intrinsicSize(at file: URL) -> CGSize?
}

public final class NativeReaderCodeHighlights: Sendable {
    public init()
}

// Off-main-actor rendering
public struct NativeReaderRenderConfiguration: Equatable, Sendable {
    public let model: Int // 0 for original; revision number for translated models
    public init(
        typography: NativeReaderTypography, baseSize: CGFloat, locale: Locale, colorScheme: ColorScheme,
        fontContext: Font.Context, width: CGFloat, displayScale: CGFloat, model: Int = 0,
        resources: NativeReaderResources = .standard
    )
    public func render(
        _ blocks: ReadingBlocks,
        images: [String: NativeReaderImageFile],
        codeHighlights: NativeReaderCodeHighlights,
        translation: NativeReaderTranslation? = nil // 0.4.0: set with a translated model (model = its revision)
    ) -> NativeReaderRenderedArticle
}

public final class NativeReaderRenderedArticle: @unchecked Sendable {
    public let configuration: NativeReaderRenderConfiguration
    public let images: [String: NativeReaderImageFile]
    public let bitmapBytes: Int
    public let translation: NativeReaderTranslation? // 0.4.0: nil for the original
}

// 0.4.0: translation metadata. Copy and VoiceOver read it from the installed article.
public struct NativeReaderTranslation: Sendable, Equatable {
    public let sourceLanguage: String          // BCP 47, "" when unknown
    public let targetLanguage: String          // BCP 47, "" when unknown
    public let translatedRanges: [Range<Int>]  // UTF-8 source ranges, sorted and merged by init
    public init(sourceLanguage: String = "", targetLanguage: String = "", translatedRanges: [Range<Int>] = [])
    public func isTranslated(range: Range<Int>) -> Bool
    public func language(of source: Range<Int>) -> String? // target for translated units, else source; nil if ""
}

// SwiftUI surface & host integration
public struct NativeReaderHeader {
    #if os(iOS)
    public init(
        inset: CGFloat, install: (@MainActor (UIScrollView, CGFloat) -> UIView?)? = nil,
        // 0.4.0: true before an in-place text replacement of the same article, false after it settles
        replacingText: (@MainActor (Bool, UIScrollView) -> Void)? = nil
    )
    #else
    public init(inset: CGFloat)
    #endif
}

public enum NativeReaderCopyRequest {
    case quote(String)
    case source(String)
    case plainText(String) // 0.4.0: text on screen while a translation shows; write as plain text only
    case imageFile(NativeReaderImageFile)
    case rendered(String, NativeReaderBitmap.Kind)
}

public struct NativeReaderActions {
    public init(
        blocks: ReadingBlocks,
        resources: NativeReaderResources = .standard,
        headingInset: CGFloat = 0,
        copy: @escaping @MainActor (NativeReaderCopyRequest) -> Void,
        logRender: @escaping @Sendable (String, ContinuousClock.Instant) -> Void = { _, _ in },
        log: @escaping (String) -> Void = { _ in },
        open: @escaping (URL, Bool) -> Void
    )
}

public struct NativeReaderSurface: View {
    public init(
        prepared: NativeReaderRenderedArticle?,
        sideInset: CGFloat,
        images: [String: NativeReaderImageFile],
        codeHighlights: NativeReaderCodeHighlights,
        actions: NativeReaderActions,
        position: NativeReaderPosition,
        speechSources: [Range<Int>],
        display: (any NativeReaderDisplay)? = nil,
        headerSlot: NativeReaderHeader
    )
}

// Position, headings, telemetry, translation anchor
@MainActor
public protocol NativeReaderPositionDelegate: AnyObject {
    func setHeadings(_ headings: [ReadingHeading])
    func setCurrentHeading(_ id: Int?)
    func setHeadingJump(_ jump: @escaping (Int) -> Void)
    func updateScroll(_ distance: CGFloat)
    func updateProgress(_ fraction: Double?)
}

@MainActor
public protocol NativeReaderPositionStore {
    func load() async -> Double
    func save(_ position: Double)
    func flush()
}

@MainActor
public final class NativeReaderPosition {
    public init()
    public static let closing: Notification.Name // willTerminate (macOS) / didEnterBackground (iOS)
    public func open(_ store: any NativeReaderPositionStore, header: any NativeReaderPositionDelegate) async
    public func flush(waiting: Bool = false)
    public func show(headings: [ReadingHeading])
}

@MainActor
public protocol NativeReaderDisplay: AnyObject {
    func beginReaderInterval(_ phase: StaticString) -> (() -> Void)?
    func trackNative(in view: NativeReaderPlatformView, ready: @escaping () -> Bool)
}

@MainActor
public final class NativeReaderVisibleSource {
    public init()
    public weak var position: NativeReaderPosition?
    public func offset() -> Int?
}

// Viewport-independent PNG export
@MainActor
public enum NativeReaderBitmap {
    public enum Kind: String, Sendable { case table, mermaid, math }
    public static func renderedPNG(
        source: String, kind: Kind, table: ReadingBlock? = nil,
        images: [String: NativeReaderImageFile] = [:],
        resources: NativeReaderResources = .standard
    ) async -> Data?
    nonisolated public static func firstTable(in blocks: [ReadingBlock]) -> ReadingBlock?
    nonisolated public static func bitmap(at file: URL, width: Int) -> CGImage?
    nonisolated public static func png(_ image: CGImage) -> Data?
}
```

### Late Image Patching Behavior

When `images` passed to `NativeReaderSurface` changes after initial install, `NativeReaderSurface` automatically re-renders only affected image sections in `Task.detached(priority: .userInitiated)` and applies the resulting edits on `@MainActor` without re-rendering the entire document.

### Translation Behavior (0.4.0)

- Render a translated model with `configuration.render(translatedBlocks, images:, codeHighlights:, translation:)`, where the configuration's `model` is the translation revision and the translated `ReadingBlocks` keep the original UTF-8 source ranges. Cache the returned article as is; it carries its `translation`.
- While a translated article is installed, text selection and iPhone table-cell selection copy the text on screen through `NativeReaderCopyRequest.plainText`, not Markdown. Copy Source still copies the original source from `NativeReaderActions.blocks`.
- VoiceOver speaks each run, heading, table caption and table cell in `targetLanguage` for translated units and in `sourceLanguage` otherwise.
- Installing a new `prepared` article that differs from the installed one only in `model` replaces the text in place: the reading line is remapped and placed in the same layout step, code blocks, tables, images, formulas and diagrams whose content is unchanged keep their mounted views, and overlays are placed in the same turn. On iOS, a header at the top keeps its scroll offset, and `NativeReaderHeader.replacingText` brackets the replacement so the host can pause scroll-driven header effects.
- Use `prepared.translation?.language(of: heading.range)` for heading languages and the translated title language in host UI.

---

## 5. End-to-End Pipeline: `FrolothHTML` -> `FrolothMarkdown` (`ReadingBlocks`) -> `FrolothReader`

This example uses three separate packages; cross-package symbols are annotated inline:

- **`FrolothHTML`** (separate package): `HTMLParser.parse(_:)`, `Readability.isProbablyReaderable(_:)`, `Readability.parse(_:url:)`, `HTMLMarkdownConverter.convert(_:baseURL:)`
- **`FrolothMarkdown`** (dependency of `FrolothReader`): `ReadingBlocks(markdown:baseURL:image:)`, `ReadingImage.Location`
- **`FrolothReader`** (this package): `FrolothNativeReader` (`NativeReaderRenderConfiguration`, `NativeReaderRenderedArticle`, `NativeReaderSurface`, `NativeReaderPosition`, `NativeReaderActions`, `NativeReaderCodeHighlights`, `NativeReaderHeader`, `NativeReaderTypography`) or `FrolothWebReader` (`WebReaderImageOrigin`, `WebReaderTemplate`, `WebReaderTheme`)

### Step 1 & 2 (Off Main Actor): Extract HTML -> Markdown -> `ReadingBlocks` -> Render

```swift
import Foundation
import FrolothHTML          // Cross-package: HTMLParser, Readability, HTMLMarkdownConverter
import FrolothMarkdown      // Cross-package: ReadingBlocks, ReadingImage
import FrolothNativeReader  // This package
import SwiftUI

struct PreparedArticle: Sendable {
    let blocks: ReadingBlocks                  // FrolothMarkdown
    let rendered: NativeReaderRenderedArticle  // FrolothNativeReader (@unchecked Sendable)
}

func prepareNativeArticle(
    rawHTML: String,
    sourceURL: URL,
    fontContext: Font.Context,
    width: CGFloat,
    displayScale: CGFloat,
    colorScheme: ColorScheme,
    images: [String: NativeReaderImageFile],
    codeHighlights: NativeReaderCodeHighlights
) async throws -> PreparedArticle? {
    try await Task.detached(priority: .userInitiated) {
        // 1. FrolothHTML: Parse HTML5, extract article with Readability, convert to Markdown.
        // Note: Readability.parse mutates `document`.
        let document = HTMLParser.parse(rawHTML)
        guard Readability.isProbablyReaderable(document),
              let extracted = try Readability.parse(document, url: sourceURL) else {
            return nil
        }
        let markdown = HTMLMarkdownConverter.convert(extracted.content, baseURL: sourceURL).markdown

        // 2. FrolothMarkdown: Parse GFM + math + footnotes into ReadingBlocks.
        let blocks = ReadingBlocks(markdown: markdown, baseURL: sourceURL) { path in
            ReadingImage.Location(path: path, isAvailable: images[path] != nil)
        }

        // 3. FrolothNativeReader: Render frozen article off the main actor.
        let config = NativeReaderRenderConfiguration(
            typography: NativeReaderTypography(),
            baseSize: NativeReaderTypography.defaultBodySize,
            locale: .current,
            colorScheme: colorScheme,
            fontContext: fontContext,
            width: width,
            displayScale: displayScale
        )
        let rendered = config.render(blocks, images: images, codeHighlights: codeHighlights)
        return PreparedArticle(blocks: blocks, rendered: rendered)
    }.value
}
```

### Step 3 (`@MainActor`): Display in `NativeReaderSurface`

```swift
import FrolothMarkdown
import FrolothNativeReader
import SwiftUI

@MainActor
struct ArticleReaderView: View {
    let prepared: PreparedArticle
    let images: [String: NativeReaderImageFile]
    let codeHighlights: NativeReaderCodeHighlights
    let position: NativeReaderPosition

    var body: some View {
        NativeReaderSurface(
            prepared: prepared.rendered,
            sideInset: 22,
            images: images,
            codeHighlights: codeHighlights,
            actions: NativeReaderActions(
                blocks: prepared.blocks,
                copy: { request in
                    // Handle .quote, .source, .imageFile, or .rendered via NativeReaderBitmap.renderedPNG(...)
                    _ = request
                },
                open: { url, preferSaved in
                    _ = (url, preferSaved)
                }
            ),
            position: position,
            speechSources: [],
            headerSlot: NativeReaderHeader(inset: 0)
        )
    }
}
```

### Alternative Step 3 (`FrolothWebReader`): Render Markdown to Offline `WKWebView` HTML

```swift
import Foundation
import FrolothWebReader

func prepareWebArticleHTML(
    markdown: String,
    sourceURL: URL,
    origin: WebReaderImageOrigin,
    localURLForPath: (String) -> URL?
) -> (html: String, copyImages: Set<WebReaderCopyImage>) {
    WebReaderTemplate.render(
        markdown: markdown,
        baseURL: sourceURL,
        origin: origin,
        theme: WebReaderTheme(fontSize: 18),
        style: .reader(headerInset: 0, awaitingPosition: true),
        imageURL: localURLForPath
    )
}
```

---

## 6. Building & Testing

```sh
swift build
swift test --no-parallel
```

Always pass `--no-parallel` on macOS when running `swift test`.
