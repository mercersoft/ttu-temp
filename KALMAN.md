# Kalman Filter Design Decisions for TTUStudio

This document records the design decisions for implementing Kalman filtering of pose detection data in the tennis stroke analysis application.

## Context

TTUStudio uses Apple's Vision framework to detect human body poses (17 COCO keypoints) from tennis videos. The raw detections are noisy and need smoothing for accurate biomechanical analysis. We evaluated different Kalman filtering approaches to determine the optimal implementation.

**Key Constraint**: The system operates in **streaming mode** - frames are processed as they arrive, so algorithms must be causal (forward-only, no access to future frames).

---

## Question 1: State Representation

### Options Evaluated

**A. Independent vs Joint Filtering**
- **Independent Filters**: 17 separate Kalman filters, one per joint
- **Full Skeleton Filter**: Single filter with 34D state (17 joints × 2D positions)

**B. State Vector Design**
- **Position-Only**: `[x, y]` - Assumes static joints
- **Constant Velocity**: `[x, y, vx, vy]` - Assumes linear motion between frames
- **Constant Acceleration**: `[x, y, vx, vy, ax, ay]` - Models acceleration

### Decision: Independent Filters with Constant Velocity Model

**State per joint**: `[x, y, vx, vy]` (4D)

**Rationale**:
- Simple to implement and debug
- Parallelizable across joints
- Constant velocity fits tennis movements reasonably well
- Balance between complexity and accuracy
- Velocity estimates provided "for free" from position observations

**State transition**:
```
x(k+1) = x(k) + vx(k) * dt
y(k+1) = y(k) + vy(k) * dt
vx(k+1) = vx(k)
vy(k+1) = vy(k)
```

**Rejected**: Constant acceleration model (6D) deemed unnecessary complexity for initial implementation.

---

## Question 2: Missing/Low-Confidence Observations

### Options Evaluated

**A. Prediction-Only Steps**
- Skip update when measurement missing
- Continue predicting based on motion model
- Uncertainty grows during gaps

**B. Confidence-Weighted Measurement Noise**
- Adjust R based on Vision confidence score
- `R = baseNoise / confidence`
- High confidence → trust measurement, low confidence → trust prediction

**C. Confidence Threshold + Outlier Rejection**
- Reject measurements below confidence threshold
- Reject outliers using innovation distance check
- Combine with confidence weighting for accepted measurements

### Decision: Strategy C (Confidence Threshold + Outlier Rejection + Confidence Weighting)

**Configuration**:
```swift
struct KalmanFilterConfig {
    var minConfidence: Float = 0.3           // Reject below this
    var maxInnovationDistance: Double = 0.15 // In normalized coords
    var baseMeasurementNoise: Double = 0.01
    var maxMissingFrames: Int = 10           // Reset after this
}
```

**Processing logic**:
1. Always predict next state
2. If no observation → prediction-only (increment missing frame counter)
3. If confidence < threshold → skip update
4. If innovation distance too large → reject as outlier
5. Otherwise update with confidence-weighted measurement noise

**Joint-specific thresholds**:
- Wrist: Higher innovation threshold (fast moving)
- Torso/Head: Stricter outlier rejection (should be stable)

---

## Question 3: Multi-Person Tracking (Data Association)

### Options Evaluated

**A. Assume Single Person**
- First person in array
- Highest confidence person
- Closest to previous position (centroid-based)

**B. Nearest-Neighbor Association**
- Track all people
- Match frame-to-frame using distance cost matrix
- Greedy or Hungarian assignment

**C. Kalman-Based Association**
- Use filter predictions to help association
- Mahalanobis distance (accounts for uncertainty)
- Most robust but most complex

### Decision: Single Person (Strategy 1C - Closest to Previous)

