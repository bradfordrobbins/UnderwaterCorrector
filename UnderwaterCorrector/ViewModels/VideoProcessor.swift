//
//  VideoProcessor.swift
//  UnderwaterCorrector
//
//  Processes video frames and exports corrected video
//

import Foundation
import AVFoundation
import CoreImage
import Photos
import UIKit
import Combine

@MainActor
class VideoProcessor: ObservableObject {
    @Published var progress: Double = 0.0
    @Published var statusMessage: String = ""
    @Published var isProcessing: Bool = false
    
    nonisolated private let filterProcessor = FilterProcessor.shared
    nonisolated private let context: CIContext
    
    // Export safeguards
    nonisolated private let frameProcessingTimeoutSeconds: TimeInterval = 12
    private let exportMaxDimensionPhone: CGFloat = 1920
    private let exportMaxDimensionPad: CGFloat = 2048
    /// Seconds between Vision subject-mask keyframes during export (matches editor preview).
    nonisolated private let maskKeyframeInterval: Double = 0.5
    
    init() {
        // Create CIContext with automatic color space handling
        // This allows Core Image to handle color space conversions automatically
        // Don't force sRGB - let it use the native color space of the pixel buffer
        self.context = CIContext()
    }
    
    func processVideo(
        asset: MediaAsset,
        parameters: FilterParameters,
        options: FilterOptions = .default,
        onProgress: @escaping (Double, String) -> Void
    ) async throws -> URL {
        isProcessing = true
        defer { isProcessing = false }
        
        // Request AVAsset (Photos library or local file)
        onProgress(0.05, "Loading video...")
        guard let avAsset = await asset.loadAVAsset(deliveryMode: .highQualityFormat, timeoutSeconds: 30) else {
            print("VideoProcessor: ERROR - Failed to load AVAsset")
            throw VideoProcessorError.assetLoadFailed
        }
        
        // Load video track properties (iOS 16+ async API)
        onProgress(0.10, "Analyzing video...")
        let videoTracks = try await avAsset.loadTracks(withMediaType: .video)
        guard let videoTrack = videoTracks.first else {
            throw VideoProcessorError.noVideoTrack
        }
        
        let naturalSize = try await videoTrack.load(.naturalSize)
        let videoSize = cappedExportSize(for: naturalSize)
        let frameRate = Double(try await videoTrack.load(.nominalFrameRate))
        let effectiveFrameRate = frameRate > 0 ? frameRate : 30.0
        
        // Create output URL
        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("mp4")
        
        // Remove existing file if present
        try? FileManager.default.removeItem(at: outputURL)
        
        // Setup video writer
        onProgress(0.15, "Preparing video writer...")
        guard let writerSetup = try? await setupVideoWriter(
            outputURL: outputURL,
            videoSize: videoSize,
            frameRate: effectiveFrameRate
        ) else {
            print("VideoProcessor: ERROR - Failed to setup video writer")
            throw VideoProcessorError.writerSetupFailed
        }
        let writer = writerSetup.writer
        let adaptor = writerSetup.adaptor
        
        // Process frames (progress will go from 0.20 to 0.90)
        do {
            try await processFrames(
                asset: avAsset,
                writer: writer,
                adaptor: adaptor,
                parameters: parameters,
                outputSize: videoSize,
                options: options,
                onProgress: { frameProgress, message in
                    // Scale frame progress from 0.20 to 0.90 (20% to 90%)
                    let scaledProgress = 0.20 + (frameProgress * 0.70)
                    onProgress(scaledProgress, message)
                }
            )
        } catch {
            print("VideoProcessor: ERROR during frame processing: \(error)")
            throw error
        }
        
        // Finalize - use async finishWriting(completionHandler:) for iOS 16+
        onProgress(0.95, "Finalizing video...")
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            writer.finishWriting {
                continuation.resume()
            }
        }
        
        guard writer.status == AVAssetWriter.Status.completed else {
            throw VideoProcessorError.exportFailed
        }
        
