import WebKit

@MainActor
public extension WebReaderScripts {
    static func showHeading(_ id: Int, top: Double, in view: WKWebView) {
        view.evaluateJavaScript("window.webReaderShowHeading?.(\(id), \(top))")
    }

    static func setHeadingTop(_ top: Double, in view: WKWebView) {
        view.evaluateJavaScript("window.webReaderSetHeadingTop?.(\(top))")
    }

    static func setHeaderInset(_ inset: Double, in view: WKWebView) {
        view.evaluateJavaScript("window.webReaderSetHeaderInset?.(\(inset))")
    }

    static func setFontSize(_ size: Double, topInset: Double, in view: WKWebView) {
        view.evaluateJavaScript("window.webReaderSetReadingSize?.(\(size), \(topInset))")
    }
}
