import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import UIKit

nonisolated enum QRCodeGenerator {
    private static let sharedContext = CIContext(options: [.useSoftwareRenderer: false])

    /// Generates a crisp, pixel-aligned QR code `UIImage` with no interpolation blur.
    static func generate(from content: String, scale: CGFloat = 12) -> UIImage? {
        guard !content.isEmpty else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(content.utf8)
        filter.correctionLevel = "M"

        guard let outputImage = filter.outputImage else { return nil }
        let transformed = outputImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cgImage = sharedContext.createCGImage(transformed, from: transformed.extent) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }
}
