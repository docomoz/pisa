import XCTest
@testable import PisaCore

final class TimedScriptRecoveryTests: XCTestCase {
    func testDisputedEndingsAndAnAlreadyCorrectInteriorCannotReplaceTheTurn() throws {
        let source = "Длінні, длинношерстна собака, на выставке это точно не блокнот пад."
        var target = TranscriptSegment(start: 12, end: 16, speaker: "Собеседник", text: source)
        target.audioFile = "test-remote.caf"
        var before = TranscriptSegment(start: 4, end: 11, speaker: target.speaker, text: "Мы уже осмотрели весь зал.")
        before.audioFile = target.audioFile
        let repair = try XCTUnwrap(RecognitionContext(segments: [before, target]).scriptRepair(for: target, vocabulary: ""))

        func timed(_ text: String, start: Double) -> RecognitionAcousticResult {
            .init(text: text, words: text.split(separator: " ").enumerated().map { i, token in
                let onset = start + Double(i) * 0.3
                return .init(text: String(token), start: onset, end: onset + 0.3)
            })
        }

        let narrow = timed("Длинные длинношерстные собаки на выставке это точно не Bloknot пад", start: 0)
        let wide = timed("Вчера мы видели длинные длинношерстные собаки на выставке это точно не блокнод пад потом", start: 1.1)
        let interval = 2..<(2 + 0.3 * Double(narrow.words.count))
        let uncertain = repair.timedFragments(acoustic: wide, target: interval,
            primary: "Вчера мы видели длинношерстно собаки. На выставке это точно не блокнот, пак, потом.",
            verifier: "Вчера мы видели длинные, длинно шерстно собаки. На выставке это точно не блок нот, паку, потом.",
            language: "Russian", exact: {
                .init(acoustic: narrow, verifier: "Длиннее, длинно шерстная собака. На выставке это точно не блакнот паку.", language: "Russian")
            }, exactPrimary: { "Длінні, длина шерстна собака, на выставке это точно ні блокнот паку." })
        // The models disagree on the adjective and noun inflections. Their
        // common middle is already intact, including the participant's negation.
        XCTAssertNil(uncertain)
    }

    func testBoundedCompoundKeepsExactlyTheHeardFormAndTheAgreedClause() throws {
        let narrow = ["длинные", "длинношерстные", "собаки", "на", "выставке", "это", "точно", "не", "Bloknot", "под"]
        let wide = ["вчера", "мы", "выбирали"] + Array(narrow.dropLast(2)) + ["блокнод", "под", "потом"]
        func timed(_ keys: [String], at offset: Double) -> RecognitionAcousticResult {
            .init(text: keys.joined(separator: " "), words: keys.enumerated().map { i, word in
                let start = offset + Double(i) * 0.4
                return .init(text: word, start: start, end: start + 0.36)
            })
        }
        let core = timed(narrow, at: 0.04), padded = timed(Array(wide), at: 0.84)
        let source = "Длінні, длинношерстна собака, на выставке это точно не блокнот пудк."
        let primary = "Вчера мы выбирали длинношерстно собаки. На выставке это точно не блокнот, под, потом."
        let check = "Вчера мы выбирали длинные, длинно шерстно собаки. На выставке это точно не блок нот, под, потом."
        let bounded = "Мы выбирали длинно-шерстно собаки."
        let checked = "Длиннее, длинно шерстная собака. На выставке это точно не блокнот под."

        func resolve(_ src: String = source, p: String = primary, q: String = check,
                     exact: String = checked, wideLanguage: String = "Russian",
                     smallP: String = "Мы выбирали длинношерстно собаки.", smallQ: String = bounded,
                     targetStart: Double = 2) throws -> (String?, Int) {
            var target = TranscriptSegment(start: 8, end: 12, speaker: "Собеседник", text: src)
            target.audioFile = "test-remote.caf"
            var previous = TranscriptSegment(start: 1, end: 7, speaker: target.speaker, text: "Мы уже осмотрели большой зал.")
            previous.audioFile = target.audioFile
            let plan = try XCTUnwrap(RecognitionContext(segments: [previous, target]).scriptRepair(for: target, vocabulary: ""))
            var calls = 0
            let result = plan.timedCompound(acoustic: padded, target: targetStart..<(targetStart + 4), primary: p,
                verifier: q, language: wideLanguage, exact: { .init(acoustic: core, verifier: exact, language: "Russian") },
                bounded: { window in
                    calls += 1
                    XCTAssertEqual(window.lowerBound, 1.24, accuracy: 0.001)
                    XCTAssertEqual(window.upperBound, 3.24, accuracy: 0.001)
                    return (bounded, smallP, smallQ, "Russian")
                })
            return (result, calls)
        }

        let result = try resolve()
        XCTAssertEqual(result.0, "… длинношерстно собаки. На выставке это точно не блокнот…")
        XCTAssertEqual(result.1, 1)
        for q in ["Мы выбирали длинношерстные собаки.", "Мы выбирали длинно шерстно собака.",
                  "Мы выбирали не длинношерстно собаки.", "Мы выбирали длинно. Шерстно собаки.",
                  "Мы выбирали длинношерстно. Собаки.", "Мы выбирали длинношерстно собаки потом."] {
            XCTAssertNil(try resolve(smallQ: q).0, q)
        }
        XCTAssertNil(try resolve(exact: checked.replacingOccurrences(of: "точно не", with: "точно")).0)
        XCTAssertNil(try resolve(p: primary.replacingOccurrences(of: "под,", with: "Игорь,")).0)
        XCTAssertNil(try resolve(q: check.replacingOccurrences(of: "под,", with: "пять,")).0)
        XCTAssertNil(try resolve(source.replacingOccurrences(of: "пудк", with: "фред")).0)
        XCTAssertNil(try resolve(source.replacingOccurrences(of: "пудк", with: "нельзя")).0)
        XCTAssertEqual(try resolve(wideLanguage: "Ukrainian").1, 0)
        XCTAssertEqual(try resolve(targetStart: 1.6).1, 0)
    }
}

