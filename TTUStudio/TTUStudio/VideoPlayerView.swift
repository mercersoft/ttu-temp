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

    var body: some View {
        VStack(spacing: 0) {
            // Video display area
            if let player = viewModel.player {
                VideoPlayer(player: player)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ZStack {
                    Color.black
                    Text("Load a video to begin")
                        .foregroundColor(.white)
                }
            }
        }
    }
}
