//
//  TennisAnalysisEngine.swift
//  TTUCore
//
//  Tennis stroke analysis engine - pure business logic
//

import Foundation
import Vision
import CoreGraphics

/// Core tennis analysis engine that processes pose data and detects swings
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

    // Detection parameters
    public var minPeakHeight: Double = 0.30
    public var peakRange: Double = 0.5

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
    }

    /// Process a raw pose frame and add filtered version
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

    /// Filter a single frame using Kalman filters
    private func filterFrame(_ raw: PoseData) -> PoseData? {
        // Select primary pose (single person)
        guard let primaryPose = selectPrimaryPose(from: raw) else {
            return nil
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

    /// Detect acceleration peaks
    public func detectSwings() {
        detectedSwingStarts.removeAll()

        guard cachedWristAcceleration.count > 10 else {
            print("Acceleration peak detection: Not enough data")
            return
        }

        print("Acceleration peak detection starting...")
        print("  Data points: \(cachedWristAcceleration.count)")
        print("  Parameters: minPeakHeight=\(minPeakHeight*100)%, peakRange=\(peakRange)s")

        // Find global maximum
        let globalMax = cachedWristAcceleration.map { $0.value }.max() ?? 1.0
        let threshold = globalMax * minPeakHeight

        print("  Global max: \(String(format: "%.3f", globalMax))")
        print("  Threshold: \(String(format: "%.3f", threshold))")

        // Find all local maxima above threshold
        var peaks: [(time: Double, value: Double)] = []

        for i in 1..<(cachedWristAcceleration.count - 1) {
            let prev = cachedWristAcceleration[i - 1].value
            let curr = cachedWristAcceleration[i].value
            let next = cachedWristAcceleration[i + 1].value

            if curr > prev && curr > next && curr >= threshold {
                let time = cachedWristAcceleration[i].time

                if let lastPeak = peaks.last {
                    let timeSinceLastPeak = time - lastPeak.time
                    if timeSinceLastPeak >= peakRange {
                        peaks.append((time: time, value: curr))
                    } else if curr > lastPeak.value {
                        peaks.removeLast()
                        peaks.append((time: time, value: curr))
                    }
                } else {
                    peaks.append((time: time, value: curr))
                }
            }
        }

        detectedSwingStarts = peaks.map { $0.time }

        for (index, peak) in peaks.enumerated() {
            print("  Peak \(index + 1): time=\(String(format: "%.2f", peak.time))s, value=\(String(format: "%.3f", peak.value))")
        }

        print("Detection complete: \(detectedSwingStarts.count) peaks found")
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
