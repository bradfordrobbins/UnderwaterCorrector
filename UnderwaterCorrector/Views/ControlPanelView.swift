//
//  ControlPanelView.swift
//  UnderwaterCorrector
//
//  STANDARDIZED: Control panel using standard iOS Form component
//

import SwiftUI

struct ControlPanelView: View {
    @Binding var parameters: FilterParameters
    @Binding var filterOptions: FilterOptions
    let onSave: () -> Void
    let onClose: () -> Void
    var onShowPresets: (() -> Void)? = nil
    var depthAwareFallbackActive: Bool = false
    
    // Computed property to check if in auto mode
    private var isAutoMode: Bool {
        parameters.isAutoMode
    }
    
    // STANDARD: Uses Form with Section for standard iOS appearance
    var body: some View {
        Form {
            // Depth-based Auto Correction Section
            Section(header: HStack {
                Text("Depth-Based Auto Correction")
                Spacer()
                if isAutoMode {
                    Text("AUTO")
                        .font(.caption)
                        .fontWeight(.semibold)
                        .foregroundColor(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.blue)
                        .cornerRadius(6)
                }
            }, 
                    footer: Text(isAutoMode ? "All parameters are automatically calculated from depth. You can still adjust them manually." : "Set depth to automatically calculate optimal filter settings for warm salt water (10-150 feet)")) {
                
                // Depth slider - replaces Depth Strength
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Depth (feet)")
                            .font(.subheadline)
                            .fontWeight(.medium)
                        Spacer()
                        if let depth = parameters.depth {
                            Text(String(format: "%.0f ft", depth))
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                                .monospacedDigit()
                        } else {
                            Text("Manual")
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                        }
                    }
                    
                    HStack {
                        Text("10")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Slider(
                            value: Binding(
                                get: { parameters.depth ?? 50.0 },
                                set: { newValue in
                                    let oldDepth = parameters.depth
                                    parameters.depth = newValue
                                    
                                    // Only update parameters that haven't been manually overridden
                                    // Use the same tolerance logic as withDepthCalculation()
                                    let calculated = FilterParameters.calculateParametersFromDepth(newValue, profile: parameters.waterProfile)
                                    let tolerance = 5.0
                                    
                                    // If this is the first time setting depth (was nil), update all parameters
                                    // Otherwise, only update parameters that are close to their previous auto-calculated values
                                    if oldDepth == nil {
                                        // First time setting depth - update everything
                                        parameters.autoStrength = calculated.autoStrength
                                        parameters.whiteBalanceTemp = calculated.whiteBalanceTemp
                                        parameters.whiteBalanceTint = calculated.whiteBalanceTint
                                        parameters.gamma = calculated.gamma
                                        parameters.depthStrength = calculated.depthStrength
                                        parameters.sharpening = calculated.sharpening
                                        parameters.redMultiplier = calculated.redMultiplier
                                        parameters.greenMultiplier = calculated.greenMultiplier
                                        parameters.blueMultiplier = calculated.blueMultiplier
                                        parameters.exposureFusionStrength = calculated.exposureFusionStrength
                                        parameters.brightnessAmount = calculated.brightnessAmount
                                        parameters.exposureFusionSaturationAmount = calculated.exposureFusionSaturationAmount
                                        parameters.exposureFusionContrastWeight = calculated.exposureFusionContrastWeight
                                        parameters.exposureFusionChromaWeight = calculated.exposureFusionChromaWeight
                                        parameters.exposureFusionDarkGamma = calculated.exposureFusionDarkGamma
                                        parameters.exposureFusionBrightGamma = calculated.exposureFusionBrightGamma
                                        parameters.exposureFusionWellExposedSigma = calculated.exposureFusionWellExposedSigma
                                        parameters.dehazingIntensity = calculated.dehazingIntensity
                                        parameters.claheStrength = calculated.claheStrength
                                        parameters.claheTileSize = calculated.claheTileSize
                                        parameters.claheClipLimit = calculated.claheClipLimit
                                        parameters.noiseReduction = calculated.noiseReduction
                                    } else {
                                        // Depth already set - calculate what the old depth would have given us
                                        let oldCalculated = FilterParameters.calculateParametersFromDepth(oldDepth!, profile: parameters.waterProfile)
                                        
                                        // Only update parameters that haven't been manually overridden
                                        // (i.e., they're still close to their previous auto-calculated values)
                                        if abs(parameters.autoStrength - oldCalculated.autoStrength) <= tolerance {
                                            parameters.autoStrength = calculated.autoStrength
                                        }
                                        if abs(parameters.whiteBalanceTemp - oldCalculated.whiteBalanceTemp) <= tolerance {
                                            parameters.whiteBalanceTemp = calculated.whiteBalanceTemp
                                        }
                                        if abs(parameters.whiteBalanceTint - oldCalculated.whiteBalanceTint) <= tolerance {
                                            parameters.whiteBalanceTint = calculated.whiteBalanceTint
                                        }
                                        if abs(parameters.gamma - oldCalculated.gamma) <= tolerance {
                                            parameters.gamma = calculated.gamma
                                        }
                                        // Always update depthStrength (it's directly tied to depth)
                                        parameters.depthStrength = calculated.depthStrength
                                        if abs(parameters.sharpening - oldCalculated.sharpening) <= tolerance {
                                            parameters.sharpening = calculated.sharpening
                                        }
                                        if abs(parameters.redMultiplier - oldCalculated.redMultiplier) <= tolerance * 0.1 {
                                            parameters.redMultiplier = calculated.redMultiplier
                                        }
                                        if abs(parameters.greenMultiplier - oldCalculated.greenMultiplier) <= tolerance * 0.1 {
                                            parameters.greenMultiplier = calculated.greenMultiplier
                                        }
                                        if abs(parameters.blueMultiplier - oldCalculated.blueMultiplier) <= tolerance * 0.1 {
                                            parameters.blueMultiplier = calculated.blueMultiplier
                                        }
                                        // Advanced filters: preserve manual overrides
                                        if abs(parameters.exposureFusionStrength - oldCalculated.exposureFusionStrength) <= tolerance * 2.0 {
                                            parameters.exposureFusionStrength = calculated.exposureFusionStrength
                                        }
                                        if abs(parameters.brightnessAmount - oldCalculated.brightnessAmount) <= tolerance {
                                            parameters.brightnessAmount = calculated.brightnessAmount
                                        }
                                        if abs(parameters.exposureFusionSaturationAmount - oldCalculated.exposureFusionSaturationAmount) <= tolerance {
                                            parameters.exposureFusionSaturationAmount = calculated.exposureFusionSaturationAmount
                                        }
                                        if abs(parameters.exposureFusionContrastWeight - oldCalculated.exposureFusionContrastWeight) <= tolerance * 0.1 {
                                            parameters.exposureFusionContrastWeight = calculated.exposureFusionContrastWeight
                                        }
                                        if abs(parameters.exposureFusionChromaWeight - oldCalculated.exposureFusionChromaWeight) <= tolerance * 0.1 {
                                            parameters.exposureFusionChromaWeight = calculated.exposureFusionChromaWeight
                                        }
                                        if abs(parameters.exposureFusionDarkGamma - oldCalculated.exposureFusionDarkGamma) <= tolerance * 0.2 {
                                            parameters.exposureFusionDarkGamma = calculated.exposureFusionDarkGamma
                                        }
                                        if abs(parameters.exposureFusionBrightGamma - oldCalculated.exposureFusionBrightGamma) <= tolerance * 0.01 {
                                            parameters.exposureFusionBrightGamma = calculated.exposureFusionBrightGamma
                                        }
                                        if abs(parameters.exposureFusionWellExposedSigma - oldCalculated.exposureFusionWellExposedSigma) <= tolerance * 0.01 {
                                            parameters.exposureFusionWellExposedSigma = calculated.exposureFusionWellExposedSigma
                                        }
                                        if abs(parameters.dehazingIntensity - oldCalculated.dehazingIntensity) <= tolerance {
                                            parameters.dehazingIntensity = calculated.dehazingIntensity
                                        }
                                        if abs(parameters.claheStrength - oldCalculated.claheStrength) <= tolerance {
                                            parameters.claheStrength = calculated.claheStrength
                                        }
                                        if abs(parameters.claheTileSize - oldCalculated.claheTileSize) <= tolerance * 0.5 {
                                            parameters.claheTileSize = calculated.claheTileSize
                                        }
                                        if abs(parameters.claheClipLimit - oldCalculated.claheClipLimit) <= tolerance * 0.1 {
                                            parameters.claheClipLimit = calculated.claheClipLimit
                                        }
                                        if abs(parameters.noiseReduction - oldCalculated.noiseReduction) <= tolerance {
                                            parameters.noiseReduction = calculated.noiseReduction
                                        }
                                    }
                                }
                            ),
                            in: 10...150
                        )
                        Text("150")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    
                    // Quick depth presets
                    HStack(spacing: 8) {
                        ForEach([10.0, 30.0, 60.0, 100.0, 150.0], id: \.self) { presetDepth in
                            Button(action: {
                                let oldDepth = parameters.depth
                                let calculated = FilterParameters.calculateParametersFromDepth(presetDepth, profile: parameters.waterProfile)
                                parameters.depth = presetDepth
                                let tolerance = 5.0
                                
                                // Use same logic as depth slider: preserve manual overrides
                                if oldDepth == nil {
                                    // First time setting depth - update everything
                                    parameters.autoStrength = calculated.autoStrength
                                    parameters.whiteBalanceTemp = calculated.whiteBalanceTemp
                                    parameters.whiteBalanceTint = calculated.whiteBalanceTint
                                    parameters.gamma = calculated.gamma
                                    parameters.depthStrength = calculated.depthStrength
                                    parameters.sharpening = calculated.sharpening
                                    parameters.redMultiplier = calculated.redMultiplier
                                    parameters.greenMultiplier = calculated.greenMultiplier
                                    parameters.blueMultiplier = calculated.blueMultiplier
                                    parameters.exposureFusionStrength = calculated.exposureFusionStrength
                                    parameters.brightnessAmount = calculated.brightnessAmount
                                    parameters.exposureFusionSaturationAmount = calculated.exposureFusionSaturationAmount
                                    parameters.exposureFusionContrastWeight = calculated.exposureFusionContrastWeight
                                    parameters.exposureFusionChromaWeight = calculated.exposureFusionChromaWeight
                                    parameters.exposureFusionDarkGamma = calculated.exposureFusionDarkGamma
                                    parameters.exposureFusionBrightGamma = calculated.exposureFusionBrightGamma
                                    parameters.exposureFusionWellExposedSigma = calculated.exposureFusionWellExposedSigma
                                    parameters.dehazingIntensity = calculated.dehazingIntensity
                                    parameters.claheStrength = calculated.claheStrength
                                    parameters.claheTileSize = calculated.claheTileSize
                                    parameters.claheClipLimit = calculated.claheClipLimit
                                    parameters.noiseReduction = calculated.noiseReduction
                                } else {
                                    // Depth already set - preserve manual overrides
                                    let oldCalculated = FilterParameters.calculateParametersFromDepth(oldDepth!, profile: parameters.waterProfile)
                                    
                                    if abs(parameters.autoStrength - oldCalculated.autoStrength) <= tolerance {
                                        parameters.autoStrength = calculated.autoStrength
                                    }
                                    if abs(parameters.whiteBalanceTemp - oldCalculated.whiteBalanceTemp) <= tolerance {
                                        parameters.whiteBalanceTemp = calculated.whiteBalanceTemp
                                    }
                                    if abs(parameters.whiteBalanceTint - oldCalculated.whiteBalanceTint) <= tolerance {
                                        parameters.whiteBalanceTint = calculated.whiteBalanceTint
                                    }
                                    if abs(parameters.gamma - oldCalculated.gamma) <= tolerance {
                                        parameters.gamma = calculated.gamma
                                    }
                                    parameters.depthStrength = calculated.depthStrength
                                    if abs(parameters.sharpening - oldCalculated.sharpening) <= tolerance {
                                        parameters.sharpening = calculated.sharpening
                                    }
                                    if abs(parameters.redMultiplier - oldCalculated.redMultiplier) <= tolerance * 0.1 {
                                        parameters.redMultiplier = calculated.redMultiplier
                                    }
                                    if abs(parameters.greenMultiplier - oldCalculated.greenMultiplier) <= tolerance * 0.1 {
                                        parameters.greenMultiplier = calculated.greenMultiplier
                                    }
                                    if abs(parameters.blueMultiplier - oldCalculated.blueMultiplier) <= tolerance * 0.1 {
                                        parameters.blueMultiplier = calculated.blueMultiplier
                                    }
                                    if abs(parameters.exposureFusionStrength - oldCalculated.exposureFusionStrength) <= tolerance * 2.0 {
                                        parameters.exposureFusionStrength = calculated.exposureFusionStrength
                                    }
                                    if abs(parameters.brightnessAmount - oldCalculated.brightnessAmount) <= tolerance {
                                        parameters.brightnessAmount = calculated.brightnessAmount
                                    }
                                    if abs(parameters.exposureFusionSaturationAmount - oldCalculated.exposureFusionSaturationAmount) <= tolerance {
                                        parameters.exposureFusionSaturationAmount = calculated.exposureFusionSaturationAmount
                                    }
                                    if abs(parameters.exposureFusionContrastWeight - oldCalculated.exposureFusionContrastWeight) <= tolerance * 0.1 {
                                        parameters.exposureFusionContrastWeight = calculated.exposureFusionContrastWeight
                                    }
                                    if abs(parameters.exposureFusionChromaWeight - oldCalculated.exposureFusionChromaWeight) <= tolerance * 0.1 {
                                        parameters.exposureFusionChromaWeight = calculated.exposureFusionChromaWeight
                                    }
                                    if abs(parameters.exposureFusionDarkGamma - oldCalculated.exposureFusionDarkGamma) <= tolerance * 0.2 {
                                        parameters.exposureFusionDarkGamma = calculated.exposureFusionDarkGamma
                                    }
                                    if abs(parameters.exposureFusionBrightGamma - oldCalculated.exposureFusionBrightGamma) <= tolerance * 0.01 {
                                        parameters.exposureFusionBrightGamma = calculated.exposureFusionBrightGamma
                                    }
                                    if abs(parameters.exposureFusionWellExposedSigma - oldCalculated.exposureFusionWellExposedSigma) <= tolerance * 0.01 {
                                        parameters.exposureFusionWellExposedSigma = calculated.exposureFusionWellExposedSigma
                                    }
                                    if abs(parameters.dehazingIntensity - oldCalculated.dehazingIntensity) <= tolerance {
                                        parameters.dehazingIntensity = calculated.dehazingIntensity
                                    }
                                    if abs(parameters.claheStrength - oldCalculated.claheStrength) <= tolerance {
                                        parameters.claheStrength = calculated.claheStrength
                                    }
                                    if abs(parameters.claheTileSize - oldCalculated.claheTileSize) <= tolerance * 0.5 {
                                        parameters.claheTileSize = calculated.claheTileSize
                                    }
                                    if abs(parameters.claheClipLimit - oldCalculated.claheClipLimit) <= tolerance * 0.1 {
                                        parameters.claheClipLimit = calculated.claheClipLimit
                                    }
                                    if abs(parameters.noiseReduction - oldCalculated.noiseReduction) <= tolerance {
                                        parameters.noiseReduction = calculated.noiseReduction
                                    }
                                }
                            }) {
                                Text("\(Int(presetDepth))ft")
                                    .font(.caption2)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 4)
                                    .background(parameters.depth == presetDepth ? Color.blue : Color(.systemGray5))
                                    .foregroundColor(parameters.depth == presetDepth ? .white : .primary)
                                    .cornerRadius(4)
                            }
                        }
                        
                        // Manual mode button
                        Button(action: {
                            parameters.depth = nil
                        }) {
                            Text("Manual")
                                .font(.caption2)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 4)
                                .background(parameters.depth == nil ? Color.blue : Color(.systemGray5))
                                .foregroundColor(parameters.depth == nil ? .white : .primary)
                                .cornerRadius(4)
                        }
                    }
                }
                .padding(.vertical, 4)
                
