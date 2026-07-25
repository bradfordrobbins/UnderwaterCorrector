//
//  ErrorHandling.swift
//  UnderwaterCorrector
//
//  User-friendly error messages and alerts
//

import SwiftUI
import Foundation

enum AppError: LocalizedError, Equatable {
    case imageLoadFailed
    case iCloudAccessDenied
    case videoProcessingFailed(String)
    case saveFailed(String)
    case filterProcessingFailed
    
    static func == (lhs: AppError, rhs: AppError) -> Bool {
        switch (lhs, rhs) {
        case (.imageLoadFailed, .imageLoadFailed),
             (.iCloudAccessDenied, .iCloudAccessDenied),
             (.filterProcessingFailed, .filterProcessingFailed):
            return true
        case (.videoProcessingFailed(let lhsMsg), .videoProcessingFailed(let rhsMsg)),
             (.saveFailed(let lhsMsg), .saveFailed(let rhsMsg)):
            return lhsMsg == rhsMsg
        default:
            return false
        }
    }
    
    var errorDescription: String? {
        switch self {
        case .imageLoadFailed:
            return "Unable to load image. The file may be corrupted or unavailable."
        case .iCloudAccessDenied:
            return "iCloud photo access was denied. Please check your iCloud settings or use a photo stored on this device."
        case .videoProcessingFailed(let details):
            return "Video processing failed: \(details)"
        case .saveFailed(let details):
            return "Failed to save: \(details)"
        case .filterProcessingFailed:
            return "Filter processing failed. Please try again."
        }
    }
    
    var recoverySuggestion: String? {
        switch self {
        case .imageLoadFailed:
            return "Try selecting a different photo or video."
        case .iCloudAccessDenied:
            return "You can download the photo to this device first, or grant iCloud access when prompted."
        case .videoProcessingFailed:
            return "The video may be too large or in an unsupported format."
        case .saveFailed:
            return "Make sure you have enough storage space and that Photos permission is granted."
        case .filterProcessingFailed:
            return "Try adjusting the filter settings or selecting a different image."
        }
    }
}

struct ErrorAlert: ViewModifier {
    @Binding var error: AppError?
    @State private var isPresented = false
    
    func body(content: Content) -> some View {
        content
            .alert("Error", isPresented: $isPresented, presenting: error) { error in
                Button("OK", role: .cancel) {
                    self.error = nil
                }
            } message: { error in
                VStack(alignment: .leading, spacing: 8) {
                    Text(error.errorDescription ?? "An unknown error occurred")
                    if let suggestion = error.recoverySuggestion {
                        Text(suggestion)
                            .font(.caption)
                    }
                }
            }
            .onChange(of: error) { _, newError in
                isPresented = newError != nil
            }
    }
}

struct SuccessToast: View {
    let message: String
    @Binding var isPresented: Bool
    
    var body: some View {
        VStack {
            Spacer()
            HStack {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundColor(.green)
                Text(message)
                    .foregroundColor(.primary)
                Spacer()
            }
            .padding()
            .background(Color(.systemBackground))
            .cornerRadius(10)
            .shadow(radius: 10)
            .padding()
        }
        .opacity(isPresented ? 1 : 0)
        .animation(.easeInOut(duration: 0.3), value: isPresented)
        .onChange(of: isPresented) { _, newValue in
            if newValue {
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                    withAnimation {
                        isPresented = false
                    }
                }
            }
        }
    }
}

extension View {
    func errorAlert(error: Binding<AppError?>) -> some View {
        modifier(ErrorAlert(error: error))
    }
}

