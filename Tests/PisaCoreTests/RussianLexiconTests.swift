import XCTest
@testable import PisaCore

final class RussianLexiconTests: XCTestCase {
    // MARK: - RussianGeoLexicon

    func testKnownGeoFormsCoverSingleHyphenatedAndMultiWordCities() {
        for cityForm in [
            "Новосибирск", "новосибирске", "Новосибирска",
            "Казань", "казани", "Казанью",
            "Орёл", "орел", "Орла", "Орле",
            "Королёв", "королев", "Королёве",
            "Щёлково", "щелково", "Щёлкове",
            "Артём", "артем", "Артёме",
            "Могилёв", "могилев", "Кишинёв", "кишинев",
            "Берёзовский", "березовском",
            "Сочи", "Улан-Удэ", "улан-удэ",
            "Санкт-Петербург", "Санкт-Петербурге",
            "Ростов-на-Дону", "Ростове-на-Дону",
            "Нижний Новгород", "нижнего новгорода", "Нижнем Новгороде",
            "Набережные Челны", "Набережных Челнах",
            "Петропавловск-Камчатский", "Петропавловске-Камчатском",
            "Нью-Йорк", "Сан-Франциско", "Абу-Даби", "Иннополис", "Шерегеш"
        ] {
            XCTAssertTrue(RussianGeoLexicon.isKnownGeoForm(cityForm), cityForm)
        }

        for nonGeo in ["", "улануде", "уланудэ", "слово", "программирование", "Куделька"] {
            XCTAssertFalse(RussianGeoLexicon.isKnownGeoForm(nonGeo), nonGeo)
        }
    }

    func testCanonicalFormResolvesExactSpacedAndFusedCityVariants() {
        XCTAssertEqual(RussianGeoLexicon.canonicalForm(for: "улан-удэ"), "Улан-Удэ")
        XCTAssertEqual(RussianGeoLexicon.canonicalForm(for: "улан уде"), "Улан-Удэ")
        XCTAssertEqual(RussianGeoLexicon.canonicalForm(for: "уланудэ"), "Улан-Удэ")
        XCTAssertEqual(RussianGeoLexicon.canonicalForm(for: "улануде"), "Улан-Удэ")
        XCTAssertEqual(RussianGeoLexicon.canonicalForm(for: "ростов на дону"), "Ростов-на-Дону")
        XCTAssertEqual(RussianGeoLexicon.canonicalForm(for: "санкт петербурге"), "Санкт-Петербурге")
        XCTAssertEqual(RussianGeoLexicon.canonicalForm(for: "нижнего новгорода"), "Нижнего Новгорода")
        XCTAssertEqual(RussianGeoLexicon.canonicalForm(for: "новосибирске"), "Новосибирске")
        XCTAssertEqual(RussianGeoLexicon.canonicalForm(for: "орел"), "Орёл")
        XCTAssertEqual(RussianGeoLexicon.canonicalForm(for: "королев"), "Королёв")
        XCTAssertEqual(RussianGeoLexicon.canonicalForm(for: "щелково"), "Щёлково")
        XCTAssertNil(RussianGeoLexicon.canonicalForm(for: "абракадабра"))
    }

    func testNormalizeCompoundCitiesAndTranscriptOrthographyIntegration() {
        let pairs: [(String, String)] = [
            ("Встретились в улан уде и улан удэ.", "Встретились в Улан-Удэ и Улан-Удэ."),
            ("Поехали в Уланудэ и Улануде.", "Поехали в Улан-Удэ и Улан-Удэ."),
            ("Вылет из ростов на дону.", "Вылет из Ростов-на-Дону."),
            ("Встреча в санкт петербурге.", "Встреча в Санкт-Петербурге."),
            ("Едем в нижний новгород и набережные челны.", "Едем в Нижний Новгород и Набережные Челны."),
            ("Из йошкар ола в горно алтайск.", "Из Йошкар-Ола в Горно-Алтайск."),
            ("Рейс в петропавловск камчатский и южно сахалинск.", "Рейс в Петропавловск-Камчатский и Южно-Сахалинск."),
            ("Жили в комсомольск на амуре и ханты мансийск.", "Жили в Комсомольск-на-Амуре и Ханты-Мансийск."),
            ("Офис в усть каменогорск и каменск уральский.", "Офис в Усть-Каменогорск и Каменск-Уральский."),
            ("Офисы в нью йорк, сан франциско, лос анджелес, тель авив и абу даби.",
             "Офисы в Нью-Йорк, Сан-Франциско, Лос-Анджелес, Тель-Авив и Абу-Даби.")
        ]

        for (input, expected) in pairs {
            let normalized = TranscriptOrthography.normalize(input)
            XCTAssertEqual(normalized, expected)
            XCTAssertEqual(TranscriptOrthography.normalize(normalized), normalized)
        }
    }

