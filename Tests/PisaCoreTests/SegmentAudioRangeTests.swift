import XCTest
@testable import PisaCore

final class SegmentAudioRangePaddingTests: XCTestCase {
    func testPaddedTurnBoundsAtFreeEdgesAndOffsets() {
        let before = SegmentAudioRange.paddedTurnBounds(start: 1, end: 2, offset: 0,
            previousTurnEnd: nil, nextTurnStart: nil)
        XCTAssertEqual(before?.start ?? -1, 0.75, accuracy: 0.0001)
        XCTAssertEqual(before?.end ?? -1, 2.25, accuracy: 0.0001)
        let shifted = SegmentAudioRange.paddedTurnBounds(start: 3, end: 4, offset: 1,
            previousTurnEnd: nil, nextTurnStart: nil)
        XCTAssertEqual(shifted?.start ?? -1, 1.75, accuracy: 0.0001)
        XCTAssertEqual(shifted?.end ?? -1, 3.25, accuracy: 0.0001)
        let negativeOffset = SegmentAudioRange.paddedTurnBounds(start: 3, end: 4, offset: -1,
            previousTurnEnd: nil, nextTurnStart: nil)
        XCTAssertEqual(negativeOffset?.start ?? -1, 3.75, accuracy: 0.0001)
        XCTAssertEqual(negativeOffset?.end ?? -1, 5.25, accuracy: 0.0001)
        let clippedAtStart = SegmentAudioRange.paddedTurnBounds(start: 0.1, end: 1, offset: 0,
            previousTurnEnd: nil, nextTurnStart: nil)
        XCTAssertEqual(clippedAtStart?.start ?? -1, 0, accuracy: 0.0001)
    }

    func testPaddingRespectsTightNeighborTurns() {
        let bounds = SegmentAudioRange.paddedTurnBounds(start: 1, end: 2, offset: 0,
            previousTurnEnd: 0.9, nextTurnStart: 2.08)
        XCTAssertEqual(bounds?.start ?? -1, 0.95, accuracy: 0.0001)
        XCTAssertEqual(bounds?.end ?? -1, 2.04, accuracy: 0.0001)
    }

    func testLongTurnKeepsSpeechAndStaysWithinThirtySeconds() {
        let bounds = SegmentAudioRange.paddedTurnBounds(start: 1, end: 30.9, offset: 0,
            previousTurnEnd: nil, nextTurnStart: nil, maxDuration: 30)
        XCTAssertEqual(bounds?.start ?? -1, 0.95, accuracy: 0.0001)
        XCTAssertEqual(bounds?.end ?? -1, 30.95, accuracy: 0.0001)
        XCTAssertLessThanOrEqual(bounds?.duration ?? .infinity, 30)
        XCTAssertNil(SegmentAudioRange.paddedTurnBounds(start: 1, end: 31.5, offset: 0,
            previousTurnEnd: nil, nextTurnStart: nil))
    }
}
