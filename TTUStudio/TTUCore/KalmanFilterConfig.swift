//
//  KalmanFilterConfig.swift
//  TTUCore
//
//  Configuration parameters for Kalman filtering of pose joints.
//
//  KALMAN FILTER BASICS:
//  Kalman filter tracks position and velocity: state = [x, y, vx, vy]
//  - Prediction: Estimate next position based on current velocity
//  - Update: Correct estimate using new measurement
//  - Trade-off: Process noise (Q) vs measurement noise (R)
//
//  KEY PARAMETERS:
//  - measurementNoise (R): How much to trust observations
//      * Low R = trust measurements, follow closely (responsive but jittery)
//      * High R = distrust measurements, smooth more (stable but laggy)
//
//  - velocityProcessNoise (Q): Expected velocity change between frames
//      * Low Q = assume constant velocity (smooth but can't track acceleration)
//      * High Q = allow velocity changes (can track acceleration but less smooth)
//
//  - smoothingStrength: Global multiplier (0-1) that scales Q
//      * 0.4 = recommended with VNSequenceRequestHandler (more responsive)
//      * 0.5 = original default
//      * Lower = more responsive but less smooth
//
//  JOINT-SPECIFIC TUNING:
//  - Wrists: High Q (fast-moving, critical for swing detection)
//  - Torso: Low Q (slow-moving, should be stable)
//  - Each joint has custom R, Q, confidence thresholds
//
//  OUTLIER REJECTION:
//  - maxInnovationDistance: Reject measurements too far from prediction
//  - Prevents sudden jumps from detection errors
//  - Wrists allow larger jumps (0.20) than torso (0.10)
//

import Foundation
import Vision

/// Configuration for a single joint's Kalman filter
/// Each joint type (wrist, elbow, etc.) has custom parameters for optimal tracking
public struct KalmanFilterConfig {
    /// Measurement noise variance (R)
    public var measurementNoise: Double

    /// Velocity process noise (Q_velocity)
    public var velocityProcessNoise: Double

    /// Minimum confidence threshold (reject measurements below this)
    public var minConfidence: Float

    /// Maximum innovation distance (reject outliers beyond this)
    public var maxInnovationDistance: Double

    /// Maximum number of consecutive missing frames before reset
    public var maxMissingFrames: Int

    public init(
        measurementNoise: Double,
        velocityProcessNoise: Double,
        minConfidence: Float,
        maxInnovationDistance: Double,
        maxMissingFrames: Int
    ) {
        self.measurementNoise = measurementNoise
        self.velocityProcessNoise = velocityProcessNoise
        self.minConfidence = minConfidence
        self.maxInnovationDistance = maxInnovationDistance
        self.maxMissingFrames = maxMissingFrames
    }

    /// Get joint-specific configuration with default parameters
    public static func forJoint(_ joint: VNHumanBodyPoseObservation.JointName) -> KalmanFilterConfig {
        switch joint {
        case .leftWrist, .rightWrist:
            // Fast, dynamic, critical for stroke analysis
            return KalmanFilterConfig(
                measurementNoise: 0.0001,           // σ = 0.01 (1% of frame)
                velocityProcessNoise: 0.02,         // Responsive to fast motion
                minConfidence: 0.4,
                maxInnovationDistance: 0.20,        // Allow larger jumps
                maxMissingFrames: 5                 // Need frequent updates
            )

        case .leftElbow, .rightElbow, .leftShoulder, .rightShoulder:
            // Moderate speed, structural joints
            return KalmanFilterConfig(
                measurementNoise: 0.00005,          // σ = 0.007
                velocityProcessNoise: 0.01,
                minConfidence: 0.3,
                maxInnovationDistance: 0.15,
                maxMissingFrames: 8
            )

        case .nose, .neck, .root:
            // Stable, slow-moving
            return KalmanFilterConfig(
                measurementNoise: 0.00002,          // σ = 0.0045
                velocityProcessNoise: 0.002,
                minConfidence: 0.3,
                maxInnovationDistance: 0.10,        // Should be stable
                maxMissingFrames: 15                // Can tolerate gaps
            )

        default:
            // Legs, hips (moderate)
            return KalmanFilterConfig(
                measurementNoise: 0.00005,
                velocityProcessNoise: 0.005,
                minConfidence: 0.3,
                maxInnovationDistance: 0.15,
                maxMissingFrames: 10
            )
        }
    }

    /// Compute process noise matrix Q(dt) using continuous white noise acceleration model
    public func processNoise(dt: Double) -> Matrix4x4 {
        let dt2 = dt * dt
        let dt3 = dt2 * dt
        let dt4 = dt3 * dt

        let Q_v = velocityProcessNoise
        let Q_x = Q_v * dt2 / 4.0
        let Q_xv = Q_v * dt3 / 2.0

        return Matrix4x4([
            [Q_x,  0,    Q_xv, 0   ],
            [0,    Q_x,  0,    Q_xv],
            [Q_xv, 0,    Q_v,  0   ],
            [0,    Q_xv, 0,    Q_v ]
        ])
    }

    /// Compute measurement noise matrix R weighted by confidence
    public func measurementNoise(confidence: Float?) -> Matrix2x2 {
        var R = measurementNoise

        // Weight by confidence: high confidence → low noise → trust measurement
        if let conf = confidence, conf > 0 {
            R = measurementNoise / Double(conf)
        }

        return Matrix2x2.scalar(R)
    }
}

/// Global filter settings that can be adjusted by user
@Observable
public class FilterSettings {
    /// Master smoothing strength (0 = no filtering, 1 = maximum smoothing)
    /// EXPERIMENT: With VNSequenceRequestHandler providing temporal coherence,
    /// you may get better results with lower values (0.3-0.4) for more responsive tracking
    public var smoothingStrength: Double = 0.5

    /// Enable/disable Kalman filtering
    public var filteringEnabled: Bool = true

    public init() {}

    /// Apply smoothing strength multiplier to velocity process noise
    /// Lower Q_velocity → more smoothing
    public func adjustedConfig(base: KalmanFilterConfig) -> KalmanFilterConfig {
        var adjusted = base

        if !filteringEnabled {
            // Disable filtering by setting very high process noise (follow measurements exactly)
            adjusted.velocityProcessNoise = 1000.0
            return adjusted
        }

        // Scale Q_velocity based on smoothing strength
        // strength = 0.0 → multiplier = 10.0 (very responsive, light filtering)
        // strength = 0.5 → multiplier = 1.0 (default)
        // strength = 1.0 → multiplier = 0.1 (very smooth, heavy filtering)
        let multiplier = pow(10.0, 1.0 - 2.0 * smoothingStrength)
        adjusted.velocityProcessNoise = base.velocityProcessNoise * multiplier

        return adjusted
    }
}
