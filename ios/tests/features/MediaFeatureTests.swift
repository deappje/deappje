import CoreGraphics
import DeappjeApp
import DeappjeCore
import Foundation
import ImageIO
import TestSupport
import UniformTypeIdentifiers
import XCTest

/// A fixed image: every pixel from one linear congruential generator, so
/// every run encodes the same picture. Noise is the hardest thing a JPEG
/// can be asked to hold, which is what a byte budget should be tried on.
func fixedImage(width: Int, height: Int, orientation: Int = 1, type: UTType = .jpeg, cameraNotes: Bool = false, offset: String? = nil) -> Data {
    var pixels = [UInt8](repeating: 255, count: width * height * 4)
    var state: UInt32 = 20_261_105
    pixels.withUnsafeMutableBufferPointer { buffer in
        for i in 0..<(width * height) {
            state = state &* 1_664_525 &+ 1_013_904_223
            buffer[i * 4] = UInt8(truncatingIfNeeded: state >> 24)
            buffer[i * 4 + 1] = UInt8(truncatingIfNeeded: state >> 16)
            buffer[i * 4 + 2] = UInt8(truncatingIfNeeded: state >> 8)
        }
    }
    let provider = CGDataProvider(data: Data(pixels) as CFData)!
    let image = CGImage(
        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
    )!
    let out = NSMutableData()
    let destination = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil)!
    var properties: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.9, kCGImagePropertyOrientation: orientation]
    if cameraNotes {
        // What a camera writes beside the pixels: when, and where.
        var exif: [CFString: Any] = [kCGImagePropertyExifDateTimeOriginal: "2026:07:04 18:30:00"]
        // Newer cameras write the offset their clock was at beside it.
        if let offset {
            exif[kCGImagePropertyExifOffsetTimeOriginal] = offset
        }
        properties[kCGImagePropertyExifDictionary] = exif
        properties[kCGImagePropertyGPSDictionary] = [
            kCGImagePropertyGPSLatitude: 52.37, kCGImagePropertyGPSLatitudeRef: "N", kCGImagePropertyGPSLongitude: 4.9, kCGImagePropertyGPSLongitudeRef: "E",
        ]
    }
    CGImageDestinationAddImage(destination, image, properties as CFDictionary)
    precondition(CGImageDestinationFinalize(destination), "the fixed image encodes")
    return out as Data
}

/// What a file says beside its pixels: where it was taken, and when.
func cameraNotes(of file: Data) -> (place: Bool, time: String?) {
    guard let source = CGImageSourceCreateWithData(file as CFData, nil), let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return (false, nil) }
    let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
    return (properties[kCGImagePropertyGPSDictionary] != nil, exif?[kCGImagePropertyExifDateTimeOriginal] as? String)
}

/// Feature suite, F88 (docs/01-deappje/03-testing.md): what happens
/// between the platform's picker and the core. The picker itself is the
/// platform's and is not driven; the resize and the thumbnail budget are
/// tried on a fixed image.
@MainActor
final class MediaFeatureTests: XCTestCase {
    private let world = World(seed: 18)

    private func isJpeg(_ data: Data) -> Bool {
        data.prefix(3) == Data([0xFF, 0xD8, 0xFF])
    }

