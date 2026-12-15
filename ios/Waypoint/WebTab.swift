import SwiftUI
import WebKit

/// A Waypoint web page inside the app (Routes, Map, Requests, Settings), signed in with the app's
/// cookie. The site sees "WaypointApp/" in the user agent and hides its own tab bar and Home Screen guide.
struct WebTab: View {
    let page: String
    let title: String
    var query: [String: String] = [:]
    /// Pull down to load the page again. Off for Ask Waypoint (Dec 2026, the user's screenshot): a chat has nothing to
    /// refresh, and the sheet closes with its own drag or the chat's ✕.
    var pullReloads = true
    @EnvironmentObject private var app: AppState

    var body: some View {
        WebPage(page: page, query: query, reload: app.webReload, pullReloads: pullReloads)
            // The page colour behind the status bar and top bar, like the website's header.
            .background {
                VStack(spacing: 0) {
                    Theme.heroA.frame(height: 260)
                    Theme.background
                }
                .ignoresSafeArea()
            }
            .containerBackground(Theme.heroA, for: .navigation)
            .ignoresSafeArea(edges: .bottom)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text(title).font(.headline)
                }.sharedBackgroundVisibility(.hidden)
            }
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

/// The app's Appearance menu tells every open web page (they also follow it on their next load).
extension Notification.Name {
    static let wpTheme = Notification.Name("wpTheme")
    static let wpClock = Notification.Name("wpClock")
    /// Ask Waypoint (in its sheet) was closed, or wants a screen opened: userInfo["open"] = link or "".
    static let wpCloseAsk = Notification.Name("wpCloseAsk")
}

/// The web page posts { theme, look, homeAirport… } here (app.jsx); a weak hop avoids a retain cycle.
private final class WeakHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ t: WKScriptMessageHandler) { target = t }
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        target?.userContentController(c, didReceive: m)
    }
}

