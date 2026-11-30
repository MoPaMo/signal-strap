import Foundation

/// Signal production service endpoints. These are the same hosts the official
/// clients talk to. Keeping them in one place makes it easy to point the app at
/// a staging environment during development.
enum ServiceConfig {
    /// Main chat service (REST + authenticated websocket).
    static let serviceURL = URL(string: "https://chat.signal.org")!
    static let serviceWebSocketURL = URL(string: "wss://chat.signal.org")!

    /// CDN hosts used for attachment upload/download, keyed by CDN number.
    static let cdnURLs: [UInt32: URL] = [
        0: URL(string: "https://cdn.signal.org")!,
        2: URL(string: "https://cdn2.signal.org")!,
        3: URL(string: "https://cdn3.signal.org")!,
    ]

    /// The user-agent Signal servers expect from linked devices.
    static let userAgent = "SignalStrap/0.1 (watchOS; linked-device)"

    /// This device advertises itself with a fixed name in the linked-devices list.
    static let deviceName = "SignalStrap ⌚️"

    static func cdnURL(for number: UInt32) -> URL {
        cdnURLs[number] ?? cdnURLs[2]!
    }
}
