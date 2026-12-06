import Foundation
import Observation

/// Почему подключение не состоялось или оборвалось. Текст для человека даёт интерфейс.
public enum ConnectionFailure: Equatable, Sendable {
    case noAddress, badIPv6Address, noCallLink, noWireGuard, badWireGuard, invalidRule, noNetwork
    case daemonNotInstalled, daemonVersionMismatch, daemonBusy
    case vkAccountRequired, okAccountRequired
    case core(String)
    case engine(String)
}

public enum ConnectionState: Equatable, Sendable {
    case off
    case starting
    case connecting(streams: Int, total: Int)
    case captcha
    case authRequired
    case connected(streams: Int, total: Int)
    case failed(ConnectionFailure)
    case stopping

    public var isActive: Bool {
        switch self {
        case .off, .failed: false
        case .starting, .connecting, .captcha, .authRequired, .connected, .stopping: true
        }
    }
}

/// Ведёт одно подключение: служба -> ядро -> (после первого connected) движок.
/// До первого connected системная сеть не трогается: капча и подбор реле идут без туннеля.
@MainActor @Observable
public final class ConnectionController {
    public private(set) var state: ConnectionState = .off {
        didSet { if state != oldValue { onStateChange?(state) } }
    }
    public private(set) var stats = TrafficStats()
    public private(set) var connectedSince: Date?
    public private(set) var captcha: CaptchaRequest?
    /// Ядро хранит сессию VK. Relay через VK без неё не стартует.
    public private(set) var vkSessionActive = false
    public private(set) var vkAuthRequired = false
    /// Сессия OK в ядре. Relay через OK без неё не стартует.
    public private(set) var okSessionActive = false
    public private(set) var okAuthRequired = false
    public private(set) var coreVersion = ""
    /// Эквивалентная CLI-команда ядра - для экрана отладки.
    public private(set) var launchArgs = ""
    public private(set) var activeServerId: String?

    @ObservationIgnored public var onLog: ((LogLine) -> Void)?
    @ObservationIgnored public var onStateChange: ((ConnectionState) -> Void)?
    /// Капча появилась, сменилась или снята (nil).
    @ObservationIgnored public var onCaptchaChange: ((CaptchaRequest?) -> Void)?
    /// Relay требует вход, или ядро отвергло сохранённую сессию.
    @ObservationIgnored public var onVKAuthRequired: (() -> Void)?
    /// Relay через OK требует вход в аккаунт OK.
    @ObservationIgnored public var onOKAuthRequired: (() -> Void)?

    @ObservationIgnored private let makeCore: () -> CoreControlling
    @ObservationIgnored private let makeEngine: () -> EngineControlling
    @ObservationIgnored private let network: NetworkWatching
    @ObservationIgnored private let portPicker: () throws -> Int

    @ObservationIgnored private var core: CoreControlling?
    @ObservationIgnored private var vkReply: CheckedContinuation<CoreEvent?, Never>?
    @ObservationIgnored private var vkQueue: [() async -> Void] = []
    @ObservationIgnored private var vkQueueRunning = false
    @ObservationIgnored private var engine: EngineControlling?
    @ObservationIgnored private var engineConfig = ""
    @ObservationIgnored private var engineUp = false
    @ObservationIgnored private var lastNetwork: NetworkSnapshot?
    @ObservationIgnored private var networkLost = false
    /// Параметры живой попытки: запасной режим перезапускает ядро со следующей ссылкой.
    @ObservationIgnored private var attempt: SessionAttempt?
    @ObservationIgnored private var fallbackIndex = 0
    /// Номер сессии: события прошлого ядра не должны оживлять новое подключение.
    @ObservationIgnored private var session = 0

    public init(core: @escaping () -> CoreControlling, engine: @escaping () -> EngineControlling,
                network: NetworkWatching, portPicker: @escaping () throws -> Int) {
        makeCore = core
        makeEngine = engine
        self.network = network
        self.portPicker = portPicker
    }

