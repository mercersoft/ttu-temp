//
//  main.swift
//  TTUConsole
//
//  Command-line tool for batch processing tennis videos with swing detection.
//
//  PURPOSE:
//  TTUConsole is a headless CLI tool for analyzing tennis videos and generating:
//  - JSON output with detected swing timestamps and feature data
//  - Annotated videos with pose skeletons and swing markers
//  - Evaluation metrics when ground truth data is provided
//
//  USAGE:
//  ./TTUConsole <video_path> [--ground-truth <json>] [--output-video <path>]
//
//  ARCHITECTURE:
//  1. Parse command-line arguments and load configuration
//  2. Initialize PoseDetectionService (TTUCore) and TennisAnalysisEngine (TTUCore)
//  3. Process video:
//     - Extract poses using Vision framework (VNSequenceRequestHandler)
//     - Apply Kalman filtering for smooth trajectories
//     - Compute features (position, velocity, acceleration)
//     - Detect swings using acceleration + wrist Y peak matching
//  4. Evaluate against ground truth (if provided)
//  5. Export results to JSON
//  6. Generate annotated video (if requested)
//
//  GROUND TRUTH FORMAT:
//  JSON file with swing intervals (start/end timestamps):
//  {
//    "video_file": "forehand8.MOV",
//    "swings": [
//      {"start": 9.00, "end": 10.06},
//      {"start": 12.60, "end": 13.50},
//      ...
//    ]
//  }
//
//  EVALUATION METRICS:
//  - Interval-based: Uses IoU (Intersection over Union) to match detected swings
//    with ground truth intervals. Requires min IoU of 0.3 for a match.
//  - Precision: TP / (TP + FP) - How many detected swings are correct
//  - Recall: TP / (TP + FN) - How many ground truth swings were detected
//  - F1 Score: Harmonic mean of precision and recall
//  - Mean IoU: Average temporal overlap quality for matched swings
//
//  OUTPUT FILES:
//  - <video_name>.json: Complete analysis results (features, timestamps, metrics)
//  - <output_path>.MOV: Annotated video with pose overlays (if --output-video specified)
//
//  PERFORMANCE:
//  - Pose detection: 5-10fps (M1/M2 Macs)
//  - Video annotation: ~2x realtime
//  - Total: ~3-5 minutes for a 1-minute video
//

import Foundation
import AVFoundation
import TTUCore

// MARK: - Ground Truth Models

/// Ground truth data loaded from JSON file for evaluation
/// Supports both legacy format (start-only) and interval format (start+end)

struct GroundTruth: Codable {
    let videoFile: String
    let swings: [SwingAnnotation]

    enum CodingKeys: String, CodingKey {
        case videoFile = "video_file"
        case swings
    }
}

struct SwingAnnotation: Codable {
    let start: Double  // timestamp in seconds
    let end: Double?   // optional end timestamp
}

// MARK: - Configuration

/// Configuration for swing detection algorithm and video processing
///
/// DETECTION PARAMETERS (tuned experimentally on forehand8.MOV):
/// - minPeakHeight: 0.30 (30% of max acceleration) - Lower = more sensitive, more false positives
/// - peakRange: 0.5s - Minimum time between acceleration peaks to avoid double-detection
/// - smoothingStrength: 0.4 - Optimal with VNSequenceRequestHandler (0.3-0.6 range tested)
/// - minSwingDuration: 0.4s - Realistic minimum swing time
/// - maxSwingDuration: 1.5s - Realistic maximum swing time
///
/// PROCESSING PARAMETERS:
/// - frameInterval: 2 - Process every 2nd frame (30fps from 60fps video)
/// - filteringEnabled: true - REQUIRED for derivative calculations (acceleration)
///
/// TIME BOUNDS:
/// - validStartTime/validEndTime: Analyze only specific portion of video
///
/// EVALUATION:
/// - groundTruthPath: JSON file with manual annotations for metric calculation
/// - outputVideoPath: Where to save annotated video with overlays
struct AnalysisConfig {
    var minPeakHeight: Double = 0.30
    var peakRange: Double = 0.5
    var smoothingStrength: Double = 0.5  // EXPERIMENT: Try 0.3, 0.4, 0.5, 0.6 with VNSequenceRequestHandler
    var frameInterval: Int = 2
    var validStartTime: Double = 0.0
    var validEndTime: Double = Double.infinity
    var minSwingDuration: Double = 0.4
    var maxSwingDuration: Double = 1.5
    var groundTruthPath: String? = nil
    var outputVideoPath: String? = nil
    var filteringEnabled: Bool = true  // Kalman filtering is essential for derivative calculations

