//
//  VideoPlayerView.swift
//  TTUStudio
//
//  Created by Philipp Schmid on 10/11/25.
//

import SwiftUI
import AVKit

struct VideoPlayerView: View {
    @Bindable var viewModel: VideoPlayerViewModel
    @State private var videoSize: CGSize = CGSize(width: 1920, height: 1080)

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                if let player = viewModel.player {
                    // Custom video player layer
                    AVPlayerLayerView(player: player, videoSize: $videoSize)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    // Skeleton overlay
                    if viewModel.showSkeleton {
                        SkeletonOverlayView(
                            poseData: viewModel.getCurrentPose(),
                            videoSize: videoSize,
                            videoTransform: viewModel.videoTransform,
                            visibleJoints: viewModel.visibleJoints
                        )
                        .allowsHitTesting(false)
                    }
                } else {
                    Color.black
                    Text("Load a video to begin")
                        .foregroundColor(.white)
                }
            }
        }
    }
}

/// Custom NSView wrapper for AVPlayerLayer
struct AVPlayerLayerView: NSViewRepresentable {
    let player: AVPlayer
    @Binding var videoSize: CGSize

    func makeNSView(context: Context) -> NSView {
        let view = PlayerView()
        view.player = player
        view.playerLayer.videoGravity = .resizeAspect

        // Get video size accounting for transform
        if let currentItem = player.currentItem {
            Task {
                if let track = try? await currentItem.asset.loadTracks(withMediaType: .video).first {
                    if let naturalSize = try? await track.load(.naturalSize),
                       let transform = try? await track.load(.preferredTransform) {
                        // Apply transform to get actual display size
                        let displaySize = naturalSize.applying(transform)
                        await MainActor.run {
                            videoSize = CGSize(width: abs(displaySize.width), height: abs(displaySize.height))
                        }
                    }
                }
            }
        }

        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if let playerView = nsView as? PlayerView {
            playerView.player = player
        }
    }

    class PlayerView: NSView {
        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            layer?.addSublayer(playerLayer)
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        var player: AVPlayer? {
            get { playerLayer.player }
            set { playerLayer.player = newValue }
        }

        let playerLayer = AVPlayerLayer()

        override func layout() {
            super.layout()
            playerLayer.frame = bounds
        }
    }
}
