//
//  DisplayGammaTone.swift
//  UnderwaterCorrector
//
//  Tone adjustments that should pivot on perceptual mid-grey. The CIContext
//  works in linear sRGB, where CIColorControls' contrast pivot (0.5) sits at
//  ~73% display brightness and mostly darkens dark underwater frames. These
//  helpers wrap the adjustment in a linear → sRGB → linear round trip.
//

import CoreImage
import CoreImage.CIFilterBuiltins

enum DisplayGammaTone {
    /// Contrast about display mid-grey. `contrast` 1.0 = no change.
    static func applyContrast(to image: CIImage, contrast: Float) -> CIImage {
        guard abs(contrast - 1.0) > 0.002 else { return image }

        let toDisplay = CIFilter.linearToSRGBToneCurve()
        toDisplay.inputImage = image
        guard let display = toDisplay.outputImage else { return image }

        let controls = CIFilter.colorControls()
        controls.inputImage = display
        controls.contrast = contrast
        controls.saturation = 1.0
        controls.brightness = 0.0
        guard let adjusted = controls.outputImage else { return image }

        let toLinear = CIFilter.sRGBToneCurveToLinear()
        toLinear.inputImage = adjusted
        return toLinear.outputImage ?? image
    }

    /// Shadow lift / highlight protect (CIHighlightShadowAdjust). Radius 0 keeps it a
    /// per-pixel tone curve (no local-contrast halos).
    static func applyShadowHighlight(
        to image: CIImage,
        shadowLift: Float,
        highlightProtect: Float
    ) -> CIImage {
        let highlightAmount = 1.0 - highlightProtect * 0.5
        guard shadowLift > 0.002 || abs(highlightAmount - 1.0) > 0.002 else { return image }
        let filter = CIFilter.highlightShadowAdjust()
        filter.inputImage = image
        filter.shadowAmount = shadowLift
        filter.highlightAmount = highlightAmount
        filter.radius = 0
        return filter.outputImage ?? image
    }
}
