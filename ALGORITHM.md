# Tennis Swing Detection Algorithm & Architecture

## Table of Contents
1. [Overview](#overview)
2. [Algorithm Description](#algorithm-description)
3. [System Architecture](#system-architecture)
4. [Data Flow](#data-flow)
5. [Mathematical Foundations](#mathematical-foundations)
6. [Parameters & Tuning](#parameters--tuning)
7. [Evaluation Metrics](#evaluation-metrics)
8. [Performance Characteristics](#performance-characteristics)

---

## Overview

TTUStudio is a tennis stroke analysis system that automatically detects and analyzes tennis swings from video footage. The system uses Apple's Vision framework for pose detection combined with biomechanically-informed signal processing to identify swing events.

**Core Capabilities:**
- Automatic pose detection using COCO keypoints (17 joints per person)
- Real-time Kalman filtering for smooth joint trajectories
- Swing detection via acceleration peak + wrist Y peak matching
- Visual analysis with synchronized video playback
- Batch evaluation against ground truth annotations

**Target Accuracy:** 94.1% F1 score on test videos (forehand8.MOV benchmark)

---

## Algorithm Description

### High-Level Approach

The algorithm detects tennis swings by exploiting the biomechanical signature of a stroke:
1. **Acceleration Phase**: Rapid racket acceleration (detected via wrist acceleration peak)
2. **Contact**: Ball impact (occurs near acceleration peak)
3. **Follow-through**: Arm continues upward (detected via wrist Y peak)

### Stage 1: Pose Detection & Filtering

**Input:** Video frames (60fps MOV files)

**Processing:**
```
For every 2nd frame (30fps effective rate):
  1. Extract frame as CVPixelBuffer
  2. Run VNDetectHumanBodyPoseRequest (Vision framework)
     - Uses VNSequenceRequestHandler for temporal coherence
     - Returns 17 COCO keypoints with confidence scores
  3. Filter out low-confidence joints (< 0.1)
  4. Exclude head/face joints (focus on body)
  5. Apply Kalman filtering to each joint independently
     - Tracks [x, y, vx, vy] state per joint
     - Critical for derivative calculations (see Mathematical Foundations)
```

**Output:** Filtered pose data with smooth joint trajectories

**Why Kalman Filtering is Essential:**
- Raw pose data has inherent jitter (~5-10 pixels per frame)
- Computing velocity (1st derivative) amplifies noise by ~10x
- Computing acceleration (2nd derivative) amplifies noise by ~100x
- Without filtering: acceleration values reach 345 (unusable)
- With filtering: acceleration peaks at ~27 (clean signal)

### Stage 2: Feature Extraction

**Input:** Filtered pose trajectories

**Compute Wrist Features:**
```python
# Position (from filtered poses)
wrist_x[t] = filtered_pose[t].leftWrist.x  # normalized 0-1
wrist_y[t] = filtered_pose[t].leftWrist.y  # normalized 0-1

# Velocity (1st derivative)
velocity[t] = sqrt((wrist_x[t] - wrist_x[t-1])² + (wrist_y[t] - wrist_y[t-1])²) / dt

# Acceleration (2nd derivative)
acceleration[t] = abs(velocity[t] - velocity[t-1]) / dt
```

**Output:** Time-series data for position, velocity, and acceleration

### Stage 3: Swing Detection

**Algorithm:**

```
STEP 1: Find Acceleration Peaks (Swing Starts)
  threshold = max(acceleration) * 0.30  # 30% of peak

  For each point i in acceleration:
    if acceleration[i] > threshold AND
       acceleration[i] > acceleration[i-1] AND
       acceleration[i] > acceleration[i+1]:

      # Local maximum found
      time_since_last = time[i] - last_peak_time
      if time_since_last >= 0.5s:  # peakRange
        Add (time[i], acceleration[i]) to candidate_starts
      elif acceleration[i] > last_peak_value:
        Replace last_peak with this higher peak

STEP 2: Match Wrist Y Peaks (Swing Ends)
  For each acceleration_peak in candidate_starts:
    search_window = [acceleration_peak.time, acceleration_peak.time + 2.5s]

    # Find highest wrist Y value in search window
    wrist_y_peak = max(wrist_y[t] for t in search_window)

    swing_duration = wrist_y_peak.time - acceleration_peak.time

    # Validate swing interval
    if 0.4s <= swing_duration <= 1.5s:
      swing_interval = (acceleration_peak.time, wrist_y_peak.time)
      Add to candidates

STEP 3: Filter Overlaps and Gaps
  valid_swings = []

  For each candidate in candidates (sorted by time):
    # Check gap from previous swing
    if valid_swings is not empty:
      gap = candidate.start - valid_swings[-1].end
      if gap < 1.0s:
        REJECT (too close to previous swing)
        continue

    # Check overlap with existing swings
    overlaps = false
    for existing in valid_swings:
      overlap_time = min(candidate.end, existing.end) - max(candidate.start, existing.start)
      if overlap_time > 0.2s:  # More than 0.2s overlap
        overlaps = true
        break

    if not overlaps:
      valid_swings.append(candidate)

STEP 4: Output
  detected_swings = valid_swings filtered by time bounds
```

**Key Parameters:**
- `minPeakHeight = 0.30` (30% of max acceleration)
- `peakRange = 0.5s` (minimum time between acceleration peaks)
- `maxLookAhead = 2.5s` (search window for wrist Y peak)
- `minSwingDuration = 0.4s`
- `maxSwingDuration = 1.5s`
- `minGapBetweenSwings = 1.0s`

---

## System Architecture

### Component Overview

```
┌─────────────────────────────────────────────────────────────┐
│                        TTUStudio (GUI)                       │
│  ┌──────────────────┐  ┌──────────────────┐                │
│  │ VideoPlayerView  │  │ AnalysisChartView│                │
│  │   + Skeleton     │  │  + Swing Markers │                │
│  │     Overlay      │  │  + Sync Indicator│                │
│  └────────┬─────────┘  └────────┬─────────┘                │
│           │                     │                            │
│           └──────┬──────────────┘                            │
│                  │                                           │
│         ┌────────▼────────────┐                             │
│         │VideoPlayerViewModel │                             │
│         │  (@Observable)      │                             │
│         └────────┬────────────┘                             │
└──────────────────┼──────────────────────────────────────────┘
                   │
┌──────────────────┼──────────────────────────────────────────┐
│                  │        TTUCore (Framework)               │
│         ┌────────▼────────────┐                             │
│         │ TennisAnalysisEngine│◄─── Public API              │
│         │  - Pose Processing  │                             │
│         │  - Feature Extract  │                             │
│         │  - Swing Detection  │                             │
│         └────────┬────────────┘                             │
│                  │                                           │
│         ┌────────▼────────────┐                             │
│         │PoseDetectionService │                             │
│         │ (Actor - Background)│                             │
│         └────────┬────────────┘                             │
│                  │                                           │
│         ┌────────▼────────────┐                             │
│         │  Kalman Filtering   │                             │
│         │  - Per-joint filters│                             │
│         │  - [x,y,vx,vy] state│                             │
│         └─────────────────────┘                             │
└──────────────────────────────────────────────────────────────┘
                   │
┌──────────────────┼──────────────────────────────────────────┐
│                  │     Apple Frameworks                      │
│         ┌────────▼────────────┐                             │
│         │   Vision Framework  │                             │
│         │ VNSequenceRequest   │                             │
│         │  Handler            │                             │
│         │ - Pose Detection    │                             │
│         │ - Temporal Coherence│                             │
│         └─────────────────────┘                             │
│                                                              │
│         ┌─────────────────────┐                             │
│         │   AVFoundation      │                             │
│         │ - Video Decoding    │                             │
│         │ - Frame Extraction  │                             │
│         └─────────────────────┘                             │
└──────────────────────────────────────────────────────────────┘
```

### TTUCore Framework

**Purpose:** Shared business logic used by both GUI (TTUStudio) and CLI (TTUConsole)

**Key Classes:**

#### PoseDetectionService (Actor)
- **Responsibility:** Extract pose data from video frames
- **Threading:** Runs on background actor (async/await)
- **Key Feature:** Uses `VNSequenceRequestHandler` for temporal coherence
- **Performance:** 5-10 fps on M1/M2 Macs
- **Output:** Array of `PoseData` (one per processed frame)

```swift
let poseService = PoseDetectionService()
let poses = try await poseService.processPoses(
    from: asset,
    frameInterval: 2,  // Process every 2nd frame
    progressHandler: { progress, status, pose in
        // Incremental updates
    }
)
```

#### TennisAnalysisEngine (@Observable)
- **Responsibility:** Process poses, compute features, detect swings
- **Threading:** Main thread (CPU-light after pose detection)
- **State Management:** @Observable for SwiftUI reactivity
- **Key Methods:**
  - `processFrame(_:)` - Add raw pose, apply Kalman filtering
  - `computeSwingFeatures()` - Extract wrist trajectories, compute derivatives
  - `detectSwings()` - Run detection algorithm

```swift
let engine = TennisAnalysisEngine()

// Configure parameters
engine.minPeakHeight = 0.30
engine.filterSettings.smoothingStrength = 0.4

// Process poses
for pose in poses {
    engine.processFrame(pose)
}

// Compute and detect
engine.computeSwingFeatures()
engine.detectSwings()

// Results available
print(engine.detectedSwingIntervals)  // [(start, end), ...]
```

#### KalmanFilter
- **Responsibility:** Smooth individual joint trajectories
- **State:** [x, y, vx, vy] - position and velocity in 2D
- **Configuration:** Joint-specific tuning (wrists more responsive than torso)
- **Update Rate:** Every processed frame (~30 fps)

#### VideoAnnotator (Actor)
- **Responsibility:** Generate annotated videos with overlays
- **Threading:** Background actor (CPU-intensive rendering)
- **Features:** Pose skeleton, swing markers, timeline, frame counter
- **Performance:** ~2x realtime (30s video → 15s processing)

### TTUStudio (GUI Application)

**Architecture:** SwiftUI with @Observable view models

**Key Components:**

1. **VideoPlayerViewModel** - Central coordinator
   - Manages AVPlayer for video playback
   - Orchestrates PoseDetectionService
   - Delegates to TennisAnalysisEngine
   - Synchronizes UI updates (@Observable)

2. **VideoPlayerView** - Video display
   - AVPlayerLayer wrapped in NSViewRepresentable
   - SkeletonOverlayView for pose rendering

3. **AnalysisChartView** - Multi-series chart
   - Custom SwiftUI Path rendering
   - 4 features: X, Y, velocity, acceleration
   - Swing interval markers (red START, blue END)
   - Synchronized vertical indicator

4. **VideoControlsView** - Transport controls
   - Play/pause, frame stepping, scrubbing
   - Playback speed control (0.25x - 2.0x)
   - File picker for video loading

### TTUConsole (CLI Tool)

**Architecture:** Single-file command-line tool

**Purpose:** Batch processing and evaluation

**Workflow:**
```bash
./TTUConsole video.MOV \
  --ground-truth annotations.json \
  --output-video annotated.MOV
```

**Features:**
- Headless video processing
- Ground truth evaluation (IoU-based metrics)
- JSON export of all features and timestamps
- Annotated video generation

---

## Data Flow

### 1. Video Loading & Pose Detection

```
Video File (MOV)
    │
    ▼
AVAsset (AVFoundation)
    │
    ▼
AVAssetReader → Extract frames (CVPixelBuffer)
    │
    ▼
PoseDetectionService (Background Actor)
    │
    ├─► VNSequenceRequestHandler
    │   ├─► VNDetectHumanBodyPoseRequest
    │   └─► 17 COCO Keypoints (normalized coords)
    │
    └─► PoseData[frameNumber, timestamp, detectedPoses[]]
```

### 2. Filtering & Feature Extraction

```
Raw PoseData
    │
    ▼
TennisAnalysisEngine.processFrame()
    │
    ├─► Select Primary Pose (single-person tracking)
    │
    ├─► Apply Kalman Filter per joint
    │   │   State: [x, y, vx, vy]
    │   │   Update: Prediction → Measurement → Correction
    │   │
    │   └─► Filtered Joint Positions
    │
    └─► Store in filteredPoseData[]
```

### 3. Swing Detection Pipeline

```
Filtered Poses
    │
    ▼
computeSwingFeatures()
    │
    ├─► Extract Wrist Positions (time-series)
    │   └─► wristX[t], wristY[t]
    │
    ├─► Compute Velocity (1st derivative)
    │   └─► velocity[t] = distance / dt
    │
    └─► Compute Acceleration (2nd derivative)
        └─► acceleration[t] = abs(dv / dt)

    ▼
detectSwings()
    │
    ├─► Find Acceleration Peaks (Stage 1)
    │   └─► Local maxima above threshold
    │
    ├─► Match Wrist Y Peaks (Stage 2)
    │   └─► Search forward 2.5s for highest Y
    │
    ├─► Validate Duration & Gaps (Stage 3)
    │   └─► 0.4-1.5s duration, 1.0s minimum gap
    │
    └─► Output: detectedSwingIntervals[]
```

### 4. UI Synchronization (TTUStudio)

```
AVPlayer.currentTime (60 fps updates)
    │
    ▼
VideoPlayerViewModel.currentTime
    │
    ├─► AnalysisChartView
    │   └─► Vertical indicator position = currentTime / duration
    │
    ├─► SkeletonOverlayView
    │   └─► Query nearest pose by timestamp
    │       └─► Render joints with coordinate transform
    │
    └─► @Observable → SwiftUI auto-updates
```

---

## Mathematical Foundations

### Kalman Filter Equations

**State Vector:**
```
x = [px, py, vx, vy]ᵀ
```
Where:
- `px, py` = position in normalized coordinates (0-1)
- `vx, vy` = velocity in units/second

**State Transition:**
```
x(t+1) = F × x(t) + w

F = [1  0  dt  0 ]    (State transition matrix)
    [0  1  0   dt]
    [0  0  1   0 ]
    [0  0  0   1 ]

w ~ N(0, Q)           (Process noise)
```

**Measurement:**
```
z = [px, py]ᵀ         (Observed position from Vision)

z = H × x + v

H = [1  0  0  0]      (Measurement matrix)
    [0  1  0  0]

v ~ N(0, R)           (Measurement noise)
```

**Prediction Step:**
```
x̂⁻ = F × x̂           (Predicted state)
P⁻ = F × P × Fᵀ + Q   (Predicted covariance)
```

**Update Step:**
```
K = P⁻ × Hᵀ × (H × P⁻ × Hᵀ + R)⁻¹   (Kalman gain)
x̂ = x̂⁻ + K × (z - H × x̂⁻)          (Updated state)
P = (I - K × H) × P⁻                 (Updated covariance)
```

**Noise Matrices:**

Process Noise Q (velocity uncertainty):
```
Q = [Q_pos    0      0      0   ]
    [0        Q_pos  0      0   ]
    [0        0      Q_vel  0   ]
    [0        0      0      Q_vel]

Q_vel = velocityProcessNoise × smoothingStrength
```

Measurement Noise R (observation uncertainty):
```
R = [measurementNoise    0             ]
    [0                   measurementNoise]

R can be scaled by 1/confidence for low-confidence observations
```

**Tuning Parameters:**
- **Wrists:** High Q_vel (0.02) for responsiveness to fast motion
- **Torso:** Low Q_vel (0.002) for stability
- **smoothingStrength = 0.4** (global multiplier for Q_vel)

### Derivative Calculations

**Velocity (Speed):**
```
velocity[t] = ||position[t] - position[t-1]|| / dt
            = sqrt((x[t] - x[t-1])² + (y[t] - y[t-1])²) / dt
```

**Acceleration (Rate of change of speed):**
```
acceleration[t] = |velocity[t] - velocity[t-1]| / dt
```

Note: Absolute value used because we care about magnitude, not direction.

### Peak Detection

**Local Maximum Detection:**
```
is_peak(i) = (value[i] > value[i-1]) AND
             (value[i] > value[i+1]) AND
             (value[i] >= threshold)
```

**Temporal Suppression:**
```
If (time[i] - last_peak_time) >= peakRange:
    Accept as new peak
Elif value[i] > last_peak_value:
    Replace last peak with this one
Else:
    Reject (too close to existing peak)
```

### Interval Overlap (IoU)

**Intersection over Union:**
```
IoU(detected, ground_truth) = Intersection / Union

Intersection = max(0, min(detected.end, gt.end) - max(detected.start, gt.start))
Union = max(detected.end, gt.end) - min(detected.start, gt.start)

IoU ∈ [0, 1], where:
  1.0 = perfect match
  0.0 = no overlap
```

**Matching Criterion:**
```
Match detected swing to ground truth if IoU >= 0.3 (30% overlap)
```

---

## Parameters & Tuning

### Detection Parameters

| Parameter | Default | Range | Effect |
|-----------|---------|-------|--------|
| `minPeakHeight` | 0.30 | 0.1-0.5 | Sensitivity threshold (% of max acceleration)<br>Lower = more swings detected, more false positives |
| `peakRange` | 0.5s | 0.3-1.0s | Minimum time between acceleration peaks<br>Lower = can detect rapid successive swings<br>Higher = fewer false doubles |
| `maxLookAhead` | 2.5s | 1.5-3.0s | Search window for wrist Y peak after acceleration peak<br>Must be long enough for follow-through |
| `minSwingDuration` | 0.4s | 0.3-0.6s | Minimum realistic swing time<br>Filters out gestures |
| `maxSwingDuration` | 1.5s | 1.0-2.0s | Maximum realistic swing time<br>Filters out slow movements |
| `minGapBetweenSwings` | 1.0s | 0.5-2.0s | Minimum time from swing end to next start<br>Prevents unrealistic rapid sequences |

### Filtering Parameters

| Parameter | Default | Range | Effect |
|-----------|---------|-------|--------|
| `smoothingStrength` | 0.4 | 0.3-0.6 | Global Kalman filter responsiveness<br>0.3 = responsive but noisier<br>0.6 = smoother but more lag |
| `frameInterval` | 2 | 1-4 | Process every Nth frame<br>1 = all frames (slow, best quality)<br>2 = 30fps from 60fps (recommended)<br>4 = 15fps (fast, lower quality) |
| `filteringEnabled` | true | true/false | Kalman filtering on/off<br>**Must be true** for usable acceleration |

### Joint-Specific Kalman Tuning

| Joint Type | measurementNoise | velocityProcessNoise | maxInnovationDistance |
|------------|-----------------|---------------------|---------------------|
| Wrists | 0.0001 | 0.02 | 0.20 |
| Elbows/Shoulders | 0.00005 | 0.01 | 0.15 |
| Torso (neck/root) | 0.00002 | 0.002 | 0.10 |
| Legs/Hips | 0.00005 | 0.005 | 0.15 |

**Rationale:**
- Wrists move fastest and most critical → high process noise, large innovation tolerance
- Torso slowest and most stable → low process noise, tight innovation bounds

### Experimental Results (forehand8.MOV)

| smoothingStrength | Precision | Recall | F1 Score | Mean IoU | Notes |
|-------------------|-----------|--------|----------|----------|-------|
| 0.0 (disabled) | 0.000 | 0.000 | 0.000 | 0.000 | Complete failure (extreme noise) |
| 0.3 | 0.875 | 0.875 | 0.875 | 0.847 | Too responsive, misses 1 swing |
| **0.4** | **0.889** | **1.000** | **0.941** | **0.849** | **Optimal** ✓ |
| 0.5 | 0.889 | 1.000 | 0.941 | 0.806 | Slightly more lag |
| 0.6 | 0.875 | 0.875 | 0.875 | 0.827 | Over-smoothed |

---

## Evaluation Metrics

### Interval-Based Evaluation

**Ground Truth Format:**
```json
{
  "video_file": "forehand8.MOV",
  "swings": [
    {"start": 9.00, "end": 10.06},
    {"start": 12.60, "end": 13.50}
  ]
}
```

**Matching Algorithm:**
```
For each detected swing:
    For each ground truth swing:
        iou = calculate_iou(detected, ground_truth)
        if iou >= 0.3:
            Mark as potential match

    Select ground truth with highest IoU
    if IoU >= 0.3:
        True Positive
    else:
        False Positive

False Negatives = ground truth swings not matched
```

**Metrics:**

```
Precision = TP / (TP + FP)
  "What fraction of detected swings are correct?"

Recall = TP / (TP + FN)
  "What fraction of ground truth swings were detected?"

F1 Score = 2 × (Precision × Recall) / (Precision + Recall)
  "Harmonic mean of precision and recall"

Mean IoU = Average IoU of all matched swings
  "Temporal overlap quality"
```

### Current Performance (forehand8.MOV)

- **Ground Truth:** 8 swing intervals
- **Detected:** 9 swing intervals
- **True Positives:** 8
- **False Positives:** 1
- **False Negatives:** 0
- **Precision:** 0.889 (88.9%)
- **Recall:** 1.000 (100%)
- **F1 Score:** 0.941 (94.1%)
- **Mean IoU:** 0.849 (84.9%)

**Interpretation:**
- Detects all ground truth swings (perfect recall)
- 1 false positive swing detected
- Matched swings have 85% average temporal overlap

---

## Performance Characteristics

### Processing Speed (M1/M2 Mac)

| Stage | Speed | Time for 60s Video |
|-------|-------|-------------------|
| Pose Detection | 5-10 fps | 6-12 minutes |
| Kalman Filtering | >1000 fps | <1 second |
| Feature Extraction | >5000 fps | <1 second |
| Swing Detection | Instant | <1 second |
| Video Annotation | ~2x realtime | ~30 seconds |
| **Total** | | **7-13 minutes** |

### Memory Usage

| Component | Memory per Frame | Total for 60s @ 30fps |
|-----------|------------------|---------------------|
| Raw Pose Data | ~15 KB | ~27 MB |
| Filtered Pose Data | ~15 KB | ~27 MB |
| Feature Arrays | ~50 bytes × 4 | ~360 KB |
| Kalman Filters | ~200 bytes × 17 joints | ~612 KB |
| **Total** | | **~55 MB** |

### Bottlenecks

1. **Pose Detection (90% of time)**
   - Vision framework (Apple's black box)
   - GPU-accelerated but still slow
   - Mitigation: Process every 2nd frame (frameInterval=2)

2. **Video Annotation (8% of time)**
   - CoreGraphics rendering
   - CPU-bound
   - Mitigation: Background actor, no UI blocking

3. **Everything Else (<2% of time)**
   - Kalman filtering: Highly optimized
   - Detection: Simple peak finding
   - Feature extraction: Trivial arithmetic

### Scalability

- **Linear with video length:** 60s = 7-13 min, 120s = 14-26 min
- **Linear with frame rate:** frameInterval=1 doubles processing time
- **Independent of swing count:** Detection algorithm is O(n) in frames

---

## Coordinate Systems

### Three Coordinate Systems

1. **Vision Framework (Detection)**
   - Origin: **Bottom-left**
   - X: 0 (left) → 1 (right)
   - Y: 0 (bottom) → 1 (top)
   - Units: Normalized (0-1)
   - Handles video orientation automatically

2. **SwiftUI (GUI Rendering)**
   - Origin: **Top-left**
   - X: 0 (left) → width (right)
   - Y: 0 (top) → height (bottom)
   - Units: Points
   - Transformation: `y_swiftui = (1 - y_vision) × height`

3. **CoreGraphics (Video Annotation)**
   - Origin: **Top-left**
   - X: 0 (left) → width (right)
   - Y: 0 (top) → height (bottom)
   - Units: Pixels
   - Same transformation as SwiftUI

### Transformation Formula

```swift
// Vision → SwiftUI/CoreGraphics
func convertPoint(_ point: CGPoint, in rect: CGRect) -> CGPoint {
    return CGPoint(
        x: rect.origin.x + (point.x * rect.width),
        y: rect.origin.y + ((1.0 - point.y) * rect.height)
    )
}
```

**Critical:** Vision framework already handles video orientation (portrait/landscape/upside-down) when you pass `orientation` to `VNImageRequestHandler`. You only need to flip the Y-axis, not apply rotation transforms.

---

## Future Improvements

### Algorithm Enhancements

1. **Stroke Classification**
   - Forehand vs backhand detection
   - Use wrist X velocity direction
   - Train classifier on labeled data

2. **Serve Detection**
   - Different biomechanics (overhead motion)
   - Use shoulder Y peak instead of wrist Y
   - Separate detection pipeline

3. **Multi-Person Tracking**
   - Currently uses single-person selection
   - Could track multiple players
   - Associate swings with specific person IDs

4. **Temporal Segmentation**
   - Detect rally boundaries
   - Group swings into exchanges
   - Analyze patterns across rallies

### Technical Optimizations

1. **GPU Acceleration**
   - Move Kalman filtering to Metal
   - Parallel joint processing
   - Potential 10-50x speedup

2. **Adaptive Parameter Tuning**
   - Auto-adjust threshold based on video characteristics
   - Learn optimal parameters from ground truth
   - Player-specific tuning

3. **Real-time Processing**
   - Streaming video input
   - Incremental pose detection
   - Live swing detection during recording

4. **Model-Based Detection**
   - Train ML model on features
   - Could improve accuracy beyond rule-based approach
   - Requires large labeled dataset

---

## References

### Papers & Resources

- **COCO Keypoints:** [Common Objects in Context](https://cocodataset.org/)
- **Kalman Filter Tutorial:** [Wikipedia - Kalman Filter](https://en.wikipedia.org/wiki/Kalman_filter)
- **Vision Framework:** [Apple Developer Documentation](https://developer.apple.com/documentation/vision)
- **Biomechanics:** Tennis swing phases (preparation, acceleration, contact, follow-through)

### Code Structure

```
TTUStudio/
├── TTUCore/                    # Shared framework
│   ├── TennisAnalysisEngine.swift    # Main detection logic
│   ├── PoseDetectionService.swift    # Vision integration
│   ├── KalmanFilter.swift            # Filtering implementation
│   ├── KalmanFilterConfig.swift      # Parameter definitions
│   ├── PoseData.swift                # Data models
│   ├── VideoAnnotator.swift          # Video generation
│   └── Matrix.swift                  # Math utilities
├── TTUStudio/                  # GUI application
│   ├── VideoPlayerViewModel.swift    # Main coordinator
│   ├── ContentView.swift             # Layout
│   ├── AnalysisChartView.swift       # Chart rendering
│   ├── SkeletonOverlayView.swift     # Pose rendering
│   └── VideoControlsView.swift       # UI controls
└── TTUConsole/                 # CLI tool
    └── main.swift                    # Batch processing

```

---

## Getting Started

### Running TTUStudio (GUI)

```bash
# Open in Xcode
open TTUStudio/TTUStudio.xcodeproj

# Build and run (Cmd+R)
# Load a video → Wait for pose detection → View analysis
```

### Running TTUConsole (CLI)

```bash
# Build
xcodebuild -project TTUStudio/TTUStudio.xcodeproj \
           -scheme TTUConsole \
           -configuration Debug build

# Run analysis
cd ~/Library/Developer/Xcode/DerivedData/TTUStudio-*/Build/Products/Debug
./TTUConsole video.MOV

# With evaluation
./TTUConsole video.MOV --ground-truth annotations.json

# With annotated video
./TTUConsole video.MOV --output-video output.MOV
```

### Tuning Parameters

```bash
./TTUConsole video.MOV \
  --min-peak-height 0.35 \
  --peak-range 0.4 \
  --smoothing-strength 0.3 \
  --min-swing-duration 0.5
```

---

**Document Version:** 1.0
**Last Updated:** 2025-10-26
**System Version:** pratley1 branch (commits up to 749d9c1)
