import SwiftUI

@main
struct SignalStrapApp: App {
    @StateObject private var appState = AppState()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(appState)
                .environmentObject(appState.conversations)
                .environmentObject(appState.quickReplies)
                .task { appState.bootstrap() }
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
