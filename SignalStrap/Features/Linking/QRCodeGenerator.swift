import SwiftUI
import QRCodeGenerator

/// Renders a string as a QR code for the watch to display during linking.
///
/// watchOS has **no CoreImage**, so we can't use `CIFilter.qrCodeGenerator`.
/// Instead the pure-Swift `QRCodeGenerator` package produces the module matrix,
/// and SwiftUI's `Canvas` draws each dark module as a filled square. A
/// quiet-zone border is included so a phone camera can lock onto the code.
struct QRCodeView: View {
    let string: String
    var quietZone: Int = 2

    var body: some View {
        if let qr = try? QRCode.encode(text: string, ecl: .medium) {
            Canvas { context, size in
                let count = qr.size
                let total = count + quietZone * 2
                let cell = min(size.width, size.height) / CGFloat(total)

                // White field (includes the quiet zone).
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.white))

                for y in 0 ..< count {
                    for x in 0 ..< count where qr.getModule(x: x, y: y) {
                        let rect = CGRect(
                            x: (CGFloat(x) + CGFloat(quietZone)) * cell,
                            y: (CGFloat(y) + CGFloat(quietZone)) * cell,
                            width: cell, height: cell)
                        context.fill(Path(rect), with: .color(.black))
                    }
                }
            }
        } else {
            Image(systemName: "xmark.octagon")
                .font(.largeTitle)
                .foregroundStyle(.red)
        }
    }
}
