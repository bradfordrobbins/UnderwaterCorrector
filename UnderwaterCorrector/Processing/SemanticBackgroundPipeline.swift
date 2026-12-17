//
//  SemanticBackgroundPipeline.swift
//  UnderwaterCorrector
//
//  Open-water path, run AFTER the shared adaptive white balance: optional veil
//  removal, conservative tone, and blue/aqua HSL on water pixels only. No global
//  saturation and no hue transform the foreground does not also receive.
//

import CoreImage
import CoreImage.CIFilterBuiltins

struct BackgroundParameters: Equatable {
    var shadowLift: Float
    var highlightProtect: Float
    var contrast: Float
    /// Blue/cyan chroma multiplier (Background column "Blue Saturation").
    var blueSaturation: Float
    /// Blue/cyan luminance multiplier (depth curve).
    var blueLuminance: Float
    /// Veil-removal amount 0…0.3 (UI percent / 100).
    var haze: Float

    static func from(_ params: FilterParameters) -> BackgroundParameters {
        BackgroundParameters(
            shadowLift: Float(params.backgroundShadowAmount),
            highlightProtect: Float(params.backgroundHighlightAmount),
            contrast: Float(params.backgroundContrastScale),
            blueSaturation: Float(params.backgroundSaturationScale),
            blueLuminance: Float(params.backgroundBlueLuminanceScale),
            haze: Float(params.backgroundDehazeIntensity / 100.0)
        )
    }
}

enum SemanticBackgroundPipeline {
    private static let blueAquaKernel: CIColorKernel? = {
        let source = """
            kernel vec4 blueAquaHSL(__sample p, float blueSat, float blueLum) {
                float maxRG = max(p.r, p.g);
                float blueDominance = smoothstep(0.02, 0.18, p.b - maxRG);
                float cyanDominance = smoothstep(0.04, 0.20, p.g - p.r) * step(p.b, p.g + 0.08);
                float w = clamp(max(blueDominance, cyanDominance * 0.9), 0.0, 1.0);
                if (w < 0.001) {
                    return p;
                }

                float luma = dot(p.rgb, vec3(0.2126, 0.7152, 0.0722));
                vec3 chroma = p.rgb - vec3(luma);
                float satMult = mix(1.0, blueSat, w);
                vec3 rgb = vec3(luma) + chroma * satMult;
                float lumMult = mix(1.0, blueLum, w);
                rgb *= lumMult;
                return vec4(clamp(rgb, 0.0, 1.0), p.a);
            }
            """
        return CIColorKernel(source: source)
    }()

    /// Shadow / highlight / contrast only — no global saturation (blue HSL handles water chroma).
    static func applyTone(to image: CIImage, params: BackgroundParameters) -> CIImage {
        var currentImage = DisplayGammaTone.applyShadowHighlight(
            to: image,
            shadowLift: params.shadowLift,
            highlightProtect: params.highlightProtect
        )
        currentImage = DisplayGammaTone.applyContrast(to: currentImage, contrast: params.contrast)
        return currentImage
    }

    /// HSL-style adjustment on blue/cyan water pixels only (Lightroom "dial-a-blue").
    static func applyBlueAqua(to image: CIImage, params: BackgroundParameters) -> CIImage {
        guard let kernel = blueAquaKernel else { return image }
        let sat = params.blueSaturation
        let lum = params.blueLuminance
        guard abs(sat - 1.0) > 0.004 || abs(lum - 1.0) > 0.004 else { return image }
        return kernel.apply(extent: image.extent, arguments: [image, sat, lum]) ?? image
    }
}
