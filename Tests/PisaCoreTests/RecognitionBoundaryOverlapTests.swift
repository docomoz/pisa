import XCTest
@testable import PisaCore

final class RecognitionBoundaryOverlapTests: XCTestCase {
    private func cleanBoundaryTurns() -> (TranscriptSegment, TranscriptSegment) {
        var first = TranscriptSegment(start: 107, end: 110, speaker: TranscriptSegment.unidentifiedSpeaker,
                                      text: "Потом проверили.")
        first.audioFile = "meeting-remote.wav"
        first.speakerEvidenceIsMixed = false
        first.embedding = [1, 0, 0]
        first.embeddingDuration = 2
        var second = TranscriptSegment(start: 110, end: 113, speaker: first.speaker, text: "архива целиком.")
        second.audioFile = first.audioFile
        second.speakerEvidenceIsMixed = false
        second.embedding = [0.98, 0.12, 0]
        second.embeddingDuration = 2
        return (first, second)
    }

    func testAdjoiningExcerptsCanRestoreAWordMissingFromBothWithoutDuplicatingIt() throws {
        var (first, second) = cleanBoundaryTurns()
        let window = try XCTUnwrap(RecognitionBoundaryWindow(left: first, right: second,
            leftAudio: 7..<10, rightAudio: 10..<13, offset: 100, recovered: false, committableThrough: 113))
        let turns = [first, second]
        XCTAssertTrue(window.isIsolated(left: 0, right: 1, in: turns, intervals: RecognitionTurnIntervals(turns)))
        XCTAssertEqual(window.samples, 128_000..<192_000)
        func word(_ text: String, _ start: Double, _ end: Double) -> RecognitionTimedWord {
            RecognitionTimedWord(text: text, start: start, end: end)
        }
        let leftEdge = [word("потом", 8.5, 9.0), word("проверили", 9.2, 9.68)]
        let rightEdge = [word("архива", 10.36, 10.78), word("целиком", 10.8, 11.1)]
        let probe = try XCTUnwrap(RecognitionBoundaryRepair.probe(left: first.text, right: second.text,
            leftWords: leftEdge, rightWords: rightEdge, cut: window.cut, sharedAudio: window.sharedAudio, requireCrossing: true))
        let gap = try XCTUnwrap(probe.unexplainedGap)
        var audio = [Float](repeating: 0, count: window.samples.count)
        audio[32_000] = 1
        XCTAssertFalse(window.hasActiveSound(in: gap, clip: audio), "A click must not trigger extra decoding")
        audio.replaceSubrange(28_480..<34_880, with: repeatElement(0.1, count: 6_400))
        XCTAssertTrue(window.hasActiveSound(in: gap, clip: audio))
        let timed = leftEdge + [word("подписи", 9.78, 10.18)] + rightEdge
        let proposal = try XCTUnwrap(RecognitionBoundaryRepair.proposal(probe, unionWords: timed))
        XCTAssertNil(RecognitionBoundaryRepair.confirm(proposal, reread: "Потом проверили копию архива целиком."))
        let edit = try XCTUnwrap(RecognitionBoundaryRepair.confirm(proposal, reread: "Потом проверили подписи архива целиком."))
        let movedCut = try XCTUnwrap(window.retimedCut(try XCTUnwrap(edit.cut), left: first, right: second))
        let identities = [first.id, second.id]
        first.end = movedCut
        second.start = movedCut
        first.text = edit.left
        second.text = edit.right
        XCTAssertEqual(first.end, 110.18, accuracy: 1e-8)
        XCTAssertEqual(first.end, second.start)
        XCTAssertEqual(first.text, "Потом проверили подписи.")
        XCTAssertEqual(second.text, "архива целиком.")
        XCTAssertEqual([first.id, second.id], identities)
        XCTAssertEqual([first.audioFile, second.audioFile], ["meeting-remote.wav", "meeting-remote.wav"])
        XCTAssertEqual([first.speaker, second.speaker], [turns[0].speaker, turns[1].speaker])
    }

