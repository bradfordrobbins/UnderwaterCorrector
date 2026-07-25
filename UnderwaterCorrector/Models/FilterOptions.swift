//
//  FilterOptions.swift
//  UnderwaterCorrector
//
//  Options for controlling filter pipeline execution and debugging
//

import Foundation

struct FilterOptions: Equatable {
    // Enable/disable each filter step
    var enableNoiseReduction: Bool = false  // Early stage: reduce noise before enhancement
    var enableDehazing: Bool = true         // Remove haze and improve visibility
    var enableExposureFusion: Bool = true   // Bring out dark area detail
    var enableDepthAware: Bool = true
    var enableWhiteBalance: Bool = true
    var enableSaturation: Bool = true
    var enableContrast: Bool = true
    var enableCLAHE: Bool = true
    var enableGamma: Bool = true
    var enableRGBMultipliers: Bool = true
    var enableSharpening: Bool = false
    var enableHighlightShadow: Bool = true
    var enableVibrancy: Bool = true
    var enableClarity: Bool = false
    var enableVignette: Bool = false
    var enableOpenWaterClarity: Bool = false
    var enableSemanticDualPipeline: Bool = true
    /// Carve lit water gaps (arm openings, hose loops) out of the Vision mask before compositing.
    var enableSemanticMaskRefinement: Bool = true
    var debugGPU: Bool = false
    
    // Preview mode: show intermediate result after selected step
    var previewStep: PreviewStep? = nil
    
    nonisolated static let `default` = FilterOptions()
    
    enum PreviewStep: String, CaseIterable {
        // Ordered to match filter chain execution sequence (as applied in FilterProcessor.processImage)
        case noiseReduction = "Noise Reduction"
        case dehazing = "Dehazing"
        case exposureFusion = "Exposure Fusion"
        case clahe = "CLAHE"
        case depthAware = "Depth-Aware"
        case whiteBalance = "White Balance"
        // Deprecated: Saturation and Contrast are now handled by Exposure Fusion's finalLabMergeAndAdjust
        // Kept for backward compatibility (only used when Exposure Fusion is disabled)
        case saturation = "Saturation"
        case contrast = "Contrast"
        case gamma = "Gamma"
        case rgbMultipliers = "RGB Multipliers"
        case sharpening = "Sharpening"
        case final = "Final"
    }
}

