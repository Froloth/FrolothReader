import Foundation
@testable import FrolothWebReader
import Testing
import WebKit

@Test func templateUsesHostOriginThemeAndLabels() throws {
    let origin = try #require(WebReaderImageOrigin(scheme: "test-image", host: "assets"))
    let page = WebReaderTemplate.render(
        content: "<article><table><tr><td>One</td></tr></table></article>", language: "ko", origin: origin,
        theme: WebReaderTheme(fontSize: 19, light: .init(paper: 0x123456, ink: 0, muted: 1, accent: 2, raised: 3)),
        style: .reader(headerInset: 31, awaitingPosition: true), labels: .init(selectTable: "A & B", copy: "Copy Me")
    )
    for value in ["default-src 'none'; img-src test-image:; style-src 'unsafe-inline'", "base-uri 'none'",
                  "form-action 'none'", "--paper: #123456", "19.0px", "--reader-header: 31.0px", "hidden",
                  "lang=\"ko\"", "aria-label=\"A &amp; B\"", "Copy Me"] {
        #expect(page.html.contains(value), "\(value)")
    }
    for invalid in ["http", "https", "data", "file", "bad scheme", "img:'"] {
        #expect(WebReaderImageOrigin(scheme: invalid, host: "assets") == nil)
    }
}

@Test func markdownResolvesHostImagesAndKeepsCopySources() throws {
    let origin = try #require(WebReaderImageOrigin(scheme: "test-image", host: "assets"))
    let result = WebReaderTemplate.render(
        markdown: "![One](one.gif) ![Two](two.gif)\n\n```mermaid\ngraph LR\n```",
        origin: origin, theme: .init(fontSize: 17), labels: .init(missingImage: "Missing <Image>")
    ) { path in
        URL(string: path == "one.gif" ? "test-image://assets/p.gif" : "https://example.org/two.gif")
    }
    #expect(result.html.contains("src=\"test-image://assets/p.gif\""))
    #expect(result.html.contains("Missing &lt;Image&gt;"))
    #expect(!result.html.contains("https://example.org/two.gif"))
    #expect(result.copyImages.contains { $0.kind == "mermaid" && $0.source.contains("graph LR") })
}

@MainActor private final class Callbacks: WebReaderDelegate {
    var sources: [String] = []
    var positions: [Double] = []
    var restored = false
    var ready = false
    var savedLinkQueries: [URL] = []
    var imageCopies: [WebReaderCopyImage] = []

    func receive(_ event: WebReaderEvent) {
        switch event {
        case let .copySource(value): sources.append(value)
        case let .readingPosition(value): positions.append(value)
        case let .copyImage(value): imageCopies.append(value)
        default: break
        }
    }

    func receive(_ event: WebReaderLifecycle) {
        if case .ready = event { ready = true }
    }

    func readingPosition() async -> Double {
        restored = true
        return 0
    }

    func originalLinkLabel(for url: URL) -> String? {
        savedLinkQueries.append(url)
        return "Open saved original"
    }
}

@Test @MainActor func validatesMessagesBeforeCallingTheHost() {
    let callbacks = Callbacks()
    let session = WebReaderSession(delegate: callbacks)
    for body: Any in [-1, 2, false, Double.nan, "0.5", 0.5] { session.dispatch(name: "readingPosition", body: body) }
    session.dispatch(name: "copySource", body: "source")
    session.dispatch(name: "copyImage", body: ["kind": "math", "source": "x"])
    session.dispatch(name: "copyImage", body: ["kind": "other", "source": "y"])
    #expect(callbacks.positions == [0.5])
    #expect(callbacks.sources == ["source"])
    #expect(callbacks.imageCopies == [.init(kind: "math", source: "x")])
}

@Test @MainActor func sessionLoadsLocalImageAndDeliversReaderEvents() async throws {
    let origin = try #require(WebReaderImageOrigin(scheme: "book-image", host: "assets"))
    let pixel = try #require(Data(base64Encoded: "R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAUwAOw=="))
    var requests: [URL] = []
    let images = try #require(WebReaderImageHandler(origin: origin) { url in
        requests.append(url)
        return WebReaderImage(data: pixel, mimeType: "image/gif")
    })
    let callbacks = Callbacks()
    let session = WebReaderSession(delegate: callbacks)
    let configuration = session.configuration(images: images)
    #expect(!configuration.defaultWebpagePreferences.allowsContentJavaScript)
    #expect(!configuration.websiteDataStore.isPersistent)
    let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 480), configuration: configuration)
    defer { session.cancel(); view.stopLoading() }
    let page = WebReaderTemplate.render(
        content: """
            <article><a href="https://example.org/read">Saved</a><img src="book-image://assets/pixel.gif">
            <script>window.pageScriptRan = true</script></article>
            """, origin: origin, theme: .init(fontSize: 18), style: .reader(headerInset: 0, awaitingPosition: true)
    )
    session.load(html: page.html, in: view)
    let deadline = ContinuousClock.now + .seconds(20)
    var visible = false
    while !visible, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(30))
        visible = try await view.evaluateJavaScript("""
            !!document.querySelector('.saved-original') && document.images[0]?.naturalWidth === 1 &&
            getComputedStyle(document.querySelector('article')).visibility === 'visible'
            """) as? Bool == true
    }
    #expect(visible)
    #expect(callbacks.ready && callbacks.restored)
    #expect(callbacks.savedLinkQueries.map(\.absoluteString) == ["https://example.org/read"])
    #expect(requests.map(\.absoluteString) == ["book-image://assets/pixel.gif"])
    #expect(try await view.evaluateJavaScript("window.pageScriptRan === undefined") as? Bool == true)
    _ = try await view.evaluateJavaScript("webkit.messageHandlers.copySource.postMessage('from page'); true")
    while callbacks.sources.isEmpty, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
    #expect(callbacks.sources == ["from page"])
}