    func testWindowRequiresOneIdentifiableVoiceOnOneTrackAndKeepsLiveCommitFence() throws {
        let (first, second) = cleanBoundaryTurns()
        func window(_ right: TranscriptSegment, through: Double? = nil, recovered: Bool = false) -> RecognitionBoundaryWindow? {
            RecognitionBoundaryWindow(left: first, right: right,
                leftAudio: recovered ? 7..<10.12 : 7..<10, rightAudio: recovered ? 9.88..<13 : 10..<13,
                offset: 100, recovered: recovered, committableThrough: through)
        }
        let liveCut = LiveTranscriptionSchedule.safeBoundary(start: 100, proposed: 112, segments: [first, second])
        XCTAssertEqual(liveCut, 110)
        XCTAssertNil(window(second, through: liveCut))
        let valid = try XCTUnwrap(window(second, through: 113))
        let recovered = try XCTUnwrap(window(second, recovered: true))
        XCTAssertEqual(recovered.sharedAudio, 9.88..<10.12)
        XCTAssertNil(valid.retimedCut(10.8, left: first, right: second))
        var changed = second
        changed.embedding = nil
        XCTAssertNil(window(changed))
        changed.embedding = [0, 1, 0]
        XCTAssertNil(window(changed))
        changed.embedding = [Float.nan, 0, 0]
        XCTAssertNil(window(changed))
        changed.embedding = [1, 0]
        XCTAssertNil(window(changed))
        changed = second
        changed.speakerEvidenceIsMixed = true
        XCTAssertNil(window(changed))
        changed = second
        changed.audioFile = "meeting-mic.wav"
        XCTAssertNil(window(changed))
        changed = second
        changed.start = 109.9
        XCTAssertNil(window(changed))

        var interruption = TranscriptSegment(start: 108.5, end: 109, speaker: "Другой спикер", text: "Понятно.")
        interruption.audioFile = "meeting-mic.wav"
        let interrupted = [first, interruption, second]
        XCTAssertFalse(valid.isIsolated(left: 0, right: 2, in: interrupted, intervals: RecognitionTurnIntervals(interrupted)),
            "Competing speech can overlap a replay anchor without touching the actual cut")
    }

    func testModerateVoiceSimilarityPermitsOnlyCorroboratedRecoveredText() throws {
        var (first, second) = cleanBoundaryTurns()
        first.start = 105.1
        first.speaker = "Спикер 1"
        first.embeddingDuration = 4.9
        second.end = 114.28
        second.speaker = first.speaker
        second.embedding = [0.74, (1 - 0.74 * 0.74).squareRoot(), 0]
        second.embeddingDuration = 4.28
        func window(_ right: TranscriptSegment, recovered: Bool = true, textOnly: Bool = true) -> RecognitionBoundaryWindow? {
            RecognitionBoundaryWindow(left: first, right: right, leftAudio: 5.10..<10.12,
                rightAudio: 9.88..<14.28, offset: 100, recovered: recovered, committableThrough: nil,
                allowLegacyRecoveredTextOnly: textOnly)
        }
        let accepted = try XCTUnwrap(window(second))
        XCTAssertTrue(accepted.legacyRecoveredTextOnly)
        XCTAssertEqual(accepted.sharedAudio, 9.88..<10.12)
        XCTAssertNil(accepted.retimedCut(10.16, left: first, right: second))
        XCTAssertFalse(accepted.shouldReplay(preparing: true, hasBoundaryEvidence: false))
        XCTAssertTrue(accepted.shouldReplay(preparing: true, hasBoundaryEvidence: true))
        XCTAssertNil(window(second, recovered: false))
        XCTAssertNil(window(second, textOnly: false))
        var unsafe = second
        unsafe.speaker = "Спикер 2"
        XCTAssertNil(window(unsafe))
        unsafe = second
        unsafe.embedding = [0, 1, 0]
        XCTAssertNil(window(unsafe))
        unsafe = second
        unsafe.embeddingDuration = 2.99
        XCTAssertNil(window(unsafe))
        unsafe = second
        unsafe.speakerEvidenceIsMixed = true
        XCTAssertNil(window(unsafe))
        unsafe = second
        unsafe.start = 110.02
        XCTAssertNil(window(unsafe))

        let interruption = TranscriptSegment(start: 109.9, end: 110.25, speaker: "Спикер 2", text: "Контроль.")
        let turns = [first, interruption, second]
        XCTAssertFalse(accepted.isIsolated(left: 0, right: 2, in: turns, intervals: RecognitionTurnIntervals(turns)))
    }

