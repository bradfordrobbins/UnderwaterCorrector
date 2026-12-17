//
//  RedChannelReconstruction.swift
//  UnderwaterCorrector
//
//  Content-driven red (and, for green water, blue) compensation for subjects,
//  after Ancuti et al. 2018: R' = R + α (Ḡ − R̄)(1 − R) G.
//
//  Unlike a channel multiply this reconstructs the missing channel from green
//  (which still carries structure at depth), saturates naturally through the
//  (1 − R) term, and vanishes when the region is already balanced (Ḡ ≈ R̄).
//

import CoreImage
import simd

struct RedReconstructionParameters: Equatable {
    /// Ḡ − R̄ over the subject region, linear, clamped to [0, maxDeficit].
    var redDeficit: Float
    /// Ḡ − B̄ over the subject region (green water only), clamped.
    var blueDeficit: Float
    /// User strength α (1.0 = Ancuti default).
    var alpha: Float

    static let maxDeficit: Float = 0.35

    static func from(stats: RegionColorStats?, alpha: Float) -> RedReconstructionParameters {
        guard let stats, stats.isUsable else {
            return RedReconstructionParameters(redDeficit: 0, blueDeficit: 0, alpha: alpha)
        }
        let m = stats.mean
        let red = min(maxDeficit, max(0, m.y - m.x))
        let blue = min(maxDeficit, max(0, m.y - m.z))
        return RedReconstructionParameters(redDeficit: red, blueDeficit: blue, alpha: alpha)
    }
}

enum RedChannelReconstruction {
    /// Linear luma below which the compensation fades out (noise floor).
    static let shadowPinLuma: Float = 0.008

    private static let kernel: CIColorKernel? = {
        CIColorKernel(source: """
            kernel vec4 reconstructRed(__sample p, float redDeficit, float blueDeficit, float alpha, float shadowPin) {
                vec3 rgb = clamp(p.rgb, 0.0, 1.0);
                float luma = dot(rgb, vec3(0.2126, 0.7152, 0.0722));
                float pin = smoothstep(0.0, shadowPin, luma);
                float a = alpha * pin;
                float r = rgb.r + a * redDeficit * (1.0 - rgb.r) * rgb.g;
                float b = rgb.b + a * blueDeficit * (1.0 - rgb.b) * rgb.g;
                return vec4(clamp(r, 0.0, 1.0), rgb.g, clamp(b, 0.0, 1.0), p.a);
            }
        """)
    }()

    static func apply(to image: CIImage, params: RedReconstructionParameters) -> CIImage {
        let effective = params.alpha * max(params.redDeficit, params.blueDeficit)
        guard effective > 0.002, let kernel else { return image }
        return kernel.apply(
            extent: image.extent,
            arguments: [image, params.redDeficit, params.blueDeficit, params.alpha, shadowPinLuma]
        ) ?? image
    }
}
