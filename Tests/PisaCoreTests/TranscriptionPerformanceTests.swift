import Darwin
import XCTest
@testable import PisaCore

final class TranscriptionPerformanceTests: XCTestCase {
    @MainActor
    func testSwitchingTurboChangesSchedulingForTheSameTranscription() async throws {
        let performance = TranscriptionPerformance(memoryPolicy: SystemMemoryPolicy(physicalMemoryBytes: 16 * 1024 * 1024 * 1024))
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
        for (processors, turbo, normal) in [(1, 1, 1), (4, 1, 1), (7, 1, 1), (8, 3, 3), (10, 3, 3), (12, 3, 3)] {
            XCTAssertEqual(Mode.turbo.batchAcousticWorkerCount(activeProcessors: processors, isConstrainedMemory: false), turbo)
            XCTAssertEqual(Mode.normal.batchAcousticWorkerCount(activeProcessors: processors, isConstrainedMemory: false), normal)
            XCTAssertEqual(Mode.quiet.batchAcousticWorkerCount(activeProcessors: processors, isConstrainedMemory: false), 1)
        }
    }

    func testBatchEmbeddingWorkerCountKeepsQuietSerialAndUsesThreeWorkersOnEightCores() {
        typealias Mode = TranscriptionPerformance.Mode
        for mode in [Mode.normal, .turbo] {
            XCTAssertEqual(mode.batchEmbeddingWorkerCount(activeProcessors: 4, isConstrainedMemory: false), 1)
            XCTAssertEqual(mode.batchEmbeddingWorkerCount(activeProcessors: 7, isConstrainedMemory: false), 1)
            XCTAssertEqual(mode.batchEmbeddingWorkerCount(activeProcessors: 8, isConstrainedMemory: false), 3)
            XCTAssertEqual(mode.batchEmbeddingWorkerCount(activeProcessors: 16, isConstrainedMemory: false), 3)
        }
        XCTAssertEqual(Mode.quiet.batchEmbeddingWorkerCount(activeProcessors: 8, isConstrainedMemory: false), 1)
        XCTAssertEqual(Mode.quiet.batchEmbeddingWorkerCount(activeProcessors: 16, isConstrainedMemory: false), 1)
    }

    func testSystemMemoryPolicyDifferentiatesEightGigabyteAndLargerMacs() {
        let constrained = SystemMemoryPolicy(physicalMemoryBytes: 8 * 1024 * 1024 * 1024)
        XCTAssertTrue(constrained.isConstrained)
        XCTAssertFalse(constrained.allowsBackgroundTranscription)
        XCTAssertFalse(constrained.allowsTurboTranscription)
        XCTAssertFalse(constrained.defaultBackgroundTranscription)
        XCTAssertFalse(constrained.keepPrimaryModelResidentInLive)
        XCTAssertTrue(constrained.prefersSequentialBatchModels)
        XCTAssertEqual(constrained.mlxSessionCacheLimitBytes, 16 * 1024 * 1024)
        XCTAssertEqual(constrained.mlxPrimaryCacheLimitBytes, 16 * 1024 * 1024)
        XCTAssertEqual(constrained.mlxVerifierCacheLimitBytes, 8 * 1024 * 1024)
        XCTAssertEqual(constrained.mlxTitleCacheLimitBytes, 16 * 1024 * 1024)
        XCTAssertEqual(constrained.verificationCacheClipLimit, 1)
        XCTAssertEqual(constrained.verificationCacheSampleBudget, 24 * 16_000)

        for memoryBytes: UInt64 in [14 * 1024 * 1024 * 1024, 16 * 1024 * 1024 * 1024] {
            let policy = SystemMemoryPolicy(physicalMemoryBytes: memoryBytes)
            XCTAssertFalse(policy.isConstrained)
            XCTAssertTrue(policy.allowsBackgroundTranscription)
            XCTAssertTrue(policy.allowsTurboTranscription)
            XCTAssertTrue(policy.defaultBackgroundTranscription)
            XCTAssertTrue(policy.keepPrimaryModelResidentInLive)
            XCTAssertFalse(policy.prefersSequentialBatchModels)
            XCTAssertEqual(policy.mlxSessionCacheLimitBytes, 256 * 1024 * 1024)
            XCTAssertEqual(policy.mlxPrimaryCacheLimitBytes, 64 * 1024 * 1024)
            XCTAssertEqual(policy.mlxVerifierCacheLimitBytes, 256 * 1024 * 1024)
            XCTAssertEqual(policy.mlxTitleCacheLimitBytes, 128 * 1024 * 1024)
            XCTAssertEqual(policy.verificationCacheClipLimit, 4)
            XCTAssertEqual(policy.verificationCacheSampleBudget, 48 * 16_000)
        }
    }

