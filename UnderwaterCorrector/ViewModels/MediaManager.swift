//
//  MediaManager.swift
//  UnderwaterCorrector
//
//  Manages Photos framework integration
//

import Foundation
import Photos
import UIKit
import SwiftUI
import Combine

class MediaManager: ObservableObject {
    static let shared = MediaManager()
    
    @Published var assets: [MediaAsset] = []
    @Published var authorizationStatus: PHAuthorizationStatus = .notDetermined
    
    private init() {
        checkAuthorizationStatus()
    }
    
    func checkAuthorizationStatus() {
        authorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    }
    
    func requestAuthorization() async -> PHAuthorizationStatus {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        await MainActor.run {
            authorizationStatus = status
        }
        return status
    }
    
    @MainActor
    func savePhoto(_ image: UIImage) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.creationRequestForAsset(from: image)
        }
    }
    
    @MainActor
    func saveVideo(from url: URL) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            _ = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
        }
    }
    
    func loadAsset(from phAsset: PHAsset) -> MediaAsset {
        return MediaAsset(phAsset: phAsset)
    }
}

