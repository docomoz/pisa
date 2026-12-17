import XCTest
@testable import PisaCore

final class RussianRecognitionTests: XCTestCase {
    func testDistinctCyrillicSpeechUsesIndependentReadsAtTheEdgesAndRetainsOtherText() {
        func decision(_ original: String, _ reread: String, _ acoustic: String) -> RussianRecognition.CyrillicAudioReading? {
            RussianRecognition.cyrillicAudioReading(original: original, reread: reread, language: "Russian", heard: acoustic, vocabulary: "")
        }
        XCTAssertEqual(decision("Ми вибіраємо нашу кнопку.", "Мы выбираем нашу кнопку.", "мы выбираем нашу кнопку"),
            .russian("Мы выбираем нашу кнопку."))
        XCTAssertEqual(decision("Наш рисунок оказался без полезнїм.", "Ваш рисунок оказался бесполезным.", "наш рисунок оказался бесполезным"),
            .russian("Наш рисунок оказался бесполезным."))
        XCTAssertEqual(decision("Ми всі задачи проверили. Вчера ми проверили ответы.",
            "Мы все задачи проверили. Вчера мы проверили ответы.", "мы все задачи проверили вчера мы проверили ответы"),
            .russian("Мы все задачи проверили. Вчера мы проверили ответы."))
        XCTAssertEqual(decision("Ми перевіряємо нашу кнопку сьогодні.", "Мы проверяем нашу кнопку вечером.",
            "мы проверяем нашу кнопку утром"), .russian("Мы проверяем нашу кнопку…"))
        XCTAssertEqual(decision("В марці мі перевірили макет тоді.", "Марте мы проверили макет вечером.",
            "в марте мы проверили макет позже"), .russian("В марте мы проверили макет…"))
    }

    func testDistinctCyrillicSpeechPreservesConfirmedLanguagesQuotesAndUncertainNames() {
        let original = "Ми перевіряємо нашу кнопку."
        for language in ["Ukrainian", "Belarusian"] {
            XCTAssertEqual(RussianRecognition.cyrillicAudioReading(original: original, reread: "Мы там.", language: language,
                heard: "мы проверяем нашу кнопку", vocabulary: ""), .source)
        }
        XCTAssertNil(RussianRecognition.cyrillicAudioReading(original: original, reread: "Мы проверяем нашу кнопку.",
            language: "Russian", heard: nil, vocabulary: ""))
        XCTAssertNil(RussianRecognition.cyrillicAudioReading(original: "«Дарія».", reread: "Дарья.", language: "Russian", heard: "Дарья", vocabulary: ""))
        XCTAssertNil(RussianRecognition.cyrillicAudioReading(original: "Дарія.", reread: "Дарья.", language: "Russian", heard: "Дарья", vocabulary: "Дарія"))
        XCTAssertEqual(RussianRecognition.cyrillicAudioReading(original: "Дарія.", reread: "Mario.", language: "Italian", heard: "Дальше.", vocabulary: ""), .disputed)
        let heard = "В новом каталоге."
        XCTAssertEqual(RussianRecognition.cyrillicAudioReading(original: "В новом каталоґі.", reread: "В новом каталоги.",
            language: "Russian", heard: heard, vocabulary: "", isolatedPrimary: { heard }), .russian(heard))
    }

    func testIndependentReadingsCanConfirmLocalEditsBesideADisputedTerm() {
        let source = "А ми всі папки открыли. Ну все новые папки ми открыли для Ивана, а не для отчёта после обеда."
        let heard = "А мы все папки открыли, ну, все новые папки мы открыли для Ивана, а не для отчёта после обеда."
        let checked = "А мы все палки открыли, ну все новые палки мы открыли для Ивана, а не для отсчёта после обеда."
        func decide(_ reread: String, language: String = "Russian") -> RussianRecognition.CyrillicAudioReading? {
            RussianRecognition.cyrillicAudioReading(original: source, reread: reread, language: language, heard: heard, vocabulary: "")
        }
        let expected = "А мы все папки открыли. Ну все новые папки мы открыли для Ивана, а не для отчёта после обеда."
        XCTAssertEqual(decide(checked), .russian(expected))
        XCTAssertEqual(decide(checked.replacingOccurrences(of: "палки мы", with: "палки вы")),
            .russian(expected.replacingOccurrences(of: "папки мы", with: "папки ми")))
        XCTAssertEqual(decide(source, language: "Ukrainian"), .source)
    }

    func testPartialCyrillicReadingRequiresCoverageAndACorroboratedSpellingChange() {
        func decision(_ source: String, _ qwen: String, _ giga: String) -> RussianRecognition.CyrillicAudioReading? {
            RussianRecognition.cyrillicAudioReading(original: source, reread: qwen, language: "Russian", heard: giga, vocabulary: "")
        }
        XCTAssertNil(decision("Давайте обсудим сьогодні розклад роботи нашої крамниці біля вокзалу.",
            "Давайте обсудим сегодня проект нового магазина около большой станции.",
            "Давайте обсудим завтра отчёт старого склада после рабочей встречи."))
        XCTAssertNil(decision("Давайте сегодня подробно обсудим план роботи біля вокзалу.",
            "Давайте сегодня подробно обсудим план нового магазина завтра.",
            "Давайте сегодня подробно обсудим план летнего отпуска позже."))
        XCTAssertNil(decision("Ми перевіряємо нову пропозицію місцевої крамниці біля нашого вокзалу.",
            "Мы проверяем новую концепцию небольшого магазина около большой станции.",
            "Мы проверяем новую систему оплаты билетов после рабочей встречи."))

        let qwen = "Мы проверили новую витрину вечером.", giga = "мы проверили новую витрину утром"
        XCTAssertEqual(decision("Мі перевірили нову вітрину сьогодні.", qwen, giga), .russian("Мы проверили новую витрину…"))
        for source in ["Мі перевірили нову вітрину три рази.", "Мі перевірили нову вітрину 3 рази.",
                       "Мі перевірили нову вітрину. Лариса зателефонує."] {
            XCTAssertNil(decision(source, qwen, giga), source)
        }
    }

    func testLocalScriptSpellingUsesTheSameSpokenPairAcrossBothIndependentReadings() throws {
        for (source, acoustic, checked, expected) in [
            ("Нам нужен точно ізмеримый результат.", "нужен измеримый результат",
             "Здесь нужен измеримый результат.", "Нам нужен точно измеримый результат."),
            ("О, ка какие варіанты?", "а какие варианты", "Какие варианты?", "О, ка какие варианты?"),
            ("Iдея появилась вчера.", "идея появилась", "Идея появилась позже.", "Идея появилась вчера."),
            ("І возможно.", "и возможно", "И возможно потом.", "И возможно."),
            ("По дневной аудиторії и общей аудиторії.", "по дневной аудитории и общей аудитории",
             "По дневной аудитории.", "По дневной аудитории и общей аудиторії."),
            ("Опять у нас єсть вопрос.", "у нас есть вопрос", "Есть вопрос.", "Опять у нас есть вопрос."),
        ] {
            let repair = try XCTUnwrap(RussianRecognition.localScriptSpelling(original: source, heard: acoustic, vocabulary: ""), source)
            XCTAssertEqual(repair.confirmedText(language: "Russian", reread: checked), expected)
            XCTAssertNil(repair.confirmedText(language: "Ukrainian", reread: checked))
            XCTAssertNil(repair.confirmedText(language: nil, reread: checked))
        }
    }

    func testLocalScriptSpellingAbstainsForAmbiguousOrProtectedTokens() throws {
        for (source, acoustic, vocabulary) in [
            ("I квартал.", "и квартал", ""), ("I agree.", "я согласен", ""), ("iPhone работает.", "айфон работает", ""),
            ("Покажи «какие варіанты» завтра.", "какие варианты", ""),
            ("Доступна /ініциатива сегодня.", "инициатива сегодня", ""),
            ("Вышел модуль-Iдея сегодня.", "идея сегодня", ""),
            ("Обсудим ініциативу завтра.", "инициативу завтра", "ініциативу"),
            ("Пришли варіанты письма.", "варианты ответа", ""),
            ("Нужны варіанты письма.", "варианты письма варианты письма", ""),
        ] {
            XCTAssertNil(RussianRecognition.localScriptSpelling(original: source, heard: acoustic, vocabulary: vocabulary), source)
        }
        let repair = try XCTUnwrap(RussianRecognition.localScriptSpelling(original: "О, какие варіанты?", heard: "а какие варианты", vocabulary: ""))
        for unrelated in ["Есть варианты.", "«Какие варианты?»", "Какие. Варианты.", "Какие варианты, какие варианты?"] {
            XCTAssertNil(repair.confirmedText(language: "Russian", reread: unrelated))
        }
        XCTAssertTrue(RussianRecognition.needsScriptSpellingCheck("Это Iнициатива."))
        XCTAssertFalse(RussianRecognition.needsScriptSpellingCheck("I квартал, IT и iPhone."))
    }

    func testAcousticallyConfirmedCyrillicRepetitionsKeepCaseAndPunctuation() {
        for (original, heard, expected) in [
            ("Добрійшего, добрейшего.", "добрейшего добрейшего", "Добрейшего, добрейшего."),
            ("Добрійшего, добрейшево", "добрейшего добрейшего", "Добрейшего, добрейшего"),
            ("Добрійшего, добрейшегё!", "добрейшего добрейшего", "Добрейшего, добрейшего!"),
            ("Сделаешь, сділаешь!", "сделаешь сделаешь", "Сделаешь, сделаешь!"),
            ("Готовишь, ГОТІВИШЬ!", "готовишь готовишь", "Готовишь, ГОТОВИШЬ!"),
        ] {
            let repair = RussianRecognition.cyrillicSpelling(original: original, heard: heard, vocabulary: "")
            XCTAssertEqual(repair?.text, expected, original)
            XCTAssertEqual(repair?.confirmedByRepetition, true, original)
        }
    }

    func testIsolatedCyrillicSpellingRequiresMultilingualRussianConfirmation() throws {
        let repair = try XCTUnwrap(RussianRecognition.cyrillicSpelling(original: "Обсудим провірку завтра.",
            heard: "обсудим проверку завтра", vocabulary: ""))
        XCTAssertFalse(repair.confirmedByRepetition)
        XCTAssertEqual(repair.confirmedText(language: "Russian", reread: "Обсудим проверку завтра!"), "Обсудим проверку завтра.")
        XCTAssertNil(repair.confirmedText(language: "Ukrainian", reread: "Обсудим проверку завтра."))
        XCTAssertNil(repair.confirmedText(language: nil, reread: "Обсудим проверку завтра."))
        XCTAssertNil(repair.confirmedText(language: "Russian", reread: "Обсудим проверку позже."))
    }

