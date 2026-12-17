import XCTest
@testable import PisaCore

final class AbbreviationFamiliesTests: XCTestCase {
    func testTranscriptSpellingSeparatesRecognizedEndingsFromClearAbbreviations() {
        let source = "У 2ГИСа, с 2ГИСом и с AIем. С Мариной, Куделькой и МИДом. «2ГИСом» и `AIем`."
        let expected = "У 2ГИС'а, с 2ГИС'ом и с AI'ем. С Мариной, Куделькой и МИД'ом. «2ГИСом» и `AIем`."
        XCTAssertEqual(TranscriptOrthography.normalize(source), expected)
        XCTAssertEqual(TranscriptOrthography.normalize(expected), expected)
        XCTAssertEqual(TranscriptOrthography.normalize("LLMки", vocabulary: "LLMки"), "LLMки")
        XCTAssertEqual(TranscriptOrthography.normalize("проект LLMки и другие LLMки", vocabulary: "проект LLMки"),
                       "проект LLMки и другие LLM'ки")
    }

    func testFusedUppercaseEndingsUseAnApostropheForKnownTerms() {
        let source = "У 2ГИСА, к 2ГИСУ и с 2ГИСОМ."
        let expected = "У 2ГИС'а, к 2ГИС'у и с 2ГИС'ом."
        XCTAssertEqual(SpokenVocabulary("2ГИС").apply(to: source), expected)
        XCTAssertEqual(SpokenVocabulary("").apply(to: source), expected)
        XCTAssertEqual(TranscriptOrthography.normalize(source, vocabulary: "2ГИС"), expected)

        let segment = TranscriptSegment(start: 0, end: 3, speaker: "А", text: source)
        let matches = TranscriptTerms.matches("2ГИС", in: [segment], vocabulary: "2ГИС")
        XCTAssertEqual(matches.map(\.text), ["2ГИСА", "2ГИСУ", "2ГИСОМ"])
        XCTAssertEqual(TranscriptTerms.replacing(matches, with: "2ГИС", in: [segment])?.first?.text, expected)
        XCTAssertEqual(TranscriptOrthography.normalize(source, vocabulary: "2ГИС, 2ГИСА"),
                       "У 2ГИСА, к 2ГИС'у и с 2ГИС'ом.")
    }

    func testCyrillicAbbreviationEndingsInNewAndSavedTranscripts() throws {
        let source = "Для ЛПР, ЛПР'ов, ЛПРов и ЛПРы. Встречаемся с МИДом."
        let expected = "Для ЛПР, ЛПР'ов, ЛПР'ов и ЛПР'ы. Встречаемся с МИД'ом."
        XCTAssertEqual(TranscriptOrthography.normalize(source), expected)
        XCTAssertEqual(TranscriptOrthography.normalize(expected), expected)
        XCTAssertEqual(RecognitionVocabulary.apply(to: "лпров, ЛПР’ы и ЛПР", vocabulary: "ЛПР"),
                       "ЛПР'ов, ЛПР'ы и ЛПР")

        let segment = TranscriptSegment(start: 0, end: 2, speaker: "А", text: source)
        let candidate = try XCTUnwrap(TranscriptTerms.candidates(in: [segment], vocabulary: "").first { $0.text == "ЛПР" })
        XCTAssertEqual(candidate.occurrences.map(\.text), ["ЛПР", "ЛПР'ов", "ЛПРов", "ЛПРы"])
        XCTAssertEqual(candidate.occurrences.map { TranscriptTerms.replacement(for: $0, with: "ЛПР") },
                       ["ЛПР", "ЛПР'ов", "ЛПР'ов", "ЛПР'ы"])
        XCTAssertEqual(TranscriptTerms.replacing(candidate.occurrences, with: "ЛПР", in: [segment])?.first?.text,
                       "Для ЛПР, ЛПР'ов, ЛПР'ов и ЛПР'ы. Встречаемся с МИДом.")
    }

    func testAllSupportedEndingsKeepTheirOwnFormAndAreIdempotent() {
        for base in ["2ГИС", "7АБВ", "LLM", "AI", "ЛПР"] {
            let families = AbbreviationFamilies(base)
            for ending in AbbreviationFamilies.endings {
                let expected = base + "'" + ending
                XCTAssertEqual(families.normalize(in: base + ending), expected)
                XCTAssertEqual(families.normalize(in: expected), expected)
                XCTAssertEqual(families.known(expected)?.ending, ending)
            }
            XCTAssertEqual(families.normalize(in: base), base)
        }
    }

