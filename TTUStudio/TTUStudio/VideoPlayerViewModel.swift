//
//  VideoPlayerViewModel.swift
//  TTUStudio
//
//  Created by Philipp Schmid on 10/11/25.
//

import SwiftUI
import AVFoundation
import Combine
import Vision

@MainActor
@Observable
class VideoPlayerViewModel {
    var player: AVPlayer?
    var currentTime: Double = 0.0
    var duration: Double = 0.0
    var isPlaying: Bool = false
    var playbackRate: Float = 1.0

    // Pose detection
    var rawPoseData: [PoseData] = []      // Unfiltered poses from Vision
    var filteredPoseData: [PoseData] = [] // Kalman filtered poses
    var showFilteredPoses: Bool = true    // Toggle between raw and filtered
    var isProcessingPoses: Bool = false
    var processingProgress: Double = 0.0
    var processingStatus: String = ""
    var showSkeleton: Bool = true
    var videoTransform: CGAffineTransform = .identity

    // Convenience property for accessing the active pose data
    var poseData: [PoseData] {
        return showFilteredPoses ? filteredPoseData : rawPoseData
    }

    // Kalman filtering
    var filterSettings = FilterSettings()
    private var jointFilters: [VNHumanBodyPoseObservation.JointName: KalmanFilter] = [:]
    private var rawFrameToIndex: [Int: Int] = [:]
    private var filteredFrameToIndex: [Int: Int] = [:]
    private var lastCentroid: CGPoint?

    // Joint visibility controls
    var visibleJoints: Set<VNHumanBodyPoseObservation.JointName> = Set(allJointNames)

    // Cached swing analysis features (computed once after pose detection)
    var cachedWristX: [(time: Double, value: Double)] = []
    var cachedWristY: [(time: Double, value: Double)] = []
    var cachedWristVelocity: [(time: Double, value: Double)] = []
    var cachedWristVelocityX: [(time: Double, value: Double)] = []  // Horizontal velocity component
    var cachedWristAcceleration: [(time: Double, value: Double)] = []
    var cachedForearmAngularSpeed: [(time: Double, value: Double)] = []  // ω_f in deg/s
    var cachedSwingEnergy: [(time: Double, value: Double)] = []  // S_t signal

    // Swing detection
    var detectedSwingStarts: [Double] = []  // Array of timestamps where swings start

    // Simple acceleration peak detection parameters
    var minPeakHeight: Double = 0.30        // Minimum peak height (30% of max acceleration)
    var peakRange: Double = 0.5             // Minimum seconds between peaks (peak range)

    // Body joints for tennis analysis (excluding head/face)
    static let allJointNames: [VNHumanBodyPoseObservation.JointName] = [
        .leftShoulder,
        .rightShoulder,
        .leftElbow,
        .rightElbow,
        .leftWrist,
        .rightWrist,
        .root,
        .leftHip,
        .rightHip,
        .leftKnee,
        .rightKnee,
        .leftAnkle,
        .rightAnkle
    ]

    private var timeObserver: Any?
    private var cancellables = Set<AnyCancellable>()
    private var currentAsset: AVAsset?
    private let poseService = PoseDetectionService()
    private var frameRate: Double = 30.0  // Will be extracted from video

    init() {}

