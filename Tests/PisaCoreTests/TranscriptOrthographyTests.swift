import XCTest
@testable import PisaCore

final class TranscriptOrthographyTests: XCTestCase {
    func testAcronymDerivationsUseASCIIApostrophesInFinalTranscript() {
        let source = "Позвали API-шника и поговорили с API‑шником. С API’шницей проверили API-ключ. В чате было `API-шник`."
        let expected = "Позвали API'шника и поговорили с API'шником. С API'шницей проверили API-ключ. В чате было `API-шник`."
        for vocabulary in ["", "API"] {
            let decoded = SpokenVocabulary(vocabulary).apply(to: source)
            let finalized = TranscriptOrthography.normalize(decoded, vocabulary: vocabulary)
            XCTAssertEqual(finalized, expected, "Dictionary: \(vocabulary)")
            XCTAssertEqual(TranscriptOrthography.normalize(finalized, vocabulary: vocabulary), expected)
        }
    }

    func testLiteralRangeFastPathKeepsEveryProtectedSyntax() {
        let protected = [
            "«API»", "“API”", "‘API’", "\"API\"", "'API'", "`API`", "~~~swift\nAPI\n~~~",
            "https://example.org/Pisa", "www.example.org", "mailto:pisa@example.org", "pisa@example.org", "example.рф"
        ]
        for value in protected {
            let ranges = TranscriptOrthography.literalRanges(in: value)
            XCTAssertEqual(ranges, [NSRange(value.startIndex..., in: value)], value)
        }
        XCTAssertTrue(TranscriptOrthography.literalRanges(in: "Обсудили 2ГИС'ом. Перешли к API.").isEmpty)
    }

    func testFocusGroupUsesRussianCompoundSpelling() {
        for (input, expected) in [
            ("Поговорили об этом в Focus группах.", "Поговорили об этом в фокус-группах."),
            ("Обсудили фокус группы, затем интервью.", "Обсудили фокус-группы, затем интервью."),
            ("Focus\u{00A0}группа началась.", "Фокус-группа началась."),
            ("Расскажем о фокус‑группе завтра.", "Расскажем о фокус-группе завтра."),
            ("Встреча завершилась. Focus группы собрали отзыв.", "Встреча завершилась. Фокус-группы собрали отзыв."),
        ] {
            XCTAssertEqual(TranscriptOrthography.normalize(input), expected)
        }
    }

    func testSorryUsesRussianSpellingInRussianSentence() {
        XCTAssertEqual(TranscriptOrthography.normalize("Всё, Sorry, тогда вопрос."), "Всё, сорри, тогда вопрос.")
        XCTAssertEqual(TranscriptOrthography.normalize("Всё, сори, тогда вопрос."), "Всё, сорри, тогда вопрос.")
        XCTAssertEqual(TranscriptOrthography.normalize("Сори, я неправильно понял."), "Сорри, я неправильно понял.")
        XCTAssertEqual(TranscriptOrthography.normalize("Сори папоротника расположены снизу."), "Сори папоротника расположены снизу.")
        XCTAssertEqual(TranscriptOrthography.normalize("Sorry, тут мне нужно уточнить."), "Сорри, тут мне нужно уточнить.")
        XCTAssertEqual(TranscriptOrthography.normalize("Обсудим это. Sorry, I have to leave."), "Обсудим это. Sorry, I have to leave.")
    }

    func testIdeaFixUsesRequestedHyphenatedSpellingInRussian() {
        for (input, expected) in [
            ("Это идея fix.", "Это идея-фикс."),
            ("Идея фикс не помогла.", "Идея-фикс не помогла."),
            ("Он увлечён этой идеей\u{00A0}fix.", "Он увлечён этой идеей-фикс."),
            ("Обсудили идеи фикс, потом другую идею фикс.", "Обсудили идеи-фикс, потом другую идею-фикс."),
        ] {
            XCTAssertEqual(TranscriptOrthography.normalize(input), expected)
        }
    }

