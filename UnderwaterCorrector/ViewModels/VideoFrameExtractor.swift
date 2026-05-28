//
//  VideoFrameExtractor.swift
//  UnderwaterCorrector
//
//  Extracts and caches video frames for preview playback
//

import Foundation
import AVFoundation
import UIKit
import Combine

class VideoFrameExtractor: ObservableObject {
    private let asset: MediaAsset
    private var frameCache: [CMTime: UIImage] = [:]
    private let maxCacheSize = 10 // Cache up to 10 frames
    private var frameExtractionTask: Task<Void, Never>?
    
    @Published var currentFrame: UIImage?
    @Published var isExtracting: Bool = false
    
    init(asset: MediaAsset) {
        self.asset = asset
    }
    
    @MainActor
    func extractFrame(at time: CMTime) async {
        isExtracting = true
        defer { isExtracting = false }
        
        // Check cache first
        if let cached = frameCache[time] {
            currentFrame = cached
            return
        }
        
        // Extract frame
        if let frame = await asset.extractFrame(at: time) {
            // Add to cache
            frameCache[time] = frame
            
            // Limit cache size
            if frameCache.count > maxCacheSize {
                // Remove oldest entry (simple FIFO)
                if let oldestKey = frameCache.keys.min() {
                    frameCache.removeValue(forKey: oldestKey)
                }
            }
            
            currentFrame = frame
        }
    }
    
    func clearCache() {
        frameCache.removeAll()
        currentFrame = nil
    }
    
    deinit {
        frameExtractionTask?.cancel()
    }
}

