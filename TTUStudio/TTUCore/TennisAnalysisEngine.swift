//
//  TennisAnalysisEngine.swift
//  TTUCore
//
//  Tennis stroke analysis engine - detects and analyzes tennis swings from pose data.
//
//  ARCHITECTURE:
//  1. Pose Processing: Raw pose data → Kalman filtering → Filtered pose data
//  2. Feature Extraction: Filtered poses → Wrist position → Velocity → Acceleration
//  3. Swing Detection: Acceleration peaks → Match wrist Y peaks → Validate duration/gaps
//
//  DETECTION ALGORITHM:
//  Step 1: Find acceleration peaks (swing starts)
//    - Compute wrist acceleration from filtered position data
//    - Detect local maxima above threshold (30% of max acceleration)
//    - Enforce minimum time between peaks (0.5s)
//
//  Step 2: Match wrist Y peaks (swing ends)
//    - For each acceleration peak, search forward for wrist Y peak
//    - Search window: 2.5 seconds after acceleration peak
//    - Select highest Y value in window (top of follow-through)
//
//  Step 3: Validate swing intervals
//    - Duration must be 0.4-1.5 seconds
//    - Minimum 1.0s gap between end of one swing and start of next
//    - No overlap with existing valid swings
//
//  COORDINATE SYSTEM:
//  - Vision framework: Bottom-left origin, Y increases upward
//  - Wrist Y peak = top of follow-through (highest point)
//  - All positions normalized (0-1) range
//
//  KEY PARAMETERS:
//  - minPeakHeight: 0.30 (30% of max acceleration)
//  - peakRange: 0.5s (minimum time between acceleration peaks)
//  - minSwingDuration: 0.4s
//  - maxSwingDuration: 1.5s
//  - minGapBetweenSwings: 1.0s
//  - smoothingStrength: 0.4 (Kalman filter, lower = more responsive)
//

import Foundation
import Vision
import CoreGraphics

/// Core tennis analysis engine that processes pose data and detects swings
/// This class is @Observable so SwiftUI views can reactively update when data changes
@Observable
public class TennisAnalysisEngine {

    // Pose data storage
    public var rawPoseData: [PoseData] = []
    public var filteredPoseData: [PoseData] = []

    // Kalman filtering
    public var filterSettings = FilterSettings()
    private var jointFilters: [VNHumanBodyPoseObservation.JointName: KalmanFilter] = [:]
    private var rawFrameToIndex: [Int: Int] = [:]
    private var filteredFrameToIndex: [Int: Int] = [:]
    private var lastCentroid: CGPoint?

    // Cached swing analysis features
    public var cachedWristX: [(time: Double, value: Double)] = []
    public var cachedWristY: [(time: Double, value: Double)] = []
    public var cachedWristVelocity: [(time: Double, value: Double)] = []
    public var cachedWristVelocityX: [(time: Double, value: Double)] = []
    public var cachedWristAcceleration: [(time: Double, value: Double)] = []

    // Swing detection results
    public var detectedSwingStarts: [Double] = []
    public var detectedSwingIntervals: [(start: Double, end: Double)] = []

    // Detection parameters
    public var minPeakHeight: Double = 0.30  // Peak threshold (30% of max acceleration)
    public var peakRange: Double = 0.5  // Minimum time between acceleration peaks (seconds)
    public var validStartTime: Double = 0.0  // Ignore events before this time
    public var validEndTime: Double = Double.infinity  // Ignore events after this time
    public var minSwingDuration: Double = 0.4  // Minimum swing duration (seconds)
    public var maxSwingDuration: Double = 1.5  // Maximum swing duration (seconds)
    public var minGapBetweenSwings: Double = 1.0  // Minimum time gap between end of one swing and start of next (seconds)

    public init() {}

    // MARK: - Pose Processing

