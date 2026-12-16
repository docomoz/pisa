import XCTest
@testable import PisaCore

final class TranscriptionProgressTests: XCTestCase {
    func testBatchScaleStagesAreOrderedAndRespectCheckpointInvariants() {
        for hasEcho in [false, true] {
            let scale = BatchProgressScale(hasEchoCancellation: hasEcho, contextualVerification: true)
            XCTAssertEqual(scale.echoRange.lowerBound, 0)
            XCTAssertEqual(scale.preparationRange.lowerBound, scale.echoRange.upperBound, accuracy: 1e-9)
            XCTAssertEqual(scale.modelLoadRange.lowerBound, scale.preparationRange.upperBound, accuracy: 1e-9)
            XCTAssertEqual(scale.recognitionRange.lowerBound, scale.modelLoadRange.upperBound, accuracy: 1e-9)
            XCTAssertEqual(scale.recognitionRange.upperBound, 0.60, accuracy: 1e-9)
            XCTAssertEqual(scale.verificationPrepRange.lowerBound, scale.recognitionRange.upperBound, accuracy: 1e-9)
            XCTAssertEqual(scale.deferredVerifyRange.lowerBound, 0.64, accuracy: 1e-9)
            XCTAssertEqual(scale.deferredVerifyRange.lowerBound, scale.verificationPrepRange.upperBound, accuracy: 1e-9)
            XCTAssertEqual(scale.deferredVerifyRange.upperBound, scale.firstPassCompleteFraction, accuracy: 1e-9)
            XCTAssertEqual(scale.deferredVerifyRange.upperBound, 0.85, accuracy: 1e-9)
            XCTAssertEqual(scale.contextualRange.lowerBound, scale.firstPassCompleteFraction, accuracy: 1e-9)
            XCTAssertEqual(scale.finalizationRange.lowerBound, scale.contextualRange.upperBound, accuracy: 1e-9)
            XCTAssertLessThan(BatchProgressScale.uncommittedFirstRangeCeiling, 0.45)
            XCTAssertLessThan(scale.firstPassCompleteFraction, 0.90)
            XCTAssertEqual(scale.finalizationRange.upperBound, 0.99, accuracy: 1e-9)
        }

        let noContext = BatchProgressScale(hasEchoCancellation: false, contextualVerification: false)
        XCTAssertEqual(noContext.preparationRange.lowerBound, 0)
        XCTAssertEqual(noContext.recognitionRange.upperBound, 0.76, accuracy: 1e-9)
        XCTAssertEqual(noContext.deferredVerifyRange.lowerBound, 0.80, accuracy: 1e-9)
        XCTAssertLessThan(noContext.recognitionRange.upperBound, noContext.deferredVerifyRange.upperBound)
        XCTAssertEqual(noContext.deferredVerifyRange.upperBound, noContext.firstPassCompleteFraction, accuracy: 1e-9)
        XCTAssertEqual(noContext.finalizationRange.upperBound, 0.99, accuracy: 1e-9)
    }

    func testBatchScaleCeilingRespectsStageAndCap() {
        let scale = BatchProgressScale(hasEchoCancellation: false, contextualVerification: true)
        let capped = scale.ceiling(from: 0.43, stepEnd: 0.50, stageRange: scale.recognitionRange,
                                   cap: BatchProgressScale.uncommittedFirstRangeCeiling)
        XCTAssertEqual(capped, BatchProgressScale.uncommittedFirstRangeCeiling, accuracy: 1e-9)

        let stageCapped = scale.ceiling(from: 0.845, stepEnd: 0.85, stageRange: scale.deferredVerifyRange)
        XCTAssertLessThanOrEqual(stageCapped, scale.deferredVerifyRange.upperBound)
        XCTAssertGreaterThan(stageCapped, 0.845)

        let tapered = scale.ceiling(from: 0.84, stepEnd: 0.841, stageRange: scale.deferredVerifyRange)
        XCTAssertEqual(tapered, 0.8425, accuracy: 1e-9)

        let withHeadroom = scale.ceiling(from: 0.86, stepEnd: 0.8602, stageRange: scale.contextualRange)
        XCTAssertEqual(withHeadroom, 0.875, accuracy: 1e-9)
        XCTAssertLessThanOrEqual(withHeadroom, scale.contextualRange.upperBound)
    }

