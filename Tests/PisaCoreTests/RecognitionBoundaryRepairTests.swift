import XCTest
@testable import PisaCore

final class RecognitionBoundaryRepairTests: XCTestCase {
    private func word(_ text: String, _ start: Double, _ end: Double) -> RecognitionTimedWord {
        RecognitionTimedWord(text: text, start: start, end: end)
    }
    private var left: [RecognitionTimedWord] { [word("ноябре", 13.7, 14.1), word("обещали", 14.1, 15.0)] }
    private var right: [RecognitionTimedWord] { [word("Первую", 15.06, 15.45), word("реализацию", 15.45, 16.1)] }
    private var whole: [RecognitionTimedWord] {
        [word("обещали", 14.1, 15.02), word("первую", 15.02, 15.4), word("реализацию", 15.4, 16.1)]
    }
    private func probe(leftText: String = "В ноябре обещали первым.", rightText: String = "первоу реализацию, давай оставим.",
                       leftWords: [RecognitionTimedWord]? = nil, rightWords: [RecognitionTimedWord]? = nil) -> RecognitionBoundaryRepair.Probe? {
        RecognitionBoundaryRepair.probe(left: leftText, right: rightText,
            leftWords: leftWords ?? left, rightWords: rightWords ?? right,
            cut: 15, sharedAudio: 14.88..<15.12)
    }

    func testDifferentCorruptedFormsNeedIndependentWholeAudioAgreement() throws {
        let probe = try XCTUnwrap(probe())
        let proposal = try XCTUnwrap(RecognitionBoundaryRepair.proposal(probe, unionWords: whole))
        let result = try XCTUnwrap(RecognitionBoundaryRepair.confirm(proposal,
            reread: "В ноябре обещали первую реализацию, давай оставим."))
        XCTAssertEqual(result.left, "В ноябре обещали.")
        XCTAssertEqual(result.right, "первую реализацию, давай оставим.")
        XCTAssertNil(RecognitionBoundaryRepair.confirm(proposal, reread: "В ноябре обещали первым первую реализацию."))
        XCTAssertNil(RecognitionBoundaryRepair.confirm(proposal, reread: "В ноябре обещали другую реализацию."))
    }

    func testClippedAcousticPrefixNeedsACompleteWordFromBothWholeDecodes() throws {
        let left = [word("обещали", 14.396875, 14.916875), word("пе", 14.916875, 15.116875)]
        let right = [word("Первую", 15.1434375, 15.5034375), word("реализацию", 15.5034375, 16.2634375)]
        XCTAssertFalse(RecognitionBoundaryOverlap.canRereadDuplicate(left: "В ноябре обещали первым.",
            right: "первоу реализацию, давай оставим.", leftWords: left, rightWords: right,
            cut: 15.0234375, sharedAudio: 14.9034375..<15.1434375))
        let probe = try XCTUnwrap(RecognitionBoundaryRepair.probe(left: "В ноябре обещали первым.", right: "первоу реализацию, давай оставим.",
            leftWords: left, rightWords: right, cut: 15.0234375, sharedAudio: 14.9034375..<15.1434375))
        let whole = [word("обещали", 14.41031235, 15.05031221), word("первую", 15.05031221, 15.45031231), word("реализацию", 15.45031231, 16.09031265)]
        let proposal = try XCTUnwrap(RecognitionBoundaryRepair.proposal(probe, unionWords: whole))
        let revised = try XCTUnwrap(RecognitionBoundaryRepair.confirm(proposal, reread: "В ноябре обещали первую реализацию, давай оставим."))
        XCTAssertEqual(revised.left, "В ноябре обещали.")
        XCTAssertEqual(revised.right, "первую реализацию, давай оставим.")
        XCTAssertNil(RecognitionBoundaryRepair.probe(left: "В ноябре обещали первым.", right: "первоу реализацию, давай оставим.",
            leftWords: [left[0], word("не", 14.916875, 15.116875)], rightWords: right,
            cut: 15.0234375, sharedAudio: 14.9034375..<15.1434375))
    }

