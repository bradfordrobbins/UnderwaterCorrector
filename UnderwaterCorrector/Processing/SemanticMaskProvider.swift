//
//  SemanticMaskProvider.swift
//  UnderwaterCorrector
//
//  Vision-based foreground segmentation for dual-pipeline compositing (Phase 1).
//

import CoreImage
import CoreImage.CIFilterBuiltins
import UIKit
import Vision

enum SemanticMaskError: LocalizedError {
    case invalidImage
    case noForegroundFound
    case maskGenerationFailed

    var errorDescription: String? {
        switch self {
        case .invalidImage:
            return "Unable to create an image for Vision analysis."
        case .noForegroundFound:
            return "Vision did not detect any foreground subjects."
        case .maskGenerationFailed:
            return "Vision failed to generate a subject mask."
        }
    }
}

enum SemanticMaskSource: String {
    case foregroundInstance
    case personSegmentation
    case underwaterHeuristic
    case objectnessSaliency
    case attentionSaliency

    var statusLabel: String {
        switch self {
        case .foregroundInstance:
            return "subject(s)"
        case .personSegmentation:
            return "person mask"
        case .underwaterHeuristic:
            return "color subject"
        case .objectnessSaliency:
            return "object saliency"
        case .attentionSaliency:
            return "attention saliency"
        }
    }
}

struct SemanticMaskGenerationResult {
    let mask: CIImage
    let featheredMask: CIImage
    let instanceCount: Int
    let source: SemanticMaskSource
    let generationTimeMs: Double
}

final class SemanticMaskProvider {
    static let shared = SemanticMaskProvider()

    private static let instanceMaskBinarizeKernel: CIColorKernel? = {
        CIColorKernel(source: """
            kernel vec4 instanceMaskToAlpha(__sample s) {
                float index = max(s.r, max(s.g, s.b));
                float foreground = index > 0.01 ? 1.0 : 0.0;
                return vec4(foreground, foreground, foreground, 1.0);
            }
        """)
    }()

    private static let underwaterForegroundKernel: CIColorKernel? = {
        CIColorKernel(source: """
            kernel vec4 underwaterForeground(__sample s) {
                float warmth = (s.r - s.b) + 0.35 * (s.g - s.b);
                float sat = max(s.r, max(s.g, s.b)) - min(s.r, min(s.g, s.b));
                float blueWater = smoothstep(0.02, 0.22, s.b - max(s.r, s.g));
                float score = max(0.0, warmth + sat * 0.85 - blueWater * 0.35);
                return vec4(score, score, score, 1.0);
            }
        """)
    }()

    private static let subjectMaskRefinementKernel: CIKernel? = {
        CIKernel(source: """
            kernel vec4 refineSubjectMask(sampler image, sampler maskImage) {
                vec2 coord = samplerCoord(image);
                vec4 pixel = sample(image, coord);
                vec2 maskCoord = samplerCoord(maskImage);
                float m = sample(maskImage, maskCoord).r;

                if (m < 0.08) {
                    return vec4(m, m, m, 1.0);
                }

                vec3 rgb = clamp(pixel.rgb, 0.0, 1.0);
                float luma = dot(rgb, vec3(0.2126, 0.7152, 0.0722));
                float maxRG = max(rgb.r, rgb.g);

                float blueExcess = rgb.b - maxRG;
                float cyanExcess = max(rgb.b, rgb.g) - rgb.r;
                float greenExcess = rgb.g - rgb.r;
                float waterColor = max(
                    smoothstep(-0.015, 0.09, blueExcess),
                    smoothstep(-0.01, 0.11, cyanExcess) * smoothstep(-0.02, 0.07, greenExcess)
                );

                float waterLit = smoothstep(0.035, 0.16, max(rgb.b, rgb.g));
                float lowRed = 1.0 - smoothstep(0.06, 0.18, rgb.r);

                float warmth = rgb.r - rgb.b;
                float sat = max(max(rgb.r, rgb.g), rgb.b) - min(min(rgb.r, rgb.g), rgb.b);
                float isWarmSubject = smoothstep(0.06, 0.22, warmth);
                float isSaturatedSubject = smoothstep(0.18, 0.42, sat);
                float isDarkGear = (1.0 - smoothstep(0.08, 0.28, luma)) * (1.0 - smoothstep(0.05, 0.16, waterLit));
                float isSubject = max(isWarmSubject, max(isSaturatedSubject, isDarkGear));

                float mLeft = sample(maskImage, maskCoord + vec2(-1.0, 0.0)).r;
                float mRight = sample(maskImage, maskCoord + vec2(1.0, 0.0)).r;
                float mUp = sample(maskImage, maskCoord + vec2(0.0, -1.0)).r;
                float mDown = sample(maskImage, maskCoord + vec2(0.0, 1.0)).r;
                float mMin = min(m, min(min(mLeft, mRight), min(mUp, mDown)));
                float mMax = max(m, max(max(mLeft, mRight), max(mUp, mDown)));
                float edgeBand = smoothstep(0.45, 0.92, (mMax - mMin) + 0.22 * (1.0 - mMin));
                float maskInterior = (1.0 - edgeBand) * smoothstep(0.30, 0.85, m);

                float waterPocket = maskInterior
                    * smoothstep(0.30, 0.72, waterColor)
                    * waterLit
                    * lowRed
                    * (1.0 - isSubject);
                float refined = m * (1.0 - clamp(waterPocket, 0.0, 1.0));
                return vec4(refined, refined, refined, 1.0);
            }
        """)
    }()

