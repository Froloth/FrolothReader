import Foundation
import WebKit

public struct WebReaderImageOrigin: Sendable {
    public let scheme: String
    public let host: String
    var prefix: String { "\(scheme)://\(host)/" }

    func contains(_ url: URL) -> Bool {
        url.scheme == scheme && url.host == host && url.user == nil && url.password == nil && url.port == nil
    }

    /// A custom scheme and DNS host shared by the page, its Copy Image script, and its image provider.
    public init?(scheme: String, host: String) {
        guard scheme.wholeMatch(of: #/[a-z][a-z0-9+.\-]*/#) != nil,
              !["http", "https", "file", "data", "about", "blob", "javascript"].contains(scheme),
              host.wholeMatch(of: #/[a-z0-9]+(?:[.\-][a-z0-9]+)*/#) != nil else { return nil }
        self.scheme = scheme
        self.host = host
    }
}

public struct WebReaderImage: Sendable {
    let data: Data
    let mimeType: String

    public init(data: Data, mimeType: String) {
        self.data = data
        self.mimeType = mimeType
    }
}

@MainActor
public final class WebReaderImageHandler: NSObject, WKURLSchemeHandler {
    public let origin: WebReaderImageOrigin
    private let resolve: (URL) -> WebReaderImage?

    public init?(origin: WebReaderImageOrigin, resolve: @escaping (URL) -> WebReaderImage?) {
        guard !WKWebView.handlesURLScheme(origin.scheme) else { return nil }
        self.origin = origin
        self.resolve = resolve
    }

    public func configuration() -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.setURLSchemeHandler(self, forURLScheme: origin.scheme)
        return configuration
    }

    public func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url, origin.contains(url), let image = resolve(url) else {
            task.didFailWithError(URLError(.resourceUnavailable))
            return
        }
        task.didReceive(URLResponse(url: url, mimeType: image.mimeType,
                                   expectedContentLength: image.data.count, textEncodingName: nil))
        task.didReceive(image.data)
        task.didFinish()
    }

    public func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
}