    func testCyrillicConjunctionAndMultipleLettersInOneWordRequireRussianConfirmation() throws {
        for (original, heard) in [
            ("І в итоге решили оставить план.", "И в итоге решили оставить план."),
            ("Это уже есть в стратегії.", "Это уже есть в стратегии."),
        ] {
            let repair = try XCTUnwrap(RussianRecognition.cyrillicSpelling(original: original, heard: heard, vocabulary: ""))
            XCTAssertFalse(repair.confirmedByRepetition)
            XCTAssertEqual(repair.confirmedText(language: "Russian", reread: heard), heard)
            XCTAssertNil(repair.confirmedText(language: "Ukrainian", reread: heard))
            XCTAssertNil(RussianRecognition.cyrillicSpelling(original: original, heard: heard.replacingOccurrences(of: " в ", with: " по "), vocabulary: ""))
        }

        let repair = try XCTUnwrap(RussianRecognition.cyrillicSpelling(original: "Это уже есть в стратегії.",
            heard: "Это уже есть в стратегии.", vocabulary: ""))
        XCTAssertEqual(repair.confirmedText(language: "Russian", reread: "Это уже есть стратегии."), "Это уже есть в стратегии.")
        XCTAssertNil(repair.confirmedText(language: "Russian", reread: "Это уже есть в."))
    }

    func testMixedCyrillicTurnRepairsMultipleWordsWithIndependentRussianConfirmation() throws {
        let original = "Ми, конечно, ж ту ж понимаємо, що десь Румунія, но опять же, і ми можемо посмотреть дальше."
        let heard = "Мы, конечно же, тоже понимаем, что здесь Румыния, но опять же, и мы можем посмотреть дальше,"
        let repair = try XCTUnwrap(RussianRecognition.cyrillicSpelling(original: original, heard: heard, vocabulary: ""))
        let reread = "мы, конечно, что-то понимаем, что здесь Румыния, но опять же и мы можем посмотреть дальше"
        XCTAssertFalse(repair.confirmedByRepetition)
        XCTAssertEqual(repair.confirmedText(language: "Russian", reread: reread), String(heard.dropLast()) + ".")
        XCTAssertNil(repair.confirmedText(language: nil, reread: reread))
        XCTAssertNil(repair.confirmedText(language: "Ukrainian", reread: reread))
        XCTAssertNil(repair.confirmedText(language: "Russian", reread: reread.replacingOccurrences(of: "Румыния", with: "Болгария")))
        XCTAssertNil(repair.confirmedText(language: "Russian", reread: heard.replacingOccurrences(of: "Румыния", with: "Болгария")))
        XCTAssertNil(RussianRecognition.cyrillicSpelling(original: original, heard: heard, vocabulary: "Румунія"))
        XCTAssertNil(RussianRecognition.cyrillicSpelling(original: "Ми кажемо: «Десь Румунія». Мы это уже обсуждали сегодня.",
            heard: "Мы говорим: где-то Румыния. Мы это уже обсуждали сегодня.", vocabulary: ""))
    }

    func testOneDecoderMisspellingKeepsThePrimarySpellingInAlignedMixedSpeech() throws {
        let original = "Мы вже сегодня посмотрели і сравнили каждий макет із папки, там мінімум два варіанта, там три варіанта."
        let acoustic = "мы уже сегодня посмотрели и сравнили каждый макэт из папки, там минимум два варианта, там три варианта"
        let checked = "Мы уже сегодня посмотрели и сравнили каждый макет из папки, там минимум два варианта, там три варианта."
        let repair = try XCTUnwrap(RussianRecognition.cyrillicSpelling(original: original, heard: acoustic, vocabulary: ""))
        XCTAssertEqual(repair.confirmedText(language: "Russian", reread: checked), checked)
        XCTAssertNil(repair.confirmedText(language: "Ukrainian", reread: checked))
        XCTAssertNil(repair.confirmedText(language: "Russian", reread: checked.replacingOccurrences(of: "макет", with: "букет")))
    }

    func testMixedSpeechRecoversOnlyTheIndependentlyAgreedInteriorPhrase() throws {
        let original = "Ві собирался к семенарам, нужна лікамута тетрадка тут."
        let acoustic = "Все собирались к семинарам: нужна ли кому-то тетрадь тут"
        let checked = "Вы собирались к семинарам, нужна ли кому-то тетрадь тут?"
        let repair = try XCTUnwrap(RussianRecognition.cyrillicSpelling(original: original, heard: acoustic, vocabulary: ""))
        XCTAssertEqual(repair.confirmedText(language: "Russian", reread: checked), "Ві собирался к семенарам, нужна ли кому-то тетрадь тут.")
        XCTAssertNil(repair.confirmedText(language: "Russian", reread: checked.replacingOccurrences(of: "тетрадь", with: "папка")))
        XCTAssertNil(repair.confirmedText(language: "Russian", reread: checked + " " + checked))
        XCTAssertNil(repair.confirmedText(language: "Ukrainian", reread: checked))
        XCTAssertNil(RussianRecognition.cyrillicSpelling(original: original, heard: acoustic, vocabulary: "лікамута"))
        XCTAssertNil(RussianRecognition.cyrillicSpelling(original: original.replacingOccurrences(of: "лікамута", with: "«лікамута»"), heard: acoustic, vocabulary: ""))
    }

    func testSharedAlphabetErrorsRequireTwoIndependentReadingsAndKeepOnlyTheSpokenWord() throws {
        for (source, heard) in [
            ("Мы сегодня гатовы показать результат!", "мы сегодня готовы показать результат"),
            ("Мы уже проекти закрыли вчера.", "мы уже проекты закрыли вчера"),
            ("Уже гатовы завтра?", "уже готовы завтра"),
            ("Сейчас нас що есть попросили?", "сейчас нас что есть попросили"),
        ] {
            let repair = try XCTUnwrap(RussianRecognition.sharedAlphabetSpelling(original: source, heard: heard, vocabulary: ""))
            XCTAssertEqual(repair.confirmedText(language: "Russian", reread: heard)?.lowercased().dropLast(), Substring(heard))
            XCTAssertEqual(repair.text.first, source.first)
            XCTAssertEqual(repair.text.last, source.last)
            for label in ["Belarusian", "Ukrainian", "English"] {
                XCTAssertNil(repair.confirmedText(language: label, reread: heard))
            }
            XCTAssertNil(repair.confirmedText(language: nil, reread: heard))
            XCTAssertNil(repair.confirmedText(language: "Russian", reread: source))
            XCTAssertNil(repair.confirmedText(language: "Russian", reread: heard + " завтра"))
        }
    }

    func testSharedAlphabetPreservesLiteralsNamesDictionaryWordsAndUnsupportedGuesses() {
        let heard = "мы сегодня готовы показать результат"
        for (source, vocabulary) in [
            ("Мы сегодня «гатовы» показать результат.", ""), ("Мы сегодня Гатовы показать результат.", ""),
            ("Мы сегодня гатовы показать результат.", "гатовы"), ("Мы сегодня гатовы показать результат.", "сегодня гатовы"),
            ("Мы сегодня сияем показать результат.", ""), ("Мы сегодня готово показать результат.", ""),
            ("Мы гатовы готовы показать результат.", ""),
            ("Гатовы показать результат.", ""), ("Мы сегодня гатовы. Показать результат?", ""),
        ] {
            XCTAssertNil(RussianRecognition.sharedAlphabetSpelling(original: source, heard: heard, vocabulary: vocabulary), source)
        }
    }

    func testSharedAlphabetRepairKeepsOnlyTheLocallyConfirmedWordAcrossAHesitation() throws {
        let source = "По остальным вопросам думаю чуть-чуть нас що есть в списке на завтра."
        let acoustic = "По остальным вопросам думаю что у нас ещё есть в списке на завтра."
        let reread = "По остальным вопросам думаю ч ч что у нас еще есть в списке на завтра."
        let repair = try XCTUnwrap(RussianRecognition.sharedAlphabetSpelling(original: source, heard: acoustic, vocabulary: ""))
        XCTAssertEqual(repair.confirmedText(language: "Russian", reread: reread),
                       source.replacingOccurrences(of: "що", with: "ещё"))
        XCTAssertNil(repair.confirmedText(language: "Ukrainian", reread: reread))
        XCTAssertNil(repair.confirmedText(language: "Russian", reread: reread.replacingOccurrences(of: "еще", with: "уже")))
        XCTAssertNil(repair.confirmedText(language: "Russian", reread: reread + " У нас еще есть вопрос."))
        XCTAssertNil(RussianRecognition.sharedAlphabetSpelling(original: source, heard: acoustic, vocabulary: "що"))
        XCTAssertNil(RussianRecognition.sharedAlphabetSpelling(original: source.replacingOccurrences(of: "нас що есть", with: "«нас що есть»"), heard: acoustic, vocabulary: ""))
        XCTAssertNil(RussianRecognition.sharedAlphabetSpelling(original: "У нас що есть в списке?", heard: "У нас ещё есть в списке?", vocabulary: ""))
    }

    func testGenuineLanguageSwitchCannotBeConfirmedByRepetitionAlone() {
        for (original, heard) in [("Привіт, привет.", "привет привет"), ("Обідали, обедали.", "обедали обедали")] {
            let repair = RussianRecognition.cyrillicSpelling(original: original, heard: heard, vocabulary: "")
            XCTAssertNotEqual(repair?.confirmedByRepetition, true, original)
            XCTAssertNil(repair?.confirmedText(language: "Ukrainian", reread: heard))
        }
    }

    func testCyrillicRepairPreservesProtectedAndUnconfirmedWords() {
        for (original, heard, vocabulary) in [
            ("Добрійшего, добрейшего.", "добрейшего", ""),
            ("Добрійшего, добрейшего.", "дальнейшего добрейшего", ""),
            ("Добрійшего, добрейшего.", "добрейшего добрейшего", "добрійшего"),
            ("«Добрійшего», добрейшего.", "добрейшего добрейшего", ""),
            ("Путь /добрійшего, добрейшего.", "путь добрейшего добрейшего", ""),
            ("Откройте https://пример.рф/добрійшего", "откройте https пример рф добрейшего", ""),
            ("Ірина, Ирина.", "ирина ирина", ""),
            ("Перадаём прывітанне ўсім.", "передаем привет всем", ""),
            ("Перевіримо зміни завтра.", "проверим изменения завтра", ""),
            ("Почти, почти.", "почта почта", ""),
        ] {
            XCTAssertNil(RussianRecognition.cyrillicSpelling(original: original, heard: heard, vocabulary: vocabulary), original)
        }
    }