    var visionAnalysisMaxDimension: CGFloat = 1536
    /// Soft edge width for compositing. Keep small to avoid halos around divers.
    var defaultFeatherRadius: Float = 2.0
    /// Shrinks the mask inward before feathering so aggressive foreground correction
    /// does not bleed into open water at subject boundaries.
    var defaultMaskErosionRadius: Float = 1.5

    private let context: CIContext

    private init() {
        context = CIContext(options: [.useSoftwareRenderer: false])
    }

    func generateMask(
        from image: CIImage,
        featherRadius: Float? = nil
    ) async throws -> SemanticMaskGenerationResult {
        let uiImage = Self.uiImage(from: image)
        guard let uiImage else { throw SemanticMaskError.invalidImage }
        return try await generateMask(from: uiImage, featherRadius: featherRadius)
    }

    /// `image` must already be orientation-normalized (`.up` pixels) — use `UIImage.normalizedUp`.
    func generateMask(
        from image: UIImage,
        featherRadius: Float? = nil
    ) async throws -> SemanticMaskGenerationResult {
        try await Task(priority: .userInitiated) {
            try Self.generateMaskSync(
                from: image,
                visionAnalysisMaxDimension: Self.shared.visionAnalysisMaxDimension,
                featherRadius: featherRadius ?? Self.shared.defaultFeatherRadius
            )
        }.value
    }

    func makeDebugOverlay(source: CIImage, mask: CIImage) -> UIImage? {
        let extent = source.extent
        guard !extent.isEmpty, !extent.isInfinite else { return nil }

        let alignedMask = Self.scaleMask(mask, to: extent.size)

        let highlight = CIImage(color: CIColor(red: 0.15, green: 0.95, blue: 0.35, alpha: 0.45))
            .cropped(to: extent)

        let blend = CIFilter.blendWithMask()
        blend.inputImage = highlight
        blend.backgroundImage = CIImage(color: CIColor.clear).cropped(to: extent)
        blend.maskImage = alignedMask

        guard let tintedHighlight = blend.outputImage else { return nil }

        let composite = CIFilter.sourceOverCompositing()
        composite.inputImage = tintedHighlight
        composite.backgroundImage = source

        guard let output = composite.outputImage,
              let cgImage = context.createCGImage(output, from: extent) else {
            return nil
        }

        return UIImage(cgImage: cgImage, scale: 1.0, orientation: .up)
    }

    func makeDebugOverlay(source: UIImage, mask: CIImage) -> UIImage? {
        guard let ciSource = source.ciImageForPipeline() else { return nil }
        return makeDebugOverlay(source: ciSource, mask: mask)
    }

