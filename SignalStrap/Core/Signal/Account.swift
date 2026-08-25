import Foundation

/// Durable identity of this linked device once provisioning completes. Persisted
/// (via keychain) so the watch stays linked across launches.
struct Account: Codable, Equatable {
    /// Account Identifier — the account's primary service id (a UUID string).
    let aci: String
    /// Phone Number Identity service id.
    let pni: String
    /// E.164 phone number of the account.
    let number: String
    /// The device id the server assigned this linked device (primary is 1).
    let deviceId: UInt32
    /// Password generated locally and registered with the server; combined with
    /// the ACI it forms the basic-auth credentials for authenticated calls.
    let password: String
    /// The account's profile key, forwarded by the primary device.
    let profileKey: Data

    var authUsername: String { "\(aci).\(deviceId)" }

    var credentials: RestClient.Credentials {
        RestClient.Credentials(username: authUsername, password: password)
    }

    private static let key = "account.current"

    func save() { Keychain.setCodable(self, for: Self.key) }
    static func load() -> Account? { Keychain.codable(Account.self, for: key) }
    static func clear() { Keychain.remove(for: key) }
}
