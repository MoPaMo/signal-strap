import SwiftUI

/// The home screen once linked: a scrollable list of conversations tuned for the
/// watch — large tap targets, unread badges, relative timestamps.
struct ConversationListView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var store: ConversationStore

    var body: some View {
        NavigationStack {
            Group {
                if store.conversations.isEmpty {
                    emptyState
                } else {
                    list
                }
            }
            .navigationTitle("Signal")
            .safeAreaInset(edge: .top) { connectionBanner }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        SettingsView()
                    } label: {
                        Image(systemName: "gearshape")
                    }
                }
            }
        }
    }

    /// A thin status strip reflecting the desktop-style fetch connection. Hidden
    /// once the device is caught up to keep the small screen uncluttered.
    @ViewBuilder
    private var connectionBanner: some View {
        switch appState.connectionState {
        case .caughtUp:
            EmptyView()
        case .connecting:
            banner(text: "Connecting…", systemImage: "arrow.triangle.2.circlepath", tint: .secondary)
        case .connected:
            banner(text: "Syncing…", systemImage: "arrow.down.circle", tint: .blue)
        case .offline:
            banner(text: "Offline", systemImage: "wifi.slash", tint: .orange)
        }
    }

    private func banner(text: String, systemImage: String, tint: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: systemImage)
            Text(text)
        }
        .font(.caption2)
        .foregroundStyle(tint)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 2)
        .background(.ultraThinMaterial)
    }

    private var list: some View {
        List(store.conversations) { conversation in
            NavigationLink {
                ConversationView(conversationId: conversation.id)
            } label: {
                ConversationRow(conversation: conversation)
            }
        }
        .listStyle(.carousel)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "bubble.left.and.bubble.right")
                .font(.system(size: 34))
                .foregroundStyle(.secondary)
            Text("No conversations yet")
                .font(.headline)
            Text("Messages you receive will appear here.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding()
    }
}

private struct ConversationRow: View {
    let conversation: Conversation

    var body: some View {
        HStack(spacing: 8) {
            AvatarView(name: conversation.displayName)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(conversation.displayName)
                        .font(.body)
                        .lineLimit(1)
                    Spacer()
                    Text(conversation.lastActivity, style: .relative)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                HStack {
                    Text(conversation.lastMessagePreview)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                    if conversation.unreadCount > 0 {
                        Text("\(conversation.unreadCount)")
                            .font(.caption2.bold())
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.blue, in: Capsule())
                    }
                }
            }
        }
        .padding(.vertical, 2)
    }
}

/// Circular monogram avatar derived from the contact name.
struct AvatarView: View {
    let name: String
    var size: CGFloat = 32

    private var initials: String {
        let parts = name.split(separator: " ").prefix(2)
        let letters = parts.compactMap { $0.first }.map(String.init)
        return letters.joined().uppercased()
    }

    private var color: Color {
        let palette: [Color] = [.blue, .green, .orange, .purple, .pink, .teal, .indigo]
        let hash = abs(name.hashValue)
        return palette[hash % palette.count]
    }

    var body: some View {
        Circle()
            .fill(color.gradient)
            .frame(width: size, height: size)
            .overlay(
                Text(initials.isEmpty ? "?" : initials)
                    .font(.system(size: size * 0.4, weight: .semibold))
                    .foregroundStyle(.white)
            )
    }
}
