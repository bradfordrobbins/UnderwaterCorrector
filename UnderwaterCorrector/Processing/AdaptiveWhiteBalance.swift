//
//  AdaptiveWhiteBalance.swift
//  UnderwaterCorrector
//
//  Image-adaptive white balance in linear light.
//
//  Illuminant is estimated with shades-of-gray (Minkowski p = 6) over the frame,
//  weighting subject pixels above open water and ignoring noise-floor blacks and
//  near-clipped highlights. The measured gains are blended in log space with a
//  depth/profile prior, faded out when the scene is already balanced (strobe),
//  clamped, then the user's Water Temp / Tint are applied as multiplicative gains.
//
//  Application is multiplicative per channel (von Kries) so black stays black and
//  neutral white stays neutral, with a shadow pin against noise amplification and
//  a soft knee so boosted channels roll into 1.0 instead of clipping.
//

import CoreImage
import CoreImage.CIFilterBuiltins
import simd

struct WhiteBalanceGains: Equatable {
    var r: Float
    var g: Float
    var b: Float

    static let identity = WhiteBalanceGains(r: 1, g: 1, b: 1)

    var maxGain: Float { max(r, max(g, b)) }
    var vector: SIMD3<Float> { SIMD3(r, g, b) }

    func multiplied(by other: WhiteBalanceGains) -> WhiteBalanceGains {
        WhiteBalanceGains(r: r * other.r, g: g * other.g, b: b * other.b)
    }
}

struct WhiteBalanceEstimate: Equatable {
    /// Measured illuminant, linear, normalised so green = 1 (1,1,1 = neutral scene).
    var illuminant: SIMD3<Float>
    /// Gains implied by the measurement alone (before prior/clamps/user).
    var measuredGains: WhiteBalanceGains
    /// Depth/profile prior gains.
    var priorGains: WhiteBalanceGains
    /// 0 = scene is colour-cast as expected underwater, 1 = already balanced (strobe / shallow).
    var balancedConfidence: Float
    /// Final gains that are applied to the image.
    var gains: WhiteBalanceGains
}

enum AdaptiveWhiteBalance {
    // Clamps on the final gains (linear light).
    static let maxRedGain: Float = 3.0
    static let minBlueGain: Float = 0.5
    static let maxBlueGain: Float = 1.5
    static let maxGreenGain: Float = 1.6

    /// Linear luma below which gains fade back to 1.0 (≈ sRGB 20). Keeps the noise floor neutral.
    static let shadowPinLuma: Float = 0.008
    /// Per-channel linear level where the soft knee begins.
    static let kneeStart: Float = 0.82

    // MARK: - Estimation

    /// Weight image for the illuminant estimate: subjects 1.0, open water `waterWeight`.
    /// Open water is strongly blue by nature; letting it dominate the estimate makes
    /// the water grey. Subjects (sand, skin, gear, rock) carry the neutral evidence.
    static let waterWeight: Float = 0.35

    private static let estimateWeightKernel: CIColorKernel? = {
        CIColorKernel(source: """
            kernel vec4 wbEstimateWeight(__sample p, __sample m, float waterWeight) {
                vec3 rgb = clamp(p.rgb, 0.0, 1.0);
                float maxRG = max(rgb.r, rgb.g);
                // Blue-dominant, low-chroma-otherwise pixels are almost certainly water.
                float blueDom = smoothstep(0.02, 0.14, rgb.b - maxRG);
                float subject = clamp(m.r, 0.0, 1.0);
                float w = mix(mix(1.0, waterWeight, blueDom), 1.0, subject);
                return vec4(w, w, w, 1.0);
            }
        """)
    }()

