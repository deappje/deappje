import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// How large a photo leaves this device (docs/01-deappje/00-scope.md,
/// "Upload quality per device (and per group)"): applied before the core
/// encrypts, so it sets what every member gets.
public enum UploadQuality: String, CaseIterable, Identifiable, Sendable {
    /// The longest edge at most 1600 pixels.
    case standard
    /// The longest edge at most 2560 pixels.
    case high
    /// The picture's own size.
    case original

    public var id: String { rawValue }

    /// What a device uploads at until its person says otherwise.
    public static let fallback = UploadQuality.high

    /// The name on the settings screens.
    public var title: String {
        switch self {
        case .standard: "Standard"
        case .high: "High"
        case .original: "Original size"
        }
    }

    /// What the name means.
    public var detail: String {
        switch self {
        case .standard: "Up to 1600 pixels on the long side. Smaller and faster."
        case .high: "Up to 2560 pixels on the long side."
        case .original: "The picture at its own size. Largest."
        }
    }

    /// The longest edge in pixels; nil keeps the picture's own.
    public var maxEdge: Int? {
        switch self {
        case .standard: 1600
        case .high: 2560
        case .original: nil
        }
    }

    /// The JPEG quality a resize is written at.
    var compression: Double {
        switch self {
        case .standard: 0.8
        case .high: 0.9
        case .original: 0.95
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

    /// A picked image at the upload quality, with its thumbnail.
    public static func prepare(_ picked: Data, quality: UploadQuality) throws -> PreparedImage {
        let (full, width, height) = try resized(picked, quality: quality)
        return PreparedImage(full: full, width: UInt32(width), height: UInt32(height), thumbnail: try thumbnail(picked), takenAtMs: takenAt(picked))
    }

    /// The picture as it is uploaded, and its size in pixels as it is
    /// seen (its orientation applied). A JPEG or PNG already within the
    /// quality's bounds goes as it was picked, untouched; anything else is
    /// scaled down to fit and written as JPEG, which every shell shows.
    public static func resized(_ picked: Data, quality: UploadQuality) throws -> (data: Data, width: Int, height: Int) {
        guard let source = CGImageSourceCreateWithData(picked as CFData, nil), let size = pixelSize(source) else { throw MediaError.notAnImage }
        let longest = max(size.width, size.height)
        let fits = quality.maxEdge.map { longest <= $0 } ?? true
        if fits, isPortable(source) {
            return (picked, size.width, size.height)
        }
        let image = try scaled(source, maxEdge: min(longest, quality.maxEdge ?? longest))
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

    /// A member's or a group's picture: like a thumbnail, it travels
    /// inside a value and may not weigh more than 64 KiB; its longest edge
    /// is 256 pixels.
    public static func avatar(_ picked: Data) throws -> Data {
        try thumbnail(picked, edge: 256, budget: thumbnailBudget)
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

    /// JPEG and PNG are shown by every shell; a HEIC from the library is not.
    private static func isPortable(_ source: CGImageSource) -> Bool {
        guard let type = CGImageSourceGetType(source) as String? else { return false }
        return type == UTType.jpeg.identifier || type == UTType.png.identifier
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

    /// When the picture says it was taken (EXIF `DateTimeOriginal`, read as
    /// the device's time zone, which is what a camera writes).
    private static func takenAt(_ picked: Data) -> Int64? {
        guard let source = CGImageSourceCreateWithData(picked as CFData, nil),
            let exif = properties(source)?[kCGImagePropertyExifDictionary] as? [CFString: Any],
            let text = exif[kCGImagePropertyExifDateTimeOriginal] as? String
        else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return formatter.date(from: text).map { Int64($0.timeIntervalSince1970 * 1000) }
    }
}