    private static func generateMaskSync(
        from image: UIImage,
        visionAnalysisMaxDimension: CGFloat,
        featherRadius: Float
    ) throws -> SemanticMaskGenerationResult {
        let start = CFAbsoluteTimeGetCurrent()

        let targetPixelSize = image.pixelSize
        guard targetPixelSize.width >= 1, targetPixelSize.height >= 1 else {
            throw SemanticMaskError.invalidImage
        }

        let analysisImage: UIImage
        if max(targetPixelSize.width, targetPixelSize.height) > visionAnalysisMaxDimension {
            analysisImage = image.normalizedUp(maxPixelDimension: visionAnalysisMaxDimension)
        } else {
            analysisImage = image
        }

        guard let analysisCGImage = analysisImage.cgImage else {
            throw SemanticMaskError.invalidImage
        }

        let handler = VNImageRequestHandler(cgImage: analysisCGImage, orientation: .up, options: [:])

        let resolvedMask: (mask: CIImage, source: SemanticMaskSource, instanceCount: Int)

        let instanceRequest = VNGenerateForegroundInstanceMaskRequest()
        try handler.perform([instanceRequest])

        if let result = instanceRequest.results?.first {
            if !result.allInstances.isEmpty {
                let instances = result.allInstances
                let lowResMaskBuffer = try result.generateMask(forInstances: instances)
                let analysisMask = CIImage(cvPixelBuffer: lowResMaskBuffer)
                let maskImage = scaleMask(analysisMask, to: analysisImage.pixelSize)
                resolvedMask = (maskImage, .foregroundInstance, instances.count)
            } else if let combinedMask = maskFromInstanceMaskBuffer(
                result.instanceMask,
                targetSize: analysisImage.pixelSize
            ) {
                resolvedMask = (combinedMask, .foregroundInstance, 1)
            } else if let resolved = try resolveFallbackMask(
                handler: handler,
                analysisCGImage: analysisCGImage,
                targetSize: analysisImage.pixelSize
            ) {
                resolvedMask = resolved
            } else {
                throw SemanticMaskError.noForegroundFound
            }
        } else if let resolved = try resolveFallbackMask(
            handler: handler,
            analysisCGImage: analysisCGImage,
            targetSize: analysisImage.pixelSize
        ) {
            resolvedMask = resolved
        } else {
            throw SemanticMaskError.noForegroundFound
        }

        var maskImage = resolvedMask.mask
        if analysisImage.pixelSize != targetPixelSize {
            let scaleX = targetPixelSize.width / maskImage.extent.width
            let scaleY = targetPixelSize.height / maskImage.extent.height
            maskImage = maskImage
                .transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
                .cropped(to: CGRect(origin: .zero, size: targetPixelSize))
        }

        let alignedExtent = CGRect(origin: .zero, size: targetPixelSize)
        maskImage = maskImage.cropped(to: alignedExtent)

        guard let sourceCGImage = image.cgImage else {
            throw SemanticMaskError.invalidImage
        }
        let compositeSource = CIImage(cgImage: sourceCGImage)
        let compositeReady = Self.compositeMask(
            from: compositeSource,
            rawMask: maskImage,
            refineMask: true
        )

        let generationTimeMs = (CFAbsoluteTimeGetCurrent() - start) * 1000
        print(
            "SemanticMaskProvider: \(resolvedMask.source.rawValue) mask " +
            "(\(resolvedMask.instanceCount) region(s)) in \(String(format: "%.1f", generationTimeMs))ms " +
            "(target \(Int(targetPixelSize.width))x\(Int(targetPixelSize.height)), " +
            "analysis \(Int(analysisImage.pixelSize.width))x\(Int(analysisImage.pixelSize.height)), " +
            "erosion \(Self.shared.defaultMaskErosionRadius), feather \(Self.shared.defaultFeatherRadius))"
        )

        return SemanticMaskGenerationResult(
            mask: maskImage,
            featheredMask: compositeReady,
            instanceCount: resolvedMask.instanceCount,
            source: resolvedMask.source,
            generationTimeMs: generationTimeMs
        )
    }

    private struct SaliencyMaskResult {
        let mask: CIImage
        let salientRegionCount: Int
    }

    private static func resolveFallbackMask(
        handler: VNImageRequestHandler,
        analysisCGImage: CGImage,
        targetSize: CGSize
    ) throws -> (mask: CIImage, source: SemanticMaskSource, instanceCount: Int)? {
        if let colorMask = generateUnderwaterColorMask(from: analysisCGImage, targetSize: targetSize) {
            return (colorMask, .underwaterHeuristic, 1)
        }
        if let personMask = try generatePersonMask(handler: handler, targetSize: targetSize) {
            return (personMask, .personSegmentation, 1)
        }
        if let objectnessMask = try generateSaliencyMask(
            handler: handler,
            targetSize: targetSize,
            useObjectness: true
        ) {
            return (objectnessMask.mask, .objectnessSaliency, 1)
        }
        if let attentionMask = try generateSaliencyMask(
            handler: handler,
            targetSize: targetSize,
            useObjectness: false
        ) {
            return (attentionMask.mask, .attentionSaliency, 1)
        }
        return nil
    }

