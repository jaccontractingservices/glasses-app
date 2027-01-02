import SwiftUI
import WebKit

/// JAC App itself. The glasses only add to the estimate that is open in it.
@MainActor
final class Page: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    static let shared = Page()
    static let host = "app.jac-contracting.workers.dev"
    let web: WKWebView
    @Published var problem = ""
    var onStart: ((Estimate) -> Void)?
    var onMic: (() -> Void)?
    var onReady: (() -> Void)?

    override init() {
        let c = WKWebViewConfiguration()
        c.allowsInlineMediaPlayback = true
        if let u = Bundle.main.url(forResource: "bridge", withExtension: "js"), let s = try? String(contentsOf: u, encoding: .utf8) {
            c.userContentController.addUserScript(WKUserScript(source: s, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        }
        web = WKWebView(frame: .zero, configuration: c)
        super.init()
        c.userContentController.add(self, name: "jac")
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = true
        web.isOpaque = false
        web.backgroundColor = UIColor(red: 0.059, green: 0.239, blue: 0.275, alpha: 1)
    }

    /// Her private link looks like https://app.jac-contracting.workers.dev/p/…
    static func link(_ s: String) -> URL? {
        guard let u = URL(string: s.trimmingCharacters(in: .whitespacesAndNewlines)), u.scheme == "https", u.host == host, u.path.hasPrefix("/p/"), u.path.count > 20 else { return nil }
        return u
    }
    func open() { if web.url == nil, let u = Self.link(Key.load()) { web.load(URLRequest(url: u)) } }
    func reload() { problem = ""; if let u = Self.link(Key.load()) { web.load(URLRequest(url: u)) } }

    func run(_ what: String, _ args: [String: Any]) async -> [String: Any] {
        let js = what == "ask" ? "return await window.JACGlasses.ask(id, text)" : what == "visit" ? "return await window.JACGlasses.visit(id, n, text, at, log)" : "return await window.JACGlasses.photo(id, n, b, at)"
        do { return try await web.callAsyncJavaScript(js, arguments: args, in: nil, contentWorld: .page) as? [String: Any] ?? [:] } catch { return ["error": "JAC App is still opening. It will send by itself."] }
    }

    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        guard m.frameInfo.isMainFrame, m.frameInfo.securityOrigin.host == Self.host, let d = m.body as? [String: Any] else { return }
        if d["mic"] != nil { onMic?(); return }
        guard let id = d["start"] as? String else { return }
        if let w = d["words"] as? [String] { Listener.models = w }
        onStart?(Estimate(id: id, client: d["client"] as? String ?? "Estimate"))
    }
    func webView(_ w: WKWebView, didFinish n: WKNavigation!) { problem = ""; onReady?() }
    func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) { if (e as NSError).code != NSURLErrorCancelled { problem = "JAC App could not open. Check your signal." } }
    func webViewWebContentProcessDidTerminate(_ w: WKWebView) { w.reload() }
    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let u = a.request.url else { return .cancel }
        if a.targetFrame?.isMainFrame == false { return .allow }
        if u.host == Self.host { return .allow }
        if a.navigationType == .other, a.targetFrame != nil, u.scheme == "about" || u.scheme == "blob" { return .allow }
        // texts, calls, maps, Jobber and WhatsApp open outside
        await UIApplication.shared.open(u)
        return .cancel
    }
    func webView(_ w: WKWebView, createWebViewWith c: WKWebViewConfiguration, for a: WKNavigationAction, windowFeatures f: WKWindowFeatures) -> WKWebView? {
        if let u = a.request.url { if u.host == Self.host { w.load(a.request) } else { UIApplication.shared.open(u) } }
        return nil
    }
    func webView(_ w: WKWebView, requestMediaCapturePermissionFor o: WKSecurityOrigin, initiatedByFrame f: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision { o.host == Self.host ? .prompt : .deny }
}

struct PageView: UIViewRepresentable {
    func makeUIView(context: Context) -> WKWebView { Page.shared.web }
    func updateUIView(_ v: WKWebView, context: Context) {}
}
