import NaturalLanguage
import XCTest
@testable import PisaCore

final class RecognitionConsensusTests: XCTestCase {
    func testCorroboratedRussianTurnAlignsCuratedTechnologySpellingsAtBothEndsAndInside() {
        let candidate = "Мы подняли Docker для нового сервиса, затем сверили данные в ClickHouse и закончили перенос на Kubernetes."
        let heard = "мы подняли докер для нового сервиса затем сверили данные в кликхаусе и закончили перенос на кубернетес"
        XCTAssertEqual(RecognitionConsensus.corroboratedRussianTurn(original: "Check the plan.", candidate: candidate,
            corroboration: heard), candidate)
        XCTAssertNil(RecognitionConsensus.corroboratedRussianTurn(original: "Check the plan.", candidate: candidate,
            corroboration: heard.replacingOccurrences(of: "докер", with: "доклад")))
    }

    func testLocalConsensusRetainsWrittenTechnologyNextToCorroboratedEdits() {
        let original = "Мы запустили сервис в Docker поочереди после встречи."
        let candidate = "Мы запустили сервис в Docker по очереди после встречи."
        let heard = "мы запустили сервис в докере по очереди после встречи"
        XCTAssertEqual(RecognitionConsensus.revisedSplitText(original: original, candidate: candidate,
            corroboration: heard, vocabulary: ""), candidate)

        let before = "Мы сегодня проверили ClickHouse поднагрузкой перед общим созвоном."
        let expected = "Мы сегодня проверили ClickHouse под нагрузкой перед общим созвоном."
        XCTAssertEqual(RussianRecognition.revisedText(original: before, candidate: expected,
            corroboration: "мы сегодня проверили кликхаус под нагрузкой перед общим созвоном",
            hypothesis: "", vocabulary: "ClickHouse", usesCyrillicHints: false, rawCandidate: expected), expected)

        let resolution = RecognitionConsensus.resolveLocalDisagreements(
            original: "Мы завершили перенос на Kubernetes перед релизом.",
            corroboration: "мы завершили перенос на кубернетес перед релизом", vocabulary: "")
        XCTAssertEqual(resolution.text, "Мы завершили перенос на Kubernetes перед релизом.")
        XCTAssertTrue(resolution.fullyResolved)
        XCTAssertEqual(resolution.localEdits, 0)
    }

    func testLocalConsensusUsesWrittenTechnologyForIndependentlyHeardCyrillicTerms() {
        for (original, spoken, written) in [
            ("Сегодня команда запустила докер для нового сервиса.", "докер", "Docker"),
            ("Сегодня команда сверила данные в кликхаусе перед выпуском отчёта.", "кликхаусе", "ClickHouse"),
            ("Сегодня команда проверила перенос на кубернетес перед новым релизом.", "кубернетес", "Kubernetes"),
        ] {
            let candidate = original.replacingOccurrences(of: spoken, with: written)
            XCTAssertEqual(RecognitionConsensus.revisedText(original: original, candidate: candidate,
                corroboration: original.lowercased(), vocabulary: ""), candidate)
        }
    }

    func testCyrillicHomonymsDoNotBecomeTechnologySpellings() {
        for word in ["редис", "мир", "докер", "панель", "клиенты", "Вике"] {
            let speech = "Сегодня мы в разговоре упомянули слово \(word) и вернулись к обсуждению нашей встречи."
            XCTAssertEqual(RecognitionConsensus.corroboratedRussianTurn(original: "Check the plan.", candidate: speech,
                corroboration: speech.lowercased()), speech)
            XCTAssertNil(RecognitionConsensus.revisedText(original: speech, candidate: speech,
                corroboration: speech.lowercased(), vocabulary: "Redis, Miro, Docker, PNL, YClients, Wiki"))
        }
        XCTAssertNil(RecognitionConsensus.corroboratedRussianTurn(original: "Check the plan.",
            candidate: "Мы встретили Docker возле порта и вместе пошли за покупками перед обедом.",
            corroboration: "мы встретили докера возле порта и вместе пошли за покупками перед обедом"))
    }

    func testSplitConsensusUsesAnIndependentlyAgreedFlexionOnEitherSide() {
        for (original, agreed) in [
            ("Мы решили команде поочереди проверить заявки.", "Мы решили командой по очереди проверить заявки."),
            ("Мы собрали поочереди команду перед созвоном.", "Мы собрали по очереди команды перед созвоном."),
        ] {
            XCTAssertEqual(RecognitionConsensus.revisedSplitText(original: original, candidate: agreed,
                corroboration: agreed.lowercased(), vocabulary: ""), agreed, original)
        }
    }

    func testSplitConsensusKeepsYoInAnAdjacentFlexion() {
        let original = "Завтра приведём поочереди примеры для нового отчёта."
        let candidate = "Завтра приведёт по очереди примеры для нового отчёта."
        XCTAssertEqual(RecognitionConsensus.revisedSplitText(original: original, candidate: candidate,
            corroboration: candidate.lowercased(), vocabulary: ""), candidate)

        let withoutYo = candidate.replacingOccurrences(of: "приведёт", with: "приведет")
        XCTAssertNil(RecognitionConsensus.revisedSplitText(original: original, candidate: withoutYo,
            corroboration: withoutYo.lowercased(), vocabulary: ""))
    }

    func testLocalWordRepairIncludesTheFlexionWithoutCopyingDistantDisagreement() {
        let original = "Утром мы готовим для команде выгрзку перед общим созвоном."
        let candidate = "Сегодня мы готовим для команды выгрузку перед общим созвоном."
        let heard = "Вчера мы готовим для команды выгрузку перед общим созвоном."
        XCTAssertTrue(RussianRecognition.canRevise(original: original, corroboration: heard, hypothesis: heard, vocabulary: ""))
        XCTAssertEqual(RussianRecognition.revisedText(original: original, candidate: candidate, corroboration: heard,
            hypothesis: heard, vocabulary: "", usesCyrillicHints: false, rawCandidate: candidate),
            "Утром мы готовим для команды выгрузку перед общим созвоном.")

        for replacement in ["для команде выгрузку", "для команды не выгрузку", "для команды 24", "для команды отчёт"] {
            XCTAssertNil(RecognitionConsensus.revisedText(original: original, candidate: candidate,
                corroboration: heard.replacingOccurrences(of: "для команды выгрузку", with: replacement), vocabulary: ""))
        }
        for (old, new) in [
            ("делаем", "не делаем"), ("готовим", "неготовим"), ("двадцати", "двадцать"),
            ("адресом", "адресат"), ("Мариной", "Марине"), ("такой", "такое")
        ] {
            XCTAssertFalse(RecognitionConsensus.isFlexionAnchor(old, new), "\(old) / \(new)")
        }
        XCTAssertTrue(RecognitionConsensus.isFlexionAnchor("делаем", "делает"))
    }

    func testLocalSplitRepairsTolerateUnrelatedDisagreementsAndPreserveTheRest() {
        let original = "Да слушай, после часа начинается со звоны с HR'ами. Вообще да в Алазию."
        let independent = "Да слушай, после часа начинаются созвоны с эчами. Вообще, да, вылазию."
        let candidate = "Да слушай, после часа начинаются созвоны с HR'ами. Вообще да, вылазию."
        XCTAssertEqual(RecognitionConsensus.revisedSplitText(original: original, candidate: candidate,
            corroboration: independent, vocabulary: "HR"),
            "Да слушай, после часа начинаются созвоны с HR'ами. Вообще да вылазию.")
    }

    func testLocalSplitRepairsJoinAndSeparateWithoutRewritingOtherSpeech() {
        for (original, independent, candidate, expected) in [
            ("Вчера мы запланировали со звоны после обеда.",
             "Сегодня мы запланировали созвоны после обеда.",
             "Вчера мы запланировали созвоны после ужина.",
             "Вчера мы запланировали созвоны после обеда."),
            ("Мы обсуждали это всерь ёз.", "Они обсуждали это всерьёз.",
             "Мы обсуждали это всерьёз!", "Мы обсуждали это всерьёз."),
            ("Мы проверили это поочереди.", "Они проверили это по очереди.",
             "Мы проверили это по очереди!", "Мы проверили это по очереди."),
        ] {
            XCTAssertEqual(RecognitionConsensus.revisedSplitText(original: original, candidate: candidate,
                corroboration: independent, vocabulary: ""), expected, original)
        }
    }

    func testLocalSplitRepairsNeedIndependentAgreementAndUniqueAnchors() {
        let source = "Мы обсуждали это всерь ёз."
        for (candidate, independent) in [
            (source, "Мы обсуждали это всерьёз."),
            ("Мы обсуждали это всерьёз.", source),
            ("Мы обсуждали это всерьёз потом.", "Мы обсуждали это всерьёз."),
            ("Мы обсуждали это всерьёз.", "Мы обсуждали это серьёзно."),
        ] {
            XCTAssertNil(RecognitionConsensus.revisedSplitText(original: source, candidate: candidate,
                corroboration: independent, vocabulary: ""))
        }
        let repeated = "Мы запланировали со звоны после обеда, запланировали со звоны после обеда."
        XCTAssertNil(RecognitionConsensus.revisedSplitText(original: repeated,
            candidate: "Мы запланировали созвоны после обеда.",
            corroboration: "Мы запланировали созвоны после обеда.", vocabulary: ""))
    }

