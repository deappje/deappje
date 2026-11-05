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
func fixedImage(width: Int, height: Int, orientation: Int = 1, type: UTType = .jpeg) -> Data {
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
    let properties: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.9, kCGImagePropertyOrientation: orientation]
    CGImageDestinationAddImage(destination, image, properties as CFDictionary)
    precondition(CGImageDestinationFinalize(destination), "the fixed image encodes")
    return out as Data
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
        // Original size: the picked bytes, untouched.
        let original = try Media.resized(picked, quality: .original)
        XCTAssertEqual(original.data, picked)
        XCTAssertEqual([original.width, original.height], [3000, 2000])

        // A picture already within the bounds is never scaled up, and a
        // JPEG or PNG among them goes as it was picked.
        let small = fixedImage(width: 800, height: 600)
        let kept = try Media.resized(small, quality: .standard)
        XCTAssertEqual(kept.data, small)
        XCTAssertEqual([kept.width, kept.height], [800, 600])
        let png = fixedImage(width: 64, height: 48, type: .png)
        XCTAssertEqual(try Media.resized(png, quality: .high).data, png)
        // Anything else is written as JPEG, which every shell shows.
        let tiff = fixedImage(width: 640, height: 480, type: .tiff)
        let portable = try Media.resized(tiff, quality: .original)
        XCTAssertTrue(isJpeg(portable.data))
        XCTAssertEqual([portable.width, portable.height], [640, 480])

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
        XCTAssertEqual(preferences.uploadQuality, .high, "what a device uploads at until its person says otherwise")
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