    /// Reset all data
    public func reset() {
        rawPoseData.removeAll()
        filteredPoseData.removeAll()
        rawFrameToIndex.removeAll()
        filteredFrameToIndex.removeAll()
        jointFilters.removeAll()
        lastCentroid = nil

        cachedWristX.removeAll()
        cachedWristY.removeAll()
        cachedWristVelocity.removeAll()
        cachedWristVelocityX.removeAll()
        cachedWristAcceleration.removeAll()
        detectedSwingStarts.removeAll()
        detectedSwingIntervals.removeAll()
    }

    /// Process a raw pose frame and add filtered version
    ///
    /// This is the main entry point for adding pose data to the engine.
    /// Called once per detected frame during video processing.
    ///
    /// Process:
    /// 1. Store raw pose data for reference
    /// 2. Apply Kalman filtering to each joint
    /// 3. Store filtered version for analysis
    ///
    /// - Parameter raw: Raw pose data from Vision framework (VNSequenceRequestHandler)
    public func processFrame(_ raw: PoseData) {
        // Store raw pose
        let rawIndex = rawPoseData.count
        rawPoseData.append(raw)
        rawFrameToIndex[raw.frameNumber] = rawIndex

        // Filter and store filtered pose
        if let filtered = filterFrame(raw) {
            let filteredIndex = filteredPoseData.count
            filteredPoseData.append(filtered)
            filteredFrameToIndex[filtered.frameNumber] = filteredIndex
        }
    }

    /// Filter a single frame using Kalman filters for smooth joint tracking
    ///
    /// Kalman filtering is ESSENTIAL for derivative calculations:
    /// - Raw pose data has jitter/noise
    /// - Computing velocity (1st derivative) amplifies noise
    /// - Computing acceleration (2nd derivative) amplifies it further
    /// - Without filtering, acceleration has extreme spikes (100x normal values)
    ///
    /// Each joint gets its own Kalman filter that tracks:
    /// - Position: [x, y]
    /// - Velocity: [vx, vy]
    ///
    /// Filter persists across frames for temporal coherence.
    ///
    /// - Parameter raw: Raw pose data for this frame
    /// - Returns: Filtered pose data, or nil if no valid pose detected
    private func filterFrame(_ raw: PoseData) -> PoseData? {
        // Select primary pose (single person)
        guard let primaryPose = selectPrimaryPose(from: raw) else {
            return nil
        }

        // If filtering is disabled, return raw data directly
        if !filterSettings.filteringEnabled {
            return PoseData(
                frameNumber: raw.frameNumber,
                timestamp: raw.timestamp,
                detectedPoses: [primaryPose]
            )
        }

        var filteredJoints: [VNHumanBodyPoseObservation.JointName: DetectedPose.Joint] = [:]

        // Filter each joint
        for (jointName, joint) in primaryPose.joints {
            // Get or create filter for this joint
            if jointFilters[jointName] == nil {
                let baseConfig = KalmanFilterConfig.forJoint(jointName)
                let adjustedConfig = filterSettings.adjustedConfig(base: baseConfig)
                jointFilters[jointName] = KalmanFilter(config: adjustedConfig)
            }

            guard let filter = jointFilters[jointName] else { continue }

            // Process observation through filter
            filter.process(observation: joint, timestamp: raw.timestamp)

            // Only include if filter is valid
            if filter.valid {
                filteredJoints[jointName] = DetectedPose.Joint(
                    position: filter.position,
                    confidence: joint.confidence
                )
            }
        }

        // Return filtered pose data
        return PoseData(
            frameNumber: raw.frameNumber,
            timestamp: raw.timestamp,
            detectedPoses: [DetectedPose(
                joints: filteredJoints,
                confidence: primaryPose.confidence
            )]
        )
    }

