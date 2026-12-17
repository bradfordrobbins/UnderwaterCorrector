//
//  FilterProcessor.swift
//  UnderwaterCorrector
//
//  Core Image processing pipeline with auto white balance and CLAHE
//

import Foundation
import CoreImage
import UIKit
import Metal
import MetalKit

// Thread-safe singleton for image processing (matches fastphoto2pdf pattern)
// Not ObservableObject - has no @Published properties and doesn't need SwiftUI integration
// Not actor-isolated, so can be safely accessed from any thread
class FilterProcessor {
    nonisolated private static let depthDiagnosticsState = DepthAwareDiagnosticsState()
    nonisolated static let shared = FilterProcessor()
    
    // Metal infrastructure for direct GPU processing
    nonisolated private let device: MTLDevice
    nonisolated private let commandQueue: MTLCommandQueue
    nonisolated private let library: MTLLibrary  // Required for Metal shaders
    
    // Create CIContext with Metal device for efficient GPU processing
    // Core Image will automatically handle color space conversions
    // This preserves correct colors for both photos and videos
    nonisolated private let context: CIContext
    
    // Metal pipelines for complex filters
    // These are thread-safe classes that can be safely accessed from any thread
    nonisolated private let exposureFusionPipeline: ExposureFusionPipeline
    nonisolated private let clahePipeline: CLAHEPipeline
    nonisolated private let dehazePipeline: UnderwaterDehazePipeline
    // Color conversion pipeline states (RGB ↔ LAB)
    nonisolated(unsafe) private var rgbToLabState: MTLComputePipelineState?
    nonisolated(unsafe) private var labToRgbState: MTLComputePipelineState?
    nonisolated(unsafe) private var splitLabState: MTLComputePipelineState?
    nonisolated(unsafe) private var mergeLabState: MTLComputePipelineState?
    nonisolated(unsafe) private var addWeightedState: MTLComputePipelineState?
    
    // Luminance preservation kernel
    nonisolated private let luminancePreservationKernel: CIColorKernel?
    nonisolated private let smartVibranceKernel: CIColorKernel?
    nonisolated private let shadowProtectedGainsKernel: CIColorKernel?
    nonisolated private let openWaterClarityKernel: CIColorKernel?
    
    private init() {
        // Initialize Metal device and command queue
        guard let device = MTLCreateSystemDefaultDevice(),
              let commandQueue = device.makeCommandQueue() else {
            fatalError("Metal is not supported on this device")
        }
        
        self.device = device
        self.commandQueue = commandQueue
        
        // Load Metal library - required for Metal shaders
        do {
            self.library = try device.makeDefaultLibrary(bundle: .main)
        } catch {
            // Fallback to default library
            guard let defaultLibrary = device.makeDefaultLibrary() else {
                fatalError("Failed to create Metal library")
            }
            self.library = defaultLibrary
        }
        
        // Create CIContext with Metal device
        self.context = CIContext(mtlDevice: device, options: [
            .workingColorSpace: CGColorSpace(name: CGColorSpace.linearSRGB)!
        ])
        
        // Initialize color conversion pipeline states
        do {
            if let rgbToLabFunc = library.makeFunction(name: "rgb_to_lab"),
               let labToRgbFunc = library.makeFunction(name: "lab_to_rgb"),
               let splitLabFunc = library.makeFunction(name: "splitLabChannels"),
               let mergeLabFunc = library.makeFunction(name: "mergeLabChannels"),
               let addWeightedFunc = library.makeFunction(name: "addWeighted") {
                self.rgbToLabState = try device.makeComputePipelineState(function: rgbToLabFunc)
                self.labToRgbState = try device.makeComputePipelineState(function: labToRgbFunc)
                self.splitLabState = try device.makeComputePipelineState(function: splitLabFunc)
                self.mergeLabState = try device.makeComputePipelineState(function: mergeLabFunc)
                self.addWeightedState = try device.makeComputePipelineState(function: addWeightedFunc)
            }
        } catch {
            print("FilterProcessor: Failed to create color conversion pipeline states: \(error)")
        }
        
        // Initialize pipelines eagerly (main-actor isolated init calls must happen during initialization)
        guard let efPipeline = ExposureFusionPipeline(device: device, library: library),
              let clahePipeline = CLAHEPipeline(device: device, library: library),
              let dehazePipeline = UnderwaterDehazePipeline(device: device, ciContext: context, library: library) else {
            fatalError("Failed to create Metal pipelines")
        }
        self.exposureFusionPipeline = efPipeline
        self.clahePipeline = clahePipeline
        self.dehazePipeline = dehazePipeline
        
        // Initialize Luminance Preservation Kernel (Clamped Version)
        let luminanceKernelString = """
            kernel vec4 clampedLuminanceRecovery(__sample origAvg, __sample corrAvg, __sample currPixel) {
                
                // 1. Measure Luma
                float yOrig = dot(origAvg.rgb, vec3(0.2126, 0.7152, 0.0722));
                float yCorr = dot(corrAvg.rgb, vec3(0.2126, 0.7152, 0.0722));
                
                // 1. Let bright lights stay bright. No more 0.90 cap.
                float safeCorr = max(yCorr, 0.01);
                float gain = yOrig / safeCorr;
                
                // 2. Allow a slightly higher boost for flashlights
                gain = clamp(gain, 1.0, 1.8);
                
                // Measure current pixel brightness
                float pixelLuma = dot(currPixel.rgb, vec3(0.2126, 0.7152, 0.0722));
                
                // 3. Relax the highlight rolloff so bright lit areas keep their punch
                float highlightSafety = 1.0 - smoothstep(0.60, 0.95, pixelLuma);
                
                // 3. THE FIX: Shadow Pin (Protect Darks)
                // If the pixel is very dark (< 0.15), fade the gain multiplier back to 1.0.
                // This stops the algorithm from illuminating caves and crevices.
                float shadowPin = smoothstep(0.02, 0.15, pixelLuma);
                
                // Apply both protections to the gain multiplier
                float finalGain = mix(1.0, gain, highlightSafety * shadowPin);
                
                vec3 finalRGB = currPixel.rgb * finalGain;
                
                // Black-point on luminance only (per-channel subtract causes red halos on blacks).
                float blackPoint = 0.04;
                float luma = dot(finalRGB, vec3(0.2126, 0.7152, 0.0722));
                float liftedLuma = max(0.0, luma - blackPoint) / (1.0 - blackPoint);
                float scale = (luma > 1e-5) ? (liftedLuma / luma) : 1.0;
                finalRGB = clamp(finalRGB * scale, 0.0, 1.0);

                return vec4(finalRGB, currPixel.a);
            }
        """
        // Initialize Smart Vibrance Kernel
        let vibranceKernelString = """
            kernel vec4 smartUnderwaterVibrance(__sample currPixel, float boostAmount, float waterAttenuation) {
                vec3 rgb = currPixel.rgb;
                float luma = dot(rgb, vec3(0.2126, 0.7152, 0.0722));
                
                // Isolate the color (chroma)
                vec3 chroma = rgb - vec3(luma);
                
                // 1. THE WATER MASK
                // Calculate how "Blue" the pixel is.
                // If Blue is much higher than Red and Green, it's open water.
                float maxRG = max(rgb.r, rgb.g);
                float waterMask = smoothstep(0.0, 0.15, rgb.b - maxRG);
                
                // 2. THE NEON GUARD
                // Calculate how saturated the pixel currently is.
                // We don't want to blow out colors that are already vivid.
                float currentSat = max(max(rgb.r, rgb.g), rgb.b) - min(min(rgb.r, rgb.g), rgb.b);
                float satProtection = smoothstep(0.55, 0.9, currentSat);
                
                // 3. CALCULATE SMART BOOST
                float boostScale = 1.8;
                float finalBoost = boostAmount * boostScale * (1.0 - (waterMask * waterAttenuation)) * (1.0 - satProtection);
                
                // Apply the boost
                vec3 finalColor = vec3(luma) + (chroma * (1.0 + finalBoost));
                
                return vec4(clamp(finalColor, 0.0, 1.0), currPixel.a);
            }
        """
        self.luminancePreservationKernel = CIColorKernel(source: luminanceKernelString)
        self.smartVibranceKernel = CIColorKernel(source: vibranceKernelString)
        if self.smartVibranceKernel == nil {
            print("FilterProcessor: Failed to compile Smart Vibrance kernel")
        }
        
        let shadowGainsKernelString = """
            kernel vec4 shadowProtectedGains(__sample pixel, float redGain, float greenGain, float blueGain) {
                vec3 rgb = pixel.rgb;
                float luma = dot(rgb, vec3(0.2126, 0.7152, 0.0722));
                float mask = smoothstep(0.0, 0.12, luma);
                vec3 gains = mix(vec3(1.0), vec3(redGain, greenGain, blueGain), mask);
                return vec4(clamp(rgb * gains, 0.0, 1.0), pixel.a);
            }
        """
        self.shadowProtectedGainsKernel = CIColorKernel(source: shadowGainsKernelString)
        
        let openWaterClarityKernelString = """
            kernel vec4 openWaterClarity(__sample pixel, float strength) {
                vec3 rgb = pixel.rgb;
                float luma = dot(rgb, vec3(0.2126, 0.7152, 0.0722));
                float maxRG = max(rgb.r, rgb.g);
                float sat = max(max(rgb.r, rgb.g), rgb.b) - min(min(rgb.r, rgb.g), rgb.b);
                float warmth = (rgb.r - rgb.b) + 0.35 * (rgb.g - rgb.b);

                // Open water: blue-dominant OR cyan/green veiling (common after dehaze/WB).
                float blueWater = smoothstep(0.02, 0.18, rgb.b - maxRG);
                float cyanWater = smoothstep(0.03, 0.20, rgb.g - rgb.r) * (1.0 - smoothstep(0.30, 0.55, sat));
                float waterMask = max(blueWater, cyanWater * 0.9);

                float subjectGuard = max(
                    smoothstep(0.24, 0.58, sat),
                    smoothstep(0.06, 0.20, warmth)
                );
                float openWater = waterMask * (1.0 - subjectGuard) * clamp(strength, 0.0, 1.0);

                vec3 neutral = vec3(luma * 1.02, luma * 0.99, luma * 0.92);
                vec3 cleared = mix(rgb, neutral, openWater * 0.62);
                float targetB = max(cleared.r, cleared.g) * 0.96;
                cleared.b = mix(cleared.b, targetB, openWater * 0.55);

                return vec4(clamp(cleared, 0.0, 1.0), pixel.a);
            }
        """
        self.openWaterClarityKernel = CIColorKernel(source: openWaterClarityKernelString)
        if self.openWaterClarityKernel == nil {
            print("FilterProcessor: Failed to compile Open Water Clarity kernel")
        }
    }
    