    func testRecoveredReplayIsPreparedBeforeDeferredTextCanRevealADuplicate() throws {
        var (first, second) = cleanBoundaryTurns()
        first.text = "Мы сверили данные."
        second.text = "Дата уже совпадает."
        let window = try XCTUnwrap(RecognitionBoundaryWindow(left: first, right: second,
            leftAudio: 7..<10.12, rightAudio: 9.88..<13, offset: 100, recovered: true, committableThrough: nil))
        let leftEdge = [RecognitionTimedWord(text: "сверили", start: 9.2, end: 9.75),
                        RecognitionTimedWord(text: "данные", start: 9.75, end: 10.1)]
        let rightEdge = [RecognitionTimedWord(text: "данные", start: 9.89, end: 10.25),
                         RecognitionTimedWord(text: "уже", start: 10.3, end: 10.5)]
        let replay = [leftEdge[0], RecognitionTimedWord(text: "данные", start: 9.75, end: 10.22), rightEdge[1]]
        func duplicateEligible() -> Bool {
            RecognitionBoundaryOverlap.canRereadDuplicate(left: first.text, right: second.text,
                leftWords: leftEdge, rightWords: rightEdge, cut: window.cut, sharedAudio: window.sharedAudio)
        }
        XCTAssertFalse(duplicateEligible())
        XCTAssertTrue(window.shouldReplay(preparing: true, hasBoundaryEvidence: duplicateEligible()))
        XCTAssertFalse(window.shouldReplay(preparing: false, hasBoundaryEvidence: duplicateEligible()))
        second.text = "Данные уже совпадают."
        XCTAssertTrue(window.shouldReplay(preparing: false, hasBoundaryEvidence: duplicateEligible()))
        XCTAssertEqual(RecognitionBoundaryOverlap.revisedRight(left: first.text, right: second.text,
            leftWords: leftEdge, rightWords: rightEdge, unionWords: replay,
            cut: window.cut, sharedAudio: window.sharedAudio), "уже совпадают.")
        second.embedding = nil
        XCTAssertNil(RecognitionBoundaryWindow(left: first, right: second, leftAudio: 7..<10.12,
            rightAudio: 9.88..<13, offset: 100, recovered: true, committableThrough: nil))
    }

    private let overlapLeftText = "Команда собрала каталоги."
    private let overlapRightText = "Каталоги лежат на столе."
    private let overlapPrimary = "Команда собрала каталоги лежат на столе."

    private func recoveredCopy(_ start: Double, _ end: Double, name: String = "каталоги") -> RecognitionTimedWord {
        RecognitionTimedWord(text: name, start: start, end: end)
    }

    private func recoveredCopyRemoval(leftTarget: RecognitionTimedWord, rightTarget: RecognitionTimedWord,
                                      joint: [RecognitionTimedWord], reread: String,
                                      leftText: String? = nil, rightText: String? = nil,
                                      protectsToken: (String) -> Bool = { _ in false })
        -> RecognitionBoundaryOverlap.RecoveredDuplicateRemoval? {
        RecognitionBoundaryOverlap.recoveredDuplicate(left: leftText ?? overlapLeftText,
            right: rightText ?? overlapRightText,
            leftWords: [recoveredCopy(9.1, 9.62, name: "собрала"), leftTarget],
            rightWords: [rightTarget, recoveredCopy(10.43, 10.77, name: "лежат")],
            unionWords: joint, reread: reread, cut: 10, sharedAudio: 9.88..<10.12,
            protectsToken: protectsToken)
    }

    func testRecoveredDuplicateKeepsTheOriginalCopyWithTheExclusiveAcousticEdge() throws {
        let before = recoveredCopy(9.1, 9.62, name: "собрала")
        let after = recoveredCopy(10.43, 10.77, name: "лежат")
        let leftOwned = try XCTUnwrap(recoveredCopyRemoval(leftTarget: recoveredCopy(9.685, 10.045),
            rightTarget: recoveredCopy(9.96, 10.24), joint: [before, recoveredCopy(9.725, 10.125), after],
            reread: overlapPrimary))
        XCTAssertEqual(leftOwned.side, .right)
        XCTAssertEqual(leftOwned.text, "лежат на столе.")
        XCTAssertEqual(leftOwned.evidence.lowerBound, 8.98, accuracy: 1e-8)
        XCTAssertEqual(leftOwned.evidence.upperBound, 10.89, accuracy: 1e-8)

        let rightOwned = try XCTUnwrap(recoveredCopyRemoval(leftTarget: recoveredCopy(9.827, 10.12),
            rightTarget: recoveredCopy(9.96, 10.36), joint: [before, recoveredCopy(9.907, 10.347), after],
            reread: overlapPrimary))
        XCTAssertEqual(rightOwned.side, .left)
        XCTAssertEqual(rightOwned.text, "Команда собрала.")
    }

