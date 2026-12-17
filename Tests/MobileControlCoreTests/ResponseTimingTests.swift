import MobileControlKit
import XCTest

@testable import MobileControlCore

final class ResponseTimingTests: XCTestCase {
    private func frame(_ time: Double, _ value: UInt8) -> ResponseTiming.Frame {
        ResponseTiming.Frame(
            time: time,
            signature: FrameSignature(
                pixels: [UInt8](repeating: value, count: FrameSignature.side * FrameSignature.side),
                orientation: .portrait))
    }

    /// A tap at 10.0 on a screen that pushes a page: a noisy frame, the
    /// first change at 10.08, an animation at 60 fps to 10.38, then noise
    /// and a later change that loads content after the screen held still.
    private var push: [ResponseTiming.Frame] {
        var frames = [frame(9.5, 100), frame(10.03, 101)]
        for step in 0...18 { frames.append(frame(10.08 + Double(step) / 60, UInt8(110 + step * 5))) }
        frames += [frame(10.5, 201), frame(11.2, 30)]
        return frames
    }

    /// Fails if the response counts from noise, or settled takes the change
    /// after the quiet time.
    func testResponseAndSettledCountFromTheTouch() throws {
        let measurement = try XCTUnwrap(
            ResponseTiming.measure(push, touch: 10, quiet: 0.3, timeout: 5, at: 12))

        XCTAssertEqual(measurement.response ?? 0, 0.08, accuracy: 1e-9)
        XCTAssertEqual(measurement.settled ?? 0, 0.38, accuracy: 1e-9)
        XCTAssertEqual(measurement.frames, 19)
        XCTAssertEqual(measurement.framesPerSecond ?? 0, 60, accuracy: 1e-6)
    }

    /// Fails if the measurement ends before the screen held still for quiet
    /// seconds, or reads frames captured after now.
    func testTheMeasurementWaitsForTheQuietTime() {
        XCTAssertNil(ResponseTiming.measure(push, touch: 10, quiet: 0.3, timeout: 5, at: 10.6))
        XCTAssertNotNil(ResponseTiming.measure(push, touch: 10, quiet: 0.3, timeout: 5, at: 10.7))
        XCTAssertNil(ResponseTiming.measure(push, touch: 10, quiet: 0.3, timeout: 5, at: 10.2))
    }

    func testAStillScreenHasNoResponseAtTheTimeout() throws {
        let still = [frame(9.9, 100), frame(10.4, 101)]
        XCTAssertNil(ResponseTiming.measure(still, touch: 10, quiet: 0.3, timeout: 5, at: 14.9))

        let measurement = try XCTUnwrap(ResponseTiming.measure(still, touch: 10, quiet: 0.3, timeout: 5, at: 15))
        XCTAssertNil(measurement.response)
        XCTAssertNil(measurement.settled)
        XCTAssertEqual(measurement.frames, 0)
    }

    func testAScreenThatKeepsChangingHasNoSettledTime() throws {
        var spinner = [frame(9.9, 0)]
        for index in 1...60 {
            let value: UInt8 = index % 2 == 0 ? 50 : 150
            spinner.append(frame(10 + Double(index) * 0.1, value))
        }

        let measurement = try XCTUnwrap(ResponseTiming.measure(spinner, touch: 10, quiet: 0.3, timeout: 5, at: 15))
        XCTAssertEqual(measurement.response ?? 0, 0.1, accuracy: 1e-9)
        XCTAssertNil(measurement.settled)
    }

    func testMaximumResponseFailsASlowerOrMissingResponse() {
        let quick = ResponseMeasurement(
            response: 0.2, settled: 0.4, quiet: 0.3, timeout: 5, frames: 10, framesPerSecond: 60)
        XCTAssertNil(quick.failure(maximumResponse: 0.25))
        XCTAssertNotNil(quick.failure(maximumResponse: 0.1))
        let none = ResponseMeasurement(
            response: nil, settled: nil, quiet: 0.3, timeout: 5, frames: 0, framesPerSecond: nil)
        XCTAssertNotNil(none.failure(maximumResponse: 0.25))
    }
}