    func testDeferredVerificationProgressStaysBelowStageCapUntilFinalFragments() {
        let scale = BatchProgressScale(hasEchoCancellation: false, contextualVerification: true)
        let verifyRange = scale.deferredVerifyRange
        let jobsStart = scale.interpolate(verifyRange, unit: 0.10)
        let jobsRange = jobsStart...verifyRange.upperBound
        let totalDeferred = 137

        var pacer = TranscriptionProgressPacer(initial: verifyRange.lowerBound, at: 0)
        var now = 0.0
        _ = pacer.receive(fraction: verifyRange.lowerBound, ceiling: jobsStart, allowsCreep: true, at: now)
        for _ in 0..<10 {
            now += 1
            _ = pacer.tick(at: now)
        }

        var previousDisplayed = pacer.displayed
        var seenPercentages: [Int] = []
        var percentageAtFragment: [Int: Int] = [:]
        var first85Fragment: Int?

        func record(_ value: Double, fragment: Int) {
            XCTAssertGreaterThanOrEqual(value, previousDisplayed - 1e-12)
            previousDisplayed = value
            let percent = Int((value * 100).rounded())
            if seenPercentages.last != percent {
                if let last = seenPercentages.last {
                    XCTAssertGreaterThan(percent, last)
                }
                seenPercentages.append(percent)
            }
            if percent >= 85 && first85Fragment == nil {
                first85Fragment = fragment
            }
            percentageAtFragment[fragment] = max(percentageAtFragment[fragment] ?? 0, percent)
        }

        for jobOffset in 0..<totalDeferred {
            let fragment = jobOffset + 1
            let jobStartFraction = scale.interpolate(jobsRange, unit: Double(jobOffset) / Double(totalDeferred))
            let jobEndFraction = scale.interpolate(jobsRange, unit: Double(jobOffset + 1) / Double(totalDeferred))
            let startCeiling = scale.ceiling(from: jobStartFraction, stepEnd: jobEndFraction, stageRange: verifyRange)
            record(pacer.receive(fraction: jobStartFraction, ceiling: startCeiling, allowsCreep: true, at: now),
                   fragment: fragment)
            for _ in 0..<10 {
                now += 1
                record(pacer.tick(at: now), fragment: fragment)
            }
            let nextJobEnd = scale.interpolate(jobsRange,
                                               unit: Double(min(jobOffset + 2, totalDeferred)) / Double(totalDeferred))
            let endCeiling = scale.ceiling(from: jobEndFraction, stepEnd: nextJobEnd, stageRange: verifyRange)
            record(pacer.receive(fraction: jobEndFraction, ceiling: endCeiling, allowsCreep: true, at: now),
                   fragment: fragment)
        }

        XCTAssertLessThan(percentageAtFragment[70] ?? 100, 85)
        XCTAssertLessThan(percentageAtFragment[105] ?? 100, 84)
        XCTAssertLessThan(percentageAtFragment[125] ?? 100, 85)
        XCTAssertTrue((133...137).contains(first85Fragment ?? 0), "Reached 85% at fragment \(first85Fragment ?? -1)")
        XCTAssertEqual(seenPercentages, Array(65...85))
        XCTAssertEqual(pacer.confirmed, 0.85, accuracy: 1e-9)

        for smallTotal in [1, 3] {
            for jobOffset in 0..<smallTotal {
                let jobStart = scale.interpolate(jobsRange, unit: Double(jobOffset) / Double(smallTotal))
                let jobEnd = scale.interpolate(jobsRange, unit: Double(jobOffset + 1) / Double(smallTotal))
                let ceiling = scale.ceiling(from: jobStart, stepEnd: jobEnd, stageRange: verifyRange)
                XCTAssertEqual(ceiling, jobEnd, accuracy: 1e-9)
                if jobOffset == smallTotal - 1 {
                    XCTAssertEqual(ceiling, 0.85, accuracy: 1e-9)
                }
            }
        }
    }

    func testPacerAnchorsAtTheFirstUpdateAfterReset() {
        var pacer = TranscriptionProgressPacer(initial: 0, at: 10)
        XCTAssertEqual(pacer.tick(at: 15), 0)
        XCTAssertEqual(pacer.receive(fraction: 0.74, ceiling: 0.76, at: 15), 0.74)
        pacer.reset(initial: 0.20, at: 20)
        XCTAssertEqual(pacer.receive(fraction: 0.74, ceiling: 0.80, at: 21), 0.74)
    }