    func testLocalSplitRepairsProtectMeaningNamesNumbersForeignSpeechAndLiterals() {
        for (before, after, glossary) in [
            ("Мы обсуждали это не долго.", "Мы обсуждали это недолго.", ""),
            ("Мы обсуждали это без причины.", "Мы обсуждали это беспричинно.", ""),
            ("Мы обсуждали это да ладно.", "Мы обсуждали это доладно.", ""),
            ("Мы обсуждали это три ста.", "Мы обсуждали это триста.", ""),
            ("Мы обсуждали это 20 раз.", "Мы обсуждали это 20раз.", ""),
            ("Мы обсуждали это с HR.", "Мы обсуждали это схр.", ""),
            ("Мы обсуждали это с Аней.", "Мы обсуждали это Саней.", "Аня"),
            ("Мы обсуждали это «всерь ёз».", "Мы обсуждали это всерьёз.", ""),
            ("Мы обсуждали это всерь ёз.", "Мы обсуждали это `всерьёз`.", ""),
            ("Мы обсуждали это всерь ёз.", "Мы обсуждали это серьёзно.", ""),
            ("Мы обсуждали это в. Серьёз.", "Мы обсуждали это всерьёз.", ""),
        ] {
            XCTAssertNil(RecognitionConsensus.revisedSplitText(original: before, candidate: after,
                corroboration: after, vocabulary: glossary), before)
            let interiorBefore = String(before.dropLast()) + " после встречи."
            let interiorAfter = String(after.dropLast()) + " после встречи."
            XCTAssertNil(RecognitionConsensus.revisedSplitText(original: interiorBefore, candidate: interiorAfter,
                corroboration: interiorAfter, vocabulary: glossary), interiorBefore)
        }
    }

    func testSplitConsensusRejectsBarePathsAndRepeatedEdgeAnchors() {
        for (before, after) in [
            ("Мы проверили это по/очереди потом.", "Мы проверили это по очереди потом."),
            ("Мы проверили это /дом/ик.", "Мы проверили это /домик."),
            ("Мы проверили это по_очереди потом.", "Мы проверили это по очереди потом."),
            ("Мы проверили это по@очереди потом.", "Мы проверили это по очереди потом."),
            ("Мы проверили это по\\очереди потом.", "Мы проверили это по очереди потом."),
            ("Мы обсуждали нерабочий.", "Мы обсуждали на рабочий."),
            ("Мы прежде это обсуждали. Вообще да вылазию. Вообще да в Алазию.",
             "Мы прежде это уже много раз обсуждали. Вообще да вылазию."),
        ] {
            XCTAssertNil(RecognitionConsensus.revisedSplitText(original: before, candidate: after,
                corroboration: after, vocabulary: ""), before)
        }
    }

    func testSplitConsensusDoesNotFoldYoInReplacementAgreement() {
        XCTAssertNil(RecognitionConsensus.revisedSplitText(original: "Он сказал всётаки это правда.",
            candidate: "Он сказал все-таки это правда.", corroboration: "Он сказал всё-таки это правда.", vocabulary: ""))
        XCTAssertNil(RecognitionConsensus.revisedSplitText(original: "Он сказал всётаки это правда.",
            candidate: "Он сказал все-таки это правда.", corroboration: "Он сказал все-таки это правда.", vocabulary: ""))
    }

    func testBoundaryConsensusRepairsOnlyWordsBothDecodersHear() {
        let original = "Вот и вот с этого всё началось Сумный город Новосипок."
        let independent = "Вот. И вот с этого всё началось. Умный город Новосиб."
        let candidate = "Вот и вот с этого всё началось. Сумный город Новосиб."
        XCTAssertTrue(RecognitionConsensus.hasBoundaryDisagreement(original: original, corroboration: independent, vocabulary: ""))
        XCTAssertEqual(RecognitionConsensus.revisedBoundaryText(original: original, candidate: candidate,
            corroboration: independent, vocabulary: ""), "Вот и вот с этого всё началось Сумный город Новосиб.")
        XCTAssertNil(RecognitionConsensus.revisedBoundaryText(original: original, candidate: original,
            corroboration: independent, vocabulary: ""))
    }

    func testRepeatedPhraseAndSecondAudioReadingCanResolveDuplicatedBoundaryConsonant() {
        let original = "Вот и вот с этого всё началось Сумный город Новосипок."
        let independent = "Вот. И вот с этого всё началось. Умный город Новосиб."
        let candidate = "Вот и вот с этого всё началось. Сумный город Новосиб."
        let expanded = "Наша аудитория огромная. " + independent + " Беда в чём?"
        let phrases: Set<String> = ["умный город"]
        XCTAssertTrue(RecognitionConsensus.needsBoundaryOnsetVerification(original: original, corroboration: independent,
            vocabulary: "", establishedPhrases: phrases))
        XCTAssertEqual(RecognitionConsensus.revisedBoundaryText(original: original, candidate: candidate,
            corroboration: independent, vocabulary: "", establishedPhrases: phrases, expandedCorroboration: expanded),
            "Вот и вот с этого всё началось Умный город Новосиб.")
        for unsupported in ["", expanded.replacingOccurrences(of: "Умный", with: "Сумный"),
                            "«" + independent + "»", independent + " " + independent] {
            XCTAssertEqual(RecognitionConsensus.revisedBoundaryText(original: original, candidate: candidate,
                corroboration: independent, vocabulary: "", establishedPhrases: phrases, expandedCorroboration: unsupported),
                "Вот и вот с этого всё началось Сумный город Новосиб.")
        }
        XCTAssertEqual(RecognitionConsensus.revisedBoundaryText(original: original, candidate: candidate,
            corroboration: independent, vocabulary: "", expandedCorroboration: expanded),
            "Вот и вот с этого всё началось Сумный город Новосиб.")
    }

    func testBoundaryOnsetRuleIsDerivedFromAdjacentSounds() {
        let original = "Мы решили что предстоит Точный формат встречи."
        let evidence = "Мы решили что предстоит очный формат встречи."
        XCTAssertEqual(RecognitionConsensus.revisedBoundaryText(original: original, candidate: original,
            corroboration: evidence, vocabulary: "", establishedPhrases: ["очный формат"], expandedCorroboration: evidence), evidence)
        XCTAssertNil(RecognitionConsensus.revisedBoundaryText(original: original.replacingOccurrences(of: "предстоит", with: "нужен"),
            candidate: original.replacingOccurrences(of: "предстоит", with: "нужен"),
            corroboration: evidence.replacingOccurrences(of: "предстоит", with: "нужен"), vocabulary: "",
            establishedPhrases: ["очный формат"], expandedCorroboration: evidence.replacingOccurrences(of: "предстоит", with: "нужен")))
    }

    func testBoundaryConsensusProtectsQuantitiesNegationLiteralsAndKnownNames() {
        for (before, after, glossary) in [
            ("Семь тысяч человек придут утром", "Восемь тысяч человек придут утром", ""),
            ("Третьего числа мы увидимся снова", "Четвёртого числа мы увидимся снова", ""),
            ("Пригоден этот образец для эксперимента", "Непригоден этот образец для эксперимента", ""),
            ("Мы решили что готов Северный Атлас", "Мы решили что готов Северный Адрес", "Северный Атлас"),
            ("В Контуре вчера обсуждали важные правки", "В Конторе вчера обсуждали важные правки", "Контур"),
            ("Мы решили что готов «Северный Атлас»", "Мы решили что готов «Северный Адрес»", ""),
            ("We will send our report tomorrow", "We will send our reports tomorrow", ""),
            ("Мы ожидаем ровно 17 человек", "Мы ожидаем ровно 18 человек", ""),
        ] {
            XCTAssertFalse(RecognitionConsensus.hasBoundaryDisagreement(original: before, corroboration: after, vocabulary: glossary), before)
            XCTAssertNil(RecognitionConsensus.revisedBoundaryText(original: before, candidate: after, corroboration: after, vocabulary: glossary), before)
        }
    }

    func testShortTurnDoesNotRewriteQuotedOriginal() {
        XCTAssertNil(RecognitionConsensus.revisedText(original: "«Говори, Максим!»", candidate: "Говори, Максиму.",
            corroboration: "Говори, Максиму.", vocabulary: "", allowShortTurn: true))
    }

    func testShortTurnPreservesOriginalTerminalPunctuation() {
        XCTAssertEqual(RecognitionConsensus.revisedText(original: "Говорим, Макс!", candidate: "Говори, Максим.",
            corroboration: "Говори, Максим.", vocabulary: "", allowShortTurn: true), "Говори, Максим!")
    }

    func testExpandedAudioCannotAddOrRemoveWords() {
        for result in ["Говори, Максим, да.", "Говори."] {
            XCTAssertNil(RecognitionConsensus.revisedText(original: "Говорим, Максим.", candidate: result,
                corroboration: result, vocabulary: "", allowShortTurn: true, expandedAudio: true))
        }
        XCTAssertEqual(RecognitionConsensus.revisedText(original: "Говорим, Максим.", candidate: "Говори, Максим.",
            corroboration: "Говори, Максим.", vocabulary: "", allowShortTurn: true, expandedAudio: true), "Говори, Максим.")
    }

    func testExpandedAudioCannotChangeAnAffirmation() {
        XCTAssertNil(RecognitionConsensus.revisedText(original: "Говорим, Максим, да.", candidate: "Говори, Максим, ну.",
            corroboration: "Говори, Максим, ну.", vocabulary: "", allowShortTurn: true, expandedAudio: true))
    }
    func testRepairsOnlyAnAnchoredSplitAndItsSeparators() {
        let original = "Завтра обсудим AI-совые процессы с командой."
        let corroboration = "Завтра обсудим AI в свои процессы с командой."
        let candidate = "Сегодня проверим AI в свои процессы с руководителем."
        XCTAssertEqual(RecognitionConsensus.revisedText(original: original, candidate: candidate,
            corroboration: corroboration, vocabulary: "AI"), corroboration)
    }

