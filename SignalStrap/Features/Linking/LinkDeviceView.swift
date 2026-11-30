import SwiftUI

/// The onboarding / device-linking screen. Walks the wearer through generating a
/// QR code and scanning it with their phone's Signal app.
struct LinkDeviceView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        switch appState.phase {
        case .linking(let qrURL):
            linkingContent(qrURL: qrURL)
        case .linkFailed(let message):
            failure(message)
        default:
            intro
        }
    }

    private var intro: some View {
        ScrollView {
            VStack(spacing: 12) {
                Image(systemName: "applewatch.radiowaves.left.and.right")
                    .font(.system(size: 40))
                    .foregroundStyle(.blue)
                Text("Link SignalStrap")
                    .font(.headline)
                Text("Connect this watch to your Signal account to send and receive messages on your wrist.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button {
                    appState.beginLinking()
                } label: {
                    Label("Start Linking", systemImage: "qrcode")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .padding(.top, 4)
            }
            .padding()
        }
    }

    @ViewBuilder
    private func linkingContent(qrURL: String?) -> some View {
        ScrollView {
            VStack(spacing: 10) {
                if let qrURL {
                    QRCodeGenerator.image(from: qrURL)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 130, height: 130)
                        .background(Color.white)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    Text("Scan with your phone")
                        .font(.caption)
                        .bold()
                    Text("Signal → Settings → Linked Devices → Link New Device")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                } else {
                    ProgressView()
                        .padding(.vertical, 30)
                    Text("Preparing secure link…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Button("Cancel", role: .cancel) { appState.cancelLinking() }
                    .font(.caption)
                    .padding(.top, 4)
            }
            .padding()
        }
    }

    private func failure(_ message: String) -> some View {
        ScrollView {
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 34))
                    .foregroundStyle(.orange)
                Text("Linking Failed")
                    .font(.headline)
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("Try Again") { appState.beginLinking() }
                    .buttonStyle(.borderedProminent)
            }
            .padding()
        }
    }
}
