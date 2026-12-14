import XCTest
@testable import PisaCore

final class SpeechChunkingTests: XCTestCase {
    func testLongSpeechCutsInsidePauseAndKeepsEverySampleOnce() {
        let rate = 1000
        var samples = [Float](repeating: 0.3, count: 31 * rate)
        samples.replaceSubrange(21_000..<21_400, with: repeatElement(0, count: 400))
        let ranges = SpeechChunking.ranges(in: samples, range: 0..<samples.count, sampleRate: rate)
        XCTAssertEqual(ranges.count, 2)
        XCTAssertTrue((21_050...21_350).contains(ranges[0].upperBound))
        XCTAssertEqual(ranges[0].lowerBound, 0)
        XCTAssertEqual(ranges[0].upperBound, ranges[1].lowerBound)
        XCTAssertEqual(ranges[1].upperBound, 31_000)
        XCTAssertEqual(ranges.reduce(0) { $0 + $1.count }, samples.count)
    }

    func testShortTurnAndSpeakerBoundsArePreserved() {
        let samples = [Float](repeating: 0.1, count: 40_000)
        XCTAssertEqual(SpeechChunking.ranges(in: samples, range: 2_000..<2_300, sampleRate: 1000), [2_000..<2_300])
        let ranges = SpeechChunking.ranges(in: samples, range: 3_000..<34_000, sampleRate: 1000)
        XCTAssertEqual(ranges.first?.lowerBound, 3_000)
        XCTAssertEqual(ranges.last?.upperBound, 34_000)
        XCTAssertTrue(ranges.allSatisfy { $0.count <= 24_000 && !$0.isEmpty })
    }

    func testNearLimitKeepsTheEndOfThePhraseInContext() {
        let samples = [Float](repeating: 0.1, count: 24_100)
        let ranges = SpeechChunking.ranges(in: samples, range: 0..<samples.count, sampleRate: 1000)
        XCTAssertEqual(ranges, [0..<24_100])
    }

    func testLongUnbrokenSpeechHasBoundedContiguousWindows() {
        let samples = [Float](repeating: 0.2, count: 125_000)
        let ranges = SpeechChunking.ranges(in: samples, range: 0..<samples.count, sampleRate: 1000)
        XCTAssertEqual(ranges.first?.lowerBound, 0)
        XCTAssertEqual(ranges.last?.upperBound, samples.count)
        XCTAssertTrue(ranges.allSatisfy { !$0.isEmpty && $0.count <= 24_000 })
        for pair in zip(ranges, ranges.dropFirst()) { XCTAssertEqual(pair.0.upperBound, pair.1.lowerBound) }
    }

    func testRemoteWindowsCutInsideQuietPauseInsteadOfFixedSixtySeconds() {
        let rate = 1000
        var samples = [Float](repeating: 0.25, count: 130 * rate)
        // Put a clear silence gap at 54.0..54.5s and 109.0..109.5s.
        samples.replaceSubrange(54_000..<54_500, with: repeatElement(0, count: 500))
        samples.replaceSubrange(109_000..<109_500, with: repeatElement(0, count: 500))
        let windows = SpeechChunking.remoteWindows(totalSamples: samples.count, sampleRate: rate) { slice in
            Array(samples[slice])
        }
        XCTAssertEqual(windows.count, 3)
        XCTAssertTrue((54_000...54_500).contains(windows[0].upperBound), "Expected cut in first silence pause: \(windows[0])")
        XCTAssertTrue((109_000...109_500).contains(windows[1].upperBound), "Expected cut in second silence pause: \(windows[1])")
        XCTAssertEqual(windows.first?.lowerBound, 0)
        XCTAssertEqual(windows.last?.upperBound, samples.count)
        for pair in zip(windows, windows.dropFirst()) { XCTAssertEqual(pair.0.upperBound, pair.1.lowerBound) }
    }

    func testCoherentTurnGroupsMergeSameSpeakerBriefPausesAndSeparateDistinctSpeakers() {
        let spkA: [Float] = [1, 0, 0, 0]
        let spkB: [Float] = [0, 1, 0, 0]
        let turns: [SpeechChunking.CoherentTurnInput] = [
            .init(start: 0, end: 5, isMic: false, recoveredSpeech: false, speakerEvidenceIsMixed: false, embedding: spkA, embeddingDuration: 5),
            .init(start: 5.5, end: 11, isMic: false, recoveredSpeech: false, speakerEvidenceIsMixed: false, embedding: spkA, embeddingDuration: 5.5),
            .init(start: 11.4, end: 16, isMic: false, recoveredSpeech: false, speakerEvidenceIsMixed: false, embedding: spkB, embeddingDuration: 4.6),
            .init(start: 16.5, end: 21, isMic: false, recoveredSpeech: false, speakerEvidenceIsMixed: false, embedding: spkB, embeddingDuration: 4.5),
            // Gap > 1.2s must not merge even for same speaker.
            .init(start: 23.0, end: 27, isMic: false, recoveredSpeech: false, speakerEvidenceIsMixed: false, embedding: spkB, embeddingDuration: 4.0)
        ]
        let groups = SpeechChunking.coherentTurnGroups(turns)
        XCTAssertEqual(groups, [[0, 1], [2, 3], [4]])
    }

