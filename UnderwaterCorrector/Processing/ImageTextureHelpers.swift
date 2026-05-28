//
//  ImageTextureHelpers.swift
//  UnderwaterCorrector
//
//  Helper functions for converting between CIImage/UIImage and MTLTexture
//  Matches fastphoto2pdf implementation
//

import UIKit
import Metal
import CoreImage

/// Convert UIImage to MTLTexture (linear sRGB rgba32Float for the Metal LAB pipeline).
nonisolated func texture(from image: UIImage, device: MTLDevice, context: CIContext? = nil) -> MTLTexture? {
    autoreleasepool {
        var imageToLoad = image
        
        if image.scale != 1.0 {
            let renderer = UIGraphicsImageRenderer(size: image.size)
            imageToLoad = renderer.image { _ in image.draw(in: CGRect(origin: .zero, size: image.size)) }
        }
        
        guard let cgImage = imageToLoad.cgImage else {
            return nil
        }
        
        let sRGBImage = convertToSRGB(cgImage: cgImage)
        let ciImage = CIImage(cgImage: sRGBImage)
        let renderContext = context ?? CIContext(mtlDevice: device, options: [
            .workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!
        ])
        return texture(from: ciImage, device: device, context: renderContext, commandBuffer: nil)
    }
}

/// Convert CIImage to MTLTexture
nonisolated func texture(from ciImage: CIImage, device: MTLDevice, context: CIContext, commandBuffer: MTLCommandBuffer? = nil) -> MTLTexture? {
    autoreleasepool {
        let extent = ciImage.extent
        guard !extent.isEmpty && !extent.isInfinite else {
            return nil
        }
        
        // Create texture descriptor
        // Use rgba32Float for high precision to avoid muddy colors and quantization artifacts
        // This is especially important for LAB color space conversions
        let width = Int(extent.width)
        let height = Int(extent.height)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba32Float,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .private
        
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            return nil
        }
        
        // CIImage uses bottom-left origin, Metal textures use top-left origin
        // We need to flip the CIImage vertically before rendering to match Metal's top-left coordinate system
        // This ensures the texture is correctly oriented (top-left matches visual orientation)
        let imageHeight = extent.height
        let flipTransform = CGAffineTransform(scaleX: 1, y: -1).translatedBy(x: 0, y: -imageHeight)
        let flippedImage = ciImage.transformed(by: flipTransform)
        
        // Render to linear float; rgb_to_lab expects linear radiance (no second gamma decode in Metal).
        let colorSpace = CGColorSpace(name: CGColorSpace.linearSRGB)!
        context.render(flippedImage,
                      to: texture,
                      commandBuffer: commandBuffer,
                      bounds: extent,
                      colorSpace: colorSpace)
        
        return texture
    }
}

/// Convert MTLTexture to UIImage
nonisolated func image(from texture: MTLTexture, context: CIContext) -> UIImage? {
    autoreleasepool {
        // Create CIImage from texture with proper color space
        // The Metal pipeline outputs Linear sRGB (float), so we must interpret it as such
        let linearColorSpace = CGColorSpace(name: CGColorSpace.linearSRGB)!
        let options: [CIImageOption: Any] = [.colorSpace: linearColorSpace]
        guard var ciImage = CIImage(mtlTexture: texture, options: options) else {
            print("ImageTextureHelpers: Failed to create CIImage from MTLTexture")
            return nil
        }
        
        // Coordinate system handling:
        // - CIImage uses bottom-left origin
        // - Metal textures use top-left origin  
        // - UIImage uses top-left origin
        // 
        // We flipped the CIImage before rendering to texture (to convert bottom-left to top-left),
        // so the texture is correctly oriented in Metal's top-left coordinate system
        //
        // CIImage(mtlTexture:) assumes the texture is in CIImage's coordinate system (bottom-left)
        // So it interprets our correctly-oriented top-left texture as upside-down
        //
        // Solution: Flip the CIImage vertically to convert from incorrectly-interpreted bottom-left back to top-left
        // This corrects the coordinate system mismatch
        let height = ciImage.extent.height
        let transform = CGAffineTransform(scaleX: 1, y: -1).translatedBy(x: 0, y: -height)
        ciImage = ciImage.transformed(by: transform)
        
        // Create CGImage with explicit sRGB color space for display (UIImage)
        let sRGBColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let cgImage = context.createCGImage(ciImage, from: ciImage.extent, format: .RGBA8, colorSpace: sRGBColorSpace) else {
            print("ImageTextureHelpers: Failed to create CGImage from CIImage")
            return nil
        }
        
        return UIImage(cgImage: cgImage)
    }
}

/// Convert CGImage to sRGB color space (matches fastphoto2pdf)
/// Always convert to ensure consistent alpha channel handling for DSLR images
/// Even if the color space is sRGB, DSLR images may have different alpha configurations
nonisolated func convertToSRGB(cgImage: CGImage) -> CGImage {
    // Create sRGB color space
    let sRGBColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    
    // Determine alpha handling based on original image
    let originalAlphaInfo = cgImage.alphaInfo
    let hasAlpha = originalAlphaInfo != .none &&
                  originalAlphaInfo != .noneSkipFirst &&
                  originalAlphaInfo != .noneSkipLast
    
    // Use consistent alpha format for all images to ensure proper Metal texture compatibility
    let bitmapInfo: CGBitmapInfo
    if hasAlpha {
        // For images with alpha, use premultiplied last (most compatible with Metal)
        bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
    } else {
        // For images without alpha, add alpha channel for consistent processing
        bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
    }
    
    // Create context with sRGB color space
    guard let context = CGContext(
        data: nil,
        width: cgImage.width,
        height: cgImage.height,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: sRGBColorSpace,
        bitmapInfo: bitmapInfo.rawValue
    ) else {
        // If conversion fails, return original
        return cgImage
    }
    
    // Set high quality interpolation for color conversion
    context.interpolationQuality = .high
    
    // Draw image into sRGB context (this performs the color space conversion)
    context.draw(cgImage, in: CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height))
    
    // Get the converted image
    guard let convertedImage = context.makeImage() else {
        // If conversion fails, return original
        return cgImage
    }
    
    return convertedImage
}