    func testPacerCatchesUpThroughEveryIntermediatePercentage() {
        for (start, end) in [(0.44, 0.58), (0.70, 0.85), (0.58, 0.59)] {
            var pacer = TranscriptionProgressPacer()
            pacer.receive(fraction: start, at: 0)
            XCTAssertEqual(pacer.receive(fraction: end, at: 10), start)
            var samples = [start]
            var elapsed = 0.0
            for step in 1...31 {
                elapsed = Double(step) * 0.08
                let next = pacer.tick(at: 10 + elapsed)
                XCTAssertGreaterThan(next, samples.last ?? start)
                XCTAssertLessThanOrEqual(next, end)
                samples.append(next)
                if next == end { break }
                XCTAssertEqual(pacer.receive(fraction: end, at: 10 + elapsed), next)
            }
            let percentages = Set(samples.map { Int(($0 * 100).rounded()) })
            XCTAssertEqual(percentages, Set(Int((start * 100).rounded())...Int((end * 100).rounded())))
            XCTAssertEqual(samples.last, end)
            if end - start > 0.10 {
                XCTAssertTrue((1...2.5).contains(elapsed), "Catch-up took \(elapsed) s")
            } else {
                XCTAssertTrue((0.4...0.56).contains(elapsed), "Catch-up took \(elapsed) s")
            }
        }
    }

    func testCreepKeepsMovingThroughALongQuietStep() {
        var pacer = TranscriptionProgressPacer()
        pacer.receive(fraction: 0.40, ceiling: 0.44, at: 0)
        var previous = 0.40
        for time in [5.0, 15, 25, 35] {
            let next = pacer.tick(at: time)
            XCTAssertGreaterThan(next, previous + 0.004)
            XCTAssertLessThan(next, 0.44)
            pacer.receive(fraction: 0.40, ceiling: 0.44, at: time)
            previous = next
        }
        XCTAssertGreaterThanOrEqual(Int((previous * 100).rounded()), 43)
        XCTAssertLessThan(pacer.tick(at: 1000), 0.44)
    }

    func testPacerAdaptsToObservedConfirmedSpeed() {
        func displayedAfterStall(cadence: TimeInterval) -> Double {
            var pacer = TranscriptionProgressPacer()
            pacer.receive(fraction: 0.5, at: 0)
            for step in 1...8 {
                let now = cadence * Double(step)
                pacer.receive(fraction: 0.5 + 0.005 * Double(step), at: now)
                pacer.tick(at: now + 0.3)
            }
            pacer.receive(fraction: 0.54, ceiling: 0.58, at: cadence * 8 + 0.3)
            return pacer.tick(at: cadence * 8 + 10)
        }
        XCTAssertGreaterThan(displayedAfterStall(cadence: 0.5), displayedAfterStall(cadence: 6) + 0.005)
    }

    func testLiveWindowCommitKeepsHeadroomAndPauseFreezesPendingCatchUp() {
        var pacer = TranscriptionProgressPacer()
        pacer.receive(fraction: 0.44, ceiling: 0.60, at: 0)
        let beforeCommit = pacer.tick(at: 5)
        XCTAssertEqual(pacer.receive(fraction: 0.58, ceiling: 0.62, at: 5), beforeCommit)
        let catchingUp = pacer.tick(at: 5.2)
        XCTAssertGreaterThan(catchingUp, beforeCommit)
        XCTAssertLessThan(catchingUp, 0.58)
        pacer.pause(at: 5.2)
        XCTAssertFalse(pacer.allowsCreep)
        XCTAssertEqual(pacer.tick(at: 20), catchingUp)
        XCTAssertEqual(pacer.receive(fraction: 0.58, ceiling: 0.62, at: 20), catchingUp)
        XCTAssertEqual(pacer.tick(at: 22), 0.58)
        let betweenWindows = pacer.tick(at: 27)
        XCTAssertGreaterThan(betweenWindows, 0.58)
        XCTAssertLessThan(betweenWindows, 0.62)
        XCTAssertEqual(pacer.receive(fraction: 0.58, ceiling: 0.73, at: 27), betweenWindows)
        XCTAssertGreaterThan(pacer.tick(at: 29), betweenWindows)
    }

    func testPacerRevokesOldHeadroomAndKeepsNinetyNinePercentCapUntilCompletion() {
        var pacer = TranscriptionProgressPacer()
        pacer.receive(fraction: 0.90, ceiling: 0.99, at: 0)
        pacer.receive(fraction: 0.90, ceiling: 0.91, at: 1)
        XCTAssertLessThan(pacer.tick(at: 100), 0.91)
        let update = TranscriptionProgressUpdate(fraction: 0.998, ceiling: .infinity, phase: "")
        XCTAssertEqual(update.fraction, 0.99)
        XCTAssertEqual(update.ceiling, 0.99)
        let beforeInvalidTick = pacer.receive(update, at: 100)
        XCTAssertEqual(pacer.tick(at: .infinity), beforeInvalidTick)
        XCTAssertEqual(pacer.tick(at: 102), 0.99)
        XCTAssertEqual(pacer.receive(fraction: 1, at: 102), 1)
        XCTAssertFalse(pacer.allowsCreep)
    }

