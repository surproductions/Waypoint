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
        let web = Self.make(context.coordinator, page: page, query: query, pullReloads: pullReloads)
        context.coordinator.load(page: page)
        context.coordinator.lastReload = reload
        return web
    }

    /// A web view set up for Waypoint's own pages, with nothing loaded yet (Ask Waypoint keeps one: AskWeb).
    @MainActor static func make(_ c: Coordinator, page: String, query: [String: String], pullReloads: Bool) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()
        cfg.applicationNameForUserAgent = "WaypointApp/1.0 Mobile/15E148 Safari/604.1"
        cfg.allowsInlineMediaPlayback = true
        cfg.userContentController.add(WeakHandler(c), name: "wp")
        // Settings chosen in the app's own Settings reach the website pages too: before each page loads,
        // copy them into the site's saved settings (waypoint.settings.v1).
        cfg.userContentController.addUserScript(settings())
        let web = WKWebView(frame: .zero, configuration: cfg)
        web.isOpaque = false
        // The page colour of the chosen theme, so nothing flashes a different colour while the page loads.
        web.backgroundColor = Look.current.palette.pageUI
        web.scrollView.backgroundColor = Look.current.palette.pageUI
        web.navigationDelegate = c
        web.uiDelegate = c
        if pullReloads {
            let refresh = UIRefreshControl()
            refresh.addTarget(c, action: #selector(Coordinator.pulled(_:)), for: .valueChanged)
            web.scrollView.refreshControl = refresh
        }
        c.web = web
        c.page = page
        c.query = query
        return web
    }

    @MainActor static func settings() -> WKUserScript {
        WKUserScript(source: settingsScript(), injectionTime: .atDocumentStart, forMainFrameOnly: true)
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
        /// Ask Waypoint's page: ready to show, loaded, couldn't load, or closed by iOS to save memory (AskWeb).
        var onReady: (() -> Void)?
        var onLoaded: (() -> Void)?
        var onFail: (() -> Void)?
        var onGone: (() -> Void)?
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
            if body["askReady"] as? Bool == true { onReady?(); return }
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
            onLoaded?()
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            webView.scrollView.refreshControl?.endRefreshing()
            failed(error)
        }

        /// No connection: the page never started.
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            webView.scrollView.refreshControl?.endRefreshing()
            failed(error)
        }

        /// A load replaced by a newer one (cancelled) isn't a failure.
        private func failed(_ error: Error) {
            let e = error as NSError
            if e.domain == NSURLErrorDomain && e.code == NSURLErrorCancelled { return }
            onFail?()
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { onGone?() }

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

// MARK: - Ask Waypoint

/// Ask Waypoint's web page, kept for the session (Dec 2026, the user's recording: every opening rose empty, then showed
/// Waypoint's loading star, then the chat). Opened again, the chat is there at once, with what was said. Loaded afresh
/// after half an hour, for another account, or when a setting the page uses has changed. Nothing is loaded before the
/// first tap, so nobody's flight lookups are spent on a chat they don't open.
@MainActor
final class AskWeb: ObservableObject {
    static let shared = AskWeb()
    /// The chat has drawn itself: the cover (AskChat) can go.
    @Published private(set) var ready = false
    @Published private(set) var failed = false
    private(set) var web: WKWebView?
    private var coordinator: WebPage.Coordinator?
    private var key: String?
    private var loadedAt = Date.distantPast
    /// Counts loads, so an old one's late news is ignored.
    private var run = 0

    /// Makes the web view, with nothing in it (iPhone needs a moment for the first one).
    func warmUp() {
        guard web == nil else { return }
        let c = WebPage.Coordinator()
        c.onReady = { [weak self] in self?.show() }
        c.onLoaded = { [weak self] in
            guard let self else { return }
            // A page that never says it's ready (signed out, an error page): show it as it is.
            let mine = self.run
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(4))
                if let self, self.run == mine { self.show() }
            }
        }
        c.onFail = { [weak self] in
            guard let self, !self.ready else { return }
            self.failed = true
            self.key = nil
        }
        c.onGone = { [weak self] in
            guard let self else { return }
            if self.web?.window != nil { self.load() } else { self.forget() }
        }
        coordinator = c
        web = WebPage.make(c, page: "plan", query: ["ask": "1"], pullReloads: false)
    }

    /// Before the sheet opens: the page as it was, or a fresh load.
    func prepare(reload: Int) {
        warmUp()
        let want = "\(reload)|\(WebPage.settingsScript())"
        if key == want, !failed, Date().timeIntervalSince(loadedAt) < 30 * 60 { return }
        key = want
        load()
    }

    func load() {
        guard let web, let coordinator else { return }
        run += 1
        loadedAt = Date()
        ready = false
        failed = false
        web.configuration.userContentController.removeAllUserScripts()
        web.configuration.userContentController.addUserScript(WebPage.settings())
        #if DEBUG
        if Demo.active { web.loadHTMLString(Demo.askPage, baseURL: nil); return }
        #endif
        coordinator.load(page: "plan")
    }

    /// Signed out, or iOS closed the page to save memory: the next opening starts over.
    func forget() {
        run += 1
        web = nil
        coordinator = nil
        key = nil
        ready = false
        failed = false
    }

    private func show() { if !ready { ready = true } }
}

