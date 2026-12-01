import SwiftUI
import UIKit

/// Full-screen image viewer with pinch-to-zoom and pan, plus Digital Crown zoom —
/// the natural way to inspect a received photo on the watch.
struct ImageViewerView: View {
    let filename: String
    @Environment(\.dismiss) private var dismiss

    @State private var zoom: CGFloat = 1
    @State private var crownZoom: Double = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()

            if let data = MediaCache.data(for: filename), let uiImage = UIImage(data: data) {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFit()
                    .scaleEffect(zoom)
                    .offset(offset)
                    .gesture(magnification)
                    .gesture(drag)
                    .focusable()
                    .digitalCrownRotation($crownZoom, from: 1, through: 4, by: 0.1,
                                          sensitivity: .medium)
                    .onChange(of: crownZoom) { _, newValue in
                        zoom = CGFloat(newValue)
                    }
            } else {
                ProgressView().tint(.white)
            }

            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.white.opacity(0.8))
            }
            .buttonStyle(.plain)
            .padding(6)
        }
        .onTapGesture(count: 2) { resetZoom() }
    }

    private var magnification: some Gesture {
        MagnificationGesture()
            .onChanged { value in zoom = max(1, min(value * crownZoom, 5)) }
            .onEnded { _ in crownZoom = Double(zoom) }
    }

    private var drag: some Gesture {
        DragGesture()
            .onChanged { value in
                offset = CGSize(width: lastOffset.width + value.translation.width,
                                height: lastOffset.height + value.translation.height)
            }
            .onEnded { _ in lastOffset = offset }
    }

    private func resetZoom() {
        withAnimation {
            zoom = 1; crownZoom = 1; offset = .zero; lastOffset = .zero
        }
    }
}
