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

    func testPrependAndCombiningPrefixesDoNotCrashAndRespectBoundaries() {
        XCTAssertNil(RecognitionBoundaryOverlap.candidate(left: "Все эти \u{0600}данные", right: "\u{0600}данные, уже готовы"))
        XCTAssertNil(RecognitionBoundaryOverlap.candidate(left: "Все эти !\u{FF9E}данные", right: "!\u{FF9E}данные, уже готовы"))
        XCTAssertEqual(RecognitionBoundaryOverlap.candidate(left: "\u{0600}эти данные", right: "данные, уже готовы"), "данные")
        XCTAssertEqual(RecognitionBoundaryOverlap.candidate(left: "!\u{FF9E} эти данные", right: "данные, уже готовы"), "данные")
    }
}
