import Darwin
import XCTest
@testable import PisaCore

final class TranscriptionPerformanceTests: XCTestCase {
    @MainActor
    func testSwitchingTurboChangesSchedulingForTheSameTranscription() async throws {
        let performance = TranscriptionPerformance()
        let worker = Worker()
        let priorities = try await Task(executorPreference: performance, priority: .utility) { @MainActor in
            try await worker.prioritiesAfterSwitching(performance)
        }.value
        XCTAssertEqual(priorities, [QOS_CLASS_UTILITY, QOS_CLASS_USER_INITIATED, QOS_CLASS_UTILITY])
    }

    func testTurboPacesSoftlyAtSeriousHeatAndStronglyAtCriticalHeat() {
        XCTAssertEqual(TranscriptionPerformance.Mode.normal.pause(after: 5, thermal: .serious), .seconds(1))
        XCTAssertEqual(TranscriptionPerformance.Mode.turbo.pause(after: 5, thermal: .nominal), .zero)
        XCTAssertEqual(TranscriptionPerformance.Mode.turbo.pause(after: 5, thermal: .fair), .zero)
        XCTAssertEqual(TranscriptionPerformance.Mode.turbo.pause(after: 5, thermal: .serious), .seconds(0.6))
        XCTAssertEqual(TranscriptionPerformance.Mode.turbo.pause(after: 10, thermal: .serious), .seconds(0.8))
        XCTAssertEqual(TranscriptionPerformance.Mode.turbo.pause(after: 5, thermal: .critical), .seconds(1))
        XCTAssertEqual(TranscriptionPerformance.Mode.turbo.computeQoS, .default)
        XCTAssertEqual(TranscriptionPerformance.Mode.normal.computeQoS, .utility)
        XCTAssertEqual(TranscriptionPerformance.Mode.quiet.computeQoS, .utility)
    }

    func testBatchRecognitionWorkerCountRespectsPerformanceMode() {
        typealias Mode = TranscriptionPerformance.Mode
        for (processors, turbo, normal) in [(1, 1, 1), (4, 1, 1), (7, 1, 1), (8, 2, 2), (10, 3, 2), (12, 3, 2)] {
            XCTAssertEqual(Mode.turbo.batchAcousticWorkerCount(activeProcessors: processors), turbo)
            XCTAssertEqual(Mode.normal.batchAcousticWorkerCount(activeProcessors: processors), normal)
            XCTAssertEqual(Mode.quiet.batchAcousticWorkerCount(activeProcessors: processors), 1)
        }
    }

    func testBatchEmbeddingWorkerCountKeepsQuietSerialAndUsesTwoWorkersOnEightCores() {
        typealias Mode = TranscriptionPerformance.Mode
        for mode in [Mode.normal, .turbo] {
            XCTAssertEqual(mode.batchEmbeddingWorkerCount(activeProcessors: 4), 1)
            XCTAssertEqual(mode.batchEmbeddingWorkerCount(activeProcessors: 7), 1)
            XCTAssertEqual(mode.batchEmbeddingWorkerCount(activeProcessors: 8), 2)
            XCTAssertEqual(mode.batchEmbeddingWorkerCount(activeProcessors: 16), 2)
        }
        XCTAssertEqual(Mode.quiet.batchEmbeddingWorkerCount(activeProcessors: 16), 1)
    }

    func testBatchLimitsKeepSmallCheckpointedTracksInSingleRanges() {
        typealias Limits = TranscriptionPerformance.RecognitionBatchLimits
        let short = Limits(checkpointed: true, totalRanges: 4)
        XCTAssertEqual([short.maxRanges, short.softJobs, short.hardJobs], [1, 8, 16])
        for limits in [Limits(checkpointed: false, totalRanges: 4), Limits(checkpointed: true, totalRanges: 5)] {
            XCTAssertEqual([limits.maxRanges, limits.softJobs, limits.hardJobs], [12, 32, 44])
        }
    }

    func testLongestFirstWindowsRetainOriginalIndicesForOrderedResults() {
        let windows = [0..<15, 15..<75, 75..<95, 95..<155, 155..<160]
        XCTAssertEqual(TranscriptionPerformance.longestFirstIndices(in: windows, size: \.count), [1, 3, 2, 0, 4])
        XCTAssertEqual(TranscriptionPerformance.longestFirstIndices(in: [Range<Int>](), size: \.count), [])
    }

    func testBatchKeepsWholeRangesAndStopsAtEachLimit() {
        let limits = TranscriptionPerformance.RecognitionBatchLimits(checkpointed: true, totalRanges: 20)
        func groupEnds(_ counts: [Int]) -> [Int] {
            var ends: [Int] = []
            var start = 0
            while start < counts.count {
                start = limits.endIndex(from: start, to: counts.count) { counts[$0] }
                ends.append(start)
            }
            return ends
        }
        XCTAssertEqual(groupEnds([16, 16, 1]), [2, 3])
        XCTAssertEqual(groupEnds([16, 29, 1, 50, 4]), [1, 3, 4, 5])
        XCTAssertEqual(groupEnds(Array(repeating: 0, count: 15) + [50, 4]), [12, 16, 17])
    }

    private actor Worker {
        func prioritiesAfterSwitching(_ performance: TranscriptionPerformance) async throws -> [qos_class_t] {
            let initial = qos_class_self()
            performance.mode = .turbo
            try await performance.pace(after: .now)
            let accelerated = qos_class_self()
            performance.mode = .normal
            try await performance.pace(after: .now)
            return [initial, accelerated, qos_class_self()]
        }
    }
}
