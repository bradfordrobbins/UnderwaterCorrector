#ifndef ColorUtilities_metal
#define ColorUtilities_metal

#include <metal_stdlib>
using namespace metal;

// MARK: - Gamma Correction
inline float srgb_to_linear(float c) {
    return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4);
}

inline float linear_to_srgb(float c) {
    return c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1.0 / 2.4) - 0.055;
}

inline float3 srgb_to_linear(float3 c) {
    return float3(srgb_to_linear(c.r), srgb_to_linear(c.g), srgb_to_linear(c.b));
}

inline float3 linear_to_srgb(float3 c) {
    return float3(linear_to_srgb(c.r), linear_to_srgb(c.g), linear_to_srgb(c.b));
}


// MARK: - Color Space Conversion

// D65 illuminant reference
// NOTE: These matrices are already in column-major order for Metal.
// Each float3 represents a column, not a row.
constant float3x3 srgb_to_xyz_matrix = float3x3(
    float3(0.4124564, 0.2126729, 0.0193339),  // Column 0: X coefficients
    float3(0.3575761, 0.7151522, 0.1191920),  // Column 1: Y coefficients  
    float3(0.1804375, 0.0721750, 0.9503041)   // Column 2: Z coefficients
);

constant float3x3 xyz_to_srgb_matrix = float3x3(
    float3( 3.2404542, -0.9692660,  0.0556434),  // Column 0: R coefficients
    float3(-1.5371385,  1.8760108, -0.2040259),  // Column 1: G coefficients
    float3(-0.4985314,  0.0415560,  1.0572252)   // Column 2: B coefficients
);

// Helper for XYZ to LAB conversion
inline float f_xyz_to_lab(float t) {
    return (t > 0.008856) ? pow(t, 1.0/3.0) : (7.787 * t + 16.0 / 116.0);
}

// Helper for LAB to XYZ conversion
inline float finv_lab_to_xyz(float t) {
    float t3 = t * t * t;
    return (t3 > 0.008856) ? t3 : (t - 16.0 / 116.0) / 7.787;
}

// Full-range [0, 1] sRGB input to normalized [0, 1] LAB output
inline float3 rgb_to_lab_normalized(float3 linear_rgb) {
    float3 xyz = srgb_to_xyz_matrix * linear_rgb;
    
    // Normalize XYZ by the D65 white point reference *before* passing to the transfer function.
    float x = xyz.x / 0.95047;
    float y = xyz.y / 1.00000;
    float z = xyz.z / 1.08883;
    
    // Convert to L*a*b*
    float l = 116.0 * f_xyz_to_lab(y) - 16.0;
    float a = 500.0 * (f_xyz_to_lab(x) - f_xyz_to_lab(y));
    float b = 200.0 * (f_xyz_to_lab(y) - f_xyz_to_lab(z));

    return float3(l / 100.0, (a + 128.0) / 255.0, (b + 128.0) / 255.0);
}

// Normalized [0, 1] LAB input to full-range [0, 1] sRGB output
inline float3 lab_to_rgb_normalized(float3 lab) {
    float l = lab.r * 100.0;
    float a = lab.g * 255.0 - 128.0;
    float b = lab.b * 255.0 - 128.0;

    float fy = (l + 16.0) / 116.0;
    float fx = fy + (a / 500.0);
    float fz = fy - (b / 200.0);
    
    float3 xyz = float3(finv_lab_to_xyz(fx), finv_lab_to_xyz(fy), finv_lab_to_xyz(fz));
    xyz *= float3(0.95047, 1.0, 1.08883); // D65 White Point denormalization
    
    float3 linear_rgb = xyz_to_srgb_matrix * xyz;
    return linear_rgb;
}

// Kernel: RGB to LAB conversion
kernel void rgb_to_lab(
    texture2d<float, access::read>  rgbTexture [[texture(0)]],
    texture2d<float, access::write> labTexture [[texture(1)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= labTexture.get_width() || gid.y >= labTexture.get_height()) return;
    
    float4 rgb = rgbTexture.read(gid);
    // Texture is linear sRGB (CIContext renders with linearSRGB into rgba32Float).
    float3 lab = rgb_to_lab_normalized(rgb.rgb);
    
    labTexture.write(float4(lab, rgb.a), gid);
}

// Kernel: LAB to RGB conversion
kernel void lab_to_rgb(
    texture2d<float, access::read>  labTexture [[texture(0)]],
    texture2d<float, access::write> rgbTexture [[texture(1)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= rgbTexture.get_width() || gid.y >= rgbTexture.get_height()) return;
    
    float4 lab = labTexture.read(gid);
    float3 linear_rgb = lab_to_rgb_normalized(lab.rgb);
    // Output linear (destination texture will be treated as linear by CI)
    float3 srgb = linear_rgb;
    
    rgbTexture.write(float4(clamp(srgb, 0.0, 1.0), lab.a), gid);
}

// Kernel: Split LAB channels
kernel void splitLabChannels(
    texture2d<float, access::read>  labTexture [[texture(0)]],
    texture2d<float, access::write> lTexture [[texture(1)]],
    texture2d<float, access::write> aTexture [[texture(2)]],
    texture2d<float, access::write> bTexture [[texture(3)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= lTexture.get_width() || gid.y >= lTexture.get_height()) return;
    
    float4 lab = labTexture.read(gid);
    lTexture.write(lab.r, gid);
    aTexture.write(lab.g, gid);
    bTexture.write(lab.b, gid);
}

// Kernel: Merge LAB channels
kernel void mergeLabChannels(
    texture2d<float, access::read>  lTexture [[texture(0)]],
    texture2d<float, access::read>  aTexture [[texture(1)]],
    texture2d<float, access::read>  bTexture [[texture(2)]],
    texture2d<float, access::write> labTexture [[texture(3)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= labTexture.get_width() || gid.y >= labTexture.get_height()) return;
    
    float l = lTexture.read(gid).r;
    float a = aTexture.read(gid).r;
    float b = bTexture.read(gid).r;
    
    labTexture.write(float4(l, a, b, 1.0), gid);
}

// Kernel: Add weighted (for blending original + fused L channels)
kernel void addWeighted(
    texture2d<float, access::read>  src1Texture [[texture(0)]],
    texture2d<float, access::read>  src2Texture [[texture(1)]],
    texture2d<float, access::write> dstTexture [[texture(2)]],
    constant float &alpha [[buffer(0)]],  // Weight of src1
    constant float &beta [[buffer(1)]],  // Weight of src2
    constant float &gamma [[buffer(2)]], // Gamma (usually 0.0)
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= dstTexture.get_width() || gid.y >= dstTexture.get_height()) return;
    
    float src1 = src1Texture.read(gid).r;
    float src2 = src2Texture.read(gid).r;
    
    // Weighted blend: dst = src1 * alpha + src2 * beta + gamma
    float result = src1 * alpha + src2 * beta + gamma;
    dstTexture.write(clamp(result, 0.0, 1.0), gid);
}

#endif /* ColorUtilities_metal */

