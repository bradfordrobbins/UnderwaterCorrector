//
//  UnderwaterBackgroundLUT.swift
//  UnderwaterCorrector
//
//  Generates and applies a 33³ RGB LUT for open-water color (replaces weak temp/tint WB).
//

import CoreImage
import Foundation

enum UnderwaterBackgroundLUT {
    static let cubeDimension = 33

    private struct CacheKey: Hashable {
        let depthTenth: Int
        let profile: FilterParameters.WaterProfile
        let tempMilli: Int
        let tintMilli: Int
        let blueSatMilli: Int
        let blueLumMilli: Int
    }

    private static let cacheLock = NSLock()
    private static var cubeCache: [CacheKey: Data] = [:]

    /// Color space for `CIColorCubeWithColorSpace` — must match the image being corrected (P3 photos/video, etc.).
    static func resolvedColorSpace(for image: CIImage) -> CGColorSpace {
        if let attached = image.colorSpace {
            return attached
        }
        if let cgImage = image.cgImage, let embedded = cgImage.colorSpace {
            return embedded
        }
        if let displayP3 = CGColorSpace(name: CGColorSpace.displayP3) {
            return displayP3
        }
        return CGColorSpace(name: CGColorSpace.sRGB)!
    }

    static func apply(to image: CIImage, parameters: FilterParameters) -> CIImage {
        let depth = parameters.depth ?? 40.0
        let inputs = UnderwaterColorCurves.backgroundLUTInputs(
            depth: depth,
            profile: parameters.waterProfile,
            whiteBalanceTemp: parameters.whiteBalanceTemp,
            whiteBalanceTint: parameters.whiteBalanceTint,
            blueSaturationScale: parameters.backgroundSaturationScale,
            blueLuminanceScale: parameters.backgroundBlueLuminanceScale
        )

        let key = CacheKey(
            depthTenth: Int((depth * 10).rounded()),
            profile: parameters.waterProfile,
            tempMilli: Int((parameters.whiteBalanceTemp * 1000).rounded()),
            tintMilli: Int((parameters.whiteBalanceTint * 1000).rounded()),
            blueSatMilli: Int((parameters.backgroundSaturationScale * 1000).rounded()),
            blueLumMilli: Int((parameters.backgroundBlueLuminanceScale * 1000).rounded())
        )

        let cubeData = cachedCubeData(key: key, inputs: inputs)
        guard let filter = CIFilter(name: "CIColorCubeWithColorSpace") else { return image }

        let cubeColorSpace = resolvedColorSpace(for: image)

        filter.setValue(image, forKey: kCIInputImageKey)
        filter.setValue(cubeData, forKey: "inputCubeData")
        filter.setValue(cubeDimension, forKey: "inputCubeDimension")
        filter.setValue(cubeColorSpace, forKey: "inputColorSpace")

        return filter.outputImage ?? image
    }

    private static func cachedCubeData(key: CacheKey, inputs: BackgroundLUTInputs) -> Data {
        cacheLock.lock()
        if let cached = cubeCache[key] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        let data = generateCubeData(inputs: inputs)

        cacheLock.lock()
        cubeCache[key] = data
        if cubeCache.count > 24 {
            cubeCache.removeAll(keepingCapacity: true)
        }
        cacheLock.unlock()

        return data
    }

    static func generateCubeData(inputs: BackgroundLUTInputs) -> Data {
        let dim = cubeDimension
        let cubeSize = dim * dim * dim * 4
        var floats = [Float](repeating: 0, count: cubeSize)

        let warm = inputs.warmStrength
        let tint = inputs.tintBias
        let blueSat = inputs.blueSaturation
        let blueLum = inputs.blueLuminance
        let aquaMix = inputs.aquaGreenMix

        for bIdx in 0..<dim {
            let bIn = Float(bIdx) / Float(dim - 1)
            for gIdx in 0..<dim {
                let gIn = Float(gIdx) / Float(dim - 1)
                for rIdx in 0..<dim {
                    let rIn = Float(rIdx) / Float(dim - 1)

                    let (rOut, gOut, bOut) = mapPixel(
                        r: rIn,
                        g: gIn,
                        b: bIn,
                        warm: warm,
                        tint: tint,
                        blueSat: blueSat,
                        blueLum: blueLum,
                        aquaMix: aquaMix
                    )

                    let offset = (bIdx * dim * dim + gIdx * dim + rIdx) * 4
                    floats[offset] = rOut
                    floats[offset + 1] = gOut
                    floats[offset + 2] = bOut
                    floats[offset + 3] = 1.0
                }
            }
        }

        return Data(bytes: floats, count: floats.count * MemoryLayout<Float>.size)
    }

    /// Global warm/tint + water-masked aqua/sat/lum (same intent as SemanticBackgroundPipeline kernel).
    private static func mapPixel(
        r: Float,
        g: Float,
        b: Float,
        warm: Float,
        tint: Float,
        blueSat: Float,
        blueLum: Float,
        aquaMix: Float
    ) -> (Float, Float, Float) {
        var rf = r + warm * (0.24 - r * 0.14)
        var gf = g + warm * (0.12 - g * 0.06)
        var bf = b - warm * b * 0.30

        rf += tint * -0.18
        gf += tint * 0.24
        bf += tint * -0.10

        let maxRG = max(r, g)
        let blueDom = smoothstep(edge0: 0.02, edge1: 0.18, x: b - maxRG)
        let cyanDom = smoothstep(edge0: 0.04, edge1: 0.20, x: g - r) * (b <= g + 0.08 ? 1.0 : 0.0)
        let w = min(1.0, max(blueDom, cyanDom * 0.9))

        if w > 0.001 {
            var luma = 0.2126 * rf + 0.7152 * gf + 0.0722 * bf
            var cr = rf - luma
            var cg = gf - luma
            var cb = bf - luma

            let satMult = 1.0 + (blueSat - 1.0) * w
            rf = luma + cr * satMult
            gf = luma + cg * satMult
            bf = luma + cb * satMult

            luma = 0.2126 * rf + 0.7152 * gf + 0.0722 * bf
            let lumMult = 1.0 + (blueLum - 1.0) * w
            rf *= lumMult
            gf *= lumMult
            bf *= lumMult

            let bfTarget = min(1.0, bf * 1.02 + 0.01 * w)
            let rfTarget = rf * 0.985
            let gfTarget = min(1.0, gf * 1.04 + 0.02 * w)

            bf = bf + (bfTarget - bf) * w * 0.35
            rf = rf + (rfTarget - rf) * w * 0.25
            gf = gf + (gfTarget - gf) * w * aquaMix
        }

        return (
            clamp01(rf),
            clamp01(gf),
            clamp01(bf)
        )
    }

    private static func smoothstep(edge0: Float, edge1: Float, x: Float) -> Float {
        if edge0 == edge1 { return x < edge0 ? 0 : 1 }
        let t = clamp01((x - edge0) / (edge1 - edge0))
        return t * t * (3 - 2 * t)
    }

    private static func clamp01(_ x: Float) -> Float {
        min(1.0, max(0.0, x))
    }
}