    // Pipeline getters - just return the initialized pipelines
    nonisolated private func getExposureFusionPipeline() -> ExposureFusionPipeline {
        return exposureFusionPipeline
    }
    
    nonisolated private func getCLAHEPipeline() -> CLAHEPipeline {
        return clahePipeline
    }
    
    nonisolated private func getDehazePipeline() -> UnderwaterDehazePipeline {
        return dehazePipeline
    }
    
    nonisolated var depthAwareFallbackActive: Bool {
        Self.depthDiagnosticsState.get()
    }
    
    nonisolated private func setDepthAwareFallbackActive(_ flag: Bool) {
        Self.depthDiagnosticsState.set(flag)
    }
    
    func processImage(
        _ image: UIImage,
        parameters: FilterParameters,
        options: FilterOptions = .default,
        semanticMask: CIImage? = nil,
        semanticCompositeMask: CIImage? = nil,
        progress: (@Sendable (String) -> Void)? = nil
    ) async throws -> UIImage {
        // Process on background thread
        return try await Task.detached(priority: .userInitiated) { () throws -> UIImage in
            let processor = self
            let debugEnabled = options.debugGPU
            let report: (String) -> Void = { message in
                progress?(message)
                if debugEnabled {
                    print("FilterProcessor: \(message)")
                }
            }
            // Create CIImage from UIImage with color space preservation
            guard let cgImage = image.cgImage else {
                throw FilterError.invalidImage
            }
            
            let sourceColorSpace = cgImage.colorSpace
                ?? CGColorSpace(name: CGColorSpace.displayP3)
                ?? CGColorSpace(name: CGColorSpace.sRGB)!
            let ciImage = CIImage(cgImage: cgImage, options: [.colorSpace: sourceColorSpace])
            
            // Store original extent - this is critical for proper rendering
            let originalExtent = ciImage.extent
            
            guard !originalExtent.isEmpty && originalExtent.isInfinite == false else {
                throw FilterError.invalidImage
            }
            
            var processedImage = ciImage
            
            // Helper to convert CIImage to UIImage for preview
            func convertToUIImage(_ ciImage: CIImage) throws -> UIImage {
                // Validate extent before rendering
                let renderExtent = ciImage.extent
                guard !renderExtent.isEmpty && !renderExtent.isInfinite else {
                    // Fallback to original extent if processed image extent is invalid
                    guard !originalExtent.isEmpty && !originalExtent.isInfinite else {
                        throw FilterError.imageProcessingFailed
                    }
                    guard let cgImage = processor.context.createCGImage(ciImage, from: originalExtent) else {
                    throw FilterError.imageProcessingFailed
                }
                return UIImage(cgImage: cgImage)
            }
            
                // Use the image's own extent if valid
                guard let cgImage = processor.context.createCGImage(ciImage, from: renderExtent) else {
                    // Fallback to original extent if rendering fails
                    guard !originalExtent.isEmpty && !originalExtent.isInfinite else {
                        throw FilterError.imageProcessingFailed
                    }
                    guard let fallbackCGImage = processor.context.createCGImage(ciImage, from: originalExtent) else {
                        throw FilterError.imageProcessingFailed
                    }
                    return UIImage(cgImage: fallbackCGImage)
                }
                return UIImage(cgImage: cgImage)
            }
            
            // Apply filter pipeline in optimal order (matching fastphoto2pdf):
            // 0. Pre-processing: Denoise to clean input for UDCP (simple edge-preserving)
            // 1. Noise reduction (RGB) - guided filter if enabled
            // 2. Dehazing (RGB) - underwater-specific, BEFORE LAB conversion
            // 3. RGB → LAB conversion (single conversion)
            
            processedImage = processor.processUnified(
                image: ciImage,
                parameters: parameters,
                options: options,
                subjectMask: processor.usableSubjectMask(semanticMask, options: options),
                compositeMask: semanticCompositeMask,
                report: report,
                debugEnabled: debugEnabled
            )
            
            // Convert back to UIImage using original extent (not processedImage.extent which might be infinite)
            // Let Core Image handle color space automatically for best results
            // Validate extent before rendering
            report("Rendering output")
            let finalExtent = processedImage.extent
            let renderExtent: CGRect
            if !finalExtent.isEmpty && !finalExtent.isInfinite && finalExtent.width <= 10000 && finalExtent.height <= 10000 {
                renderExtent = finalExtent
            } else {
                // Fallback to original extent if processed extent is invalid
                renderExtent = originalExtent
            }
            
            guard !renderExtent.isEmpty && !renderExtent.isInfinite else {
                throw FilterError.imageProcessingFailed
            }
            
            let outputColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
            guard let outputCGImage = processor.context.createCGImage(
                processedImage,
                from: renderExtent,
                format: .RGBA8,
                colorSpace: outputColorSpace
            ) else {
                throw FilterError.imageProcessingFailed
            }
            
            // Create UIImage and verify it's valid
            let outputImage = UIImage(cgImage: outputCGImage)
            if outputImage.size.width == 0 || outputImage.size.height == 0 {
                throw FilterError.imageProcessingFailed
            }
            
            return outputImage
        }.value
    }
    
    // Helper to ensure CIImage has finite extent
    nonisolated private func ensureFiniteExtent(_ image: CIImage, fallback: CGRect) -> CIImage {
        // Check if extent is infinite or empty
        if image.extent.isInfinite || image.extent.isEmpty {
            // Crop to fallback extent
            return image.cropped(to: fallback)
        }
        return image
    }

    // Guard against GPU hangs on device by timing out command buffers.
    nonisolated private func commitAndWait(_ commandBuffer: MTLCommandBuffer, label: String, debugEnabled: Bool = false) -> Bool {
        commandBuffer.label = label
        let semaphore = DispatchSemaphore(value: 0)
        commandBuffer.addCompletedHandler { _ in
            semaphore.signal()
        }
        if debugEnabled {
            print("FilterProcessor: Command buffer commit (\(label))")
        }
        commandBuffer.commit()

        // iOS GPUs can stall on large workloads; fail fast to avoid infinite spinners.
        let timeout: DispatchTime = .now() + 8
        if semaphore.wait(timeout: timeout) == .timedOut {
            print("FilterProcessor: Command buffer timed out (\(label))")
            return false
        }

        if commandBuffer.status == .error {
            let message = commandBuffer.error?.localizedDescription ?? "unknown error"
            print("FilterProcessor: Command buffer error (\(label)): \(message)")
            return false
        }

        return true
    }
    
    // MARK: - Sync methods for video processing
    
    func applyDepthAwareCorrectionSync(_ image: CIImage, parameters: FilterParameters) -> CIImage {
        return applyDepthAwareCorrection(image, parameters: parameters)
    }
    
    func applyWhiteBalanceSync(_ image: CIImage, parameters: FilterParameters) -> CIImage {
        return applyWhiteBalance(image, parameters: parameters, histogramStats: nil)
    }
    
    func applySaturationSync(_ image: CIImage, parameters: FilterParameters) -> CIImage {
        return applySaturation(image, parameters: parameters)
    }
    
    func applyContrastSync(_ image: CIImage, parameters: FilterParameters) -> CIImage {
        return applyContrast(image, parameters: parameters)
    }
    
    func applyCLAHESync(_ image: CIImage, parameters: FilterParameters) -> CIImage {
        return applyCLAHE(image, parameters: parameters)
    }
    
    func applyGammaSync(_ image: CIImage, parameters: FilterParameters) -> CIImage {
        return applyGamma(image, parameters: parameters)
    }
    
    func applyRGBMultipliersSync(_ image: CIImage, parameters: FilterParameters) -> CIImage {
        return applyRGBMultipliers(image, parameters: parameters)
    }
    
    func applySharpeningSync(_ image: CIImage, parameters: FilterParameters) -> CIImage {
        return applySharpening(image, parameters: parameters)
    }

    // Full pipeline for video frames (CIImage in, CIImage out)
    nonisolated func processCIImageForVideo(
        _ image: CIImage,
        parameters: FilterParameters,
        options: FilterOptions = .default,
        semanticMask: CIImage? = nil,
        semanticCompositeMask: CIImage? = nil
    ) -> CIImage {
        let debugEnabled = options.debugGPU
        func report(_ message: String) {
            if debugEnabled {
                print("FilterProcessor: \(message)")
            }
        }

        let originalExtent = image.extent
        guard !originalExtent.isEmpty && !originalExtent.isInfinite else {
            return image
        }

        return processUnified(
            image: image,
            parameters: parameters,
            options: options,
            subjectMask: usableSubjectMask(semanticMask, options: options),
            compositeMask: semanticCompositeMask,
            report: report,
            debugEnabled: debugEnabled
        )
    }

