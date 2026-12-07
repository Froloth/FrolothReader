import CoreFoundation
import Foundation
import WebKit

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
    /// Return the localized original-link badge label for a saved URL.
    func originalLinkLabel(for url: URL) -> String?
}

@MainActor
public final class WebReaderSession: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    private weak var delegate: (any WebReaderDelegate)?
    private var navigation: WKNavigation?
    private var fontSize: Double?
    private var headerInset: Double = 0
    private var active = false
    private var needsRecovery = false
    private var recovering = false
    private var preparing = false
    public private(set) var isReady = false
    public var hasNavigation: Bool { navigation != nil }

    public init(delegate: any WebReaderDelegate) {
        self.delegate = delegate
    }

    public func configuration(images: WebReaderImageHandler, reportFirstDraw: Bool = false) -> WKWebViewConfiguration {
        let configuration = images.configuration()
        let controller = configuration.userContentController
        for name in ["readingPosition", "readerScrollProgress", "readerHeaderOffset", "readerCurrentHeading",
                     "copyQuote", "readerLink", "copySource", "copyImage"] {
            controller.add(self, name: name)
        }
        func inject(_ source: String) {
            let script = WKUserScript(source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
            controller.addUserScript(script)
        }
        if reportFirstDraw {
            controller.add(self, name: "readerFirstDraw")
            inject("""
                requestAnimationFrame(() => requestAnimationFrame(() => {
                    if (document.querySelector('article') && innerWidth && innerHeight) {
                        webkit.messageHandlers.readerFirstDraw.postMessage(null);
                    }
                }));
                """)
        }
        inject(WebReaderScripts.selectionCopyScript(origin: images.origin))
        inject(WebReaderScripts.webReaderPositionScript)
        #if os(macOS)
        configuration.preferences.tabFocusesLinks = true
        inject(WebReaderScripts.macReaderScript)
        #endif
        return configuration
    }

    /// Drives the interactive reader. Respond to render events with a page for this view.
    public func update(in view: WKWebView, fontSize: Double, headerInset: Double, active: Bool) {
        if active && !self.active { recovering = false }
        self.active = active
        if self.headerInset != headerInset {
            self.headerInset = headerInset
            if isReady { applyHeader(in: view) }
        }
        if self.fontSize != fontSize {
            self.fontSize = fontSize
            #if os(macOS)
            if isReady {
                applyFontSize(in: view)
            } else if !hasNavigation && !preparing {
                requestPage(in: view)
            }
            #else
            requestPage(in: view)
            #endif
        } else {
            recoverIfNeeded(in: view)
        }
    }

    private func requestPage(in view: WKWebView) {
        guard let fontSize else { return }
        needsRecovery = false
        preparing = true
        isReady = false
        delegate?.receive(.render(view, fontSize: fontSize, headerInset: headerInset))
    }

    private func recoverIfNeeded(in view: WKWebView) {
        guard fontSize != nil, active, needsRecovery, !recovering else { return }
        recovering = true
        delegate?.receive(.reloading)
        requestPage(in: view)
    }

    private func applyHeader(in view: WKWebView) {
        WebReaderScripts.setHeaderInset(headerInset, in: view)
        delegate?.receive(.layoutChanged(view))
    }

    #if os(macOS)
    private func applyFontSize(in view: WKWebView) {
        guard let fontSize else { return }
        let top: Double
        if #available(macOS 26, *) { top = view.obscuredContentInsets.top } else { top = 0 }
        WebReaderScripts.setFontSize(fontSize, topInset: top, in: view)
    }
    #endif

    public func load(html: String, in view: WKWebView) {
        preparing = false
        isReady = false
        view.navigationDelegate = self
        navigation = view.loadHTMLString(html, baseURL: nil)
    }

    /// Invalidates queued work for the old navigation during teardown.
    public func cancel() {
        navigation = nil
        preparing = false
        isReady = false
        needsRecovery = false
        recovering = false
        fontSize = nil
    }

    public func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame else { return }
        dispatch(name: message.name, body: message.body)
    }

    func dispatch(name: String, body: Any) {
        switch name {
        case "readerFirstDraw": delegate?.receive(.firstDraw)
        case "copyQuote":
            if let html = (body as? [String: String])?["html"] { delegate?.receive(.copyQuote(html: html)) }
        case "copySource":
            if let source = body as? String { delegate?.receive(.copySource(source)) }
        case "copyImage": receiveImage(body)
        case "readerLink":
            if let address = body as? String { activate(address) }
        default: receiveScroll(name: name, body: body)
        }
    }

    private func receiveScroll(name: String, body: Any) {
        switch name {
        case "readerHeaderOffset":
            if let value = number(body), value >= 0 { delegate?.receive(.headerOffset(value)) }
        case "readingPosition":
            if let value = number(body), (0...1).contains(value) { delegate?.receive(.readingPosition(value)) }
        case "readerScrollProgress":
            if body is NSNull {
                delegate?.receive(.scrollProgress(nil))
            } else if let value = number(body), (0...1).contains(value) {
                delegate?.receive(.scrollProgress(value))
            }
        case "readerCurrentHeading": receiveHeading(body)
        default: break
        }
    }

    private func receiveHeading(_ body: Any) {
        if body is NSNull {
            delegate?.receive(.currentHeading(nil))
        } else if let value = number(body), let index = Int(exactly: value), index >= 0 {
            delegate?.receive(.currentHeading(index))
        }
    }

    private func receiveImage(_ body: Any) {
        guard let item = body as? [String: String], item.count == 2, let kind = item["kind"],
              ["table", "mermaid", "math", "image"].contains(kind), let source = item["source"] else { return }
        delegate?.receive(.copyImage(.init(kind: kind, source: source)))
    }

    private func number(_ body: Any) -> Double? {
        guard let value = body as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
              value.doubleValue.isFinite else { return nil }
        return value.doubleValue
    }

    private func activate(_ address: String) {
        if address.isEmpty { delegate?.receive(.footnote); return }
        let original = address.hasPrefix("original:")
        let value = original ? String(address.dropFirst("original:".count)) : address
        guard let url = URL(string: value), Self.isWebAddress(url) else { return }
        delegate?.receive(.link(url, preferSaved: !original))
    }

    static func isWebAddress(_ url: URL) -> Bool {
        ["http", "https"].contains(url.scheme?.lowercased() ?? "") && url.host()?.isEmpty == false
    }

    public func webView(
        _ webView: WKWebView, decidePolicyFor action: WKNavigationAction
    ) async -> WKNavigationActionPolicy {
        guard let url = action.request.url else { return .cancel }
        if action.navigationType == .linkActivated, Self.isWebAddress(url) {
            delegate?.receive(.link(url, preferSaved: false))
            return .cancel
        }
        if url.absoluteString.hasPrefix("about:blank#"), action.navigationType == .linkActivated {
            delegate?.receive(.footnote)
            return .allow
        }
        return url.absoluteString == "about:blank" && action.navigationType == .other ? .allow : .cancel
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let navigation, self.navigation === navigation else { return }
        recovering = false
        isReady = true
        #if os(macOS)
        applyFontSize(in: webView)
        #endif
        if fontSize != nil { applyHeader(in: webView) }
        delegate?.receive(.ready(webView))
        Task {
            let script = "Array.from(document.querySelectorAll('article a[href]'), a => a.href)"
            guard let links = try? await webView.evaluateJavaScript(script) as? [String],
                  self.navigation === navigation else { return }
            var originals: [String: String] = [:]
            for address in Set(links) {
                guard let url = URL(string: address), Self.isWebAddress(url) else { continue }
                originals[address] = delegate?.originalLinkLabel(for: url)
            }
            _ = try? await webView.callAsyncJavaScript(WebReaderScripts.savedLinks, arguments: ["originals": originals],
                                                       in: nil, contentWorld: .page)
        }
        Task {
            guard let fraction = await delegate?.readingPosition(), (0...1).contains(fraction),
                  self.navigation === navigation else { return }
            _ = try? await webView.evaluateJavaScript("window.webReaderRestoreReadingPosition?.(\(fraction))")
        }
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        delegate?.receive(.loadFailed(error))
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        navigation = nil
        isReady = false
        needsRecovery = true
        delegate?.receive(.processTerminated(webView))
        recoverIfNeeded(in: webView)
    }
}
