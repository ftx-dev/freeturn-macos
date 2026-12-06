import Foundation

/// Веб-сессия OK для ядра (`ok_session.json`): куки ok.ru и User-Agent браузера.
public enum OKLoginHarvest {
    public static let loginURL = URL(string: "https://ok.ru/")!

    public static func isOK(_ domain: String) -> Bool {
        let host = (domain.hasPrefix(".") ? String(domain.dropFirst()) : domain).lowercased()
        return host == "ok.ru" || host.hasSuffix(".ok.ru")
    }

    /// Вход выполнен: есть куки ok.ru и страница ушла с гостевой и со входа.
    /// shortcut: признак - адрес страницы, а не имя куки сессии; если OK оставит адрес прежним,
    /// вход подтверждают кнопкой «Готово», а ядро всё равно проверит сессию при подключении.
    public static func isSignedIn(url: URL?) -> Bool {
        guard let url, let host = url.host, isOK(host) else { return false }
        let rest = (url.path + "?" + (url.query ?? "")).lowercased()
        return !rest.contains("anonym") && !rest.contains("login")
    }

    /// nil - куки ok.ru ещё нет.
    public static func session(from cookies: [HTTPCookie], userAgent: String) -> VKWebSession? {
        let pairs = cookies.filter { isOK($0.domain) && !$0.name.isEmpty && !$0.value.isEmpty }
        guard !pairs.isEmpty else { return nil }
        return VKWebSession(cookies: pairs.map { "\($0.name)=\($0.value)" }.joined(separator: "; "), userAgent: userAgent)
    }
}