    func testRecoveredDuplicateNeedsTwoCoincidentLocalReadingsAndTwoUniquelyAnchoredJointReadings() {
        let before = recoveredCopy(9.1, 9.62, name: "собрала")
        let after = recoveredCopy(10.43, 10.77, name: "лежат")
        let left = recoveredCopy(9.685, 10.045), right = recoveredCopy(9.96, 10.24)
        let joint = [before, recoveredCopy(9.725, 10.125), after]
        XCTAssertNil(recoveredCopyRemoval(leftTarget: left, rightTarget: recoveredCopy(10.05, 10.30),
            joint: joint, reread: overlapPrimary))
        for reread in ["Команда собрала каталоги каталоги лежат на столе.", "Команда собрала книги лежат на столе.",
                       "Команда собрала вчера каталоги лежат на столе.", "Команда собрала каталоги лежат, лежат на столе."] {
            XCTAssertNil(recoveredCopyRemoval(leftTarget: left, rightTarget: right, joint: joint, reread: reread))
        }
        XCTAssertNil(recoveredCopyRemoval(leftTarget: left, rightTarget: right,
            joint: [before, recoveredCopy(9.725, 10.02), recoveredCopy(10.04, 10.28), after],
            reread: overlapPrimary))
        XCTAssertNil(recoveredCopyRemoval(leftTarget: left, rightTarget: right,
            joint: [before, recoveredCopy(9.82, 10.18), after], reread: overlapPrimary))
    }

    func testRecoveredDuplicatePreservesProtectedWordsAndAttachedPunctuation() {
        let before = recoveredCopy(9.1, 9.62, name: "собрала")
        let after = recoveredCopy(10.43, 10.77, name: "лежат")
        for token in ["да", "никогда", "тысяча", "1234"] {
            XCTAssertNil(recoveredCopyRemoval(leftTarget: recoveredCopy(9.685, 10.045, name: token),
                rightTarget: recoveredCopy(9.96, 10.24, name: token),
                joint: [before, recoveredCopy(9.725, 10.125, name: token), after],
                reread: "Команда собрала \(token) лежат на столе.",
                leftText: "Команда собрала \(token).", rightText: "\(token) лежат на столе."))
        }
        let left = recoveredCopy(9.685, 10.045), right = recoveredCopy(9.96, 10.24)
        let joint = [before, recoveredCopy(9.725, 10.125), after]
        XCTAssertNil(recoveredCopyRemoval(leftTarget: left, rightTarget: right, joint: joint, reread: overlapPrimary,
                                          protectsToken: { $0 == "каталоги" }))
        for rightText in ["«Каталоги» лежат на столе.", "Каталоги, лежат на столе."] {
            XCTAssertNil(recoveredCopyRemoval(leftTarget: left, rightTarget: right, joint: joint,
                                              reread: overlapPrimary, rightText: rightText))
        }
    }

    func testRecoveredDuplicateAllowsOnlyUncontestedEvidenceAndCannotMoveTheCut() throws {
        var (left, right) = cleanBoundaryTurns()
        left.start = 105.3
        left.embedding = nil
        right.end = 114.5
        right.speaker = "Другой спикер"
        let window = try XCTUnwrap(RecognitionBoundaryWindow(duplicateLeft: left, right: right,
            leftAudio: 5.3..<10.12, rightAudio: 9.88..<14.5, offset: 100))
        XCTAssertEqual(window.samples, 84_800..<232_000)
        XCTAssertNil(window.retimedCut(10.12, left: left, right: right))
        let distant = TranscriptSegment(start: 104.5, end: 105.42, speaker: "Третий", text: "Контроль.")
        let turns = [distant, left, right]
        let evidence = 8.98..<10.89
        XCTAssertTrue(window.isIsolated(left: 1, right: 2, in: turns, intervals: RecognitionTurnIntervals(turns),
                                        evidence: evidence))
        let interfering = TranscriptSegment(start: 109.9, end: 110.15, speaker: "Третий", text: "Контроль.")
        let overlapping = [left, interfering, right]
        XCTAssertFalse(window.isIsolated(left: 0, right: 2, in: overlapping,
            intervals: RecognitionTurnIntervals(overlapping), evidence: evidence))
        right.speakerEvidenceIsMixed = true
        XCTAssertNil(RecognitionBoundaryWindow(duplicateLeft: left, right: right,
            leftAudio: 5.3..<10.12, rightAudio: 9.88..<14.5, offset: 100))
    }

