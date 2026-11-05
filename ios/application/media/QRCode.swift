import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

/// A text as a QR code, drawn by CoreImage's generator. What the text is
/// is the caller's: an invite link as the core made it, a device's code as
/// the core gives it.
public enum QRCode {
    /// The code as an image, each module `scale` pixels wide, with the
    /// quiet zone the generator draws around it.
    public static func image(for text: String, scale: CGFloat = 8) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let modules = filter.outputImage else { return nil }
        // Nearest neighbour: a module stays a sharp square at any size.
        let scaled = modules.samplingNearest().transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        return CIContext().createCGImage(scaled, from: scaled.extent)
    }
}
