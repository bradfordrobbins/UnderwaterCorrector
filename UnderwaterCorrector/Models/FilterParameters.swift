//
//  FilterParameters.swift
//  UnderwaterCorrector
//
//  Filter parameters model matching the Python implementation
//

import Foundation

struct FilterParameters: Codable, Equatable {
    enum WaterProfile: String, Codable, CaseIterable, Identifiable {
        case caribbeanWarm
        case temperateSea
        case freshwater
        case pool
        
        var id: String { rawValue }
        
        var displayName: String {
            switch self {
            case .caribbeanWarm: return "Caribbean Warm"
            case .temperateSea: return "Temperate Sea"
            case .freshwater: return "Freshwater"
            case .pool: return "Pool"
            }
        }
    }
    
    // Manual RGB multipliers (0.0-4.0)
    var redMultiplier: Double = 1.8
    var greenMultiplier: Double = 1.1
    var blueMultiplier: Double = 0.9
    
    // Depth-based auto correction (optional - nil means manual mode)
    var depth: Double? = nil              // 10-150 feet (warm salt water)
    
    // Auto correction parameters
    var autoStrength: Double = 50.0      // 0-100
    var whiteBalanceTemp: Double = 100.0  // 0-200, 100=neutral
    var whiteBalanceTint: Double = 100.0  // 0-200, 100=neutral
    var saturation: Double = 105.0        // 0-200, 100=no change
    var contrast: Double = 100.0          // 0-200, 100=no change
    var gamma: Double = 100.0             // 50-200, 100=no change
    var depthStrength: Double = 50.0      // 0-100 (calculated from depth when depth is set)
    var sharpening: Double = 0.0          // 0-100
    
    // Advanced filter parameters
    var exposureFusionStrength: Double = 50.0  // 0-100, brings out dark area detail
    
    // Exposure Fusion parameters (all exposed for full control)
    var brightnessAmount: Double = 100.0  // 0-200, 100=no change, overall image brightness
    var exposureFusionSaturationAmount: Double = 110.0  // 0-200, 100=no change, color intensity in Exposure Fusion
    var exposureFusionContrastWeight: Double = 1.0  // 0.0-2.0, controls contrast in fusion (1.0 = neutral)
    var exposureFusionChromaWeight: Double = 0.72  // 0.0-3.0, controls color intensity boost
    var exposureFusionDarkGamma: Double = 4.0  // 1.0-10.0, controls highlight recovery (higher = more recovery)
    var exposureFusionBrightGamma: Double = 0.18  // 0.1-1.0, controls shadow lifting (lower = more lifting)
    var exposureFusionWellExposedSigma: Double = 0.4  // 0.1-1.0, controls well-exposed pixel detection (higher = less strict)
    
    var dehazingIntensity: Double = 50.0      // 0-100, removes haze and improves visibility
    var claheStrength: Double = 35.0          // 0-100, strength of CLAHE effect
    var claheTileSize: Double = 8.0           // 4-32, tile size for CLAHE
    var claheClipLimit: Double = 2.0           // 1.0-4.0, contrast limiting for CLAHE
    var noiseReduction: Double = 0.0          // 0-100, reduces noise while preserving detail
    
    // RGB finishing (post-LAB; keep conservative — halos if too strong)
    var shadowAmount: Double = 0.28           // 0-1, CIHighlightShadowAdjust shadow lift
    var highlightAmount: Double = 0.50        // 0-1, highlight recovery
    var highlightShadowRadius: Double = 10.0  // 0-100, blend radius (0 = skip stage)
    var vibrancy: Double = 0.10               // -1…1, CIVibrance amount
    var clarity: Double = 0.0                 // 0-100, local contrast via unsharp mask (off by default)
    var vignetteIntensity: Double = 0.0       // -2…2, CIVignette intensity
    var vignetteRadius: Double = 1.0          // 0-2, CIVignette radius
    
    var waterProfile: WaterProfile = .caribbeanWarm
    
    /// Neutralize blue open-water veiling (clearer, less saturated ocean look).
    var openWaterClarityEnabled: Bool = false
    
