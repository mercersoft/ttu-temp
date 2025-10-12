//
//  PoseDetectionService.swift
//  TTUStudio
//
//  Created by Philipp Schmid on 10/11/25.
//

import Foundation
import AVFoundation
import Vision
import CoreImage

actor PoseDetectionService {

    /// Process video and extract poses from every Nth frame
    func processPoses(
        from asset: AVAsset,
        frameInterval: Int = 2,
        progressHandler: @escaping @Sendable (Double, String) -> Void
    ) async throws -> [Int: PoseData] {

        var posesByFrame: [Int: PoseData] = [:]

        // Get video track
        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw PoseDetectionError.noVideoTrack
        }

        let duration = try await asset.load(.duration)
        let frameRate = try await videoTrack.load(.nominalFrameRate)
        let totalFrames = Int(duration.seconds * Double(frameRate))

        // Setup asset reader
        let reader = try AVAssetReader(asset: asset)
        let outputSettings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ]

        let output = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: outputSettings)
        reader.add(output)
        reader.startReading()

        var frameNumber = 0
        var processedCount = 0

        progressHandler(0.0, "Starting pose detection...")

        while reader.status == .reading {
            autoreleasepool {
                guard let sampleBuffer = output.copyNextSampleBuffer() else {
                    return
                }

                // Process every Nth frame
                if frameNumber % frameInterval == 0 {
                    let timestamp = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds

                    if let poses = detectPoses(in: sampleBuffer) {
                        posesByFrame[frameNumber] = PoseData(
                            frameNumber: frameNumber,
                            timestamp: timestamp,
                            detectedPoses: poses
                        )
                    }

                    processedCount += 1
                    let progress = Double(frameNumber) / Double(totalFrames)

                    Task {
                        progressHandler(progress, "Processing frame \(processedCount) of \(totalFrames / frameInterval)...")
                    }
                }

                frameNumber += 1
            }
        }

        progressHandler(1.0, "Pose detection complete!")

        if reader.status == .failed {
            throw PoseDetectionError.readerFailed(reader.error)
        }

        return posesByFrame
    }

    /// Detect poses in a single sample buffer
    private func detectPoses(in sampleBuffer: CMSampleBuffer) -> [DetectedPose]? {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            return nil
        }

        let request = VNDetectHumanBodyPoseRequest()
        request.revision = VNDetectHumanBodyPoseRequestRevision1

        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, options: [:])

        do {
            try handler.perform([request])

            guard let observations = request.results else {
                return nil
            }

            // Convert observations to our model
            return observations.compactMap { DetectedPose(from: $0) }

        } catch {
            print("Pose detection error: \(error)")
            return nil
        }
    }
}

enum PoseDetectionError: Error {
    case noVideoTrack
    case readerFailed(Error?)
}
