/// Where the outputs of an assignment model sit in the cube, and how a
/// position in the cube spreads one input over them. Each model is one
/// `SpatialLayout`, so models with other arrangements can be added beside it.
public protocol SpatialLayout: Sendable {
    /// Number of output channels.
    var outputCount: Int { get }

    /// Writes one gain per output for a signal at `position` (see
    /// `SignalState.unitPosition`). `gains` must hold `outputCount` values.
    func gains(at position: SIMD3<Double>, into gains: inout [Double])
}

/// Eight outputs, one per corner of the cube. Numbering as seen from above
/// the cube, with +z towards the viewer: 1 is the front-left corner of the
/// bottom face, 2 to 4 follow clockwise, and 5 to 8 are the same corners on the
/// top face, so 5 is above 1.
public struct CubeCornerLayout: SpatialLayout {
    /// The signs of x, y and z at each output's corner, in output order.
    static let corners: [SIMD3<Double>] = [
        SIMD3(-1, -1, 1), SIMD3(-1, -1, -1), SIMD3(1, -1, -1), SIMD3(1, -1, 1),
        SIMD3(-1, 1, 1), SIMD3(-1, 1, -1), SIMD3(1, 1, -1), SIMD3(1, 1, 1),
    ]

    public var outputCount: Int { Self.corners.count }

    public init() {}

    /// Trilinear weights: each corner gets the product of how close the
    /// position is to it along the three axes. The weights add up to 1, and the
    /// square roots give constant power across the cube. That power is then
    /// scaled by the loudness: 1 at the origin, falling linearly with the
    /// distance from the origin (the length of the position vector), and 0 at
    /// distance 1 and beyond, so the face centres and the corners are silent.
    /// Positions outside the cube are clamped to its faces first.
    public func gains(at position: SIMD3<Double>, into gains: inout [Double]) {
        let p = pointwiseMin(pointwiseMax(position, SIMD3(repeating: -1)), SIMD3(repeating: 1))
        let u = (p + 1) / 2
        let loudness = max(0, 1 - (p * p).sum().squareRoot())
        for (output, corner) in Self.corners.enumerated() {
            let x = corner.x > 0 ? u.x : 1 - u.x
            let y = corner.y > 0 ? u.y : 1 - u.y
            let z = corner.z > 0 ? u.z : 1 - u.z
            gains[output] = (x * y * z).squareRoot() * loudness
        }
    }
}
