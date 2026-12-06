import SwiftUI
import FreeTurnKit
import UniformTypeIdentifiers

/// Параметры сервера. Правки сохраняются сразу.
struct ServerDetailView: View {
    @Environment(AppModel.self) private var model
    let serverId: String

    private var server: Binding<Server> {
        Binding(
            get: { model.servers.list.first { $0.id == serverId } ?? Server(name: "") },
            set: { model.servers.update($0); model.persist() })
    }

    /// Параметры сервера под живым подключением менять нельзя: ядро и движок уже запущены с ними.
    private var locked: Bool {
        model.connection.state.isActive && model.connection.activeServerId == serverId
    }

    var body: some View {
        let s = server
        let relay = s.wrappedValue.client.provider == Provider.relay
        let origin = s.wrappedValue.client.providerOrigin
        let telemost = relay && origin == ProviderOrigin.telemost
        Form {
            if locked {
                Label(L("Остановите подключение, чтобы изменить этот сервер."), systemImage: "lock")
                    .foregroundStyle(.secondary)
            }
            if !s.wrappedValue.client.wireGuardActive {
                Label(L("Добавьте конфиг WireGuard, чтобы подключиться"), systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }

            Section {
                TextField(L("Имя сервера"), text: s.name)
                secretField(L("Адрес сервера"), s.client.serverAddress, prompt: "1.2.3.4:56000")
                Picker(L("Способ"), selection: s.client.provider) {
                    Text(L("Через релей")).tag(Provider.relay)
                    Text(L("Напрямую")).tag(Provider.direct)
                }
                if relay {
                    Picker(L("Сервис звонков"), selection: s.client.providerOrigin) {
                        ForEach(ProviderOrigin.values, id: \.self) { o in
                            Text(Self.originTitle(o) + linkCountSuffix(s.wrappedValue.client, o)).tag(o)
                        }
                    }
                    accountRow(s.wrappedValue.client)
                }
            } header: {
                Text(L("Подключение"))
            } footer: {
                footnote(L("IPv6-адрес указывайте в квадратных скобках перед портом, например [2001:db8::1]:56000."))
            }

            if relay {
                Section {
                    callLinksEditor(s)
                } header: {
                    Text(String(format: L("Ссылки на звонок · %@"), Self.originTitle(origin)))
                } footer: {
                    if telemost {
                        Label(L("На сервере должно стоять ядро FreeTurnX, и ссылка на встречу у клиента и на сервере должна совпадать в точности."),
                              systemImage: "exclamationmark.triangle")
                            .font(.callout).foregroundStyle(.orange)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        footnote(linkModeHint(s.wrappedValue.client.linkMode))
                    }
                    footnote(L("Можно вставить сразу несколько ссылок разных сервисов — они разойдутся по своим сервисам по домену."))
                    if let warn = foreignWarning(s.wrappedValue.client) { footnote(warn, color: .orange) }
                }
            }

            if telemost {
                Section {
                    Picker(L("Скорость потока"), selection: s.client.telemostPerf) {
                        Text(L("Экономно")).tag(TelemostPerf.eco)
                        Text(L("Баланс")).tag(TelemostPerf.balanced)
                        Text(L("Быстро")).tag(TelemostPerf.fast)
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text(L("Производительность"))
                } footer: {
                    footnote(L("Быстрее — больше лишнего трафика: «Быстро» шлёт каждый кадр дважды."))
                }
            } else if relay {
                Section {
                    Stepper(String(format: L("Потоки: %d"), s.wrappedValue.client.threads),
                            value: s.client.threads, in: 1...model.settings.maxStreams)
                    Stepper(String(format: L("Потоков на аккаунт: %d"), s.wrappedValue.client.streamsPerCred),
                            value: s.client.streamsPerCred, in: 1...model.settings.maxStreamsPerCred)
                } header: {
                    Text(L("Производительность"))
                } footer: {
                    footnote(L("Рекомендуется 8–12 потоков: больше — выше риск блокировки со стороны сервиса звонков."))
                }
            }

            Section {
                Picker(L("Профиль"), selection: s.opts.obfProfile) {
                    ForEach(ObfProfile.values, id: \.self) { Text($0 == ObfProfile.none ? L("Выкл") : $0).tag($0) }
                }
                if s.wrappedValue.opts.obfEnabled {
                    HStack {
                        secretField(L("Ключ (64 hex)"), s.opts.obfKey)
                            .font(.system(.body, design: .monospaced))
                        Button(L("Сгенерировать")) { s.wrappedValue.opts.obfKey = ObfProfile.generateKey() }
                    }
                    Stepper(s.wrappedValue.opts.obfTimingMs == 0
                                ? L("Пейсинг: выкл")
                                : String(format: L("Пейсинг: %d мс"), s.wrappedValue.opts.obfTimingMs),
                            value: s.opts.obfTimingMs, in: 0...ObfProfile.timingMax, step: 5)
                }
            } header: {
                Text(L("Обфускация"))
            } footer: {
                if s.wrappedValue.opts.obfEnabled, !ObfProfile.isValidKey(s.wrappedValue.opts.obfKey) {
                    footnote(L("Неверный формат — нужны 64 hex-символа. Ключ должен совпадать с ключом сервера."), color: .red)
                }
            }

            Section {
                Picker(L("Резолвер ядра"), selection: s.client.dnsMode) {
                    Text(L("Авто")).tag("auto")
                    Text("UDP/53").tag("plain")
                    Text("DoH").tag("doh")
                }
                TextField(L("DNS-серверы вручную"), text: s.client.customDns, prompt: Text("1.1.1.1, 8.8.8.8"))
                Toggle(L("DNS текущей сети"), isOn: s.client.useCarrierDns)
                    .disabled(!DnsList.normalize(s.wrappedValue.client.customDns).isEmpty)
            } header: {
                Text("DNS")
            } footer: {
                if DnsList.hasInvalidTokens(s.wrappedValue.client.customDns) {
                    footnote(L("Некорректные адреса будут пропущены."), color: .orange)
                }
            }

            if relay {
                Section(L("Дополнительно")) {
                    Picker(L("Транспорт до реле"), selection: s.client.useUdp) {
                        Text("TCP").tag(false)
                        Text("UDP").tag(true)
                    }
                    Toggle(L("Альтернативный TURN-узел"), isOn: s.client.magicSwitch)
                    if s.wrappedValue.client.magicSwitch {
                        secretField(L("Адрес TURN-узла"), s.client.magicTurn)
                    }
                }
            }

            Section(L("Туннель")) {
                if model.settings.privacyMode {
                    Label(L("Конфиг скрыт в приватном режиме."), systemImage: "eye.slash")
                        .foregroundStyle(.secondary)
                } else {
                    TextEditor(text: Binding(
                        get: { s.wrappedValue.client.wireGuardConfig },
                        set: { text in
                            s.wrappedValue.client.wireGuardConfig = text
                            s.wrappedValue.client.tunnelTransport =
                                text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? TunnelTransport.none : TunnelTransport.wireguard
                        }))
                        .font(.system(.caption, design: .monospaced))
                        .frame(minHeight: 150)
                        .privacySensitive()
                }
                HStack {
                    tunnelStatus(s.wrappedValue.client.wireGuardConfig)
                    Spacer()
                    Button(L("Загрузить из файла…")) { loadConfig(into: s) }
                }
            }

            Section(L("Маршруты")) {
                Picker(L("Профиль маршрутов"), selection: s.client.routingProfileId) {
                    Text(L("По умолчанию")).tag(String?.none)
                    ForEach(model.routing.profiles) { Text(model.displayName($0)).tag(String?.some($0.id)) }
                }
            }

            Section(L("Отладка")) {
                Toggle(L("Подробное логирование"), isOn: s.client.debugMode)
            }
        }
        .formStyle(.grouped)
        .disabled(locked)
    }

    static func originTitle(_ origin: String) -> String {
        switch origin {
        case ProviderOrigin.ok: L("OK (TURN)")
        case ProviderOrigin.telemost: L("Яндекс Телемост (VP8)")
        case ProviderOrigin.workspace: L("VK WorkSpace (TURN)")
        default: L("VK (TURN)")
        }
    }

    private func linkCountSuffix(_ client: ClientConfig, _ origin: String) -> String {
        let n = client.callLinks(for: origin).count
        return n == 0 ? "" : " · \(n)"
    }

    /// Вход в аккаунт нужен VK и OK; Телемост и WorkSpace - гостем.
    @ViewBuilder private func accountRow(_ client: ClientConfig) -> some View {
        switch client.requiredAccount {
        case ProviderOrigin.vk?:
            accountStatus(L("Аккаунт VK"), signedIn: model.connection.vkSessionActive) { model.presentVKLogin(forConnect: false) }
        case ProviderOrigin.ok?:
            accountStatus(L("Аккаунт OK"), signedIn: model.connection.okSessionActive) { model.presentOKLogin(forConnect: false) }
        default:
            LabeledContent(L("Аккаунт")) {
                Text(L("Не нужен — гостевой вход")).foregroundStyle(.secondary)
            }
        }
    }

    private func accountStatus(_ title: String, signedIn: Bool, signIn: @escaping () -> Void) -> some View {
        LabeledContent(title) {
            if signedIn {
                Label(L("Вход выполнен"), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                Button(L("Войти"), action: signIn)
            }
        }
    }

    @ViewBuilder private func callLinksEditor(_ server: Binding<Server>) -> some View {
        let client = server.wrappedValue.client
        let origin = client.providerOrigin
        let many = ProviderOrigin.allowsManyLinks(origin)
        let mode = many ? client.linkMode : VkLinkMode.single
        let shown = client.editorLinks(for: origin)
        let visible = mode == VkLinkMode.single ? Array(shown.prefix(1)) : shown
        if many {
            Picker(L("Режим ссылок"), selection: server.client.linkMode) {
                Text(L("Одна")).tag(VkLinkMode.single)
                Text(L("Параллель")).tag(VkLinkMode.parallel)
                Text(L("Запас")).tag(VkLinkMode.fallback)
            }
        }
        ForEach(visible.indices, id: \.self) { index in
            HStack {
                secretField(L("Ссылка на звонок"), linkBinding(server, index: index), prompt: Self.linkPrompt(origin))
                    .onSubmit { distribute(server, index: index) }
                if mode != VkLinkMode.single, visible.count > 1 {
                    Button(role: .destructive) {
                        var links = server.wrappedValue.client.editorLinks(for: origin)
                        guard links.indices.contains(index) else { return }
                        links.remove(at: index)
                        server.wrappedValue.client.setCallLinks(links.isEmpty ? [""] : links, for: origin)
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .help(L("Убрать ссылку"))
                }
            }
        }
        HStack {
            if mode != VkLinkMode.single, shown.count < 8 {
                Button(L("Ещё ссылка")) {
                    server.wrappedValue.client.setCallLinks(server.wrappedValue.client.editorLinks(for: origin) + [""], for: origin)
                }
            }
            Spacer()
            Button {
                pasteLinks(into: server)
            } label: {
                Label(L("Вставить ссылки"), systemImage: "doc.on.clipboard")
            }
            .help(L("Взять ссылки из буфера обмена и разложить по сервисам"))
        }
        if mode == VkLinkMode.parallel {
            let count = max(visible.count, 1)
            let cap = min(max(client.parallelLinkLimit, 1), count)
            LabeledContent(String(format: L("Макс. ссылок: %d"), cap)) {
                Slider(
                    value: Binding(
                        get: { Double(min(max(server.wrappedValue.client.parallelLinkLimit, 1), count)) },
                        set: { server.wrappedValue.client.parallelLinkLimit = min(max(Int($0.rounded()), 1), count) }
                    ),
                    in: 1...Double(max(count, 2)),
                    step: 1
                )
            }
        }
    }

    static func linkPrompt(_ origin: String) -> String {
        switch origin {
        case ProviderOrigin.ok: "https://ok.ru/joincall/…"
        case ProviderOrigin.telemost: "https://telemost.yandex.ru/j/…"
        case ProviderOrigin.workspace: "https://calls.myteam.mail.ru/join/…"
        default: "https://vk.ru/call/join/…"
        }
    }

    private func linkBinding(_ server: Binding<Server>, index: Int) -> Binding<String> {
        Binding(
            get: {
                let links = server.wrappedValue.client.editorLinks(for: server.wrappedValue.client.providerOrigin)
                return links.indices.contains(index) ? links[index] : ""
            },
            set: { newValue in
                let origin = server.wrappedValue.client.providerOrigin
                var links = server.wrappedValue.client.editorLinks(for: origin)
                let old = links.indices.contains(index) ? links[index] : ""
                while links.count <= index { links.append("") }
                links[index] = newValue
                server.wrappedValue.client.setCallLinks(links, for: origin)
                // Вставка (а не набор по букве): несколько ссылок или ссылка другого сервиса расходятся по доменам.
                if newValue.count - old.count > 1 { distribute(server, index: index) }
            }
        )
    }

    /// Поле index: свои ссылки остаются на его месте, чужие уходят в наборы своих сервисов.
    private func distribute(_ server: Binding<Server>, index: Int) {
        var client = server.wrappedValue.client
        let origin = client.providerOrigin
        var links = client.editorLinks(for: origin)
        guard links.indices.contains(index) else { return }
        let parts = CallLinkSplit.split(links[index])
        let mine = parts.filter { (ProviderOrigin.from(link: $0) ?? origin) == origin }
        guard parts.count > 1 || mine.count != parts.count else { return }
        let others = parts.filter { !mine.contains($0) }
        links.replaceSubrange(index...index, with: mine.isEmpty ? [""] : mine)
        if mine.count > 1, client.linkMode == VkLinkMode.single, ProviderOrigin.allowsManyLinks(origin) {
            client.linkMode = VkLinkMode.fallback
        }
        client.setCallLinks(links, for: origin)
        client.placeCallLinksByDomain(others, fallback: origin, replacing: false)
        server.wrappedValue.client = client
    }

    private func pasteLinks(into server: Binding<Server>) {
        let parts = CallLinkSplit.split(NSPasteboard.general.string(forType: .string) ?? "")
        guard !parts.isEmpty else { return }
        var client = server.wrappedValue.client
        let origin = client.providerOrigin
        // Пустые поля редактора своего сервиса заменяются вставкой.
        client.setCallLinks(client.callLinks(for: origin), for: origin)
        client.placeCallLinksByDomain(parts, fallback: origin, replacing: false)
        if client.callLinks(for: client.providerOrigin).count > 1, client.linkMode == VkLinkMode.single {
            client.linkMode = VkLinkMode.fallback
        }
        server.wrappedValue.client = client
    }

    private func foreignWarning(_ client: ClientConfig) -> String? {
        let origin = client.providerOrigin
        let links = client.callLinks(for: origin)
        if links.contains(where: ProviderOrigin.isForeign) {
            return L("Среди ссылок есть адрес неизвестного сервиса — ядро его не обслужит.")
        }
        if links.contains(where: { ProviderOrigin.from(link: $0).map { $0 != origin } ?? false }) {
            return L("Среди ссылок есть ссылка другого сервиса. Нажмите Return в поле, чтобы перенести её.")
        }
        return nil
    }

    private func linkModeHint(_ mode: String) -> String {
        switch mode {
        case VkLinkMode.parallel:
            L("Ссылки делят потоки. Ползунок задаёт, сколько первых взять.")
        case VkLinkMode.fallback:
            L("Если ссылка не отвечает, берётся следующая из списка.")
        default:
            L("В звонок уходит только первая ссылка.")
        }
    }

    /// Приватный режим: адреса, ключи и ссылка видны точками, но их можно ввести и заменить.
    @ViewBuilder private func secretField(_ title: String, _ text: Binding<String>, prompt: String? = nil) -> some View {
        if model.settings.privacyMode {
            SecureField(title, text: text, prompt: prompt.map { Text($0) })
        } else {
            TextField(title, text: text, prompt: prompt.map { Text($0) })
        }
    }

    private func footnote(_ text: String, color: Color = .secondary) -> some View {
        Text(text).font(.callout).foregroundStyle(color).frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func tunnelStatus(_ text: String) -> some View {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Text(L("Конфиг не задан")).font(.caption).foregroundStyle(.secondary)
        } else {
            switch Result(catching: { try WGConfig.parse(text) }) {
            case let .success(config):
                Label(config.isAmnezia ? "AmneziaWG" : "WireGuard", systemImage: "checkmark.circle")
                    .font(.caption).foregroundStyle(.green)
            case let .failure(error):
                Label(wgErrorText(error), systemImage: "xmark.circle").font(.caption).foregroundStyle(.red)
            }
        }
    }

    private func wgErrorText(_ error: Error) -> String {
        switch error as? WGConfigError {
        case .missingInterface: L("В конфиге нет секции [Interface]")
        case .missingPrivateKey: L("В конфиге нет PrivateKey")
        case .missingAddress: L("В конфиге нет Address")
        case .missingPeer: L("В конфиге нет секции [Peer]")
        case .missingPublicKey: L("У пира нет PublicKey")
        case nil: L("Не удалось разобрать конфиг WireGuard")
        }
    }

    private func loadConfig(into server: Binding<Server>) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "conf") ?? .plainText, .plainText]
        guard panel.runModal() == .OK, let url = panel.url,
              let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        server.wrappedValue.client.wireGuardConfig = text
        server.wrappedValue.client.tunnelTransport = TunnelTransport.wireguard
    }
}
