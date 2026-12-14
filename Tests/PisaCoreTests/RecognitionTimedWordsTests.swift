import XCTest
@testable import PisaCore

final class RecognitionTimedWordsTests: XCTestCase {
    func testIsolatedWordTimesAreStoredRelativeToThePaddedAudio() {
        let evidence = RecognitionAcousticResult(text: "Мы здесь.", words: [
            .init(text: "Мы", start: 0, end: 0.125), .init(text: "здесь", start: 0.125, end: 0.75)])
        let shifted = evidence.offsettingWords(by: 0.25)
        XCTAssertEqual(shifted.text, evidence.text)
        XCTAssertEqual(shifted.words, [.init(text: "Мы", start: 0.25, end: 0.375),
                                       .init(text: "здесь", start: 0.375, end: 1)])
        XCTAssertEqual(evidence.offsettingWords(by: 0).words, evidence.words)
    }

    func testSentencePieceAndPunctuationMatchOriginalWords() {
        let words = RecognitionTimedWords.map(text: "Привет, мир!", tokens: ["▁При", "вет", ",", "▁мир", "!"],
            timestamps: [0.1, 0.3, 0.5, 0.7, 1.1], duration: 1.3)
        XCTAssertEqual(words.map(\.text), ["Привет", "мир"])
        XCTAssertEqual(words[0].start, 0.1, accuracy: 0.0001)
        XCTAssertEqual(words[0].end, 0.5, accuracy: 0.0001)
        XCTAssertEqual(words[1].start, 0.7, accuracy: 0.0001)
        XCTAssertEqual(words[1].end, 1.1, accuracy: 0.0001)
    }

    func testOneTokenWithTwoWordsUsesConservativeSharedTiming() {
        let words = RecognitionTimedWords.map(text: "да нет", tokens: ["▁да▁нет"], timestamps: [0.2], duration: 1)
        XCTAssertEqual(words.map(\.text), ["да", "нет"])
        XCTAssertTrue(words.allSatisfy { $0.start == 0.2 && $0.end == 1 })
    }

    func testMismatchMissingAndInvalidTimingFailClosed() {
        XCTAssertTrue(RecognitionTimedWords.map(text: "другая речь", tokens: ["▁да"], timestamps: [0], duration: 1).isEmpty)
        XCTAssertTrue(RecognitionTimedWords.map(text: "да", tokens: ["▁да"], timestamps: [], duration: 1).isEmpty)
        XCTAssertTrue(RecognitionTimedWords.map(text: "да", tokens: ["▁да"], timestamps: [.nan], duration: 1).isEmpty)
        XCTAssertTrue(RecognitionTimedWords.map(text: "да нет", tokens: ["▁да", "▁нет"], timestamps: [0.8, 0.2], duration: 1).isEmpty)
    }

    func testOutOfRangeTimestampsAreClamped() {
        let words = RecognitionTimedWords.map(text: "да нет", tokens: ["▁да", "▁нет"], timestamps: [-1, 2], duration: 1)
        XCTAssertEqual(words.map(\.start), [0, 1])
        XCTAssertEqual(words.map(\.end), [1, 1])
    }

