import XCTest
@testable import PisaCore

final class BatchTranscriptionCheckpointTests: XCTestCase {
    func testAReopenedLibraryRecoversRecognitionAndContextWithoutReplacingTheMeeting() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try MeetingLibrary(root: root)
        var meeting = Meeting(title: "Встреча", source: "Аудиофайл")
        meeting.status = .processing
        meeting.segments = [TranscriptSegment(start: 0, end: 6, speaker: "Анна", text: "Предыдущая расшифровка")]
        try library.save(meeting)

        let input = try library.audioURL("recording.caf")
        try Data([1, 2, 3]).write(to: input)
        let inputs = try BatchTranscriptionCheckpoint.Inputs(files: [(input, 0)], model: root, vocabulary: "", variants: [:])
        let first = TranscriptSegment(start: 65, end: 68, speaker: "Собеседники", text: "Mm-hmm.")
        let original = BatchTranscriptionCheckpoint(inputs: inputs)
        original.rangesCompleted[input.lastPathComponent] = 2
        original.recognition.segments = [first]
        original.recognition.lexicalBackchannels[first.id] = "угу"
        original.recognition.uncertainShortLanguage = [first.id]
        original.progress = 0.85
        original.recordRevision(index: 0, segment: first, text: "Угу.", progress: 0.92)
        try original.save(to: library.batchTranscriptionURL(meeting.id))

        let reopened = try MeetingLibrary(root: root)
        let url = reopened.batchTranscriptionURL(meeting.id)
        let restored = try XCTUnwrap(BatchTranscriptionCheckpoint.load(from: url))
        XCTAssertEqual(restored.inputs, inputs)
        XCTAssertEqual(restored.rangesCompleted["recording.caf"], 2)
        XCTAssertEqual(restored.recognition.segments, [first])
        XCTAssertEqual(restored.recognition.lexicalBackchannels, [first.id: "угу"])
        XCTAssertEqual(restored.recognition.uncertainShortLanguage, [first.id])
        XCTAssertEqual(restored.revisionCount, 1)
        XCTAssertEqual(restored.revisions[first.id], "Угу.")
        XCTAssertEqual(restored.progress, 0.92)
        XCTAssertEqual(try reopened.read(meeting.id), meeting)
        XCTAssertEqual(try reopened.all(), [meeting])

        try Data([1, 2, 3, 4]).write(to: input)
        let changedInputs = try BatchTranscriptionCheckpoint.Inputs(files: [(input, 0)], model: root, vocabulary: "", variants: [:])
        XCTAssertNotEqual(restored.inputs, changedInputs)