    func testActualWordOnTheLeftKeepsItsOwnershipAndOutsidePunctuation() throws {
        let probe = try XCTUnwrap(probe(leftText: "Да, в ноябре обещали первым!", rightText: "первоу реализацию; дальше — проверка."))
        let evidence = [word("обещали", 14.1, 14.9), word("первую", 14.9, 15.4), word("реализацию", 15.4, 16.1)]
        let proposal = try XCTUnwrap(RecognitionBoundaryRepair.proposal(probe, unionWords: evidence))
        let result = try XCTUnwrap(RecognitionBoundaryRepair.confirm(proposal, reread: "Да, в ноябре обещали первую реализацию; дальше — проверка."))
        XCTAssertEqual(result.left, "Да, в ноябре обещали первую!")
        XCTAssertEqual(result.right, "реализацию; дальше — проверка.")
    }

    func testConfidentDifferentAcousticWordsAndNamesAreNeverCombined() {
        XCTAssertNil(probe(leftWords: [word("обещали", 14, 14.6), word("первым", 14.6, 15.1)]))
        XCTAssertNil(RecognitionBoundaryRepair.probe(left: "Спросили Ивана", right: "Мария ответила сразу",
            leftWords: [word("Спросили", 14, 14.6), word("Ивана", 14.6, 15.1)],
            rightWords: [word("Мария", 14.95, 15.4), word("ответила", 15.4, 16)],
            cut: 15, sharedAudio: 14.88..<15.12))
    }

    func testActualRepetitionAndAmbiguousAnchorsArePreserved() throws {
        let probe = try XCTUnwrap(probe())
        let repeated = [whole[0], word("первую", 14.95, 15.2), word("первую", 15.2, 15.4), whole[2]]
        XCTAssertNil(RecognitionBoundaryRepair.proposal(probe, unionWords: repeated))
        XCTAssertNil(RecognitionBoundaryRepair.proposal(probe, unionWords: whole + whole))
        let proposal = try XCTUnwrap(RecognitionBoundaryRepair.proposal(probe, unionWords: whole))
        XCTAssertNil(RecognitionBoundaryRepair.confirm(proposal, reread: "Обещали первую реализацию. И снова обещали первую реализацию."))
    }

    func testNumbersCompoundsAndShortConfirmationsCannotBecomeCandidates() {
        XCTAssertNil(probe(leftText: "В ноябре обещали 2026"))
        XCTAssertNil(probe(rightText: "Санкт-Петербург уже подключён"))
        XCTAssertNil(RecognitionBoundaryRepair.probe(left: "Ну да", right: "Да всё верно", leftWords: left, rightWords: right,
            cut: 15, sharedAudio: 14.88..<15.12))
    }

    func testMissingEvidenceOrAWordOutsideSharedAudioCannotBeRepaired() throws {
        XCTAssertNil(probe(leftWords: []))
        let probe = try XCTUnwrap(probe())
        XCTAssertNil(RecognitionBoundaryRepair.proposal(probe, unionWords: []))
        let remote = [whole[0], word("первую", 15.3, 15.6), whole[2]]
        XCTAssertNil(RecognitionBoundaryRepair.proposal(probe, unionWords: remote))
        XCTAssertNil(RecognitionBoundaryRepair.probe(left: "Обещали первым", right: "первоу реализацию",
            leftWords: left, rightWords: right, cut: 15, sharedAudio: 16..<17))
    }

    func testBoundaryQuotesApostrophesAndHyphensAreNeverDamaged() {
        XCTAssertNil(probe(leftText: "В ноябре «обещали первым»"))
        XCTAssertNil(probe(rightText: "«первоу реализацию, давай оставим»"))
        XCTAssertNil(probe(leftText: "В ноябре обещали первым’"))
        XCTAssertNil(probe(leftText: "В ноябре обещали « первым »."))
        XCTAssertNil(probe(leftText: "В ноябре обещали « первым"))
        XCTAssertNil(probe(rightText: "первоу » реализацию, давай оставим."))
        XCTAssertNil(probe(leftText: "В ноябре обещали first's"))
        XCTAssertNil(probe(rightText: "первоу-реализацию давай оставим"))
    }