    func testF88ResizeToTheUploadQuality() throws {
        let picked = fixedImage(width: 3000, height: 2000)
        XCTAssertEqual(Media.pixelSize(picked)?.width, 3000)
        XCTAssertEqual(UploadQuality.fallback, .standard)
        XCTAssertEqual(UploadQuality.allCases.map(\.maxEdge), [1600, 2560, nil])

        // Standard: the long edge comes down to 1600, the shape is kept.
        let standard = try Media.resized(picked, quality: .standard)
        XCTAssertEqual([standard.width, standard.height], [1600, 1067])
        XCTAssertEqual(Media.pixelSize(standard.data)?.width, 1600)
        XCTAssertEqual(Media.pixelSize(standard.data)?.height, 1067)
        XCTAssertTrue(isJpeg(standard.data))
        XCTAssertLessThan(standard.data.count, picked.count)
        // High: 2560.
        let high = try Media.resized(picked, quality: .high)
        XCTAssertEqual([high.width, high.height], [2560, 1707])
        XCTAssertEqual(Media.pixelSize(high.data)?.width, 2560)
        XCTAssertLessThan(standard.data.count, high.data.count)
        // Original: the file as picked, whole.
        let original = try Media.resized(picked, quality: .original)
        XCTAssertEqual(original.data, picked)
        XCTAssertEqual([original.width, original.height], [3000, 2000])

        // Standard and high are always written again as JPEG, also when the
        // picture is already within bounds; it is never scaled up.
        let small = fixedImage(width: 800, height: 600)
        for quality in [UploadQuality.standard, .high] {
            let again = try Media.resized(small, quality: quality)
            XCTAssertNotEqual(again.data, small, "\(quality)")
            XCTAssertTrue(isJpeg(again.data))
            XCTAssertEqual([again.width, again.height], [800, 600])
            XCTAssertEqual(Media.pixelSize(again.data)?.width, 800)
        }
        let png = fixedImage(width: 64, height: 48, type: .png)
        let fromPng = try Media.resized(png, quality: .high)
        XCTAssertTrue(isJpeg(fromPng.data))
        XCTAssertEqual([fromPng.width, fromPng.height], [64, 48])
        // Original keeps whatever the file is.
        XCTAssertEqual(try Media.resized(png, quality: .original).data, png)
        let tiff = fixedImage(width: 640, height: 480, type: .tiff)
        XCTAssertEqual(try Media.resized(tiff, quality: .original).data, tiff)
        XCTAssertTrue(isJpeg(try Media.resized(tiff, quality: .standard).data))

        // Written again, a picture loses what the camera wrote into the
        // file: where and when it was taken. The original keeps it. When
        // it was taken is read before the resize, so the photo says it at
        // every quality, as every shell writes it.
        let fromCamera = fixedImage(width: 800, height: 600, cameraNotes: true)
        XCTAssertTrue(cameraNotes(of: fromCamera).place)
        XCTAssertEqual(cameraNotes(of: fromCamera).time, "2026:07:04 18:30:00")
        // No offset in the file: the camera's wall clock in the phone's zone.
        var local = Calendar(identifier: .gregorian)
        local.timeZone = .current
        let wallClock = try XCTUnwrap(local.date(from: DateComponents(year: 2026, month: 7, day: 4, hour: 18, minute: 30)))
        let inThisZone = Int64(wallClock.timeIntervalSince1970 * 1000)
        for quality in [UploadQuality.standard, .high] {
            let stripped = try Media.prepare(fromCamera, quality: quality)
            XCTAssertFalse(cameraNotes(of: stripped.full).place, "\(quality)")
            XCTAssertNil(cameraNotes(of: stripped.full).time, "\(quality)")
            XCTAssertEqual(stripped.takenAtMs, inThisZone, "\(quality)")
            XCTAssertFalse(cameraNotes(of: stripped.thumbnail).place)
            XCTAssertNil(cameraNotes(of: stripped.thumbnail).time)
        }
        let whole = try Media.prepare(fromCamera, quality: .original)
        XCTAssertEqual(whole.full, fromCamera)
        XCTAssertEqual(whole.takenAtMs, inThisZone)
        XCTAssertFalse(cameraNotes(of: whole.thumbnail).place, "the thumbnail is always made anew")
        // The phone's zone is what stands in: elsewhere, another instant.
        XCTAssertEqual(Media.takenAt(fromCamera, timeZone: TimeZone(identifier: "UTC")!), 1_783_189_800_000)
        XCTAssertEqual(Media.takenAt(fromCamera, timeZone: TimeZone(identifier: "America/New_York")!), 1_783_189_800_000 + 4 * 3_600_000)
        // An offset in the file wins over the phone's zone, at every quality.
        let withOffset = fixedImage(width: 800, height: 600, cameraNotes: true, offset: "+02:00")
        for quality in [UploadQuality.standard, .high, .original] {
            XCTAssertEqual(try Media.prepare(withOffset, quality: quality).takenAtMs, 1_783_189_800_000 - 2 * 3_600_000, "\(quality)")
        }
        XCTAssertEqual(Media.takenAt(withOffset, timeZone: TimeZone(identifier: "America/New_York")!), 1_783_189_800_000 - 2 * 3_600_000)
        let behind = fixedImage(width: 80, height: 60, cameraNotes: true, offset: "-05:30")
        XCTAssertEqual(Media.takenAt(behind), 1_783_189_800_000 + 5 * 3_600_000 + 30 * 60_000)
        // An offset that is none leaves the phone's zone to stand in.
        let garbled = fixedImage(width: 80, height: 60, cameraNotes: true, offset: "two hours")
        XCTAssertEqual(Media.takenAt(garbled, timeZone: TimeZone(identifier: "UTC")!), 1_783_189_800_000)
        XCTAssertTrue(UploadQuality.original.detail.contains("where and when"), "the setting says so")
        XCTAssertTrue(UploadQuality.standard.detail.contains("leaves out where the picture was taken"))

        // A picture taken with the phone on its side (EXIF orientation 6)
        // comes out upright: tall, the orientation applied to the pixels.
        let sideways = fixedImage(width: 3000, height: 2000, orientation: 6)
        XCTAssertEqual(Media.pixelSize(sideways)?.width, 2000)
        let upright = try Media.resized(sideways, quality: .standard)
        XCTAssertEqual([upright.width, upright.height], [1067, 1600])
        XCTAssertEqual(Media.pixelSize(upright.data)?.height, 1600)

        // What is no picture is refused.
        XCTAssertThrowsError(try Media.resized(Data("not a picture".utf8), quality: .standard)) { error in
            XCTAssertEqual(error as? MediaError, .notAnImage)
        }
        XCTAssertThrowsError(try Media.prepare(Data(), quality: .high))

        // The file says what it is called and what kind it is, for the
        // reference the core keeps of it: JPEG when it was written again,
        // what was picked when it was not.
        let named = try Media.prepare(png, quality: .standard)
        XCTAssertEqual([named.name, named.mediaType], ["photo.jpg", "image/jpeg"])
        let kept = try Media.prepare(png, quality: .original)
        XCTAssertEqual([kept.name, kept.mediaType], ["photo.png", "image/png"])

        // An avatar is made the way a thumbnail is.
        let avatar = try Media.avatar(picked)
        XCTAssertEqual(Media.pixelSize(avatar)?.width, Media.thumbnailEdge)
        XCTAssertLessThanOrEqual(avatar.count, Media.thumbnailBudget)
    }

