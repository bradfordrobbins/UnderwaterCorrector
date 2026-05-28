//
//  CLAHEPipeline.swift
//  UnderwaterCorrector
//
//  Direct Metal-based CLAHE pipeline
//  Matches fastphoto2pdf implementation
//

import Metal
import MetalKit
import simd

struct GridUniforms {
    var gridSize: SIMD2<UInt32>
}

struct MapUniforms {
    var clipLimit: Float
}

struct ClaheUniforms {
    var gridSize: SIMD2<UInt32>
    var strength: Float
}

// Thread-safe class - can be used from any thread
class CLAHEPipeline {
    
    let device: MTLDevice
    let library: MTLLibrary
    
    // CLAHE processing states
    nonisolated private let claheHistogramState: MTLComputePipelineState
    nonisolated private let claheMapState: MTLComputePipelineState
    nonisolated private let claheApplyState: MTLComputePipelineState
    
    // Color space management states
    nonisolated private let extractLState: MTLComputePipelineState
    nonisolated private let mergeLabState: MTLComputePipelineState

    // Debugging states
    nonisolated private let normalizeLuminanceForDebugState: MTLComputePipelineState

    // New states
    nonisolated private let clearHistogramState: MTLComputePipelineState
    nonisolated private let copyState: MTLComputePipelineState
    
    nonisolated(unsafe) var debugLoggingEnabled: Bool = false

    init?(device: MTLDevice, library: MTLLibrary) {
        self.device = device
        self.library = library
        do {
            claheHistogramState = try library.makeComputePipelineState(functionName: "clahe_histogram")
            claheMapState = try library.makeComputePipelineState(functionName: "clahe_map")
            claheApplyState = try library.makeComputePipelineState(functionName: "clahe_apply")
            extractLState = try library.makeComputePipelineState(functionName: "extract_l_channel")
            mergeLabState = try library.makeComputePipelineState(functionName: "merge_lab")
            normalizeLuminanceForDebugState = try library.makeComputePipelineState(functionName: "normalize_luminance_for_debug")
            clearHistogramState = try library.makeComputePipelineState(functionName: "clear_histogram_buffer")
            copyState = try library.makeComputePipelineState(functionName: "copy_texture")
        } catch {
            print("ERROR: Failed to create CLAHE pipeline states. \(error)")
            return nil
        }
    }

    // Apply CLAHE to LAB texture (matches fastphoto2pdf)
    nonisolated func apply(to labTexture: MTLTexture, on commandBuffer: MTLCommandBuffer, clipLimit: Float, strength: Double) -> MTLTexture? {
        if debugLoggingEnabled {
            print("CLAHEPipeline: apply LAB \(labTexture.width)x\(labTexture.height), clip \(clipLimit), strength \(strength)")
        }
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
            print("ERROR: CLAHE - Failed to create compute command encoder")
            return nil
        }
        
        // --- The input texture is now guaranteed to be a LAB texture. ---

        // 1. Extract L channel for histogram calculation.
        //    Force an R-only float format (.r32Float) for luminance intermediates to match kernels that read/write scalar floats.
        guard let lTexture = createTexture(like: labTexture, pixelFormat: .r32Float, label: "L Channel") else { 
            print("ERROR: CLAHE - Failed to create L channel texture")
            encoder.endEncoding() // CRITICAL: End encoder before returning to prevent Metal assertion failure
            return nil 
        }
        encoder.setComputePipelineState(extractLState)
        encoder.setTexture(labTexture, index: 0)
        encoder.setTexture(lTexture, index: 1)
        let extractThreads = calculateSafeThreadgroupSize(for: extractLState, textureWidth: labTexture.width, textureHeight: labTexture.height)
        encoder.dispatchThreadsCompatible(MTLSize(width: labTexture.width, height: labTexture.height, depth: 1), threadsPerThreadgroup: extractThreads)
        
        // --- 2. CLAHE on full-resolution L channel---
        let gridSize = SIMD2<Int>(8, 8)
        let histSize = 256 * gridSize.x * gridSize.y
        let tileCount = gridSize.x * gridSize.y
        
