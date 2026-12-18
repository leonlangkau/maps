import SwiftUI

@main
struct RadarAUApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
        }
    }
}

/// Onboarding once, then the drive screen for good.
struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if model.hasOnboarded {
                DriveView()
            } else {
                OnboardingView()
            }
        }
        .preferredColorScheme(model.prefs.appearance.colorScheme)
        .tint(RadarGlass.route)
        .task { model.start() }
        .onChange(of: scenePhase) { _, phase in
            model.scenePhaseChanged(phase)
        }
    }
}
