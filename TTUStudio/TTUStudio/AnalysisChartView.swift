//
//  AnalysisChartView.swift
//  TTUStudio
//
//  Created by Philipp Schmid on 10/11/25.
//

import SwiftUI

struct AnalysisChartView: View {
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

                    // Axis labels
                    axisLabels(in: geometry.size)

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
    AnalysisChartView(currentTime: 2.5, duration: 10.0)
        .frame(height: 300)
}
