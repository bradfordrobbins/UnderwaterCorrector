//
//  PhotoPickerView.swift
//  UnderwaterCorrector
//
//  WORKAROUND: PHPickerViewController wrapper to fix PhotosPicker touch offset bug
//  on Mac/iPad simulator. PhotosPicker has known coordinate space issues when
//  running on Mac in iPad mode. This provides direct control over presentation.
//

import SwiftUI
import PhotosUI
import Photos

struct PhotoPickerView: UIViewControllerRepresentable {
    @Binding var isPresented: Bool
    @Binding var selectedAsset: MediaAsset?
    let filter: PHPickerFilter
    var onDismiss: (() -> Void)?
    
    func makeUIViewController(context: Context) -> PHPickerViewController {
        var configuration = PHPickerConfiguration(photoLibrary: .shared())
        configuration.filter = filter
        configuration.selectionLimit = 1
        // Use .current for videos to ensure proper representation
        // .automatic sometimes fails to provide assetIdentifier for videos
        if filter == .videos {
            configuration.preferredAssetRepresentationMode = .current
        } else {
            configuration.preferredAssetRepresentationMode = .automatic
        }
        
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = context.coordinator
        return picker
    }
    
    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {
        // Only dismiss if explicitly requested - don't auto-dismiss on isPresented changes
        // This prevents AttributeGraph cycles from rapid state updates
    }
    
    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }
    
    class Coordinator: NSObject, PHPickerViewControllerDelegate {
        var parent: PhotoPickerView
        private var isProcessing = false // Prevent multiple simultaneous selections
        
        init(_ parent: PhotoPickerView) {
            self.parent = parent
        }
        
        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            // Prevent processing if already handling a selection
            guard !isProcessing else {
                picker.dismiss(animated: true)
                return
            }
            
            isProcessing = true
            
            // If results are empty, user cancelled
            if results.isEmpty {
                DispatchQueue.main.async {
                    picker.dismiss(animated: true) {
                        self.isProcessing = false
                        self.parent.isPresented = false
                        self.parent.onDismiss?()
                    }
                }
                return
            }
            
            // Dismiss picker immediately on main thread
            DispatchQueue.main.async {
                picker.dismiss(animated: true) {
                    // After dismissal, process the selection
                    self.processSelection(results: results)
                }
            }
        }
        
        private func processSelection(results: [PHPickerResult]) {
            // Handle empty selection (shouldn't happen here, but safety check)
            guard let result = results.first else {
                print("PhotoPickerView: ERROR - No selection made (results empty)")
                DispatchQueue.main.async {
                    self.isProcessing = false
                    self.parent.isPresented = false
                    self.parent.onDismiss?()
                }
                return
            }
            
            // Get asset identifier from result
            // PHPickerResult.assetIdentifier is optional String? (iOS 14+)
            // For videos with .current mode, assetIdentifier should be available
            if let assetIdentifier = result.assetIdentifier, !assetIdentifier.isEmpty {
                processAssetIdentifier(assetIdentifier)
            } else {
                // Fallback: Try to get identifier from itemProvider for videos
                print("PhotoPickerView: WARNING - No assetIdentifier, trying fallback via itemProvider")
                
                // For videos, sometimes we need to use itemProvider
                let itemProvider = result.itemProvider
                
                // Try to get identifier from itemProvider's registered type identifiers
                if itemProvider.hasItemConformingToTypeIdentifier("public.movie") ||
                   itemProvider.hasItemConformingToTypeIdentifier("public.video") {
                    
                    // Load the video URL and try to find the asset
                    itemProvider.loadItem(forTypeIdentifier: "public.movie", options: nil) { item, error in
                        if let error = error {
                            print("PhotoPickerView: ERROR loading video item: \(error)")
                            DispatchQueue.main.async {
                                self.isProcessing = false
                                self.parent.isPresented = false
                                self.parent.onDismiss?()
                            }
                            return
                        }
                        
                        // Try to find asset by creation date or other means
                        // This is a fallback - ideally assetIdentifier should work
                        print("PhotoPickerView: Loaded video item, but cannot match to PHAsset without identifier")
                        DispatchQueue.main.async {
                            self.isProcessing = false
                            self.parent.isPresented = false
                            self.parent.onDismiss?()
                        }
                    }
                } else {
                    print("PhotoPickerView: ERROR - No assetIdentifier and cannot determine item type")
                    DispatchQueue.main.async {
                        self.isProcessing = false
                        self.parent.isPresented = false
                        self.parent.onDismiss?()
                    }
                }
            }
        }
        
        private func processAssetIdentifier(_ assetIdentifier: String) {
            
            // Fetch the asset - do this on main thread for PHAsset access
            DispatchQueue.main.async {
                let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: [assetIdentifier], options: nil)
                
                guard let phAsset = fetchResult.firstObject else {
                    print("ERROR: PhotoPickerView could not find PHAsset with identifier: \(assetIdentifier)")
                    self.isProcessing = false
                    self.parent.isPresented = false
                    self.parent.onDismiss?()
                    return
                }
                
                // Verify we got the right asset
                let foundIdentifier = phAsset.localIdentifier
                if foundIdentifier != assetIdentifier {
                    print("⚠️ WARNING: Identifier mismatch! Requested: \(assetIdentifier), Found: \(foundIdentifier)")
                }
                
                // Update with a small delay to ensure picker is fully dismissed
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    // Create new MediaAsset to ensure fresh state
                    let mediaAsset = MediaAsset(phAsset: phAsset)
                    
                    // Update state - ensure this happens after picker is dismissed
                    self.parent.selectedAsset = mediaAsset
                    self.parent.isPresented = false
                    
                    self.isProcessing = false
                    self.parent.onDismiss?()
                }
            }
        }
    }
}

