import Foundation
import WatchConnectivity

/// Tells the Apple Watch app who's signed in. The watch has no sign-in screen of its own: the iPhone
/// hands it the same sign-in (the wp_session cookie) and the server address, and takes it away again
/// on sign-out. The watch then reads trips and flight status from the server by itself.
final class WatchLink: NSObject, WCSessionDelegate {
    static let shared = WatchLink()
    private var pending: [String: Any]?

    func start() {
        guard WCSession.isSupported() else { return }
        let s = WCSession.default
        if s.delegate == nil { s.delegate = self }
        if s.activationState != .activated { s.activate() }
    }

    /// Call after sign-in, on sign-out and whenever the app comes to the front.
    func push(signedIn: Bool, name: String?) {
        guard WCSession.isSupported() else { return }
        var ctx: [String: Any] = ["server": Config.server.absoluteString, "at": Date().timeIntervalSince1970, "token": "", "name": name ?? "",
                                  "clock": Clock.is24 ? "24" : "12"]
        if signedIn, let c = HTTPCookieStorage.shared.cookies(for: Config.server)?.first(where: { $0.name == "wp_session" }) {
            ctx["token"] = c.value
        }
        DispatchQueue.main.async {
            let s = WCSession.default
            if s.activationState == .activated {
                try? s.updateApplicationContext(ctx)
            } else {
                self.pending = ctx
                self.start()
            }
        }
    }

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        guard activationState == .activated else { return }
        DispatchQueue.main.async {
            if let p = self.pending {
                self.pending = nil
                try? session.updateApplicationContext(p)
            }
        }
    }

    func sessionDidBecomeInactive(_ session: WCSession) {}

    func sessionDidDeactivate(_ session: WCSession) { session.activate() }
}
