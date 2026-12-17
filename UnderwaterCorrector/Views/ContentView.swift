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
import UniformTypeIdentifiers

struct ContentView: View {
    @StateObject private var mediaManager = MediaManager.shared
    @State private var selectedAsset: MediaAsset?
    @State private var selectedPickerItem: PhotosPickerItem? // Keep for compatibility, but use PHPickerViewController instead
    @State private var showPermissionAlert = false
    @State private var mediaFilter: PHPickerFilter = .any(of: [.images, .videos])
    @State private var isLoadingAsset = false
    @State private var showPhotoPicker = false // WORKAROUND: Use sheet presentation for PHPickerViewController
    @State private var showFileImporter = false // Files app / iCloud Drive / external storage
    @State private var fileImportError: String?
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
            .navigationTitle(selectedAsset?.displayName ?? "Underwater Corrector")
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
                        Button(action: { showFileImporter = true }) {
                            Label("Open File", systemImage: "folder")
                        }
                        .buttonStyle(.bordered)
                    }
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
                            let wasFile = selectedAsset?.fileURL != nil
                            selectedAsset = nil
                            if wasFile { MediaAsset.clearImportedFiles() }
                        }) {
                            Label("Back", systemImage: "chevron.left")
                        }
                    }
                    // Mask, help, regenerate, and Save live on EditorView's trailing toolbar.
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
            .onChange(of: selectedPickerItem) { _, newItem in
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
            // Files app / iCloud Drive / USB storage. The picked URL is security-scoped and
            // only valid briefly, so MediaAsset.importFile copies it before the editor opens.
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: allowedFileTypes,
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    openFile(at: url)
                case .failure(let error):
                    fileImportError = error.localizedDescription
                }
            }
            .alert("Couldn't Open File", isPresented: Binding(
                get: { fileImportError != nil },
                set: { if !$0 { fileImportError = nil } }
            )) {
                Button("OK", role: .cancel) { fileImportError = nil }
            } message: {
                Text(fileImportError ?? "")
            }
        }
    }

    /// File types offered by the importer, following the Photos/Videos filter menu.
    private var allowedFileTypes: [UTType] {
        if mediaFilter == .images { return [.image] }
        if mediaFilter == .videos { return [.movie, .video] }
        return MediaAsset.supportedImportTypes
    }

    @MainActor
    private func openFile(at url: URL) {
        guard !isLoadingAsset else { return }
        isLoadingAsset = true
        Task { @MainActor in
            defer { isLoadingAsset = false }
            do {
                let asset = try await Task.detached(priority: .userInitiated) {
                    try MediaAsset.importFile(from: url)
                }.value
                withAnimation { selectedAsset = asset }
            } catch {
                print("ContentView: file import failed: \(error)")
                fileImportError = error.localizedDescription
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
            
            HStack(spacing: 16) {
                // WORKAROUND: Use PHPickerViewController button instead of PhotosPicker
                // PhotosPicker has touch offset bug on Mac/iPad simulator
                Button(action: { showPhotoPicker = true }) {
                    Label("Photo Library", systemImage: "photo.on.rectangle")
                        .font(.headline)
                        .padding()
                        .background(Color.accentColor)
                        .foregroundColor(.white)
                        .cornerRadius(10)
                }
                .buttonStyle(.plain)

                Button(action: { showFileImporter = true }) {
                    Label("Open File", systemImage: "folder")
                        .font(.headline)
                        .padding()
                        .background(Color(.secondarySystemFill))
                        .foregroundColor(.primary)
                        .cornerRadius(10)
                }
                .buttonStyle(.plain)
            }

            Text("Files app, iCloud Drive and external drives · HEIC, JPEG, PNG, RAW, MOV, MP4")
                .font(.caption)
                .foregroundColor(.secondary)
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

