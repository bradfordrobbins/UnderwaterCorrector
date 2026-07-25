//
//  UnderwaterColorCurves.swift
//  UnderwaterCorrector
//
//  Evaluates depth + water profile + UI WB into parameters for the background LUT.
//

import Foundation

struct BackgroundLUTInputs: Equatable {
    var warmStrength: Float
    var tintBias: Float
    var blueSaturation: Float
    var blueLuminance: Float
    var aquaGreenMix: Float
}

enum UnderwaterColorCurves {
    static func backgroundLUTInputs(
        depth: Double,
        profile: FilterParameters.WaterProfile,
        whiteBalanceTemp: Double,
        whiteBalanceTint: Double,
        blueSaturationScale: Double,
        blueLuminanceScale: Double
    ) -> BackgroundLUTInputs {
        let anchor = UnderwaterProfileCurves.lutAnchor(for: profile)
        let depthOffset = max(0, min(140, depth - 10))

        // Absolute UI temp/tint (100 = neutral). Temp: higher Kelvin slider = warmer LUT (Lightroom-style).
        let uiWarm = Float((whiteBalanceTemp - 100.0) / 100.0) * 0.58 * anchor.warmLUTScale
        // Tint: negate so UI + = magenta (less green), UI − = green (Lightroom-style).
        let uiTint = -Float((whiteBalanceTint - 100.0) / 100.0) * 0.62 * anchor.tintLUTScale
        let depthWarm = Float(min(0.32, 0.06 + depthOffset * 0.0026)) * anchor.warmLUTScale

        return BackgroundLUTInputs(
            warmStrength: min(0.92, max(0.04, depthWarm + uiWarm)),
            tintBias: min(0.55, max(-0.55, uiTint)),
            blueSaturation: Float(blueSaturationScale),
            blueLuminance: Float(blueLuminanceScale),
            aquaGreenMix: anchor.aquaGreenMix
        )
    }
}
