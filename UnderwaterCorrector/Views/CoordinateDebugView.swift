//
//  CoordinateDebugView.swift
//  UnderwaterCorrector
//
//  DEBUG: View to inspect coordinate spaces and view hierarchy
//

import SwiftUI

struct CoordinateDebugView: View {
    @State private var safeAreaInsets: EdgeInsets = .init()
    @State private var windowSize: CGSize = .zero
    @State private var screenSize: CGSize = .zero
    @State private var viewFrame: CGRect = .zero
    
    var body: some View {
        GeometryReader { geometry in
            VStack(alignment: .leading, spacing: 8) {
                Text("DEBUG: Coordinate Space Info")
                    .font(.headline)
                    .padding()
                
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        Group {
                            Text("Safe Area Insets:")
                                .font(.subheadline)
                                .fontWeight(.semibold)
                            Text("Top: \(safeAreaInsets.top)")
                            Text("Bottom: \(safeAreaInsets.bottom)")
                            Text("Leading: \(safeAreaInsets.leading)")
                            Text("Trailing: \(safeAreaInsets.trailing)")
                        }
                        .font(.caption)
                        .monospacedDigit()
                        
                        Divider()
                        
                        Group {
                            Text("GeometryReader Size:")
                                .font(.subheadline)
                                .fontWeight(.semibold)
                            Text("Width: \(geometry.size.width)")
                            Text("Height: \(geometry.size.height)")
                        }
                        .font(.caption)
                        .monospacedDigit()
                        
                        Divider()
                        
                        Group {
                            Text("Window Size:")
                                .font(.subheadline)
                                .fontWeight(.semibold)
                            Text("Width: \(windowSize.width)")
                            Text("Height: \(windowSize.height)")
                        }
                        .font(.caption)
                        .monospacedDigit()
                        
                        Divider()
                        
                        Group {
                            Text("Screen Size:")
                                .font(.subheadline)
                                .fontWeight(.semibold)
                            Text("Width: \(screenSize.width)")
                            Text("Height: \(screenSize.height)")
                        }
                        .font(.caption)
                        .monospacedDigit()
                    }
                    .padding()
                }
            }
            .background(Color(.systemGray6))
            .cornerRadius(10)
            .padding()
            .onAppear {
                updateDebugInfo(geometry: geometry)
            }
            .onChange(of: geometry.size) { _, _ in
                updateDebugInfo(geometry: geometry)
            }
        }
    }
    
    private func updateDebugInfo(geometry: GeometryProxy) {
        safeAreaInsets = geometry.safeAreaInsets
        windowSize = geometry.size
        
        if let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene {
            screenSize = windowScene.screen.bounds.size
        }
        
        print("""
        ═══════════════════════════════════════════
        DEBUG: Coordinate Space Information
        ═══════════════════════════════════════════
        Safe Area Insets:
          Top: \(safeAreaInsets.top)
          Bottom: \(safeAreaInsets.bottom)
          Leading: \(safeAreaInsets.leading)
          Trailing: \(safeAreaInsets.trailing)
        
        GeometryReader Size:
          Width: \(geometry.size.width)
          Height: \(geometry.size.height)
        
        Screen Size:
          Width: \(screenSize.width)
          Height: \(screenSize.height)
        
        ═══════════════════════════════════════════
        """)
    }
}

// MARK: - View Hierarchy Debug Helper
extension View {
    func debugCoordinateSpace() -> some View {
        self.background(
            GeometryReader { geometry in
                Color.clear
                    .preference(key: ViewFrameKey.self, value: geometry.frame(in: .global))
            }
        )
        .onPreferenceChange(ViewFrameKey.self) { frame in
            print("DEBUG: View frame in global coordinate space: \(frame)")
        }
    }
}

struct ViewFrameKey: PreferenceKey {
    static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        value = nextValue()
    }
}

