import XCTest
@testable import PisaCore

final class RecognitionEdgeQualityTests: XCTestCase {
    func testAgreementAtAnEdgeSkipsProductiveRussianEndingsButKeepsLoanwords() {
        for word in ["квантозаврами", "ремапиться", "турбосверкалось", "гипермаппирование", "квантозорский"] {
            for text in ["Сегодня снова увидели \(word).", "\(word.capitalized) уже успели вчера включить на тестах."] {
                XCTAssertFalse(RecognitionConsensus.hasUnlistedCrossScriptEdge(
                    original: text, corroboration: text.lowercased(), vocabulary: ""), text)
            }
        }
        for text in ["Сегодня снова проверили хелс чек.", "Сегодня снова проверили мемори лик.",
                     "Сегодня снова проверили пул реквест.", "Фичер тогл уже включили на проде.",
                     "Сегодня снова проверили кью."] {
            XCTAssertTrue(RecognitionConsensus.hasUnlistedCrossScriptEdge(
                original: text, corroboration: text.lowercased(), vocabulary: ""), text)
        }
    }

    func testBundledPronunciationsReachVocabularyAndCrossScriptVerification() {
        let original = "Исправили фичер перед запуском."
        XCTAssertEqual(SpokenVocabulary("feature").apply(to: original), "Исправили feature перед запуском.")
        XCTAssertEqual(SpokenVocabulary("feature", pronunciations: "feature Z UW1 M").apply(to: original), original)

        let pronounced: [(String, String)] = [
            ("feature", "фичер"), ("queue", "кью"), ("payload", "пэйлоуд"), ("leak", "лик"),
            ("health check", "хелс чек"), ("memory leak", "мемори лик"),
            ("noreplay", "нореплей"), ("norekey", "норекей"), ("prew", "прю"),
            ("bleazon", "блезон"), ("bleazon", "близон")
        ]
        for (latin, heard) in pronounced {
            XCTAssertTrue(SpokenVocabulary.crossScriptPhoneticMatch(latin: latin, cyrillic: heard,
                allowApproximation: false), "\(latin) → \(heard)")
        }
        XCTAssertFalse(SpokenVocabulary.crossScriptPhoneticMatch(latin: "queue", cyrillic: "кой"))
        XCTAssertFalse(SpokenVocabulary.crossScriptPhoneticMatch(latin: "leak", cyrillic: "лук"))
        XCTAssertFalse(SpokenVocabulary.crossScriptPhoneticMatch(latin: "health check", cyrillic: "хелс чекер",
            allowApproximation: false))
    }

    func testCrossScriptConsensusRepairsBothEdgesWithAcousticAgreement() {
        let cases: [(String, String, String)] = [
            ("Фичир тогал уже включили на проде.", "фичер тогл уже включили на проде",
             "Feature toggle уже включили на проде."),
            ("Сегодня снова поймали мемары лик.", "сегодня снова поймали мемори лик",
             "Сегодня снова поймали memory leak."),
            ("Нужно снова проверить куью.", "нужно снова проверить кью",
             "Нужно снова проверить queue."),
            ("QA сегодня надо проверить мемары лик.", "QA сегодня надо проверить мемори лик",
             "QA сегодня надо проверить memory leak."),
            ("Нужно сегодня закрыть пореквест.", "нужно сегодня закрыть пул реквест",
             "Нужно сегодня закрыть pull request."),
            ("Сегодня снова проверили хелс чек.", "сегодня снова проверили хелс чек",
             "Сегодня снова проверили health check.")
        ]
        for (original, heard, candidate) in cases {
            XCTAssertTrue(RussianRecognition.canRevise(original: original, corroboration: heard, hypothesis: heard,
                vocabulary: ""), original)
            XCTAssertEqual(RussianRecognition.revisedText(original: original, candidate: candidate,
                corroboration: heard, hypothesis: heard, vocabulary: "", usesCyrillicHints: false), candidate, original)
        }
        XCTAssertTrue(RecognitionConsensus.hasUnlistedCrossScriptEdge(original: cases[5].0, corroboration: cases[5].1,
            vocabulary: ""))
        XCTAssertFalse(RecognitionConsensus.hasUnlistedCrossScriptEdge(original: cases[5].0, corroboration: cases[5].1,
            vocabulary: "хелс чек"))
        for slang in ["в кубере", "в телеге", "в зуме", "на проде", "при деплое"] {
            let agreed = "Мы сегодня проверили задачу \(slang)."
            XCTAssertFalse(RecognitionConsensus.hasUnlistedCrossScriptEdge(original: agreed,
                corroboration: agreed.lowercased(), vocabulary: ""), agreed)
        }
    }

