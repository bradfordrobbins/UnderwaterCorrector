//
//  VeilRemoval.swift
//  UnderwaterCorrector
//
//  Open-water haze as a veiling-light subtraction in linear light.
//
//  Image formation underwater: I = J·t + A·(1 − t). With no depth map we use a
//  single global haze amount h: J = (I − h·A) / (1 − h). Pixels equal to the
//  water colour A are unchanged, darker objects gain contrast against the veil,
//  brighter objects (sunballs, sand) get brighter. A is measured from the bright
//  blue-dominant pixels of the open-water region.
//

import CoreImage
import simd

enum VeilRemoval {
    /// Upper bound on the global haze amount (0…1).
    static let maxAmount: Float = 0.30

    /// Weight kernel for estimating A: open water (not subject) that is blue/cyan and lit.
    private static let veilWeightKernel: CIColorKernel? = {
        CIColorKernel(source: """
            kernel vec4 veilWeight(__sample p, __sample m) {
                vec3 rgb = clamp(p.rgb, 0.0, 1.0);
                float luma = dot(rgb, vec3(0.2126, 0.7152, 0.0722));
                float maxRG = max(rgb.r, rgb.g);
                float blueDom = smoothstep(0.0, 0.10, rgb.b - maxRG);
                float cyanDom = smoothstep(0.02, 0.14, rgb.g - rgb.r) * step(rgb.b, rgb.g + 0.08);
                float water = max(blueDom, cyanDom * 0.8);
                float lit = smoothstep(0.01, 0.12, luma);
                float notSubject = 1.0 - clamp(m.r, 0.0, 1.0);
                float w = water * lit * notSubject * (0.3 + luma);
                return vec4(w, w, w, 1.0);
            }
        """)
    }()

    private static let subtractKernel: CIColorKernel? = {
        CIColorKernel(source: """
            kernel vec4 veilSubtract(__sample p, vec3 veil, float amount) {
                vec3 rgb = max(p.rgb, vec3(0.0));
                float luma = dot(rgb, vec3(0.2126, 0.7152, 0.0722));
                float veilLuma = dot(veil, vec3(0.2126, 0.7152, 0.0722));
                // Under I = J·t + A(1−t) a pixel cannot be darker than the veil term; where it is,
                // the global amount overestimates local haze. Fade the subtraction out there so
                // deep shadows and dark corners are not crushed to black.
                float pin = smoothstep(0.0, max(2.0 * amount * veilLuma, 1e-4), luma);
                float h = amount * pin;
                vec3 j = (rgb - veil * h) / max(1.0 - h, 0.05);
                return vec4(max(j, vec3(0.0)), p.a);
            }
        """)
    }()

    /// Estimates the veiling light colour A (linear). Returns nil when there is no open water to measure.
    static func estimateVeil(
        image: CIImage,
        subjectMask: CIImage?,
        context: CIContext
    ) -> SIMD3<Float>? {
        guard let weightKernel = veilWeightKernel else { return nil }
        let extent = image.extent
        let mask = subjectMask.map { SemanticMaskProvider.scaleMask($0, to: extent.size) }
            ?? CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 1)).cropped(to: extent)
        guard let weight = weightKernel.apply(extent: extent, arguments: [image, mask]) else { return nil }
        guard let stats = SceneStatistics.regionStats(
            image: image,
            weight: weight,
            context: context,
            minkowskiP: 1,
            lumaWindow: (0.004, 0.95)
        ), stats.isUsable, stats.coverage > 0.01 else {
            return nil
        }
        return stats.mean
    }

    static func apply(to image: CIImage, veil: SIMD3<Float>, amount: Float) -> CIImage {
        let h = min(maxAmount, max(0, amount))
        guard h > 0.005, let kernel = subtractKernel else { return image }
        let vector = CIVector(x: CGFloat(veil.x), y: CGFloat(veil.y), z: CGFloat(veil.z))
        return kernel.apply(extent: image.extent, arguments: [image, vector, h]) ?? image
    }
}
