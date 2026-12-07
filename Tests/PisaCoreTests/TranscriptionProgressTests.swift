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
