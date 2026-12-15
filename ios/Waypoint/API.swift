import Foundation

enum Config {
    /// The Waypoint server (Info.plist WPServerURL, set in project.yml).
    static let server: URL = {
        let s = (Bundle.main.object(forInfoDictionaryKey: "WPServerURL") as? String) ?? ""
        return URL(string: s.isEmpty ? "https://waypoint-025t.onrender.com" : s)!
    }()

    /// Builds from Xcode get Apple's test push service; TestFlight and the App Store the real one.
    static var pushEnvironment: String {
        #if DEBUG
        return "sandbox"
        #else
        return "production"
        #endif
    }
}

struct APIError: LocalizedError {
    let message: String
    var status: Int = 0
    var errorDescription: String? { message }
}

struct Empty: Decodable {}
private struct ErrorBody: Decodable { let error: String? }

/// Talks to the Waypoint server. The sign-in cookie (wp_session) lives in the shared cookie store,
/// so it's sent with every request and survives app restarts, like on the website.
final class API {
    static let shared = API()

    let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.httpCookieStorage = .shared
        c.httpShouldSetCookies = true
        c.httpCookieAcceptPolicy = .always
        c.timeoutIntervalForRequest = 40
        return URLSession(configuration: c)
    }()

    func url(_ path: String, _ query: [String: String] = [:]) -> URL {
        let clean = path.hasPrefix("/") ? String(path.dropFirst()) : path
        var comps = URLComponents(url: Config.server, resolvingAgainstBaseURL: false)!
        comps.path = "/" + clean
        if !query.isEmpty {
            comps.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        return comps.url!
    }

    func get<T: Decodable>(_ path: String, _ query: [String: String] = [:]) async throws -> T {
        var req = URLRequest(url: url(path, query))
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        return try await run(req)
    }

    func send<T: Decodable>(_ path: String, method: String = "POST", body: [String: Any]? = nil) async throws -> T {
        var req = URLRequest(url: url(path))
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body { req.httpBody = try JSONSerialization.data(withJSONObject: body) }
        return try await run(req)
    }

    /// The reply's bytes, for callers that keep a copy on the phone (Home's trips, HomeCache).
    func getData(_ path: String, _ query: [String: String] = [:]) async throws -> Data {
        var req = URLRequest(url: url(path, query))
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        return try await data(for: req)
    }

    /// Raw JSON (for lists the app changes without knowing every field, like trips on Home).
    func json(_ path: String, _ query: [String: String] = [:]) async throws -> Any {
        var req = URLRequest(url: url(path, query))
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let data = try await data(for: req)
        return try JSONSerialization.jsonObject(with: data)
    }

    private func run<T: Decodable>(_ req: URLRequest) async throws -> T {
        let data = try await data(for: req)
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw APIError(message: "Waypoint sent something the app didn't understand. Try again, or update the app.")
        }
    }

    private func data(for req: URLRequest) async throws -> Data {
        #if DEBUG
        // Simulator screenshots of the signed-in app (-wpShot demo-…): made-up answers, nothing sent.
        if Demo.active { return try Demo.reply(req) }
        #endif
        let data: Data
        let resp: URLResponse
        do {
            (data, resp) = try await session.data(for: req)
        } catch {
            throw APIError(message: "Couldn't reach Waypoint. Check your connection and try again.")
        }
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let msg = (try? JSONDecoder().decode(ErrorBody.self, from: data))?.error
            throw APIError(message: msg ?? "Something went wrong (\(status)). Try again.", status: status)
        }
        return data
    }
}