    func testShortTurnNeedsExplicitPermissionAndAgreement() {
        let original = "Говорим, Макс."
        let candidate = "Говори, Максим."
        XCTAssertNil(RecognitionConsensus.revisedText(original: original, candidate: candidate,
            corroboration: candidate, vocabulary: ""))
        XCTAssertEqual(RecognitionConsensus.revisedText(original: original, candidate: candidate,
            corroboration: candidate, vocabulary: "", allowShortTurn: true), candidate)
        XCTAssertNil(RecognitionConsensus.revisedText(original: original, candidate: candidate,
            corroboration: "Говорим Максим.", vocabulary: "", allowShortTurn: true))
    }

    func testShortTurnKeepsAnUnchangedDictionaryNameButCannotReplaceIt() {
        let corrected = "Говори, Максим."
        XCTAssertEqual(RecognitionConsensus.revisedText(original: "Говорим, Максим.", candidate: corrected,
            corroboration: corrected, vocabulary: "Максим", allowShortTurn: true), corrected)
        XCTAssertNil(RecognitionConsensus.revisedText(original: "Говорим, Макс.", candidate: corrected,
            corroboration: corrected, vocabulary: "Макс", allowShortTurn: true))
    }

    func testLocalAgreementCanKeepOriginalGlossaryAtAnUnrelatedDisagreement() {
        let original = "Вчера мы обсуждали это с B2C, с Анжелой допустим, или с Сергеем после встречи."
        let corroboration = "Вчера мы обсудили это с BTS, с Анжелой, допустим, или с Сергеем после встречи."
        let candidate = "Вчера мы обсудили это с B2C, с Анжелой, допустим, или с Сергеем после встречи."
        XCTAssertEqual(RecognitionConsensus.revisedText(original: original, candidate: candidate,
            corroboration: corroboration, vocabulary: "Анжела, B2C"),
            "Вчера мы обсудили это с B2C, с Анжелой допустим, или с Сергеем после встречи.")
    }

    func testShortTurnCanDisregardOneAddedConjunctionBetweenPastTenseVerbs() {
        let original = "Наташке ну сказал да."
        let candidate = "Наташа кивнула и сказала да."
        let corroboration = "Наташа кивнула, сказала: «Да»."
        // Some macOS installations do not provide Russian verb lemmas.
        // The production fallback preserves the original when either is missing.
        let tagger = NLTagger(tagSchemes: [.lemma])
        tagger.string = candidate
        tagger.setLanguage(.russian, range: candidate.startIndex..<candidate.endIndex)
        let hasVerbLemmas = ["кивнула", "сказала"].allSatisfy { word in
            guard let start = candidate.range(of: word)?.lowerBound,
                  let lemma = tagger.tag(at: start, unit: .word, scheme: .lemma).0?.rawValue else { return false }
            return lemma.hasSuffix("ть")
        }
        XCTAssertEqual(RecognitionConsensus.revisedText(original: original, candidate: candidate,
            corroboration: corroboration, vocabulary: "Наташа", allowShortTurn: true),
            hasVerbLemmas ? corroboration : nil)
        for unsafe in ["Наташа кивнула или сказала да.", "Наташа кивнула и не сказала да.",
                       "Наташа кивнула и сказала нет.", "Наташа кивнула и всё сказала да."] {
            XCTAssertNil(RecognitionConsensus.revisedText(original: original, candidate: unsafe,
                corroboration: corroboration, vocabulary: "Наташа", allowShortTurn: true), unsafe)
        }
        XCTAssertNil(RecognitionConsensus.revisedText(original: "Звонили Ивану Антону.",
            candidate: "Звонили Ивану и Анне.", corroboration: "Звонили Ивану Анне.",
            vocabulary: "", allowShortTurn: true))
        XCTAssertNil(RecognitionConsensus.revisedText(original: "Там лежали зеркало бокале.",
            candidate: "Там лежат зеркала и бокала.", corroboration: "Там лежат зеркала бокала.",
            vocabulary: "", allowShortTurn: true))
    }

    func testProtectsVocabularyNumbersNegationAndEnglish() {
        for (original, revised, vocabulary) in [
            ("Потом проверили Северный Атлас перед встречей.", "Потом проверили Северный Адрес перед встречей.", "Северный Атлас"),
            ("Мы вчера собрали 24 заявки на встрече.", "Мы вчера собрали 42 заявки на встрече.", ""),
            ("Сегодня мы не приняли предложение от коллег.", "Сегодня мы приняли предложение от коллег.", ""),
            ("Завтра обсудим AI решения перед встречей.", "Завтра обсудим новые решения перед встречей.", ""),
            ("We should send the notes tomorrow.", "We should send the report tomorrow.", ""),
            ("Давай.", "Давайте.", ""),
            ("Всё хорошо.", "Завтра уволят.", ""),
        ] {
            XCTAssertNil(RecognitionConsensus.revisedText(original: original, candidate: revised, corroboration: revised,
                vocabulary: vocabulary, allowShortTurn: true), original)
        }
    }

    func testRejectsUnconfirmedOrAmbiguouslyAnchoredSpans() {
        let original = "Мы проверили старый план до запуска."
        let evidence = "Мы проверили новый план до запуска."
        for candidate in ["Мы согласовали новый план до запуска.",
                          "Мы проверили новый план, проверили старый план до запуска.",
                          "Мы проверили свежий план до запуска."] {
            XCTAssertNil(RecognitionConsensus.revisedText(original: original, candidate: candidate,
                corroboration: evidence, vocabulary: ""), candidate)
        }
    }

    func testRejectsDisagreementLargerThanTheLocalRepairWindow() {
        let original = "Мы проверили старый запасный короткий рабочий черновик перед встречей."
        let candidate = "Мы проверили новый полный детальный итоговый отчёт перед встречей."
        XCTAssertNil(RecognitionConsensus.revisedText(original: original, candidate: candidate,
            corroboration: candidate, vocabulary: ""))
    }
    func testLocalReplacementNeverUsesProtectedLiteralText() {
        let original = "Мы любим книги"
        let revised = "Мы читаем книги"
        XCTAssertEqual(RecognitionConsensus.revisedText(original: original, candidate: revised,
            corroboration: revised, vocabulary: ""), revised)
        for (source, candidate, evidence) in [
            ("«Мы любим книги»", "«Мы читаем книги»", "«Мы читаем книги»"),
            ("`Мы любим книги`", "`Мы читаем книги`", "`Мы читаем книги`"),
            ("https://пример.рф/Мы-любим-книги", "https://пример.рф/Мы-читаем-книги", "https://пример.рф/Мы-читаем-книги"),
            (original, "`Мы читаем книги`", revised),
            (original, revised, "`Мы читаем книги`")
        ] {
            XCTAssertNil(RecognitionConsensus.revisedText(original: source, candidate: candidate,
                corroboration: evidence, vocabulary: ""), source)
        }
    }

    func testIslandAnchoredPhraseRepairHandlesFiveWordAcousticallyCompatiblePhrase() {
        let original = "Сегодня мы быстро закрывали текущем проекте рабочие задачи перед релизом."
        let agreed = "Сегодня мы быстро закрыли в текущем проекте рабочие задачи перед релизом."
        XCTAssertEqual(RecognitionConsensus.revisedText(original: original, candidate: agreed,
            corroboration: agreed, vocabulary: ""), agreed)
    }

    func testResolveLocalDisagreementsFixesPrepositionCaseParticlesAndHesitationsLocally() {
        // Preposition + case government (в этом проекта -> в этом проекте) resolved locally.
        let prep = RecognitionConsensus.resolveLocalDisagreements(
            original: "Мы работаем в этом проекта уже неделю.",
            corroboration: "Мы работаем в этом проекте уже неделю.",
            vocabulary: "")
        XCTAssertEqual(prep.text, "Мы работаем в этом проекте уже неделю.")
        XCTAssertTrue(prep.fullyResolved)
        XCTAssertEqual(prep.localEdits, 1)

        // Vocalized hesitations in acoustic stream do not force Qwen.
        let filler = RecognitionConsensus.resolveLocalDisagreements(
            original: "По причине того, что мы хотим получить программу.",
            corroboration: "А-а, по причине того, что мы хотим получить программу, а-а.",
            vocabulary: "")
        XCTAssertEqual(filler.text, "По причине того, что мы хотим получить программу.")
        XCTAssertTrue(filler.fullyResolved)
        XCTAssertEqual(filler.localEdits, 0)

        // чтобы / что бы disambiguation.
        let conj = RecognitionConsensus.resolveLocalDisagreements(
            original: "Мы собрались что бы обсудить план.",
            corroboration: "Мы собрались чтобы обсудить план.",
            vocabulary: "")
        XCTAssertEqual(conj.text, "Мы собрались чтобы обсудить план.")
        XCTAssertTrue(conj.fullyResolved)

        // -ть vs -ться before direct accusative object.
        let reflexive = RecognitionConsensus.resolveLocalDisagreements(
            original: "Нужно решиться задачу до вечера.",
            corroboration: "Нужно решить задачу до вечера.",
            vocabulary: "")
        XCTAssertEqual(reflexive.text, "Нужно решить задачу до вечера.")
        XCTAssertTrue(reflexive.fullyResolved)

        // Negation, numbers, and substantive lexical differences stay unresolved (sent to Qwen).
        for protectedPair in [
            ("Мы не готовы запускать релиз.", "Мы готовы запускать релиз."),
            ("Мы ожидаем 15 заявок сегодня.", "Мы ожидаем 16 заявок сегодня.")
        ] {
            let res = RecognitionConsensus.resolveLocalDisagreements(
                original: protectedPair.0, corroboration: protectedPair.1, vocabulary: "")
            XCTAssertEqual(res.text, protectedPair.0)
            XCTAssertFalse(res.fullyResolved)
        }
    }