    public func connect(server: Server, profile: RoutingProfile, settings: AppSettings, ownClientId: String) async {
        guard !state.isActive else { return }
        let client = server.client
        let address = client.serverAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty else { return fail(.noAddress) }
        if !address.hasPrefix("["), address.firstIndex(of: ":") != address.lastIndex(of: ":") {
            return fail(.badIPv6Address)
        }
        if client.provider == Provider.relay, client.savedCallLinks().isEmpty { return fail(.noCallLink) }
        switch client.requiredAccount {
        case ProviderOrigin.vk? where !vkSessionActive:
            vkAuthRequired = true
            onVKAuthRequired?()
            return
        case ProviderOrigin.ok? where !okSessionActive:
            okAuthRequired = true
            onOKAuthRequired?()
            return
        default:
            break
        }
        guard client.wireGuardActive else { return fail(.noWireGuard) }
        guard let wg = try? WGConfig.parse(client.wireGuardConfig) else { return fail(.badWireGuard) }
        guard let net = network.current() else { return fail(.noNetwork) }

        let port: Int
        let builtEngineConfig: String
        do {
            port = try portPicker()
            builtEngineConfig = try EngineConfig.build(
                wg: wg, corePort: port, profile: profile,
                settings: EngineSettings(stack: settings.tunStack, debug: client.debugMode))
        } catch is EngineConfigError {
            return fail(.invalidRule)
        } catch {
            return fail(.core("\(error)"))
        }

        fallbackIndex = 0
        session += 1
        state = .starting
        activeServerId = server.id
        let attempt = SessionAttempt(server: server, profile: profile, settings: settings,
                                     ownClientId: ownClientId, port: port, engineConfig: builtEngineConfig, net: net)
        self.attempt = attempt
        await open(attempt, mySession: session)
    }

    /// Поднимает ядро этой попытки. fallbackIndex выбирает ссылку в запасном режиме.
    private func open(_ attempt: SessionAttempt, mySession: Int) async {
        let engine = makeEngine()
        do {
            let status = try await engine.status()
            guard status.version == DaemonProtocol.version else { throw DaemonError.versionMismatch(status.version) }
        } catch {
            engine.close()
            guard mySession == session else { return }
            switch error as? DaemonError {
            case .notInstalled: return fail(.daemonNotInstalled)
            case .versionMismatch: return fail(.daemonVersionMismatch)
            case .busy: return fail(.daemonBusy)
            case let .failed(message): return fail(.engine(message))
            case nil: return fail(.engine("\(error)"))
            }
        }
        // Пока ждали службу, пользователь мог нажать «отключить».
        guard mySession == session, state == .starting else { engine.close(); return }

        engine.onEvent = { [weak self] event in
            Task { @MainActor in
                guard let self, self.session == mySession else { return }
                await self.handle(engineEvent: event)
            }
        }
        let core = makeCore()
        core.onEvent = { [weak self] event in
            Task { @MainActor in
                guard let self, self.session == mySession else { return }
                await self.handle(coreEvent: event)
            }
        }
        self.engine = engine
        self.core = core
        engineConfig = attempt.engineConfig
        engineUp = false
        lastNetwork = attempt.net
        networkLost = false

        do {
            try core.launch()
        } catch {
            return await teardown(.core("\(error)"))
        }
        let coreConfig = CoreConfig.build(server: attempt.server, listenPort: attempt.port,
                                          ownClientId: attempt.ownClientId, systemDNS: attempt.net.dns,
                                          fallbackIndex: fallbackIndex)
        core.send(.args(config: coreConfig))
        core.send(.start(config: coreConfig, ifIndex: attempt.net.ifIndex, ifIndex6: attempt.net.ifIndex6))

        network.onChange = { [weak self] snapshot in self?.networkChanged(snapshot) }
        network.start()
    }

