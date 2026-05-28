//
//  UnderwaterDehazePipeline.swift
//  UnderwaterCorrector
//
//  Underwater dehazing: red-channel / min(R,G) prior with bluish veiling light.
//  Standard min(R,G,B) dark channel is ~zero underwater, so classic DCP had no visible effect.
//

import Metal
import CoreImage

/// CIKernel source shared with UnderwaterDehazeFilter.
enum UnderwaterDehazeKernelSource {
    static let ciKernel = """
    kernel vec4 underwaterDehaze(sampler image, float intensity) {
        vec4 pixel = sample(image, samplerCoord(image));
        pixel = clamp(pixel, 0.0, 1.0);
        float amount = clamp(intensity, 0.0, 1.0);
        if (amount < 0.001) {
            return pixel;
        }

        // Underwater: red attenuates first — min(R,G) responds to veiling, not blue depth.
        float darkChannel = min(pixel.r, pixel.g);
        vec3 airlight = vec3(0.70, 0.80, 0.94);
        float omega = 0.92 * amount;
        float t = 1.0 - omega * (darkChannel / max(airlight.r, 0.05));
        t = clamp(t, 0.12, 1.0);

        vec3 dehazed = (pixel.rgb - airlight) / t + airlight;
        dehazed = clamp(dehazed, 0.0, 1.0);

        // Extra veil pull on dominant blue haze (open water)
        float blueVeil = smoothstep(0.08, 0.35, pixel.b - max(pixel.r, pixel.g));
        dehazed.g = mix(dehazed.g, dehazed.g * 0.96 + dehazed.r * 0.04, blueVeil * amount);
        dehazed.b = mix(dehazed.b, max(dehazed.r, dehazed.g) * 0.97, blueVeil * amount * 0.85);
        dehazed = clamp(dehazed, 0.0, 1.0);

        vec3 out = mix(pixel.rgb, dehazed, amount);
        return vec4(out, pixel.a);
    }
    """
}

// Thread-safe class - can be used from any thread
class UnderwaterDehazePipeline {
    let device: MTLDevice
    let ciContext: CIContext
    let library: MTLLibrary?

    nonisolated(unsafe) private static var kernel: CIKernel? = {
        let compiled = CIKernel(source: UnderwaterDehazeKernelSource.ciKernel)
        if compiled == nil {
            print("UnderwaterDehazePipeline: CIKernel compile failed — using Core Image fallback")
        }
        return compiled
    }()

    init?(device: MTLDevice, ciContext: CIContext, library: MTLLibrary? = nil) {
        self.device = device
        self.ciContext = ciContext
        self.library = library
    }

    nonisolated func apply(to image: CIImage, intensity: CGFloat) -> CIImage {
        guard intensity > 0.01 else {
            return image
        }

        if let kernel = Self.kernel,
           let output = kernel.apply(
               extent: image.extent,
               roiCallback: { _, rect in rect },
               arguments: [image, intensity]
           ),
           !output.extent.isEmpty,
           !output.extent.isInfinite {
            return output
        }

        return applyDehazeFallback(to: image, intensity: intensity)
    }

    nonisolated private func applyDehazeFallback(to image: CIImage, intensity: CGFloat) -> CIImage {
        guard let colorControls = CIFilter(name: "CIColorControls") else {
            return image
        }

        colorControls.setValue(image, forKey: kCIInputImageKey)
        colorControls.setValue((1.0 + intensity * 0.45) as NSNumber, forKey: kCIInputContrastKey)
        colorControls.setValue((1.0 + intensity * 0.15) as NSNumber, forKey: kCIInputSaturationKey)
        colorControls.setValue((intensity * 0.06) as NSNumber, forKey: kCIInputBrightnessKey)

        guard let enhanced = colorControls.outputImage else {
            return image
        }

        guard let colorMatrix = CIFilter(name: "CIColorMatrix") else {
            return blend(original: image, enhanced: enhanced, amount: intensity)
        }

        colorMatrix.setValue(enhanced, forKey: kCIInputImageKey)
        let blueScale = CGFloat(1.0 - intensity * 0.14)
        let greenScale = CGFloat(1.0 - intensity * 0.06)
        let redScale = CGFloat(1.0 + intensity * 0.04)
        colorMatrix.setValue(CIVector(x: redScale, y: 0, z: 0, w: 0), forKey: "inputRVector")
        colorMatrix.setValue(CIVector(x: 0, y: greenScale, z: 0, w: 0), forKey: "inputGVector")
        colorMatrix.setValue(CIVector(x: 0, y: 0, z: blueScale, w: 0), forKey: "inputBVector")
        colorMatrix.setValue(CIVector(x: 0, y: 0, z: 0, w: 1), forKey: "inputAVector")
        colorMatrix.setValue(CIVector(x: 0, y: 0, z: 0, w: 0), forKey: "inputBiasVector")

        guard let dehazed = colorMatrix.outputImage else {
            return blend(original: image, enhanced: enhanced, amount: intensity)
        }

        return blend(original: image, enhanced: dehazed, amount: intensity)
    }

    nonisolated private func blend(original: CIImage, enhanced: CIImage, amount: CGFloat) -> CIImage {
        guard amount < 0.99,
              let blendFilter = CIFilter(name: "CIBlendWithAlphaMask"),
              let constantColor = CIFilter(name: "CIConstantColorGenerator") else {
            return enhanced
        }

        let extent = original.extent
        constantColor.setValue(
            CIColor(red: amount, green: amount, blue: amount, alpha: amount),
            forKey: kCIInputColorKey
        )
        guard let mask = constantColor.outputImage?.cropped(to: extent) else {
            return enhanced
        }

        blendFilter.setValue(original, forKey: kCIInputImageKey)
        blendFilter.setValue(enhanced, forKey: "inputBackgroundImage")
        blendFilter.setValue(mask, forKey: "inputMaskImage")
        return blendFilter.outputImage ?? enhanced
    }
}
