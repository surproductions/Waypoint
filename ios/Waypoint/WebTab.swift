import SwiftUI
import WebKit

/// A Waypoint web page inside the app (Routes, Map, Requests, Settings), signed in with the app's
/// cookie. The site sees "WaypointApp/" in the user agent and hides its own tab bar and Home Screen guide.
struct WebTab: View {
    let page: String
    let title: String
    @EnvironmentObject private var app: AppState

    var body: some View {
        WebPage(page: page, reload: app.webReload)
            .background(Theme.background)
            .ignoresSafeArea(edges: .bottom)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
    }
}

/// Copies the sign-in cookie between the app and its web pages.
enum WebCookies {
    @MainActor static func copyToWeb() async {
        let store = WKWebsiteDataStore.default().httpCookieStore
        for c in HTTPCookieStorage.shared.cookies(for: Config.server) ?? [] { await store.setCookie(c) }
    }
    @MainActor static func clear() async {
        let store = WKWebsiteDataStore.default().httpCookieStore
        for c in await store.allCookies() where Config.server.host.map({ c.domain.hasSuffix($0) }) ?? false {
            await store.deleteCookie(c)
        }
    }
}

private struct WebPage: UIViewRepresentable {
    let page: String
    let reload: Int

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()
        cfg.applicationNameForUserAgent = "WaypointApp/1.0 Mobile/15E148 Safari/604.1"
        cfg.allowsInlineMediaPlayback = true
        let web = WKWebView(frame: .zero, configuration: cfg)
        web.isOpaque = false
        web.backgroundColor = UIColor(named: "LaunchBackground")
        web.scrollView.backgroundColor = UIColor(named: "LaunchBackground")
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        let refresh = UIRefreshControl()
        refresh.addTarget(context.coordinator, action: #selector(Coordinator.pulled(_:)), for: .valueChanged)
        web.scrollView.refreshControl = refresh
        context.coordinator.web = web
        context.coordinator.load(page: page)
        context.coordinator.lastReload = reload
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        // Signed in as someone new: load the page again with the new cookie.
        if context.coordinator.lastReload != reload {
            context.coordinator.lastReload = reload
            context.coordinator.load(page: page)
        }
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        weak var web: WKWebView?
        var lastReload = 0

        func load(page: String) {
            Task { @MainActor in
                await WebCookies.copyToWeb()
                web?.load(URLRequest(url: API.shared.url("", ["tab": page])))
            }
        }

        @objc func pulled(_ sender: UIRefreshControl) {
            web?.reload()
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            webView.scrollView.refreshControl?.endRefreshing()
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            webView.scrollView.refreshControl?.endRefreshing()
        }

        // Other sites (the employee travel site, Google Flights, Booking.com...) open in Safari.
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = action.request.url else { return decisionHandler(.allow) }
            let ours = url.host == Config.server.host || url.scheme == "about" || url.scheme == "blob" || url.scheme == "data"
            if !ours && (url.scheme == "http" || url.scheme == "https" || url.scheme == "mailto" || url.scheme == "tel" || url.scheme == "sms") {
                UIApplication.shared.open(url)
                return decisionHandler(.cancel)
            }
            decisionHandler(.allow)
        }

        // window.open / target=_blank
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let url = action.request.url { UIApplication.shared.open(url) }
            return nil
        }

        // The site uses alert / confirm / prompt (e.g. "Delete this trip?"); WKWebView needs these to show them.
        func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
            let a = UIAlertController(title: nil, message: message, preferredStyle: .alert)
            a.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler() })
            present(a, from: webView, orElse: completionHandler)
        }

        func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
            let a = UIAlertController(title: nil, message: message, preferredStyle: .alert)
            a.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in completionHandler(false) })
            a.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler(true) })
            present(a, from: webView) { completionHandler(false) }
        }

        func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                     initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (String?) -> Void) {
            let a = UIAlertController(title: nil, message: prompt, preferredStyle: .alert)
            a.addTextField { $0.text = defaultText }
            a.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in completionHandler(nil) })
            a.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler(a.textFields?.first?.text) })
            present(a, from: webView) { completionHandler(nil) }
        }

        private func present(_ alert: UIAlertController, from view: UIView, orElse fallback: @escaping () -> Void) {
            var top = view.window?.rootViewController
            while let next = top?.presentedViewController { top = next }
            guard let top else { fallback(); return }
            top.present(alert, animated: true)
        }
    }
}