    // Dual-pipeline tuning (simple UI)
    var backgroundShadowAmount: Double = 0.0
    var backgroundHighlightAmount: Double = 0.40
    var backgroundContrastScale: Double = 1.05
    var backgroundSaturationScale: Double = 0.95
    /// Open-water dehaze only (0–15 typical); depth curve fills this in simple UI mode.
    var backgroundDehazeIntensity: Double = 0.0
    /// Blue/cyan luminance on water pixels (depth curve; not exposed as its own slider yet).
    var backgroundBlueLuminanceScale: Double = 1.0
    var foregroundSaturationScale: Double = 1.15
    var foregroundSharpenIntensity: Double = 0.5
    /// 0 = depth/profile prior only, 1 = fully image-measured white balance (shades-of-gray).
    var whiteBalanceAdaptiveStrength: Double = 0.75
    /// α for subject red reconstruction (Ancuti). 1.0 = standard, 0 = off.
    var foregroundRedRecovery: Double = 1.0
    /// Post-correction "look" grade (red mix, hue-selective saturation, S-curve). 0 = off.
    var lookStrength: Double = 0.6
    
    static let `default`: FilterParameters = {
        FilterParameters.calculateParametersFromDepth(40.0, profile: .caribbeanWarm)
    }()
    
    // Helper to validate and clamp values
    func validated() -> FilterParameters {
        var params = self
        // Clamp depth if set
        if let depthValue = params.depth {
            params.depth = max(10.0, min(150.0, depthValue))
        }
        params.redMultiplier = max(0.0, min(4.0, params.redMultiplier))
        params.greenMultiplier = max(0.0, min(4.0, params.greenMultiplier))
        params.blueMultiplier = max(0.0, min(4.0, params.blueMultiplier))
        params.autoStrength = max(0.0, min(100.0, params.autoStrength))
        params.whiteBalanceTemp = max(0.0, min(200.0, params.whiteBalanceTemp))
        params.whiteBalanceTint = max(0.0, min(200.0, params.whiteBalanceTint))
        params.saturation = max(0.0, min(200.0, params.saturation))
        params.contrast = max(0.0, min(200.0, params.contrast))
        params.gamma = max(50.0, min(200.0, params.gamma))
        params.depthStrength = max(0.0, min(100.0, params.depthStrength))
        params.sharpening = max(0.0, min(100.0, params.sharpening))
        params.exposureFusionStrength = max(0.0, min(100.0, params.exposureFusionStrength))
        params.brightnessAmount = max(0.0, min(200.0, params.brightnessAmount))
        params.exposureFusionSaturationAmount = max(0.0, min(200.0, params.exposureFusionSaturationAmount))
        params.exposureFusionContrastWeight = max(0.0, min(2.0, params.exposureFusionContrastWeight))
        params.exposureFusionChromaWeight = max(0.0, min(3.0, params.exposureFusionChromaWeight))
        params.exposureFusionDarkGamma = max(1.0, min(10.0, params.exposureFusionDarkGamma))
        params.exposureFusionBrightGamma = max(0.1, min(1.0, params.exposureFusionBrightGamma))
        params.exposureFusionWellExposedSigma = max(0.1, min(1.0, params.exposureFusionWellExposedSigma))
        params.dehazingIntensity = max(0.0, min(100.0, params.dehazingIntensity))
        params.claheStrength = max(0.0, min(100.0, params.claheStrength))
        params.claheTileSize = max(4.0, min(32.0, params.claheTileSize))
        params.claheClipLimit = max(1.0, min(4.0, params.claheClipLimit))
        params.noiseReduction = max(0.0, min(100.0, params.noiseReduction))
        params.shadowAmount = max(0.0, min(1.0, params.shadowAmount))
        params.highlightAmount = max(0.0, min(1.0, params.highlightAmount))
        params.highlightShadowRadius = max(0.0, min(100.0, params.highlightShadowRadius))
        params.vibrancy = max(-1.0, min(1.0, params.vibrancy))
        params.clarity = max(0.0, min(100.0, params.clarity))
        params.vignetteIntensity = max(-2.0, min(2.0, params.vignetteIntensity))
        params.vignetteRadius = max(0.0, min(2.0, params.vignetteRadius))
        params.backgroundShadowAmount = max(0.0, min(1.0, params.backgroundShadowAmount))
        params.backgroundHighlightAmount = max(0.0, min(1.0, params.backgroundHighlightAmount))
        params.backgroundContrastScale = max(0.8, min(1.25, params.backgroundContrastScale))
        params.backgroundSaturationScale = max(0.85, min(1.15, params.backgroundSaturationScale))
        params.backgroundDehazeIntensity = max(0.0, min(30.0, params.backgroundDehazeIntensity))
        params.backgroundBlueLuminanceScale = max(0.9, min(1.25, params.backgroundBlueLuminanceScale))
        params.foregroundSaturationScale = max(1.0, min(1.6, params.foregroundSaturationScale))
        params.foregroundSharpenIntensity = max(0.0, min(1.0, params.foregroundSharpenIntensity))
        params.whiteBalanceAdaptiveStrength = max(0.0, min(1.0, params.whiteBalanceAdaptiveStrength))
        params.foregroundRedRecovery = max(0.0, min(2.0, params.foregroundRedRecovery))
        params.lookStrength = max(0.0, min(1.0, params.lookStrength))
        return params
    }
    
