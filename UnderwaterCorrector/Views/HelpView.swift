//
//  HelpView.swift
//  UnderwaterCorrector
//
//  Help documentation for filter settings
//

import SwiftUI

struct HelpView: View {
    @Environment(\.dismiss) private var dismiss
    
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    // Introduction
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Filter Settings Guide")
                            .font(.largeTitle)
                            .fontWeight(.bold)
                        
                        Text("Adjust these settings to correct underwater photos and videos. Use depth-based auto correction for optimal results, or adjust manually.")
                            .font(.body)
                            .foregroundColor(.secondary)
                    }
                    .padding(.bottom, 8)
                    
                    // Depth-Based Auto Correction Section
                    SectionView(title: "Depth-Based Auto Correction", icon: "water.waves") {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("The easiest way to correct underwater photos is to set the depth at which they were taken. The app automatically calculates optimal filter settings based on how water absorbs light at different depths.")
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                            
                            HelpItem(
                                title: "Depth (feet)",
                                description: "Set the depth where the photo was taken (10-150 feet for warm salt water). At shallow depths (10-30ft), minimal correction is needed. At greater depths (60-150ft), water absorbs red wavelengths first, then green, leaving mostly blue. The app automatically calculates all filter parameters to restore natural colors.",
                                range: "10-150 feet"
                            )
                            
                            VStack(alignment: .leading, spacing: 8) {
                                Text("How Depth Affects Parameters:")
                                    .font(.headline)
                                    .padding(.top, 8)
                                
                                TipItem(text: "Shallow (10-30ft): Minimal correction, slight warm WB adjustment")
                                TipItem(text: "Medium (30-60ft): Moderate red/green boost, warmer WB, increased saturation")
                                TipItem(text: "Deep (60-150ft): Heavy red/green boost, maximum saturation, reduce blue cast")
                                TipItem(text: "All parameters are calculated automatically but can be manually adjusted")
                            }
                            
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Quick Depth Presets:")
                                    .font(.headline)
                                    .padding(.top, 8)
                                
                                TipItem(text: "10ft: Shallow reef, minimal correction")
                                TipItem(text: "30ft: Mid-depth, moderate correction")
                                TipItem(text: "60ft: Deep dive, significant correction")
                                TipItem(text: "100ft: Very deep, maximum correction")
                                TipItem(text: "150ft: Maximum depth, extreme correction")
                            }
                        }
                    }
                    
                    // Auto Correction Section
                    SectionView(title: "Auto Correction", icon: "wand.and.stars") {
                        HelpItem(
                            title: "Auto Strength",
                            description: "Controls the overall intensity of automatic color correction. Higher values apply stronger correction to remove blue/green water color cast. When depth is set, this is automatically calculated (starts at 30% at 10ft, reaches 100% at 150ft). In manual mode, start with 50% and adjust based on your footage depth and water clarity.",
                            range: "0-100%"
                        )
                        
                        HelpItem(
                            title: "WB Temperature",
                            description: "Adjusts the color temperature (warmth/coolness) of white balance. Values below 100 make the image cooler (bluer), values above 100 make it warmer (more yellow/red). 100 is neutral.",
                            range: "0-200 (100=neutral)"
                        )
                        
                        HelpItem(
                            title: "WB Tint",
                            description: "Fine-tunes the green/magenta tint in white balance. Values below 100 reduce green cast, values above 100 add magenta. 100 is neutral.",
                            range: "0-200 (100=neutral)"
                        )
                        
                        HelpItem(
                            title: "Saturation",
                            description: "Controls color intensity. Increase to make colors more vibrant (useful for restoring color lost underwater), decrease to make colors more muted. 100% means no change. Note: When Exposure Fusion is enabled, saturation is controlled by Exposure Fusion's Saturation Amount parameter instead.",
                            range: "0-200% (100=no change)"
                        )
                        
                        HelpItem(
                            title: "Contrast",
                            description: "Adjusts the difference between light and dark areas. Increase to make the image more dramatic and defined, decrease for a flatter, softer look. 100% means no change. Note: When Exposure Fusion is enabled, contrast is controlled by Exposure Fusion's Contrast Weight parameter instead.",
                            range: "0-200% (100=no change)"
                        )
                        
                        HelpItem(
                            title: "Gamma",
                            description: "Controls mid-tone brightness. Lower values brighten mid-tones, higher values darken them. Useful for adjusting overall exposure without affecting highlights and shadows as much. 100% means no change.",
                            range: "50-200% (100=no change)"
                        )
                        
                        HelpItem(
                            title: "Depth Strength",
                            description: "Controls how strongly depth-aware correction is applied. This filter compensates for color loss at different depths by boosting reds and greens while reducing blue cast. Higher values apply stronger depth correction.",
                            range: "0-100%"
                        )
                        
                        HelpItem(
                            title: "Sharpen",
                            description: "Enhances image sharpness and detail. Useful for restoring clarity lost due to water turbidity or camera focus issues. Use moderately to avoid artifacts.",
                            range: "0-100%"
                        )
                    }
                    
                    // Advanced Filters Section (ordered by filter chain execution)
                    SectionView(title: "Advanced Filters", icon: "sparkles") {
                        HelpItem(
                            title: "Noise Reduction",
                            description: "Reduces image noise while preserving detail. Uses edge-preserving algorithms to smooth noise in flat areas while maintaining sharp edges. Applied first in the pipeline to clean up the image before other enhancements. Useful for high ISO images or low-light conditions.",
                            range: "0-100%"
                        )
                        
                        HelpItem(
                            title: "Dehazing",
                            description: "Removes haze and improves visibility underwater. Uses dark channel prior technique to estimate and remove atmospheric haze, reducing blue-green cast and improving contrast. Applied before color space conversion for optimal results. More effective at greater depths where haze is more pronounced.",
                            range: "0-100%"
                        )
                        
                        HelpItem(
                            title: "Exposure Fusion Strength",
                            description: "Controls the blend strength of multi-exposure fusion. Brings out detail in dark areas while preserving highlights. Uses Laplacian pyramid blending in LAB color space to reveal shadow detail that would otherwise be lost. Higher values reveal more dark area detail but may increase noise.",
                            range: "0-100%"
                        )
                        
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Exposure Fusion Parameters:")
                                .font(.headline)
                                .padding(.top, 8)
                            
                            HelpItem(
                                title: "Brightness Amount",
                                description: "Overall image brightness adjustment applied during exposure fusion. Values above 100 brighten the image, below 100 darken it. This is applied in LAB color space for natural-looking results.",
                                range: "0-200 (100=no change)"
                            )
                            
                            HelpItem(
                                title: "Saturation Amount",
                                description: "Color intensity adjustment applied during exposure fusion. Values above 100 increase color saturation, below 100 decrease it. This replaces the separate Saturation slider when Exposure Fusion is enabled.",
                                range: "0-200 (100=no change)"
                            )
                            
                            HelpItem(
                                title: "Contrast Weight",
                                description: "Controls how much contrast enhancement is applied during fusion. Higher values (1.0-2.0) increase local contrast, lower values (0.0-0.5) reduce it. This replaces the separate Contrast slider when Exposure Fusion is enabled.",
                                range: "0.0-2.0"
                            )
                            
                            HelpItem(
                                title: "Chroma Weight",
                                description: "Controls color intensity boost during fusion. Higher values (2.0-3.0) provide stronger color restoration, useful for underwater photos where colors are muted. Lower values (0.0-1.0) are more conservative.",
                                range: "0.0-3.0"
                            )
                            
                            HelpItem(
                                title: "Dark Gamma (Highlight Recovery)",
                                description: "Controls highlight recovery in dark exposures. Higher values (5.0-10.0) recover more highlight detail from overexposed areas. Lower values (1.0-3.0) preserve highlights as-is.",
                                range: "1.0-10.0"
                            )
                            
                            HelpItem(
                                title: "Bright Gamma (Shadow Lifting)",
                                description: "Controls shadow lifting in bright exposures. Lower values (0.1-0.3) lift shadows more aggressively, revealing dark detail. Higher values (0.5-1.0) preserve shadows with less lifting.",
                                range: "0.1-1.0"
                            )
                            
                            HelpItem(
                                title: "Well Exposed Sigma",
                                description: "Controls how strictly 'well-exposed' pixels are detected. Higher values (0.5-1.0) are less strict (more pixels considered well-exposed), lower values (0.1-0.3) are more strict. Affects which exposures are weighted more heavily during fusion.",
                                range: "0.1-1.0"
                            )
                        }
                        
                        HelpItem(
                            title: "CLAHE Strength",
                            description: "Controls the strength of Contrast Limited Adaptive Histogram Equalization. CLAHE enhances local contrast by equalizing histograms in small regions (tiles) while limiting contrast amplification. Higher values provide stronger local contrast enhancement.",
                            range: "0-100%"
                        )
                        
                        HelpItem(
                            title: "CLAHE Tile Size",
                            description: "Controls the size of tiles used for Contrast Limited Adaptive Histogram Equalization. Smaller tiles (4-8) provide more local contrast enhancement but may create artifacts. Larger tiles (16-32) are smoother but less adaptive. Default is 8.",
                            range: "4-32 pixels"
                        )
                        
                        HelpItem(
                            title: "CLAHE Clip Limit",
                            description: "Limits contrast amplification in CLAHE to prevent over-enhancement. Lower values (1.0-2.0) are more conservative and natural. Higher values (3.0-4.0) provide stronger local contrast but may introduce artifacts.",
                            range: "1.0-4.0"
                        )
                    }
                    
                    // RGB Multipliers Section
                    SectionView(title: "Fine-Tune RGB", icon: "slider.horizontal.3") {
                        HelpItem(
                            title: "Red Multiplier",
                            description: "Manually adjust red channel intensity. Increase to boost reds (useful for restoring reds lost at depth), decrease to reduce red cast. 1.0x means no change.",
                            range: "0.0-4.0x (1.0=no change)"
                        )
                        
                        HelpItem(
                            title: "Green Multiplier",
                            description: "Manually adjust green channel intensity. Increase to boost greens, decrease to reduce green cast. 1.0x means no change.",
                            range: "0.0-4.0x (1.0=no change)"
                        )
                        
                        HelpItem(
                            title: "Blue Multiplier",
                            description: "Manually adjust blue channel intensity. Decrease to reduce blue water cast, increase if image appears too warm. 1.0x means no change.",
                            range: "0.0-4.0x (1.0=no change)"
                        )
                    }
                    
                    // Tips Section
                    SectionView(title: "Tips", icon: "lightbulb.fill") {
                        VStack(alignment: .leading, spacing: 12) {
                            TipItem(text: "Start with Auto Strength at 50% and adjust based on water depth and clarity")
                            TipItem(text: "Shallow water (<10m): Lower Auto Strength, less Depth Strength needed")
                            TipItem(text: "Deep water (>20m): Higher Auto Strength, more Depth Strength to restore reds")
                            TipItem(text: "Murky water: Increase contrast and sharpening to improve visibility")
                            TipItem(text: "Use RGB multipliers only if auto correction isn't quite right")
                            TipItem(text: "Preview individual filter steps using the Debugging section to see what each does")
                        }
                    }
                }
                .padding()
            }
            .navigationTitle("Help")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
        }
    }
}

struct SectionView<Content: View>: View {
    let title: String
    let icon: String
    let content: Content
    
    init(title: String, icon: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.icon = icon
        self.content = content()
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Image(systemName: icon)
                    .foregroundColor(.blue)
                Text(title)
                    .font(.title2)
                    .fontWeight(.semibold)
            }
            
            content
        }
        .padding()
        .background(Color(.systemGray6))
        .cornerRadius(12)
    }
}

struct HelpItem: View {
    let title: String
    let description: String
    let range: String
    
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                    .font(.headline)
                Spacer()
                Text(range)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color(.systemBackground))
                    .cornerRadius(6)
            }
            
            Text(description)
                .font(.subheadline)
                .foregroundColor(.secondary)
        }
        .padding(.vertical, 4)
    }
}

struct TipItem: View {
    let text: String
    
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundColor(.green)
                .font(.caption)
            Text(text)
                .font(.subheadline)
                .foregroundColor(.secondary)
        }
    }
}

#Preview {
    HelpView()
}

