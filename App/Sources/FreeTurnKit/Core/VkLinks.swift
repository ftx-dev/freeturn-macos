import Foundation

/// Как ссылки звонка уходят в ядро. Ядро само чередует несколько ссылок;
/// запасной режим оставляет одну и меняет её приложение.
public enum VkLinkMode {
    public static let single = "single"
    public static let parallel = "parallel"
    public static let fallback = "fallback"
    public static let values = [single, parallel, fallback]

    public static func normalize(_ raw: String) -> String {
        values.contains(raw) ? raw : single
    }
}

extension ClientConfig {
    /// Ссылки выбранного сервиса - их получает ядро.
    public func savedCallLinks() -> [String] { callLinks(for: providerOrigin) }

    /// Что уходит в ядро. Параллель берёт первые N, запас — одну по индексу.
    public func linksSentToCore(fallbackIndex: Int) -> [String] {
        let links = savedCallLinks()
        if links.isEmpty { return [""] }
        guard ProviderOrigin.allowsManyLinks(providerOrigin) else { return [links[0]] }
        switch VkLinkMode.normalize(linkMode) {
        case VkLinkMode.parallel:
            let n = min(max(parallelLinkLimit, 1), links.count)
            return Array(links.prefix(n))
        case VkLinkMode.fallback:
            let index = min(max(fallbackIndex, 0), links.count - 1)
            return [links[index]]
        default:
            return [links[0]]
        }
    }
}