    /// The subject mask to split on, or nil when the whole frame should take the open-water path.
    nonisolated private func usableSubjectMask(_ mask: CIImage?, options: FilterOptions) -> CIImage? {
        guard options.enableSemanticDualPipeline, let mask else { return nil }
        return SemanticMaskProvider.maskContainsForeground(mask) ? mask : nil
    }

    /// Unified correction:
    ///
    /// 1. Shared, image-adaptive white balance in linear light (whole frame).
    /// 2. Chroma-only denoise scaled by the applied gain.
    /// 3. Background path: veil removal → tone → blue/aqua HSL.
    /// 4. Foreground path (only with a subject mask): red reconstruction → tone → vibrance → sharpen.
    /// 5. Composite with the feathered mask; gamma.
    /// 6. Look grade (red mix, hue-selective saturation, S-curve); optional polish.
    ///
    /// The two paths differ in tone and detail only. Hue is decided once, in step 1,
    /// so mask errors show up as a soft tonal transition rather than a colour halo.
    nonisolated private func processUnified(
        image: CIImage,
        parameters: FilterParameters,
        options: FilterOptions,
        subjectMask: CIImage?,
        compositeMask: CIImage?,
        report: @escaping (String) -> Void,
        debugEnabled: Bool
    ) -> CIImage {
        let extent = image.extent
        let alignedSubject = subjectMask.map { alignSemanticMask($0, to: extent) }

        // 1. Shared adaptive white balance.
        var shared = image
        var gains = WhiteBalanceGains.identity
        if options.enableWhiteBalance {
            report("Adaptive white balance")
            let estimate = AdaptiveWhiteBalance.estimate(
                image: image,
                subjectMask: alignedSubject,
                parameters: parameters,
                context: context
            )
            gains = estimate.gains
            if debugEnabled {
                print(String(
                    format: "FilterProcessor: WB illuminant (%.3f, 1, %.3f) measured R×%.2f B×%.2f prior R×%.2f B×%.2f balanced %.2f → R×%.2f G×%.2f B×%.2f",
                    estimate.illuminant.x, estimate.illuminant.z,
                    estimate.measuredGains.r, estimate.measuredGains.b,
                    estimate.priorGains.r, estimate.priorGains.b,
                    estimate.balancedConfidence,
                    gains.r, gains.g, gains.b
                ))
            }
            shared = AdaptiveWhiteBalance.apply(to: image, gains: gains)
            shared = ensureFiniteExtent(shared, fallback: extent)
        }

        // 2. Chroma denoise proportional to the gain we just applied.
        let denoiseStrength = ChromaDenoise.strength(forMaxGain: gains.maxGain)
        if denoiseStrength > 0.02 {
            report("Chroma denoise")
            shared = ChromaDenoise.apply(
                to: shared,
                strength: denoiseStrength,
                radius: ChromaDenoise.radius(for: extent)
            )
        }
        shared = shared.cropped(to: extent)

        // 3. Background (open water) path.
        let backgroundParams = BackgroundParameters.from(parameters)
        var background = shared
        if backgroundParams.haze > 0.005 {
            report("Veil removal")
            if let veil = VeilRemoval.estimateVeil(image: shared, subjectMask: alignedSubject, context: context) {
                if debugEnabled {
                    print(String(format: "FilterProcessor: veil A = (%.3f, %.3f, %.3f) amount %.2f",
                                 veil.x, veil.y, veil.z, backgroundParams.haze))
                }
                background = VeilRemoval.apply(to: background, veil: veil, amount: backgroundParams.haze)
            }
        }
        report("Background tone")
        background = SemanticBackgroundPipeline.applyTone(to: background, params: backgroundParams)
        background = SemanticBackgroundPipeline.applyBlueAqua(to: background, params: backgroundParams)
        background = ensureFiniteExtent(background, fallback: extent).cropped(to: extent)

        var result: CIImage
        if let alignedSubject {
            // 4. Foreground (subject) path.
            report("Foreground red reconstruction + tone")
            let subjectStats = SceneStatistics.regionStats(
                image: shared,
                weight: alignedSubject,
                context: context,
                minkowskiP: 1
            )
            let redParams = RedReconstructionParameters.from(
                stats: subjectStats,
                alpha: Float(parameters.foregroundRedRecovery)
            )
            if debugEnabled {
                print(String(format: "FilterProcessor: subject red deficit %.3f blue deficit %.3f",
                             redParams.redDeficit, redParams.blueDeficit))
            }
            let foreground = SemanticForegroundPipeline.apply(
                to: shared,
                params: DirectDriveParameters.from(parameters),
                redReconstruction: redParams
            )

            // 5. Composite.
            report("Compositing with Vision mask")
            let blendMask: CIImage
            if let compositeMask {
                blendMask = alignSemanticMask(compositeMask, to: extent)
            } else {
                blendMask = SemanticMaskProvider.compositeMask(
                    from: image,
                    rawMask: alignedSubject,
                    refineMask: options.enableSemanticMaskRefinement
                )
            }
            result = compositeWithMask(
                foreground: foreground,
                background: background,
                mask: blendMask,
                extent: extent
            )
        } else {
            result = background
        }

        if options.enableGamma {
            result = applyGamma(result, parameters: parameters)
            result = ensureFiniteExtent(result, fallback: extent)
        }

        // 6. Look grade on the corrected composite (hue is already decided, so this
        //    only shapes it: red mix, hue-selective saturation, S-curve).
        let look = LookParameters.from(parameters)
        if !look.isIdentity {
            report("Look grade")
            result = UnderwaterLook.apply(to: result, params: look)
            result = ensureFiniteExtent(result, fallback: extent)
        }

        result = applySharedPolish(
            to: result,
            parameters: parameters,
            options: options,
            originalExtent: extent,
            report: report
        )
        return ensureFiniteExtent(result, fallback: extent)
    }

    nonisolated private func alignSemanticMask(_ mask: CIImage, to extent: CGRect) -> CIImage {
        SemanticMaskProvider.scaleMask(mask, to: extent.size)
    }

    nonisolated private func compositeWithMask(
        foreground: CIImage,
        background: CIImage,
        mask: CIImage,
        extent: CGRect
    ) -> CIImage {
        let blend = CIFilter.blendWithMask()
        blend.inputImage = foreground.cropped(to: extent)
        blend.backgroundImage = background.cropped(to: extent)
        blend.maskImage = mask.cropped(to: extent)
        return blend.outputImage?.cropped(to: extent) ?? foreground
    }

    nonisolated private func applySharedPolish(
        to image: CIImage,
        parameters: FilterParameters,
        options: FilterOptions,
        originalExtent: CGRect,
        report: (String) -> Void
    ) -> CIImage {
        var processedImage = image

        if options.enableSharpening {
            report("Sharpening")
            processedImage = applySharpening(processedImage, parameters: parameters)
            processedImage = ensureFiniteExtent(processedImage, fallback: originalExtent)
        }

        if options.enableClarity {
            report("Clarity")
            processedImage = applyClarity(processedImage, parameters: parameters)
            processedImage = ensureFiniteExtent(processedImage, fallback: originalExtent)
        }

        if options.enableVignette {
            report("Vignette")
            processedImage = applyVignette(processedImage, parameters: parameters)
            processedImage = ensureFiniteExtent(processedImage, fallback: originalExtent)
        }

        return processedImage
    }

    nonisolated private func runPipelineStages(
        on image: CIImage,
        parameters: FilterParameters,
        options: FilterOptions,
        originalForLuminance: CIImage,
        depthAwareMode: DepthAwareMode,
        vibranceIgnoresWater: Bool,
        report: @escaping (String) -> Void,
        debugEnabled: Bool
    ) -> CIImage {
        let originalExtent = image.extent
        guard !originalExtent.isEmpty && !originalExtent.isInfinite else {
            return image
        }

        var processedImage = image
        var claheHistogramStats: HistogramStats? = nil

        if shouldApplyNoiseReduction(options: options, parameters: parameters) {
            report("Noise reduction")
            processedImage = applyNoiseReduction(processedImage, parameters: parameters)
            processedImage = ensureFiniteExtent(processedImage, fallback: originalExtent)
        }

        if options.enableDehazing, parameters.dehazingIntensity > 0.01 {
            report("Dehazing")
            processedImage = applyDehazing(processedImage, parameters: parameters)
            processedImage = ensureFiniteExtent(processedImage, fallback: originalExtent)
        }

        if options.enableHighlightShadow {
            report("Highlight/shadow")
            processedImage = applyHighlightShadowAdjust(processedImage, parameters: parameters)
            processedImage = ensureFiniteExtent(processedImage, fallback: originalExtent)
        }

        if options.enableExposureFusion || options.enableCLAHE {
            report("Exposure fusion/CLAHE")
            processedImage = applyExposureFusionAndCLAHEInLAB(
                processedImage,
                parameters: parameters,
                histogramStatsOut: &claheHistogramStats,
                exposureFusionEnabled: options.enableExposureFusion,
                debugEnabled: debugEnabled,
                debugLog: debugEnabled ? report : nil
            )
            processedImage = ensureFiniteExtent(processedImage, fallback: originalExtent)
        }

        if options.enableDepthAware {
            report("Depth-aware correction")
            processedImage = applyDepthAwareCorrection(
                processedImage,
                parameters: parameters,
                mode: depthAwareMode
            )
            processedImage = ensureFiniteExtent(processedImage, fallback: originalExtent)
        }

        if options.enableWhiteBalance {
            report("White balance")
            processedImage = applyWhiteBalance(
                processedImage,
                parameters: parameters,
                histogramStats: claheHistogramStats
            )

            report("Luminance recovery")
            processedImage = applyLuminancePreservation(
                original: originalForLuminance,
                corrected: processedImage
            )
            processedImage = ensureFiniteExtent(processedImage, fallback: originalExtent)
        }

        if options.enableSaturation {
            report("Saturation")
            processedImage = applySaturation(
                processedImage,
                parameters: parameters,
                ignoreWaterAttenuation: vibranceIgnoresWater
            )
            processedImage = ensureFiniteExtent(processedImage, fallback: originalExtent)
        }

        if options.enableContrast && !options.enableExposureFusion {
            report("Contrast")
            processedImage = applyContrast(processedImage, parameters: parameters)
            processedImage = ensureFiniteExtent(processedImage, fallback: originalExtent)
        }

        if options.enableGamma {
            report("Gamma")
            processedImage = applyGamma(processedImage, parameters: parameters)
            processedImage = ensureFiniteExtent(processedImage, fallback: originalExtent)
        }

        if options.enableRGBMultipliers {
            report("RGB multipliers")
            processedImage = applyRGBMultipliers(processedImage, parameters: parameters)
            processedImage = ensureFiniteExtent(processedImage, fallback: originalExtent)
        }

        if options.enableVibrancy {
            report("Vibrancy")
            processedImage = applyVibrance(processedImage, parameters: parameters)
            processedImage = ensureFiniteExtent(processedImage, fallback: originalExtent)
        }

        if options.enableOpenWaterClarity {
            report("Open water clarity")
            processedImage = applyOpenWaterClarity(processedImage)
            processedImage = ensureFiniteExtent(processedImage, fallback: originalExtent)
        }

        return ensureFiniteExtent(processedImage, fallback: originalExtent)
    }
    