    /// Every existing accepted repair is also a regression case for retry
    /// selection: skipping its decode must never hide a valid correction.
    private func revisedText(original: String, candidate: String, corroboration: String,
                             hypothesis: String, vocabulary: String, usesCyrillicHints: Bool,
                             dictionaryCorroboration: String? = nil,
                             file: StaticString = #filePath, line: UInt = #line) -> String? {
        let result = RussianRecognition.revisedText(original: original, candidate: candidate,
            corroboration: corroboration, hypothesis: hypothesis, vocabulary: vocabulary,
            usesCyrillicHints: usesCyrillicHints, dictionaryCorroboration: dictionaryCorroboration)
        if let result, result != original {
            XCTAssertTrue(RussianRecognition.canRevise(original: original, corroboration: corroboration,
                hypothesis: hypothesis, vocabulary: vocabulary, dictionaryCorroboration: dictionaryCorroboration),
                "An accepted correction must remain eligible for its audio retry", file: file, line: line)
        }
        return result
    }

    func testSplitAtTurnEndRemainsEligibleForRetryAndLocalConsensus() {
        let original = "После обеда обычно встречи. Вообще да в Алазию."
        let independent = "После обеда обычно встречи. Вообще да вылазию."
        XCTAssertTrue(RussianRecognition.canRevise(original: original, corroboration: independent,
            hypothesis: independent, vocabulary: ""))
        XCTAssertEqual(revisedText(original: original, candidate: independent, corroboration: independent,
            hypothesis: independent, vocabulary: "", usesCyrillicHints: false),
            "После обеда обычно встречи. Вообще да вылазию.")
    }

    func testSplitConsensusUsesRawFreshDecodeRatherThanGlossaryNormalization() {
        let original = "После обеда обычно встречи. Вообще да в Алазию."
        let normalized = "После обеда обычно встречи. Вообще да вылазию."
        XCTAssertNil(RussianRecognition.revisedText(original: original, candidate: normalized,
            corroboration: normalized, hypothesis: normalized, vocabulary: "", usesCyrillicHints: false,
            rawCandidate: original))
    }

    func testRawSplitDisagreementCannotFallThroughToInteriorConsensus() {
        let original = "Мы проверили всё поочереди перед встречей."
        let normalized = "Мы проверили всё по очереди перед встречей."
        XCTAssertNil(RussianRecognition.revisedText(original: original, candidate: normalized,
            corroboration: normalized, hypothesis: normalized, vocabulary: "", usesCyrillicHints: false,
            rawCandidate: original))
    }

    func testSplitConsensusRepairsBothObservedBoundariesBeforeOtherRepairPathsReturn() {
        let original = "Да слушай, да у меня обычно после часа начинается со звоны то с обученными, то с айшниками, то с HR'ами. Вообще да в Алазию."
        let independent = "Да слушай, а-а, да у меня обычно после часа начинаются созвоны, то с обучениями, то с айшниками, то с эчами. Вообще, да, вылазию."
        let candidate = "Да слушай, да у меня обычно после часа начинаются созвоны, то с обучениями, то с айшниками, то с HR'ами. Вообще, да, вылазию."
        let rawCandidate = "Да слушай, да у меня обычно после часа начинаются созвоны, то с обучениями, то с айшниками, то с эчами. Вообще, да, вылазию."
        XCTAssertEqual(RussianRecognition.revisedText(original: original, candidate: candidate,
            corroboration: independent, hypothesis: independent, vocabulary: "HR", usesCyrillicHints: false,
            rawCandidate: rawCandidate),
            "Да слушай, да у меня обычно после часа начинаются созвоны то с обученными, то с айшниками, то с HR'ами. Вообще да вылазию.")
    }

    func testNumericEndingRepairChangesOnlyIndependentlyDecodedEnding() {
        let original = "Проверим поиск внутри 7АБВ и обсудим результаты."
        let candidate = "Проверим поиск внутри 7АБВ'а и обсудим другое."
        XCTAssertEqual(RussianRecognition.restoringNumericEndings(original: original, candidate: candidate, vocabulary: "7АБВ"),
            "Проверим поиск внутри 7АБВ'а и обсудим результаты.")
        XCTAssertTrue(SpokenVocabulary("7АБВ").needsNumericEndingCheck(in: original))
        XCTAssertFalse(SpokenVocabulary("7АБВ").needsNumericEndingCheck(in: "Проверим поиск внутри 7АБВ'а и обсудим результаты."))
        XCTAssertFalse(SpokenVocabulary("7АБВ").needsNumericEndingCheck(in: "Внутри 7АБВ и обсудим результаты."))
        let second = "Проверим поиск внутри 3XYZ и обсудим результаты."
        XCTAssertEqual(RussianRecognition.restoringNumericEndings(original: second,
            candidate: "Проверим поиск внутри 3XYZ'ом и обсудим результаты.", vocabulary: "3XYZ"),
            "Проверим поиск внутри 3XYZ'ом и обсудим результаты.")
        for (source, retry, glossary) in [
            (original, original, "7АБВ"),
            (original, "Проверим поиск внутри 8АБВ'а и обсудим результаты.", "7АБВ, 8АБВ"),
            (original, "Проверим что внутри 7АБВ'а и обсудим результаты.", "7АБВ"),
            (original, "Проверим поиск внутри 7АБВ'а и сравним результаты.", "7АБВ"),
            ("Проверим поиск внутри «7АБВ» и обсудим результаты.", candidate, "7АБВ"),
            ("Проверим поиск внутри 7АБВ'у и обсудим результаты.", candidate, "7АБВ"),
            (original + " " + original, candidate, "7АБВ"),
            (original, candidate, "7АБВ, 7АБВ'а"),
            (original, candidate, "7АБВ, поиск внутри 7АБВ"),
            ("Внутри 7АБВ и обсудим результаты.", "Внутри 7АБВ'а и обсудим результаты.", "7АБВ")
        ] {
            XCTAssertNil(RussianRecognition.restoringNumericEndings(original: source, candidate: retry, vocabulary: glossary), source)
        }
    }
    func testLocalRepairNeverEditsQuotedCodeOrURLContent() {
        let candidate = "Мы говорили с Анжелой по этому вопросу."
        for original in ["Мы говорили «Санджелой по этому вопросу»." ,
                         "Мы говорили `Санджелой по этому вопросу`.",
                         "Мы говорили https://example.com/Санджелой по этому вопросу."] {
            XCTAssertNil(RussianRecognition.localizedRepair(original: original, candidate: candidate,
                corroboration: candidate, vocabulary: "Анжела"), original)
        }
        let plain = "Мы говорили Санджелой по этому вопросу."
        for literal in ["Мы говорили «с Анжелой по этому вопросу».",
                        "Мы говорили `с Анжелой по этому вопросу`."] {
            XCTAssertNil(RussianRecognition.localizedRepair(original: plain, candidate: literal,
                corroboration: candidate, vocabulary: "Анжела"), literal)
            XCTAssertNil(RussianRecognition.localizedRepair(original: plain, candidate: candidate,
                corroboration: literal, vocabulary: "Анжела"), literal)
        }
        let acronym = "Вчера говорили с руководителем ЦРТС. Мы можем обсудить сроки."
        for original in ["Вчера говорили с руководителем «PRTS». Мы можем обсудить сроки.",
                         "Вчера говорили с руководителем `PRTS`. Мы можем обсудить сроки.",
                         "Вчера говорили с руководителем https://example.com/PRTS. Мы можем обсудить сроки."] {
            XCTAssertNil(RussianRecognition.localizedRepair(original: original, candidate: acronym,
                corroboration: acronym, vocabulary: ""), original)
        }
    }
    func testPhoneticGlossaryEvidenceRequiresIndependentAgreement() {
        let dictionary = SpokenVocabulary("YClients, Retail Media")
        let source = "Передадим данные вай-клиенты, обсудим Retail Media."
        let raw = "Передадим данные в Vie Clince, обсудим Rity Media."
        let candidate = "Передадим данные в YClients, обсудим Retail Media."
        XCTAssertEqual(dictionary.promptHypothesis(source), "Передадим данные YClients, обсудим Retail Media.")
        XCTAssertEqual(revisedText(original: source, candidate: candidate, corroboration: raw,
            hypothesis: dictionary.promptHypothesis(raw), vocabulary: "YClients, Retail Media", usesCyrillicHints: false),
            "Передадим данные в YClients, обсудим Retail Media.")
        for (original, confirmed, context) in [
            ("Передадим данные новым клиентам, обсудим Retail Media.", raw, "YClients, Retail Media"),
            (source, "Передадим данные в другой сервис, обсудим Retail Media.", "YClients, Retail Media"),
            (source, raw, "YClients, Retail Media, вай-клиенты"),
            ("Передадим данные «вай-клиенты», обсудим Retail Media.", raw, "YClients, Retail Media")
        ] {
            let guessed = SpokenVocabulary(context).promptHypothesis(confirmed)
            XCTAssertNil(revisedText(original: original, candidate: candidate, corroboration: confirmed,
                hypothesis: guessed, vocabulary: context, usesCyrillicHints: false), original)
        }
        let wrongPreposition = "Передадим данные с YClients, обсудим Retail Media."
        XCTAssertNil(revisedText(original: source, candidate: wrongPreposition, corroboration: raw,
            hypothesis: wrongPreposition, vocabulary: "YClients, Retail Media", usesCyrillicHints: false))
        for original in ["Передадим данные не вай-клиенты, обсудим Retail Media.",
                         "Передадим данные `вай-клиенты`, обсудим Retail Media.",
                         "Передадим данные к вай-клиенты, обсудим Retail Media."] {
            XCTAssertNil(revisedText(original: original, candidate: candidate, corroboration: raw,
                hypothesis: dictionary.promptHypothesis(raw), vocabulary: "YClients, Retail Media", usesCyrillicHints: false), original)
        }
    }