    func testBoundaryPairsFollowTheAudioFileAcrossInterleavedTracks() {
        var turns = (0..<5).map { TranscriptSegment(start: Double($0), end: Double($0 + 1), speaker: "Собеседники", text: "Реплика") }
        for (index, file) in ["remote.caf", "mic.caf", "remote.caf", "remote.caf", "mic.caf"].enumerated() {
            turns[index].audioFile = file
        }
        let pairs = RecognitionBoundaryRepair.adjacentPairs(turns)
        XCTAssertEqual(pairs.map { [$0.left, $0.right] }, [[0, 2], [2, 3], [1, 4]])
        // A non-recovered middle turn of the same file remains a barrier. The
        // integration's exact-gap check rejects it instead of jumping over it.
        XCTAssertFalse(pairs.contains { $0.left == 0 && $0.right == 3 })
    }

    func testRealShortWordsAreNotTreatedAsIncompletePrefixes() {
        for (short, complete) in [("да", "данные"), ("ну", "нужную"), ("не", "неверную"), ("ли", "лишнюю"), ("ко", "корректную"), ("те", "текущую"), ("we", "welcome")] {
            XCTAssertNil(RecognitionBoundaryRepair.probe(left: "Мы проверили данным", right: "данных версию после встречи",
                leftWords: [word("проверили", 14, 14.9), word(short, 14.9, 15.1)],
                rightWords: [word(complete, 15.05, 15.4), word("версию", 15.4, 16)],
                cut: 15, sharedAudio: 14.88..<15.12))
        }
    }

    func testEllipsisAttachedToTheRemovedTokenDoesNotBecomeLeadingText() throws {
        let probe = try XCTUnwrap(probe(rightText: "первоу… реализацию; дальше — проверка."))
        let evidence = [word("обещали", 14.1, 14.9), word("первую", 14.9, 15.4), word("реализацию", 15.4, 16.1)]
        let proposal = try XCTUnwrap(RecognitionBoundaryRepair.proposal(probe, unionWords: evidence))
        let result = try XCTUnwrap(RecognitionBoundaryRepair.confirm(proposal, reread: "Обещали первую реализацию; дальше — проверка."))
        XCTAssertEqual(result.right, "реализацию; дальше — проверка.")
    }

    func testOnlyTheConfirmedReplacementReceivesOrthographyAndVocabulary() throws {
        let probe = try XCTUnwrap(RecognitionBoundaryRepair.probe(left: "Мы еще получили отчетный.", right: "отчетом заказчика, все верно.",
            leftWords: [word("еще", 13.5, 14.4), word("получили", 14.4, 15)],
            rightWords: [word("отчет", 15.02, 15.4), word("заказчика", 15.4, 16)],
            cut: 15, sharedAudio: 14.88..<15.12))
        let proposal = try XCTUnwrap(RecognitionBoundaryRepair.proposal(probe, unionWords: [
            word("получили", 14.4, 15.02), word("отчет", 15.02, 15.4), word("заказчика", 15.4, 16)
        ]))
        for vocabulary in ["", "отчет"] {
            let spelling = SpokenVocabulary(vocabulary)
            let revised = try XCTUnwrap(RecognitionBoundaryRepair.confirm(proposal, reread: "Мы еще получили отчет заказчика, все верно.",
                normalizeReplacement: { token in
                XCTAssertEqual(token, "отчет")
                return TranscriptOrthography.normalize(spelling.apply(to: token), vocabulary: vocabulary)
            }))
            XCTAssertEqual(revised.left, "Мы еще получили.")
            XCTAssertEqual(revised.right, (vocabulary.isEmpty ? "отчёт" : "отчет") + " заказчика, все верно.")
        }
        var calls = 0
        XCTAssertNil(RecognitionBoundaryRepair.confirm(proposal, reread: "Мы еще получили документ заказчика.") { token in
            calls += 1
            return token
        })
        XCTAssertEqual(calls, 0)
    }

    func testUnanchoredOrDifferentFullContextEvidenceIsRejected() throws {
        let probe = try XCTUnwrap(probe())
        XCTAssertNil(RecognitionBoundaryRepair.proposal(probe, unionWords: [whole[0], whole[1], word("версию", 15.4, 16)]))
        let proposal = try XCTUnwrap(RecognitionBoundaryRepair.proposal(probe, unionWords: whole))
        XCTAssertNil(RecognitionBoundaryRepair.confirm(proposal, reread: "Обещали первую полную реализацию."))
    }

    private var clippedLeft: [RecognitionTimedWord] {
        [word("сняли", 14.2, 14.68), word("блок", 14.73, 14.88), word("иру", 14.88, 15)]
    }

