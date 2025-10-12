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

        var joints: [VNHumanBodyPoseObservation.JointName: Joint] = [:]

        for (jointName, point) in recognizedPoints {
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

    /// Get all COCO skeleton connections for drawing
    static let skeletonConnections: [(VNHumanBodyPoseObservation.JointName, VNHumanBodyPoseObservation.JointName)] = [
        // Head
        (.nose, .leftEye),
        (.nose, .rightEye),
        (.leftEye, .leftEar),
        (.rightEye, .rightEar),

        // Torso
        (.nose, .neck),
        (.neck, .leftShoulder),
        (.neck, .rightShoulder),
        (.leftShoulder, .leftElbow),
        (.rightShoulder, .rightElbow),
        (.leftElbow, .leftWrist),
        (.rightElbow, .rightWrist),
        (.neck, .root),
        (.root, .leftHip),
        (.root, .rightHip),

        // Legs
        (.leftHip, .leftKnee),
        (.rightHip, .rightKnee),
        (.leftKnee, .leftAnkle),
        (.rightKnee, .rightAnkle)
    ]
}
