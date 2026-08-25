import SwiftUI

/// A focused recording sheet: tap to start, tap to send, with a live level meter
/// and elapsed time. Optimized for glanceable, one-handed use on the wrist.
struct VoiceRecorderSheet: View {
    @StateObject private var recorder = VoiceRecorder()
    @Environment(\.dismiss) private var dismiss
    var onFinish: (URL, TimeInterval) -> Void

    @State private var errorMessage: String?

    var body: some View {
        VStack(spacing: 12) {
            Text(recorder.isRecording ? "Recording…" : "Voice Message")
                .font(.headline)

            levelMeter

            Text(timeString(recorder.elapsed))
                .font(.system(.title3, design: .monospaced))
                .foregroundStyle(recorder.isRecording ? .red : .secondary)

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .multilineTextAlignment(.center)
            }

            controls
        }
        .padding()
        .onDisappear { recorder.cancel() }
    }

    private var levelMeter: some View {
        // Map AVAudioRecorder's dB power (-160...0) to a 0...1 scale.
        let level = max(0, min(1, (recorder.averagePower + 60) / 60))
        return Circle()
            .fill(Color.red.opacity(recorder.isRecording ? 0.25 + Double(level) * 0.5 : 0.15))
            .frame(width: 70, height: 70)
            .overlay(
                Image(systemName: "waveform")
                    .font(.system(size: 26))
                    .foregroundStyle(recorder.isRecording ? .red : .secondary)
            )
            .scaleEffect(recorder.isRecording ? 1 + CGFloat(level) * 0.15 : 1)
            .animation(.easeOut(duration: 0.1), value: level)
    }

    @ViewBuilder
    private var controls: some View {
        if recorder.isRecording {
            HStack(spacing: 12) {
                Button(role: .cancel) {
                    recorder.cancel()
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.bordered)

                Button {
                    if let result = recorder.stop() {
                        onFinish(result.url, result.duration)
                    }
                    dismiss()
                } label: {
                    Label("Send", systemImage: "arrow.up.circle.fill")
                }
                .buttonStyle(.borderedProminent)
            }
        } else {
            Button {
                Task { await startRecording() }
            } label: {
                Label("Record", systemImage: "mic.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
        }
    }

    private func startRecording() async {
        do {
            try await recorder.start()
        } catch VoiceRecorder.RecorderError.permissionDenied {
            errorMessage = "Microphone access is off. Enable it in Watch Settings → Privacy."
        } catch {
            errorMessage = "Couldn't start recording."
        }
    }

    private func timeString(_ interval: TimeInterval) -> String {
        String(format: "%d:%02d", Int(interval) / 60, Int(interval) % 60)
    }
}