    func testIdeaFixPreservesEnglishQuotationsCodeAndGlossary() {
        for input in [
            "An idea fix is available.",
            "We should label it идея fix in English notes.",
            "Он процитировал «идея fix» и продолжил.",
            "Ищем `идея fix` в списке команд.",
            "Введите:\n```\nидея fix\n```\nПотом продолжим.",
            "Прочитайте фразу идея fix@example.com после встречи.",
        ] {
            XCTAssertEqual(TranscriptOrthography.normalize(input), input)
        }
        XCTAssertEqual(TranscriptOrthography.normalize("Это идея fix.", vocabulary: "идея fix"), "Это идея fix.")
    }

    func testUnambiguousYoFormsRestoreOnlyTheirDictionarySpelling() {
        XCTAssertEqual(TranscriptOrthography.normalize("Еще идем по отчету и учету."), "Ещё идём по отчёту и учёту.")
        XCTAssertEqual(TranscriptOrthography.normalize("ОТЧЕТ идёт на проверку."), "ОТЧЁТ идёт на проверку.")
        XCTAssertEqual(TranscriptOrthography.normalize("Все знают, что всё готово. Небо, летом, ведро, берет, узнаем."),
                       "Все знают, что всё готово. Небо, летом, ведро, берет, узнаем.")
        XCTAssertEqual(TranscriptOrthography.normalize("Еще идем. «Еще»; `отчет`; https://example.com/отчет.", vocabulary: "идем"),
                       "Ещё идем. «Еще»; `отчет`; https://example.com/отчет.")
    }

    func testOpenCorporaYoDictionaryCoversOrdinaryInflectedWords() {
        let input = "Он с семьей прошел весь маршрут и возьмет документы. Елка уже стоит."
        let expected = "Он с семьёй прошёл весь маршрут и возьмёт документы. Ёлка уже стоит."
        let restored = TranscriptOrthography.normalize(input)
        XCTAssertEqual(restored, expected)
        XCTAssertEqual(TranscriptOrthography.normalize(restored), restored)
        XCTAssertEqual(TranscriptOrthography.normalize("Трёхзвездочный отель."), "Трёхзвёздочный отель.")
    }

    func testOpenCorporaYoDictionaryPreservesAmbiguitiesAndLiteralSpelling() {
        let ambiguous = "Все, берем, берет, небо, летом, ведро, узнаем, передохнем, съем. Мед. училище. Семен."
        XCTAssertEqual(TranscriptOrthography.normalize(ambiguous), ambiguous)
        let source = "С семьей, потом прошел. «семьей»; ``прошел``; https://example.com/возьмет."
        XCTAssertEqual(TranscriptOrthography.normalize(source, vocabulary: "прошел"),
                       "С семьёй, потом прошел. «семьей»; ``прошел``; https://example.com/возьмет.")
    }

    func testPunctuationUsesAnEmDash() {
        let input = "Платежи - вот это все. Фин-юрсхема – в работе.\n- Готово. Срок – пятница. Да--разумеется."
        let expected = "Платежи — вот это всё. Фин-юрсхема — в работе.\n— Готово. Срок — пятница. Да—разумеется."
        let result = TranscriptOrthography.normalize(input)
        XCTAssertEqual(result, expected)
        XCTAssertEqual(TranscriptOrthography.normalize(result), result)
        XCTAssertEqual(TranscriptOrthography.normalize("Обсудили Focus - группы. Дальше -- интервью."),
                       "Обсудили фокус-группы. Дальше — интервью.")
    }

    func testDashNormalizationPreservesOtherUses() {
        let input = "Фин‑юрсхема, идея-фикс, −5, -12, –10, 10–12, 12 - 15, 12‒15, «Да - нет», `a – b`, https://example.org/a–b.\n---"
        XCTAssertEqual(TranscriptOrthography.normalize(input), input)
        XCTAssertEqual(TranscriptOrthography.normalize("Обсудили план - уточнить срок, потом начать.", vocabulary: "план - уточнить"),
                       "Обсудили план - уточнить срок, потом начать.")
    }

