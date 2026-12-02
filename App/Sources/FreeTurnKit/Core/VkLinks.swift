import Foundation

/// Как ссылки звонка уходят в ядро 5.0.0. Ядро само чередует несколько ссылок;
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
    /// Список, а если его ещё нет — прежняя одна ссылка.
    public func savedCallLinks() -> [String] {
        let listed = callLinks.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        if !listed.isEmpty { return listed }
        let one = callLink.trimmingCharacters(in: .whitespacesAndNewlines)
        return one.isEmpty ? [] : [one]
    }

    /// Что уходит в ядро. Параллель берёт первые N, запас — одну по индексу.
    public func linksSentToCore(fallbackIndex: Int) -> [String] {
        let links = savedCallLinks()
        if links.isEmpty { return [""] }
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
