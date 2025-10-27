Ok//
//  VideoAnnotator.swift
//  TTUCore
//
//  Video annotation service for creating output videos with swing detection overlays.
//
//  ANNOTATION FEATURES:
//  - Pose skeleton: Colored joints overlaid on player's body
//  - Swing markers: Red "START" and blue "END" events with expanding circles
//  - Timeline: Progress bar at top with swing events marked
//  - Swing counter: "Swing N/M" display during active swings
//
//  VIDEO PROCESSING PIPELINE:
//  1. Read frames from source video using AVAssetReader
//  2. For each frame:
//     - Find matching pose data by timestamp
//     - Draw pose skeleton on frame
//     - Draw swing event markers if near event time
//     - Draw timeline and swing counter
//  3. Write annotated frames using AVAssetWriter
//
//  CRITICAL: TIMESTAMP ALIGNMENT
//  - Uses CMSampleBufferGetPresentationTimeStamp() from source frames
//  - Matches pose detection timestamps exactly (both use sample buffer PTS)
//  - Previous bug: Used synthetic timestamps, causing skeleton lag/offset
//  - Fixed: Perfect frame-to-frame alignment of video and pose data
//
//  COORDINATE SYSTEM:
//  - Drawing on raw pixel buffer (before video transform applied)
//  - Vision poses already in corrected orientation (handled by VNSequenceRequestHandler)
//  - Just flip Y: Vision bottom-left → CoreGraphics top-left
//  - Formula: CGPoint(x: joint.x * width, y: (1 - joint.y) * height)
//
//  PERFORMANCE:
//  - Processes at ~2x realtime on M1/M2 (30s video in ~15s)
//  - CPU-bound (CoreGraphics rendering)
//  - Output: H.264, 10Mbps bitrate
//

import Foundation
import AVFoundation
import CoreGraphics
import CoreImage
import Vision
import AppKit

