//
//  SemanticBackgroundPipeline.swift
//  UnderwaterCorrector
//
//  Research-aligned open-water path: conservative tone, blue/aqua HSL, no global sat pump.
//

import CoreImage
import CoreImage.CIFilterBuiltins

struct BackgroundParameters: Equatable {
    var whiteBalanceTemp: Double
    var whiteBalanceTint: Double
    var shadowLift: Float
    var highlightProtect: Float
    var contrast: CGFloat
    /// Blue/cyan chroma multiplier (Background column “Saturation”).
    var blueSaturation: CGFloat
    /// Blue/cyan luminance multiplier (depth curve; not a separate slider yet).
    var blueLuminance: CGFloat

    static func from(_ params: FilterParameters) -> BackgroundParameters {
        BackgroundParameters(
            whiteBalanceTemp: params.whiteBalanceTemp,
            whiteBalanceTint: params.whiteBalanceTint,
            shadowLift: Float(params.backgroundShadowAmount),
            highlightProtect: Float(params.backgroundHighlightAmount),
            contrast: CGFloat(params.backgroundContrastScale),
            blueSaturation: CGFloat(params.backgroundSaturationScale),
            blueLuminance: CGFloat(params.backgroundBlueLuminanceScale)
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
                // Counter warm-WB red drift; shift navy toward aqua/cyan on water pixels.
                rgb.b = mix(rgb.b, min(1.0, rgb.b * 1.02 + 0.01 * w), w * 0.35);
                rgb.r = mix(rgb.r, rgb.r * 0.985, w * 0.25);
                rgb.g = mix(rgb.g, min(1.0, rgb.g * 1.04 + 0.02 * w), w * 0.40);
                return vec4(clamp(rgb, 0.0, 1.0), p.a);
            }
            """
        return CIColorKernel(source: source)
    }()

    /// Shadow / highlight / contrast only — no global saturation (blue HSL handles water chroma).
    static func applyTone(to image: CIImage, params: BackgroundParameters) -> CIImage {
        var currentImage = image

        let shadowAdjust = CIFilter.highlightShadowAdjust()
        shadowAdjust.inputImage = currentImage
        shadowAdjust.shadowAmount = params.shadowLift
        shadowAdjust.highlightAmount = 1.0 - (params.highlightProtect * 0.5)
        currentImage = shadowAdjust.outputImage ?? currentImage

        let controls = CIFilter.colorControls()
        controls.inputImage = currentImage
        controls.contrast = Float(params.contrast)
        controls.saturation = 1.0
        currentImage = controls.outputImage ?? currentImage

        return currentImage
    }

    /// HSL-style adjustment on blue/cyan water pixels only (Lightroom “dial-a-blue”).
    static func applyBlueAqua(to image: CIImage, params: BackgroundParameters) -> CIImage {
        guard let kernel = blueAquaKernel else { return image }
        let sat = Float(params.blueSaturation)
        let lum = Float(params.blueLuminance)
        guard abs(sat - 1.0) > 0.004 || abs(lum - 1.0) > 0.004 else { return image }
        return kernel.apply(extent: image.extent, arguments: [image, sat, lum]) ?? image
    }

    /// Full open-water color (WB + tint + tone + blue/aqua). Prefer split steps when WB runs in FilterProcessor.
    static func apply(to image: CIImage, params: BackgroundParameters) -> CIImage {
        var currentImage = image

        let tempFactor = (params.whiteBalanceTemp - 100.0) / 100.0
        if abs(tempFactor) > 0.001 {
            let whiteBalance = CIFilter.temperatureAndTint()
            whiteBalance.inputImage = currentImage
            whiteBalance.neutral = CIVector(x: 6500, y: 0)
            whiteBalance.targetNeutral = CIVector(x: 6500 + tempFactor * 3000, y: 0)
            currentImage = whiteBalance.outputImage ?? currentImage
        }

        let tintFactor = (params.whiteBalanceTint - 100.0) / 100.0
        if abs(tintFactor) > 0.001 {
            let tintRed = 1.0 - (tintFactor * 0.4)
            let tintGreen = 1.0 + (tintFactor * 0.4)
            let tintBlue = 1.0 - (tintFactor * 0.4)
            let matrix = CIFilter.colorMatrix()
            matrix.inputImage = currentImage
            matrix.rVector = CIVector(x: CGFloat(tintRed), y: 0, z: 0, w: 0)
            matrix.gVector = CIVector(x: 0, y: CGFloat(tintGreen), z: 0, w: 0)
            matrix.bVector = CIVector(x: 0, y: 0, z: CGFloat(tintBlue), w: 0)
            matrix.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
            currentImage = matrix.outputImage ?? currentImage
        }

        currentImage = applyTone(to: currentImage, params: params)
        return applyBlueAqua(to: currentImage, params: params)
    }
}
