import XCTest
@testable import PisaCore

final class PyannotePowersetTests: XCTestCase {
    func testMarginalProbabilitiesDecodeAllSevenPowersetClasses() {
        // 7 frames, one sharply peaking on each powerset class:
        // 0: empty, 1: {0}, 2: {1}, 3: {2}, 4: {0,1}, 5: {0,2}, 6: {1,2}.
        var logits: [Float] = []
        for cls in 0..<7 {
            for c in 0..<7 {
                logits.append(c == cls ? 12.0 : -12.0)
            }
        }
        let marginals = PyannotePowerset.marginalProbabilities(logits: logits, numFrames: 7, numClasses: 7)
        XCTAssertEqual(marginals.count, 21)

        let expected: [(Float, Float, Float)] = [
            (0, 0, 0),
            (1, 0, 0),
            (0, 1, 0),
            (0, 0, 1),
            (1, 1, 0),
            (1, 0, 1),
            (0, 1, 1)
        ]
        for (frame, exp) in expected.enumerated() {
            XCTAssertEqual(marginals[frame * 3], exp.0, accuracy: 1e-4, "class \(frame) slot 0")
            XCTAssertEqual(marginals[frame * 3 + 1], exp.1, accuracy: 1e-4, "class \(frame) slot 1")
            XCTAssertEqual(marginals[frame * 3 + 2], exp.2, accuracy: 1e-4, "class \(frame) slot 2")
        }

        // Shift-invariant for log-softmax inputs (subtracting any constant per frame).
        let shifted = logits.map { $0 - 50.0 }
        let shiftedMarginals = PyannotePowerset.marginalProbabilities(logits: shifted, numFrames: 7, numClasses: 7)
        for i in marginals.indices {
            XCTAssertEqual(marginals[i], shiftedMarginals[i], accuracy: 1e-5)
        }
    }

    func testPermutationInvariantOverlapStitchingPreservesContinuousSpeakers() {
        let powerset = PyannotePowerset(
            sampleRate: 16_000,
            windowSize: 160_000,
            stepSize: 40_000,
            receptiveFieldSize: 991,
            receptiveFieldShift: 270,
            minDurationOn: 0.5,
            minDurationOff: 0.3
        )
        let totalSamples = 15 * 16_000 // 15s -> starts at 0, 40k, 80k
        let starts = powerset.chunkStarts(totalSamples: totalSamples)
        XCTAssertEqual(starts, [0, 40_000, 80_000])
        let numFrames = 589

        // Speaker A speaks from 1.0s to 12.0s; Speaker B speaks from 5.0s to 14.0s.
        // In chunk 0: A is in slot 0, B is in slot 1.
        // In chunk 1: slots swap (A in slot 1, B in slot 0).
        // In chunk 2: slots rotate again (A in slot 2, B in slot 1).
        func makeChunk(startSample: Int, slotA: Int, slotB: Int) -> [Float] {
            var m = [Float](repeating: 0, count: numFrames * 3)
            for f in 0..<numFrames {
                let t = Double(startSample + f * 270 + 991 / 2) / 16_000.0
                if t >= 1.0 && t < 12.0 { m[f * 3 + slotA] = 0.95 }
                if t >= 5.0 && t < 14.0 { m[f * 3 + slotB] = 0.95 }
            }
            return m
        }

        let chunks = [
            makeChunk(startSample: starts[0], slotA: 0, slotB: 1),
            makeChunk(startSample: starts[1], slotA: 1, slotB: 0),
            makeChunk(startSample: starts[2], slotA: 2, slotB: 1)
        ]
        let turns = powerset.aggregateChunks(
            chunkStarts: starts,
            chunkMarginals: chunks,
            numFramesPerChunk: numFrames,
            totalSamples: totalSamples
        )
        XCTAssertEqual(turns.count, 2, "Continuous speakers must stay merged despite slot permutations: \(turns)")
        let sorted = turns.sorted { $0.range.lowerBound < $1.range.lowerBound }
        XCTAssertEqual(Double(sorted[0].range.lowerBound) / 16_000.0, 1.0, accuracy: 0.1)
        XCTAssertEqual(Double(sorted[0].range.upperBound) / 16_000.0, 12.0, accuracy: 0.1)
        XCTAssertEqual(Double(sorted[1].range.lowerBound) / 16_000.0, 5.0, accuracy: 0.1)
        XCTAssertEqual(Double(sorted[1].range.upperBound) / 16_000.0, 14.0, accuracy: 0.1)
        XCTAssertNotEqual(sorted[0].speaker, sorted[1].speaker)

        // Verify output plugs directly into SpeakerTurnPartition with clean exclusions.
        let partitioned = SpeakerTurnPartition.partition(turns, sampleCount: totalSamples, sampleRate: 16_000)
        XCTAssertEqual(partitioned.count, 3)
        XCTAssertTrue(partitioned.allSatisfy { $0.partitioned })
    }

    func testMinDurationOffBridgingMinDurationOnAndZeroPaddingClipping() {
        let powerset = PyannotePowerset(
            sampleRate: 16_000,
            windowSize: 160_000,
            stepSize: 40_000,
            receptiveFieldSize: 991,
            receptiveFieldShift: 270,
            minDurationOn: 0.5,
            minDurationOff: 0.3
        )
        // Only 4.0 seconds of real audio inside a 10.0s chunk (6.0s zero-padding).
        let totalSamples = 4 * 16_000
        let starts = powerset.chunkStarts(totalSamples: totalSamples)
        XCTAssertEqual(starts, [0])
        let numFrames = 589
        var m = [Float](repeating: 0, count: numFrames * 3)
        for f in 0..<numFrames {
            let t = Double(f * 270 + 991 / 2) / 16_000.0
            // Two bursts separated by 0.18s (< minDurationOff 0.3s) -> should bridge into one turn.
            if (t >= 0.5 && t < 1.5) || (t >= 1.68 && t < 2.6) { m[f * 3 + 0] = 0.9 }
            // Very brief 0.25s blip (< minDurationOn 0.5s) -> should be dropped.
            if t >= 3.0 && t < 3.25 { m[f * 3 + 1] = 0.9 }
            // Hallucinated speech in zero-padding (> 4.0s) -> must be clipped away.
            if t >= 4.5 && t < 8.5 { m[f * 3 + 2] = 0.95 }
        }
        let turns = powerset.aggregateChunks(
            chunkStarts: starts,
            chunkMarginals: [m],
            numFramesPerChunk: numFrames,
            totalSamples: totalSamples
        )
        XCTAssertEqual(turns.count, 1, "Expected 1 bridged turn without brief blip or padding leak: \(turns)")
        XCTAssertEqual(Double(turns[0].range.lowerBound) / 16_000.0, 0.5, accuracy: 0.08)
        XCTAssertEqual(Double(turns[0].range.upperBound) / 16_000.0, 2.6, accuracy: 0.08)
        XCTAssertLessThanOrEqual(turns[0].range.upperBound, totalSamples)
    }
}
