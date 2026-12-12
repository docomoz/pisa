import XCTest
@testable import PisaCore

final class RecognitionBoundaryOverlapTests: XCTestCase {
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
