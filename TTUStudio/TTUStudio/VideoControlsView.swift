//
//  VideoControlsView.swift
//  TTUStudio
//
//  Created by Philipp Schmid on 10/11/25.
//

import SwiftUI
import UniformTypeIdentifiers

struct VideoControlsView: View {
    @Bindable var viewModel: VideoPlayerViewModel
    @State private var isSeeking = false

    var body: some View {
        VStack(spacing: 12) {
            // Pose detection status
            if viewModel.isProcessingPoses {
                VStack(spacing: 8) {
                    HStack {
                        ProgressView(value: viewModel.processingProgress)
                            .progressViewStyle(.linear)
                        Text("\(Int(viewModel.processingProgress * 100))%")
                            .font(.caption)
                            .frame(width: 40)
                    }
                    Text(viewModel.processingStatus)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .padding(.vertical, 4)
            } else if !viewModel.poseData.isEmpty {
                HStack {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(.green)
                    Text(viewModel.processingStatus)
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                }
                .padding(.vertical, 4)
            }

            // Timeline slider
            HStack {
                Text(formatTime(viewModel.currentTime))
                    .font(.system(.caption, design: .monospaced))
                    .frame(width: 60, alignment: .trailing)

                Slider(
                    value: Binding(
                        get: { viewModel.currentTime },
                        set: { newValue in
                            isSeeking = true
                            viewModel.seek(to: newValue)
                            // Small delay before allowing playback to resume
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                                isSeeking = false
                            }
                        }
                    ),
                    in: 0...max(viewModel.duration, 0.1)
                )
                .disabled(viewModel.player == nil)

                Text(formatTime(viewModel.duration))
                    .font(.system(.caption, design: .monospaced))
                    .frame(width: 60, alignment: .leading)
            }

            // Control buttons
            HStack(spacing: 20) {
                // Step backward button
                Button(action: { viewModel.stepBackward() }) {
                    Image(systemName: "backward.frame.fill")
                        .font(.title2)
                }
                .disabled(viewModel.player == nil)
                .keyboardShortcut(.leftArrow, modifiers: [])

                // Play/Pause button
                Button(action: { viewModel.togglePlayPause() }) {
                    Image(systemName: viewModel.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title)
                }
                .disabled(viewModel.player == nil)
                .keyboardShortcut(.space, modifiers: [])

                // Step forward button
                Button(action: { viewModel.stepForward() }) {
                    Image(systemName: "forward.frame.fill")
                        .font(.title2)
                }
                .disabled(viewModel.player == nil)
                .keyboardShortcut(.rightArrow, modifiers: [])

                Divider()
                    .frame(height: 30)

                // Playback speed control
                Menu {
                    ForEach([0.25, 0.5, 0.75, 1.0, 1.5, 2.0], id: \.self) { speed in
                        Button("\(speed, specifier: "%.2f")x") {
                            viewModel.setPlaybackRate(Float(speed))
                        }
                    }
                } label: {
                    HStack {
                        Text("\(viewModel.playbackRate, specifier: "%.2f")x")
                            .font(.callout)
                            .frame(width: 50)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption)
                    }
                }
                .disabled(viewModel.player == nil)

                Spacer()

                // Toggle skeleton overlay
                Toggle(isOn: $viewModel.showSkeleton) {
                    HStack(spacing: 4) {
                        Image(systemName: viewModel.showSkeleton ? "figure.walk" : "figure.walk")
                            .foregroundColor(viewModel.showSkeleton ? .green : .secondary)
                        Text("Skeleton")
                            .font(.callout)
                    }
                }
                .toggleStyle(.checkbox)
                .disabled(viewModel.poseData.isEmpty)

                // Toggle raw/filtered pose data
                Toggle(isOn: $viewModel.showFilteredPoses) {
                    HStack(spacing: 4) {
                        Image(systemName: "waveform.path")
                            .foregroundColor(viewModel.showFilteredPoses ? .blue : .orange)
                        Text(viewModel.showFilteredPoses ? "Filtered" : "Raw")
                            .font(.callout)
                    }
                }
                .toggleStyle(.checkbox)
                .disabled(viewModel.rawPoseData.isEmpty)

                // Load video button
                Button(action: { loadVideoFile() }) {
                    HStack {
                        Image(systemName: "folder")
                        Text("Load Video")
                    }
                }
            }

            // Swing detection controls (collapsible)
            if !viewModel.poseData.isEmpty {
                DisclosureGroup("Swing Detection Settings") {
                    VStack(spacing: 12) {
                        // Velocity threshold
                        HStack {
                            Text("Velocity Threshold:")
                                .font(.caption)
                                .frame(width: 140, alignment: .leading)
                            Slider(value: $viewModel.velocityThreshold, in: 0.0...2.0)
                            Text(String(format: "%.2f", viewModel.velocityThreshold))
                                .font(.caption)
                                .frame(width: 40, alignment: .trailing)
                        }

                        // Acceleration threshold
                        HStack {
                            Text("Acceleration Threshold:")
                                .font(.caption)
                                .frame(width: 140, alignment: .leading)
                            Slider(value: $viewModel.accelerationThreshold, in: 0.0...4.0)
                            Text(String(format: "%.2f", viewModel.accelerationThreshold))
                                .font(.caption)
                                .frame(width: 40, alignment: .trailing)
                        }

                        // Min rest period
                        HStack {
                            Text("Min Rest Period (s):")
                                .font(.caption)
                                .frame(width: 140, alignment: .leading)
                            Slider(value: $viewModel.minRestPeriod, in: 0.0...2.0)
                            Text(String(format: "%.2f", viewModel.minRestPeriod))
                                .font(.caption)
                                .frame(width: 40, alignment: .trailing)
                        }

                        Divider()

                        // Early detection toggle
                        Toggle(isOn: $viewModel.useEarlyDetection) {
                            Text("Enable Early Detection")
                                .font(.caption)
                        }
                        .toggleStyle(.checkbox)

                        // Early detection velocity (only shown if enabled)
                        if viewModel.useEarlyDetection {
                            HStack {
                                Text("Early Detect Velocity:")
                                    .font(.caption)
                                    .frame(width: 140, alignment: .leading)
                                Slider(value: $viewModel.earlyDetectionVelocity, in: 0.0...0.8)
                                Text(String(format: "%.2f", viewModel.earlyDetectionVelocity))
                                    .font(.caption)
                                    .frame(width: 40, alignment: .trailing)
                            }
                            Text("Uses acceleration spike + low velocity for earlier detection")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }

                        Divider()

                        // Re-detect button
                        HStack {
                            Button("Re-detect Swings") {
                                viewModel.redetectSwings()
                            }
                            .buttonStyle(.borderedProminent)

                            Spacer()

                            Text("\(viewModel.detectedSwingStarts.count) swing(s) detected")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(.top, 8)
                }
                .padding(.top, 8)
            }

            // Joint visibility controls (collapsible)
            if !viewModel.poseData.isEmpty {
                DisclosureGroup("Joint Visibility Controls") {
                    JointVisibilityControls(viewModel: viewModel)
                        .padding(.top, 8)
                }
                .padding(.top, 8)
            }
        }
        .padding()
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "00:00.00" }
        let minutes = Int(seconds) / 60
        let secs = Int(seconds) % 60
        let centiseconds = Int((seconds.truncatingRemainder(dividingBy: 1)) * 100)
        return String(format: "%02d:%02d.%02d", minutes, secs, centiseconds)
    }

    private func loadVideoFile() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.movie, .quickTimeMovie]
        panel.message = "Select a video file"

        if panel.runModal() == .OK, let url = panel.url {
            viewModel.loadVideo(url: url)
        }
    }
}
