import Foundation
import XCTest
@testable import PisaCore

final class AudioClipNormalizationTests: XCTestCase {
    func testSilenceShortBuffersAndNonFiniteOnlyBuffersAreUnchanged() {
        XCTAssertEqual(AudioClipNormalization.normalizeForRecognition([]), [])
        let silence = [Float](repeating: 0, count: 16_000)
        XCTAssertEqual(AudioClipNormalization.normalizeForRecognition(silence), silence)
        for amplitude in [0.0001, 0.002] {
            let lowSignal = syllable(count: 3520, amplitude: amplitude)
            XCTAssertEqual(AudioClipNormalization.normalizeForRecognition(lowSignal), lowSignal)
        }

        let short = Array(repeating: Float(0.015), count: 639)
        XCTAssertEqual(AudioClipNormalization.normalizeForRecognition(short), short)
        XCTAssertEqual(AudioClipNormalization.normalizeForRecognition(short, sampleRate: 0), short)

        let invalidValues: [Float] = [0, -Float.zero, .nan, .infinity, -.infinity]
        let invalid = Array(repeating: invalidValues, count: 128).flatMap { $0 }
        XCTAssertEqual(AudioClipNormalization.normalizeForRecognition(invalid).map(\.bitPattern), invalid.map(\.bitPattern))
    }

    func testStationaryWhiteAndPinkNoiseKeepUnityGain() {
        var state: UInt64 = 4
        func noiseSample() -> Float {
            state = state &* 6364136223846793005 &+ 1
            return Float(Int64(bitPattern: state) >> 40) / Float(1 << 23)
        }

        let white = (0..<40_000).map { _ in noiseSample() * 0.02 }
        // The short pink-noise crop has weaker edge windows by chance but
        // no attack or release within those windows.
        var bands = (0..<10).map { _ in noiseSample() }
        let pink = (0..<40_000).map { index -> Float in
            for band in bands.indices where index.isMultiple(of: 1 << (band + 1)) {
                bands[band] = noiseSample()
            }
            return (bands.reduce(0, +) + noiseSample()) * 0.004
        }
        let shortPink = Array(pink.prefix(3520))
        XCTAssertGreaterThan(Double(peak(shortPink)) / rms(shortPink), 2.6)
        for stationary in [white, pink, Array(white.prefix(3520)), shortPink] {
            XCTAssertEqual(AudioClipNormalization.normalizeForRecognition(stationary), stationary)
        }
    }

    func testNormalSpeechReturnsTheOriginalSamplesBitForBit() {
        let samples = phrase(amplitude: 0.44)
        XCTAssertEqual(rms(samples), 0.12, accuracy: 0.01)
        let output = AudioClipNormalization.normalizeForRecognition(samples)
        XCTAssertEqual(output.map(\.bitPattern), samples.map(\.bitPattern))
        samples.withUnsafeBufferPointer { input in
            output.withUnsafeBufferPointer { result in
                XCTAssertEqual(result.baseAddress, input.baseAddress)
            }
        }
    }

    func testQuietDenseShortWordAndPhraseWithPausesAreAmplified() {
        let short = syllable(count: 3520, amplitude: 0.047)
        let long = phrase(amplitude: 0.054)
        for samples in [short, long] {
            XCTAssertEqual(rms(samples), 0.015, accuracy: 0.002)
            let output = AudioClipNormalization.normalizeForRecognition(samples)
            XCTAssertEqual(output.count, samples.count)
            XCTAssertGreaterThan(rms(output), 0.065)
            XCTAssertLessThan(rms(output), 0.085)
            XCTAssertLessThanOrEqual(rms(output), rms(samples) * 5 + 1e-6)
            let windowLevels = stride(from: 0, to: output.count, by: 320).map { start in
                rms(Array(output[start..<(start + 320)]))
            }.sorted()
            let activeRMS = windowLevels[Int(Double(windowLevels.count - 1) * 0.85)]
            XCTAssertEqual(activeRMS, 0.11, accuracy: 0.005)
            XCTAssertLessThanOrEqual(peak(output), 0.96)
        }
    }

    func testNonDefaultSampleRateAndPartialWindow() {
        let samples = syllable(count: 1768, amplitude: 0.055, sampleRate: 8_000)
        let output = AudioClipNormalization.normalizeForRecognition(samples, sampleRate: 8_000)
        XCTAssertEqual(output.count, samples.count)
        XCTAssertGreaterThan(rms(output), 0.07)
        XCTAssertLessThanOrEqual(peak(output), 0.96)
    }

    func testBackgroundNoiseCapsGain() {
        let samples = phrase(amplitude: 0.054).enumerated().map { index, sample in
            sample + (index.isMultiple(of: 2) ? Float(0.004) : -Float(0.004))
        }
        let output = AudioClipNormalization.normalizeForRecognition(samples)
        XCTAssertEqual(rms(output), rms(samples) * 3, accuracy: 1e-6)
        XCTAssertEqual(peak(Array(output.prefix(800))), 0.012, accuracy: 1e-7)
    }

    func testIsolatedClickDoesNotTriggerGainAndSpeechPeaksAreSoftLimited() {
        for count in [640, 3520, 40_000] {
            var click = [Float](repeating: 0, count: count)
            click[count / 2] = 0.95
            XCTAssertEqual(AudioClipNormalization.normalizeForRecognition(click), click)
        }

        var samples = phrase(amplitude: 0.054)
        samples[1000] = 0.91
        samples[1001] = -0.91
        let output = AudioClipNormalization.normalizeForRecognition(samples)
        XCTAssertGreaterThan(output[1000], 0.85)
        XCTAssertEqual(output[1000], -output[1001])
        XCTAssertLessThanOrEqual(peak(output), 0.96)
        XCTAssertGreaterThan(rms(Array(output[2000..<6000])), rms(Array(samples[2000..<6000])) * 4)
    }

    private func phrase(amplitude: Double) -> [Float] {
        var samples = [Float](repeating: 0, count: 40_000)
        for (start, count, level) in [(800, 6400, 1.0), (8800, 8320, 0.85), (20800, 5440, 0.92), (29600, 8480, 1.05)] {
            let word = syllable(count: count, amplitude: amplitude * level)
            samples.replaceSubrange(start..<(start + count), with: word)
        }
        return samples
    }

    private func syllable(count: Int, amplitude: Double, sampleRate: Int = 16_000) -> [Float] {
        (0..<count).map { index in
            let progress = Double(index) / Double(count - 1)
            let envelope = pow(sin(.pi * progress), 1.5)
            let phase = 2 * Double.pi * (130 + 25 * progress) * Double(index) / Double(sampleRate)
            let harmonics = 0.65 * sin(phase) + 0.25 * sin(3 * phase) + 0.1 * sin(5 * phase)
            return Float(amplitude * envelope * harmonics)
        }
    }

    private func rms(_ samples: [Float]) -> Double {
        let power = samples.reduce(0.0) { $0 + Double($1) * Double($1) }
        return (power / Double(samples.count)).squareRoot()
    }

    private func peak(_ samples: [Float]) -> Float {
        samples.reduce(0) { max($0, abs($1)) }
    }
}
