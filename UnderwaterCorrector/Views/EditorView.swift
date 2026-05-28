//
//  EditorView.swift
//  UnderwaterCorrector
//
//  STANDARDIZED: Split-screen preview using standard iOS components
//  - Standard VStack layout (no GeometryReader)
//  - Standard sheet presentation for controls
//  - Standard toolbar button for controls toggle
//

import SwiftUI
import AVFoundation

struct EditorView: View {
    let asset: MediaAsset
    private let filterProcessor = FilterProcessor.shared
    @StateObject private var videoProcessor: VideoProcessor
    @StateObject private var frameExtractor: VideoFrameExtractor
    @State private var simpleSettings = SimpleFilterSettings.defaults
    @State private var parameters: FilterParameters
    @State private var filterOptions = FilterOptions.default
    @State private var originalImage: UIImage?
    @State private var correctedImage: UIImage?
    @State private var isLoading = false
    @State private var isFiltering = false
    @State private var controlsExpanded = true
    @State private var showAdvancedControls = false
    @State private var showPresets = false
    @State private var showProgress = false
    @State private var showHelp = false
    @State private var progressMessage = ""
    @State private var progressValue: Double = 0
    @State private var loadTask: Task<Void, Never>?
    @State private var filterTask: Task<Void, Never>?
    @State private var error: AppError?
    @State private var showSuccessToast = false
    @State private var successMessage = ""
    @State private var debounceTask: Task<Void, Never>?
    @State private var depthAwareFallbackActive = false
    @State private var loadGeneration = 0
    @State private var filterGeneration = 0
    @State private var lastFilterWasDownscaled = false
    @State private var suppressParameterSync = false
    
    // Video playback state
    @State private var currentTime: Double = 0
    @State private var videoDuration: Double = 0
    @State private var frameRate: Double = 30
    @State private var isPlaying = false
    @State private var playbackTask: Task<Void, Never>?
    
    // Save trigger binding (for toolbar button)
    var onSaveTrigger: Binding<Bool>?
    
    init(asset: MediaAsset, onSaveTrigger: Binding<Bool>? = nil) {
        self.asset = asset
        self.onSaveTrigger = onSaveTrigger
        _videoProcessor = StateObject(wrappedValue: VideoProcessor())
        _frameExtractor = StateObject(wrappedValue: VideoFrameExtractor(asset: asset))
        
        let initialSimple = SimpleFilterSettings.defaults
        _simpleSettings = State(initialValue: initialSimple)
        _parameters = State(initialValue: initialSimple.toFilterParameters())
        _filterOptions = State(initialValue: initialSimple.toFilterOptions())
    }
    
