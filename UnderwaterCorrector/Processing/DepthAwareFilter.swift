//
//  DepthAwareFilter.swift
//  UnderwaterCorrector
//
//  Custom Core Image filter for depth-aware RGB correction with Metal kernel
//

import CoreImage

class DepthAwareFilter: CIFilter {
    nonisolated(unsafe) static var legacyKernel: CIKernel? = {
        compileKernel(source: legacyKernelSource, label: "legacy")
    }()

    nonisolated(unsafe) static var foregroundAggressiveKernel: CIKernel? = {
        compileKernel(source: foregroundAggressiveKernelSource, label: "foregroundAggressive")
    }()

    static func kernel(for mode: DepthAwareMode) -> CIKernel? {
        switch mode {
        case .legacyHeuristic:
            return legacyKernel
        case .foregroundAggressive:
            return foregroundAggressiveKernel ?? legacyKernel
        }
    }

    private static let legacyKernelSource = """
        kernel vec4 depthAwareCorrection(sampler image, float autoStrength, float depthStrength) {
            vec2 coord = samplerCoord(image);
            vec4 pixel = sample(image, coord);

            float maxGB = max(pixel.g, pixel.b);
            float redDeficiency = maxGB - pixel.r;

            float blueRatio = pixel.b / max(pixel.g, 0.001);
            float blueLock = 1.0 - smoothstep(1.0, 1.05, blueRatio);

            float maxCh = max(pixel.r, max(pixel.g, pixel.b));
            float minCh = min(pixel.r, min(pixel.g, pixel.b));
            float sat = (maxCh - minCh) / max(maxCh, 0.001);
            float satLock = 1.0 - smoothstep(0.2, 0.5, sat);

            float shadowMask = smoothstep(0.10, 0.30, maxGB);

            float isBright = smoothstep(0.65, 0.95, maxGB);
            float isGrey = 1.0 - smoothstep(0.2, 0.4, sat);
            float isSand = isBright * isGrey;
            float highlightMask = 1.0 - isSand;

            float depthMap = shadowMask * highlightMask * blueLock * satLock;
            depthMap *= smoothstep(0.1, 0.4, redDeficiency);

            float strength = (depthStrength / 100.0) * (autoStrength / 100.0);
            float redGain = 1.0 + (strength * depthMap * 0.35);

            float noiseGate = smoothstep(0.02, 0.08, pixel.r);
            redGain = mix(1.0, redGain, noiseGate);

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

    /// Foreground path: no blue lock, saturation lock, or green-limit clamp.
    private static let foregroundAggressiveKernelSource = """
        kernel vec4 depthAwareForeground(sampler image, float autoStrength, float depthStrength) {
            vec2 coord = samplerCoord(image);
            vec4 pixel = sample(image, coord);

            float maxGB = max(pixel.g, pixel.b);
            float redDeficiency = maxGB - pixel.r;

            float shadowMask = smoothstep(0.08, 0.28, maxGB);

            float maxCh = max(pixel.r, max(pixel.g, pixel.b));
            float minCh = min(pixel.r, min(pixel.g, pixel.b));
            float sat = (maxCh - minCh) / max(maxCh, 0.001);
            float isBright = smoothstep(0.70, 0.98, maxGB);
            float isGrey = 1.0 - smoothstep(0.2, 0.4, sat);
            float highlightMask = 1.0 - (isBright * isGrey);

            float depthMap = shadowMask * highlightMask;
            depthMap *= smoothstep(0.05, 0.35, redDeficiency);

            float maxRG = max(pixel.r, pixel.g);
            float blueDom = smoothstep(0.05, 0.20, pixel.b - maxRG);
            float litWater = smoothstep(0.10, 0.28, pixel.b);
            float warmth = pixel.r - pixel.b;
            float waterPocket = blueDom * litWater * (1.0 - smoothstep(0.06, 0.20, warmth));
            depthMap *= (1.0 - waterPocket * 0.92);

            float strength = (depthStrength / 100.0) * (autoStrength / 100.0);
            float redGain = 1.0 + (strength * depthMap * 0.55);

            float noiseGate = smoothstep(0.015, 0.06, pixel.r);
            redGain = mix(1.0, redGain, noiseGate);

            vec3 corrected = vec3(
                pixel.r * redGain,
                pixel.g * (1.0 + strength * depthMap * 0.12),
                pixel.b * (1.0 - strength * depthMap * 0.08)
            );

            return vec4(clamp(corrected, 0.0, 1.0), pixel.a);
        }
        """

    private static func compileKernel(source: String, label: String) -> CIKernel? {
        let compiled = CIKernel(source: source)
        if compiled == nil {
            print("DepthAwareFilter: WARNING - Failed to compile \(label) kernel")
        }
        return compiled
    }

    @objc dynamic var inputImage: CIImage?
    @objc dynamic var inputAutoStrength: CGFloat = 50.0
    @objc dynamic var inputDepthStrength: CGFloat = 50.0
    @objc dynamic var inputMode: Int = 0

    override var outputImage: CIImage? {
        guard let inputImage = inputImage else { return nil }
        let mode: DepthAwareMode = inputMode == 1 ? .foregroundAggressive : .legacyHeuristic
        return Self.apply(
            to: inputImage,
            autoStrength: inputAutoStrength,
            depthStrength: inputDepthStrength,
            mode: mode
        )
    }

    static func apply(
        to image: CIImage,
        autoStrength: CGFloat,
        depthStrength: CGFloat,
        mode: DepthAwareMode = .legacyHeuristic
    ) -> CIImage? {
        guard let kernel = kernel(for: mode) else { return image }
        return kernel.apply(
            extent: image.extent,
            roiCallback: { _, rect in rect },
            arguments: [image, autoStrength, depthStrength]
        )
    }

    static func applySimplified(to image: CIImage, autoStrength: Double, depthStrength: Double) -> CIImage {
        image
    }
}

// Backward compatibility for existing references.
extension DepthAwareFilter {
    nonisolated(unsafe) static var kernel: CIKernel? { legacyKernel }
}
