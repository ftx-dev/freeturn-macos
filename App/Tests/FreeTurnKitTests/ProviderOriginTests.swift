import Foundation
import Testing
@testable import FreeTurnKit

@Test func originByDomain() {
    #expect(ProviderOrigin.from(link: "https://vk.com/call/join/a") == ProviderOrigin.vk)
    #expect(ProviderOrigin.from(link: "vk.ru/call/join/a") == ProviderOrigin.vk)
    #expect(ProviderOrigin.from(link: "https://m.ok.ru/joincall/a") == ProviderOrigin.ok)
    #expect(ProviderOrigin.from(link: "https://telemost.yandex.ru/j/1") == ProviderOrigin.telemost)
    #expect(ProviderOrigin.from(link: "https://calls.myteam.mail.ru/join/x") == ProviderOrigin.workspace)
    #expect(ProviderOrigin.from(link: "https://notvk.com/call") == nil)
    #expect(ProviderOrigin.from(link: "abcDEF123") == nil)
    #expect(ProviderOrigin.isForeign("https://zoom.us/j/1"))
    #expect(!ProviderOrigin.isForeign("abcDEF123"))
}

@Test func splitAcceptsAnySeparatorAndGluedPaste() {
    #expect(CallLinkSplit.split("https://vk.ru/a,https://ok.ru/b; c\nhttps://vk.ru/a") == ["https://vk.ru/a", "https://ok.ru/b", "c"])
    #expect(CallLinkSplit.split("https://vk.ru/ahttps://ok.ru/b") == ["https://vk.ru/a", "https://ok.ru/b"])
    #expect(CallLinkSplit.split("  ") == [])
}

@Test func placeByDomainKeepsEachServiceSeparate() {
    var c = ClientConfig()
    c.okCallLinks = ["https://ok.ru/joincall/old"]
    c.placeCallLinksByDomain(["https://vk.ru/call/join/a", "https://ok.ru/joincall/b", "code", "https://zoom.us/x",
                              "https://telemost.yandex.ru/j/1", "https://telemost.yandex.ru/j/2"], fallback: ProviderOrigin.vk)
    #expect(c.providerOrigin == ProviderOrigin.vk)
    #expect(c.callLinks(for: ProviderOrigin.vk) == ["https://vk.ru/call/join/a", "code"])
    #expect(c.callLink == "https://vk.ru/call/join/a")
    #expect(c.callLinks(for: ProviderOrigin.ok) == ["https://ok.ru/joincall/old", "https://ok.ru/joincall/b"])
    #expect(c.callLinks(for: ProviderOrigin.telemost) == ["https://telemost.yandex.ru/j/1"])
}

@Test func placeByDomainSwitchesWhenChosenServiceGetsNothing() {
    var c = ClientConfig()
    c.placeCallLinksByDomain(["https://ok.ru/joincall/b"], fallback: ProviderOrigin.vk)
    #expect(c.providerOrigin == ProviderOrigin.ok)
    #expect(c.callLinks(for: ProviderOrigin.vk).isEmpty)
}

@Test func accountsOnlyForVKAndOK() {
    var c = ClientConfig()
    #expect(c.requiredAccount == ProviderOrigin.vk)
    c.providerOrigin = ProviderOrigin.ok
    #expect(c.requiredAccount == ProviderOrigin.ok)
    c.providerOrigin = ProviderOrigin.workspace
    #expect(c.requiredAccount == nil)
    c.providerOrigin = ProviderOrigin.ok
    c.provider = Provider.direct
    #expect(c.requiredAccount == nil)
}

