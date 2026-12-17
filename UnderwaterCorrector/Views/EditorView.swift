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
import CoreImage

struct EditorView: View {
    let asset: MediaAsset
    private let filterProcessor = FilterProcessor.shared
    @StateObject private var videoProcessor: VideoProcessor
    @StateObject private var frameExtractor: VideoFrameExtractor
    @State private var simpleSettings = SimpleFilterSettings.defaults
    @State private var parameters: FilterParameters
    @State private var filterOptions = FilterOptions.default
    @State private var originalImage: UIImage?
    @State private var fullResolutionImage: UIImage?
    @State private var correctedImage: UIImage?
    @State private var isLoading = false
    @State private var isFiltering = false
    @State private var controlsExpanded = true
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
    
    // Semantic mask debug (Phase 1)
    @State private var showSemanticMaskOverlay = false
    @State private var semanticMaskOverlay: UIImage?
    @State private var semanticMaskStatus: String?
    @State private var isGeneratingSemanticMask = false
    @State private var semanticMaskTask: Task<Void, Never>?
    @State private var semanticRawMask: CIImage?
    @State private var semanticFeatheredMask: CIImage?
    @State private var semanticMaskSmoother = SemanticMaskTemporalSmoother()
    @State private var lastVideoMaskKeyframeTime: Double = -1
    private let videoMaskKeyframeInterval: Double = 0.5
    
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
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button(action: toggleSemanticMaskOverlay) {
                    Image(systemName: showSemanticMaskOverlay
                          ? "person.and.background.dotted.fill"
                          : "person.and.background.dotted")
                }
                .buttonStyle(.bordered)
                .tint(showSemanticMaskOverlay ? .green : .primary)
                .disabled(originalImage == nil)
                .accessibilityLabel(showSemanticMaskOverlay ? "Hide mask overlay" : "Show mask overlay")