    private var clippedRight: [RecognitionTimedWord] {
        [word("ющие", 15, 15.13), word("сборки", 15.15, 15.51)]
    }

    private var crossingWords: [RecognitionTimedWord] {
        [word("сняли", 14.21, 14.69), word("блокирующие", 14.72, 15.14), word("сборки", 15.16, 15.52)]
    }

    private func crossingProbe(left: String = "На стенде мы сняли блок иру.", right: String = "ющие сборки, как договорились.",
                               leftWords: [RecognitionTimedWord]? = nil, rightWords: [RecognitionTimedWord]? = nil,
                               protectsToken: (String) -> Bool = { _ in false }) -> RecognitionBoundaryRepair.Probe? {
        RecognitionBoundaryRepair.probe(left: left, right: right, leftWords: leftWords ?? clippedLeft,
            rightWords: rightWords ?? clippedRight, cut: 15, sharedAudio: 13..<17,
            requireCrossing: true, protectsToken: protectsToken)
    }

    func testNonOverlappingExcerptsCanBothMissTheCrossingWord() throws {
        let probe = try XCTUnwrap(crossingProbe())
        let proposal = try XCTUnwrap(RecognitionBoundaryRepair.proposal(probe, unionWords: crossingWords))
        let revised = try XCTUnwrap(RecognitionBoundaryRepair.confirm(proposal, reread: "На стенде мы сняли блокирующие сборки, как договорились."))
        XCTAssertEqual(revised.left, "На стенде мы сняли блокирующие.")
        XCTAssertEqual(revised.right, "сборки, как договорились.")
        XCTAssertEqual(revised.cut, 15.14)
    }

    func testMissingWordCanBeRestoredOnTheSideThatContainsMostOfIt() throws {
        let probe = try XCTUnwrap(crossingProbe(left: "На стенде мы сняли.", right: "Сборки, как договорились.",
            leftWords: [word("сняли", 14.37, 14.86)], rightWords: [word("Сборки", 15.35, 15.69)]))
        XCTAssertEqual(probe.unexplainedGap, 14.86..<15.35)
        XCTAssertNil(crossingProbe(left: "На стенде мы сняли.", right: "Сборки, как договорились.",
            leftWords: [word("сняли", 14.37, 14.96)], rightWords: [word("Сборки", 15.04, 15.69)]))
        let heard = [word("сняли", 14.38, 14.88), word("блокирующие", 14.92, 15.3), word("сборки", 15.31, 15.73)]
        let proposal = try XCTUnwrap(RecognitionBoundaryRepair.proposal(probe, unionWords: heard))
        let revised = try XCTUnwrap(RecognitionBoundaryRepair.confirm(proposal, reread: "На стенде мы сняли блокирующие сборки, как договорились."))
        XCTAssertEqual(revised.left, "На стенде мы сняли.")
        XCTAssertEqual(revised.right, "блокирующие Сборки, как договорились.")
        XCTAssertEqual(revised.cut, 14.92)
    }

    func testTimingConflictsKeepTheOriginalBoundary() throws {
        let probe = try XCTUnwrap(crossingProbe())
        let before = crossingWords[0], after = crossingWords[2]
        XCTAssertNil(RecognitionBoundaryRepair.proposal(probe, unionWords: [before, word("блокирующие", 14.74, 15.02), after]))
        XCTAssertNil(RecognitionBoundaryRepair.proposal(probe, unionWords: [before, word("блокирующие", 15.01, 15.14), after]))
        XCTAssertNil(RecognitionBoundaryRepair.proposal(probe, unionWords: [word("сняли", 13.8, 14.71), crossingWords[1], after]))
        XCTAssertNil(RecognitionBoundaryRepair.proposal(probe, unionWords: [before, crossingWords[1], word("сборки", 15.11, 15.52)]))
        XCTAssertNil(RecognitionBoundaryRepair.proposal(probe, unionWords: crossingWords + [word("заметка", 14.9, 15.08)]))
        let earlierWord = try XCTUnwrap(crossingProbe(leftWords: [
            word("сняли", 14, 14.36), word("блок", 14.37, 14.77), word("иру", 14.78, 15)
        ]))
        XCTAssertNil(RecognitionBoundaryRepair.proposal(earlierWord, unionWords: [
            word("сняли", 14, 14.36), crossingWords[1], after
        ]))
    }

