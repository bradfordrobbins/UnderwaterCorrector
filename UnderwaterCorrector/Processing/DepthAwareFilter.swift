//
//  DepthAwareFilter.swift
//  UnderwaterCorrector
//
//  Custom Core Image filter for depth-aware RGB correction with Metal kernel
//

import CoreImage

class DepthAwareFilter: CIFilter {
    nonisolated(unsafe) static var kernel: CIKernel? = {
        let kernelString = """
        kernel vec4 depthAwareCorrection(sampler image, float autoStrength, float depthStrength) {
            vec2 coord = samplerCoord(image);
            vec4 pixel = sample(image, coord);
            
            // --- 1. UDCP Base Calculation ---
            float maxGB = max(pixel.g, pixel.b);
            float redDeficiency = maxGB - pixel.r;
            
            // --- 2. THE LOCKOUT MASKS (Aggressive) ---
            
            // A. The Blue Lock (Strict)
            // Deep water is Blue dominant (B > G). Reefs/Rocks are Green/Yellow dominant (G > B).
            // If Blue is just 1% stronger than Green, kill the correction immediately.
            float blueRatio = pixel.b / max(pixel.g, 0.001);
            float blueLock = 1.0 - smoothstep(1.0, 1.05, blueRatio);
            
            // B. The Saturation Lock (Fixes Cyan Water)
            // Water is colorful (High Saturation). Dead coral/rock is dull (Low Saturation).
            // We only want to add color to the DULL parts.
            float maxCh = max(pixel.r, max(pixel.g, pixel.b));
            float minCh = min(pixel.r, min(pixel.g, pixel.b));
            float sat = (maxCh - minCh) / max(maxCh, 0.001);
            
            // If saturation is > 30%, fade out the correction.
            float satLock = 1.0 - smoothstep(0.2, 0.5, sat);
            
            // C. The Standard Masks (Shadow/Highlight)
            float shadowMask = smoothstep(0.10, 0.30, maxGB);
            
            // C. Highlight Mask (The "Yellow Fish" Fix)
            // Old Logic: Blocked anything bright. This killed the Yellow Fish.
            // New Logic: Only block things that are Bright AND Grey (Low Saturation).
            
            // 1. Calculate Saturation (reuse from satLock calculation above)
            // sat is already calculated above for satLock
            
            // 2. Identify "Bright" pixels (potential sand OR fish)
            float isBright = smoothstep(0.65, 0.95, maxGB);
            
            // 3. Identify "Grey" pixels (sand/foam)
            // Fish are colorful (Sat > 0.3). Sand is dull (Sat < 0.2).
            float isGrey = 1.0 - smoothstep(0.2, 0.4, sat);
            
            // 4. Combine: Mask = 0 ONLY if it is Bright AND Grey.
            // If it's a bright yellow fish (High Sat), isGrey is 0, so isSand is 0, so Mask is 1.0 (Corrected).
            float isSand = isBright * isGrey;
            float highlightMask = 1.0 - isSand;
            
            // --- 3. COMBINE MASKS ---
            // The filter now only runs if ALL conditions are met:
            // Not too dark, Not too bright, NOT Blue dominant, and NOT Vivid.
            float depthMap = shadowMask * highlightMask * blueLock * satLock;
            
            // Apply deficiency check last (scalar)
            depthMap *= smoothstep(0.1, 0.4, redDeficiency);
            
            // --- 4. APPLY CORRECTION ---
            float strength = (depthStrength / 100.0) * (autoStrength / 100.0);
            
            // Red Gain
            float redGain = 1.0 + (strength * depthMap * 0.35);
            
            // Noise Gate (Protect dark shadows from rusty noise)
            float noiseGate = smoothstep(0.02, 0.08, pixel.r);
            redGain = mix(1.0, redGain, noiseGate);
            
            // Green Limit (Physics Clamp)
            float proposedRed = pixel.r * redGain;
            float maxAllowedRed = pixel.g * 1.05; 
            if (proposedRed > maxAllowedRed) {
                redGain = maxAllowedRed / (pixel.r + 0.0001);
            }
            
            vec3 corrected = vec3(
                pixel.r * redGain,
                pixel.g * (1.0 + strength * depthMap * 0.1),
                pixel.b * (1.0 - strength * depthMap * 0.15)
            );
            
            return vec4(clamp(corrected, 0.0, 1.0), pixel.a);
        }
        """
        
        // Note: CIKernel(source:) is deprecated but still functional
        // Alternative would be Metal shaders, but CIKernel works for Core Image integration
        // To suppress the deprecation warning, define CI_SILENCE_GL_DEPRECATION in build settings
        // or use: #define CI_SILENCE_GL_DEPRECATION before import CoreImage
        let compiled = CIKernel(source: kernelString)
        if compiled == nil {
            print("DepthAwareFilter: WARNING - Failed to compile Metal kernel, will use fallback")
        }
        return compiled
    }()
    
    @objc dynamic var inputImage: CIImage?
    @objc dynamic var inputAutoStrength: CGFloat = 50.0
    @objc dynamic var inputDepthStrength: CGFloat = 50.0
    
    override var outputImage: CIImage? {
        guard let inputImage = inputImage,
              let kernel = DepthAwareFilter.kernel else {
            return inputImage
        }
        
        return kernel.apply(
            extent: inputImage.extent,
            roiCallback: { _, rect in
                return rect
            },
            arguments: [
                inputImage,
                inputAutoStrength,
                inputDepthStrength
            ]
        )
    }
    
    // Placeholder - simplified version using existing filters
    static func applySimplified(to image: CIImage, autoStrength: Double, depthStrength: Double) -> CIImage {
        // Current implementation uses simplified approach in FilterProcessor
        // Full Metal kernel implementation will replace this
        return image
    }
}