    // Layout with controls always visible on the right when shown
    var body: some View {
        GeometryReader { geometry in
            editorLayout(for: geometry.size)
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: controlsExpanded)
        .sheet(isPresented: $showPresets) {
            PresetManagementView(parameters: $parameters)
        }
        .sheet(isPresented: $showAdvancedControls) {
            NavigationStack {
                ControlPanelView(
                    parameters: $parameters,
                    filterOptions: $filterOptions,
                    onSave: saveCorrectedMedia,
                    onClose: { showAdvancedControls = false },
                    onShowPresets: { showPresets = true },
                    depthAwareFallbackActive: depthAwareFallbackActive
                )
                .navigationTitle("Advanced Controls")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button("Done") { showAdvancedControls = false }
                    }
                }
            }
        }
        .sheet(isPresented: $showHelp) {
            HelpView()
        }
        .sheet(isPresented: $showProgress) {
            NavigationStack {
                VStack(spacing: 20) {
                    if progressValue > 0 {
                        VStack(spacing: 12) {
                            // Progress percentage - large and prominent
                            Text("\(Int(progressValue * 100))%")
                                .font(.system(size: 56, weight: .bold))
                                .foregroundColor(.primary)
                                .animation(.none, value: progressValue) // Prevent animation jitter
                            
                            // Progress bar
                            ProgressView(value: progressValue)
                                .progressViewStyle(.linear)
                                .tint(.blue)
                                .frame(height: 8)
                            
                            // Progress message
                            Text(progressMessage)
                                .font(.subheadline)
                                .multilineTextAlignment(.center)
                                .foregroundColor(.secondary)
                                .padding(.horizontal)
                        }
                    } else {
                        VStack(spacing: 12) {
                            ProgressView()
                                .progressViewStyle(.circular)
                                .scaleEffect(1.5)
                            Text(progressMessage)
                                .font(.subheadline)
                                .multilineTextAlignment(.center)
                                .foregroundColor(.secondary)
                        }
                    }
                }
                .padding(30)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .navigationTitle("Processing")
            }
            .presentationDetents([.height(280)])
            .interactiveDismissDisabled()
        }
        // Toolbar: help only (controls live in collapsible left rail)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button(action: { showHelp = true }) {
                    Image(systemName: "questionmark.circle")
                }
            }
        }
        .errorAlert(error: $error)
        .overlay {
            SuccessToast(message: successMessage, isPresented: $showSuccessToast)
        }
        .onAppear {
            loadTask?.cancel()
            loadTask = Task { @MainActor in
                await loadOriginalImage()
            }
        }
        .onChange(of: asset.id) { _ in
            // Cancel previous tasks
            loadTask?.cancel()
            filterTask?.cancel()
            // Reset images when asset changes
            originalImage = nil
            correctedImage = nil
            loadTask = Task { @MainActor in
                await loadOriginalImage()
            }
        }
        .onChange(of: simpleSettings) { newSettings in
            suppressParameterSync = true
            parameters = newSettings.toFilterParameters()
            filterOptions = newSettings.toFilterOptions(base: filterOptions)
            suppressParameterSync = false
            scheduleFilterUpdate()
        }
        .onChange(of: parameters) { newParams in
            if !suppressParameterSync {
                simpleSettings = SimpleFilterSettings.from(newParams)
                scheduleFilterUpdate()
            }
        }
        .onChange(of: filterOptions) { _ in
            filterTask?.cancel()
            filterTask = Task { @MainActor in
                await applyFilter(with: parameters)
            }
        }
        .onChange(of: currentTime) { newValue in
            // When time changes programmatically (during playback), update frame
            // Slider drags are handled separately in onEditingChanged
            if asset.mediaType == .video && isPlaying {
                Task { @MainActor in
                    await updateFrame(at: newValue)
                }
            }
        }
        .onChange(of: onSaveTrigger?.wrappedValue ?? false) { newValue in
            // Watch for save trigger from toolbar
            if newValue {
                saveCorrectedMedia()
                onSaveTrigger?.wrappedValue = false
            }
        }
        .onDisappear {
            loadTask?.cancel()
            filterTask?.cancel()
            debounceTask?.cancel()
            playbackTask?.cancel()
        }
    }
    
    // MARK: - Layout Builders
    
    @ViewBuilder
    private func editorLayout(for size: CGSize) -> some View {
        HStack(spacing: 0) {
            CollapsibleLeftRail(isExpanded: $controlsExpanded) {
                SimpleControlsView(
                    settings: $simpleSettings,
                    depthAwareFallbackActive: depthAwareFallbackActive,
                    onReset: resetSimpleSettings,
                    onShowAdvanced: { showAdvancedControls = true },
                    onShowPresets: { showPresets = true }
                )
            }
            
            ZStack(alignment: .bottom) {
                BeforeAfterSplitView(
                    originalImage: originalImage,
                    correctedImage: correctedImage,
                    isLoadingOriginal: isLoading,
                    isProcessing: isFiltering
                )
                
                if asset.mediaType == .video {
                    videoControlsView
                        .padding(.horizontal)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
    
    private func resetSimpleSettings() {
        suppressParameterSync = true
        simpleSettings = .defaults
        parameters = simpleSettings.toFilterParameters()
        suppressParameterSync = false
        scheduleFilterUpdate()
    }
    
    private func scheduleFilterUpdate() {
        debounceTask?.cancel()
        filterTask?.cancel()
        
        debounceTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            filterTask = Task { @MainActor in
                await applyFilter(with: parameters)
            }
        }
    }
    
    // MARK: - Video Controls
    
    private var videoControlsView: some View {
        VStack(spacing: 4) {
            // Time display
            HStack {
                Text(timeString(from: currentTime))
                    .font(.caption.monospacedDigit())
                    .foregroundColor(.secondary)
                Spacer()
                Text(timeString(from: videoDuration))
                    .font(.caption.monospacedDigit())
                    .foregroundColor(.secondary)
            }
            
            // Play/Pause button and Slider
            HStack(spacing: 12) {
                Button(action: togglePlayPause) {
                    Image(systemName: isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 40))
                        .foregroundColor(.green)
                }
                
                // Slider
                Slider(value: $currentTime, in: 0...max(videoDuration, 0.1)) { editing in
                    if !editing {
                        // Slider released - extract frame at new time
                        Task { @MainActor in
                            await updateFrame(at: currentTime)
                        }
                    }
                }
            }
            
            // Frame info
            if videoDuration > 0 {
                HStack {
                    Text("Frame: \(frameNumber) / \(totalFrames)")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                }
            }
        }
    }
    
    private var frameNumber: Int {
        guard frameRate > 0 else { return 0 }
        return Int(currentTime * frameRate) + 1
    }
    
    private var totalFrames: Int {
        guard frameRate > 0 else { return 0 }
        return Int(videoDuration * frameRate)
    }
    
    private func timeString(from seconds: Double) -> String {
        let mins = Int(seconds) / 60
        let secs = Int(seconds) % 60
        return String(format: "%d:%02d", mins, secs)
    }
    
    private func togglePlayPause() {
        guard videoDuration > 0 else {
            error = .imageLoadFailed  // Video metadata not loaded
            return
        }
        
        if isPlaying {
            playbackTask?.cancel()
            isPlaying = false
        } else {
            isPlaying = true
            playbackTask = Task { @MainActor in
                await playVideo()
            }
        }
    }
    
    @MainActor
    private func playVideo() async {
        let frameInterval = 1.0 / frameRate
        while isPlaying && currentTime < videoDuration {
            // Check if cancelled
            if Task.isCancelled {
                break
            }
            
            // Update time
            currentTime += frameInterval
            if currentTime >= videoDuration {
                currentTime = videoDuration
                isPlaying = false
            }
            
            // Extract and filter frame at current time
            await updateFrame(at: currentTime)
            
            // Wait for next frame
            try? await Task.sleep(nanoseconds: UInt64(frameInterval * 1_000_000_000))
        }
        isPlaying = false
    }
    
    @MainActor
    private func updateFrame(at time: Double) async {
        let cmTime = CMTime(seconds: time, preferredTimescale: 600)
        
        // Extract original frame
        if let originalFrame = await asset.extractFrame(at: cmTime) {
            originalImage = originalFrame
            
            // Apply filter to the frame with current filter options
            isFiltering = true
            do {
                let effectiveParams = parameters.withDepthCalculation()
                let previewFrame = scaledPreviewImageIfNeeded(originalFrame)
                let filtered = try await filterProcessor.processImage(previewFrame, parameters: effectiveParams, options: filterOptions)
                correctedImage = filtered
                    depthAwareFallbackActive = filterProcessor.depthAwareFallbackActive
            } catch {
                print("EditorView: Error filtering video frame: \(error)")
                correctedImage = nil
            }
            isFiltering = false
        }
    }
    
    @MainActor
    private func loadOriginalImage() async {
        loadGeneration += 1
        let currentLoad = loadGeneration
        
        func isStaleLoad() -> Bool {
            return currentLoad != loadGeneration
        }
        
        isLoading = true
        error = nil
        
        // For videos, load duration and frame rate first
        if asset.mediaType == .video {
            showProgress = true
            progressValue = 0.0
            progressMessage = "Loading video..."
            print("EditorView: Loading video metadata for asset \(asset.id)")
            
            // Timeout guard to avoid infinite spinner on device
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                guard currentLoad == loadGeneration else { return }
                if showProgress && isLoading {
                    print("EditorView: Video load timed out (\(progressMessage)) for asset \(asset.id)")
                    loadGeneration += 1 // invalidate stale load
                    progressMessage = "Timed out"
                    showProgress = false
                    isLoading = false
                    error = .imageLoadFailed
                }
            }
            
            // Load video metadata
            progressMessage = "Loading video metadata..."
            if let duration = await asset.getVideoDuration() {
                videoDuration = duration
            } else {
                error = .imageLoadFailed
                isLoading = false
                showProgress = false
                return
            }
            guard !isStaleLoad() else { return }
            
            if let rate = await asset.getVideoFrameRate() {
                frameRate = rate
            } else {
                // Frame rate failure is less critical - use default
                frameRate = 30
            }
            guard !isStaleLoad() else { return }
            
            // Load first frame at time 0
            progressMessage = "Extracting first frame..."
            let cmTime = CMTime(seconds: 0, preferredTimescale: 600)
            if let frame = await asset.extractFrame(at: cmTime) {
                originalImage = frame
                currentTime = 0
                
                // Apply filter to first frame
                progressMessage = "Applying filter..."
                await applyFilter(with: parameters)
            } else {
                error = .imageLoadFailed
            }
            guard !isStaleLoad() else { return }
            
            showProgress = false
            isLoading = false
        } else {
            // For photos, use existing logic
            print("EditorView: Loading photo for asset \(asset.id)")
            let image = await asset.loadFullImage()
            
            originalImage = image
            isLoading = false
            
            if originalImage != nil {
                await applyFilter(with: parameters)
            } else {
                print("EditorView: ERROR - Image is nil after loading")
                error = .imageLoadFailed
            }
        }
    }
    
    @MainActor
    private func applyFilter(with params: FilterParameters) async {
        guard let image = originalImage else {
            isFiltering = false
            return
        }
        
        // Apply depth-based calculation if depth is set
        let effectiveParams = params.withDepthCalculation()
        let filterInputImage = scaledPreviewImageIfNeeded(image)
        lastFilterWasDownscaled = asset.mediaType == .photo && filterInputImage.size != image.size
        
        // Show loading only for corrected image side
        isFiltering = true
        error = nil

        let showProgressForPhoto = asset.mediaType == .photo
        let previousShowProgress = showProgress
        if showProgressForPhoto && !showProgress {
            showProgress = true
            progressValue = 0.0
            progressMessage = "Processing photo..."
        }

        filterGeneration += 1
        let currentFilter = filterGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 45.0) {
            guard self.filterGeneration == currentFilter, self.isFiltering else { return }
            print("EditorView: Filter timed out (\(self.progressMessage))")
            self.filterGeneration += 1
            self.isFiltering = false
            if showProgressForPhoto {
                self.showProgress = false
            }
            self.error = .filterProcessingFailed
        }
        defer {
            if self.filterGeneration == currentFilter {
                self.filterGeneration += 1
            }
            if showProgressForPhoto {
                self.showProgress = previousShowProgress
            }
            self.isFiltering = false
        }
        
        do {
            let progressHandler: (@Sendable (String) -> Void)?
            if showProgress {
                progressHandler = { message in
                    DispatchQueue.main.async {
                        if self.showProgress {
                            self.progressMessage = message
                        }
                    }
                }
            } else {
                progressHandler = nil
            }
            
            let result = try await filterProcessor.processImage(
                filterInputImage,
                parameters: effectiveParams,
                options: filterOptions,
                progress: progressHandler
            )
            guard filterGeneration == currentFilter else { return }
            depthAwareFallbackActive = filterProcessor.depthAwareFallbackActive
            if showProgressForPhoto {
                showProgress = false
            }
            
            // Validate the result image is actually valid
            if result.size.width > 0 && result.size.height > 0,
               let cgImage = result.cgImage,
               cgImage.width > 0 && cgImage.height > 0 {
                correctedImage = result
            } else {
                print("❌ EditorView: ERROR - Result image is invalid!")
                correctedImage = nil
                self.error = .filterProcessingFailed
            }
        } catch {
            guard filterGeneration == currentFilter else { return }
            print("❌ EditorView: ERROR processing image: \(error)")
            correctedImage = nil
            self.error = .filterProcessingFailed
        }
        
    }

    @MainActor
    private func scaledPreviewImageIfNeeded(_ image: UIImage) -> UIImage {
        let maxDimension: CGFloat = 2048
        let width = image.size.width
        let height = image.size.height
        let maxCurrent = max(width, height)
        guard maxCurrent > maxDimension else {
            return image
        }
        
        let scale = maxDimension / maxCurrent
        let newSize = CGSize(width: width * scale, height: height * scale)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1.0 // Ensure pixel dimensions match newSize
        let renderer = UIGraphicsImageRenderer(size: newSize, format: format)
        let scaledImage = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: newSize))
        }
        
        print("EditorView: Downscaled preview from \(image.size) to \(newSize) (scale \(scaledImage.scale))")
        return scaledImage
    }

    
    private func saveCorrectedMedia() {
        Task { @MainActor in
            error = nil
            
            if asset.mediaType == .video {
                // Video processing with progress indicators
                
                // Dismiss advanced panel if open
                if showAdvancedControls {
                    showAdvancedControls = false
                    try? await Task.sleep(nanoseconds: 300_000_000)
                }
                
                // Ensure progress sheet isn't already showing
                if showProgress {
                    showProgress = false
                    // Small delay to ensure sheet dismissal
                    try? await Task.sleep(nanoseconds: 100_000_000) // 0.1 seconds
                }
                
                showProgress = true
                progressValue = 0.0
                progressMessage = "Preparing video..."
                
                do {
                    // Step 1: Process video with progress updates
                    let outputURL = try await videoProcessor.processVideo(
                        asset: asset.phAsset,
                        parameters: parameters,
                        options: filterOptions
                    ) { progress, message in
                        Task { @MainActor in
                            // VideoProcessor provides progress from 0.05 to 0.95 for processing stages
                            // The popup progress bar can reflect this directly
                            self.progressValue = progress
                            self.progressMessage = message
                        }
                    }
                    
                    // Step 2: Save video to Photos
                    progressValue = 0.95 // Visually indicate the saving step
                    progressMessage = "Saving to Photos..."
                    try await MediaManager.shared.saveVideo(from: outputURL)
                    
                    // Cleanup temp file
                    try? FileManager.default.removeItem(at: outputURL)
                    
                    // Complete
                    progressValue = 1.0
                    progressMessage = "Complete!"
                    
                    // Small delay to show completion
                    try? await Task.sleep(nanoseconds: 500_000_000) // 0.5 seconds
                    
                    showProgress = false
                    successMessage = "Video saved successfully!"
                    showSuccessToast = true
                } catch {
                    showProgress = false
                    if let videoError = error as? VideoProcessor.VideoProcessorError {
                        self.error = .videoProcessingFailed(videoError.localizedDescription)
                    } else {
                        self.error = .saveFailed(error.localizedDescription)
                    }
                }
            } else {
                // Photo saving
                guard let image = correctedImage else {
                    self.error = .saveFailed("No corrected image available")
                    return
                }
                
                do {
                    let effectiveParams = parameters.withDepthCalculation()
                    if lastFilterWasDownscaled, let fullRes = originalImage {
                        // Reprocess full-res for export quality
                        showProgress = true
                        progressValue = 0.0
                        progressMessage = "Processing full-resolution photo..."
                        
                        let progressHandler: (@Sendable (String) -> Void) = { message in
                            DispatchQueue.main.async {
                                if self.showProgress {
                                    self.progressMessage = message
                                }
                            }
                        }
                        
                        let fullResResult = try await filterProcessor.processImage(
                            fullRes,
                            parameters: effectiveParams,
                            options: filterOptions,
                            progress: progressHandler
                        )
                        progressMessage = "Saving to Photos..."
                        try await MediaManager.shared.savePhoto(fullResResult)
                        showProgress = false
                    } else {
                        try await MediaManager.shared.savePhoto(image)
                    }
                    successMessage = "Photo saved successfully!"
                    showSuccessToast = true
                } catch {
                    showProgress = false
                    self.error = .saveFailed(error.localizedDescription)
                }
            }
        }
    }
}

struct PreviewImageView: View {
    let image: UIImage?
    let title: String
    let isLoading: Bool
    let mediaType: MediaType
    
    init(image: UIImage?, title: String, isLoading: Bool, mediaType: MediaType = .photo) {
        self.image = image
        self.title = title
        self.isLoading = isLoading
        self.mediaType = mediaType
    }
    
    var body: some View {
        ZStack {
            Color(.systemGray6)
            
            if let image = image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
            } else if isLoading {
                VStack {
                    ProgressView()
                    Text("Loading \(mediaType == .video ? "video" : "image")...")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .padding(.top, 8)
                }
            } else {
                VStack {
                    Image(systemName: mediaType == .video ? "video" : "photo")
                        .font(.largeTitle)
                        .foregroundColor(.gray)
                    Text(mediaType == .video ? "No video frame" : "No image")
                        .foregroundColor(.gray)
                }
            }
            
            VStack {
                HStack {
                    Text(title)
                        .font(.headline)
                        .padding(8)
                        .background(Color(.systemBackground).opacity(0.8))
                        .cornerRadius(8)
                    Spacer()
                }
                .padding()
                Spacer()
            }
        }
    }
}

