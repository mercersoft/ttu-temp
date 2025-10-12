# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

TTUStudio is a macOS application built with SwiftUI for analyzing tennis stroke techniques. The application allows users to load video files (MOV format) and visualize analysis metrics synchronized with video playback.

## Architecture

**Main Components:**

- `TTUStudioApp.swift` - Main app entry point with `@main` attribute
- `ContentView.swift` - Root view with 60/40 split layout (video top, analysis chart bottom)
- `VideoPlayerViewModel.swift` - `@Observable` class managing AVPlayer state, playback controls, and time synchronization
- `VideoPlayerView.swift` - Video display component using AVKit's VideoPlayer
- `VideoControlsView.swift` - Comprehensive video controls (play/pause, timeline slider, frame stepping, speed control, file loading)
- `AnalysisChartView.swift` - Custom SwiftUI chart with time axis (x: 0 to duration) and value axis (y: 0-1), includes synchronized vertical line indicator

**Data Flow:**
- VideoPlayerViewModel is the single source of truth for playback state
- Current time and duration are published via @Observable to synchronize the chart
- All video controls modify the shared view model
- Chart vertical line position is calculated from `currentTime / duration`

**Project Configuration:**
- Bundle ID: `com.mercersoft.ttu.studio.TTUStudio`
- macOS deployment target: 26.0
- Swift 5.0 with modern concurrency features enabled (`@MainActor`, Swift 6 concurrency model)
- App Sandbox and Hardened Runtime are enabled
- Required frameworks: SwiftUI, AVFoundation, AVKit, Combine, UniformTypeIdentifiers

## Development Commands

### Building and Running
```bash
# Open project in Xcode (recommended)
open TTUStudio/TTUStudio.xcodeproj

# Build from command line
xcodebuild -project TTUStudio/TTUStudio.xcodeproj -scheme TTUStudio -configuration Debug build

# Build for Release
xcodebuild -project TTUStudio/TTUStudio.xcodeproj -scheme TTUStudio -configuration Release build

# Clean build artifacts
xcodebuild -project TTUStudio/TTUStudio.xcodeproj -scheme TTUStudio clean
```

### Running the App
The app is best run through Xcode using Cmd+R, which provides debugging support and SwiftUI preview functionality.

## Swift Features

The project uses modern Swift features:
- **Swift Concurrency**: `SWIFT_APPROACHABLE_CONCURRENCY = YES` with `@MainActor` isolation
- **Observable Macro**: Using `@Observable` for state management (replacing ObservableObject)
- **Main Actor Isolation**: `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`
- **Member Import Visibility**: Upcoming Swift feature enabled
- **String Catalog**: Symbol generation enabled for localization

## Security and Sandboxing

The app has App Sandbox enabled with:
- User-selected files access set to readonly (allows video file loading via NSOpenPanel)
- Hardened Runtime enabled
- App Groups registered

## Video Playback Features

**Implemented Controls:**
- Play/Pause (Spacebar shortcut)
- Timeline scrubbing via slider
- Frame-by-frame stepping (Left/Right arrow shortcuts)
- Playback speed control (0.25x - 2.0x)
- Time display with centisecond precision (MM:SS.CC format)
- Video file loading via NSOpenPanel (MOV/QuickTime files)

**Key Implementation Details:**
- AVPlayer time observation at ~60fps (0.016s intervals) for smooth updates
- Seek with zero tolerance for frame-accurate positioning
- Frame stepping assumes 30fps (configurable in VideoPlayerViewModel)

## Extending Analysis Capabilities

To add new metrics to the analysis chart:

1. **Add metric data to VideoPlayerViewModel**: Store time-series data as `[Double]` arrays
2. **Update AnalysisChartView**: Add Path rendering for metric plots in the chart area
3. **Synchronization**: The vertical line indicator automatically updates based on `currentTime`

Example: To plot a velocity metric over time, add the data points to the view model and render them as a line chart using SwiftUI Path between the grid and the vertical indicator layers.