    enum FilterError: Error {
        case invalidImage
        case imageProcessingFailed
    }
    
    // MARK: - Advanced Filter Methods

    nonisolated private func shouldApplyNoiseReduction(
        options: FilterOptions,
        parameters: FilterParameters
    ) -> Bool {
        options.enableNoiseReduction || parameters.noiseReduction > 0.5
    }
    
    nonisolated private func applyNoiseReduction(_ image: CIImage, parameters: FilterParameters) -> CIImage {
        let sliderStrength = parameters.noiseReduction / 100.0
        let strength = sliderStrength > 0.001 ? sliderStrength : 0.22
        return applyGuidedFilter(image, denoiseStrength: strength, sharpenStrength: 0.0)
    }
    
    nonisolated private func applyDehazing(_ image: CIImage, parameters: FilterParameters) -> CIImage {
        guard parameters.dehazingIntensity > 0 else {
            return image
        }
        
        // Use direct Metal pipeline - no CIFilter subclass, no concurrency issues
        let pipeline = getDehazePipeline()
        let intensity = CGFloat(parameters.dehazingIntensity / 100.0)
        return pipeline.apply(to: image, intensity: intensity)
    }
    
    nonisolated private func applyExposureFusionAndCLAHEInLAB(
        _ image: CIImage,
        parameters: FilterParameters,
        histogramStatsOut: inout HistogramStats?,
        exposureFusionEnabled: Bool = true,
        debugEnabled: Bool = false,
        debugLog: ((String) -> Void)? = nil
    ) -> CIImage {
        
        // Skip if both Exposure Fusion and CLAHE are disabled
        let effectiveExposureFusionPercent = exposureFusionEnabled ? parameters.exposureFusionStrength : 0.0
        guard effectiveExposureFusionPercent > 0 || parameters.claheStrength > 0 else {
            return image
        }
        
        let processor = self
        if debugEnabled {
            debugLog?("EF/CLAHE: start \(Int(image.extent.width))x\(Int(image.extent.height))")
        }
        
        let exposureFusionStrength = Float(effectiveExposureFusionPercent / 100.0)
        
        // Validate required pipeline states
        guard let rgbToLabState = processor.rgbToLabState,
              let labToRgbState = processor.labToRgbState,
              let splitLabState = processor.splitLabState,
              let mergeLabState = processor.mergeLabState,
              let addWeightedState = processor.addWeightedState else {
            print("FilterProcessor: Color conversion pipeline states not available, falling back to original image")
            return image
        }
        
        guard let commandBuffer = processor.commandQueue.makeCommandBuffer() else {
            print("FilterProcessor: Failed to create command buffer")
            return image
        }
        if debugEnabled {
            commandBuffer.addCompletedHandler { buffer in
                let status = buffer.status.rawValue
                let errorDesc = buffer.error?.localizedDescription ?? "none"
                print("FilterProcessor: EF/CLAHE command buffer completed (\(status)) error=\(errorDesc)")
            }
        }
        
        let extent = image.extent
        guard !extent.isEmpty && !extent.isInfinite else {
            return image
        }
        
        // Step 1: Convert CIImage to MTLTexture (RGB)
        if debugEnabled { debugLog?("EF/CLAHE: CIImage -> RGB texture") }
        guard let rgbTexture = texture(from: image, device: processor.device, context: processor.context, commandBuffer: commandBuffer) else {
            print("FilterProcessor: Failed to convert CIImage to MTLTexture")
            return image
        }
        
        // Step 2: Convert RGB → LAB
        if debugEnabled { debugLog?("EF/CLAHE: RGB -> LAB") }
        guard let labTexture = convertTexture(rgbTexture, to: .rgba32Float, with: rgbToLabState, on: commandBuffer) else {
            print("FilterProcessor: Failed to convert RGB to LAB")
            return image
        }
        
        // Step 3: Split LAB into L, A, B channels
        if debugEnabled { debugLog?("EF/CLAHE: Split LAB") }
        guard let splitResult = splitLab(texture: labTexture, with: splitLabState, on: commandBuffer),
              let lTexture = splitResult.0,
              let aTexture = splitResult.1,
              let bTexture = splitResult.2 else {
            print("FilterProcessor: Failed to split LAB channels")
            return image
        }
        
        var processedLTexture = lTexture // Start with original L channel
        
        // Get Exposure Fusion pipeline and set ALL parameters from FilterParameters
        // These parameters will be used for both Exposure Fusion and finalLabMergeAndAdjust
        let pipeline = processor.getExposureFusionPipeline()
        pipeline.debugLoggingEnabled = debugEnabled
        pipeline.darkGamma = Float(parameters.exposureFusionDarkGamma)
        pipeline.brightGamma = Float(parameters.exposureFusionBrightGamma)
        pipeline.wellExposedSigma = Float(parameters.exposureFusionWellExposedSigma)
        let contrastWeight = Float(parameters.exposureFusionContrastWeight)
        let chromaWeight = Float(parameters.exposureFusionChromaWeight)
        let saturationAmount = Float(parameters.exposureFusionSaturationAmount / 100.0) // Convert 0-200 to 0.0-2.0
        let brightnessAmount = Float(parameters.brightnessAmount / 100.0) // Convert 0-200 to 0.0-2.0
        pipeline.contrastWeight = contrastWeight
        pipeline.chromaWeight = chromaWeight
        pipeline.saturationAmount = saturationAmount
        pipeline.brightnessAmount = brightnessAmount
        
        // DEBUG: Log warning only if color parameters might cause red tint
        // This helps diagnose color issues without excessive logging during video processing
        #if DEBUG
        if saturationAmount > 1.1 || chromaWeight > 1.1 {
            print("FilterProcessor: ⚠️  Color boost detected (may cause red tint):")
            print("  Saturation: \(saturationAmount) (raw: \(parameters.exposureFusionSaturationAmount))")
            print("  Chroma Weight: \(chromaWeight) (raw: \(parameters.exposureFusionChromaWeight))")
        }
        #endif
        
        // Step 4: Apply Exposure Fusion to L channel (if enabled)
        if effectiveExposureFusionPercent > 0 {
            if debugEnabled { debugLog?("EF/CLAHE: Exposure Fusion") }
            guard let fusedLTexture = pipeline.apply(
                to: lTexture,
                aChannel: aTexture,
                bChannel: bTexture,
                on: commandBuffer
            ) else {
                print("FilterProcessor: Exposure fusion failed")
                return image
            }
            
            // Blend fused L with original L based on strength (matches fastphoto2pdf)
            // alpha = weight of original, beta = weight of fused
            let alpha: Float = 1.0 - exposureFusionStrength  // Weight of original
            let beta: Float = exposureFusionStrength          // Weight of fused
            let gamma: Float = 0.0
            
            guard let blendedLTexture = blendTextures(
                src1: lTexture,
                src2: fusedLTexture,
                alpha: alpha,
                beta: beta,
                gamma: gamma,
                with: addWeightedState,
                on: commandBuffer
            ) else {
                print("FilterProcessor: Failed to blend L channels")
                return image
            }
            
            processedLTexture = blendedLTexture
        }
        
        // Step 5: Apply CLAHE to L channel (if enabled) - stays in LAB space
        let clipResult = calculateAdaptiveClipLimit(for: image, baseClipLimit: parameters.claheClipLimit)
        histogramStatsOut = clipResult.stats
        if parameters.claheStrength > 0 {
            if debugEnabled { debugLog?("EF/CLAHE: CLAHE L channel") }
            let clahePipeline = processor.getCLAHEPipeline()
            clahePipeline.debugLoggingEnabled = debugEnabled
            let claheStrength = Double(parameters.claheStrength / 100.0)
            
            if let claheLTexture = clahePipeline.applyToLChannel(
                lChannel: processedLTexture,
                on: commandBuffer,
                clipLimit: Float(clipResult.clipLimit),
                strength: claheStrength
            ) {
                processedLTexture = claheLTexture
            } else {
                print("FilterProcessor: CLAHE processing failed, using previous L channel")
            }
        }
        
        // Step 6: Apply final LAB merge and adjust (saturation/brightness/contrast/chroma) only when needed.
        // Skip costly color-space adjustments when Exposure Fusion is disabled and the adjustment knobs are neutral.
        let epsilon: Float = 0.001
        let wantsBrightnessAdjust = abs(brightnessAmount - 1.0) > epsilon
        let wantsSaturationAdjust = abs(saturationAmount - 1.0) > epsilon
        let wantsContrastAdjust = abs(contrastWeight - 1.0) > epsilon
        let wantsChromaAdjust = abs(chromaWeight - 1.0) > epsilon
        let hasExposureFusion = exposureFusionStrength > epsilon
        let shouldApplyFinalMerge = hasExposureFusion || wantsBrightnessAdjust || wantsSaturationAdjust || wantsContrastAdjust || wantsChromaAdjust

        let finalLabTexture: MTLTexture
        if shouldApplyFinalMerge {
            if debugEnabled { debugLog?("EF/CLAHE: Final LAB merge/adjust") }
            if let mergedTexture = pipeline.finalLabMergeAndAdjust(
                processedLChannel: processedLTexture,
                aChannel: aTexture,
                bChannel: bTexture,
                on: commandBuffer
            ) {
                finalLabTexture = mergedTexture
            } else {
                print("FilterProcessor: Failed to apply final LAB merge — falling back to simple merge.")
                guard let mergedLabTexture = mergeLab(
                    l: processedLTexture,
                    a: aTexture,
                    b: bTexture,
                    with: mergeLabState,
                    on: commandBuffer
                ) else {
                    return image
                }
                finalLabTexture = mergedLabTexture
            }
        } else {
            guard let mergedLabTexture = mergeLab(
                l: processedLTexture,
                a: aTexture,
                b: bTexture,
                with: mergeLabState,
                on: commandBuffer
            ) else {
                return image
            }
            finalLabTexture = mergedLabTexture
        }
        
        // Step 7: Convert LAB → RGB
        if debugEnabled { debugLog?("EF/CLAHE: LAB -> RGB") }
        guard let rgbOutput = convertTexture(finalLabTexture, to: rgbTexture.pixelFormat, with: labToRgbState, on: commandBuffer) else {
            print("FilterProcessor: Failed to convert LAB to RGB")
            return image
        }
        
        // Step 8: Commit and wait for completion (with timeout guard)
        guard processor.commitAndWait(commandBuffer, label: "ExposureFusion+CLAHE", debugEnabled: debugEnabled) else {
            return image
        }
        
        // Step 9: Convert MTLTexture back to CIImage directly
        // Since we flipped before rendering, the texture is correctly oriented (top-left).
        // CIImage(mtlTexture:) assumes bottom-left origin, so we need to flip back.
        // Since Metal pipeline now outputs Linear RGB (no gamma encoding),
        // we must tell Core Image the texture is in Linear sRGB space.
        let colorSpace = CGColorSpace(name: CGColorSpace.linearSRGB)!
        let options: [CIImageOption: Any] = [.colorSpace: colorSpace]
        guard var resultCIImage = CIImage(mtlTexture: rgbOutput, options: options) else {
            print("FilterProcessor: Failed to create CIImage from MTLTexture")
            return image
        }
        
        // Flip vertically: CIImage(mtlTexture:) assumes bottom-left origin, but texture is top-left
        let height = resultCIImage.extent.height
        let transform = CGAffineTransform(scaleX: 1, y: -1).translatedBy(x: 0, y: -height)
        resultCIImage = resultCIImage.transformed(by: transform)
        
        return resultCIImage
    }
    
