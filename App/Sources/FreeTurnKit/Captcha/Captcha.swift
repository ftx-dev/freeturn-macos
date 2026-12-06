import Foundation

public enum CaptchaURL {
    /// Только локальная страница капчи ядра (порт 8765 на loopback) допускается к показу.
    public static func isLocal(_ url: String) -> Bool {
        guard let c = URLComponents(string: url), c.scheme?.lowercased() == "http",
              c.user == nil, c.password == nil, c.port == 8765,
              let host = c.host?.lowercased() else { return false }
        return host == "127.0.0.1" || host == "localhost"
    }

    /// Капча VK (гость VK WorkSpace): настоящая https-страница сервисов VK, её решает человек.
    public static func isVK(_ url: String) -> Bool {
        guard let c = URLComponents(string: url), c.scheme?.lowercased() == "https",
              c.user == nil, c.password == nil, let host = c.host?.lowercased() else { return false }
        return ["vk.com", "vk.ru", "myteam.mail.ru", "vkteams.com"].contains { host == $0 || host.hasSuffix("." + $0) }
    }

    /// success_token из ответа проверки VK (JSON) или из адреса перехода.
    public static func successToken(in text: String) -> String? {
        for pattern in [#""success_token"\s*:\s*"([^"]+)""#, #"[?&#]success_token=([^&#]+)"#] {
            if let m = text.range(of: pattern, options: .regularExpression) {
                let found = String(text[m])
                if let r = found.range(of: #"(?<=["=])[^"&#=]+(?="?$)"#, options: .regularExpression) {
                    let token = String(found[r]).removingPercentEncoding ?? String(found[r])
                    if !token.isEmpty { return token }
                }
            }
        }
        return nil
    }
}

public enum CaptchaAction: Equatable, Sendable {
    /// Ручная капча в окне приложения.
    case showWindow(String)
    /// Ручная капча в браузере по умолчанию.
    case openBrowser(String)
    /// Автоматическая капча: страницу грузит невидимый браузер.
    case loadHidden(String)
    case dismiss
    case none
}

/// Решает, что делать с каждым событием капчи от ядра. Без интерфейса - чтобы это можно было проверить.
public struct CaptchaPresenter: Sendable {
    private var shownURL: String?
    private var manualURL: String?

    public init() {}

    /// Ручная капча ждёт пользователя (в том числе после того, как он закрыл окно).
    public var needsAttention: Bool { manualURL != nil }

    public mutating func action(for captcha: CaptchaRequest?, target: String) -> CaptchaAction {
        guard let captcha, !captcha.url.isEmpty else {
            guard shownURL != nil else { return .none }
            shownURL = nil
            manualURL = nil
            return .dismiss
        }
        let vk = CaptchaURL.isVK(captcha.url)
        guard CaptchaURL.isLocal(captcha.url) || vk, captcha.url != shownURL else { return .none }
        shownURL = captcha.url
        manualURL = captcha.manual || vk ? captcha.url : nil
        // Токен капчи VK возвращает только окно приложения, браузер его не отдаст.
        if vk { return .showWindow(captcha.url) }
        guard captcha.manual else { return .loadHidden(captcha.url) }
        return present(captcha.url, target: target)
    }

    /// Окно закрыли руками: тот же адрес сам больше не всплывёт (он уже показан), но открыть его снова можно.
    public func reopenAction(target: String) -> CaptchaAction {
        manualURL.map { CaptchaURL.isVK($0) ? .showWindow($0) : present($0, target: target) } ?? .none
    }

    private func present(_ url: String, target: String) -> CaptchaAction {
        target == "browser" ? .openBrowser(url) : .showWindow(url)
    }
}