    static func estimate(
        image: CIImage,
        subjectMask: CIImage?,
        parameters: FilterParameters,
        context: CIContext
    ) -> WhiteBalanceEstimate {
        let depth = parameters.depth ?? 40.0
        let prior = priorGains(depth: depth, profile: parameters.waterProfile)
        let userGains = userGains(parameters: parameters)
        let adaptive = Float(min(1.0, max(0.0, parameters.whiteBalanceAdaptiveStrength)))

        // Weight image
        let extent = image.extent
        let maskImage = subjectMask.map { SemanticMaskProvider.scaleMask($0, to: extent.size) }
            ?? CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 1)).cropped(to: extent)
        let weight: CIImage? = estimateWeightKernel?.apply(
            extent: extent,
            arguments: [image, maskImage, waterWeight]
        )

        let stats = SceneStatistics.regionStats(image: image, weight: weight, context: context, minkowskiP: 6)

        guard let stats, stats.isUsable, stats.minkowski.y > 1e-4 else {
            // No usable statistics: prior only.
            let final = clampGains(prior.multiplied(by: userGains))
            return WhiteBalanceEstimate(
                illuminant: SIMD3(1, 1, 1),
                measuredGains: .identity,
                priorGains: prior,
                balancedConfidence: 0,
                gains: final
            )
        }

        let e = stats.minkowski / stats.minkowski.y   // green-normalised illuminant
        let eR = max(0.02, e.x)
        let eB = max(0.02, e.z)

        // Measured gains, partially applied: β < 1 leaves a trace of the ambient
        // cast so open water stays recognisably blue instead of concrete grey.
        let beta: Float = 0.80
        let measured = WhiteBalanceGains(
            r: powf(1.0 / eR, beta),
            g: 1.0,
            b: powf(1.0 / eB, beta)
        )

        // Already-balanced detection (strobe, pool, very shallow): r/b near 1 → fade the prior.
        let ratio = eR / eB
        let balanced = smoothstep(0.55, 0.92, ratio)
        let fadedPrior = WhiteBalanceGains(
            r: mix(prior.r, 1.0, balanced),
            g: 1.0,
            b: mix(prior.b, 1.0, balanced)
        )

        // Log-space blend between prior and measurement.
        let blended = WhiteBalanceGains(
            r: expf(adaptive * logf(measured.r) + (1 - adaptive) * logf(fadedPrior.r)),
            g: 1.0,
            b: expf(adaptive * logf(measured.b) + (1 - adaptive) * logf(fadedPrior.b))
        )

        let final = clampGains(blended.multiplied(by: userGains))
        return WhiteBalanceEstimate(
            illuminant: e,
            measuredGains: measured,
            priorGains: prior,
            balancedConfidence: balanced,
            gains: final
        )
    }

    /// Depth/profile prior in linear light: red attenuates fastest, blue penetrates.
    static func priorGains(depth: Double, profile: FilterParameters.WaterProfile) -> WhiteBalanceGains {
        let offset = Float(max(0, min(140, depth - 10)))
        let anchor = UnderwaterProfileCurves.lutAnchor(for: profile)
        let strength = anchor.whiteBalancePriorScale
        let r = min(maxRedGain, 1.0 + offset * 0.020 * strength)
        let b = max(minBlueGain, 1.0 - offset * 0.0035 * strength)
        return WhiteBalanceGains(r: r, g: 1.0, b: b)
    }

    /// Water Temp (Kelvin, Lightroom direction) and Tint as multiplicative gains.
    static func userGains(parameters: FilterParameters) -> WhiteBalanceGains {
        // whiteBalanceTemp 100 = neutral; 0…200 ↔ 3500…9500 K. Higher = warmer.
        let t = Float((parameters.whiteBalanceTemp - 100.0) / 100.0)     // −1 … +1
        let m = Float((parameters.whiteBalanceTint - 100.0) / 100.0)     // −1 … +1, + = magenta
        let r = (1.0 + 0.45 * t) * (1.0 + 0.15 * m)
        let g = 1.0 - 0.30 * m
        let b = (1.0 - 0.45 * t) * (1.0 + 0.15 * m)
        return WhiteBalanceGains(r: max(0.3, r), g: max(0.3, g), b: max(0.3, b))
    }

    static func clampGains(_ g: WhiteBalanceGains) -> WhiteBalanceGains {
        WhiteBalanceGains(
            r: min(maxRedGain, max(0.4, g.r)),
            g: min(maxGreenGain, max(0.4, g.g)),
            b: min(maxBlueGain, max(minBlueGain, g.b))
        )
    }

    // MARK: - Application

    private static let applyKernel: CIColorKernel? = {
        CIColorKernel(source: """
            kernel vec4 applyWhiteBalanceGains(__sample p, vec3 gains, float shadowPin, float knee) {
                vec3 rgb = max(p.rgb, vec3(0.0));
                float luma = dot(rgb, vec3(0.2126, 0.7152, 0.0722));
                float pin = smoothstep(0.0, shadowPin, luma);
                vec3 g = mix(vec3(1.0), gains, pin);
                vec3 o = rgb * g;
                // Soft knee: above `knee`, compress asymptotically toward 1.0 (slope 1 at the knee).
                float span = max(1.0 - knee, 1e-4);
                vec3 u = max(o - vec3(knee), vec3(0.0)) / span;
                vec3 kneed = vec3(knee) + span * (u / (vec3(1.0) + u));
                o = mix(o, kneed, step(vec3(knee), o));
                return vec4(o, p.a);
            }
        """)
    }()

    static func apply(to image: CIImage, gains: WhiteBalanceGains) -> CIImage {
        guard abs(gains.r - 1) > 0.002 || abs(gains.g - 1) > 0.002 || abs(gains.b - 1) > 0.002 else {
            return image
        }
        guard let kernel = applyKernel else { return image }
        let vector = CIVector(x: CGFloat(gains.r), y: CGFloat(gains.g), z: CGFloat(gains.b))
        return kernel.apply(
            extent: image.extent,
            arguments: [image, vector, shadowPinLuma, kneeStart]
        ) ?? image
    }

    // MARK: - Math helpers

    private static func smoothstep(_ e0: Float, _ e1: Float, _ x: Float) -> Float {
        let t = min(1, max(0, (x - e0) / (e1 - e0)))
        return t * t * (3 - 2 * t)
    }

    private static func mix(_ a: Float, _ b: Float, _ t: Float) -> Float {
        a + (b - a) * t
    }
}
