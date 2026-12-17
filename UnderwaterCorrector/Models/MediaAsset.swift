//
//  MediaAsset.swift
//  UnderwaterCorrector
//
//  Wrapper for media from the Photos library or from a file on disk (Files app,
//  iCloud Drive, external storage). The editor talks to this type only, so both
//  sources go through the same loading API.
//

import Foundation
import Photos
import UIKit
import Combine
import AVFoundation
import ImageIO
import UniformTypeIdentifiers

enum MediaType {
    case photo
    case video
}

class MediaAsset: ObservableObject, Identifiable, Equatable {
    enum Source {
        case photoLibrary(PHAsset)
        /// A local file the app can read for the lifetime of the session
        /// (see `MediaAsset.importFile(from:)`, which copies security-scoped URLs).
        case file(URL)
    }

    let id: String
    let source: Source
    let mediaType: MediaType

    /// Backing Photos asset when the media came from the library.
    var phAsset: PHAsset? {
        if case .photoLibrary(let asset) = source { return asset }
        return nil
    }

    /// Backing file when the media was opened from disk.
    var fileURL: URL? {
        if case .file(let url) = source { return url }
        return nil
    }

    /// User-facing name (file name for files, nil for library assets).
    var displayName: String? { fileURL?.lastPathComponent }
    
    @Published var thumbnail: UIImage?
    @Published var isLoading: Bool = false
    
    init(phAsset: PHAsset) {
        self.id = phAsset.localIdentifier
        self.source = .photoLibrary(phAsset)
        self.mediaType = phAsset.mediaType == .video ? .video : .photo
        
        loadThumbnail()
    }

    /// Wraps a readable local file. `mediaType` is inferred from the file's UTType
    /// (falls back to the path extension, then to photo).
    init(fileURL: URL) {
        self.id = "file:" + fileURL.standardizedFileURL.path
        self.source = .file(fileURL)
        self.mediaType = Self.mediaType(forFile: fileURL)

        loadThumbnail()
    }
    
    static func == (lhs: MediaAsset, rhs: MediaAsset) -> Bool {
        return lhs.id == rhs.id
    }

    // MARK: - File import

    static let supportedImportTypes: [UTType] = [.image, .movie, .video]

