import XCTest
@testable import PisaCore

final class C1RecognitionPreFilterTests: XCTestCase {
    func testTechnicalTermRequiresCompatibleIndependentSpellingAndUniqueAnchors() throws {
        let original = "Мы делаем бит-бить продукт. Это сервис для бизнеса."
        let candidate = "Мы делаем B2B-продукт. Это сервис для бизнеса."
        let heard = "Мы делаем BTB-продукт. Это сервис для бизнеса."
        let hint = try XCTUnwrap(SpokenVocabulary("").technologyRereadHint(in: original))
        func check(_ corroboration: String, _ range: Range<String.Index>, _ vocabulary: String, accepted: Bool) {
            XCTAssertEqual(RecognitionContext.canReviseTechnicalTerm(original: original, corroboration: corroboration,
                term: hint.term, sourceRange: range, vocabulary: vocabulary), accepted, corroboration)
            XCTAssertEqual(RecognitionContext.revisedTechnicalTerm(original: original, candidate: candidate,
                corroboration: corroboration, term: hint.term, sourceRange: range, vocabulary: vocabulary) != nil,
                accepted, corroboration)
        }
        check(heard, hint.range, "", accepted: true)
        check(candidate, hint.range, "", accepted: true)
        check(heard.replacingOccurrences(of: "BTB", with: "BDB"), hint.range, "", accepted: false)
        check(heard, hint.range, "BTB", accepted: false)
        check("", hint.range, "", accepted: false)
        check(heard + " " + heard, hint.range, "", accepted: false)
        check(heard, try XCTUnwrap(original.range(of: "би")), "", accepted: false)
    }

    func testMixedWordFiltersFullAndIsolatedEvidenceWithTheSameEdgeRules() {
        let primary = "Это гpaфика.", heard = "Это графика.", candidate = "Графика."
        func check(_ independent: String, isolated: String? = nil, accepted: Bool) {
            let eligible = if let isolated {
                BackchannelLanguage.canRestoreMixedWord(primary: primary, index: 1, heard: isolated,
                    fullCorroboration: independent)
            } else {
                BackchannelLanguage.canRestoreMixedWord(primary: primary, index: 1, heard: independent)
            }
            XCTAssertEqual(eligible, accepted, isolated ?? independent)
            XCTAssertEqual(BackchannelLanguage.restoredMixedWord(primary, index: 1, reread: candidate,
                corroboration: independent, isolatedCorroboration: isolated), accepted ? "Это графика." : nil)
        }
        check(heard, accepted: true)
        check("Там графика.", accepted: false)
        check("Это кошка.", accepted: false)
        check(heard, isolated: "Графика.", accepted: true)
        check(heard, isolated: "Графика потом.", accepted: false)
        check("Там графика.", isolated: "Графика.", accepted: false)
        XCTAssertFalse(BackchannelLanguage.canRestoreMixedWord(primary: "Тут абcd.", index: 7, heard: heard))
    }

    func testScriptRereadRequiresOnlyRussianWordsAndAtLeastOneCommonWord() {
        let candidate = "Вернёмся чуть позже."
        for (heard, accepted) in [("вернемся чуть позже", true), ("чуть Zoom", false),
                                 ("флимбикс шнупкор", false), ("і вже", false), ("", false)] {
            XCTAssertEqual(BackchannelLanguage.canCorroborateScriptReread(heard: heard), accepted, heard)
            XCTAssertEqual(BackchannelLanguage.corroboratedScriptReread(candidate, corroboration: heard),
                accepted ? candidate : nil, heard)
            if !accepted {
                XCTAssertNil(BackchannelLanguage.corroboratedScriptReread(heard, corroboration: heard), heard)
            }
        }
        let normalized = "Давайте вернёмся чуть позже."
        let decomposed = normalized.decomposedStringWithCanonicalMapping
        XCTAssertTrue(BackchannelLanguage.canCorroborateScriptReread(heard: decomposed))
        XCTAssertEqual(BackchannelLanguage.corroboratedScriptReread(normalized, corroboration: decomposed), normalized)
    }

    func testRussianRereadAllowsConfirmedAffirmationsAndRejectsUntaggedForeignEvidence() {
        let original = "Can you still hear us?"
        for (heard, candidate, expected) in [
            ("нет", "Нет, получилось.", "Нет…"),
            ("да", "Да, получилось.", "Да…"),
            ("и здесь", "И здесь.", "И здесь."),
            ("откроем окно Zoom", "Откроем окно после обеда.", "Откроем окно…"),
            ("hello there", "И здесь.", nil),
            ("123", "Нет, получилось.", nil),
            ("флимбикс", "Флимбикс, это графика.", nil),
        ] {
            XCTAssertEqual(BackchannelLanguage.canProvideRussianRereadAlternative(heard: heard), expected != nil, heard)
            XCTAssertEqual(BackchannelLanguage.russianRereadAlternative(original: original, russian: candidate,
                corroboration: heard, vocabulary: ""), expected, heard)
        }
    }