    func testF88ThumbnailBudget() throws {
        XCTAssertEqual(Media.thumbnailBudget, 64 * 1024)
        // The fixed size: the long edge is 320 whatever was picked.
        for (width, height) in [(3000, 2000), (2000, 3000), (800, 600)] {
            let thumbnail = try Media.thumbnail(fixedImage(width: width, height: height))
            let size = try XCTUnwrap(Media.pixelSize(thumbnail))
            XCTAssertEqual(max(size.width, size.height), Media.thumbnailEdge, "\(width)x\(height)")
            XCTAssertEqual(min(size.width, size.height), 213 + (height == 600 ? 27 : 0), "\(width)x\(height)")
            XCTAssertLessThanOrEqual(thumbnail.count, Media.thumbnailBudget, "\(width)x\(height)")
            XCTAssertTrue(isJpeg(thumbnail))
        }
        // A smaller picture keeps its size.
        let tiny = try Media.thumbnail(fixedImage(width: 100, height: 80))
        XCTAssertEqual(Media.pixelSize(tiny)?.width, 100)
        // The budget holds for a picture too rich for it. Noise that is
        // already 320 pixels wide is not smoothed by the scaling: at the
        // first quality it only just fits 64 KiB. Under a tighter budget
        // it is written at a lower quality, then smaller, until it fits,
        // and it is still a picture.
        let picked = fixedImage(width: 3000, height: 2000)
        let noise = fixedImage(width: 320, height: 213)
        let roomy = try Media.thumbnail(noise)
        XCTAssertLessThanOrEqual(roomy.count, Media.thumbnailBudget)
        XCTAssertGreaterThan(roomy.count, 48 * 1024, "the fixed image is one the budget has to work for")
        XCTAssertEqual(Media.pixelSize(roomy)?.width, 320)
        var widths: [Int] = []
        for budget in [48, 32, 16, 8, 4, 2].map({ $0 * 1024 }) {
            let fitted = try Media.thumbnail(noise, budget: budget)
            XCTAssertLessThanOrEqual(fitted.count, budget, "\(budget)")
            XCTAssertTrue(isJpeg(fitted))
            widths.append(try XCTUnwrap(Media.pixelSize(fitted)).width)
        }
        XCTAssertEqual(widths.first, 320, "a lower quality is tried before a smaller size")
        XCTAssertEqual(widths, widths.sorted(by: >), "a tighter budget never makes a larger picture: \(widths)")
        XCTAssertLessThan(try XCTUnwrap(widths.last), 320)
        XCTAssertGreaterThan(try XCTUnwrap(widths.last), 0)

        // The whole step: the full size at the quality, the thumbnail
        // within the budget, the size the photo's value will carry.
        let prepared = try Media.prepare(picked, quality: .standard)
        XCTAssertEqual([prepared.width, prepared.height], [1600, 1067])
        XCTAssertEqual(Media.pixelSize(prepared.full)?.width, 1600)
        XCTAssertLessThanOrEqual(prepared.thumbnail.count, 64 * 1024)
        XCTAssertEqual(Media.pixelSize(prepared.thumbnail)?.width, 320)
        XCTAssertNil(prepared.takenAtMs, "the fixed image carries no date")
    }