        guard let histBuffer = device.makeBuffer(length: MemoryLayout<UInt32>.stride * histSize, options: .storageModePrivate),
              let mappedLutBuffer = device.makeBuffer(length: MemoryLayout<Float>.stride * histSize, options: .storageModePrivate),
              let tilePixelCountBuffer = device.makeBuffer(length: MemoryLayout<UInt32>.stride * tileCount, options: .storageModePrivate) else { 
            print("ERROR: CLAHE - Failed to create Metal buffers (histSize: \(histSize), tileCount: \(tileCount))")
            encoder.endEncoding() // CRITICAL: End encoder before returning to prevent Metal assertion failure
            return nil 
        }
        
        histBuffer.label = "Histogram Buffer"
        mappedLutBuffer.label = "LUT Buffer"
        tilePixelCountBuffer.label = "Tile Pixel Count Buffer"
        
        // Clear histogram buffer
        encoder.setBuffer(histBuffer, offset: 0, index: 0)
        encoder.setComputePipelineState(clearHistogramState)
        encoder.dispatchThreadsCompatible(MTLSize(width: histSize, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 256, height: 1, depth: 1))

        encoder.setComputePipelineState(claheHistogramState)
        encoder.setTexture(lTexture, index: 0)
        encoder.setBuffer(histBuffer, offset: 0, index: 0)
        var gridUniforms = GridUniforms(gridSize: SIMD2<UInt32>(UInt32(gridSize.x), UInt32(gridSize.y)))
        encoder.setBytes(&gridUniforms, length: MemoryLayout<GridUniforms>.stride, index: 1)
        encoder.setBuffer(tilePixelCountBuffer, offset: 0, index: 2)
        
        let threadsPerGroup = MTLSize(width: 8, height: 8, depth: 1)
        let groupCount = MTLSize(width: gridSize.x, height: gridSize.y, depth: 1)
        encoder.dispatchThreadgroups(groupCount, threadsPerThreadgroup: threadsPerGroup)

        encoder.setComputePipelineState(claheMapState)
        encoder.setBuffer(histBuffer, offset: 0, index: 0)
        encoder.setBuffer(mappedLutBuffer, offset: 0, index: 1)
        var mapUniforms = MapUniforms(clipLimit: clipLimit)
        encoder.setBytes(&mapUniforms, length: MemoryLayout<MapUniforms>.stride, index: 2)
        encoder.setBuffer(tilePixelCountBuffer, offset: 0, index: 3)
        encoder.dispatchThreadsCompatible(MTLSize(width: histSize, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 256, height: 1, depth: 1))

        // --- 3. Apply CLAHE to the L channel ---
        //     Create the processed L texture like the source L (inherits .r32Float), maintaining single-channel pipeline.
        guard let claheLTexture = createTexture(like: lTexture, label: "CLAHE Processed L") else {
            print("ERROR: CLAHE - Failed to create CLAHE processed L texture")
            encoder.endEncoding() // CRITICAL: End encoder before returning to prevent Metal assertion failure
            return nil
        }
        var uniforms = ClaheUniforms(
            gridSize: SIMD2<UInt32>(UInt32(gridSize.x), UInt32(gridSize.y)),
            strength: Float(strength)
        )
        encoder.setComputePipelineState(claheApplyState)
        encoder.setTexture(lTexture, index: 0)
        encoder.setTexture(claheLTexture, index: 1)
        encoder.setBuffer(mappedLutBuffer, offset: 0, index: 0)
        encoder.setBytes(&uniforms, length: MemoryLayout<ClaheUniforms>.stride, index: 1)
        let applyThreads = calculateSafeThreadgroupSize(for: claheApplyState, textureWidth: lTexture.width, textureHeight: lTexture.height)
        encoder.dispatchThreadsCompatible(MTLSize(width: lTexture.width, height: lTexture.height, depth: 1), threadsPerThreadgroup: applyThreads)
        
        // 4. Merge Processed L + Original Full-Res A/B -> LAB
        //    Create final LAB texture like input LAB to preserve its pixel format (LAB storage convention used by your shaders).
        guard let finalLabTexture = createTexture(like: labTexture, label: "Final Merged LAB") else {
            print("ERROR: CLAHE - Failed to create final merged LAB texture")
            encoder.endEncoding() // CRITICAL: End encoder before returning to prevent Metal assertion failure
            return nil
        }
        encoder.setComputePipelineState(mergeLabState)
        encoder.setTexture(claheLTexture, index: 0)     // Processed L-only channel
        encoder.setTexture(labTexture, index: 1)        // Original LAB for a* and b*
        encoder.setTexture(finalLabTexture, index: 2)   // New output texture
        let mergeThreads = calculateSafeThreadgroupSize(for: mergeLabState, textureWidth: labTexture.width, textureHeight: labTexture.height)
        encoder.dispatchThreadsCompatible(MTLSize(width: labTexture.width, height: labTexture.height, depth: 1), threadsPerThreadgroup: mergeThreads)