    func testBatchWorkersStaySingleUnderConstrainedMemoryEvenOnManyCores() {
        typealias Mode = TranscriptionPerformance.Mode
        for mode in [Mode.quiet, .normal, .turbo] {
            for processors in [1, 4, 8, 10, 16] {
                XCTAssertEqual(mode.batchAcousticWorkerCount(activeProcessors: processors, isConstrainedMemory: true), 1)
                XCTAssertEqual(mode.batchEmbeddingWorkerCount(activeProcessors: processors, isConstrainedMemory: true), 1)
            }
        }
        XCTAssertEqual(Mode.turbo.batchAcousticWorkerCount(activeProcessors: 8, isConstrainedMemory: false), 3)
        XCTAssertEqual(Mode.turbo.batchAcousticWorkerCount(activeProcessors: 10, isConstrainedMemory: false), 3)
        XCTAssertEqual(Mode.normal.batchAcousticWorkerCount(activeProcessors: 8, isConstrainedMemory: false), 3)
        XCTAssertEqual(Mode.turbo.batchEmbeddingWorkerCount(activeProcessors: 8, isConstrainedMemory: false), 3)
        XCTAssertEqual(Mode.normal.batchEmbeddingWorkerCount(activeProcessors: 8, isConstrainedMemory: false), 3)
    }

