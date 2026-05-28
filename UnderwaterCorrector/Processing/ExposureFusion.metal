#include <metal_stdlib>
using namespace metal;

// *** Struct for the final, efficient merge kernel ***
struct MergeUniforms {
    float saturationAmount; // e.g., 1.0 = no change, 1.3 = 30% boost
    float brightnessAmount; // e.g., 1.0 = no change, 1.2 = 20% boost
    float contrastWeight;   // e.g., 1.0 = no change, >1.0 = more contrast, <1.0 = less contrast
    float chromaWeight;     // e.g., 1.0 = no change, >1.0 = more color intensity, <1.0 = less color intensity
};


// Kernel 1: Create Virtual Exposures
// added scaling to be more aggressive and fix the 'white' square problem
kernel void createVirtualExposuresKernel(
    texture2d<float, access::read>  inputTexture  [[texture(0)]],
    texture2d<float, access::write> darkTexture   [[texture(1)]],
    texture2d<float, access::write> normalTexture [[texture(2)]],
    texture2d<float, access::write> brightTexture [[texture(3)]],
    constant float &darkGamma  [[buffer(0)]],
    constant float &brightGamma [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= inputTexture.get_width() || gid.y >= inputTexture.get_height()) return;
    float l_value = inputTexture.read(gid).r;
    // Dark exposure: Apply gamma to darken, then scale moderately
    // With darkGamma=4.0, bright pixels (0.95) become ~0.81, then scaling brings them to reasonable range
    // Scaling of 0.6-0.7 provides good highlight recovery without being too aggressive
    // Since weight calculation now properly favors dark exposure for bright pixels, we don't need extreme scaling
    float dark = pow(clamp(l_value, 0.0, 1.0), darkGamma) * 0.65; // Moderate scaling for natural highlight recovery
    float normal = l_value; // just a copy, no change
    // Bright exposure: Reduce scaling to make brightGamma changes more visible
    // With less aggressive scaling, changing brightGamma from 0.18 to 0.25 will have more visible effect
    // The +0.1 offset ensures even very dark pixels get lifted (shadow recovery)
    float bright = pow(clamp(l_value, 0.0, 1.0), brightGamma) * 1.1 + 0.1; // Reduced scaling, increased offset for better shadow recovery
    darkTexture.write(clamp(dark,0.0,1.0), gid);
    normalTexture.write(normal, gid);
    brightTexture.write(clamp(bright,0.0,1.0), gid);
}