@Test func oldServerJsonIsVKAndNewFieldsRoundTrip() throws {
    let old = try JSONDecoder().decode(ClientConfig.self, from: Data(#"{"callLink":"L","providerOrigin":"zoom"}"#.utf8))
    #expect(old.providerOrigin == ProviderOrigin.vk)
    #expect(old.savedCallLinks() == ["L"])
    var c = ClientConfig()
    c.providerOrigin = ProviderOrigin.telemost
    c.telemostCallLinks = ["T"]
    c.workspaceCallLinks = ["W"]
    c.telemostPerf = TelemostPerf.fast
    #expect(try JSONDecoder().decode(ClientConfig.self, from: JSONEncoder().encode(c)) == c)
}

@Test func multiLinkShareUsesFreeturnx() throws {
    var link = FreeturnLink()
    link.provider = "vk"
    link.peer = "1.2.3.4:56000"
    link.callLinks = ["https://ok.ru/joincall/a", "https://vk.ru/call/join/b"]
    let encoded = link.encode()
    #expect(encoded.hasPrefix("freeturnx://"))
    let back = try FreeturnLink.parse(encoded)
    #expect(back.callLink == "https://ok.ru/joincall/a")
    #expect(back.allCallLinks == link.callLinks)
    link.callLinks = ["https://ok.ru/joincall/a"]
    #expect(link.encode().hasPrefix("freeturn://"))
}

@Test func importSpreadsLinksByDomain() throws {
    var link = FreeturnLink()
    link.provider = "vk"
    link.peer = "1.2.3.4:56000"
    link.callLinks = ["https://ok.ru/joincall/a", "https://calls.myteam.mail.ru/join/w"]
    let draft = try ImportPlanner.draft(for: FreeturnLink.parse(link.encode()), existing: [])
    #expect(draft.callLink == "https://ok.ru/joincall/a\nhttps://calls.myteam.mail.ru/join/w")
    let s = ImportPlanner.makeServer(from: draft, name: "", callLink: draft.callLink)
    #expect(s.client.providerOrigin == ProviderOrigin.ok)
    #expect(s.client.callLinks(for: ProviderOrigin.workspace) == ["https://calls.myteam.mail.ru/join/w"])
    link.callLinks = ["https://zoom.us/j/1"]
    #expect(throws: ImportError.foreignCallLink) { try ImportPlanner.draft(for: link, existing: []) }
}

@Test func shareIncludesEveryServiceChosenFirst() throws {
    var s = Server(name: "S")
    s.client.serverAddress = "1.2.3.4:56000"
    s.client.callLink = "https://vk.ru/call/join/v"
    s.client.okCallLinks = ["https://ok.ru/joincall/o"]
    s.client.providerOrigin = ProviderOrigin.ok
    let raw = ShareLinkBuilder.build(server: s, ownClientId: "", options: ShareOptions(includeCallLink: true))
    #expect(try FreeturnLink.parse(raw).allCallLinks == ["https://ok.ru/joincall/o", "https://vk.ru/call/join/v"])
}

@Test func okHarvestNeedsSignedInPage() throws {
    let cookie = try #require(HTTPCookie(properties: [.name: "AUTHCODE", .value: "x", .domain: ".ok.ru", .path: "/"]))
    let other = try #require(HTTPCookie(properties: [.name: "A", .value: "y", .domain: ".vk.com", .path: "/"]))
    #expect(OKLoginHarvest.session(from: [cookie, other], userAgent: "UA")?.cookies == "AUTHCODE=x")
    #expect(OKLoginHarvest.session(from: [other], userAgent: "UA") == nil)
    #expect(OKLoginHarvest.isSignedIn(url: URL(string: "https://ok.ru/feed")))
    #expect(!OKLoginHarvest.isSignedIn(url: URL(string: "https://ok.ru/dk?st.cmd=anonymMain")))
    #expect(!OKLoginHarvest.isSignedIn(url: URL(string: "https://id.vk.com/auth")))
}

@Test func okCommandsAndEvents() {
    #expect(CoreCommand.okSet(cookies: "a=b", userAgent: "U").encoded() == #"{"cmd":"okSet","cookies":"a=b","ua":"U"}"#)
    #expect(CoreCommand.captcha(token: "t").encoded() == #"{"cmd":"captcha","token":"t"}"#)
    #expect(CoreEvent.decode(line: #"{"ev":"okStatus","active":true}"#) == .okStatus(active: true))
}