    private let left = [RecognitionTimedWord(text: "эти", start: 1.5, end: 1.9),
                        RecognitionTimedWord(text: "данные", start: 1.9, end: 2.15)]
    private let right = [RecognitionTimedWord(text: "данные", start: 2.0, end: 2.4),
                         RecognitionTimedWord(text: "уже", start: 2.4, end: 2.6)]
    private let whole = [RecognitionTimedWord(text: "эти", start: 1.5, end: 1.95),
                         RecognitionTimedWord(text: "данные", start: 1.95, end: 2.3),
                         RecognitionTimedWord(text: "уже", start: 2.3, end: 2.6)]

    private func resolve(_ words: [RecognitionTimedWord], leftText: String = "Все эти данные",
                         rightText: String = "Данные, уже готовы", shared: Range<Double> = 1.88..<2.12,
                         leftWords: [RecognitionTimedWord]? = nil, rightWords: [RecognitionTimedWord]? = nil) -> String? {
        RecognitionBoundaryOverlap.revisedRight(left: leftText, right: rightText,
            leftWords: leftWords ?? left, rightWords: rightWords ?? right, unionWords: words,
            cut: 2, sharedAudio: shared)
    }

    func testOnePhysicalWordCrossingTheCutIsRetainedOnce() {
        XCTAssertEqual(resolve(whole), "уже готовы")
    }

    func testTwoRealRepeatedWordsArePreserved() {
        let repeated = [whole[0], RecognitionTimedWord(text: "данные", start: 1.85, end: 2.05),
                        RecognitionTimedWord(text: "данные", start: 2.05, end: 2.3), whole[2]]
        XCTAssertNil(resolve(repeated))
        XCTAssertNil(RecognitionBoundaryOverlap.candidate(left: "Ну да", right: "Да, всё верно"))
    }

    func testSharedReplayCannotCollapseRepeatedNegation() {
        for (negative, before, after) in [("никогда", "сказали", "больше"), ("никакой", "просили", "помощи"),
                                          ("never", "said", "again")] {
            let leftText = "\(before) \(negative)."
            let rightText = "\(negative.capitalized) \(after)."
            let leftAnchor = RecognitionTimedWord(text: before, start: 1.5, end: 1.87)
            let rightAnchor = RecognitionTimedWord(text: after, start: 2.43, end: 2.6)
            let leftWords = [leftAnchor, RecognitionTimedWord(text: negative, start: 1.88, end: 2.13)]
            let rightWords = [RecognitionTimedWord(text: negative, start: 1.98, end: 2.42), rightAnchor]
            let collapsed = [leftAnchor, RecognitionTimedWord(text: negative, start: 1.90, end: 2.40), rightAnchor]
            XCTAssertFalse(RecognitionBoundaryOverlap.canRereadDuplicate(left: leftText, right: rightText,
                leftWords: leftWords, rightWords: rightWords, cut: 2, sharedAudio: 1.88..<2.12))
            XCTAssertNil(resolve(collapsed, leftText: leftText, rightText: rightText, leftWords: leftWords, rightWords: rightWords))
        }
        XCTAssertEqual(resolve(whole), "уже готовы")
    }

    func testRereadPreflightRequiresOneIdenticallyTimedWordAcrossTheCut() {
        XCTAssertTrue(RecognitionBoundaryOverlap.canRereadDuplicate(left: "Все эти данные", right: "Данные, уже готовы",
            leftWords: left, rightWords: right, cut: 2, sharedAudio: 1.88..<2.12))

        var differentAcousticWord = left
        differentAcousticWord[1] = RecognitionTimedWord(text: "объём", start: 1.9, end: 2.15)
        XCTAssertFalse(RecognitionBoundaryOverlap.canRereadDuplicate(left: "Все эти данные", right: "Данные, уже готовы",
            leftWords: differentAcousticWord, rightWords: right, cut: 2, sharedAudio: 1.88..<2.12))
        XCTAssertFalse(RecognitionBoundaryOverlap.canRereadDuplicate(left: "Все эти данные", right: "Данных уже готовы",
            leftWords: left, rightWords: right, cut: 2, sharedAudio: 1.88..<2.12))
        XCTAssertFalse(RecognitionBoundaryOverlap.canRereadDuplicate(left: "Все эти данные", right: "Данные, уже готовы",
            leftWords: left, rightWords: right, cut: 2, sharedAudio: 1..<2))
    }

