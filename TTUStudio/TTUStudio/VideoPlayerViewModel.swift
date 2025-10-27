//
//  VideoPlayerViewModel.swift
//  TTUStudio
//
//  View model for tennis video player with real-time pose detection and swing analysis.
//
//  ARCHITECTURE:
//  This is the central coordination point for TTUStudio GUI, managing:
//  - Video playback (AVPlayer)
//  - Pose detection orchestration (PoseDetectionService from TTUCore)
//  - Tennis analysis (TennisAnalysisEngine from TTUCore)
//  - UI state synchronization (@Observable for SwiftUI reactivity)
//
//  DATA FLOW:
//  1. User loads video → triggers pose detection
//  2. PoseDetectionService extracts poses asynchronously
//  3. Each detected pose → TennisAnalysisEngine.processFrame()
//     - Applies Kalman filtering
//     - Stores raw and filtered poses
//  4. When pose detection completes → computeSwingFeatures()
//     - Extract wrist positions
//     - Compute velocity (1st derivative)
//     - Compute acceleration (2nd derivative)
//  5. detectSwings() finds swing events
//  6. UI updates reactively via @Observable
//
//  PLAYBACK SYNCHRONIZATION:
//  - AVPlayer time observer updates currentTime at ~60fps
//  - Chart and skeleton overlay query pose data by timestamp
//  - Perfect frame alignment using actual presentation timestamps
//
//  THREADING:
//  - @MainActor: All UI updates happen on main thread
//  - PoseDetectionService runs on background actor
//  - Progress updates marshalled to main thread via Task { @MainActor in ... }
//
//  STATE MANAGEMENT:
//  - @Observable macro: SwiftUI views auto-update when properties change
//  - No manual ObservableObject/Publishers needed
//  - Delegation pattern: Exposes TennisAnalysisEngine properties for convenience
//

import SwiftUI
import AVFoundation
import Combine
import Vision
import TTUCore

/// Main view model for TTUStudio video player
/// Coordinates video playback, pose detection, and swing analysis
/// @MainActor ensures all UI updates happen on main thread
/// @Observable enables automatic SwiftUI view updates
@MainActor
@Observable
class VideoPlayerViewModel {
    var player: AVPlayer?
    var currentTime: Double = 0.0
    var duration: Double = 0.0
    var isPlaying: Bool = false
    var playbackRate: Float = 1.0

    // Pose detection
    var showFilteredPoses: Bool = true    // Toggle between raw and filtered
    var isProcessingPoses: Bool = false
    var processingProgress: Double = 0.0
    var processingStatus: String = ""
    var showSkeleton: Bool = true
    var videoTransform: CGAffineTransform = .identity

    // Tennis analysis engine (from TTUCore framework)
    let analysisEngine = TennisAnalysisEngine()

    // Convenience properties that delegate to engine
    var rawPoseData: [PoseData] {
        return analysisEngine.rawPoseData
    }

    var filteredPoseData: [PoseData] {
        return analysisEngine.filteredPoseData
    }

    var poseData: [PoseData] {
        return showFilteredPoses ? filteredPoseData : rawPoseData
    }

    var cachedWristX: [(time: Double, value: Double)] {
        return analysisEngine.cachedWristX
    }

    var cachedWristY: [(time: Double, value: Double)] {
        return analysisEngine.cachedWristY
    }

    var cachedWristVelocity: [(time: Double, value: Double)] {
        return analysisEngine.cachedWristVelocity
    }

    var cachedWristAcceleration: [(time: Double, value: Double)] {
        return analysisEngine.cachedWristAcceleration
    }

    var detectedSwingStarts: [Double] {
        return analysisEngine.detectedSwingStarts
    }

    var detectedSwingIntervals: [(start: Double, end: Double)] {
        return analysisEngine.detectedSwingIntervals
    }