final class TimedScriptEndingTests: XCTestCase {
    private let source = "Мы подключаємо ти ви вчухолодільнику."
    private let opening = "Мы подключаем"
    private let right = "Теперь идём дальше"

    private func recover(_ original: String? = nil, wideNoun: String = "холодильнику",
                         wideVerifier: String = "тучухлодильнику", exactNoun: String = "холодильнику",
                         exactVerifier: String = "тучухлодильнику", exactSpelling: String = "похолодільнику",
                         language: String = "Russian", drift: Double = 0, neighbor: String? = nil,
                         middle: String = "та штука по", protect: Set<String> = []) -> String? {
        let plan = RecognitionContext.ContextualScriptRepair(source: original ?? source, terms: [], scriptMismatch: true,
            protectedKeys: protect, writtenKeys: protect)
        func timed(_ words: [String], starts: [Double], end: Double) -> RecognitionAcousticResult {
            .init(text: words.joined(separator: " "), words: words.enumerated().map { i, word in
                .init(text: word, start: starts[i], end: i + 1 < starts.count ? starts[i + 1] : end)
            })
        }
        let exactWords = ["Мы", "подключаем"] + middle.split(separator: " ").map(String.init) + [exactNoun]
        let wideWords = ["Раньше"] + exactWords + right.split(separator: " ").map(String.init)
        let narrow = timed(exactWords, starts: [0, 0.3, 0.9, 1.0, 1.3, 1.5 + drift], end: 2.1)
        let wide = timed(wideWords, starts: [0, 1.0, 1.3, 1.9, 2.0, 2.3, 2.5, 3.2, 3.4, 3.7], end: 4)
        return plan.timedFragments(acoustic: wide, target: 1..<3.1,
            primary: "Раньше " + opening + " там в " + wideNoun + " " + (neighbor ?? right),
            verifier: "Раньше " + opening + " там и " + wideVerifier + " " + right, language: "Russian",
            exact: { .init(acoustic: narrow, verifier: opening + " там и " + exactVerifier, language: language) },
            exactPrimary: { "Мы подключаємо ви " + exactSpelling })
    }

    func testTimedEndingSurvivesFusionButItsPrepositionNeedsIndependentWordBoundaries() {
        let text = "Мы подключаємо ти ви вчухолодільнику."
        XCTAssertEqual(recover(text), "Мы подключаем… холодильнику.")
        XCTAssertEqual(recover(text, wideNoun: "по холодильнику", wideVerifier: "по холодильнику",
                               exactVerifier: "по холодильнику"), "Мы подключаем… по холодильнику.")
        XCTAssertEqual(recover(text, wideNoun: "по холодильнику"), "Мы подключаем… холодильнику.")
    }

    func testCompoundsCaseEndingsNeighborsAndLanguageSwitchesVetoSplitting() {
        let text = "Мы подключаємо ти ви вчухолодільнику."
        XCTAssertNil(recover(text, wideNoun: "суперхолодильнику"))
        XCTAssertNil(recover("Мы подключаємо ти ви мініхолодільнику.", wideNoun: "мини-холодильнику",
                             wideVerifier: "минихолодильнику", exactVerifier: "минихолодильнику",
                             exactSpelling: "минихолодільнику"))
        XCTAssertNil(recover(text, exactSpelling: "похолодільника"))
        XCTAssertNil(recover(text, wideVerifier: "чухолодильника"))
        XCTAssertNil(recover(text, exactVerifier: "чухолодильнику позже"))
        XCTAssertNil(recover(text, drift: 0.25))
        XCTAssertNil(recover(text, neighbor: "А дальше отпуск"))
        XCTAssertNil(recover(text, language: "Ukrainian"))
        XCTAssertNil(recover(text, language: "Belarusian"))
        XCTAssertNil(recover("«Мы подключаємо ти ви вчухолодільнику»."))
    }

    func testElisionPreservesNamesAmountsNegationsAndIntelligibleWords() {
        for word in ["Ян", "семь", "дві", "тры", "3", "не", "счёт", "та"] {
            XCTAssertNil(recover("Мы подключаємо " + word + " ви вчухолодільнику."), word)
        }
        XCTAssertNil(recover("Мы подключаємо ти ви вчухолодільнику.", middle: "не штука по"))
        XCTAssertNil(recover("Мы подключаємо ти ви вчухолодільнику.", middle: "та Иван по"))
        XCTAssertNil(recover("Мы подключаємо ти ви вчухолодільнику.", exactVerifier: "Ян тучухлодильнику"))
        XCTAssertNil(recover("Мы подключаємо ти ви вчухолодільнику.", protect: ["ви"]))
    }
}