    func testNormalizeCompoundCitiesRespectsAmbiguousLowercaseLiteralsAndVocabulary() {
        let mineralWater = "Мы пили минеральные воды после прогулки."
        XCTAssertEqual(TranscriptOrthography.normalize(mineralWater), mineralWater)
        XCTAssertEqual(
            TranscriptOrthography.normalize("Прилетели в минеральные воды утром."),
            "Прилетели в Минеральные Воды утром."
        )
        XCTAssertEqual(
            TranscriptOrthography.normalize("Минеральные воды встретили солнцем."),
            "Минеральные Воды встретили солнцем."
        )

        let meadow = "Там была красная поляна в лесу."
        XCTAssertEqual(TranscriptOrthography.normalize(meadow), meadow)
        XCTAssertEqual(
            TranscriptOrthography.normalize("Отдыхали в красной поляне зимой."),
            "Отдыхали в Красной Поляне зимой."
        )

        let literals = "В «улан уде», `ростов на дону` и https://example.com/улан-удэ."
        XCTAssertEqual(TranscriptOrthography.normalize(literals), literals)

        let glossary = "Поехали в Улан уде и Улануде."
        XCTAssertEqual(TranscriptOrthography.normalize(glossary, vocabulary: "Улан уде, Улануде"), glossary)
    }

    func testUniqueNearMissFindsUnambiguousCityGarblesAndSkipsValidWords() {
        XCTAssertEqual(RussianGeoLexicon.uniqueNearMiss(for: "новосебирск"), "Новосибирск")
        XCTAssertEqual(RussianGeoLexicon.uniqueNearMiss(for: "новосебирске"), "Новосибирске")
        XCTAssertEqual(RussianGeoLexicon.uniqueNearMiss(for: "екатеренбурге"), "Екатеринбурге")
        XCTAssertEqual(RussianGeoLexicon.uniqueNearMiss(for: "владивасток"), "Владивосток")
        XCTAssertEqual(RussianGeoLexicon.uniqueNearMiss(for: "челябенске"), "Челябинске")
        XCTAssertEqual(RussianGeoLexicon.uniqueNearMiss(for: "улануде"), "Улан-Удэ")
        XCTAssertEqual(RussianGeoLexicon.uniqueNearMiss(for: "новсибирск"), "Новосибирск")
        XCTAssertEqual(RussianGeoLexicon.uniqueNearMiss(for: "красноярк"), "Красноярск")
        XCTAssertEqual(RussianGeoLexicon.uniqueNearMiss(for: "новосибирьск"), "Новосибирск")
        XCTAssertEqual(RussianGeoLexicon.uniqueNearMiss(for: "ектеренбурге"), "Екатеринбурге")

        // Negative controls: valid cities, short words, common words
        XCTAssertNil(RussianGeoLexicon.uniqueNearMiss(for: "Новосибирск"))
        XCTAssertNil(RussianGeoLexicon.uniqueNearMiss(for: "Улан-Удэ"))
        XCTAssertNil(RussianGeoLexicon.uniqueNearMiss(for: "москва"))
        XCTAssertNil(RussianGeoLexicon.uniqueNearMiss(for: "омске"))
        XCTAssertNil(RussianGeoLexicon.uniqueNearMiss(for: "программа"))
    }

    // MARK: - RussianLexicon

