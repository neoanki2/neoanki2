import Foundation
import ImageIO
import NeoAnkiCore
import SwiftUI

#if canImport(AppKit)
import AppKit
public typealias PlatformImage = NSImage
#elseif canImport(UIKit)
import UIKit
public typealias PlatformImage = UIImage
#endif

public extension Image {
    /// A SwiftUI image for the platform's native image type.
    init(platformImage: PlatformImage) {
        #if canImport(AppKit)
        self.init(nsImage: platformImage)
        #else
        self.init(uiImage: platformImage)
        #endif
    }
}

/// Decodes study and editor images away from the render path. Still images
/// are downsampled to the requested pixel size; animated GIFs keep every frame.
@MainActor
public final class MediaImageLoader {
    public static let shared = MediaImageLoader()

    private let cache: NSCache<NSString, PlatformImage>

    public init(cache: NSCache<NSString, PlatformImage> = NSCache()) {
        self.cache = cache
        cache.countLimit = 32
        cache.totalCostLimit = 96 * 1_024 * 1_024
    }

    public func image(for url: URL, kind: MediaKind, maxPixelSize: Int) async -> PlatformImage? {
        let key = "\(url.path)|\(kind.rawValue)|\(maxPixelSize)" as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }

        let payload = await Task.detached(priority: .userInitiated) {
            Self.loadPayload(from: url, kind: kind, maxPixelSize: maxPixelSize)
        }.value
        guard let payload, let image = payload.image else { return nil }
        cache.setObject(image, forKey: key, cost: payload.cost)
        return image
    }

    nonisolated private static func loadPayload(
        from url: URL,
        kind: MediaKind,
        maxPixelSize: Int
    ) -> LoadedImagePayload? {
        if kind == .gif {
            guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]) else { return nil }
            return .animated(data)
        }

        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return .thumbnail(image)
    }
}

private enum LoadedImagePayload: @unchecked Sendable {
    case thumbnail(CGImage)
    case animated(Data)

    var cost: Int {
        switch self {
        case let .thumbnail(image): image.bytesPerRow * image.height
        case let .animated(data): data.count
        }
    }

    @MainActor var image: PlatformImage? {
        switch self {
        case let .thumbnail(cgImage):
            #if canImport(AppKit)
            return NSImage(cgImage: cgImage, size: .zero)
            #else
            return UIImage(cgImage: cgImage)
            #endif
        case let .animated(data):
            #if canImport(AppKit)
            return NSImage(data: data)
            #else
            return AnimatedImageDecoding.animatedImage(from: data)
            #endif
        }
    }
}

#if canImport(UIKit) && !canImport(AppKit)
/// UIKit does not animate GIF data on its own, so frames and their delays are
/// read with ImageIO and assembled into an animated `UIImage`.
enum AnimatedImageDecoding {
    static func animatedImage(from data: Data) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return UIImage(data: data) }
        let count = CGImageSourceGetCount(source)
        guard count > 1 else { return UIImage(data: data) }
        var frames: [UIImage] = []
        var duration: Double = 0
        for index in 0..<count {
            guard let frame = CGImageSourceCreateImageAtIndex(source, index, nil) else { continue }
            frames.append(UIImage(cgImage: frame))
            duration += frameDelay(source: source, index: index)
        }
        return frames.isEmpty ? UIImage(data: data) : UIImage.animatedImage(with: frames, duration: duration)
    }

    private static func frameDelay(source: CGImageSource, index: Int) -> Double {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        let gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        let delay = (gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double)
            ?? (gif?[kCGImagePropertyGIFDelayTime] as? Double) ?? 0.1
        return delay < 0.02 ? 0.1 : delay
    }
}
#endif

/// A native image view that can pause an animated image.
public struct AnimatedPlatformImageView {
    let image: PlatformImage
    let animates: Bool

    public init(image: PlatformImage, animates: Bool) {
        self.image = image
        self.animates = animates
    }
}

#if canImport(AppKit)
extension AnimatedPlatformImageView: NSViewRepresentable {
    public func makeNSView(context: Context) -> NSImageView {
        let imageView = NSImageView()
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.imageAlignment = .alignCenter
        imageView.image = image
        imageView.animates = animates
        return imageView
    }

    public func updateNSView(_ imageView: NSImageView, context: Context) {
        imageView.image = image
        imageView.animates = animates
    }
}
#else
extension AnimatedPlatformImageView: UIViewRepresentable {
    public func makeUIView(context: Context) -> UIImageView {
        let view = UIImageView()
        view.contentMode = .scaleAspectFit
        view.clipsToBounds = true
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        update(view)
        return view
    }

    public func updateUIView(_ view: UIImageView, context: Context) { update(view) }

    private func update(_ view: UIImageView) {
        if animates {
            view.image = image
            view.startAnimating()
        } else {
            view.image = image.images?.first ?? image
            view.stopAnimating()
        }
    }
}
#endif