    func testCrossScriptEdgeRejectsLiteralsNamesQuantitiesAndWeakAnchors() {
        let cases: [(String, String, String, String)] = [
            ("Пора проверить хелф чек.", "пора проверить хелс чек", "Пора проверить health check.", ""),
            ("Нужно проверить тест. Нужно проверить тест хелф чек.", "нужно проверить тест. нужно проверить тест хелс чек",
             "Нужно проверить тест. Нужно проверить тест health check.", ""),
            ("Сегодня надо проверить «хелф чек».", "сегодня надо проверить хелс чек",
             "Сегодня надо проверить health check.", ""),
            ("Сегодня надо проверить хелф чек.", "сегодня надо проверить «хелс чек»",
             "Сегодня надо проверить health check.", ""),
            ("Сегодня надо проверить хелф чек.", "сегодня надо проверить хелс чек",
             "Сегодня надо проверить `health check`.", ""),
            ("Сегодня надо проверить /хелф-чек.", "сегодня надо проверить хелс чек",
             "Сегодня надо проверить health check.", ""),
            ("Сегодня надо проверить хелф чек.", "сегодня надо проверить хелс чек",
             "Сегодня надо проверить health check.", "хелф чек"),
            ("Сегодня надо проверить хелф чек.", "сегодня надо проверить хелс чек",
             "Сегодня надо проверить health check.", "хелс чек"),
            ("Сегодня надо позвать Тим.", "сегодня надо позвать тим", "Сегодня надо позвать Team.", ""),
            ("Сегодня надо позвать Тём.", "сегодня надо позвать тём", "Сегодня надо позвать Teom.", ""),
            ("Сегодня надо позвать Макс.", "сегодня надо позвать макс", "Сегодня надо позвать Max.", ""),
            ("Сегодня надо позвать Паш.", "сегодня надо позвать паш", "Сегодня надо позвать Pash.", ""),
            ("Сегодня надо позвать Вики.", "сегодня надо позвать вики", "Сегодня надо позвать Wiki.", ""),
            ("Сегодня надо проверить без мемары.", "сегодня надо проверить без мемори",
             "Сегодня надо проверить memory leak.", ""),
            ("Сегодня надо проверить три мемары.", "сегодня надо проверить три мемори",
             "Сегодня надо проверить memory leak.", ""),
            ("Сегодня надо проверить за $37.", "сегодня надо проверить за $37",
             "Сегодня надо проверить memory leak.", ""),
            ("Сегодня надо проверить хелф чек.", "сегодня надо проверить хелс чек",
             "Сегодня надо проверить Health5.", ""),
            ("Сегодня надо проверить хелф чек.", "сегодня надо проверить хелс чек",
             "Сегодня надо проверить database.", "")
        ]
        for (original, heard, candidate, vocabulary) in cases {
            let preflight = RussianRecognition.canRevise(original: original, corroboration: heard,
                hypothesis: heard, vocabulary: vocabulary)
            let revision = RussianRecognition.revisedText(original: original, candidate: candidate, corroboration: heard,
                hypothesis: heard, vocabulary: vocabulary, usesCyrillicHints: false)
            XCTAssertNil(revision, "\(original) → \(candidate)")
            if !preflight {
                for alternate in [heard, candidate, original] {
                    XCTAssertNil(RussianRecognition.revisedText(original: original, candidate: alternate,
                        corroboration: heard, hypothesis: heard, vocabulary: vocabulary, usesCyrillicHints: false))
                }
            }
        }
    }

