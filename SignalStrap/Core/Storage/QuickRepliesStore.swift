import Foundation

/// User-customizable "common responses" — canned replies the wearer can send in
/// one tap without dictation or scribble. Persisted to UserDefaults and editable
/// from the app's settings. Seeded with sensible defaults on first launch.
@MainActor
final class QuickRepliesStore: ObservableObject {
    @Published var replies: [String] {
        didSet { persist() }
    }

    private let defaultsKey = "quickReplies.v1"
    private let hasSeededKey = "quickReplies.seeded"

    static let defaults = [
        "👍",
        "On my way",
        "Give me a minute",
        "Can't talk right now",
        "Call you later",
        "Yes",
        "No",
        "Thanks!",
        "❤️",
        "😂",
    ]

    init() {
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: hasSeededKey),
           let stored = defaults.stringArray(forKey: defaultsKey) {
            replies = stored
        } else {
            replies = Self.defaults
            defaults.set(true, forKey: hasSeededKey)
            defaults.set(Self.defaults, forKey: defaultsKey)
        }
    }

    func add(_ reply: String) {
        let trimmed = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !replies.contains(trimmed) else { return }
        replies.append(trimmed)
    }

    func remove(at offsets: IndexSet) {
        replies.remove(atOffsets: offsets)
    }

    func move(from source: IndexSet, to destination: Int) {
        replies.move(fromOffsets: source, toOffset: destination)
    }

    func resetToDefaults() {
        replies = Self.defaults
    }

    private func persist() {
        UserDefaults.standard.set(replies, forKey: defaultsKey)
    }
}
