//
//  VideoAnnotator.swift
//  TTUCore
//
//  Video annotation for swing detection visualization
//

import Foundation
import AVFoundation
import CoreGraphics
import CoreImage
import Vision
import AppKit

/// Creates annotated videos with swing detection overlays
public actor VideoAnnotator {

    public struct AnnotationConfig {
        public var showSkeleton: Bool = true
        public var showEventMarkers: Bool = true
        public var showTimeline: Bool = true
        public var showSwingCount: Bool = true

        public init() {}
    }

    public init() {}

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
        writerInput.transform = preferredTransform  // Preserve video orientation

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

        // Calculate inverse transform for coordinate conversion
        let inverseTransform = preferredTransform.inverted()

        // Process frames
        var frameCount: Int = 0
        var presentationTime = CMTime.zero
        let frameDuration = CMTime(value: 1, timescale: CMTimeScale(frameRate))
        let totalFrames = Int(duration.seconds * Double(frameRate))

        while let sampleBuffer = readerOutput.copyNextSampleBuffer() {
            guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
                continue
            }

            let timestamp = CMTimeGetSeconds(presentationTime)

            // Find pose data for this frame
            let poseData = findNearestPose(at: timestamp, in: engine.filteredPoseData)

            // Create annotated frame
            if let annotatedBuffer = createAnnotatedFrame(
                pixelBuffer: pixelBuffer,
                timestamp: timestamp,
                poseData: poseData,
                events: events,
                config: config,
                videoSize: naturalSize,
                totalDuration: duration.seconds,
                inverseTransform: inverseTransform
            ) {
                // Wait for writer to be ready
                while !writerInput.isReadyForMoreMediaData {
                    try await Task.sleep(nanoseconds: 10_000_000) // 10ms
                }

                writerAdaptor.append(annotatedBuffer, withPresentationTime: presentationTime)
            }

            presentationTime = CMTimeAdd(presentationTime, frameDuration)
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
        totalDuration: Double,
        inverseTransform: CGAffineTransform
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
            drawSkeleton(context: context, pose: pose, videoSize: CGSize(width: width, height: height), isInSwing: isInSwing, transform: inverseTransform)
        }

        // Draw event markers
        if config.showEventMarkers {
            drawEventMarkers(context: context, timestamp: timestamp, events: events, videoSize: CGSize(width: width, height: height), pose: poseData?.detectedPoses.first, transform: inverseTransform)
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

    private func drawSkeleton(context: CGContext, pose: DetectedPose, videoSize: CGSize, isInSwing: Bool, transform: CGAffineTransform) {
        let color = isInSwing ? CGColor(red: 1.0, green: 0.9, blue: 0.0, alpha: 1.0) : CGColor(red: 0.0, green: 1.0, blue: 0.0, alpha: 1.0)
        let lineWidth: CGFloat = isInSwing ? 4.0 : 3.0

        context.setStrokeColor(color)
        context.setLineWidth(lineWidth)
        context.setLineCap(.round)

        // COCO skeleton connections
        let connections: [(VNHumanBodyPoseObservation.JointName, VNHumanBodyPoseObservation.JointName)] = [
            (.neck, .rightShoulder), (.rightShoulder, .rightElbow), (.rightElbow, .rightWrist),
            (.neck, .leftShoulder), (.leftShoulder, .leftElbow), (.leftElbow, .leftWrist),
            (.neck, .root), (.root, .rightHip), (.rightHip, .rightKnee), (.rightKnee, .rightAnkle),
            (.root, .leftHip), (.leftHip, .leftKnee), (.leftKnee, .leftAnkle)
        ]

        for (joint1, joint2) in connections {
            guard let p1 = pose.joints[joint1], let p2 = pose.joints[joint2] else { continue }

            let point1 = convertPoint(p1.position, videoSize: videoSize, transform: transform)
            let point2 = convertPoint(p2.position, videoSize: videoSize, transform: transform)

            context.move(to: point1)
            context.addLine(to: point2)
            context.strokePath()
        }

        // Draw joints
        for (_, joint) in pose.joints {
            let point = convertPoint(joint.position, videoSize: videoSize, transform: transform)
            context.setFillColor(color)
            context.fillEllipse(in: CGRect(x: point.x - 5, y: point.y - 5, width: 10, height: 10))
        }
    }

    private func convertPoint(_ point: CGPoint, videoSize: CGSize, transform: CGAffineTransform) -> CGPoint {
        // Vision coordinates are normalized (0-1) with origin at bottom-left
        // First convert to pixel coordinates
        var pixelPoint = CGPoint(x: point.x * videoSize.width, y: (1 - point.y) * videoSize.height)

        // Apply inverse transform to get back to raw buffer coordinates
        pixelPoint = pixelPoint.applying(transform)

        return pixelPoint
    }

    private func drawEventMarkers(context: CGContext, timestamp: Double, events: [Event], videoSize: CGSize, pose: DetectedPose?, transform: CGAffineTransform) {
        for event in events {
            let timeDiff = abs(timestamp - event.time)
            if timeDiff > 0.5 { continue } // Only show markers for 0.5s

            let alpha = 1.0 - (timeDiff / 0.5)

            // Get wrist position if available
            var markerPosition = CGPoint(x: videoSize.width * 0.5, y: videoSize.height * 0.5)
            if let wrist = pose?.joints[.rightWrist] {
                markerPosition = convertPoint(wrist.position, videoSize: videoSize, transform: transform)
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
        let timelineY: CGFloat = 10
        let timelineX: CGFloat = 50
        let timelineWidth = videoSize.width - 100

        // Background
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0.5))
        context.fill(CGRect(x: timelineX, y: timelineY, width: timelineWidth, height: timelineHeight))

        // Progress bar
        let progress = timestamp / totalDuration
        context.setFillColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.7))
        context.fill(CGRect(x: timelineX, y: timelineY, width: timelineWidth * progress, height: timelineHeight))

        // Event markers
        for event in events {
            let eventX = timelineX + (event.time / totalDuration) * timelineWidth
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
}
