import XCTest
@testable import StrandAnalytics
import WhoopProtocol

final class StrengthSetDetectorTests: XCTestCase {
    private let rate = 100

    /// Gravity on Z; `reps` sinusoidal reps of `period` s and `amp` g on `axis`; then `rest` s of stillness.
    private func burst(reps: Int, period: Double, amp: Double = 0.4, axis: Int = 2, rest: Double) -> [RawImuSample] {
        let r = Double(rate)
        let moving = (0..<Int(Double(reps) * period * r)).map { i -> RawImuSample in
            let w = amp * sin(2 * .pi * Double(i) / (period * r))
            return RawImuSample(ax: axis == 0 ? w : 0, ay: axis == 1 ? w : 0, az: 1 + (axis == 2 ? w : 0), gx: 0, gy: 0, gz: 0)
        }
        let still = [RawImuSample](repeating: RawImuSample(ax: 0, ay: 0, az: 1, gx: 0, gy: 0, gz: 0), count: Int(rest * r))
        return moving + still
    }

    func testCountsRepsAcrossPeriods() {
        for (reps, period) in [(10, 2.0), (12, 1.5), (8, 3.0)] {
            let s = StrengthSetDetector.detect(burst(reps: reps, period: period, rest: 4), sampleRateHz: rate)
            XCTAssertEqual(s.count, 1)
            XCTAssertEqual(s.first?.reps ?? 0, reps, accuracy: 1, "period \(period)")
        }
    }

    func testSplitsSetsByRestAndFindsAxis() {
        let x = burst(reps: 8, period: 2, axis: 0, rest: 15) + burst(reps: 6, period: 2, axis: 0, rest: 3)
        let s = StrengthSetDetector.detect(x, sampleRateHz: rate)
        XCTAssertEqual(s.count, 2)
        XCTAssertEqual(s.first?.dominantAxis, 0)
    }

    func testStillAndStrayMotionGiveNoSet() {
        XCTAssertTrue(StrengthSetDetector.detect(burst(reps: 0, period: 2, rest: 20), sampleRateHz: rate).isEmpty)
        XCTAssertTrue(StrengthSetDetector.detect(burst(reps: 2, period: 2, rest: 10), sampleRateHz: rate).isEmpty)
    }
}