    func testFillerRereadAllowsAmbiguousVocalizationsWithoutIndependentWords() {
        for (original, heard, candidate, accepted) in [
            ("Yeah.", "Ну да.", "Да.", true),
            ("Yeah.", "Uh", "Да.", false),
            ("Yeah.", "ну, а я", "Да.", false),
            ("Yeah.", "да Zoom", "Да.", false),
            ("Uh-huh.", "English", "Угу.", true),
        ] {
            XCTAssertEqual(BackchannelLanguage.canVerifyFillerAlternative(original: original, heard: heard), accepted, heard)
            XCTAssertEqual(BackchannelLanguage.alternative(original: original, russian: candidate,
                corroboration: heard) != nil, accepted, heard)
        }
    }

    func testRussianTurnPrefilterKeepsTheCandidateDependentTechnologyAlignment() {
        let original = "Check the plan."
        let candidate = "Мы подняли Docker для нового сервиса, затем сверили данные в ClickHouse и закончили перенос на Kubernetes."
        let heard = "мы подняли докер для нового сервиса затем сверили данные в кликхаусе и закончили перенос на кубернетес"
        XCTAssertTrue(RecognitionConsensus.canCorroborateRussianTurn(original: original, corroboration: heard))
        XCTAssertEqual(RecognitionConsensus.corroboratedRussianTurn(original: original, candidate: candidate,
            corroboration: heard), candidate)
        for rejected in ["Мы подняли Docker э э э э э.", heard + " Check the plan."] {
            XCTAssertFalse(RecognitionConsensus.canCorroborateRussianTurn(original: original, corroboration: rejected))
            XCTAssertNil(RecognitionConsensus.corroboratedRussianTurn(original: original, candidate: candidate,
                corroboration: rejected))
        }
        let literal = "«Check the plan.»"
        XCTAssertFalse(RecognitionConsensus.canCorroborateRussianTurn(original: literal, corroboration: heard))
        XCTAssertNil(BackchannelLanguage.corroboratedRussianTurn(original: literal, language: "Russian", reread: candidate,
            corroboration: heard, vocabulary: ""))
    }

    func testExpandedShortTurnRequiresMatchingWordCountOrARealCrossScriptSite() {
        func check(_ original: String, _ heard: String, _ candidate: String, expected: String?) {
            XCTAssertEqual(RecognitionConsensus.canReviseExpandedShortTurn(original: original, corroboration: heard,
                vocabulary: ""), expected != nil, heard)
            XCTAssertEqual(RecognitionConsensus.revisedText(original: original, candidate: candidate, corroboration: heard,
                vocabulary: "", allowShortTurn: true, expandedAudio: true), expected, heard)
        }
        check("Говорим, Максим.", "Говори, Максим.", "Говори, Максим.", expected: "Говори, Максим.")
        check("Говорим, Максим.", "Говори.", "Говори, Максим.", expected: nil)
        check("Говорим, Максим.", "говорим максим", "Говори, Максим.", expected: nil)
        let original = "Сегодня команда запустила докер для нового сервиса."
        let candidate = "Сегодня команда запустила Docker для нового сервиса."
        check(original, original.lowercased(), candidate, expected: candidate)
    }

    func testBroadNameGateCannotStandInForRevisionAcceptance() {
        let original = "Утром мы приехали в Навасибирск на конференцию."
        let heard = "утром мы приехали в навасибирск на конференцию"
        let candidate = "Вечером они приехали в Новосибирск на встречу."
        let focusedName = "с Анжелой"
        let vocabulary = "Анжела"
        XCTAssertFalse(RussianRecognition.canRevise(original: original, corroboration: heard, hypothesis: focusedName,
            vocabulary: vocabulary, dictionaryCorroboration: heard))
        XCTAssertEqual(RussianRecognition.revisedText(original: original, candidate: candidate, corroboration: heard,
            hypothesis: focusedName, vocabulary: vocabulary, usesCyrillicHints: false, dictionaryCorroboration: heard,
            rawCandidate: candidate), "Утром мы приехали в Новосибирск на конференцию.")
    }
}
