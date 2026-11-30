import SwiftUI

/// App settings: account info, quick-reply customization, and unlinking.
struct SettingsView: View {
    @EnvironmentObject private var appState: AppState
    @State private var showUnlinkConfirm = false

    var body: some View {
        List {
            if let account = appState.account {
                Section("Account") {
                    LabeledContent("Number", value: account.number)
                    LabeledContent("Device", value: ServiceConfig.deviceName)
                }
            }

            Section("Messaging") {
                NavigationLink {
                    QuickRepliesSettingsView()
                } label: {
                    Label("Common Responses", systemImage: "text.bubble")
                }
            }

            Section {
                Button(role: .destructive) {
                    showUnlinkConfirm = true
                } label: {
                    Label("Unlink this Watch", systemImage: "link.badge.plus")
                }
            } footer: {
                Text("Removes this device's Signal link and erases local messages.")
            }
        }
        .navigationTitle("Settings")
        .confirmationDialog("Unlink SignalStrap?", isPresented: $showUnlinkConfirm, titleVisibility: .visible) {
            Button("Unlink", role: .destructive) { appState.unlink() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You'll need to scan the QR code again to relink.")
        }
    }
}
