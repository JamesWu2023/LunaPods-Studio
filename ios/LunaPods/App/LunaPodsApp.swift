import SwiftUI

@main
struct LunaPodsApp: App {
    @StateObject private var model = TrackingViewModel()

    var body: some Scene {
        WindowGroup {
            ViewfinderView(model: model, preview: model.preview)
                .environment(\.locale, Locale(identifier: LP.speechTag))
                .tint(.accentColor)
                .preferredColorScheme(.dark)
        }
    }
}