        try reopened.discardBatchTranscription(meeting.id)
        XCTAssertNil(try BatchTranscriptionCheckpoint.load(from: url))
    }

    func testLegacyCheckpointWithoutVerificationMetadataCanBeResumed() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let inputs = try BatchTranscriptionCheckpoint.Inputs(files: [], model: url, vocabulary: "", variants: [:])
        let segment = TranscriptSegment(start: 0, end: 1, speaker: "Анна", text: "Угу")
        let original = BatchTranscriptionCheckpoint(inputs: inputs)
        original.recognition.segments = [segment]
        original.recognition.backchannels[segment.id] = "угу"
        try original.save(to: url)

        let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)
        var checkpoint = try XCTUnwrap(plist as? [String: Any])
        var recognition = try XCTUnwrap(checkpoint["recognition"] as? [String: Any])
        recognition.removeValue(forKey: "lexicalBackchannels")
        recognition.removeValue(forKey: "uncertainShortLanguage")
        for key in ["removedSegmentIDs", "scriptReadings", "verifiedPromptTerms", "expandedRanges", "deferredInputs"] {
            recognition.removeValue(forKey: key)
        }
        checkpoint["recognition"] = recognition
        try PropertyListSerialization.data(fromPropertyList: checkpoint, format: .binary, options: 0).write(to: url)

        let restored = try XCTUnwrap(BatchTranscriptionCheckpoint.load(from: url))
        XCTAssertEqual(restored.recognition.segments, [segment])
        XCTAssertEqual(restored.recognition.backchannels, [segment.id: "угу"])
        XCTAssertEqual(restored.recognition.lexicalBackchannels, [:])
        XCTAssertEqual(restored.recognition.uncertainShortLanguage, [])
        XCTAssertTrue(restored.recognition.removedSegmentIDs.isEmpty)
        XCTAssertTrue(restored.recognition.scriptReadings.isEmpty)
        XCTAssertTrue(restored.recognition.verifiedPromptTerms.isEmpty)
        XCTAssertTrue(restored.recognition.expandedRanges.isEmpty)
        XCTAssertTrue(restored.recognition.deferredInputs.isEmpty)
    }

    func testDeferredVerificationResumesWithIdenticalSegmentsAndMetadata() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let inputs = try BatchTranscriptionCheckpoint.Inputs(files: [], model: url, vocabulary: "", variants: [:])
        let revised = TranscriptSegment(start: 0, end: 1, speaker: "Я", text: "Черновой текст")
        let discarded = TranscriptSegment(start: 1, end: 2, speaker: "Я", text: "Ложное срабатывание")
        let pending = TranscriptSegment(start: 2, end: 3, speaker: "Я", text: "Короткий ответ")
        let reading = RecognitionContext.ContextualScriptRepair.IsolatedReading(
            acoustic: .init(text: "термин", words: [.init(text: "термин", start: 0, end: 0.5)]),
            verifier: "Термин", language: "Russian")
        let expanded = 30_000..<50_000
        let deferred = BatchTranscriptionCheckpoint.FirstPass.DeferredInput(
            primaryText: "Короткий ответ", acoustic: nil, speechStart: 0.125, duration: 1.0.nextUp)

        func makeCheckpoint() -> BatchTranscriptionCheckpoint {
            let checkpoint = BatchTranscriptionCheckpoint(inputs: inputs)
            let firstPass = checkpoint.recognition
            firstPass.segments = [revised, discarded, pending]
            firstPass.pendingFirstPassVerification = [revised.id, discarded.id, pending.id]
            firstPass.bounds = [revised.id: 0..<1, discarded.id: 1..<2, pending.id: 2..<3]
            firstPass.scriptReadings[discarded.id] = reading
            firstPass.verifiedPromptTerms[discarded.id] = ["удалённый"]
            firstPass.expandedRanges = [discarded.id: 16_000..<32_000, pending.id: expanded]
            firstPass.deferredInputs = [pending.id: deferred]
            return checkpoint
        }

        func verifyFirstTwo(_ firstPass: BatchTranscriptionCheckpoint.FirstPass) {
            firstPass.completeDeferredVerification(at: 0, text: "Проверенный термин", independentLanguage: true,
                scriptReading: reading, verifiedPromptTerms: ["термин"])
            firstPass.completeDeferredVerification(at: 1, text: nil)
        }

        func verifyRemaining(_ firstPass: BatchTranscriptionCheckpoint.FirstPass) {
            let remaining = firstPass.segments.indices.filter {
                firstPass.pendingFirstPassVerification.contains(firstPass.segments[$0].id)
            }
            XCTAssertEqual(remaining, [2])
            for index in remaining {
                let id = firstPass.segments[index].id
                XCTAssertEqual(firstPass.expandedRanges[id], expanded)
                XCTAssertEqual(firstPass.deferredInputs[id], deferred)
                firstPass.completeDeferredVerification(at: index, text: "Уточнённый короткий ответ")
            }
        }

        let uninterrupted = makeCheckpoint().recognition
        verifyFirstTwo(uninterrupted)
        verifyRemaining(uninterrupted)
        uninterrupted.finishDeferredVerification()

        let interrupted = makeCheckpoint()
        let committedCount = interrupted.recognition.segments.count
        verifyFirstTwo(interrupted.recognition)
        interrupted.progress = 0.81
        interrupted.trimUncommittedSegments(after: committedCount)
        try interrupted.save(to: url)
        let restored = try XCTUnwrap(BatchTranscriptionCheckpoint.load(from: url))
        XCTAssertEqual(restored.progress, 0.81)
        XCTAssertEqual(restored.recognition.segments.map(\.id), [revised.id, discarded.id, pending.id])
        XCTAssertEqual(restored.recognition.removedSegmentIDs, [discarded.id])
        XCTAssertEqual(restored.recognition.scriptReadings[revised.id], reading)
        XCTAssertEqual(restored.recognition.verifiedPromptTerms[revised.id], ["термин"])
        verifyRemaining(restored.recognition)

        // A crash after the last job but before cleanup must not resurrect the rejected segment.
        try restored.save(to: url)
        let finishedQueue = try XCTUnwrap(BatchTranscriptionCheckpoint.load(from: url)).recognition
        XCTAssertTrue(finishedQueue.pendingFirstPassVerification.isEmpty)
        XCTAssertEqual(finishedQueue.removedSegmentIDs, [discarded.id])
        finishedQueue.finishDeferredVerification()

        XCTAssertEqual(finishedQueue.segments.map(\.id), [revised.id, pending.id])
        XCTAssertEqual(finishedQueue.segments, uninterrupted.segments)
        XCTAssertEqual(finishedQueue.bounds, uninterrupted.bounds)
        XCTAssertEqual(finishedQueue.scriptReadings, [revised.id: reading])
        XCTAssertEqual(finishedQueue.scriptReadings, uninterrupted.scriptReadings)
        XCTAssertEqual(finishedQueue.verifiedPromptTerms, [revised.id: ["термин"]])
        XCTAssertEqual(finishedQueue.verifiedPromptTerms, uninterrupted.verifiedPromptTerms)
        XCTAssertTrue(finishedQueue.expandedRanges.isEmpty)
        XCTAssertTrue(finishedQueue.removedSegmentIDs.isEmpty)
        XCTAssertTrue(finishedQueue.deferredInputs.isEmpty)
    }

    func testTrimmingUncommittedSegmentsRemovesTheirLexicalBackchannels() throws {
        let model = FileManager.default.temporaryDirectory
        let inputs = try BatchTranscriptionCheckpoint.Inputs(files: [], model: model, vocabulary: "", variants: [:])
        let kept = TranscriptSegment(start: 0, end: 1, speaker: "Анна", text: "Угу")
        let dropped = TranscriptSegment(start: 1, end: 2, speaker: "Борис", text: "Да")
        let checkpoint = BatchTranscriptionCheckpoint(inputs: inputs)
        checkpoint.recognition.segments = [kept, dropped]
        checkpoint.recognition.lexicalBackchannels = [kept.id: "угу", dropped.id: "да"]
        checkpoint.recognition.uncertainShortLanguage = [kept.id, dropped.id]
        checkpoint.recognition.pendingFirstPassVerification = [kept.id, dropped.id]
        checkpoint.recognition.removedSegmentIDs = [dropped.id]
        checkpoint.recognition.scriptReadings[dropped.id] = .init(
            acoustic: .init(text: "Да", words: []), verifier: "Да", language: nil)
        checkpoint.recognition.verifiedPromptTerms[dropped.id] = ["да"]
        checkpoint.recognition.expandedRanges[dropped.id] = 15_000..<33_000
        checkpoint.recognition.deferredInputs[dropped.id] = .init(
            primaryText: "Да", acoustic: .init(text: "да", words: []), speechStart: 0.1, duration: 1)

        checkpoint.trimUncommittedSegments(after: 1)

        XCTAssertEqual(checkpoint.recognition.segments, [kept])
        XCTAssertEqual(checkpoint.recognition.lexicalBackchannels, [kept.id: "угу"])
        XCTAssertEqual(checkpoint.recognition.uncertainShortLanguage, [kept.id])
        XCTAssertEqual(checkpoint.recognition.pendingFirstPassVerification, [kept.id])
        XCTAssertTrue(checkpoint.recognition.removedSegmentIDs.isEmpty)
        XCTAssertTrue(checkpoint.recognition.scriptReadings.isEmpty)
        XCTAssertTrue(checkpoint.recognition.verifiedPromptTerms.isEmpty)
        XCTAssertTrue(checkpoint.recognition.expandedRanges.isEmpty)
        XCTAssertTrue(checkpoint.recognition.deferredInputs.isEmpty)
    }

    func testPendingFirstPassVerificationAndDeferredRevisionUpdatePersistAcrossRestart() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let inputs = try BatchTranscriptionCheckpoint.Inputs(files: [], model: url, vocabulary: "", variants: [:])
        let s0 = TranscriptSegment(start: 0, end: 4, speaker: "Анна", text: "Черновой текст")
        let s1 = TranscriptSegment(start: 5, end: 9, speaker: "Борис", text: "Второй сегмент")

        let original = BatchTranscriptionCheckpoint(inputs: inputs)
        original.recognition.segments = [s0, s1]
        original.recognition.pendingFirstPassVerification = [s0.id]
        original.recordRevision(index: 1, segment: s1, text: s1.text, progress: 0.99)
        original.recordRevisionUpdate(segment: s0, text: "Проверенный текст")
        try original.save(to: url)

        let restored = try XCTUnwrap(BatchTranscriptionCheckpoint.load(from: url))
        XCTAssertEqual(restored.recognition.pendingFirstPassVerification, [s0.id])
        XCTAssertEqual(restored.revisionCount, 2)
        XCTAssertEqual(restored.revisions[s0.id], "Проверенный текст")
        XCTAssertNil(restored.revisions[s1.id])
    }

    func testTrimUncommittedSegmentsHandlesCountsAtOrAboveLengthAndNegativeCounts() throws {
        let model = FileManager.default.temporaryDirectory
        let inputs = try BatchTranscriptionCheckpoint.Inputs(files: [], model: model, vocabulary: "", variants: [:])
        let kept = TranscriptSegment(start: 0, end: 1, speaker: "Анна", text: "Угу")
        let dropped = TranscriptSegment(start: 1, end: 2, speaker: "Борис", text: "Да")
        let checkpoint = BatchTranscriptionCheckpoint(inputs: inputs)
        checkpoint.recognition.segments = [kept, dropped]
        checkpoint.recognition.lexicalBackchannels = [kept.id: "угу", dropped.id: "да"]
        checkpoint.recognition.uncertainShortLanguage = [kept.id, dropped.id]
        checkpoint.recognition.bounds = [kept.id: 0..<1, dropped.id: 1..<2]
        checkpoint.recognition.pendingFirstPassVerification = [kept.id, dropped.id]

        // Simulate Phase C Part 1 removing a deferred segment after committedSegmentCount was recorded.
        let committedBeforeRemoval = checkpoint.recognition.segments.count
        checkpoint.recognition.removeSegments(withIDs: [dropped.id])

        checkpoint.trimUncommittedSegments(after: committedBeforeRemoval)
        checkpoint.trimUncommittedSegments(after: committedBeforeRemoval + 5)

        XCTAssertEqual(checkpoint.recognition.segments, [kept])
        XCTAssertEqual(checkpoint.recognition.lexicalBackchannels, [kept.id: "угу"])
        XCTAssertEqual(checkpoint.recognition.uncertainShortLanguage, [kept.id])
        XCTAssertEqual(checkpoint.recognition.bounds, [kept.id: 0..<1])
        XCTAssertEqual(checkpoint.recognition.pendingFirstPassVerification, [kept.id])

        // Negative counts clamp to zero without crashing, both on non-empty and empty checkpoints.
        checkpoint.trimUncommittedSegments(after: -1)
        XCTAssertEqual(checkpoint.recognition.segments, [])
        XCTAssertEqual(checkpoint.recognition.lexicalBackchannels, [:])
        XCTAssertEqual(checkpoint.recognition.uncertainShortLanguage, [])
        XCTAssertEqual(checkpoint.recognition.bounds, [:])
        XCTAssertEqual(checkpoint.recognition.pendingFirstPassVerification, [])

        checkpoint.trimUncommittedSegments(after: -3)
        XCTAssertEqual(checkpoint.recognition.segments, [])
    }

    func testCheckpointBatchGroupingKeepsStitchedRangesTogetherAcrossCheckpointsAndResume() throws {
        func partition(
            jobCounts: [Int],
            stitchedWithNext: [Bool],
            checkpointed: Bool,
            isConstrainedMemory: Bool = false
        ) -> [Range<Int>] {
            let limits = TranscriptionPerformance.RecognitionBatchLimits(
                checkpointed: checkpointed,
                totalRanges: jobCounts.count,
                isConstrainedMemory: isConstrainedMemory
            )
            var batches: [Range<Int>] = []
            var cursor = 0
            while cursor < jobCounts.count {
                let end = BatchTranscriptionCheckpoint.batchEndIndex(
                    from: cursor,
                    to: jobCounts.count,
                    limits: limits,
                    jobCount: { jobCounts[$0] },
                    stitchedWithNext: { stitchedWithNext[$0] }
                )
                XCTAssertGreaterThan(end, cursor)
                batches.append(cursor..<end)
                cursor = end
            }
            return batches
        }

        // Single stitch across the maxRanges = 12 boundary (11 -> 12).
        var singleStitch = Array(repeating: false, count: 16)
        singleStitch[11] = true
        let singleBatches = partition(
            jobCounts: Array(repeating: 1, count: 16),
            stitchedWithNext: singleStitch,
            checkpointed: true
        )
        XCTAssertEqual(singleBatches, [0..<11, 11..<16])
        XCTAssertFalse(singleBatches.contains { $0.upperBound == 12 })

        // Chain of 2 consecutive stitches (11 -> 12 -> 13) across the maxRanges boundary.
        var chained = Array(repeating: false, count: 16)
        chained[11] = true
        chained[12] = true
        let chainedBatches = partition(
            jobCounts: Array(repeating: 1, count: 16),
            stitchedWithNext: chained,
            checkpointed: true
        )
        XCTAssertEqual(chainedBatches, [0..<11, 11..<16])
        XCTAssertFalse(chainedBatches.contains { $0.upperBound == 12 || $0.upperBound == 13 })

        // Chain starting at the batch start where the first range already exceeds softJobs.
        var headChain = Array(repeating: false, count: 6)
        headChain[0] = true
        headChain[1] = true
        let headBatches = partition(
            jobCounts: [35, 0, 4, 2, 2, 2],
            stitchedWithNext: headChain,
            checkpointed: true
        )
        XCTAssertEqual(headBatches, [0..<3, 3..<6])

        // Without checkpoint: un-stitched keeps normal 12-range split; stitched preserves pairs.
        XCTAssertEqual(
            partition(jobCounts: Array(repeating: 1, count: 16), stitchedWithNext: Array(repeating: false, count: 16), checkpointed: false),
            [0..<12, 12..<16]
        )
        XCTAssertEqual(
            partition(jobCounts: Array(repeating: 1, count: 16), stitchedWithNext: singleStitch, checkpointed: false),
            [0..<11, 11..<16]
        )

        // End-to-end resume simulation: interrupting after any committed batch never loses transferred jobs.
        let originalWindows: [[String]] = (0..<15).map { idx in
            idx == 11 ? ["w11-0"] : ["w\(idx)-0", "w\(idx)-1"]
        }
        var stitchedWindows = originalWindows
        var stitchFlags = Array(repeating: false, count: originalWindows.count)
        // Stitch 3 -> 4, and chain 11 -> 12 -> 13 (leaving range 11 empty after transfer).
        for rIdx in [3, 11, 12] {
            let moved = stitchedWindows[rIdx].removeLast()
            stitchedWindows[rIdx + 1][0] = "\(moved)+\(stitchedWindows[rIdx + 1][0])"
            stitchFlags[rIdx] = true
        }
        let batches = partition(
            jobCounts: stitchedWindows.map(\.count),
            stitchedWithNext: stitchFlags,
            checkpointed: true,
            isConstrainedMemory: true
        )
        for batch in batches where batch.upperBound < stitchFlags.count {
            XCTAssertFalse(stitchFlags[batch.upperBound - 1])
        }

        let model = FileManager.default.temporaryDirectory
        let inputs = try BatchTranscriptionCheckpoint.Inputs(files: [], model: model, vocabulary: "", variants: [:])
        let checkpoint = BatchTranscriptionCheckpoint(inputs: inputs)
        var committedTokens: [String] = []
        for batch in batches {
            committedTokens.append(contentsOf: stitchedWindows[batch].flatMap { $0 })
            checkpoint.rangesCompleted["remote.caf"] = batch.upperBound

            // Simulate cancelling right after committing this batch and resuming from rangesCompleted.
            let completed = checkpoint.rangesCompleted["remote.caf"] ?? 0
            var resumedWindows = Array(originalWindows.dropFirst(completed))
            for idx in 0..<max(0, resumedWindows.count - 1) {
                let originalIndex = completed + idx
                if [3, 11, 12].contains(originalIndex) {
                    let moved = resumedWindows[idx].removeLast()
                    resumedWindows[idx + 1][0] = "\(moved)+\(resumedWindows[idx + 1][0])"
                }
            }
            let combinedTokens = (committedTokens + resumedWindows.flatMap { $0 })
                .flatMap { $0.split(separator: "+").map(String.init) }
            XCTAssertEqual(combinedTokens, originalWindows.flatMap { $0 })
        }
    }

    func testPrecomputedAcousticRoundTripsThroughCheckpointSaveAndLoad() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let inputs = try BatchTranscriptionCheckpoint.Inputs(files: [], model: url, vocabulary: "", variants: [:])
        let original = BatchTranscriptionCheckpoint(inputs: inputs)
        let acoustic = RecognitionAcousticResult(
            text: "привет мир",
            words: [
                RecognitionTimedWord(text: "привет", start: 0.1, end: 0.5),
                RecognitionTimedWord(text: "мир", start: 0.6, end: 1.0)
            ]
        )
        original.recordPrecomputedAcoustic(acoustic, forKey: "16000:a1:b2")
        original.recordPrecomputedAcoustic(nil, forKey: "32000:c3:d4")
        try original.save(to: url)

        let restored = try XCTUnwrap(BatchTranscriptionCheckpoint.load(from: url))
        XCTAssertEqual(restored.precomputedAcoustic, original.precomputedAcoustic)
        XCTAssertEqual(restored.precomputedAcoustic["16000:a1:b2"]?.result?.text, "привет мир")
        XCTAssertEqual(restored.precomputedAcoustic["16000:a1:b2"]?.result?.words, acoustic.words)
        let nilEntry = try XCTUnwrap(restored.precomputedAcoustic["32000:c3:d4"])
        XCTAssertNil(nilEntry.result)
    }

    func testBoundaryReplayRoundTripsAndIsRemovedWithEitherSourceSegment() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let inputs = try BatchTranscriptionCheckpoint.Inputs(files: [], model: url, vocabulary: "", variants: [:])
        let original = BatchTranscriptionCheckpoint(inputs: inputs)
        let left = TranscriptSegment(start: 0, end: 2, speaker: "Спикер", text: "Проверили ещё.")
        let right = TranscriptSegment(start: 2, end: 4, speaker: "Спикер", text: "результаты вечером.")
        original.recognition.segments = [left, right]
        let word = RecognitionTimedWord(text: "сегодняшние", start: 1.75, end: 2.2)
        original.recognition.boundaryReplays[right.id] = .init(leftID: left.id, samples: 0..<64_000,
            acoustic: .init(text: word.text, words: [word]), primary: "Проверили ещё сегодняшние результаты вечером.",
            isRecoveredDuplicate: true)
        original.recognition.boundaryPreparationComplete = true
        original.firstPassComplete = true
        let encoded = try PropertyListEncoder().encode(original)

        let restored = try PropertyListDecoder().decode(BatchTranscriptionCheckpoint.self, from: encoded)
        let replay = try XCTUnwrap(restored.recognition.boundaryReplays[right.id])
        XCTAssertTrue(restored.firstPassComplete)
        XCTAssertTrue(restored.recognition.boundaryPreparationComplete)
        XCTAssertEqual(replay.leftID, left.id)
        XCTAssertEqual(replay.samples, 0..<64_000)
        XCTAssertEqual(replay.acoustic.words, [word])
        XCTAssertEqual(replay.primary, "Проверили ещё сегодняшние результаты вечером.")
        XCTAssertEqual(replay.isRecoveredDuplicate, true)
        let oldReplay = try PropertyListEncoder().encode(replay)
        var oldFields = try XCTUnwrap(PropertyListSerialization.propertyList(from: oldReplay, format: nil) as? [String: Any])
        oldFields.removeValue(forKey: "isRecoveredDuplicate")
        let oldReplayData = try PropertyListSerialization.data(fromPropertyList: oldFields, format: .binary, options: 0)
        XCTAssertNil(try PropertyListDecoder().decode(BatchTranscriptionCheckpoint.FirstPass.BoundaryReplay.self,
                                                      from: oldReplayData).isRecoveredDuplicate)
        restored.trimUncommittedSegments(after: 1)
        XCTAssertTrue(restored.recognition.boundaryReplays.isEmpty)
        XCTAssertFalse(restored.recognition.boundaryPreparationComplete)
        XCTAssertEqual(restored.recognition.segments, [left])

        original.recognition.removeSegments(withIDs: [left.id])
        XCTAssertTrue(original.recognition.boundaryReplays.isEmpty)
        XCTAssertFalse(original.recognition.boundaryPreparationComplete)
        XCTAssertEqual(original.recognition.segments, [right])

        let plist = try PropertyListSerialization.propertyList(from: encoded, format: nil)
        var oldCheckpoint = try XCTUnwrap(plist as? [String: Any])
        var oldRecognition = try XCTUnwrap(oldCheckpoint["recognition"] as? [String: Any])
        oldRecognition.removeValue(forKey: "boundaryReplays")
        oldRecognition.removeValue(forKey: "boundaryPreparationComplete")
        oldCheckpoint["recognition"] = oldRecognition
        let oldData = try PropertyListSerialization.data(fromPropertyList: oldCheckpoint, format: .binary, options: 0)
        let legacy = try PropertyListDecoder().decode(BatchTranscriptionCheckpoint.self, from: oldData)
        XCTAssertTrue(legacy.recognition.boundaryReplays.isEmpty)
        XCTAssertFalse(legacy.recognition.boundaryPreparationComplete)
        XCTAssertEqual(legacy.recognition.segments, [left, right])
    }

    func testCompletedBoundaryPreparationWithoutAcceptedReplaysSurvivesResume() throws {
        let inputs = try BatchTranscriptionCheckpoint.Inputs(
            files: [], model: FileManager.default.temporaryDirectory, vocabulary: "", variants: [:])
        let checkpoint = BatchTranscriptionCheckpoint(inputs: inputs)
        let left = TranscriptSegment(start: 0, end: 2, speaker: "Спикер", text: "Сверили отчёт.")
        let right = TranscriptSegment(start: 2, end: 4, speaker: "Спикер", text: "Подписи совпали.")
        checkpoint.recognition.segments = [left, right]
        checkpoint.recognition.boundaryPreparationComplete = true
        checkpoint.trimUncommittedSegments(after: 2)

        let encoded = try PropertyListEncoder().encode(checkpoint)
        let resumed = try PropertyListDecoder().decode(BatchTranscriptionCheckpoint.self, from: encoded)
        XCTAssertFalse(resumed.firstPassComplete)
        XCTAssertTrue(resumed.recognition.boundaryPreparationComplete)
        XCTAssertTrue(resumed.recognition.boundaryReplays.isEmpty)

        resumed.trimUncommittedSegments(after: 1)
        XCTAssertFalse(resumed.recognition.boundaryPreparationComplete)
    }

    func testLegacyCheckpointWithoutPrecomputedAcousticDecodesFromPlistAndJSON() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let inputs = try BatchTranscriptionCheckpoint.Inputs(files: [], model: url, vocabulary: "", variants: [:])
        let original = BatchTranscriptionCheckpoint(inputs: inputs)
        original.recordPrecomputedAcoustic(RecognitionAcousticResult(text: "тест", words: []), forKey: "8000:1:2")
        try original.save(to: url)

        let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)
        var plistDict = try XCTUnwrap(plist as? [String: Any])
        plistDict.removeValue(forKey: "precomputedAcoustic")
        try PropertyListSerialization.data(fromPropertyList: plistDict, format: .binary, options: 0).write(to: url)

        let restoredPlist = try XCTUnwrap(BatchTranscriptionCheckpoint.load(from: url))
        XCTAssertEqual(restoredPlist.precomputedAcoustic, [:])

        let jsonData = try JSONEncoder().encode(original)
        var jsonDict = try XCTUnwrap(try JSONSerialization.jsonObject(with: jsonData) as? [String: Any])
        jsonDict.removeValue(forKey: "precomputedAcoustic")
        let legacyJSON = try JSONSerialization.data(withJSONObject: jsonDict)
        let decodedJSON = try JSONDecoder().decode(BatchTranscriptionCheckpoint.self, from: legacyJSON)
        XCTAssertEqual(decodedJSON.precomputedAcoustic, [:])
    }

    func testPrecomputedAcousticSkipsCachedKeysOnResumeAndClearsAfterFirstPass() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let inputs = try BatchTranscriptionCheckpoint.Inputs(files: [], model: url, vocabulary: "", variants: [:])

        let passB1 = BatchTranscriptionCheckpoint(inputs: inputs)
        passB1.recordPrecomputedAcoustic(RecognitionAcousticResult(text: "первый", words: []), forKey: "k1")
        passB1.recordPrecomputedAcoustic(nil, forKey: "k2")
        try passB1.save(to: url)

        let resumed = try XCTUnwrap(BatchTranscriptionCheckpoint.load(from: url))
        XCTAssertTrue(resumed.rangesCompleted.isEmpty)
        XCTAssertFalse(resumed.firstPassComplete)
        let pending = ["k1", "k2", "k3"].filter { resumed.precomputedAcoustic[$0] == nil }
        XCTAssertEqual(pending, ["k3"])

        resumed.recordPrecomputedAcoustic(RecognitionAcousticResult(text: "третий", words: []), forKey: "k3")
        resumed.removePrecomputedAcoustic(forKeys: ["k1", "k2"])
        resumed.rangesCompleted["remote.caf"] = 1
        try resumed.save(to: url)

        let midB2 = try XCTUnwrap(BatchTranscriptionCheckpoint.load(from: url))
        XCTAssertEqual(Set(midB2.precomputedAcoustic.keys), ["k3"])

        midB2.firstPassComplete = true
        midB2.clearPrecomputedAcoustic()
        try midB2.save(to: url)

        let finished = try XCTUnwrap(BatchTranscriptionCheckpoint.load(from: url))
        XCTAssertTrue(finished.firstPassComplete)
        XCTAssertTrue(finished.precomputedAcoustic.isEmpty)
    }
}