/// Ask Waypoint's sheet: the website's chat, under a drawing of its first screen until it's ready.
struct AskChat: View {
    let onClose: () -> Void
    @ObservedObject private var page = AskWeb.shared
    @State private var slow = false
    /// The kept chat needs a moment to draw itself again in a new sheet (it was blank until then): the outline stays on
    /// while the sheet grows.
    @State private var settled = false

    var body: some View {
        ZStack {
            AskPage().ignoresSafeArea(edges: .bottom)
            if !page.ready || !settled { cover.transition(.opacity) }
        }
        .animation(.easeOut(duration: 0.22), value: page.ready && settled)
        .task {
            try? await Task.sleep(for: .milliseconds(280))
            settled = true
        }
        .task(id: page.ready) {
            slow = false
            guard !page.ready else { return }
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled { withAnimation(.wpQuick) { slow = true } }
        }
    }

    /// The chat's own first screen in outline: its title, where the messages go, the box at the bottom. The words sit
    /// where the website draws them (.assist-head), so the chat takes over without a jump.
    private var cover: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Ask Waypoint").font(.system(size: 20, weight: .bold))
                    Text("Answers from Waypoint's flight data and shared loads").font(.system(size: 13)).foregroundStyle(Theme.ink2)
                }
                Spacer(minLength: 0)
                Button(action: onClose) { CloseCircle() }.buttonStyle(PressStyle(scale: 0.9)).accessibilityLabel("Close")
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            Rectangle().fill(Theme.line).frame(height: 1)
            if page.failed {
                VStack(spacing: 14) {
                    Text("Couldn't open Ask Waypoint").font(.headline)
                    Text("Check your connection and try again.").font(.subheadline).foregroundStyle(Theme.ink2)
                    Button("Try again") { page.load() }.buttonStyle(.wpProminent)
                }
                .multilineTextAlignment(.center).padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Theme.sunken).frame(width: 290, height: 84)
                    ForEach([270, 230, 150], id: \.self) { w in
                        Capsule().fill(Theme.sunken).frame(width: CGFloat(w), height: 36)
                    }
                    if slow {
                        Text("Taking longer than usual…").font(.subheadline).foregroundStyle(Theme.ink2).padding(.top, 8)
                    }
                    Spacer(minLength: 0)
                    Capsule().fill(Theme.sunken).frame(height: 46)
                }
                .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 10)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(slow ? "Taking longer than usual" : "Opening")
            }
        }
        .background(Theme.background.ignoresSafeArea())
    }
}

/// The kept web view, in a frame of its own: each opening of the sheet puts it in the new sheet.
private struct AskPage: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let box = UIView()
        put(in: box)
        return box
    }
    func updateUIView(_ box: UIView, context: Context) { if box.subviews.isEmpty { put(in: box) } }

    private func put(in box: UIView) {
        guard let web = AskWeb.shared.web else { return }
        web.frame = box.bounds
        web.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        box.addSubview(web)
    }
}