    func testExplicitCompetingAcronymsAndFullFormsWinOverAliases() {
        let families = AbbreviationFamilies("2ГИС, 2GIS, 2GISA, AI, AIM, LLM'ки")
        for exact in ["2ГИС", "2GIS", "2GISA", "AI", "AIM", "LLM'ки"] {
            XCTAssertEqual(families.normalize(in: exact), exact)
        }
        XCTAssertEqual(families.known("2GIS'ом"), AbbreviationFamilies.Form(base: "2GIS", ending: "ом"))
        XCTAssertNil(families.form("LLM'ки"))
        XCTAssertEqual(SpokenVocabulary("2ГИС, 2GIS").apply(to: "2ГИС и 2GIS"), "2ГИС и 2GIS")
        let segment = TranscriptSegment(start: 0, end: 2, speaker: "А", text: "С 2GIS'ом и 2ГИС'ом")
        XCTAssertEqual(TranscriptTerms.matches("2ГИС", in: [segment], vocabulary: "2ГИС, 2GIS").map(\.text), ["2ГИС'ом"])
        XCTAssertEqual(TranscriptTerms.matches("2GIS", in: [segment], vocabulary: "2ГИС, 2GIS").map(\.text), ["2GIS'ом"])
    }

    func testNumericLatinSpellingAlsoAcceptsRussianWrittenNumber() {
        XCTAssertEqual(RecognitionVocabulary.apply(to: "в двух ГИСе и с двугисом", vocabulary: "2GIS"),
                       "в 2GIS'е и с 2GIS'ом")
    }

    func testWordsAndProtectedRangesAreNotAcronymFragments() {
        let source = "AIM, задача, api_key, X-AIем, `AIем`, https://x.test/AIем, «AIем»"
        XCTAssertEqual(AbbreviationFamilies("AI, API").normalize(in: source), source)
        XCTAssertNil(AbbreviationFamilies.inferred("Марина"))
        XCTAssertNil(AbbreviationFamilies.inferred("2ГИСоном"))
    }

    func testDerivationalSuffixesPreserveSpellingBoundariesAndExplicitEntries() {
        let source = "CNB'шниками, CNB‑шникам, АБшница и CDP’шкой. Сотниками, API-ключ и `API-шник`."
        let expected = "CNB'шниками, CNB'шникам, АБ'шница и CDP'шкой. Сотниками, API-ключ и `API-шник`."
        let vocabulary = "CNB, АБ, CDP, СОТ, API"
        XCTAssertEqual(TranscriptOrthography.normalize(source, vocabulary: vocabulary), expected)
        XCTAssertEqual(TranscriptOrthography.normalize(expected, vocabulary: vocabulary), expected)
        XCTAssertEqual(TranscriptOrthography.normalize(source, vocabulary: vocabulary + ", CNB‑шникам"),
                       "CNB'шниками, CNB‑шникам, АБ'шница и CDP'шкой. Сотниками, API-ключ и `API-шник`.")
        XCTAssertEqual(RecognitionVocabulary.apply(to: "два ГИСовские и 2ГИС-овую.", vocabulary: "2ГИС"),
                       "2ГИС'овские и 2ГИС'овую.")
        XCTAssertFalse(RecognitionVocabulary.contains("СОТ", in: "Работа с сотниками."))
        XCTAssertTrue(RecognitionVocabulary.contains("СОТ", in: "Работа с СОТ-шниками."))
        XCTAssertEqual(AbbreviationFamilies("2ГИС, 2GIS").known("2GIS'овские"),
                       AbbreviationFamilies.Form(base: "2GIS", ending: "овские"))
        XCTAssertNil(AbbreviationFamilies.inferred("CNB-шниками-добровольцами"))
    }

    func testDictionaryAcronymsDoNotRewriteRussianFunctionWords() {
        let text = "По дороге про ПО. Он был под крышей до встречи, при таком подходе работал с ПОки и PO."
        let vocabulary = "ПО, PO, ПРО, ПОД, ДО, ПРИ, ТАК"
        XCTAssertEqual(RecognitionVocabulary.apply(to: text, vocabulary: vocabulary),
                       "По дороге про ПО. Он был под крышей до встречи, при таком подходе работал с ПО'ки и PO.")
    }

