//
//  PipelineBehaviourTests.swift
//  UnderwaterCorrectorTests
//
//  Synthetic checks that pin down the properties the pipeline is supposed to have:
//  kernels compile, black stays black, neutral stays neutral, a blue cast is reduced
//  rather than merely re-tinted, and sliders have no dead zones.
//

import XCTest
import CoreImage
import UIKit
@testable import UnderwaterCorrector

final class PipelineBehaviourTests: XCTestCase {
    private let context = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.linearSRGB)!])

    // MARK: - Helpers

    /// Renders a synthetic "underwater" frame: a blue-cast field with a grey card,
    /// a warm subject patch and a true-black patch.
    private func syntheticFrame(size: CGSize = CGSize(width: 512, height: 384)) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            // Blue-cast water (what a mid-grey world looks like at ~40 ft).
            UIColor(red: 0.18, green: 0.42, blue: 0.62, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            // Grey card under the same cast (should come out neutral-ish).
            UIColor(red: 0.26, green: 0.50, blue: 0.68, alpha: 1).setFill()
            ctx.fill(CGRect(x: 40, y: 40, width: 120, height: 120))
            // Red-deficient subject (sponge that has lost its red) under the cast.
            UIColor(red: 0.22, green: 0.44, blue: 0.52, alpha: 1).setFill()
            ctx.fill(CGRect(x: 200, y: 60, width: 160, height: 200))
            // True black.
            UIColor.black.setFill()
            ctx.fill(CGRect(x: 400, y: 280, width: 90, height: 90))
        }
    }

    private func meanRGB(of image: UIImage, in rect: CGRect) -> SIMD3<Float> {
        guard let cg = image.cgImage else { return .zero }
        let ci = CIImage(cgImage: cg)
        // UIKit rect (top-left origin) → Core Image (bottom-left origin).
        let ciRect = CGRect(x: rect.minX, y: ci.extent.height - rect.maxY, width: rect.width, height: rect.height)
        let avg = CIFilter(name: "CIAreaAverage", parameters: [
            kCIInputImageKey: ci,
            kCIInputExtentKey: CIVector(cgRect: ciRect)
        ])!.outputImage!
        var px = [Float](repeating: 0, count: 4)
        px.withUnsafeMutableBytes { raw in
            context.render(avg, toBitmap: raw.baseAddress!, rowBytes: 16,
                           bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                           format: .RGBAf, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        }
        return SIMD3(px[0], px[1], px[2])
    }

    private func process(_ image: UIImage, settings: SimpleFilterSettings, mask: CIImage? = nil) async throws -> UIImage {
        try await FilterProcessor.shared.processImage(
            image,
            parameters: settings.toFilterParameters(),
            options: settings.toFilterOptions(),
            semanticMask: mask
        )
    }

    // MARK: - Tests

    func testKernelsCompileAndPipelineRuns() async throws {
        let input = syntheticFrame()
        let output = try await process(input, settings: .fromDepth(40, profile: .caribbeanWarm))
        XCTAssertEqual(output.size, input.size)
    }

    func testBlackStaysBlackAndCastIsReduced() async throws {
        let input = syntheticFrame()
        let output = try await process(input, settings: .fromDepth(40, profile: .caribbeanWarm))

        let blackRect = CGRect(x: 410, y: 290, width: 70, height: 70)
        let black = meanRGB(of: output, in: blackRect)
        XCTAssertLessThan(black.max(), 0.03, "black patch lifted to \(black)")

        let cardRect = CGRect(x: 50, y: 50, width: 100, height: 100)
        let cardIn = meanRGB(of: input, in: cardRect)
        let cardOut = meanRGB(of: output, in: cardRect)
        let ratioIn = cardIn.x / max(cardIn.z, 1e-3)
        let ratioOut = cardOut.x / max(cardOut.z, 1e-3)
        XCTAssertGreaterThan(ratioOut, ratioIn * 1.5, "grey card R/B went \(ratioIn) → \(ratioOut); cast not reduced")
        XCTAssertLessThan(ratioOut, 1.6, "grey card over-corrected to R/B \(ratioOut)")
    }

    func testAlreadyBalancedSceneIsLeftAlone() async throws {
        // A neutral frame (e.g. strobe-lit) must not be pushed orange by the depth prior.
        let size = CGSize(width: 256, height: 256)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let neutral = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor(white: 0.45, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
        }
        let output = try await process(neutral, settings: .fromDepth(100, profile: .caribbeanWarm))
        let rgb = meanRGB(of: output, in: CGRect(x: 32, y: 32, width: 192, height: 192))
        let ratio = rgb.x / max(rgb.z, 1e-3)
        XCTAssertEqual(ratio, 1.0, accuracy: 0.25, "neutral frame at 100 ft came out R/B \(ratio)")
    }

    func testSubjectPathCompositesWithMask() async throws {
        // Exercises red reconstruction, foreground tone, composite mask + blend with a
        // synthetic rectangular subject mask (Vision is unavailable on the Simulator).
        let input = syntheticFrame()
        let extent = CGRect(origin: .zero, size: input.size)
        let subjectRect = CGRect(x: 200, y: extent.height - 260, width: 160, height: 200) // CI coords
        let mask = CIImage(color: CIColor.white).cropped(to: subjectRect)
            .composited(over: CIImage(color: CIColor.black).cropped(to: extent))

        let settings = SimpleFilterSettings.fromDepth(60, profile: .caribbeanWarm)
        let withMask = try await process(input, settings: settings, mask: mask)
        let withoutMask = try await process(input, settings: settings)
        XCTAssertEqual(withMask.size, input.size)

        // Subject patch (UIKit coords) should come out at least as red as the unmasked run.
        let patch = CGRect(x: 220, y: 80, width: 120, height: 160)
        let masked = meanRGB(of: withMask, in: patch)
        let plain = meanRGB(of: withoutMask, in: patch)
        XCTAssertGreaterThanOrEqual(masked.x + 0.005, plain.x, "masked subject lost red: \(masked) vs \(plain)")

        // Open water far from the subject must be identical in both runs (hue is shared).
        let water = CGRect(x: 420, y: 20, width: 60, height: 60)
        let waterMasked = meanRGB(of: withMask, in: water)
        let waterPlain = meanRGB(of: withoutMask, in: water)
        XCTAssertEqual(waterMasked.x, waterPlain.x, accuracy: 0.02)
        XCTAssertEqual(waterMasked.z, waterPlain.z, accuracy: 0.02)
    }

    func testSimpleSettingsRoundTripHasNoDeadZone() {
        // Every slider value must survive SimpleFilterSettings → FilterParameters → SimpleFilterSettings.
        var settings = SimpleFilterSettings.fromDepth(40, profile: .caribbeanWarm)
        for kelvin in stride(from: 3500.0, through: 9000.0, by: 25.0) {
            settings.temperature = kelvin
            let back = SimpleFilterSettings.from(settings.toFilterParameters())
            XCTAssertEqual(back.temperature, kelvin, accuracy: 0.01)
        }
        for contrast in stride(from: 100.0, through: 155.0, by: 1.0) {
            settings.foregroundContrast = contrast
            let back = SimpleFilterSettings.from(settings.toFilterParameters())
            XCTAssertEqual(back.foregroundContrast, contrast, accuracy: 0.01)
        }
    }

    // MARK: - Look stage

    private func renderMean(_ image: CIImage, rect: CGRect) -> SIMD3<Float> {
        let avg = CIFilter(name: "CIAreaAverage", parameters: [
            kCIInputImageKey: image,
            kCIInputExtentKey: CIVector(cgRect: rect)
        ])!.outputImage!
        var px = [Float](repeating: 0, count: 4)
        px.withUnsafeMutableBytes { raw in
            context.render(avg, toBitmap: raw.baseAddress!, rowBytes: 16,
                           bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                           format: .RGBAf, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        }
        return SIMD3(px[0], px[1], px[2])
    }

    /// Linear-light patch image (what the look stage sees inside the pipeline).
    private func linearPatch(_ srgb: SIMD3<Float>, size: CGFloat = 32) -> CIImage {
        func lin(_ v: Float) -> CGFloat {
            CGFloat(v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4))
        }
        return CIImage(color: CIColor(red: lin(srgb.x), green: lin(srgb.y), blue: lin(srgb.z)))
            .cropped(to: CGRect(x: 0, y: 0, width: size, height: size))
    }

    func testLookStrengthZeroIsIdentity() {
        let patch = linearPatch(SIMD3(0.45, 0.72, 0.84))
        let out = UnderwaterLook.apply(to: patch, params: LookParameters(strength: 0))
        XCTAssertTrue(out === patch, "strength 0 must short-circuit to the input image")
    }

    func testLookPreservesNeutralsAndEndpoints() {
        let rect = CGRect(x: 0, y: 0, width: 32, height: 32)
        let full = LookParameters(strength: 1)
        for grey: Float in [0.0, 0.18, 0.5, 0.8, 1.0] {
            let out = renderMean(UnderwaterLook.apply(to: linearPatch(SIMD3(repeating: grey)), params: full), rect: rect)
            XCTAssertEqual(out.x, out.y, accuracy: 0.01, "grey \(grey) picked up a tint: \(out)")
            XCTAssertEqual(out.y, out.z, accuracy: 0.01, "grey \(grey) picked up a tint: \(out)")
            if grey == 0.0 { XCTAssertLessThan(out.max(), 0.01, "black lifted to \(out)") }
            if grey == 1.0 { XCTAssertGreaterThan(out.min(), 0.99, "white dropped to \(out)") }
        }
    }

    func testLookWarmsWarmHuesAndDeepensWater() {
        let rect = CGRect(x: 0, y: 0, width: 32, height: 32)
        let full = LookParameters(strength: 1)

        // Sand / skin-ish patch that has lost red after WB (yellow-green lean).
        let warmIn = SIMD3<Float>(0.70, 0.66, 0.56)
        let warmOut = renderMean(UnderwaterLook.apply(to: linearPatch(warmIn), params: full), rect: rect)
        XCTAssertGreaterThan(warmOut.x / max(warmOut.z, 1e-3), warmIn.x / warmIn.z,
                             "warm patch did not gain red: \(warmIn) → \(warmOut)")

        // Open water patch should get bluer (lower R/B), not greyer.
        let waterIn = SIMD3<Float>(0.45, 0.72, 0.84)
        let waterOut = renderMean(UnderwaterLook.apply(to: linearPatch(waterIn), params: full), rect: rect)
        XCTAssertLessThan(waterOut.x / max(waterOut.z, 1e-3), waterIn.x / waterIn.z,
                          "water patch did not deepen: \(waterIn) → \(waterOut)")
        let satIn = (waterIn.max() - waterIn.min()) / waterIn.max()
        let satOut = (waterOut.max() - waterOut.min()) / waterOut.max()
        XCTAssertGreaterThan(satOut, satIn, "water lost saturation: \(satIn) → \(satOut)")
    }

    func testLookStrengthRoundTripsThroughSimpleSettings() {
        var settings = SimpleFilterSettings.fromDepth(40, profile: .caribbeanWarm)
        for strength in stride(from: 0.0, through: 1.0, by: 0.05) {
            settings.lookStrength = strength
            let back = SimpleFilterSettings.from(settings.toFilterParameters())
            XCTAssertEqual(back.lookStrength, strength, accuracy: 0.001)
        }
    }

    func testWhiteBalanceGainsAreBoundedAndMonotonicInDepth() {
        var previous: Float = 0
        for depth in stride(from: 10.0, through: 150.0, by: 10.0) {
            let g = AdaptiveWhiteBalance.priorGains(depth: depth, profile: .caribbeanWarm)
            XCTAssertGreaterThanOrEqual(g.r, previous)
            XCTAssertLessThanOrEqual(g.r, AdaptiveWhiteBalance.maxRedGain)
            XCTAssertGreaterThanOrEqual(g.b, AdaptiveWhiteBalance.minBlueGain)
            previous = g.r
        }
    }
}
