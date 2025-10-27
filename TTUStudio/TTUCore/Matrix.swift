//
//  Matrix.swift
//  TTUCore
//
//  Basic matrix and vector operations for Kalman filtering
//
//  This file provides lightweight matrix/vector types optimized for the specific
//  dimensions used in 2D Kalman filtering (tracking X,Y positions and velocities).
//
//  State representation: [x, y, vx, vy] - position and velocity in 2D space
//  Measurement: [x, y] - observed position only
//

import Foundation

// MARK: - Matrix Types

/// 2x2 matrix used for:
/// - Measurement covariance (R): Noise in observed position measurements
/// - Innovation covariance (S): Prediction error covariance in measurement space
/// - Computation of Kalman gain via matrix inversion
public struct Matrix2x2 {
    var data: [[Double]]

    public init(_ d: [[Double]]) {
        assert(d.count == 2 && d[0].count == 2 && d[1].count == 2)
        self.data = d
    }

    public static var identity: Matrix2x2 {
        return Matrix2x2([[1, 0], [0, 1]])
    }

    /// Create a diagonal matrix with the same value on the diagonal
    /// Used for uniform noise models (e.g., equal X and Y measurement noise)
    public static func scalar(_ value: Double) -> Matrix2x2 {
        return Matrix2x2([[value, 0], [0, value]])
    }

    /// Compute the inverse of this 2x2 matrix using the analytic formula
    /// Returns nil if the matrix is singular (determinant near zero)
    /// This is used to compute the Kalman gain: K = P*H^T * inv(S)
    public func inverse() -> Matrix2x2? {
        let det = data[0][0] * data[1][1] - data[0][1] * data[1][0]
        guard abs(det) > 1e-10 else { return nil }

        let invDet = 1.0 / det
        return Matrix2x2([
            [data[1][1] * invDet, -data[0][1] * invDet],
            [-data[1][0] * invDet, data[0][0] * invDet]
        ])
    }

    public subscript(row: Int, col: Int) -> Double {
        get { data[row][col] }
        set { data[row][col] = newValue }
    }
}

/// 4x4 matrix for state covariance
public struct Matrix4x4 {
    var data: [[Double]]

    public init(_ d: [[Double]]) {
        assert(d.count == 4 && d.allSatisfy { $0.count == 4 })
        self.data = d
    }

    public static var identity: Matrix4x4 {
        return Matrix4x4([
            [1, 0, 0, 0],
            [0, 1, 0, 0],
            [0, 0, 1, 0],
            [0, 0, 0, 1]
        ])
    }

    public static func zeros() -> Matrix4x4 {
        return Matrix4x4([
            [0, 0, 0, 0],
            [0, 0, 0, 0],
            [0, 0, 0, 0],
            [0, 0, 0, 0]
        ])
    }

    public subscript(row: Int, col: Int) -> Double {
        get { data[row][col] }
        set { data[row][col] = newValue }
    }
}

/// 4x2 matrix for Kalman gain
public struct Matrix4x2 {
    var data: [[Double]]

    public init(_ d: [[Double]]) {
        assert(d.count == 4 && d.allSatisfy { $0.count == 2 })
        self.data = d
    }

    public static func zeros() -> Matrix4x2 {
        return Matrix4x2([
            [0, 0],
            [0, 0],
            [0, 0],
            [0, 0]
        ])
    }

    public subscript(row: Int, col: Int) -> Double {
        get { data[row][col] }
        set { data[row][col] = newValue }
    }
}

/// 2x4 matrix for measurement projection
public struct Matrix2x4 {
    var data: [[Double]]

    public init(_ d: [[Double]]) {
        assert(d.count == 2 && d.allSatisfy { $0.count == 4 })
        self.data = d
    }

    public subscript(row: Int, col: Int) -> Double {
        get { data[row][col] }
    }
}

/// 4D vector for state [x, y, vx, vy]
public struct Vector4 {
    var data: [Double]

    public init(_ d: [Double]) {
        assert(d.count == 4)
        self.data = d
    }

    public init(x: Double, y: Double, vx: Double, vy: Double) {
        self.data = [x, y, vx, vy]
    }

    public var x: Double {
        get { data[0] }
        set { data[0] = newValue }
    }

    public var y: Double {
        get { data[1] }
        set { data[1] = newValue }
    }

    public var vx: Double {
        get { data[2] }
        set { data[2] = newValue }
    }

    public var vy: Double {
        get { data[3] }
        set { data[3] = newValue }
    }

    public subscript(index: Int) -> Double {
        get { data[index] }
        set { data[index] = newValue }
    }

    public static func zeros() -> Vector4 {
        return Vector4([0, 0, 0, 0])
    }
}

/// 2D vector for measurements [x, y]
public struct Vector2 {
    var data: [Double]

    public init(_ d: [Double]) {
        assert(d.count == 2)
        self.data = d
    }

    public init(x: Double, y: Double) {
        self.data = [x, y]
    }

    public var x: Double {
        get { data[0] }
        set { data[0] = newValue }
    }

    public var y: Double {
        get { data[1] }
        set { data[1] = newValue }
    }

    public subscript(index: Int) -> Double {
        get { data[index] }
        set { data[index] = newValue }
    }
}

// MARK: - Matrix Operations

/// Multiply 4x4 matrix by 4D vector
public func * (lhs: Matrix4x4, rhs: Vector4) -> Vector4 {
    var result = [Double](repeating: 0, count: 4)
    for i in 0..<4 {
        for j in 0..<4 {
            result[i] += lhs[i, j] * rhs[j]
        }
    }
    return Vector4(result)
}