    func testMapParakeetTokensHandlesMixedLanguageZeroDurationAndPauses() {
        let mixed = RecognitionTimedWords.mapParakeetTokens(
            text: "Enterprise ориентированный продукт!",
            tokens: [
                ("▁Enter", 0.10, 0.10),
                ("prise", 0.10, 0.10),
                ("▁ориентированный", 0.45, 0.90),
                ("▁продукт", 2.10, 2.50),
                ("!", 2.50, 2.52)
            ],
            duration: 3.0
        )
        XCTAssertEqual(mixed.map(\.text), ["Enterprise", "ориентированный", "продукт"])
        XCTAssertEqual(mixed[0].start, 0.10, accuracy: 1e-6)
        XCTAssertEqual(mixed[0].end, 0.14, accuracy: 1e-6)
        XCTAssertEqual(mixed[1].start, 0.45, accuracy: 1e-6)
        // Pause before "продукт" at 2.10 must NOT stretch "ориентированный" end beyond TDT end 0.90.
        XCTAssertEqual(mixed[1].end, 0.90, accuracy: 1e-6)
        XCTAssertEqual(mixed[2].start, 2.10, accuracy: 1e-6)
        XCTAssertEqual(mixed[2].end, 2.50, accuracy: 1e-6)

        let apostrophe = RecognitionTimedWords.mapParakeetTokens(
            text: "Mindbox и Retail Rocket с 2ГИС'ом",
            tokens: [
                ("▁Mind", 0.1, 0.2), ("box", 0.2, 0.4),
                ("▁и", 0.45, 0.50),
                ("▁Retail", 0.55, 0.8),
                ("▁Rocket", 0.85, 1.1),
                ("▁с", 1.15, 1.2),
                ("▁2", 1.25, 1.3), ("ГИС", 1.3, 1.5), ("'", 1.5, 1.5), ("ом", 1.5, 1.65)
            ],
            duration: 2.0
        )
        XCTAssertEqual(apostrophe.map(\.text), ["Mindbox", "и", "Retail", "Rocket", "с", "2ГИС'ом"])
        XCTAssertEqual(apostrophe.last?.start ?? -1, 1.25, accuracy: 1e-6)
        XCTAssertEqual(apostrophe.last?.end ?? -1, 1.65, accuracy: 1e-6)

        // Same-frame zero-duration adjacent words keep monotonic bounds without exceeding nextWord.start.
        let sameFrame = RecognitionTimedWords.mapParakeetTokens(
            text: "а б",
            tokens: [("▁а", 0.50, 0.50), ("▁б", 0.50, 0.50)],
            duration: 1.0
        )
        XCTAssertEqual(sameFrame[0].start, 0.50, accuracy: 1e-6)
        XCTAssertEqual(sameFrame[0].end, 0.50, accuracy: 1e-6)
        XCTAssertEqual(sameFrame[1].start, 0.50, accuracy: 1e-6)
        XCTAssertEqual(sameFrame[1].end, 0.54, accuracy: 1e-6)
    }

    func testProjectWindowToTurnsKeepsBoundaryWordWholeAndSyncsGigaAM() {
        let turns: [Range<Double>] = [0.0..<4.0, 4.0..<8.0]
        let primaryText = "Мы взяли вариант подороже и быстрее."
        let primaryWords: [RecognitionTimedWord] = [
            .init(text: "Мы", start: 0.2, end: 0.4),
            .init(text: "взяли", start: 0.5, end: 1.0),
            .init(text: "вариант", start: 1.1, end: 1.8),
            // Straddles 4.0s cut: 0.30s left vs 0.25s right -> T_0.
            .init(text: "подороже", start: 3.70, end: 4.25),
            .init(text: "и", start: 4.35, end: 4.50),
            .init(text: "быстрее", start: 4.55, end: 5.20)
        ]
        // GigaAM "подороже" slightly shifted right (0.22s left vs 0.30s right) on tight junction:
        // must still bind to T_0 to stay in sync with Parakeet.
        let giga = RecognitionAcousticResult(
            text: "мы взяли вариант подороже и быстрее",
            words: [
                .init(text: "мы", start: 0.2, end: 0.5),
                .init(text: "взяли", start: 0.5, end: 1.1),
                .init(text: "вариант", start: 1.1, end: 3.78),
                .init(text: "подороже", start: 3.78, end: 4.30),
                .init(text: "и", start: 4.35, end: 4.55),
                .init(text: "быстрее", start: 4.55, end: 5.25)
            ]
        )

        let projected = RecognitionTimedWords.projectWindowToTurns(
            turns: turns,
            primaryText: primaryText,
            primaryWords: primaryWords,
            acousticResult: giga,
            windowDuration: 8.0
        )
        XCTAssertEqual(projected.count, 2)
        XCTAssertEqual(projected[0].primaryText, "Мы взяли вариант подороже")
        XCTAssertEqual(projected[1].primaryText, "и быстрее.")
        XCTAssertEqual(projected[0].gigaText, "мы взяли вариант подороже")
        XCTAssertEqual(projected[1].gigaText, "и быстрее")
        XCTAssertFalse(projected[0].needsIndividualFallback)
        XCTAssertFalse(projected[1].needsIndividualFallback)
    }

