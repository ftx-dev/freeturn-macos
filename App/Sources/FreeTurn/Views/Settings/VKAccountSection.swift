import SwiftUI
import WebKit
import FreeTurnKit

/// Аккаунты сервисов звонков: VK и OK пускают в звонок только из аккаунта.
/// В OK можно войти и через VK ID - тогда хватает одного аккаунта VK.
struct VKAccountSection: View {
    @Environment(AppModel.self) private var model
    @State private var busy = false
    @State private var message: String?

    var body: some View {
        Section {
            accountRow(title: L("VK"), signedIn: model.connection.vkSessionActive) {
                Button(L("Создать ссылку на звонок")) { Task { await createLink() } }
                    .disabled(busy || model.activeServer == nil)
                    .help(L("Новый звонок VK станет первой ссылкой VK активного сервера"))
                Button(L("Выйти из аккаунта"), role: .destructive) {
                    Task { await model.connection.clearVKSession() }
                    message = nil
                }
            } signIn: {
                Button(L("Войти в VK")) { model.presentVKLogin(forConnect: false) }
            }
            accountRow(title: L("OK"), signedIn: model.connection.okSessionActive) {
                Button(L("Выйти из аккаунта"), role: .destructive) { Task { await model.connection.clearOKSession() } }
            } signIn: {
                Button(L("Войти в OK")) { model.presentOKLogin(forConnect: false) }
            }
            if let message {
                Text(message).font(.callout).textSelection(.enabled)
            }
            ForEach([model.vkLoginError, model.okLoginError].compactMap { $0 }, id: \.self) {
                Text($0).font(.callout).foregroundStyle(.red)
            }
        } header: {
            Text(L("Аккаунты звонков"))
        } footer: {
            Text(L("Нужны для серверов через VK и OK. Телемост и VK WorkSpace входят гостем. В OK можно войти через VK ID."))
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func accountRow(title: String, signedIn: Bool,
                                         @ViewBuilder actions: () -> some View,
                                         @ViewBuilder signIn: () -> some View) -> some View {
        LabeledContent {
            HStack {
                if signedIn { actions() } else { signIn() }
            }
            .buttonStyle(.bordered)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: signedIn ? "checkmark.circle.fill" : "person.crop.circle.badge.questionmark")
                    .foregroundStyle(signedIn ? .green : .secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                    Text(signedIn ? L("Вход выполнен") : L("Не выполнен вход")).font(.caption).foregroundStyle(.secondary)
                }
            }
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

/// Чей вход показывает лист: страница, подсказка и как понять, что вход выполнен.
enum AccountSite {
    case vk, ok

    @MainActor var title: String { self == .vk ? L("Вход в VK") : L("Вход в OK") }
    @MainActor var hint: String {
        self == .vk ? L("Войдите в аккаунт VK. Подойдёт отдельный аккаунт, не основной.")
            : L("Войдите в аккаунт OK — можно через VK ID. Если окно не закрылось само, нажмите «Готово».")
    }
    var start: URL { self == .vk ? URL(string: "https://vk.ru/")! : OKLoginHarvest.loginURL }

    /// auto - проверка по таймеру: для OK нужен ещё и уход со страницы входа.
    func session(_ cookies: [HTTPCookie], url: URL?, auto: Bool) -> VKWebSession? {
        switch self {
        case .vk: return VKLoginHarvest.session(from: cookies, userAgent: VKWeb.userAgent)
        case .ok:
            guard !auto || OKLoginHarvest.isSignedIn(url: url) else { return nil }
            return OKLoginHarvest.session(from: cookies, userAgent: VKWeb.userAgent)
        }
    }
}

struct VKLoginSheet: View {
    var site: AccountSite = .vk
    let onDone: (VKWebSession?) -> Void
    @State private var probe = LoginProbe()

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(site.title).font(.headline)
                Spacer()
                if site == .ok {
                    Button(L("Готово")) { probe.harvestNow?() }
                }
                Button(L("Отмена")) { onDone(nil) }
            }
            .padding()
            VKLoginWebView(site: site, probe: probe) { onDone($0) }
            Text(site.hint)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(8)
        }
        .frame(minWidth: 520, minHeight: 680)
    }
}

/// Кнопка «Готово» снаружи WebView: снять куки сейчас, не дожидаясь признака входа.
@MainActor final class LoginProbe {
    var harvestNow: (() -> Void)?
}

private struct VKLoginWebView: NSViewRepresentable {
    let site: AccountSite
    let probe: LoginProbe
    let onLogin: (VKWebSession) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(site: site, onLogin: onLogin) }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: config)
        web.customUserAgent = VKWeb.userAgent
        web.navigationDelegate = context.coordinator
        context.coordinator.webView = web
        web.load(URLRequest(url: site.start))
        context.coordinator.start()
        probe.harvestNow = { [weak coordinator = context.coordinator] in coordinator?.harvest(auto: false) }
        return web
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}

    static func dismantleNSView(_ nsView: WKWebView, coordinator: Coordinator) { coordinator.stop() }

    final class Coordinator: NSObject, WKNavigationDelegate {
        let site: AccountSite
        let onLogin: (VKWebSession) -> Void
        weak var webView: WKWebView?
        private var timer: Timer?
        private var done = false

        init(site: AccountSite, onLogin: @escaping (VKWebSession) -> Void) {
            self.site = site
            self.onLogin = onLogin
        }

        func start() {
            timer = Timer.scheduledTimer(withTimeInterval: 1.2, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.harvest(auto: true) }
            }
        }

        func stop() {
            timer?.invalidate()
            timer = nil
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { harvest(auto: true) }

        @MainActor func harvest(auto: Bool) {
            guard !done, let web = webView else { return }
            let url = web.url
            web.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
                guard let self, !self.done, let login = self.site.session(cookies, url: url, auto: auto) else { return }
                self.done = true
                self.stop()
                DispatchQueue.main.async { self.onLogin(login) }
            }
        }
    }
}