                VStack(alignment: .leading, spacing: 8) {
                    Text("Water Type")
                        .font(.subheadline)
                        .fontWeight(.medium)
                    Picker("Water Type", selection: $parameters.waterProfile) {
                        ForEach(FilterParameters.WaterProfile.allCases) { profile in
                            Text(profile.displayName).tag(profile)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                .padding(.vertical, 4)
            }
            
            // Filter Parameters Section - Ordered by application sequence (matching filter chain)
            Section(header: Text("Filter Parameters"), 
                    footer: Text("Parameters are applied in the order shown below")) {
                
                // 1. Noise Reduction
                SliderControl(
                    label: "Noise Reduction",
                    value: $parameters.noiseReduction,
                    range: 0...100,
                    format: "%.0f%%",
                    isAutoCalculated: isAutoMode
                )
                
                // 2. Dehazing
                SliderControl(
                    label: "Dehazing",
                    value: $parameters.dehazingIntensity,
                    range: 0...100,
                    format: "%.0f%%",
                    isAutoCalculated: isAutoMode
                )
                
                // 3. Exposure Fusion Strength
                SliderControl(
                    label: "Exposure Fusion Strength",
                    value: $parameters.exposureFusionStrength,
                    range: 0...100,
                    format: "%.0f%%",
                    isAutoCalculated: isAutoMode
                )
                
                // 4. Exposure Fusion Parameters (expandable section)
                DisclosureGroup("Exposure Fusion Parameters") {
                    // Brightness Amount
                    SliderControl(
                        label: "Brightness Amount",
                        value: $parameters.brightnessAmount,
                        range: 0...200,
                        format: "%.0f (100=no change)",
                        isAutoCalculated: isAutoMode
                    )
                    
                    // Saturation Amount
                    SliderControl(
                        label: "Saturation Amount",
                        value: $parameters.exposureFusionSaturationAmount,
                        range: 0...200,
                        format: "%.0f (100=no change)",
                        isAutoCalculated: isAutoMode
                    )
                    
                    // Contrast Weight
                    SliderControl(
                        label: "Contrast Weight",
                        value: $parameters.exposureFusionContrastWeight,
                        range: 0.0...2.0,
                        format: "%.2f (1.00=neutral)",
                        isAutoCalculated: isAutoMode
                    )
                    
                    // Chroma Weight
                    SliderControl(
                        label: "Chroma Weight",
                        value: $parameters.exposureFusionChromaWeight,
                        range: 0.0...3.0,
                        format: "%.2f",
                        isAutoCalculated: isAutoMode
                    )
                    
                    // Dark Gamma (highlight recovery)
                    SliderControl(
                        label: "Dark Gamma (Highlight Recovery)",
                        value: $parameters.exposureFusionDarkGamma,
                        range: 1.0...10.0,
                        format: "%.2f",
                        isAutoCalculated: isAutoMode
                    )
                    
                    // Bright Gamma (shadow lifting)
                    SliderControl(
                        label: "Bright Gamma (Shadow Lifting)",
                        value: $parameters.exposureFusionBrightGamma,
                        range: 0.1...1.0,
                        format: "%.2f",
                        isAutoCalculated: isAutoMode
                    )
                    
                    // Well Exposed Sigma (exposure detection)
                    SliderControl(
                        label: "Well Exposed Sigma",
                        value: $parameters.exposureFusionWellExposedSigma,
                        range: 0.1...1.0,
                        format: "%.2f",
                        isAutoCalculated: isAutoMode
                    )
                }
                
                // 5. CLAHE Strength
                SliderControl(
                    label: "CLAHE Strength",
                    value: $parameters.claheStrength,
                    range: 0...100,
                    format: "%.0f%%",
                    isAutoCalculated: isAutoMode
                )
                
                // 6. CLAHE Tile Size
                SliderControl(
                    label: "CLAHE Tile Size",
                    value: $parameters.claheTileSize,
                    range: 4...32,
                    format: "%.0f",
                    isAutoCalculated: isAutoMode
                )
                
                // 7. CLAHE Clip Limit
                SliderControl(
                    label: "CLAHE Clip Limit",
                    value: $parameters.claheClipLimit,
                    range: 1.0...4.0,
                    format: "%.1f",
                    isAutoCalculated: isAutoMode
                )
                
                // 8. Depth-Aware Correction
                SliderControl(
                    label: "Auto Strength",
                    value: $parameters.autoStrength,
                    range: 0...100,
                    format: "%.0f%%",
                    isAutoCalculated: isAutoMode
                )
                
                // Show calculated depth strength (read-only when in auto mode)
                if isAutoMode {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Depth Strength (calculated)")
                                .font(.subheadline)
                                .fontWeight(.medium)
                            Spacer()
                            Text(String(format: "%.0f%%", parameters.depthStrength))
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                                .monospacedDigit()
                        }
                        Text("Automatically calculated from depth")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .padding(.vertical, 4)
                    .opacity(0.7)
                }
                
                if depthAwareFallbackActive {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(.orange)
                        Text("Depth-aware GPU kernel unavailable. Using CPU fallback for color correction.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .padding(.vertical, 4)
                }
                
                // 9. White Balance
                SliderControl(
                    label: "WB Temperature",
                    value: $parameters.whiteBalanceTemp,
                    range: 0...200,
                    format: "%.0f (100=neutral)",
                    isAutoCalculated: isAutoMode
                )
                
                SliderControl(
                    label: "WB Tint",
                    value: $parameters.whiteBalanceTint,
                    range: 0...200,
                    format: "%.0f (100=neutral)",
                    isAutoCalculated: isAutoMode
                )
                
                // 10. Smart Vibrance (water-aware saturation)
                SliderControl(
                    label: "Smart Vibrance",
                    value: $parameters.saturation,
                    range: 100...200,
                    format: "%.0f (100=no change)",
                    isAutoCalculated: isAutoMode
                )
                
                // 11. RGB Multipliers
                SliderControl(
                    label: "Red Multiplier",
                    value: $parameters.redMultiplier,
                    range: 0.0...4.0,
                    format: "%.2fx",
                    color: .red,
                    isAutoCalculated: isAutoMode
                )
                
                SliderControl(
                    label: "Green Multiplier",
                    value: $parameters.greenMultiplier,
                    range: 0.0...4.0,
                    format: "%.2fx",
                    color: .green,
                    isAutoCalculated: isAutoMode
                )
                
                SliderControl(
                    label: "Blue Multiplier",
                    value: $parameters.blueMultiplier,
                    range: 0.0...4.0,
                    format: "%.2fx",
                    color: .blue,
                    isAutoCalculated: isAutoMode
                )
                
                // 12. Gamma
                SliderControl(
                    label: "Gamma",
                    value: $parameters.gamma,
                    range: 50...200,
                    format: "%.0f (100=no change)",
                    isAutoCalculated: isAutoMode
                )
                
                // 13. Sharpening
                SliderControl(
                    label: "Sharpen",
                    value: $parameters.sharpening,
                    range: 0...100,
                    format: "%.0f%%",
                    isAutoCalculated: isAutoMode
                )
            }
            
            Section(header: Text("Semantic Pipeline"),
                    footer: Text("Background: mild denoise + water white balance + gentle contrast. Foreground: depth red boost, shadow lift, subject sharpen. Mask feather: 2px.")) {
                Toggle("Dual Pipeline (Vision Mask)", isOn: $filterOptions.enableSemanticDualPipeline)
                Toggle("Mask Refinement (Water Gaps)", isOn: $filterOptions.enableSemanticMaskRefinement)
                    .disabled(!filterOptions.enableSemanticDualPipeline)
            }
            
            // Debugging Section — legacy pipeline only (dual pipeline ignores these toggles)
            Section(header: Text("Debugging (legacy pipeline)"),
                    footer: Text(filterOptions.enableSemanticDualPipeline
                        ? "Dual Pipeline is ON: correction uses the background + subject Core Image paths only. Turn off Dual Pipeline above to use these step toggles."
                        : "Applies when Dual Pipeline is off. Sliders in Filter Parameters still drive depth, water temp/tint, and subject tone in dual mode.")) {
                
                if filterOptions.enableSemanticDualPipeline {
                    Label("Step toggles inactive while Dual Pipeline is enabled", systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                
                // Preview step selector
                Picker("Preview After Step", selection: $filterOptions.previewStep) {
                    Text("None (Final Result)").tag(nil as FilterOptions.PreviewStep?)
                    ForEach(FilterOptions.PreviewStep.allCases, id: \.self) { step in
                        Text(step.rawValue).tag(step as FilterOptions.PreviewStep?)
                    }
                }
                .disabled(filterOptions.enableSemanticDualPipeline)
                
                // Enable/disable toggles (ordered to match filter execution sequence)
                Toggle("Noise Reduction", isOn: $filterOptions.enableNoiseReduction)
                    .disabled(filterOptions.enableSemanticDualPipeline)
                Toggle("Dehazing", isOn: $filterOptions.enableDehazing)
                    .disabled(filterOptions.enableSemanticDualPipeline)
                Toggle("Exposure Fusion", isOn: $filterOptions.enableExposureFusion)
                    .disabled(filterOptions.enableSemanticDualPipeline)
                Toggle("CLAHE", isOn: $filterOptions.enableCLAHE)
                    .disabled(filterOptions.enableSemanticDualPipeline)
                Toggle("Depth-Aware Correction", isOn: $filterOptions.enableDepthAware)
                    .disabled(filterOptions.enableSemanticDualPipeline)
                Toggle("White Balance", isOn: $filterOptions.enableWhiteBalance)
                    .disabled(filterOptions.enableSemanticDualPipeline)
                Toggle("RGB Multipliers", isOn: $filterOptions.enableRGBMultipliers)
                    .disabled(filterOptions.enableSemanticDualPipeline)
                Toggle("Sharpening", isOn: $filterOptions.enableSharpening)
                    .disabled(filterOptions.enableSemanticDualPipeline)
                
                // Quick actions
                Button("Enable All Steps") {
                    filterOptions.enableNoiseReduction = true
                    filterOptions.enableDehazing = true
                    filterOptions.enableExposureFusion = true
                    filterOptions.enableCLAHE = true
                    filterOptions.enableDepthAware = true
                    filterOptions.enableWhiteBalance = true
                    filterOptions.enableRGBMultipliers = true
                    filterOptions.enableSharpening = true
                }
                .buttonStyle(.bordered)
                .disabled(filterOptions.enableSemanticDualPipeline)
                
                Button("Disable All Steps") {
                    filterOptions.enableNoiseReduction = false
                    filterOptions.enableDehazing = false
                    filterOptions.enableExposureFusion = false
                    filterOptions.enableCLAHE = false
                    filterOptions.enableDepthAware = false
                    filterOptions.enableWhiteBalance = false
                    filterOptions.enableRGBMultipliers = false
                    filterOptions.enableSharpening = false
                }
                .buttonStyle(.bordered)
                .disabled(filterOptions.enableSemanticDualPipeline)
            }
            
            // Action Buttons Section
            Section {
                Button(action: onSave) {
                    Label("Save to Photos", systemImage: "square.and.arrow.down")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
                
                if let onShowPresets = onShowPresets {
                    Button(action: onShowPresets) {
                        Label("Manage Presets", systemImage: "bookmark.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                
                Button(action: { parameters = FilterParameters.default }) {
                    Label("Reset to Default", systemImage: "arrow.counterclockwise")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                
                Button(action: {
                    copyParametersToClipboard(parameters)
                }) {
                    Label("Copy Parameters", systemImage: "doc.on.doc")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
        }
    }
    
    // MARK: - Helper Functions
    
    private func copyParametersToClipboard(_ params: FilterParameters) {
        // Use Codable encoding to create JSON representation
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        
        if let data = try? encoder.encode(params),
           let jsonString = String(data: data, encoding: .utf8) {
            UIPasteboard.general.string = jsonString
        }
    }
}

// STANDARD: SliderControl component for use in Form
struct SliderControl: View {
    let label: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let format: String
    var color: Color = .blue
    var isAutoCalculated: Bool = false
    
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(label)
                    .font(.subheadline)
                    .fontWeight(.medium)
                if isAutoCalculated {
                    Image(systemName: "wand.and.stars")
                        .font(.caption2)
                        .foregroundColor(.blue)
                }
                Spacer()
                Text(String(format: format, value))
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .monospacedDigit()
            }
            
            Slider(value: $value, in: range)
                .accentColor(color)
                .disabled(false) // Always allow manual override
                .opacity(isAutoCalculated ? 0.8 : 1.0)
        }
        .padding(.vertical, 4)
    }
}