    func testRecognitionVocabularyRequiresAcronymCaseForRussianFunctionWords() {
        XCTAssertFalse(RecognitionVocabulary.contains("ПО", in: "По дороге и по сути"))
        XCTAssertFalse(RecognitionVocabulary.contains("ПО", in: "Поехали ПО-старому"))
        XCTAssertFalse(RecognitionVocabulary.contains("ПОД", in: "Под крышей"))
        XCTAssertTrue(RecognitionVocabulary.contains("ПО", in: "Установили ПО"))
        XCTAssertTrue(RecognitionVocabulary.contains("ПО", in: "Вопрос о ПО’ки"))
        XCTAssertTrue(RecognitionVocabulary.contains("PO", in: "Роль PO"))
    }

    func testDictionaryAllowsCrossScriptAliasButRejectsInflectedDuplicates() {
        XCTAssertEqual(TranscriptTerms.adding("2GIS", to: "2ГИС"), "2ГИС\n2GIS")
        XCTAssertEqual(TranscriptTerms.adding("2ГИС", to: "2GIS"), "2GIS\n2ГИС")
        XCTAssertEqual(TranscriptTerms.adding("2GIS'ом", to: "2ГИС"), "2ГИС\n2GIS")
        XCTAssertEqual(TranscriptTerms.adding("2ГИС'ом", to: "2ГИС"), "2ГИС")
        XCTAssertEqual(TranscriptTerms.adding("2гис'е", to: "2ГИС"), "2ГИС")
        XCTAssertEqual(TranscriptTerms.adding("2ГИСА", to: "2ГИС"), "2ГИС")
        XCTAssertEqual(TranscriptTerms.adding("2GIS'ом", to: "2ГИС\n2GIS"), "2ГИС\n2GIS")
    }

    func testKnownAliasSearchRetainsOccurrencesAfterBaseReplacement() throws {
        let segment = TranscriptSegment(start: 0, end: 3, speaker: "А", text: "С 2GIS'ом и в 2GIS'е")
        XCTAssertEqual(TranscriptTerms.matches("2GIS", in: [segment], vocabulary: "2ГИС").count, 2)
        XCTAssertEqual(TranscriptTerms.matches("2gis", in: [segment], vocabulary: "2ГИС").count, 2)
    }

    func testFamilyPreviewRejectsIncompatibleBaseAndStaleEdits() throws {
        let segment = TranscriptSegment(start: 0, end: 3, speaker: "А", text: "С 2GIS'ом и в 2GIS'е")
        let found = TranscriptTerms.matches("2GIS", in: [segment])
        XCTAssertEqual(found.count, 2)
        XCTAssertNil(TranscriptTerms.replacement(for: found[0], with: "Компания"))
        XCTAssertNil(TranscriptTerms.replacing(found, with: "Компания", in: [segment]))
        XCTAssertEqual(TranscriptTerms.replacement(for: found[0], with: "2ГИС"), "2ГИС'ом")
        var stale = segment
        stale.text = "Изменённая реплика"
        XCTAssertNil(TranscriptTerms.replacing(found, with: "2ГИС", in: [stale]))
    }

    func testSentenceInitialAttachedAcronymForms() throws {
        let segment = TranscriptSegment(start: 0, end: 3, speaker: "А", text: "МИДом занимаются. LLMки помогают.")
        let candidates = TranscriptTerms.candidates(in: [segment], vocabulary: "")
        XCTAssertEqual(Set(candidates.map(\.text)), ["МИД", "LLM"])
        let found = TranscriptTerms.matches("МИД", in: [segment])
        XCTAssertEqual(TranscriptTerms.replacement(for: try XCTUnwrap(found.first), with: "МИД"), "МИД'ом")
        XCTAssertEqual(RecognitionVocabulary.apply(to: "МИДом", vocabulary: "МИД"), "МИД'ом")
    }

    func testAcronymWithInternalDigitsUsesTheSameFamily() {
        XCTAssertEqual(AbbreviationFamilies("B2C").normalize(in: "B2C'у и B2Cом"), "B2C'у и B2C'ом")
        let segment = TranscriptSegment(start: 0, end: 2, speaker: "А", text: "B2C'у и B2C'ом")
        XCTAssertEqual(TranscriptTerms.candidates(in: [segment], vocabulary: "").map(\.text), ["B2C"])
    }

