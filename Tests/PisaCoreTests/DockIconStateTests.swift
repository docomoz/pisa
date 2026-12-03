import XCTest
@testable import PisaCore

final class DockIconStateTests: XCTestCase {
    func testResolvePrioritizesRecordingOverTranscribing() {
        let resolved = DockIconState.resolve(isRecording: true, isTranscribing: true, progress: 0.5)
        XCTAssertEqual(resolved, .recording)
        XCTAssertEqual(resolved.renderKey, .recording(pulseFrame: nil))
    }

    func testResolveTransitionsToTranscribingAndBackToIdle() {
        let transcribing = DockIconState.resolve(isRecording: false, isTranscribing: true, progress: 0.42)
        XCTAssertEqual(transcribing, .transcribing(progress: 0.42))

        let idle = DockIconState.resolve(isRecording: false, isTranscribing: false, progress: 0.5)
        XCTAssertEqual(idle, .idle)
        XCTAssertEqual(idle.renderKey, .idle)
    }

    func testResolveSanitizesProgressValues() {
        XCTAssertEqual(DockIconState.resolve(isRecording: false, isTranscribing: true, progress: nil),
                       .transcribing(progress: nil))
        XCTAssertEqual(DockIconState.resolve(isRecording: false, isTranscribing: true, progress: -0.5),
                       .transcribing(progress: 0.0))
        XCTAssertEqual(DockIconState.resolve(isRecording: false, isTranscribing: true, progress: 0.0),
                       .transcribing(progress: 0.0))
        XCTAssertEqual(DockIconState.resolve(isRecording: false, isTranscribing: true, progress: 0.5),
                       .transcribing(progress: 0.5))
        XCTAssertEqual(DockIconState.resolve(isRecording: false, isTranscribing: true, progress: 1.5),
                       .transcribing(progress: 1.0))
        XCTAssertEqual(DockIconState.resolve(isRecording: false, isTranscribing: true, progress: .nan),
                       .transcribing(progress: nil))
        XCTAssertEqual(DockIconState.resolve(isRecording: false, isTranscribing: true, progress: .infinity),
                       .transcribing(progress: nil))
        XCTAssertEqual(DockIconState.resolve(isRecording: false, isTranscribing: true, progress: -.infinity),
                       .transcribing(progress: nil))
    }

    func testFillFractionAndStepMapping() {
        XCTAssertEqual(DockIconState.fillFraction(for: nil), 0.12, accuracy: 1e-9)
        XCTAssertEqual(DockIconState.fillFraction(for: .nan), 0.12, accuracy: 1e-9)
        XCTAssertEqual(DockIconState.fillFraction(for: .infinity), 0.12, accuracy: 1e-9)
        XCTAssertEqual(DockIconState.fillFraction(for: 0.0), 0.08, accuracy: 1e-9)
        XCTAssertEqual(DockIconState.fillFraction(for: -0.5), 0.08, accuracy: 1e-9)
        XCTAssertEqual(DockIconState.fillFraction(for: 0.5), 0.5, accuracy: 1e-9)
        XCTAssertEqual(DockIconState.fillFraction(for: 1.0), 1.0, accuracy: 1e-9)
        XCTAssertEqual(DockIconState.fillFraction(for: 1.5), 1.0, accuracy: 1e-9)

        XCTAssertEqual(DockIconState.fillFraction(forStep: 6), 0.12, accuracy: 1e-9)
        XCTAssertEqual(DockIconState.fillFraction(forStep: 4), 0.08, accuracy: 1e-9)
        XCTAssertEqual(DockIconState.fillFraction(forStep: 50), 1.0, accuracy: 1e-9)
        XCTAssertEqual(DockIconState.fillFraction(forStep: 0), 0.08, accuracy: 1e-9)
        XCTAssertEqual(DockIconState.fillFraction(forStep: 99), 1.0, accuracy: 1e-9)
    }

