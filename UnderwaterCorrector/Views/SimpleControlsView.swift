//
//  SimpleControlsView.swift
//  UnderwaterCorrector
//
//  Single left rail: common scene controls + background / foreground pipeline columns.
//

import SwiftUI

struct SimpleControlsView: View {
    @Binding var settings: SimpleFilterSettings
    @Binding var filterOptions: FilterOptions
    var depthAwareFallbackActive: Bool = false
    var onReset: (() -> Void)?
    var onShowPresets: (() -> Void)?
    
    var body: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 16) {
                commonSection
                Divider()
                pipelineColumnsSection
                Divider()
                lookSection
                Divider()
                pipelineOptionsSection
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 16)
        }
    }
    
    // MARK: - Top: shared controls
    
    private var commonSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                if let resetAction = onReset {
                    Button(action: resetAction) {
                        Label("Reset", systemImage: "arrow.counterclockwise")
                            .font(.system(size: 12, weight: .medium))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                if let presets = onShowPresets {
                    Button(action: presets) {
                        Label("Presets", systemImage: "list.bullet")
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
            
            SimpleParameterSlider(title: "Water Temp",
                                  value: $settings.temperature,
                                  range: 3500...9000, step: 25)
            Text("Cooler ← K → Warmer")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            SimpleParameterSlider(title: "Water Tint",
                                  value: $settings.tint,
                                  range: -80...80, step: 1)
            Text("Green ← → Magenta")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            SimpleParameterSlider(title: "Auto White Balance",
                                  value: $settings.autoWhiteBalance,
                                  range: 0...1, step: 0.05)
            Text("Depth preset ← → Measured from image")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
        }
    }
    
    // MARK: - Middle: background | foreground
    
    private var pipelineColumnsSection: some View {
        HStack(alignment: .top, spacing: 10) {
            backgroundColumn
                .frame(maxWidth: .infinity)
            Divider()
            foregroundColumn
                .frame(maxWidth: .infinity)
        }
    }
    
    private var backgroundColumn: some View {
        VStack(alignment: .leading, spacing: 14) {
            columnTitle("Background")
            
            pipelineStep("Denoise") {
                Text("Auto")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            
            pipelineStep("White Balance") {
                linkedControlNote("Shared · Water Temp, Tint & Auto WB above")
            }
            
            pipelineStep("Haze") {
                SimpleParameterSlider(title: "Veil Removal %",
                                      value: $settings.haze,
                                      range: 0...30, step: 1)
            }
            
            pipelineStep("Shadows") {
                VStack(spacing: 10) {
                    SimpleParameterSlider(title: "Shadow Lift",
                                          value: $settings.backgroundShadowAmount,
                                          range: 0...0.4, step: 0.01)
                    SimpleParameterSlider(title: "Highlight",
                                          value: $settings.backgroundHighlightAmount,
                                          range: 0...0.8, step: 0.01)
                }
            }
            
            pipelineStep("Color") {
                VStack(spacing: 10) {
                    SimpleParameterSlider(title: "Contrast",
                                          value: $settings.backgroundContrast,
                                          range: 0.95...1.15, step: 0.01)
                    SimpleParameterSlider(title: "Blue Saturation",
                                          value: $settings.backgroundSaturation,
                                          range: 0.80...1.10, step: 0.01)
                }
            }
        }
    }
    
    private var foregroundColumn: some View {
        VStack(alignment: .leading, spacing: 14) {
            columnTitle("Foreground")
            
            pipelineStep("Red Recovery") {
                SimpleParameterSlider(title: "Strength",
                                      value: $settings.foregroundRedRecovery,
                                      range: 0...2, step: 0.05)
            }
            
            pipelineStep("Shadows") {
                VStack(spacing: 10) {
                    SimpleParameterSlider(title: "Shadow Lift",
                                          value: $settings.shadowAmount,
                                          range: 0...0.6, step: 0.01)
                    SimpleParameterSlider(title: "Highlight",
                                          value: $settings.highlightAmount,
                                          range: 0...0.8, step: 0.01)
                }
            }
            
            pipelineStep("Color") {
                VStack(spacing: 10) {
                    SimpleParameterSlider(title: "Contrast",
                                          value: $settings.foregroundContrast,
                                          range: 100...155, step: 1)
                    SimpleParameterSlider(title: "Saturation",
                                          value: $settings.foregroundSaturation,
                                          range: 1.0...1.5, step: 0.01)
                }
            }
            
            pipelineStep("Sharpen") {
                SimpleParameterSlider(title: "Intensity",
                                      value: $settings.foregroundSharpenIntensity,
                                      range: 0...1.0, step: 0.05)
            }
        }
    }
    
    // MARK: - Look (after correction)

    private var lookSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            columnTitle("Look")
            SimpleParameterSlider(title: "Look Strength",
                                  value: $settings.lookStrength,
                                  range: 0...1, step: 0.05)
            Text("Correction only ← → Warm pop, richer water, S-curve")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
        }
    }

    private var pipelineOptionsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            columnTitle("Pipeline")
            Toggle("Dual Pipeline (Vision Mask)", isOn: $filterOptions.enableSemanticDualPipeline)
                .font(.system(size: 12, weight: .medium))
            Toggle("Mask Refinement (gaps + edge tighten)", isOn: $filterOptions.enableSemanticMaskRefinement)
                .font(.system(size: 12, weight: .medium))
                .disabled(!filterOptions.enableSemanticDualPipeline)
        }
    }
    
    // MARK: - Bindings
    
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
    
    // MARK: - Helpers
    
    private func columnTitle(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.system(size: 11, weight: .semibold))
            .tracking(0.5)
            .foregroundStyle(.secondary)
    }
    
    private func pipelineStep<Content: View>(_ name: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(name)
                .font(.system(size: 11, weight: .semibold))
            content()
        }
    }
    
    private func linkedControlNote(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10))
            .foregroundStyle(.tertiary)
            .italic()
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
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(isDisabled ? .tertiary : .primary)
                Spacer()
                Text(formattedValue)
                    .font(.system(size: 10, weight: .regular, design: .monospaced))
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
