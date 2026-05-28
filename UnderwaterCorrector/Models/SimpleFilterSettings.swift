//
//  SimpleFilterSettings.swift
//  UnderwaterCorrector
//
//  Simple UI controls mapped onto the full underwater pipeline (EF/CLAHE/dehaze + RGB polish).
//  Depth curve drives color/structure; polish defaults stay conservative to avoid halos.
//

import Foundation

/// Conservative post-LAB polish (Mjölnir-style controls that often cause halos underwater).
enum UnderwaterPolishDefaults {
    static let shadowAmount: Double = 0.28
    static let highlightAmount: Double = 0.50
    static let highlightShadowRadius: Double = 10.0
    static let clarity: Double = 0.0
    static let sharpenStrength: Double = 0.0
    static let vignetteIntensity: Double = 0.0
    static let vignetteRadius: Double = 1.0
}

struct SimpleFilterSettings: Equatable {
    var depth: Double = 20.0
    var waterProfile: FilterParameters.WaterProfile = .caribbeanWarm
    
    var dehazingIntensity: Double = 50.0
    var exposureFusionStrength: Double = 55.0
    var claheStrength: Double = 30.0
    
    var shadowAmount: Double = UnderwaterPolishDefaults.shadowAmount
    var highlightAmount: Double = UnderwaterPolishDefaults.highlightAmount
    var highlightShadowRadius: Double = UnderwaterPolishDefaults.highlightShadowRadius
    
    var openWaterClarityEnabled: Bool = false
    var colorAdjustEnabled: Bool = true
    var optionalPolishEnabled: Bool = false
    var temperature: Double = 6500.0
    var tint: Double = 0.0
    var boostRed: Double = 1.2
    var boostGreen: Double = 1.0
    var boostBlue: Double = 0.95
    var vibrancy: Double = 0.10
    
    var clarity: Double = UnderwaterPolishDefaults.clarity
    var sharpenStrength: Double = UnderwaterPolishDefaults.sharpenStrength
    var vignetteIntensity: Double = UnderwaterPolishDefaults.vignetteIntensity
    var vignetteRadius: Double = UnderwaterPolishDefaults.vignetteRadius
    
    static let defaults = SimpleFilterSettings.fromDepth(20.0, profile: .caribbeanWarm)
    
    static func fromDepth(_ depth: Double, profile: FilterParameters.WaterProfile) -> SimpleFilterSettings {
        var settings = SimpleFilterSettings()
        settings.depth = depth
        settings.waterProfile = profile
        settings.syncFromDepthCurve()
        return settings
    }
    
    static func from(_ parameters: FilterParameters) -> SimpleFilterSettings {
        let depthValue = parameters.depth ?? 20.0
        let polishActive = parameters.clarity > 1.0
            || parameters.sharpening > 1.0
            || abs(parameters.vignetteIntensity) > 0.001
        
        return SimpleFilterSettings(
            depth: depthValue,
            waterProfile: parameters.waterProfile,
            dehazingIntensity: parameters.dehazingIntensity,
            exposureFusionStrength: parameters.exposureFusionStrength,
            claheStrength: parameters.claheStrength,
            shadowAmount: parameters.shadowAmount,
            highlightAmount: parameters.highlightAmount,
            highlightShadowRadius: parameters.highlightShadowRadius,
            openWaterClarityEnabled: parameters.openWaterClarityEnabled,
            colorAdjustEnabled: true,
            optionalPolishEnabled: polishActive,
            temperature: kelvin(fromWBTemp: parameters.whiteBalanceTemp),
            tint: parameters.whiteBalanceTint - 100.0,
            boostRed: parameters.redMultiplier,
            boostGreen: parameters.greenMultiplier,
            boostBlue: parameters.blueMultiplier,
            vibrancy: parameters.vibrancy,
            clarity: parameters.clarity,
            sharpenStrength: parameters.sharpening / 50.0,
            vignetteIntensity: parameters.vignetteIntensity,
            vignetteRadius: parameters.vignetteRadius
        )
    }
    