/// Multiply 4x4 matrices
public func * (lhs: Matrix4x4, rhs: Matrix4x4) -> Matrix4x4 {
    var result = Matrix4x4.zeros()
    for i in 0..<4 {
        for j in 0..<4 {
            for k in 0..<4 {
                result[i, j] += lhs[i, k] * rhs[k, j]
            }
        }
    }
    return result
}

/// Transpose 4x4 matrix
public func transpose(_ m: Matrix4x4) -> Matrix4x4 {
    var result = Matrix4x4.zeros()
    for i in 0..<4 {
        for j in 0..<4 {
            result[i, j] = m[j, i]
        }
    }
    return result
}

/// Add 4x4 matrices
public func + (lhs: Matrix4x4, rhs: Matrix4x4) -> Matrix4x4 {
    var result = Matrix4x4.zeros()
    for i in 0..<4 {
        for j in 0..<4 {
            result[i, j] = lhs[i, j] + rhs[i, j]
        }
    }
    return result
}

/// Subtract 4x4 matrices
public func - (lhs: Matrix4x4, rhs: Matrix4x4) -> Matrix4x4 {
    var result = Matrix4x4.zeros()
    for i in 0..<4 {
        for j in 0..<4 {
            result[i, j] = lhs[i, j] - rhs[i, j]
        }
    }
    return result
}

/// Add 4D vectors
public func + (lhs: Vector4, rhs: Vector4) -> Vector4 {
    return Vector4([
        lhs[0] + rhs[0],
        lhs[1] + rhs[1],
        lhs[2] + rhs[2],
        lhs[3] + rhs[3]
    ])
}

/// Subtract 4D vectors
public func - (lhs: Vector4, rhs: Vector4) -> Vector4 {
    return Vector4([
        lhs[0] - rhs[0],
        lhs[1] - rhs[1],
        lhs[2] - rhs[2],
        lhs[3] - rhs[3]
    ])
}

/// Multiply 2x4 matrix by 4D vector
public func * (lhs: Matrix2x4, rhs: Vector4) -> Vector2 {
    var result = [Double](repeating: 0, count: 2)
    for i in 0..<2 {
        for j in 0..<4 {
            result[i] += lhs[i, j] * rhs[j]
        }
    }
    return Vector2(result)
}

/// Multiply 2x4 by 4x4 matrix (returns 2x4)
public func * (lhs: Matrix2x4, rhs: Matrix4x4) -> Matrix2x4 {
    var result = [[Double]](repeating: [Double](repeating: 0, count: 4), count: 2)
    for i in 0..<2 {
        for j in 0..<4 {
            for k in 0..<4 {
                result[i][j] += lhs[i, k] * rhs[k, j]
            }
        }
    }
    return Matrix2x4(result)
}

/// Multiply 4x4 by 2x4 transpose (returns 4x2)
public func multiplyByTranspose(_ lhs: Matrix4x4, _ rhs: Matrix2x4) -> Matrix4x2 {
    var result = Matrix4x2.zeros()
    for i in 0..<4 {
        for j in 0..<2 {
            for k in 0..<4 {
                result[i, j] += lhs[i, k] * rhs[j, k]  // rhs transposed
            }
        }
    }
    return result
}

/// Multiply 4x2 by 2x2 (returns 4x2)
public func * (lhs: Matrix4x2, rhs: Matrix2x2) -> Matrix4x2 {
    var result = Matrix4x2.zeros()
    for i in 0..<4 {
        for j in 0..<2 {
            for k in 0..<2 {
                result[i, j] += lhs[i, k] * rhs[k, j]
            }
        }
    }
    return result
}

/// Multiply 4x2 by 2D vector (returns 4D vector)
public func * (lhs: Matrix4x2, rhs: Vector2) -> Vector4 {
    var result = [Double](repeating: 0, count: 4)
    for i in 0..<4 {
        for j in 0..<2 {
            result[i] += lhs[i, j] * rhs[j]
        }
    }
    return Vector4(result)
}

/// Subtract 2D vectors
public func - (lhs: Vector2, rhs: Vector2) -> Vector2 {
    return Vector2([lhs[0] - rhs[0], lhs[1] - rhs[1]])
}

/// Multiply 2x4 by 4x2 (returns 2x2)
public func * (lhs: Matrix2x4, rhs: Matrix4x2) -> Matrix2x2 {
    var result = [[Double]](repeating: [Double](repeating: 0, count: 2), count: 2)
    for i in 0..<2 {
        for j in 0..<2 {
            for k in 0..<4 {
                result[i][j] += lhs[i, k] * rhs[k, j]
            }
        }
    }
    return Matrix2x2(result)
}

/// Add 2x2 matrices
public func + (lhs: Matrix2x2, rhs: Matrix2x2) -> Matrix2x2 {
    return Matrix2x2([
        [lhs[0, 0] + rhs[0, 0], lhs[0, 1] + rhs[0, 1]],
        [lhs[1, 0] + rhs[1, 0], lhs[1, 1] + rhs[1, 1]]
    ])
}

/// Scale 4x4 matrix
public func * (lhs: Double, rhs: Matrix4x4) -> Matrix4x4 {
    var result = Matrix4x4.zeros()
    for i in 0..<4 {
        for j in 0..<4 {
            result[i, j] = lhs * rhs[i, j]
        }
    }
    return result
}

/// Distance between two 2D points
public func distance(_ p1: CGPoint, _ p2: CGPoint) -> Double {
    let dx = p1.x - p2.x
    let dy = p1.y - p2.y
    return sqrt(dx * dx + dy * dy)
}
