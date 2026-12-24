import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// How large a photo leaves this device (docs/01-deappje/07-shells.md,
/// "What every shell writes the same"): applied before the core encrypts,
/// so it sets what every member gets.
public enum UploadQuality: String, CaseIterable, Identifiable, Sendable {
    /// The longest edge at most 1600 pixels, written again as JPEG.
    case standard
    /// The longest edge at most 2560 pixels, written again as JPEG.
    case high
    /// The file as it was picked, whole.
    case original

    public var id: String { rawValue }

    /// What a device uploads at until its person says otherwise.
    public static let fallback = UploadQuality.standard

    /// The name on the settings screens.
    public var title: String {
        switch self {
        case .standard: "Standard"
        case .high: "High"
        case .original: "Original"
        }
    }

    /// What the name means, and what goes with the picture.
    public var detail: String {
        switch self {
        case .standard: "Up to 1600 pixels on the long side. The file leaves out where the picture was taken; the photo still says when."
        case .high: "Up to 2560 pixels on the long side. The file leaves out where the picture was taken; the photo still says when."
        case .original: "The file as it is, with everything the camera wrote into it: where and when the picture was taken included."
        }
    }

    /// The longest edge in pixels; nil keeps the file as picked.
    public var maxEdge: Int? {
        switch self {
        case .standard: 1600
        case .high: 2560
        case .original: nil
        }
    }

    /// The JPEG quality a picture is written again at.
    var compression: Double {
        switch self {
        case .standard: 0.8
        case .high, .original: 0.9
        }
    }
}

/// Why a picked file did not become a photo.
public enum MediaError: Error, Equatable {
    /// The bytes are no image this device reads.
    case notAnImage
    /// The image could not be written out again.
    case encoding
}

/// The client-side half of a photo (docs/01-deappje/01-architecture.md,
/// "The shells", Media): the resize to the upload quality and the
/// thumbnail, both before the core sees a byte.
public enum Media {
    /// The thumbnail's longest edge, in pixels: the one size every
    /// thumbnail is made at. A smaller picture keeps its own size.
    public static let thumbnailEdge = 320
    /// The most a thumbnail may weigh: it travels inside the photo's value.
    public static let thumbnailBudget = 64 * 1024

    /// A picked image at the upload quality, with its thumbnail. When the
    /// picture was taken is read from the picked file, before the resize
    /// drops what the camera wrote, so the photo says it at every quality
    /// (docs/01-deappje/07-shells.md, "What every shell writes the same").
    public static func prepare(_ picked: Data, quality: UploadQuality) throws -> PreparedImage {
        let takenAtMs = takenAt(picked)
        let (full, width, height) = try resized(picked, quality: quality)
        let kind = fileKind(full)
        return PreparedImage(
            full: full, width: UInt32(width), height: UInt32(height), thumbnail: try thumbnail(picked), takenAtMs: takenAtMs,
            name: "photo.\(kind.fileExtension)", mediaType: kind.mediaType
        )
    }

    /// What kind of image file some bytes are, as the system reads them:
    /// its media type and the extension such a file carries. Standard and
    /// high are always JPEG; an original is whatever was picked.
    public static func fileKind(_ file: Data) -> (mediaType: String, fileExtension: String) {
        guard let source = CGImageSourceCreateWithData(file as CFData, nil), let identifier = CGImageSourceGetType(source) as String?, let type = UTType(identifier) else {
            return ("application/octet-stream", "bin")
        }
        // The system's own extension for a JPEG is "jpeg"; every camera and
        // every other shell writes "jpg".
        let fileExtension = type.conforms(to: .jpeg) ? "jpg" : (type.preferredFilenameExtension ?? "bin")
        return (type.preferredMIMEType ?? "application/octet-stream", fileExtension)
    }

    /// The picture as it is uploaded, and its size in pixels as it is
    /// seen (its orientation applied). Original is the file as picked,
    /// untouched. Standard and high are always written again as JPEG,
    /// scaled down when larger than the quality's edge and never up: the
    /// new file holds the pixels and nothing the camera wrote beside them.
    public static func resized(_ picked: Data, quality: UploadQuality) throws -> (data: Data, width: Int, height: Int) {
        guard let source = CGImageSourceCreateWithData(picked as CFData, nil), let size = pixelSize(source) else { throw MediaError.notAnImage }
        guard let maxEdge = quality.maxEdge else {
            return (picked, size.width, size.height)
        }
        let image = try scaled(source, maxEdge: min(max(size.width, size.height), maxEdge))
        return (try jpeg(image, quality: quality.compression), image.width, image.height)
    }

