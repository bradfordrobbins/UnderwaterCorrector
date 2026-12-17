//
//  SimpleFilterSettings.swift
//  UnderwaterCorrector
//
//  Dual-pipeline UI settings mapped to background + foreground Core Image paths.
//

import Foundation

enum UnderwaterPolishDefaults {
    static let shadowAmount: Double = 0.28
    static let highlightAmount: Double = 0.50
}

struct SimpleFilterSettings: Equatable {
    var depth: Double = 40.0
    var waterProfile: FilterParameters.WaterProfile = .caribbeanWarm
    
    var temperature: Double = 6500.0
    var tint: Double = 0.0
    /// 0 = depth prior only, 1 = fully measured from the image.
    var autoWhiteBalance: Double = 0.75
    
    // Background pipeline (open water)
    /// Veil (haze) removal amount in percent (0–30).
    var haze: Double = 0.0
    var backgroundShadowAmount: Double = 0.0
    var backgroundHighlightAmount: Double = 0.40
    var backgroundContrast: Double = 1.05
    /// Blue/cyan saturation on water (not global image saturation).
    var backgroundSaturation: Double = 1.04
    
    // Foreground pipeline (subjects)
    var foregroundRedRecovery: Double = 1.0
    var shadowAmount: Double = UnderwaterPolishDefaults.shadowAmount
    var highlightAmount: Double = UnderwaterPolishDefaults.highlightAmount
    var foregroundContrast: Double = 108.0
    var foregroundSaturation: Double = 1.15
    var foregroundSharpenIntensity: Double = 0.5

    // Look (applied to the whole frame after correction)
    /// 0 = correction only, 1 = full LUT-style grade.
    var lookStrength: Double = 0.6
    
    static let defaults = SimpleFilterSettings.fromDepth(40.0, profile: .caribbeanWarm)
    
    static func fromDepth(_ depth: Double, profile: FilterParameters.WaterProfile) -> SimpleFilterSettings {
        var settings = SimpleFilterSettings()
        settings.depth = depth
        settings.waterProfile = profile
        settings.syncFromDepthCurve()
        return settings
    }

    /// Background column defaults from `UnderwaterDepthCurves.background`.
    static func backgroundToneFromDepth(
        _ depth: Double,
        profile: FilterParameters.WaterProfile
    ) -> (shadow: Double, highlight: Double, contrast: Double, saturation: Double) {
        let tone = UnderwaterDepthCurves.background(at: depth, profile: profile)
        return (tone.shadow, tone.highlight, tone.contrast, tone.blueSaturation)
    }

    /// Foreground column defaults from `UnderwaterDepthCurves.foreground`.
    static func foregroundToneFromDepth(
        _ depth: Double,
        profile: FilterParameters.WaterProfile
    ) -> (shadow: Double, highlight: Double, contrast: Double, saturation: Double) {
        let tone = UnderwaterDepthCurves.foreground(at: depth, profile: profile)
        return (tone.shadow, tone.highlight, tone.contrast, tone.saturation)
    }
    
    static func from(_ parameters: FilterParameters) -> SimpleFilterSettings {
        let depthValue = parameters.depth ?? 40.0
        return SimpleFilterSettings(
            depth: depthValue,
            waterProfile: parameters.waterProfile,
            temperature: kelvin(fromWBTemp: parameters.whiteBalanceTemp),
            tint: parameters.whiteBalanceTint - 100.0,
            autoWhiteBalance: parameters.whiteBalanceAdaptiveStrength,
            haze: parameters.backgroundDehazeIntensity,
            backgroundShadowAmount: parameters.backgroundShadowAmount,
            backgroundHighlightAmount: parameters.backgroundHighlightAmount,
            backgroundContrast: parameters.backgroundContrastScale,
            backgroundSaturation: parameters.backgroundSaturationScale,
            foregroundRedRecovery: parameters.foregroundRedRecovery,
            shadowAmount: parameters.shadowAmount,
            highlightAmount: parameters.highlightAmount,
            foregroundContrast: parameters.contrast,
            foregroundSaturation: parameters.foregroundSaturationScale,
            foregroundSharpenIntensity: parameters.foregroundSharpenIntensity,
            lookStrength: parameters.lookStrength
        )
    }
    
    /// Depth → split background/foreground tone curves. Water Temp / Tint are manual trims on
    /// top of the adaptive white balance (which already carries the depth prior), so they
    /// reset to neutral here rather than double-counting depth.
    mutating func syncFromDepthCurve() {
        temperature = 6500.0
        tint = 0.0

        let background = UnderwaterDepthCurves.background(at: depth, profile: waterProfile)
        haze = background.dehazePercent
        backgroundShadowAmount = background.shadow
        backgroundHighlightAmount = background.highlight
        backgroundContrast = background.contrast
        backgroundSaturation = background.blueSaturation

        let foreground = UnderwaterDepthCurves.foreground(at: depth, profile: waterProfile)
        shadowAmount = foreground.shadow
        highlightAmount = foreground.highlight
        foregroundContrast = foreground.contrast
        foregroundSaturation = foreground.saturation
    }
    
    func toFilterParameters() -> FilterParameters {
        var params = FilterParameters.calculateParametersFromDepth(depth, profile: waterProfile)
        
        params.dehazingIntensity = 0
        params.exposureFusionStrength = 0
        params.claheStrength = 0
        params.openWaterClarityEnabled = false
        
        params.whiteBalanceTemp = Self.wbTemp(fromKelvin: temperature)
        params.whiteBalanceTint = 100.0 + tint
        params.whiteBalanceAdaptiveStrength = autoWhiteBalance
        
        params.backgroundShadowAmount = backgroundShadowAmount
        params.backgroundHighlightAmount = backgroundHighlightAmount
        params.backgroundContrastScale = backgroundContrast
        params.backgroundSaturationScale = backgroundSaturation
        params.backgroundDehazeIntensity = haze

        let backgroundCurve = UnderwaterDepthCurves.background(at: depth, profile: waterProfile)
        params.backgroundBlueLuminanceScale = backgroundCurve.blueLuminance
        
        params.foregroundRedRecovery = foregroundRedRecovery
        params.shadowAmount = shadowAmount
        params.highlightAmount = highlightAmount
        params.highlightShadowRadius = 0
        params.contrast = foregroundContrast
        params.foregroundSaturationScale = foregroundSaturation
        params.foregroundSharpenIntensity = foregroundSharpenIntensity
        params.lookStrength = lookStrength
        
        params.clarity = 0
        params.sharpening = 0
        params.vignetteIntensity = 0
        
        return params.validated()
    }
    
    func toFilterOptions(base: FilterOptions = .default) -> FilterOptions {
        var options = base
        options.enableClarity = false
        options.enableSharpening = false
        options.enableVignette = false
        options.enableOpenWaterClarity = false
        options.enableRGBMultipliers = false
        options.enableDehazing = false
        return options
    }
    
    /// Display Kelvin (Lightroom-style): lower K = cooler/bluer water, higher K = warmer/less blue.
    static func kelvin(fromWBTemp wbTemp: Double) -> Double {
        let tempFactor = (wbTemp - 100.0) / 100.0
        return 6500.0 + tempFactor * 3000.0
    }
    
    static func wbTemp(fromKelvin kelvin: Double) -> Double {
        let tempFactor = (kelvin - 6500.0) / 3000.0
        return 100.0 + tempFactor * 100.0
    }
}
