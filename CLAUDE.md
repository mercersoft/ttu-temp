# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

TTUStudio is a macOS application built with SwiftUI for analyzing tennis stroke techniques. The application allows users to load video files (MOV format) and visualize analysis metrics synchronized with video playback.

## Architecture

**Main Components:**

- `TTUStudioApp.swift` - Main app entry point with `@main` attribute
- `ContentView.swift` - Root view with 60/40 split layout (video top, analysis chart bottom)
- `VideoPlayerViewModel.swift` - `@Observable` class managing AVPlayer state, playback controls, time synchronization, and pose detection orchestration
- `VideoPlayerView.swift` - Custom video player with AVPlayerLayer and skeleton overlay support
- `VideoControlsView.swift` - Comprehensive video controls (play/pause, timeline slider, frame stepping, speed control, file loading, skeleton toggle)
- `AnalysisChartView.swift` - Custom SwiftUI chart with time axis (x: 0 to duration) and value axis (y: 0-1), includes synchronized vertical line indicator
- `PoseData.swift` - Data models for storing detected COCO keypoints and skeleton connections
- `PoseDetectionService.swift` - Actor-based service for background pose detection using Vision framework
- `SkeletonOverlayView.swift` - SwiftUI view for rendering detected pose skeletons over video

**Data Flow:**
- VideoPlayerViewModel is the single source of truth for playback state and pose data
- Current time and duration are published via @Observable to synchronize the chart and skeleton overlay
- All video controls modify the shared view model
- Chart vertical line position is calculated from `currentTime / duration`
- Pose detection runs automatically in background when video is loaded
- PoseDetectionService (actor) processes frames asynchronously and reports progress to main thread
- Skeleton overlay queries current pose from view model based on playback time

**Project Configuration:**
- Bundle ID: `com.mercersoft.ttu.studio.TTUStudio`
- macOS deployment target: 26.0
- Swift 5.0 with modern concurrency features enabled (`@MainActor`, Swift 6 concurrency model)
- App Sandbox and Hardened Runtime are enabled
- Required frameworks: SwiftUI, AVFoundation, AVKit, Combine, UniformTypeIdentifiers, Vision, CoreImage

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

## Pose Detection System

**Apple Vision Framework Integration:**
- Uses `VNDetectHumanBodyPoseRequest` to detect 17 COCO keypoints
- Processes every 2nd frame in background to balance performance and accuracy
- Stores normalized joint positions (0-1) with confidence scores
- Automatic processing starts when video loads

**Pose Data Structure:**
- `PoseData`: Per-frame container with timestamp and detected persons
- `DetectedPose`: Individual person's pose with all joints and overall confidence
- `Joint`: Position (CGPoint) and confidence (Float) for each body part
- Supports multiple people per frame

**Skeleton Overlay:**
- Real-time visualization of detected poses over video
- Green lines connect joints based on COCO skeleton topology
- Joint circles colored by confidence: green (>0.8), yellow (>0.5), orange (low)
- Toggle on/off via checkbox in controls
- Coordinates automatically converted from Vision's bottom-left origin to SwiftUI's top-left

**Processing Flow:**
1. Video loaded → Asset passed to PoseDetectionService (actor)
2. AVAssetReader extracts frames as CVPixelBuffers
3. Vision framework processes each buffer for pose detection
4. Results stored in `[Int: PoseData]` dictionary (frame number → pose data)
5. Progress updates sent to main thread via `@Sendable` closure
6. UI displays progress bar during processing
7. Skeleton overlay queries nearest frame's pose during playback

**Performance Characteristics:**
- Background processing on actor-isolated thread
- Frame interval: 2 (processes 15 fps from 30 fps video)
- Memory: Stores ~30 KB per processed frame
- Typical processing speed: 5-10 fps depending on video resolution

## Extending Analysis Capabilities

To add new metrics to the analysis chart:

1. **Add metric data to VideoPlayerViewModel**: Store time-series data as `[Double]` arrays
2. **Update AnalysisChartView**: Add Path rendering for metric plots in the chart area
3. **Synchronization**: The vertical line indicator automatically updates based on `currentTime`

Example: To plot a velocity metric over time, add the data points to the view model and render them as a line chart using SwiftUI Path between the grid and the vertical indicator layers.

**Using Pose Data for Analysis:**
The detected poses are available in `VideoPlayerViewModel.poseData` as a dictionary mapping frame numbers to `PoseData` objects. To extract metrics:

```swift
// Example: Calculate elbow angle over time
func calculateElbowAngles() -> [Double] {
    return poseData.values.sorted { $0.frameNumber < $1.frameNumber }.map { frame in
        guard let pose = frame.detectedPoses.first,
              let shoulder = pose.joints[.leftShoulder],
              let elbow = pose.joints[.leftElbow],
              let wrist = pose.joints[.leftWrist] else {
            return 0.0
        }
        // Calculate angle from three points
        return calculateAngle(shoulder.position, elbow.position, wrist.position)
    }
}
```
