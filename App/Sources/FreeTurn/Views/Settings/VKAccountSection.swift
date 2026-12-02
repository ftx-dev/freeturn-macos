import SwiftUI
import WebKit
import FreeTurnKit

struct VKAccountSection: View {
    @Environment(AppModel.self) private var model
    @State private var busy = false
    @State private var message: String?

    private var signedIn: Bool { model.connection.vkSessionActive }

    var body: some View {
        Section {
            if signedIn {
                Text(L("Аккаунт VK привязан. Для relay он обязателен."))
                LabeledContent(L("Вход")) { Text(L("Вход выполнен")) }
                HStack {
                    Button(L("Создать ссылку на звонок")) { Task { await createLink() } }
                        .disabled(busy || model.activeServer == nil)
                    Button(L("Выйти из VK"), role: .destructive) {
                        Task { await model.connection.clearVKSession() }
                        message = nil
                    }
                }
                .buttonStyle(.bordered)
            } else {
                Text(L("Для relay нужен аккаунт VK."))
                Button(L("Войти в VK")) { model.presentVKLogin(forConnect: false) }
            }
            if let message {
                Text(message).font(.callout).textSelection(.enabled)
            }
            if let error = model.vkLoginError {
                Text(error).font(.callout).foregroundStyle(.red)
            }
        } header: {
            Text(L("Аккаунт VK"))
        }
    }

    private func createLink() async {
        guard model.activeServer != nil else {
            message = L("Сначала выберите сервер")
            return
        }
        busy = true
        defer { busy = false }
        let header = await model.connection.currentVKCookies()
        guard !header.isEmpty else {
            message = L("VK не принял сохранённый вход. Войдите снова.")
            return
        }
        switch await VKCalls.startCall(cookieHeader: header) {
        case let .success(link):
            model.setActiveCallLink(link)
            message = L("Новая ссылка установлена")
        case let .failure(error):
            message = text(error)
        }
    }

    private func text(_ error: VKCalls.Failure) -> String {
        switch error {
        case let .vk(code, message): return "VK \(code): \(message)"
        case let .transport(message): return message
        case .malformed: return L("VK вернул неожиданный ответ")
        case .rejected: return L("VK не принял сохранённый вход. Войдите снова.")
        }
    }
}

struct VKLoginSheet: View {
    let onDone: (VKWebSession?) -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(L("Вход в VK")).font(.headline)
                Spacer()
                Button(L("Отмена")) { onDone(nil) }
            }
            .padding()
            VKLoginWebView { onDone($0) }
            Text(L("Войдите в аккаунт VK. Подойдёт отдельный аккаунт, не основной."))
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(8)
        }
        .frame(minWidth: 520, minHeight: 680)
    }
}

private struct VKLoginWebView: NSViewRepresentable {
    let onLogin: (VKWebSession) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onLogin: onLogin) }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: config)
        web.customUserAgent = VKWeb.userAgent
        web.navigationDelegate = context.coordinator
        context.coordinator.webView = web
        if let url = URL(string: "https://vk.ru/") {
            web.load(URLRequest(url: url))
        }
        context.coordinator.start()
        return web
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}

    static func dismantleNSView(_ nsView: WKWebView, coordinator: Coordinator) { coordinator.stop() }

    final class Coordinator: NSObject, WKNavigationDelegate {
        let onLogin: (VKWebSession) -> Void
        weak var webView: WKWebView?
        private var timer: Timer?
        private var done = false

        init(onLogin: @escaping (VKWebSession) -> Void) { self.onLogin = onLogin }

        func start() {
            timer = Timer.scheduledTimer(withTimeInterval: 1.2, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.harvest() }
            }
        }

        func stop() {
            timer?.invalidate()
            timer = nil
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { harvest() }

        private func harvest() {
            guard !done, let store = webView?.configuration.websiteDataStore.httpCookieStore else { return }
            store.getAllCookies { [weak self] cookies in
                guard let self, !self.done, let login = VKLoginHarvest.session(from: cookies, userAgent: VKWeb.userAgent) else { return }
                self.done = true
                self.stop()
                DispatchQueue.main.async { self.onLogin(login) }
            }
        }
    }
}