    func testWordsThatSoundDifferentRequireIndependentAgreement() throws {
        let probe = try XCTUnwrap(crossingProbe(left: "На стенде мы сняли замок.", right: "серые сборки.",
            leftWords: [clippedLeft[0], word("замка", 14.71, 15)],
            rightWords: [word("серой", 15, 15.14), clippedRight[1]]))
        let proposal = try XCTUnwrap(RecognitionBoundaryRepair.proposal(probe, unionWords: crossingWords))
        for reread in ["Мы сняли замок, серые сборки.", "Мы сняли блокирующие старые сборки.",
                       "Мы сняли. Блокирующие сборки.", "Сняли блокирующие сборки и снова сняли блокирующие сборки.",
                       "Мы сняли блокирующие блокирующие сборки."] {
            XCTAssertNil(RecognitionBoundaryRepair.confirm(proposal, reread: reread))
        }
        XCTAssertNil(RecognitionBoundaryRepair.proposal(probe, unionWords: [
            clippedLeft[0], word("замок", 14.69, 14.97), word("серые", 15.02, 15.14), clippedRight[1]
        ]))
        let bothAgreed = try XCTUnwrap(crossingProbe(left: "На стенде мы сняли замок.", right: "серые сборки.",
            leftWords: [clippedLeft[0], word("замок", 14.71, 15)],
            rightWords: [word("серые", 15, 15.14), clippedRight[1]]))
        XCTAssertNil(RecognitionBoundaryRepair.proposal(bothAgreed, unionWords: crossingWords))
    }

    func testProtectionAndRepetitionAreCheckedInTheDisplayedAndAcousticWords() throws {
        let original = try XCTUnwrap(crossingProbe(protectsToken: { $0 == "блок" }))
        XCTAssertNil(RecognitionBoundaryRepair.proposal(original, unionWords: crossingWords))
        let forbidden = [
            crossingProbe(left: "Мы сняли блок блок."),
            crossingProbe(left: "Мы сняли блок не."),
            crossingProbe(left: "Мы сняли блок нельзя."),
            crossingProbe(left: "Мы сняли блок никогда."),
            crossingProbe(left: "Мы сняли блок без."),
            crossingProbe(left: "Мы сняли блок Chrome."),
            crossingProbe(left: "Мы сняли блок, иру."),
            crossingProbe(left: "Мы сняли блок «иру»."),
            crossingProbe(right: "ующие, сборки."),
            crossingProbe(leftWords: [clippedLeft[0], word("не", 14.88, 15)]),
            crossingProbe(leftWords: [clippedLeft[0], word("угу", 14.88, 15)]),
            crossingProbe(leftWords: [clippedLeft[0], clippedLeft[1], word("блок", 14.88, 15)])
        ]
        for alternative in forbidden {
            if let alternative {
                XCTAssertNil(RecognitionBoundaryRepair.proposal(alternative, unionWords: crossingWords))
            }
        }
    }

    func testAnAlreadyCorrectWordOnlyNeedsItsAudioBoundaryMoved() throws {
        let probe = try XCTUnwrap(crossingProbe(left: "Мы сняли  блокирующие.", right: "сборки, как договорились.",
            leftWords: [clippedLeft[0], word("блокирующие", 14.72, 15)],
            rightWords: [clippedRight[1]]))
        let proposal = try XCTUnwrap(RecognitionBoundaryRepair.proposal(probe, unionWords: crossingWords))
        let revised = try XCTUnwrap(RecognitionBoundaryRepair.confirm(proposal, reread: "Мы сняли блокирующие сборки, как договорились."))
        XCTAssertEqual(revised.left, "Мы сняли  блокирующие.")
        XCTAssertEqual(revised.right, "сборки, как договорились.")
        XCTAssertEqual(revised.cut, 15.14)
    }

    func testWiderReadsCannotReplaceAnAgreedWordWhenTheOtherSideIsEmpty() throws {
        let probe = try XCTUnwrap(crossingProbe(left: "Мы сняли старые.", right: "сборки.",
            leftWords: [clippedLeft[0], word("старые", 14.72, 15)], rightWords: [clippedRight[1]]))
        let heard = [crossingWords[0], word("свежие", 14.72, 15.14), crossingWords[2]]
        XCTAssertNil(RecognitionBoundaryRepair.proposal(probe, unionWords: heard))
    }

