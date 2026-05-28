//
//  ExposureFusionPipeline.swift
//  UnderwaterCorrector
//
//  Direct Metal-based exposure fusion pipeline using Laplacian pyramid blending
//  Matches fastphoto2pdf approach for proper HDR-style exposure fusion
//

import Metal
import MetalKit
import MetalPerformanceShaders

// Thread-safe class - can be used from any thread
class ExposureFusionPipeline {
    let device: MTLDevice
    let library: MTLLibrary
    
    // Pipeline states for all kernels
    nonisolated(unsafe) private var virtualExposuresState: MTLComputePipelineState?
    nonisolated(unsafe) private var weightMapState: MTLComputePipelineState?
    nonisolated(unsafe) private var normalizeWeightsState: MTLComputePipelineState?
    nonisolated(unsafe) private var gaussianDownsampleState: MTLComputePipelineState?
    nonisolated(unsafe) private var upsampleState: MTLComputePipelineState?
    nonisolated(unsafe) private var laplacianPyramidState: MTLComputePipelineState?
    nonisolated(unsafe) private var fusePyramidState: MTLComputePipelineState?
    nonisolated(unsafe) private var collapsePyramidState: MTLComputePipelineState?
    nonisolated(unsafe) private var finalLabMergeAndAdjustState: MTLComputePipelineState?
    
    // Parameters - using Preset 1 defaults from fastphoto2pdf
    // Marked nonisolated(unsafe) as these are set before processing begins
    nonisolated(unsafe) var darkGamma: Float = 4.0
    nonisolated(unsafe) var brightGamma: Float = 0.18
    nonisolated(unsafe) var wellExposedSigma: Float = 0.4
    nonisolated(unsafe) var contrastWeight: Float = 0.5
    nonisolated(unsafe) var chromaWeight: Float = 1.5
    nonisolated(unsafe) var saturationAmount: Float = 0.8
    nonisolated(unsafe) var brightnessAmount: Float = 1.35
    nonisolated(unsafe) var debugLoggingEnabled: Bool = false
    
    init?(device: MTLDevice, library: MTLLibrary) {
        self.device = device
        self.library = library
        
        do {
            // Initialize all pipeline states
            if let virtualExposuresFunc = library.makeFunction(name: "createVirtualExposuresKernel") {
                self.virtualExposuresState = try device.makeComputePipelineState(function: virtualExposuresFunc)
            }
            
            if let weightMapFunc = library.makeFunction(name: "calculateWeightMapKernel") {
                self.weightMapState = try device.makeComputePipelineState(function: weightMapFunc)
            }
            
            if let normalizeFunc = library.makeFunction(name: "normalizeWeightMapsKernel") {
                self.normalizeWeightsState = try device.makeComputePipelineState(function: normalizeFunc)
            }
            
            if let gaussianDownsampleFunc = library.makeFunction(name: "gaussianDownsampleKernel") {
                self.gaussianDownsampleState = try device.makeComputePipelineState(function: gaussianDownsampleFunc)
            }
            
            if let upsampleFunc = library.makeFunction(name: "upsampleKernel") {
                self.upsampleState = try device.makeComputePipelineState(function: upsampleFunc)
            }
            
            if let laplacianPyramidFunc = library.makeFunction(name: "buildLaplacianPyramidKernel") {
                self.laplacianPyramidState = try device.makeComputePipelineState(function: laplacianPyramidFunc)
            }
            
            if let fusePyramidFunc = library.makeFunction(name: "fusePyramidLevelKernel") {
                self.fusePyramidState = try device.makeComputePipelineState(function: fusePyramidFunc)
            }
            
            if let collapsePyramidFunc = library.makeFunction(name: "collapsePyramidLevelKernel") {
                self.collapsePyramidState = try device.makeComputePipelineState(function: collapsePyramidFunc)
            }
            
            if let finalLabMergeFunc = library.makeFunction(name: "finalLabMergeAndAdjust") {
                self.finalLabMergeAndAdjustState = try device.makeComputePipelineState(function: finalLabMergeFunc)
            }
            
            // Validate that all required states were created
            guard virtualExposuresState != nil,
                  weightMapState != nil,
                  normalizeWeightsState != nil,
                  gaussianDownsampleState != nil,
                  upsampleState != nil,
                  laplacianPyramidState != nil,
                  fusePyramidState != nil,
                  collapsePyramidState != nil else {
                print("ExposureFusionPipeline: Failed to create all required pipeline states")
                return nil
            }
            
            // Final LAB merge state is optional (for backward compatibility)
            if finalLabMergeAndAdjustState == nil {
                print("ExposureFusionPipeline: Warning - finalLabMergeAndAdjust kernel not found")
            }
        } catch {
            print("ExposureFusionPipeline: Failed to create pipeline states: \(error)")
            return nil
        }
    }
    