        return outputURL
    }
    
    nonisolated private func setupVideoWriter(
        outputURL: URL,
        videoSize: CGSize,
        frameRate: Double
    ) async throws -> (writer: AVAssetWriter, adaptor: AVAssetWriterInputPixelBufferAdaptor) {
        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        
        // Video input
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: videoSize.width,
            AVVideoHeightKey: videoSize.height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 10_000_000,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
            ]
        ]
        
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = false
        
        if writer.canAdd(videoInput) {
            writer.add(videoInput)
        }
        
        // Pixel buffer adaptor for processed frames
        let sourceAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(videoSize.width),
            kCVPixelBufferHeightKey as String: Int(videoSize.height),
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: sourceAttributes
        )
        
        // Audio input (if available)
        let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: nil)
        audioInput.expectsMediaDataInRealTime = false
        
        if writer.canAdd(audioInput) {
            writer.add(audioInput)
        }
        
        guard writer.startWriting() else {
            throw VideoProcessorError.writerSetupFailed
        }
        
        return (writer, adaptor)
    }
    
    nonisolated private func processFrames(
        asset: AVAsset,
        writer: AVAssetWriter,
        adaptor: AVAssetWriterInputPixelBufferAdaptor,
        parameters: FilterParameters,
        outputSize: CGSize,
        options: FilterOptions,
        onProgress: @escaping (Double, String) -> Void
    ) async throws {
        // Load tracks (iOS 16+ async API)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        guard let videoTrack = videoTracks.first else {
            throw VideoProcessorError.noVideoTrack
        }
        
        let reader = try AVAssetReader(asset: asset)
        
        // Video reader output
        let videoOutput = AVAssetReaderTrackOutput(
            track: videoTrack,
            outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
            ]
        )
        videoOutput.alwaysCopiesSampleData = false
        
        if reader.canAdd(videoOutput) {
            reader.add(videoOutput)
        }
        
        // Audio reader output (if available)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        if let audioTrack = audioTracks.first {
            let audioOutput = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: nil)
            if reader.canAdd(audioOutput) {
                reader.add(audioOutput)
            }
        }
        
        guard reader.startReading() else {
            throw VideoProcessorError.readerSetupFailed
        }
        
        guard let videoInput = writer.inputs.first(where: { $0.mediaType == .video }) else {
            throw VideoProcessorError.writerSetupFailed
        }
        guard let pixelBufferPool = adaptor.pixelBufferPool else {
            throw VideoProcessorError.writerSetupFailed
        }
        let audioInput = writer.inputs.first { $0.mediaType == .audio }
        
        let frameRate = Double(try await videoTrack.load(.nominalFrameRate))
        let effectiveFrameRate = frameRate > 0 ? frameRate : 30.0
        
        var frameCount = 0
        let duration = try await asset.load(.duration)
        let durationSeconds = CMTimeGetSeconds(duration)
        let totalFrames = Int(durationSeconds * effectiveFrameRate)
        
        writer.startSession(atSourceTime: .zero)
        
        // Initial progress (will be scaled to 0.20 in processVideo)
        await MainActor.run { onProgress(0.0, "Processing frames...") }
        
        // Process video frames
        var consecutiveUnreadyFrames = 0
        let maxUnreadyFrames = 300 // About 10 seconds at 30fps

        // Subject masks on keyframes (same cadence + EMA smoothing as the editor preview),
        // so export matches what the user saw instead of silently dropping the subject path.
        let maskSmoother = SemanticMaskTemporalSmoother()
        var lastMaskKeyframeSeconds: Double = -1
        var currentSubjectMask: CIImage?
        var maskKeyframes = 0
        
        while reader.status == .reading {
            if let sampleBuffer = videoOutput.copyNextSampleBuffer() {
                // Check if video input is ready before processing
                if !videoInput.isReadyForMoreMediaData {
                    consecutiveUnreadyFrames += 1
                    if consecutiveUnreadyFrames > maxUnreadyFrames {
                        print("VideoProcessor: ERROR - Video input not ready for too long, possible writer issue")
                        reader.cancelReading()
                        throw VideoProcessorError.exportFailed
                    }
                    // Wait a bit before trying the next frame
                    try await Task.sleep(nanoseconds: 33_333_333) // ~30fps
                    continue
                }
                
                guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
                    continue
                }
                
                let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
                
                // Scale input to output size if needed
                let scaledInput = scaledInputImageIfNeeded(ciImage, targetSize: outputSize)
                let presentationTime = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)

                if options.enableSemanticDualPipeline {
                    let seconds = CMTimeGetSeconds(presentationTime)
                    let needsKeyframe = lastMaskKeyframeSeconds < 0
                        || !seconds.isFinite
                        || abs(seconds - lastMaskKeyframeSeconds) >= maskKeyframeInterval
                    if needsKeyframe {
                        do {
                            let result = try SemanticMaskProvider.shared.generateMaskSync(from: scaledInput)
                            currentSubjectMask = maskSmoother.integrate(
                                newMask: result.mask,
                                extent: CGRect(origin: .zero, size: outputSize)
                            )
                            maskKeyframes += 1
                        } catch SemanticMaskError.noForegroundFound {
                            maskSmoother.reset()
                            currentSubjectMask = nil
                        } catch {
                            print("VideoProcessor: mask keyframe failed: \(error.localizedDescription)")
                        }
                        lastMaskKeyframeSeconds = seconds.isFinite ? seconds : 0
                    }
                }
                
                // Apply full filter pipeline (matches preview) with timeout guard
                let processedImage = try processCIImageWithTimeout(
                    scaledInput,
                    parameters: parameters,
                    options: options,
                    semanticMask: currentSubjectMask
                )
                
                // Allocate output pixel buffer
                var outputPixelBuffer: CVPixelBuffer?
                let status = CVPixelBufferPoolCreatePixelBuffer(nil, pixelBufferPool, &outputPixelBuffer)
                guard status == kCVReturnSuccess, let renderedBuffer = outputPixelBuffer else {
                    print("VideoProcessor: Failed to allocate output pixel buffer (\(status))")
                    continue
                }
                
                // Render to output pixel buffer
                let colorSpace = CGColorSpaceCreateDeviceRGB()
                let renderExtent = CGRect(origin: .zero, size: outputSize)
                context.render(processedImage, to: renderedBuffer, bounds: renderExtent, colorSpace: colorSpace)
                
                if videoInput.isReadyForMoreMediaData {
                    if !adaptor.append(renderedBuffer, withPresentationTime: presentationTime) {
                        print("VideoProcessor: Failed to append processed frame")
                    }
                    consecutiveUnreadyFrames = 0
                }
                
                frameCount += 1
                let frameIndex = frameCount

                // Update progress every 10 frames to reduce overhead
                if frameIndex % 10 == 0 || frameIndex == 1 {
                    await Self.reportFrameProgress(
                        frameIndex: frameIndex,
                        frameTotal: totalFrames,
                        onProgress: onProgress
                    )
                }
            } else {
                break
            }
        }
        
        // Handle audio if present
        if let audioOutput = reader.outputs.first(where: { $0.mediaType == .audio }),
           let audioInput = audioInput {
            while reader.status == .reading {
                if let sampleBuffer = audioOutput.copyNextSampleBuffer(),
                   audioInput.isReadyForMoreMediaData {
                    audioInput.append(sampleBuffer)
                } else {
                    break
                }
            }
            audioInput.markAsFinished()
        }
        
        videoInput.markAsFinished()
        
        if reader.status == .reading {
            reader.cancelReading()
        }
        if options.enableSemanticDualPipeline {
            print("VideoProcessor: \(frameCount) frames, \(maskKeyframes) subject-mask keyframes")
        }
    }
    
    enum VideoProcessorError: LocalizedError {
        case assetLoadFailed
        case writerSetupFailed
        case readerSetupFailed
        case noVideoTrack
        case exportFailed
        case frameProcessingTimedOut
        
        var errorDescription: String? {
            switch self {
            case .assetLoadFailed:
                return "Failed to load video asset"
            case .writerSetupFailed:
                return "Failed to setup video writer"
            case .readerSetupFailed:
                return "Failed to setup video reader"
            case .noVideoTrack:
                return "Video has no video track"
            case .exportFailed:
                return "Video export failed"
            case .frameProcessingTimedOut:
                return "Frame processing timed out"
            }
        }
    }
    
    // MARK: - Export helpers
    
    private func cappedExportSize(for size: CGSize) -> CGSize {
        let maxDimension: CGFloat
        switch UIDevice.current.userInterfaceIdiom {
        case .phone:
            maxDimension = exportMaxDimensionPhone
        case .pad:
            maxDimension = exportMaxDimensionPad
        default:
            maxDimension = exportMaxDimensionPad
        }
        
        let width = size.width
        let height = size.height
        let maxCurrent = max(width, height)
        guard maxCurrent > maxDimension else {
            return size
        }
        
        let scale = maxDimension / maxCurrent
        var newWidth = floor((width * scale) / 2.0) * 2.0
        var newHeight = floor((height * scale) / 2.0) * 2.0
        newWidth = max(newWidth, 2.0)
        newHeight = max(newHeight, 2.0)
        let capped = CGSize(width: newWidth, height: newHeight)
        print("VideoProcessor: Capping export size from \(size) to \(capped)")
        return capped
    }
    
    nonisolated private func scaledInputImageIfNeeded(_ image: CIImage, targetSize: CGSize) -> CIImage {
        let extent = image.extent
        guard !extent.isEmpty, !extent.isInfinite else { return image }
        let scaleX = targetSize.width / extent.width
        let scaleY = targetSize.height / extent.height
        guard abs(scaleX - 1.0) > 0.0001 || abs(scaleY - 1.0) > 0.0001 else {
            return image
        }
        let transform = CGAffineTransform(scaleX: scaleX, y: scaleY)
        return image.transformed(by: transform)
    }
    
    nonisolated private func processCIImageWithTimeout(
        _ image: CIImage,
        parameters: FilterParameters,
        options: FilterOptions,
        semanticMask: CIImage?
    ) throws -> CIImage {
        let semaphore = DispatchSemaphore(value: 0)
        var output: CIImage?
        DispatchQueue.global(qos: .userInitiated).async {
            output = self.filterProcessor.processCIImageForVideo(
                image,
                parameters: parameters,
                options: options,
                semanticMask: semanticMask
            )
            semaphore.signal()
        }
        
        let timeout: DispatchTime = .now() + frameProcessingTimeoutSeconds
        if semaphore.wait(timeout: timeout) == .timedOut {
            print("VideoProcessor: Frame processing timed out")
            throw VideoProcessorError.frameProcessingTimedOut
        }
        
        return output ?? image
    }

    nonisolated private static func reportFrameProgress(
        frameIndex: Int,
        frameTotal: Int,
        onProgress: @escaping (Double, String) -> Void
    ) async {
        let progress = Double(frameIndex) / Double(max(frameTotal, 1))
        let message = "Processing frame \(frameIndex)/\(frameTotal)"
        await MainActor.run {
            onProgress(progress, message)
        }
    }
}
