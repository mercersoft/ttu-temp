//
//  VideoPlayerViewModel.swift
//  TTUStudio
//
//  Created by Philipp Schmid on 10/11/25.
//

import SwiftUI
import AVFoundation
import Combine

@MainActor
@Observable
class VideoPlayerViewModel {
    var player: AVPlayer?
    var currentTime: Double = 0.0
    var duration: Double = 0.0
    var isPlaying: Bool = false
    var playbackRate: Float = 1.0

    private var timeObserver: Any?
    private var cancellables = Set<AnyCancellable>()

    init() {}

    func loadVideo(url: URL) {
        let asset = AVURLAsset(url: url)
        let playerItem = AVPlayerItem(asset: asset)
        player = AVPlayer(playerItem: playerItem)

        // Observe duration
        Task {
            do {
                let duration = try await asset.load(.duration)
                self.duration = duration.seconds
            } catch {
                print("Error loading duration: \(error)")
            }
        }

        // Observe playback time
        let interval = CMTime(seconds: 0.016, preferredTimescale: 600) // ~60fps
        timeObserver = player?.addPeriodicTimeObserver(forInterval: interval, queue: .main) { @MainActor [weak self] time in
            self?.currentTime = time.seconds
        }

        // Observe playback state
        NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)
            .sink { @MainActor [weak self] _ in
                self?.isPlaying = false
            }
            .store(in: &cancellables)
    }

    func togglePlayPause() {
        guard let player = player else { return }

        if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            player.play()
            player.rate = playbackRate
            isPlaying = true
        }
    }

    func seek(to time: Double) {
        let cmTime = CMTime(seconds: time, preferredTimescale: 600)
        player?.seek(to: cmTime, toleranceBefore: .zero, toleranceAfter: .zero)
        currentTime = time
    }

    func stepForward() {
        guard let player = player else { return }
        player.pause()
        isPlaying = false

        // Step forward by one frame (assuming 30fps, adjust as needed)
        let frameTime = 1.0 / 30.0
        let newTime = min(currentTime + frameTime, duration)
        seek(to: newTime)
    }

    func stepBackward() {
        guard let player = player else { return }
        player.pause()
        isPlaying = false

        // Step backward by one frame
        let frameTime = 1.0 / 30.0
        let newTime = max(currentTime - frameTime, 0)
        seek(to: newTime)
    }

    func setPlaybackRate(_ rate: Float) {
        playbackRate = rate
        if isPlaying {
            player?.rate = rate
        }
    }

    func cleanup() {
        if let observer = timeObserver {
            player?.removeTimeObserver(observer)
            timeObserver = nil
        }
        player = nil
    }
}
