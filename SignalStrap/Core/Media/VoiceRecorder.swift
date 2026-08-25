import Foundation
import AVFoundation

/// Records voice messages using AVAudioRecorder. Produces AAC/M4A audio — the
/// format Signal uses for voice notes — capped to a sensible length for a watch.
/// `@MainActor` because it publishes UI-facing recording state.
@MainActor
final class VoiceRecorder: NSObject, ObservableObject, AVAudioRecorderDelegate {
    @Published private(set) var isRecording = false
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var averagePower: Float = 0   // for a live level meter

    private var recorder: AVAudioRecorder?
    private var timer: Timer?
    private var currentURL: URL?

    static let maxDuration: TimeInterval = 120

    enum RecorderError: Error { case permissionDenied, sessionFailed }

    /// Requests mic permission and begins recording. Returns when recording has
    /// actually started.
    func start() async throws {
        let granted = await requestPermission()
        guard granted else { throw RecorderError.permissionDenied }

        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.duckOthers])
        try session.setActive(true)

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("voice-\(UUID().uuidString).m4a")
        currentURL = url

        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 44100,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue,
        ]
        let recorder = try AVAudioRecorder(url: url, settings: settings)
        recorder.delegate = self
        recorder.isMeteringEnabled = true
        recorder.record(forDuration: Self.maxDuration)
        self.recorder = recorder

        isRecording = true
        elapsed = 0
        startTimer()
    }

    /// Stops recording and returns the recorded file URL and duration.
    @discardableResult
    func stop() -> (url: URL, duration: TimeInterval)? {
        guard let recorder, let url = currentURL else { return nil }
        let duration = recorder.currentTime
        recorder.stop()
        stopTimer()
        isRecording = false
        try? AVAudioSession.sharedInstance().setActive(false)
        self.recorder = nil
        return (url, duration)
    }

    func cancel() {
        recorder?.stop()
        if let url = currentURL { try? FileManager.default.removeItem(at: url) }
        stopTimer()
        isRecording = false
        recorder = nil
        currentURL = nil
    }

    private func requestPermission() async -> Bool {
        await withCheckedContinuation { continuation in
            AVAudioApplication.requestRecordPermission { granted in
                continuation.resume(returning: granted)
            }
        }
    }

    private func startTimer() {
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let recorder = self.recorder else { return }
                recorder.updateMeters()
                self.elapsed = recorder.currentTime
                self.averagePower = recorder.averagePower(forChannel: 0)
                if self.elapsed >= Self.maxDuration { _ = self.stop() }
            }
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }
}