    // Keep old method name for backward compatibility, but redirect to new combined method
    nonisolated private func applyExposureFusion(_ image: CIImage, parameters: FilterParameters) -> CIImage {
        var stats: HistogramStats? = nil
        return applyExposureFusionAndCLAHEInLAB(image, parameters: parameters, histogramStatsOut: &stats)
    }
    
    // Helper: Convert texture between formats
    nonisolated private func convertTexture(_ texture: MTLTexture, to pixelFormat: MTLPixelFormat, with pipelineState: MTLComputePipelineState, on commandBuffer: MTLCommandBuffer) -> MTLTexture? {
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
            return nil
        }
        
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat,
            width: texture.width,
            height: texture.height,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .private
        
        guard let outputTexture = device.makeTexture(descriptor: descriptor) else {
            encoder.endEncoding()
            return nil
        }
        
        encoder.setComputePipelineState(pipelineState)
        encoder.setTexture(texture, index: 0)
        encoder.setTexture(outputTexture, index: 1)
        
        let threadsPerGrid = MTLSize(width: texture.width, height: texture.height, depth: 1)
        let threadsPerGroup = calculateCompatibleThreadgroupSize(for: pipelineState, textureWidth: texture.width, textureHeight: texture.height)
        encoder.dispatchThreadsCompatible(threadsPerGrid, threadsPerThreadgroup: threadsPerGroup)
        encoder.endEncoding()
        