        encoder.endEncoding()
        
        return finalLabTexture // Return the processed LAB texture
    }
    
    // Optimized method: Apply CLAHE directly to L channel texture
    // This eliminates the need for merge/extract operations when L channel is already separated
    nonisolated func applyToLChannel(lChannel: MTLTexture, on commandBuffer: MTLCommandBuffer, clipLimit: Float, strength: Double) -> MTLTexture? {
        if debugLoggingEnabled {
            print("CLAHEPipeline: apply L \(lChannel.width)x\(lChannel.height), clip \(clipLimit), strength \(strength)")
        }
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
            print("ERROR: CLAHE - Failed to create compute command encoder")
            return nil
        }
        
        // Input is already an L channel texture (.r32Float), no extraction needed
        
        // --- CLAHE on full-resolution L channel ---
        let gridSize = SIMD2<Int>(8, 8)
        let histSize = 256 * gridSize.x * gridSize.y
        let tileCount = gridSize.x * gridSize.y
        
        guard let histBuffer = device.makeBuffer(length: MemoryLayout<UInt32>.stride * histSize, options: .storageModePrivate),
              let mappedLutBuffer = device.makeBuffer(length: MemoryLayout<Float>.stride * histSize, options: .storageModePrivate),
              let tilePixelCountBuffer = device.makeBuffer(length: MemoryLayout<UInt32>.stride * tileCount, options: .storageModePrivate) else {
            print("ERROR: CLAHE - Failed to create Metal buffers (histSize: \(histSize), tileCount: \(tileCount))")
            encoder.endEncoding() // CRITICAL: End encoder before returning to prevent Metal assertion failure
            return nil
        }
        
        histBuffer.label = "Histogram Buffer"
        mappedLutBuffer.label = "LUT Buffer"
        tilePixelCountBuffer.label = "Tile Pixel Count Buffer"
        
        // Clear histogram buffer
        encoder.setBuffer(histBuffer, offset: 0, index: 0)
        encoder.setComputePipelineState(clearHistogramState)
        encoder.dispatchThreadsCompatible(MTLSize(width: histSize, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 256, height: 1, depth: 1))
        
        // Build histogram
        encoder.setComputePipelineState(claheHistogramState)
        encoder.setTexture(lChannel, index: 0)
        encoder.setBuffer(histBuffer, offset: 0, index: 0)
        var gridUniforms = GridUniforms(gridSize: SIMD2<UInt32>(UInt32(gridSize.x), UInt32(gridSize.y)))
        encoder.setBytes(&gridUniforms, length: MemoryLayout<GridUniforms>.stride, index: 1)
        encoder.setBuffer(tilePixelCountBuffer, offset: 0, index: 2)
        
        let threadsPerGroup = MTLSize(width: 8, height: 8, depth: 1)
        let groupCount = MTLSize(width: gridSize.x, height: gridSize.y, depth: 1)
        encoder.dispatchThreadgroups(groupCount, threadsPerThreadgroup: threadsPerGroup)
        
        // Generate LUT map
        encoder.setComputePipelineState(claheMapState)
        encoder.setBuffer(histBuffer, offset: 0, index: 0)
        encoder.setBuffer(mappedLutBuffer, offset: 0, index: 1)
        var mapUniforms = MapUniforms(clipLimit: clipLimit)
        encoder.setBytes(&mapUniforms, length: MemoryLayout<MapUniforms>.stride, index: 2)
        encoder.setBuffer(tilePixelCountBuffer, offset: 0, index: 3)
        encoder.dispatchThreadsCompatible(MTLSize(width: histSize, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 256, height: 1, depth: 1))
        
        // Apply CLAHE to the L channel
        // Create output texture matching input format (.r32Float)
        guard let claheLTexture = createTexture(like: lChannel, label: "CLAHE Processed L") else {
            print("ERROR: CLAHE - Failed to create CLAHE processed L texture")
            encoder.endEncoding() // CRITICAL: End encoder before returning to prevent Metal assertion failure
            return nil
        }
        var uniforms = ClaheUniforms(
            gridSize: SIMD2<UInt32>(UInt32(gridSize.x), UInt32(gridSize.y)),
            strength: Float(strength)
        )
        encoder.setComputePipelineState(claheApplyState)
        encoder.setTexture(lChannel, index: 0)
        encoder.setTexture(claheLTexture, index: 1)
        encoder.setBuffer(mappedLutBuffer, offset: 0, index: 0)
        encoder.setBytes(&uniforms, length: MemoryLayout<ClaheUniforms>.stride, index: 1)
        let applyThreads = calculateSafeThreadgroupSize(for: claheApplyState, textureWidth: lChannel.width, textureHeight: lChannel.height)
        encoder.dispatchThreadsCompatible(MTLSize(width: lChannel.width, height: lChannel.height, depth: 1), threadsPerThreadgroup: applyThreads)
        
        encoder.endEncoding()
        
        return claheLTexture // Return the processed L channel texture (.r32Float)
    }
    
    // MARK: - Utility Functions
    
    nonisolated private func calculateSafeThreadgroupSize(for pipelineState: MTLComputePipelineState, textureWidth: Int, textureHeight: Int) -> MTLSize {
        let w = pipelineState.threadExecutionWidth
        let maxThreadsPerGroup = pipelineState.maxTotalThreadsPerThreadgroup
        
        // Handle degenerate textures defensively
        if textureWidth <= 0 || textureHeight <= 0 || maxThreadsPerGroup == 0 || w == 0 {
            return MTLSize(width: 1, height: 1, depth: 1)
        }
        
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
            print("ERROR: CLAHE threadgroup size (\(safeW)x\(safeH) = \(totalThreads)) exceeds max (\(maxThreadsPerGroup))")
            // Return a safer size
            let safestH = min(maxThreadsPerGroup / safeW, 8)
            return MTLSize(width: safeW, height: safestH, depth: 1)
        }
        
        // Ensure non-zero threadgroup dimensions
        return MTLSize(width: max(1, safeW), height: max(1, safeH), depth: 1)
    }
    
    nonisolated private func createTexture(like texture: MTLTexture, pixelFormat: MTLPixelFormat? = nil, label: String = "") -> MTLTexture? {
        // If pixelFormat is provided (e.g., .r32Float for L), use it; otherwise inherit from the source texture.
        // This keeps L intermediates single-channel and final LAB matching the input LAB texture.
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: pixelFormat ?? texture.pixelFormat,
                                                                  width: texture.width,
                                                                  height: texture.height,
                                                                  mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .private // Use private storage to match buffers
        descriptor.resourceOptions = [.storageModePrivate, .hazardTrackingModeUntracked]
        let newTexture = device.makeTexture(descriptor: descriptor)
        if !label.isEmpty {
            newTexture?.label = label
        }
        return newTexture
    }

    nonisolated private func createTexture(width: Int, height: Int, pixelFormat: MTLPixelFormat, label: String = "") -> MTLTexture? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: pixelFormat,
                                                                  width: width,
                                                                  height: height,
                                                                  mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .private // Use private storage to match buffers
        descriptor.resourceOptions = [.storageModePrivate, .hazardTrackingModeUntracked]
        let newTexture = device.makeTexture(descriptor: descriptor)
        if !label.isEmpty {
            newTexture?.label = label
        }
        return newTexture
    }
}

// MARK: - Private Helpers
fileprivate extension MTLComputePipelineState {
    var maxThreads: MTLSize {
        let w = threadExecutionWidth
        // Use conservative height calculation
        let h = min(maxTotalThreadsPerThreadgroup / w, 32)
        return MTLSize(width: w, height: h, depth: 1)
    }
}

fileprivate extension MTLLibrary {
    func makeComputePipelineState(functionName: String) throws -> MTLComputePipelineState {
        guard let function = makeFunction(name: functionName) else {
            fatalError("Could not create function named \(functionName)")
        }
        return try device.makeComputePipelineState(function: function)
    }
}
