//
//  SkeletonOverlayView.swift
//  TTUStudio
//
//  Created by Philipp Schmid on 10/11/25.
//

import SwiftUI
import Vision

struct SkeletonOverlayView: View {
    let poseData: PoseData?
    let videoSize: CGSize

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                ForEach(Array((poseData?.detectedPoses ?? []).enumerated()), id: \.offset) { index, pose in
                    // Draw skeleton for each detected person
                    SkeletonShape(pose: pose, videoSize: videoSize, viewSize: geometry.size)
                        .stroke(Color.green, lineWidth: 3)

                    // Draw joints
                    ForEach(Array(pose.joints.keys), id: \.self) { jointName in
                        if let joint = pose.joints[jointName] {
                            Circle()
                                .fill(jointColor(for: joint.confidence))
                                .frame(width: 8, height: 8)
                                .position(convertPoint(joint.position, from: videoSize, to: geometry.size))
                        }
                    }
                }
            }
        }
    }

    /// Convert normalized coordinates to view coordinates
    private func convertPoint(_ point: CGPoint, from videoSize: CGSize, to viewSize: CGSize) -> CGPoint {
        // Vision coordinates are normalized (0-1) with origin at bottom-left
        // SwiftUI coordinates have origin at top-left
        let x = point.x * viewSize.width
        let y = (1 - point.y) * viewSize.height  // Flip Y coordinate
        return CGPoint(x: x, y: y)
    }

    /// Color based on confidence
    private func jointColor(for confidence: Float) -> Color {
        if confidence > 0.8 {
            return .green
        } else if confidence > 0.5 {
            return .yellow
        } else {
            return .orange
        }
    }
}

/// Shape for drawing skeleton connections
struct SkeletonShape: Shape {
    let pose: DetectedPose
    let videoSize: CGSize
    let viewSize: CGSize

    func path(in rect: CGRect) -> Path {
        var path = Path()

        for (start, end) in DetectedPose.skeletonConnections {
            guard let startJoint = pose.joints[start],
                  let endJoint = pose.joints[end] else {
                continue
            }

            // Only draw connections if both joints have reasonable confidence
            guard startJoint.confidence > 0.3 && endJoint.confidence > 0.3 else {
                continue
            }

            let startPoint = convertPoint(startJoint.position, from: videoSize, to: viewSize)
            let endPoint = convertPoint(endJoint.position, from: videoSize, to: viewSize)

            path.move(to: startPoint)
            path.addLine(to: endPoint)
        }

        return path
    }

    private func convertPoint(_ point: CGPoint, from videoSize: CGSize, to viewSize: CGSize) -> CGPoint {
        let x = point.x * viewSize.width
        let y = (1 - point.y) * viewSize.height
        return CGPoint(x: x, y: y)
    }
}

#Preview {
    SkeletonOverlayView(poseData: nil, videoSize: CGSize(width: 1920, height: 1080))
        .frame(width: 640, height: 480)
        .background(Color.black.opacity(0.3))
}