    func testCoherentTurnGroupsSeparateDistinctMicrophoneSpeakersWhenSimilarityRequired() {
        let spkA: [Float] = [1, 0, 0, 0]
        let spkB: [Float] = [0, 1, 0, 0]
        let turns: [SpeechChunking.CoherentTurnInput] = [
            .init(start: 0, end: 5, isMic: true, recoveredSpeech: false, speakerEvidenceIsMixed: false,
                  embedding: spkA, embeddingDuration: 5, requiresSpeakerSimilarity: true),
            .init(start: 5.4, end: 10, isMic: true, recoveredSpeech: false, speakerEvidenceIsMixed: false,
                  embedding: spkA, embeddingDuration: 4.6, requiresSpeakerSimilarity: true),
            .init(start: 10.3, end: 15, isMic: true, recoveredSpeech: false, speakerEvidenceIsMixed: false,
                  embedding: spkB, embeddingDuration: 4.7, requiresSpeakerSimilarity: true),
            .init(start: 15.4, end: 18, isMic: true, recoveredSpeech: false, speakerEvidenceIsMixed: false,
                  embedding: nil, embeddingDuration: nil, requiresSpeakerSimilarity: true)
        ]
        XCTAssertEqual(SpeechChunking.coherentTurnGroups(turns), [[0, 1], [2], [3]])

        // Default mic behavior (`requiresSpeakerSimilarity` omitted) still merges across brief pauses.
        let legacyMicTurns: [SpeechChunking.CoherentTurnInput] = [
            .init(start: 0, end: 5, isMic: true, recoveredSpeech: false, speakerEvidenceIsMixed: false,
                  embedding: spkA, embeddingDuration: 5),
            .init(start: 5.4, end: 10, isMic: true, recoveredSpeech: false, speakerEvidenceIsMixed: false,
                  embedding: spkB, embeddingDuration: 4.6)
        ]
        XCTAssertFalse(legacyMicTurns[0].requiresSpeakerSimilarity)
        XCTAssertEqual(SpeechChunking.coherentTurnGroups(legacyMicTurns), [[0, 1]])
    }

    func testCoherentTurnGroupsAbsorbShortUnembeddedBridgeOnlyForSameSpeaker() {
        let spkA: [Float] = [1, 0, 0, 0]
        let spkANear: [Float] = [0.95, 0.31, 0, 0] // cosine ~ 0.95 >= 0.75
        let spkB: [Float] = [0.35, 0.936, 0, 0]   // cosine ~ 0.35 < 0.75

        // Same speaker across a 0.66s unembedded insert (e.g., short English phrase) merges into one turn.
        let sameSpeakerTurns: [SpeechChunking.CoherentTurnInput] = [
            .init(start: 0.0, end: 8.0, isMic: false, recoveredSpeech: false, speakerEvidenceIsMixed: false,
                  embedding: spkA, embeddingDuration: 8.0),
            .init(start: 8.2, end: 8.86, isMic: false, recoveredSpeech: false, speakerEvidenceIsMixed: false,
                  embedding: nil, embeddingDuration: nil),
            .init(start: 9.1, end: 18.0, isMic: false, recoveredSpeech: false, speakerEvidenceIsMixed: false,
                  embedding: spkANear, embeddingDuration: 8.9)
        ]
        XCTAssertEqual(SpeechChunking.coherentTurnGroups(sameSpeakerTurns), [[0, 1, 2]])

        // Negative control: distinct speakers (similarity = 0.35) do NOT merge across the bridge.
        let distinctSpeakerTurns: [SpeechChunking.CoherentTurnInput] = [
            .init(start: 0.0, end: 8.0, isMic: false, recoveredSpeech: false, speakerEvidenceIsMixed: false,
                  embedding: spkA, embeddingDuration: 8.0),
            .init(start: 8.2, end: 8.86, isMic: false, recoveredSpeech: false, speakerEvidenceIsMixed: false,
                  embedding: nil, embeddingDuration: nil),
            .init(start: 9.1, end: 18.0, isMic: false, recoveredSpeech: false, speakerEvidenceIsMixed: false,
                  embedding: spkB, embeddingDuration: 8.9)
        ]
        XCTAssertEqual(SpeechChunking.coherentTurnGroups(distinctSpeakerTurns), [[0], [1], [2]])
    }

    func testAcousticWindowsPackUpTo27Point5SecondsAndBreakOnLongPauseOrOverlap() {
        let sr = 16_000
        let turns: [SpeechChunking.AcousticWindowTurn] = [
            .init(sampleLower: 0, sampleUpper: 10 * sr, speechStart: 0.0, speechEnd: 9.8),
            .init(sampleLower: 10 * sr, sampleUpper: 20 * sr, speechStart: 10.2, speechEnd: 19.8),
            .init(sampleLower: 20 * sr, sampleUpper: 27 * sr, speechStart: 20.5, speechEnd: 26.8),
            // Would exceed 27.5s -> starts new window.
            .init(sampleLower: 27 * sr, sampleUpper: 32 * sr, speechStart: 27.1, speechEnd: 31.8),
            // Pause 1.5s > 1.2s -> starts new window (prevents cross-language LSTM bleed across long silence).
            .init(sampleLower: 33 * sr + sr / 2, sampleUpper: 40 * sr, speechStart: 33.3, speechEnd: 39.8)
        ]
        let windows = SpeechChunking.acousticWindows(turns)
        XCTAssertEqual(windows, [
            .init(indices: 0..<3, sampleLower: 0, sampleUpper: 27 * sr),
            .init(indices: 3..<4, sampleLower: 27 * sr, sampleUpper: 32 * sr),
            .init(indices: 4..<5, sampleLower: 33 * sr + sr / 2, sampleUpper: 40 * sr)
        ])
    }
}
