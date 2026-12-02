import Foundation
import Security

/// Saved VK web session. `header` is the Cookie value the core sends (`remixsid` and `p`).
public struct VKLogin: Equatable, Sendable {
    public var header: String
    public var expires: Date
    public var signedIn: Date

    public init(header: String, expires: Date, signedIn: Date = .distantPast) {
        self.header = header
        self.expires = expires
        self.signedIn = signedIn
    }

    /// The saved login stays until VK rejects it. The clock does not sign the user out.
    public func usable(at _: Date = Date()) -> String? {
        header.isEmpty ? nil : header
    }
}

public struct VKWebSession: Equatable, Sendable {
    public var cookies: String
    public var userAgent: String

    public init(cookies: String, userAgent: String) {
        self.cookies = cookies
        self.userAgent = userAgent
    }
}

public enum VKWeb {
    public static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
}

public enum VKLoginHarvest {
    public static func login(from cookies: [HTTPCookie], now: Date = Date()) -> VKLogin? {
        func pick(_ name: String) -> VKCookies.Pair? {
            guard let cookie = cookies.filter({ $0.name == name && isVK($0.domain) })
                .max(by: { ($0.expiresDate ?? .distantPast) < ($1.expiresDate ?? .distantPast) }) else { return nil }
            return VKCookies.Pair(value: cookie.value, expires: cookie.expiresDate)
        }
        guard let remixsid = pick("remixsid"), let p = pick("p") else { return nil }
        return VKCookies.login(remixsid: remixsid, p: p, now: now)
    }

    /// Полная строка Cookie для ядра. Вход считается готовым, когда появился remixsid.
    public static func session(from cookies: [HTTPCookie], userAgent: String) -> VKWebSession? {
        let pairs = cookies.filter { isSessionHost($0.domain) && !$0.name.isEmpty && !$0.value.isEmpty }
        guard pairs.contains(where: { $0.name == "remixsid" }) else { return nil }
        let header = pairs.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
        return VKWebSession(cookies: header, userAgent: userAgent)
    }

    public static func isVK(_ domain: String) -> Bool {
        let host = domain.hasPrefix(".") ? String(domain.dropFirst()) : domain
        return host == "vk.ru" || host.hasSuffix(".vk.ru")
    }

    private static func isSessionHost(_ domain: String) -> Bool {
        if isVK(domain) { return true }
        let host = domain.hasPrefix(".") ? String(domain.dropFirst()) : domain
        return host == "vk.com" || host.hasSuffix(".vk.com")
    }
}

public enum VKCookies {
    public struct Pair: Equatable, Sendable {
        public var value: String
        public var expires: Date?

        public init(value: String, expires: Date?) {
            self.value = value
            self.expires = expires
        }
    }

    /// Both cookies are required. A saved login is kept until VK rejects it.
    public static func login(remixsid: Pair, p: Pair, now: Date = Date()) -> VKLogin? {
        let sid = remixsid.value.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = p.value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sid.isEmpty, !token.isEmpty else { return nil }
        return VKLogin(header: "remixsid=\(sid); p=\(token)", expires: .distantFuture, signedIn: now)
    }
}

public enum VKAccountStore {
    private static let service = "dev.freeturn.macos.vk"
    private static let account = "login"

    public static func load() -> VKLogin? {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let login = try? JSONDecoder().decode(Stored.self, from: data) else { return nil }
        return VKLogin(header: login.header, expires: login.expires, signedIn: login.signedIn ?? .distantPast)
    }

    public static func save(_ login: VKLogin) {
        let data = (try? JSONEncoder().encode(Stored(header: login.header, expires: login.expires, signedIn: login.signedIn))) ?? Data()
        let attrs: [String: Any] = [kSecValueData as String: data]
        if SecItemUpdate(baseQuery() as CFDictionary, attrs as CFDictionary) == errSecItemNotFound {
            var query = baseQuery()
            query[kSecValueData as String] = data
            query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            SecItemAdd(query as CFDictionary, nil)
        }
    }

    public static func clear() {
        SecItemDelete(baseQuery() as CFDictionary)
    }

    private static func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    private struct Stored: Codable {
        var header: String
        var expires: Date
        var signedIn: Date?
    }
}

public enum VKCalls {
    public enum Failure: Error, Equatable {
        case vk(code: Int, message: String)
        case transport(String)
        case malformed
        case rejected
    }

    /// `calls.start` with a token minted from the saved login. The token is not stored.
    public static func startCall(cookieHeader: String, session: URLSession = .shared) async -> Result<String, Failure> {
        let first = await startCallOnce(cookieHeader: cookieHeader, session: session)
        if case .success = first { return first }
        return await startCallOnce(cookieHeader: cookieHeader, session: session)
    }

    private static func startCallOnce(cookieHeader: String, session: URLSession) async -> Result<String, Failure> {
        let token: String
        switch await webToken(cookieHeader: cookieHeader, session: session) {
        case let .success(value): token = value
        case let .failure(error): return .failure(error)
        }
        guard let url = callURL(host: "api.vk.ru", token: token) else { return .failure(.malformed) }
        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        do {
            let (data, _) = try await session.data(for: req)
            return parseStart(data)
        } catch {
            return .failure(.transport(error.localizedDescription))
        }
    }

    static func parseStart(_ data: Data) -> Result<String, Failure> {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return .failure(.malformed) }
        if let err = obj["error"] as? [String: Any] {
            let code = err["error_code"] as? Int ?? -1
            let msg = err["error_msg"] as? String ?? ""
            return .failure(.vk(code: code, message: msg))
        }
        guard let resp = obj["response"] as? [String: Any],
              let link = resp["join_link"] as? String, !link.isEmpty else { return .failure(.malformed) }
        return .success(link)
    }

    private static func webToken(cookieHeader: String, session: URLSession) async -> Result<String, Failure> {
        guard let url = URL(string: "https://login.vk.ru/?act=web_token") else { return .failure(.malformed) }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 20
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue("https://vk.ru", forHTTPHeaderField: "Origin")
        req.setValue("https://vk.ru/", forHTTPHeaderField: "Referer")
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15", forHTTPHeaderField: "User-Agent")
        req.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        req.httpBody = Data("version=1&app_id=6287487".utf8)
        do {
            let (data, _) = try await session.data(for: req)
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let payload = obj["data"] as? [String: Any],
                  let token = payload["access_token"] as? String, !token.isEmpty else {
                return .failure(.rejected)
            }
            return .success(token)
        } catch {
            return .failure(.transport(error.localizedDescription))
        }
    }

    private static func callURL(host: String, token: String) -> URL? {
        var comps = URLComponents()
        comps.scheme = "https"
        comps.host = host
        comps.path = "/method/calls.start"
        comps.queryItems = [
            URLQueryItem(name: "v", value: "5.276"),
            URLQueryItem(name: "access_token", value: token),
        ]
        return comps.url
    }
}