    /// Следующая ссылка запасного списка вместо полного отказа.
    private func advanceFallback() async -> Bool {
        guard let attempt, state.isActive, state != .stopping else { return false }
        let links = attempt.server.client.savedCallLinks()
        guard attempt.server.client.linkMode == VkLinkMode.fallback,
              fallbackIndex + 1 < links.count else { return false }
        fallbackIndex += 1
        onLog?(LogLine(level: .info, source: .app,
                       text: "Ссылка не ответила (\(fallbackIndex + 1) из \(links.count)), берём следующую"))
        session += 1
        let mySession = session
        network.stop()
        let oldEngine = engine
        let oldCore = core
        engine = nil
        core = nil
        engineUp = false
        connectedSince = nil
        stats = TrafficStats()
        setCaptcha(nil)
        await oldEngine?.stop()
        oldEngine?.close()
        oldCore?.send(.stop)
        oldCore?.terminate()
        state = .starting
        await open(attempt, mySession: mySession)
        return true
    }

    public func disconnect() async {
        guard state.isActive, state != .stopping else { return }
        await teardown(nil)
    }

    func handle(coreEvent event: CoreEvent) async {
        guard state.isActive, state != .stopping else { return }
        switch event {
        case let .hello(version):
            coreVersion = version
        case let .args(args):
            launchArgs = args
            onLog?(LogLine(level: .info, source: .app, text: "Команда: \(args)"))
        case let .log(level, msg, date):
            onLog?(LogLine(date: date, level: level, source: .core, text: msg))
        case let .stats(newStats):
            stats = newStats
        case let .captcha(url, manual):
            setCaptcha(url.isEmpty ? nil : CaptchaRequest(url: url, manual: manual))
        case .vkAuth:
            requestVKLogin()
        case let .vkStatus(active):
            vkSessionActive = active
            if active { vkAuthRequired = false }
            finishVKReply(event)
        case .vkCookies:
            finishVKReply(event)
        case let .okStatus(active):
            okSessionActive = active
            if active { okAuthRequired = false }
            finishVKReply(event)
        case let .error(cmd, err):
            if Self.isSessionCommand(cmd) {
                finishVKReply(event)
                onLog?(LogLine(level: .error, source: .core, text: "\(cmd): \(err)"))
            } else if cmd == "start" {
                if await advanceFallback() { return }
                await teardown(.core(err))
            }
            else { onLog?(LogLine(level: .error, source: .core, text: "\(cmd): \(err)")) }
        case .exited:
            if await advanceFallback() { return }
            await teardown(.core("процесс ядра завершился"))
        case let .state(phase, streams, total, err):
            switch phase {
            case .connecting:
                state = .connecting(streams: streams, total: total)
            case .captcha:
                state = .captcha
            case .authRequired:
                state = .authRequired
                requestVKLogin()
            case .error:
                if await advanceFallback() { return }
                await teardown(.core(err))
            case .idle:
                // Ядро остановилось не по нашей команде.
                if await advanceFallback() { return }
                await teardown(.core(err.isEmpty ? "ядро остановилось" : err))
            case .connected:
                if !engineUp {
                    engineUp = true
                    let mySession = session
                    do {
                        try await engine?.start(config: engineConfig)
                    } catch {
                        guard mySession == session else { return }
                        let message: String
                        if case let .failed(text)? = error as? DaemonError { message = text } else { message = "\(error)" }
                        return await teardown(.engine(message))
                    }
                    guard mySession == session, state.isActive, state != .stopping else { return }
                    connectedSince = Date()
                }
                state = .connected(streams: streams, total: total)
            }
        }
    }

    func handle(engineEvent event: EngineEvent) async {
        guard state.isActive, state != .stopping else { return }
        switch event {
        case let .log(line):
            onLog?(LogLine(level: .info, source: .engine, text: line))
        case let .exited(_, tail):
            await teardown(.engine(tail))
        }
    }

