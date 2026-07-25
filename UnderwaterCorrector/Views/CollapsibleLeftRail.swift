//
//  CollapsibleLeftRail.swift
//  UnderwaterCorrector
//
//  Adapted from Mjölnir — left-anchored expand/collapse control rail.
//

import SwiftUI

struct CollapsibleLeftRail<Content: View>: View {
    @Binding var isExpanded: Bool
    
    var expandedWidth: CGFloat = 320
    var collapsedWidth: CGFloat = 36
    var background: Color = Color(.systemGroupedBackground)
    
    @ViewBuilder var content: () -> Content
    
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    
    var body: some View {
        ZStack(alignment: .topTrailing) {
            background
                .ignoresSafeArea(edges: [.bottom, .leading])
            
            if isExpanded {
                content()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(.trailing, collapsedWidth)
                    .transition(.opacity)
            }
            
            handle
                .frame(width: collapsedWidth, alignment: .center)
                .frame(maxHeight: .infinity)
        }
        .frame(width: isExpanded ? expandedWidth : collapsedWidth)
        .clipped()
        .overlay(alignment: .trailing) {
            Divider()
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: isExpanded)
    }
    
    private var handle: some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
                isExpanded.toggle()
            }
        } label: {
            VStack {
                Spacer()
                ZStack {
                    Capsule(style: .continuous)
                        .fill(.thinMaterial)
                        .frame(width: 24, height: 56)
                        .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
                    Image(systemName: isExpanded ? "chevron.left" : "chevron.right")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.primary)
                }
                Spacer()
            }
            .frame(width: collapsedWidth)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isExpanded ? "Hide filter controls" : "Show filter controls")
    }
}

struct CollapsibleRightRail<Content: View>: View {
    @Binding var isExpanded: Bool
    
    var expandedWidth: CGFloat = 320
    var collapsedWidth: CGFloat = 36
    var background: Color = Color(.systemGroupedBackground)
    
    @ViewBuilder var content: () -> Content
    
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    
    var body: some View {
        ZStack(alignment: .topLeading) {
            background
                .ignoresSafeArea(edges: [.bottom, .trailing])
            
            if isExpanded {
                content()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(.leading, collapsedWidth)
                    .transition(.opacity)
            }
            
            handle
                .frame(width: collapsedWidth, alignment: .center)
                .frame(maxHeight: .infinity)
        }
        .frame(width: isExpanded ? expandedWidth : collapsedWidth)
        .clipped()
        .overlay(alignment: .leading) {
            Divider()
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: isExpanded)
    }
    
    private var handle: some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
                isExpanded.toggle()
            }
        } label: {
            VStack {
                Spacer()
                ZStack {
                    Capsule(style: .continuous)
                        .fill(.thinMaterial)
                        .frame(width: 24, height: 56)
                        .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
                    Image(systemName: isExpanded ? "chevron.right" : "chevron.left")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.primary)
                }
                Spacer()
            }
            .frame(width: collapsedWidth)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isExpanded ? "Hide advanced controls" : "Show advanced controls")
    }
}