    func testLegacyTextOnlyRepairRequiresTheWholeWordInItsOwningExcerpt() throws {
        let left = [word("подготовила", 8.82, 9.52), word("каталог", 9.86, 10.08)]
        let right = [word("каталог", 9.95, 10.21), word("проектов", 10.26, 10.62)]
        let probe = try XCTUnwrap(RecognitionBoundaryRepair.probe(left: "Команда подготовила каталогом.",
            right: "Каталога проектов к пятнице.", leftWords: left, rightWords: right,
            cut: 10, sharedAudio: 9.88..<10.12))
        let timed = [left[0], word("каталог", 9.87, 10.23), right[1]]
        let proposal = try XCTUnwrap(RecognitionBoundaryRepair.proposal(probe, unionWords: timed))
        XCTAssertTrue(RecognitionBoundaryRepair.preservesLegacyOwnership(proposal, leftWords: left, rightWords: right))
        let revised = try XCTUnwrap(RecognitionBoundaryRepair.confirm(proposal,
            reread: "Команда подготовила каталог проектов к пятнице."))
        XCTAssertEqual(revised.left, "Команда подготовила каталог.")
        XCTAssertEqual(revised.right, "проектов к пятнице.")
        XCTAssertNil(revised.cut)
        XCTAssertNil(RecognitionBoundaryRepair.confirm(proposal, reread: "Команда подготовила архив проектов к пятнице."))

        let borrowingPadding = [left[0], word("каталог", 10.01, 10.10)]
        XCTAssertFalse(RecognitionBoundaryRepair.preservesLegacyOwnership(proposal, leftWords: borrowingPadding, rightWords: right))
        let wordInOtherExcerpt = [left[0], word("каталога", 9.86, 10.08)]
        XCTAssertFalse(RecognitionBoundaryRepair.preservesLegacyOwnership(proposal, leftWords: wordInOtherExcerpt, rightWords: right))
    }

    func testLiteralPrefixAtCutCanBeCompletedWithoutRemovingASeparateWord() throws {
        let left = [word("записали", 0.52, 1.08), word("подробно", 1.08, 1.44)]
        let right = [word("важного", 1.92, 2.32), word("разговора", 2.32, 2.84)]
        let union = [word("записали", 0.52, 1.16), word("подробности", 1.16, 1.80), word("важного", 1.80, 2.28)]
        func probe(_ words: [RecognitionTimedWord]) -> RecognitionBoundaryRepair.Probe? {
            RecognitionBoundaryRepair.probe(left: "Вчера записали подробно.", right: "Важного разговора вместе.",
                leftWords: words, rightWords: right, cut: 1.48, sharedAudio: 0..<3.48, requireCrossing: true)
        }
        let evidence = try XCTUnwrap(probe(left))
        let gap = try XCTUnwrap(evidence.unexplainedGap)
        XCTAssertEqual(gap.lowerBound, 1.44, accuracy: 1e-8)
        XCTAssertEqual(gap.upperBound, 1.92, accuracy: 1e-8)
        let proposal = try XCTUnwrap(RecognitionBoundaryRepair.proposal(evidence, unionWords: union))
        let replay = "Вчера записали подробности важного разговора вместе."
        let revised = try XCTUnwrap(RecognitionBoundaryRepair.confirm(proposal, reread: replay,
            acousticText: replay, allowsLowercasing: { $0 == "важного" }))
        XCTAssertEqual(revised.left, "Вчера записали подробности")
        XCTAssertEqual(revised.right, "важного разговора вместе.")
        XCTAssertEqual(revised.cut, 1.8)
        XCTAssertNil(RecognitionBoundaryRepair.confirm(proposal, reread: "Вчера записали историю важного разговора вместе."))
        let separatePrefix = [word("записали", 0.52, 0.95), word("подробно", 0.99, 1.25)]
        XCTAssertNil(probe(separatePrefix).flatMap { RecognitionBoundaryRepair.proposal($0, unionWords: union) })
    }

