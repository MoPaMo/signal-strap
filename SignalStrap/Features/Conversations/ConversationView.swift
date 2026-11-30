import SwiftUI

/// A single 1:1 conversation. Shows the message history and a compact input area
/// optimized for the watch: quick replies, dictation/scribble text entry, and a
/// push-to-record voice button.
struct ConversationView: View {
    let conversationId: String

    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var store: ConversationStore
    @StateObject private var voicePlayer = VoicePlayer()

    @State private var showQuickReplies = false
    @State private var showVoiceRecorder = false
    @State private var fullScreenImage: String?
    @State private var composedText = ""

    private var messages: [Message] { store.messages(for: conversationId) }
    private var title: String { appState.displayName(for: conversationId) }

    var body: some View {
        ScrollViewReader { proxy in
            List {
                ForEach(messages) { message in
                    MessageBubbleView(message: message, voicePlayer: voicePlayer) { filename in
                        fullScreenImage = filename
                    }
                    .id(message.id)
                }
                inputSection
                    .id("input")
            }
            .listStyle(.plain)
            .onAppear {
                store.markRead(conversationId: conversationId)
                scrollToBottom(proxy)
            }
            .onChange(of: messages.count) { _, _ in scrollToBottom(proxy) }
        }
        .navigationTitle(title)
        .sheet(isPresented: $showQuickReplies) {
            QuickReplyPicker { reply in
                appState.sendText(reply, to: conversationId)
                showQuickReplies = false
            }
        }
        .sheet(isPresented: $showVoiceRecorder) {
            VoiceRecorderSheet { url, duration in
                appState.sendVoice(fileURL: url, duration: duration, to: conversationId)
            }
        }
        .sheet(item: Binding(
            get: { fullScreenImage.map(ImageIdentifier.init) },
            set: { fullScreenImage = $0?.filename })
        ) { identifier in
            ImageViewerView(filename: identifier.filename)
        }
    }

    private var inputSection: some View {
        VStack(spacing: 6) {
            TextField("Message", text: $composedText)
                .textFieldStyle(.plain)
                .onSubmit(sendComposed)
                .submitLabel(.send)

            HStack(spacing: 10) {
                Button {
                    showQuickReplies = true
                } label: {
                    Image(systemName: "text.bubble")
                }
                .buttonStyle(.bordered)

                Button {
                    showVoiceRecorder = true
                } label: {
                    Image(systemName: "mic.fill")
                }
                .buttonStyle(.bordered)
                .tint(.red)

                Button(action: sendComposed) {
                    Image(systemName: "arrow.up.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(composedText.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .listRowBackground(Color.clear)
        .padding(.top, 4)
    }

    private func sendComposed() {
        appState.sendText(composedText, to: conversationId)
        composedText = ""
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        guard let last = messages.last else { return }
        withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
    }
}

/// Wrapper so a filename string can drive `.fullScreenCover(item:)`.
private struct ImageIdentifier: Identifiable {
    let filename: String
    var id: String { filename }
}