    func testF88PickedImageBecomesAPhoto() async throws {
        let (userA, userB, _) = world.users()
        let a = try await world.phone(userA)
        let b = try await world.phone(userB)
        let g = try await newGroup(a, "Pictures")
        try await addMember(a, b, g)
        // This device uploads at the original size; for this group its
        // person chose Standard.
        let preferences = Preferences()
        XCTAssertEqual(preferences.uploadQuality, .standard, "what a device uploads at until its person says otherwise")
        preferences.uploadQuality = .original
        preferences.setGroupUploadQuality(.standard, for: g)
        let timelineA = TimelineModel(context: GroupContext(core: a.core, groupId: g, userId: userA, preferences: preferences))
        let timelineB = TimelineModel(context: context(b, g))
        XCTAssertEqual(timelineA.context.uploadQuality, .standard)

        // What the picker hands over: the file's bytes.
        let picked = fixedImage(width: 3000, height: 2000)
        let prepared = try await timelineA.prepare(picked)
        let p = try await timelineA.post("", photos: [prepared])

        // The photo: its thumbnail in the value, at most 64 KiB, at the
        // fixed size; its size the resized one.
        let photo = try XCTUnwrap(timelineA.photos(of: p).first)
        let fields = try XCTUnwrap(photo.body.photo)
        XCTAssertLessThanOrEqual(fields.thumbnail.count, 64 * 1024)
        XCTAssertEqual(Media.pixelSize(fields.thumbnail)?.width, 320)
        XCTAssertEqual([fields.width, fields.height], [1600, 1067])
        XCTAssertEqual(fields.full?.slot, "full")
        XCTAssertEqual(photo.pending, false)
        XCTAssertTrue(world.server.hasBlob(key: "g/\(g)/o/\(photo.id)/full"))

        // The `full` slot holds the image resized to the upload quality:
        // the other phone downloads it through the core and it is that picture.
        await timelineB.settle()
        let seen = try XCTUnwrap(timelineB.photos(of: p).first)
        XCTAssertEqual(seen.body.photo?.thumbnail, fields.thumbnail)
        let downloaded = try await timelineB.fullImage(of: seen.id)
        let full = try XCTUnwrap(downloaded)
        XCTAssertEqual(full, prepared.full)
        XCTAssertEqual(Media.pixelSize(full)?.width, 1600)
        XCTAssertEqual(Media.pixelSize(full)?.height, 1067)
        XCTAssertLessThan(full.count, picked.count)

        // Without the group's own choice the device's holds: the original.
        preferences.setGroupUploadQuality(nil, for: g)
        XCTAssertEqual(timelineA.context.uploadQuality, .original)
        let untouched = try await timelineA.prepare(picked)
        XCTAssertEqual(untouched.full, picked)
        XCTAssertEqual([untouched.width, untouched.height], [3000, 2000])

        // What is no picture never reaches the core, and the screen says so.
        do {
            _ = try await timelineA.prepare(Data("not a picture".utf8))
            XCTFail("a text file became a picture")
        } catch {
            XCTAssertEqual(error as? MediaError, .notAnImage)
        }
        XCTAssertEqual(timelineA.lastError, "That file is not a picture this phone can read.")
        XCTAssertEqual(timelineA.snapshot.all(.photo).count, 1)
    }
}
