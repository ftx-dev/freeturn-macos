import SwiftUI
import WebKit
import FreeTurnKit

struct VKAccountSection: View {
    @Environment(AppModel.self) private var model
    @State private var login: VKLogin? = VKAccountStore.load()
    @State private var showingLogin = false
    @State private var busy = false
    @State private var message: String?

    var body: some View {
        Section {
            if let login, login.usable() != nil {
                Text(L("Вход успешен, будет использован текущий аккаунт, вместо анонимного."))
                LabeledContent(L("Вход")) {
                    Text(login.signedIn == .distantPast
                         ? L("Вход выполнен")
                         : String(format: L("Вход выполнен %@"), login.signedIn.formatted(date: .abbreviated, time: .shortened)))
                }
                Button(L("Создать ссылку на звонок")) { Task { await createLink() } }
                    .disabled(busy || model.activeServer == nil)
                Button(L("Выйти из VK"), role: .destructive) {
                    VKAccountStore.clear()
                    self.login = nil
                    message = nil
                }
            } else {
                Text(L("Привязать аккаунт VK (фикс ANON_BLOCKED)"))
                Button(L("Войти в VK")) { showingLogin = true }
            }
            if let message {
                Text(message).font(.callout).textSelection(.enabled)
            }
        } header: {
            Text(L("Аккаунт VK"))
        }
        .sheet(isPresented: $showingLogin) {
            VKLoginSheet { harvested in
                showingLogin = false
                guard let harvested else { return }
                VKAccountStore.save(harvested)
                login = harvested
                message = nil
            }
        }
    }

    private func createLink() async {
        guard let header = login?.usable() else { return }
        guard model.activeServer != nil else {
            message = L("Сначала выберите сервер")
            return
        }
        busy = true
        defer { busy = false }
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
    let onDone: (VKLogin?) -> Void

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
    let onLogin: (VKLogin) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onLogin: onLogin) }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: config)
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
        let onLogin: (VKLogin) -> Void
        weak var webView: WKWebView?
        private var timer: Timer?
        private var done = false

        init(onLogin: @escaping (VKLogin) -> Void) { self.onLogin = onLogin }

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
                guard let self, !self.done, let login = VKLoginHarvest.login(from: cookies) else { return }
                self.done = true
                self.stop()
                DispatchQueue.main.async { self.onLogin(login) }
            }
        }
    }
}

