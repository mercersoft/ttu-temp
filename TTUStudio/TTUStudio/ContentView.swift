//
//  ContentView.swift
//  TTUStudio
//
//  Main application view with 60/40 split layout.
//
//  LAYOUT:
//  - Top 60%: Video player + controls (play/pause, scrubbing, frame stepping, speed, file loading)
//  - Bottom 40%: Analysis chart (wrist features, swing markers, synchronized playback indicator)
//
//  ARCHITECTURE:
//  - Single @State viewModel shared across all child views
//  - GeometryReader for responsive sizing
//  - VStack divides vertical space proportionally
//
//  UI COMPONENTS:
//  - VideoPlayerView: AVPlayer with skeleton overlay
//  - VideoControlsView: Transport controls, timeline slider, file picker
//  - AnalysisChartView: Multi-series chart with swing interval markers
//

import SwiftUI

/// Root view for TTUStudio application
/// Implements 60/40 split between video player and analysis chart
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