    static func parse(from arguments: [String]) -> (config: AnalysisConfig, videoPath: String?) {
        var config = AnalysisConfig()
        var videoPath: String? = nil

        var i = 1
        while i < arguments.count {
            let arg = arguments[i]

            switch arg {
            case "--min-peak-height":
                if i + 1 < arguments.count, let value = Double(arguments[i + 1]) {
                    config.minPeakHeight = value
                    i += 1
                }
            case "--peak-range":
                if i + 1 < arguments.count, let value = Double(arguments[i + 1]) {
                    config.peakRange = value
                    i += 1
                }
            case "--smoothing-strength":
                if i + 1 < arguments.count, let value = Double(arguments[i + 1]) {
                    config.smoothingStrength = value
                    i += 1
                }
            case "--frame-interval":
                if i + 1 < arguments.count, let value = Int(arguments[i + 1]) {
                    config.frameInterval = value
                    i += 1
                }
            case "--start-time":
                if i + 1 < arguments.count, let value = Double(arguments[i + 1]) {
                    config.validStartTime = value
                    i += 1
                }
            case "--end-time":
                if i + 1 < arguments.count, let value = Double(arguments[i + 1]) {
                    config.validEndTime = value
                    i += 1
                }
            case "--min-swing-duration":
                if i + 1 < arguments.count, let value = Double(arguments[i + 1]) {
                    config.minSwingDuration = value
                    i += 1
                }
            case "--max-swing-duration":
                if i + 1 < arguments.count, let value = Double(arguments[i + 1]) {
                    config.maxSwingDuration = value
                    i += 1
                }
            case "--ground-truth":
                if i + 1 < arguments.count {
                    config.groundTruthPath = arguments[i + 1]
                    i += 1
                }
            case "--output-video":
                if i + 1 < arguments.count {
                    config.outputVideoPath = arguments[i + 1]
                    i += 1
                }
            default:
                if !arg.hasPrefix("-") && videoPath == nil {
                    videoPath = arg
                }
            }

            i += 1
        }

        return (config, videoPath)
    }
}

// MARK: - Evaluation Metrics

struct EvaluationMetrics {
    let truePositives: Int
    let falsePositives: Int
    let falseNegatives: Int
    let precision: Double
    let recall: Double
    let f1Score: Double
    let meanTimingError: Double
    let matches: [(detected: Double, groundTruth: Double, error: Double)]
}

struct IntervalEvaluationMetrics {
    let truePositives: Int
    let falsePositives: Int
    let falseNegatives: Int
    let precision: Double
    let recall: Double
    let f1Score: Double
    let meanIoU: Double
    let matches: [(detectedStart: Double, detectedEnd: Double, gtStart: Double, gtEnd: Double, iou: Double)]
}

// MARK: - Main

struct TTUConsole {
    static func run() async {
        print("TTUConsole - Tennis Analysis CLI")
        print("===================================\n")

        let arguments = CommandLine.arguments

        // Check for help flag
        if arguments.contains("-h") || arguments.contains("--help") {
            printUsage()
            return
        }

        // Parse arguments
        let (config, videoPath) = AnalysisConfig.parse(from: arguments)

        // Validate video path
        guard let videoPath = videoPath else {
            print("Error: No video file specified\n")
            printUsage()
            return
        }

        let videoURL = URL(fileURLWithPath: videoPath)

        // Check if file exists
        guard FileManager.default.fileExists(atPath: videoPath) else {
            print("Error: File not found: \(videoPath)")
            return
        }

        // Load ground truth if specified
        var groundTruth: GroundTruth? = nil
        if let gtPath = config.groundTruthPath {
            do {
                groundTruth = try loadGroundTruth(from: gtPath)
                print("Loaded ground truth: \(groundTruth!.swings.count) annotated swings\n")
            } catch {
                print("Warning: Failed to load ground truth: \(error.localizedDescription)\n")
            }
        }

        do {
            try await processVideo(url: videoURL, config: config, groundTruth: groundTruth)
        } catch {
            print("\nError: \(error.localizedDescription)")
        }
    }