    func testResolveLocalDisagreementsHandlesTsaTsyaWithoutQwen() {
        let inf = RecognitionConsensus.resolveLocalDisagreements(
            original: "У нас должен получится хороший результат.",
            corroboration: "У нас должен получиться хороший результат.",
            vocabulary: "")
        XCTAssertEqual(inf.text, "У нас должен получиться хороший результат.")
        XCTAssertTrue(inf.fullyResolved)

        let infBe = RecognitionConsensus.resolveLocalDisagreements(
            original: "Сервис будет находится на новом узле.",
            corroboration: "Сервис будет находиться на новом узле.",
            vocabulary: "")
        XCTAssertEqual(infBe.text, "Сервис будет находиться на новом узле.")
        XCTAssertTrue(infBe.fullyResolved)

        let thirdPerson = RecognitionConsensus.resolveLocalDisagreements(
            original: "Сервис который находиться на новом сервере.",
            corroboration: "Сервис который находится на новом сервере.",
            vocabulary: "")
        XCTAssertEqual(thirdPerson.text, "Сервис который находится на новом сервере.")
        XCTAssertTrue(thirdPerson.fullyResolved)

        // Already-correct -тся after 3rd-person subject keeps original without Qwen.
        let alreadyCorrect = RecognitionConsensus.resolveLocalDisagreements(
            original: "Он находится на новом сервере.",
            corroboration: "Он находиться на новом сервере.",
            vocabulary: "")
        XCTAssertEqual(alreadyCorrect.text, "Он находится на новом сервере.")
        XCTAssertTrue(alreadyCorrect.fullyResolved)
        XCTAssertEqual(alreadyCorrect.localEdits, 0)

        // Comma between marker and verb blocks blind rule.
        let blockedByComma = RecognitionConsensus.resolveLocalDisagreements(
            original: "Нужно, кстати, находится рядом.",
            corroboration: "Нужно, кстати, находиться рядом.",
            vocabulary: "")
        XCTAssertEqual(blockedByComma.text, "Нужно, кстати, находится рядом.")
        XCTAssertFalse(blockedByComma.fullyResolved)
    }

    func testCrossScriptLatinSpanRepairsUnlistedITTermsAndProtectsCommonRussianWords() {
        XCTAssertEqual(
            RecognitionConsensus.revisedText(
                original: "Мы вчера добавили фалбык на случай сбоя.",
                candidate: "Мы вчера добавили fallback на случай сбоя.",
                corroboration: "мы вчера добавили фолбэк на случай сбоя",
                vocabulary: ""),
            "Мы вчера добавили fallback на случай сбоя."
        )
        XCTAssertEqual(
            RecognitionConsensus.revisedText(
                original: "Вчера вечером словили дэдлак в базе данных.",
                candidate: "Вчера вечером словили deadlock в базе данных.",
                corroboration: "вчера вечером словили дедлок в базе данных",
                vocabulary: ""),
            "Вчера вечером словили deadlock в базе данных."
        )
        XCTAssertEqual(
            RecognitionConsensus.revisedText(
                original: "После релиза проверили хелф чек для сервиса.",
                candidate: "После релиза проверили health check для сервиса.",
                corroboration: "после релиза проверили хелс чек для сервиса",
                vocabulary: ""),
            "После релиза проверили health check для сервиса."
        )

        // Common Russian words must never be overwritten with English terms.
        for (rus, eng) in [("панель", "panel"), ("пенал", "penal"), ("редис", "redis"), ("докер", "docker")] {
            XCTAssertNil(
                RecognitionConsensus.revisedText(
                    original: "Мы вчера открыли \(rus) на новом экране.",
                    candidate: "Мы вчера открыли \(eng) на новом экране.",
                    corroboration: "мы вчера открыли \(rus) на новом экране",
                    vocabulary: ""),
                "Common Russian word '\(rus)' must stay protected"
            )
        }

        // Phonetically unrelated English hallucination from Qwen must be rejected.
        XCTAssertNil(
            RecognitionConsensus.revisedText(
                original: "Мы вчера добавили фалбык на случай сбоя.",
                candidate: "Мы вчера добавили database на случай сбоя.",
                corroboration: "мы вчера добавили фолбэк на случай сбоя",
                vocabulary: "")
        )
    }

    func testResolveLocalDisagreementsHandlesExistentialNetGenitiveAndSlavicBareKWithoutBreakingDiminutives() {
        let vocab = SpokenVocabulary("KPI")
        let source = "Сделала развороты для всех, у кого есть карты KPI, у кого нет картки KPI, даты выплаты."
        let rawGiga = "А-а, сделала развороты для всех, у кого есть карты KPI, у кого нет карт KIPI, даты выплаты."
        let canonicalGiga = vocab.apply(to: rawGiga)
        let resolved = RecognitionConsensus.resolveLocalDisagreements(
            original: source, corroboration: canonicalGiga, vocabulary: "KPI")
        XCTAssertEqual(resolved.text, "Сделала развороты для всех, у кого есть карты KPI, у кого нет карт KPI, даты выплаты.")
        XCTAssertTrue(resolved.fullyResolved)
        XCTAssertEqual(resolved.localEdits, 1)

        // Reverse direction retains valid Russian form without edits.
        let retained = RecognitionConsensus.resolveLocalDisagreements(
            original: "Сделала развороты для всех, у кого есть карты KPI, у кого нет карт KPI, даты выплаты.",
            corroboration: source, vocabulary: "KPI")
        XCTAssertEqual(retained.text, "Сделала развороты для всех, у кого есть карты KPI, у кого нет карт KPI, даты выплаты.")
        XCTAssertTrue(retained.fullyResolved)
        XCTAssertEqual(retained.localEdits, 0)

        // Existential "нет" governs genitive on attested Russian noun forms (including zero-ending genitive plural).
        for (wrong, correct) in [
            ("У кого нет карта KPI, даты выплаты.", "У кого нет карт KPI, даты выплаты."),
            ("У нас пока нет задача в плане.", "У нас пока нет задачи в плане."),
            ("Пока нет новой задача в плане.", "Пока нет новой задачи в плане.")
        ] {
            let res = RecognitionConsensus.resolveLocalDisagreements(original: wrong, corroboration: correct, vocabulary: "KPI")
            XCTAssertEqual(res.text, correct, wrong)
            XCTAssertEqual(res.localEdits, 1, wrong)
        }

        // Negative controls: singular vs plural genitive ("нет карт" vs "нет карты"), comma after "нет,",
        // quoting verbs ("сказали нет проекту"), sentence-initial "Нет я ..." without existential marker,
        // multi-error non-Russian turns, and Russian diminutives ("слайдик" / "слайдика") stay untouched.
        for (orig, alt) in [
            ("У кого нет карт KPI, даты выплаты.", "У кого нет карты KPI, даты выплаты."),
            ("Нет, карты уже готовы к показу.", "Нет, карт уже готовы к показу."),
            ("Коллеги сказали нет проекту вчера.", "Коллеги сказали нет проекта вчера."),
            ("Нет я работу закончу сегодня.", "Нет я работы закончу сегодня."),
            ("Мы гатовы паказаць картки сегодня.", "Мы готовы показать карты сегодня."),
            ("Я хочу ещё один слайдик показать, коллеги.", "Я хочу ещё один слайд показать, коллеги."),
            ("У меня пока нет слайдика для показа.", "У меня пока нет слайда для показа.")
        ] {
            let res = RecognitionConsensus.resolveLocalDisagreements(original: orig, corroboration: alt, vocabulary: "KPI")
            XCTAssertEqual(res.text, orig, orig)
            XCTAssertEqual(res.localEdits, 0, orig)
        }

        let blockedBareK = RecognitionConsensus.resolveLocalDisagreements(
            original: source, corroboration: canonicalGiga, vocabulary: "KPI", allowSlavicBareK: false)
        XCTAssertEqual(blockedBareK.text, source)
        XCTAssertEqual(blockedBareK.localEdits, 0)
        XCTAssertFalse(blockedBareK.fullyResolved)
    }