    func testPhoneticRepairPreservesSourceWhenBothDecodersAddConjunction() {
        let original = "Передадим данные вай-клиенты, обсудим Retail Media."
        let raw = "Передадим данные в Vie Clints и обсудим Rity Media."
        let candidate = "Передадим данные в YClients и обсудим Retail Media."
        let vocabulary = "YClients, Retail Media"
        let hypothesis = "Передадим данные в YClients и обсудим Retail Media."
        XCTAssertEqual(revisedText(original: original, candidate: candidate, corroboration: raw,
            hypothesis: hypothesis, vocabulary: vocabulary, usesCyrillicHints: false),
            "Передадим данные в YClients, обсудим Retail Media.")
        XCTAssertNil(revisedText(original: original, candidate: candidate, corroboration: raw,
            hypothesis: "Передадим данные в YClients обсудим Retail Media.", vocabulary: vocabulary,
            usesCyrillicHints: false))
        XCTAssertNil(revisedText(original: original,
            candidate: "Передадим данные в YClients или обсудим Retail Media.", corroboration: raw,
            hypothesis: "Передадим данные в YClients или обсудим Retail Media.", vocabulary: vocabulary,
            usesCyrillicHints: false))
    }
    func testDictionaryAcronymCaseEndingNeedsAgreementAndUniqueAnchors() {
        let original = "Это команда 2ГИС перед запуском."
        let candidate = "Это команда 2ГИС'а перед запуском."
        XCTAssertEqual(RussianRecognition.generalDictionaryRepair(original: original, candidate: candidate,
            hypothesis: candidate, vocabulary: "2ГИС"), candidate)
        XCTAssertEqual(RussianRecognition.generalDictionaryRepair(original: candidate, candidate: original,
            hypothesis: original, vocabulary: "2ГИС"), original)
        XCTAssertNil(RussianRecognition.generalDictionaryRepair(original: original, candidate: candidate,
            hypothesis: original, vocabulary: "2ГИС"))
        XCTAssertNil(RussianRecognition.generalDictionaryRepair(original: original + " " + original, candidate: candidate,
            hypothesis: candidate, vocabulary: "2ГИС"))
        XCTAssertNil(RussianRecognition.generalDictionaryRepair(original: original, candidate: candidate,
            hypothesis: candidate, vocabulary: "2ГИС, 2ГИС'а"))
    }
    func testFusedDictionaryNameCanUseTwoEditsWithIndependentAgreement() {
        let original = "Обсуждали это с B2C, Санджело допустим, или с Сергеенко?"
        let candidate = "Обсуждали это с Бетусси, с Анжелой допустим, или с Сергеем?"
        let raw = "Обсуждали это с BTS, с Анжелой, допустим, или с Сергеем?"
        XCTAssertEqual(RussianRecognition.localizedRepair(original: original, candidate: candidate,
            corroboration: raw, vocabulary: "B2C, Анжела"),
            "Обсуждали это с B2C, с Анжелой допустим, или с Сергеенко?")
        XCTAssertNil(RussianRecognition.localizedRepair(original: original, candidate: candidate,
            corroboration: raw, vocabulary: "B2C, Анжела, Анджела"))
        XCTAssertNil(RussianRecognition.localizedRepair(original: original.replacingOccurrences(of: "Санджело", with: "Сандреем"),
            candidate: candidate, corroboration: raw, vocabulary: "Анжела"))
        XCTAssertNil(RussianRecognition.localizedRepair(original: original, candidate: candidate,
            corroboration: original, vocabulary: "Анжела"))
    }
    func testDictionaryRepairAcceptsOnlyAgreedExplicitHyphenatedCompound() {
        let original = "Мы создаём профиль сегодня и обсуждаем запуск."
        let heard = "Мы соцдем-профиль сегодня и обсуждаем запуск."
        XCTAssertEqual(RussianRecognition.generalDictionaryRepair(original: original, candidate: heard,
            hypothesis: heard, vocabulary: "соцдем-профиль"), heard)
        for (source, candidate, evidence, glossary) in [
            (original, heard, original, "соцдем-профиль"),
            (original, "Мы соцдем профиль сегодня и обсуждаем запуск.", "Мы соцдем профиль сегодня и обсуждаем запуск.", "соцдем-профиль"),
            (original, heard, heard, "соцдем профиль"),
            ("Мы не профиль сегодня и обсуждаем запуск.", heard, heard, "соцдем-профиль"),
            ("Мы создаём профиль сегодня и обсуждаем запуск.", heard, heard, "соцдем-профиль, профиль")
        ] {
            XCTAssertNil(RussianRecognition.generalDictionaryRepair(original: source, candidate: candidate,
                hypothesis: evidence, vocabulary: glossary), candidate)
        }
    }
    func testNearbyDictionarySurnameMayRepairAnUnknownName() {
        let original = "Мы говорили с Максимом Магнатовым, там будет встреча."
        let heard = "Мы говорили с Максимом Игнатовым, там будет встреча."
        XCTAssertEqual(RussianRecognition.generalDictionaryRepair(original: original, candidate: heard,
            hypothesis: heard, vocabulary: "Игнатов"), heard)
        XCTAssertNil(RussianRecognition.generalDictionaryRepair(original: "Мы говорили с Максимом Сидоровым, там будет встреча.",
            candidate: heard, hypothesis: heard, vocabulary: "Игнатов"))
        XCTAssertNil(RussianRecognition.generalDictionaryRepair(original: original, candidate: heard,
            hypothesis: heard, vocabulary: "Игнатов, Магнатов"))
        XCTAssertNil(RussianRecognition.generalDictionaryRepair(original: original, candidate: heard,
            hypothesis: original, vocabulary: "Игнатов"))
    }
    func testRepeatedDictionaryTermRepairsOnlyAgreedAdjacentRun() {
        let original = "Возник вопрос ГИС, ГИС может здесь помочь."
        let agreed = "Возник вопрос к ZX. ZX может здесь помочь."
        XCTAssertEqual(RussianRecognition.generalDictionaryRepair(original: original, candidate: agreed,
            hypothesis: agreed, vocabulary: "ZX"), agreed)
        let other = "Возник вопрос к AB. AB может здесь помочь."
        XCTAssertEqual(RussianRecognition.generalDictionaryRepair(original: original, candidate: other,
            hypothesis: other, vocabulary: "AB"), other)
        for (source, candidate, hypothesis, vocabulary) in [
            (original, agreed, original, "ZX"),
            (original, "Возник вопрос к ZX. Да ZX может здесь помочь.", "Возник вопрос к ZX. Да ZX может здесь помочь.", "ZX"),
            ("Возник вопрос не ГИС может здесь помочь.", agreed, agreed, "ZX"),
            ("Возник вопрос Анна ГИС может здесь помочь.", agreed, agreed, "ZX"),
            (original, agreed, agreed, "ZX, ГИС"),
            (original + " " + original, agreed, agreed, "ZX"),
            ("Возник вопрос «ГИС, ГИС» может здесь помочь.", agreed, agreed, "ZX"),
            (original, agreed, "Возник вопрос к ZX, ZX может здесь помочь.", "ZX")
        ] {
            XCTAssertNil(RussianRecognition.generalDictionaryRepair(original: source, candidate: candidate,
                hypothesis: hypothesis, vocabulary: vocabulary), source)
        }
    }
    func testGeneralDictionaryRepairReplacesTwoCorruptedWordsWithTerm() {
        let original = "Настя делает все знает, что будет заезд."
        let heard = "Настя Дёгтева знает, что будет заезд."
        XCTAssertEqual(RussianRecognition.generalDictionaryRepair(original: original, candidate: heard,
            hypothesis: heard, vocabulary: "Дёгтева"), heard)
        XCTAssertNil(RussianRecognition.generalDictionaryRepair(original: "Настя не все знает, что будет заезд.", candidate: heard,
            hypothesis: heard, vocabulary: "Дёгтева"))
    }

    func testGeneralDictionaryRepairAllowsUnrelatedQuotation() {
        let original = "Вопрос ГИС ГИС может здесь помочь, обсуждаем «социальную полезность»."
        let heard = "Вопрос ГИС GR может здесь помочь, обсуждаем «социальную полезность»."
        XCTAssertEqual(RussianRecognition.generalDictionaryRepair(original: original, candidate: heard,
            hypothesis: heard, vocabulary: "GR"), heard)
    }

    func testGeneralDictionaryRepairKeepsApostropheCaseEnding() {
        let original = "Мы работали с гизом перед запуском."
        let heard = "Мы работали с 2ГИС'ом перед запуском."
        XCTAssertEqual(RussianRecognition.generalDictionaryRepair(original: original, candidate: heard,
            hypothesis: heard, vocabulary: "2ГИС"), heard)
    }

    func testInstrumentalEmRequiresAcousticAgreementAndPreservesExplicitForms() {
        for acronym in ["API", "QX"] {
            let original = "Мы работали с \(acronym) перед запуском."
            let heard = "Мы работали с \(acronym)'ем перед запуском."
            XCTAssertEqual(RussianRecognition.generalDictionaryRepair(original: original, candidate: heard,
                hypothesis: heard, vocabulary: acronym), heard)
            XCTAssertNil(RussianRecognition.generalDictionaryRepair(original: original, candidate: heard,
                hypothesis: original, vocabulary: acronym))

            let otherEnding = "Мы работали с \(acronym)'ом перед запуском."
            XCTAssertEqual(RussianRecognition.generalDictionaryRepair(original: otherEnding, candidate: heard,
                hypothesis: heard, vocabulary: acronym), heard)
            XCTAssertNil(RussianRecognition.generalDictionaryRepair(original: otherEnding, candidate: heard,
                hypothesis: heard, vocabulary: "\(acronym), \(acronym)'ом"))
        }
    }

    func testGeneralDictionaryRepairSplitsFusedPrepositionOnlyOnAgreement() {
        let original = "Потом будут обращения ПАПИ причём они продолжатся."
        let heard = "Потом будут обращения по API причём они продолжатся."
        XCTAssertEqual(RussianRecognition.generalDictionaryRepair(original: original, candidate: heard,
            hypothesis: heard, vocabulary: "API"), heard)
        XCTAssertNil(RussianRecognition.generalDictionaryRepair(original: original, candidate: heard,
            hypothesis: "Потом будут обращения к API причём они продолжатся.", vocabulary: "API"))
    }
    func testGeneralDictionaryRepairOnlyChangesAgreedTermAtSameAnchors() {
        let original = "Вопрос ГИС ГИС может здесь помочь."
        let hypothesis = "Вопрос ГИС GR может здесь помочь."
        let candidate = "Вопрос ГИС GR может здесь работать."
        XCTAssertEqual(RussianRecognition.generalDictionaryRepair(original: original, candidate: candidate,
            hypothesis: hypothesis, vocabulary: "GR"), "Вопрос ГИС GR может здесь помочь.")
        XCTAssertEqual(RussianRecognition.generalDictionaryRepair(original: "Настя делает все знает про это.",
            candidate: "Настя делает Дёгтева знает про это.", hypothesis: "Настя делает Дёгтева знает про это.",
            vocabulary: "Дёгтева"), "Настя делает Дёгтева знает про это.")
    }

