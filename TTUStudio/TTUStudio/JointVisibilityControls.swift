//
//  JointVisibilityControls.swift
//  TTUStudio
//
//  Joint visibility toggle controls for debugging skeleton overlay
//

import SwiftUI
import Vision

struct JointVisibilityControls: View {
    @Bindable var viewModel: VideoPlayerViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Joint Visibility")
                .font(.headline)

            // Select All / Deselect All
            HStack(spacing: 12) {
                Button("Select All") {
                    viewModel.selectAllJoints()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button("Deselect All") {
                    viewModel.deselectAllJoints()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.bottom, 4)

            Divider()

            // Joint checkboxes in a scrollable grid
            ScrollView {
                LazyVGrid(columns: [
                    GridItem(.flexible()),
                    GridItem(.flexible()),
                    GridItem(.flexible())
                ], alignment: .leading, spacing: 8) {
                    ForEach(VideoPlayerViewModel.allJointNames, id: \.self) { joint in
                        Toggle(isOn: Binding(
                            get: { viewModel.isJointVisible(joint) },
                            set: { _ in viewModel.toggleJointVisibility(joint) }
                        )) {
                            Text(jointDisplayName(joint))
                                .font(.caption)
                        }
                        .toggleStyle(.checkbox)
                    }
                }
                .padding(.vertical, 4)
            }
            .frame(maxHeight: 200)
        }
        .padding()
        .background(Color(nsColor: .controlBackgroundColor))
        .cornerRadius(8)
    }

    /// Convert joint name enum to human-readable string
    private func jointDisplayName(_ joint: VNHumanBodyPoseObservation.JointName) -> String {
        switch joint {
        case .leftShoulder: return "Left Shoulder"
        case .rightShoulder: return "Right Shoulder"
        case .leftElbow: return "Left Elbow"
        case .rightElbow: return "Right Elbow"
        case .leftWrist: return "Left Wrist"
        case .rightWrist: return "Right Wrist"
        case .root: return "Root (Hip Center)"
        case .leftHip: return "Left Hip"
        case .rightHip: return "Right Hip"
        case .leftKnee: return "Left Knee"
        case .rightKnee: return "Right Knee"
        case .leftAnkle: return "Left Ankle"
        case .rightAnkle: return "Right Ankle"
        default: return "Unknown Joint"
        }
    }
}

#Preview {
    JointVisibilityControls(viewModel: VideoPlayerViewModel())
        .frame(width: 400, height: 350)
}