    func testLiteralPrefixDoesNotDuplicateTheWholeWordAlreadyHeardOnTheRight() throws {
        let left = [word("обсудили", 0.60, 1.04), word("фото", 1.04, 1.29)]
        let right = [word("Фотографии", 1.29, 1.81), word("нового", 1.89, 2.13)]
        let union = [word("обсудили", 0.60, 1.12), word("фотографии", 1.12, 1.80), word("нового", 1.84, 2.12)]
        let probe = try XCTUnwrap(RecognitionBoundaryRepair.probe(left: "Коллеги обсудили фото.",
            right: "Фотографии нового маршрута.", leftWords: left, rightWords: right,
            cut: 1.29, sharedAudio: 0..<3.29, requireCrossing: true))
        let proposal = try XCTUnwrap(RecognitionBoundaryRepair.proposal(probe, unionWords: union))
        let replay = "Коллеги обсудили фотографии нового маршрута."
        let revised = try XCTUnwrap(RecognitionBoundaryRepair.confirm(proposal, reread: replay, acousticText: replay))
        XCTAssertEqual(revised.left, "Коллеги обсудили")
        XCTAssertEqual(revised.right, "Фотографии нового маршрута.")
        XCTAssertEqual(revised.cut, 1.12)
        XCTAssertNil(RecognitionBoundaryRepair.confirm(proposal, reread: "Коллеги обсудили фото и фотографии нового маршрута."))
    }

    func testOnlyBothContinuousRereadsCanUndoTheInsertedSentenceBreakAndCapitalization() throws {
        let leftWords = [word("сняли", 14.37, 14.86)]
        let rightWords = [word("Сборки", 15.35, 15.69)]
        let heard = [word("сняли", 14.38, 14.88), word("блокирующие", 14.92, 15.30), word("сборки", 15.31, 15.73)]
        let reading = "На стенде мы сняли блокирующие сборки, как договорились."
        let probe = try XCTUnwrap(crossingProbe(left: "На стенде мы сняли.", right: "Сборки, как договорились.",
            leftWords: leftWords, rightWords: rightWords))
        let proposal = try XCTUnwrap(RecognitionBoundaryRepair.proposal(probe, unionWords: heard))
        let edits = try XCTUnwrap(RecognitionBoundaryRepair.confirm(proposal, reread: reading, acousticText: reading,
            allowsLowercasing: { $0 == "сборки" }))
        XCTAssertEqual(edits.left, "На стенде мы сняли")
        XCTAssertEqual(edits.right, "блокирующие сборки, как договорились.")
        let confirmedPeriod = try XCTUnwrap(RecognitionBoundaryRepair.confirm(proposal, reread: reading,
            acousticText: "На стенде мы сняли. Блокирующие сборки, как договорились.",
            allowsLowercasing: { _ in true }))
        XCTAssertEqual(confirmedPeriod.left, "На стенде мы сняли.")
        XCTAssertEqual(confirmedPeriod.right, "блокирующие Сборки, как договорились.")
        let nameOrSpelling = try XCTUnwrap(crossingProbe(left: "На стенде мы сняли.", right: "Сборки, как договорились.",
            leftWords: leftWords, rightWords: rightWords, protectsToken: { $0 == "сборки" }))
        let protected = try XCTUnwrap(RecognitionBoundaryRepair.proposal(nameOrSpelling, unionWords: heard))
        let originalCase = try XCTUnwrap(RecognitionBoundaryRepair.confirm(protected, reread: reading, acousticText: reading,
            allowsLowercasing: { _ in true }))
        XCTAssertEqual(originalCase.right, "блокирующие Сборки, как договорились.")
    }

    func testUnanimousWiderReadsCannotEraseOrIntroduceNegation() {
        let source = crossingProbe(left: "Он отметил никакой.", right: "помощи ждать не стоит.",
            leftWords: [word("отметил", 14.2, 14.68), word("какой", 14.72, 15)],
            rightWords: [word("помощи", 15.15, 15.51)])
        let withoutNegation = [word("отметил", 14.21, 14.69), word("другой", 14.72, 15.14), word("помощи", 15.16, 15.52)]
        XCTAssertNil(source.flatMap { RecognitionBoundaryRepair.proposal($0, unionWords: withoutNegation) })

        let fragments = crossingProbe(left: "Он отметил дру.", right: "гой помощи ждать не стоит.",
            leftWords: [word("отметил", 14.2, 14.68), word("дру", 14.72, 15)],
            rightWords: [word("гой", 15, 15.13), word("помощи", 15.15, 15.51)])
        let withNegation = [withoutNegation[0], word("никакой", 14.72, 15.14), withoutNegation[2]]
        XCTAssertNil(fragments.flatMap { RecognitionBoundaryRepair.proposal($0, unionWords: withNegation) })
    }

