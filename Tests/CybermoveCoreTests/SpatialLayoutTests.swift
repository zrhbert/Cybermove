import Testing
@testable import CybermoveCore

@Suite struct CubeCornerLayoutTests {
    let layout = CubeCornerLayout()

    private func gains(at position: SIMD3<Double>) -> [Double] {
        var gains = Array(repeating: 0.0, count: layout.outputCount)
        layout.gains(at: position, into: &gains)
        return gains
    }

    @Test func aCornerIsSilent() {
        // Every corner lies on three faces, so its loudness is 0.
        for corner in CubeCornerLayout.corners {
            #expect(gains(at: corner).allSatisfy { $0 == 0 })
        }
    }

    @Test func theTopLayerIsAboveTheBottomLayer() {
        // Halfway from the centre towards output 5 (above output 1), most of the
        // signal goes to output 5.
        let halfway = gains(at: SIMD3(-0.5, 0.5, 0.5))
        let loudest = halfway.indices.max { halfway[$0] < halfway[$1] }
        #expect(loudest == 4)
    }

    @Test func theCentreReachesAllOutputsEquallyAtFullLoudness() {
        let centre = gains(at: .zero)
        for gain in centre { #expect(abs(gain - (1.0 / 8).squareRoot()) < 1e-12) }
    }

    @Test func loudnessFollowsTheLengthOfThePositionVector() {
        // Each of these is 0.5 from the origin, so half loudness: power 0.25.
        for position in [SIMD3(0.5, 0, 0), SIMD3(0, -0.5, 0), SIMD3(0, 0, 0.5), SIMD3(0.3, 0.4, 0)] {
            let power = gains(at: position).reduce(0) { $0 + $1 * $1 }
            #expect(abs(power - 0.25) < 1e-12, "at \(position)")
        }
    }

    @Test func aFaceCentreIsSilent() {
        // Distance 1 from the origin along one axis: silent, as is everything beyond.
        #expect(gains(at: SIMD3(0, 1, 0)).allSatisfy { $0 == 0 })
        #expect(gains(at: SIMD3(0.8, 0.8, 0)).allSatisfy { $0 == 0 })
    }

    @Test func constantPowerHoldsAcrossTheCubeAtItsLoudness() {
        for x in stride(from: -1.0, through: 1.0, by: 0.25) {
            for y in stride(from: -1.0, through: 1.0, by: 0.25) {
                for z in stride(from: -1.0, through: 1.0, by: 0.25) {
                    let position = SIMD3(x, y, z)
                    let loudness = max(0, 1 - (x * x + y * y + z * z).squareRoot())
                    let power = gains(at: position).reduce(0) { $0 + $1 * $1 }
                    #expect(abs(power - loudness * loudness) < 1e-12)
                }
            }
        }
    }

    @Test func positionsOutsideTheCubeAreClampedToItsFaces() {
        // The wire value -64 maps just outside the cube (see unitPosition).
        #expect(gains(at: SIMD3(-64.0 / 63, 0, 0)) == gains(at: SIMD3(-1, 0, 0)))
        #expect(gains(at: SIMD3(3, 0, 0)) == gains(at: SIMD3(1, 0, 0)))
    }
}
