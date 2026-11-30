import SwiftUI
import CoreImage.CIFilterBuiltins

/// Renders a string to a crisp QR code `Image` sized for the watch screen. The
/// watch *displays* this code; the user's phone scans it to authorize the link.
enum QRCodeGenerator {
    private static let context = CIContext()
    private static let filter = CIFilter.qrCodeGenerator()

    static func image(from string: String, scale: CGFloat = 10) -> Image {
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else {
            return Image(systemName: "xmark.circle")
        }
        let transformed = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cgImage = context.createCGImage(transformed, from: transformed.extent) else {
            return Image(systemName: "xmark.circle")
        }
        return Image(decorative: cgImage, scale: 1)
            .interpolation(.none)
    }
}