    private static func maskFromInstanceMaskBuffer(
        _ pixelBuffer: CVPixelBuffer,
        targetSize: CGSize
    ) -> CIImage? {
        guard let kernel = instanceMaskBinarizeKernel else { return nil }

        let instanceImage = CIImage(cvPixelBuffer: pixelBuffer)
        let extent = instanceImage.extent
        guard let binarized = kernel.apply(extent: extent, arguments: [instanceImage]) else {
            return nil
        }

        let scaled = scaleMask(binarized, to: targetSize)
        let alignedExtent = CGRect(origin: .zero, size: targetSize)
        guard maskHasForeground(scaled.cropped(to: alignedExtent), minimumAverage: 0.02) else {
            return nil
        }
        return scaled
    }

    private static func generateUnderwaterColorMask(
        from cgImage: CGImage,
        targetSize: CGSize
    ) -> CIImage? {
        guard let kernel = underwaterForegroundKernel else { return nil }

        let source = CIImage(cgImage: cgImage)
        let extent = source.extent
        guard let scored = kernel.apply(extent: extent, arguments: [source]) else {
            return nil
        }

        let otsu = CIFilter.colorThresholdOtsu()
        otsu.inputImage = scored
        guard var mask = otsu.outputImage?.cropped(to: extent) else { return nil }

        let close = CIFilter.morphologyMaximum()
        close.inputImage = mask
        close.radius = 2.5
        mask = close.outputImage?.cropped(to: extent) ?? mask

        let open = CIFilter.morphologyMinimum()
        open.inputImage = mask
        open.radius = 1.5
        mask = open.outputImage?.cropped(to: extent) ?? mask

        let scaled = scaleMask(mask, to: targetSize)
        let alignedExtent = CGRect(origin: .zero, size: targetSize)
        guard maskHasForeground(scaled.cropped(to: alignedExtent), minimumAverage: 0.03) else {
            return nil
        }
        return scaled
    }

    private static func generatePersonMask(
        handler: VNImageRequestHandler,
        targetSize: CGSize
    ) throws -> CIImage? {
        let request = VNGeneratePersonSegmentationRequest()
        request.qualityLevel = .accurate
        try handler.perform([request])

        guard let observation = request.results?.first as? VNPixelBufferObservation else {
            return nil
        }

        let mask = scaleMask(CIImage(cvPixelBuffer: observation.pixelBuffer), to: targetSize)
        let extent = CGRect(origin: .zero, size: targetSize)
        guard maskHasForeground(mask.cropped(to: extent), minimumAverage: 0.04) else {
            return nil
        }
        return mask
    }

    private static func generateSaliencyMask(
        handler: VNImageRequestHandler,
        targetSize: CGSize,
        useObjectness: Bool
    ) throws -> SaliencyMaskResult? {
        let request: VNImageBasedRequest = useObjectness
            ? VNGenerateObjectnessBasedSaliencyImageRequest()
            : VNGenerateAttentionBasedSaliencyImageRequest()
        try handler.perform([request])

        guard let observation = request.results?.first as? VNSaliencyImageObservation else {
            return nil
        }

        guard let mask = saliencyHeatmapToMask(
            observation.pixelBuffer,
            targetSize: targetSize
        ) else {
            return nil
        }

        return SaliencyMaskResult(mask: mask, salientRegionCount: 1)
    }

    private static func saliencyHeatmapToMask(
        _ pixelBuffer: CVPixelBuffer,
        targetSize: CGSize
    ) -> CIImage? {
        let extent = CGRect(origin: .zero, size: targetSize)
        let heatmap = CIImage(cvPixelBuffer: pixelBuffer)

        let clamp = CIFilter.colorClamp()
        clamp.inputImage = heatmap
        clamp.minComponents = CIVector(x: 0, y: 0, z: 0, w: 0)
        clamp.maxComponents = CIVector(x: 1, y: 1, z: 1, w: 1)

        let scaled = scaleMask(clamp.outputImage ?? heatmap, to: targetSize)

        let otsu = CIFilter.colorThresholdOtsu()
        otsu.inputImage = scaled
        guard let thresholded = otsu.outputImage?.cropped(to: extent) else { return nil }

        guard maskHasForeground(thresholded, minimumAverage: 0.025) else { return nil }
        return thresholded
    }