                Button(action: {
                    guard originalImage != nil else { return }
                    semanticMaskTask = Task { @MainActor in
                        await generateSemanticMask()
                        if filterOptions.enableSemanticDualPipeline {
                            scheduleFilterUpdate()
                        }
                    }
                }) {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(originalImage == nil || isGeneratingSemanticMask)
                .accessibilityLabel("Regenerate mask")

                Button(action: { showHelp = true }) {
                    Image(systemName: "questionmark.circle")
                }
                .accessibilityLabel("Help")

                if onSaveTrigger != nil {
                    Button(action: { onSaveTrigger?.wrappedValue = true }) {
                        Text("Save to Photos")
                    }
                    .buttonStyle(.borderedProminent)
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
        .onChange(of: asset.id) { _, _ in
            // Cancel previous tasks
            loadTask?.cancel()
            filterTask?.cancel()
            // Reset images when asset changes
            originalImage = nil
            fullResolutionImage = nil
            correctedImage = nil
            semanticMaskOverlay = nil
            semanticMaskStatus = nil
            semanticFeatheredMask = nil
            semanticRawMask = nil
            semanticMaskSmoother.reset()
            lastVideoMaskKeyframeTime = -1
            showSemanticMaskOverlay = false
            semanticMaskTask?.cancel()
            loadTask = Task { @MainActor in
                await loadOriginalImage()
            }
        }
        .onChange(of: simpleSettings) { _, newSettings in
            suppressParameterSync = true
            parameters = newSettings.toFilterParameters()
            filterOptions = newSettings.toFilterOptions(base: filterOptions)
            suppressParameterSync = false
            if semanticRawMask != nil {
                rebuildSemanticCompositeMask()
            }
            scheduleFilterUpdate()
        }
        .onChange(of: parameters) { _, newParams in
            if !suppressParameterSync {
                suppressParameterSync = true
                simpleSettings = SimpleFilterSettings.from(newParams)
                suppressParameterSync = false
                scheduleFilterUpdate()
            }
        }
        .onChange(of: filterOptions.enableSemanticMaskRefinement) { _, _ in
            if semanticRawMask != nil {
                rebuildSemanticCompositeMask()
            }
            scheduleFilterUpdate()
        }
        .onChange(of: filterOptions.enableSemanticDualPipeline) { _, dualOn in
            if !dualOn {
                simpleSettings.syncFromDepthCurve()
                parameters = simpleSettings.toFilterParameters()
            }
            scheduleFilterUpdate()
        }
        .onChange(of: filterOptions) { _, _ in
            scheduleFilterUpdate()
        }
        .onChange(of: currentTime) { _, newValue in
            // When time changes programmatically (during playback), update frame
            // Slider drags are handled separately in onEditingChanged
            if asset.mediaType == .video && isPlaying {
                Task { @MainActor in
                    await updateFrame(at: newValue)
                }
            }
        }
        .onChange(of: onSaveTrigger?.wrappedValue ?? false) { _, newValue in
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
            semanticMaskTask?.cancel()
            showProgress = false
            isFiltering = false
        }
    }
    
    // MARK: - Layout Builders
    
    @ViewBuilder
    private func editorLayout(for size: CGSize) -> some View {
        HStack(spacing: 0) {
            CollapsibleLeftRail(isExpanded: $controlsExpanded, expandedWidth: 400) {
                SimpleControlsView(
                    settings: $simpleSettings,
                    filterOptions: $filterOptions,
                    depthAwareFallbackActive: depthAwareFallbackActive,
                    onReset: resetSimpleSettings,
                    onShowPresets: { showPresets = true }
                )
            }
            
            ZStack(alignment: .bottom) {
                BeforeAfterSplitView(
                    originalImage: originalImage,
                    correctedImage: correctedImage,
                    isLoadingOriginal: isLoading,
                    isProcessing: isFiltering,
                    semanticMaskOverlay: semanticMaskOverlay,
                    showsSemanticMaskOverlay: showSemanticMaskOverlay
                )
                
                semanticMaskStatusView
                    .padding(.top, 12)
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                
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
    
    @ViewBuilder
    private var semanticMaskStatusView: some View {
        if isGeneratingSemanticMask {
            Label("Analyzing subjects…", systemImage: "brain")
                .font(.caption.weight(.medium))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.ultraThinMaterial, in: Capsule())
        } else if let semanticMaskStatus {
            Label(semanticMaskStatus, systemImage: "person.and.background.dotted")
                .font(.caption.weight(.medium))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.ultraThinMaterial, in: Capsule())
        }
    }
    
    @MainActor
    private func toggleSemanticMaskOverlay() {
        guard originalImage != nil else { return }

        if showSemanticMaskOverlay {
            showSemanticMaskOverlay = false
            return
        }

        showSemanticMaskOverlay = true
        if semanticRawMask != nil {
            rebuildSemanticCompositeMask()
        } else {
            semanticMaskTask = Task { @MainActor in
                await generateSemanticMask()
            }
        }
    }

    private func resetSimpleSettings() {
        suppressParameterSync = true
        simpleSettings = .defaults
        parameters = simpleSettings.toFilterParameters()
        filterOptions = simpleSettings.toFilterOptions(base: filterOptions)
        suppressParameterSync = false
        if semanticRawMask != nil {
            rebuildSemanticCompositeMask()
        }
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
            fullResolutionImage = originalFrame
            originalImage = processingImage(from: originalFrame)
            
            if asset.mediaType == .video, filterOptions.enableSemanticDualPipeline {
                await updateVideoSemanticMaskKeyframe(for: originalImage!, at: time)
            }
            
            isFiltering = true
            if filterOptions.enableSemanticDualPipeline, semanticRawMask != nil {
                rebuildSemanticCompositeMask()
            }
            do {
                let filtered = try await filterProcessor.processImage(
                    originalImage!,
                    parameters: parameters,
                    options: filterOptions,
                    semanticMask: semanticRawMask,
                    semanticCompositeMask: semanticFeatheredMask
                )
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
                fullResolutionImage = frame
                originalImage = processingImage(from: frame)
                currentTime = 0
                
                progressMessage = "Applying filter..."
                if filterOptions.enableSemanticDualPipeline {
                    await generateSemanticMask()
                }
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
            fullResolutionImage = image
            originalImage = image.map { processingImage(from: $0) }
            isLoading = false
            
            if originalImage != nil {
                if filterOptions.enableSemanticDualPipeline {
                    await generateSemanticMask()
                }
                await applyFilter(with: parameters)
            } else {
                print("EditorView: ERROR - Image is nil after loading")
                error = .imageLoadFailed
            }
        }
    }
    
    @MainActor
    private func generateSemanticMask() async {
        semanticMaskTask?.cancel()
        isGeneratingSemanticMask = true
        semanticMaskOverlay = nil
        semanticMaskStatus = nil
        
        let generation = loadGeneration
        guard let maskInput = originalImage else {
            isGeneratingSemanticMask = false
            return
        }
        
        defer {
            if generation == loadGeneration {
                isGeneratingSemanticMask = false
            }
        }
        
        do {
            let result = try await SemanticMaskProvider.shared.generateMask(from: maskInput)
            guard !Task.isCancelled, generation == loadGeneration else { return }
            
            semanticRawMask = result.mask
            rebuildSemanticCompositeMask(source: maskInput)
            let countLabel = result.source == .foregroundInstance
                ? "\(result.instanceCount) subject(s)"
                : result.source.statusLabel
            semanticMaskStatus = "\(countLabel) · \(Int(result.generationTimeMs))ms"
        } catch SemanticMaskError.noForegroundFound {
            guard generation == loadGeneration else { return }
            semanticMaskSmoother.reset()
            semanticFeatheredMask = nil
            semanticRawMask = nil
            semanticMaskStatus = "Open water · background only"
            print("SemanticMaskProvider: no foreground — background pipeline only")
        } catch {
            guard generation == loadGeneration else { return }
            semanticFeatheredMask = nil
            semanticRawMask = nil
            semanticMaskStatus = "Mask analysis failed"
            print("SemanticMaskProvider: \(error.localizedDescription)")
        }
    }

    /// Regenerates Vision masks on a fixed interval during video scrub/playback, with EMA smoothing.
    @MainActor
    private func updateVideoSemanticMaskKeyframe(for image: UIImage, at time: Double) async {
        let needsKeyframe = semanticRawMask == nil
            || lastVideoMaskKeyframeTime < 0
            || abs(time - lastVideoMaskKeyframeTime) >= videoMaskKeyframeInterval

        guard needsKeyframe else { return }

        do {
            let result = try await SemanticMaskProvider.shared.generateMask(from: image)
            guard image.cgImage != nil else { return }
            let extent = CGRect(origin: .zero, size: image.pixelSize)
            semanticRawMask = semanticMaskSmoother.integrate(newMask: result.mask, extent: extent)
            lastVideoMaskKeyframeTime = time
            rebuildSemanticCompositeMask(source: image)
            let countLabel = result.source == .foregroundInstance
                ? "\(result.instanceCount) subject(s)"
                : result.source.statusLabel
            semanticMaskStatus = "Video mask · \(countLabel) @ \(String(format: "%.1f", time))s"
        } catch SemanticMaskError.noForegroundFound {
            semanticMaskSmoother.reset()
            semanticRawMask = nil
            semanticFeatheredMask = nil
            semanticMaskOverlay = nil
            lastVideoMaskKeyframeTime = time
            semanticMaskStatus = "Open water · background only"
        } catch {
            print("SemanticMaskProvider (video keyframe): \(error.localizedDescription)")
        }
    }

    @MainActor
    private func rebuildSemanticCompositeMask(source image: UIImage? = nil) {
        guard let rawMask = semanticRawMask else {
            semanticMaskOverlay = nil
            semanticFeatheredMask = nil
            return
        }
        let maskInput = image ?? originalImage ?? fullResolutionImage
        guard let maskInput, let ciSource = maskInput.ciImageForPipeline() else {
            print("EditorView: unable to build mask overlay — missing pipeline image")
            return
        }

        let composite = SemanticMaskProvider.compositeMask(
            from: ciSource,
            rawMask: rawMask,
            refineMask: filterOptions.enableSemanticMaskRefinement
        )
        semanticFeatheredMask = composite
        if showSemanticMaskOverlay {
            semanticMaskOverlay = SemanticMaskProvider.shared.makeDebugOverlay(
                source: maskInput,
                mask: composite
            )
        }
    }
    
    @MainActor
    private func applyFilter(with params: FilterParameters) async {
        guard let image = originalImage else {
            isFiltering = false
            return
        }
        
        // Parameters come straight from the simple/advanced UI. Do not run
        // withDepthCalculation() here: its ±5 snap-to-auto tolerance created
        // dead zones in the Water Temp / Tint / Contrast sliders.
        let effectiveParams = params
        let filterInputImage = image
        lastFilterWasDownscaled = asset.mediaType == .photo
            && fullResolutionImage != nil
            && fullResolutionImage!.pixelSize != filterInputImage.pixelSize
        
        // Show loading only for corrected image side (no blocking progress sheet for preview)
        isFiltering = true
        error = nil

        filterGeneration += 1
        let currentFilter = filterGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 45.0) {
            guard self.filterGeneration == currentFilter, self.isFiltering else { return }
            print("EditorView: Filter timed out")
            self.filterGeneration += 1
            self.isFiltering = false
            self.error = .filterProcessingFailed
        }
        defer {
            if self.filterGeneration == currentFilter {
                self.filterGeneration += 1
            }
            self.isFiltering = false
        }
        
        if filterOptions.enableSemanticDualPipeline, semanticRawMask != nil {
            rebuildSemanticCompositeMask()
        }

        do {
            let result = try await filterProcessor.processImage(
                filterInputImage,
                parameters: effectiveParams,
                options: filterOptions,
                semanticMask: semanticRawMask,
                semanticCompositeMask: semanticFeatheredMask
            )
            guard filterGeneration == currentFilter else { return }
            depthAwareFallbackActive = filterProcessor.depthAwareFallbackActive
            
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

    /// Preview-sized working copy (long edge ≤ 2048 px) for interactive slider updates.
    /// Export re-runs the filter on `fullResolutionImage` at native size.
    @MainActor
    private func processingImage(from image: UIImage) -> UIImage {
        image.normalizedUp(maxPixelDimension: 2048)
    }

    @MainActor
    private func scaledPreviewImageIfNeeded(_ image: UIImage) -> UIImage {
        processingImage(from: image)
    }

    
    private func saveCorrectedMedia() {
        Task { @MainActor in
            error = nil
            
            if asset.mediaType == .video {
                // Video processing with progress indicators
                if showProgress {
                    showProgress = false
                    try? await Task.sleep(nanoseconds: 100_000_000)
                }
                
                showProgress = true
                progressValue = 0.0
                progressMessage = "Preparing video..."
                
                do {
                    // Step 1: Process video with progress updates
                    let outputURL = try await videoProcessor.processVideo(
                        asset: asset,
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
                    let effectiveParams = parameters
                    if lastFilterWasDownscaled, let fullRes = fullResolutionImage {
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
                        
                        // Orientation-normalise only. Do NOT reuse processingImage(from:) here:
                        // it caps the long edge at 2048 px for the live preview, which is what
                        // made exports come out at a fraction of the original resolution.
                        let exportImage = fullRes.normalizedUp()
                        
                        let fullResResult = try await filterProcessor.processImage(
                            exportImage,
                            parameters: effectiveParams,
                            options: filterOptions,
                            semanticMask: semanticRawMask,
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

