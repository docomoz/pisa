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
            XCTAssertEqual(scale.verificationPrepRange.lowerBound, scale.recognitionRange.upperBound, accuracy: 1e-9)
            XCTAssertEqual(scale.deferredVerifyRange.lowerBound, scale.verificationPrepRange.upperBound, accuracy: 1e-9)
            XCTAssertEqual(scale.deferredVerifyRange.upperBound, scale.firstPassCompleteFraction, accuracy: 1e-9)
            XCTAssertEqual(scale.contextualRange.lowerBound, scale.firstPassCompleteFraction, accuracy: 1e-9)
            XCTAssertEqual(scale.finalizationRange.lowerBound, scale.contextualRange.upperBound, accuracy: 1e-9)
            XCTAssertLessThan(BatchProgressScale.uncommittedFirstRangeCeiling, 0.45)
            XCTAssertLessThan(scale.firstPassCompleteFraction, 0.90)
            XCTAssertEqual(scale.finalizationRange.upperBound, 0.99, accuracy: 1e-9)
        }

        let noContext = BatchProgressScale(hasEchoCancellation: false, contextualVerification: false)
        XCTAssertEqual(noContext.preparationRange.lowerBound, 0)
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

        let withHeadroom = scale.ceiling(from: 0.86, stepEnd: 0.8602, stageRange: scale.contextualRange)
        XCTAssertGreaterThan(withHeadroom, 0.87)
        XCTAssertLessThanOrEqual(withHeadroom, scale.contextualRange.upperBound)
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

final class TranscriptionETATests: XCTestCase {
    func testFormattingCoversSubHourHourStepsInvalidValuesAndTypography() {
        for invalid in [0.0, -5.0, .nan, .infinity, -.infinity] {
            XCTAssertNil(TranscriptionETA.format(seconds: invalid))
        }

        let subMinute = TranscriptionETA.format(seconds: 12)
        XCTAssertEqual(subMinute?.displayText, "~1\u{00A0}мин")
        XCTAssertEqual(subMinute?.accessibilityText, "Осталось около 1\u{00A0}мин")

        let threeMinutes = TranscriptionETA.format(seconds: 150)
        XCTAssertEqual(threeMinutes?.displayText, "~3\u{00A0}мин")
        XCTAssertEqual(threeMinutes?.accessibilityText, "Осталось около 3\u{00A0}мин")

        let fiftyNine = TranscriptionETA.format(seconds: 3540)
        XCTAssertEqual(fiftyNine?.displayText, "~59\u{00A0}мин")

        let roundHourBoundary = TranscriptionETA.format(seconds: 3541)
        XCTAssertEqual(roundHourBoundary?.displayText, "~1\u{00A0}ч")
        XCTAssertEqual(roundHourBoundary?.accessibilityText, "Осталось около 1\u{00A0}ч")

        let oneHour = TranscriptionETA.format(seconds: 3600)
        XCTAssertEqual(oneHour?.displayText, "~1\u{00A0}ч")
        XCTAssertEqual(oneHour?.accessibilityText, "Осталось около 1\u{00A0}ч")

        let oneHourFifteen = TranscriptionETA.format(seconds: 4500)
        XCTAssertEqual(oneHourFifteen?.displayText, "~1\u{00A0}ч\u{00A0}15\u{00A0}мин")
        XCTAssertEqual(oneHourFifteen?.accessibilityText, "Осталось около 1\u{00A0}ч\u{00A0}15\u{00A0}мин")

        for eta in [subMinute, threeMinutes, fiftyNine, oneHour, oneHourFifteen].compactMap({ $0 }) {
            XCTAssertEqual(typographicText(eta.displayText), eta.displayText)
            XCTAssertEqual(typographicText(eta.accessibilityText), eta.accessibilityText)
        }
    }

    func testEstimatorResistsSlowModelLoadStepOnShortAudio() {
        var estimator = TranscriptionETAEstimator(
            initialFraction: 0.20,
            audioDuration: 60,
            isTurbo: false,
            isLiveFinish: false,
            at: 0
        )
        let eta = estimator.update(confirmedFraction: 0.22, displayedFraction: 0.22, at: 10.0)
        XCTAssertNotNil(eta)
        XCTAssertLessThan(eta?.seconds ?? .infinity, 70, "Bayesian prior prevents 0.02 modelLoad step from exploding ETA")
        XCTAssertEqual(eta?.displayText, "~1\u{00A0}мин")
    }

    func testEstimatorAdaptsToActualSpeedAndCapsJumpOnSkippedStage() {
        var estimator = TranscriptionETAEstimator(
            initialFraction: 0,
            audioDuration: 3600,
            isTurbo: false,
            isLiveFinish: false,
            at: 0
        )
        let initial = estimator.tick(at: 0)
        XCTAssertNotNil(initial)

        // Simulate a slower-than-prior device taking 1800s for the full hour (~90s per 0.05).
        var latest: TranscriptionETA?
        for step in 1...8 {
            let t = Double(step) * 90.0
            let fraction = Double(step) * 0.05
            latest = estimator.update(confirmedFraction: fraction, displayedFraction: fraction, at: t)
        }
        XCTAssertGreaterThan(latest?.seconds ?? 0, 850, "Smoothed ETA should adapt upward toward actual pace")

        // Skipping an empty verification stage jumps confirmed progress to 0.90 in 0.35s.
        let afterJump = estimator.update(confirmedFraction: 0.90, displayedFraction: 0.90, at: 720.35)
        XCTAssertLessThan(afterJump?.seconds ?? .infinity, 200, "Large forward jump should cap smoothed remaining immediately")
    }