    func networkChanged(_ snapshot: NetworkSnapshot?) {
        guard state.isActive, state != .stopping, let core else { return }
        guard let snapshot else {
            // Сети нет: привязывать сокеты не к чему. Запоминаем обрыв и ждём.
            networkLost = true
            return
        }
        guard networkLost || snapshot != lastNetwork else { return }
        networkLost = false
        lastNetwork = snapshot
        onLog?(LogLine(level: .info, source: .app, text: "Смена сети: \(snapshot.ifName) - переподключение"))
        core.send(.reconnect(ifIndex: snapshot.ifIndex, ifIndex6: snapshot.ifIndex6, dns: snapshot.dns))
    }

    /// Короткий сон аллокации реле переживают; после долгого ядро надо разбудить сразу.
    public func systemDidWake(sleptSeconds: TimeInterval) {
        guard state.isActive, state != .stopping, sleptSeconds >= 60 else { return }
        onLog?(LogLine(level: .info, source: .app, text: "Пробуждение после сна \(Int(sleptSeconds)) с - будим ядро"))
        core?.send(.wake)
    }

    func noteVKSession(active: Bool) { vkSessionActive = active }
    func noteOKSession(active: Bool) { okSessionActive = active }

    /// Ответ на капчу VK: токен со страницы или пустая строка - окно закрыли.
    public func answerCaptcha(token: String) {
        core?.send(.captcha(token: token))
        if token.isEmpty { setCaptcha(nil) }
    }

    public func refreshOKSession() async {
        await enqueueVK {
            let (proc, temporary) = self.openSessionCore()
            defer { if temporary { proc?.terminate() } }
            guard let proc else { return }
            proc.send(.okStatus)
            if case let .okStatus(active)? = await self.waitVKReply() {
                self.okSessionActive = active
            }
        }
    }

    /// nil - сессия OK принята ядром.
    public func setOKSession(cookies: String, userAgent: String) async -> String? {
        var failure: String?
        await enqueueVK {
            let (proc, temporary) = self.openSessionCore()
            defer { if temporary { proc?.terminate() } }
            guard let proc else { failure = "core"; return }
            proc.send(.okSet(cookies: cookies, userAgent: userAgent))
            switch await self.waitVKReply() {
            case let .okStatus(active):
                self.okSessionActive = active
                if active { self.okAuthRequired = false } else { failure = "OK" }
            case let .error(_, err):
                failure = err
            default:
                failure = "OK"
            }
        }
        return failure
    }

    public func clearOKSession() async {
        await enqueueVK {
            let (proc, temporary) = self.openSessionCore()
            defer { if temporary { proc?.terminate() } }
            guard let proc else { return }
            proc.send(.okClear)
            if case .okStatus? = await self.waitVKReply() {
                self.okSessionActive = false
            }
        }
    }

    public func cancelOKAuth() {
        guard okAuthRequired else { return }
        okAuthRequired = false
        if !state.isActive { state = .failed(.okAccountRequired) }
    }

    public func refreshVKSession() async {
        await enqueueVK {
            let (proc, temporary) = self.openSessionCore()
            defer { if temporary { proc?.terminate() } }
            guard let proc else { return }
            proc.send(.vkStatus)
            if case let .vkStatus(active)? = await self.waitVKReply() {
                self.vkSessionActive = active
            }
        }
    }

    /// nil - сессия принята ядром.
    public func setVKSession(cookies: String, userAgent: String) async -> String? {
        var failure: String?
        await enqueueVK {
            let (proc, temporary) = self.openSessionCore()
            defer { if temporary { proc?.terminate() } }
            guard let proc else { failure = "core"; return }
            proc.send(.vkSet(cookies: cookies, userAgent: userAgent))
            switch await self.waitVKReply() {
            case let .vkStatus(active):
                self.vkSessionActive = active
                if active { self.vkAuthRequired = false }
                if !active { failure = "VK" }
            case let .error(_, err):
                failure = err
            default:
                failure = "VK"
            }
        }
        return failure
    }

