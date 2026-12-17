//
//  SceneStatistics.swift
//  UnderwaterCorrector
//
//  Weighted colour statistics of a region, computed on the GPU in the
//  CIContext working space (linear sRGB) and read back as a few floats.
//  Used by adaptive white balance, red reconstruction and veil estimation.
//

import CoreImage
import CoreImage.CIFilterBuiltins
import simd

struct RegionColorStats: Equatable {
    /// Weighted arithmetic mean, linear light.
    var mean: SIMD3<Float>
    /// Weighted Minkowski (p-norm) mean, linear light. p = 1 → same as `mean`.
    var minkowski: SIMD3<Float>
    /// Σw / N over the analysed pixels (0…1).
    var coverage: Float

    var isUsable: Bool {
        coverage > 0.002 && mean.allFinite && minkowski.allFinite
    }
}

enum SceneStatistics {
    /// Long edge of the downsampled analysis image. Statistics do not need full resolution.
    static let analysisLongEdge: CGFloat = 256

    /// Weighted moments kernel. `weight` is read from the red channel of the second sampler.
    /// Pixels outside the luma window are faded out so that specular highlights and
    /// noise-floor blacks do not drive the estimate.
    private static let momentsKernel: CIColorKernel? = {
        CIColorKernel(source: """
            kernel vec4 regionMoments(__sample p, __sample w, float power, float lumaLow, float lumaHigh, float mode) {
                vec3 rgb = clamp(p.rgb, 0.0, 1.0);
                float luma = dot(rgb, vec3(0.2126, 0.7152, 0.0722));
                float window = smoothstep(lumaLow * 0.5, lumaLow, luma)
                             * (1.0 - smoothstep(lumaHigh, min(1.0, lumaHigh * 1.25), luma));
                float weight = clamp(w.r, 0.0, 1.0) * window;
                if (mode < 0.5) {
                    return vec4(rgb * weight, 1.0);
                } else if (mode < 1.5) {
                    vec3 powered = vec3(pow(rgb.r, power), pow(rgb.g, power), pow(rgb.b, power));
                    return vec4(powered * weight, 1.0);
                }
                return vec4(weight, weight, weight, 1.0);
            }
        """)
    }()

    /// Computes weighted mean and p-norm mean of `image` under `weight` (nil → uniform).
    /// Returns nil if the kernels or render fail.
    static func regionStats(
        image: CIImage,
        weight: CIImage?,
        context: CIContext,
        minkowskiP: Float = 6.0,
        lumaWindow: (low: Float, high: Float) = (0.006, 0.80)
    ) -> RegionColorStats? {
        guard let kernel = momentsKernel else { return nil }
        let extent = image.extent
        guard !extent.isEmpty, !extent.isInfinite else { return nil }

        // Downsample for speed; bilinear is fine for first/sixth moments.
        let longEdge = max(extent.width, extent.height)
        let scale = min(1.0, analysisLongEdge / longEdge)
        let analysis = scale < 0.999
            ? image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            : image
        let analysisExtent = analysis.extent.integral
        guard analysisExtent.width >= 1, analysisExtent.height >= 1 else { return nil }

        let weightImage: CIImage
        if let weight {
            weightImage = SemanticMaskProvider.scaleMask(weight, to: analysisExtent.size)
                .transformed(by: CGAffineTransform(translationX: analysisExtent.origin.x, y: analysisExtent.origin.y))
        } else {
            weightImage = CIImage(color: CIColor(red: 1, green: 1, blue: 1, alpha: 1)).cropped(to: analysisExtent)
        }

        func moments(mode: Float) -> CIImage? {
            guard let out = kernel.apply(
                extent: analysisExtent,
                arguments: [analysis, weightImage, minkowskiP, lumaWindow.low, lumaWindow.high, mode]
            ) else { return nil }
            let avg = CIFilter.areaAverage()
            avg.inputImage = out
            avg.extent = analysisExtent
            return avg.outputImage
        }

        guard let meanAvg = moments(mode: 0), let powAvg = moments(mode: 1), let weightAvg = moments(mode: 2) else {
            return nil
        }

        // Pack the three 1×1 results into a 3×1 strip so a single readback suffices.
        let strip = meanAvg
            .composited(over: powAvg.transformed(by: CGAffineTransform(translationX: 1, y: 0)))
            .composited(over: weightAvg.transformed(by: CGAffineTransform(translationX: 2, y: 0)))
            .cropped(to: CGRect(x: 0, y: 0, width: 3, height: 1))

        var pixels = [Float](repeating: 0, count: 12)
        let linear = CGColorSpace(name: CGColorSpace.linearSRGB)!
        pixels.withUnsafeMutableBytes { raw in
            context.render(
                strip,
                toBitmap: raw.baseAddress!,
                rowBytes: 12 * MemoryLayout<Float>.size,
                bounds: CGRect(x: 0, y: 0, width: 3, height: 1),
                format: .RGBAf,
                colorSpace: linear
            )
        }

        let sumW = pixels[8]
        guard sumW.isFinite, sumW > 1e-5 else {
            return RegionColorStats(mean: .zero, minkowski: .zero, coverage: 0)
        }
        let mean = SIMD3<Float>(pixels[0], pixels[1], pixels[2]) / sumW
        let powMean = SIMD3<Float>(pixels[4], pixels[5], pixels[6]) / sumW
        let invP = 1.0 / max(1.0, minkowskiP)
        let minkowski = SIMD3<Float>(
            Float(pow(Double(max(0, powMean.x)), Double(invP))),
            Float(pow(Double(max(0, powMean.y)), Double(invP))),
            Float(pow(Double(max(0, powMean.z)), Double(invP)))
        )
        return RegionColorStats(mean: mean, minkowski: minkowski, coverage: sumW)
    }
}

private extension SIMD3 where Scalar == Float {
    var allFinite: Bool { x.isFinite && y.isFinite && z.isFinite }
}