    /// Select primary pose for single-person tracking
    private func selectPrimaryPose(from frame: PoseData) -> DetectedPose? {
        guard !frame.detectedPoses.isEmpty else { return nil }

        // Single person? Easy.
        if frame.detectedPoses.count == 1 {
            let pose = frame.detectedPoses[0]
            lastCentroid = centroid(pose)
            return pose
        }

        // Multiple people: find closest to previous centroid
        guard let prev = lastCentroid else {
            // First frame: pick highest confidence
            let pose = frame.detectedPoses.max(by: { $0.confidence < $1.confidence })!
            lastCentroid = centroid(pose)
            return pose
        }

        let closest = frame.detectedPoses.min(by: { pose1, pose2 in
            distance(centroid(pose1), prev) < distance(centroid(pose2), prev)
        })!

        // Sanity check: did we jump too far?
        let jump = distance(centroid(closest), prev)
        if jump > 0.3 {
            print("Warning: Large pose jump at frame \(frame.frameNumber): \(jump)")
        }

        lastCentroid = centroid(closest)
        return closest
    }

    /// Calculate centroid of a pose
    private func centroid(_ pose: DetectedPose) -> CGPoint {
        let positions = pose.joints.values.map { $0.position }
        guard !positions.isEmpty else { return .zero }

        let avgX = positions.map { $0.x }.reduce(0, +) / Double(positions.count)
        let avgY = positions.map { $0.y }.reduce(0, +) / Double(positions.count)
        return CGPoint(x: avgX, y: avgY)
    }

    // MARK: - Feature Computation

    /// Compute all swing analysis features
    public func computeSwingFeatures(frameRate: Double) {
        cachedWristX = computeWristXPositions()
        cachedWristY = computeWristYPositions()
        cachedWristVelocity = computeWristVelocities()
        cachedWristVelocityX = computeWristVelocitiesX()
        cachedWristAcceleration = computeWristAccelerations()

        // Verify frame interval
        if cachedWristX.count >= 3 {
            let dt1 = cachedWristX[1].time - cachedWristX[0].time
            let dt2 = cachedWristX[2].time - cachedWristX[1].time
            print("Swing features computed: \(cachedWristX.count) data points")
            print("Frame interval: \(String(format: "%.4f", dt1))s, \(String(format: "%.4f", dt2))s")
        }

        detectSwings()
    }

    private func computeWristXPositions() -> [(time: Double, value: Double)] {
        return filteredPoseData.compactMap { frame -> (time: Double, value: Double)? in
            guard let pose = frame.detectedPoses.first,
                  let wrist = pose.joints[.rightWrist] else { return nil }
            return (time: frame.timestamp, value: Double(wrist.position.x))
        }
    }

    private func computeWristYPositions() -> [(time: Double, value: Double)] {
        return filteredPoseData.compactMap { frame -> (time: Double, value: Double)? in
            guard let pose = frame.detectedPoses.first,
                  let wrist = pose.joints[.rightWrist] else { return nil }
            return (time: frame.timestamp, value: Double(wrist.position.y))
        }
    }

    private func computeWristVelocities() -> [(time: Double, value: Double)] {
        let xPositions = cachedWristX.isEmpty ? computeWristXPositions() : cachedWristX
        let yPositions = cachedWristY.isEmpty ? computeWristYPositions() : cachedWristY
        guard xPositions.count >= 2, yPositions.count >= 2 else { return [] }

        var velocities: [(time: Double, value: Double)] = []

        for i in 1..<min(xPositions.count, yPositions.count) {
            let dt = xPositions[i].time - xPositions[i-1].time
            guard dt > 0 else { continue }

            let dx = xPositions[i].value - xPositions[i-1].value
            let dy = yPositions[i].value - yPositions[i-1].value

            let vx = dx / dt
            let vy = dy / dt
            let magnitude = sqrt(vx * vx + vy * vy)

            velocities.append((time: xPositions[i].time, value: magnitude))
        }

        return velocities
    }