    // Calculate all parameters from depth (warm salt water)
    // Based on light absorption: red wavelengths absorbed first, then green, blue penetrates deepest
    static func calculateParametersFromDepth(_ depth: Double, profile: WaterProfile = .caribbeanWarm) -> FilterParameters {
        let clampedDepth = max(10.0, min(150.0, depth))
        let depthOffset = clampedDepth - 10.0 // Offset from minimum depth (10 feet)
        
        var params = FilterParameters()
        params.depth = clampedDepth
        params.waterProfile = profile
        
        // --- STAGE 1: EXPOSURE FUSION (Structure) ---
        
        // Bright Gamma: Adjust based on depth
        // Shallow water needs more aggressive shadow lifting to compensate for heavy green removal
        if clampedDepth < 40.0 {
            // Higher value = less shadow lift in fusion (avoids milky/halos with tone stage)
            params.exposureFusionBrightGamma = 0.72
        } else {
            // Deep water: Drop Gamma to 0.50 for deep water to really open up the dark rocks
            // Deep water has very weak signal, needs aggressive shadow lifting
            params.exposureFusionBrightGamma = 0.50
        }
        
        // Dark Gamma: ~3.0 - 4.0 (Recovers highlights)
        params.exposureFusionDarkGamma = 3.0
        
        // Contrast Weight: Keep at 1.0 (Preserves detail/texture)
        params.exposureFusionContrastWeight = 1.0
        
        // CHROMA WEIGHT:
        // Old (Neon): 1.0
        // Old (Grey): 0.0
        // New (Balanced): 0.9 (More color retention without neon)
        // This tells the engine: "Sharpness is #1, but if you have a colorful pixel, I want it."
        params.exposureFusionChromaWeight = 0.72
        
        // Exposure Fusion Strength: primary detail tool (moderate–strong blend)
        params.exposureFusionStrength = min(70.0, 52.0 + depthOffset * 0.15)
        
        // FUSION SATURATION:
        // Small internal boost to avoid EF washing color.
        params.exposureFusionSaturationAmount = 105.0
        
        // Well Exposed Sigma: Default good starting point
        params.exposureFusionWellExposedSigma = min(1.0, 0.65 + depthOffset * 0.0025)
        
        // --- BRIGHTNESS COMPENSATION (THE DARKNESS FIX) ---
        if clampedDepth < 40.0 {
            // SHALLOW WATER: Moderate brightness boost
            // Keep the "Moderate" settings from the previous step.
            // Gamma 0.55 is safe (not too flat, not too dark).
            params.brightnessAmount = 110.0
        } else {
            // Deep Water needs a massive lift because we filtered out so much Blue/Green energy.
            // Bump this to 125.0
            params.brightnessAmount = 125.0
        }

        
        // --- STAGE 2: UDCP COLOR (Physics) ---
        
        // Depth Strength: Controls the UDCP mask intensity
        // Shallow water (< 30ft): Almost zero physics boost - rely on White Balance/Tint
        // Deep water (>= 30ft): Linear increase for physics-based correction
        // This prevents "Pink Sand" artifact in shallow water where rocks are bright cyan
        if clampedDepth < 30.0 {
            // Shallow: lean on WB/RGB; still give enough mask strength to see correction at ~20–30 ft
            params.depthStrength = max(0.0, (clampedDepth - 10.0) * 2.5)
        } else {
            // Deep water: ramp from 30% at 30ft to 100% at deeper depths
            params.depthStrength = min(100.0, 30.0 + (clampedDepth - 30.0) * 0.5)
        }
        
        // Auto Strength: Master gain control
        params.autoStrength = 100.0
        
        // --- STAGE 3: GLOBAL POLISH (LAB) ---
        
        // Legacy / advanced WB curve (simple UI leaves temp/tint neutral; AdaptiveWhiteBalance carries depth).
        if clampedDepth <= 45.0 {
            params.whiteBalanceTint = max(88.0, 100.0 - (clampedDepth - 10.0) * 0.55)
            params.whiteBalanceTemp = min(118.0, 100.0 + (clampedDepth - 10.0) * 0.45)
            params.saturation = 110.0
        } else {
            params.whiteBalanceTint = max(90.0, 92.0 - (clampedDepth - 45.0) * 0.08)
            params.whiteBalanceTemp = min(128.0, 112.0 + (clampedDepth - 45.0) * 0.35)
            params.saturation = 140.0
        }
        
        // Contrast: moderate increase with depth for better detail
        // 100% at 10ft (neutral), ~120% at 150ft (better detail)
        params.contrast = min(155.0, 100.0 + depthOffset * 0.18)
        
        // Sharpening: moderate increase at depth (water reduces clarity)
        params.sharpening = min(100.0, 10.0 + depthOffset * 0.6)
        
        // Global RGB compensation (works with depth-aware mask + white balance)
        params.redMultiplier = min(2.4, 1.12 + depthOffset * 0.014)
        params.greenMultiplier = max(0.88, 1.04 - depthOffset * 0.0025)
        params.blueMultiplier = max(0.82, 0.98 - depthOffset * 0.0035)
        
        params.dehazingIntensity = min(70.0, 22.0 + depthOffset * 0.35)
        params.claheStrength = min(50.0, 28.0 + depthOffset * 0.18)
        params.claheTileSize = min(16.0, 8.0 + depthOffset / 17.5)
        params.claheClipLimit = min(2.5, 1.3 + depthOffset / 90.0)
        params.noiseReduction = min(60.0, depthOffset / 3.0)
        
        return params
    }
    
