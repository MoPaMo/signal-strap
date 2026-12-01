import SwiftUI
import UIKit

/// Renders one message as a chat bubble, dispatching on message kind. Outgoing
/// messages align trailing/blue, incoming lead/gray — the familiar Signal look,
/// scaled for the watch.
struct MessageBubbleView: View {
    let message: Message
    @ObservedObject var voicePlayer: VoicePlayer
    var onTapImage: (String) -> Void

    private var isOutgoing: Bool { message.direction == .outgoing }

    var body: some View {
        HStack {
            if isOutgoing { Spacer(minLength: 24) }
            VStack(alignment: isOutgoing ? .trailing : .leading, spacing: 3) {
                content
                footer
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(bubbleColor, in: RoundedRectangle(cornerRadius: 14))
            if !isOutgoing { Spacer(minLength: 24) }
        }
        .listRowBackground(Color.clear)
    }

    @ViewBuilder
    private var content: some View {
        switch message.kind {
        case .text:
            Text(message.body)
                .font(.body)
                .foregroundStyle(isOutgoing ? .white : .primary)
        case .voice:
            VoiceMessageContent(message: message, voicePlayer: voicePlayer, tint: isOutgoing ? .white : .blue)
        case .image:
            imageContent
        }
    }

    @ViewBuilder
    private var imageContent: some View {
        if let filename = message.attachmentFilename,
           let data = MediaCache.data(for: filename),
           let uiImage = UIImage(data: data) {
            Button {
                onTapImage(filename)
            } label: {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFill()
                    .frame(maxWidth: 130, maxHeight: 130)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(.plain)
        } else {
            HStack(spacing: 4) {
                ProgressView()
                Text("Loading photo…").font(.caption2)
            }
            .foregroundStyle(isOutgoing ? .white : .secondary)
        }
    }

    private var footer: some View {
        HStack(spacing: 3) {
            Text(message.timestamp, style: .time)
                .font(.system(size: 10))
            if isOutgoing {
                deliveryIcon
            }
        }
        .foregroundStyle(isOutgoing ? Color.white.opacity(0.75) : .secondary)
    }

    @ViewBuilder
    private var deliveryIcon: some View {
        switch message.deliveryState {
        case .sending:   Image(systemName: "clock").font(.system(size: 9))
        case .sent:      Image(systemName: "checkmark").font(.system(size: 9))
        case .delivered: Image(systemName: "checkmark.circle").font(.system(size: 9))
        case .failed:    Image(systemName: "exclamationmark.circle").font(.system(size: 9)).foregroundStyle(.red)
        case .received:  EmptyView()
        }
    }

    private var bubbleColor: Color {
        isOutgoing ? Color.blue : Color.gray.opacity(0.3)
    }
}

/// Inline voice-note player: play/pause button, a progress bar, and duration.
private struct VoiceMessageContent: View {
    let message: Message
    @ObservedObject var voicePlayer: VoicePlayer
    let tint: Color

    private var isPlaying: Bool { voicePlayer.playingMessageId == message.id }

    var body: some View {
        HStack(spacing: 6) {
            Button {
                if let filename = message.attachmentFilename {
                    voicePlayer.toggle(messageId: message.id, filename: filename)
                }
            } label: {
                Image(systemName: isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 24))
                    .foregroundStyle(tint)
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 2) {
                ProgressView(value: isPlaying ? voicePlayer.progress : 0)
                    .tint(tint)
                    .frame(width: 70)
                Text(durationText)
                    .font(.system(size: 10))
                    .foregroundStyle(tint.opacity(0.8))
            }
        }
    }

    private var durationText: String {
        let seconds = Int(message.voiceDuration ?? 0)
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}