    func testPacerAdvancesBothFractionAndPercentageDuringLongSilentStep() {
        var pacer = TranscriptionProgressPacer(initial: 0, at: 0)
        let start = pacer.receive(fraction: 0.74, ceiling: 0.76, allowsCreep: true, at: 0)
        XCTAssertEqual(start, 0.74, accuracy: 1e-9)

        let mid = pacer.tick(at: 3.0)
        let later = pacer.tick(at: 8.0)
        XCTAssertGreaterThan(mid, start)
        XCTAssertGreaterThan(later, mid)
        XCTAssertGreaterThan(Int((later * 100).rounded()), Int((start * 100).rounded()),
                             "Displayed integer percent should advance during a multi-second silent step")
        XCTAssertLessThan(later, 0.76, "Creep must stay strictly below the step ceiling")
    }

    func testPacerNeverMovesBackwardOrExceedsCeiling() {
        var pacer = TranscriptionProgressPacer(initial: 0, at: 0)
        _ = pacer.receive(fraction: 0.860, ceiling: 0.878, allowsCreep: true, at: 0)
        let crept = pacer.tick(at: 8.0)
        XCTAssertGreaterThan(crept, 0.870)

        // Next real report has a slightly lower confirmed fraction than the crept display.
        let afterNext = pacer.receive(fraction: 0.862, ceiling: 0.880, allowsCreep: true, at: 8.0)
        XCTAssertEqual(afterNext, crept, accuracy: 1e-9, "Displayed progress must never jump backward")

        // Very long stall still stays below ceiling and below 0.99.
        let stalled = pacer.tick(at: 1000.0)
        XCTAssertLessThan(stalled, 0.880)
        XCTAssertLessThan(stalled, 0.99)

        // Completion reaches 1.0 immediately and stops creeping.
        let completed = pacer.receive(fraction: 1.0, ceiling: 1.0, allowsCreep: false, at: 1001.0)
        XCTAssertEqual(completed, 1.0, accuracy: 1e-9)
        XCTAssertFalse(pacer.allowsCreep)
    }

    func testPacerDoesNotResetCurveOnRepeatedIdenticalUpdate() {
        var pacer = TranscriptionProgressPacer(initial: 0, at: 0)
        _ = pacer.receive(fraction: 0.50, ceiling: 0.52, allowsCreep: true, at: 0)
        let t2 = pacer.tick(at: 2.0)
        // Duplicate update with identical fraction and ceiling must not stall the curve.
        _ = pacer.receive(fraction: 0.50, ceiling: 0.52, allowsCreep: true, at: 2.0)
        let t4 = pacer.tick(at: 4.0)
        XCTAssertGreaterThan(t4, t2 + 0.002)
    }

    func testPacerPausesCleanlyAndRejectsNonFiniteInput() {
        var pacer = TranscriptionProgressPacer(initial: 0.30, at: 0)
        _ = pacer.receive(fraction: 0.30, ceiling: 0.35, allowsCreep: true, at: 0)
        let moved = pacer.tick(at: 2.0)
        XCTAssertGreaterThan(moved, 0.30)

        pacer.pause(at: 2.0)
        XCTAssertEqual(pacer.tick(at: 20.0), moved, accuracy: 1e-9)

        let nanResult = pacer.receive(fraction: .nan, ceiling: .infinity, allowsCreep: true, at: 21.0)
        XCTAssertEqual(nanResult, moved, accuracy: 1e-9)
    }

    func testStatusProgressTransitionsOrderStagesAndFallbackSafely() {
        let initial = TranscriptionStatus.title(fraction: 0.02)
        let active = TranscriptionStatus.title(fraction: 0.50)
        let finishing = TranscriptionStatus.title(fraction: 0.95)
        XCTAssertFalse(initial.isEmpty)
        XCTAssertFalse(active.isEmpty)
        XCTAssertFalse(finishing.isEmpty)
        XCTAssertEqual(Set([initial, active, finishing]).count, 3)

        XCTAssertEqual(TranscriptionStatus.title(fraction: nil), active)
        XCTAssertEqual(TranscriptionStatus.title(fraction: .nan), active)
        XCTAssertEqual(TranscriptionStatus.title(fraction: -1), initial)
        XCTAssertEqual(TranscriptionStatus.title(fraction: 2), finishing)
        XCTAssertEqual(TranscriptionStatus.title(fraction: 0.049, roundsDown: true), initial)
        XCTAssertEqual(TranscriptionStatus.title(fraction: 0.049, roundsDown: false), active)
    }