    func testNumericAcronymNearMissMatchesPlausibleShortOrReducedFormsAndRejectsSingleLetterStandards() {
        let base2GIS = AbbreviationFamilies.Form(base: "2GIS", ending: "")
        let gen2GIS = AbbreviationFamilies.Form(base: "2GIS", ending: "а")
        let prep2GIS = AbbreviationFamilies.Form(base: "2GIS", ending: "е")
        let base2CYR = AbbreviationFamilies.Form(base: "2ГИС", ending: "")

        for hit in ["2GC", "2GS", "2GС", "2GI", "2ГС", "2ГИ", "2ГЕС", "2ГИЗ", "2ГЕЗ", "2DIS", "2ДИС", "2KIS", "2КИС"] {
            XCTAssertTrue(AbbreviationFamilies.isNumericAcronymNearMiss(hit, of: base2GIS), hit)
            XCTAssertTrue(AbbreviationFamilies.isNumericAcronymNearMiss(hit, of: base2CYR), hit)
        }
        for hit in ["2GC'а", "2GCа", "2GS'а", "2 ГЕС'а", "2ГЕС'а", "2ГЕСа"] {
            XCTAssertTrue(AbbreviationFamilies.isNumericAcronymNearMiss(hit, of: gen2GIS), hit)
        }
        for hit in ["2GS'е", "2GC-е", "2ГЕС'е"] {
            XCTAssertTrue(AbbreviationFamilies.isNumericAcronymNearMiss(hit, of: prep2GIS), hit)
        }

        for rejected in ["2G", "2Gе", "3G", "4G", "5G", "3ГИС", "3DIS", "12ГИС", "2ВИС", "2IS", "2ГБ", "2ГК", "2гес", "2GC"] {
            if rejected != "2GC" {
                XCTAssertFalse(AbbreviationFamilies.isNumericAcronymNearMiss(rejected, of: base2GIS), rejected)
            }
            XCTAssertFalse(AbbreviationFamilies.isNumericAcronymNearMiss(rejected, of: gen2GIS), rejected)
        }
        XCTAssertFalse(AbbreviationFamilies.isNumericAcronymNearMiss("2Gе", of: prep2GIS))
        XCTAssertFalse(AbbreviationFamilies.isNumericAcronymNearMiss("2GS'е", of: base2GIS))
        XCTAssertTrue(AbbreviationFamilies.isNumericAcronymNearMiss("2GS'е", of: base2GIS, allowEndingMismatch: true))
        XCTAssertTrue(AbbreviationFamilies.isNumericAcronymNearMiss("2GS'е", of: gen2GIS, allowEndingMismatch: true))
        XCTAssertTrue(AbbreviationFamilies.isNumericAcronymNearMiss("2GS'е", of: base2CYR, allowEndingMismatch: true))
        XCTAssertFalse(AbbreviationFamilies.isNumericAcronymNearMiss("2Gе", of: base2GIS, allowEndingMismatch: true))
        XCTAssertFalse(AbbreviationFamilies.isNumericAcronymNearMiss("5G", of: base2GIS, allowEndingMismatch: true))
        XCTAssertFalse(AbbreviationFamilies.isNumericAcronymNearMiss(
            "2GS'е", of: AbbreviationFamilies.Form(base: "2GIS", ending: "xyz"), allowEndingMismatch: true
        ))
    }

    func testSameFamilyDualScriptNormalizesInflectionsWhileDistinctFamiliesStayUntouched() {
        XCTAssertEqual(AbbreviationFamilies.aliases(for: "2GIS"), AbbreviationFamilies.aliases(for: "2ГИС"))
        XCTAssertNotEqual(AbbreviationFamilies.aliases(for: "7АБВ"), AbbreviationFamilies.aliases(for: "7АБГ"))

        for vocabulary in ["2GIS, 2ГИС", "2ГИС, 2GIS"] {
            let families = AbbreviationFamilies(vocabulary)
            XCTAssertEqual(families.normalize(in: "2гисом и 2GISом"), "2ГИС'ом и 2GIS'ом")
            XCTAssertEqual(RecognitionVocabulary.apply(to: "два гиса и в двух ГИСе", vocabulary: vocabulary),
                           "2ГИС'а и в 2ГИС'е")
        }
        XCTAssertEqual(SpokenVocabulary("7АБВ, 7АБГ").promptHypothesis("С СемиАБДом."), "С СемиАБДом.")
    }

