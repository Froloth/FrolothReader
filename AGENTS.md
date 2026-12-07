# AGENTS.md

Contributor guide for modifying `OozooReader` (Swift 6.2, `.iOS(.v26)`, `.macOS(.v26)`).

## Build and Test

- Build: `swift build`
- Test (macOS): `swift test --no-parallel` (REQUIRED; do not run parallel `swift test` on macOS).

## Architecture and Dependencies

- `OozooReader` provides two independent read-only reader products; keep them decoupled:
  - `OozooWebReader`: offline `WKWebView` reader; depends only on `OozooMarkdown`. Source uses iOS 16+ / macOS 13+ APIs even though `Package.swift` declares `.iOS(.v26), .macOS(.v26)` for `OozooNativeReader`.
  - `OozooNativeReader`: TextKit 2 + CoreText reader; depends on `OozooMarkdown` (`OozooMarkdown`, `OozooMarkdownImage`, `OozooLaTeX`, `OozooMermaid`, `OozooCodeSyntax`) and `SwiftDraw` (`0.30.0+`).
- Parsing for Markdown, LaTeX, code syntax, and Mermaid belongs in `OozooMarkdown`, not in this repository. Neither reader is a text editor.

## Concurrency Boundary

- Keep `WebReaderDelegate`, `WebReaderSession`, `WebReaderImageHandler`, `NativeReaderPosition`, `NativeReaderPositionDelegate`, `NativeReaderPositionStore`, `NativeReaderDisplay`, `NativeReaderVisibleSource`, `NativeReaderBitmap`, and `NativeReaderMountedOverlays` `@MainActor`-isolated.
- Keep `NativeReaderRenderConfiguration.render(_:images:codeHighlights:)` safe to run off the main actor: workers own mutable buffers and return a frozen `NativeReaderRenderedArticle` (`@unchecked Sendable`) that `NativeReaderSurface` installs on `@MainActor`.
- Do not allow external network requests or page JavaScript inside `OozooWebReader`; images MUST load only through a custom-scheme `WebReaderImageOrigin` and `WebReaderImageHandler`.

## Documentation

- When public APIs or concurrency contracts change, update `docs/ai-reference.md`, `llms.txt`, `context7.json`, and `skills/oozooreader/SKILL.md`.
