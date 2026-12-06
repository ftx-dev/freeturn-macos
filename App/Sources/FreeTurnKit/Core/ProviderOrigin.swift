import Foundation

/// Сервис звонков, через который идёт relay (`providerOrigin` ядра = `-provider-origin`).
/// Значения - контракт с ядром и Android ServerJson.
public enum ProviderOrigin {
    public static let vk = "vk.ru"
    public static let ok = "ok.ru"
    public static let telemost = "telemost.yandex.ru"
    /// VK WorkSpace: гостевой вход по приглашению, аккаунт не нужен.
    public static let workspace = "calls.myteam.mail.ru"
    public static let values = [vk, ok, telemost, workspace]

    /// Серверы до поддержки других сервисов были только VK: пустое и незнакомое значение - VK.
    public static func normalize(_ raw: String) -> String { values.contains(raw) ? raw : vk }

    private static let hosts: [(String, [String])] = [
        (vk, ["vk.ru", "vk.com"]),
        (ok, ["ok.ru", "odnoklassniki.ru"]),
        (telemost, ["telemost.yandex.ru", "telemost.yandex.com", "telemost.360.yandex.ru"]),
        (workspace, [workspace]),
    ]

    /// Хост ссылки на звонок. Ссылка без схемы читается как `host/path`; nil - не URL (голый код звонка).
    public static func host(of raw: String) -> String? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, !s.contains(where: \.isWhitespace),
              let c = URLComponents(string: s.contains("://") ? s : "https://" + s),
              let scheme = c.scheme?.lowercased(), scheme == "https" || scheme == "http",
              var host = c.host?.lowercased() else { return nil }
        while host.hasSuffix(".") { host.removeLast() }
        // У кода звонка нет точек, у домена - есть.
        return host.contains(".") ? host : nil
    }

    /// Сервис по домену: точное совпадение или поддомен. nil - голый код или чужой домен.
    public static func from(link raw: String) -> String? {
        guard let host = host(of: raw) else { return nil }
        return hosts.first { _, list in list.contains { host == $0 || host.hasSuffix("." + $0) } }?.0
    }

    /// Ссылка с доменом, который ядро не обслужит.
    public static func isForeign(_ raw: String) -> Bool { host(of: raw) != nil && from(link: raw) == nil }

    /// VK и OK пускают в звонок только из аккаунта; Телемост и WorkSpace - гостем.
    public static func needsAccount(_ origin: String) -> Bool { origin == vk || origin == ok }

    /// Телемост - одна ссылка на встречу, её же знает сервер.
    public static func allowsManyLinks(_ origin: String) -> Bool { origin != telemost }
}

/// Режим потока встречи Телемоста (`vk.telemostPerf`). Быстрее - больше лишнего трафика.
public enum TelemostPerf {
    public static let eco = "eco"
    public static let balanced = "balanced"
    public static let fast = "fast"
    public static let values = [eco, balanced, fast]
}

/// Несколько ссылок из одного ввода: через пробел, перенос строки, запятую или точку с запятой.
public enum CallLinkSplit {
    public static func split(_ raw: String) -> [String] {
        // Поле склеивает вставку без разделителя: режем и перед каждой схемой.
        let spaced = raw.replacingOccurrences(of: #"(?<=\S)(?=https?://)"#, with: " ",
                                              options: [.regularExpression, .caseInsensitive])
        var seen = Set<String>()
        return spaced.components(separatedBy: CharacterSet(charactersIn: ",;").union(.whitespacesAndNewlines))
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}

extension ClientConfig {
    /// Ссылки сервиса origin без пустых полей редактора. У каждого сервиса свой набор.
    public func callLinks(for origin: String) -> [String] {
        let raw: [String]
        switch origin {
        case ProviderOrigin.ok: raw = okCallLinks
        case ProviderOrigin.telemost: raw = telemostCallLinks
        case ProviderOrigin.workspace: raw = workspaceCallLinks
        default: raw = callLinks.isEmpty ? [callLink] : callLinks
        }
        return raw.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    /// Ссылки как в редакторе - с пустыми полями. Хотя бы одно поле.
    public func editorLinks(for origin: String) -> [String] {
        let raw: [String]
        switch origin {
        case ProviderOrigin.ok: raw = okCallLinks
        case ProviderOrigin.telemost: raw = Array(telemostCallLinks.prefix(1))
        case ProviderOrigin.workspace: raw = workspaceCallLinks
        default: raw = callLinks.isEmpty ? [callLink] : callLinks
        }
        return raw.isEmpty ? [""] : raw
    }

    /// Заменяет набор сервиса origin (пустые поля сохраняются - это редактор), не трогая другие.
    public mutating func setCallLinks(_ links: [String], for origin: String) {
        switch origin {
        case ProviderOrigin.ok: okCallLinks = links
        case ProviderOrigin.telemost: telemostCallLinks = Array(links.prefix(1))
        case ProviderOrigin.workspace: workspaceCallLinks = links
        default:
            callLinks = links
            callLink = links.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? ""
        }
        parallelLinkLimit = min(parallelLinkLimit, max(links.count, 1))
    }

    /// Все ссылки всех сервисов - для «Поделиться».
    public func allCallLinks() -> [String] {
        var seen = Set<String>()
        return ProviderOrigin.values.flatMap { callLinks(for: $0) }.filter { seen.insert($0).inserted }
    }

    /// Раскладывает ссылки по сервисам по домену. Голый код - сервису fallback.
    /// Набор fallback заменяется, другие пополняются; чужие домены отбрасываются.
    /// Если у fallback ссылок не осталось, активным становится первый сервис со ссылками.
    public mutating func placeCallLinksByDomain(_ links: [String], fallback: String, replacing: Bool = true) {
        var groups: [String: [String]] = [:]
        var order: [String] = []
        for link in links where !ProviderOrigin.isForeign(link) {
            let origin = ProviderOrigin.from(link: link) ?? fallback
            if groups[origin] == nil { order.append(origin) }
            groups[origin, default: []].append(link)
        }
        for origin in order {
            let mine = groups[origin] ?? []
            let base = origin == fallback && replacing ? [] : callLinks(for: origin)
            // Телемост - одна ссылка: новая заменяет прежнюю.
            setCallLinks(origin == ProviderOrigin.telemost ? mine : base + mine.filter { !base.contains($0) }, for: origin)
        }
        if replacing, groups[fallback] == nil { setCallLinks([], for: fallback) }
        providerOrigin = !callLinks(for: fallback).isEmpty ? fallback : (order.first ?? fallback)
    }

    /// Аккаунт, без которого relay выбранного сервиса не пустят в звонок.
    public var requiredAccount: String? {
        provider == Provider.relay && ProviderOrigin.needsAccount(providerOrigin) ? providerOrigin : nil
    }
}
