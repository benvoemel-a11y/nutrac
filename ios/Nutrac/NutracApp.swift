import SwiftUI
import WebKit
import WidgetKit

@main
struct NutracApp: App {
    @StateObject private var web = WebController()

    var body: some Scene {
        WindowGroup {
            WebContainer(controller: web)
                .ignoresSafeArea()
                .background(Theme.current().bg.ignoresSafeArea())
                .onOpenURL { web.handle(url: $0) }
        }
    }
}

struct WebContainer: UIViewRepresentable {
    let controller: WebController
    func makeUIView(context: Context) -> WKWebView { controller.webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

/// Verhindert, dass WKUserContentController den Controller festhält.
final class WeakHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ t: WKScriptMessageHandler) { target = t }
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        target?.userContentController(c, didReceive: m)
    }
}

final class WebController: NSObject, ObservableObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    static let home = URL(string: "https://benvoemel-a11y.github.io/nutrac/")!
    static let host = "benvoemel-a11y.github.io"

    let webView: WKWebView
    private var loaded = false
    private var pendingAction: String?
    private var backgroundSince: Date?
    private var downloadURLs: [ObjectIdentifier: URL] = [:]

    /// navigator.share → iPhone-Teilen-Menü
    private static let shareShim = """
    (function(){
      var h=window.webkit&&window.webkit.messageHandlers&&window.webkit.messageHandlers.nutrac;if(!h)return;
      var cb={},n=0;
      window.__nutracShareDone=function(id,ok){var c=cb[id];if(!c)return;delete cb[id];if(ok)c[0]();else c[1](new DOMException("Abgebrochen","AbortError"))};
      function b64(f){return new Promise(function(res,rej){var r=new FileReader();r.onload=function(){res(String(r.result).split(",")[1]||"")};r.onerror=rej;r.readAsDataURL(f)})}
      function share(d){d=d||{};return new Promise(function(res,rej){var id=++n;cb[id]=[res,rej];
        Promise.all((d.files||[]).map(function(f){return b64(f).then(function(x){return{name:f.name||"datei",type:f.type||"",b64:x}})}))
          .then(function(files){h.postMessage({type:"share",id:id,title:d.title||"",text:d.text||"",url:d.url||"",files:files})})
          .catch(function(e){delete cb[id];rej(e)})})}
      try{Object.defineProperty(navigator,"share",{value:share,configurable:true});Object.defineProperty(navigator,"canShare",{value:function(){return true},configurable:true})}catch(e){}
    })();
    """

    override init() {
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.websiteDataStore = .default()
        let ucc = WKUserContentController()
        ucc.addUserScript(WKUserScript(source: WebController.shareShim, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        cfg.userContentController = ucc
        webView = WKWebView(frame: .zero, configuration: cfg)
        super.init()
        ucc.add(WeakHandler(self), name: "nutrac")
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = false
        webView.allowsLinkPreview = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.isOpaque = false
        webView.backgroundColor = UIColor(Theme.current().bg)
        webView.scrollView.backgroundColor = UIColor(Theme.current().bg)
        if #available(iOS 16.4, *) { webView.isInspectable = true }
        webView.load(URLRequest(url: Self.home))

        NotificationCenter.default.addObserver(self, selector: #selector(didEnterBackground), name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(willEnterForeground), name: UIApplication.willEnterForegroundNotification, object: nil)
    }

    @objc private func didEnterBackground() {
        backgroundSince = Date()
        WidgetCenter.shared.reloadAllTimelines()
    }

    @objc private func willEnterForeground() {
        // nach längerer Pause neu laden, damit neue App-Versionen ankommen
        if let s = backgroundSince, Date().timeIntervalSince(s) > 30 * 60 {
            loaded = false
            webView.reload()
        }
        backgroundSince = nil
    }

    // MARK: Widget-Links (nutrac://manual)

    func handle(url: URL) {
        guard url.scheme == "nutrac" else { return }
        let action = url.host ?? ""
        guard ["manual", "saved", "add"].contains(action) else { return }
        if loaded { run(action) } else { pendingAction = action }
    }

    private func run(_ action: String) {
        webView.evaluateJavaScript("window.nutracOpen?window.nutracOpen('\(action)'):(window.__nutracPending='\(action)')", completionHandler: nil)
    }

    // MARK: Nachrichten aus der Web-App

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        let d = Shared.defaults
        switch type {
        case "sync":
            if let v = body["token"] as? String { d.set(v, forKey: "token") }
            if let v = body["url"] as? String { d.set(v, forKey: "url") }
            if let v = body["key"] as? String { d.set(v, forKey: "key") }
            if let v = body["wm"] as? String { d.set(v, forKey: "wm") }
            if let v = body["dark"] as? Bool { d.set(v, forKey: "dark") }
            if let g = body["goal"], !(g is NSNull) { d.set(Shared.number(g), forKey: "goal") }
            if let e = body["eaten"], !(e is NSNull) {
                d.set(Shared.number(e), forKey: "eatenCache")
                d.set(Shared.dayKey(), forKey: "eatenDay")
            }
            let bg = UIColor(Theme.current().bg)
            webView.backgroundColor = bg
            webView.scrollView.backgroundColor = bg
            WidgetCenter.shared.reloadAllTimelines()
        case "logout":
            ["token", "goal", "eatenCache", "eatenDay", "mealsCache"].forEach { d.removeObject(forKey: $0) }
            WidgetCenter.shared.reloadAllTimelines()
        case "share":
            share(body)
        default:
            break
        }
    }

    private func share(_ body: [String: Any]) {
        let id = (body["id"] as? NSNumber)?.intValue ?? 0
        var items: [Any] = []
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("teilen", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for f in (body["files"] as? [[String: Any]]) ?? [] {
            guard let b = f["b64"] as? String, let data = Data(base64Encoded: b) else { continue }
            let name = ((f["name"] as? String) ?? "datei").replacingOccurrences(of: "/", with: "-")
            let url = dir.appendingPathComponent(name)
            if (try? data.write(to: url)) != nil { items.append(url) }
        }
        let text = (body["text"] as? String) ?? ""
        let link = (body["url"] as? String) ?? ""
        if items.isEmpty {
            var t = text
            if !link.isEmpty { t = t.isEmpty ? link : (t.contains(link) ? t : t + "\n" + link) }
            if !t.isEmpty { items.append(t) }
        }
        guard !items.isEmpty else { finishShare(id, false); return }
        let vc = UIActivityViewController(activityItems: items, applicationActivities: nil)
        vc.completionWithItemsHandler = { [weak self] _, ok, _, _ in self?.finishShare(id, ok) }
        present(vc)
    }

    private func finishShare(_ id: Int, _ ok: Bool) {
        webView.evaluateJavaScript("window.__nutracShareDone&&window.__nutracShareDone(\(id),\(ok ? "true" : "false"))", completionHandler: nil)
    }

    private func present(_ vc: UIViewController) {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
              var top = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController ?? scene.windows.first?.rootViewController else { return }
        while let p = top.presentedViewController { top = p }
        vc.popoverPresentationController?.sourceView = top.view
        top.present(vc, animated: true)
    }

    // MARK: Navigation

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loaded = true
        if let a = pendingAction { pendingAction = nil; run(a) }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if action.shouldPerformDownload { decisionHandler(.download); return }
        guard let url = action.request.url else { decisionHandler(.allow); return }
        let scheme = url.scheme?.lowercased() ?? ""
        if ["about", "blob", "data"].contains(scheme) { decisionHandler(.allow); return }
        if (scheme == "https" || scheme == "http") && url.host == Self.host { decisionHandler(.allow); return }
        if action.targetFrame?.isMainFrame == false { decisionHandler(.allow); return }
        // alles andere (WhatsApp, SMS, fremde Seiten) außerhalb öffnen
        UIApplication.shared.open(url)
        decisionHandler(.cancel)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        decisionHandler(response.canShowMIMEType ? .allow : .download)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { download.delegate = self }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { download.delegate = self }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url {
            if url.host == Self.host { webView.load(action.request) } else { UIApplication.shared.open(url) }
        }
        return nil
    }

    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType, decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        decisionHandler(origin.host == Self.host ? .grant : .prompt)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        loaded = false
        webView.reload()
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let a = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler() })
        present(a)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let a = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "Abbrechen", style: .cancel) { _ in completionHandler(false) })
        a.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler(true) })
        present(a)
    }

    // MARK: Downloads (Backup, PDF) → Teilen-Menü

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(suggestedFilename.isEmpty ? "nutrac-datei" : suggestedFilename)
        try? FileManager.default.removeItem(at: url)
        downloadURLs[ObjectIdentifier(download)] = url
        completionHandler(url)
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let url = downloadURLs.removeValue(forKey: ObjectIdentifier(download)) else { return }
        present(UIActivityViewController(activityItems: [url], applicationActivities: nil))
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        downloadURLs.removeValue(forKey: ObjectIdentifier(download))
    }
}
