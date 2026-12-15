#if DEBUG
import Combine
import WebKit

enum BandcampPage {
    static let discover = URL(string: "https://bandcamp.com/discover")!
    static let fanSettings = URL(string: "https://bandcamp.com/settings?pane=fan")!

    static func search(_ text: String) -> URL {
        var url = URLComponents(string: "https://bandcamp.com/search")!
        url.queryItems = [URLQueryItem(name: "q", value: text)]
        url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return url.url ?? discover
    }

    static func isHTTPS(_ url: URL) -> Bool {
        url.scheme == "https" && url.user == nil && url.password == nil &&
            (url.port == nil || url.port == 443) && url.host?.isEmpty == false
    }

    /// Keep checkout, account management and unrecognized destinations outside the player.
    static func canBrowse(_ url: URL) -> Bool {
        guard isHTTPS(url), let host = url.host?.lowercased(),
              host == "bandcamp.com" || host.hasSuffix(".bandcamp.com") else { return false }
        let path = url.standardized.path.split(separator: "/")
        guard let first = path.first else { return true }
        return ["discover", "search", "tag", "music", "album", "track", "artists"].contains(first)
    }

    /// A saved link never carries search terms, referrers or an account token.
    static func release(_ url: URL) -> URL? {
        guard canBrowse(url), var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = components.host?.lowercased(), host.hasSuffix(".bandcamp.com") else { return nil }
        let path = components.percentEncodedPath.split(separator: "/")
        guard path.count == 2, path[0] == "album" || path[0] == "track",
              path[1].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return nil }
        components.host = host
        components.port = nil
        components.path = "/\(path[0])/\(path[1])"
        components.query = nil
        components.fragment = nil
        return components.url
    }
}

struct BandcampWishlist {
    private(set) var links: [URL] = []

    init(data: Data) {
        let urls = (try? JSONDecoder().decode([URL].self, from: data)) ?? []
        var seen = Set<URL>()
        links = urls.compactMap(BandcampPage.release).filter { seen.insert($0).inserted }
    }

    func toggling(_ page: URL) throws -> Data {
        var updated = links
        if let url = BandcampPage.release(page) {
            if let index = updated.firstIndex(of: url) { updated.remove(at: index) }
            else { updated.insert(url, at: 0) }
        }
        return try JSONEncoder().encode(updated)
    }
}

@MainActor
final class BandcampBrowser: NSObject, ObservableObject, WKNavigationDelegate {
    let webView: WKWebView
    @Published private(set) var url: URL?
    @Published private(set) var loading = false
    @Published private(set) var canGoBack = false
    @Published private(set) var failed = false
    @Published var external: URL?
    private var observations: [NSKeyValueObservation] = []
    private var requested: URL?
    private weak var library: Library?

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.allowsAirPlayForMediaPlayback = false
#if os(iOS)
        configuration.allowsInlineMediaPlayback = true
        configuration.allowsPictureInPictureMediaPlayback = false
#endif
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        observations = [
            webView.observe(\.url, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in self?.url = self?.webView.url }
            },
            webView.observe(\.canGoBack, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in self?.canGoBack = self?.webView.canGoBack ?? false }
            },
            webView.observe(\.isLoading, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in self?.loading = self?.webView.isLoading ?? false }
            }
        ]
    }

    func open(_ page: URL) {
        guard BandcampPage.canBrowse(page) else { return }
        requested = page
        failed = false
#if os(iOS)
        if MobileUITestFixture.showBandcampPage(page, in: webView) { return }
#endif
        webView.load(URLRequest(url: page))
    }

    func reload() {
        if failed || webView.url == nil { open(requested ?? BandcampPage.discover) }
        else { webView.reload() }
    }

    func attach(to library: Library) {
        if let previous = library.bandcampBrowser, previous !== self { previous.detach() }
        self.library = library
        library.bandcampBrowser = self
    }

    func openIfNeeded(_ page: URL) {
        if requested == nil || (webView.url == nil && !webView.isLoading) { open(requested ?? page) }
    }

    func pausePreview() { webView.pauseAllMediaPlayback() }

    /// WebKit can report .playing for an idle audio element before its first play().
    /// Confirm the browser's media session without reading the page or any track data.
    func isPreviewPlaying() async -> Bool {
        guard await webView.requestMediaPlaybackState() == .playing, !Task.isCancelled else { return false }
        let active = try? await webView.evaluateJavaScript(
            "navigator.mediaSession?.playbackState === 'playing'", contentWorld: .defaultClient)
        return active as? Bool == true
    }

    func detach() {
        if library?.bandcampBrowser === self { library?.bandcampBrowser = nil }
        library = nil
        webView.stopLoading()
        pausePreview()
    }

    /// WebKit also reports audio elements that are not attached to the document.
    /// Only request state while the library could otherwise play over a preview.
    func watchPlayback() async {
        while !Task.isCancelled, let library, library.bandcampBrowser === self, library.hasPlaybackIntent {
            let playing = await isPreviewPlaying()
            guard !Task.isCancelled, library.bandcampBrowser === self else { return }
            if playing {
                library.pauseForBandcamp()
                return
            }
            do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let destination = action.request.url, BandcampPage.isHTTPS(destination),
              !action.shouldPerformDownload else { decisionHandler(.cancel); return }
        if action.targetFrame?.isMainFrame == false { decisionHandler(.allow); return }
        guard BandcampPage.canBrowse(destination) else {
            decisionHandler(.cancel)
            if action.navigationType == .linkActivated { external = destination }
            return
        }
        if action.targetFrame == nil {
            decisionHandler(.cancel)
            if action.navigationType == .linkActivated { open(destination) }
        } else {
            requested = destination
            failed = false
            decisionHandler(.allow)
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if response.isForMainFrame, response.response is HTTPURLResponse {
            guard let page = response.response.url, BandcampPage.canBrowse(page),
                  response.canShowMIMEType, response.response.mimeType == "text/html",
                  (response.response as? HTTPURLResponse)?.statusCode == 200 else {
                failed = true
                decisionHandler(.cancel)
                return
            }
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as? URLError)?.code != .cancelled { failed = true }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if (error as? URLError)?.code != .cancelled { failed = true }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { failed = true }
}
#endif