/// Creates annotated videos with swing detection overlays
/// Runs as actor for async background processing
public actor VideoAnnotator {

    public struct AnnotationConfig {
        public var showSkeleton: Bool = true
        public var showEventMarkers: Bool = true
        public var showTimeline: Bool = true
        public var showSwingCount: Bool = true

        public init() {}
    }

    public init() {}

    // Store video orientation for coordinate conversion
    private var videoOrientation: CGImagePropertyOrientation = .up

    /// Create annotated video with swing detection overlays
    public func createAnnotatedVideo(
        sourceURL: URL,
        outputURL: URL,
        engine: TennisAnalysisEngine,
        config: AnnotationConfig = AnnotationConfig(),
        progressHandler: (@Sendable (Double, String) -> Void)? = nil
    ) async throws {

        let asset = AVURLAsset(url: sourceURL)

        // Get video track
        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw NSError(domain: "VideoAnnotator", code: 1, userInfo: [NSLocalizedDescriptionKey: "No video track found"])
        }

        let duration = try await asset.load(.duration)
        let frameRate = try await videoTrack.load(.nominalFrameRate)
        let naturalSize = try await videoTrack.load(.naturalSize)
        let preferredTransform = try await videoTrack.load(.preferredTransform)

        // Detect video orientation from transform
        videoOrientation = cgImageOrientationFromTransform(preferredTransform)
        print("Video annotation orientation: \(videoOrientation)")

        // Setup reader
        let reader = try AVAssetReader(asset: asset)
        let readerOutput = AVAssetReaderTrackOutput(
            track: videoTrack,
            outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
            ]
        )
        reader.add(readerOutput)

        // Setup writer
        try? FileManager.default.removeItem(at: outputURL)
        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mov)

        let writerInput = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: naturalSize.width,
                AVVideoHeightKey: naturalSize.height,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: 10_000_000
                ]
            ]
        )
        writerInput.expectsMediaDataInRealTime = false
        writerInput.transform = preferredTransform  // Rotate both video AND graphics together

        let writerAdaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: writerInput,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: naturalSize.width,
                kCVPixelBufferHeightKey as String: naturalSize.height
            ]
        )

        writer.add(writerInput)

        // Start reading/writing
        guard reader.startReading() else {
            throw NSError(domain: "VideoAnnotator", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to start reading"])
        }

        guard writer.startWriting() else {
            throw NSError(domain: "VideoAnnotator", code: 3, userInfo: [NSLocalizedDescriptionKey: "Failed to start writing"])
        }

        writer.startSession(atSourceTime: .zero)

        // Group events by time
        let events = detectEvents(from: engine.detectedSwingStarts)

        // Process frames
        var frameCount: Int = 0
        let totalFrames = Int(duration.seconds * Double(frameRate))

        while let sampleBuffer = readerOutput.copyNextSampleBuffer() {
            guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
                continue
            }

            // Use actual presentation timestamp from sample buffer (matches pose detection)
            let timestamp = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds

            // Find pose data for this frame (from pre-processed engine data)
            let poseData = findNearestPose(at: timestamp, in: engine.filteredPoseData)

            // Create annotated frame
            if let annotatedBuffer = createAnnotatedFrame(
                pixelBuffer: pixelBuffer,
                timestamp: timestamp,
                poseData: poseData,
                events: events,
                config: config,
                videoSize: naturalSize,
                totalDuration: duration.seconds
            ) {
                // Wait for writer to be ready
                while !writerInput.isReadyForMoreMediaData {
                    try await Task.sleep(nanoseconds: 10_000_000) // 10ms
                }

                // Use actual sample buffer timestamp for perfect alignment
                let actualPresentationTime = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
                writerAdaptor.append(annotatedBuffer, withPresentationTime: actualPresentationTime)
            }

            frameCount += 1

            // Report progress
            if frameCount % 30 == 0 {
                let progress = Double(frameCount) / Double(totalFrames)
                progressHandler?(progress, "Annotating frame \(frameCount) of \(totalFrames)...")
            }
        }

        // Finish writing
        writerInput.markAsFinished()
        await writer.finishWriting()

        progressHandler?(1.0, "Annotation complete")
    }

    // MARK: - Frame Annotation

    private func createAnnotatedFrame(
        pixelBuffer: CVPixelBuffer,
        timestamp: Double,
        poseData: PoseData?,
        events: [Event],
        config: AnnotationConfig,
        videoSize: CGSize,
        totalDuration: Double
    ) -> CVPixelBuffer? {

        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)

        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(pixelBuffer),
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else {
            return nil
        }

        // Find current swing
        let currentSwing = findCurrentSwing(at: timestamp, events: events)
        let isInSwing = currentSwing != nil

        // Draw skeleton
        if config.showSkeleton, let pose = poseData?.detectedPoses.first {
            drawSkeleton(context: context, pose: pose, videoSize: CGSize(width: width, height: height), isInSwing: isInSwing)
        }

        // Draw event markers
        if config.showEventMarkers {
            drawEventMarkers(context: context, timestamp: timestamp, events: events, videoSize: CGSize(width: width, height: height), pose: poseData?.detectedPoses.first)
        }

        // Draw timeline
        if config.showTimeline {
            drawTimeline(context: context, timestamp: timestamp, events: events, totalDuration: totalDuration, videoSize: CGSize(width: width, height: height))
        }

        // Draw swing counter
        if config.showSwingCount, let swing = currentSwing {
            let totalSwings = events.filter { $0.type == .start }.count
            drawSwingCounter(context: context, swingNumber: swing.number, totalSwings: totalSwings, videoSize: CGSize(width: width, height: height))
        }

        return pixelBuffer
    }

    private func drawSkeleton(context: CGContext, pose: DetectedPose, videoSize: CGSize, isInSwing: Bool) {
        // Draw only joint points (no skeleton lines) with color coding
        for (jointName, joint) in pose.joints {
            let point = convertPoint(joint.position, videoSize: videoSize)

            // Color joints by side (like TTUStudio)
            let color: CGColor
            let jointString = String(describing: jointName)
            if jointString.contains("left") {
                color = CGColor(red: 0.0, green: 0.5, blue: 1.0, alpha: 1.0)  // Blue for left
            } else if jointString.contains("right") {
                color = CGColor(red: 1.0, green: 0.6, blue: 0.0, alpha: 1.0)  // Orange for right
            } else {
                // Center joints (neck, root, nose)
                color = isInSwing ? CGColor(red: 1.0, green: 0.9, blue: 0.0, alpha: 1.0) : CGColor(red: 0.0, green: 1.0, blue: 0.0, alpha: 1.0)
            }

            context.setFillColor(color)
            context.fillEllipse(in: CGRect(x: point.x - 6, y: point.y - 6, width: 12, height: 12))
        }
    }

    private func convertPoint(_ point: CGPoint, videoSize: CGSize) -> CGPoint {
        // Vision coordinates are in CORRECTED orientation (because we pass orientation to Vision during initial detection)
        // But we're drawing on RAW pixel buffer (before transform is applied by player)
        // So we need to convert from corrected space back to raw space

        let pixelPoint: CGPoint

        switch videoOrientation {
        case .down:
            // 180° rotation: flip both X and Y
            pixelPoint = CGPoint(
                x: (1.0 - point.x) * videoSize.width,
                y: (1.0 - point.y) * videoSize.height
            )
        case .left:
            // 90° CCW: swap and flip appropriately
            pixelPoint = CGPoint(
                x: point.y * videoSize.width,
                y: point.x * videoSize.height
            )
        case .right:
            // 90° CW: swap and flip appropriately
            pixelPoint = CGPoint(
                x: (1.0 - point.y) * videoSize.width,
                y: (1.0 - point.x) * videoSize.height
            )
        default:  // .up and others
            // Standard: just flip Y for Vision bottom-left → CG top-left
            pixelPoint = CGPoint(
                x: point.x * videoSize.width,
                y: (1.0 - point.y) * videoSize.height
            )
        }

        return pixelPoint
    }

    private func drawEventMarkers(context: CGContext, timestamp: Double, events: [Event], videoSize: CGSize, pose: DetectedPose?) {
        for event in events {
            let timeDiff = abs(timestamp - event.time)
            if timeDiff > 0.5 { continue } // Only show markers for 0.5s

            let alpha = 1.0 - (timeDiff / 0.5)

            // Get wrist position if available
            var markerPosition = CGPoint(x: videoSize.width * 0.5, y: videoSize.height * 0.5)
            if let wrist = pose?.joints[.rightWrist] {
                markerPosition = convertPoint(wrist.position, videoSize: videoSize)
            }

            if event.type == .start {
                // Red expanding circle for START
                let radius = CGFloat(timeDiff / 0.5) * 80 + 20
                context.setStrokeColor(CGColor(red: 1.0, green: 0.0, blue: 0.0, alpha: alpha))
                context.setLineWidth(4)
                context.addEllipse(in: CGRect(x: markerPosition.x - radius, y: markerPosition.y - radius, width: radius * 2, height: radius * 2))
                context.strokePath()

                // "START" text
                drawText(context: context, text: "START", position: CGPoint(x: markerPosition.x, y: markerPosition.y - radius - 30), fontSize: 28, color: CGColor(red: 1.0, green: 0.0, blue: 0.0, alpha: alpha))
            } else {
                // Blue checkmark for END
                context.setStrokeColor(CGColor(red: 0.0, green: 0.5, blue: 1.0, alpha: alpha))
                context.setLineWidth(6)
                context.move(to: CGPoint(x: markerPosition.x - 20, y: markerPosition.y))
                context.addLine(to: CGPoint(x: markerPosition.x - 5, y: markerPosition.y + 15))
                context.addLine(to: CGPoint(x: markerPosition.x + 25, y: markerPosition.y - 20))
                context.strokePath()

                // "END" text
                drawText(context: context, text: "END", position: CGPoint(x: markerPosition.x, y: markerPosition.y + 35), fontSize: 28, color: CGColor(red: 0.0, green: 0.5, blue: 1.0, alpha: alpha))
            }
        }
    }

    private func drawTimeline(context: CGContext, timestamp: Double, events: [Event], totalDuration: Double, videoSize: CGSize) {
        let timelineHeight: CGFloat = 20
        let timelineY: CGFloat
        let timelineX: CGFloat = 50
        let timelineWidth = videoSize.width - 100

        // Adjust Y position based on orientation
        // For .down, put at bottom in raw space (will appear at top in output after 180° transform)
        if videoOrientation == .down {
            timelineY = videoSize.height - timelineHeight - 10
        } else {
            timelineY = 10
        }

        // Background
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0.5))
        context.fill(CGRect(x: timelineX, y: timelineY, width: timelineWidth, height: timelineHeight))

        // Progress bar
        let progress = timestamp / totalDuration
        context.setFillColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.7))

        if videoOrientation == .down {
            // Draw from right to left in raw space (will be left to right in output after 180° transform)
            let progressWidth = timelineWidth * progress
            context.fill(CGRect(x: timelineX + timelineWidth - progressWidth, y: timelineY, width: progressWidth, height: timelineHeight))
        } else {
            context.fill(CGRect(x: timelineX, y: timelineY, width: timelineWidth * progress, height: timelineHeight))
        }

        // Event markers
        for event in events {
            let eventProgress = event.time / totalDuration
            let eventX: CGFloat
            if videoOrientation == .down {
                // Flip X position for .down orientation (right-to-left in raw becomes left-to-right in output)
                eventX = timelineX + timelineWidth * (1 - eventProgress)
            } else {
                eventX = timelineX + eventProgress * timelineWidth
            }
            let color = event.type == .start ? CGColor(red: 1.0, green: 0.0, blue: 0.0, alpha: 1.0) : CGColor(red: 0.0, green: 0.5, blue: 1.0, alpha: 1.0)
            context.setFillColor(color)
            context.fill(CGRect(x: eventX - 2, y: timelineY, width: 4, height: timelineHeight))
        }

        // Border
        context.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.8))
        context.setLineWidth(2)
        context.stroke(CGRect(x: timelineX, y: timelineY, width: timelineWidth, height: timelineHeight))
    }

    private func drawSwingCounter(context: CGContext, swingNumber: Int, totalSwings: Int, videoSize: CGSize) {
        let text = "Swing \(swingNumber)/\(totalSwings)"
        drawText(context: context, text: text, position: CGPoint(x: videoSize.width - 150, y: videoSize.height - 40), fontSize: 32, color: CGColor(red: 1.0, green: 0.9, blue: 0.0, alpha: 1.0))
    }

    private func drawText(context: CGContext, text: String, position: CGPoint, fontSize: CGFloat, color: CGColor) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.boldSystemFont(ofSize: fontSize),
            .foregroundColor: NSColor(cgColor: color) ?? NSColor.white,
            .strokeColor: NSColor.black,
            .strokeWidth: -3.0
        ]

        let attributedString = NSAttributedString(string: text, attributes: attributes)
        let line = CTLineCreateWithAttributedString(attributedString)
        let bounds = CTLineGetBoundsWithOptions(line, [])

        context.saveGState()
        context.textMatrix = .identity
        context.translateBy(x: position.x - bounds.width / 2, y: position.y - bounds.height / 2)
        CTLineDraw(line, context)
        context.restoreGState()
    }

    // MARK: - Helper Methods

    private enum EventType {
        case start
        case end
    }

    private struct Event {
        let time: Double
        let type: EventType
        let number: Int // Swing number
    }

    private struct CurrentSwing {
        let number: Int
        let startTime: Double
        let endTime: Double?
    }

    private func detectEvents(from timestamps: [Double]) -> [Event] {
        var events: [Event] = []
        var swingNumber = 0

        for (index, time) in timestamps.sorted().enumerated() {
            if index % 2 == 0 {
                // Start
                swingNumber += 1
                events.append(Event(time: time, type: .start, number: swingNumber))
            } else {
                // End
                events.append(Event(time: time, type: .end, number: swingNumber))
            }
        }

        return events
    }

    private func findCurrentSwing(at timestamp: Double, events: [Event]) -> CurrentSwing? {
        var currentStart: Event?

        for event in events.sorted(by: { $0.time < $1.time }) {
            if event.time > timestamp {
                break
            }

            if event.type == .start {
                currentStart = event
            } else if event.type == .end, let start = currentStart {
                if event.number == start.number && timestamp >= start.time && timestamp <= event.time {
                    return CurrentSwing(number: start.number, startTime: start.time, endTime: event.time)
                }
                currentStart = nil
            }
        }

        // Still in swing (no end yet)
        if let start = currentStart, timestamp >= start.time {
            return CurrentSwing(number: start.number, startTime: start.time, endTime: nil)
        }

        return nil
    }

    private func findNearestPose(at timestamp: Double, in poseData: [PoseData]) -> PoseData? {
        return poseData.min(by: { abs($0.timestamp - timestamp) < abs($1.timestamp - timestamp) })
    }

    /// Convert CGAffineTransform to CGImagePropertyOrientation
    private func cgImageOrientationFromTransform(_ transform: CGAffineTransform) -> CGImagePropertyOrientation {
        // Calculate the rotation angle from the transform matrix
        let angle = atan2(transform.b, transform.a)

        // Map angle to CGImagePropertyOrientation
        if abs(angle) < 0.01 {
            return .up
        } else if abs(angle - .pi / 2) < 0.01 {
            return .right
        } else if abs(angle - .pi) < 0.01 || abs(angle + .pi) < 0.01 {
            return .down
        } else if abs(angle + .pi / 2) < 0.01 {
            return .left
        } else {
            return .up
        }
    }
}
