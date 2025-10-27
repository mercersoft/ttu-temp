//
//  PoseData.swift
//  TTUCore
//
//  Core data structures for representing detected human poses from video frames.
//
//  DATA MODEL:
//  - Each video frame can contain 0 or more detected people
//  - Each person has 17 COCO keypoints (joints) with positions and confidence scores
//  - Coordinates are normalized (0-1) with Vision framework's coordinate system:
//      * Origin at BOTTOM-LEFT
//      * X increases to the right
//      * Y increases upward
//  - NOTE: SwiftUI uses TOP-LEFT origin, so Y must be flipped when rendering
//
//  COORDINATE TRANSFORMATION:
//  - Vision framework automatically handles video orientation when passed to VNImageRequestHandler
//  - Raw pixel coordinates are converted to normalized (0-1) range
//  - For rendering: CGPoint(x: joint.x * width, y: (1.0 - joint.y) * height)
//
//  FILTERING:
//  - Head/face joints (nose, eyes, ears, neck) are excluded for tennis analysis
//  - Only joints with confidence > 0.1 are included
//  - Each frame processed independently, then Kalman filtering applied across frames
//

import Foundation
import Vision

/// Stores pose detection data for a single video frame
/// Can contain multiple people, though tennis analysis typically uses single-person tracking
public struct PoseData {
    public let frameNumber: Int
    public let timestamp: Double
    public let detectedPoses: [DetectedPose]

    public init(frameNumber: Int, timestamp: Double, detectedPoses: [DetectedPose]) {
        self.frameNumber = frameNumber
        self.timestamp = timestamp
        self.detectedPoses = detectedPoses
    }
}

/// Represents a single detected person's pose with all COCO keypoints
public struct DetectedPose {
    public let joints: [VNHumanBodyPoseObservation.JointName: Joint]
    public let confidence: Float

    public struct Joint {
        public let position: CGPoint  // Normalized coordinates (0-1)
        public let confidence: Float

        public init(position: CGPoint, confidence: Float) {
            self.position = position
            self.confidence = confidence
        }
    }

    public init(joints: [VNHumanBodyPoseObservation.JointName: Joint], confidence: Float) {
        self.joints = joints
        self.confidence = confidence
    }
}

extension DetectedPose {
    /// Initialize from Vision's pose observation
    public init?(from observation: VNHumanBodyPoseObservation) {
        guard let recognizedPoints = try? observation.recognizedPoints(.all) else {
            return nil
        }

        // Exclude head/face joints - only keep body joints for tennis analysis
        let excludedJoints: Set<VNHumanBodyPoseObservation.JointName> = [
            .nose, .leftEye, .rightEye, .leftEar, .rightEar, .neck
        ]

        var joints: [VNHumanBodyPoseObservation.JointName: Joint] = [:]

        for (jointName, point) in recognizedPoints {
            // Skip excluded joints
            guard !excludedJoints.contains(jointName) else { continue }

            // Only include points with reasonable confidence
            guard point.confidence > 0.1 else { continue }

            joints[jointName] = Joint(
                position: CGPoint(x: point.location.x, y: point.location.y),
                confidence: point.confidence
            )
        }

        self.joints = joints
        self.confidence = observation.confidence
    }

    /// Get body skeleton connections for drawing (excluding head/face)
    public static let skeletonConnections: [(VNHumanBodyPoseObservation.JointName, VNHumanBodyPoseObservation.JointName)] = [
        // Arms
        (.leftShoulder, .leftElbow),
        (.rightShoulder, .rightElbow),
        (.leftElbow, .leftWrist),
        (.rightElbow, .rightWrist),

        // Torso
        (.leftShoulder, .rightShoulder),
        (.leftShoulder, .root),
        (.rightShoulder, .root),
        (.root, .leftHip),
        (.root, .rightHip),
        (.leftHip, .rightHip),

        // Legs
        (.leftHip, .leftKnee),
        (.rightHip, .rightKnee),
        (.leftKnee, .leftAnkle),
        (.rightKnee, .rightAnkle)
    ]
}