    func testNewCatalogPronunciationsRespectBrandEndingsAndContext() {
        let vocabulary = SpokenVocabulary("")
        let source = "Запустили дженкинс, арго си ди и плэйрайт. В энджинксе включили квик? Проверили протокол квик."
        let expected = "Запустили Jenkins, Argo CD и Playwright. В Nginx включили квик? Проверили протокол QUIC."
        XCTAssertEqual(vocabulary.apply(to: source), expected)
        XCTAssertEqual(vocabulary.apply(to: "Проверили дэд леттер кью и фичер тогл."), "Проверили dead letter queue и feature toggle.")
        XCTAssertEqual(vocabulary.apply(to: "Загрузили адаптер лора. Обновили драйвер куда. Подключили сервис гемини."),
            "Загрузили адаптер LoRA. Обновили драйвер CUDA. Подключили сервис Gemini.")

        let homonyms = "Лора, подскажи, куда идти. Погуляли в кубере, в телеге и в зуме. Читали про Гемини."
        XCTAssertEqual(vocabulary.apply(to: homonyms), homonyms)
        let personal = SpokenVocabulary("LoRA, CUDA, QUIC, Gemini")
        XCTAssertEqual(personal.apply(to: homonyms), homonyms)
        XCTAssertEqual(personal.apply(to: "Загрузили адаптер лора и подключили сервис гемини."),
            "Загрузили адаптер LoRA и подключили сервис Gemini.")
    }

    func testNumericSpacingProtectsLiteralsAndGlossarySpelling() {
        let raw = "Было 75 %, стало 3,6 %. Заплатили за$37 и по$ 15. Итого ($ 52,50).\n$ 9"
        let expected = "Было 75%, стало 3,6%. Заплатили за $37 и по $15. Итого ($52,50).\n$9"
        XCTAssertEqual(TranscriptOrthography.normalize(raw), expected)
        XCTAssertEqual(TranscriptOrthography.normalize(expected), expected)

        let protected = "Оставляем $VAR, `75 % и за$37`, «$ 15», https://pisa.example/75%20 и 8 %2F."
        XCTAssertEqual(TranscriptOrthography.normalize(protected), protected)
        let currencyCodesAndReferences = "US$100, CA$50, R$20, B$12 и $A$1."
        XCTAssertEqual(TranscriptOrthography.normalize(currencyCodesAndReferences), currencyCodesAndReferences)
        XCTAssertEqual(TranscriptOrthography.normalize("Бонус 75 %, пакет $ 37, остаток 12 %.",
            vocabulary: "Бонус 75 %, пакет $ 37"), "Бонус 75 %, пакет $ 37, остаток 12%.")
    }