    func testContextRestoresYoInAmbiguousWords() {
        for (input, expected) in [
            ("Вот это все. А черт с ним, у нее уже есть отчеты.", "Вот это всё. А чёрт с ним, у неё уже есть отчёты."),
            ("Все знают, что ВСЕ ГОТОВО.", "Все знают, что ВСЁ ГОТОВО."),
            ("Все хорошо, все остальное сделаем завтра.", "Всё хорошо, всё остальное сделаем завтра."),
            ("Все-таки ты прав. Я все еще жду, о чем договорились.", "Всё-таки ты прав. Я всё ещё жду, о чём договорились."),
            ("Он берет на себя задачу. Ей все равно. И на этом все", "Он берёт на себя задачу. Ей всё равно. И на этом всё"),
        ] {
            XCTAssertEqual(TranscriptOrthography.normalize(input), expected)
        }
    }

    func testContextLeavesGenuineYeAndUserSpellings() {
        let input = "Они все еще работают. Все ясно видели экран. Вот это все отчёты. У этого берета много характерных черт. Больше, чем вчера. О чем? «у нее»."
        XCTAssertEqual(TranscriptOrthography.normalize(input, vocabulary: "чем"),
                       "Они все ещё работают. Все ясно видели экран. Вот это все отчёты. У этого берета много характерных черт. Больше, чем вчера. О чем? «у нее».")
    }

    func testDelimitedEnglishFillersUseRussianSpellingInsideRussianSpeech() {
        XCTAssertEqual(TranscriptOrthography.normalize("Ну, uh, да."), "Ну, а-а-а, да.")
        XCTAssertEqual(TranscriptOrthography.normalize("Yeah, понятно."), "Да, понятно.")
        XCTAssertEqual(TranscriptOrthography.normalize("Uh-huh, конечно."), "Угу, конечно.")
        XCTAssertEqual(TranscriptOrthography.normalize("Да, yeah."), "Да, да.")
        XCTAssertEqual(TranscriptOrthography.normalize("Yeah, send the report."), "Yeah, send the report.")
        XCTAssertEqual(TranscriptOrthography.normalize("Я слушаю Yes, потом Rush."), "Я слушаю Yes, потом Rush.")
        XCTAssertEqual(TranscriptOrthography.normalize("Она сказала: «Yeah», и ушла."), "Она сказала: «Yeah», и ушла.")
        XCTAssertEqual(TranscriptOrthography.normalize("Yeah, понятно.", vocabulary: "Yeah"), "Yeah, понятно.")
    }

    func testNamesEnglishTextQuotationsAndLinksArePreserved() {
        for input in [
            "Открой Focus, потом вернёмся к обсуждению.",
            "У них Ford Focus группы, обсуждение в чате.",
            "Sorry, we need to discuss the focus group.",
            "The Focus группы are ready for the test.",
            "Он ответил: «Sorry, I have to leave», и вышел.",
            "Он ответил: \"Sorry\", и вышел.",
            "Он написал `Sorry`, затем вышел.",
            "Всё есть по адресу https://example.com/Sorry, проверьте.",
            "Откройте /Sorry и напишите мне.",
            "Отправим ответ на Sorry@example.com после встречи.",
            "Посмотрите Sorry.example.com перед встречей.",
        ] {
            XCTAssertEqual(TranscriptOrthography.normalize(input), input)
        }
    }

    func testVariableCodeDelimitersProtectText() {
        for input in ["Напишите ``отчет`` здесь.", "Проверьте `` `отчет` `` ещё раз.", "Пример:\n~~~\nотчет\n~~~\nПонятно."] {
            XCTAssertEqual(TranscriptOrthography.normalize(input), input)
        }
    }

    func testQuotedRussianDoesNotDetermineLanguageOfSurroundingEnglish() {
        let input = "Sorry, read «это русская цитата»."
        XCTAssertEqual(TranscriptOrthography.normalize(input), input)
    }

