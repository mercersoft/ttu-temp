//
//  AnalysisChartView.swift
//  TTUStudio
//
//  Custom chart view for displaying tennis stroke analysis features.
//
//  RENDERED FEATURES:
//  - Wrist X Position (cyan): Horizontal wrist movement (normalized 0-1)
//  - Wrist Y Position (green): Vertical wrist movement (normalized 0-1)
//  - Wrist Velocity (blue): Speed of wrist movement
//  - Wrist Acceleration (orange/red): Rate of velocity change (swing detection signal)
//
//  SWING MARKERS:
//  - Red dashed lines: "START" (acceleration peak)
//  - Blue dashed lines: "END" (wrist Y peak / top of follow-through)
//  - Swing number displayed between START and END
//
//  SYNCHRONIZED PLAYBACK:
//  - Vertical yellow line moves with video playback
//  - Position calculated from currentTime/duration ratio
//  - Updates at ~60fps via AVPlayer time observer
//
//  COORDINATE SYSTEM:
//  - X axis: Time (0 to video duration in seconds)
//  - Y axis: Value (0.0 to 1.0, normalized)
//  - Origin: Bottom-left (standard chart convention)
//
//  RENDERING ARCHITECTURE:
//  - Custom SwiftUI Path-based rendering for performance
//  - ZStack layering: Grid → Axes → Feature plots → Swing markers → Labels → Indicator
//  - GeometryReader for responsive sizing
//
//  PERFORMANCE:
//  - Efficient: Only redraws when currentTime changes
//  - No heavy frameworks (native SwiftUI Path/Shape rendering)
//

import SwiftUI

/// Custom chart displaying wrist features and detected swing intervals
/// Synchronized with video playback via vertical indicator line
struct AnalysisChartView: View {
    var viewModel: VideoPlayerViewModel
    var currentTime: Double
    var duration: Double

    // Chart dimensions and padding
    private let padding: CGFloat = 50
    private let topPadding: CGFloat = 20

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                // Background
                Color(nsColor: .textBackgroundColor)