    func testLocalPrepositionCaseResolvesAttestedFormsBothWays() {
        for (wrong, correct) in [
            ("Идём по проектом до конца.", "Идём по проекту до конца."),
            ("Работаем по кодом до завтра.", "Работаем по коду до завтра."),
            ("Рассылаем по семьей свежую сводку.", "Рассылаем по семьям свежую сводку."),
            ("Идём по старого пути сегодня.", "Идём по старому пути сегодня."),
            ("Работаем с устройстве до завтра.", "Работаем с устройством до завтра."),
            ("Это связано с теме встречи.", "Это связано с темой встречи.")
        ] {
            let revised = RecognitionConsensus.resolveLocalDisagreements(original: wrong, corroboration: correct,
                vocabulary: "")
            XCTAssertEqual(revised.text, correct, wrong)
            XCTAssertTrue(revised.fullyResolved, wrong)
            XCTAssertEqual(revised.localEdits, 1, wrong)
            let retained = RecognitionConsensus.resolveLocalDisagreements(original: correct, corroboration: wrong,
                vocabulary: "")
            XCTAssertEqual(retained.text, correct)
            XCTAssertTrue(retained.fullyResolved, correct)
            XCTAssertEqual(retained.localEdits, 0)
        }
        for (source, evidence, vocabulary) in [
            ("Идём по штатной инструкции сегодня.", "Идём по штатному инструкции сегодня.", ""),
            ("Идём по первого пути сегодня.", "Идём по первому пути сегодня.", ""),
            ("Идём по проектом до конца.", "Идём по проекту до конца.", "проект"),
            ("Тип называется «с устройстве».", "Тип называется с устройством.", ""),
            ("Мы говорили с Максе на встрече.", "Мы говорили с Максом на встрече.", ""),
            ("Продолжаем по. Проектом займёмся позже.", "Продолжаем по проекту займёмся позже.", "")
        ] {
            let result = RecognitionConsensus.resolveLocalDisagreements(original: source, corroboration: evidence,
                vocabulary: vocabulary)
            XCTAssertEqual(result.text, source)
            XCTAssertFalse(result.fullyResolved, source)
        }
    }

    func testLocalHyphenationRequiresBothReadingsAndAnUnambiguousParticle() {
        let original = "Почему то дали какой то отчёт, кому либо отправили что нибудь, где либо сохранили чьё то сообщение."
        let expected = "Почему-то дали какой-то отчёт, кому-либо отправили что-нибудь, где-либо сохранили чьё-то сообщение."
        let evidence = expected.replacingOccurrences(of: "-", with: "‑")
        let result = RecognitionConsensus.resolveLocalDisagreements(original: original, corroboration: evidence, vocabulary: "")
        XCTAssertEqual(result.text, expected)
        XCTAssertTrue(result.fullyResolved)
        XCTAssertEqual(result.localEdits, 6)
        XCTAssertEqual(RecognitionConsensus.resolveLocalDisagreements(original: expected, corroboration: original,
            vocabulary: "").localEdits, 0)

        let ambiguous = "Что то есть? Как то получилось? Где то место?"
        let hyphenated = "Что-то есть? Как-то получилось? Где-то место?"
        XCTAssertEqual(RecognitionConsensus.resolveLocalDisagreements(original: ambiguous, corroboration: hyphenated,
            vocabulary: "").text, ambiguous)
        XCTAssertEqual(RecognitionConsensus.resolveLocalDisagreements(original: original, corroboration: original,
            vocabulary: "").text, original)
        let literal = "Вводим `какой то` и пишем «кому либо»."
        XCTAssertEqual(RecognitionConsensus.resolveLocalDisagreements(original: literal,
            corroboration: "Вводим какой-то и пишем кому-либо.", vocabulary: "").text, literal)
        let withGlossary = "Пишем какой то отчёт и чьё то сообщение."
        XCTAssertEqual(RecognitionConsensus.resolveLocalDisagreements(original: withGlossary,
            corroboration: "Пишем какой-то отчёт и чьё-то сообщение.", vocabulary: "какой то").text,
            "Пишем какой то отчёт и чьё-то сообщение.")
    }

    func testLocalGrammarAndHyphenEditsCombineWhileMeaningDisagreementStaysOpen() {
        let result = RecognitionConsensus.resolveLocalDisagreements(
            original: "Почему то идём по проектом и не меняем 37 заявок.",
            corroboration: "Почему-то идём по проекту и меняем 38 заявок.", vocabulary: "")
        XCTAssertEqual(result.text, "Почему-то идём по проекту и не меняем 37 заявок.")
        XCTAssertFalse(result.fullyResolved)
        XCTAssertEqual(result.localEdits, 2)
    }
}
