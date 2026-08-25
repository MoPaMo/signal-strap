import Foundation
import AVFoundation

/// Plays back voice-message audio from the media cache. Publishes playback
/// progress so a waveform/scrubber can animate. One player instance is shared
/// per conversation view.
@MainActor
final class VoicePlayer: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published private(set) var playingMessageId: UUID?
    @Published private(set) var progress: Double = 0

    private var player: AVAudioPlayer?
    private var timer: Timer?

    var isPlaying: Bool { player?.isPlaying ?? false }

    /// Toggles playback of the given cached voice message.
    func toggle(messageId: UUID, filename: String) {
        if playingMessageId == messageId, isPlaying {
            stop()
            return
        }
        play(messageId: messageId, filename: filename)
    }

    private func play(messageId: UUID, filename: String) {
        stop()
        let url = MediaCache.url(for: filename)
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
            try AVAudioSession.sharedInstance().setActive(true)
            let player = try AVAudioPlayer(contentsOf: url)
            player.delegate = self
            player.play()
            self.player = player
            playingMessageId = messageId
            progress = 0
            startTimer()
        } catch {
            NSLog("SignalStrap: voice playback failed: \(error)")
        }
    }

    func stop() {
        player?.stop()
        player = nil
        stopTimer()
        playingMessageId = nil
        progress = 0
        try? AVAudioSession.sharedInstance().setActive(false)
    }

    private func startTimer() {
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let player = self.player, player.duration > 0 else { return }
                self.progress = player.currentTime / player.duration
            }
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.stop() }
    }
}