    func testConsensusRepairsWordAdjacentToGlossaryInitialismAcrossHesitationAndPhoneticSpelling() {
        let original = "Сделала развороты для всех, у кого есть карты KPI, у кого нет картки KPI, даты выплаты."
        let expected = "Сделала развороты для всех, у кого есть карты KPI, у кого нет карт KPI, даты выплаты."
        let spoken = SpokenVocabulary("KPI")

        for rawCorroboration in [
            "А-а, сделала развороты для всех, у кого есть карты KPI, у кого нет карт KIPI, даты выплаты.",
            "А-а, сделала развороты для всех, у кого есть карты KII, у кого нет карт KiPI, даты выплаты.",
            "А-а, сделала развороты для всех, у кого есть карты KII, у кого нет карт KI, даты выплаты.",
            "А-а, сделала развороты для всех, у кого есть карты кипиай, у кого нет карт кипиай, даты выплаты."
        ] {
            let canonical = spoken.apply(to: rawCorroboration)
            let hypothesis = spoken.promptHypothesis(canonical)
            XCTAssertTrue(RussianRecognition.canRevise(
                original: original, corroboration: rawCorroboration, hypothesis: hypothesis,
                vocabulary: "KPI", dictionaryCorroboration: canonical), rawCorroboration)
            XCTAssertEqual(RussianRecognition.revisedText(
                original: original, candidate: expected, corroboration: rawCorroboration,
                hypothesis: hypothesis, vocabulary: "KPI", usesCyrillicHints: false,
                dictionaryCorroboration: canonical, rawCandidate: expected), expected, rawCorroboration)
        }

        // Negative controls: disagreement between Qwen and GigaAM or explicit glossary protection rejects edit.
        let disagreeingQwen = "Сделала развороты для всех, у кого есть карты KPI, у кого нет карточек KPI, даты выплаты."
        let rawGiga = "А-а, сделала развороты для всех, у кого есть карты KPI, у кого нет карт KIPI, даты выплаты."
        XCTAssertNil(RussianRecognition.revisedText(
            original: original, candidate: disagreeingQwen, corroboration: rawGiga,
            hypothesis: spoken.promptHypothesis(spoken.apply(to: rawGiga)),
            vocabulary: "KPI", usesCyrillicHints: false,
            dictionaryCorroboration: spoken.apply(to: rawGiga), rawCandidate: disagreeingQwen))
        XCTAssertNil(RussianRecognition.revisedText(
            original: original, candidate: expected, corroboration: rawGiga,
            hypothesis: expected, vocabulary: "KPI, картки", usesCyrillicHints: false,
            dictionaryCorroboration: expected, rawCandidate: expected))
    }

    func testConsensusRepairsVocabularyTermsOverNonDictionaryTokensAndGuardsNumericStandards() {
        for (original, agreed, vocabulary, expected) in [
            ("Мы открыли 2GC на новом телефоне.", "Мы открыли 2GIS на новом телефоне.", "2GIS", "Мы открыли 2GIS на новом телефоне."),
            ("Мы открыли 2GS на новом телефоне.", "Мы открыли 2GIS на новом телефоне.", "2GIS", "Мы открыли 2GIS на новом телефоне."),
            ("Мы открыли VAGIS на новом телефоне.", "Мы открыли 2GIS на новом телефоне.", "2GIS", "Мы открыли 2GIS на новом телефоне."),
            ("Мы открыли карту 2GC'а вчера.", "Мы открыли карту 2GIS'а вчера.", "2GIS", "Мы открыли карту 2GIS'а вчера."),
            ("2GC работает стабильно каждый день.", "2GIS работает стабильно каждый день.", "2GIS", "2GIS работает стабильно каждый день."),
            ("Мы работали со Сбр над проектом.", "Мы работали со Сбер над проектом.", "Сбер", "Мы работали со Сбер над проектом."),
            ("Мы подключили White Lions на новом сайте.", "Мы подключили YClients на новом сайте.", "YClients", "Мы подключили YClients на новом сайте."),
            ("Мы настроили ЦДП для аналитики.", "Мы настроили CDP для аналитики.", "CDP", "Мы настроили CDP для аналитики.")
        ] {
            XCTAssertTrue(
                RecognitionConsensus.hasRepairableDisagreement(
                    original: original, corroboration: agreed, vocabulary: vocabulary),
                original
            )
            XCTAssertEqual(
                RecognitionConsensus.revisedText(
                    original: original, candidate: agreed, corroboration: agreed, vocabulary: vocabulary),
                expected,
                original
            )
        }

        // Dictionary corroboration preserves vocabulary casing when raw GigaAM is lowercase.
        XCTAssertEqual(
            RecognitionConsensus.revisedText(
                original: "Мы работали со Сбр над проектом.",
                candidate: "Мы работали со Сбер над проектом.",
                corroboration: "мы работали со сбер над проектом",
                vocabulary: "Сбер",
                dictionaryCorroboration: "мы работали со Сбер над проектом"),
            "Мы работали со Сбер над проектом."
        )

        // Negative controls: wireless standards, other numerals, literals, explicit terms, and common Russian words stay untouched.
        for (original, agreed, vocabulary) in [
            ("Мы открыли 2G на новом телефоне.", "Мы открыли 2GIS на новом телефоне.", "2GIS"),
            ("Мы открыли 2Gе на новом телефоне.", "Мы открыли 2ГИС на новом телефоне.", "2ГИС"),
            ("Мы открыли 5G на новом телефоне.", "Мы открыли 2GIS на новом телефоне.", "2GIS"),
            ("Мы открыли 3ГИС на новом телефоне.", "Мы открыли 2ГИС на новом телефоне.", "2ГИС"),
            ("Мы открыли «2GC» на новом телефоне.", "Мы открыли «2GIS» на новом телефоне.", "2GIS"),
            ("Мы открыли 2GC на новом телефоне.", "Мы открыли 2GIS на новом телефоне.", "2GIS, 2GC"),
            ("Мы открыли панель на новом экране.", "Мы открыли PNL на новом экране.", "PNL")
        ] {
            XCTAssertNil(
                RecognitionConsensus.revisedText(
                    original: original, candidate: agreed, corroboration: agreed, vocabulary: vocabulary),
                original
            )
        }
    }

    func testResolveLocalDisagreementsRepairsOOVGarblesSplitFusedWordsAndCompoundCities() {
        let oovWord = RecognitionConsensus.resolveLocalDisagreements(
            original: "Коллеги сагласовали новый график встречи.",
            corroboration: "коллеги согласовали новый график встречи",
            vocabulary: "")
        XCTAssertEqual(oovWord.text, "Коллеги согласовали новый график встречи.")
        XCTAssertTrue(oovWord.fullyResolved)
        XCTAssertEqual(oovWord.localEdits, 1)

        let oovCity = RecognitionConsensus.resolveLocalDisagreements(
            original: "Мы вчера приехали в навасибирск утром.",
            corroboration: "мы вчера приехали в новосибирск утром",
            vocabulary: "")
        XCTAssertEqual(oovCity.text, "Мы вчера приехали в Новосибирск утром.")
        XCTAssertTrue(oovCity.fullyResolved)
        XCTAssertEqual(oovCity.localEdits, 1)

        for (original, corroboration, expected) in [
            ("Мы поехали в Улануде на неделю.", "мы поехали в улан-удэ на неделю", "Мы поехали в Улан-Удэ на неделю."),
            ("Мы поехали в Улан уде на неделю.", "мы поехали в улан-удэ на неделю", "Мы поехали в Улан-Удэ на неделю."),
            ("Мы поехали в Ростов на дону вчера.", "мы поехали в ростов-на-дону вчера", "Мы поехали в Ростов-на-Дону вчера."),
            ("Мы поехали в Санкт Петербург вчера.", "мы поехали в санкт-петербург вчера", "Мы поехали в Санкт-Петербург вчера."),
            ("Мы поехали в ново сибирск вчера.", "мы поехали в новосибирск вчера", "Мы поехали в Новосибирск вчера."),
            ("Мы решили как нибудь встретиться.", "мы решили как-нибудь встретиться", "Мы решили как-нибудь встретиться."),
            ("Это произошло из за ошибки.", "это произошло из-за ошибки", "Это произошло из-за ошибки."),
            ("Мы всё таки успели на встречу.", "мы всё-таки успели на встречу", "Мы всё-таки успели на встречу.")
        ] {
            let res = RecognitionConsensus.resolveLocalDisagreements(
                original: original, corroboration: corroboration, vocabulary: "")
            XCTAssertEqual(res.text, expected, original)
            XCTAssertTrue(res.fullyResolved, original)
            XCTAssertEqual(res.localEdits, 1, original)
        }

        // Negative controls: garbled user glossary terms, valid separate phrases ("в начале"), literals, and non-Russian context stay intact.
        for (original, corroboration, vocabulary) in [
            ("Мы вчера видели Моптех на стенде.", "мы вчера видели мостик на стенде", "Маптех"),
            ("Мы пришли в начале встречи.", "мы пришли вначале встречи", ""),
            ("Мы вчера приехали в «навасибирск» утром.", "мы вчера приехали в новосибирск утром", ""),
            ("Мы гатовы паказаць картки сегодня.", "мы готовы показать карты сегодня", "")
        ] {
            let res = RecognitionConsensus.resolveLocalDisagreements(
                original: original, corroboration: corroboration, vocabulary: vocabulary)
            XCTAssertEqual(res.text, original, original)
            XCTAssertEqual(res.localEdits, 0, original)
        }
    }