    func testWiderReadsCannotEraseOrIntroduceNumbersSpelledOutAsWords() throws {
        let right = [word("ющие", 15, 15.14), clippedRight[1]]
        let displayed = crossingProbe(left: "На стенде мы сняли два.", right: "быстрые сборки.",
            leftWords: [clippedLeft[0], word("бло", 14.72, 15)], rightWords: right)
        let acoustic = crossingProbe(left: "На стенде мы сняли бло.", right: "быстрые сборки.",
            leftWords: [clippedLeft[0], word("два", 14.72, 15)], rightWords: right)
        for probe in [displayed, acoustic] {
            XCTAssertNil(probe.flatMap { RecognitionBoundaryRepair.proposal($0, unionWords: crossingWords) })
        }

        let gap = try XCTUnwrap(crossingProbe(left: "На стенде мы сняли.", right: "Сборки.",
            leftWords: [word("сняли", 14.37, 14.86)], rightWords: [word("Сборки", 15.35, 15.69)]))
        let heard = [word("сняли", 14.38, 14.88), word("тридцать", 14.92, 15.3), word("сборки", 15.31, 15.73)]
        XCTAssertNil(RecognitionBoundaryRepair.proposal(gap, unionWords: heard))
    }

    func testAnAgreedWordStaysInItsTurnEvenWhenMostOfItCrossesTheCut() throws {
        let next = word("сборки", 15.31, 15.74)
        let probe = try XCTUnwrap(crossingProbe(left: "Мы сняли  блокирующие.", right: "сборки.",
            leftWords: [clippedLeft[0], word("блокирующие", 14.88, 15)], rightWords: [next]))
        let heard = [crossingWords[0], word("блокирующие", 14.87, 15.3), next]
        let proposal = try XCTUnwrap(RecognitionBoundaryRepair.proposal(probe, unionWords: heard))
        let revised = try XCTUnwrap(RecognitionBoundaryRepair.confirm(proposal, reread: "Мы сняли блокирующие сборки."))
        XCTAssertEqual(revised.cut, 15.3)
        XCTAssertEqual(revised.left, "Мы сняли  блокирующие.")
        XCTAssertEqual(revised.right, "сборки.")
    }

    func testTwoMatchingClippedWordsCanBeALegitimateRepetition() throws {
        let left = [clippedLeft[0], word("блокирующие", 14.72, 15)]
        let right = [word("блокирующие", 15, 15.14), clippedRight[1]]
        // Even both wider reads could collapse the two occurrences.
        if let probe = crossingProbe(left: "Мы сняли блокирующие.", right: "Блокирующие сборки.",
            leftWords: left, rightWords: right) {
            XCTAssertNil(RecognitionBoundaryRepair.proposal(probe, unionWords: crossingWords))
        }
    }

    func testCommaAfterAFragmentStaysWithTheRestoredWord() throws {
        let probe = try XCTUnwrap(crossingProbe(left: "Мы сняли бло.", right: "кирующие, сборки.",
            leftWords: [word("сняли", 14.37, 14.86), word("бло", 14.93, 15)],
            rightWords: [word("кирующие", 15, 15.25), word("сборки", 15.35, 15.69)]))
        let heard = [word("сняли", 14.38, 14.88), word("блокирующие", 14.92, 15.3), word("сборки", 15.31, 15.73)]
        let proposal = try XCTUnwrap(RecognitionBoundaryRepair.proposal(probe, unionWords: heard))
        let revised = try XCTUnwrap(RecognitionBoundaryRepair.confirm(proposal, reread: "Мы сняли блокирующие, сборки."))
        XCTAssertEqual(revised.left, "Мы сняли.")
        XCTAssertEqual(revised.right, "блокирующие, сборки.")
        XCTAssertEqual(revised.cut, 14.92)
    }
}