    /// Refresh from depth curve (color + structure). Polish uses conservative defaults unless optional polish is on.
    mutating func syncFromDepthCurve() {
        let params = FilterParameters.calculateParametersFromDepth(depth, profile: waterProfile)
        
        dehazingIntensity = params.dehazingIntensity
        exposureFusionStrength = min(75.0, params.exposureFusionStrength + 5.0)
        claheStrength = params.claheStrength
        
        temperature = Self.kelvin(fromWBTemp: params.whiteBalanceTemp)
        tint = params.whiteBalanceTint - 100.0
        boostRed = params.redMultiplier
        boostGreen = params.greenMultiplier
        boostBlue = params.blueMultiplier
        
        let satBoost = (params.saturation - 100.0) / 100.0
        vibrancy = min(0.25, max(0.04, satBoost * 0.15))
        
        applyConservativePolishDefaults()
    }
    
    mutating func applyConservativePolishDefaults() {
        shadowAmount = UnderwaterPolishDefaults.shadowAmount
        highlightAmount = UnderwaterPolishDefaults.highlightAmount
        highlightShadowRadius = UnderwaterPolishDefaults.highlightShadowRadius
        if !optionalPolishEnabled {
            clarity = UnderwaterPolishDefaults.clarity
            sharpenStrength = UnderwaterPolishDefaults.sharpenStrength
            vignetteIntensity = UnderwaterPolishDefaults.vignetteIntensity
            vignetteRadius = UnderwaterPolishDefaults.vignetteRadius
        }
    }
    
    func toFilterParameters() -> FilterParameters {
        var params = FilterParameters.calculateParametersFromDepth(depth, profile: waterProfile)
        
        params.dehazingIntensity = dehazingIntensity
        params.exposureFusionStrength = exposureFusionStrength
        params.claheStrength = claheStrength
        params.openWaterClarityEnabled = openWaterClarityEnabled
        
        params.shadowAmount = shadowAmount
        params.highlightAmount = highlightAmount
        params.highlightShadowRadius = highlightShadowRadius
        
        if colorAdjustEnabled {
            params.whiteBalanceTemp = Self.wbTemp(fromKelvin: temperature)
            params.whiteBalanceTint = 100.0 + tint
            params.redMultiplier = boostRed
            params.greenMultiplier = boostGreen
            params.blueMultiplier = boostBlue
            params.vibrancy = vibrancy
            params.clarity = optionalPolishEnabled ? clarity : 0
            params.sharpening = optionalPolishEnabled ? (sharpenStrength * 50.0) : 0
            params.vignetteIntensity = optionalPolishEnabled ? vignetteIntensity : 0
            params.vignetteRadius = vignetteRadius
        } else {
            params.vibrancy = 0
            params.clarity = 0
            params.sharpening = 0
            params.vignetteIntensity = 0
        }
        
        return params.validated()
    }
    
    func toFilterOptions(base: FilterOptions = .default) -> FilterOptions {
        var options = base
        options.enableClarity = optionalPolishEnabled && clarity > 1.0
        options.enableSharpening = optionalPolishEnabled && sharpenStrength > 0.02
        options.enableVignette = optionalPolishEnabled && abs(vignetteIntensity) > 0.001
        options.enableHighlightShadow = highlightShadowRadius > 0.5
        options.enableOpenWaterClarity = openWaterClarityEnabled
        return options
    }
    
    static func kelvin(fromWBTemp wbTemp: Double) -> Double {
        let tempFactor = (wbTemp - 100.0) / 100.0
        return 6500.0 + tempFactor * 3000.0
    }
    
    static func wbTemp(fromKelvin kelvin: Double) -> Double {
        let tempFactor = (kelvin - 6500.0) / 3000.0
        return 100.0 + tempFactor * 100.0
    }
}
