import AppIntents
import Foundation

struct OpenLunaCamera: AppIntent {
    static var title: LocalizedStringResource = "Open Luna Camera"
    static var openAppWhenRun = true

    @MainActor func perform() async throws -> some IntentResult {
        CameraLaunch.request()
        return .result()
    }
}

struct LunaShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: OpenLunaCamera(), phrases: ["Open my camera in \(.applicationName)"],
                    shortTitle: "Open Luna Camera", systemImageName: "viewfinder")
    }
}

@MainActor enum CameraLaunch {
    static let notification = Notification.Name("LunaCameraLaunch")
    private static var pending = false
    static func request() {
        pending = true
        NotificationCenter.default.post(name: notification, object: nil)
    }
    static func consume() -> Bool {
        defer { pending = false }
        return pending
    }
}
