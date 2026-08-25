import Foundation

/// Persists conversations and their messages to JSON files in Application
/// Support. Small footprint suited to a watch: each conversation's messages live
/// in their own file so loading one chat doesn't pull in the whole history.
///
/// `@MainActor` so the SwiftUI layer can observe `conversations` directly; disk
/// writes are dispatched off the main actor.
@MainActor
final class ConversationStore: ObservableObject {
    @Published private(set) var conversations: [Conversation] = []
    private var messagesByConversation: [String: [Message]] = [:]

    private let baseURL: URL
    private let conversationsFile: URL

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory,
                                               in: .userDomainMask)[0]
        baseURL = support.appendingPathComponent("Conversations", isDirectory: true)
        try? FileManager.default.createDirectory(at: baseURL, withIntermediateDirectories: true)
        conversationsFile = baseURL.appendingPathComponent("index.json")
        load()
    }

    // MARK: Reads

    func messages(for conversationId: String) -> [Message] {
        if let cached = messagesByConversation[conversationId] { return cached }
        let loaded = loadMessages(conversationId)
        messagesByConversation[conversationId] = loaded
        return loaded
    }

    func conversation(for id: String) -> Conversation? {
        conversations.first { $0.id == id }
    }

    // MARK: Mutations

    func upsertConversation(id: String, displayName: String) {
        if !conversations.contains(where: { $0.id == id }) {
            conversations.append(Conversation(id: id, displayName: displayName))
            sortConversations()
            persistIndex()
        }
    }

    func append(_ message: Message, contactName: String? = nil) {
        var list = messages(for: message.conversationId)
        if let index = list.firstIndex(where: { $0.id == message.id }) {
            list[index] = message
        } else {
            list.append(message)
        }
        list.sort { $0.timestamp < $1.timestamp }
        messagesByConversation[message.conversationId] = list
        persistMessages(message.conversationId, list)

        updateConversationSummary(for: message, contactName: contactName)
    }

    func updateDeliveryState(messageId: UUID, conversationId: String, to state: Message.DeliveryState) {
        var list = messages(for: conversationId)
        guard let index = list.firstIndex(where: { $0.id == messageId }) else { return }
        list[index].deliveryState = state
        messagesByConversation[conversationId] = list
        persistMessages(conversationId, list)
    }

    func markRead(conversationId: String) {
        guard let index = conversations.firstIndex(where: { $0.id == conversationId }) else { return }
        conversations[index].unreadCount = 0
        persistIndex()
    }

    // MARK: Summary maintenance

    private func updateConversationSummary(for message: Message, contactName: String?) {
        let preview: String
        switch message.kind {
        case .text: preview = message.body
        case .voice: preview = "🎤 Voice message"
        case .image: preview = "📷 Photo"
        }

        if let index = conversations.firstIndex(where: { $0.id == message.conversationId }) {
            conversations[index].lastMessagePreview = preview
            conversations[index].lastActivity = message.timestamp
            if message.direction == .incoming {
                conversations[index].unreadCount += 1
            }
            if let contactName { conversations[index].displayName = contactName }
        } else {
            var convo = Conversation(id: message.conversationId,
                                     displayName: contactName ?? message.conversationId,
                                     lastMessagePreview: preview,
                                     lastActivity: message.timestamp,
                                     unreadCount: message.direction == .incoming ? 1 : 0)
            if message.direction == .incoming { convo.unreadCount = 1 }
            conversations.append(convo)
        }
        sortConversations()
        persistIndex()
    }

    private func sortConversations() {
        conversations.sort { $0.lastActivity > $1.lastActivity }
    }

    // MARK: Persistence

    private func messagesFile(_ conversationId: String) -> URL {
        let safe = conversationId.replacingOccurrences(of: "/", with: "_")
        return baseURL.appendingPathComponent("messages-\(safe).json")
    }

    private func load() {
        if let data = try? Data(contentsOf: conversationsFile),
           let decoded = try? JSONDecoder().decode([Conversation].self, from: data) {
            conversations = decoded
            sortConversations()
        }
    }

    private func loadMessages(_ conversationId: String) -> [Message] {
        guard let data = try? Data(contentsOf: messagesFile(conversationId)),
              let decoded = try? JSONDecoder().decode([Message].self, from: data) else {
            return []
        }
        return decoded
    }

    private func persistIndex() {
        let snapshot = conversations
        let url = conversationsFile
        Task.detached(priority: .utility) {
            if let data = try? JSONEncoder().encode(snapshot) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    private func persistMessages(_ conversationId: String, _ messages: [Message]) {
        let url = messagesFile(conversationId)
        Task.detached(priority: .utility) {
            if let data = try? JSONEncoder().encode(messages) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    func wipe() {
        conversations = []
        messagesByConversation = [:]
        try? FileManager.default.removeItem(at: baseURL)
        try? FileManager.default.createDirectory(at: baseURL, withIntermediateDirectories: true)
    }
}