// Kernel 2: Laplacian Filter (Contrast)
kernel void laplacianFilterKernel(
    texture2d<float, access::read>  inputTexture  [[texture(0)]],
    texture2d<float, access::write> outputTexture [[texture(1)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= outputTexture.get_width() || gid.y >= outputTexture.get_height()) return;
    int width = int(inputTexture.get_width());
    int height = int(inputTexture.get_height());
    int x = int(gid.x);
    int y = int(gid.y);
    float center = inputTexture.read(uint2(clamp(x, 0, width-1), clamp(y, 0, height-1))).r;
    float top    = inputTexture.read(uint2(clamp(x, 0, width-1), clamp(y-1, 0, height-1))).r;
    float bottom = inputTexture.read(uint2(clamp(x, 0, width-1), clamp(y+1, 0, height-1))).r;
    float left   = inputTexture.read(uint2(clamp(x-1, 0, width-1), clamp(y, 0, height-1))).r;
    float right  = inputTexture.read(uint2(clamp(x+1, 0, width-1), clamp(y, 0, height-1))).r;
    float laplacian = abs(4.0 * center - top - bottom - left - right);
    float contrast = clamp(laplacian / 2.0, 0.0, 1.0);
    outputTexture.write(contrast, gid);
}

// Kernel 3: Calculate Chroma (Saturation)
kernel void calculateChromaKernel(
    texture2d<float, access::read>  aTexture  [[texture(0)]],
    texture2d<float, access::read>  bTexture  [[texture(1)]],
    texture2d<float, access::write> chromaTexture [[texture(2)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= chromaTexture.get_width() || gid.y >= chromaTexture.get_height()) return;
    float a = aTexture.read(gid).r;
    float b = bTexture.read(gid).r;
    float a_denorm = (a - 0.5) * 256.0;
    float b_denorm = (b - 0.5) * 256.0;
    float chroma = sqrt(a_denorm * a_denorm + b_denorm * b_denorm);
    float chroma_normalized = clamp(chroma / 180.0, 0.0, 1.0);
    chromaTexture.write(chroma_normalized, gid);
}

// Kernel 4: Calculate Weight Map (Tone Mapping Focus)
// This kernel focuses PURELY on tone mapping (exposure selection) based on luminance.
// Contrast and chroma are NOT used in weight calculation - they are applied as post-processing in Kernel 11.
// This ensures tone mapping selects the best exposure for each pixel without being influenced by contrast/color.
kernel void calculateWeightMapKernel(
    texture2d<float, access::read>  originalLTexture [[texture(0)]],
    texture2d<float, access::write> weightTexture    [[texture(1)]],
    constant float &sigma [[buffer(0)]],
    constant int &exposureType [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= weightTexture.get_width() || gid.y >= weightTexture.get_height()) return;
    
    // Read original L value for weight calculation (we only need the original luminance to determine which exposure is best)
    float original_l_value = originalLTexture.read(gid).r;
    
    // FIX: Convert Linear L to Perceptual L (approx Gamma 2.0) for weight calculation
    // The weight logic assumes 0.5 is mid-gray. In Linear, 0.5 is highlight.
    // Sqrt(Linear) gives a good approximation of Perceptual Lightness.
    original_l_value = sqrt(original_l_value);
    
    float wellExposed = 0.0;
    
    if (exposureType == 0) { // Dark Exposure
        // For dark exposure: High weight when original is bright (to recover highlights)
        // DRAMATIC SIGMA EFFECT: sigma controls both the center position and width of transition
        // Smaller sigma (0.1-0.3): Very selective, only affects very bright pixels (L > 0.7)
        // Larger sigma (0.6-1.0): Less selective, affects a wider range including mid-tones
        // Center moves with sigma: smaller sigma = higher center (more selective for bright), larger sigma = lower center (affects more)
        float center = 0.5 + sigma * 0.5; // sigma=0.1 → 0.55, sigma=0.4 → 0.70, sigma=1.0 → 1.0 (clamped)
        center = clamp(center, 0.55, 0.95);
        // Width increases dramatically with sigma: smaller sigma = very narrow, larger sigma = very wide
        float width = sigma * 1.5; // sigma=0.1 → 0.15, sigma=0.4 → 0.60, sigma=1.0 → 1.5
        float transitionStart = center - width * 0.6; // Asymmetric: favor upper range
        float transitionEnd = center + width * 0.4;
        transitionStart = clamp(transitionStart, 0.2, 0.9);
        transitionEnd = clamp(transitionEnd, 0.4, 1.0);
        float brightnessBias = smoothstep(transitionStart, transitionEnd, original_l_value);
        // Boost strength also varies with sigma: smaller sigma = stronger boost (more selective = more aggressive)
        float boostStrength = 2.0 + (1.0 - sigma) * 2.0; // sigma=0.1 → 3.8, sigma=0.4 → 3.2, sigma=1.0 → 2.0
        wellExposed = brightnessBias * boostStrength;
    } else if (exposureType == 2) { // Bright Exposure
        // For bright exposure: High weight when original is dark (to reveal shadows)
        // DRAMATIC SIGMA EFFECT: sigma controls both the center position and width of transition
        // Smaller sigma (0.1-0.3): Very selective, only affects very dark pixels (L < 0.3)
        // Larger sigma (0.6-1.0): Less selective, affects a wider range including mid-tones
        // Center moves with sigma: smaller sigma = lower center (more selective for dark), larger sigma = higher center (affects more)
        float center = 0.5 - sigma * 0.5; // sigma=0.1 → 0.45, sigma=0.4 → 0.30, sigma=1.0 → 0.0 (clamped)
        center = clamp(center, 0.05, 0.45);
        // Width increases dramatically with sigma
        float width = sigma * 1.5; // sigma=0.1 → 0.15, sigma=0.4 → 0.60, sigma=1.0 → 1.5
        float transitionStart = center - width * 0.4; // Asymmetric: favor lower range
        float transitionEnd = center + width * 0.6;
        transitionStart = clamp(transitionStart, 0.0, 0.6);
        transitionEnd = clamp(transitionEnd, 0.1, 0.8);
        float darknessBias = 1.0 - smoothstep(transitionStart, transitionEnd, original_l_value);
        // Dark threshold varies dramatically with sigma
        float darkThreshold = 0.1 + sigma * 0.6; // sigma=0.1 → 0.16, sigma=0.4 → 0.34, sigma=1.0 → 0.70
        darkThreshold = clamp(darkThreshold, 0.1, 0.7);
        float darkBoost = 1.0 + (1.0 - smoothstep(0.0, darkThreshold, original_l_value)) * 2.5;
        // Boost strength varies with sigma: smaller sigma = stronger boost
        float boostStrength = 3.0 + (1.0 - sigma) * 2.0; // sigma=0.1 → 4.8, sigma=0.4 → 4.2, sigma=1.0 → 3.0
        wellExposed = darknessBias * darkBoost * boostStrength;
    } else { // Normal Exposure
        // Normal exposure: Only high weight for mid-tones
        // DRAMATIC SIGMA EFFECT: sigma directly controls the width of mid-tone selection
        // Smaller sigma (0.1-0.3): Very tight mid-tone selection (only L ≈ 0.5)
        // Larger sigma (0.6-1.0): Very wide mid-tone selection (includes most of image)
        float midToneSigma = sigma * 0.8; // Direct scaling: sigma=0.1 → 0.08 (very tight), sigma=0.4 → 0.32, sigma=1.0 → 0.8 (very wide)
        float midToneWeight = exp(-0.5 * pow((original_l_value - 0.5) / midToneSigma, 2.0));
        // Influence varies dramatically with sigma: larger sigma = MUCH more influence
        // This is the key to making sigma visible - normal exposure competes more when sigma is high
        float influence = 0.1 + sigma * 0.6; // sigma=0.1 → 0.16, sigma=0.4 → 0.34, sigma=1.0 → 0.70
        influence = clamp(influence, 0.1, 0.8); // Allow much higher influence
        wellExposed = midToneWeight * influence;
    }
    
    // Weight calculation: Focus purely on tone mapping (exposure selection)
    // Contrast and chroma adjustments are now applied in Kernel 11 as post-processing
    float weight = wellExposed + 0.001;
    
    weightTexture.write(weight, gid);
}

// Kernel 5: Normalize Weight Maps
kernel void normalizeWeightMapsKernel(
    texture2d<float, access::read>  darkWeight   [[texture(0)]],
    texture2d<float, access::read>  normalWeight [[texture(1)]],
    texture2d<float, access::read>  brightWeight [[texture(2)]],
    texture2d<float, access::write> darkWeightNorm   [[texture(3)]],
    texture2d<float, access::write> normalWeightNorm [[texture(4)]],
    texture2d<float, access::write> brightWeightNorm [[texture(5)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= darkWeightNorm.get_width() || gid.y >= darkWeightNorm.get_height()) return;
    float w_dark = darkWeight.read(gid).r;
    float w_normal = normalWeight.read(gid).r;
    float w_bright = brightWeight.read(gid).r;
    float sum = w_dark + w_normal + w_bright;
    
    if (sum > 0.0001) {
        float w_dark_norm = w_dark / sum;
        float w_normal_norm = w_normal / sum;
        float w_bright_norm = w_bright / sum;
        darkWeightNorm.write(w_dark_norm, gid);
        normalWeightNorm.write(w_normal_norm, gid);
        brightWeightNorm.write(w_bright_norm, gid);
    } else {
        float equal_weight = 1.0 / 3.0;
        darkWeightNorm.write(equal_weight, gid);
        normalWeightNorm.write(equal_weight, gid);
        brightWeightNorm.write(equal_weight, gid);
    }
}

// Kernel 6: Gaussian Blur & Downsample
kernel void gaussianDownsampleKernel(
    texture2d<float, access::read>  inputTexture  [[texture(0)]],
    texture2d<float, access::write> outputTexture [[texture(1)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= outputTexture.get_width() || gid.y >= outputTexture.get_height()) return;
    int inWidth = int(inputTexture.get_width());
    int inHeight = int(inputTexture.get_height());
    int srcX = int(gid.x) * 2;
    int srcY = int(gid.y) * 2;
    constexpr float weights[5][5] = {
        {0.003765, 0.015019, 0.023792, 0.015019, 0.003765},
        {0.015019, 0.059912, 0.094907, 0.059912, 0.015019},
        {0.023792, 0.094907, 0.150342, 0.094907, 0.023792},
        {0.015019, 0.059912, 0.094907, 0.059912, 0.015019},
        {0.003765, 0.015019, 0.023792, 0.015019, 0.003765}
    };
    float sum = 0.0;
    for (int dy = -2; dy <= 2; dy++) {
        for (int dx = -2; dx <= 2; dx++) {
            int x = clamp(srcX + dx, 0, inWidth - 1);
            int y = clamp(srcY + dy, 0, inHeight - 1);
            float weight = weights[dy + 2][dx + 2];
            sum += inputTexture.read(uint2(x, y)).r * weight;
        }
    }
    outputTexture.write(sum, gid);
}

// Kernel 7: Upsample (with bilinear interpolation)
kernel void upsampleKernel(
    texture2d<float, access::read>  inputTexture  [[texture(0)]],
    texture2d<float, access::write> outputTexture [[texture(1)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= outputTexture.get_width() || gid.y >= outputTexture.get_height()) return;
    
    // Calculate source coordinates (input is half the size)
    float srcX = (float(gid.x) + 0.5) * 0.5;
    float srcY = (float(gid.y) + 0.5) * 0.5;
    
    // Get integer and fractional parts for bilinear interpolation
    int x0 = int(floor(srcX));
    int y0 = int(floor(srcY));
    int x1 = x0 + 1;
    int y1 = y0 + 1;
    float fx = srcX - float(x0);
    float fy = srcY - float(y0);
    
    // Clamp coordinates to texture bounds
    int width = int(inputTexture.get_width());
    int height = int(inputTexture.get_height());
    x0 = clamp(x0, 0, width - 1);
    y0 = clamp(y0, 0, height - 1);
    x1 = clamp(x1, 0, width - 1);
    y1 = clamp(y1, 0, height - 1);
    
    // Sample four neighboring pixels
    float v00 = inputTexture.read(uint2(x0, y0)).r;
    float v10 = inputTexture.read(uint2(x1, y0)).r;
    float v01 = inputTexture.read(uint2(x0, y1)).r;
    float v11 = inputTexture.read(uint2(x1, y1)).r;
    
    // Bilinear interpolation
    float result = mix(mix(v00, v10, fx), mix(v01, v11, fx), fy);
    
    outputTexture.write(result, gid);
}

// Kernel 8: Build Laplacian Pyramid Level
kernel void buildLaplacianPyramidKernel(
    texture2d<float, access::read>  gaussianLevel      [[texture(0)]],
    texture2d<float, access::read>  upsampledNextLevel [[texture(1)]],
    texture2d<float, access::write> laplacianLevel     [[texture(2)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= laplacianLevel.get_width() || gid.y >= laplacianLevel.get_height()) return;
    float g = gaussianLevel.read(gid).r;
    float u = upsampledNextLevel.read(gid).r;
    float laplacian = g - u;
    laplacianLevel.write(laplacian, gid);
}

// Kernel 9: Fuse Pyramid Level
kernel void fusePyramidLevelKernel(
    texture2d<float, access::read>  darkLaplacian   [[texture(0)]],
    texture2d<float, access::read>  normalLaplacian [[texture(1)]],
    texture2d<float, access::read>  brightLaplacian [[texture(2)]],
    texture2d<float, access::read>  darkWeight      [[texture(3)]],
    texture2d<float, access::read>  normalWeight    [[texture(4)]],
    texture2d<float, access::read>  brightWeight    [[texture(5)]],
    texture2d<float, access::write> fusedLaplacian  [[texture(6)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= fusedLaplacian.get_width() || gid.y >= fusedLaplacian.get_height()) return;
    float l_dark = darkLaplacian.read(gid).r;
    float l_normal = normalLaplacian.read(gid).r;
    float l_bright = brightLaplacian.read(gid).r;
    float w_dark = darkWeight.read(gid).r;
    float w_normal = normalWeight.read(gid).r;
    float w_bright = brightWeight.read(gid).r;
    float fused = l_dark * w_dark + l_normal * w_normal + l_bright * w_bright;
    fusedLaplacian.write(fused, gid);
}

// Kernel 10: Collapse Pyramid Level
kernel void collapsePyramidLevelKernel(
    texture2d<float, access::read>  currentLevel     [[texture(0)]],
    texture2d<float, access::read>  upsampledSmaller [[texture(1)]],
    texture2d<float, access::write> reconstructedLevel [[texture(2)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= reconstructedLevel.get_width() || gid.y >= reconstructedLevel.get_height()) return;
    float current = currentLevel.read(gid).r;
    float upsampled = upsampledSmaller.read(gid).r;
    float reconstructed = current + upsampled;
    reconstructedLevel.write(reconstructed, gid);
}

// Kernel 11: Final LAB Merge and Adjust (Efficient, single-pass)
// Applies final post-processing adjustments: brightness, contrast, saturation, and chroma
// This is where artistic enhancements happen after tone mapping
kernel void finalLabMergeAndAdjust(
    texture2d<float, access::read>  inTexL         [[texture(0)]],  // The final, processed L* channel (after exposure fusion + CLAHE)
    texture2d<float, access::read>  inTexA         [[texture(1)]],  // The processed A* channel (from split/blur)
    texture2d<float, access::read>  inTexB         [[texture(2)]],  // The processed B* channel (from split/blur)
    texture2d<float, access::write> outLab         [[texture(3)]],  // The final LAB output
    constant MergeUniforms&         uniforms       [[buffer(0)]],   // Buffer for all adjustments
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= outLab.get_width() || gid.y >= outLab.get_height()) return;
    
    // Get the new, processed L* value
    float L_norm = inTexL.read(gid).r;
    
    // Apply contrast adjustment to L channel FIRST (enhance detail before brightness adjustment)
    // Standard contrast formula: scales distance from mid-point (0.5)
    // contrastWeight > 1.0 increases contrast, < 1.0 decreases contrast, 1.0 = no change
    if (uniforms.contrastWeight != 1.0) {
        // Center around 0.5 (mid-gray) and scale the distance
        // This preserves the midpoint while enhancing or reducing contrast
        L_norm = ((L_norm - 0.5) * uniforms.contrastWeight) + 0.5;
        // Clamp after contrast to prevent out-of-range values (contrast can push values outside [0,1])
        L_norm = clamp(L_norm, 0.0, 1.0);
    }
    
    // Apply brightness adjustment AFTER contrast (adjust overall level after detail enhancement)
    L_norm = L_norm * uniforms.brightnessAmount;
    // Clamp after brightness (brightness can also push values outside [0,1])
    L_norm = clamp(L_norm, 0.0, 1.0);
    
    // Get the processed a* and b* values (now from separate channels)
    // Note: Single-channel textures store value in .r
    float a_norm = inTexA.read(gid).r;
    float b_norm = inTexB.read(gid).r;
    
    // In lifted shadows, force neutral chroma to prevent red/green halos (EF lifts L in dark areas).
    float shadowNeutral = smoothstep(0.02, 0.30, L_norm);
    a_norm = mix(0.5, a_norm, shadowNeutral);
    b_norm = mix(0.5, b_norm, shadowNeutral);

    // Suppress red cast in shadows (noisy A* after fusion)
    float redGuard = smoothstep(0.10, 0.38, L_norm);
    if (a_norm > 0.5) {
        float redExcess = (a_norm - 0.5) * (1.0 - redGuard);
        a_norm = a_norm - redExcess * 0.65;
    }
    
    // Attenuate saturation/chroma boosts in shadows (detail recovery was amplifying red there)
    float shadowColorGuard = smoothstep(0.06, 0.32, L_norm);
    float satAmt = mix(1.0, uniforms.saturationAmount, shadowColorGuard);
    float chromaW = mix(1.0, uniforms.chromaWeight, shadowColorGuard);
    
    float a_saturated = ((a_norm - 0.5) * satAmt) + 0.5;
    float b_saturated = ((b_norm - 0.5) * satAmt) + 0.5;
    
    // Apply chroma boost (enhances color intensity, similar to saturation but with different weighting)
    // Chroma boost scales the distance from neutral (0.5) more aggressively
    // This enhances colorful areas while preserving neutral grays
    if (chromaW != 1.0) {
        float a_offset = a_saturated - 0.5;
        float b_offset = b_saturated - 0.5;
        float chroma_distance = sqrt(a_offset * a_offset + b_offset * b_offset);
        
        if (chroma_distance > 0.001) {
            float chroma_boosted = chroma_distance * chromaW;
            float scale = chroma_boosted / chroma_distance;
            a_saturated = (a_offset * scale) + 0.5;
            b_saturated = (b_offset * scale) + 0.5;
        }
    }
    
    // Clamp all channels to valid [0, 1] range to avoid out-of-gamut colors
    L_norm = clamp(L_norm, 0.0, 1.0);
    a_saturated = clamp(a_saturated, 0.0, 1.0);
    b_saturated = clamp(b_saturated, 0.0, 1.0);
    
    outLab.write(float4(L_norm, a_saturated, b_saturated, 1.0), gid);
}