    func testSentenceClassificationIsStableAfterOrthographyChanges() {
        for (input, expected) in [
            ("Focus группа и Sorry.", "Фокус-группа и сорри."),
            ("Идея fix и Sorry.", "Идея-фикс и сорри."),
            ("Да, yeah, понятно, Sorry.", "Да, да, понятно, сорри."),
            ("Focus группа and Sorry, read the notes.", "Focus группа and Sorry, read the notes."),
        ] {
            let result = TranscriptOrthography.normalize(input)
            XCTAssertEqual(result, expected)
            XCTAssertEqual(TranscriptOrthography.normalize(result), result)
        }
    }

    func testGlossaryProtectsTheExactOccurrencesEvenWhenTermsRepeat() {
        let input = "Мы обсудили Focus группы, потом Focus группы. Всё, Sorry, тогда вопрос."
        XCTAssertEqual(TranscriptOrthography.normalize(input, vocabulary: "Focus, Sorry"), input)
        XCTAssertEqual(TranscriptOrthography.normalize(input, vocabulary: "Focus группы; Sorry"), input)
        XCTAssertEqual(TranscriptOrthography.normalize(input, vocabulary: "Фокус-группа"),
                       "Мы обсудили фокус-группы, потом фокус-группы. Всё, сорри, тогда вопрос.")
    }

    func testPersonalNamesRestoreUnambiguousYoForms() {
        XCTAssertEqual(
            TranscriptOrthography.normalize("Леха, Лехи, Лехе, Леху, Лехой, Лехою."),
            "Лёха, Лёхи, Лёхе, Лёху, Лёхой, Лёхою."
        )
        XCTAssertEqual(
            TranscriptOrthography.normalize("Леша с Лешей и Алеша с Серегой обсудили это с Сережей."),
            "Лёша с Лёшей и Алёша с Серёгой обсудили это с Серёжей."
        )
        XCTAssertEqual(
            TranscriptOrthography.normalize("Артем, Алена, Федор, Санек и Игорек созвонились с Семеновичем."),
            "Артём, Алёна, Фёдор, Санёк и Игорёк созвонились с Семёновичем."
        )
        XCTAssertEqual(
            TranscriptOrthography.normalize("Петр позвал Петра и с Петром не спорил."),
            "Пётр позвал Петра и с Петром не спорил."
        )
        XCTAssertEqual(
            TranscriptOrthography.normalize("Леня позвал Леню, но у меня нет лени и нет усталости."),
            "Лёня позвал Лёню, но у меня нет лени и нет усталости."
        )
    }

    func testVocativeNameFormsRestoreYoOnlyInAddressPosition() {
        for (input, expected) in [
            ("Лех, привет!", "Лёх, привет!"),
            ("Лех! Заходи.", "Лёх! Заходи."),
            ("Привет, Лех, как дела?", "Привет, Лёх, как дела?"),
            ("Привет, Леш!", "Привет, Лёш!"),
            ("Сереж, посмотри экран.", "Серёж, посмотри экран."),
            ("лех, привет!", "лех, привет!"),
            ("В магазине много сереж и Лех не пришёл.", "В магазине много сереж и Лех не пришёл."),
            ("Лех. Много сереж.", "Лех. Много сереж."),
        ] {
            XCTAssertEqual(TranscriptOrthography.normalize(input), expected)
        }
    }

    func testNameHomographsAndExplicitGlossaryInflectionsStayProtected() {
        let homographs = "Лена и Тема встречи, а также семена и Семен."
        XCTAssertEqual(TranscriptOrthography.normalize(homographs), homographs)

        let glossaryInput = "Леха, Лехи, Лехе, Леху, Лехой, Артем, Артемом, Алена, Алены и Аленой, а Федор пришёл."
        XCTAssertEqual(
            TranscriptOrthography.normalize(glossaryInput, vocabulary: "Леха, Артем, Алена"),
            "Леха, Лехи, Лехе, Леху, Лехой, Артем, Артемом, Алена, Алены и Аленой, а Фёдор пришёл."
        )

        let literal = "«Леха и Артем»; `Федор`; ```\nАлена\n```; https://example.org/Алена."
        XCTAssertEqual(TranscriptOrthography.normalize(literal), literal)
    }

