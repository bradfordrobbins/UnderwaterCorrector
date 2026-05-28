//
//  ContentView.swift
//  UnderwaterCorrector
//
//  Main view with media selection
//  Uses standard iOS 16+ SwiftUI patterns:
//  - NavigationStack (iOS 16+)
//  - PhotosPicker (iOS 16+ native)
//  - Standard toolbar configuration
//

import SwiftUI
import PhotosUI
import Photos

struct ContentView: View {
    @StateObject private var mediaManager = MediaManager.shared
    @State private var selectedAsset: MediaAsset?
    @State private var selectedPickerItem: PhotosPickerItem? // Keep for compatibility, but use PHPickerViewController instead
    @State private var showPermissionAlert = false
    @State private var mediaFilter: PHPickerFilter = .any(of: [.images, .videos])
    @State private var isLoadingAsset = false
    @State private var showPhotoPicker = false // WORKAROUND: Use sheet presentation for PHPickerViewController
    @State private var triggerSave = false // Trigger save from toolbar
    
    var body: some View {
        // STANDARD: NavigationStack is the iOS 16+ replacement for NavigationView
        NavigationStack {
            // STANDARD: Content area uses Group for conditional views
            Group {
                if let asset = selectedAsset {
                    // CUSTOM: EditorView for image/video editing (custom component)
                    EditorView(asset: asset, onSaveTrigger: $triggerSave)
                        .transition(.opacity)
                } else {
                    // STANDARD: Empty state view pattern
                    mediaSelectionView
                        .transition(.opacity)
                }
            }
            // STANDARD: Navigation title configuration
            .navigationTitle("Underwater Corrector")
            // STANDARD: Toolbar configuration - conditional based on editor state
            .toolbar {
                // Show media selection toolbar items only when NOT in editor
                if selectedAsset == nil {
                    // STANDARD: ToolbarItem for filter menu
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Menu {
                            Button(action: {
                                mediaFilter = .images
                            }) {
                                Label("Photos Only", systemImage: "photo")
                            }
                            
                            Button(action: {
                                mediaFilter = .videos
                            }) {
                                Label("Videos Only", systemImage: "video")
                            }
                            
                            Divider()
                            
                            Button(action: {
                                mediaFilter = .any(of: [.images, .videos])
                            }) {
                                Label("Photos & Videos", systemImage: "photo.on.rectangle")
                            }
                        } label: {
                            Label("Filter", systemImage: "line.3.horizontal.decrease.circle")
                        }
                    }
                    
                    // WORKAROUND: Use PHPickerViewController via sheet instead of PhotosPicker
                    // PhotosPicker has touch offset bug on Mac/iPad simulator - this fixes it
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button(action: { showPhotoPicker = true }) {
                            Label("Select Media", systemImage: "photo.on.rectangle")
                        }
                        .buttonStyle(.bordered)
                    }
                } else {
                    // When in editor, show back button, help button, and save button
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button(action: {
                            selectedAsset = nil
                        }) {
                            Label("Back", systemImage: "chevron.left")
                        }
                    }
                    
                    // Help button - handled by EditorView
                    
                    // Save button
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button(action: { triggerSave = true }) {
                            Text("Save to Photos")
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }
            .alert("Photo Library Access Required", isPresented: $showPermissionAlert) {
                Button("Settings") {
                    if let settingsUrl = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(settingsUrl)
                    }
                }
                Button("Cancel", role: .cancel) { }
            } message: {
                Text("Please grant photo library access in Settings to use this app.")
            }
            // STANDARD: onChange modifier for PhotosPickerItem selection (iOS 16+)
            .onChange(of: selectedPickerItem) { newItem in
                guard let item = newItem, !isLoadingAsset else { return }
                isLoadingAsset = true
                Task { @MainActor in
                    await loadAsset(from: item)
                    isLoadingAsset = false
                    // Clear the picker item to allow selecting again
                    selectedPickerItem = nil
                }
            }
            // WORKAROUND: Present PHPickerViewController via sheet to fix touch offset
            .sheet(isPresented: $showPhotoPicker) {
                PhotoPickerView(
                    isPresented: $showPhotoPicker,
                    selectedAsset: $selectedAsset,
                    filter: mediaFilter
                ) {
                    // onDismiss callback - ensure picker is dismissed
                    showPhotoPicker = false
                }
                // Prevent AttributeGraph cycles by ensuring sheet content is stable
                .interactiveDismissDisabled(false)
            }
        }
    }
    
    // STANDARD: Empty state view pattern (common iOS pattern)
    private var mediaSelectionView: some View {
        VStack(spacing: 30) {
            Image(systemName: "photo.on.rectangle")
                .font(.system(size: 80))
                .foregroundColor(.gray)
            
            Text("Select a Photo or Video")
                .font(.title2)
                .foregroundColor(.secondary)
            
            // WORKAROUND: Use PHPickerViewController button instead of PhotosPicker
            // PhotosPicker has touch offset bug on Mac/iPad simulator
            Button(action: { showPhotoPicker = true }) {
                Label("Select Media", systemImage: "photo.on.rectangle")
                    .font(.headline)
                    .padding()
                    .background(Color.accentColor)
                    .foregroundColor(.white)
                    .cornerRadius(10)
            }
            .buttonStyle(.plain)
        }
        // STANDARD: Center content in available space
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    
    // CUSTOM: Load PHAsset from PhotosPickerItem
    // Uses Photos framework (standard) but with custom MediaAsset wrapper
    @MainActor
    private func loadAsset(from pickerItem: PhotosPickerItem) async {
        // STANDARD: itemIdentifier is available iOS 16+ for PhotosPickerItem
        guard let identifier = pickerItem.itemIdentifier else {
            return
        }
        
        // STANDARD: Fetch PHAsset using identifier (Photos framework standard API)
        let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil)
        
        guard let phAsset = fetchResult.firstObject else {
            return
        }
        
        // CUSTOM: Create MediaAsset wrapper (custom model)
        let mediaAsset = MediaAsset(phAsset: phAsset)
        selectedAsset = mediaAsset
    }
    
}

#Preview {
    ContentView()
}

