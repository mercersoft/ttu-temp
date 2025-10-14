//
//  KalmanFilter.swift
//  TTUCore
//
//  4D Constant Velocity Kalman Filter for pose joint tracking
//

import Foundation
import CoreGraphics

/// Kalman filter for a single joint with 4D state [x, y, vx, vy]
public class KalmanFilter {
    /// State vector: [x, y, vx, vy]
    private var state: Vector4

    /// State covariance matrix (4x4)
    private var covariance: Matrix4x4

    /// Configuration parameters
    private let config: KalmanFilterConfig

    /// Last timestamp processed
    private var lastTimestamp: Double?

    /// Number of consecutive frames without valid measurement
    private var framesMissing: Int = 0

    /// Filter is invalid if too many frames missing or state becomes unstable
    private var isValid: Bool = true

    /// Measurement matrix H = [1 0 0 0; 0 1 0 0] (extracts position from state)
    private let H = Matrix2x4([[1, 0, 0, 0], [0, 1, 0, 0]])

    public init(config: KalmanFilterConfig) {
        self.config = config

        // Initialize state to zero (will be set on first measurement)
        self.state = Vector4.zeros()

        // Initialize covariance with high uncertainty
        self.covariance = Matrix4x4([
            [1.0, 0,   0,   0  ],
            [0,   1.0, 0,   0  ],
            [0,   0,   10.0, 0  ],  // High velocity uncertainty
            [0,   0,   0,   10.0]
        ])
    }

    /// Current position estimate
    public var position: CGPoint {
        return CGPoint(x: state.x, y: state.y)
    }

    /// Current velocity estimate
    public var velocity: CGPoint {
        return CGPoint(x: state.vx, y: state.vy)
    }

    /// Whether this filter has valid state
    public var valid: Bool {
        return isValid
    }

    /// Process a new observation (or nil if joint not detected)
    public func process(observation: DetectedPose.Joint?, timestamp: Double) {
        // Calculate time delta
        let dt: Double
        if let last = lastTimestamp {
            dt = timestamp - last

            // Sanity check: reject backwards time or zero dt
            guard dt > 0 && dt < 1.0 else {  // Max 1 second between frames
                print("Warning: Invalid dt = \(dt), skipping frame")
                return
            }
        } else {
            // First frame: initialize state with measurement if available
            if let obs = observation, obs.confidence >= config.minConfidence {
                state = Vector4(x: obs.position.x, y: obs.position.y, vx: 0, vy: 0)
                lastTimestamp = timestamp
                framesMissing = 0
                isValid = true
            }
            return
        }

        lastTimestamp = timestamp

        // Prediction step (always)
        predict(dt: dt)

        // Update step (only if valid observation)
        if let obs = observation {
            update(observation: obs)
        } else {
            framesMissing += 1

            // Too many missing frames? Mark as invalid
            if framesMissing > config.maxMissingFrames {
                isValid = false
            }
        }
    }

    /// Prediction step: x̂⁻ = F·x̂, P⁻ = F·P·Fᵀ + Q
    private func predict(dt: Double) {
        // State transition matrix F (constant velocity model)
        let F = Matrix4x4([
            [1, 0, dt, 0 ],
            [0, 1, 0,  dt],
            [0, 0, 1,  0 ],
            [0, 0, 0,  1 ]
        ])

        // Predict state
        state = F * state

        // Predict covariance
        let Ft = transpose(F)
        let Q = config.processNoise(dt: dt)
        covariance = F * covariance * Ft + Q
    }

    /// Update step: incorporate measurement
    private func update(observation: DetectedPose.Joint) {
        // Check confidence threshold
        guard observation.confidence >= config.minConfidence else {
            framesMissing += 1
            return
        }

        // Measurement vector
        let z = Vector2(x: observation.position.x, y: observation.position.y)

        // Predicted measurement
        let zPred = H * state

        // Innovation (measurement residual)
        let innovation = z - zPred
        let innovationMagnitude = sqrt(innovation.x * innovation.x + innovation.y * innovation.y)

        // Outlier rejection
        guard innovationMagnitude < config.maxInnovationDistance else {
            print("Warning: Outlier rejected, innovation = \(innovationMagnitude)")
            framesMissing += 1
            return
        }

        // Measurement noise (confidence-weighted)
        let R = config.measurementNoise(confidence: observation.confidence)

        // Innovation covariance: S = H·P⁻·Hᵀ + R
        let PHt = multiplyByTranspose(covariance, H)  // 4x2
        let S = H * PHt + R  // 2x2

        // Kalman gain: K = P⁻·Hᵀ·S⁻¹
        guard let Sinv = S.inverse() else {
            print("Warning: Singular innovation covariance, skipping update")
            return
        }
        let K = PHt * Sinv  // 4x2

        // Update state: x̂ = x̂⁻ + K·(z - H·x̂⁻)
        state = state + K * innovation

        // Update covariance: P = (I - K·H)·P⁻
        // Using Joseph form for numerical stability: P = (I-KH)P(I-KH)ᵀ + KRKᵀ
        let KH = K * H  // 4x2 * 2x4 = 4x4
        let IminusKH = Matrix4x4.identity - KH
        let IminusKH_t = transpose(IminusKH)

        let term1 = IminusKH * covariance * IminusKH_t

        // KRKᵀ term (small correction)
        let KR = Matrix4x2([
            [K[0, 0] * R[0, 0], K[0, 1] * R[1, 1]],
            [K[1, 0] * R[0, 0], K[1, 1] * R[1, 1]],
            [K[2, 0] * R[0, 0], K[2, 1] * R[1, 1]],
            [K[3, 0] * R[0, 0], K[3, 1] * R[1, 1]]
        ])

        let term2 = multiplyKRKt(KR, K)

        covariance = term1 + term2

        // Measurement accepted
        framesMissing = 0
        isValid = true
    }

    /// Helper to compute K·R·Kᵀ
    private func multiplyKRKt(_ KR: Matrix4x2, _ K: Matrix4x2) -> Matrix4x4 {
        var result = Matrix4x4.zeros()
        for i in 0..<4 {
            for j in 0..<4 {
                for k in 0..<2 {
                    result[i, j] += KR[i, k] * K[j, k]
                }
            }
        }
        return result
    }

    /// Reset the filter (e.g., after long gap or when reinitializing)
    public func reset() {
        state = Vector4.zeros()
        covariance = Matrix4x4([
            [1.0, 0,   0,   0  ],
            [0,   1.0, 0,   0  ],
            [0,   0,   10.0, 0  ],
            [0,   0,   0,   10.0]
        ])
        lastTimestamp = nil
        framesMissing = 0
        isValid = false
    }
}

/// Multiply 4x2 by 2x4 (returns 4x4) - needed for K·H operation
private func * (lhs: Matrix4x2, rhs: Matrix2x4) -> Matrix4x4 {
    var result = Matrix4x4.zeros()
    for i in 0..<4 {
        for j in 0..<4 {
            for k in 0..<2 {
                result[i, j] += lhs[i, k] * rhs[k, j]
            }
        }
    }
    return result
}