    func testGeneralDictionaryRepairUsesRawIndependentAudioNotPromptHint() {
        let original = "Вопрос ГИС ГИС может здесь помочь."
        let candidate = "Вопрос ГИС GR может здесь помочь."
        XCTAssertEqual(revisedText(original: original, candidate: candidate,
            corroboration: "Вопрос ГИС джар может здесь помочь.", hypothesis: candidate,
            vocabulary: "GR", usesCyrillicHints: false), candidate)
        XCTAssertNil(revisedText(original: original, candidate: candidate,
            corroboration: original, hypothesis: candidate, vocabulary: "GR", usesCyrillicHints: false))
        XCTAssertEqual(revisedText(original: original, candidate: candidate,
            corroboration: "Вопрос ГИС pronunciation может здесь помочь.", hypothesis: candidate,
            vocabulary: "GR", usesCyrillicHints: false, dictionaryCorroboration: candidate), candidate)
    }

    func testGeneralDictionaryRepairRejectsUnconfirmedAmbiguousOrProtectedSpans() {
        let source = "Вопрос ГИС ГИС может здесь помочь."
        let revised = "Вопрос ГИС GR может здесь помочь."
        for (original, candidate, hypothesis, vocabulary) in [
            (source, revised, source, "GR"),
            (source + " " + source, revised, revised, "GR"),
            (source, revised, revised, "GR, ГИС"),
            ("Вопрос карта сайта может здесь помочь.", "Вопрос карта GR может здесь помочь.",
                "Вопрос карта GR может здесь помочь.", "GR, карта сайта"),
            ("Вопрос ГИС 24 может здесь помочь.", revised, revised, "GR"),
            ("Вопрос ГИС не может здесь помочь.", revised, revised, "GR"),
            ("Вопрос ГИС «ГИС» может здесь помочь.", revised, revised, "GR"),
            ("Вопрос ГИС /ГИС может здесь помочь.", revised, revised, "GR"),
            ("Вопрос ГИС Анна может здесь помочь.", revised, revised, "GR")
        ] {
            XCTAssertNil(RussianRecognition.generalDictionaryRepair(original: original, candidate: candidate,
                hypothesis: hypothesis, vocabulary: vocabulary), original)
        }
    }
    func testDictionaryRepairRequiresFreshAudioAgreementForAnOmittedRepeatedLetter() {
        let original = "Она ходила в AMP и недавно мы получили ответ."
        let candidate = "Она ходила в АМПП и недавно мы получили ответ."
        XCTAssertEqual(RussianRecognition.localizedDictionaryRepair(original: original, candidate: candidate,
            hypothesis: candidate, vocabulary: "АМПП"), candidate)
        for vocabulary in ["", "АМПП, AMP", "АМПП, АМП", "АМПП, ААМП"] {
            XCTAssertNil(RussianRecognition.localizedDictionaryRepair(original: original, candidate: candidate,
                hypothesis: candidate, vocabulary: vocabulary), vocabulary)
        }
        XCTAssertNil(RussianRecognition.localizedDictionaryRepair(original: original, candidate: candidate,
            hypothesis: original, vocabulary: "АМПП"))
        XCTAssertNil(RussianRecognition.localizedDictionaryRepair(original: "Она ходила в AMX и недавно мы получили ответ.",
            candidate: candidate, hypothesis: candidate, vocabulary: "АМПП"))
    }

    func testDictionaryGuidedRetryCannotRewriteTheWholeTurn() {
        let original = "Мы её знакомили с руководителем PRTS. Мы можем онлайн сделать встречу."
        let hypothesis = "Мы её знакомили с руководителем ЦРТС. Мы можем онлайн сделать встречу."
        let candidate = "Мы её познакомили с руководителем ЦРТС. Мы можем онлайн организовать встречу."
        XCTAssertEqual(revisedText(original: original, candidate: candidate, corroboration: original,
            hypothesis: hypothesis, vocabulary: "ЦРТС", usesCyrillicHints: true), hypothesis)
        XCTAssertNil(revisedText(original: original,
            candidate: "Мы её познакомили с новым руководителем ЦРТС. Завтра будем онлайн обсуждать новую встречу.",
            corroboration: original, hypothesis: hypothesis, vocabulary: "ЦРТС", usesCyrillicHints: true))
    }

    func testUnhintedAcousticRecheckRetainsExistingAcceptanceRules() {
        let original = "Мы обсудим сроки запуска в четверг."
        let candidate = "Мы обсудим сроки запуска уже в четверг."
        XCTAssertEqual(revisedText(original: original, candidate: candidate, corroboration: candidate,
            hypothesis: candidate, vocabulary: "", usesCyrillicHints: false), candidate)
    }

    func testUnhintedRetryPreservesAnIndependentlyRecognizedNameAndPreposition() {
        let original = "Вчера мы обсуждали это с B2C, с Анжелой допустим, или с Сергеем после встречи."
        let corroboration = "Вчера мы обсудили это с BTS, с Анжелой, допустим, или с Сергеем после встречи."
        for candidate in [
            "Вчера мы обсуждали это с B2C, Санджело допустим, или с Сергеенко после встречи.",
            "Вчера мы обсуждали это с B2C, Анжелой допустим, или с Сергеем после встречи.",
            "Вчера мы обсуждали это с B2C, допустим, или с Сергеем после встречи.",
            "Вчера мы обсуждали это с B2C, с Анжелой около офиса или с Сергеем после встречи.",
        ] {
            XCTAssertNil(revisedText(original: original, candidate: candidate, corroboration: corroboration,
                hypothesis: corroboration, vocabulary: "Анжела, B2C", usesCyrillicHints: false), candidate)
        }
        let improved = "Вчера мы обсудили это с B2C, с Анжелой, допустим, или с Сергеем после встречи."
        XCTAssertEqual(revisedText(original: original, candidate: improved, corroboration: corroboration,
            hypothesis: corroboration, vocabulary: "Анжела, B2C", usesCyrillicHints: false),
            original.replacingOccurrences(of: "обсуждали", with: "обсудили"))
    }

    func testUnhintedRetryPreservesEachConfirmedAcronymOccurrence() {
        let original = "Мы работали с отделом ЦРТС. Мы можем назвать итог. Вчера говорили с отделом ЦРТС. Мы можем повторить."
        let candidate = "Мы работали с отделом ЦРТС. Мы можем назвать итог. Вчера говорили с отделом PRTS. Мы можем повторить."
        XCTAssertNil(revisedText(original: original, candidate: candidate, corroboration: original,
            hypothesis: original, vocabulary: "", usesCyrillicHints: false))
    }

    func testOnlyRussianUtterancesWithDifferentWordsAreRechecked() {
        XCTAssertTrue(RussianRecognition.shouldRecheck(language: "Russian", duration: 4, original: "Поговорили с Анной и Столей", alternative: "Поговорили с Анной и с Толей"))
        XCTAssertFalse(RussianRecognition.shouldRecheck(language: "English", duration: 4, original: "We talked about the launch", alternative: "Мы говорили о запуске"))
        XCTAssertFalse(RussianRecognition.shouldRecheck(language: "Russian", duration: 1, original: "Да", alternative: "Ну да"))
        XCTAssertFalse(RussianRecognition.shouldRecheck(language: "Russian", duration: 4, original: "Всё готово, да.", alternative: "Все готово — да!"))
        XCTAssertFalse(RussianRecognition.shouldRecheck(language: "Russian", duration: 4, original: "Обсудили сроки запуска", alternative: ""))
    }

    func testUnrelatedOrInvalidAlternativesDoNotBiasRecognition() {
        XCTAssertFalse(RussianRecognition.shouldRecheck(language: "Russian", duration: 4, original: "Обсудили сроки запуска проекта", alternative: "Да"))
        XCTAssertFalse(RussianRecognition.shouldRecheck(language: "Russian", duration: 4, original: "Обсудили сроки запуска проекта", alternative: "Обсудили сроки запуска 项目"))
    }

    func testRecheckPreservesRecognizedVocabularyPhrases() {
        let original = "Проверим Северный Атлас и Геопэй в четверг"
        XCTAssertFalse(RussianRecognition.accepts(candidate: "Проверим северный адрес и геопий в четверг", original: original, vocabulary: "Северный Атлас, Геопэй"))
        XCTAssertTrue(RussianRecognition.accepts(candidate: "Проверим Северный Атлас и Геопэй уже в четверг.", original: original, vocabulary: "Северный Атлас, Геопэй"))
        XCTAssertTrue(RussianRecognition.accepts(candidate: "Проверим сроки запуска уже в четверг.", original: "Проверим сроки запуска в четверг", vocabulary: "Северный Атлас, Геопэй"))
    }

    func testARecheckCannotReplaceSpeechWithEmptyForeignOrTruncatedText() {
        let original = "Мы договорились проверить показатели перед запуском нового проекта"
        for text in ["", "Мы договорились", "Мы договорились проверить показатели перед запуском 新项目"] {
            XCTAssertFalse(RussianRecognition.accepts(candidate: text, original: original, vocabulary: ""))
        }
    }

    func testVocabularyMatchingUsesWholeWordsAndPhrases() {
        XCTAssertTrue(RussianRecognition.accepts(candidate: "На улице уже наступила весна", original: "На улице уже наступила весна", vocabulary: "Ли, Нау"))
        XCTAssertFalse(RussianRecognition.accepts(candidate: "Проверим новый атлас сегодня", original: "Проверим Северный Атлас сегодня", vocabulary: "Северный Атлас\nГеопэй"))
    }

    func testLocalRepairSplitsNameWithoutChangingVocabularyOrCopyingOverlappingSpeech() {
        let original = "Кто обсуждал это с B2C, Санджелой допустим или с Сергеем?"
        let candidate = "Кто обсудил это с BTUC, с Анжелой, допустим, или с Сергеем Петровым?"
        let corroboration = "Кто обсуждал это с BTUC, с Анжелой, допустим, или с Сергеем Петровым?"
        XCTAssertEqual(RussianRecognition.localizedRepair(original: original, candidate: candidate, corroboration: corroboration, vocabulary: "B2C"),
                       "Кто обсуждал это с B2C, с Анжелой допустим или с Сергеем?")
    }

    func testLocalRepairRestoresMissingPrepositionWithoutRepeatingIt() {
        let original = "Кто обсуждал это с B2C, Анжелой допустим, или с Сергеем?"
        let candidate = "Кто обсуждал это с BTUC, с Анжелой допустим, или с Сергеем?"
        let corroboration = "Кто обсудил это с BTUC, с Анжелой, допустим, или с Сергеем?"
        let corrected = "Кто обсуждал это с B2C, с Анжелой допустим, или с Сергеем?"
        XCTAssertEqual(RussianRecognition.localizedRepair(original: original, candidate: candidate, corroboration: corroboration, vocabulary: "B2C"), corrected)
        XCTAssertNil(RussianRecognition.localizedRepair(original: corrected, candidate: candidate, corroboration: corroboration, vocabulary: "B2C"))
    }

