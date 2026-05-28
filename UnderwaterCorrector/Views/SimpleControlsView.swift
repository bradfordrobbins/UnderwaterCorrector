//
//  SimpleControlsView.swift
//  UnderwaterCorrector
//
//  Mjölnir-style two-column slider rail for underwater correction.
//

import SwiftUI

struct SimpleControlsView: View {
    @Binding var settings: SimpleFilterSettings
    var depthAwareFallbackActive: Bool = false
    var onReset: (() -> Void)?
    var onShowAdvanced: (() -> Void)?
    var onShowPresets: (() -> Void)?
    
    var body: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 20) {
                actionButtons
                
                underwaterSection
                Divider()
                toneSection
                Divider()
                colorSection
                Divider()
                detailSection
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 16)
        }
    }
    
    private var actionButtons: some View {
        VStack(spacing: 8) {
            if let resetAction = onReset {
                Button(action: resetAction) {
                    Label("Reset to Defaults", systemImage: "arrow.counterclockwise")
                        .font(.system(size: 13, weight: .medium))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            
            HStack(spacing: 8) {
                if let presets = onShowPresets {
                    Button(action: presets) {
                        Label("Presets", systemImage: "list.bullet")
                            .font(.system(size: 12, weight: .medium))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                
                if let advanced = onShowAdvanced {
                    Button(action: advanced) {
                        Label("Advanced", systemImage: "slider.horizontal.3")
                            .font(.system(size: 12, weight: .medium))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            
            if depthAwareFallbackActive {
                Label("Depth filter using fallback", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }
    
    private var underwaterSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader("Underwater")
            LazyVGrid(columns: twoColumns, spacing: 14) {
                SimpleParameterSlider(title: "Depth (ft)",
                                      value: depthBinding,
                                      range: 10...150, step: 1)
                
                VStack(alignment: .leading, spacing: 4) {
                    Text("Water Type")
                        .font(.system(size: 12, weight: .medium))
                    Picker("Water Type", selection: waterProfileBinding) {
                        ForEach(FilterParameters.WaterProfile.allCases) { profile in
                            Text(profile.displayName).tag(profile)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                }
                
                SimpleParameterSlider(title: "Dehaze",
                                      value: $settings.dehazingIntensity,
                                      range: 0...100, step: 1)
                SimpleParameterSlider(title: "Detail Recovery",
                                      value: $settings.exposureFusionStrength,
                                      range: 0...100, step: 1)
                SimpleParameterSlider(title: "Local Contrast",
                                      value: $settings.claheStrength,
                                      range: 0...100, step: 1)
            }
            
            Toggle(isOn: $settings.openWaterClarityEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Open Water Clarity")
                        .font(.system(size: 12, weight: .medium))
                    Text("Neutralizes blue veiling in open water; keeps vivid subjects.")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)
            .padding(.top, 4)
        }
    }
    
    private var toneSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader("Tone (gentle)")
            Text("Raise only if the image stays too dark after detail recovery.")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)
            LazyVGrid(columns: twoColumns, spacing: 14) {
                SimpleParameterSlider(title: "Shadow Lift",
                                      value: $settings.shadowAmount,
                                      range: 0...0.6, step: 0.01)
                SimpleParameterSlider(title: "Highlight",
                                      value: $settings.highlightAmount,
                                      range: 0...0.8, step: 0.01)
                SimpleParameterSlider(title: "Radius",
                                      value: $settings.highlightShadowRadius,
                                      range: 0...40, step: 1)
            }
        }
    }
    
    private var colorSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader("Color")
            LazyVGrid(columns: twoColumns, spacing: 14) {
                SimpleToggleCell(title: "Enable Color Adjust", isOn: $settings.colorAdjustEnabled)
                Color.clear.frame(height: 1)
                
                SimpleParameterSlider(title: "Temp",
                                      value: $settings.temperature,
                                      range: 2000...10000, step: 50,
                                      isDisabled: !settings.colorAdjustEnabled)
                SimpleParameterSlider(title: "Tint",
                                      value: $settings.tint,
                                      range: -100...100, step: 1,
                                      isDisabled: !settings.colorAdjustEnabled)
                SimpleParameterSlider(title: "Boost Red",
                                      value: $settings.boostRed,
                                      range: 0...2.0, step: 0.01,
                                      isDisabled: !settings.colorAdjustEnabled)
                SimpleParameterSlider(title: "Boost Green",
                                      value: $settings.boostGreen,
                                      range: 0...2.0, step: 0.01,
                                      isDisabled: !settings.colorAdjustEnabled)
                SimpleParameterSlider(title: "Boost Blue",
                                      value: $settings.boostBlue,
                                      range: 0...2.0, step: 0.01,
                                      isDisabled: !settings.colorAdjustEnabled)
                SimpleParameterSlider(title: "Vibrancy",
                                      value: $settings.vibrancy,
                                      range: -1.0...1.0, step: 0.01,
                                      isDisabled: !settings.colorAdjustEnabled)
            }
        }
    }
    
    private var detailSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader("Optional polish")
            Text("Can cause halos on edges. Prefer detail recovery above.")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)
            SimpleToggleCell(title: "Enable clarity / sharpen / vignette",
                             isOn: $settings.optionalPolishEnabled)
            if settings.optionalPolishEnabled {
                LazyVGrid(columns: twoColumns, spacing: 14) {
                    SimpleParameterSlider(title: "Clarity",
                                          value: $settings.clarity,
                                          range: 0...40, step: 1,
                                          isDisabled: !settings.colorAdjustEnabled)
                    SimpleParameterSlider(title: "Sharpen",
                                          value: $settings.sharpenStrength,
                                          range: 0...1.0, step: 0.01,
                                          isDisabled: !settings.colorAdjustEnabled)
                    SimpleParameterSlider(title: "Vignette",
                                          value: $settings.vignetteIntensity,
                                          range: -1.0...1.0, step: 0.01,
                                          isDisabled: !settings.colorAdjustEnabled)
                    SimpleParameterSlider(title: "Vignette Radius",
                                          value: $settings.vignetteRadius,
                                          range: 0...2.0, step: 0.01,
                                          isDisabled: !settings.colorAdjustEnabled)
                }
            }
        }
    }
    
    private var depthBinding: Binding<Double> {
        Binding(
            get: { settings.depth },
            set: { newValue in
                settings.depth = newValue
                settings.syncFromDepthCurve()
            }
        )
    }
    
    private var waterProfileBinding: Binding<FilterParameters.WaterProfile> {
        Binding(
            get: { settings.waterProfile },
            set: { newValue in
                settings.waterProfile = newValue
                settings.syncFromDepthCurve()
            }
        )
    }
    
    private var twoColumns: [GridItem] {
        [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]
    }
    
    private func sectionHeader(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.system(size: 11, weight: .semibold))
            .tracking(0.6)
            .foregroundStyle(.secondary)
            .padding(.leading, 4)
    }
}

private struct SimpleParameterSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    var isDisabled: Bool = false
    
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(isDisabled ? .tertiary : .primary)
                Spacer()
                Text(formattedValue)
                    .font(.system(size: 11, weight: .regular, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            Slider(value: $value, in: range, step: step)
                .disabled(isDisabled)
        }
    }
    
    private var formattedValue: String {
        if step >= 1 {
            return String(format: "%.0f", value)
        }
        return String(format: "%.2f", value)
    }
}

private struct SimpleToggleCell: View {
    let title: String
    @Binding var isOn: Bool
    
    var body: some View {
        Toggle(isOn: $isOn) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
        }
        .toggleStyle(.switch)
    }
}
