import WebKit
import FreeTurnKit

/// WebView для страницы капчи: чистая сессия и никаких переходов наружу.
/// Капча VK (гость VK WorkSpace) - настоящая страница VK; токен, который VK выдал человеку,
/// уходит в ядро через onToken. Саму проверку скрипт не трогает.
@MainActor
final class CaptchaWeb: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    let view: WKWebView
    private let vk: Bool
    private var onToken: ((String) -> Void)?

    // Читает ответы страницы (fetch/XHR) и ищет в них success_token - как на Android.
    private static let tokenHook = #"""
    (function () {
      if (window.__ftCaptchaHook) return; window.__ftCaptchaHook = true;
      function scan(t) { try { var m = /"success_token"\s*:\s*"([^"]+)"/.exec(t); if (m) window.webkit.messageHandlers.ftCaptcha.postMessage(m[1]); } catch (e) {} }
      var f = window.fetch;
      if (f) window.fetch = function () {
        return f.apply(this, arguments).then(function (r) { try { r.clone().text().then(scan); } catch (e) {} return r; });
      };
      var send = XMLHttpRequest.prototype.send;
      XMLHttpRequest.prototype.send = function () {
        this.addEventListener('load', function () {
          try { scan(this.responseType === 'json' ? JSON.stringify(this.response) : this.responseText); } catch (e) {}
        });
        return send.apply(this, arguments);
      };
    })();
    """#

    init(url: String, onToken: ((String) -> Void)? = nil) {
        vk = CaptchaURL.isVK(url)
        self.onToken = onToken
        let config = WKWebViewConfiguration()
        // Куки не переживают проверку: каждая капча начинается с чистого листа, как на Android.
        config.websiteDataStore = .nonPersistent()
        config.applicationNameForUserAgent = "Version/18.0 Safari/605.1.15"
        let content = WKUserContentController()
        if vk {
            content.addUserScript(WKUserScript(source: Self.tokenHook, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        }
        config.userContentController = content
        view = WKWebView(frame: NSRect(x: 0, y: 0, width: 460, height: 600), configuration: config)
        super.init()
        if vk { content.add(self, name: "ftCaptcha") }
        view.navigationDelegate = self
        view.uiDelegate = self
        if allowed(url), let target = URL(string: url) {
            view.load(URLRequest(url: target))
        }
    }

    private func allowed(_ url: String) -> Bool { vk ? CaptchaURL.isVK(url) : CaptchaURL.isLocal(url) }

    private func deliver(_ token: String) {
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty, let callback = onToken else { return }
        onToken = nil
        callback(token)
    }

    nonisolated func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        MainActor.assumeIsolated {
            let token = message.body as? String ?? ""
            deliver(token)
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        // Локальная капча: всё идёт через порт ядра. Капча VK: только страницы VK.
        guard let url = navigationAction.request.url else { return .cancel }
        if url.scheme == "about" { return .allow }
        if vk, let token = CaptchaURL.successToken(in: url.absoluteString) {
            deliver(token)
            return .cancel
        }
        return allowed(url.absoluteString) ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        // Всплывающие окна открываем в том же WebView, если адрес разрешён.
        if let url = navigationAction.request.url, allowed(url.absoluteString) {
            webView.load(navigationAction.request)
        }
        return nil
    }

    func stop() {
        onToken = nil
        view.stopLoading()
        view.navigationDelegate = nil
        view.uiDelegate = nil
        view.configuration.userContentController.removeAllScriptMessageHandlers()
    }
}
