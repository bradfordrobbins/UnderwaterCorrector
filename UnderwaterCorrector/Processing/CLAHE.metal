//
//  CLAHE.metal
//  UnderwaterCorrector
//
//  Metal shaders for Contrast Limited Adaptive Histogram Equalization (CLAHE)
//  Matches fastphoto2pdf implementation
//

#include <metal_stdlib>
#include <simd/simd.h>
// Note: ColorUtilities.metal kernels are available globally since Metal compiles all .metal files together
// No need to #include it - the kernels (rgb_to_lab, lab_to_rgb, splitLabChannels, mergeLabChannels, addWeighted)
// are automatically available to all Metal files in the project

using namespace metal;

// MARK: - Shared Structures

struct ClaheUniforms {
    uint2 gridSize;
    float strength;
};

struct MapUniforms {
    float clipLimit;
};

struct GridUniforms {
    uint2 gridSize;
};

// MARK: - CLAHE Kernels

kernel void clahe_histogram(texture2d<float, access::read>  inTexture [[texture(0)]],
                              device atomic_uint*             histograms [[buffer(0)]],
                              constant uint2&                 grid_dim [[buffer(1)]],
                              device atomic_uint*             tile_pixel_counts [[buffer(2)]],
                              uint2                           tg_pos [[threadgroup_position_in_grid]],
                              uint2                           tg_size [[threads_per_threadgroup]],
                              uint                            thread_idx [[thread_index_in_threadgroup]],
                              uint2                           tid_in_tg [[thread_position_in_threadgroup]])
{
    // TODO: Performance optimization opportunity:
    // Consider using thread-local histograms with a reduction step
    // to minimize atomic operation contention on larger images.
    threadgroup atomic_uint local_hist[256];
    threadgroup atomic_uint local_pixel_count;

    // A single thread in the group initializes the pixel counter.
    if (thread_idx == 0) {
        atomic_store_explicit(&local_pixel_count, 0, memory_order_relaxed);
    }
    
    // Clear the threadgroup's local histogram memory
    for (uint i = tid_in_tg.x; i < 256; i += tg_size.x) {
        atomic_store_explicit(&local_hist[i], 0, memory_order_relaxed);
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);

    // --- Calculate precise tile boundaries to handle non-divisible image sizes ---
    uint2 full_dims = uint2(inTexture.get_width(), inTexture.get_height());
    
    uint tile_start_x = (tg_pos.x * full_dims.x) / grid_dim.x;
    uint tile_end_x   = ((tg_pos.x + 1) * full_dims.x) / grid_dim.x;
    
    uint tile_start_y = (tg_pos.y * full_dims.y) / grid_dim.y;
    uint tile_end_y   = ((tg_pos.y + 1) * full_dims.y) / grid_dim.y;
    // ---

    // Use a grid-stride loop to have all threads in the threadgroup
    // collaborate on processing the pixels of their assigned tile.
    for (uint y = tile_start_y + tid_in_tg.y; y < tile_end_y; y += tg_size.y) {
        for (uint x = tile_start_x + tid_in_tg.x; x < tile_end_x; x += tg_size.x) {
            // No need for a bounds check here because the loop bounds are already precise
            float l_val_norm = inTexture.read(uint2(x, y)).r;
            uint bin = clamp(uint(l_val_norm * 255.0), 0u, 255u);
            atomic_fetch_add_explicit(&local_hist[bin], 1, memory_order_relaxed);
            // Count every pixel processed by this tile.
            atomic_fetch_add_explicit(&local_pixel_count, 1, memory_order_relaxed);
        }
    }
    
    threadgroup_barrier(mem_flags::mem_threadgroup);

    // Have each thread write its corresponding bin count to the device buffer.
    uint tile_index = tg_pos.y * grid_dim.x + tg_pos.x;
    uint hist_offset = tile_index * 256;
    for (uint i = tid_in_tg.x; i < 256; i += tg_size.x) {
        uint val = atomic_load_explicit(&local_hist[i], memory_order_relaxed);
        atomic_store_explicit(&histograms[hist_offset + i], val, memory_order_relaxed);
    }
    
    // Have the first thread write the total pixel count for this tile to the global buffer.
    if (thread_idx == 0) {
        uint total_pixels = atomic_load_explicit(&local_pixel_count, memory_order_relaxed);
        atomic_store_explicit(&tile_pixel_counts[tile_index], total_pixels, memory_order_relaxed);
    }
}