    func loadVideo(url: URL) {
        let asset = AVURLAsset(url: url)
        let playerItem = AVPlayerItem(asset: asset)
        player = AVPlayer(playerItem: playerItem)
        currentAsset = asset

        // Clear previous pose data
        rawPoseData.removeAll()
        filteredPoseData.removeAll()
        rawFrameToIndex.removeAll()
        filteredFrameToIndex.removeAll()
        jointFilters.removeAll()
        lastCentroid = nil

        // Clear cached features
        cachedWristX.removeAll()
        cachedWristY.removeAll()
        cachedWristVelocity.removeAll()
        cachedWristVelocityX.removeAll()
        cachedWristAcceleration.removeAll()
        cachedForearmAngularSpeed.removeAll()
        cachedSwingEnergy.removeAll()
        detectedSwingStarts.removeAll()

        // Observe duration and get transform
        Task {
            do {
                let duration = try await asset.load(.duration)
                self.duration = duration.seconds

                // Get video track for transform and frame rate
                if let track = try? await asset.loadTracks(withMediaType: .video).first {
                    // Get transform
                    if let transform = try? await track.load(.preferredTransform) {
                        self.videoTransform = transform
                    }

                    // Extract actual frame rate
                    if let fps = try? await track.load(.nominalFrameRate) {
                        self.frameRate = Double(fps)
                        print("Video frame rate: \(self.frameRate) fps")
                    }
                }

                // Start pose detection automatically
                await startPoseDetection()
            } catch {
                print("Error loading duration: \(error)")
            }
        }

        // Observe playback time
        let interval = CMTime(seconds: 0.016, preferredTimescale: 600) // ~60fps
        timeObserver = player?.addPeriodicTimeObserver(forInterval: interval, queue: .main) { @MainActor [weak self] time in
            self?.currentTime = time.seconds
        }

        // Observe playback state
        NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)
            .sink { @MainActor [weak self] _ in
                self?.isPlaying = false
            }
            .store(in: &cancellables)
    }

    func startPoseDetection() async {
        guard let asset = currentAsset else { return }

        isProcessingPoses = true
        processingProgress = 0.0
        processingStatus = "Starting pose detection..."
        rawPoseData.removeAll()
        filteredPoseData.removeAll()
        rawFrameToIndex.removeAll()
        filteredFrameToIndex.removeAll()
        jointFilters.removeAll()
        lastCentroid = nil

        // Clear cached features
        cachedWristX.removeAll()
        cachedWristY.removeAll()
        cachedWristVelocity.removeAll()
        cachedWristVelocityX.removeAll()
        cachedWristAcceleration.removeAll()
        cachedForearmAngularSpeed.removeAll()
        cachedSwingEnergy.removeAll()
        detectedSwingStarts.removeAll()

        do {
            _ = try await poseService.processPoses(
                from: asset,
                frameInterval: 2
            ) { [weak self] progress, status, rawPose in
                Task { @MainActor in
                    guard let self = self else { return }

                    self.processingProgress = progress
                    self.processingStatus = status

                    // Store both raw and filtered poses
                    if let raw = rawPose {
                        // Store raw pose
                        let rawIndex = self.rawPoseData.count
                        self.rawPoseData.append(raw)
                        self.rawFrameToIndex[raw.frameNumber] = rawIndex

                        // Filter and store filtered pose
                        if let filtered = self.filterFrame(raw) {
                            let filteredIndex = self.filteredPoseData.count
                            self.filteredPoseData.append(filtered)
                            self.filteredFrameToIndex[filtered.frameNumber] = filteredIndex
                        }
                    }
                }
            }

            self.isProcessingPoses = false
            self.processingStatus = "Pose detection complete: \(rawPoseData.count) raw, \(filteredPoseData.count) filtered"

            // Compute swing analysis features once
            self.computeSwingFeatures()
        } catch {
            self.isProcessingPoses = false
            self.processingStatus = "Error: \(error.localizedDescription)"
            print("Pose detection error: \(error)")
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
                    confidence: joint.confidence  // Keep original confidence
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
        if jump > 0.3 {  // 30% of frame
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

    /// Get the pose data for the current frame
    func getCurrentPose() -> PoseData? {
        let frameNumber = Int(currentTime * frameRate)
        // Round to nearest processed frame (every 2nd frame)
        let targetFrame = (frameNumber / 2) * 2

        if showFilteredPoses {
            guard let index = filteredFrameToIndex[targetFrame] else { return nil }
            return filteredPoseData[index]
        } else {
            guard let index = rawFrameToIndex[targetFrame] else { return nil }
            return rawPoseData[index]
        }
    }

    func togglePlayPause() {
        guard let player = player else { return }

        if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            player.play()
            player.rate = playbackRate
            isPlaying = true
        }
    }

    func seek(to time: Double) {
        let cmTime = CMTime(seconds: time, preferredTimescale: 600)
        player?.seek(to: cmTime, toleranceBefore: .zero, toleranceAfter: .zero)
        currentTime = time
    }

    func stepForward() {
        guard let player = player else { return }
        player.pause()
        isPlaying = false

        // Step forward by one frame (assuming 30fps, adjust as needed)
        let frameTime = 1.0 / 30.0
        let newTime = min(currentTime + frameTime, duration)
        seek(to: newTime)
    }

    func stepBackward() {
        guard let player = player else { return }
        player.pause()
        isPlaying = false

        // Step backward by one frame
        let frameTime = 1.0 / 30.0
        let newTime = max(currentTime - frameTime, 0)
        seek(to: newTime)
    }

    func setPlaybackRate(_ rate: Float) {
        playbackRate = rate
        if isPlaying {
            player?.rate = rate
        }
    }

    func cleanup() {
        if let observer = timeObserver {
            player?.removeTimeObserver(observer)
            timeObserver = nil
        }
        player = nil
    }

    // MARK: - Joint Visibility Controls

    func toggleJointVisibility(_ joint: VNHumanBodyPoseObservation.JointName) {
        if visibleJoints.contains(joint) {
            visibleJoints.remove(joint)
        } else {
            visibleJoints.insert(joint)
        }
    }

    func selectAllJoints() {
        visibleJoints = Set(Self.allJointNames)
    }

    func deselectAllJoints() {
        visibleJoints.removeAll()
    }

    func isJointVisible(_ joint: VNHumanBodyPoseObservation.JointName) -> Bool {
        return visibleJoints.contains(joint)
    }

    // MARK: - Swing Analysis Features

    /// Compute all swing analysis features and populate cache
    private func computeSwingFeatures() {
        // Compute base features
        cachedWristX = computeWristXPositions()
        cachedWristY = computeWristYPositions()
        cachedWristVelocity = computeWristVelocities()
        cachedWristVelocityX = computeWristVelocitiesX()  // Horizontal velocity
        cachedWristAcceleration = computeWristAccelerations()

        // Verify frame interval is correct
        if cachedWristX.count >= 3 {
            let dt1 = cachedWristX[1].time - cachedWristX[0].time
            let dt2 = cachedWristX[2].time - cachedWristX[1].time
            print("Swing features computed: \(cachedWristX.count) data points")
            print("Frame interval verification: dt between frames = \(String(format: "%.4f", dt1))s, \(String(format: "%.4f", dt2))s (expected ~\(String(format: "%.4f", 2.0/frameRate))s for frameInterval=2)")
        } else {
            print("Swing features computed: \(cachedWristX.count) data points")
        }

        // Detect swing starts and ends using simple peak-based approach
        detectSwingsSimple()
    }

    /// Calculate angle between three points (in degrees)
    private func calculateAngle(_ p1: CGPoint, _ p2: CGPoint, _ p3: CGPoint) -> Double {
        let v1 = CGPoint(x: p1.x - p2.x, y: p1.y - p2.y)
        let v2 = CGPoint(x: p3.x - p2.x, y: p3.y - p2.y)

        let dot = v1.x * v2.x + v1.y * v2.y
        let mag1 = sqrt(v1.x * v1.x + v1.y * v1.y)
        let mag2 = sqrt(v2.x * v2.x + v2.y * v2.y)

        guard mag1 > 0 && mag2 > 0 else { return 0 }

        let cosAngle = dot / (mag1 * mag2)
        let angle = acos(max(-1, min(1, cosAngle))) // Clamp to [-1, 1]
        return angle * 180.0 / .pi
    }

    /// Calculate distance between two points
    private func distance(_ p1: CGPoint, _ p2: CGPoint) -> Double {
        let dx = p2.x - p1.x
        let dy = p2.y - p1.y
        return sqrt(dx * dx + dy * dy)
    }

    // MARK: - Public Getters (return cached values)

    func getWristXPositions() -> [(time: Double, value: Double)] {
        return cachedWristX
    }

    func getWristYPositions() -> [(time: Double, value: Double)] {
        return cachedWristY
    }

    func getWristVelocities() -> [(time: Double, value: Double)] {
        return cachedWristVelocity
    }

    func getWristAccelerations() -> [(time: Double, value: Double)] {
        return cachedWristAcceleration
    }

    // MARK: - Private Computation Methods (called once)

    /// Extract wrist X positions over time
    private func computeWristXPositions() -> [(time: Double, value: Double)] {
        return poseData.compactMap { frame -> (time: Double, value: Double)? in
            guard let pose = frame.detectedPoses.first,
                  let wrist = pose.joints[.rightWrist] else { return nil }
            return (time: frame.timestamp, value: Double(wrist.position.x))
        }
    }

    /// Extract wrist Y positions over time
    private func computeWristYPositions() -> [(time: Double, value: Double)] {
        return poseData.compactMap { frame -> (time: Double, value: Double)? in
            guard let pose = frame.detectedPoses.first,
                  let wrist = pose.joints[.rightWrist] else { return nil }
            return (time: frame.timestamp, value: Double(wrist.position.y))
        }
    }

    /// Calculate wrist velocity magnitude over time
    private func computeWristVelocities() -> [(time: Double, value: Double)] {
        let xPositions = computeWristXPositions()
        let yPositions = computeWristYPositions()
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

    /// Calculate wrist acceleration magnitude over time
    private func computeWristAccelerations() -> [(time: Double, value: Double)] {
        let velocities = computeWristVelocities()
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

    /// Calculate horizontal (X) wrist velocity over time
    /// Positive = moving right (forward for right-handed player)
    private func computeWristVelocitiesX() -> [(time: Double, value: Double)] {
        let xPositions = computeWristXPositions()
        guard xPositions.count >= 2 else { return [] }

        var velocities: [(time: Double, value: Double)] = []

        for i in 1..<xPositions.count {
            let dt = xPositions[i].time - xPositions[i-1].time
            guard dt > 0 else { continue }

            let dx = xPositions[i].value - xPositions[i-1].value
            let vx = dx / dt  // Keep sign for direction

            velocities.append((time: xPositions[i].time, value: vx))
        }

        return velocities
    }

    // MARK: - Swing Detection

    /// Detect acceleration peaks - simple and straightforward
    private func detectSwingsSimple() {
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

        print("  Global max acceleration: \(String(format: "%.3f", globalMax))")
        print("  Threshold: \(String(format: "%.3f", threshold)) (\(minPeakHeight*100)% of max)")

        // Find all local maxima above threshold with peak range enforcement
        var peaks: [(time: Double, value: Double)] = []

        for i in 1..<(cachedWristAcceleration.count - 1) {
            let prev = cachedWristAcceleration[i - 1].value
            let curr = cachedWristAcceleration[i].value
            let next = cachedWristAcceleration[i + 1].value

            // Is it a local maximum above threshold?
            if curr > prev && curr > next && curr >= threshold {
                let time = cachedWristAcceleration[i].time

                // Check peak range from last detected peak
                if let lastPeak = peaks.last {
                    let timeSinceLastPeak = time - lastPeak.time
                    if timeSinceLastPeak >= peakRange {
                        peaks.append((time: time, value: curr))
                    } else {
                        // Within range: keep the higher peak
                        if curr > lastPeak.value {
                            peaks.removeLast()
                            peaks.append((time: time, value: curr))
                        }
                    }
                } else {
                    peaks.append((time: time, value: curr))
                }
            }
        }

        // Store peak times as swing starts
        detectedSwingStarts = peaks.map { $0.time }

        // Print results
        for (index, peak) in peaks.enumerated() {
            print("  Peak \(index + 1): time=\(String(format: "%.2f", peak.time))s, value=\(String(format: "%.3f", peak.value))")
        }

        print("Detection complete: \(detectedSwingStarts.count) peaks found")
    }

    /// Re-run swing detection with current parameter settings
    func redetectSwings() {
        print("\n--- Re-detecting swings ---")
        detectSwingsSimple()
    }
}