                // Chart area
                ZStack(alignment: .topLeading) {
                    // Grid lines
                    gridLines(in: geometry.size)

                    // Axes
                    axes(in: geometry.size)

                    // Feature plots
                    featurePlots(in: geometry.size)

                    // Detected swing interval markers (red=start, blue=end)
                    swingIntervalMarkers(in: geometry.size)

                    // Axis labels
                    axisLabels(in: geometry.size)

                    // Legend
                    legend(in: geometry.size)

                    // Synchronized vertical line
                    if duration > 0 {
                        verticalIndicator(in: geometry.size)
                    }
                }
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
    }

    // MARK: - Grid Lines
    private func gridLines(in size: CGSize) -> some View {
        let chartWidth = size.width - 2 * padding
        let chartHeight = size.height - padding - topPadding

        return ZStack {
            // Horizontal grid lines (for y-axis: 0 to 1)
            ForEach(0..<11) { i in
                let y = topPadding + chartHeight * (1 - CGFloat(i) / 10)
                Path { path in
                    path.move(to: CGPoint(x: padding, y: y))
                    path.addLine(to: CGPoint(x: padding + chartWidth, y: y))
                }
                .stroke(Color.gray.opacity(0.2), lineWidth: 1)
            }

            // Vertical grid lines (for time axis)
            ForEach(0..<11) { i in
                let x = padding + chartWidth * CGFloat(i) / 10
                Path { path in
                    path.move(to: CGPoint(x: x, y: topPadding))
                    path.addLine(to: CGPoint(x: x, y: topPadding + chartHeight))
                }
                .stroke(Color.gray.opacity(0.2), lineWidth: 1)
            }
        }
    }

    // MARK: - Axes
    private func axes(in size: CGSize) -> some View {
        let chartWidth = size.width - 2 * padding
        let chartHeight = size.height - padding - topPadding

        return ZStack {
            // Y-axis
            Path { path in
                path.move(to: CGPoint(x: padding, y: topPadding))
                path.addLine(to: CGPoint(x: padding, y: topPadding + chartHeight))
            }
            .stroke(Color.primary, lineWidth: 2)

            // X-axis
            Path { path in
                path.move(to: CGPoint(x: padding, y: topPadding + chartHeight))
                path.addLine(to: CGPoint(x: padding + chartWidth, y: topPadding + chartHeight))
            }
            .stroke(Color.primary, lineWidth: 2)
        }
    }

    // MARK: - Axis Labels
    private func axisLabels(in size: CGSize) -> some View {
        let chartWidth = size.width - 2 * padding
        let chartHeight = size.height - padding - topPadding

        return ZStack(alignment: .topLeading) {
            // Y-axis labels (0.0 to 1.0)
            ForEach(0..<11) { i in
                let value = Double(i) / 10.0
                let y = topPadding + chartHeight * (1 - CGFloat(i) / 10)

                Text(String(format: "%.1f", value))
                    .font(.system(size: 10))
                    .position(x: padding - 20, y: y)
            }

            // X-axis labels (time in seconds)
            ForEach(0..<11) { i in
                let time = duration * Double(i) / 10.0
                let x = padding + chartWidth * CGFloat(i) / 10

                Text(String(format: "%.1f", time))
                    .font(.system(size: 10))
                    .position(x: x, y: topPadding + chartHeight + 15)
            }

            // Axis titles
            Text("Value")
                .font(.system(size: 12, weight: .medium))
                .rotationEffect(.degrees(-90))
                .position(x: 15, y: topPadding + chartHeight / 2)

            Text("Time (seconds)")
                .font(.system(size: 12, weight: .medium))
                .position(x: padding + chartWidth / 2, y: topPadding + chartHeight + 35)
        }
    }

    // MARK: - Feature Plots
    private func featurePlots(in size: CGSize) -> some View {
        return ZStack {
            // Plot wrist X (blue)
            plotFeature(viewModel.getWristXPositions(), color: .blue, in: size)

            // Plot wrist Y (green)
            plotFeature(viewModel.getWristYPositions(), color: .green, in: size)

            // Plot wrist velocity (red) - need to normalize
            plotFeature(normalizeFeature(viewModel.getWristVelocities()), color: .red, in: size)

            // Plot wrist acceleration (orange) - need to normalize
            plotFeature(normalizeFeature(viewModel.getWristAccelerations()), color: .orange, in: size)
        }
    }

    /// Normalize feature values to 0-1 range
    private func normalizeFeature(_ data: [(time: Double, value: Double)]) -> [(time: Double, value: Double)] {
        guard !data.isEmpty else { return [] }

        let values = data.map { $0.value }
        guard let minVal = values.min(), let maxVal = values.max() else { return data }

        // Avoid division by zero
        let range = maxVal - minVal
        guard range > 0 else {
            return data.map { (time: $0.time, value: 0.5) }
        }

        return data.map { (time: $0.time, value: ($0.value - minVal) / range) }
    }

    /// Plot a single feature as a line
    private func plotFeature(_ data: [(time: Double, value: Double)], color: Color, in size: CGSize) -> some View {
        let chartWidth = size.width - 2 * padding
        let chartHeight = size.height - padding - topPadding

        guard !data.isEmpty, duration > 0 else {
            return AnyView(EmptyView())
        }

        let path = Path { path in
            for (index, point) in data.enumerated() {
                let x = padding + chartWidth * CGFloat(point.time / duration)
                let y = topPadding + chartHeight * (1 - CGFloat(point.value))

                if index == 0 {
                    path.move(to: CGPoint(x: x, y: y))
                } else {
                    path.addLine(to: CGPoint(x: x, y: y))
                }
            }
        }

        return AnyView(path.stroke(color, lineWidth: 1.5))
    }

    // MARK: - Legend
    private func legend(in size: CGSize) -> some View {
        let chartWidth = size.width - 2 * padding
        let legendItems: [(String, Color)] = [
            ("Wrist X", .blue),
            ("Wrist Y", .green),
            ("Velocity", .red),
            ("Acceleration", .orange)
        ]

        return VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(legendItems.enumerated()), id: \.offset) { index, item in
                HStack(spacing: 4) {
                    Rectangle()
                        .fill(item.1)
                        .frame(width: 20, height: 2)
                    Text(item.0)
                        .font(.system(size: 9))
                        .foregroundColor(.primary)
                }
            }
        }
        .padding(8)
        .background(Color(nsColor: .textBackgroundColor).opacity(0.9))
        .cornerRadius(4)
        .overlay(
            RoundedRectangle(cornerRadius: 4)
                .stroke(Color.gray.opacity(0.3), lineWidth: 1)
        )
        .position(x: padding + chartWidth - 50, y: topPadding + 60)
    }

    // MARK: - Swing Interval Markers
    private func swingIntervalMarkers(in size: CGSize) -> some View {
        let chartWidth = size.width - 2 * padding
        let chartHeight = size.height - padding - topPadding

        return ZStack {
            // Swing interval markers (red=START, blue=END)
            ForEach(Array(viewModel.detectedSwingIntervals.enumerated()), id: \.offset) { index, interval in
                if duration > 0 {
                    let startX = padding + chartWidth * CGFloat(interval.start / duration)
                    let endX = padding + chartWidth * CGFloat(interval.end / duration)

                    // START marker - Red vertical line
                    Path { path in
                        path.move(to: CGPoint(x: startX, y: topPadding))
                        path.addLine(to: CGPoint(x: startX, y: topPadding + chartHeight))
                    }
                    .stroke(Color.red, style: StrokeStyle(lineWidth: 2, dash: [5, 3]))

                    // START label
                    Text("START")
                        .font(.system(size: 7, weight: .bold))
                        .foregroundColor(.red)
                        .position(x: startX, y: topPadding - 5)

                    // END marker - Blue vertical line
                    Path { path in
                        path.move(to: CGPoint(x: endX, y: topPadding))
                        path.addLine(to: CGPoint(x: endX, y: topPadding + chartHeight))
                    }
                    .stroke(Color.blue, style: StrokeStyle(lineWidth: 2, dash: [5, 3]))

                    // END label
                    Text("END")
                        .font(.system(size: 7, weight: .bold))
                        .foregroundColor(.blue)
                        .position(x: endX, y: topPadding - 5)

                    // Swing number label in middle
                    let midX = (startX + endX) / 2
                    Text("\(index + 1)")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(.primary)
                        .padding(4)
                        .background(Color(nsColor: .textBackgroundColor).opacity(0.8))
                        .cornerRadius(4)
                        .position(x: midX, y: topPadding + 15)
                }
            }
        }
    }

    // MARK: - Vertical Indicator
    private func verticalIndicator(in size: CGSize) -> some View {
        let chartWidth = size.width - 2 * padding
        let chartHeight = size.height - padding - topPadding
        let progress = currentTime / duration
        let xPosition = padding + chartWidth * CGFloat(progress)

        return Path { path in
            path.move(to: CGPoint(x: xPosition, y: topPadding))
            path.addLine(to: CGPoint(x: xPosition, y: topPadding + chartHeight))
        }
        .stroke(Color.red, lineWidth: 2)
    }
}

#Preview {
    AnalysisChartView(viewModel: VideoPlayerViewModel(), currentTime: 2.5, duration: 10.0)
        .frame(height: 300)
}