    // Detection parameters (delegate to engine)
    var minPeakHeight: Double {
        get { analysisEngine.minPeakHeight }
        set { analysisEngine.minPeakHeight = newValue }
    }

    var peakRange: Double {
        get { analysisEngine.peakRange }
        set { analysisEngine.peakRange = newValue }
    }

    var filterSettings: FilterSettings {
        get { analysisEngine.filterSettings }
        set { analysisEngine.filterSettings = newValue }
    }

    // Joint visibility controls
    var visibleJoints: Set<VNHumanBodyPoseObservation.JointName> = Set(allJointNames)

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
    private var rawFrameToIndex: [Int: Int] = [:]
    private var filteredFrameToIndex: [Int: Int] = [:]

    init() {}

    func loadVideo(url: URL) {
        let asset = AVURLAsset(url: url)
        let playerItem = AVPlayerItem(asset: asset)
        player = AVPlayer(playerItem: playerItem)
        currentAsset = asset

        // Reset analysis engine
        analysisEngine.reset()
        rawFrameToIndex.removeAll()
        filteredFrameToIndex.removeAll()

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

        // Reset engine and indices
        analysisEngine.reset()
        rawFrameToIndex.removeAll()
        filteredFrameToIndex.removeAll()

        do {
            _ = try await poseService.processPoses(
                from: asset,
                frameInterval: 2
            ) { [weak self] progress, status, rawPose in
                Task { @MainActor in
                    guard let self = self else { return }

                    self.processingProgress = progress
                    self.processingStatus = status

                    // Process frame through analysis engine
                    if let raw = rawPose {
                        // Build frame indices
                        let rawIndex = self.analysisEngine.rawPoseData.count
                        let filteredCount = self.analysisEngine.filteredPoseData.count

                        self.rawFrameToIndex[raw.frameNumber] = rawIndex
                        self.filteredFrameToIndex[raw.frameNumber] = filteredCount

                        // Let engine process the frame
                        self.analysisEngine.processFrame(raw)
                    }
                }
            }

            self.isProcessingPoses = false
            self.processingStatus = "Pose detection complete: \(rawPoseData.count) raw, \(filteredPoseData.count) filtered"

            // Compute swing analysis features using engine
            self.analysisEngine.computeSwingFeatures(frameRate: self.frameRate)
        } catch {
            self.isProcessingPoses = false
            self.processingStatus = "Error: \(error.localizedDescription)"
            print("Pose detection error: \(error)")
        }
    }

    /// Get the pose data for the current frame
    func getCurrentPose() -> PoseData? {
        let frameNumber = Int(currentTime * frameRate)
        // Round to nearest processed frame (every 2nd frame)
        let targetFrame = (frameNumber / 2) * 2

        if showFilteredPoses {
            guard let index = filteredFrameToIndex[targetFrame] else { return nil }
            guard index < filteredPoseData.count else { return nil }
            return filteredPoseData[index]
        } else {
            guard let index = rawFrameToIndex[targetFrame] else { return nil }
            guard index < rawPoseData.count else { return nil }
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

        // Step forward by one frame
        let frameTime = 1.0 / frameRate
        let newTime = min(currentTime + frameTime, duration)
        seek(to: newTime)
    }

    func stepBackward() {
        guard let player = player else { return }
        player.pause()
        isPlaying = false

        // Step backward by one frame
        let frameTime = 1.0 / frameRate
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

    // MARK: - Analysis Delegation

    func getWristXPositions() -> [(time: Double, value: Double)] {
        return analysisEngine.cachedWristX
    }

    func getWristYPositions() -> [(time: Double, value: Double)] {
        return analysisEngine.cachedWristY
    }

    func getWristVelocities() -> [(time: Double, value: Double)] {
        return analysisEngine.cachedWristVelocity
    }

    func getWristAccelerations() -> [(time: Double, value: Double)] {
        return analysisEngine.cachedWristAcceleration
    }

    func redetectSwings() {
        analysisEngine.redetectSwings()
    }
}
