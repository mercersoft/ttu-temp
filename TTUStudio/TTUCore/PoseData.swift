//
//  PoseData.swift
//  TTUCore
//
//  Created by Philipp Schmid on 10/11/25.
//

import Foundation
import Vision

/// Stores pose detection data for a single frame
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
