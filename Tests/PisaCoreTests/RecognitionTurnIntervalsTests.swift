import XCTest
@testable import PisaCore

final class RecognitionTurnIntervalsTests: XCTestCase {
    private typealias Window = (lower: Double, upper: Double)

    private func segment(_ start: Double, _ end: Double, _ label: String = "turn") -> TranscriptSegment {
        var result = TranscriptSegment(start: start, end: end, speaker: label, text: label)
        result.audioFile = "benchmark-remote.caf"
        return result
    }

    private func scanIntersecting(_ segments: [TranscriptSegment], _ window: Window) -> [Int] {
        guard !window.lower.isNaN, !window.upper.isNaN else { return Array(segments.indices) }
        return segments.indices.filter { index in
            let turn = segments[index]
            return turn.start.isNaN || turn.end.isNaN || (turn.start <= window.upper && turn.end >= window.lower)
        }
    }

    private func scanEnding(_ segments: [TranscriptSegment], _ window: Window) -> [Int] {
        guard !window.lower.isNaN, !window.upper.isNaN else { return Array(segments.indices) }
        return segments.indices.filter { index in
            let turn = segments[index]
            return turn.start.isNaN || turn.end.isNaN || (turn.end >= window.lower && turn.end <= window.upper)
        }
    }

    private func scanHasTimedClauseNeighbor(_ target: TranscriptSegment, in segments: [TranscriptSegment]) -> Bool {
        let distance = 15.0
        let isRemote = target.audioFile?.contains("-remote.") == true
        let nearby = segments.contains { neighbor in
            neighbor.id != target.id
                && (neighbor.audioFile == target.audioFile
                    || (isRemote && neighbor.audioFile?.contains("-remote.") == true))
                && neighbor.independentRecognitionLanguage != false
                && max(neighbor.start - target.end, target.start - neighbor.end) <= distance
                && BackchannelLanguage.isRussianContext(neighbor.text)
        }
        guard nearby else { return false }
        return !segments.contains {
            $0.id != target.id && $0.audioFile == target.audioFile
                && $0.start < target.end && target.start < $0.end
        }
    }

    private func assertEquivalent(_ segments: [TranscriptSegment], windows: [Window], file: StaticString = #filePath,
                                  line: UInt = #line) {
        let intervals = RecognitionTurnIntervals(segments)
        for window in windows {
            XCTAssertEqual(intervals.intersecting(window.lower, window.upper), scanIntersecting(segments, window),
                           "intersecting(\(window.lower), \(window.upper))", file: file, line: line)
            XCTAssertEqual(intervals.ending(from: window.lower, through: window.upper), scanEnding(segments, window),
                           "ending(\(window.lower), \(window.upper))", file: file, line: line)
        }
    }

    func testSparseOrdinaryIntervalsMatchThePreviousLinearScan() {
        let segments = [segment(20, 22), segment(0, 1), segment(10, 12), segment(40, 41)]
        let windows: [Window] = [(-5, -2), (-1, 0), (1, 10), (11.5, 20), (22, 40), (41, 50)]
        assertEquivalent(segments, windows: windows)
    }

    func testDenseOverlapsAndExactBoundariesMatchThePreviousLinearScan() {
        let segments = [segment(0, 10), segment(1, 9), segment(2, 8), segment(3, 7),
                        segment(4, 6), segment(5, 5), segment(10, 10)]
        let windows: [Window] = [(0, 10), (4.999, 5), (5, 5), (6, 8), (9.0.nextDown, 10.0), (10.0.nextUp, 12)]
        assertEquivalent(segments, windows: windows)
    }

    func testEqualTimesNestedTurnsAndUnorderedRecordsPreserveInputOrder() {
        let segments = [segment(2, 8, "outer"), segment(4, 6, "inner"), segment(2, 8, "same"),
                        segment(4, 4, "point"), segment(1, 9, "wide"), segment(.nan, 5, "nan-start"),
                        segment(1, .nan, "nan-end")]
        let windows: [Window] = [(2, 8), (4, 4), (5, 7), (.nan, 3), (3, .nan)]
        assertEquivalent(segments, windows: windows)

        let intervals = RecognitionTurnIntervals(segments)
        XCTAssertEqual(intervals.intersecting(4, 6), [0, 1, 2, 3, 4, 5, 6])
        XCTAssertEqual(intervals.ending(from: 4, through: 6), [1, 3, 5, 6])
    }