    func testKnownWordAndCommonOrGeoWordDistinguishSurnames() {
        XCTAssertTrue(RussianLexicon.isKnownRussianWord("чтобы"))
        XCTAssertTrue(RussianLexicon.isKnownRussianWord("привет"))
        XCTAssertTrue(RussianLexicon.isKnownRussianWord("всё"))
        XCTAssertTrue(RussianLexicon.isKnownRussianWord("Новосибирске"))
        XCTAssertTrue(RussianLexicon.isKnownRussianWord("Улан-Удэ"))
        XCTAssertTrue(RussianLexicon.isKnownRussianWord("Алексей"))
        XCTAssertTrue(RussianLexicon.isKnownRussianWord("Смирнов"))
        XCTAssertTrue(RussianLexicon.isKnownRussianWord("Кузнецова"))

        XCTAssertTrue(RussianLexicon.isCommonOrGeoWord("чтобы"))
        XCTAssertTrue(RussianLexicon.isCommonOrGeoWord("привет"))
        XCTAssertTrue(RussianLexicon.isCommonOrGeoWord("Новосибирске"))
        XCTAssertFalse(RussianLexicon.isCommonOrGeoWord("Алексей"))
        XCTAssertFalse(RussianLexicon.isCommonOrGeoWord("Смирнов"))
        XCTAssertFalse(RussianLexicon.isCommonOrGeoWord("Кузнецова"))
        XCTAssertFalse(RussianLexicon.isKnownRussianWord("новосебирск"))
    }

    func testArticulatoryConsonantSkeletonFoldsVowelsVoicingAndDuplicates() {
        XCTAssertEqual(
            RussianLexicon.articulatoryConsonantSkeleton("новосибирск"),
            RussianLexicon.articulatoryConsonantSkeleton("новосебирск")
        )
        XCTAssertEqual(
            RussianLexicon.articulatoryConsonantSkeleton("екатеринбурге"),
            RussianLexicon.articulatoryConsonantSkeleton("екатеренбурге")
        )
        XCTAssertEqual(
            RussianLexicon.articulatoryConsonantSkeleton("расшифровка"),
            RussianLexicon.articulatoryConsonantSkeleton("расшифроввка")
        )
        XCTAssertEqual(RussianLexicon.articulatoryConsonantSkeleton("бвгхджщзц"), "пфктшс")
    }

    func testAcousticallyCloseRussianSpelling() {
        XCTAssertTrue(RussianLexicon.isAcousticallyCloseRussianSpelling("памогает", to: "помогает"))
        XCTAssertTrue(RussianLexicon.isAcousticallyCloseRussianSpelling("новсибирске", to: "новосибирске"))
        XCTAssertTrue(RussianLexicon.isAcousticallyCloseRussianSpelling("расшифроввка", to: "расшифровка"))
        XCTAssertTrue(RussianLexicon.isAcousticallyCloseRussianSpelling("здраствуйте", to: "здравствуйте"))
        XCTAssertTrue(RussianLexicon.isAcousticallyCloseRussianSpelling("коверкаюца", to: "коверкаются"))
        XCTAssertTrue(RussianLexicon.isAcousticallyCloseRussianSpelling("находица", to: "находится"))
        XCTAssertTrue(RussianLexicon.isAcousticallyCloseRussianSpelling("екатеренбурге", to: "екатеринбурге"))
        XCTAssertTrue(RussianLexicon.isAcousticallyCloseRussianSpelling("новасебирске", to: "новосибирске"))
        XCTAssertTrue(RussianLexicon.isAcousticallyCloseRussianSpelling("улануде", to: "Улан-Удэ"))

        XCTAssertFalse(RussianLexicon.isAcousticallyCloseRussianSpelling("молоко", to: "дорога"))
        XCTAssertFalse(RussianLexicon.isAcousticallyCloseRussianSpelling("дом", to: "том"))
        XCTAssertFalse(RussianLexicon.isAcousticallyCloseRussianSpelling("hello", to: "hallo"))
    }