    func testASeparateLaterOccurrenceIsNotRemoved() {
        let later = whole + [RecognitionTimedWord(text: "данные", start: 4, end: 4.5)]
        XCTAssertEqual(resolve(later, rightText: "Данные, уже готовы, данные проверены"), "уже готовы, данные проверены")
    }

    func testPunctuationAndCaseDoNotBecomePartOfTheWord() {
        XCTAssertEqual(resolve(whole, leftText: "Все эти «данные»", rightText: "«ДАННЫЕ», уже готовы"), "уже готовы")
        XCTAssertNil(resolve(whole, rightText: "Данных уже достаточно"))
    }

    func testCanonicalUnicodeFormsMatchWithoutFuzzySpelling() {
        XCTAssertEqual(RecognitionBoundaryOverlap.candidate(left: "Наш объём", right: "Объе\u{0308}м уже известен"), "объём")
        XCTAssertNil(RecognitionBoundaryOverlap.candidate(left: "Самым первым", right: "Первоу у нас нет"))
    }

    private func resolveSpelling(leftText: String, rightText: String, acoustic: String,
                                 unionSpellings: [String]) -> String? {
        var leftEvidence = left, rightEvidence = right
        leftEvidence[1] = RecognitionTimedWord(text: acoustic, start: 1.9, end: 2.15)
        rightEvidence[0] = RecognitionTimedWord(text: acoustic, start: 2, end: 2.4)
        let union = [whole[0]] + unionSpellings.map {
            RecognitionTimedWord(text: $0, start: 1.95, end: 2.3)
        } + [whole[2]]
        return resolve(union, leftText: leftText, rightText: rightText,
                       leftWords: leftEvidence, rightWords: rightEvidence)
    }

    func testOrthographyAndVocabularySpellingDoNotDuplicateOneSpokenWord() {
        for (vocabulary, written, acoustic) in [("", "отчёты", "отчеты"), ("отчеты", "отчеты", "отчёты")] {
            let leftText = TranscriptOrthography.normalize("Все эти отчеты", vocabulary: vocabulary)
            let rightText = TranscriptOrthography.normalize("Отчеты уже готовы", vocabulary: vocabulary)
            XCTAssertEqual(leftText, "Все эти " + written)
            XCTAssertEqual(resolveSpelling(leftText: leftText, rightText: rightText, acoustic: acoustic,
                                           unionSpellings: [acoustic]), "уже готовы")
        }
    }

    func testSharedReplayCannotCollapseRepeatedNumbersSpelledOutAsWords() {
        func word(_ text: String, _ start: Double, _ end: Double) -> RecognitionTimedWord {
            RecognitionTimedWord(text: text, start: start, end: end)
        }
        let before = word("насчитали", 1.5, 1.88)
        let after = word("деталей", 2.42, 2.8)
        let leftWords = [before, word("десять", 1.88, 2.13)]
        let rightWords = [word("десять", 1.98, 2.42), after]
        let collapsed = [before, word("десять", 1.9, 2.4), after]
        XCTAssertFalse(RecognitionBoundaryOverlap.canRereadDuplicate(
            left: "Насчитали десять.", right: "Десять деталей.", leftWords: leftWords,
            rightWords: rightWords, cut: 2, sharedAudio: 1.9..<2.2))
        XCTAssertNil(RecognitionBoundaryOverlap.revisedRight(
            left: "Насчитали десять.", right: "Десять деталей.", leftWords: leftWords,
            rightWords: rightWords, unionWords: collapsed, cut: 2, sharedAudio: 1.9..<2.2))
    }

    func testOrthographicComparisonPreservesAmbiguityAndRepetitions() {
        XCTAssertNil(resolveSpelling(leftText: "Эти озёра", rightText: "Озёра уже замёрзли", acoustic: "озера",
                                     unionSpellings: ["озера"]))
        XCTAssertNil(resolveSpelling(leftText: "Все эти отчёты", rightText: "Отчеты уже готовы", acoustic: "отчеты",
                                     unionSpellings: ["отчеты"]))
        XCTAssertNil(resolveSpelling(leftText: "Все эти отчёты", rightText: "Отчёты уже готовы", acoustic: "отчёты",
                                     unionSpellings: ["отчёты", "отчеты"]))
    }

