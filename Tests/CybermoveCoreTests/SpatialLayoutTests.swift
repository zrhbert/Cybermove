import Testing
@testable import CybermoveCore

@Suite struct CubeCornerLayoutTests {
    let layout = CubeCornerLayout()

    private func gains(at position: SIMD3<Double>) -> [Double] {
        var gains = Array(repeating: 0.0, count: layout.outputCount)
        layout.gains(at: position, into: &gains)
        return gains
    }

    @Test func aCornerGoesEntirelyToItsOutput() {
        // Output 1 is front-left-bottom: x -1, y -1, z +1.
        let first = gains(at: SIMD3(-1, -1, 1))
        #expect(first[0] == 1)
        #expect(first.dropFirst().allSatisfy { $0 == 0 })
    }

    @Test func theTopLayerIsAboveTheBottomLayer() {
        // Output 5 is above output 1.
        let fifth = gains(at: SIMD3(-1, 1, 1))
        #expect(fifth[4] == 1)
        #expect(fifth.enumerated().allSatisfy { $0.offset == 4 || $0.element == 0 })
    }

    @Test func theCentreReachesAllOutputsEqually() {
        let centre = gains(at: .zero)
        for gain in centre { #expect(abs(gain - (1.0 / 8).squareRoot()) < 1e-12) }
    }

    @Test func anEdgeMidpointSplitsBetweenItsTwoCorners() {
        // Midway along the front-bottom edge, between outputs 1 and 4.
        let edge = gains(at: SIMD3(0, -1, 1))
        #expect(abs(edge[0] - 0.5.squareRoot()) < 1e-12)
        #expect(abs(edge[3] - 0.5.squareRoot()) < 1e-12)
        #expect(edge[1] == 0 && edge[2] == 0 && edge[4] == 0)
    }

    @Test func constantPowerHoldsEverywhere() {
        for x in stride(from: -1.0, through: 1.0, by: 0.25) {
            for y in stride(from: -1.0, through: 1.0, by: 0.25) {
                for z in stride(from: -1.0, through: 1.0, by: 0.25) {
                    let power = gains(at: SIMD3(x, y, z)).reduce(0) { $0 + $1 * $1 }
                    #expect(abs(power - 1) < 1e-12)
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
