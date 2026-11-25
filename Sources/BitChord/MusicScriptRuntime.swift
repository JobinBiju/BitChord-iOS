import Foundation
import WebKit

/// An isolated web process for the player and challenge programs. It has no
/// account cookies, native bridge, file access, or network access.
@MainActor final class MusicScriptRuntime: NSObject, WKNavigationDelegate {
    private var view: WKWebView?
    private var loadContinuation: CheckedContinuation<Void, Error>?
    private var loadTimeout: Task<Void, Never>?
    private var requests: [UUID: CheckedContinuation<Any?, Error>] = [:]
    private var timeouts: [UUID: Task<Void, Never>] = [:]
    private var loadingDocument = false
    private(set) var available = false

    func load(script: String) async throws {
        close()
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let rulesDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("BitChordScriptRules", isDirectory: true)
        try FileManager.default.createDirectory(at: rulesDirectory, withIntermediateDirectories: true)
        let rules = try await WKContentRuleListStore(url: rulesDirectory).compileContentRuleList(forIdentifier: "BitChordOfflineScripts", encodedContentRuleList: #"[{"trigger":{"url-filter":".*"},"action":{"type":"block"}}]"#)
        if let rules { configuration.userContentController.add(rules) }
        let view = WKWebView(frame: .zero, configuration: configuration)
        self.view = view
        view.navigationDelegate = self
        view.customUserAgent = YouTubeMusicClient.userAgent
        try await withCheckedThrowingContinuation { continuation in
            loadContinuation = continuation
            loadTimeout = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(12)); self?.close(error: URLError(.timedOut)) }
                catch { }
            }
            loadingDocument = true
            view.loadHTMLString("<html><head><meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; script-src 'unsafe-inline' 'unsafe-eval'; connect-src 'none'; frame-src 'none'\"></head><body></body></html>", baseURL: URL(string: "https://www.youtube.com"))
        }
        available = true
        _ = try await call("(0,eval)(source); return true;", arguments: ["source": script])
    }
    func call(_ body: String, arguments: [String: Any] = [:], timeout: Double = 10) async throws -> Any? {
        guard let view, available else { throw YouTubeMusicError.unavailable("The playback script is unavailable.") }
        try Task.checkCancellation()
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                requests[id] = continuation
                timeouts[id] = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(timeout)); self?.close(error: URLError(.timedOut)) }
                    catch { }
                }
                view.callAsyncJavaScript(body, arguments: arguments, in: nil, in: .page) { [weak self] result in
                    Task { @MainActor in self?.finish(id, result: result.map { $0 as Any? }) }
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finish(id, result: .failure(CancellationError())) }
        }
    }
    private func finish(_ id: UUID, result: Result<Any?, Error>) {
        timeouts.removeValue(forKey: id)?.cancel()
        requests.removeValue(forKey: id)?.resume(with: result)
    }
    func close(error: Error = CancellationError()) {
        available = false; loadingDocument = false
        loadTimeout?.cancel(); loadTimeout = nil
        let loading = loadContinuation; loadContinuation = nil
        loading?.resume(throwing: error)
        let pending = requests; requests = [:]
        timeouts.values.forEach { $0.cancel() }; timeouts = [:]
        pending.values.forEach { $0.resume(throwing: error) }
        view?.stopLoading(); view?.navigationDelegate = nil; view = nil
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loadTimeout?.cancel(); loadTimeout = nil
        let continuation = loadContinuation; loadContinuation = nil
        continuation?.resume()
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { close(error: error) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { close(error: error) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { close(error: YouTubeMusicError.unavailable("The playback script stopped. Try the song again.")) }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if loadingDocument { loadingDocument = false; decisionHandler(.allow) }
        else { decisionHandler(.cancel) }
    }
}