    func testLocalRepairKeepsExistingPrepositionsAndConjunctions() {
        let candidate = "Мы обсуждали вопрос с Анжелой и Сергеем перед встречей."
        for preceding in ["между", "перед", "над", "со", "и"] {
            let original = "Мы обсуждали вопрос \(preceding) Анжелой и Сергеем перед встречей."
            XCTAssertNil(RussianRecognition.localizedRepair(original: original, candidate: candidate, corroboration: candidate, vocabulary: ""), original)
        }
    }

    func testLocalRepairCorrectsAcronymWithoutCopyingAnExtraPrefix() {
        let original = "Вчера говорили с руководителем PRTS. Мы можем обсудить сроки."
        let candidate = "Вчера говорили с руководителем ЦРТС. Мы можем обсудить сроки."
        let corroboration = "Вчера говорили с руководителем PR-ЦРТС. Мы можем обсудить сроки."
        let expected = "Вчера говорили с руководителем ЦРТС. Мы можем обсудить сроки."
        XCTAssertEqual(RussianRecognition.localizedRepair(original: original, candidate: candidate, corroboration: corroboration, vocabulary: ""), expected)
        XCTAssertEqual(RussianRecognition.localizedRepair(original: original, candidate: corroboration, corroboration: corroboration, vocabulary: ""), expected)
    }

    func testDictionaryRepairChangesOnlyExplicitAcronymAtConfirmedLocation() {
        let original = "Вчера говорили с руководителем PRTS. Мы можем обсудить сроки."
        let candidate = "Недавно встретились с руководителем ЦРТС. Мы можем обсудить другое."
        let hypothesis = "Вчера говорили с руководителем ЦРТС. Мы можем обсудить сроки."
        XCTAssertEqual(RussianRecognition.localizedDictionaryRepair(original: original, candidate: candidate, hypothesis: hypothesis, vocabulary: "B2C; ЦРТС"),
                       "Вчера говорили с руководителем ЦРТС. Мы можем обсудить сроки.")

        for vocabulary in ["", "цртс", "ЦРТС Новгорода", "ЦРТС, PRTS"] {
            XCTAssertNil(RussianRecognition.localizedDictionaryRepair(original: original, candidate: candidate, hypothesis: hypothesis, vocabulary: vocabulary))
        }
        XCTAssertNil(RussianRecognition.localizedDictionaryRepair(original: original, candidate: candidate,
            hypothesis: "Вчера говорили с коллегой ЦРТС. Мы можем обсудить сроки.", vocabulary: "ЦРТС"))
        XCTAssertNil(RussianRecognition.localizedDictionaryRepair(original: original + " " + original, candidate: candidate,
            hypothesis: hypothesis, vocabulary: "ЦРТС"))
    }

    func testDictionaryRepairDoesNotTreatPromptedNamesAsAcousticEvidence() {
        let original = "Вчера мы говорили Санджелой по этому вопросу."
        let candidate = "Вчера мы говорили с Анжелой по этому вопросу."
        XCTAssertNil(RussianRecognition.localizedDictionaryRepair(original: original, candidate: candidate,
            hypothesis: candidate, vocabulary: "Анжела, с Анжелой"))
    }

    func testLocalRepairRequiresIndependentAgreementAtTheSameOccurrence() {
        let original = "Мы уже говорили с Анной и Столей по этому вопросу."
        let candidate = "Мы уже говорили с Анной и с Толей по этому вопросу."
        for corroboration in [
            "Мы уже говорили с Анной и с Колей по этому вопросу.",
            "С Толей разговаривали вчера. Мы уже говорили с Анной и Столей по этому вопросу.",
            "Мы уже говорили с Анной и с. Толей по этому вопросу.",
        ] {
            XCTAssertNil(RussianRecognition.localizedRepair(original: original, candidate: candidate, corroboration: corroboration, vocabulary: ""))
        }
    }

    func testLocalRepairLeavesAmbiguousOccurrencesUnchanged() {
        let original = "Вчера говорили Столей по этому вопросу, сегодня говорили Столей по этому вопросу."
        let candidate = "Вчера говорили с Толей по этому вопросу, сегодня говорили с Толей по этому вопросу."
        XCTAssertNil(RussianRecognition.localizedRepair(original: original, candidate: candidate, corroboration: candidate, vocabulary: ""))
    }

    func testLocalRepairProtectsEachDictionaryOccurrence() {
        let original = "Мы уже говорили с Анной и Столей по этому вопросу. Это был Столей."
        let candidate = "Мы уже говорили с Анной и с Толей по этому вопросу. Это был Столей."
        XCTAssertNil(RussianRecognition.localizedRepair(original: original, candidate: candidate, corroboration: candidate, vocabulary: "Столей"))
    }

    func testLocalRepairLeavesEnglishAndUnrelatedAcronymsUnchanged() {
        for (original, candidate) in [
            ("We discussed PRTS in the report.", "We discussed ЦРТС in the report."),
            ("Мы обсуждали с командой NASA. Завтра будет новая встреча.", "Мы обсуждали с командой ЦРТС. Завтра будет новая встреча."),
            ("Мы обсуждали PRTS с командой вчера.", "Мы обсуждали PRTS с командой вчера. ЦРТС тоже присутствовали."),
        ] {
            XCTAssertNil(RussianRecognition.localizedRepair(original: original, candidate: candidate, corroboration: candidate, vocabulary: ""))
        }
    }
    func testNumericNearMissNeedsFreshAnchoredAudioAndPreservesEnding() {
        let vocabulary = SpokenVocabulary("2ГИС, 7АБВ")
        let source = "Ты пересекался с Дугисом до этого много."
        XCTAssertEqual(vocabulary.numericRepairContext(in: source), "2ГИС'ом")
        XCTAssertEqual(vocabulary.restoringNumericName(original: source, candidate: "Ты пересекался с 2ГИС'ом до этого давно."),
                       "Ты пересекался с 2ГИС'ом до этого много.")
        let other = "Мы вчера говорили в Семабве про наш план."
        XCTAssertEqual(vocabulary.numericRepairContext(in: other), "7АБВ'е")
        XCTAssertEqual(vocabulary.restoringNumericName(original: other, candidate: "Мы вчера говорили в 7АБВ'е про наш план."),
                       "Мы вчера говорили в 7АБВ'е про наш план.")
        for candidate in ["Ты пересекался с 2ГИС до этого много.", "Ты пересекался с 2ГИС'е до этого много.",
                          "Ты общался с 2ГИС'ом до этого много.", "Ты пересекался с 2ГИС'ом после этого много.",
                          "Ты пересекался с `2ГИС'ом` до этого много.",
                          "Ты пересекался с 2ГИС'ом до этого и ты пересекался с 2ГИС'ом до этого много."] {
            XCTAssertNil(vocabulary.restoringNumericName(original: source, candidate: candidate), candidate)
        }
    }

    func testNumericNearMissRejectsAmbiguityWeakFormsAndProtectedText() {
        for (source, glossary) in [
            ("Ты пересекался с Дугисом до этого много.", "2ГИС, Дугис"),
            ("Ты пересекался с Дугисом до этого много.", "2ГИС, 2ГИС'ом"),
            ("Ты пересекался с Дугисом до этого много.", "2ГИС, пересекался с Дугисом"),
            ("Мы говорили про Дагестан до этого много.", "2ГИС"),
            ("Мы говорили про Догес до этого много.", "2ГИС"),
            ("Ты пересекался с «Дугисом» до этого много.", "2ГИС"),
            ("Ты пересекался с `Дугисом` до этого много.", "2ГИС"),
            ("Ты пересекался с https://example.com/Дугисом до этого много.", "2ГИС"),
            ("Ты пересекался с 2ГИС'ом до этого много.", "2ГИС"),
            ("Ты пересекался с Дугисом до этого и ты пересекался с Дугисом до этого.", "2ГИС")
        ] {
            XCTAssertNil(SpokenVocabulary(glossary).numericRepairContext(in: source), source)
        }
    }

    func testSharedAlphabetSlavicIntrusionNextToInitialismRecoversWithRussianRereadAndPreservesUkrainian() throws {
        let source = "Сделала развороты для всех, у кого есть карты KPI, у кого нет картки KPI, даты выплаты."
        let heard = "А-а, сделала развороты для всех, у кого есть карты KPI, у кого нет карт KIPI, даты выплаты."
        let unpromptedReread = "сделала развороты для всех, у кого есть карты КПА и у кого нет карт КПА, даты выплаты."
        let expected = "Сделала развороты для всех, у кого есть карты KPI, у кого нет карт KPI, даты выплаты."

        let repair = try XCTUnwrap(RussianRecognition.sharedAlphabetSpelling(original: source, heard: heard, vocabulary: "KPI"))
        XCTAssertEqual(repair.confirmedText(language: "Russian", reread: unpromptedReread), expected)

        for nonRussian in ["Ukrainian", "Belarusian", "Polish", nil] {
            XCTAssertNil(repair.confirmedText(language: nonRussian, reread: unpromptedReread))
        }
        XCTAssertNil(repair.confirmedText(language: "Russian",
            reread: "сделала развороты для всех, у кого есть карты КПА и у кого нет картки КПА, даты выплаты."))
        XCTAssertNil(RussianRecognition.sharedAlphabetSpelling(original: source, heard: heard, vocabulary: "KPI, картки"))
        XCTAssertNil(RussianRecognition.sharedAlphabetSpelling(
            original: source.replacingOccurrences(of: "картки", with: "«картки»"), heard: heard, vocabulary: "KPI"))
        XCTAssertNil(RussianRecognition.sharedAlphabetSpelling(
            original: source.replacingOccurrences(of: "картки", with: "Картки"), heard: heard, vocabulary: "KPI"))
    }

