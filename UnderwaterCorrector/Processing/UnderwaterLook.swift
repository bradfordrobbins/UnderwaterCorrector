//
//  UnderwaterLook.swift
//  UnderwaterCorrector
//
//  "Look" grade applied after the correction pipeline. This is what commercial
//  underwater LUTs do on top of a white-balanced image, written out as three
//  explicit, strength-scaled operations instead of a baked 3D table:
//
//    1. Cross-channel red mix  R' = R + m·(G − B)
//       Neutral-preserving (G = B → no change). Pixels that lean yellow/green
//       after white balance (skin, sand, coral that lost its red) regain red;
//       pixels that lean blue (open water) lose a little red and read as deeper,
//       cleaner blue. This is the hue split a per-channel gain cannot produce.
//    2. Hue-selective saturation
//       Warm hues (≈ −30°…70°) get the biggest boost, water hues (≈ 160°…240°)
//       a smaller one, everything else a mild global lift. Vibrance-style
//       falloff protects already-saturated colour (skin); near-black,
//       near-white and near-neutral pixels are gated out of the hue boosts.
//    3. Luma S-curve about display mid-grey, chroma-preserving.
//
//  All three run in display gamma (sRGB), like the LUTs they replace; the
//  CIContext works in linear light, so the kernel is wrapped in a
//  linear → sRGB → linear round trip. Strength 0 is an exact identity.
//

import CoreImage
import CoreImage.CIFilterBuiltins

struct LookParameters: Equatable {
    /// Master amount, 0 (off) … 1 (full grade).
    var strength: Float

    /// Red mix coefficient m in R' = R + m·(G − B).
    var redMix: Float { 0.45 * strength }
    /// Global saturation lift applied to every hue.
    var baseSaturation: Float { 0.08 * strength }
    /// Extra saturation on warm hues.
    var warmSaturation: Float { 0.55 * strength }
    /// Extra saturation on water (cyan/blue) hues.
    var waterSaturation: Float { 0.22 * strength }
    /// Blend toward smoothstep(x) on luma; 1.0 would be a slope of 1.5 at mid-grey.
    var sCurve: Float { 0.40 * strength }

    var isIdentity: Bool { strength < 0.005 }

    static func from(_ params: FilterParameters) -> LookParameters {
        LookParameters(strength: Float(max(0, min(1, params.lookStrength))))
    }
}

enum UnderwaterLook {
    private static let kernel: CIColorKernel? = {
        CIColorKernel(source: """
            kernel vec4 underwaterLook(__sample p, float redMix, float baseSat, float warmSat, float waterSat, float sCurve) {
                vec3 c = clamp(p.rgb, 0.0, 1.0);
                vec3 lw = vec3(0.2126, 0.7152, 0.0722);

                // 1. Cross-channel red mix (neutral-preserving).
                c.r = clamp(c.r + redMix * (c.g - c.b), 0.0, 1.0);

                // 2. Hue-selective saturation.
                float mx = max(c.r, max(c.g, c.b));
                float mn = min(c.r, min(c.g, c.b));
                float delta = mx - mn;
                float hue = 0.0;
                if (delta > 1e-5) {
                    if (mx == c.r) {
                        hue = mod((c.g - c.b) / delta, 6.0);
                    } else if (mx == c.g) {
                        hue = (c.b - c.r) / delta + 2.0;
                    } else {
                        hue = (c.r - c.g) / delta + 4.0;
                    }
                    hue *= 60.0;
                }
                float sat = delta / max(mx, 1e-4);
                float luma = dot(c, lw);

                float warmDist = abs(mod(hue - 20.0 + 540.0, 360.0) - 180.0);
                float warm = 1.0 - smoothstep(35.0, 75.0, warmDist);
                float waterDist = abs(mod(hue - 200.0 + 540.0, 360.0) - 180.0);
                float water = 1.0 - smoothstep(30.0, 60.0, waterDist);

                float vibrance = 1.0 - 0.6 * sat;
                float lumaGate = smoothstep(0.02, 0.14, luma) * (1.0 - smoothstep(0.85, 0.98, luma));
                // Near-neutral pixels (grey sharks, wetsuits, sand in shadow) keep only the
                // base lift; the hue-selective boosts would otherwise amplify residual cast.
                float chromaGate = smoothstep(0.04, 0.14, sat);
                float satGain = 1.0 + (baseSat + (warmSat * warm + waterSat * water) * chromaGate) * vibrance * lumaGate;
                c = clamp(vec3(luma) + (c - vec3(luma)) * satGain, 0.0, 1.0);

                // 3. Chroma-preserving luma S-curve.
                float l0 = dot(c, lw);
                float l1 = mix(l0, l0 * l0 * (3.0 - 2.0 * l0), sCurve);
                float scale = (l0 > 1e-4) ? (l1 / l0) : 1.0;
                c = clamp(c * scale, 0.0, 1.0);

                return vec4(c, p.a);
            }
        """)
    }()

    /// Applies the look to a linear-light image. Returns the input unchanged at strength 0.
    static func apply(to image: CIImage, params: LookParameters) -> CIImage {
        guard !params.isIdentity, let kernel else { return image }
        let extent = image.extent

        let toDisplay = CIFilter.linearToSRGBToneCurve()
        toDisplay.inputImage = image
        guard let display = toDisplay.outputImage else { return image }

        guard let graded = kernel.apply(
            extent: extent,
            arguments: [
                display,
                params.redMix,
                params.baseSaturation,
                params.warmSaturation,
                params.waterSaturation,
                params.sCurve
            ]
        ) else { return image }

        let toLinear = CIFilter.sRGBToneCurveToLinear()
        toLinear.inputImage = graded
        return toLinear.outputImage?.cropped(to: extent) ?? image
    }
}