    private static func maskHasForeground(_ mask: CIImage, minimumAverage: Float) -> Bool {
        let extent = mask.extent
        guard extent.width > 0, extent.height > 0 else { return false }

        let average = CIFilter.areaAverage()
        average.inputImage = mask
        average.extent = extent

        guard let output = average.outputImage else { return false }

        var pixel = [UInt8](repeating: 0, count: 4)
        Self.shared.context.render(
            output,
            toBitmap: &pixel,
            rowBytes: 4,
            bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
            format: .RGBA8,
            colorSpace: CGColorSpaceCreateDeviceRGB()
        )

        let luminance = (Float(pixel[0]) + Float(pixel[1]) + Float(pixel[2])) / (3 * 255)
        return luminance >= minimumAverage
    }

    /// True when the mask has meaningful foreground coverage (not blank open water).
    static func maskContainsForeground(_ mask: CIImage, minimumAverage: Float = 0.02) -> Bool {
        maskHasForeground(mask, minimumAverage: minimumAverage)
    }

    /// Refine, erode, and lightly feather a raw Vision mask for dual-pipeline compositing.
    /// Order: erode silhouette → carve water pockets → feather blend edge.
    static func compositeMask(
        from source: CIImage,
        rawMask: CIImage,
        refineMask: Bool = true
    ) -> CIImage {
        let extent = source.extent
        guard !extent.isEmpty, !extent.isInfinite else { return rawMask }

        let aligned = scaleMask(rawMask, to: extent.size)
            .cropped(to: CGRect(origin: .zero, size: extent.size))
        var mask = aligned

        let featherRadius: Float
        if refineMask {
            let erosionRadius = Self.shared.defaultMaskErosionRadius
            if erosionRadius > 0 {
                let erode = CIFilter.morphologyMinimum()
                erode.inputImage = mask
                erode.radius = erosionRadius
                mask = erode.outputImage?.cropped(to: extent) ?? mask
            }
            mask = refineSubjectMask(source: source, mask: mask)
            featherRadius = Self.shared.defaultFeatherRadius
        } else {
            // Refinement off: aligned raw mask only (no pocket carve / erosion / feather).
            featherRadius = 0
        }

        guard featherRadius > 0 else { return mask.cropped(to: extent) }

        let blur = CIFilter.gaussianBlur()
        blur.inputImage = mask
        blur.radius = featherRadius
        return blur.outputImage?.cropped(to: extent) ?? mask
    }

    /// Carve lit blue water pockets out of the subject mask so compositing uses the background path.
    static func refineSubjectMask(source: CIImage, mask: CIImage) -> CIImage {
        let extent = source.extent
        guard !extent.isEmpty, !extent.isInfinite,
              let kernel = subjectMaskRefinementKernel else {
            return scaleMask(mask, to: extent.size)
        }

        let alignedMask = scaleMask(mask, to: extent.size)
        guard let refined = kernel.apply(
            extent: extent,
            roiCallback: { _, rect in rect },
            arguments: [source, alignedMask]
        ) else {
            return alignedMask
        }

        return refined.cropped(to: extent)
    }

    /// Scale a Vision mask to exactly cover `targetSize`, preserving top-left alignment.
    static func scaleMask(_ mask: CIImage, to targetSize: CGSize) -> CIImage {
        let extent = mask.extent
        guard extent.width > 0, extent.height > 0,
              targetSize.width > 0, targetSize.height > 0 else {
            return mask
        }

        var aligned = mask.transformed(by: CGAffineTransform(
            translationX: -extent.origin.x,
            y: -extent.origin.y
        ))

        let scaleX = targetSize.width / extent.width
        let scaleY = targetSize.height / extent.height
        aligned = aligned.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
        return aligned.cropped(to: CGRect(origin: .zero, size: targetSize))
    }

    private static func uiImage(from image: CIImage) -> UIImage? {
        let extent = image.extent
        guard !extent.isEmpty, !extent.isInfinite else { return nil }
        let context = CIContext(options: nil)
        guard let cgImage = context.createCGImage(image, from: extent) else { return nil }
        return UIImage(cgImage: cgImage, scale: 1.0, orientation: .up)
    }
}