kernel void clahe_map(device atomic_uint*       histograms [[buffer(0)]],
                      device float*                    lut        [[buffer(1)]],
                      constant MapUniforms&           uniforms   [[buffer(2)]],
                      device uint*               tile_pixel_counts [[buffer(3)]],
                      uint                             gid        [[thread_position_in_grid]])
{
    uint tile_idx = gid / 256;
    uint bin_idx = gid % 256;
    
    uint num_pixels_in_tile = tile_pixel_counts[tile_idx];
    if (num_pixels_in_tile == 0) { // Avoid division by zero for empty or unprocessed tiles
        lut[gid] = float(bin_idx); // Create a linear, no-op LUT
        return;
    }

    device atomic_uint* tile_hist = &histograms[tile_idx * 256];
    
    // Perform clipping if the limit is set.
    // This is done serially by the first thread in each tile's group.
    if (uniforms.clipLimit > 0 && bin_idx == 0) {
        uint clip_limit_int = max(1u, uint(uniforms.clipLimit * float(num_pixels_in_tile) / 256.0));
        
        uint excess = 0;
            for (uint i = 0; i < 256; ++i) {
                uint val = atomic_load_explicit(&tile_hist[i], memory_order_relaxed);
                if (val > clip_limit_int) {
                    excess += val - clip_limit_int;
                    atomic_store_explicit(&tile_hist[i], clip_limit_int, memory_order_relaxed);
                }
            }
            uint redistribution_val = excess / 256;
            for (uint i = 0; i < 256; ++i) {
                atomic_fetch_add_explicit(&tile_hist[i], redistribution_val, memory_order_relaxed);
        }
    }
    
    // All threads in the group must wait for the clipping to complete.
    threadgroup_barrier(mem_flags::mem_threadgroup);

    // Calculate the CDF (cumulative distribution function).
    // Each thread calculates the sum up to its bin. This is a simple,
    // if inefficient, way to do a prefix sum.
    uint sum = 0;
    for (uint i = 0; i < bin_idx; ++i) {
        sum += atomic_load_explicit(&tile_hist[i], memory_order_relaxed);
    }
    
    // The final CDF value for a bin is the sum of all previous bins plus half of the current bin.
    float cdf = float(sum) + float(atomic_load_explicit(&tile_hist[bin_idx], memory_order_relaxed)) / 2.0;
    
    // Normalize the CDF to create the final LUT value.
    float lut_val = cdf / float(num_pixels_in_tile) * 255.0;
    lut[gid] = lut_val;
}

inline float lut_lookup(float luma, int tile_x, int tile_y, uint grid_width, constant float* lut) {
    // Input luma is normalized [0,1], scale to [0,255] for lookup
    uint bin = clamp(uint(luma * 255.0), 0u, 255u);
    uint lut_index = (tile_y * grid_width + tile_x) * 256 + bin;
    return lut[lut_index] / 255.0; // Return normalized L* value
}