**Implementation**:
```swift
func selectPrimaryPose(from frame: PoseData) -> DetectedPose? {
    if frame.detectedPoses.count == 1 {
        return frame.detectedPoses[0]  // Common case: single person
    }

    // Multiple people: find closest to previous centroid
    guard let previousCentroid = lastCentroid else {
        return frame.detectedPoses.max(by: { $0.confidence < $1.confidence })
    }

    return frame.detectedPoses.min(by: { pose1, pose2 in
        distance(centroid(pose1), previousCentroid) <
        distance(centroid(pose2), previousCentroid)
    })
}
```

**Rationale**:
- Tennis stroke analysis typically involves single person
- Simple implementation
- Maintains continuity across frames
- Warn user if multiple people detected consistently

**Future consideration**: Upgrade to nearest-neighbor multi-track if multi-person scenarios become common.

---

## Question 4: Temporal Consistency

### Options Evaluated

**A. Use Actual Timestamps**
- Use `PoseData.timestamp` field
- Calculate actual `dt` between frames
- Handles variable frame rates and missing frames automatically

**B. Fixed dt with Step Counter**
- Assume constant frame rate
- Count steps since last measurement
- Less accurate than timestamps

**C. Extract Actual Frame Rate from Video**
- Read `nominalFrameRate` from video track
- Use for playback synchronization

### Decision: Use Actual Timestamps + Extract Frame Rate + Add Frame Mapping

**Implementation points**:

1. **Kalman filter uses timestamps**:
```swift
func process(observation: Joint?, timestamp: Double) {
    let dt = timestamp - (lastTimestamp ?? timestamp)
    if dt > 0 {
        predict(dt: dt)
    }
    if let obs = observation {
        update(measurement: obs.position)
    }
    lastTimestamp = timestamp
}
```

2. **Extract real frame rate**:
```swift
if let track = try? await asset.loadTracks(withMediaType: .video).first {
    let fps = try? await track.load(.nominalFrameRate)
    self.frameRate = Double(fps ?? 30.0)
}
```

3. **Fix broken array indexing** (Critical):
```swift
// Current code assumes dense array: poseData[frameNumber / 2]
// This breaks if frames have no detections!

// Solution: Add frame-to-index mapping
var frameToIndex: [Int: Int] = [:]

// Build mapping when poses loaded
frameToIndex = Dictionary(
    uniqueKeysWithValues: poseData.enumerated().map { ($1.frameNumber, $0) }
)

// Fixed lookup
func getCurrentPose() -> PoseData? {
    let frameNumber = Int(currentTime * frameRate)
    let targetFrame = (frameNumber / 2) * 2
    guard let index = frameToIndex[targetFrame] else { return nil }
    return poseData[index]
}
```

**Rationale**:
- Timestamps provide ground truth time deltas
- Handles missing frames correctly (dt is larger)
- No assumptions about frame rate needed for filtering
- Frame rate still needed for playback synchronization

---

## Question 5: Tuning Parameters

### Options Evaluated

**A. Empirical Measurement Noise**
- Measure variance from static scene
- Estimate R from actual Vision variability

**B. Desired Smoothness**
- Choose Q based on smoothing preference
- Rule of thumb: `Q_velocity = smoothnessFactor * R / (dt²)`

**C. Default Starting Values**
- Use literature values
- Joint-specific parameters

**D. Adaptive Tuning**
- Confidence-weighted R (already chosen in Q2)
- Innovation-based Q adaptation
- Motion-dependent Q (higher during fast motion)

### Decision: Joint-Specific Default Starting Values + Confidence-Weighted R