    func testEstimatorUsesDeltaFromCheckpointOnResume() {
        var estimator = TranscriptionETAEstimator(
            initialFraction: 0.55,
            audioDuration: 600,
            isTurbo: false,
            isLiveFinish: false,
            at: 0
        )
        let atStart = estimator.tick(at: 0)
        XCTAssertEqual(atStart?.displayText, "~1\u{00A0}мин")

        let eta = estimator.update(confirmedFraction: 0.70, displayedFraction: 0.70, at: 65.0)
        // delta = 0.70 - 0.55 = 0.15, activeElapsed = 65, prior = 105, remaining = 0.30 -> ~80.75s (> 80s hysteresis)
        XCTAssertEqual(eta?.seconds ?? 0, 80.75, accuracy: 1.0)
        XCTAssertEqual(eta?.displayText, "~2\u{00A0}мин")
    }

    func testEstimatorPauseExcludesThermalWaitAndHidesETA() {
        var estimator = TranscriptionETAEstimator(
            initialFraction: 0,
            audioDuration: 600,
            isTurbo: false,
            isLiveFinish: false,
            at: 0
        )
        _ = estimator.update(confirmedFraction: 0.20, displayedFraction: 0.20, at: 20.0)
        XCTAssertEqual(estimator.activeElapsed, 20.0, accuracy: 1e-9)

        estimator.pause(at: 20.0)
        XCTAssertNil(estimator.tick(at: 25.0))
        XCTAssertNil(estimator.tick(at: 320.0))
        XCTAssertEqual(estimator.activeElapsed, 20.0, accuracy: 1e-9, "Pause duration must not accumulate into activeElapsed")

        estimator.resume(at: 320.0)
        let resumed = estimator.update(confirmedFraction: 0.25, displayedFraction: 0.25, at: 325.0)
        XCTAssertEqual(estimator.activeElapsed, 25.0, accuracy: 1e-9)
        XCTAssertNotNil(resumed)
        XCTAssertLessThan(resumed?.seconds ?? .infinity, 150)
    }

    func testEstimatorHysteresisBlocksMinorUpwardMinuteBounce() {
        var estimator = TranscriptionETAEstimator(
            initialFraction: 0,
            audioDuration: 600,
            isTurbo: false,
            isLiveFinish: false,
            at: 0
        )
        let initial = estimator.update(confirmedFraction: 0.0, displayedFraction: 0.0, at: 0)
        XCTAssertEqual(initial?.displayText, "~2\u{00A0}мин")

        // Slight slowdown nudges smoothed remaining just above 120s (<= 120 + 20 = 140s).
        var bounced: TranscriptionETA?
        var t = 0.0
        for _ in 0..<4 {
            t += 2.0
            bounced = estimator.update(confirmedFraction: 0.005, displayedFraction: 0.005, at: t)
        }
        XCTAssertGreaterThan(estimator.smoothedRemaining ?? 0, 120)
        XCTAssertLessThanOrEqual(estimator.smoothedRemaining ?? 0, 140)
        XCTAssertEqual(bounced?.displayText, "~2\u{00A0}мин", "Small fluctuation <= 20s above minute boundary must not bump ~2 мин to ~3 мин")

        // Sustained stall pushing well beyond 140s eventually updates upward.
        while (estimator.smoothedRemaining ?? 0) <= 145 && t < 120 {
            t += 5.0
            bounced = estimator.update(confirmedFraction: 0.005, displayedFraction: 0.005, at: t)
        }
        XCTAssertGreaterThan(estimator.smoothedRemaining ?? 0, 140)
        XCTAssertEqual(bounced?.displayText, "~3\u{00A0}мин")

        // Dropping back below 120s decreases immediately without lag.
        let dropped = estimator.update(confirmedFraction: 0.20, displayedFraction: 0.20, at: t + 1.0)
        XCTAssertEqual(dropped?.displayText, "~2\u{00A0}мин")
    }

    func testEstimatorWithoutKnownDurationAndCompletionThreshold() {
        var unknown = TranscriptionETAEstimator(
            initialFraction: 0,
            audioDuration: nil,
            isTurbo: false,
            isLiveFinish: false,
            at: 0
        )
        XCTAssertNil(unknown.tick(at: 0))
        XCTAssertNil(unknown.update(confirmedFraction: 0.05, displayedFraction: 0.05, at: 1.5))

        var lowDelta = TranscriptionETAEstimator(
            initialFraction: 0,
            audioDuration: nil,
            isTurbo: false,
            isLiveFinish: false,
            at: 0
        )
        XCTAssertNil(lowDelta.update(confirmedFraction: 0.02, displayedFraction: 0.02, at: 3.0))

        let ready = unknown.update(confirmedFraction: 0.05, displayedFraction: 0.05, at: 3.0)
        XCTAssertNotNil(ready)
        XCTAssertEqual(ready?.displayText, "~1\u{00A0}мин")

        XCTAssertNil(unknown.update(confirmedFraction: 0.995, displayedFraction: 0.995, at: 60.0))
    }
}