    func testGeneralDictionaryRepairReplacesRepeatedAcronymMisrecognitionAndHomophonousModifier() {
        let original = "В целом, во всех экосистемах едины, что есть некая CLTV клиента, и это Сила ТВ распространяется дальше локацией на разные сценарии."
        let corroboration = "в целом во всех экосистемах едины что есть некая си эл ти ви клиента и эта си эл ти ви распространяется дальше локацией на разные сценарии"
        let dictionaryCorroboration = SpokenVocabulary("CLTV").apply(to: corroboration)
        let candidate = "В целом, во всех экосистемах едины, что есть некая CLTV клиента, и эта CLTV распространяется дальше локацией на разные сценарии."
        let expected = "В целом, во всех экосистемах едины, что есть некая CLTV клиента, и эта CLTV распространяется дальше локацией на разные сценарии."
        XCTAssertEqual(
            revisedText(original: original, candidate: candidate, corroboration: corroboration,
                hypothesis: candidate, vocabulary: "CLTV", usesCyrillicHints: false,
                dictionaryCorroboration: dictionaryCorroboration),
            expected
        )

        let sameModifier = "В целом, во всех экосистемах едины, что есть некая CLTV клиента, и это CLTV распространяется дальше локацией на разные сценарии."
        XCTAssertEqual(
            RussianRecognition.generalDictionaryRepair(original: original, candidate: sameModifier,
                hypothesis: sameModifier, vocabulary: "CLTV"),
            sameModifier
        )

        let twoErrors = "В целом, во всех экосистемах едины, что есть некое SLT клиента, и это Сила ТВ распространяется дальше локацией на разные сценарии."
        XCTAssertEqual(
            RussianRecognition.generalDictionaryRepair(original: twoErrors, candidate: candidate,
                hypothesis: candidate, vocabulary: "CLTV"),
            expected
        )

        // Negative controls: personal names, unrelated phrases, and quoted literals stay untouched.
        for badSource in [
            "В целом, во всех экосистемах едины, что есть некая CLTV клиента, и это Вики распространяется дальше локацией на разные сценарии.",
            "В целом, во всех экосистемах едины, что есть некая CLTV клиента, и это Петя Петров распространяется дальше локацией на разные сценарии.",
            "В целом, во всех экосистемах едины, что есть некая CLTV клиента, и это Настя Дёмина распространяется дальше локацией на разные сценарии.",
            "В целом, во всех экосистемах едины, что есть некая CLTV клиента, и это Джон Смит распространяется дальше локацией на разные сценарии.",
            "В целом, во всех экосистемах едины, что есть некая CLTV клиента, и это «Сила ТВ» распространяется дальше локацией на разные сценарии."
        ] {
            XCTAssertNil(
                RussianRecognition.generalDictionaryRepair(original: badSource, candidate: candidate,
                    hypothesis: candidate, vocabulary: "CLTV"),
                badSource
            )
        }
    }

    func testGeneralDictionaryRepairHandlesNumericNearMissesShortNamesAndUtteranceEdges() {
        // Numeric acronym near-misses (interior, leading edge, trailing edge) and negative controls.
        for (original, agreed, vocabulary, expected) in [
            ("Мы открыли 2GC на новом телефоне.", "Мы открыли 2GIS на новом телефоне.", "2GIS", "Мы открыли 2GIS на новом телефоне."),
            ("Мы открыли 2GS на новом телефоне.", "Мы открыли 2GIS на новом телефоне.", "2GIS", "Мы открыли 2GIS на новом телефоне."),
            ("Мы открыли VAGIS на новом телефоне.", "Мы открыли 2GIS на новом телефоне.", "2GIS", "Мы открыли 2GIS на новом телефоне."),
            ("Мы открыли карту 2GC'а вчера.", "Мы открыли карту 2GIS'а вчера.", "2GIS", "Мы открыли карту 2GIS'а вчера."),
            ("Мы открыли карту 2ГЕС'а вчера.", "Мы открыли карту 2ГИС'а вчера.", "2ГИС", "Мы открыли карту 2ГИС'а вчера."),
            ("2GC работает стабильно каждый день.", "2GIS работает стабильно каждый день.", "2GIS", "2GIS работает стабильно каждый день."),
            ("Мы каждый день открываем 2GC", "Мы каждый день открываем 2GIS", "2GIS", "Мы каждый день открываем 2GIS"),
            ("Мы работали со Сбр над проектом.", "Мы работали со Сбер над проектом.", "Сбер", "Мы работали со Сбер над проектом."),
            ("Сбр запустил новый сервис вчера.", "Сбер запустил новый сервис вчера.", "Сбер", "Сбер запустил новый сервис вчера."),
            ("Мы сегодня открыли счет в Сбр", "Мы сегодня открыли счет в Сбер", "Сбер", "Мы сегодня открыли счет в Сбер")
        ] {
            XCTAssertEqual(
                revisedText(original: original, candidate: agreed, corroboration: agreed,
                            hypothesis: agreed, vocabulary: vocabulary, usesCyrillicHints: false),
                expected,
                original
            )
        }

        // Negative controls: single-letter wireless standards, other numerals, explicit entries, literals, and common/entity words.
        for (original, agreed, vocabulary) in [
            ("Мы открыли 2G на новом телефоне.", "Мы открыли 2GIS на новом телефоне.", "2GIS"),
            ("Мы открыли 2Gе на новом телефоне.", "Мы открыли 2ГИС на новом телефоне.", "2ГИС"),
            ("Мы открыли 5G на новом телефоне.", "Мы открыли 2GIS на новом телефоне.", "2GIS"),
            ("Мы открыли 3ГИС на новом телефоне.", "Мы открыли 2ГИС на новом телефоне.", "2ГИС"),
            ("Мы открыли 2GC на новом телефоне.", "Мы открыли 2GIS на новом телефоне.", "2GIS, 2GC"),
            ("«2GC» работает стабильно каждый день.", "2GIS работает стабильно каждый день.", "2GIS"),
            ("/2GC работает стабильно каждый день.", "2GIS работает стабильно каждый день.", "2GIS"),
            ("Мы вчера видели Бор на встрече.", "Мы вчера видели Сбер на встрече.", "Сбер"),
            ("Мы вчера видели Аня на встрече.", "Мы вчера видели Ваня на встрече.", "Ваня")
        ] {
            XCTAssertNil(
                RussianRecognition.generalDictionaryRepair(original: original, candidate: agreed,
                    hypothesis: agreed, vocabulary: vocabulary),
                original
            )
        }
    }

    func testGeneralDictionaryRepairResolvesCatch22AndLatinHallucinationsInRussianSpeech() {
        // Numeric Catch-22: Parakeet "2 гидро", vocabulary-free GigaAM "два гид", Qwen "2ГИС".
        XCTAssertEqual(
            revisedText(
                original: "Мы открыли 2 гидро на нашей карте.",
                candidate: "Мы открыли 2ГИС на нашей карте.",
                corroboration: "мы открыли два гид на нашей карте",
                hypothesis: "мы открыли два гид на нашей карте",
                vocabulary: "2ГИС",
                usesCyrillicHints: false
            ),
            "Мы открыли 2ГИС на нашей карте."
        )

        // Latin hallucination in Russian speech: "White Lions" -> "YClients" (with and without Catch-22).
        XCTAssertEqual(
            revisedText(
                original: "Мы подключили интеграцию White Lions для салона.",
                candidate: "Мы подключили интеграцию YClients для салона.",
                corroboration: "мы подключили интеграцию вайт лайнс для салона",
                hypothesis: "мы подключили интеграцию вайт лайнс для салона",
                vocabulary: "YClients",
                usesCyrillicHints: false
            ),
            "Мы подключили интеграцию YClients для салона."
        )
        XCTAssertEqual(
            revisedText(
                original: "Мы подключили интеграцию White Lions для салона.",
                candidate: "Мы подключили интеграцию YClients для салона.",
                corroboration: "Мы подключили интеграцию YClients для салона.",
                hypothesis: "Мы подключили интеграцию YClients для салона.",
                vocabulary: "YClients",
                usesCyrillicHints: false
            ),
            "Мы подключили интеграцию YClients для салона."
        )

        // Negative controls for Catch-22.
        for (original, corroboration, candidate, vocabulary) in [
            ("Мы ждали 2 года на нашем проекте.", "мы ждали два года на нашем проекте", "Мы ждали 2ГИС на нашем проекте.", "2ГИС"),
            ("Мы открыли 2G на нашей карте.", "мы открыли два гид на нашей карте", "Мы открыли 2ГИС на нашей карте.", "2ГИС"),
            ("Мы открыли 3 гис на нашей карте.", "мы открыли три гид на нашей карте", "Мы открыли 2ГИС на нашей карте.", "2ГИС"),
            ("Мы обсудили это с Джон Смит на встрече.", "мы обсудили это с джон смит на встрече", "Мы обсудили это с YClients на встрече.", "YClients")
        ] {
            XCTAssertNil(
                RussianRecognition.generalDictionaryRepair(original: original, candidate: candidate,
                    hypothesis: corroboration, vocabulary: vocabulary),
                original
            )
        }
    }

    func testCyrillicPhoneticRepairUsesPromptHypothesisAndPreservesExistingTerms() {
        let vocabulary = "Маптех"
        let original = "Мы вчера протестировали Моптех на сервере."
        let candidate = "Мы вчера протестировали Маптех на сервере."
        let hypothesis = SpokenVocabulary(vocabulary).promptHypothesis(original)
        XCTAssertEqual(hypothesis, candidate)
        XCTAssertEqual(
            revisedText(original: original, candidate: candidate, corroboration: original,
                        hypothesis: hypothesis, vocabulary: vocabulary, usesCyrillicHints: true,
                        dictionaryCorroboration: original),
            candidate
        )
        // Already-correct Cyrillic term must return nil rather than short-circuiting with original.
        XCTAssertNil(
            RussianRecognition.revisedText(original: candidate, candidate: candidate, corroboration: candidate,
                hypothesis: candidate, vocabulary: vocabulary, usesCyrillicHints: true)
        )
    }