    func testNeighboringAcousticWordsMayOmitOnlyUnambiguousYo() {
        var leftEvidence = left, rightEvidence = right, union = whole
        leftEvidence[0] = RecognitionTimedWord(text: "даёт", start: 1.5, end: 1.9)
        rightEvidence[1] = RecognitionTimedWord(text: "ещё", start: 2.4, end: 2.6)
        union[0] = RecognitionTimedWord(text: "дает", start: 1.5, end: 1.95)
        union[2] = RecognitionTimedWord(text: "еще", start: 2.3, end: 2.6)
        XCTAssertEqual(resolve(union, leftText: "Датчик даёт данные", rightText: "Данные ещё проверяют",
                               leftWords: leftEvidence, rightWords: rightEvidence), "ещё проверяют")
        leftEvidence[0] = RecognitionTimedWord(text: "берёт", start: 1.5, end: 1.9)
        union[0] = RecognitionTimedWord(text: "берет", start: 1.5, end: 1.95)
        XCTAssertNil(resolve(union, leftText: "Датчик берёт данные", rightText: "Данные ещё проверяют",
                             leftWords: leftEvidence, rightWords: rightEvidence))
    }

    func testMissingOrContradictoryAcousticEvidencePreservesText() {
        XCTAssertNil(resolve([]))
        XCTAssertNil(resolve(whole, leftWords: []))
        XCTAssertNil(resolve(whole, rightWords: [RecognitionTimedWord(text: "другие", start: 2, end: 2.4), right[1]]))
        var changed = whole
        changed[2] = RecognitionTimedWord(text: "ещё", start: 2.3, end: 2.6)
        XCTAssertNil(resolve(changed))
    }

    func testNoSharedAudioOrWordNotCrossingTheCutCannotTriggerRemoval() {
        XCTAssertNil(resolve(whole, shared: 3..<4))
        var changed = whole
        changed[1] = RecognitionTimedWord(text: "данные", start: 2.01, end: 2.3)
        XCTAssertNil(resolve(changed))
    }

    func testNumbersAndAttachedCompoundPartsAreNeverRemoved() {
        XCTAssertNil(RecognitionBoundaryOverlap.candidate(left: "Выросло до 2026", right: "2026% уже много"))
        XCTAssertNil(RecognitionBoundaryOverlap.candidate(left: "Город Санкт", right: "Санкт-Петербург уже подключён"))
        XCTAssertNil(RecognitionBoundaryOverlap.candidate(left: "Город Санкт-Петербург", right: "Петербург уже подключён"))
    }

    func testMultiwordQuotesAndBracketsKeepTheirOpeningPunctuation() {
        XCTAssertNil(resolve(whole, rightText: "«Данные уже готовы»"))
        XCTAssertNil(resolve(whole, rightText: "(Данные уже готовы)"))
        XCTAssertEqual(resolve(whole, rightText: "(Данные), уже готовы"), "уже готовы")
        XCTAssertEqual(resolve(whole, rightText: "\"Данные\", уже готовы"), "уже готовы")
    }

    func testSingleWordRepliesCannotDisappear() {
        XCTAssertNil(resolve(whole, rightText: "Данные"))
        XCTAssertNil(resolve(whole, leftText: "Данные"))
    }

