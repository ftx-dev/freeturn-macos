import Foundation
import Testing
@testable import FreeTurnKit

@Test func vkLoginNeedsBothCookies() {
    let now = Date(timeIntervalSince1970: 1_000)
    let later = now.addingTimeInterval(3600)
    #expect(VKCookies.login(remixsid: .init(value: "sid", expires: later), p: .init(value: "", expires: later), now: now) == nil)
    let login = VKCookies.login(remixsid: .init(value: "sid", expires: later), p: .init(value: "tok", expires: later.addingTimeInterval(100)), now: now)
    #expect(login?.header == "remixsid=sid; p=tok")
    #expect(login?.expires == later)
    #expect(login?.usable(at: later.addingTimeInterval(-1)) == "remixsid=sid; p=tok")
    #expect(login?.usable(at: later) == nil)
}

@Test func vkHarvestIgnoresOtherSites() throws {
    let now = Date()
    let sid = try #require(HTTPCookie(properties: [
        .name: "remixsid", .value: "sid", .domain: ".vk.ru", .path: "/",
        .expires: now.addingTimeInterval(3600),
    ]))
    let p = try #require(HTTPCookie(properties: [
        .name: "p", .value: "tok", .domain: ".login.vk.ru", .path: "/",
        .expires: now.addingTimeInterval(7200),
    ]))
    let stranger = try #require(HTTPCookie(properties: [
        .name: "remixsid", .value: "nope", .domain: ".example.com", .path: "/",
        .expires: now.addingTimeInterval(9000),
    ]))
    let com = try #require(HTTPCookie(properties: [
        .name: "remixsid", .value: "com", .domain: ".vk.com", .path: "/",
        .expires: now.addingTimeInterval(9000),
    ]))
    let login = VKLoginHarvest.login(from: [stranger, com, sid, p], now: now)
    #expect(login?.header == "remixsid=sid; p=tok")
}

@Test func vkCallStartParsesJoinLink() throws {
    let ok = Data(#"{"response":{"join_link":"https://vk.ru/call/join/abc"}}"#.utf8)
    #expect(try VKCalls.parseStart(ok).get() == "https://vk.ru/call/join/abc")
    let err = Data(#"{"error":{"error_code":5,"error_msg":"no"}}"#.utf8)
    guard case let .failure(.vk(code, _)) = VKCalls.parseStart(err) else {
        Issue.record("expected vk error")
        return
    }
    #expect(code == 5)
}

private final class VKHTTPStub: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var bodies: [String: Data] = [:]

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url?.absoluteString ?? ""
        let body = Self.bodies.first { url.contains($0.key) }?.value ?? Data("{}".utf8)
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Test func vkCallStartMintsFromCookieThenCreates() async throws {
    VKHTTPStub.bodies = [
        "web_token": Data(#"{"data":{"access_token":"tok"}}"#.utf8),
        "calls.start": Data(#"{"response":{"join_link":"https://vk.ru/call/join/new"}}"#.utf8),
    ]
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [VKHTTPStub.self]
    let session = URLSession(configuration: config)
    let link = await VKCalls.startCall(cookieHeader: "remixsid=sid; p=tok", session: session)
    #expect(try link.get() == "https://vk.ru/call/join/new")
}
