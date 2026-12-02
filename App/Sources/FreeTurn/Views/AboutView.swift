import SwiftUI
import FreeTurnKit

/// О проекте: логотип, версия, ссылки на Telegram-канал и исходный код.
struct AboutView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                Image(nsImage: AppIcons.image("x"))
                    .resizable()
                    .frame(width: 128, height: 128)
                    .padding(.top, 32)
                Text("FreeTurnX").font(.largeTitle.weight(.semibold))
                Text(String(format: L("Версия %@"), model.updater.currentVersion) + " · " + UpdateCheck.currentArch)
                    .foregroundStyle(.secondary)
                Text(L("FreeTurnX проксирует WireGuard и AmneziaWG через TURN-реле звонков или напрямую. Открытый исходный код и никакой телеметрии: все настройки хранятся только на этом компьютере."))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 460)
                    .padding(.vertical, 8)
                Link(destination: AppModel.telegramURL) {
                    Label(L("Telegram-канал"), systemImage: "paperplane.fill").frame(minWidth: 200)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                Link(L("Исходный код на GitHub"), destination: URL(string: "https://github.com/\(UpdateCheck.repository)")!)
                Text(String(format: L("Ядро: free-turn-proxy %@, туннель: Amnezia Box."), AppInfo.coreVersion))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 12)
            }
            .frame(maxWidth: .infinity)
            .padding(24)
        }
    }
}

/// Три варианта иконки. В Dock меняется сразу; значок FreeTurn.app в Finder остаётся стандартным -
/// правка значка внутри бандла сломала бы его подпись.
enum AppIcons {
    static let variants: [(id: String, title: String)] = [("standard", "Classic"), ("black", "Black"), ("x", "X")]

    /// Картинки декодируются один раз: PNG 1024×1024 на каждой отрисовке настроек тормозил переключение.
    @MainActor private static var cache: [String: NSImage] = [:]

    @MainActor static func image(_ variant: String) -> NSImage {
        let name = variants.contains { $0.id == variant } ? variant : "standard"
        if let cached = cache[name] { return cached }
        let image = L10n.resources.url(forResource: "icon-\(name)", withExtension: "png").flatMap(NSImage.init(contentsOf:))
            ?? NSImage(named: NSImage.applicationIconName) ?? NSImage()
        cache[name] = image
        return image
    }

    @MainActor static func apply(_ variant: String) {
        let custom = variant == "standard" ? nil : image(variant)
        // nil - вернуть значок из бандла.
        NSApp.applicationIconImage = custom
        // Значок на самом бандле - его показывают Finder, Launchpad и Dock, пока приложение закрыто.
        // Подпись не ломается: значок лежит в атрибутах папки .app, а не в Contents. После автообновления
        // бандл новый - значок ставится заново при запуске (apply зовётся на старте).
        // shortcut: если .app лежит там, куда нет права записи, значок меняется только у запущенного приложения.
        let path = Bundle.main.bundlePath
        DispatchQueue.global(qos: .utility).async {
            NSWorkspace.shared.setIcon(custom, forFile: path, options: [])
            // Finder и Dock кэшируют значки - сообщаем, что бандл изменился.
            NSWorkspace.shared.noteFileSystemChanged(path)
        }
    }
}