kernel void clahe_apply(texture2d<float, access::read>  inLTexture         [[texture(0)]],
                        texture2d<float, access::write> outLTexture        [[texture(1)]],
                        constant float*                 lut           [[buffer(0)]],
                        constant ClaheUniforms&         uniforms      [[buffer(1)]],
                        uint2                           gid           [[thread_position_in_grid]])
{
    if (gid.x >= inLTexture.get_width() || gid.y >= inLTexture.get_height()) return;

    // Read the original normalized L* value
    float L_norm = inLTexture.read(gid).r;

    float2 tile_float = float2(gid) / float2(inLTexture.get_width(), inLTexture.get_height()) * float2(uniforms.gridSize);
    float2 tile_floor = floor(tile_float - 0.5);
    float2 t = tile_float - 0.5 - tile_floor;

    int2 tile_idx_tl = int2(tile_floor);
    int2 grid_max_idx = int2(uniforms.gridSize) - 1;

    int2 idx00 = clamp(tile_idx_tl + int2(0,0), int2(0), grid_max_idx);
    int2 idx10 = clamp(tile_idx_tl + int2(1,0), int2(0), grid_max_idx);
    int2 idx01 = clamp(tile_idx_tl + int2(0,1), int2(0), grid_max_idx);
    int2 idx11 = clamp(tile_idx_tl + int2(1,1), int2(0), grid_max_idx);

    float y1 = lut_lookup(L_norm, idx00.x, idx00.y, uniforms.gridSize.x, lut);
    float y2 = lut_lookup(L_norm, idx10.x, idx10.y, uniforms.gridSize.x, lut);
    float y3 = lut_lookup(L_norm, idx01.x, idx01.y, uniforms.gridSize.x, lut);
    float y4 = lut_lookup(L_norm, idx11.x, idx11.y, uniforms.gridSize.x, lut);

    float new_L_clahe_norm = mix(mix(y1, y2, t.x), mix(y3, y4, t.x), t.y);
    float new_L_norm = mix(L_norm, new_L_clahe_norm, uniforms.strength);
    
    outLTexture.write(float4(new_L_norm, 0.0, 0.0, 1.0), gid);
}

// MARK: - CLAHE-Specific Utility Kernels
// Note: rgb_to_lab, lab_to_rgb, splitLabChannels, and mergeLabChannels are defined in ColorUtilities.metal
// These kernels below are CLAHE-specific and not duplicated elsewhere

kernel void extract_l_channel(texture2d<float, access::read>  inLab   [[texture(0)]],
                              texture2d<float, access::write> outL    [[texture(1)]],
                              uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= inLab.get_width() || gid.y >= inLab.get_height()) return;
    float l_channel = inLab.read(gid).r;
    outL.write( float4(l_channel, 0.0, 0.0, 1.0), gid);
}

kernel void merge_lab(texture2d<float, access::read>  inTexL,
                      texture2d<float, access::read>  inTexFullLab,
                      texture2d<float, access::write> outLab,
                      uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= outLab.get_width() || gid.y >= outLab.get_height()) return;
    
    // Get the new, processed L* value
    float L_norm = inTexL.read(gid).r;
    
    // Get the original a* and b* values
    float a_norm = inTexFullLab.read(gid).g;
    float b_norm = inTexFullLab.read(gid).b;
    
    outLab.write(float4(L_norm, a_norm, b_norm, 1.0), gid);
}

// MARK: - Utility & Debugging Kernels

kernel void normalize_luminance_for_debug(texture2d<float, access::read>  inTex  [[texture(0)]],
                                          texture2d<float, access::write> outTex [[texture(1)]],
                                          uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= inTex.get_width() || gid.y >= inTex.get_height()) { return; }
    // Input L is already normalized, just need to copy it to RGB for viewing
    float l_norm = inTex.read(gid).r;
    outTex.write(float4(l_norm, l_norm, l_norm, 1.0), gid);
}

kernel void copy_texture(texture2d<float, access::read>  inTex   [[texture(0)]],
                         texture2d<float, access::write> outTex  [[texture(1)]],
                         uint2                           gid     [[thread_position_in_grid]])
{
    if (gid.x >= outTex.get_width() || gid.y >= outTex.get_height()) return;
    float4 color = inTex.read(gid);
    outTex.write(color, gid);
}

kernel void clear_histogram_buffer(device atomic_uint* buffer [[buffer(0)]],
                                   uint gid [[thread_position_in_grid]])
{
    atomic_store_explicit(&buffer[gid], 0, memory_order_relaxed);
}