    func testIndeclinableVowelFinalCyrillicAcronymsDropSpuriousApostropheCases() {
        let vocab = "ФИБИ, ДЗО, РКО, МГУ, УЗИ, СМИ, ПО, AI"
        let source = "У ФИБИ'а, к ФИБИ'у и в ФИБИ'е. В ДЗО'ом, по РКО'а, из МГУ'у, на УЗИ'е, в СМИ'а. Работали с ПО'ки и AI'а."
        let expected = "У ФИБИ, к ФИБИ и в ФИБИ. В ДЗО, по РКО, из МГУ, на УЗИ, в СМИ. Работали с ПО'ки и AI'а."
        XCTAssertEqual(AbbreviationFamilies(vocab).normalize(in: source), expected)
        XCTAssertEqual(RecognitionVocabulary.apply(to: source, vocabulary: vocab), expected)
        XCTAssertEqual(TranscriptOrthography.normalize(source, vocabulary: vocab), expected)
        XCTAssertEqual(TranscriptOrthography.normalize("У ФИБИ'а и СМИ'ы."), "У ФИБИ и СМИ.")
    }

    func testNumeralHomographStoRemainsLowercaseAndNumericStoNormalizes() {
        let vocab = "СТО"
        XCTAssertEqual(
            AbbreviationFamilies(vocab).normalize(in: "сто процентов, не сто там, по СТО и СТОшки."),
            "сто процентов, не сто там, по СТО и СТО'шки."
        )
        XCTAssertFalse(RecognitionVocabulary.contains("СТО", in: "сто процентов"))
        XCTAssertTrue(RecognitionVocabulary.contains("СТО", in: "по СТО"))
        XCTAssertEqual(
            TranscriptOrthography.normalize("Там СТО процентов и не СТО там, семьдесят пять, а не СТО, семьдесят пять и от СТО тысяч до СТО три рубля. По СТО и СТО'шки.", vocabulary: vocab),
            "Там сто процентов и не сто там, семьдесят пять, а не сто, семьдесят пять и от сто тысяч до сто три рубля. По СТО и СТО'шки."
        )
        XCTAssertEqual(
            RecognitionVocabulary.apply(to: "СТО тысяч и СТО% на счету, а не СТО, пятьдесят.", vocabulary: vocab),
            "Сто тысяч и сто% на счету, а не сто, пятьдесят."
        )
        for spatial in ["Доехать до СТО 3 минуты.", "У нас 2 филиала: от СТО на Ленина.", "Там 50, не СТО на Ленина."] {
            XCTAssertEqual(TranscriptOrthography.normalize(spatial, vocabulary: vocab), spatial, spatial)
        }
    }

    func testHyphenatedUppercaseAcronymsPreserveEndingsAndNormalizeHomoglyphs() {
        XCTAssertTrue(AbbreviationFamilies.isBase("E-COM"))
        XCTAssertTrue(AbbreviationFamilies.isBase("HR-BP"))
        XCTAssertTrue(AbbreviationFamilies.isBase("CI-CD"))
        XCTAssertFalse(AbbreviationFamilies.isBase("CEO-1"))
        XCTAssertFalse(AbbreviationFamilies.isBase("GPT-4"))
        XCTAssertFalse(AbbreviationFamilies.isBase("21-го"))
        XCTAssertFalse(AbbreviationFamilies.isBase("E-"))
        XCTAssertFalse(AbbreviationFamilies.isBase("-COM"))

        let ecomFamilies = AbbreviationFamilies("E-COM")
        XCTAssertEqual(
            ecomFamilies.normalize(in: "У E-COMа, с E-COMом, в E-COM'е и E-COM-овское направление."),
            "У E-COM'а, с E-COM'ом, в E-COM'е и E-COM'овское направление."
        )
        XCTAssertEqual(ecomFamilies.known("E-COM'ом"), AbbreviationFamilies.Form(base: "E-COM", ending: "ом"))
        XCTAssertEqual(AbbreviationFamilies.inferred("E-COM'ом"), AbbreviationFamilies.Form(base: "E-COM", ending: "ом"))

        // Mixed-script homoglyphs: Cyrillic С in СRM and Latin S in 2ГИS.
        let homoglyphFamilies = AbbreviationFamilies("CRM, 2ГИС")
        XCTAssertEqual(
            homoglyphFamilies.normalize(in: "Завели в СRM'ку и выгрузили 2ГИS'ом."),
            "Завели в CRM'ку и выгрузили 2ГИС'ом."
        )
    }
}
