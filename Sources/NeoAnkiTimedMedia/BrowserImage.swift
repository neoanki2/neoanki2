import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum BrowserImageError: Error, Equatable, Sendable {
    case unreadable
    case cropOutside
    case encoder
}

/// A video frame a browser captured, made into the still the library stores: cut to the video
/// when the browser could only capture the whole tab, no wider or taller than 1280 pixels, and
/// written as JPEG.
public enum BrowserImage {
    /// Large enough to read on-screen text in a frame, small enough to sync quickly.
    public static let maximumDimension = 1_280
    static let quality = 0.8

    /// `crop` is in the image's pixels, from its top left.
    public static func jpeg(from data: Data, crop: CGRect? = nil) throws(BrowserImageError) -> Data {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              var image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw .unreadable }
        if let crop {
            let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            let clipped = crop.integral.intersection(bounds)
            guard !clipped.isNull, clipped.width >= 16, clipped.height >= 16,
                  let cropped = image.cropping(to: clipped) else { throw .cropOutside }
            image = cropped
        }
        let scale = min(1, Double(maximumDimension) / Double(max(image.width, image.height)))
        if scale < 1 {
            let width = max(1, Int((Double(image.width) * scale).rounded()))
            let height = max(1, Int((Double(image.height) * scale).rounded()))
            guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw .encoder }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            guard let scaled = context.makeImage() else { throw .encoder }
            image = scaled
        }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw .encoder }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw .encoder }
        return output as Data
    }

    /// `x,y,width,height` in pixels, as the `NeoAnki-Media-Crop` header gives it.
    public static func crop(_ header: String) -> CGRect? {
        let values = header.split(separator: ",").map { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard values.count == 4, let x = values[0], let y = values[1], let width = values[2], let height = values[3],
              [x, y, width, height].allSatisfy(\.isFinite), x >= 0, y >= 0, width > 0, height > 0 else { return nil }
        return CGRect(x: x, y: y, width: width, height: height)
    }
}
