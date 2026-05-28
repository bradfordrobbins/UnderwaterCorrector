//
//  UnderwaterDehazeFilter.swift
//  UnderwaterCorrector
//
//  CIFilter wrapper around shared underwater dehaze CIKernel.
//

@preconcurrency import CoreImage

class UnderwaterDehazeFilter: CIFilter, @unchecked Sendable {
    nonisolated override init() {
        super.init()
    }
    
    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }
    
    nonisolated(unsafe) private static var kernel: CIKernel? = {
        let compiled = CIKernel(source: UnderwaterDehazeKernelSource.ciKernel)
        if compiled == nil {
            print("UnderwaterDehazeFilter: CIKernel compile failed")
        }
        return compiled
    }()
    
    @objc dynamic var inputImage: CIImage?
    @objc dynamic var inputIntensity: CGFloat = 0.5
    
    override var outputImage: CIImage? {
        guard let inputImage = inputImage, inputIntensity > 0.01 else {
            return inputImage
        }
        
        if let kernel = Self.kernel,
           let output = kernel.apply(
               extent: inputImage.extent,
               roiCallback: { _, rect in rect },
               arguments: [inputImage, inputIntensity]
           ),
           !output.extent.isEmpty,
           !output.extent.isInfinite {
            return output
        }
        
        return UnderwaterDehazePipeline(device: MTLCreateSystemDefaultDevice()!, ciContext: CIContext(), library: nil)?
            .apply(to: inputImage, intensity: inputIntensity)
    }
}
