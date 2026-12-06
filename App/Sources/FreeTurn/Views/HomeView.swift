import SwiftUI
import FreeTurnKit

struct HomeView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.compactLayout) private var compact

    private var state: ConnectionState { model.connection.state }

    private var socks: Socks5Client.State? {
        let s = Socks5Client.shared.state
        return Socks5Client.shared.isActive ? s : nil
    }

    private var kind: ConnectButton.Kind {
        if let socks { return socks == .starting ? .busy : .on }
        return switch state {
        case .off: .off
        case .starting, .connecting, .stopping: .busy
        case .captcha, .authRequired: .attention
        case .connected: .on
        case .failed: .error
        }
    }

    private var title: String {
        if let socks { return socks == .starting ? L("Подключение…") : L("Подключено") }
        return switch state {
        case .off: L("Нажмите для подключения")
        case .starting: L("Запуск…")
        case .connecting: L("Подключение…")
        case .captcha: model.captchaNeedsAttention ? L("Нужна проверка CAPTCHA") : L("CAPTCHA решается…")
        case .authRequired: L("Нужен аккаунт VK")
        case .connected: L("Подключено")
        case .stopping: L("Отключение…")
        case .failed: L("Ошибка")
        }
    }

    var body: some View {
        if model.servers.list.isEmpty {
            ContentUnavailableView {
                Label(L("Нет серверов"), systemImage: "server.rack")
            } description: {
                Text(L("Добавьте сервер, чтобы подключиться"))
            } actions: {
                Button(L("Добавить сервер")) { model.section = .servers }
                    .buttonStyle(.borderedProminent)
            }
        } else {
            ScrollView {
                VStack(spacing: 18) {
                    ConnectButton(kind: kind) { model.toggleConnection() }
                        .disabled(state == .stopping)
                        .padding(.top, 20)
                    // Заголовок и строка сервера - одной группой, чуть ниже свечения кнопки.
                    VStack(spacing: 8) {
                        Text(title).font(.title2.weight(.semibold))
                        if case let .on(address)? = socks {
                            Label("SOCKS5 · \(address)", systemImage: "network").foregroundStyle(.secondary)
                        } else {
                            serverLine
                        }
                    }
                    .padding(.top, 14)
                    if model.captchaNeedsAttention {
                        Button(L("Пройти проверку"), systemImage: "checkmark.shield") { model.reopenCaptcha() }
                            .buttonStyle(.borderedProminent)
                            .tint(.orange)
                    }
                    failureView
                    if case .connected = state { StatsGrid().padding(.top, 6) }
                    if let profile = model.activeProfile {
                        Label("\(L("Маршруты:")) \(model.displayName(profile))", systemImage: "arrow.triangle.branch")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(24)
            }
            // В компактном окне полоса прокрутки справа только мешает - главная почти всегда влезает.
            .scrollIndicators(compact ? .hidden : .automatic)
        }
    }

    /// «Сервер · Способ ⌄»: имя - выбор сервера, способ - релей или напрямую у этого сервера.
    @ViewBuilder private var serverLine: some View {
        if let server = model.activeServer {
            HStack(spacing: 2) {
                Menu {
                    ForEach(model.servers.list) { item in
                        Button {
                            model.setActive(item.id)
                        } label: {
                            if item.id == server.id { Label(item.name, systemImage: "checkmark") } else { Text(item.name) }
                        }
                    }
                } label: {
                    Text(server.name)
                }
                .menuIndicator(.hidden)
                .fixedSize()
                Text("·")
                Menu {
                    ForEach(ProviderOrigin.values, id: \.self) { origin in
                        let current = server.client.provider == Provider.relay && server.client.providerOrigin == origin
                        Button {
                            setProvider(Provider.relay, origin: origin, of: server)
                        } label: {
                            let title = ServerDetailView.originTitle(origin)
                            if current { Label(title, systemImage: "checkmark") } else { Text(title) }
                        }
                    }
                    Divider()
                    Button {
                        setProvider(Provider.direct, of: server)
                    } label: {
                        if server.client.provider == Provider.direct { Label(L("Напрямую"), systemImage: "checkmark") } else { Text(L("Напрямую")) }
                    }
                } label: {
                    Text(providerSummary(server))
                }
                .fixedSize()
            }
            .menuStyle(.borderlessButton)
            .disabled(state.isActive)
            .foregroundStyle(.secondary)
        }
    }

    private func providerSummary(_ server: Server) -> String {
        var text = server.client.provider == Provider.direct ? L("Напрямую") : ServerDetailView.originTitle(server.client.providerOrigin)
        if server.client.provider != Provider.direct, let streams = streamsText { text += " · " + streams }
        return text
    }

    private func setProvider(_ provider: String, origin: String? = nil, of server: Server) {
        var edited = server
        edited.client.provider = provider
        if let origin { edited.client.providerOrigin = origin }
        model.servers.update(edited)
        model.persist()
    }

    private var streamsText: String? {
        switch state {
        case let .connected(streams, total), let .connecting(streams, total):
            total > 0 ? "\(streams)/\(total) \(L("потоков"))" : nil
        default: nil
        }
    }

    @ViewBuilder private var failureView: some View {
        if case let .failed(failure) = state {
            switch failure {
            case .daemonNotInstalled: DaemonInstallView(outdated: false)
            case .daemonVersionMismatch: DaemonInstallView(outdated: true)
            default:
                Text(model.text(for: failure))
                    .font(.callout)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
                    .frame(maxWidth: 520)
            }
        }
    }
}

private struct StatsGrid: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let stats = model.connection.stats
        let style = L10n.unitStyle
        Grid(horizontalSpacing: 12, verticalSpacing: 12) {
            GridRow {
                StatTile(title: L("Загрузка"), value: Formatters.rate(stats.rxRate, style: style), icon: "arrow.down")
                StatTile(title: L("Отдача"), value: Formatters.rate(stats.txRate, style: style), icon: "arrow.up")
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    StatTile(title: L("Аптайм"),
                             value: Formatters.duration(context.date.timeIntervalSince(model.connection.connectedSince ?? context.date)),
                             icon: "clock")
                }
            }
            GridRow {
                StatTile(title: L("Принято"), value: Formatters.bytes(stats.rx, style: style), icon: "tray.and.arrow.down")
                StatTile(title: L("Отправлено"), value: Formatters.bytes(stats.tx, style: style), icon: "tray.and.arrow.up")
                Button { model.measurePing() } label: {
                    StatTile(title: L("Пинг"), value: model.pingMs.map { "\($0) \(L("мс"))" } ?? "— \(L("мс"))", icon: "timer")
                }
                .buttonStyle(.plain)
                .help(L("Задержка через туннель. Нажмите, чтобы обновить."))
            }
        }
        .frame(maxWidth: 540)
    }
}

struct StatTile: View {
    let title: String
    let value: String
    let icon: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: icon).font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
            Text(value).font(.title3.weight(.semibold).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
    }
}
