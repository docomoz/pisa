import XCTest
@testable import PisaCore

final class RecognitionVocabularyTests: XCTestCase {
    func testRepeatedTermQueriesRespectCurrentTextAndWordBoundaries() {
        XCTAssertTrue(RecognitionVocabulary.contains("2ГИС", in: "с 2GIS’om"))
        XCTAssertFalse(RecognitionVocabulary.contains("2ГИС", in: "с 12GIS’om"))
        XCTAssertTrue(RecognitionVocabulary.contains("2ГИС", in: "в 2гис’е"))
        XCTAssertTrue(RecognitionVocabulary.contains("ёлка", in: "под елкой"))
        XCTAssertFalse(RecognitionVocabulary.contains("ёлка", in: "с метёлкой"))
    }

    func testSharedAbbreviationEndingsAndExplicitCompetingEntries() {
        XCTAssertEqual(RecognitionVocabulary.apply(to: "AIем, LLMами, 2GISu и 2GISom", vocabulary: "AI, LLM, 2ГИС"),
                       "AI'ем, LLM'ами, 2ГИС'у и 2ГИС'ом")
        XCTAssertEqual(RecognitionVocabulary.apply(to: "AIM и API", vocabulary: "AI, API"), "AIM и API")
        XCTAssertEqual(RecognitionVocabulary.apply(to: "2GISA", vocabulary: "2GIS, 2GISA"), "2GISA")
    }
    func testDictionaryControlsSpellingOfNumericAcronymsAndTheirEndings() {
        XCTAssertEqual(RecognitionVocabulary.apply(to: "внутри два ГИСа, в два гисе и через 2гис", vocabulary: "2ГИС, iPhone"), "внутри 2ГИС'а, в 2ГИС'е и через 2ГИС")
        XCTAssertEqual(RecognitionVocabulary.apply(to: "Проект семь АБВ и 7абвом", vocabulary: "7АБВ"), "Проект 7АБВ и 7АБВ'ом")
        XCTAssertEqual(RecognitionVocabulary.apply(to: "внутри 2GISа, два GIS и 2GISa", vocabulary: "2ГИС"), "внутри 2ГИС'а, 2ГИС и 2ГИС'а")
        XCTAssertEqual(RecognitionVocabulary.apply(to: "внутри Двогиса", vocabulary: "2ГИС"), "внутри 2ГИС'а")
    }

    func testItDoesNotGuessWordsOrChangeWordsOutsideTheDictionary() {
        XCTAssertEqual(RecognitionVocabulary.apply(to: "два ГИСа, два проекта ГИС и 12гис", vocabulary: "Геопэй"), "два ГИСа, два проекта ГИС и 12гис")
        XCTAssertEqual(RecognitionVocabulary.apply(to: "два проекта ГИС и 12гис", vocabulary: "2ГИС"), "два проекта ГИС и 12гис")
        XCTAssertEqual(RecognitionVocabulary.apply(to: "Марена и Спутнек", vocabulary: "Марина, Спутник"), "Марена и Спутнек")
    }

    func testExactPhrasesUseTheUsersCaseAndWholeWordBoundaries() {
        XCTAssertEqual(RecognitionVocabulary.apply(to: "IPHONE, confluence и северный\u{00a0}атлас. Суперiphone.", vocabulary: "iPhone; Confluence\nСеверный Атлас"), "iPhone, Confluence и Северный Атлас. Суперiphone.")
    }

    func testExplicitCyrillicCompoundsJoinSplitSpellingAndPreserveCaseEndings() {
        XCTAssertEqual(RecognitionVocabulary.apply(to: "Кино Поиск, Кино Поиска и в кино поиске.", vocabulary: "Кинопоиск"),
                       "Кинопоиск, Кинопоиска и в Кинопоиске.")
        XCTAssertEqual(RecognitionVocabulary.apply(to: "Открой бренд Бук и пользуйся бренд буком.", vocabulary: "брендбук"),
                       "Открой брендбук и пользуйся брендбуком.")
        XCTAssertEqual(RecognitionVocabulary.apply(to: "Проверим фото аппаратами.", vocabulary: "фотоаппарат"), "Проверим фотоаппаратами.")
    }

    func testCompoundJoiningRequiresExplicitUnambiguousWholeWords() {
        let text = "Кино Поиска и бренд Бук."
        XCTAssertEqual(RecognitionVocabulary.apply(to: text, vocabulary: ""), text)
        XCTAssertEqual(RecognitionVocabulary.apply(to: "Кино Поиск и Кино Поиска.", vocabulary: "Кинопоиск, Кино Поиск"), "Кино Поиск и Кино Поиска.")
        for text in ["Кино, Поиск.", "Кино Поисковый.", "Суперкино Поиск.", "Кин Поиск."] {
            XCTAssertEqual(RecognitionVocabulary.apply(to: text, vocabulary: "Кинопоиск"), text)
        }
        XCTAssertEqual(RecognitionVocabulary.apply(to: "На род и под ход.", vocabulary: "народ, подход"), "На род и под ход.")
    }