    private func computeWristVelocitiesX() -> [(time: Double, value: Double)] {
        let xPositions = cachedWristX.isEmpty ? computeWristXPositions() : cachedWristX
        guard xPositions.count >= 2 else { return [] }

        var velocities: [(time: Double, value: Double)] = []

        for i in 1..<xPositions.count {
            let dt = xPositions[i].time - xPositions[i-1].time
            guard dt > 0 else { continue }

            let dx = xPositions[i].value - xPositions[i-1].value
            let vx = dx / dt

            velocities.append((time: xPositions[i].time, value: vx))
        }

        return velocities
    }

    private func computeWristAccelerations() -> [(time: Double, value: Double)] {
        let velocities = cachedWristVelocity.isEmpty ? computeWristVelocities() : cachedWristVelocity
        guard velocities.count >= 2 else { return [] }

        var accelerations: [(time: Double, value: Double)] = []

        for i in 1..<velocities.count {
            let dt = velocities[i].time - velocities[i-1].time
            guard dt > 0 else { continue }

            let dv = velocities[i].value - velocities[i-1].value
            let acceleration = abs(dv / dt)

            accelerations.append((time: velocities[i].time, value: acceleration))
        }

        return accelerations
    }

    // MARK: - Swing Detection

    /// Detect tennis swings using a two-stage peak detection algorithm
    ///
    /// ALGORITHM OVERVIEW:
    /// This is the core swing detection method that identifies tennis strokes by finding
    /// characteristic motion patterns in the wrist trajectory.
    ///
    /// Stage 1 - Find Acceleration Peaks (Swing Starts):
    /// - Acceleration peaks correspond to the moment of maximum racket speed
    /// - Detect local maxima in wrist acceleration signal
    /// - Threshold: 30% of maximum acceleration across entire video
    /// - Enforces minimum time between peaks (0.5s) to avoid double-detection
    ///
    /// Stage 2 - Match Wrist Y Peaks (Swing Ends):
    /// - After acceleration peak, wrist continues upward in follow-through
    /// - Search forward 2.5s for highest wrist Y position (top of follow-through)
    /// - This gives us swing interval: [acceleration_peak, wrist_y_peak]
    ///
    /// Stage 3 - Validation:
    /// - Duration must be 0.4-1.5 seconds (realistic swing timing)
    /// - Minimum 1.0s gap between end of one swing and start of next
    /// - No overlap with existing valid swings
    ///
    /// WHY THIS WORKS:
    /// - Tennis swings have consistent biomechanics:
    ///   1. Acceleration phase: Racket speeds up (we detect this peak)
    ///   2. Contact: Ball impact (happens near acceleration peak)
    ///   3. Follow-through: Arm continues upward (wrist Y peak)
    /// - Timing constraints filter out false positives (gestures, preparation moves)
    ///
    /// OUTPUT:
    /// - detectedSwingStarts: All detected timestamps (start + end for each swing)
    /// - detectedSwingIntervals: [(start, end)] tuples for each valid swing
    ///
    public func detectSwings() {
        detectedSwingStarts.removeAll()
        detectedSwingIntervals.removeAll()

        guard cachedWristAcceleration.count > 10 else {
            print("Acceleration peak detection: Not enough data")
            return
        }

        print("Swing detection starting...")
        print("  Acceleration data points: \(cachedWristAcceleration.count)")
        print("  Wrist Y data points: \(cachedWristY.count)")
        print("  Parameters: minPeakHeight=\(minPeakHeight*100)%, peakRange=\(peakRange)s")

        // Find global maximum acceleration to set adaptive threshold
        // This makes detection robust to different video qualities and camera distances
        let globalMax = cachedWristAcceleration.map { $0.value }.max() ?? 1.0
        let threshold = globalMax * minPeakHeight

        print("  Acceleration max: \(String(format: "%.3f", globalMax))")
        print("  Threshold: \(String(format: "%.3f", threshold))")

        // Step 1: Find acceleration peaks (swing starts)
        // Local maximum detection: point higher than both neighbors
        var accelPeaks: [(time: Double, value: Double)] = []

        for i in 1..<(cachedWristAcceleration.count - 1) {
            let prev = cachedWristAcceleration[i - 1].value
            let curr = cachedWristAcceleration[i].value
            let next = cachedWristAcceleration[i + 1].value

            if curr > prev && curr > next && curr >= threshold {
                let time = cachedWristAcceleration[i].time

                if let lastPeak = accelPeaks.last {
                    let timeSinceLastPeak = time - lastPeak.time
                    if timeSinceLastPeak >= peakRange {
                        accelPeaks.append((time: time, value: curr))
                    } else if curr > lastPeak.value {
                        accelPeaks.removeLast()
                        accelPeaks.append((time: time, value: curr))
                    }
                } else {
                    accelPeaks.append((time: time, value: curr))
                }
            }
        }

        print("  Found \(accelPeaks.count) acceleration peaks (swing starts)")

        // Step 2: For each swing start, find the corresponding wrist Y peak (swing end)
        var allEvents: [(time: Double, type: String)] = []
        var usedEndTimes = Set<Double>()
        var validSwings: [(start: Double, end: Double)] = []  // Track valid swing time ranges
        let endTimeTolerance = 0.1  // Consider ends within 0.1s as duplicates
        let overlapTolerance = 0.2  // Allow small overlaps up to 0.2s

        var validSwingCount = 0
        var rejectedByDuration = 0
        var rejectedByOverlap = 0
        var rejectedByGap = 0

        for (index, startPeak) in accelPeaks.enumerated() {
            print("  Swing \(index + 1) start: \(String(format: "%.2f", startPeak.time))s")

            // Check minimum gap from previous swing
            if let lastSwing = validSwings.last {
                let gapFromPrevious = startPeak.time - lastSwing.end
                if gapFromPrevious < minGapBetweenSwings {
                    rejectedByGap += 1
                    print("    → REJECTED (gap=\(String(format: "%.2f", gapFromPrevious))s < minimum \(minGapBetweenSwings)s from previous swing end)")
                    continue
                }
            }

            // Look for wrist Y peak within next 2.5 seconds, avoiding already-used ends
            if let endTime = findNextWristYPeak(after: startPeak.time, maxLookAhead: 2.5, excluding: usedEndTimes, tolerance: endTimeTolerance) {
                let duration = endTime - startPeak.time

                // Validate swing duration
                guard duration >= minSwingDuration && duration <= maxSwingDuration else {
                    rejectedByDuration += 1
                    print("    → end: \(String(format: "%.2f", endTime))s (Δ=\(String(format: "%.2f", duration))s) ✗ REJECTED (duration out of range [\(minSwingDuration), \(maxSwingDuration)])")
                    continue
                }

                // Check for overlap with existing valid swings
                var overlaps = false
                for existingSwing in validSwings {
                    // Reject if new swing's start falls within an existing swing (with small tolerance)
                    if startPeak.time >= (existingSwing.start - overlapTolerance) &&
                       startPeak.time <= (existingSwing.end + overlapTolerance) {
                        overlaps = true
                        rejectedByOverlap += 1
                        print("    → end: \(String(format: "%.2f", endTime))s (Δ=\(String(format: "%.2f", duration))s) ✗ REJECTED (start overlaps with existing swing at \(String(format: "%.2f", existingSwing.start))s-\(String(format: "%.2f", existingSwing.end))s)")
                        break
                    }

                    // Also reject if new swing's end falls within an existing swing
                    if endTime >= (existingSwing.start - overlapTolerance) &&
                       endTime <= (existingSwing.end + overlapTolerance) {
                        overlaps = true
                        rejectedByOverlap += 1
                        print("    → end: \(String(format: "%.2f", endTime))s (Δ=\(String(format: "%.2f", duration))s) ✗ REJECTED (end overlaps with existing swing at \(String(format: "%.2f", existingSwing.start))s-\(String(format: "%.2f", existingSwing.end))s)")
                        break
                    }
                }

                if !overlaps {
                    allEvents.append((time: startPeak.time, type: "start"))
                    allEvents.append((time: endTime, type: "end"))
                    usedEndTimes.insert(endTime)
                    validSwings.append((start: startPeak.time, end: endTime))
                    validSwingCount += 1
                    print("    → end: \(String(format: "%.2f", endTime))s (Δ=\(String(format: "%.2f", duration))s) ✓")
                }
            } else {
                print("    → end: NOT FOUND (or already used)")
            }
        }

        print("  Valid swings: \(validSwingCount), Rejected by duration: \(rejectedByDuration), Rejected by gap: \(rejectedByGap), Rejected by overlap: \(rejectedByOverlap)")

        // Filter swing intervals by valid time range
        detectedSwingIntervals = validSwings.filter { swing in
            swing.start >= validStartTime && swing.end <= validEndTime
        }

        // Sort all events by time and extract timestamps
        let allTimestamps = allEvents.sorted { $0.time < $1.time }.map { $0.time }

        // Filter by valid time range
        let filteredTimestamps = allTimestamps.filter { time in
            time >= validStartTime && time <= validEndTime
        }

        detectedSwingStarts = filteredTimestamps

        let filteredCount = allTimestamps.count - filteredTimestamps.count
        if filteredCount > 0 {
            print("  Filtered out \(filteredCount) events outside time range [\(validStartTime), \(validEndTime)]")
        }
        print("Detection complete: \(detectedSwingStarts.count) total events (from \(validSwingCount) valid swings, \(rejectedByDuration) rejected)")
        print("  Swing intervals: \(detectedSwingIntervals.count)")
    }

