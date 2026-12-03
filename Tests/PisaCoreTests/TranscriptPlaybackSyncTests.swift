import XCTest
@testable import PisaCore

final class TranscriptPlaybackSyncTests: XCTestCase {
    func testFindsSegmentsAtBothBoundariesAndLeavesSilenceUnassigned() {
        let first = turn(1, 3)
        let second = turn(4, 6, "Паша")
        let sync = TranscriptPlaybackSync([second, first])

        for time in [1.0, 2, 3] {
            XCTAssertEqual(sync.activeSegmentID(at: time), first.id)
        }
        for time in [4.0, 5, 6] {
            XCTAssertEqual(sync.activeSegmentID(at: time), second.id)
        }
        for time in [0.0, 3.01, 3.99, 6.01, -1, .nan, .infinity] {
            XCTAssertNil(sync.activeSegmentID(at: time))
        }
        XCTAssertEqual(sync.activeSegment(at: 5)?.speaker, "Паша")
        XCTAssertNil(TranscriptPlaybackSync([]).activeSegmentID(at: 0))
    }

    func testPrefersNewestStartDuringOverlapAndReturnsToLongerTurn() {
        let long = turn(0, 12)
        let short = turn(3, 5, "Анна")
        let simultaneous = turn(3, 4, "Борис")
        let next = turn(12, 14)
        let sync = TranscriptPlaybackSync([short, long, simultaneous, next])

        XCTAssertEqual(sync.activeSegmentID(at: 3), simultaneous.id)
        XCTAssertEqual(sync.activeSegmentID(at: 4.5), short.id)
        XCTAssertEqual(sync.activeSegmentID(at: 11), long.id)
        XCTAssertEqual(sync.activeSegmentID(at: 12), next.id)
    }

    func testProjectsSpeakerIntervalsAndOnlySelectedSearchMatches() {
        let first = turn(-2, 2)
        let second = turn(4, 7, "Паша")
        let last = turn(8, 12)
        let outside = turn(11, 13)
        let sync = TranscriptPlaybackSync([last, second, outside, first])
        let projection = sync.projection(duration: 10, matchingIDs: [second.id, outside.id, first.id, UUID()])

        XCTAssertEqual(projection.speakerIntervals.map(\.range), [0...0.2, 0.4...0.7, 0.8...1])
        XCTAssertEqual(projection.speakerIntervals.map(\.isLocalSpeaker), [true, false, true])
        XCTAssertEqual(projection.searchPositions, [0, 0.4])
        XCTAssertTrue(sync.projection(duration: 10, matchingIDs: []).searchPositions.isEmpty)
    }

    func testClipsToAudioWithoutAddingSpeechAtZeroWidth() {
        let before = turn(-2, 0)
        let after = turn(10, 12, "Паша")
        let sync = TranscriptPlaybackSync([before, after])
        let projection = sync.projection(duration: 10, matchingIDs: [before.id, after.id])

        XCTAssertTrue(projection.speakerIntervals.isEmpty)
        XCTAssertEqual(projection.searchPositions, [1])
    }

    func testIgnoresInvalidSegmentsAndDurations() {
        let valid = turn(1, 2)
        let invalid = [turn(1, 1), turn(3, 2), turn(.nan, 2), turn(1, .infinity), turn(-3, -1)]
        let sync = TranscriptPlaybackSync(invalid + [valid])
        let matches = Set((invalid + [valid]).map(\.id))

        XCTAssertEqual(sync.activeSegmentID(at: 1), valid.id)
        XCTAssertNil(sync.activeSegmentID(at: 3))
        XCTAssertEqual(sync.projection(duration: 10, matchingIDs: matches).searchPositions, [0.1])
        for duration in [0.0, -1, .infinity, .nan] {
            let projection = sync.projection(duration: duration, matchingIDs: matches)
            XCTAssertTrue(projection.speakerIntervals.isEmpty)
            XCTAssertTrue(projection.searchPositions.isEmpty)
        }
    }

    private func turn(_ start: Double, _ end: Double, _ speaker: String = "Я") -> TranscriptSegment {
        TranscriptSegment(start: start, end: end, speaker: speaker, text: "")
    }
}
