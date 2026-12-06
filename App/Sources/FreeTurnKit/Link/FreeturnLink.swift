import Foundation

public enum LinkError: Error, Equatable {
    case invalidScheme, emptyPayload, badEncoding, unsupportedVersion, missingProvider, missingPeer
}

/// Share-ссылка `freeturn://base64url(JSON)`, формат ядра (docs/uri.md) и Android-клиента.
/// С несколькими ссылками на звонки - `freeturnx://` с тем же JSON и списком `links`.
public struct FreeturnLink: Equatable, Sendable {
    public var provider = ""
    public var peer = ""
    public var transport = ""
    public var mode = ""
    public var bond = false
    public var obfProfile = ""
    public var obfKey = ""
    public var obfTimingMs = 0
    public var n = 0
    public var streamsPerCred = 0
    public var clientId = ""
    public var dnsMode = ""
    public var dnsServers = ""
    public var manualCaptcha = false
    public var name = ""
    /// Ссылка на звонок владельца - опционально.
    public var callLink = ""
    public var wgConf = ""
    /// Несколько ссылок (разных сервисов, сервис - по домену); пусто - только callLink.
    public var callLinks: [String] = []

    public static let scheme = "freeturn://"
    /// Та же ссылка с несколькими ссылками на звонки.
    public static let schemeMulti = "freeturnx://"
    public static let version = 1

    /// Все ссылки на звонки из ссылки.
    public var allCallLinks: [String] {
        (callLinks.isEmpty ? [callLink] : callLinks)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    private static func schemeOf(_ s: String) -> String? {
        let lower = s.lowercased()
        return [schemeMulti, scheme].first { lower.hasPrefix($0) }
    }

    public static func looksLikeLink(_ raw: String) -> Bool {
        schemeOf(raw.trimmingCharacters(in: .whitespacesAndNewlines)) != nil
    }

    public static func parse(_ raw: String) throws -> FreeturnLink {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let prefix = schemeOf(trimmed) else { throw LinkError.invalidScheme }
        var payload = String(trimmed.dropFirst(prefix.count))
        while payload.hasSuffix("=") { payload.removeLast() }
        guard !payload.isEmpty else { throw LinkError.emptyPayload }

        var b64 = payload.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        b64 += String(repeating: "=", count: (4 - b64.count % 4) % 4)
        guard let data = Data(base64Encoded: b64),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { throw LinkError.badEncoding }

        guard o["v"] as? Int == version else { throw LinkError.unsupportedVersion }
        func str(_ key: String) -> String { o[key] as? String ?? "" }
        func int(_ key: String) -> Int { o[key] as? Int ?? 0 }
        func bool(_ key: String) -> Bool { o[key] as? Bool ?? false }

        var link = FreeturnLink()
        link.provider = str("provider")
        guard !link.provider.isEmpty else { throw LinkError.missingProvider }
        link.peer = str("peer")
        guard !link.peer.isEmpty else { throw LinkError.missingPeer }
        link.transport = str("transport")
        link.mode = str("mode")
        link.bond = bool("bond")
        link.obfProfile = str("obf")
        link.obfKey = str("key")
        link.obfTimingMs = int("timing")
        link.n = int("n")
        link.streamsPerCred = int("spc")
        link.clientId = str("cid")
        link.dnsMode = str("dns")
        link.dnsServers = str("dnss")
        link.manualCaptcha = bool("mcap")
        link.name = str("name")
        link.callLinks = (o["links"] as? [Any] ?? []).compactMap { $0 as? String }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        link.callLink = str("vk").isEmpty ? (link.callLinks.first ?? "") : str("vk")
        link.wgConf = str("wg")
        return link
    }
}

extension FreeturnLink {
    /// Ссылка `freeturn://base64url(JSON)`. JSON собирается вручную ради порядка ключей,
    /// как у Go json.Marshal и Android: ссылки всех клиентов совпадают байт в байт.
    public func encode() -> String {
        var fields: [(String, String)] = [("v", "\(Self.version)"), ("provider", quote(provider)), ("peer", quote(peer))]
        if !transport.isEmpty { fields.append(("transport", quote(transport))) }
        if !mode.isEmpty { fields.append(("mode", quote(mode))) }
        if bond { fields.append(("bond", "true")) }
        if !obfProfile.isEmpty, obfProfile != ObfProfile.none {
            fields.append(("obf", quote(obfProfile)))
            fields.append(("key", quote(obfKey)))
            if obfTimingMs != 0 { fields.append(("timing", "\(obfTimingMs)")) }
        }
        if n != 0 { fields.append(("n", "\(n)")) }
        if streamsPerCred != 0 { fields.append(("spc", "\(streamsPerCred)")) }
        if !clientId.isEmpty { fields.append(("cid", quote(clientId))) }
        if !dnsMode.isEmpty { fields.append(("dns", quote(dnsMode))) }
        if !dnsServers.isEmpty { fields.append(("dnss", quote(dnsServers))) }
        if manualCaptcha { fields.append(("mcap", "true")) }
        if !name.isEmpty { fields.append(("name", quote(name))) }
        let links = allCallLinks
        if let first = links.first { fields.append(("vk", quote(first))) }
        if !wgConf.isEmpty { fields.append(("wg", quote(wgConf))) }
        if links.count > 1 { fields.append(("links", "[" + links.map(quote).joined(separator: ",") + "]")) }
        let json = "{" + fields.map { "\"\($0.0)\":\($0.1)" }.joined(separator: ",") + "}"
        let b64 = Data(json.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        return (links.count > 1 ? Self.schemeMulti : Self.scheme) + b64
    }

    /// Минимальное JSON-экранирование, как у Android: кавычки, обратная косая, управляющие символы.
    private func quote(_ s: String) -> String {
        var out = "\""
        for ch in s.unicodeScalars {
            switch ch {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case _ where ch.value < 0x20: out += String(format: "\\u%04x", ch.value)
            default: out.unicodeScalars.append(ch)
            }
        }
        return out + "\""
    }
}
