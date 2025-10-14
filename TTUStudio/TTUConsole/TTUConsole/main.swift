//
//  main.swift
//  TTUConsole
//
//  Created by Philipp Schmid on 10/13/25.
//

import Foundation
import AVFoundation
import TTUCore

@main
struct TTUConsole {
    static func main() async {
        print("TTUConsole - Tennis Analysis CLI")
        print("===================================\n")

        let arguments = CommandLine.arguments

        // Check for help flag
        if arguments.contains("-h") || arguments.contains("--help") {
            printUsage()
            return
        }

        // Validate arguments
        guard arguments.count > 1 else {
            print("Error: No video file specified\n")
            printUsage()
            return
        }

        let videoPath = arguments[1]
        let videoURL = URL(fileURLWithPath: videoPath)

        // Check if file exists
        guard FileManager.default.fileExists(atPath: videoPath) else {
            print("Error: File not found: \(videoPath)")
            return
        }

        do {
            try await processVideo(url: videoURL)
        } catch {
            print("\nError: \(error.localizedDescription)")
        }
    }

    static func printUsage() {
        print("Usage: TTUConsole <video_file>")
        print("\nArguments:")
        print("  <video_file>    Path to video file (MOV format)")
        print("\nOptions:")
        print("  -h, --help      Show this help message")
        print("\nExample:")
        print("  TTUConsole /path/to/tennis_video.mov")
        print("\nOutput:")
        print("  Creates a JSON file with analysis results in the same directory")
    }

    static func processVideo(url: URL) async throws {
        print("Loading video: \(url.lastPathComponent)")

        let asset = AVURLAsset(url: url)

        // Get video metadata
        let duration = try await asset.load(.duration)
        let durationSeconds = duration.seconds

        var frameRate: Float = 30.0
        if let track = try? await asset.loadTracks(withMediaType: .video).first {
            if let fps = try? await track.load(.nominalFrameRate) {
                frameRate = fps
            }
        }

        print("Duration: \(formatTime(durationSeconds))")
        print("Frame rate: \(String(format: "%.2f", frameRate)) fps")
        print()

        // Initialize services
        let poseService = PoseDetectionService()
        let analysisEngine = TennisAnalysisEngine()

        // Process video
        print("Processing video frames...")
        var lastProgress: Double = 0.0

        let poses = try await poseService.processPoses(
            from: asset,
            frameInterval: 2
        ) { progress, status, poseData in
            // Report progress in 10% increments
            if progress - lastProgress >= 0.1 || progress >= 1.0 {
                print(String(format: "  Progress: %.0f%% - %@", progress * 100, status))
                lastProgress = progress
            }

            // Process each frame through the analysis engine
            if let pose = poseData {
                analysisEngine.processFrame(pose)
            }
        }

        print("\nPose detection complete!")
        print("  Raw poses: \(analysisEngine.rawPoseData.count)")
        print("  Filtered poses: \(analysisEngine.filteredPoseData.count)")

        // Compute swing features
        print("\nComputing swing analysis features...")
        analysisEngine.computeSwingFeatures(frameRate: Double(frameRate))

        print("  Wrist X positions: \(analysisEngine.cachedWristX.count) data points")
        print("  Wrist Y positions: \(analysisEngine.cachedWristY.count) data points")
        print("  Wrist velocity: \(analysisEngine.cachedWristVelocity.count) data points")
        print("  Wrist acceleration: \(analysisEngine.cachedWristAcceleration.count) data points")
        print("  Detected swings: \(analysisEngine.detectedSwingStarts.count)")

        // Print detected swings
        if !analysisEngine.detectedSwingStarts.isEmpty {
            print("\nDetected swing timestamps:")
            for (index, timestamp) in analysisEngine.detectedSwingStarts.enumerated() {
                print(String(format: "  Swing %d: %@", index + 1, formatTime(timestamp)))
            }
        } else {
            print("\nNo swings detected")
        }

        // Export results
        let outputURL = url.deletingPathExtension().appendingPathExtension("json")
        print("\nExporting results to: \(outputURL.lastPathComponent)")
        try exportResults(engine: analysisEngine, to: outputURL, videoURL: url)

        print("\nAnalysis complete!")
    }

    static func exportResults(engine: TennisAnalysisEngine, to url: URL, videoURL: URL) throws {
        var results: [String: Any] = [:]

        // Video metadata
        results["video_file"] = videoURL.lastPathComponent
        results["video_path"] = videoURL.path

        // Pose data summary
        results["pose_data"] = [
            "raw_poses": engine.rawPoseData.count,
            "filtered_poses": engine.filteredPoseData.count
        ]

        // Detected swings
        results["swings"] = engine.detectedSwingStarts.map { timestamp in
            return [
                "timestamp": timestamp,
                "time": formatTime(timestamp)
            ]
        }

        // Feature data
        results["features"] = [
            "wrist_x": engine.cachedWristX.map { ["time": $0.time, "value": $0.value] },
            "wrist_y": engine.cachedWristY.map { ["time": $0.time, "value": $0.value] },
            "velocity": engine.cachedWristVelocity.map { ["time": $0.time, "value": $0.value] },
            "acceleration": engine.cachedWristAcceleration.map { ["time": $0.time, "value": $0.value] }
        ]

        // Detection parameters
        results["detection_parameters"] = [
            "min_peak_height": engine.minPeakHeight,
            "peak_range": engine.peakRange,
            "filter_settings": [
                "process_noise": engine.filterSettings.processNoise,
                "measurement_noise": engine.filterSettings.measurementNoise
            ]
        ]

        // Write JSON
        let jsonData = try JSONSerialization.data(withJSONObject: results, options: .prettyPrinted)
        try jsonData.write(to: url)
    }

    static func formatTime(_ seconds: Double) -> String {
        let minutes = Int(seconds) / 60
        let secs = Int(seconds) % 60
        let centiseconds = Int((seconds.truncatingRemainder(dividingBy: 1)) * 100)
        return String(format: "%02d:%02d.%02d", minutes, secs, centiseconds)
    }
}