    /// The grid image: the picture scaled so its longest edge is `edge`,
    /// as JPEG, never more than `budget` bytes. A picture too rich for the
    /// budget is written at a lower quality, then smaller, until it fits.
    public static func thumbnail(_ picked: Data, edge: Int = thumbnailEdge, budget: Int = thumbnailBudget) throws -> Data {
        guard let source = CGImageSourceCreateWithData(picked as CFData, nil), let size = pixelSize(source) else { throw MediaError.notAnImage }
        var target = min(edge, max(size.width, size.height))
        while true {
            let image = try scaled(source, maxEdge: target)
            for quality in [0.7, 0.5, 0.35, 0.2] {
                let data = try jpeg(image, quality: quality)
                if data.count <= budget { return data }
            }
            guard target > 16 else { throw MediaError.encoding }
            target = target * 3 / 4
        }
    }

    /// A member's or a group's picture, made the way a thumbnail is: it
    /// travels inside a value, 320 pixels on its longest edge and never
    /// more than 64 KiB.
    public static func avatar(_ picked: Data) throws -> Data {
        try thumbnail(picked)
    }

    /// An image's size in pixels as it is seen, or nil when the bytes are
    /// no image.
    public static func pixelSize(_ data: Data) -> (width: Int, height: Int)? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap(pixelSize)
    }

    private static func properties(_ source: CGImageSource) -> [CFString: Any]? {
        CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
    }

    private static func pixelSize(_ source: CGImageSource) -> (width: Int, height: Int)? {
        guard let properties = properties(source),
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int,
            width > 0, height > 0
        else { return nil }
        // Orientations 5 to 8 are the picture on its side.
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        return orientation >= 5 ? (height, width) : (width, height)
    }

    private static func scaled(_ source: CGImageSource, maxEdge: Int) throws -> CGImage {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxEdge,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { throw MediaError.notAnImage }
        return image
    }

    private static func jpeg(_ image: CGImage, quality: Double) throws -> Data {
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { throw MediaError.encoding }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw MediaError.encoding }
        return out as Data
    }

    /// When the picture says it was taken, as every shell reads it: EXIF
    /// `DateTimeOriginal`, the camera's wall clock, at the offset it wrote
    /// beside it (`OffsetTimeOriginal`) and, where it wrote none, in the
    /// phone's time zone (`timeZone`). Nil when the file does not say.
    public static func takenAt(_ picked: Data, timeZone: TimeZone = .current) -> Int64? {
        guard let source = CGImageSourceCreateWithData(picked as CFData, nil),
            let exif = properties(source)?[kCGImagePropertyExifDictionary] as? [CFString: Any],
            let text = exif[kCGImagePropertyExifDateTimeOriginal] as? String
        else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        let offset = (exif[kCGImagePropertyExifOffsetTimeOriginal] as? String).flatMap(offsetSeconds)
        formatter.timeZone = offset.flatMap { TimeZone(secondsFromGMT: $0) } ?? timeZone
        return formatter.date(from: text.trimmingCharacters(in: .whitespaces)).map { Int64(($0.timeIntervalSince1970 * 1000).rounded()) }
    }

    /// An EXIF offset (`+02:00`, `-0530`, `+01`, `Z`) in seconds east of
    /// UTC; nil for anything else, which leaves the phone's zone to stand in.
    static func offsetSeconds(_ text: String) -> Int? {
        let written = text.trimmingCharacters(in: .whitespaces)
        if written == "Z" { return 0 }
        guard let sign = written.first, sign == "+" || sign == "-" else { return nil }
        let digits = written.dropFirst().replacingOccurrences(of: ":", with: "")
        guard digits.count == 2 || digits.count == 4, digits.allSatisfy({ $0.isASCII && $0.isNumber }), let number = Int(digits) else { return nil }
        let hours = digits.count == 2 ? number : number / 100
        let minutes = digits.count == 2 ? 0 : number % 100
        guard hours <= 18, minutes < 60 else { return nil }
        let seconds = hours * 3600 + minutes * 60
        return sign == "-" ? -seconds : seconds
    }
}