    func testDictionaryRestoresYoAndRegularRussianInflections() {
        XCTAssertEqual(RecognitionVocabulary.apply(to: "Дегтева, Дегтевой и Дегтеву.", vocabulary: "Дёгтева"), "Дёгтева, Дёгтевой и Дёгтеву.")
        XCTAssertEqual(RecognitionVocabulary.apply(to: "елка и елкой", vocabulary: "ёлка"), "ёлка и ёлкой")
        XCTAssertEqual(RecognitionVocabulary.apply(to: "все и Игнатьовым", vocabulary: "Дёгтева, Игнатов"), "все и Игнатьовым")
        XCTAssertEqual(RecognitionVocabulary.apply(to: "Дегтевой и Дёгтевой", vocabulary: "Дегтева, Дёгтева"), "Дегтевой и Дёгтевой")
    }

    func testDictionaryControlsCompoundHyphensWithRegularEndings() {
        XCTAssertEqual(RecognitionVocabulary.apply(to: "барбекю-шница и барбекю-шницы", vocabulary: "барбекюшница"), "барбекюшница и барбекюшницы")
        XCTAssertEqual(RecognitionVocabulary.apply(to: "Соцдемпрофиль и соцдем профилем", vocabulary: "соцдем-профиль"), "Соцдем-профиль и соцдем-профилем")
        XCTAssertEqual(RecognitionVocabulary.apply(to: "барбекю, шница и соцдемный профиль", vocabulary: "барбекюшница, соцдем-профиль"), "барбекю, шница и соцдемный профиль")
        XCTAssertEqual(RecognitionVocabulary.apply(to: "барбекю-шница", vocabulary: "барбекюшница, барбекю-шница"), "барбекю-шница")
    }

    func testNumericAcronymEndingsUseOneStableApostropheAndRemainIdempotent() {
        let expected = "с 2ГИС'ом, в 2ГИС'е и 2ГИС"
        XCTAssertEqual(RecognitionVocabulary.apply(to: "с 2ГИСом, в 2ГИС’е и 2ГИС", vocabulary: "2ГИС"), expected)
        XCTAssertEqual(RecognitionVocabulary.apply(to: expected, vocabulary: "2ГИС"), expected)
        XCTAssertEqual(RecognitionVocabulary.apply(to: "Двусом и Догесе", vocabulary: "2ГИС"), "Двусом и Догесе")
    }

    func testCommonDictionarySpellingPreservesSentenceInitialCapitalization() {
        let vocabulary = "брендбук, барбекюшница, соцдем-профиль, iPhone, Кинопоиск"
        let source = "Бренд Бук обновили. Барбекю-шницы готовы! «Соцдемпрофиль готов».\nБрендбук открыли. Открой Брендбук и IPHONE, затем кинопоиск."
        let expected = "Брендбук обновили. Барбекюшницы готовы! «Соцдемпрофиль готов».\nБрендбук открыли. Открой брендбук и iPhone, затем Кинопоиск."
        XCTAssertEqual(RecognitionVocabulary.apply(to: source, vocabulary: vocabulary), expected)
        XCTAssertEqual(RecognitionVocabulary.apply(to: expected, vocabulary: vocabulary), expected)
        XCTAssertEqual(RecognitionVocabulary.apply(to: "Соцдемпрофиль готов.", vocabulary: vocabulary), "Соцдем-профиль готов.")
    }

    func testNumericAcronymObliquePrefixesKeepTheirRecognizedEndings() {
        XCTAssertEqual(RecognitionVocabulary.apply(to: "с Двугисом и в двух ГИСе", vocabulary: "2ГИС"), "с 2ГИС'ом и в 2ГИС'е")
        XCTAssertEqual(RecognitionVocabulary.apply(to: "с трёх АБВом и СемиАБВе", vocabulary: "3АБВ, 7АБВ"), "с 3АБВ'ом и 7АБВ'е")
        XCTAssertEqual(RecognitionVocabulary.apply(to: "в восьми АБВе и пяти АБВах", vocabulary: "8АБВ, 5АБВ"), "в 8АБВ'е и 5АБВ'ах")
        let text = "Двугисом, Догисе, Двух Гисоном, Дагестан, Доге, до Гисе, двух проектов ГИС."
        XCTAssertEqual(RecognitionVocabulary.apply(to: text, vocabulary: ""), text)
        XCTAssertEqual(RecognitionVocabulary.apply(to: "Двух Гисоном, до Гисе, двух проектов ГИС", vocabulary: "2ГИС"), "Двух Гисоном, до Гисе, двух проектов ГИС")
    }