    func testRenderKeyQuantizesInTwoPercentSteps() {
        XCTAssertEqual(DockIconState.transcribing(progress: nil).renderKey, .transcribing(step: 6))
        XCTAssertEqual(DockIconState.transcribing(progress: 0.0).renderKey, .transcribing(step: 4))
        XCTAssertEqual(DockIconState.transcribing(progress: 1.0).renderKey, .transcribing(step: 50))

        // Close values within the same 2% bucket produce the exact same renderKey.
        let half = DockIconState.transcribing(progress: 0.5).renderKey
        let halfSlightlyUp = DockIconState.transcribing(progress: 0.502).renderKey
        XCTAssertEqual(half, .transcribing(step: 25))
        XCTAssertEqual(half, halfSlightlyUp)

        // Crossing a 2% boundary advances the renderKey.
        let nextStep = DockIconState.transcribing(progress: 0.52).renderKey
        XCTAssertEqual(nextStep, .transcribing(step: 26))
        XCTAssertNotEqual(half, nextStep)
    }

    func testRecordingPulseTimingConstants() {
        XCTAssertEqual(DockIconRecordingPulse.cycleDuration, 3.6, accuracy: 1e-9)
        XCTAssertEqual(DockIconRecordingPulse.activeSteps, 18)
        XCTAssertEqual(DockIconRecordingPulse.totalSteps, 25)
        XCTAssertEqual(DockIconRecordingPulse.stepInterval, 0.144, accuracy: 1e-9)
    }

    func testRecordingPulseFrameIndex() {
        for tick in 0..<18 {
            XCTAssertEqual(DockIconRecordingPulse.frameIndex(forTick: tick), tick)
        }
        for tick in 18..<25 {
            XCTAssertNil(DockIconRecordingPulse.frameIndex(forTick: tick))
        }
        XCTAssertEqual(DockIconRecordingPulse.frameIndex(forTick: 25), 0)
        XCTAssertEqual(DockIconRecordingPulse.frameIndex(forTick: 42), 17)
        XCTAssertNil(DockIconRecordingPulse.frameIndex(forTick: 43))
        XCTAssertEqual(DockIconRecordingPulse.frameIndex(forTick: 50), 0)

        XCTAssertNil(DockIconRecordingPulse.frameIndex(forTick: -1))
        XCTAssertNil(DockIconRecordingPulse.frameIndex(forTick: -7))
        XCTAssertEqual(DockIconRecordingPulse.frameIndex(forTick: -8), 17)
        XCTAssertEqual(DockIconRecordingPulse.frameIndex(forTick: -25), 0)
        XCTAssertNil(DockIconRecordingPulse.frameIndex(forTick: -26))
    }

    func testRecordingPulseRingStyle() {
        XCTAssertNil(DockIconRecordingPulse.ringStyle(forFrame: -1))
        XCTAssertNil(DockIconRecordingPulse.ringStyle(forFrame: 18))
        XCTAssertNil(DockIconRecordingPulse.ringStyle(forFrame: 25))

        let first = DockIconRecordingPulse.ringStyle(forFrame: 0)
        XCTAssertNotNil(first)
        XCTAssertEqual(first?.radius ?? -1, 54.0, accuracy: 1e-9)
        XCTAssertEqual(first?.alpha ?? -1, 0.48, accuracy: 1e-9)

        var previousRadius = 0.0
        var previousAlpha = 1.0
        for frame in 0..<DockIconRecordingPulse.activeSteps {
            guard let style = DockIconRecordingPulse.ringStyle(forFrame: frame) else {
                return XCTFail("Expected ring style for frame \(frame)")
            }
            XCTAssertGreaterThanOrEqual(style.radius, 54.0)
            XCTAssertLessThan(style.radius, 116.0)
            XCTAssertGreaterThan(style.radius, previousRadius)
            XCTAssertLessThan(style.alpha, previousAlpha)
            XCTAssertGreaterThan(style.alpha, 0.0)
            previousRadius = style.radius
            previousAlpha = style.alpha
        }
    }
}