**Default parameters**:
```swift
struct KalmanFilterConfig {
    static func forJoint(_ joint: JointName) -> KalmanFilterConfig {
        switch joint {
        case .leftWrist, .rightWrist:
            // Fast, dynamic, critical for stroke analysis
            return KalmanFilterConfig(
                R: 0.0001,      // σ = 0.01 (1% of frame)
                Q_velocity: 0.02  // Responsive
            )

        case .leftElbow, .rightElbow, .leftShoulder, .rightShoulder:
            // Moderate speed, structural joints
            return KalmanFilterConfig(
                R: 0.00005,     // σ = 0.007
                Q_velocity: 0.01
            )

        case .nose, .neck, .root:
            // Stable, slow-moving
            return KalmanFilterConfig(
                R: 0.00002,     // σ = 0.0045
                Q_velocity: 0.002
            )

        default:
            // Legs, hips (moderate)
            return KalmanFilterConfig(
                R: 0.00005,
                Q_velocity: 0.005
            )
        }
    }

    func measurementNoise(confidence: Float?) -> Double {
        var R_adaptive = R
        if let conf = confidence, conf > 0 {
            R_adaptive = R / Double(conf)
        }
        return R_adaptive
    }
}
```

**Process noise calculation**:
```swift
func processNoise(dt: Double) -> Matrix4x4 {
    // Continuous white noise acceleration model
    let dt2 = dt * dt
    let Q_v = Q_velocity
    let Q_x = Q_v * dt2 / 4

    return [
        [Q_x,  0,    0,    0   ],
        [0,    Q_x,  0,    0   ],
        [0,    0,    Q_v,  0   ],
        [0,    0,    0,    Q_v ]
    ]
}
```

**Tuning methodology**:
1. Start with default values
2. Run filter on test video
3. Visualize raw vs filtered
4. If too smooth → increase Q_velocity by 2×
5. If too noisy → decrease Q_velocity by 2×
6. Iterate until satisfied

**Rationale**:
- Provides good starting point based on joint characteristics
- Confidence weighting adapts to measurement quality
- Simple to tune (single parameter Q_velocity per joint)
- Avoid over-engineering with adaptive schemes initially

---

## Question 6: Physical Constraints

### Options Evaluated

**A. Soft Constraints (Post-Processing)**
- Filter independently, then adjust to satisfy bone lengths
- Tunable stiffness parameter
- Simple but heuristic

**B. Learn Bone Lengths from Video**
- Estimate bone lengths from entire video (use median)
- Adapts to perspective and zoom
- Handles 2D projection issues

**C. Constrained Kalman Filter**
- Enforce constraints within filter (EKF or sequential adjustment)
- Complex but optimal

**D. Ignore Constraints**
- Let independent filters work without constraints
- Simplest approach

### Decision: Start Without Constraints (Option D)

**Rationale**:
- Independent filtering is simple and fast
- 2D bone length constraints are problematic for 3D motion:
  - Tennis involves significant foreshortening (arm toward camera)
  - Apparent bone length can vary 40% due to perspective
  - Hard constraints would fight against real 3D motion
- Vision framework is reasonably consistent already
- Kalman filtering doesn't dramatically change bone lengths

**Validation approach**:
```swift
func measureBoneLengthVariability(filteredPoses: [DetectedPose]) {
    // Measure coefficient of variation for each bone
    // If CV < 5%: No constraints needed
    // If CV > 10%: Consider adding soft constraints
}
```

**Future consideration**:
- Add soft post-processing constraints (stiffness ~0.2) if bone length CV exceeds 10%
- Use learned bone lengths (adaptive to each video)
- For production-quality: upgrade to 3D pose estimation with 3D constraints

---

## Question 7: Forward-Only vs Forward-Backward

### Options Evaluated

**A. Forward-Only Kalman Filter (Causal)**
- Standard Kalman filter using only past observations
- Can run in real-time (streaming mode)
- Has lag when signal changes direction

**B. Rauch-Tung-Striebel (RTS) Smoother (Non-Causal)**
- Two-pass algorithm: forward + backward
- Uses all observations (past and future)
- 30-50% better accuracy, no lag
- Requires full video upfront (offline only)

### Decision: Forward-Only Kalman Filter ✓

**CONSTRAINT**: System operates in streaming mode - must process frames as they arrive.

**Implementation**: Standard causal Kalman filter
- Predict step: Uses motion model
- Update step: Incorporates measurement when available
- No access to future frames

