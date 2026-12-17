//
//  UnderwaterDepthCurves.swift
//  UnderwaterCorrector
//
//  Split depth → tone curves for open water (background) vs subjects (foreground).
//  Background: warmer + brighter as depth increases; less blue chroma at depth.
//

import Foundation

enum UnderwaterDepthCurves {
    struct BackgroundTone: Equatable {
        var shadow: Double
        var highlight: Double
        var contrast: Double
        /// Maps to Background “Blue Saturation” — decreases with depth (deeper = less blue pump).
        var blueSaturation: Double
        /// Blue/cyan luminance lift (increases with depth to offset dark water).
        var blueLuminance: Double
        /// 0–30 (%), veil-removal amount; grows with depth.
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

// MARK: - Water profile anchors

/// Per–water-type defaults fed into the depth curves and the white-balance prior.
struct UnderwaterProfileLUTAnchor: Equatable {
    var blueSatBase: Double
    var blueSatSlope: Double
    var blueLumBase: Double
    var blueLumSlope: Double
    /// Scales the depth prior of the adaptive white balance (1.0 = Caribbean reference).
    var whiteBalancePriorScale: Float
    var dehazeStart: Double
    var dehazeSlope: Double
    var dehazeCap: Double
}

enum UnderwaterProfileCurves {
    static func lutAnchor(for profile: FilterParameters.WaterProfile) -> UnderwaterProfileLUTAnchor {
        switch profile {
        case .caribbeanWarm:
            return UnderwaterProfileLUTAnchor(
                blueSatBase: 1.02, blueSatSlope: 0.0014,
                blueLumBase: 1.06, blueLumSlope: 0.0028,
                whiteBalancePriorScale: 1.0,
                dehazeStart: 25, dehazeSlope: 0.12, dehazeCap: 12
            )
        case .temperateSea:
            return UnderwaterProfileLUTAnchor(
                blueSatBase: 0.96, blueSatSlope: 0.0016,
                blueLumBase: 1.10, blueLumSlope: 0.0032,
                whiteBalancePriorScale: 1.18,
                dehazeStart: 20, dehazeSlope: 0.14, dehazeCap: 14
            )
        case .freshwater:
            return UnderwaterProfileLUTAnchor(
                blueSatBase: 1.04, blueSatSlope: 0.0012,
                blueLumBase: 1.03, blueLumSlope: 0.0024,
                whiteBalancePriorScale: 0.88,
                dehazeStart: 30, dehazeSlope: 0.10, dehazeCap: 10
            )
        case .pool:
            return UnderwaterProfileLUTAnchor(
                blueSatBase: 1.08, blueSatSlope: 0.0010,
                blueLumBase: 1.12, blueLumSlope: 0.0034,
                whiteBalancePriorScale: 0.68,
                dehazeStart: 60, dehazeSlope: 0.05, dehazeCap: 4
            )
        }
    }
}