    func testStatusStaysActiveDuringVerificationAndReturnsToProgressThresholdsAfterward() {
        let active = "Расшифровываю аудио"
        for phase in ["Проверяю фрагмент 10 из 100 · 12:34", "Проверяю фрагменты · 12:34",
                      "Подготавливаю проверку", "Загружаю модель проверки", "Уточняю по контексту"] {
            XCTAssertEqual(TranscriptionStatus.title(fraction: 0.83, phase: phase), active, phase)
        }
        XCTAssertEqual(TranscriptionStatus.title(fraction: 0.97, phase: "Завершаю проверку"),
                       "Завершаю расшифровку")
        XCTAssertEqual(TranscriptionStatus.title(fraction: 0.83), "Завершаю расшифровку")
    }
}

final class InterruptedTranscriptionProgressTests: XCTestCase {
    private func interruptedMeeting() -> Meeting {
        var meeting = Meeting(title: "Проверка состояния", source: "Тестовое аудио")
        meeting.status = .failed
        meeting.duration = 100
        meeting.liveCommittedUntil = 25
        return meeting
    }

    func testSavedDraftProgressIncludesProcessedSilenceAndSurvivesReload() throws {
        var meeting = Meeting(title: "Черновик", source: "Запись")
        meeting.status = .failed
        meeting.duration = 150
        meeting.liveCommittedUntil = 30

        let restored = try JSONDecoder().decode(Meeting.self, from: JSONEncoder().encode(meeting))
        XCTAssertEqual(restored.interruptedTranscriptionProgress, .savedAudio(0.2))
    }

    func testInvalidBatchProgressFallsBackToTheDurableLiveCheckpoint() {
        var meeting = interruptedMeeting()
        for progress in [-0.1, 1.1, .nan, .infinity, -.infinity] {
            meeting.interruptedBatchProgress = progress
            XCTAssertEqual(meeting.interruptedTranscriptionProgress, .savedAudio(0.25))
        }
    }

    func testBatchProgressSurvivesReloadAndClampsBeforeCompletion() throws {
        var meeting = Meeting(title: "Аудиофайл", source: "Аудиофайл")
        meeting.status = .failed
        meeting.interruptedBatchProgress = 0.36

        let restored = try JSONDecoder().decode(Meeting.self, from: JSONEncoder().encode(meeting))
        XCTAssertEqual(restored.interruptedTranscriptionProgress, .batch(0.36))
        XCTAssertNil(restored.liveCommittedUntil)

        var zeroBatch = interruptedMeeting()
        zeroBatch.interruptedBatchProgress = 0
        let reloadedZero = try JSONDecoder().decode(Meeting.self, from: JSONEncoder().encode(zeroBatch))
        XCTAssertEqual(reloadedZero.interruptedTranscriptionProgress, .batch(0))

        meeting.interruptedBatchProgress = 1
        XCTAssertEqual(meeting.interruptedTranscriptionProgress, .batch(0.99))
    }

    func testInterruptedProgressIsOnlyExposedInTheFailedState() {
        var meeting = interruptedMeeting()
        XCTAssertEqual(meeting.interruptedTranscriptionProgress, .savedAudio(0.25))
        for status in [MeetingStatus.recorded, .processing, .ready] {
            meeting.status = status
            XCTAssertNil(meeting.interruptedTranscriptionProgress, "status: \(status)")
        }
        meeting.status = .failed
        meeting.interruptedBatchProgress = 0.5
        XCTAssertEqual(meeting.interruptedTranscriptionProgress, .batch(0.5))
    }

    func testUnusableCheckpointsAndLegacyMeetingsWithoutCheckpointHaveNoEstimate() throws {
        var meeting = interruptedMeeting()
        meeting.interruptedBatchProgress = nil
        for checkpoint in [-1.0, 101, .nan, .infinity] {
            meeting.liveCommittedUntil = checkpoint
            XCTAssertNil(meeting.interruptedTranscriptionProgress)
        }

        var legacy = Meeting(title: "Старая встреча", source: "Запись")
        legacy.status = .failed
        legacy.duration = 150
        legacy.segments = [TranscriptSegment(start: 0, end: 30, speaker: "Анна", text: "Старая реплика")]
        let restored = try JSONDecoder().decode(Meeting.self, from: JSONEncoder().encode(legacy))
        XCTAssertNil(restored.interruptedTranscriptionProgress)
    }
}
