//
//  SemanticMaskTemporalSmoother.swift
//  UnderwaterCorrector
//
//  Exponential moving average on Vision masks to reduce temporal flicker in video.
//

import CoreImage
import CoreImage.CIFilterBuiltins

/// Blends successive keyframe masks so edges do not pulse frame-to-frame.
final class SemanticMaskTemporalSmoother {
    /// Weight of the incoming keyframe mask (0…1). Lower = smoother, slower to adapt.
    var blendAlpha: CGFloat = 0.35

    private var previousMask: CIImage?

    func reset() {
        previousMask = nil
    }

    /// Aligns `newMask` to `extent`, EMA-blends with the prior mask, and stores the result.
    func integrate(newMask: CIImage, extent: CGRect) -> CIImage {
        let aligned = SemanticMaskProvider.scaleMask(newMask, to: extent.size)
            .cropped(to: CGRect(origin: .zero, size: extent.size))

        guard let previous = previousMask else {
            previousMask = aligned
            return aligned
        }

        let alpha = min(1, max(0, blendAlpha))
        let blended = Self.blendEMA(previous: previous, new: aligned, alpha: alpha, extent: extent)
        previousMask = blended
        return blended
    }

    private static func blendEMA(
        previous: CIImage,
        new: CIImage,
        alpha: CGFloat,
        extent: CGRect
    ) -> CIImage {
        let oldWeight = 1.0 - alpha

        let scaleNew = CIFilter.colorMatrix()
        scaleNew.inputImage = new
        scaleNew.rVector = CIVector(x: alpha, y: 0, z: 0, w: 0)
        scaleNew.gVector = CIVector(x: 0, y: alpha, z: 0, w: 0)
        scaleNew.bVector = CIVector(x: 0, y: 0, z: alpha, w: 0)
        scaleNew.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)

        let scaleOld = CIFilter.colorMatrix()
        scaleOld.inputImage = previous
        scaleOld.rVector = CIVector(x: oldWeight, y: 0, z: 0, w: 0)
        scaleOld.gVector = CIVector(x: 0, y: oldWeight, z: 0, w: 0)
        scaleOld.bVector = CIVector(x: 0, y: 0, z: oldWeight, w: 0)
        scaleOld.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)

        guard let weightedNew = scaleNew.outputImage,
              let weightedOld = scaleOld.outputImage else {
            return new
        }

        let add = CIFilter.additionCompositing()
        add.inputImage = weightedNew
        add.backgroundImage = weightedOld
        return add.outputImage?.cropped(to: extent) ?? new
    }
}