**Rationale**:
- Streaming mode requirement eliminates RTS smoother option
- Must be able to produce output as each frame arrives
- Cannot wait for full video to complete backward pass

**Future consideration**:
- Fixed-lag smoother (e.g., 10-frame delay) could provide partial backtracking
- Would improve accuracy while maintaining near-real-time operation
- Requires buffering recent frames for local smoothing

**Trade-offs accepted**:
- Some lag at sharp transitions (e.g., contact point)
- Higher estimation error during rapid changes
- Worse gap filling compared to RTS smoother

---

## Question 8: Storage Strategy

### Options Evaluated

**A. Replace Raw Data (Destructive)**
- Overwrite `poseData` with filtered results
- Minimal memory, simple API
- Loses raw data for comparison

**B. Dual Storage (Preserve Both)**
- Keep both `rawPoseData` and `filteredPoseData`
- Can toggle between them in UI
- 2× memory overhead

**C. Lazy Filtering (On-Demand)**
- Filter only when requested, cache results
- Memory efficient if filtering not used
- Not suitable for streaming

**D. Incremental Storage (Streaming-Optimized)**
- Filter frame-by-frame as detections arrive
- True streaming with real-time filtering
- Maintains filter state across frames

### Decision: Incremental Streaming with Optional Debug Raw Storage (Strategy D)

**Implementation**:
```swift
class VideoPlayerViewModel {
    var poseData: [PoseData] = []  // Filtered poses (streaming)
    private var jointFilters: [JointName: KalmanFilter] = [:]

    #if DEBUG
    var rawPoseDataDebug: [PoseData] = []  // Optional: for debugging only
    #endif

    func onPoseDetected(rawPose: PoseData) {
        #if DEBUG
        rawPoseDataDebug.append(rawPose)
        #endif

        let filteredPose = filterFrame(rawPose)
        poseData.append(filteredPose)

        // Update UI progressively
        processingProgress = Double(poseData.count) / estimatedTotalFrames
    }

    private func filterFrame(_ raw: PoseData) -> PoseData {
        var filteredJoints: [JointName: Joint] = [:]

        for (jointName, joint) in raw.detectedPoses.first?.joints ?? [:] {
            let filter = jointFilters[jointName] ?? {
                let newFilter = KalmanFilter(config: .forJoint(jointName))
                jointFilters[jointName] = newFilter
                return newFilter
            }()

            filter.process(observation: joint, timestamp: raw.timestamp)
            filteredJoints[jointName] = Joint(
                position: filter.position,
                confidence: joint.confidence
            )
        }

        return PoseData(
            frameNumber: raw.frameNumber,
            timestamp: raw.timestamp,
            detectedPoses: [DetectedPose(joints: filteredJoints, confidence: raw.detectedPoses.first?.confidence ?? 0)]
        )
    }
}
```

**Modified PoseDetectionService**:
```swift
func processPoses(
    from asset: AVAsset,
    frameInterval: Int = 2,
    progressHandler: @escaping @Sendable (Double, String, PoseData?) -> Void
) async throws {
    // Stream each detected frame back to caller
    // Caller (VideoPlayerViewModel) filters incrementally
}
```

**Rationale**:
- Matches streaming mode constraint perfectly
- Real-time filtering as frames arrive
- Minimal memory overhead (single copy in production)
- Progressive UI updates during detection
- Debug builds can optionally preserve raw data for comparison

**Memory cost**: ~1.8 MB for 10-minute video (production), ~3.6 MB with debug raw storage

---

## Implementation Summary

### Core Architecture

```
PoseDetectionService (Actor)
    ↓ streams PoseData frame-by-frame
VideoPlayerViewModel (MainActor)
    → filterFrame() → per-joint Kalman filters
    ↓ appends to poseData array
UI (SkeletonOverlayView)
    ← reads from poseData
```

### Per-Joint Kalman Filter

