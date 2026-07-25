//
//  BeforeAfterSplitView.swift
//  UnderwaterCorrector
//
//  Draggable before/after split compare (adapted from Mjölnir SimpleFilterView).
//

import SwiftUI

struct BeforeAfterSplitView: View {
    let originalImage: UIImage?
    let correctedImage: UIImage?
    let isLoadingOriginal: Bool
    let isProcessing: Bool
    var semanticMaskOverlay: UIImage?
    var showsSemanticMaskOverlay: Bool = false
    
    @State private var sliderPosition: CGFloat = 0.5
    
    var body: some View {
        ZStack {
            Color.black
            
            if originalImage != nil || correctedImage != nil {
                splitImageView
            } else if isLoadingOriginal {
                ProgressView("Loading…")
                    .foregroundStyle(.white)
            } else {
                emptyStateView
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    
    private var splitImageView: some View {
        GeometryReader { geo in
            ZStack {
                if let after = correctedImage {
                    Image(uiImage: after)
                        .resizable()
                        .scaledToFit()
                        .frame(width: geo.size.width, height: geo.size.height)
                } else if isProcessing, let source = originalImage {
                    Image(uiImage: source)
                        .resizable()
                        .scaledToFit()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .overlay(Color.black.opacity(0.25))
                } else if let source = originalImage {
                    Image(uiImage: source)
                        .resizable()
                        .scaledToFit()
                        .frame(width: geo.size.width, height: geo.size.height)
                }
                
                if let source = originalImage {
                    Image(uiImage: source)
                        .resizable()
                        .scaledToFit()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipShape(
                            Rectangle()
                                .offset(x: -(geo.size.width * (1 - sliderPosition)))
                        )
                }
                
                dividerOverlay(in: geo)
                labelOverlay

                if showsSemanticMaskOverlay, let overlay = semanticMaskOverlay {
                    Image(uiImage: overlay)
                        .resizable()
                        .scaledToFit()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .allowsHitTesting(false)
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let newPos = value.location.x / geo.size.width
                        sliderPosition = min(max(newPos, 0.02), 0.98)
                    }
            )
        }
    }
    
    private var labelOverlay: some View {
        VStack {
            HStack {
                Text("Before")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.black.opacity(0.55), in: Capsule())
                    .foregroundStyle(.white)
                Spacer()
                Text("After")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.black.opacity(0.55), in: Capsule())
                    .foregroundStyle(.white)
            }
            .padding(12)
            Spacer()
        }
    }
    
    private func dividerOverlay(in geo: GeometryProxy) -> some View {
        let x = geo.size.width * sliderPosition
        
        return ZStack {
            Rectangle()
                .fill(Color.white.opacity(0.9))
                .frame(width: 2)
                .offset(x: x - geo.size.width / 2)
            
            Circle()
                .fill(Color.white)
                .frame(width: 36, height: 36)
                .shadow(color: .black.opacity(0.35), radius: 4, x: 0, y: 2)
                .overlay(
                    HStack(spacing: 2) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 9, weight: .bold))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .bold))
                    }
                    .foregroundStyle(.black.opacity(0.55))
                )
                .offset(x: x - geo.size.width / 2)
        }
    }
    
    private var emptyStateView: some View {
        VStack(spacing: 12) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 48, weight: .ultraLight))
                .foregroundStyle(.white.opacity(0.35))
            Text("No preview")
                .foregroundStyle(.white.opacity(0.55))
        }
    }
}