    func testCyrillicSoftStemDeclensionsAndSpacedNumericAcronyms() {
        XCTAssertEqual(RecognitionVocabulary.apply(to: "Поговорили с Лешей и Сережей, передали Леню и Леней.", vocabulary: "Лёша, Серёжа, Лёня"),
                       "Поговорили с Лёшей и Серёжей, передали Лёню и Лёней.")
        XCTAssertTrue(RecognitionVocabulary.contains("Лёша", in: "с Лёшей"))
        XCTAssertTrue(RecognitionVocabulary.contains("Лёня", in: "вижу Лёню"))

        XCTAssertEqual(RecognitionVocabulary.apply(to: "Открыли 2 ГИС, у 2 ГИСа, в 2 ГИС'а и 2 GIS'а. «2 ГИС» и `2 ГИС'а`.", vocabulary: "2GIS"),
                       "Открыли 2GIS, у 2GIS'а, в 2GIS'а и 2GIS'а. «2 ГИС» и `2 ГИС'а`.")
        XCTAssertEqual(RecognitionVocabulary.apply(to: "2 ГИС и 2 ГИС'а", vocabulary: "2ГИС"),
                       "2ГИС и 2ГИС'а")
        XCTAssertEqual(RecognitionVocabulary.apply(to: "2 ГИС и 2 ГИСа", vocabulary: "2GIS, 2 ГИС"),
                       "2 ГИС и 2 ГИСа")
        XCTAssertTrue(RecognitionVocabulary.contains("2GIS", in: "в 2 ГИС'а"))
    }

    func testMultiWordYoTermsAndTypographicApostrophesMatchInApplyAndContains() {
        XCTAssertEqual(
            RecognitionVocabulary.apply(to: "Артем Иванович сказал", vocabulary: "Артём Иванович"),
            "Артём Иванович сказал"
        )
        XCTAssertEqual(
            RecognitionVocabulary.apply(to: "Пришли в зеленый банк утром.", vocabulary: "Зелёный банк"),
            "Пришли в Зелёный банк утром."
        )
        XCTAssertTrue(RecognitionVocabulary.contains("Артём Иванович", in: "Артем Иванович сказал"))
        XCTAssertTrue(RecognitionVocabulary.contains("Зелёный банк", in: "в зеленый банк"))
        XCTAssertFalse(RecognitionVocabulary.contains("Артём Иванович", in: "Артём Петрович сказал"))

        XCTAssertEqual(
            RecognitionVocabulary.apply(to: "читали O’Reilly и O'Reilly", vocabulary: "O'Reilly"),
            "читали O'Reilly и O'Reilly"
        )
        XCTAssertEqual(
            RecognitionVocabulary.apply(to: "читали O'Reilly и O’Reilly", vocabulary: "O’Reilly"),
            "читали O’Reilly и O’Reilly"
        )
        XCTAssertTrue(RecognitionVocabulary.contains("O'Reilly", in: "читали O’Reilly вчера"))
        XCTAssertTrue(RecognitionVocabulary.contains("O’Reilly", in: "читали O'Reilly вчера"))
    }

    func testMultiWordTermsProtectAbbreviationsInsideThem() {
        let vocabulary = "2GIS, 2ГИС Про"
        XCTAssertEqual(RecognitionVocabulary.apply(to: "2ГИС Про", vocabulary: vocabulary), "2ГИС Про")
        XCTAssertEqual(RecognitionVocabulary.apply(to: "в 2гис про и 2ГИС", vocabulary: vocabulary), "в 2ГИС Про и 2GIS")
        XCTAssertEqual(RecognitionVocabulary.apply(to: "в 2ГИС'е", vocabulary: vocabulary), "в 2GIS'е")
    }

    func testTitleCaseCommonRussianAndITNounsPreserveMidSentenceLowercaseWhileProperNamesCapitalize() {
        let vocabulary = "Пуш, Фича, Продукт, Бриф, Релиз, Спринт, Кинопоиск, Дёгтева, РокетДата"
        let source = "Новые фичи и пуш готовы. Обсудили продукт, бриф, релиз и спринт. Открыли кинопоиск, позвали дегтеву и рокетдата. Пуш прошёл. Фичи работают."
        let expected = "Новые фичи и пуш готовы. Обсудили продукт, бриф, релиз и спринт. Открыли Кинопоиск, позвали Дёгтеву и РокетДата. Пуш прошёл. Фичи работают."
        XCTAssertEqual(RecognitionVocabulary.apply(to: source, vocabulary: vocabulary), expected)
        XCTAssertEqual(RecognitionVocabulary.apply(to: expected, vocabulary: vocabulary), expected)
        XCTAssertEqual(RecognitionVocabulary.apply(to: "Открыли Фичу.", vocabulary: vocabulary), "Открыли Фичу.")
    }

