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

    func testFarAwayPauseDoesNotMoveTheLegacyRecognitionCut() {
        let rate = 1000
        var samples = [Float](repeating: 0.1, count: 40 * rate)
        samples.replaceSubrange(21_600..<21_820, with: repeatElement(0.005, count: 220))
        samples.replaceSubrange(23_390..<23_500, with: repeatElement(0.0003, count: 110))
        let legacy = SpeechChunking.quietBoundary(in: samples, search: 20_000..<24_000, sampleRate: rate)
        let result = SpeechChunking.ranges(in: samples, range: 0..<samples.count, sampleRate: rate)

        XCTAssertTrue((23_390..<23_500).contains(legacy))
        XCTAssertEqual(result.count, 2)
        XCTAssertEqual(result[0].upperBound, legacy)
        XCTAssertEqual(result[0].upperBound, result[1].lowerBound)
    }

    func testHardCutKeepsTheOldPositionInsideAnEarlierWidePause() {
        let rate = 1000
        var samples = [Float](repeating: 0.1, count: 40 * rate)
        samples.replaceSubrange(21_600..<22_160, with: repeatElement(0, count: 560))
        samples.replaceSubrange(23_300..<23_530, with: repeatElement(0.004, count: 230))
        let legacy = SpeechChunking.quietBoundary(in: samples, search: 20_000..<24_000, sampleRate: rate)
        let result = SpeechChunking.ranges(in: samples, range: 0..<samples.count, sampleRate: rate)

        // The old cut sits 50 ms from the right edge, so a symmetric 160 ms
        // test and a preference for the latest pause would both move it.
        XCTAssertEqual(legacy, 22_110)
        XCTAssertEqual(result, [0..<legacy, legacy..<samples.count])
    }

    func testTwoHoursOfContinuousAudioKeepTheExistingBoundariesDespiteAClick() {
        let rate = 1000
        var samples = [Float](repeating: 0.1, count: 2 * 60 * 60 * rate)
        samples[23_200] = 0.9
        let bounds = 50..<(samples.count - 50)
        var legacy: [Range<Int>] = []
        var cursor = bounds.lowerBound
        while bounds.upperBound - cursor > 25 * rate {
            let latest = min(cursor + 24 * rate, bounds.upperBound - rate)
            let earliest = max(cursor + rate, latest - 4 * rate)
            let cut = SpeechChunking.quietBoundary(in: samples, search: earliest..<latest, sampleRate: rate)
            legacy.append(cursor..<cut)
            cursor = cut
        }
        legacy.append(cursor..<bounds.upperBound)
        XCTAssertEqual(SpeechChunking.ranges(in: samples, range: bounds, sampleRate: rate), legacy)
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

    func testRemoteDiarizationRetainsExactCutsWhenLaterPausesAreAvailable() {
        let rate = 1000
        var samples = [Float](repeating: 0.1, count: 130 * rate)
        samples.replaceSubrange(50_000..<50_500, with: repeatElement(0, count: 500))
        samples.replaceSubrange(57_200..<57_560, with: repeatElement(0.004, count: 360))
        samples.replaceSubrange(105_000..<105_500, with: repeatElement(0, count: 500))
        samples.replaceSubrange(108_000..<108_380, with: repeatElement(0.004, count: 380))
        let windows = SpeechChunking.remoteWindows(totalSamples: samples.count, sampleRate: rate) { slice in
            Array(samples[slice])
        }
        XCTAssertEqual(windows, [0..<50_450, 50_450..<105_450, 105_450..<130_000])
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
}
