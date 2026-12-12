import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import NeoAnkiTimedMedia

final class BrowserImageTests: XCTestCase {
    /// A PNG whose left half is red and right half blue.
    private func png(width: Int, height: Int) throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        context.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
        let output = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return output as Data
    }

    private func decoded(_ data: Data) throws -> CGImage {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        XCTAssertEqual(CGImageSourceGetType(source) as String?, UTType.jpeg.identifier)
        return try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    private func redness(_ image: CGImage, x: Int, y: Int) throws -> (red: UInt8, blue: UInt8) {
        let context = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
        let pixel = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        return (pixel[0], pixel[2])
    }

    func testLargeFramesAreScaledToJPEG() throws {
        let image = try decoded(try BrowserImage.jpeg(from: try png(width: 2_560, height: 1_440)))
        XCTAssertEqual(image.width, 1_280)
        XCTAssertEqual(image.height, 720)
    }

    func testSmallFramesKeepTheirSize() throws {
        let image = try decoded(try BrowserImage.jpeg(from: try png(width: 320, height: 180)))
        XCTAssertEqual(image.width, 320)
        XCTAssertEqual(image.height, 180)
    }

    func testATabCaptureIsCutToTheVideo() throws {
        // The right, blue half of a 400×200 tab, from its top left.
        let image = try decoded(try BrowserImage.jpeg(from: try png(width: 400, height: 200),
                                                      crop: CGRect(x: 200, y: 20, width: 200, height: 100)))
        XCTAssertEqual(image.width, 200)
        XCTAssertEqual(image.height, 100)
        let pixel = try redness(image, x: 100, y: 50)
        XCTAssertGreaterThan(pixel.blue, 200)
        XCTAssertLessThan(pixel.red, 60)
    }

    func testCropsOutsideTheImageOrUnreadableBytesAreRefused() throws {
        XCTAssertThrowsError(try BrowserImage.jpeg(from: try png(width: 100, height: 100), crop: CGRect(x: 200, y: 0, width: 50, height: 50))) {
            XCTAssertEqual($0 as? BrowserImageError, .cropOutside)
        }
        XCTAssertThrowsError(try BrowserImage.jpeg(from: Data("nope".utf8))) {
            XCTAssertEqual($0 as? BrowserImageError, .unreadable)
        }
    }

    func testCropHeader() {
        XCTAssertEqual(BrowserImage.crop("10, 20, 300.5, 40"), CGRect(x: 10, y: 20, width: 300.5, height: 40))
        XCTAssertNil(BrowserImage.crop("10,20,0,40"))
        XCTAssertNil(BrowserImage.crop("-1,0,10,10"))
        XCTAssertNil(BrowserImage.crop("1,2,3"))
    }
}