    // Calculate number of pyramid levels needed
    nonisolated private func calculatePyramidLevels(width: Int, height: Int) -> Int {
        var levels = 0
        var w = width
        var h = height
        while (w >= 4 && h >= 4) {
            levels += 1
            w /= 2
            h /= 2
        }
        let cappedLevels = min(levels, 6) // Cap to keep GPU workload bounded
        return max(cappedLevels, 1) // At least 1 level
    }
    
    // Create texture descriptor helper
    nonisolated private func createTextureDescriptor(width: Int, height: Int, pixelFormat: MTLPixelFormat = .r32Float) -> MTLTextureDescriptor {
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat,
            width: width,
            height: height,
            mipmapped: false
        )
        desc.usage = [.shaderRead, .shaderWrite]
        desc.storageMode = .private
        return desc
    }

    // Helper: create texture matching an existing texture
    nonisolated private func makeTextureLike(_ texture: MTLTexture, label: String) -> MTLTexture? {
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: texture.pixelFormat,
            width: texture.width,
            height: texture.height,
            mipmapped: false
        )
        desc.usage = [.shaderRead, .shaderWrite]
        desc.storageMode = .private
        let newTexture = device.makeTexture(descriptor: desc)
        newTexture?.label = label
        return newTexture
    }
    
    // Calculate safe threadgroup size
    nonisolated private func calculateThreadgroupSize(for pipelineState: MTLComputePipelineState, width: Int, height: Int) -> MTLSize {
        return calculateCompatibleThreadgroupSize(for: pipelineState, textureWidth: width, textureHeight: height)
    }
    
    // Main apply method - works with LAB textures
    nonisolated func apply(
        to lTexture: MTLTexture,
        aChannel: MTLTexture,
        bChannel: MTLTexture,
        on commandBuffer: MTLCommandBuffer
    ) -> MTLTexture? {
        
        // FIX: Chroma Denoise (Aggressive blur on A/B to kill red noise)
        // Human eye is insensitive to chroma detail. Blurring A/B removes speckle noise without losing image sharpness (which is in L).
        // We create local variables because we need to pass them as mutable references to MPS
        var aTex = aChannel
        var bTex = bChannel
        
        // Use MPS Gaussian Blur. Sigma=2.0 is strong enough to kill noise but keeps color boundaries reasonably distinct.
        // Avoid in-place encoding; some devices can hang on in-place single-channel textures.
        let blur = MPSImageGaussianBlur(device: device, sigma: 2.8)
        if let blurredA = makeTextureLike(aTex, label: "Blurred A") {
            blur.encode(commandBuffer: commandBuffer, sourceTexture: aTex, destinationTexture: blurredA)
            aTex = blurredA
        } else {
            print("ExposureFusionPipeline: Failed to allocate blurred A texture, skipping chroma blur")
        }
        if let blurredB = makeTextureLike(bTex, label: "Blurred B") {
            blur.encode(commandBuffer: commandBuffer, sourceTexture: bTex, destinationTexture: blurredB)
            bTex = blurredB
        } else {
            print("ExposureFusionPipeline: Failed to allocate blurred B texture, skipping chroma blur")
        }
        
        let width = lTexture.width
        let height = lTexture.height
        let levels = calculatePyramidLevels(width: width, height: height)
        if debugLoggingEnabled {
            print("ExposureFusionPipeline: apply \(width)x\(height), levels \(levels)")
        }
        
        // Step 1: Create virtual exposures (dark, normal, bright)
        if debugLoggingEnabled {
            print("ExposureFusionPipeline: create virtual exposures")
        }
        guard let exposures = createAllVirtualExposures(inputTexture: lTexture, on: commandBuffer) else {
            return nil
        }
        let darkTexture = exposures.dark
        let normalTexture = exposures.normal
        let brightTexture = exposures.bright
        
        // Step 2: Calculate weight maps for each exposure
        if debugLoggingEnabled {
            print("ExposureFusionPipeline: calculate weight maps")
        }
        // IMPORTANT: Pass the ORIGINAL L texture so we can calculate weights based on original luminance
        guard let darkWeight = calculateWeightMap(
            exposureTexture: darkTexture,
            originalLTexture: lTexture,
            exposureType: .dark,
            on: commandBuffer
        ),
        let normalWeight = calculateWeightMap(
            exposureTexture: normalTexture,
            originalLTexture: lTexture,
            exposureType: .normal,
            on: commandBuffer
        ),
        let brightWeight = calculateWeightMap(
            exposureTexture: brightTexture,
            originalLTexture: lTexture,
            exposureType: .bright,
            on: commandBuffer
        ) else {
            return nil
        }
        
        // Step 3: Normalize weight maps
        if debugLoggingEnabled {
            print("ExposureFusionPipeline: normalize weight maps")
        }
        guard let (darkWeightNorm, normalWeightNorm, brightWeightNorm) = normalizeWeightMaps(
            dark: darkWeight,
            normal: normalWeight,
            bright: brightWeight,
            on: commandBuffer
        ) else {
            return nil
        }
        
        // Step 4: Build Gaussian pyramids for weight maps
        if debugLoggingEnabled {
            print("ExposureFusionPipeline: build gaussian pyramids")
        }
        let darkWeightPyramid = buildGaussianPyramid(texture: darkWeightNorm, levels: levels, on: commandBuffer)
        let normalWeightPyramid = buildGaussianPyramid(texture: normalWeightNorm, levels: levels, on: commandBuffer)
        let brightWeightPyramid = buildGaussianPyramid(texture: brightWeightNorm, levels: levels, on: commandBuffer)
        
        guard darkWeightPyramid.count == levels,
              normalWeightPyramid.count == levels,
              brightWeightPyramid.count == levels else {
            return nil
        }
        
        // Step 5: Build Laplacian pyramids for exposures
        if debugLoggingEnabled {
            print("ExposureFusionPipeline: build laplacian pyramids")
        }
        let darkLaplacianPyramid = buildLaplacianPyramid(texture: darkTexture, levels: levels, on: commandBuffer)
        let normalLaplacianPyramid = buildLaplacianPyramid(texture: normalTexture, levels: levels, on: commandBuffer)
        let brightLaplacianPyramid = buildLaplacianPyramid(texture: brightTexture, levels: levels, on: commandBuffer)
        
        guard darkLaplacianPyramid.count == levels,
              normalLaplacianPyramid.count == levels,
              brightLaplacianPyramid.count == levels else {
            return nil
        }
        
        // Step 6: Fuse pyramids at each level
        if debugLoggingEnabled {
            print("ExposureFusionPipeline: fuse pyramids")
        }
        var fusedPyramid: [MTLTexture] = []
        for level in 0..<levels {
            guard let fusedLevel = fusePyramidLevel(
                darkLaplacian: darkLaplacianPyramid[level],
                normalLaplacian: normalLaplacianPyramid[level],
                brightLaplacian: brightLaplacianPyramid[level],
                darkWeight: darkWeightPyramid[level],
                normalWeight: normalWeightPyramid[level],
                brightWeight: brightWeightPyramid[level],
                on: commandBuffer
            ) else {
                return nil
            }
            fusedPyramid.append(fusedLevel)
        }
        
        // Step 7: Collapse pyramid to reconstruct final image
        if debugLoggingEnabled {
            print("ExposureFusionPipeline: collapse pyramid")
        }
        guard let result = collapsePyramid(pyramid: fusedPyramid, on: commandBuffer) else {
            return nil
        }
        
        return result
    }
    
    // Create all three virtual exposures
    nonisolated private func createAllVirtualExposures(
        inputTexture: MTLTexture,
        on commandBuffer: MTLCommandBuffer
    ) -> (dark: MTLTexture, normal: MTLTexture, bright: MTLTexture)? {
        guard let state = virtualExposuresState,
              let encoder = commandBuffer.makeComputeCommandEncoder() else {
            return nil
        }
        
        let desc = createTextureDescriptor(width: inputTexture.width, height: inputTexture.height)
        guard let darkTexture = device.makeTexture(descriptor: desc),
              let normalTexture = device.makeTexture(descriptor: desc),
              let brightTexture = device.makeTexture(descriptor: desc) else {
            encoder.endEncoding()
            return nil
        }
        
        encoder.setComputePipelineState(state)
        encoder.setTexture(inputTexture, index: 0)
        encoder.setTexture(darkTexture, index: 1)
        encoder.setTexture(normalTexture, index: 2)
        encoder.setTexture(brightTexture, index: 3)
        
        var dGamma = darkGamma
        var bGamma = brightGamma
        encoder.setBytes(&dGamma, length: MemoryLayout<Float>.size, index: 0)
        encoder.setBytes(&bGamma, length: MemoryLayout<Float>.size, index: 1)
        
        let threadsPerGrid = MTLSize(width: inputTexture.width, height: inputTexture.height, depth: 1)
        let threadsPerGroup = calculateThreadgroupSize(for: state, width: inputTexture.width, height: inputTexture.height)
        encoder.dispatchThreadsCompatible(threadsPerGrid, threadsPerThreadgroup: threadsPerGroup)
        encoder.endEncoding()
        
        return (darkTexture, normalTexture, brightTexture)
    }
    
    // Exposure type for weight calculation
    private enum ExposureType {
        case dark   // Favor where original is bright (highlights)
        case normal // Favor where original is middle gray
        case bright // Favor where original is dark (shadows)
    }
    
    // Calculate weight map for an exposure
    nonisolated private func calculateWeightMap(
        exposureTexture: MTLTexture,
        originalLTexture: MTLTexture,
        exposureType: ExposureType,
        on commandBuffer: MTLCommandBuffer
    ) -> MTLTexture? {
        guard let weightMapState = weightMapState,
              let encoder = commandBuffer.makeComputeCommandEncoder() else {
            return nil
        }
        
        let weightDesc = createTextureDescriptor(width: exposureTexture.width, height: exposureTexture.height)
        guard let weightTexture = device.makeTexture(descriptor: weightDesc) else {
            encoder.endEncoding()
            return nil
        }
        
        encoder.setComputePipelineState(weightMapState)
        encoder.setTexture(originalLTexture, index: 0)
        encoder.setTexture(weightTexture, index: 1)
        
        var sigma = wellExposedSigma
        var exposureTypeInt: Int32
        switch exposureType {
        case .dark: exposureTypeInt = 0
        case .normal: exposureTypeInt = 1
        case .bright: exposureTypeInt = 2
        }
        encoder.setBytes(&sigma, length: MemoryLayout<Float>.size, index: 0)
        encoder.setBytes(&exposureTypeInt, length: MemoryLayout<Int32>.size, index: 1)
        
        let threadsPerGrid = MTLSize(width: exposureTexture.width, height: exposureTexture.height, depth: 1)
        let weightThreadsPerGroup = calculateThreadgroupSize(for: weightMapState, width: exposureTexture.width, height: exposureTexture.height)
        encoder.dispatchThreadsCompatible(threadsPerGrid, threadsPerThreadgroup: weightThreadsPerGroup)
        encoder.endEncoding()
        
        return weightTexture
    }
    
    // Normalize weight maps
    nonisolated private func normalizeWeightMaps(
        dark: MTLTexture,
        normal: MTLTexture,
        bright: MTLTexture,
        on commandBuffer: MTLCommandBuffer
    ) -> (MTLTexture, MTLTexture, MTLTexture)? {
        guard let state = normalizeWeightsState,
              let encoder = commandBuffer.makeComputeCommandEncoder() else {
            return nil
        }
        
        let desc = createTextureDescriptor(width: dark.width, height: dark.height)
        guard let darkNorm = device.makeTexture(descriptor: desc),
              let normalNorm = device.makeTexture(descriptor: desc),
              let brightNorm = device.makeTexture(descriptor: desc) else {
            encoder.endEncoding()
            return nil
        }
        
        encoder.setComputePipelineState(state)
        encoder.setTexture(dark, index: 0)
        encoder.setTexture(normal, index: 1)
        encoder.setTexture(bright, index: 2)
        encoder.setTexture(darkNorm, index: 3)
        encoder.setTexture(normalNorm, index: 4)
        encoder.setTexture(brightNorm, index: 5)
        
        let threadsPerGrid = MTLSize(width: dark.width, height: dark.height, depth: 1)
        let threadsPerGroup = calculateThreadgroupSize(for: state, width: dark.width, height: dark.height)
        encoder.dispatchThreadsCompatible(threadsPerGrid, threadsPerThreadgroup: threadsPerGroup)
        encoder.endEncoding()
        
        return (darkNorm, normalNorm, brightNorm)
    }
    
    // Build Gaussian pyramid
    nonisolated private func buildGaussianPyramid(texture: MTLTexture, levels: Int, on commandBuffer: MTLCommandBuffer) -> [MTLTexture] {
        var pyramid: [MTLTexture] = [texture]
        guard let state = gaussianDownsampleState else {
            return pyramid
        }
        
        var currentTexture = texture
        for _ in 1..<levels {
            let nextWidth = max(currentTexture.width / 2, 1)
            let nextHeight = max(currentTexture.height / 2, 1)
            
            let desc = createTextureDescriptor(width: nextWidth, height: nextHeight)
            guard let nextTexture = device.makeTexture(descriptor: desc),
                  let encoder = commandBuffer.makeComputeCommandEncoder() else {
                break
            }
            
            encoder.setComputePipelineState(state)
            encoder.setTexture(currentTexture, index: 0)
            encoder.setTexture(nextTexture, index: 1)
            
            let threadsPerGrid = MTLSize(width: nextWidth, height: nextHeight, depth: 1)
            let threadsPerGroup = calculateThreadgroupSize(for: state, width: nextWidth, height: nextHeight)
            encoder.dispatchThreadsCompatible(threadsPerGrid, threadsPerThreadgroup: threadsPerGroup)
            encoder.endEncoding()
            
            pyramid.append(nextTexture)
            currentTexture = nextTexture
        }
        
        return pyramid
    }
    
    // Build Laplacian pyramid
    nonisolated private func buildLaplacianPyramid(texture: MTLTexture, levels: Int, on commandBuffer: MTLCommandBuffer) -> [MTLTexture] {
        guard let upsampleState = upsampleState,
              let laplacianPyramidState = laplacianPyramidState else {
            return []
        }
        
        let gaussianPyramid = buildGaussianPyramid(texture: texture, levels: levels, on: commandBuffer)
        guard gaussianPyramid.count == levels else {
            return []
        }
        
        var laplacianPyramid: [MTLTexture] = []
        
        for level in 0..<levels {
            if level == levels - 1 {
                laplacianPyramid.append(gaussianPyramid[level])
            } else {
                let nextLevel = gaussianPyramid[level + 1]
                let currentWidth = gaussianPyramid[level].width
                let currentHeight = gaussianPyramid[level].height
                
                let upsampledDesc = createTextureDescriptor(width: currentWidth, height: currentHeight)
                guard let upsampledTexture = device.makeTexture(descriptor: upsampledDesc),
                      let encoder1 = commandBuffer.makeComputeCommandEncoder() else {
                    return []
                }
                
                encoder1.setComputePipelineState(upsampleState)
                encoder1.setTexture(nextLevel, index: 0)
                encoder1.setTexture(upsampledTexture, index: 1)
                let threadsPerGrid = MTLSize(width: currentWidth, height: currentHeight, depth: 1)
                let threadsPerGroup = calculateThreadgroupSize(for: upsampleState, width: currentWidth, height: currentHeight)
                encoder1.dispatchThreadsCompatible(threadsPerGrid, threadsPerThreadgroup: threadsPerGroup)
                encoder1.endEncoding()
                
                let laplacianDesc = createTextureDescriptor(width: currentWidth, height: currentHeight)
                guard let laplacianTexture = device.makeTexture(descriptor: laplacianDesc),
                      let encoder2 = commandBuffer.makeComputeCommandEncoder() else {
                    return []
                }
                
                encoder2.setComputePipelineState(laplacianPyramidState)
                encoder2.setTexture(gaussianPyramid[level], index: 0)
                encoder2.setTexture(upsampledTexture, index: 1)
                encoder2.setTexture(laplacianTexture, index: 2)
                let laplacianThreadsPerGroup = calculateThreadgroupSize(for: laplacianPyramidState, width: currentWidth, height: currentHeight)
                encoder2.dispatchThreadsCompatible(threadsPerGrid, threadsPerThreadgroup: laplacianThreadsPerGroup)
                encoder2.endEncoding()
                
                laplacianPyramid.append(laplacianTexture)
            }
        }
        
        return laplacianPyramid
    }
    
    // Fuse pyramid level
    nonisolated private func fusePyramidLevel(
        darkLaplacian: MTLTexture,
        normalLaplacian: MTLTexture,
        brightLaplacian: MTLTexture,
        darkWeight: MTLTexture,
        normalWeight: MTLTexture,
        brightWeight: MTLTexture,
        on commandBuffer: MTLCommandBuffer
    ) -> MTLTexture? {
        guard let state = fusePyramidState,
              let encoder = commandBuffer.makeComputeCommandEncoder() else {
            return nil
        }
        
        let desc = createTextureDescriptor(width: darkLaplacian.width, height: darkLaplacian.height)
        guard let fusedTexture = device.makeTexture(descriptor: desc) else {
            encoder.endEncoding()
            return nil
        }
        
        encoder.setComputePipelineState(state)
        encoder.setTexture(darkLaplacian, index: 0)
        encoder.setTexture(normalLaplacian, index: 1)
        encoder.setTexture(brightLaplacian, index: 2)
        encoder.setTexture(darkWeight, index: 3)
        encoder.setTexture(normalWeight, index: 4)
        encoder.setTexture(brightWeight, index: 5)
        encoder.setTexture(fusedTexture, index: 6)
        
        let threadsPerGrid = MTLSize(width: darkLaplacian.width, height: darkLaplacian.height, depth: 1)
        let threadsPerGroup = calculateThreadgroupSize(for: state, width: darkLaplacian.width, height: darkLaplacian.height)
        encoder.dispatchThreadsCompatible(threadsPerGrid, threadsPerThreadgroup: threadsPerGroup)
        encoder.endEncoding()
        
        return fusedTexture
    }
    
    // Collapse pyramid to reconstruct final image
    nonisolated private func collapsePyramid(pyramid: [MTLTexture], on commandBuffer: MTLCommandBuffer) -> MTLTexture? {
        guard let upsampleState = upsampleState,
              let collapseState = collapsePyramidState,
              pyramid.count > 0 else {
            return nil
        }
        
        var reconstructed = pyramid[pyramid.count - 1]
        
        for level in (0..<pyramid.count - 1).reversed() {
            let nextLevel = pyramid[level]
            let nextWidth = nextLevel.width
            let nextHeight = nextLevel.height
            
            let upsampledDesc = createTextureDescriptor(width: nextWidth, height: nextHeight)
            guard let upsampledTexture = device.makeTexture(descriptor: upsampledDesc),
                  let encoder1 = commandBuffer.makeComputeCommandEncoder() else {
                return nil
            }
            
            encoder1.setComputePipelineState(upsampleState)
            encoder1.setTexture(reconstructed, index: 0)
            encoder1.setTexture(upsampledTexture, index: 1)
            let threadsPerGrid = MTLSize(width: nextWidth, height: nextHeight, depth: 1)
            let threadsPerGroup = calculateThreadgroupSize(for: upsampleState, width: nextWidth, height: nextHeight)
            encoder1.dispatchThreadsCompatible(threadsPerGrid, threadsPerThreadgroup: threadsPerGroup)
            encoder1.endEncoding()
            
            let collapseDesc = createTextureDescriptor(width: nextWidth, height: nextHeight)
            guard let collapsedTexture = device.makeTexture(descriptor: collapseDesc),
                  let encoder2 = commandBuffer.makeComputeCommandEncoder() else {
                return nil
            }
            
            encoder2.setComputePipelineState(collapseState)
            encoder2.setTexture(nextLevel, index: 0)
            encoder2.setTexture(upsampledTexture, index: 1)
            encoder2.setTexture(collapsedTexture, index: 2)
            let collapseThreadsPerGroup = calculateThreadgroupSize(for: collapseState, width: nextWidth, height: nextHeight)
            encoder2.dispatchThreadsCompatible(threadsPerGrid, threadsPerThreadgroup: collapseThreadsPerGroup)
            encoder2.endEncoding()
            
            reconstructed = collapsedTexture
        }
        
        return reconstructed
    }
    
    // Final LAB merge and adjust (Kernel 11) - Single-pass merge with saturation & brightness
    nonisolated func finalLabMergeAndAdjust(
        processedLChannel: MTLTexture,
        aChannel: MTLTexture,
        bChannel: MTLTexture,
        on commandBuffer: MTLCommandBuffer
    ) -> MTLTexture? {
        guard let state = finalLabMergeAndAdjustState,
              let encoder = commandBuffer.makeComputeCommandEncoder() else {
            return nil
        }
        
        let desc = createTextureDescriptor(
            width: processedLChannel.width,
            height: processedLChannel.height,
            pixelFormat: .rgba32Float
        )
        guard let outputLabTexture = device.makeTexture(descriptor: desc) else {
            encoder.endEncoding()
            return nil
        }
        
        encoder.setComputePipelineState(state)
        encoder.setTexture(processedLChannel, index: 0)
        encoder.setTexture(aChannel, index: 1)
        encoder.setTexture(bChannel, index: 2)
        encoder.setTexture(outputLabTexture, index: 3)
        
        struct MergeUniforms {
            var saturationAmount: Float
            var brightnessAmount: Float
            var contrastWeight: Float
            var chromaWeight: Float
        }
        
        var uniforms = MergeUniforms(
            saturationAmount: saturationAmount,
            brightnessAmount: brightnessAmount,
            contrastWeight: contrastWeight,
            chromaWeight: chromaWeight
        )
        
        encoder.setBytes(&uniforms, length: MemoryLayout<MergeUniforms>.size, index: 0)
        
        let threadsPerGrid = MTLSize(
            width: processedLChannel.width,
            height: processedLChannel.height,
            depth: 1
        )
        let threadsPerGroup = calculateThreadgroupSize(
            for: state,
            width: processedLChannel.width,
            height: processedLChannel.height
        )
        encoder.dispatchThreadsCompatible(threadsPerGrid, threadsPerThreadgroup: threadsPerGroup)
        encoder.endEncoding()
        
        return outputLabTexture
    }
}
