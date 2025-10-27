//
//  PoseDetectionService.swift
//  TTUCore
//
//  Pose detection service using Apple's Vision framework for human body pose estimation.
//
//  VISION FRAMEWORK INTEGRATION:
//  - Uses VNDetectHumanBodyPoseRequest to detect 17 COCO keypoints per person
//  - Processes frames extracted from video using AVAssetReader
//  - Returns normalized coordinates (0-1) in Vision's coordinate system
//
//  TEMPORAL COHERENCE (VNSequenceRequestHandler):
//  - VNSequenceRequestHandler maintains state across frames for better tracking
//  - Provides smoother pose estimates than per-frame VNImageRequestHandler
//  - Essential for accurate motion analysis (reduces jitter)
//  - Combined with Kalman filtering for optimal results
//
//  COORDINATE SYSTEM:
//  - Vision framework uses bottom-left origin (OpenGL style)
//  - Automatically handles video orientation (portrait/landscape/upside-down)
//  - Returns coordinates already corrected for device orientation
//
//  FRAME PROCESSING:
//  - Default: Process every 2nd frame (30fps from 60fps video)
//  - Adjustable via frameInterval parameter
//  - Trade-off: More frames = better temporal resolution but slower processing
//
//  PERFORMANCE:
//  - Runs on background actor for async processing
//  - Typical speed: 5-10fps on M1/M2 Macs
//  - Memory: ~30KB per processed frame
//

import Foundation
import AVFoundation
import Vision
import CoreImage

/// Actor-based pose detection service for background video processing
/// Runs asynchronously to avoid blocking the main thread
public actor PoseDetectionService {

    public init() {}

    // Cache the video orientation for this processing session
    private var videoOrientation: CGImagePropertyOrientation = .up

    // Sequence handler for temporal coherence across frames
    // This is created once per video and reused for all frames to maintain state
    private var sequenceHandler: VNSequenceRequestHandler?

    // Enable/disable sequence-based detection (set to false to use per-frame detection)
    // RECOMMENDED: Keep true for best results (smoother tracking)
    public var useSequenceHandler: Bool = true

    /// Process video and extract poses from every Nth frame
    /// progressHandler receives: (progress, status, poseData?)
    /// poseData is provided for each detected frame for incremental processing
    public func processPoses(
        from asset: AVAsset,
        frameInterval: Int = 2,
        progressHandler: @escaping @Sendable (Double, String, PoseData?) -> Void
    ) async throws -> [PoseData] {

        var posesByFrame: [PoseData] = []

        // Get video track
        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw PoseDetectionError.noVideoTrack
        }

        let duration = try await asset.load(.duration)
        let frameRate = try await videoTrack.load(.nominalFrameRate)
        let totalFrames = Int(duration.seconds * Double(frameRate))

        // Extract video orientation from transform
        if let transform = try? await videoTrack.load(.preferredTransform) {
            videoOrientation = cgImageOrientationFromTransform(transform)
            print("Video orientation detected: \(videoOrientation)")
        }

        // Initialize sequence handler for temporal coherence
        if useSequenceHandler {
            sequenceHandler = VNSequenceRequestHandler()
            print("Using VNSequenceRequestHandler for temporal coherence")
        } else {
            sequenceHandler = nil
            print("Using VNImageRequestHandler (per-frame detection)")
        }

        // Setup asset reader
        let reader = try AVAssetReader(asset: asset)
        let outputSettings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        ]

        let output = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: outputSettings)
        reader.add(output)
        reader.startReading()

        var frameNumber = 0
        var processedCount = 0

        progressHandler(0.0, "Starting pose detection...", nil)

        while reader.status == .reading {
            autoreleasepool {
                guard let sampleBuffer = output.copyNextSampleBuffer() else {
                    return
                }

                // Process every Nth frame
                if frameNumber % frameInterval == 0 {
                    let timestamp = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds

                    if let poses = detectPoses(in: sampleBuffer) {
                        let poseData = PoseData(
                            frameNumber: frameNumber,
                            timestamp: timestamp,
                            detectedPoses: poses
                        )
                        posesByFrame.append(poseData)

                        // Stream this frame to caller for incremental processing
                        Task {
                            let progress = Double(frameNumber) / Double(totalFrames)
                            progressHandler(progress, "Processing frame \(processedCount + 1) of \(totalFrames / frameInterval)...", poseData)
                        }
                    } else {
                        // No pose detected in this frame
                        Task {
                            let progress = Double(frameNumber) / Double(totalFrames)
                            progressHandler(progress, "Processing frame \(processedCount + 1) of \(totalFrames / frameInterval)...", nil)
                        }
                    }

                    processedCount += 1
                }

                frameNumber += 1
            }
        }

        progressHandler(1.0, "Pose detection complete!", nil)

        if reader.status == .failed {
            throw PoseDetectionError.readerFailed(reader.error)
        }

        return posesByFrame
    }

    /// Detect poses in a single sample buffer
    private func detectPoses(in sampleBuffer: CMSampleBuffer) -> [DetectedPose]? {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            return nil
        }

        let request = VNDetectHumanBodyPoseRequest()
        request.revision = VNDetectHumanBodyPoseRequestRevision1

        do {
            // Try sequence handler first for temporal coherence
            if let seqHandler = sequenceHandler {
                do {
                    try seqHandler.perform([request], on: pixelBuffer, orientation: videoOrientation)
                } catch {
                    // Fallback to image handler if sequence handler fails
                    print("Sequence handler failed, falling back to image handler: \(error)")
                    let imageHandler = VNImageRequestHandler(
                        cvPixelBuffer: pixelBuffer,
                        orientation: videoOrientation,
                        options: [:]
                    )
                    try imageHandler.perform([request])
                }
            } else {
                // Use per-frame image handler
                let imageHandler = VNImageRequestHandler(
                    cvPixelBuffer: pixelBuffer,
                    orientation: videoOrientation,
                    options: [:]
                )
                try imageHandler.perform([request])
            }

            guard let observations = request.results else {
                return nil
            }

            // Convert observations to our model
            return observations.compactMap { DetectedPose(from: $0) }

        } catch {
            print("Pose detection error: \(error)")
            return nil
        }
    }

    /// Convert CGAffineTransform to CGImagePropertyOrientation
    private func cgImageOrientationFromTransform(_ transform: CGAffineTransform) -> CGImagePropertyOrientation {
        // Calculate the rotation angle from the transform matrix
        let angle = atan2(transform.b, transform.a)

        // Map angle to CGImagePropertyOrientation
        // Standard landscape video has identity transform (angle ≈ 0) and should be .up
        if abs(angle) < 0.01 {
            // 0 degrees - standard landscape orientation
            return .up
        } else if abs(angle - .pi / 2) < 0.01 {
            // 90 degrees clockwise - portrait with home button on right
            return .right
        } else if abs(angle - .pi) < 0.01 || abs(angle + .pi) < 0.01 {
            // 180 degrees - upside down
            return .down
        } else if abs(angle + .pi / 2) < 0.01 {
            // 90 degrees counter-clockwise - portrait with home button on left
            return .left
        } else {
            // Default orientation for standard video
            return .up
        }
    }
}

public enum PoseDetectionError: Error {
    case noVideoTrack
    case readerFailed(Error?)
}
