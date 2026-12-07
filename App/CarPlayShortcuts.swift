import AppIntents
import Foundation

struct StartCarPlayIntent: AppIntent {
    static var title: LocalizedStringResource = "后台启动 CarPlay"
    static var description = IntentDescription("使用已保存的连接设置启动 CarPlay。")
    static var openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult {
        try await AppDelegate.receiver.startFromShortcut()
        return .result()
    }
}

struct CarWithinShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartCarPlayIntent(),
            phrases: ["用 \(.applicationName) 后台启动 CarPlay"],
            shortTitle: "后台启动 CarPlay",
            systemImageName: "car.fill"
        )
    }
}