    func testEdgeOOVRepairAndIslandRepairWithCities() {
        for (original, agreed, expected) in [
            ("Навасибирске встреча прошла отлично вчера.", "Новосибирске встреча прошла отлично вчера.", "Новосибирске встреча прошла отлично вчера."),
            ("Коллеги вчера уехали в Навасибирск", "Коллеги вчера уехали в Новосибирск", "Коллеги вчера уехали в Новосибирск"),
            ("Сегодня утром команда быстро обсудила планы в Навасибирске перед большим запуском.",
             "Сегодня утром команда быстро обсудила планы в Новосибирске перед большим запуском.",
             "Сегодня утром команда быстро обсудила планы в Новосибирске перед большим запуском.")
        ] {
            XCTAssertTrue(
                RecognitionConsensus.hasRepairableDisagreement(original: original, corroboration: agreed, vocabulary: ""),
                original
            )
            XCTAssertEqual(
                RecognitionConsensus.revisedText(original: original, candidate: agreed, corroboration: agreed, vocabulary: ""),
                expected,
                original
            )
        }

        // Island-anchored multi-word repair with a Russian city.
        let islandOriginal = "Сегодня утром мы быстро обсудили по навасибирске наш проект перед большим запуском."
        let islandAgreed = "Сегодня утром мы обсуждали в Новосибирске новый проект перед большим запуском."
        XCTAssertTrue(RecognitionConsensus.hasRepairableDisagreement(
            original: islandOriginal, corroboration: islandAgreed, vocabulary: ""))
        XCTAssertEqual(RecognitionConsensus.revisedText(
            original: islandOriginal, candidate: islandAgreed, corroboration: islandAgreed, vocabulary: ""), islandAgreed)

        // Negative controls: ordinary words at edges, negations, and literals remain untouched.
        for (original, agreed) in [
            ("Вчера встреча прошла отлично.", "Сегодня встреча прошла отлично."),
            ("Не приехали в город вчера.", "Приехали в город вчера."),
            ("«Навасибирске» встреча прошла отлично.", "Новосибирске встреча прошла отлично.")
        ] {
            XCTAssertNil(
                RecognitionConsensus.revisedText(original: original, candidate: agreed, corroboration: agreed, vocabulary: ""),
                original
            )
        }
    }

    func testLexiconCorroboratedRevisionRepairsOOVWhenBothPrimaryDecodersGarbled() {
        let original = "Утром мы приехали в Навасибирск на конференцию."
        let giga = "утром мы приехали в навасибирск на конференцию"
        let qwen = "Вечером они приехали в Новосибирск на встречу."
        XCTAssertEqual(
            RecognitionConsensus.revisedText(original: original, candidate: qwen, corroboration: giga, vocabulary: ""),
            "Утром мы приехали в Новосибирск на конференцию."
        )

        let ulanOriginal = "Мы вчера приехали в Улануде на встречу."
        let ulanGiga = "мы вчера приехали в улануде на встречу"
        let ulanQwen = "Мы вчера приехали в Улан-Удэ на встречу."
        XCTAssertEqual(
            RecognitionConsensus.revisedText(original: ulanOriginal, candidate: ulanQwen, corroboration: ulanGiga, vocabulary: ""),
            ulanQwen
        )

        // Negative controls: contradicting GigaAM city, unrelated Qwen word, non-OOV diff, or custom vocabulary term.
        XCTAssertNil(RecognitionConsensus.revisedText(
            original: original, candidate: qwen,
            corroboration: "утром мы приехали в казан на конференцию", vocabulary: ""))
        XCTAssertNil(RecognitionConsensus.revisedText(
            original: "Мы вчера добавили фалбык на случай сбоя.",
            candidate: "Мы вчера добавили факел на случай сбоя.",
            corroboration: "мы вчера добавили фалбык на случай сбоя", vocabulary: ""))
        XCTAssertNil(RecognitionConsensus.revisedText(
            original: "Мы проверили старый план до запуска.",
            candidate: "Мы согласовали новый план до запуска.",
            corroboration: "мы проверили старый план до запуска", vocabulary: ""))
        XCTAssertNil(RecognitionConsensus.revisedText(
            original: "Мы вчера видели Моптех на стенде.",
            candidate: "Мы вчера видели мостик на стенде.",
            corroboration: "мы вчера видели моптех на стенде", vocabulary: "Маптех"))
    }

    func testResolveLocalDisagreementsPreservesAndRestoresYoAcrossCaseCBranches() {
        // prefersGovernedForm: "по отчётом" + "по отчетам" -> "по отчётам"
        let governedPrep = RecognitionConsensus.resolveLocalDisagreements(
            original: "Мы сверили данные по отчётом за квартал.",
            corroboration: "мы сверили данные по отчетам за квартал",
            vocabulary: "")
        XCTAssertEqual(governedPrep.text, "Мы сверили данные по отчётам за квартал.")
        XCTAssertTrue(governedPrep.fullyResolved)
        XCTAssertEqual(governedPrep.localEdits, 1)

        // governedCase: "для лёгкому" + "для легкого" -> "для лёгкого"
        let governedGen = RecognitionConsensus.resolveLocalDisagreements(
            original: "Мы нашли решение для лёгкому сценария.",
            corroboration: "мы нашли решение для легкого сценария",
            vocabulary: "")
        XCTAssertEqual(governedGen.text, "Мы нашли решение для лёгкого сценария.")
        XCTAssertTrue(governedGen.fullyResolved)
        XCTAssertEqual(governedGen.localEdits, 1)

        // governedExistentialNet: "здесь нет отчётом" + "здесь нет отчета" -> "здесь нет отчёта"
        let existentialNet = RecognitionConsensus.resolveLocalDisagreements(
            original: "Здесь нет отчётом по проекту.",
            corroboration: "здесь нет отчета по проекту",
            vocabulary: "")
        XCTAssertEqual(existentialNet.text, "Здесь нет отчёта по проекту.")
        XCTAssertTrue(existentialNet.fullyResolved)
        XCTAssertEqual(existentialNet.localEdits, 1)

        // oldValid != newValid: "берёться" + "берется" -> "берётся", and "отчёть" + "отчет" -> "отчёт"
        let reflexiveYo = RecognitionConsensus.resolveLocalDisagreements(
            original: "Он берёться за сложный проект.",
            corroboration: "он берется за сложный проект",
            vocabulary: "")
        XCTAssertEqual(reflexiveYo.text, "Он берётся за сложный проект.")
        XCTAssertTrue(reflexiveYo.fullyResolved)
        XCTAssertEqual(reflexiveYo.localEdits, 1)

        let typoYo = RecognitionConsensus.resolveLocalDisagreements(
            original: "Мы проверили наш отчёть сегодня.",
            corroboration: "мы проверили наш отчет сегодня",
            vocabulary: "")
        XCTAssertEqual(typoYo.text, "Мы проверили наш отчёт сегодня.")
        XCTAssertTrue(typoYo.fullyResolved)
        XCTAssertEqual(typoYo.localEdits, 1)

        // -ть vs -ться: "подчёркиваться задачу" + "подчеркивать задачу" -> "подчёркивать задачу"
        let infYo = RecognitionConsensus.resolveLocalDisagreements(
            original: "Нужно подчёркиваться задачу перед встречей.",
            corroboration: "нужно подчеркивать задачу перед встречей",
            vocabulary: "")
        XCTAssertEqual(infYo.text, "Нужно подчёркивать задачу перед встречей.")
        XCTAssertTrue(infYo.fullyResolved)
        XCTAssertEqual(infYo.localEdits, 1)

        // Negative control: when replacement cannot validly restore lost ё, do not drop ё blindly.
        let rejected = RecognitionConsensus.resolveLocalDisagreements(
            original: "Для своё проекта нужно время.",
            corroboration: "для своего проекта нужно время",
            vocabulary: "")
        XCTAssertEqual(rejected.text, "Для своё проекта нужно время.")
        XCTAssertFalse(rejected.fullyResolved)
        XCTAssertEqual(rejected.localEdits, 0)
    }

    func testBoundedLocalRevisionAndIslandRepairPreserveAndRestoreYo() {
        // boundedLocalRevision: matching word ("берёт" vs "берет") inside a multi-word span keeps ё,
        // and Qwen's ё ("пошёл") is kept when GigaAM outputs "пошел".
        let original = "Сегодня он ушёл и берёт всё новое."
        let giga = "сегодня он пошел и берет это новое"
        let qwen = "Сегодня он пошёл и берёт это новое."
        XCTAssertEqual(
            RecognitionConsensus.revisedText(original: original, candidate: qwen, corroboration: giga, vocabulary: ""),
            "Сегодня он пошёл и берёт это новое."
        )
        XCTAssertEqual(
            RecognitionConsensus.revisedText(original: original, candidate: giga, corroboration: giga, vocabulary: ""),
            "Сегодня он пошел и берёт это новое."
        )

        // boundedLocalRevision: inflected word with ё in stem ("отчётом" -> "отчетам") restores ё.
        XCTAssertEqual(
            RecognitionConsensus.revisedText(
                original: "Сегодня мы проверили по отчётом все задачи.",
                candidate: "Сегодня мы проверили по отчетам все задачи.",
                corroboration: "сегодня мы проверили по отчетам все задачи",
                vocabulary: ""),
            "Сегодня мы проверили по отчётам все задачи."
        )

        // islandAnchoredPhraseRepair: >4-word span restores ё from source stem ("отчётом" -> "отчётам").
        let islandOriginal = "Сегодня мы быстро проверили новую таблицу по отчётом перед большим релизом."
        let islandGiga = "сегодня мы быстро проверили все новые таблицы по новым отчетам перед большим релизом"
        let islandQwen = "Сегодня мы быстро проверили все новые таблицы по новым отчетам перед большим релизом."
        XCTAssertEqual(
            RecognitionConsensus.revisedText(
                original: islandOriginal, candidate: islandQwen, corroboration: islandGiga, vocabulary: ""),
            "Сегодня мы быстро проверили все новые таблицы по новым отчётам перед большим релизом."
        )
    }

