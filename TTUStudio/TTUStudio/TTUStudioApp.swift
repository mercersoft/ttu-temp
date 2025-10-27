//
//  TTUStudioApp.swift
//  TTUStudio
//
//  Application entry point for TTUStudio.
//
//  PURPOSE:
//  TTUStudio is a macOS GUI application for interactive tennis stroke analysis.
//  Provides real-time video playback with synchronized pose detection visualization
//  and multi-feature analysis charts.
//
//  FEATURES:
//  - Load and play tennis videos (MOV/QuickTime format)
//  - Real-time pose detection using Apple Vision framework
//  - Automatic swing detection via acceleration + wrist Y peak matching
//  - Synchronized chart display of wrist features (position, velocity, acceleration)
//  - Interactive timeline scrubbing and frame stepping
//  - Variable playback speed (0.25x - 2.0x)
//  - Joint visibility controls for custom skeleton display
//
//  ARCHITECTURE:
//  - SwiftUI-based UI with @Observable view models
//  - TTUCore framework: All detection/analysis logic (shared with TTUConsole)
//  - AVFoundation: Video playback
//  - Vision framework: Pose detection
//

import SwiftUI

/// Main application entry point
/// @main designates this as the app's starting point
@main
struct TTUStudioApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