    /// Find the next local maximum in wrist Y position after a given time, excluding already-used peaks
    private func findNextWristYPeak(after startTime: Double, maxLookAhead: Double, excluding usedTimes: Set<Double> = [], tolerance: Double = 0.1) -> Double? {
        let endTime = startTime + maxLookAhead

        // Find the window of wrist Y data to search
        var searchWindow: [(time: Double, value: Double)] = []
        for point in cachedWristY {
            if point.time > startTime && point.time <= endTime {
                searchWindow.append(point)
            }
        }

        guard searchWindow.count >= 3 else { return nil }

        // Find all local maxima in the search window
        var localMaxima: [(time: Double, value: Double)] = []

        for i in 1..<(searchWindow.count - 1) {
            let prev = searchWindow[i - 1].value
            let curr = searchWindow[i].value
            let next = searchWindow[i + 1].value

            // Is this a local maximum?
            if curr > prev && curr > next {
                localMaxima.append((time: searchWindow[i].time, value: curr))
            }
        }

        // Filter out already-used peaks (within tolerance)
        let availableMaxima = localMaxima.filter { candidate in
            !usedTimes.contains { usedTime in
                abs(candidate.time - usedTime) < tolerance
            }
        }

        // Return the highest available peak
        return availableMaxima.max(by: { $0.value < $1.value })?.time
    }

    /// Re-detect swings with current parameters
    public func redetectSwings() {
        print("\n--- Re-detecting swings ---")
        detectSwings()
    }

    // MARK: - Helpers

    /// Calculate angle between three points (in degrees)
    public func calculateAngle(_ p1: CGPoint, _ p2: CGPoint, _ p3: CGPoint) -> Double {
        let v1 = CGPoint(x: p1.x - p2.x, y: p1.y - p2.y)
        let v2 = CGPoint(x: p3.x - p2.x, y: p3.y - p2.y)

        let dot = v1.x * v2.x + v1.y * v2.y
        let mag1 = sqrt(v1.x * v1.x + v1.y * v1.y)
        let mag2 = sqrt(v2.x * v2.x + v2.y * v2.y)

        guard mag1 > 0 && mag2 > 0 else { return 0 }

        let cosAngle = dot / (mag1 * mag2)
        let angle = acos(max(-1, min(1, cosAngle)))
        return angle * 180.0 / .pi
    }
}