    func testResolveLocalDisagreementsResolvesIntroEdgeFillersAndEquivalentNumbersLocally() {
        let fillers = RecognitionConsensus.resolveLocalDisagreements(
            original: "Ну, мы обсудим этот сервис, угу.",
            corroboration: "а мы обсудим этот сервис вот",
            vocabulary: ""
        )
        XCTAssertEqual(fillers.text, "Ну, мы обсудим этот сервис, угу.")
        XCTAssertTrue(fillers.fullyResolved)

        let numbers = RecognitionConsensus.resolveLocalDisagreements(
            original: "Мы получили 2 отчёта и 75% прибыли.",
            corroboration: "ну мы получили два отчета и семьдесят пять процентов прибыли эм",
            vocabulary: ""
        )
        XCTAssertEqual(numbers.text, "Мы получили 2 отчёта и 75% прибыли.")
        XCTAssertTrue(numbers.fullyResolved)

        // Отрицательные контроли: отрицание, потеря знака %, разные числа, имена, термины и внутрифразовый союз «а».
        for unresolved in [
            ("Мы не проверили 2 отчёта.", "Мы проверили два отчёта."),
            ("Мы набрали 75% роста.", "Мы набрали семьдесят пять роста."),
            ("Мы получили 2 отчёта.", "Мы получили три отчёта."),
            ("Встретимся с Иваном завтра.", "Встретимся с Дмитрием завтра."),
            ("Мы пойдём, а вы останетесь.", "Мы пойдём вы останетесь.")
        ] {
            let res = RecognitionConsensus.resolveLocalDisagreements(
                original: unresolved.0,
                corroboration: unresolved.1,
                vocabulary: "Иван, Дмитрий"
            )
            XCTAssertFalse(res.fullyResolved, unresolved.0)
        }
    }

    func testHasAgreedAfterNormalizationAllowsCyrillicExactTermsWhileBlockingNearMisses() {
        let vocab = SpokenVocabulary("Бронегис, Геопэй, Retail Rocket, Анжела")
        let splitExactText = "На следующей встрече обсудим Бронегис и Анжелу."
        let splitExactGiga = "на следующей встрече обсудим бронеги с и анжелу"
        let splitCanonical = vocab.apply(to: splitExactGiga)
        let splitAssessment = vocab.promptAssessment(canonical: splitCanonical)
        let splitLocal = RecognitionConsensus.resolveLocalDisagreements(
            original: splitExactText, corroboration: splitCanonical, vocabulary: "Бронегис, Геопэй, Retail Rocket, Анжела")
        XCTAssertTrue(
            RecognitionConsensus.hasAgreedAfterNormalization(
                text: splitExactText,
                canonical: splitCanonical,
                hypothesis: splitAssessment.text,
                rawHypothesis: splitExactGiga,
                usesCyrillicHints: !splitAssessment.cyrillicSites.isEmpty,
                localResolution: splitLocal,
                spokenVocabulary: vocab
            )
        )

        let exactText = "На следующей встрече обсудим Бронегис с Анжелой."
        let exactGiga = "на следующей встрече обсудим бронегис санжилой"
        let exactCanonical = vocab.apply(to: exactGiga)
        let exactAssessment = vocab.promptAssessment(canonical: exactCanonical)
        XCTAssertFalse(exactAssessment.cyrillicSites.isEmpty)
        let exactLocal = RecognitionConsensus.resolveLocalDisagreements(
            original: exactText, corroboration: exactCanonical, vocabulary: "Бронегис, Геопэй, Retail Rocket, Анжела")
        XCTAssertTrue(
            RecognitionConsensus.hasAgreedAfterNormalization(
                text: exactText,
                canonical: exactCanonical,
                hypothesis: exactAssessment.text,
                rawHypothesis: exactGiga,
                usesCyrillicHints: !exactAssessment.cyrillicSites.isEmpty,
                localResolution: exactLocal,
                spokenVocabulary: vocab
            )
        )

        // Словарные near-miss у обеих моделей НЕ должны пропускать Qwen.
        for nearMiss in [
            ("Обсудим геопий в четверг.", "обсудим геопий в четверг"),
            ("Подключили ритейло руки вчера.", "подключили ритейло руки вчера"),
            ("Встретимся бронигис завтра.", "встретимся бронигис завтра"),
            ("Встретимся санжилой завтра.", "встретимся санжилой завтра")
        ] {
            let canonical = vocab.apply(to: nearMiss.1)
            let assessment = vocab.promptAssessment(canonical: canonical)
            let local = RecognitionConsensus.resolveLocalDisagreements(
                original: nearMiss.0, corroboration: canonical, vocabulary: "Бронегис, Геопэй, Retail Rocket, Анжела")
            XCTAssertFalse(
                RecognitionConsensus.hasAgreedAfterNormalization(
                    text: nearMiss.0,
                    canonical: canonical,
                    hypothesis: assessment.text,
                    rawHypothesis: nearMiss.1,
                    usesCyrillicHints: !assessment.cyrillicSites.isEmpty,
                    localResolution: local,
                    spokenVocabulary: vocab
                ),
                nearMiss.0
            )
        }
    }

    func testBoundedLocalRevisionRejectsOOVCommaMergesAndDistantCropHallucinationsWhileKeepingVocabRepairs() {
        // 1. Обычное русское слово -> OOV-искажение ("близлежащих" -> "бездлежащих") на кропе запрещено.
        XCTAssertNil(
            RecognitionConsensus.revisedText(
                original: "Мы работаем в близлежащих странах уже давно.",
                candidate: "Мы работаем в бездлежащих странах уже давно.",
                corroboration: "мы работаем в бездлежащих странах уже давно",
                vocabulary: "",
                isShortCrop: true
            )
        )

        // 2. Склейка через запятую в OOV ("кстати, скан" -> "стискан") на кропе запрещена.
        XCTAssertNil(
            RecognitionConsensus.revisedText(
                original: "У нас, кстати, скан уже готов.",
                candidate: "У нас стискан уже готов.",
                corroboration: "у нас стискан уже готов",
                vocabulary: "",
                isShortCrop: true
            )
        )

        // 3. Фонетически далёкая многословная фраза ("логистики" -> "фанатики будущего") на кропе запрещена.
        XCTAssertNil(
            RecognitionConsensus.revisedText(
                original: "У нас с логистики мониторинг настроен вчера.",
                candidate: "У нас с фанатики будущего мониторинг настроен вчера.",
                corroboration: "у нас с фанатики будущего мониторинг настроен вчера",
                vocabulary: "",
                isShortCrop: true
            )
        )

        // 4. Фонетически далёкая разноразмерная замена ("у тебя" -> "здесь") на кропе запрещена.
        XCTAssertNil(
            RecognitionConsensus.revisedText(
                original: "А у тебя сегодня день рождения или завтра?",
                candidate: "А здесь сегодня день рождения или завтра?",
                corroboration: "а здесь сегодня день рождения или завтра",
                vocabulary: "",
                isShortCrop: true
            )
        )

        // Словарные улучшения сохраняются (Бронегис и Геопэй, Mindbox, SberAds, обеления).
        let vocab = "Бронегис, Геопэй, Mindbox, SberAds, обеления"
        XCTAssertEqual(
            RussianRecognition.revisedText(
                original: "Вчера подключили Бронигис и Геопей на стенде.",
                candidate: "Вчера подключили Бронегис и Геопэй на стенде.",
                corroboration: "вчера подключили бронегис и геопэй на стенде",
                hypothesis: "вчера подключили Бронегис и Геопэй на стенде",
                vocabulary: vocab,
                usesCyrillicHints: true
            ),
            "Вчера подключили Бронегис и Геопэй на стенде."
        )
        XCTAssertEqual(
            RussianRecognition.revisedText(
                original: "Коллеги настроили майбокс и сберэдс перед запуском.",
                candidate: "Коллеги настроили Mindbox и SberAds перед запуском.",
                corroboration: "коллеги настроили майндбокс и сбер эдс перед запуском",
                hypothesis: "коллеги настроили Mindbox и SberAds перед запуском",
                vocabulary: vocab,
                usesCyrillicHints: false
            ),
            "Коллеги настроили Mindbox и SberAds перед запуском."
        )
        XCTAssertEqual(
            RussianRecognition.revisedText(
                original: "После абелиния списка стало намного чище.",
                candidate: "После обеления списка стало намного чище.",
                corroboration: "после обеления списка стало намного чище",
                hypothesis: "после обеления списка стало намного чище",
                vocabulary: vocab,
                usesCyrillicHints: true
            ),
            "После обеления списка стало намного чище."
        )
    }

