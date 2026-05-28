//
//  MetalCompatibility.swift
//  UnderwaterCorrector
//
//  Metal compatibility helpers for simulator support
//

import Metal
import Foundation

// MARK: - Metal Simulator Compatibility
// 
// The iOS Simulator doesn't support "Non-Uniform Threadgroup Size" which is used by
// dispatchThreads(). This extension provides a compatibility layer that automatically
// falls back to dispatchThreadgroups() when running on the simulator.

extension MTLComputeCommandEncoder {
    
    /// Simulator-compatible dispatch method that automatically chooses the appropriate
    /// dispatch method based on the platform capabilities.
    ///
    /// - Parameters:
    ///   - threadsPerGrid: Total number of threads to dispatch
    ///   - threadsPerThreadgroup: Size of each threadgroup
    nonisolated func dispatchThreadsCompatible(_ threadsPerGrid: MTLSize, threadsPerThreadgroup: MTLSize) {
        #if targetEnvironment(simulator)
        // iOS Simulator doesn't support non-uniform threadgroup sizes
        // Use the older dispatchThreadgroups method instead
        let threadgroupsPerGrid = MTLSize(
            width: (threadsPerGrid.width + threadsPerThreadgroup.width - 1) / threadsPerThreadgroup.width,
            height: (threadsPerGrid.height + threadsPerThreadgroup.height - 1) / threadsPerThreadgroup.height,
            depth: (threadsPerGrid.depth + threadsPerThreadgroup.depth - 1) / threadsPerThreadgroup.depth
        )
        self.dispatchThreadgroups(threadgroupsPerGrid, threadsPerThreadgroup: threadsPerThreadgroup)
        #else
        // Real device supports non-uniform threadgroup sizes
        self.dispatchThreads(threadsPerGrid, threadsPerThreadgroup: threadsPerThreadgroup)
        #endif
    }
}

// MARK: - Utility Functions for Metal Compatibility

/// Calculates a safe threadgroup size that works on both simulator and device
nonisolated func calculateCompatibleThreadgroupSize(
    for pipelineState: MTLComputePipelineState,
    textureWidth: Int,
    textureHeight: Int
) -> MTLSize {
    let w = pipelineState.threadExecutionWidth
    let maxThreadsPerGroup = pipelineState.maxTotalThreadsPerThreadgroup
    
    // For large textures (>3000 pixels in any dimension), be extra conservative
    let isLargeTexture = textureWidth > 3000 || textureHeight > 3000
    let maxH = isLargeTexture ? 16 : 32
    let h = min(maxThreadsPerGroup / w, maxH)
    
    // Ensure we don't exceed texture dimensions
    let safeW = min(w, textureWidth)
    let safeH = min(h, textureHeight)
    
    // Validate threadgroup size
    let totalThreads = safeW * safeH
    if totalThreads > maxThreadsPerGroup {
        print("WARNING: Threadgroup size (\(safeW)x\(safeH) = \(totalThreads)) exceeds max (\(maxThreadsPerGroup))")
        // Return a safer size
        let safestH = min(maxThreadsPerGroup / safeW, 8)
        return MTLSize(width: safeW, height: max(1, safestH), depth: 1)
    }
    
    return MTLSize(width: max(1, safeW), height: max(1, safeH), depth: 1)
}

/// Checks if the current environment is the iOS Simulator
var isRunningOnSimulator: Bool {
    #if targetEnvironment(simulator)
    return true
    #else
    return false
    #endif
}