    /// Directory holding session copies of imported files.
    static var importDirectory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("ImportedMedia", isDirectory: true)
    }

    /// Copies a (possibly security-scoped) file picked from the Files app into the
    /// app's temp directory and returns an asset for the copy. The copy is what lets
    /// the editor keep reading the file after the picker's access scope ends.
    static func importFile(from pickedURL: URL) throws -> MediaAsset {
        let scoped = pickedURL.startAccessingSecurityScopedResource()
        defer { if scoped { pickedURL.stopAccessingSecurityScopedResource() } }

        let fm = FileManager.default
        try fm.createDirectory(at: importDirectory, withIntermediateDirectories: true)
        let destination = importDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        let localURL = destination.appendingPathComponent(pickedURL.lastPathComponent)

        // NSFileCoordinator makes iCloud Drive download the file if it is not local yet.
        var coordinatorError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: pickedURL, options: [], error: &coordinatorError) { readURL in
            do {
                try fm.copyItem(at: readURL, to: localURL)
            } catch {
                copyError = error
            }
        }
        if let coordinatorError { throw coordinatorError }
        if let copyError { throw copyError }

        return MediaAsset(fileURL: localURL)
    }

    /// Removes all session copies made by `importFile(from:)`.
    static func clearImportedFiles() {
        try? FileManager.default.removeItem(at: importDirectory)
    }

    private static func mediaType(forFile url: URL) -> MediaType {
        let type = (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType)
            ?? UTType(filenameExtension: url.pathExtension)
        if let type, type.conforms(to: .movie) || type.conforms(to: .video) || type.conforms(to: .audiovisualContent) {
            return .video
        }
        return .photo
    }

    // MARK: - File loaders

    /// Full-size, orientation-normalised decode of an image file (HEIC, JPEG, PNG, RAW …).
    private static func decodeImageFile(_ url: URL, maxPixelDimension: CGFloat? = nil) -> UIImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        var options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ]
        if let maxPixelDimension {
            options[kCGImageSourceThumbnailMaxPixelSize] = Int(maxPixelDimension)
        } else if let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
                  let w = props[kCGImagePropertyPixelWidth] as? CGFloat,
                  let h = props[kCGImagePropertyPixelHeight] as? CGFloat {
            options[kCGImageSourceThumbnailMaxPixelSize] = Int(max(w, h))
        }
        if let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) {
            return UIImage(cgImage: cg)
        }
        // Fallback: plain decode (orientation handled by UIImage).
        return UIImage(contentsOfFile: url.path)
    }

    private func loadThumbnail() {
        isLoading = true
        let targetSize = CGSize(width: 300, height: 300)

        if let fileURL {
            loadFileThumbnail(fileURL, targetSize: targetSize)
            return
        }
        guard let phAsset else {
            isLoading = false
            return
        }

        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.isSynchronous = false
        
        if mediaType == .video {
            // For videos, use requestAVAsset to get thumbnail (fast format)
            let videoOptions = PHVideoRequestOptions()
            videoOptions.deliveryMode = .fastFormat // Changed from automatic for speed
            videoOptions.isNetworkAccessAllowed = true
            
            PHImageManager.default().requestAVAsset(forVideo: phAsset, options: videoOptions) { [weak self] avAsset, _, _ in
                guard let self = self, let avAsset = avAsset else {
                    DispatchQueue.main.async {
                        self?.isLoading = false
                    }
                    return
                }
                
                // Extract thumbnail from video using async API
                let imageGenerator = AVAssetImageGenerator(asset: avAsset)
                imageGenerator.appliesPreferredTrackTransform = true
                imageGenerator.maximumSize = targetSize
                
                let time = CMTime(seconds: 0, preferredTimescale: 600)
                imageGenerator.generateCGImagesAsynchronously(forTimes: [NSValue(time: time)]) { _, cgImage, _, result, error in
                    DispatchQueue.main.async {
                        if let cgImage = cgImage, error == nil {
                            self.thumbnail = UIImage(cgImage: cgImage)
                        }
                        self.isLoading = false
                    }
                }
            }
        } else {
            PHImageManager.default().requestImage(
                for: phAsset,
                targetSize: targetSize,
                contentMode: .aspectFit,
                options: options
            ) { [weak self] image, _ in
                DispatchQueue.main.async {
                    self?.thumbnail = image
                    self?.isLoading = false
                }
            }
        }
    }
    
    private func loadFileThumbnail(_ url: URL, targetSize: CGSize) {
        if mediaType == .video {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = targetSize
            let time = CMTime(seconds: 0, preferredTimescale: 600)
            generator.generateCGImagesAsynchronously(forTimes: [NSValue(time: time)]) { [weak self] _, cgImage, _, _, error in
                DispatchQueue.main.async {
                    if let cgImage, error == nil {
                        self?.thumbnail = UIImage(cgImage: cgImage)
                    }
                    self?.isLoading = false
                }
            }
        } else {
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let image = Self.decodeImageFile(url, maxPixelDimension: max(targetSize.width, targetSize.height))
                DispatchQueue.main.async {
                    self?.thumbnail = image
                    self?.isLoading = false
                }
            }
        }
    }
    
    @MainActor
    func loadFullImage() async -> UIImage? {
        //print("MediaAsset.loadFullImage: Starting for asset \(id), type: \(mediaType)")

        if let fileURL {
            if mediaType == .video {
                return await extractFrame(at: CMTime(seconds: 0, preferredTimescale: 600))
            }
            return await Task.detached(priority: .userInitiated) {
                Self.decodeImageFile(fileURL)
            }.value
        }
        guard let phAsset else { return nil }
        
        if mediaType == .video {
            //print("MediaAsset.loadFullImage: Loading video frame with iCloud fallback")
            return await withCheckedContinuation { continuation in
                // First, try to get a local preview/thumbnail that doesn't require network
                // This will be our fallback if full resolution fails
                let previewOptions = PHImageRequestOptions()
                previewOptions.deliveryMode = .opportunistic // Use whatever is available locally
                previewOptions.isSynchronous = false
                previewOptions.isNetworkAccessAllowed = false // Don't wait for network - use local only
                previewOptions.resizeMode = .fast
                
                var previewImage: UIImage? = nil
                
                // Request a screen-sized preview first (fast, local)
                // iOS 16+ compatible screen size detection
                var previewSize = CGSize(width: 1920, height: 1080) // Default HD size for videos
                if let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene {
                    let screenSize = windowScene.screen.bounds.size
                    let screenScale = windowScene.screen.scale
                    previewSize = CGSize(width: screenSize.width * screenScale, height: screenSize.height * screenScale)
                }
                
                PHImageManager.default().requestImage(
                    for: phAsset,
                    targetSize: previewSize,
                    contentMode: .aspectFit,
                    options: previewOptions
                ) { image, _ in
                    if let image = image {
                        previewImage = image
                        //print("MediaAsset.loadFullImage: Loaded local video preview (size: \(image.size))")
                    }
                }
                
                // Wait a moment for preview to load
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                    // Now request full resolution
                    let options = PHImageRequestOptions()
                    options.deliveryMode = .highQualityFormat // Request full quality
                    options.isSynchronous = false
                    options.isNetworkAccessAllowed = true
                    options.resizeMode = .none // Don't resize - get original size
                    
                    var hasDelivered = false
                    
                    // Request full resolution for video frames
                    PHImageManager.default().requestImage(
                        for: phAsset,
                        targetSize: PHImageManagerMaximumSize, // Request maximum resolution
                        contentMode: .aspectFit,
                        options: options
                    ) { image, info in
                        // Prevent multiple resumes
                        guard !hasDelivered else { return }
                        
                        // Check for errors first
                        if let info = info, let _ = info[PHImageErrorKey] as? Error {
                            //print("MediaAsset.loadFullImage: ERROR loading video frame")
                            
                            // For any error (especially iCloud), use fallback
                            hasDelivered = true
                            if let preview = previewImage {
                                //print("MediaAsset.loadFullImage: Using local preview due to error (size: \(preview.size))")
                                continuation.resume(returning: preview)
                            } else {
                                // Try to load thumbnail as last resort
                                //print("MediaAsset.loadFullImage: No preview available, trying thumbnail")
                                // Note: thumbnail might not be loaded yet, but try it
                                DispatchQueue.main.async {
                                    let fallbackThumbnail = self.thumbnail
                                    if let thumbnail = fallbackThumbnail {
                                        //print("MediaAsset.loadFullImage: Using cached thumbnail due to error")
                                        continuation.resume(returning: thumbnail)
                                    } else {
                                        //print("MediaAsset.loadFullImage: No fallback available, returning nil")
                                        continuation.resume(returning: nil)
                                    }
                                }
                            }
                            return
                        }
                        
                        // For full resolution videos, accept any quality (don't skip degraded if it's all we have)
                        if let image = image {
                            hasDelivered = true
                            if let info = info, let degraded = info[PHImageResultIsDegradedKey] as? Bool, degraded {
                                //print("MediaAsset.loadFullImage: Received degraded video preview, will wait for full quality or use fallback")
                                // If we have a better preview, use that; otherwise wait
                                if let preview = previewImage, preview.size.width > image.size.width || preview.size.height > image.size.height {
                                    continuation.resume(returning: preview)
                                } else {
                                    // Wait a bit more for full quality, then timeout
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 10.0) {
                                        if !hasDelivered {
                                            hasDelivered = true
                                            //print("MediaAsset.loadFullImage: Timeout waiting for full quality, using what we have")
                                            continuation.resume(returning: image)
                                        }
                                    }
                                }
                            } else {
                                //print("MediaAsset.loadFullImage: Video frame delivered at full quality (size: \(image.size))")
                                continuation.resume(returning: image)
                            }
                        } else {
                            // No image received - use fallback
                            hasDelivered = true
                            if let preview = previewImage {
                                //print("MediaAsset.loadFullImage: No full quality received, using local preview (size: \(preview.size))")
                                continuation.resume(returning: preview)
                            } else {
                                // Try to load thumbnail as last resort
                                //print("MediaAsset.loadFullImage: No preview available, trying thumbnail")
                                DispatchQueue.main.async {
                                    let fallbackThumbnail = self.thumbnail
                                    if let thumbnail = fallbackThumbnail {
                                        //print("MediaAsset.loadFullImage: No full quality received, using cached thumbnail")
                                        continuation.resume(returning: thumbnail)
                                    } else {
                                        //print("MediaAsset.loadFullImage: No image available, returning nil")
                                        continuation.resume(returning: nil)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        } else {
            // Load photo at full resolution for quality, with fallback to local preview
            //print("MediaAsset.loadFullImage: Loading photo at full resolution")
            return await withCheckedContinuation { continuation in
                // First, try to get a local preview/thumbnail that doesn't require network
                // This will be our fallback if full resolution fails
                let previewOptions = PHImageRequestOptions()
                previewOptions.deliveryMode = .opportunistic // Use whatever is available locally
                previewOptions.isSynchronous = false
                previewOptions.isNetworkAccessAllowed = false // Don't wait for network - use local only
                previewOptions.resizeMode = .fast
                
                var previewImage: UIImage? = nil
                var previewLoaded = false
                
                // Request a screen-sized preview first (fast, local)
                // iOS 16+ compatible screen size detection
                var previewSize = CGSize(width: 2048, height: 2048) // Default large size
                if let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene {
                    let screenSize = windowScene.screen.bounds.size
                    let screenScale = windowScene.screen.scale
                    previewSize = CGSize(width: screenSize.width * screenScale, height: screenSize.height * screenScale)
                }
                
                PHImageManager.default().requestImage(
                    for: phAsset,
                    targetSize: previewSize,
                    contentMode: .aspectFit,
                    options: previewOptions
                ) { image, _ in
                    if let image = image {
                        previewImage = image
                        previewLoaded = true
                        //print("MediaAsset.loadFullImage: Loaded local preview (size: \(image.size))")
                    }
                }
                
                // Now request full resolution
                let options = PHImageRequestOptions()
                options.deliveryMode = .highQualityFormat // Request full quality
                options.isSynchronous = false
                options.isNetworkAccessAllowed = true
                options.resizeMode = .none // Don't resize - get original size
                
                var hasDelivered = false
                
                // Request full resolution for photos
                PHImageManager.default().requestImage(
                    for: phAsset,
                    targetSize: PHImageManagerMaximumSize, // Request maximum resolution
                    contentMode: .aspectFit,
                    options: options
                ) { image, info in
                    // Prevent multiple resumes - only resume once
                    guard !hasDelivered else { return }
                    
                    // Check for errors first
                    if let info = info, let _ = info[PHImageErrorKey] as? Error {
                        //print("MediaAsset.loadFullImage: ERROR")
                        
                        // For any error (especially iCloud), use fallback
                        hasDelivered = true
                        if let preview = previewImage {
                            //print("MediaAsset.loadFullImage: Using local preview due to error (size: \(preview.size))")
                            continuation.resume(returning: preview)
                        } else if let thumbnail = self.thumbnail {
                            //print("MediaAsset.loadFullImage: Using thumbnail due to error (size: \(thumbnail.size))")
                            continuation.resume(returning: thumbnail)
                        } else {
                            continuation.resume(returning: nil)
                        }
                        return
                    }
                    
                    // If no image, try fallback
                    guard let image = image else {
                        // Wait a bit for preview to load if it hasn't yet
                        if !previewLoaded {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                                guard !hasDelivered else { return }
                                hasDelivered = true
                                if let preview = previewImage {
                                    //print("MediaAsset.loadFullImage: Using local preview (no full image, size: \(preview.size))")
                                    continuation.resume(returning: preview)
                                } else if let thumbnail = self.thumbnail {
                                    //print("MediaAsset.loadFullImage: Using thumbnail (no full image, size: \(thumbnail.size))")
                                    continuation.resume(returning: thumbnail)
                                } else {
                                    continuation.resume(returning: nil)
                                }
                            }
                            return
                        }
                        // Preview already loaded - use it
                        hasDelivered = true
                        if let preview = previewImage {
                            //print("MediaAsset.loadFullImage: Using local preview (no full image, size: \(preview.size))")
                            continuation.resume(returning: preview)
                        } else if let thumbnail = self.thumbnail {
                            //print("MediaAsset.loadFullImage: Using thumbnail (no full image, size: \(thumbnail.size))")
                            continuation.resume(returning: thumbnail)
                        } else {
                            continuation.resume(returning: nil)
                        }
                        return
                    }
                    
                    // Check if this is a degraded preview
                    if let info = info, let degraded = info[PHImageResultIsDegradedKey] as? Bool {
                        if degraded {
                            // Store as additional fallback, but wait for full quality
                            if previewImage == nil {
                                previewImage = image
                            }
                            //print("MediaAsset.loadFullImage: Degraded preview received (size: \(image.size)), waiting for full quality")
                            return // Don't resume yet, wait for full quality
                        } else {
                            // Full quality image - deliver it
                            //print("MediaAsset.loadFullImage: Delivering full quality image (size: \(image.size))")
                            hasDelivered = true
                            continuation.resume(returning: image)
                        }
                    } else {
                        // No degraded flag - assume it's full quality
                        //print("MediaAsset.loadFullImage: Delivering image (no degraded flag, size: \(image.size))")
                        hasDelivered = true
                        continuation.resume(returning: image)
                    }
                }
                
                // Add timeout fallback - if no response after 10 seconds, use preview or thumbnail
                DispatchQueue.main.asyncAfter(deadline: .now() + 10) {
                    guard !hasDelivered else { return }
                    //print("MediaAsset.loadFullImage: Timeout - using fallback image")
                    hasDelivered = true
                    if let preview = previewImage {
                        continuation.resume(returning: preview)
                    } else if let thumbnail = self.thumbnail {
                        continuation.resume(returning: thumbnail)
                    } else {
                        continuation.resume(returning: nil)
                    }
                }
            }
        }
    }
    
    // MARK: - Video Asset Helpers
    
    /// The playable/exportable AVAsset for a video (library or file). Nil for photos or on failure.
    @MainActor
    func loadAVAsset(deliveryMode: PHVideoRequestOptionsDeliveryMode = .highQualityFormat, timeoutSeconds: Double = 12) async -> AVAsset? {
        guard mediaType == .video else { return nil }
        return await requestAVAsset(timeoutSeconds: timeoutSeconds, deliveryMode: deliveryMode, label: "loadAVAsset")
    }

    @MainActor
    private func requestAVAsset(timeoutSeconds: Double, deliveryMode: PHVideoRequestOptionsDeliveryMode, label: String) async -> AVAsset? {
        if let fileURL {
            return AVURLAsset(url: fileURL)
        }
        guard let phAsset else { return nil }
        return await withCheckedContinuation { continuation in
            let videoOptions = PHVideoRequestOptions()
            videoOptions.deliveryMode = deliveryMode
            videoOptions.isNetworkAccessAllowed = true
            
            var hasDelivered = false
            
            let requestID = PHImageManager.default().requestAVAsset(forVideo: phAsset, options: videoOptions) { avAsset, _, info in
                guard !hasDelivered else { return }
                hasDelivered = true
                
                if let info = info {
                    if let cancelled = info[PHImageCancelledKey] as? Bool, cancelled {
                        print("MediaAsset: AVAsset request cancelled (\(label))")
                        continuation.resume(returning: nil)
                        return
                    }
                    if let error = info[PHImageErrorKey] as? Error {
                        print("MediaAsset: AVAsset request error (\(label)): \(error)")
                        continuation.resume(returning: nil)
                        return
                    }
                    if let inCloud = info[PHImageResultIsInCloudKey] as? Bool, inCloud {
                        print("MediaAsset: AVAsset is in iCloud (\(label))")
                    }
                }
                
                if avAsset == nil {
                    print("MediaAsset: AVAsset request returned nil (\(label))")
                }
                continuation.resume(returning: avAsset)
            }
            
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                guard !hasDelivered else { return }
                hasDelivered = true
                PHImageManager.default().cancelImageRequest(requestID)
                print("MediaAsset: AVAsset request timed out (\(label))")
                continuation.resume(returning: nil)
            }
        }
    }
    
    // MARK: - Video Frame Extraction
    
    /// Extract a frame from video at a specific time
    @MainActor
    func extractFrame(at time: CMTime) async -> UIImage? {
        guard mediaType == .video else {
            return nil
        }
        
        guard let avAsset = await requestAVAsset(timeoutSeconds: 12, deliveryMode: .highQualityFormat, label: "extractFrame") else {
            return nil
        }
        
        return await withCheckedContinuation { continuation in
            let imageGenerator = AVAssetImageGenerator(asset: avAsset)
            imageGenerator.appliesPreferredTrackTransform = true
            imageGenerator.requestedTimeToleranceBefore = .zero
            imageGenerator.requestedTimeToleranceAfter = .zero
            imageGenerator.maximumSize = CGSize(width: 2048, height: 2048)
            
            var hasDelivered = false
            
            imageGenerator.generateCGImagesAsynchronously(forTimes: [NSValue(time: time)]) { _, cgImage, _, result, error in
                guard !hasDelivered else { return }
                hasDelivered = true
                
                if let error = error {
                    print("MediaAsset: Frame extraction error: \(error) (result: \(result.rawValue))")
                    continuation.resume(returning: nil)
                    return
                }
                
                if let cgImage = cgImage {
                    continuation.resume(returning: UIImage(cgImage: cgImage))
                } else {
                    print("MediaAsset: Frame extraction returned nil image (result: \(result.rawValue))")
                    continuation.resume(returning: nil)
                }
            }
            
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                guard !hasDelivered else { return }
                hasDelivered = true
                imageGenerator.cancelAllCGImageGeneration()
                print("MediaAsset: Frame extraction timed out")
                continuation.resume(returning: nil)
            }
        }
    }
    
    /// Get video duration in seconds
    @MainActor
    func getVideoDuration() async -> Double? {
        guard mediaType == .video else {
            return nil
        }
        
        guard let avAsset = await requestAVAsset(timeoutSeconds: 12, deliveryMode: .fastFormat, label: "getVideoDuration") else {
            return nil
        }
        
        let duration = try? await avAsset.load(.duration)
        let seconds = duration?.seconds ?? 0
        if seconds <= 0 {
            print("MediaAsset: Invalid duration received")
        }
        return seconds > 0 ? seconds : nil
    }
    
    /// Get video frame rate (frames per second)
    @MainActor
    func getVideoFrameRate() async -> Double? {
        guard mediaType == .video else {
            return nil
        }
        
        guard let avAsset = await requestAVAsset(timeoutSeconds: 12, deliveryMode: .fastFormat, label: "getVideoFrameRate") else {
            return nil
        }
        
        let tracks = try? await avAsset.loadTracks(withMediaType: .video)
        guard let track = tracks?.first else {
            print("MediaAsset: No video tracks found")
            return nil
        }
        
        let frameRate = try? await track.load(.nominalFrameRate)
        return frameRate.map { Double($0) }
    }
}


