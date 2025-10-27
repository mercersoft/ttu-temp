//
//  SkeletonOverlayView.swift
//  TTUStudio
//
//  SwiftUI overlay for rendering detected pose skeletons on top of video.
//
//  RENDERING:
//  - Draws colored circles for each detected joint
//  - Joint colors: Blue (left), Orange (right), Green (center)
//  - Size: 8x8 points per joint
//
//  COORDINATE TRANSFORMATION:
//  - Vision framework: Normalized (0-1), bottom-left origin
//  - SwiftUI: Points, top-left origin
//  - Transformation: Y-flip + aspect ratio calculation
//
//  CRITICAL: Vision already handles video orientation via VNSequenceRequestHandler
//  We only need to:
//  1. Calculate video display rect (aspect fit within view)
//  2. Map normalized coords to display rect
//  3. Flip Y axis: Vision Y=0 (bottom) → SwiftUI Y=height (bottom)
//
//  JOINT VISIBILITY:
//  - Controlled by visibleJoints set (from JointVisibilityControls)
//  - Allows toggling individual joints on/off
//  - Useful for focusing on specific body parts
//
//  PERFORMANCE:
//  - Lightweight: Only draws visible joints
//  - Updates at video playback rate (~60fps)
//  - Query pose by timestamp from viewModel
//

import SwiftUI
import Vision
import TTUCore

/// Transparent overlay view that renders pose skeleton joints on top of video
/// Handles coordinate transformation from Vision (normalized, bottom-left) to SwiftUI (points, top-left)
struct SkeletonOverlayView: View {
    let poseData: PoseData?
    let videoSize: CGSize
    let videoTransform: CGAffineTransform
    let visibleJoints: Set<VNHumanBodyPoseObservation.JointName>

    var body: some View {
        GeometryReader { geometry in
            let videoRect = calculateVideoDisplayRect(videoSize: videoSize, in: geometry.size)

            ZStack {
                ForEach(Array((poseData?.detectedPoses ?? []).enumerated()), id: \.offset) { index, pose in
                    // Draw joints (only visible ones)
                    ForEach(Array(pose.joints.keys), id: \.self) { jointName in
                        if visibleJoints.contains(jointName), let joint = pose.joints[jointName] {
                            Circle()
                                .fill(jointColor(for: jointName))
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
        // Since Vision framework already handles orientation when we pass it to VNImageRequestHandler,
        // we don't need to apply the transform again here. Vision returns coordinates that are
        // already corrected for the video orientation.

        // Vision coordinates are normalized (0-1) with origin at bottom-left
        // SwiftUI coordinates have origin at top-left
        // Flip Y: Vision Y=0 (bottom) -> SwiftUI Y=height (bottom)
        //         Vision Y=1 (top)    -> SwiftUI Y=0 (top)
        let x = videoRect.origin.x + (point.x * videoRect.width)
        let y = videoRect.origin.y + ((1.0 - point.y) * videoRect.height)
        return CGPoint(x: x, y: y)
    }

    /// Color based on left/right side
    private func jointColor(for jointName: VNHumanBodyPoseObservation.JointName) -> Color {
        let jointString = String(describing: jointName)
        if jointString.contains("left") {
            return .blue
        } else if jointString.contains("right") {
            return .orange
        } else {
            // Center joints (nose, neck, root)
            return .green
        }
    }
}

/// Shape for drawing skeleton connections
struct SkeletonShape: Shape {
    let pose: DetectedPose
    let videoRect: CGRect
    let videoTransform: CGAffineTransform
    let visibleJoints: Set<VNHumanBodyPoseObservation.JointName>

    func path(in rect: CGRect) -> Path {
        var path = Path()

        for (start, end) in DetectedPose.skeletonConnections {
            // Only draw if both joints are visible
            guard visibleJoints.contains(start), visibleJoints.contains(end) else {
                continue
            }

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
        // Vision framework already handles orientation, so no manual transform needed
        let x = videoRect.origin.x + (point.x * videoRect.width)
        let y = videoRect.origin.y + ((1.0 - point.y) * videoRect.height)
        return CGPoint(x: x, y: y)
    }
}

#Preview {
    SkeletonOverlayView(
        poseData: nil,
        videoSize: CGSize(width: 1920, height: 1080),
        videoTransform: .identity,
        visibleJoints: Set(VideoPlayerViewModel.allJointNames)
    )
    .frame(width: 640, height: 480)
    .background(Color.black.opacity(0.3))
}
