//
//  SemanticForegroundPipeline.swift
//  UnderwaterCorrector
//
//  Subject path for the Vision-masked dual pipeline. Runs AFTER the shared
//  adaptive white balance, so it only adds what subjects need beyond water:
//  content-driven red reconstruction, shadow lift, contrast, vibrance, sharpen.
//  No hue transform lives here that the background does not also get — that
//  keeps the composite seam free of colour halos.
//

import CoreImage
import CoreImage.CIFilterBuiltins

struct DirectDriveParameters: Equatable {
    var shadowLift: Float
    var highlightProtect: Float
    var contrast: Float
    var saturation: Float
    var sharpenIntensity: Float
    var redRecovery: Float

    static func from(_ params: FilterParameters) -> DirectDriveParameters {
        DirectDriveParameters(
            shadowLift: Float(params.shadowAmount),
            highlightProtect: Float(params.highlightAmount),
            contrast: Float(min(1.5, max(1.0, params.contrast / 100.0))),
            saturation: Float(params.foregroundSaturationScale),
            sharpenIntensity: Float(params.foregroundSharpenIntensity),
            redRecovery: Float(params.foregroundRedRecovery)
        )
    }
}

enum SemanticForegroundPipeline {
    /// Red reconstruction → shadow lift → contrast (display gamma) → vibrance → unsharp mask.
    static func apply(
        to image: CIImage,
        params: DirectDriveParameters,
        redReconstruction: RedReconstructionParameters
    ) -> CIImage {
        var currentImage = image
        let extent = image.extent

        // 1. Content-driven red (and blue, in green water) reconstruction.
        currentImage = RedChannelReconstruction.apply(to: currentImage, params: redReconstruction)

        // 2. Shadow lift / highlight protect.
        currentImage = DisplayGammaTone.applyShadowHighlight(
            to: currentImage,
            shadowLift: params.shadowLift,
            highlightProtect: params.highlightProtect
        )

        // 3. Contrast about perceptual mid-grey.
        currentImage = DisplayGammaTone.applyContrast(to: currentImage, contrast: params.contrast)

        // 4. Vibrance rather than uniform saturation: lifts muted colours, leaves already-vivid ones.
        let vibrance = min(0.8, max(0, (params.saturation - 1.0) * 1.2))
        if vibrance > 0.005 {
            let filter = CIFilter.vibrance()
            filter.inputImage = currentImage
            filter.amount = vibrance
            currentImage = filter.outputImage ?? currentImage
        }

        // 5. Crisp edges, radius relative to image size (≈2 px on a 2048 px edge).
        if params.sharpenIntensity > 0.01 {
            let sharpener = CIFilter.unsharpMask()
            sharpener.inputImage = currentImage
            sharpener.radius = Float(max(1.0, 0.001 * max(extent.width, extent.height)))
            sharpener.intensity = params.sharpenIntensity
            currentImage = sharpener.outputImage ?? currentImage
        }

        return currentImage.cropped(to: extent)
    }
}