        return outputTexture
    }
    
    // Helper: Split LAB texture into L, A, B channels
    nonisolated private func splitLab(texture: MTLTexture, with pipelineState: MTLComputePipelineState, on commandBuffer: MTLCommandBuffer) -> (MTLTexture?, MTLTexture?, MTLTexture?)? {
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
            return nil
        }
        
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r32Float,
            width: texture.width,
            height: texture.height,
            mipmapped: false
        )
        desc.usage = [.shaderRead, .shaderWrite]
        desc.storageMode = .private
        
        guard let lTex = device.makeTexture(descriptor: desc),
              let aTex = device.makeTexture(descriptor: desc),
              let bTex = device.makeTexture(descriptor: desc) else {
            encoder.endEncoding()
            return nil
        }
        
        encoder.setComputePipelineState(pipelineState)
        encoder.setTexture(texture, index: 0)
        encoder.setTexture(lTex, index: 1)
        encoder.setTexture(aTex, index: 2)
        encoder.setTexture(bTex, index: 3)
        
        let threadsPerGrid = MTLSize(width: texture.width, height: texture.height, depth: 1)
        let threadsPerGroup = calculateCompatibleThreadgroupSize(for: pipelineState, textureWidth: texture.width, textureHeight: texture.height)
        encoder.dispatchThreadsCompatible(threadsPerGrid, threadsPerThreadgroup: threadsPerGroup)
        encoder.endEncoding()
        
        return (lTex, aTex, bTex)
    }
    
    // Helper: Merge L, A, B channels back to LAB texture
    nonisolated private func mergeLab(l: MTLTexture, a: MTLTexture, b: MTLTexture, with pipelineState: MTLComputePipelineState, on commandBuffer: MTLCommandBuffer) -> MTLTexture? {
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
            return nil
        }
        
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba32Float,
            width: l.width,
            height: l.height,
            mipmapped: false
        )
        desc.usage = [.shaderRead, .shaderWrite]
        desc.storageMode = .private
        
        guard let outTex = device.makeTexture(descriptor: desc) else {
            encoder.endEncoding()
            return nil
        }
        
        encoder.setComputePipelineState(pipelineState)
        encoder.setTexture(l, index: 0)
        encoder.setTexture(a, index: 1)
        encoder.setTexture(b, index: 2)
        encoder.setTexture(outTex, index: 3)
        
        let threadsPerGrid = MTLSize(width: l.width, height: l.height, depth: 1)
        let threadsPerGroup = calculateCompatibleThreadgroupSize(for: pipelineState, textureWidth: l.width, textureHeight: l.height)
        encoder.dispatchThreadsCompatible(threadsPerGrid, threadsPerThreadgroup: threadsPerGroup)
        encoder.endEncoding()
        
        return outTex
    }
    
    // Helper: Blend two textures using addWeighted kernel
    nonisolated private func blendTextures(src1: MTLTexture, src2: MTLTexture, alpha: Float, beta: Float, gamma: Float, with pipelineState: MTLComputePipelineState, on commandBuffer: MTLCommandBuffer) -> MTLTexture? {
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
            return nil
        }
        
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: src1.pixelFormat,
            width: src1.width,
            height: src1.height,
            mipmapped: false
        )
        desc.usage = [.shaderRead, .shaderWrite]
        desc.storageMode = .private
        
        guard let dstTexture = device.makeTexture(descriptor: desc) else {
            encoder.endEncoding()
            return nil
        }
        
        encoder.setComputePipelineState(pipelineState)
        encoder.setTexture(src1, index: 0)
        encoder.setTexture(src2, index: 1)
        encoder.setTexture(dstTexture, index: 2)
        
        var alphaVar = alpha
        var betaVar = beta
        var gammaVar = gamma
        encoder.setBytes(&alphaVar, length: MemoryLayout<Float>.size, index: 0)
        encoder.setBytes(&betaVar, length: MemoryLayout<Float>.size, index: 1)
        encoder.setBytes(&gammaVar, length: MemoryLayout<Float>.size, index: 2)
        
        let threadsPerGrid = MTLSize(width: src1.width, height: src1.height, depth: 1)
        let threadsPerGroup = calculateCompatibleThreadgroupSize(for: pipelineState, textureWidth: src1.width, textureHeight: src1.height)
        encoder.dispatchThreadsCompatible(threadsPerGrid, threadsPerThreadgroup: threadsPerGroup)
        encoder.endEncoding()
        
        return dstTexture
    }
    
    // MARK: - Filter Methods
    
    nonisolated private func applyDepthAwareCorrection(
        _ image: CIImage,
        parameters: FilterParameters,
        mode: DepthAwareMode = .legacyHeuristic
    ) -> CIImage {
        // Clamp and validate parameters before processing
        let clampedDepthStrength = max(0.0, min(100.0, parameters.depthStrength))
        let clampedAutoStrength = max(0.0, min(100.0, parameters.autoStrength))
        
        // Derive adaptive multiplier from current frame's color statistics (blue dominance & haze)
        let depthStats = computeDepthAwareStats(for: image)
        let adaptiveMultiplier = 1.0 + min(0.5, depthStats.blueDominance * 0.7 + depthStats.hazeFactor * 0.4)
        let adaptiveDepthStrength = max(0.0, min(100.0, clampedDepthStrength * adaptiveMultiplier))
        
        guard adaptiveDepthStrength > 0 && clampedAutoStrength > 0 else {
            return image
        }
        
        // Validate image extent
        guard !image.extent.isEmpty && !image.extent.isInfinite else {
            return image
        }
        
        guard let kernel = DepthAwareFilter.kernel(for: mode) else {
            print("FilterProcessor: DepthAwareFilter kernel unavailable")
            return image
        }
        
        let autoStrength = CGFloat(clampedAutoStrength)
        let depthStrength = CGFloat(adaptiveDepthStrength)
        
        // Validate input values are finite before using Metal kernel
        guard autoStrength.isFinite && depthStrength.isFinite else {
            print("FilterProcessor: Invalid depth parameters")
            return image
        }
        
        guard let output = kernel.apply(
            extent: image.extent,
            roiCallback: { _, rect in rect },
            arguments: [image, autoStrength, depthStrength]
        ) else {
            print("FilterProcessor: Kernel apply failed")
            return image
        }
        
        // Validate output is valid - must be finite and non-empty
        guard !output.extent.isEmpty && !output.extent.isInfinite else {
            print("FilterProcessor: Invalid kernel output extent")
            return image
        }
        
        setDepthAwareFallbackActive(false)
        return output
    }
    
    nonisolated private func applyWhiteBalance(_ image: CIImage, parameters: FilterParameters, histogramStats: HistogramStats?) -> CIImage {
        // REMOVED: "Gray World" Auto-Correction.
        // Deep water violates the Gray World assumption (Average is Blue, not Gray).
        // Forcing it to Gray causes massive Red Noise amplification ("Rust").
        
        var result = image
        
        // Use the parameters derived from the Depth Curve
        var effectiveTemp = parameters.whiteBalanceTemp
        var effectiveTint = parameters.whiteBalanceTint
        
        // Optional: Keep the Histogram Nudge if you want slight auto-tuning,
        // but clamp it tightly so it doesn't fight the depth curve.
        if let stats = histogramStats, parameters.autoStrength > 0 {
            let autoFactor = parameters.autoStrength / 100.0
            let nudges = computeWhiteBalanceNudges(from: stats, autoFactor: autoFactor)
            
            // Limit the nudges significantly
            effectiveTemp = max(0.0, min(200.0, effectiveTemp + (nudges.temp * 0.2)))
            effectiveTint = max(0.0, min(200.0, effectiveTint + (nudges.tint * 0.2)))
        }
        
        // 1. Apply Temperature (Yellow/Blue Axis)
        // We use CITemperatureAndTint standard filter
        let tempFactor = (effectiveTemp - 100.0) / 100.0
        
        if abs(tempFactor) > 0.001 {
            if let tempFilter = CIFilter(name: "CITemperatureAndTint") {
                tempFilter.setValue(result, forKey: kCIInputImageKey)
                // 6500K is neutral. Temp > 100 = warm correction (counter blue water at depth).
                // Lower target K warms the image; higher K was incorrectly cooling water when depth increased.
                let targetNeutral = 6500.0 - (Double(tempFactor) * 3000.0)
                tempFilter.setValue(CIVector(x: 6500, y: 0), forKey: "inputNeutral")
                tempFilter.setValue(CIVector(x: CGFloat(targetNeutral), y: 0), forKey: "inputTargetNeutral")
                
                if let output = tempFilter.outputImage {
                    result = output
                }
            }
        }
        
        // 2. Apply Tint (Magenta/Green Axis)
        // Tint > 100 = Add Green (Fixes Purple Water)
        // Tint < 100 = Add Magenta (Fixes Green Water)
        let tintFactor = (effectiveTint - 100.0) / 100.0
        
        if abs(tintFactor) > 0.001 {
            // Standard Tint Vector Math
            // If Tint > 100 (Factor > 0), we want MORE Green, LESS Red/Blue
            // If Tint < 100 (Factor < 0), we want LESS Green, MORE Red/Blue (Magenta)
            
            // Note: In your parameter logic, you set Tint > 100 for Deep Water (Green Bias).
            // So positive tintFactor should boost Green.
            
            let tintRed   = 1.0 - (tintFactor * 0.4)
            let tintGreen = 1.0 + (tintFactor * 0.4)
            let tintBlue  = 1.0 - (tintFactor * 0.4)
            
            result = applyColorMatrix(
                result,
                redMultiplier: tintRed,
                greenMultiplier: tintGreen,
                blueMultiplier: tintBlue
            )
        }
        
        return result
    }
    
    struct HistogramStats {
        let averageRed: Double
        let averageGreen: Double
        let averageBlue: Double
        let luminance: Double
        let contrastEstimate: Double
    }
    
    struct AdaptiveClipResult {
        let clipLimit: Double
        let stats: HistogramStats
    }
    
    private let neutralHistogramStats = HistogramStats(
        averageRed: 0.5,
        averageGreen: 0.5,
        averageBlue: 0.5,
        luminance: 0.5,
        contrastEstimate: 0.0
    )
    
    // Calculate adaptive clip limit for CLAHE based on image characteristics
    // Low contrast images need higher clip limits, high contrast images need lower
    nonisolated private func calculateAdaptiveClipLimit(for image: CIImage, baseClipLimit: Double) -> AdaptiveClipResult {
        // Calculate image statistics to determine optimal clip limit
        // Use area average to get overall image characteristics
        
        guard let avgFilter = CIFilter(name: "CIAreaAverage") else {
            return AdaptiveClipResult(clipLimit: baseClipLimit, stats: neutralHistogramStats)
        }
        
        avgFilter.setValue(image, forKey: kCIInputImageKey)
        avgFilter.setValue(CIVector(cgRect: image.extent), forKey: kCIInputExtentKey)
        
        guard let avgImage = avgFilter.outputImage else {
            return AdaptiveClipResult(clipLimit: baseClipLimit, stats: neutralHistogramStats)
        }
        
        let extent = avgImage.extent
        guard !extent.isEmpty && !extent.isInfinite else {
            return AdaptiveClipResult(clipLimit: baseClipLimit, stats: neutralHistogramStats)
        }
        
        // Validate extent is reasonable (not too large)
        guard extent.width <= 10000 && extent.height <= 10000 else {
            return AdaptiveClipResult(clipLimit: baseClipLimit, stats: neutralHistogramStats)
        }
        
        // Render average color with error handling
        guard let cgImage = context.createCGImage(avgImage, from: extent) else {
            return AdaptiveClipResult(clipLimit: baseClipLimit, stats: neutralHistogramStats)
        }
        
        // Read pixel color
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        var pixel: [UInt8] = [0, 0, 0, 0]
        guard let bitmapContext = CGContext(
            data: &pixel,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return AdaptiveClipResult(clipLimit: baseClipLimit, stats: neutralHistogramStats)
        }
        
        bitmapContext.draw(cgImage, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        
        let avgRed = Double(pixel[0]) / 255.0
        let avgGreen = Double(pixel[1]) / 255.0
        let avgBlue = Double(pixel[2]) / 255.0
        
        // Calculate luminance
        let luminance = 0.299 * avgRed + 0.587 * avgGreen + 0.114 * avgBlue
        
        // Calculate variance/contrast estimate using min/max of RGB channels
        let minChannel = min(avgRed, avgGreen, avgBlue)
        let maxChannel = max(avgRed, avgGreen, avgBlue)
        let contrastEstimate = maxChannel - minChannel
        
        let stats = HistogramStats(
            averageRed: avgRed,
            averageGreen: avgGreen,
            averageBlue: avgBlue,
            luminance: luminance,
            contrastEstimate: contrastEstimate
        )
        
        // Adaptive clip limit calculation:
        // - Low contrast images (underwater, hazy) → higher clip limit (more aggressive)
        // - High contrast images → lower clip limit (more conservative)
        // - Very dark images → higher clip limit (need more enhancement)
        // - Very bright images → moderate clip limit
        
        var adaptiveLimit = baseClipLimit
        
        // Adjust based on contrast
        if contrastEstimate < 0.2 {
            // Low contrast - increase clip limit
            adaptiveLimit = baseClipLimit * (1.0 + (0.2 - contrastEstimate) * 1.5)
        } else if contrastEstimate > 0.6 {
            // High contrast - decrease clip limit
            adaptiveLimit = baseClipLimit * (1.0 - (contrastEstimate - 0.6) * 0.5)
        }
        
        // Adjust based on luminance (brightness)
        if luminance < 0.3 {
            // Dark image - increase clip limit
            adaptiveLimit = adaptiveLimit * (1.0 + (0.3 - luminance) * 0.8)
        } else if luminance > 0.7 {
            // Bright image - slightly decrease
            adaptiveLimit = adaptiveLimit * (1.0 - (luminance - 0.7) * 0.3)
        }
        
        // Clamp to valid range
        let clamped = max(1.0, min(4.0, adaptiveLimit))
        return AdaptiveClipResult(clipLimit: clamped, stats: stats)
    }
    
    nonisolated private func calculateAverageColor(_ image: CIImage) -> (red: Double, green: Double, blue: Double) {
        // Use Core Image area average filter for efficient calculation
        guard let avgFilter = CIFilter(name: "CIAreaAverage") else {
            // Fallback to simple approximation
            return (red: 0.5, green: 0.5, blue: 0.5)
        }
        
        avgFilter.setValue(image, forKey: kCIInputImageKey)
        avgFilter.setValue(CIVector(cgRect: image.extent), forKey: kCIInputExtentKey)
        
        guard let outputImage = avgFilter.outputImage else {
            return (red: 0.5, green: 0.5, blue: 0.5)
        }
        
        // Render to a small 1x1 image
        // Use the output image's extent, not a fixed 1x1
        let outputExtent = outputImage.extent
        guard !outputExtent.isEmpty && !outputExtent.isInfinite else {
            return (red: 0.5, green: 0.5, blue: 0.5)
        }
        
        // Validate extent is reasonable
        guard outputExtent.width <= 10000 && outputExtent.height <= 10000 else {
            return (red: 0.5, green: 0.5, blue: 0.5)
        }
        
        // Render with error handling for sandbox issues
        guard let cgImage = context.createCGImage(outputImage, from: outputExtent) else {
            // If rendering fails (e.g., sandbox error), return neutral values
            return (red: 0.5, green: 0.5, blue: 0.5)
        }
        
        // Read the pixel color
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        var pixel: [UInt8] = [0, 0, 0, 0]
        guard let bitmapContext = CGContext(
            data: &pixel,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return (red: 0.5, green: 0.5, blue: 0.5)
        }
        
        bitmapContext.draw(cgImage, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        
        let red = Double(pixel[0]) / 255.0
        let green = Double(pixel[1]) / 255.0
        let blue = Double(pixel[2]) / 255.0
        
        return (red: red, green: green, blue: blue)
    }
    
    nonisolated private func applySaturation(
        _ image: CIImage,
        parameters: FilterParameters,
        ignoreWaterAttenuation: Bool = false
    ) -> CIImage {
        guard parameters.saturation != 100.0 else {
            return image
        }
        
        guard let kernel = smartVibranceKernel else {
            print("FilterProcessor: Smart Vibrance unavailable, using CIColorControls")
            // Fallback to standard Core Image saturation if kernel fails
            guard let filter = CIFilter(name: "CIColorControls") else { return image }
            filter.setValue(image, forKey: kCIInputImageKey)
            filter.setValue((parameters.saturation / 100.0) as NSNumber, forKey: kCIInputSaturationKey)
            return filter.outputImage ?? image
        }
        
        // Convert the 100-200 slider scale to a 0.0 - 1.0 boost multiplier
        let boostAmount = Float(max(0.0, parameters.saturation - 100.0) / 100.0)
        let waterAttenuation = ignoreWaterAttenuation ? Float(0.0) : Float(0.70)
        
        let output = kernel.apply(extent: image.extent, arguments: [image, boostAmount, waterAttenuation]) ?? image
        print("FilterProcessor: Smart Vibrance applied (boost: \(boostAmount))")
        return output
    }
    
    nonisolated private func applyContrast(_ image: CIImage, parameters: FilterParameters) -> CIImage {
        guard parameters.contrast != 100 else {
            return image
        }
        
        guard let filter = CIFilter(name: "CIColorControls") else {
            return image
        }
        
        filter.setValue(image, forKey: kCIInputImageKey)
        filter.setValue((parameters.contrast / 100.0) as NSNumber, forKey: kCIInputContrastKey)
        
        return filter.outputImage ?? image
    }
    
    nonisolated private func applyCLAHE(_ image: CIImage, parameters: FilterParameters, debugEnabled: Bool = false) -> CIImage {
        // CLAHE (Contrast Limited Adaptive Histogram Equalization)
        // Use Metal pipeline matching fastphoto2pdf implementation
        
        guard parameters.claheStrength > 0 else {
            return image
        }
        
        // Calculate adaptive clip limit based on image characteristics
        let adaptiveClipResult = calculateAdaptiveClipLimit(for: image, baseClipLimit: parameters.claheClipLimit)
        let adaptiveClipLimit = Float(adaptiveClipResult.clipLimit)
        let strength = Double(parameters.claheStrength / 100.0)
        
        guard let rgbToLabState = self.rgbToLabState,
              let labToRgbState = self.labToRgbState else {
            print("FilterProcessor: Color conversion pipeline states not available for CLAHE")
            return image
        }
        
        guard let commandBuffer = commandQueue.makeCommandBuffer() else {
            print("FilterProcessor: Failed to create command buffer for CLAHE")
            return image
        }
        if debugEnabled {
            commandBuffer.addCompletedHandler { buffer in
                let status = buffer.status.rawValue
                let errorDesc = buffer.error?.localizedDescription ?? "none"
                print("FilterProcessor: CLAHE command buffer completed (\(status)) error=\(errorDesc)")
            }
        }
        
        let extent = image.extent
        guard !extent.isEmpty && !extent.isInfinite else {
            return image
        }
        
        // Step 1: Convert CIImage to MTLTexture (RGB)
        guard let rgbTexture = texture(from: image, device: device, context: context, commandBuffer: commandBuffer) else {
            print("FilterProcessor: Failed to convert CIImage to MTLTexture for CLAHE")
            return image
        }
        
        // Step 2: Convert RGB → LAB
        guard let labTexture = convertTexture(rgbTexture, to: .rgba32Float, with: rgbToLabState, on: commandBuffer) else {
            print("FilterProcessor: Failed to convert RGB to LAB for CLAHE")
            return image
        }
        
        // Step 3: Apply CLAHE to LAB texture
        let pipeline = getCLAHEPipeline()
        pipeline.debugLoggingEnabled = debugEnabled
        guard let processedLabTexture = pipeline.apply(
            to: labTexture,
            on: commandBuffer,
            clipLimit: adaptiveClipLimit,
            strength: strength
        ) else {
            print("FilterProcessor: CLAHE processing failed")
            return image
        }
        
        // Step 4: Convert LAB → RGB
        guard let rgbOutput = convertTexture(processedLabTexture, to: rgbTexture.pixelFormat, with: labToRgbState, on: commandBuffer) else {
            print("FilterProcessor: Failed to convert LAB to RGB for CLAHE")
            return image
        }
        
        guard commitAndWait(commandBuffer, label: "CLAHE", debugEnabled: debugEnabled) else {
            return image
        }
        
        let linearColorSpace = CGColorSpace(name: CGColorSpace.linearSRGB)!
        let options: [CIImageOption: Any] = [.colorSpace: linearColorSpace]
        guard var resultCIImage = CIImage(mtlTexture: rgbOutput, options: options) else {
            print("FilterProcessor: Failed to create CIImage from MTLTexture for CLAHE")
            return image
        }
        
        let height = resultCIImage.extent.height
        let transform = CGAffineTransform(scaleX: 1, y: -1).translatedBy(x: 0, y: -height)
        resultCIImage = resultCIImage.transformed(by: transform)
        
        return resultCIImage
    }
    
    /// Depth-curve brightness (brightnessAmount 110–125). Kept mild so water stays blue, not flat grey.
    nonisolated private func applyBackgroundExposureLift(_ image: CIImage, parameters: FilterParameters) -> CIImage {
        let normalized = parameters.brightnessAmount / 100.0
        guard abs(normalized - 1.0) > 0.02 else { return image }

        let controls = CIFilter.colorControls()
        controls.inputImage = image
        controls.brightness = Float(min(0.14, max(0, (normalized - 1.0) * 0.28)))
        controls.contrast = 1.0
        controls.saturation = 1.0
        return controls.outputImage ?? image
    }

    /// Softer than full-depth RGB — keeps natural blue water after WB (full multipliers looked muddy/grey).
    nonisolated private func applyBackgroundRGBCompensation(_ image: CIImage, parameters: FilterParameters) -> CIImage {
        func softened(_ multiplier: Double, weight: Double) -> Double {
            1.0 + (multiplier - 1.0) * weight
        }
        return applyColorMatrix(
            image,
            redMultiplier: softened(parameters.redMultiplier, weight: 0.55),
            greenMultiplier: softened(parameters.greenMultiplier, weight: 0.45),
            blueMultiplier: softened(parameters.blueMultiplier, weight: 0.25),
            shadowProtect: true
        )
    }

    nonisolated private func applyGamma(_ image: CIImage, parameters: FilterParameters) -> CIImage {
        guard parameters.gamma != 100 else {
            return image
        }
        
        guard let filter = CIFilter(name: "CIGammaAdjust") else {
            return image
        }
        
        filter.setValue(image, forKey: kCIInputImageKey)
        let gamma = 100.0 / parameters.gamma
        filter.setValue(gamma as NSNumber, forKey: "inputPower")
        
        return filter.outputImage ?? image
    }
    
    nonisolated private func applySharpening(_ image: CIImage, parameters: FilterParameters) -> CIImage {
        let strength = parameters.sharpening / 100.0
        return applyGuidedFilter(image, denoiseStrength: 0.0, sharpenStrength: strength)
    }
    
    nonisolated private func applyHighlightShadowAdjust(_ image: CIImage, parameters: FilterParameters) -> CIImage {
        guard parameters.highlightShadowRadius > 0 else { return image }
        guard let filter = CIFilter(name: "CIHighlightShadowAdjust") else { return image }
        filter.setValue(image, forKey: kCIInputImageKey)
        filter.setValue(parameters.shadowAmount as NSNumber, forKey: "inputShadowAmount")
        filter.setValue(parameters.highlightAmount as NSNumber, forKey: "inputHighlightAmount")
        filter.setValue(parameters.highlightShadowRadius as NSNumber, forKey: "inputRadius")
        return filter.outputImage ?? image
    }
    
    nonisolated private func applyOpenWaterClarity(_ image: CIImage) -> CIImage {
        guard let kernel = openWaterClarityKernel else { return image }
        return kernel.apply(extent: image.extent, arguments: [image, Float(1.0)]) ?? image
    }
    
    nonisolated private func applyVibrance(_ image: CIImage, parameters: FilterParameters) -> CIImage {
        guard abs(parameters.vibrancy) > 0.001 else { return image }
        guard let filter = CIFilter(name: "CIVibrance") else { return image }
        filter.setValue(image, forKey: kCIInputImageKey)
        filter.setValue(parameters.vibrancy as NSNumber, forKey: "inputAmount")
        return filter.outputImage ?? image
    }
    
    nonisolated private func applyClarity(_ image: CIImage, parameters: FilterParameters) -> CIImage {
        guard parameters.clarity > 0 else { return image }
        guard let filter = CIFilter(name: "CIUnsharpMask") else { return image }
        let intensity = parameters.clarity / 100.0 * 0.45
        filter.setValue(image, forKey: kCIInputImageKey)
        filter.setValue(40.0 as NSNumber, forKey: kCIInputRadiusKey)
        filter.setValue(intensity as NSNumber, forKey: kCIInputIntensityKey)
        return filter.outputImage ?? image
    }
    
    nonisolated private func applyVignette(_ image: CIImage, parameters: FilterParameters) -> CIImage {
        guard abs(parameters.vignetteIntensity) > 0.001 else { return image }
        guard let filter = CIFilter(name: "CIVignette") else { return image }
        filter.setValue(image, forKey: kCIInputImageKey)
        filter.setValue(parameters.vignetteIntensity as NSNumber, forKey: kCIInputIntensityKey)
        filter.setValue(parameters.vignetteRadius as NSNumber, forKey: kCIInputRadiusKey)
        return filter.outputImage ?? image
    }
    
    nonisolated private func applyRGBMultipliers(_ image: CIImage, parameters: FilterParameters) -> CIImage {
        return applyColorMatrix(
            image,
            redMultiplier: parameters.redMultiplier,
            greenMultiplier: parameters.greenMultiplier,
            blueMultiplier: parameters.blueMultiplier,
            shadowProtect: true
        )
    }
    
    nonisolated private func applyColorMatrix(
        _ image: CIImage,
        redMultiplier: Double,
        greenMultiplier: Double,
        blueMultiplier: Double,
        shadowProtect: Bool = false
    ) -> CIImage {
        guard let filter = CIFilter(name: "CIColorMatrix") else {
            return image
        }
        
        // Validate multipliers to prevent NaN, infinity, or extreme values that cause artifacts
        let safeRed = (redMultiplier.isFinite && !redMultiplier.isNaN) ? max(0.0, min(10.0, redMultiplier)) : 1.0
        let safeGreen = (greenMultiplier.isFinite && !greenMultiplier.isNaN) ? max(0.0, min(10.0, greenMultiplier)) : 1.0
        let safeBlue = (blueMultiplier.isFinite && !blueMultiplier.isNaN) ? max(0.0, min(10.0, blueMultiplier)) : 1.0
        
        if shadowProtect && (safeRed > 1.001 || safeGreen != 1.0 || safeBlue != 1.0) {
            return applyShadowProtectedChannelGains(
                image,
                red: safeRed,
                green: safeGreen,
                blue: safeBlue
            )
        }
        
        filter.setValue(image, forKey: kCIInputImageKey)
        
        // Red channel - multiply red by redMultiplier
        let rVec = CIVector(x: CGFloat(safeRed), y: 0, z: 0, w: 0)
        filter.setValue(rVec, forKey: "inputRVector")
        
        // Green channel - multiply green by greenMultiplier
        let gVec = CIVector(x: 0, y: CGFloat(safeGreen), z: 0, w: 0)
        filter.setValue(gVec, forKey: "inputGVector")
        
        // Blue channel - multiply blue by blueMultiplier
        let bVec = CIVector(x: 0, y: 0, z: CGFloat(safeBlue), w: 0)
        filter.setValue(bVec, forKey: "inputBVector")
        
        // Alpha channel (unchanged)
        filter.setValue(CIVector(x: 0, y: 0, z: 0, w: 1), forKey: "inputAVector")
        
        // Offset (no offset)
        filter.setValue(CIVector(x: 0, y: 0, z: 0, w: 0), forKey: "inputBiasVector")
        
        guard let output = filter.outputImage else {
            return image
        }
        
        // Validate output extent to prevent artifacts
        if output.extent.isEmpty || output.extent.isInfinite {
            return image
        }
        
        return output
    }
    
    nonisolated private func applyShadowProtectedChannelGains(
        _ image: CIImage,
        red: Double,
        green: Double,
        blue: Double
    ) -> CIImage {
        guard let kernel = shadowProtectedGainsKernel else {
            return applyColorMatrix(image, redMultiplier: red, greenMultiplier: green, blueMultiplier: blue, shadowProtect: false)
        }
        return kernel.apply(
            extent: image.extent,
            roiCallback: { _, rect in rect },
            arguments: [image, Float(red), Float(green), Float(blue)]
        ) ?? image
    }
    
    // MARK: - Depth-Aware Helpers
    
    nonisolated private func computeDepthAwareStats(for image: CIImage) -> (blueDominance: Double, hazeFactor: Double) {
        let avg = calculateAverageColor(image)
        let avgRed = max(0.0, min(1.0, avg.red))
        let avgGreen = max(0.0, min(1.0, avg.green))
        let avgBlue = max(0.0, min(1.0, avg.blue))
        
        let midRG = (avgRed + avgGreen) * 0.5
        let blueDominance = max(0.0, avgBlue - midRG)
        
        let maxChannel = max(avgRed, max(avgGreen, avgBlue))
        let minChannel = min(avgRed, min(avgGreen, avgBlue))
        let chroma = maxChannel - minChannel
        let hazeFactor = max(0.0, min(1.0, 1.0 - chroma * 2.0))
        
        return (blueDominance: min(1.0, blueDominance * 2.0), hazeFactor: hazeFactor)
    }
    
    nonisolated private func computeWhiteBalanceNudges(from stats: HistogramStats, autoFactor: Double) -> (temp: Double, tint: Double) {
        let avgRG = (stats.averageRed + stats.averageGreen) * 0.5
        let avgRB = (stats.averageRed + stats.averageBlue) * 0.5
        let blueBias = stats.averageBlue - avgRG
        let greenBias = stats.averageGreen - avgRB
        
        let tempAdjust = blueBias * 40.0
        let tintAdjust = -greenBias * 50.0
        let contrastLift = max(0.0, 0.2 - stats.contrastEstimate) * 15.0
        let luminanceLift = max(0.0, 0.3 - stats.luminance) * 20.0
        
        let tempNudge = (tempAdjust + contrastLift) * autoFactor
        let tintNudge = (tintAdjust + luminanceLift * 0.2) * autoFactor
        
        return (tempNudge, tintNudge)
    }
    
    // MARK: - Guided Filter Helpers
    
    nonisolated private func applyGuidedFilter(_ image: CIImage, denoiseStrength: Double, sharpenStrength: Double) -> CIImage {
        let dStrength = max(0.0, min(1.0, denoiseStrength))
        let sStrength = max(0.0, min(1.0, sharpenStrength))
        guard (dStrength > 0.0001 || sStrength > 0.0001),
              let kernel = GuidedFilterKernel.shared else {
            return image
        }
        
        return kernel.apply(
            extent: image.extent,
            roiCallback: { _, rect in rect },
            arguments: [image, CGFloat(dStrength), CGFloat(sStrength)]
        ) ?? image
    }

    nonisolated private func applyLuminancePreservation(original: CIImage, corrected: CIImage) -> CIImage {
        guard let kernel = luminancePreservationKernel else { return corrected }
        
        // 1. Measure Average Luminance of the ORIGINAL (Bright but Green)
        // We use CIAreaAverage to squash the image to 1x1 pixel
        let originalAvg = original.applyingFilter("CIAreaAverage", parameters: [
            kCIInputExtentKey: original.extent
        ])
        
        // 2. Measure Average Luminance of the CORRECTED (Balanced but Dark)
        let correctedAvg = corrected.applyingFilter("CIAreaAverage", parameters: [
            kCIInputExtentKey: corrected.extent
        ])
        
        // 3. Create a Kernel to Divide and Scale
        // We want: Output = Corrected * (OriginalLuma / CorrectedLuma)
        // This restores the light energy lost during White Balance
        
        return kernel.apply(extent: corrected.extent, arguments: [
            originalAvg,
            correctedAvg,
            corrected
        ]) ?? corrected
    }
}

// MARK: - Diagnostics Helpers

nonisolated private final class DepthAwareDiagnosticsState {
    private let lock = NSLock()
    private var fallbackActive: Bool = false
    
    nonisolated func get() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return fallbackActive
    }
    
    nonisolated func set(_ flag: Bool) {
        lock.lock()
        fallbackActive = flag
        lock.unlock()
    }
}