    static func printUsage() {
        print("Usage: TTUConsole <video_file> [options]")
        print("\nArguments:")
        print("  <video_file>            Path to video file (MOV format)")
        print("\nDetection Parameters:")
        print("  --min-peak-height <n>   Peak threshold (0.0-1.0, default: 0.30)")
        print("  --peak-range <sec>      Min time between peaks (default: 0.5)")
        print("  --frame-interval <n>    Process every Nth frame (default: 2)")
        print("  --start-time <sec>      Ignore events before this time (default: 0.0)")
        print("  --end-time <sec>        Ignore events after this time (default: infinity)")
        print("  --min-swing-duration <sec> Min swing duration (default: 0.4)")
        print("  --max-swing-duration <sec> Max swing duration (default: 1.5)")
        print("\nKalman Filter Parameters:")
        print("  --smoothing-strength <n> Smoothing strength (0.0-1.0, default: 0.5)")
        print("                          0.0 = light filtering, 1.0 = heavy smoothing")
        print("\nEvaluation:")
        print("  --ground-truth <file>   JSON file with swing annotations")
        print("\nOutput:")
        print("  --output-video <file>   Create annotated video with swing overlays")
        print("\nOther:")
        print("  -h, --help              Show this help message")
        print("\nExamples:")
        print("  # Basic analysis")
        print("  TTUConsole tennis_video.mov")
        print("")
        print("  # With custom parameters")
        print("  TTUConsole tennis_video.mov --min-peak-height 0.30 --start-time 5 --end-time 42")
        print("")
        print("  # Parameter optimization with ground truth")
        print("  TTUConsole tennis_video.mov --ground-truth swings.json --min-peak-height 0.30")
        print("\nOutput:")
        print("  Creates a JSON file with analysis results in the same directory")
        print("\nGround Truth Format (JSON):")
        print("  {")
        print("    \"video_file\": \"tennis_video.mov\",")
        print("    \"swings\": [")
        print("      {\"start\": 1.23, \"end\": 2.45},")
        print("      {\"start\": 4.56, \"end\": 5.78}")
        print("    ]")
        print("  }")
    }

    static func loadGroundTruth(from path: String) throws -> GroundTruth {
        let url = URL(fileURLWithPath: path)
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        return try decoder.decode(GroundTruth.self, from: data)
    }

    static func evaluateDetection(detected: [Double], groundTruth: [Double], tolerance: Double = 0.5) -> EvaluationMetrics {
        var matches: [(detected: Double, groundTruth: Double, error: Double)] = []
        var usedGroundTruth = Set<Int>()
        var usedDetected = Set<Int>()

        // Find matches within tolerance
        for (detectedIdx, detectedTime) in detected.enumerated() {
            var bestMatch: (gtIdx: Int, error: Double)? = nil

            for (gtIdx, gtTime) in groundTruth.enumerated() {
                if usedGroundTruth.contains(gtIdx) { continue }

                let error = abs(detectedTime - gtTime)
                if error <= tolerance {
                    if bestMatch == nil || error < bestMatch!.error {
                        bestMatch = (gtIdx, error)
                    }
                }
            }

            if let match = bestMatch {
                matches.append((detected: detectedTime, groundTruth: groundTruth[match.gtIdx], error: match.error))
                usedGroundTruth.insert(match.gtIdx)
                usedDetected.insert(detectedIdx)
            }
        }

        let truePositives = matches.count
        let falsePositives = detected.count - truePositives
        let falseNegatives = groundTruth.count - truePositives

        let precision = truePositives > 0 ? Double(truePositives) / Double(detected.count) : 0.0
        let recall = truePositives > 0 ? Double(truePositives) / Double(groundTruth.count) : 0.0
        let f1Score = (precision + recall) > 0 ? 2 * (precision * recall) / (precision + recall) : 0.0

        let meanTimingError = matches.isEmpty ? 0.0 : matches.map { $0.error }.reduce(0, +) / Double(matches.count)

        return EvaluationMetrics(
            truePositives: truePositives,
            falsePositives: falsePositives,
            falseNegatives: falseNegatives,
            precision: precision,
            recall: recall,
            f1Score: f1Score,
            meanTimingError: meanTimingError,
            matches: matches
        )
    }