    func testFullSegmentConsensusResolvesSixLexicalRegressionsAndCropAllowsAcronymsAndColloquialForms() {
        let fullSegmentCases: [(original: String, revised: String, heard: String)] = [
            ("А там на индейце по сделке.", "А там НДС по сделке.", "а там ндс по сделке"),
            ("Много хотя бы клиентов пришло сегодня.", "Много хотелок клиентов пришло сегодня.", "много хотелок клиентов пришло сегодня"),
            ("У нас с фанатики будущего мониторинг настроен.", "У нас с логистики мониторинг настроен.", "у нас с логистики мониторинг настроен"),
            ("А что здесь сегодня день рождения?", "А что у тебя сегодня день рождения?", "а что у тебя сегодня день рождения"),
            ("У нас стискан уже готов давно.", "У нас, кстати, скан уже готов давно.", "у нас кстати скан уже готов давно"),
            ("Это их задача по проекту сейчас.", "Это и в задачи по проекту сейчас.", "это и в задачи по проекту сейчас")
        ]
        for entry in fullSegmentCases {
            XCTAssertTrue(
                RussianRecognition.canRevise(
                    original: entry.original,
                    corroboration: entry.heard,
                    hypothesis: entry.heard,
                    vocabulary: ""
                ),
                entry.original
            )
            XCTAssertEqual(
                RussianRecognition.revisedText(
                    original: entry.original,
                    candidate: entry.revised,
                    corroboration: entry.heard,
                    hypothesis: entry.heard,
                    vocabulary: "",
                    usesCyrillicHints: false
                ),
                entry.revised,
                entry.original
            )
        }

        // На кропе разрешены русские аббревиатуры (НДС, ФНС, РФ, ФЗ) и разговорные формы (хотелок, хотелки).
        XCTAssertEqual(
            RussianRecognition.revisedText(
                original: "А там на индейце по сделке.",
                candidate: "А там НДС по сделке.",
                corroboration: "а там ндс по сделке",
                hypothesis: "а там ндс по сделке",
                vocabulary: "",
                usesCyrillicHints: false,
                isShortCrop: true
            ),
            "А там НДС по сделке."
        )
        XCTAssertEqual(
            RussianRecognition.revisedText(
                original: "Документы отправили в фон с проверкой.",
                candidate: "Документы отправили в ФНС с проверкой.",
                corroboration: "документы отправили в фнс с проверкой",
                hypothesis: "документы отправили в фнс с проверкой",
                vocabulary: "",
                usesCyrillicHints: false,
                isShortCrop: true
            ),
            "Документы отправили в ФНС с проверкой."
        )
        XCTAssertEqual(
            RussianRecognition.revisedText(
                original: "Много хотя бы клиентов пришло сегодня.",
                candidate: "Много хотелок клиентов пришло сегодня.",
                corroboration: "много хотелок клиентов пришло сегодня",
                hypothesis: "много хотелок клиентов пришло сегодня",
                vocabulary: "",
                usesCyrillicHints: false,
                isShortCrop: true
            ),
            "Много хотелок клиентов пришло сегодня."
        )
        XCTAssertEqual(
            RussianRecognition.revisedText(
                original: "Список всех ходили клиентов собрали.",
                candidate: "Список всех хотелки клиентов собрали.",
                corroboration: "список всех хотелки клиентов собрали",
                hypothesis: "список всех хотелки клиентов собрали",
                vocabulary: "",
                usesCyrillicHints: false,
                isShortCrop: true
            ),
            "Список всех хотелки клиентов собрали."
        )

        // Проверка подтверждения кропа относительно cropSourceText.
        XCTAssertTrue(FirstPassCrop.cropConfirmsSource(
            cropOutput: "у нас, кстати, скан уже.",
            sourceText: "у нас кстати скан уже"
        ))
        XCTAssertFalse(FirstPassCrop.cropConfirmsSource(
            cropOutput: "у нас, кстати, скан уже",
            sourceText: "у нас стискан уже"
        ))
        XCTAssertFalse(FirstPassCrop.cropConfirmsSource(
            cropOutput: "что у тебя сегодня день",
            sourceText: "что здесь сегодня день"
        ))
        XCTAssertFalse(FirstPassCrop.cropConfirmsSource(
            cropOutput: "и в задачи по проекту",
            sourceText: "их задача по проекту"
        ))
    }

    func testCollapsingConfirmedPhraseLoopHandlesVerifiedAndAcousticOnlyAndProtectsShortRepeats() {
        let looped = "...Юрий я на радостях позвонил в пятницу ещё. Легке Прайс у на радостях позвонил в пятницу ещё."
        let acoustic = "юрий я на радостях позвонил в пятницу еще"
        let verified = "Юрий, я на радостях позвонил в пятницу ещё."
        let expected = "...Юрий я на радостях позвонил в пятницу ещё."

        XCTAssertEqual(
            RecognitionConsensus.collapsingConfirmedPhraseLoop(
                original: looped,
                acoustic: acoustic,
                verified: verified,
                vocabulary: ""
            ),
            expected
        )
        XCTAssertEqual(
            RecognitionConsensus.collapsingConfirmedPhraseLoop(
                original: looped,
                acoustic: acoustic,
                verified: nil,
                vocabulary: ""
            ),
            expected
        )

        // Interior loop with trailing context and <= 3 bridge words.
        let interior = "Мы вчера на радостях позвонили в пятницу утром, Легке Прайс на радостях позвонили в пятницу утром и обсудили итоги."
        let interiorClean = "Мы вчера на радостях позвонили в пятницу утром и обсудили итоги."
        XCTAssertEqual(
            RecognitionConsensus.collapsingConfirmedPhraseLoop(
                original: interior,
                acoustic: "мы вчера на радостях позвонили в пятницу утром и обсудили итоги",
                verified: nil,
                vocabulary: ""
            ),
            interiorClean
        )

        // Unverified fallback rejects > 3 bridge words.
        let wideBridge = "Мы вчера на радостях позвонили в пятницу утром. А тут еще какие лишние слова на радостях позвонили в пятницу утром."
        XCTAssertNil(
            RecognitionConsensus.collapsingConfirmedPhraseLoop(
                original: wideBridge,
                acoustic: "мы вчера на радостях позвонили в пятницу утром",
                verified: nil,
                vocabulary: ""
            )
        )

        // Spoken repetition present twice in acoustic must NEVER collapse.
        XCTAssertNil(
            RecognitionConsensus.collapsingConfirmedPhraseLoop(
                original: "Мы будем проверять это сегодня и мы будем проверять это сегодня.",
                acoustic: "мы будем проверять это сегодня и мы будем проверять это сегодня",
                verified: "Мы будем проверять это сегодня и мы будем проверять это сегодня.",
                vocabulary: ""
            )
        )

        // Short 1-2 word repeats must NEVER collapse.
        for shortRepeat in [
            "Мы передали данные данные в систему сразу.",
            "Это было очень-очень важно для нас.",
            "Да, да, мы всё проверили вчера.",
            "Да, да, да, да, мы всё проверили вчера."
        ] {
            XCTAssertNil(
                RecognitionConsensus.collapsingConfirmedPhraseLoop(
                    original: shortRepeat,
                    acoustic: "мы проверили",
                    verified: nil,
                    vocabulary: ""
                ),
                shortRepeat
            )
        }
    }

    func testFirstPassCropMergesFourCloseIslandsWithinBudget() throws {
        // 22-second clip with 4 disagreement islands separated by short 2-word bridges (> 2.0s each).
        let origWords = [
            "Сегодня", "утром", "команда", "старый", "собрала", "все",
            "отчёты", "крупный", "клиентов", "перед", "важной", "встречей",
            "и", "далее", "подробно", "быстрый", "сверила", "главные",
            "метрики", "плохой", "релизом", "для", "команды", "аналитики"
        ]
        let audWords = [
            "сегодня", "утром", "команда", "новый", "собрала", "все",
            "отчеты", "крупных", "клиентов", "перед", "важной", "встречей",
            "и", "далее", "подробно", "быстро", "сверила", "главные",
            "метрики", "плохим", "релизом", "для", "команды", "аналитики"
        ]
        // Place each word at 0.68s stride in a 25s clip:
        // Island 0 (idx 3) and Island 1 (idx 7) -> 3-word bridge (~2.52s > 2.0s)
        // Island 2 (idx 15) and Island 3 (idx 19) -> 3-word bridge (~2.52s > 2.0s)
        // Merging both pairs yields 2 windows (~7.75s + ~8.10s <= 16.25s = 65% of 25s, each <= 8.5s).
        let timed: [RecognitionTimedWord] = audWords.enumerated().map { idx, w in
            let s = Double(idx) * 0.68 + 0.2
            return RecognitionTimedWord(text: w, start: s, end: s + 0.20)
        }
        let acoustic = RecognitionAcousticResult(text: audWords.joined(separator: " "), words: timed)
        let windows = try XCTUnwrap(
            FirstPassCrop.plan(original: origWords.joined(separator: " "), canonicalAcoustic: acoustic, duration: 25.0)
        )
        XCTAssertTrue((1...3).contains(windows.count))
        let total = windows.reduce(0.0) { $0 + ($1.audioRange.upperBound - $1.audioRange.lowerBound) }
        XCTAssertLessThanOrEqual(total, 25.0 * 0.65 + 1e-6)
        for window in windows {
            XCTAssertLessThanOrEqual(window.audioRange.upperBound - window.audioRange.lowerBound, 8.5 + 1e-6)
        }

        // Negative control: 4 widely separated islands (6+ anchor words and > 2.0s apart) still return nil.
        let wideOrig = [
            "Первый", "остров", "ошибка1", "слово", "два", "три", "четыре", "пять", "шесть",
            "второй", "ошибка2", "семь", "восемь", "девять", "десять", "одиннадцать", "двенадцать",
            "третий", "ошибка3", "тринадцать", "четырнадцать", "пятнадцать", "шестнадцать", "семнадцать", "восемнадцать",
            "четвёртый", "ошибка4", "конец", "встречи", "сегодня"
        ]
        let wideAud = [
            "первый", "остров", "верно1", "слово", "два", "три", "четыре", "пять", "шесть",
            "второй", "верно2", "семь", "восемь", "девять", "десять", "одиннадцать", "двенадцать",
            "третий", "верно3", "тринадцать", "четырнадцать", "пятнадцать", "шестнадцать", "семнадцать", "восемнадцать",
            "четвертый", "верно4", "конец", "встречи", "сегодня"
        ]
        let wideTimed = wideAud.enumerated().map { idx, w in
            let s = Double(idx) * 0.8 + 0.1
            return RecognitionTimedWord(text: w, start: s, end: s + 0.4)
        }
        XCTAssertNil(
            FirstPassCrop.plan(
                original: wideOrig.joined(separator: " "),
                canonicalAcoustic: RecognitionAcousticResult(text: wideAud.joined(separator: " "), words: wideTimed),
                duration: 25.0
            )
        )
    }

}
