//
//  PoseData.swift
//  TTUStudio
//
//  Created by Philipp Schmid on 10/11/25.
//

import Foundation
import Vision

/// Stores pose detection data for a single frame
struct PoseData {
    let frameNumber: Int
    let timestamp: Double
    let detectedPoses: [DetectedPose]
}

/// Represents a single detected person's pose with all COCO keypoints
struct DetectedPose {
    let joints: [VNHumanBodyPoseObservation.JointName: Joint]
    let confidence: Float

    struct Joint {
        let position: CGPoint  // Normalized coordinates (0-1)
        let confidence: Float
    }
}

extension DetectedPose {
    /// Initialize from Vision's pose observation
    init?(from observation: VNHumanBodyPoseObservation) {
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
    static let skeletonConnections: [(VNHumanBodyPoseObservation.JointName, VNHumanBodyPoseObservation.JointName)] = [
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