    static func evaluateIntervals(detected: [(start: Double, end: Double)], groundTruth: [(start: Double, end: Double)], minIoU: Double = 0.3) -> IntervalEvaluationMetrics {
        var matches: [(detectedStart: Double, detectedEnd: Double, gtStart: Double, gtEnd: Double, iou: Double)] = []
        var usedGroundTruth = Set<Int>()
        var usedDetected = Set<Int>()

        // Helper function to calculate IoU (Intersection over Union) for time intervals
        func calculateIoU(a: (start: Double, end: Double), b: (start: Double, end: Double)) -> Double {
            let intersectionStart = max(a.start, b.start)
            let intersectionEnd = min(a.end, b.end)
            let intersection = max(0, intersectionEnd - intersectionStart)

            let unionStart = min(a.start, b.start)
            let unionEnd = max(a.end, b.end)
            let union = unionEnd - unionStart

            return union > 0 ? intersection / union : 0.0
        }

        // Find best matches based on IoU
        for (detectedIdx, detectedInterval) in detected.enumerated() {
            var bestMatch: (gtIdx: Int, iou: Double)? = nil

            for (gtIdx, gtInterval) in groundTruth.enumerated() {
                if usedGroundTruth.contains(gtIdx) { continue }

                let iou = calculateIoU(a: detectedInterval, b: gtInterval)
                if iou >= minIoU {
                    if bestMatch == nil || iou > bestMatch!.iou {
                        bestMatch = (gtIdx, iou)
                    }
                }
            }

            if let match = bestMatch {
                let gtInterval = groundTruth[match.gtIdx]
                matches.append((
                    detectedStart: detectedInterval.start,
                    detectedEnd: detectedInterval.end,
                    gtStart: gtInterval.start,
                    gtEnd: gtInterval.end,
                    iou: match.iou
                ))
                usedGroundTruth.insert(match.gtIdx)
                usedDetected.insert(detectedIdx)
            }
        }

        let truePositives = matches.count
        let falsePositives = detected.count - truePositives
        let falseNegatives = groundTruth.count - truePositives

        let precision = truePositives > 0 ? Double(truePositives) / Double(detected.count) : 0.0
        let recall = truePositives > 0 ? Double(truePositives) / Double(groundTruth.count) : 0.0
        let f1Score = (precision + recall) > 0 ? 2 * (precision * recall) / (precision + recall) : 0.0

        let meanIoU = matches.isEmpty ? 0.0 : matches.map { $0.iou }.reduce(0, +) / Double(matches.count)

        return IntervalEvaluationMetrics(
            truePositives: truePositives,
            falsePositives: falsePositives,
            falseNegatives: falseNegatives,
            precision: precision,
            recall: recall,
            f1Score: f1Score,
            meanIoU: meanIoU,
            matches: matches
        )
    }

