//
//  ContentView.swift
//  TTUStudio
//
//  Created by Philipp Schmid on 10/11/25.
//

import SwiftUI

struct ContentView: View {
    @State private var viewModel = VideoPlayerViewModel()

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                // Top 60% - Video Player and Controls
                VStack(spacing: 0) {
                    VideoPlayerView(viewModel: viewModel)
                    VideoControlsView(viewModel: viewModel)
                }
                .frame(height: geometry.size.height * 0.6)

                Divider()

                // Bottom 40% - Analysis Chart
                AnalysisChartView(
                    viewModel: viewModel,
                    currentTime: viewModel.currentTime,
                    duration: viewModel.duration
                )
                .frame(height: geometry.size.height * 0.4)
            }
        }
    }
}

#Preview {
    ContentView()
        .frame(width: 1200, height: 800)
}
