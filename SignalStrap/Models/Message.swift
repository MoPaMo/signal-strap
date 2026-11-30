import Foundation

/// A single message in a conversation. Attachments are referenced by a local
/// cache filename once downloaded/decrypted.
struct Message: Identifiable, Codable, Equatable {
    enum Direction: String, Codable { case incoming, outgoing }

    enum DeliveryState: String, Codable {
        case sending, sent, delivered, failed, received
    }

    enum Kind: String, Codable {
        case text
        case voice
        case image
    }

    let id: UUID
    var conversationId: String
    var direction: Direction
    var kind: Kind
    var body: String
    var timestamp: Date
    var deliveryState: DeliveryState

    /// Local filename (in the attachments cache) once media has been decrypted.
    var attachmentFilename: String?
    var attachmentContentType: String?
    /// Duration in seconds for voice messages.
    var voiceDuration: TimeInterval?

    init(id: UUID = UUID(), conversationId: String, direction: Direction,
         kind: Kind = .text, body: String = "", timestamp: Date = Date(),
         deliveryState: DeliveryState, attachmentFilename: String? = nil,
         attachmentContentType: String? = nil, voiceDuration: TimeInterval? = nil) {
        self.id = id
        self.conversationId = conversationId
        self.direction = direction
        self.kind = kind
        self.body = body
        self.timestamp = timestamp
        self.deliveryState = deliveryState
        self.attachmentFilename = attachmentFilename
        self.attachmentContentType = attachmentContentType
        self.voiceDuration = voiceDuration
    }
}

/// A conversation with a single Signal contact, keyed by their ACI service id.
/// (This companion client focuses on 1:1 chats; group messaging is out of scope
/// for the first version.)
struct Conversation: Identifiable, Codable, Equatable {
    /// The contact's ACI service id — also the conversation id.
    let id: String
    var displayName: String
    var lastMessagePreview: String
    var lastActivity: Date
    var unreadCount: Int

    init(id: String, displayName: String, lastMessagePreview: String = "",
         lastActivity: Date = Date(), unreadCount: Int = 0) {
        self.id = id
        self.displayName = displayName
        self.lastMessagePreview = lastMessagePreview
        self.lastActivity = lastActivity
        self.unreadCount = unreadCount
    }
}
