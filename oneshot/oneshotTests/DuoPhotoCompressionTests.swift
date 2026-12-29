import XCTest
import UIKit
@testable import oneshot

@MainActor
final class DuoPhotoCompressionTests: XCTestCase {

    // MARK: Fixtures

    /// Solid-colour image with an exact pixel size and UIImage scale.
    private func solidImage(pixelWidth: Int, pixelHeight: Int, scale: CGFloat) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let cg = UIGraphicsImageRenderer(size: CGSize(width: pixelWidth, height: pixelHeight), format: format)
            .image { ctx in
                UIColor.systemTeal.setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
            }.cgImage!
        return UIImage(cgImage: cg, scale: scale, orientation: .up)
    }

    /// Random-noise image: incompressible, so JPEG at full size is far over 1 MB.
    private func noiseImage(pixelWidth: Int, pixelHeight: Int, scale: CGFloat) -> UIImage {
        let bytesPerRow = pixelWidth * 4
        var bytes = [UInt8](repeating: 0, count: bytesPerRow * pixelHeight)
        var rng = SystemRandomNumberGenerator()
        bytes.withUnsafeMutableBytes { raw in
            let words = raw.bindMemory(to: UInt64.self)
            for i in 0..<words.count { words[i] = rng.next() }
        }
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        let cg = CGImage(
            width: pixelWidth, height: pixelHeight,
            bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )!
        return UIImage(cgImage: cg, scale: scale, orientation: .up)
    }

    private func pixelSize(_ image: UIImage) -> CGSize {
        if let cg = image.cgImage { return CGSize(width: cg.width, height: cg.height) }
        return CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
    }

    // MARK: Constants

    func testLimits() {
        XCTAssertEqual(DuoPhotoService.maxBytes, 1_048_576)
        XCTAssertEqual(DuoPhotoService.maxDimension, 2048)
        XCTAssertEqual(DuoPhotoService.maxPhotos, 6)
    }

    // MARK: resize

    func testResizeLargeImageAtScale1() {
        let image = solidImage(pixelWidth: 4032, pixelHeight: 3024, scale: 1)
        let out = DuoPhotoService.resize(image, maxDimension: 2048)
        XCTAssertEqual(out.scale, 1)
        XCTAssertEqual(pixelSize(out), CGSize(width: 2048, height: 1536))
    }

    func testResizeLargeImageAtScale3UsesPixelsNotPoints() {
        // 1344x1008 pt @3x = 4032x3024 px. Must land at 2048 px, not 2048 pt (= 6144 px).
        let image = solidImage(pixelWidth: 4032, pixelHeight: 3024, scale: 3)
        XCTAssertEqual(image.size, CGSize(width: 1344, height: 1008))
        let out = DuoPhotoService.resize(image, maxDimension: 2048)
        XCTAssertEqual(out.scale, 1)
        XCTAssertEqual(pixelSize(out), CGSize(width: 2048, height: 1536))
    }

    func testResizePortrait() {
        let image = solidImage(pixelWidth: 3024, pixelHeight: 4032, scale: 1)
        let out = DuoPhotoService.resize(image, maxDimension: 2048)
        XCTAssertEqual(pixelSize(out), CGSize(width: 1536, height: 2048))
    }

    func testSmallImageAtScale1IsReturnedUntouched() {
        let image = solidImage(pixelWidth: 800, pixelHeight: 600, scale: 1)
        let out = DuoPhotoService.resize(image, maxDimension: 2048)
        XCTAssertTrue(out === image)
    }

    func testSmallImageAtScale3IsNotUpscaled() {
        // 400x300 pt @3x = 1200x900 px — under the cap; re-rendered at 1x, same pixels.
        let image = solidImage(pixelWidth: 1200, pixelHeight: 900, scale: 3)
        let out = DuoPhotoService.resize(image, maxDimension: 2048)
        XCTAssertEqual(out.scale, 1)
        XCTAssertEqual(pixelSize(out), CGSize(width: 1200, height: 900))
    }

    // MARK: compressedJPEG

    func testCompressedJPEGOfLargeNoisyPhotoFitsLimits() throws {
        for scale: CGFloat in [1, 3] {
            let image = noiseImage(pixelWidth: 4032, pixelHeight: 3024, scale: scale)
            let data = try DuoPhotoService.compressedJPEG(image)
            XCTAssertLessThanOrEqual(data.count, DuoPhotoService.maxBytes, "scale \(scale)")
            let decoded = try XCTUnwrap(UIImage(data: data))
            let px = pixelSize(decoded)
            XCTAssertLessThanOrEqual(max(px.width, px.height), DuoPhotoService.maxDimension, "scale \(scale)")
            XCTAssertEqual(px.width / px.height, 4.0 / 3.0, accuracy: 0.01, "aspect preserved")
        }
    }

    func testCompressedJPEGOfSimpleLargePhotoKeepsMaxDimension() throws {
        let image = solidImage(pixelWidth: 4032, pixelHeight: 3024, scale: 3)
        let data = try DuoPhotoService.compressedJPEG(image)
        XCTAssertLessThanOrEqual(data.count, DuoPhotoService.maxBytes)
        let px = pixelSize(try XCTUnwrap(UIImage(data: data)))
        XCTAssertEqual(px, CGSize(width: 2048, height: 1536), "compressible image shouldn't shrink below the cap")
    }

    func testCompressedJPEGOfSmallPhotoIsNotUpscaled() throws {
        let image = solidImage(pixelWidth: 640, pixelHeight: 480, scale: 1)
        let data = try DuoPhotoService.compressedJPEG(image)
        let px = pixelSize(try XCTUnwrap(UIImage(data: data)))
        XCTAssertEqual(px, CGSize(width: 640, height: 480))
    }
}
