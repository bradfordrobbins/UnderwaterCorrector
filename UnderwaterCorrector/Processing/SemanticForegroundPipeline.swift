//
//  SemanticForegroundPipeline.swift
//  UnderwaterCorrector
//
//  Fast, predictable Core Image foreground path for Vision-masked dual pipeline.
//  Replaces exposure fusion / dehaze / UDCP on subject pixels.
//

import CoreImage
import CoreImage.CIFilterBuiltins

struct DirectDriveParameters: Equatable {
    var depth: Float
    var shadowLift: Float
    var highlightProtect: Float
    var contrast: Float
    var saturation: Float
    var sharpenIntensity: Float

    static func from(_ params: FilterParameters) -> DirectDriveParameters {
        let depthFeet = Float(params.depth ?? 40.0)
        let contrastScale = Float(min(1.5, max(1.0, params.contrast / 100.0)))
        let saturationScale = Float(params.foregroundSaturationScale)

        return DirectDriveParameters(
            depth: max(0, depthFeet),
            shadowLift: Float(params.shadowAmount),
            highlightProtect: Float(params.highlightAmount),
            contrast: contrastScale,
            saturation: saturationScale,
            sharpenIntensity: Float(params.foregroundSharpenIntensity)
        )
    }
}

enum SemanticForegroundPipeline {
    /// Depth-based red injection → shadow lift → contrast/saturation → unsharp mask.
    static func apply(to image: CIImage, params: DirectDriveParameters) -> CIImage {
        var currentImage = image

        // 1. Depth + saturation warm matrix (uniform CIColorControls saturation amplifies cyan on subjects)
        let depth = CGFloat(max(0, params.depth))
        let satExcess = CGFloat(max(0, params.saturation - 1.0))
        let redBoostFactor = 1.0 + depth * 0.028 + satExcess * 0.14
        let greenScale = max(0.88, 1.0 - depth * 0.0015 - satExcess * 0.04)
        let blueScale = max(0.75, 1.0 - depth * 0.005 - satExcess * 0.12)

        let colorMatrix = CIFilter.colorMatrix()
        colorMatrix.inputImage = currentImage
        colorMatrix.rVector = CIVector(x: redBoostFactor, y: 0, z: 0, w: 0)
        colorMatrix.gVector = CIVector(x: 0, y: greenScale, z: 0, w: 0)
        colorMatrix.bVector = CIVector(x: 0, y: 0, z: blueScale, w: 0)
        colorMatrix.aVector = CIVector(x: 0, y: 0, z: 0, w: 1.0)
        currentImage = colorMatrix.outputImage ?? currentImage

        // 2. Shadow boosting (CIHighlightShadowAdjust) — replaces exposure fusion
        let shadowAdjust = CIFilter.highlightShadowAdjust()
        shadowAdjust.inputImage = currentImage
        shadowAdjust.shadowAmount = params.shadowLift
        shadowAdjust.highlightAmount = 1.0 - (params.highlightProtect * 0.5)
        currentImage = shadowAdjust.outputImage ?? currentImage

        // 3. Contrast + mild uniform saturation (most chroma lift is warm-biased in step 1)
        let controls = CIFilter.colorControls()
        controls.inputImage = currentImage
        controls.contrast = params.contrast
        controls.saturation = 1.0 + (params.saturation - 1.0) * 0.35
        currentImage = controls.outputImage ?? currentImage

        // 4. Crisp edges (CIUnsharpMask)
        let sharpener = CIFilter.unsharpMask()
        sharpener.inputImage = currentImage
        sharpener.radius = 2.0
        sharpener.intensity = params.sharpenIntensity
        currentImage = sharpener.outputImage ?? currentImage

        return currentImage
    }
}