    func testPreviousSameSpeakerTailMatchesLinearAndIndexedLookup() {
        var first = segment(10, 18, "Сегодня мы разобрали все критические задачи и перенесли запуск новой версии сервиса на следующий четверг.")
        first.embedding = [1, 0, 0]
        let filler = (0..<80).map { index in
            segment(18.1 + Double(index) * 0.1, 18.15 + Double(index) * 0.1, "служебный сегмент")
        }
        var target = segment(20.5, 26, "Поэтому тестирование нужно закончить вовремя.")
        target.embedding = [0.98, 0.1, 0]
        let turns = [first] + filler + [target]
        let intervals = RecognitionTurnIntervals(turns)

        let linear = RecognitionContext.previousSameSpeakerTail(before: target, in: turns, maxGap: 5, maxWords: 8)
        let indexed = RecognitionContext.previousSameSpeakerTail(before: target, in: turns, maxGap: 5,
                                                                 maxWords: 8, intervals: intervals)
        XCTAssertEqual(indexed, linear)
        XCTAssertTrue(indexed?.contains("следующий четверг") == true)
    }

    func testTimedClauseNeighborIndexKeepsPositiveAndNegativeCases() {
        let target = segment(20, 22, "Да.")
        let russianNeighbor = segment(8, 15, "Сегодня мы обсуждаем выпуск новой версии и подготовку следующего релиза.")
        let positiveSegments = [target, russianNeighbor]
        XCTAssertEqual(RecognitionContext(segments: positiveSegments).hasTimedClauseNeighbors(for: target),
                       scanHasTimedClauseNeighbor(target, in: positiveSegments))
        XCTAssertTrue(scanHasTimedClauseNeighbor(target, in: positiveSegments))

        let englishNeighbor = segment(8, 15, "Please send the updated report before Friday.")
        let negativeSegments = [target, englishNeighbor]
        XCTAssertEqual(RecognitionContext(segments: negativeSegments).hasTimedClauseNeighbors(for: target),
                       scanHasTimedClauseNeighbor(target, in: negativeSegments))
        XCTAssertFalse(scanHasTimedClauseNeighbor(target, in: negativeSegments))
    }

    func testSixteenHundredMeetingSizedTurnsMatchAndReportIndexCost() {
        let segments = (0..<1_600).map { index in
            let start = Double(index) * 4.5
            return segment(start, start + 4, "speaker-\(index % 4)")
        }
        let windows = segments.map { turn in
            (lower: (turn.start - 60).nextDown, upper: (turn.end + 60).nextUp)
        }
        let endingWindows = segments.map { turn in
            (lower: (turn.start - 5).nextDown, upper: turn.start + 0.05)
        }

        // Correctness is checked before timing, including exact input order.
        let intervals = RecognitionTurnIntervals(segments)
        let expected = windows.map { scanIntersecting(segments, $0) }
            + endingWindows.map { scanEnding(segments, $0) }
        XCTAssertEqual(windows.map { intervals.intersecting($0.lower, $0.upper) }
            + endingWindows.map { intervals.ending(from: $0.lower, through: $0.upper) }, expected)
        let expectedCandidateCount = expected.reduce(0) { $0 + $1.count }

        // Keep debug XCTest bounded: one warmup, three samples, alternating order.
        // Return complete arrays and compare them after timing so optimized builds
        // must compute real ordered answers rather than discard their work.
        var linearSamples: [Duration] = [], indexedSamples: [Duration] = []
        for iteration in -1..<3 {
            var linearAnswers: [[Int]] = [], indexedAnswers: [[Int]] = []
            var linearDuration = Duration.zero, indexedDuration = Duration.zero
            func runLinear() {
                let began = ContinuousClock.now
                linearAnswers = windows.map { scanIntersecting(segments, $0) }
                    + endingWindows.map { scanEnding(segments, $0) }
                linearDuration = began.duration(to: .now)
            }
            func runIndexed() {
                let began = ContinuousClock.now
                let index = RecognitionTurnIntervals(segments)
                indexedAnswers = windows.map { index.intersecting($0.lower, $0.upper) }
                    + endingWindows.map { index.ending(from: $0.lower, through: $0.upper) }
                indexedDuration = began.duration(to: .now)
            }
            if iteration.isMultiple(of: 2) { runLinear(); runIndexed() }
            else { runIndexed(); runLinear() }
            XCTAssertEqual(linearAnswers, expected)
            XCTAssertEqual(indexedAnswers, expected)
            XCTAssertEqual(indexedAnswers.reduce(0) { $0 + $1.count }, expectedCandidateCount)
            if iteration >= 0 {
                linearSamples.append(linearDuration)
                indexedSamples.append(indexedDuration)
            }
        }
        let linearMedian = linearSamples.sorted()[1]
        let indexedMedian = indexedSamples.sorted()[1]
        print("RecognitionTurnIntervals synthetic 1600 turns / 2h, 3200 queries: 1 warmup, median of 3 samples, alternating order; linear=\(linearMedian), indexedIncludingBuild=\(indexedMedian), candidates=\(expectedCandidateCount); index selection only, not full recognition")
    }
}
