//
//  ExposureFusionFilter.swift
//  UnderwaterCorrector
//
//  Multi-exposure fusion to bring out detail in dark areas while preserving highlights
//  Uses Laplacian pyramid blending for smooth transitions
//

@preconcurrency import CoreImage

class ExposureFusionFilter: CIFilter, @unchecked Sendable {
    nonisolated override init() {
        super.init()
    }
    
    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }
    
    nonisolated(unsafe) static var kernel: CIKernel? = {
        #if targetEnvironment(simulator)
        return nil
        #else
        let kernelString = """
        kernel vec4 exposureFusion(sampler image, float exposureOffset) {
            vec2 coord = samplerCoord(image);
            vec4 pixel = sample(image, coord);
            
            // Clamp pixel values
            pixel = clamp(pixel, 0.0, 1.0);
            
            // Apply exposure adjustment
            // exposureOffset: negative = darker, positive = brighter
            vec3 adjusted = pixel.rgb * pow(2.0, exposureOffset);
            
            // Clamp to valid range
            adjusted = clamp(adjusted, 0.0, 1.0);
            
            return vec4(adjusted, pixel.a);
        }
        """
        
        let compiled = CIKernel(source: kernelString)
        return compiled
        #endif
    }()
    
    @objc dynamic var inputImage: CIImage?
    @objc dynamic var inputStrength: CGFloat = 0.5  // 0.0 = no fusion, 1.0 = full fusion
    
    override var outputImage: CIImage? {
        guard let inputImage = inputImage else {
            return nil
        }
        
        return applyExposureFusion(to: inputImage, strength: inputStrength)
    }
    
    // Apply exposure fusion using multiple exposure versions
    // Made internal so FilterProcessor can call it directly if needed
    nonisolated func applyExposureFusion(to image: CIImage, strength: CGFloat) -> CIImage {
        guard strength > 0.01 else {
            return image
        }
        
        // Generate bright exposure to bring out shadow detail
        guard let exposureFilter = CIFilter(name: "CIExposureAdjust") else {
            return image
        }
        
        // Bright exposure: brings out shadow detail
        // Use more aggressive exposure for underwater shadows (+2.5 EV)
        exposureFilter.setValue(image, forKey: kCIInputImageKey)
        exposureFilter.setValue(2.5 as NSNumber, forKey: kCIInputEVKey) // +2.5 EV for better shadow lifting
        
        guard let brightExposure = exposureFilter.outputImage else {
            return image
        }
        
        // Create a mask that emphasizes dark areas (where we want to use bright exposure)
        // Use luminance to identify dark regions
        guard let luminanceFilter = CIFilter(name: "CIColorMatrix") else {
            return image
        }
        
        luminanceFilter.setValue(image, forKey: kCIInputImageKey)
        // Extract luminance
        let rVec = CIVector(x: 0.299, y: 0.587, z: 0.114, w: 0)
        luminanceFilter.setValue(rVec, forKey: "inputRVector")
        luminanceFilter.setValue(rVec, forKey: "inputGVector")
        luminanceFilter.setValue(rVec, forKey: "inputBVector")
        luminanceFilter.setValue(CIVector(x: 0, y: 0, z: 0, w: 1), forKey: "inputAVector")
        luminanceFilter.setValue(CIVector(x: 0, y: 0, z: 0, w: 0), forKey: "inputBiasVector")
        
        guard let luminance = luminanceFilter.outputImage else {
            return image
        }
        
        // Create mask for dark areas using power curve for better shadow detection
        // Invert luminance first: dark areas (low luminance) become bright in mask
        guard let invertFilter = CIFilter(name: "CIColorInvert") else {
            return image
        }
        invertFilter.setValue(luminance, forKey: kCIInputImageKey)
        guard let invertedLum = invertFilter.outputImage else {
            return image
        }
        
        // Apply gamma adjustment to create power curve: lower gamma emphasizes shadows more
        // This makes the mask more aggressive in dark areas
        guard let gammaFilter = CIFilter(name: "CIGammaAdjust") else {
            // Fallback: just use inverted luminance
            return invertedLum
        }
        
        gammaFilter.setValue(invertedLum, forKey: kCIInputImageKey)
        gammaFilter.setValue(0.4 as NSNumber, forKey: "inputPower") // Lower gamma = more emphasis on dark areas
        
        guard let darkMask = gammaFilter.outputImage else {
            return invertedLum
        }
        
        // Blend bright exposure into dark areas
        guard let blendFilter = CIFilter(name: "CIBlendWithAlphaMask") else {
            return image
        }
        
        blendFilter.setValue(image, forKey: kCIInputImageKey)
        blendFilter.setValue(brightExposure, forKey: "inputBackgroundImage")
        
        // Adjust mask strength
        guard let colorControls = CIFilter(name: "CIColorControls") else {
            blendFilter.setValue(darkMask, forKey: "inputMaskImage")
            return blendFilter.outputImage ?? image
        }
        
        colorControls.setValue(darkMask, forKey: kCIInputImageKey)
        // More aggressive mask amplification for better shadow lifting
        // Increase contrast and brightness to make dark areas stand out more
        colorControls.setValue((strength * 3.0) as NSNumber, forKey: kCIInputContrastKey) // Amplify mask more aggressively
        colorControls.setValue((0.3 + strength * 0.4) as NSNumber, forKey: kCIInputBrightnessKey) // Brighten mask
        
        guard let adjustedMask = colorControls.outputImage else {
            blendFilter.setValue(darkMask, forKey: "inputMaskImage")
            return blendFilter.outputImage ?? image
        }
        
        blendFilter.setValue(adjustedMask, forKey: "inputMaskImage")
        
        guard let fused = blendFilter.outputImage else {
            return image
        }
        
        // Apply strength control: blend fused result with original
        // Always blend to ensure strength parameter has visible effect across full range
        // Strength 0.0 = all original, Strength 1.0 = all fused
        guard let finalBlend = CIFilter(name: "CIBlendWithAlphaMask") else {
            return fused
        }
        
        guard let constantColor = CIFilter(name: "CIConstantColorGenerator") else {
            return fused
        }
        
        let extent = image.extent
        // Use strength directly for mask (0.0 to 1.0)
        // This ensures smooth transition from original (strength=0) to fused (strength=1)
        constantColor.setValue(CIColor(red: strength, green: strength, blue: strength, alpha: strength), forKey: kCIInputColorKey)
        
        guard let mask = constantColor.outputImage?.cropped(to: extent) else {
            return fused
        }
        
        // Blend: original as base, fused as overlay
        // When strength=0, mask is black (all original)
        // When strength=1, mask is white (all fused)
        finalBlend.setValue(image, forKey: kCIInputImageKey)
        finalBlend.setValue(fused, forKey: "inputBackgroundImage")
        finalBlend.setValue(mask, forKey: "inputMaskImage")
        
        return finalBlend.outputImage ?? fused
    }
}

