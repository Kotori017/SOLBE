import XCTest
@testable import SOLBELibrary

final class ScrubResponseTests: XCTestCase {
    /// Moves 300 points at a steady speed and returns how far the knob went.
    private func travel(speed: Double) -> Double {
        var response = ScrubResponse()
        let step = speed / 120
        var total = 0.0
        for event in 0..<Int((300 / step).rounded()) {
            total += Double(response.movement(dx: CGFloat(step), time: Double(event) / 120).width)
        }
        return total
    }

    func testSlowMovementIsFine() {
        XCTAssertLessThan(travel(speed: 60), 4)
        XCTAssertLessThan(travel(speed: 700), 75, "an ordinary movement is still fine")
    }

    func testFasterMovementGoesFurtherOverTheSameDistance() {
        let distances = [60.0, 300, 700, 1500, 3000, 6000].map(travel)
        XCTAssertEqual(distances, distances.sorted())
        XCTAssertGreaterThan(ScrubResponse.gain(speed: 9000), 0.25)
        XCTAssertLessThanOrEqual(ScrubResponse.gain(speed: 1_000_000), 0.3, "never more than 30 % of the hand")
    }

    func testDirectionIsKept() {
        var response = ScrubResponse()
        let moved = response.movement(dx: -3, dy: 4, time: 0)
        XCTAssertLessThan(moved.width, 0)
        XCTAssertEqual(moved.height / moved.width, -4.0 / 3, accuracy: 1e-9)
    }

    func testPauseDoesNotSpeedUpTheNextMovement() {
        var response = ScrubResponse()
        _ = response.movement(dx: 1, time: 0)
        let moved = response.movement(dx: 1, time: 5)
        XCTAssertLessThan(moved.width, 0.3)
    }

    func testEventsWithTheSameTimeStayFinite() {
        var response = ScrubResponse()
        _ = response.movement(dx: 2, time: 1)
        XCTAssertLessThanOrEqual(response.movement(dx: 2, time: 1).width, 2 * CGFloat(ScrubResponse.fastGain))
    }
}