    func testAcousticCorrectionCandidatesAndSuspiciousGarbledWordsWithNegativeControls() {
        XCTAssertEqual(RussianLexicon.acousticCorrectionCandidates(for: "улануде").first, "Улан-Удэ")
        XCTAssertEqual(RussianLexicon.acousticCorrectionCandidates(for: "новосебирске").first, "Новосибирске")
        XCTAssertTrue(RussianLexicon.acousticCorrectionCandidates(for: "расшифроввка").contains("расшифровка"))
        XCTAssertTrue(RussianLexicon.acousticCorrectionCandidates(for: "здраствуйте").contains("здравствуйте"))
        XCTAssertTrue(RussianLexicon.acousticCorrectionCandidates(for: "памогает").contains("помогает"))
        XCTAssertTrue(RussianLexicon.acousticCorrectionCandidates(for: "коверкаюца").contains("коверкаются"))

        // Negative controls for candidate generation
        XCTAssertTrue(RussianLexicon.acousticCorrectionCandidates(for: "расшифровка").isEmpty)
        XCTAssertTrue(RussianLexicon.acousticCorrectionCandidates(for: "кубер").isEmpty)
        XCTAssertTrue(RussianLexicon.acousticCorrectionCandidates(for: "деплоить").isEmpty)
        XCTAssertTrue(RussianLexicon.acousticCorrectionCandidates(for: "митап").isEmpty)

        // Normal turns return [] quickly
        XCTAssertTrue(RussianLexicon.suspiciousGarbledWords(in: "Сегодня мы обсудили расшифровку и планы на неделю.").isEmpty)
        XCTAssertTrue(RussianLexicon.suspiciousGarbledWords(in: "Надо деплоить кубер и пойти на митап.").isEmpty)

        // Garbled words detected, while literals, vocabulary, acronyms, and mid-sentence surnames are skipped
        let text = "Вчера памогает, но `расшифроввка`, «здраствуйте», https://example.com/коверкаюца и Коваленко или ПАМГТ."
        let suspicious = RussianLexicon.suspiciousGarbledWords(in: text, vocabulary: "памогает")
        XCTAssertTrue(suspicious.isEmpty, "Unexpected suspicious words: \(suspicious)")

        let activeText = "Встреча в новосебирске, расшифроввка памогает и Коваленко согласился."
        let found = RussianLexicon.suspiciousGarbledWords(in: activeText)
        XCTAssertEqual(found.map(\.word), ["новосебирске", "расшифроввка", "памогает"])
        XCTAssertEqual(found.first?.candidates.first, "Новосибирске")
    }

    // MARK: - TranscriptTerms Regression Checks

    func testTranscriptTermsKnownEntityFormAndShortPersonalNames() {
        XCTAssertTrue(TranscriptTerms.isKnownEntityForm("Дима"))
        XCTAssertTrue(TranscriptTerms.isKnownEntityForm("Диме"))
        XCTAssertTrue(TranscriptTerms.isKnownEntityForm("Алексей"))
        XCTAssertTrue(TranscriptTerms.isKnownEntityForm("Новосибирск"))
        XCTAssertTrue(TranscriptTerms.isKnownEntityForm("Санкт-Петербург"))
        XCTAssertTrue(TranscriptTerms.isKnownEntityForm("Улан-Удэ"))
        XCTAssertTrue(TranscriptTerms.isKnownEntityForm("Иннополис"))
        XCTAssertFalse(TranscriptTerms.isKnownEntityForm("ПланФакт"))
        XCTAssertFalse(TranscriptTerms.isKnownEntityForm("Геопэй"))

        XCTAssertTrue(TranscriptTerms.isShortPersonalNameForm("Тём"))
        XCTAssertTrue(TranscriptTerms.isShortPersonalNameForm("Макс"))
        XCTAssertTrue(TranscriptTerms.isShortPersonalNameForm("Паш"))
        XCTAssertTrue(TranscriptTerms.isShortPersonalNameForm("Кост"))
        XCTAssertFalse(TranscriptTerms.isShortPersonalNameForm("Я"))
        XCTAssertFalse(TranscriptTerms.isShortPersonalNameForm("API"))
    }
}
