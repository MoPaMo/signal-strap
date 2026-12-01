import Foundation
import SwiftUI

/// Top-level coordinator. Owns the long-lived services and exposes the app's
/// high-level state to SwiftUI. Everything the views touch flows through here so
/// the view layer stays free of networking and crypto details.
@MainActor
final class AppState: ObservableObject {

    /// Shared instance so the SwiftUI scene and the `WKApplicationDelegate`
    /// (which drives background refresh) operate on the same state.
    static let shared = AppState()

    enum Phase: Equatable {
        case loading
        case unlinked
        case linking(qrURL: String?)
        case linkFailed(String)
        case ready
    }

    @Published private(set) var phase: Phase = .loading
    @Published private(set) var account: Account?
    /// Live receive-connection state, surfaced in the UI (connecting / caught up …).
    @Published private(set) var connectionState: MessageReceiver.ConnectionState = .offline

    let conversations = ConversationStore()
    let quickReplies = QuickRepliesStore()

    private let store = SignalProtocolStore()
    private let rest = RestClient()
    private lazy var attachments = AttachmentService(rest: rest)

    private var receiver: MessageReceiver?
    private var sender: MessageSender?

    // MARK: Lifecycle

    func bootstrap() {
        if let account = Account.load(), store.isBootstrapped {
            self.account = account
            startMessaging(account: account)
            phase = .ready
        } else {
            phase = .unlinked
        }
    }

    // MARK: Device linking

    func beginLinking() {
        phase = .linking(qrURL: nil)
        let linker = LinkingService(rest: rest, store: store)
        Task {
            do {
                let account = try await linker.link { [weak self] qrURL in
                    Task { @MainActor in self?.phase = .linking(qrURL: qrURL) }
                }
                self.account = account
                startMessaging(account: account)
                phase = .ready
            } catch {
                phase = .linkFailed(Self.describe(error))
            }
        }
    }

    func cancelLinking() {
        phase = .unlinked
    }

    func unlink() {
        if let receiver { Task { await receiver.stop() } }
        receiver = nil
        sender = nil
        store.reset()
        Account.clear()
        conversations.wipe()
        MediaCache.wipe()
        account = nil
        phase = .unlinked
    }

    // MARK: Messaging

    private func startMessaging(account: Account) {
        sender = MessageSender(rest: rest, store: store, account: account)
        let store = self.store
        let attachments = self.attachments
        receiver = MessageReceiver(
            store: store, account: account, attachments: attachments,
            onMessage: { [weak self] message, senderAci in
                await self?.receive(message, from: senderAci)
            },
            onState: { [weak self] state in
                await MainActor.run { self?.connectionState = state }
            })
        if let receiver { Task { await receiver.start() } }
    }

    // MARK: Foreground / background (desktop-style fetch)

    /// Called when the app returns to the foreground: reconnect the live socket so
    /// new messages stream in while the watch is in use.
    func enterForeground() {
        guard phase == .ready, let receiver else { return }
        Task { await receiver.start() }
    }

    /// Called when the app is backgrounded: drop the live socket (watchOS will
    /// suspend us anyway) and let background refresh take over draining.
    func enterBackground() {
        if let receiver { Task { await receiver.stop() } }
        BackgroundRefreshScheduler.scheduleNext()
    }

    /// One-shot catch-up invoked from a watchOS background-refresh task: open a
    /// temporary socket, drain the queue to the empty marker (bounded), stop.
    func performBackgroundFetch() async {
        guard phase == .ready, let account else { return }
        let fetcher = MessageReceiver(
            store: store, account: account, attachments: attachments,
            onMessage: { [weak self] message, senderAci in
                await self?.receive(message, from: senderAci)
            })
        await fetcher.fetchAndDrain(maxSeconds: 20)
    }

    private func receive(_ message: Message, from senderAci: String) async {
        conversations.append(message, contactName: displayName(for: senderAci))
    }

    /// Sends a plain-text message and optimistically stores it.
    func sendText(_ text: String, to conversationId: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let sender else { return }
        var message = Message(conversationId: conversationId, direction: .outgoing,
                              kind: .text, body: trimmed, deliveryState: .sending)
        conversations.append(message)

        Task {
            do {
                let dataMessage = SignalDataMessage(body: trimmed)
                _ = try await sender.send(dataMessage: dataMessage, to: conversationId)
                message.deliveryState = .sent
            } catch {
                message.deliveryState = .failed
            }
            conversations.updateDeliveryState(messageId: message.id,
                                               conversationId: conversationId,
                                               to: message.deliveryState)
        }
    }

    /// Uploads a recorded voice note and sends it as a voice-message attachment.
    func sendVoice(fileURL: URL, duration: TimeInterval, to conversationId: String) {
        guard let sender, let account else { return }
        let audioData = (try? Data(contentsOf: fileURL)) ?? Data()
        // Cache a local copy so the sent bubble can play it back immediately.
        let localName = try? MediaCache.store(audioData, fileExtension: "m4a")
        var message = Message(conversationId: conversationId, direction: .outgoing,
                              kind: .voice, deliveryState: .sending,
                              attachmentFilename: localName,
                              attachmentContentType: "audio/m4a",
                              voiceDuration: duration)
        conversations.append(message)

        Task {
            do {
                let pointer = try await attachments.upload(
                    plaintext: audioData, contentType: "audio/m4a", account: account,
                    isVoiceMessage: true, fileName: "voice.m4a")
                let dataMessage = SignalDataMessage(attachments: [pointer])
                _ = try await sender.send(dataMessage: dataMessage, to: conversationId)
                message.deliveryState = .sent
            } catch {
                message.deliveryState = .failed
            }
            conversations.updateDeliveryState(messageId: message.id,
                                               conversationId: conversationId,
                                               to: message.deliveryState)
            try? FileManager.default.removeItem(at: fileURL)
        }
    }

    // MARK: Helpers

    func displayName(for aci: String) -> String {
        conversations.conversation(for: aci)?.displayName ?? shortId(aci)
    }

    private func shortId(_ aci: String) -> String {
        "Contact " + aci.prefix(6)
    }

    private static func describe(_ error: Error) -> String {
        if let linkError = error as? LinkingService.LinkingError {
            switch linkError {
            case .noProvisioningUUID: return "Couldn't start linking. Try again."
            case .timedOut: return "Linking timed out. Re-open Linked Devices on your phone."
            case .registrationFailed(let detail): return "Registration failed: \(detail)"
            }
        }
        return error.localizedDescription
    }
}