    // Check if parameters are in auto mode (depth is set)
    var isAutoMode: Bool {
        return depth != nil
    }
    
    // Apply depth-based calculation if depth is set, otherwise return self
    // Preserves manual overrides: if a parameter differs significantly from auto-calculated value,
    // it's considered a manual override and is preserved
    func withDepthCalculation() -> FilterParameters {
        guard let depthValue = depth else {
            return self
        }
        
        let autoCalculated = FilterParameters.calculateParametersFromDepth(depthValue, profile: waterProfile)
        var merged = self
        
        // Tolerance for considering a value "manually adjusted" vs auto-calculated
        // If current value differs by MORE than tolerance from auto-calculated, preserve it (manual override)
        // If current value is WITHIN tolerance, update it to auto-calculated (user hasn't manually adjusted)
        let tolerance = 5.0
        
        // Only override parameters that are close to their auto-calculated values
        // This preserves manual slider adjustments (values far from auto-calculated)
        
        if abs(self.autoStrength - autoCalculated.autoStrength) <= tolerance {
            merged.autoStrength = autoCalculated.autoStrength
        }
        if abs(self.whiteBalanceTemp - autoCalculated.whiteBalanceTemp) <= tolerance {
            merged.whiteBalanceTemp = autoCalculated.whiteBalanceTemp
        }
        if abs(self.whiteBalanceTint - autoCalculated.whiteBalanceTint) <= tolerance {
            merged.whiteBalanceTint = autoCalculated.whiteBalanceTint
        }
        if abs(self.saturation - autoCalculated.saturation) <= tolerance {
            merged.saturation = autoCalculated.saturation
        }
        if abs(self.contrast - autoCalculated.contrast) <= tolerance {
            merged.contrast = autoCalculated.contrast
        }
        if abs(self.gamma - autoCalculated.gamma) <= tolerance {
            merged.gamma = autoCalculated.gamma
        }
        if abs(self.depthStrength - autoCalculated.depthStrength) <= tolerance {
            merged.depthStrength = autoCalculated.depthStrength
        }
        if abs(self.sharpening - autoCalculated.sharpening) <= tolerance {
            merged.sharpening = autoCalculated.sharpening
        }
        if abs(self.redMultiplier - autoCalculated.redMultiplier) <= tolerance * 0.1 {
            merged.redMultiplier = autoCalculated.redMultiplier
        }
        if abs(self.greenMultiplier - autoCalculated.greenMultiplier) <= tolerance * 0.1 {
            merged.greenMultiplier = autoCalculated.greenMultiplier
        }
        if abs(self.blueMultiplier - autoCalculated.blueMultiplier) <= tolerance * 0.1 {
            merged.blueMultiplier = autoCalculated.blueMultiplier
        }
        // Advanced filters: preserve manual adjustments (if far from auto-calculated)
        // Use larger tolerance for exposure fusion since users will adjust it significantly
        if abs(self.exposureFusionStrength - autoCalculated.exposureFusionStrength) <= tolerance * 2.0 {
            merged.exposureFusionStrength = autoCalculated.exposureFusionStrength
        }
        if abs(self.brightnessAmount - autoCalculated.brightnessAmount) <= tolerance {
            merged.brightnessAmount = autoCalculated.brightnessAmount
        }
        if abs(self.exposureFusionSaturationAmount - autoCalculated.exposureFusionSaturationAmount) <= tolerance {
            merged.exposureFusionSaturationAmount = autoCalculated.exposureFusionSaturationAmount
        }
        if abs(self.exposureFusionContrastWeight - autoCalculated.exposureFusionContrastWeight) <= tolerance * 0.1 {
            merged.exposureFusionContrastWeight = autoCalculated.exposureFusionContrastWeight
        }
        if abs(self.exposureFusionChromaWeight - autoCalculated.exposureFusionChromaWeight) <= tolerance * 0.1 {
            merged.exposureFusionChromaWeight = autoCalculated.exposureFusionChromaWeight
        }
        if abs(self.exposureFusionDarkGamma - autoCalculated.exposureFusionDarkGamma) <= tolerance * 0.2 {
            merged.exposureFusionDarkGamma = autoCalculated.exposureFusionDarkGamma
        }
        if abs(self.exposureFusionBrightGamma - autoCalculated.exposureFusionBrightGamma) <= tolerance * 0.01 {
            merged.exposureFusionBrightGamma = autoCalculated.exposureFusionBrightGamma
        }
        if abs(self.exposureFusionWellExposedSigma - autoCalculated.exposureFusionWellExposedSigma) <= tolerance * 0.01 {
            merged.exposureFusionWellExposedSigma = autoCalculated.exposureFusionWellExposedSigma
        }
        if abs(self.dehazingIntensity - autoCalculated.dehazingIntensity) <= tolerance {
            merged.dehazingIntensity = autoCalculated.dehazingIntensity
        }
        if abs(self.claheTileSize - autoCalculated.claheTileSize) <= tolerance * 0.5 {
            merged.claheTileSize = autoCalculated.claheTileSize
        }
        if abs(self.claheClipLimit - autoCalculated.claheClipLimit) <= tolerance * 0.1 {
            merged.claheClipLimit = autoCalculated.claheClipLimit
        }
        if abs(self.noiseReduction - autoCalculated.noiseReduction) <= tolerance {
            merged.noiseReduction = autoCalculated.noiseReduction
        }
        
        return merged
    }
}

