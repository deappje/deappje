import Foundation

/// A picked image as the core gets it: the bytes for the `full` slot,
/// already at the upload quality, and the thumbnail that travels inside
/// the photo's value (docs/01-deappje/06-object-types.md, type 11).
public struct PreparedImage: Equatable, Sendable {
    /// What is uploaded: the image at the upload quality.
    public let full: Data
    /// The size of `full`, in pixels.
    public let width: UInt32
    public let height: UInt32
    /// The grid image: a fixed size, at most 64 KiB.
    public let thumbnail: Data
    /// When the picture was taken, if the image says.
    public let takenAtMs: Int64?

    public init(full: Data, width: UInt32, height: UInt32, thumbnail: Data, takenAtMs: Int64?) {
        self.full = full
        self.width = width
        self.height = height
        self.thumbnail = thumbnail
        self.takenAtMs = takenAtMs
    }
}
