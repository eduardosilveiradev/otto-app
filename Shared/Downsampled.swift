import ImageIO
import UIKit

extension UIImage {
    /// At most 1600 px on the long side, decoded straight to that size: a full-size 24 MP photo
    /// decodes to ~96 MB, and two of them get the share extension killed for memory mid-share. What is
    /// sent is 1600 px anyway (OttoStore.jpeg).
    static func downsampled(_ data: Data) -> UIImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 1600, kCGImageSourceShouldCacheImmediately: true,
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }

    /// The same for a picture already decoded, off the main thread.
    func shrunk() async -> UIImage {
        let w = size.width * scale, h = size.height * scale, k = min(1, 1600 / max(w, h, 1))
        guard k < 1 else { return self }
        return await byPreparingThumbnail(ofSize: CGSize(width: w * k, height: h * k)) ?? self
    }
}
