//
//  UIImage+Processing.swift
//  UnderwaterCorrector
//
//  Normalizes photos to upright pixel buffers for Vision, Core Image, and preview.
//

import CoreImage
import UIKit

extension UIImage {
    var pixelSize: CGSize {
        CGSize(width: size.width * scale, height: size.height * scale)
    }

    /// Renders to an `.up` pixel buffer (orientation baked in). Optionally limits the longest edge.
    func normalizedUp(maxPixelDimension: CGFloat? = nil) -> UIImage {
        var targetPixels = pixelSize
        guard targetPixels.width >= 1, targetPixels.height >= 1 else { return self }

        if let maxPixelDimension {
            let longest = max(targetPixels.width, targetPixels.height)
            if longest > maxPixelDimension {
                let factor = maxPixelDimension / longest
                targetPixels = CGSize(
                    width: max(1, floor(targetPixels.width * factor)),
                    height: max(1, floor(targetPixels.height * factor))
                )
            }
        }

        let alreadyNormalized = imageOrientation == .up
            && scale == 1.0
            && abs(targetPixels.width - pixelSize.width) < 0.5
            && abs(targetPixels.height - pixelSize.height) < 0.5

        if alreadyNormalized {
            return self
        }

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: targetPixels, format: format)
        return renderer.image { _ in
            draw(in: CGRect(origin: .zero, size: targetPixels))
        }
    }

    /// Core Image source for masks and overlays (handles UIImage without a backing `cgImage`).
    func ciImageForPipeline() -> CIImage? {
        if let cgImage = cgImage {
            let colorSpace = cgImage.colorSpace
                ?? CGColorSpace(name: CGColorSpace.displayP3)
                ?? CGColorSpace(name: CGColorSpace.sRGB)!
            return CIImage(cgImage: cgImage, options: [.colorSpace: colorSpace])
        }
        if let rendered = normalizedUp().cgImage {
            let colorSpace = rendered.colorSpace
                ?? CGColorSpace(name: CGColorSpace.displayP3)
                ?? CGColorSpace(name: CGColorSpace.sRGB)!
            return CIImage(cgImage: rendered, options: [.colorSpace: colorSpace])
        }
        return nil
    }
}
