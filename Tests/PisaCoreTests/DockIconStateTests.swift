import XCTest
@testable import PisaCore

final class DockIconStateTests: XCTestCase {
    func testResolvePrioritizesRecordingOverTranscribing() {
        let resolved = DockIconState.resolve(isRecording: true, isTranscribing: true, progress: 0.5)
        XCTAssertEqual(resolved, .recording)
        XCTAssertEqual(resolved.renderKey, .recording)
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
}
