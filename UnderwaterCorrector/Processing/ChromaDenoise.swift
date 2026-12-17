//
//  ChromaDenoise.swift
//  UnderwaterCorrector
//
//  Chroma-only smoothing: luma is taken from the original, chroma from a blurred
//  copy. White-balance gains of 2–3× on red expose chroma noise in dark water;
//  blurring chroma alone removes the coloured speckle without softening detail.
//

import CoreImage
import CoreImage.CIFilterBuiltins

enum ChromaDenoise {
    private static let kernel: CIColorKernel? = {
        CIColorKernel(source: """
            kernel vec4 chromaDenoise(__sample orig, __sample blurred, float strength) {
                vec3 o = max(orig.rgb, vec3(0.0));
                vec3 b = max(blurred.rgb, vec3(0.0));
                vec3 lw = vec3(0.2126, 0.7152, 0.0722);
                float lo = dot(o, lw);
                float lb = dot(b, lw);
                vec3 chromaO = o - vec3(lo);
                vec3 chromaB = b - vec3(lb);
                vec3 chroma = mix(chromaO, chromaB, strength);
                return vec4(max(vec3(lo) + chroma, vec3(0.0)), orig.a);
            }
        """)
    }()

    /// Strength appropriate for a given maximum WB gain: nothing at 1×, full at ~2.5×.
    static func strength(forMaxGain gain: Float) -> Float {
        min(0.85, max(0, (gain - 1.0) / 1.5))
    }

    /// Blur radius relative to the image size (≈3 px on a 2048 px edge).
    static func radius(for extent: CGRect) -> Float {
        Float(max(1.5, 0.0015 * max(extent.width, extent.height)))
    }

    static func apply(to image: CIImage, strength: Float, radius: Float) -> CIImage {
        guard strength > 0.02, let kernel else { return image }
        let extent = image.extent
        let blurred = image
            .clampedToExtent()
            .applyingGaussianBlur(sigma: Double(radius))
            .cropped(to: extent)
        return kernel.apply(extent: extent, arguments: [image, blurred, strength]) ?? image
    }
}
