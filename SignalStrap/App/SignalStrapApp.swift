import SwiftUI

@main
struct SignalStrapApp: App {
    @WKApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var appState = AppState.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(appState)
                .environmentObject(appState.conversations)
                .environmentObject(appState.quickReplies)
                .task { appState.bootstrap() }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:     appState.enterForeground()
            case .background: appState.enterBackground()
            default:          break
            }
        }
    }
}

/// Routes between the linking flow and the linked experience based on app phase.
struct RootView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        switch appState.phase {
        case .loading:
            ProgressView()
        case .unlinked, .linking, .linkFailed:
            LinkDeviceView()
        case .ready:
            ConversationListView()
        }
    }
}