    func testProjectWindowToTurnsClampsRNNTTailBeforePauseAndFlagsEmptyTurn() {
        let turns: [Range<Double>] = [0.0..<2.5, 3.7..<6.0, 6.8..<8.5]
        let primaryText = "Давайте проверим. Ответ простой."
        let primaryWords: [RecognitionTimedWord] = [
            .init(text: "Давайте", start: 0.2, end: 0.8),
            .init(text: "проверим", start: 1.8, end: 2.3),
            .init(text: "Ответ", start: 3.8, end: 4.3),
            .init(text: "простой", start: 4.4, end: 5.0)
        ]
        // GigaAM RNNT stretched "проверим" end across the 1.2s pause to 3.8.
        let giga = RecognitionAcousticResult(
            text: "давайте проверим ответ простой",
            words: [
                .init(text: "давайте", start: 0.2, end: 1.8),
                .init(text: "проверим", start: 1.8, end: 3.8),
                .init(text: "ответ", start: 3.8, end: 4.4),
                .init(text: "простой", start: 4.4, end: 5.1)
            ]
        )
        let projected = RecognitionTimedWords.projectWindowToTurns(
            turns: turns,
            primaryText: primaryText,
            primaryWords: primaryWords,
            acousticResult: giga,
            windowDuration: 8.5
        )
        XCTAssertEqual(projected.count, 3)
        XCTAssertEqual(projected[0].primaryText, "Давайте проверим.")
        XCTAssertEqual(projected[0].gigaWords.last?.end ?? 0, 1.8 + 0.13 * 8.0, accuracy: 1e-6)
        XCTAssertEqual(projected[1].primaryText, "Ответ простой.")
        XCTAssertEqual(projected[1].gigaText, "ответ простой")
        XCTAssertTrue(projected[2].needsIndividualFallback)
        XCTAssertTrue(projected[2].primaryWords.isEmpty)
    }

    func testProjectWindowToTurnsSyncsTightJunctionBoundaryWordsUpTo180ms() {
        // Gap = 0.17s (<= 0.18s): GigaAM's estimated tail pushes "вариант" midpoint into turns[1],
        // yet it lexically matches Parakeet's last word in turns[0] within ±0.28s of the junction.
        let turns: [Range<Double>] = [0.0..<4.0, 4.17..<8.0]
        let primaryText = "Мы взяли вариант дальше проверили."
        let primaryWords: [RecognitionTimedWord] = [
            .init(text: "Мы", start: 0.2, end: 0.4),
            .init(text: "взяли", start: 0.5, end: 1.0),
            .init(text: "вариант", start: 3.65, end: 4.02),
            .init(text: "дальше", start: 4.22, end: 4.65),
            .init(text: "проверили", start: 4.70, end: 5.30)
        ]
        let giga = RecognitionAcousticResult(
            text: "мы взяли вариант дальше проверили",
            words: [
                .init(text: "мы", start: 0.2, end: 0.5),
                .init(text: "взяли", start: 0.5, end: 1.0),
                .init(text: "вариант", start: 3.96, end: 5.0),
                .init(text: "дальше", start: 4.30, end: 4.70),
                .init(text: "проверили", start: 4.75, end: 5.35)
            ]
        )
        let projected = RecognitionTimedWords.projectWindowToTurns(
            turns: turns,
            primaryText: primaryText,
            primaryWords: primaryWords,
            acousticResult: giga,
            windowDuration: 8.0
        )
        XCTAssertEqual(projected[0].primaryText, "Мы взяли вариант")
        XCTAssertEqual(projected[1].primaryText, "дальше проверили.")
        XCTAssertEqual(projected[0].gigaText, "мы взяли вариант")
        XCTAssertEqual(projected[1].gigaText, "дальше проверили")

        // Symmetric right-side junction sync with 4+ letter shared prefix ("проверил" vs "проверили").
        let symTurns: [Range<Double>] = [0.0..<4.0, 4.16..<8.0]
        let symPrimaryText = "Сегодня проверили отчёт."
        let symPrimaryWords: [RecognitionTimedWord] = [
            .init(text: "Сегодня", start: 3.45, end: 3.95),
            .init(text: "проверили", start: 4.18, end: 4.75),
            .init(text: "отчёт", start: 4.80, end: 5.20)
        ]
        let symGiga = RecognitionAcousticResult(
            text: "сегодня проверил отчет",
            words: [
                .init(text: "сегодня", start: 3.45, end: 3.92),
                .init(text: "проверил", start: 3.92, end: 4.22),
                .init(text: "отчет", start: 4.80, end: 5.25)
            ]
        )
        let symProjected = RecognitionTimedWords.projectWindowToTurns(
            turns: symTurns,
            primaryText: symPrimaryText,
            primaryWords: symPrimaryWords,
            acousticResult: symGiga,
            windowDuration: 8.0
        )
        XCTAssertEqual(symProjected[0].primaryText, "Сегодня")
        XCTAssertEqual(symProjected[1].primaryText, "проверили отчёт.")
        XCTAssertEqual(symProjected[0].gigaText, "сегодня")
        XCTAssertEqual(symProjected[1].gigaText, "проверил отчет")
    }
}