    func testTwoGisPrepositionalLocativeNormalizesOnlyAfterLocativePrepositions() {
        XCTAssertEqual(
            RecognitionVocabulary.apply(to: "в 2ГИС'и, во 2ГИС'и и на 2ГИСи, а также в 2GIS'и.", vocabulary: "2ГИС"),
            "в 2ГИС'е, во 2ГИС'е и на 2ГИС'е, а также в 2ГИС'е."
        )
        XCTAssertEqual(
            RecognitionVocabulary.apply(to: "в 2GIS'и и на 2ГИСи.", vocabulary: "2GIS"),
            "в 2GIS'е и на 2GIS'е."
        )
        XCTAssertEqual(
            TranscriptOrthography.normalize("в 2ГИС'и, во 2ГИС'и и на 2ГИСи, а также в 2GIS'и."),
            "в 2ГИС'е, во 2ГИС'е и на 2ГИС'е, а также в 2GIS'е."
        )
        XCTAssertEqual(
            RecognitionVocabulary.apply(to: "у 2ГИС'и и 2ГИСи", vocabulary: "2ГИС"),
            "у 2ГИС'и и 2ГИС'и"
        )
        XCTAssertEqual(
            RecognitionVocabulary.apply(to: "в 2 ГИС'а", vocabulary: "2GIS"),
            "в 2GIS'а"
        )
    }

    func testScanWordTokensKeepsNFDCyrillicGraphemesIntactAndSourceBaseUsesUTF16Bounds() {
        let text = "под е\u{0308}лкой, и\u{0306} и O'е\u{0308}лке"
        var words: [String] = []
        var allBoundsAligned = true
        RecognitionVocabulary.scanWordTokens(in: text) { word, _, range in
            words.append(word)
            if String.Index(range.lowerBound, within: text) == nil
                || String.Index(range.upperBound, within: text) == nil {
                allBoundsAligned = false
            }
        }
        XCTAssertEqual(words, ["под", "е\u{0308}лкой", "и\u{0306}", "и", "O'е\u{0308}лке"])
        XCTAssertTrue(allBoundsAligned)
        XCTAssertTrue(RecognitionVocabulary.contains("под", in: text))
        XCTAssertEqual(RecognitionVocabulary.apply(to: text, vocabulary: "ёлка"), text)

        let suffixed = NSMutableString(string: "с 2гис'ом и два гиса") as String
        XCTAssertEqual(RecognitionVocabulary.apply(to: suffixed, vocabulary: "2ГИС"), "с 2ГИС'ом и 2ГИС'а")
        XCTAssertEqual(RecognitionVocabulary.apply(to: "с 2ГИС'ом-то", vocabulary: "2ГИС"), "с 2ГИС'ом-то")
    }

    func testVowelYDeclensionsHomoglyphsAndCommonITNouns() {
        // Cyrillic vowel+й proper names (Геопэй) decline without breaking -ий/-ый/-ой adjectives.
        XCTAssertEqual(
            RecognitionVocabulary.apply(
                to: "Подключили геопэй, оплата геопэя, через геопэем и в геопэе.",
                vocabulary: "Геопэй"
            ),
            "Подключили Геопэй, оплата Геопэя, через Геопэем и в Геопэе."
        )
        let adjForms = RecognitionVocabulary.cyrillicInflections(of: "Цифровой")
        XCTAssertFalse(adjForms.contains("Цифровоя"))
        XCTAssertFalse(adjForms.contains("Цифровоем"))

        // Mixed-script homoglyphs repair to the explicit dictionary term.
        XCTAssertEqual(
            RecognitionVocabulary.apply(
                to: "Сверили Яндeкс, СRM'ку и рps перед релизом.",
                vocabulary: "Яндекс, CRM, RPS"
            ),
            "Сверили Яндекс, CRM'ку и RPS перед релизом."
        )
        // Genuine Latin stem + Russian suffix still normalizes through abbreviation families.
        XCTAssertEqual(
            RecognitionVocabulary.apply(to: "Запустили LLMки и APIшку.", vocabulary: "LLM, API"),
            "Запустили LLM'ки и API'шку."
        )

        // Common IT nouns stay lowercase mid-sentence even when capitalized in user dictionary.
        let itVocab = "Синк, Дашборд, Ревшер, Драфт, Флоу, Роадмап"
        XCTAssertEqual(
            RecognitionVocabulary.apply(
                to: "Дашборд готов, но обсудим синк, новый дашборд, ревшер, драфт флоу и роадмап.",
                vocabulary: itVocab
            ),
            "Дашборд готов, но обсудим синк, новый дашборд, ревшер, драфт флоу и роадмап."
        )
    }
}