    func testNumericAcronymNearMissWithEndingSharedCatch22AndInspectionHelpers() {
        // Near-miss with attached Russian ending ("2GS'е") -> "2GIS'е", never dropping or swapping endings.
        let endingSource = "Мы открыли 2GS'е вчера вечером."
        let endingExpected = "Мы открыли 2GIS'е вчера вечером."
        XCTAssertEqual(
            revisedText(original: endingSource, candidate: endingExpected, corroboration: endingExpected,
                        hypothesis: endingExpected, vocabulary: "2GIS", usesCyrillicHints: false),
            endingExpected
        )
        // Shared Catch-22 when both Parakeet and GigaAM emit "2GS'е".
        XCTAssertEqual(
            revisedText(original: endingSource, candidate: endingExpected, corroboration: endingSource,
                        hypothesis: endingSource, vocabulary: "2GIS", usesCyrillicHints: false,
                        dictionaryCorroboration: endingSource),
            endingExpected
        )
        for badReplacement in ["2GIS", "2GIS'ом"] {
            let badCandidate = "Мы открыли \(badReplacement) вчера вечером."
            XCTAssertNil(
                revisedText(original: endingSource, candidate: badCandidate, corroboration: badCandidate,
                            hypothesis: badCandidate, vocabulary: "2GIS", usesCyrillicHints: false),
                "corroborated \(badReplacement)"
            )
            XCTAssertNil(
                revisedText(original: endingSource, candidate: badCandidate, corroboration: endingSource,
                            hypothesis: endingSource, vocabulary: "2GIS", usesCyrillicHints: false,
                            dictionaryCorroboration: endingSource),
                "catch-22 \(badReplacement)"
            )
        }

        // Shared Catch-22 when both Parakeet and GigaAM emit "2GS" or "7АБД".
        for (original, canonical, vocabulary) in [
            ("Мы открыли 2GS вчера вечером.", "Мы открыли 2GIS вчера вечером.", "2GIS"),
            ("Мы открыли 7АБД вчера вечером.", "Мы открыли 7АБВ вчера вечером.", "7АБВ")
        ] {
            XCTAssertEqual(
                revisedText(original: original, candidate: canonical, corroboration: original,
                            hypothesis: original, vocabulary: vocabulary, usesCyrillicHints: false),
                canonical,
                original
            )
        }

        // Hyphenated and alphanumeric Cyrillic dictionary terms >= 4 chars are not blocked by canRevise.
        XCTAssertTrue(RussianRecognition.canRevise(
            original: "Мы вчера подключили Авиа-Плос для проекта.",
            corroboration: "Мы вчера подключили Авиа-Плос для проекта.",
            hypothesis: "Мы вчера подключили Авиа-Плюс для проекта.",
            vocabulary: "Авиа-Плюс"
        ))
        XCTAssertTrue(RussianRecognition.canRevise(
            original: "Мы вчера подключили 7АБД для проекта.",
            corroboration: "Мы вчера подключили 7АБД для проекта.",
            hypothesis: "Мы вчера подключили 7АБВ для проекта.",
            vocabulary: "7АБВ"
        ))

        // Targeted inspection helpers.
        XCTAssertTrue(RussianRecognition.hasUnresolvedNumericAcronymNearMiss(
            in: "Мы открыли 2GS на новом телефоне.", vocabulary: "2GIS"))
        XCTAssertTrue(RussianRecognition.hasUnresolvedNumericAcronymNearMiss(
            in: "Мы открыли 2GS'е на новом телефоне.", vocabulary: "2GIS"))
        XCTAssertTrue(RussianRecognition.hasUnresolvedNumericAcronymNearMiss(
            in: "Мы открыли 7АБД вчера.", vocabulary: "7АБВ"))

        for safe in [
            ("Мы открыли 2GIS на новом телефоне.", "2GIS"),
            ("Мы открыли 2GIS'е на новом телефоне.", "2GIS"),
            ("Мы открыли «2GC» на новом телефоне.", "2GIS"),
            ("Мы открыли 2GC на новом телефоне.", "2GIS, 2GC"),
            ("Мы открыли 2G на новом телефоне.", "2GIS"),
            ("Мы открыли 2Gе на новом телефоне.", "2ГИС"),
            ("Мы открыли 5G на новом телефоне.", "2GIS"),
            ("Мы открыли 3ГИС на новом телефоне.", "2ГИС")
        ] {
            XCTAssertFalse(
                RussianRecognition.hasUnresolvedNumericAcronymNearMiss(in: safe.0, vocabulary: safe.1),
                safe.0
            )
        }

        XCTAssertTrue(RussianRecognition.hasSuspiciousGarbledRussianWord(
            in: "Мы вчера приехали в Навасибирск утром.", vocabulary: ""))
        XCTAssertFalse(RussianRecognition.hasSuspiciousGarbledRussianWord(
            in: "Мы вчера приехали в Новосибирск утром.", vocabulary: ""))
        XCTAssertFalse(RussianRecognition.hasSuspiciousGarbledRussianWord(
            in: "Мы вчера видели Моптех на стенде.", vocabulary: "Моптех"))
    }

    func testGeneralAndPhoneticDictionaryRepairProtectOtherCatalogTermsAndComponentBoundaries() {
        XCTAssertFalse(RecognitionContext.isVocabularyPhoneticMatch("Гитхабом", term: "GitLab"))
        XCTAssertFalse(RecognitionContext.isVocabularyPhoneticMatch("Гитхаба", term: "GitLab"))
        XCTAssertFalse(RecognitionContext.isVocabularyPhoneticMatch("Гитлабом", term: "GitHub"))
        XCTAssertFalse(RecognitionContext.isVocabularyPhoneticMatch("Свифте", term: "SwiftUI"))
        XCTAssertFalse(RecognitionContext.isVocabularyPhoneticMatch("Свифта", term: "SwiftUI"))
        XCTAssertFalse(RecognitionContext.isVocabularyPhoneticMatch("Яндекса", term: "Яндекс Go"))
        XCTAssertFalse(RecognitionContext.isVocabularyPhoneticMatch("Сбером", term: "Сбер ID"))

        let cases: [(original: String, candidate: String, vocabulary: String)] = [
            ("Мы работаем с Гитхабом каждый день на проекте.",
             "Мы работаем с GitLab каждый день на проекте.",
             "GitLab"),
            ("Мы пишем интерфейс на Свифте каждый день на проекте.",
             "Мы пишем интерфейс на SwiftUI каждый день на проекте.",
             "SwiftUI"),
            ("Мы работаем с Гитлабом каждый день на проекте.",
             "Мы работаем с GitHub каждый день на проекте.",
             "GitHub")
        ]

        for item in cases {
            XCTAssertNil(
                RussianRecognition.generalDictionaryRepair(
                    original: item.original,
                    candidate: item.candidate,
                    hypothesis: item.candidate,
                    vocabulary: item.vocabulary
                ),
                item.original
            )
            for useHints in [false, true] {
                XCTAssertNil(
                    RussianRecognition.revisedText(
                        original: item.original,
                        candidate: item.candidate,
                        corroboration: item.original,
                        hypothesis: item.candidate,
                        vocabulary: item.vocabulary,
                        usesCyrillicHints: useHints
                    ),
                    "\(item.original) hints=\(useHints)"
                )
            }
        }
    }

    func testPhraseLoopDetectionTriggersRecheckAndCanReviseWithoutTouchingShortRepeats() {
        let looped = "...Юрий я на радостях позвонил в пятницу ещё. Легке Прайс у на радостях позвонил в пятницу ещё."
        let acoustic = "юрий я на радостях позвонил в пятницу еще"
        let verified = "Юрий, я на радостях позвонил в пятницу ещё."

        XCTAssertTrue(RussianRecognition.hasConfirmedPhraseLoop(in: looped, acoustic: acoustic))
        XCTAssertTrue(RussianRecognition.shouldRecheck(language: "Russian", duration: 6.0, original: looped, alternative: acoustic))
        XCTAssertTrue(RussianRecognition.canRevise(original: looped, corroboration: acoustic, hypothesis: acoustic, vocabulary: ""))
        XCTAssertEqual(
            RussianRecognition.revisedText(
                original: looped,
                candidate: verified,
                corroboration: acoustic,
                hypothesis: acoustic,
                vocabulary: "",
                usesCyrillicHints: false
            ),
            "...Юрий я на радостях позвонил в пятницу ещё."
        )

        // Negative controls: spoken repetition in both reads and short 1-2 word repeats stay untouched.
        let spokenRepeat = "Мы будем проверять это сегодня и мы будем проверять это сегодня."
        XCTAssertFalse(RussianRecognition.hasConfirmedPhraseLoop(in: spokenRepeat, acoustic: spokenRepeat))
        for short in [
            "Мы передали данные данные в систему сразу.",
            "Да, да, да, да, мы всё проверили вчера.",
            "Очень, очень хороший результат сегодня."
        ] {
            XCTAssertFalse(RussianRecognition.hasConfirmedPhraseLoop(in: short, acoustic: "мы все проверили"), short)
        }
    }

    func testCyrillicSpellingKeepsNFDCyrillicWordsAndGuardsNonOneToOneLowercasing() throws {
        let repair = try XCTUnwrap(RussianRecognition.cyrillicSpelling(
            original: "Е\u{0308}лка и провірку завтра.",
            heard: "елка и проверку завтра",
            vocabulary: ""
        ))
        XCTAssertEqual(repair.text, "Е\u{0308}лка и проверку завтра.")

        XCTAssertNil(RussianRecognition.cyrillicSpelling(
            original: "Обсудим \u{0130}провірку завтра.",
            heard: "обсудим ипроверку завтра",
            vocabulary: ""
        ))
        XCTAssertNil(RussianRecognition.cyrillicSpelling(
            original: "Обсудим \u{0600}провірку завтра.",
            heard: "обсудим проверку завтра",
            vocabulary: ""
        ))
        XCTAssertNil(RussianRecognition.cyrillicSpelling(
            original: "Обсудим провірку\u{200D} завтра.",
            heard: "обсудим проверку завтра",
            vocabulary: ""
        ))
    }

    func testSingleWordGlossaryRepairPreservesOuterSentenceBoundaryWhenRetryUsesComma() {
        let original = "... какие-то доп. соглашения через СБР. Ну, короче, вместе со Сбером это прорабатывают."
        let candidate = "... какие-то доп. соглашения через Сбер, ну, короче, вместе со Сбером это прорабатывают."
        let corroboration = "... какие то доп соглашения через сбер ну короче вместе со сбером это прорабатывают"
        let canonical = "... какие то доп соглашения через Сбер ну короче вместе со сбером это прорабатывают"
        let expected = "... какие-то доп. соглашения через Сбер. Ну, короче, вместе со Сбером это прорабатывают."

        XCTAssertEqual(
            revisedText(
                original: original,
                candidate: candidate,
                corroboration: corroboration,
                hypothesis: corroboration,
                vocabulary: "Сбер",
                usesCyrillicHints: false
            ),
            expected
        )
        XCTAssertEqual(
            RecognitionConsensus.revisedText(
                original: original,
                candidate: candidate,
                corroboration: corroboration,
                vocabulary: "Сбер",
                dictionaryCorroboration: canonical
            ),
            expected
        )
    }

    func testCanReviseLosslesslyCoversNumericEndingsAndNumericBaseRanges() throws {
        let endingSource = "Мы открыли 2GS'е вчера вечером."
        XCTAssertTrue(
            RussianRecognition.canRevise(
                original: endingSource,
                corroboration: endingSource,
                hypothesis: endingSource,
                vocabulary: "2GIS",
                dictionaryCorroboration: endingSource
            )
        )

        let quoted = "Мы вчера протестировали «Моптех» на сервере."
        XCTAssertFalse(
            RussianRecognition.canRevise(
                original: quoted,
                corroboration: quoted,
                hypothesis: "Мы вчера протестировали «Маптех» на сервере.",
                vocabulary: "Маптех",
                dictionaryCorroboration: quoted
            )
        )

        let text = "Мы вчера открыли 2ГИС на новом сайте."
        let ranges = RussianRecognition.numericBaseRanges(in: text, vocabulary: "2ГИС")
        XCTAssertEqual(ranges.count, 1)
        let matched = try XCTUnwrap(ranges.first)
        XCTAssertEqual(String(text[matched]), "2ГИС")
    }

}
