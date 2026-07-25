//
//  UnderwaterDepthCurves.swift
//  UnderwaterCorrector
//
//  Split depth → tone curves for open water (background) vs subjects (foreground).
//  Background: warmer + brighter as depth increases; less blue chroma at depth.
//

import Foundation

enum UnderwaterDepthCurves {
    /// Open-water WB only: warm slightly with depth; keep tint near neutral (magenta causes red wash on blue water).
    struct BackgroundWhiteBalance: Equatable {
        var temp: Double
        var tint: Double
    }

    static func backgroundWhiteBalance(
        at depth: Double,
        profile: FilterParameters.WaterProfile
    ) -> BackgroundWhiteBalance {
        let depthOffset = max(0, min(140, depth - 10))
        let anchor = UnderwaterProfileCurves.lutAnchor(for: profile)
        let temp = min(130.0, anchor.tempBase + depthOffset * anchor.tempSlope)
        let tint = max(92.0, min(108.0, anchor.tintBase + depthOffset * anchor.tintSlope))
        return BackgroundWhiteBalance(temp: temp, tint: tint)
    }

    struct BackgroundTone: Equatable {
        var shadow: Double
        var highlight: Double
        var contrast: Double
        /// Maps to Background “Blue Saturation” — decreases with depth (deeper = less blue pump).
        var blueSaturation: Double
        /// Blue/cyan luminance lift (increases with depth to offset dark water).
        var blueLuminance: Double
        /// 0–10 (%), light dehaze only at depth.
        var dehazePercent: Double
    }

    struct ForegroundTone: Equatable {
        var shadow: Double
        var highlight: Double
        var contrast: Double
        var saturation: Double
    }

    static func background(
        at depth: Double,
        profile: FilterParameters.WaterProfile
    ) -> BackgroundTone {
        let clamped = max(10.0, min(150.0, depth))
        let depthOffset = clamped - 10.0
        let params = FilterParameters.calculateParametersFromDepth(clamped, profile: profile)

        let shadow = min(0.25, 0.05 + depthOffset * 0.0020)
        let highlight = min(0.65, 0.38 + depthOffset * 0.0015)
        let contrast = min(1.08, max(0.95, params.contrast / 100.0))

        let anchor = UnderwaterProfileCurves.lutAnchor(for: profile)
        let blueSaturation = max(0.82, min(1.08, anchor.blueSatBase - depthOffset * anchor.blueSatSlope))
        let blueLuminance = min(1.28, anchor.blueLumBase + max(0, clamped - 10) * anchor.blueLumSlope)
        let dehazePercent = min(anchor.dehazeCap, max(0, (clamped - anchor.dehazeStart) * anchor.dehazeSlope))

        return BackgroundTone(
            shadow: shadow,
            highlight: highlight,
            contrast: contrast,
            blueSaturation: blueSaturation,
            blueLuminance: blueLuminance,
            dehazePercent: dehazePercent
        )
    }

    static func foreground(
        at depth: Double,
        profile: FilterParameters.WaterProfile
    ) -> ForegroundTone {
        let clamped = max(10.0, min(150.0, depth))
        let depthOffset = clamped - 10.0
        let params = FilterParameters.calculateParametersFromDepth(clamped, profile: profile)

        let shadow = min(0.40, 0.24 + depthOffset * 0.0012)
        let highlight = min(0.58, 0.48 + depthOffset * 0.0007)
        let contrast = params.contrast
        let saturation = min(1.24, 1.05 + depthOffset * 0.0025)

        return ForegroundTone(
            shadow: shadow,
            highlight: highlight,
            contrast: contrast,
            saturation: saturation
        )
    }
}

// MARK: - Water profile anchors (LUT + auto sliders)

/// Per–water-type defaults fed into depth curves and the background LUT.
struct UnderwaterProfileLUTAnchor: Equatable {
    var tempBase: Double
    var tempSlope: Double
    var tintBase: Double
    var tintSlope: Double
    var blueSatBase: Double
    var blueSatSlope: Double
    var blueLumBase: Double
    var blueLumSlope: Double
    var warmLUTScale: Float
    var tintLUTScale: Float
    var aquaGreenMix: Float
    var dehazeStart: Double
    var dehazeSlope: Double
    var dehazeCap: Double
}

enum UnderwaterProfileCurves {
    static func lutAnchor(for profile: FilterParameters.WaterProfile) -> UnderwaterProfileLUTAnchor {
        switch profile {
        case .caribbeanWarm:
            return UnderwaterProfileLUTAnchor(
                tempBase: 102, tempSlope: 0.42,
                tintBase: 99, tintSlope: -0.07,
                blueSatBase: 1.02, blueSatSlope: 0.0014,
                blueLumBase: 1.06, blueLumSlope: 0.0028,
                warmLUTScale: 1.0, tintLUTScale: 1.0,
                aquaGreenMix: 0.42,
                dehazeStart: 55, dehazeSlope: 0.07, dehazeCap: 5
            )
        case .temperateSea:
            return UnderwaterProfileLUTAnchor(
                tempBase: 108, tempSlope: 0.52,
                tintBase: 97, tintSlope: -0.10,
                blueSatBase: 0.96, blueSatSlope: 0.0016,
                blueLumBase: 1.10, blueLumSlope: 0.0032,
                warmLUTScale: 1.18, tintLUTScale: 1.05,
                aquaGreenMix: 0.36,
                dehazeStart: 45, dehazeSlope: 0.09, dehazeCap: 7
            )
        case .freshwater:
            return UnderwaterProfileLUTAnchor(
                tempBase: 98, tempSlope: 0.34,
                tintBase: 101, tintSlope: 0.04,
                blueSatBase: 1.04, blueSatSlope: 0.0012,
                blueLumBase: 1.03, blueLumSlope: 0.0024,
                warmLUTScale: 0.88, tintLUTScale: 1.12,
                aquaGreenMix: 0.52,
                dehazeStart: 60, dehazeSlope: 0.05, dehazeCap: 4
            )
        case .pool:
            return UnderwaterProfileLUTAnchor(
                tempBase: 96, tempSlope: 0.28,
                tintBase: 100, tintSlope: 0.02,
                blueSatBase: 1.08, blueSatSlope: 0.0010,
                blueLumBase: 1.12, blueLumSlope: 0.0034,
                warmLUTScale: 0.68, tintLUTScale: 0.95,
                aquaGreenMix: 0.44,
                dehazeStart: 70, dehazeSlope: 0.04, dehazeCap: 3
            )
        }
    }
}