private struct WaterProfileCurves {
    let depthStrengthBase: Double
    let depthStrengthSlope: Double
    let autoStrengthBase: Double
    let autoStrengthSlope: Double
    let gammaBase: Double
    let gammaSlope: Double
    let brightnessBase: Double
    let brightnessSlope: Double
    let redSlope: Double
    let redMax: Double
    let greenSlope: Double
    let greenMax: Double
    let blueSlope: Double
    let blueMin: Double
    let tintMin: Double
    let tintSlope: Double
    let tempBase: Double
    let tempSlope: Double
    let tempMax: Double
    let saturationBase: Double
    let saturationSlope: Double
    let saturationMax: Double
}

extension FilterParameters.WaterProfile {
    fileprivate var curves: WaterProfileCurves {
        switch self {
        case .caribbeanWarm:
            return WaterProfileCurves(
                depthStrengthBase: 20.0, depthStrengthSlope: 0.6,
                autoStrengthBase: 35.0, autoStrengthSlope: 0.65,
                gammaBase: 100.0, gammaSlope: 0.45,
                brightnessBase: 100.0, brightnessSlope: 0.35,
                redSlope: 1.0 / 175.0, redMax: 1.5,
                greenSlope: 1.0 / 260.0, greenMax: 1.3,
                blueSlope: 1.0 / 220.0, blueMin: 0.7,
                tintMin: 35.0, tintSlope: 0.9,
                tempBase: 105.0, tempSlope: 0.85, tempMax: 190.0,
                saturationBase: 105.0, saturationSlope: 0.25, saturationMax: 160.0
            )
        case .temperateSea:
            return WaterProfileCurves(
                depthStrengthBase: 25.0, depthStrengthSlope: 0.75,
                autoStrengthBase: 40.0, autoStrengthSlope: 0.8,
                gammaBase: 105.0, gammaSlope: 0.5,
                brightnessBase: 105.0, brightnessSlope: 0.4,
                redSlope: 1.0 / 150.0, redMax: 1.6,
                greenSlope: 1.0 / 220.0, greenMax: 1.35,
                blueSlope: 1.0 / 200.0, blueMin: 0.65,
                tintMin: 30.0, tintSlope: 1.1,
                tempBase: 110.0, tempSlope: 0.95, tempMax: 195.0,
                saturationBase: 105.0, saturationSlope: 0.28, saturationMax: 165.0
            )
        case .freshwater:
            return WaterProfileCurves(
                depthStrengthBase: 15.0, depthStrengthSlope: 0.45,
                autoStrengthBase: 30.0, autoStrengthSlope: 0.5,
                gammaBase: 100.0, gammaSlope: 0.35,
                brightnessBase: 100.0, brightnessSlope: 0.25,
                redSlope: 1.0 / 220.0, redMax: 1.35,
                greenSlope: 1.0 / 300.0, greenMax: 1.2,
                blueSlope: 1.0 / 260.0, blueMin: 0.75,
                tintMin: 45.0, tintSlope: 0.6,
                tempBase: 100.0, tempSlope: 0.6, tempMax: 180.0,
                saturationBase: 102.0, saturationSlope: 0.18, saturationMax: 150.0
            )
        case .pool:
            return WaterProfileCurves(
                depthStrengthBase: 10.0, depthStrengthSlope: 0.3,
                autoStrengthBase: 20.0, autoStrengthSlope: 0.4,
                gammaBase: 100.0, gammaSlope: 0.25,
                brightnessBase: 100.0, brightnessSlope: 0.2,
                redSlope: 1.0 / 260.0, redMax: 1.25,
                greenSlope: 1.0 / 320.0, greenMax: 1.15,
                blueSlope: 1.0 / 320.0, blueMin: 0.85,
                tintMin: 60.0, tintSlope: 0.4,
                tempBase: 95.0, tempSlope: 0.4, tempMax: 170.0,
                saturationBase: 100.0, saturationSlope: 0.15, saturationMax: 140.0
            )
        }
    }
}