    func testMixedClauseFillersVocalizationsOhAndAcronymGuards() {
        for (input, expected) in [
            ("Oh, сейчас тебя сброшу.", "О, сейчас тебя сброшу."),
            ("Yeah через", "Да через"),
            ("Okay понятно", "Окей понятно"),
            ("Yes, играет сегодня.", "Да, играет сегодня."),
            ("Uh ну я не вижу.", "А-а-а ну я не вижу."),
            ("Uh ну все uh", "А-а-а ну все а-а-а"),
            ("Okay, mhm понятно.", "Окей, угу понятно."),
            ("Yeah, API готов.", "Да, API готов."),
            ("Um B2B в том числе.", "Ааа B2B в том числе."),
        ] {
            XCTAssertEqual(TranscriptOrthography.normalize(input), expected, input)
        }
        for preserved in [
            "Oh No.",
            "Oh, look.",
            "Yes играет сегодня.",
            "Yeah, send the report.",
            "Я слушаю Yes, потом Rush.",
            "«Yeah»",
            "Встреча в 10 uh",
        ] {
            XCTAssertEqual(TranscriptOrthography.normalize(preserved), preserved, preserved)
        }
        XCTAssertEqual(TranscriptOrthography.normalize("Yeah через", vocabulary: "Yeah"), "Yeah через")
        XCTAssertEqual(TranscriptOrthography.normalize("Yeah, понятно.", vocabulary: "Yeah"), "Yeah, понятно.")
    }

    func testUnifyAlphanumericCodesAlignsCyrillicAndLowercaseVariantsAcrossMeeting() {
        let segments = [
            TranscriptSegment(start: 10, end: 15, speaker: "А", text: "Один сервер B200 занят помощником."),
            TranscriptSegment(start: 20, end: 25, speaker: "А", text: "Освобождается 4 b200 и 4 карточки Б200."),
            TranscriptSegment(start: 30, end: 35, speaker: "Б", text: "Если 4 карточки от B200 дадут, под Б200 и `Б200` хватит."),
            TranscriptSegment(start: 40, end: 45, speaker: "Б", text: "Трасса М11 и тариф Т2, а также H100 один раз.")
        ]
        let unified = TranscriptOrthography.unifyAlphanumericCodes(in: segments)
        XCTAssertEqual(unified[0].text, "Один сервер B200 занят помощником.")
        XCTAssertEqual(unified[1].text, "Освобождается 4 B200 и 4 карточки B200.")
        XCTAssertEqual(unified[2].text, "Если 4 карточки от B200 дадут, под B200 и `Б200` хватит.")
        XCTAssertEqual(unified[3].text, "Трасса М11 и тариф Т2, а также H100 один раз.")

        // Explicit Cyrillic code in personal vocabulary stays protected.
        let protected = TranscriptOrthography.unifyAlphanumericCodes(in: segments, vocabulary: "Б200")
        XCTAssertEqual(protected[1].text, "Освобождается 4 B200 и 4 карточки Б200.")

        // Ambiguous Cyrillic В100 stays untouched when both B100 and V100 are established.
        let ambiguous = [
            TranscriptSegment(start: 1, end: 2, speaker: "А", text: "Сравнили B100 и V100."),
            TranscriptSegment(start: 3, end: 4, speaker: "А", text: "Ещё раз B100 и V100."),
            TranscriptSegment(start: 5, end: 6, speaker: "А", text: "Заказали В100.")
        ]
        XCTAssertEqual(TranscriptOrthography.unifyAlphanumericCodes(in: ambiguous)[2].text, "Заказали В100.")
    }
}