    func testPreferencesBackgroundTranscriptionFollowsMemoryPolicyUntilOverridden() {
        let constrained = SystemMemoryPolicy(physicalMemoryBytes: 8 * 1024 * 1024 * 1024)
        let standard14 = SystemMemoryPolicy(physicalMemoryBytes: 14 * 1024 * 1024 * 1024)
        let standard16 = SystemMemoryPolicy(physicalMemoryBytes: 16 * 1024 * 1024 * 1024)

        var preferences = Preferences()
        XCTAssertNil(preferences.backgroundTranscription)
        XCTAssertFalse(preferences.usesBackgroundTranscription(memoryPolicy: constrained))
        XCTAssertTrue(preferences.usesBackgroundTranscription(memoryPolicy: standard14))
        XCTAssertTrue(preferences.usesBackgroundTranscription(memoryPolicy: standard16))

        preferences.backgroundTranscription = true
        XCTAssertFalse(preferences.usesBackgroundTranscription(memoryPolicy: constrained))
        XCTAssertTrue(preferences.usesBackgroundTranscription(memoryPolicy: standard14))
        XCTAssertTrue(preferences.usesBackgroundTranscription(memoryPolicy: standard16))

        preferences.backgroundTranscription = false
        XCTAssertFalse(preferences.usesBackgroundTranscription(memoryPolicy: constrained))
        XCTAssertFalse(preferences.usesBackgroundTranscription(memoryPolicy: standard16))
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

    @MainActor
    func testConstrainedMemoryClampsTurboAndUsesBackgroundQoS() async throws {
        typealias Mode = TranscriptionPerformance.Mode
        let constrained8GB = SystemMemoryPolicy(physicalMemoryBytes: 8 * 1024 * 1024 * 1024)
        let standard16GB = SystemMemoryPolicy(physicalMemoryBytes: 16 * 1024 * 1024 * 1024)

        XCTAssertEqual(Mode.quiet.effective(for: constrained8GB), .quiet)
        XCTAssertEqual(Mode.normal.effective(for: constrained8GB), .normal)
        XCTAssertEqual(Mode.turbo.effective(for: constrained8GB), .normal)
        XCTAssertEqual(Mode.turbo.effective(for: standard16GB), .turbo)

        let performance = TranscriptionPerformance(mode: .turbo, memoryPolicy: constrained8GB)
        XCTAssertTrue(performance.isConstrainedMemory)
        XCTAssertEqual(performance.mode, .normal)
        performance.mode = .turbo
        XCTAssertEqual(performance.mode, .normal)
        performance.mode = .quiet
        XCTAssertEqual(performance.mode, .quiet)

        for mode in [Mode.quiet, .normal, .turbo] {
            XCTAssertEqual(mode.computeQoS(isConstrainedMemory: true), .background)
            XCTAssertEqual(mode.executorQoS(isConstrainedMemory: true), .background)
            XCTAssertEqual(mode.taskPriority(isConstrainedMemory: true), .background)
            XCTAssertEqual(mode.batchEmbeddingThreadCount(activeProcessors: 8, isConstrainedMemory: true), 2)
            XCTAssertEqual(mode.batchEmbeddingThreadCount(activeProcessors: 16, isConstrainedMemory: true), 2)
        }

        XCTAssertEqual(Mode.turbo.computeQoS(isConstrainedMemory: false), .default)
        XCTAssertEqual(Mode.turbo.executorQoS(isConstrainedMemory: false), .userInitiated)
        XCTAssertEqual(Mode.turbo.taskPriority(isConstrainedMemory: false), .userInitiated)
        XCTAssertEqual(Mode.normal.batchEmbeddingThreadCount(activeProcessors: 4, isConstrainedMemory: false), 2)
        XCTAssertEqual(Mode.normal.batchEmbeddingThreadCount(activeProcessors: 8, isConstrainedMemory: false), 4)
        XCTAssertEqual(Mode.quiet.batchEmbeddingThreadCount(activeProcessors: 16, isConstrainedMemory: false), 2)

        let worker = Worker()
        let qos = try await Task(executorPreference: performance, priority: .background) { @MainActor in
            await worker.currentQoS()
        }.value
        XCTAssertEqual(qos, QOS_CLASS_BACKGROUND)
    }

    func testConstrainedMemoryPacesAtFairHeatAndMemoryPressure() {
        typealias Mode = TranscriptionPerformance.Mode

        XCTAssertFalse(Mode.normal.pausesForHeat(.nominal, isConstrainedMemory: true))
        XCTAssertTrue(Mode.normal.pausesForHeat(.fair, isConstrainedMemory: true))
        XCTAssertTrue(Mode.normal.pausesForHeat(.serious, isConstrainedMemory: true))
        XCTAssertTrue(Mode.normal.pausesForHeat(.critical, isConstrainedMemory: true))
        XCTAssertFalse(Mode.normal.pausesForHeat(.fair, isConstrainedMemory: false))

        XCTAssertEqual(Mode.normal.pause(after: 1.0, thermal: .nominal, isConstrainedMemory: true), .seconds(0.15))
        XCTAssertEqual(Mode.normal.pause(after: 1.0, thermal: .fair, isConstrainedMemory: true), .seconds(0.25))
        XCTAssertEqual(Mode.normal.pause(after: 1.0, thermal: .serious, isConstrainedMemory: true), .seconds(0.45))
        XCTAssertEqual(Mode.normal.pause(after: 1.0, thermal: .nominal, memoryPressure: .warning, isConstrainedMemory: true), .milliseconds(400))
        XCTAssertEqual(Mode.normal.pause(after: 1.0, thermal: .fair, memoryPressure: .critical, isConstrainedMemory: true), .seconds(1.5))

        XCTAssertEqual(Mode.normal.clipPause(after: 1.0, thermal: .nominal, isConstrainedMemory: true), .seconds(0.12))
        XCTAssertEqual(Mode.normal.clipPause(after: 1.0, thermal: .fair, isConstrainedMemory: true), .seconds(0.2))
        XCTAssertEqual(Mode.normal.clipPause(after: 1.0, thermal: .serious, isConstrainedMemory: true), .seconds(0.35))
        XCTAssertEqual(Mode.normal.clipPause(after: 1.0, thermal: .nominal, memoryPressure: .warning, isConstrainedMemory: true), .milliseconds(350))
        XCTAssertEqual(Mode.normal.clipPause(after: 1.0, thermal: .serious, memoryPressure: .critical, isConstrainedMemory: true), .seconds(1.2))

        XCTAssertEqual(Mode.normal.clipPause(after: 5.0, thermal: .nominal, memoryPressure: .normal, isConstrainedMemory: false), .zero)
        XCTAssertEqual(Mode.turbo.clipPause(after: 5.0, thermal: .nominal, memoryPressure: .normal, isConstrainedMemory: false), .zero)
        XCTAssertEqual(Mode.turbo.clipPause(after: 5.0, thermal: .fair, memoryPressure: .normal, isConstrainedMemory: false), .zero)
        XCTAssertEqual(Mode.normal.clipPause(after: 5.0, thermal: .nominal, memoryPressure: .warning, isConstrainedMemory: false), .milliseconds(350))
        XCTAssertEqual(Mode.turbo.pause(after: 5.0, thermal: .nominal, memoryPressure: .critical, isConstrainedMemory: false), .seconds(1.5))
    }

    func testConstrainedMemoryBatchLimitsAndVerificationCache() {
        typealias Limits = TranscriptionPerformance.RecognitionBatchLimits
        let short = Limits(checkpointed: true, totalRanges: 4, isConstrainedMemory: true)
        XCTAssertEqual([short.maxRanges, short.softJobs, short.hardJobs], [1, 8, 12])
        for limits in [
            Limits(checkpointed: false, totalRanges: 10, isConstrainedMemory: true),
            Limits(checkpointed: true, totalRanges: 5, isConstrainedMemory: true),
        ] {
            XCTAssertEqual([limits.maxRanges, limits.softJobs, limits.hardJobs], [4, 8, 12])
        }

        let constrained8GB = SystemMemoryPolicy(physicalMemoryBytes: 8 * 1024 * 1024 * 1024)
        let cache = RecognitionDecodeCache<Int, String>.batchVerification(memoryPolicy: constrained8GB)
        let clip1 = [Float](repeating: 0.1, count: 16_000)
        let clip2 = [Float](repeating: 0.2, count: 16_000)
        var prepareCount = 0
        var generateCount = 0

        let first = cache.value(
            samples: clip1,
            context: "ctx",
            language: "ru",
            maxTokens: 32,
            prepare: { prepareCount += 1; return 1 },
            generate: { _ in generateCount += 1; return "out1" },
            completedTokens: { _ in 4 }
        )
        let second = cache.value(
            samples: clip2,
            context: "ctx",
            language: "ru",
            maxTokens: 32,
            prepare: { prepareCount += 1; return 2 },
            generate: { _ in generateCount += 1; return "out2" },
            completedTokens: { _ in 4 }
        )
        let replayed = cache.value(
            samples: clip1,
            context: "ctx",
            language: "ru",
            maxTokens: 32,
            prepare: { prepareCount += 1; return 3 },
            generate: { _ in generateCount += 1; return "unexpected" },
            completedTokens: { _ in 4 }
        )

        XCTAssertEqual(first, "out1")
        XCTAssertEqual(second, "out2")
        XCTAssertEqual(replayed, "out1")
        XCTAssertEqual(prepareCount, 2)
        XCTAssertEqual(generateCount, 2)
        XCTAssertEqual(cache.hitCount, 1)
    }

    func testBatchVerificationCacheRetainsLongTurnsAcrossCropsAndPrompts() {
        let standard16GB = SystemMemoryPolicy(physicalMemoryBytes: 16 * 1024 * 1024 * 1024)
        let standardCache = RecognitionDecodeCache<Int, String>.batchVerification(memoryPolicy: standard16GB)
        let fullTurn20s = [Float](repeating: 0.1, count: 20 * 16_000)
        let focusCrop5s = [Float](repeating: 0.2, count: 5 * 16_000)
        var standardPrepareCount = 0
        var standardGenerateCount = 0

        let turnFirst = standardCache.value(
            samples: fullTurn20s,
            context: "first",
            language: "ru",
            maxTokens: 64,
            prepare: { standardPrepareCount += 1; return standardPrepareCount },
            generate: { input in standardGenerateCount += 1; return "turn-\(input)-1" },
            completedTokens: { _ in 8 }
        )
        let cropResult = standardCache.value(
            samples: focusCrop5s,
            context: "crop",
            language: "ru",
            maxTokens: 64,
            prepare: { standardPrepareCount += 1; return standardPrepareCount },
            generate: { input in standardGenerateCount += 1; return "crop-\(input)" },
            completedTokens: { _ in 4 }
        )
        let turnSecond = standardCache.value(
            samples: fullTurn20s,
            context: "second",
            language: "ru",
            maxTokens: 64,
            prepare: { standardPrepareCount += 1; return standardPrepareCount },
            generate: { input in standardGenerateCount += 1; return "turn-\(input)-2" },
            completedTokens: { _ in 8 }
        )

        XCTAssertEqual(turnFirst, "turn-1-1")
        XCTAssertEqual(cropResult, "crop-2")
        XCTAssertEqual(turnSecond, "turn-1-2")
        XCTAssertEqual(standardPrepareCount, 2)
        XCTAssertEqual(standardGenerateCount, 3)

        let constrained8GB = SystemMemoryPolicy(physicalMemoryBytes: 8 * 1024 * 1024 * 1024)
        let constrainedCache = RecognitionDecodeCache<Int, String>.batchVerification(memoryPolicy: constrained8GB)
        let turn18s = [Float](repeating: 0.3, count: 18 * 16_000)
        var constrainedPrepareCount = 0
        var constrainedGenerateCount = 0

        let constrainedFirst = constrainedCache.value(
            samples: turn18s,
            context: "first",
            language: "ru",
            maxTokens: 64,
            prepare: { constrainedPrepareCount += 1; return constrainedPrepareCount },
            generate: { input in constrainedGenerateCount += 1; return "c-\(input)-1" },
            completedTokens: { _ in 6 }
        )
        let constrainedSecond = constrainedCache.value(
            samples: turn18s,
            context: "second",
            language: "ru",
            maxTokens: 64,
            prepare: { constrainedPrepareCount += 1; return constrainedPrepareCount },
            generate: { input in constrainedGenerateCount += 1; return "c-\(input)-2" },
            completedTokens: { _ in 6 }
        )

        XCTAssertEqual(constrainedFirst, "c-1-1")
        XCTAssertEqual(constrainedSecond, "c-1-2")
        XCTAssertEqual(constrainedPrepareCount, 1)
        XCTAssertEqual(constrainedGenerateCount, 2)
    }

    private actor Worker {
        func currentQoS() -> qos_class_t {
            qos_class_self()
        }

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
