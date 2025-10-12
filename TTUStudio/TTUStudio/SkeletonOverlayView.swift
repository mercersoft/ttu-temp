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
    let videoTransform: CGAffineTransform

    var body: some View {
        GeometryReader { geometry in
            let videoRect = calculateVideoDisplayRect(videoSize: videoSize, in: geometry.size)

            ZStack {
                ForEach(Array((poseData?.detectedPoses ?? []).enumerated()), id: \.offset) { index, pose in
                    // Draw skeleton for each detected person
                    SkeletonShape(pose: pose, videoRect: videoRect, videoTransform: videoTransform)
                        .stroke(Color.green, lineWidth: 3)

                    // Draw joints
                    ForEach(Array(pose.joints.keys), id: \.self) { jointName in
                        if let joint = pose.joints[jointName] {
                            Circle()
                                .fill(jointColor(for: joint.confidence))
                                .frame(width: 8, height: 8)
                                .position(convertPoint(joint.position, in: videoRect, transform: videoTransform))
                        }
                    }
                }
            }
        }
    }

    /// Calculate the actual display rect of the video within the view (aspect fit)
    private func calculateVideoDisplayRect(videoSize: CGSize, in viewSize: CGSize) -> CGRect {
        let videoAspect = videoSize.width / videoSize.height
        let viewAspect = viewSize.width / viewSize.height

        var displaySize: CGSize
        var displayOrigin: CGPoint

        if videoAspect > viewAspect {
            // Video is wider - fit to width, letterbox top/bottom
            displaySize = CGSize(width: viewSize.width, height: viewSize.width / videoAspect)
            displayOrigin = CGPoint(x: 0, y: (viewSize.height - displaySize.height) / 2)
        } else {
            // Video is taller - fit to height, pillarbox left/right
            displaySize = CGSize(width: viewSize.height * videoAspect, height: viewSize.height)
            displayOrigin = CGPoint(x: (viewSize.width - displaySize.width) / 2, y: 0)
        }

        return CGRect(origin: displayOrigin, size: displaySize)
    }

    /// Convert normalized Vision coordinates to view coordinates within the video rect
    private func convertPoint(_ point: CGPoint, in videoRect: CGRect, transform: CGAffineTransform) -> CGPoint {
        // Apply transform to coordinates based on video orientation
        let transformedPoint = applyTransform(to: point, transform: transform)

        // Vision coordinates are normalized (0-1) with origin at bottom-left
        // SwiftUI coordinates have origin at top-left
        // Flip Y: Vision Y=0 (bottom) -> SwiftUI Y=height (bottom)
        //         Vision Y=1 (top)    -> SwiftUI Y=0 (top)
        let x = videoRect.origin.x + (transformedPoint.x * videoRect.width)
        let y = videoRect.origin.y + ((1.0 - transformedPoint.y) * videoRect.height)
        return CGPoint(x: x, y: y)
    }

    /// Apply video transform to normalized coordinates
    private func applyTransform(to point: CGPoint, transform: CGAffineTransform) -> CGPoint {
        // Detect transform type based on rotation angle
        let angle = atan2(transform.b, transform.a)

        // Apply appropriate coordinate transformation
        if abs(angle - .pi / 2) < 0.01 {
            // 90° clockwise rotation (portrait mode on iPhone)
            return CGPoint(x: 1.0 - point.y, y: point.x)
        } else if abs(angle - .pi) < 0.01 || abs(angle + .pi) < 0.01 {
            // 180° rotation (upside down)
            return CGPoint(x: 1.0 - point.x, y: 1.0 - point.y)
        } else if abs(angle + .pi / 2) < 0.01 {
            // 90° counter-clockwise rotation
            return CGPoint(x: point.y, y: 1.0 - point.x)
        } else {
            // No rotation or identity transform
            return point
        }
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
    let videoRect: CGRect
    let videoTransform: CGAffineTransform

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

            let startPoint = convertPoint(startJoint.position, in: videoRect, transform: videoTransform)
            let endPoint = convertPoint(endJoint.position, in: videoRect, transform: videoTransform)

            path.move(to: startPoint)
            path.addLine(to: endPoint)
        }

        return path
    }

    private func convertPoint(_ point: CGPoint, in videoRect: CGRect, transform: CGAffineTransform) -> CGPoint {
        let transformedPoint = applyTransform(to: point, transform: transform)
        let x = videoRect.origin.x + (transformedPoint.x * videoRect.width)
        let y = videoRect.origin.y + ((1.0 - transformedPoint.y) * videoRect.height)
        return CGPoint(x: x, y: y)
    }

    private func applyTransform(to point: CGPoint, transform: CGAffineTransform) -> CGPoint {
        let angle = atan2(transform.b, transform.a)

        if abs(angle - .pi / 2) < 0.01 {
            return CGPoint(x: 1.0 - point.y, y: point.x)
        } else if abs(angle - .pi) < 0.01 || abs(angle + .pi) < 0.01 {
            return CGPoint(x: 1.0 - point.x, y: 1.0 - point.y)
        } else if abs(angle + .pi / 2) < 0.01 {
            return CGPoint(x: point.y, y: 1.0 - point.x)
        } else {
            return point
        }
    }
}

#Preview {
    SkeletonOverlayView(poseData: nil, videoSize: CGSize(width: 1920, height: 1080), videoTransform: .identity)
        .frame(width: 640, height: 480)
        .background(Color.black.opacity(0.3))
}