**State**: `[x, y, vx, vy]` (4D constant velocity model)

**Parameters** (example for wrist):
- R = 0.0001 (measurement noise variance)
- Q_velocity = 0.02 (velocity process noise)
- minConfidence = 0.4
- maxInnovationDistance = 0.20
- maxMissingFrames = 5

**Algorithm**:
```
1. Predict: x̂⁻ = F(dt) * x̂, P⁻ = F * P * Fᵀ + Q(dt)
2. Check observation:
   - If missing or low confidence → keep prediction, increment missing counter
   - If innovation too large → reject as outlier
3. Update: K = P⁻ * Hᵀ * (H * P⁻ * Hᵀ + R(conf))⁻¹
           x̂ = x̂⁻ + K * (z - H * x̂⁻)
           P = (I - K * H) * P⁻
```

### Data Flow

```
1. User loads video
2. VideoPlayerViewModel.startPoseDetection() called
3. PoseDetectionService processes frames:
   - For each frame with detection:
     a. Call progressHandler with PoseData
     b. VideoPlayerViewModel filters frame incrementally
     c. Append to poseData array
     d. Update UI
4. When complete, poseData contains filtered poses
5. SkeletonOverlayView queries poseData via getCurrentPose()
```

---

## Files to Create/Modify

### New Files
- `KalmanFilter.swift` - Core Kalman filter implementation (4D constant velocity)
- `KalmanFilterConfig.swift` - Configuration and joint-specific parameters
- `Matrix.swift` - Basic matrix operations (if not using external library)

### Modified Files
- `PoseDetectionService.swift` - Add per-frame callback to stream PoseData
- `VideoPlayerViewModel.swift` - Add incremental filtering logic, frame-to-index mapping, frame rate extraction
- `PoseData.swift` - No changes needed (already has timestamp)

### Optional Debug Files
- `FilterDebugView.swift` - UI for comparing raw vs filtered (debug builds)
- `BoneLengthMonitor.swift` - Diagnostic tool for validating filter quality

---

## Success Metrics

**Qualitative**:
- Visual smoothness of skeleton overlay during playback
- Reduced jitter compared to raw detections
- Maintained responsiveness to fast movements

**Quantitative**:
- RMS innovation should be ≈ sqrt(R) (indicates proper tuning)
- Bone length coefficient of variation < 10% (anatomical consistency)
- Velocity estimates should be reasonable (not jittery)

**Performance**:
- Incremental filtering overhead < 1ms per frame
- Total processing time similar to current (filtering is cheap)
- Memory overhead < 5 MB for typical video

---

## Future Enhancements

1. **Fixed-Lag Smoother** (partial backtracking)
   - Buffer last N frames (e.g., 10)
   - Apply local RTS smoothing within buffer
   - Improves accuracy while maintaining near-real-time operation

2. **Adaptive Parameter Tuning**
   - Innovation-based Q adjustment
   - Motion-dependent Q (increase during fast motion)

3. **Soft Physical Constraints**
   - Post-process with gentle bone length enforcement
   - Learn bone lengths from video (use median)
   - Stiffness ~0.2 for subtle correction

4. **Multi-Person Tracking**
   - Upgrade to nearest-neighbor association if needed
   - Track multiple people with separate filter sets

5. **3D Pose Estimation**
   - Integrate MediaPipe or similar for 3D keypoints
   - Apply constraints in 3D space (more valid than 2D)

---

## References

- Kalman, R.E. (1960). "A New Approach to Linear Filtering and Prediction Problems"
- Rauch, H.E., Tung, F., Striebel, C.T. (1965). "Maximum Likelihood Estimates of Linear Dynamic Systems"
- Welch & Bishop (2006). "An Introduction to the Kalman Filter" (UNC-Chapel Hill TR)
- Apple Vision Framework Documentation: VNDetectHumanBodyPoseRequest

---

*Document created: 2025-01-12*
*Last updated: 2025-01-12*