    func testFixedDecoderOutputsMeasureBoundaryRereadGateWithoutChangingResults() {
        struct Fixture {
            let name: String
            let leftText: String
            let rightText: String
            let leftWords: [RecognitionTimedWord]
            let rightWords: [RecognitionTimedWord]
            let unionWords: [RecognitionTimedWord]
            let reread: String
            let expected: [String]
            let expectedReread: Bool
        }
        func word(_ text: String, _ start: Double, _ end: Double) -> RecognitionTimedWord {
            RecognitionTimedWord(text: text, start: start, end: end)
        }
        // All excerpts share the same genuine cut and 240 ms audio overlap.
        // Inputs are fixed synthetic decoder outputs, not meeting transcripts.
        let cut = 2.0, shared = 1.88..<2.12
        let fixtures = [
            Fixture(name: "confirmed duplicate", leftText: "Все эти данные", rightText: "Данные, уже готовы",
                leftWords: left, rightWords: right, unionWords: whole, reread: "",
                expected: ["Все эти данные", "уже готовы"], expectedReread: true),
            Fixture(name: "two separately spoken words", leftText: "Все эти данные", rightText: "Данные, уже готовы",
                leftWords: [left[0], word("данные", 1.85, 2.01)],
                rightWords: [word("данные", 2.02, 2.3), right[1]],
                unionWords: [whole[0], word("данные", 1.85, 2.01), word("данные", 2.02, 2.3), whole[2]],
                reread: "", expected: ["Все эти данные", "Данные, уже готовы"], expectedReread: true),
            Fixture(name: "ordinary repeated delivery", leftText: "Отправили новый отчёт", rightText: "Отчёт ещё проверяют",
                leftWords: [word("новый", 1.5, 1.8), word("отчёт", 1.85, 2.01)],
                rightWords: [word("отчёт", 2.02, 2.3), word("ещё", 2.3, 2.6)],
                unionWords: [word("новый", 1.5, 1.8), word("отчёт", 1.85, 2.01),
                    word("отчёт", 2.02, 2.3), word("ещё", 2.3, 2.6)],
                reread: "", expected: ["Отправили новый отчёт", "Отчёт ещё проверяют"], expectedReread: true),
            Fixture(name: "word outside shared audio", leftText: "Все эти данные", rightText: "«Данные», уже готовы",
                leftWords: [word("эти", 1.2, 1.5), word("данные", 1.6, 1.8)], rightWords: right,
                unionWords: [word("эти", 1.2, 1.5), word("данные", 1.6, 1.8), word("данные", 2.05, 2.3), whole[2]],
                reread: "", expected: ["Все эти данные", "«Данные», уже готовы"], expectedReread: false),
            Fixture(name: "different acoustic word", leftText: "Все эти данные", rightText: "Данные, уже готовы",
                leftWords: [left[0], word("объём", 1.9, 2.15)], rightWords: right, unionWords: whole,
                reread: "", expected: ["Все эти данные", "Данные, уже готовы"], expectedReread: false),
            Fixture(name: "clipped word repair", leftText: "Мы обещали первым.", rightText: "первоу реализацию.",
                leftWords: [word("обещали", 1.4, 1.9), word("пе", 1.9, 2.1)],
                rightWords: [word("первую", 2.1, 2.4), word("реализацию", 2.4, 2.9)],
                unionWords: [word("обещали", 1.4, 2.01), word("первую", 2.01, 2.4), word("реализацию", 2.4, 2.9)],
                reread: "Мы обещали первую реализацию.",
                expected: ["Мы обещали.", "первую реализацию."], expectedReread: true)
        ]
        var beforeCount = 0, afterCount = 0, changedResults = 0
        for fixture in fixtures {
            let candidate = RecognitionBoundaryOverlap.candidate(left: fixture.leftText, right: fixture.rightText)
            let duplicate = RecognitionBoundaryOverlap.canRereadDuplicate(left: fixture.leftText, right: fixture.rightText,
                leftWords: fixture.leftWords, rightWords: fixture.rightWords, cut: cut, sharedAudio: shared)
            let repair = RecognitionBoundaryRepair.probe(left: fixture.leftText, right: fixture.rightText,
                leftWords: fixture.leftWords, rightWords: fixture.rightWords, cut: cut, sharedAudio: shared)
            let before = candidate != nil || repair != nil
            let after = duplicate || repair != nil
            XCTAssertTrue(before, fixture.name)
            XCTAssertEqual(after, fixture.expectedReread, fixture.name)
            beforeCount += before ? 1 : 0
            afterCount += after ? 1 : 0
            func result(shouldReread: Bool, tryDuplicate: Bool) -> [String] {
                guard shouldReread else { return [fixture.leftText, fixture.rightText] }
                if tryDuplicate, let revised = RecognitionBoundaryOverlap.revisedRight(left: fixture.leftText,
                    right: fixture.rightText, leftWords: fixture.leftWords, rightWords: fixture.rightWords,
                    unionWords: fixture.unionWords, cut: cut, sharedAudio: shared) {
                    return [fixture.leftText, revised]
                }
                if let repair, let proposal = RecognitionBoundaryRepair.proposal(repair, unionWords: fixture.unionWords),
                   let revised = RecognitionBoundaryRepair.confirm(proposal, reread: fixture.reread) {
                    return [revised.left, revised.right]
                }
                return [fixture.leftText, fixture.rightText]
            }
            let old = result(shouldReread: before, tryDuplicate: candidate != nil)
            let new = result(shouldReread: after, tryDuplicate: duplicate)
            changedResults += old == new ? 0 : 1
            XCTAssertEqual(old, fixture.expected, fixture.name)
            XCTAssertEqual(new, fixture.expected, fixture.name)
        }
        XCTAssertEqual(beforeCount, 6)
        XCTAssertEqual(afterCount, 4)
        XCTAssertEqual(changedResults, 0)
        print("BOUNDARY_GATE_FIXED_OUTPUTS total=\(fixtures.count) before=\(beforeCount) after=\(afterCount) changedResults=\(changedResults)")
    }
}
