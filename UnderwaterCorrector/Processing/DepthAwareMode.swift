//
//  DepthAwareMode.swift
//  UnderwaterCorrector
//

import Foundation

enum DepthAwareMode: Sendable {
    /// Heuristic blue-lock / saturation-lock / green-limit clamps for single-pipeline mode.
    case legacyHeuristic
    /// Foreground path: semantic mask protects water — allow aggressive red restoration.
    case foregroundAggressive
}