    static func processVideo(url: URL, config: AnalysisConfig, groundTruth: GroundTruth?) async throws {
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

        // Apply configuration
        analysisEngine.minPeakHeight = config.minPeakHeight
        analysisEngine.peakRange = config.peakRange
        analysisEngine.filterSettings.smoothingStrength = config.smoothingStrength
        analysisEngine.filterSettings.filteringEnabled = config.filteringEnabled
        analysisEngine.validStartTime = config.validStartTime
        analysisEngine.validEndTime = config.validEndTime
        analysisEngine.minSwingDuration = config.minSwingDuration
        analysisEngine.maxSwingDuration = config.maxSwingDuration

        if !config.filteringEnabled {
            print("Kalman filtering: DISABLED (using raw VNSequenceRequestHandler output)")
        } else {
            print("Kalman filtering: ENABLED (smoothing=\(config.smoothingStrength))")
        }

        // Process video
        print("Processing video frames...")
        var lastProgress: Double = 0.0

        let poses = try await poseService.processPoses(
            from: asset,
            frameInterval: config.frameInterval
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

        // Evaluate against ground truth if provided
        var metrics: EvaluationMetrics? = nil
        var intervalMetrics: IntervalEvaluationMetrics? = nil

        if let gt = groundTruth {
            // Check if ground truth contains interval data (has end times)
            let hasIntervals = gt.swings.first?.end != nil

            if hasIntervals {
                // Use interval-based evaluation
                let gtIntervals = gt.swings.compactMap { swing -> (start: Double, end: Double)? in
                    guard let end = swing.end else { return nil }
                    return (start: swing.start, end: end)
                }

                intervalMetrics = evaluateIntervals(
                    detected: analysisEngine.detectedSwingIntervals,
                    groundTruth: gtIntervals
                )

                print("\n=== INTERVAL EVALUATION ===")
                print("Ground truth swings: \(gtIntervals.count)")
                print("Detected swings: \(analysisEngine.detectedSwingIntervals.count)")
                print("Matches: \(intervalMetrics!.truePositives)")
                print("False positives: \(intervalMetrics!.falsePositives)")
                print("False negatives: \(intervalMetrics!.falseNegatives)")
                print(String(format: "Precision: %.3f", intervalMetrics!.precision))
                print(String(format: "Recall: %.3f", intervalMetrics!.recall))
                print(String(format: "F1 Score: %.3f", intervalMetrics!.f1Score))
                print(String(format: "Mean IoU: %.3f", intervalMetrics!.meanIoU))

                if !intervalMetrics!.matches.isEmpty {
                    print("\nMatched swing intervals:")
                    for (i, match) in intervalMetrics!.matches.enumerated() {
                        print(String(format: "  %d: detected=[%@-%@] truth=[%@-%@] IoU=%.3f",
                                     i + 1,
                                     formatTime(match.detectedStart),
                                     formatTime(match.detectedEnd),
                                     formatTime(match.gtStart),
                                     formatTime(match.gtEnd),
                                     match.iou))
                    }
                }
            } else {
                // Use timestamp-based evaluation (legacy)
                let gtStarts = gt.swings.map { $0.start }
                metrics = evaluateDetection(detected: analysisEngine.detectedSwingStarts, groundTruth: gtStarts)

                print("\n=== EVALUATION ===")
                print("Ground truth swings: \(gt.swings.count)")
                print("Matches: \(metrics!.truePositives)")
                print("False positives: \(metrics!.falsePositives)")
                print("False negatives: \(metrics!.falseNegatives)")
                print(String(format: "Precision: %.3f", metrics!.precision))
                print(String(format: "Recall: %.3f", metrics!.recall))
                print(String(format: "F1 Score: %.3f", metrics!.f1Score))
                print(String(format: "Mean timing error: %.3fs", metrics!.meanTimingError))

                if !metrics!.matches.isEmpty {
                    print("\nMatched swings:")
                    for (i, match) in metrics!.matches.enumerated() {
                        print(String(format: "  %d: detected=%@, truth=%@, error=%.3fs",
                                     i + 1,
                                     formatTime(match.detected),
                                     formatTime(match.groundTruth),
                                     match.error))
                    }
                }
            }
        }

        // Print structured results summary for AI optimization
        print("\n=== RESULTS ===")
        print("Config: min_peak_height=\(config.minPeakHeight) peak_range=\(config.peakRange) smoothing_strength=\(config.smoothingStrength) frame_interval=\(config.frameInterval) time_bounds=[\(config.validStartTime), \(config.validEndTime)] swing_duration=[\(config.minSwingDuration), \(config.maxSwingDuration)]")

        if let im = intervalMetrics {
            // Interval-based results
            print("Detected: \(analysisEngine.detectedSwingIntervals.count) swing intervals")
            for (i, interval) in analysisEngine.detectedSwingIntervals.enumerated() {
                print("  [\(i+1)] \(String(format: "%.2f", interval.start)) - \(String(format: "%.2f", interval.end))")
            }

            if let gt = groundTruth {
                let gtIntervals = gt.swings.compactMap { swing -> (start: Double, end: Double)? in
                    guard let end = swing.end else { return nil }
                    return (start: swing.start, end: end)
                }
                print("Ground_Truth: \(gtIntervals.count) swing intervals")
                print(String(format: "Metrics: precision=%.3f recall=%.3f f1=%.3f mean_iou=%.3f tp=%d fp=%d fn=%d",
                             im.precision, im.recall, im.f1Score, im.meanIoU,
                             im.truePositives, im.falsePositives, im.falseNegatives))
            }
        } else {
            // Timestamp-based results (legacy)
            print("Detected: \(analysisEngine.detectedSwingStarts.count) swings at [\(analysisEngine.detectedSwingStarts.map { String(format: "%.2f", $0) }.joined(separator: ", "))]")

            if let gt = groundTruth {
                let gtStarts = gt.swings.map { $0.start }
                print("Ground_Truth: \(gtStarts.count) swings at [\(gtStarts.map { String(format: "%.2f", $0) }.joined(separator: ", "))]")

                if let m = metrics {
                    print(String(format: "Metrics: precision=%.3f recall=%.3f f1=%.3f mean_error=%.3fs tp=%d fp=%d fn=%d",
                                 m.precision, m.recall, m.f1Score, m.meanTimingError,
                                 m.truePositives, m.falsePositives, m.falseNegatives))
                }
            }
        }
        print("=== END RESULTS ===\n")

        // Export results
        let outputURL = url.deletingPathExtension().appendingPathExtension("json")
        print("Exporting results to: \(outputURL.lastPathComponent)")
        try exportResults(engine: analysisEngine, config: config, metrics: metrics, to: outputURL, videoURL: url)

        // Create annotated video if requested
        if let videoOutputPath = config.outputVideoPath {
            print("\nCreating annotated video...")
            let videoOutputURL = URL(fileURLWithPath: videoOutputPath)
            let annotator = VideoAnnotator()

            try await annotator.createAnnotatedVideo(
                sourceURL: url,
                outputURL: videoOutputURL,
                engine: analysisEngine
            ) { progress, status in
                if progress >= 1.0 || Int(progress * 100) % 10 == 0 {
                    print(String(format: "  Progress: %.0f%% - %@", progress * 100, status))
                }
            }

            print("Annotated video saved to: \(videoOutputURL.lastPathComponent)")
        }

        print("\nAnalysis complete!")
    }

    static func exportResults(engine: TennisAnalysisEngine, config: AnalysisConfig, metrics: EvaluationMetrics?, to url: URL, videoURL: URL) throws {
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

        // Detection parameters (from config)
        // JSON can't serialize infinity, so use string or null
        let validEndTimeJSON: Any = config.validEndTime.isInfinite ? "inf" : config.validEndTime

        results["detection_parameters"] = [
            "min_peak_height": config.minPeakHeight,
            "peak_range": config.peakRange,
            "frame_interval": config.frameInterval,
            "valid_start_time": config.validStartTime,
            "valid_end_time": validEndTimeJSON,
            "min_swing_duration": config.minSwingDuration,
            "max_swing_duration": config.maxSwingDuration,
            "filter_settings": [
                "smoothing_strength": config.smoothingStrength
            ]
        ]

        // Evaluation metrics if available
        if let m = metrics {
            results["evaluation"] = [
                "true_positives": m.truePositives,
                "false_positives": m.falsePositives,
                "false_negatives": m.falseNegatives,
                "precision": m.precision,
                "recall": m.recall,
                "f1_score": m.f1Score,
                "mean_timing_error": m.meanTimingError,
                "matches": m.matches.map { match in
                    return [
                        "detected": match.detected,
                        "ground_truth": match.groundTruth,
                        "error": match.error
                    ]
                }
            ]
        }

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

// Entry point
await TTUConsole.run()