    public func clearVKSession() async {
        await enqueueVK {
            let (proc, temporary) = self.openSessionCore()
            defer { if temporary { proc?.terminate() } }
            guard let proc else { return }
            proc.send(.vkClear)
            if case .vkStatus? = await self.waitVKReply() {
                self.vkSessionActive = false
            }
        }
    }

    public func currentVKCookies() async -> String {
        var cookies = ""
        await enqueueVK {
            let (proc, temporary) = self.openSessionCore()
            defer { if temporary { proc?.terminate() } }
            guard let proc else { return }
            proc.send(.vkCookies)
            if case let .vkCookies(value)? = await self.waitVKReply() {
                cookies = value
            }
        }
        return cookies
    }

    public func cancelVKAuth() async {
        let prompted = vkAuthRequired
        vkAuthRequired = false
        if state.isActive {
            core?.send(.vkCancel)
            await teardown(.vkAccountRequired)
        } else if prompted {
            state = .failed(.vkAccountRequired)
        }
    }

    private func requestVKLogin() {
        guard !vkAuthRequired else { return }
        vkAuthRequired = true
        onVKAuthRequired?()
    }

    private func openSessionCore() -> (CoreControlling?, Bool) {
        if let core { return (core, false) }
        let made = makeCore()
        made.onEvent = { [weak self] event in
            Task { @MainActor in self?.finishVKReply(event) }
        }
        do { try made.launch() } catch { return (nil, true) }
        return (made, true)
    }

    private func enqueueVK(_ op: @escaping () async -> Void) async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            vkQueue.append {
                await op()
                cont.resume()
            }
            drainVK()
        }
    }

    private func drainVK() {
        guard !vkQueueRunning, !vkQueue.isEmpty else { return }
        vkQueueRunning = true
        let next = vkQueue.removeFirst()
        Task {
            await next()
            self.vkQueueRunning = false
            self.drainVK()
        }
    }

    private func waitVKReply() async -> CoreEvent? {
        await withCheckedContinuation { continuation in
            vkReply = continuation
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(8))
                self.finishVKReply(nil)
            }
        }
    }

    private func finishVKReply(_ event: CoreEvent?) {
        if let event, !Self.isVKReply(event) { return }
        guard let pending = vkReply else { return }
        vkReply = nil
        pending.resume(returning: event)
    }

    private static func isVKReply(_ event: CoreEvent) -> Bool {
        switch event {
        case .vkStatus, .vkCookies, .okStatus: true
        case let .error(cmd, _) where isSessionCommand(cmd): true
        default: false
        }
    }

    private static func isSessionCommand(_ cmd: String) -> Bool { cmd.hasPrefix("vk") || cmd.hasPrefix("ok") }

    private func setCaptcha(_ request: CaptchaRequest?) {
        guard request != captcha else { return }
        captcha = request
        onCaptchaChange?(request)
    }

    private func fail(_ failure: ConnectionFailure) {
        state = .failed(failure)
    }

    /// Сворачивает всё. Сначала движок - чтобы система не осталась с туннелем в мёртвый порт.
    private func teardown(_ failure: ConnectionFailure?) async {
        state = .stopping
        session += 1
        network.stop()
        network.onChange = nil
        let engine = self.engine
        let core = self.core
        self.engine = nil
        self.core = nil
        vkAuthRequired = false
        okAuthRequired = false
        finishVKReply(nil)
        await engine?.stop()
        engine?.close()
        core?.send(.stop)
        core?.terminate()
        setCaptcha(nil)
        connectedSince = nil
        stats = TrafficStats()
        engineUp = false
        activeServerId = nil
        attempt = nil
        fallbackIndex = 0
        if case let .core(message)? = failure {
            onLog?(LogLine(level: .error, source: .app, text: "Подключение остановлено: \(message)"))
        }
        state = failure.map { .failed($0) } ?? .off
    }
}

private struct SessionAttempt {
    var server: Server
    var profile: RoutingProfile
    var settings: AppSettings
    var ownClientId: String
    var port: Int
    var engineConfig: String
    var net: NetworkSnapshot
}