private struct WebPage: UIViewRepresentable {
    let page: String
    let query: [String: String]
    let reload: Int
    var pullReloads = true

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()
        cfg.applicationNameForUserAgent = "WaypointApp/1.0 Mobile/15E148 Safari/604.1"
        cfg.allowsInlineMediaPlayback = true
        cfg.userContentController.add(WeakHandler(context.coordinator), name: "wp")
        // Settings chosen in the app's own Settings reach the website pages too: before each page loads,
        // copy them into the site's saved settings (waypoint.settings.v1).
        cfg.userContentController.addUserScript(WKUserScript(source: Self.settingsScript(), injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let web = WKWebView(frame: .zero, configuration: cfg)
        web.isOpaque = false
        // The page colour of the chosen theme, so nothing flashes a different colour while the page loads.
        web.backgroundColor = Look.current.palette.pageUI
        web.scrollView.backgroundColor = Look.current.palette.pageUI
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        if pullReloads {
            let refresh = UIRefreshControl()
            refresh.addTarget(context.coordinator, action: #selector(Coordinator.pulled(_:)), for: .valueChanged)
            web.scrollView.refreshControl = refresh
        }
        context.coordinator.web = web
        context.coordinator.page = page
        context.coordinator.query = query
        context.coordinator.load(page: page)
        context.coordinator.lastReload = reload
        return web
    }

    static func settingsScript() -> String {
        let d = UserDefaults.standard
        var native: [String: String] = [:]
        for (key, field) in [("wp.theme", "theme"), (Look.key, "look"), (Clock.key, "clock"), ("wp.homeAirport", "homeAirport"),
                             ("wp.homeAirline", "homeAirline"), ("wp.loadsUrl", "loadsUrl")] {
            if let v = d.string(forKey: key) { native[field] = v }
        }
        let json = (try? JSONSerialization.data(withJSONObject: native)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        return "try{var k='waypoint.settings.v1',s=JSON.parse(localStorage.getItem(k)||'{}'),n=\(json);for(var x in n){if(n[x]!==''||x==='loadsUrl')s[x]=n[x]}localStorage.setItem(k,JSON.stringify(s))}catch(e){}"
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        // Signed in as someone new: load the page again with the new cookie.
        if context.coordinator.lastReload != reload {
            context.coordinator.lastReload = reload
            context.coordinator.load(page: page)
        }
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        weak var web: WKWebView?
        var lastReload = 0
        var page = ""
        var query: [String: String] = [:]
        private var themeObserver: NSObjectProtocol?
        private var lookObserver: NSObjectProtocol?
        private var clockObserver: NSObjectProtocol?

        override init() {
            super.init()
            themeObserver = NotificationCenter.default.addObserver(forName: .wpTheme, object: nil, queue: .main) { [weak self] n in
                guard let t = n.object as? String, ["system", "light", "dark"].contains(t) else { return }
                MainActor.assumeIsolated {
                    self?.web?.evaluateJavaScript("window.__wpSetTheme && window.__wpSetTheme('\(t)')")
                }
            }
            // A new theme (Themes.swift): the page wears it too, and so does what shows behind the page.
            lookObserver = NotificationCenter.default.addObserver(forName: .wpLook, object: nil, queue: .main) { [weak self] n in
                guard let l = n.object as? String, let look = Look(rawValue: l) else { return }
                MainActor.assumeIsolated {
                    guard let web = self?.web else { return }
                    web.backgroundColor = look.palette.pageUI
                    web.scrollView.backgroundColor = look.palette.pageUI
                    web.evaluateJavaScript("window.__wpSetLook && window.__wpSetLook('\(look.rawValue)')")
                }
            }
            clockObserver = NotificationCenter.default.addObserver(forName: .wpClock, object: nil, queue: .main) { [weak self] n in
                guard let c = n.object as? String, ["12", "24"].contains(c) else { return }
                MainActor.assumeIsolated {
                    self?.web?.evaluateJavaScript("window.__wpSetClock && window.__wpSetClock('\(c)')")
                }
            }
        }

        func load(page: String) {
            Task { @MainActor in
                await WebCookies.copyToWeb()
                web?.load(URLRequest(url: API.shared.url("", query.merging(["tab": page]) { $1 })))
            }
        }

        // The site's Appearance and home airport, so the app's own screens match.
        func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
            guard let body = m.body as? [String: Any] else { return }
            if body["closeAsk"] as? Bool == true {
                NotificationCenter.default.post(name: .wpCloseAsk, object: nil, userInfo: ["open": body["open"] as? String ?? ""])
                return
            }
            if let t = body["theme"] as? String, ["system", "light", "dark"].contains(t) {
                UserDefaults.standard.set(t, forKey: "wp.theme")
            }
            // Chosen on the website's Settings inside the app: the app's own screens follow.
            if let l = body["look"] as? String, let look = Look(rawValue: l), look != Look.current { Look.set(look) }
            if let c = body["clock"] as? String, ["12", "24"].contains(c), UserDefaults.standard.string(forKey: Clock.key) != c {
                UserDefaults.standard.set(c, forKey: Clock.key)
            }
            if let a = body["homeAirline"] as? String, a.count <= 2 { UserDefaults.standard.set(a, forKey: "wp.homeAirline") }
            if let l = body["loadsUrl"] as? String, l.count < 500 { UserDefaults.standard.set(l, forKey: "wp.loadsUrl") }
            if let h = body["homeAirport"] as? String, h.count == 3 {
                UserDefaults.standard.set(h, forKey: "wp.homeAirport")
            }
            if let a = body["avatarColor"] as? String, a.hasPrefix("#"), a.count == 7 {
                UserDefaults.standard.set(a, forKey: "wp.avatarColor")
            }
        }

        @objc func pulled(_ sender: UIRefreshControl) {
            // The page this tab opened with, not web.reload(): the site drops its query once it has used it (?tab=,
            // ?support=…), so reloading the address it ends up at could show the website's Home instead.
            load(page: page)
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
