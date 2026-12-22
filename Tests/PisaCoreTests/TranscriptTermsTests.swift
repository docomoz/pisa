import XCTest
@testable import PisaCore

final class TranscriptTermsTests: XCTestCase {
    func testCandidateLabelsUseObservedSpellingsIncludingSpokenAliases() throws {
        let segments = [segment("Проверили би ту би и нашли резюме на хедхантере. Зашли в ЛПРов.")]
        let candidates = TranscriptTerms.candidates(in: segments, vocabulary: "")
        XCTAssertEqual(Set(candidates.map(\.text)), ["B2B", "HeadHunter", "ЛПР"])
        XCTAssertEqual(Set(candidates.map(\.observedLabel)), ["би ту би", "хедхантере", "ЛПРов"])
        for candidate in candidates {
            XCTAssertTrue(candidate.occurrences.contains { $0.text == candidate.observedLabel })
        }
    }

    func testAddingToDictionaryPrunesTheExistingListWithoutReranking() throws {
        let segments = [segment("Сравнили B2B, би ту би и MapKit. Проверили Куделька и Кудельку.")]
        let candidates = TranscriptTerms.candidates(in: segments, vocabulary: "")
        let aliases = TranscriptTerms.retainingCandidates(candidates, afterAdding: "Битуби")
        XCTAssertEqual(aliases.map(\.id), candidates.map(\.id))
        let business = try XCTUnwrap(aliases.first { $0.text == "B2B" })
        XCTAssertEqual(business.occurrences.map(\.text), ["B2B"])
        let retained = TranscriptTerms.retainingCandidates(aliases, afterAdding: "B2B")
        XCTAssertEqual(retained.map(\.id), candidates.filter { $0.text != "B2B" }.map(\.id))
        XCTAssertEqual(TranscriptTerms.retainingCandidates(retained, afterAdding: "AbsentName").map(\.id), retained.map(\.id))
    }

    func testAddingAPhraseProtectsOnlyItsActualOccurrences() throws {
        let segments = [segment("Проверили внутренний апи, сравнили апи и MapKit.")]
        let candidates = TranscriptTerms.candidates(in: segments, vocabulary: "")
        let original = try XCTUnwrap(candidates.first { $0.text == "API" })
        XCTAssertEqual(original.occurrences.count, 2)
        let retained = TranscriptTerms.retainingCandidates(candidates, afterAdding: "внутренний апи")
        let kept = try XCTUnwrap(retained.first { $0.text == "API" })
        XCTAssertEqual(kept.occurrences.map(\.id), original.occurrences.suffix(1).map(\.id))
        XCTAssertEqual(retained.map(\.id), candidates.map(\.id))
    }

    func testCandidateInsideANewQuotationIsRemovedAfterAReplacement() throws {
        let segments = [segment("Обсудили «MapKit и API, затем ушли.")]
        let candidates = TranscriptTerms.candidates(in: segments, vocabulary: "")
        XCTAssertTrue(candidates.contains { $0.text == "MapKit" })
        let correction = TranscriptTerms.matches("затем ушли", in: segments)
        XCTAssertEqual(correction.count, 1)
        let revised = try XCTUnwrap(TranscriptTerms.replacing(correction, with: "затем ушли»", in: segments))
        XCTAssertEqual(revised[0].text, "Обсудили «MapKit и API, затем ушли».")
        let retained = TranscriptTerms.retainingCandidates(candidates, afterReplacing: correction, with: "затем ушли»",
            in: Dictionary(uniqueKeysWithValues: revised.map { ($0.id, $0) }))
        XCTAssertTrue(retained.isEmpty)
    }

    func testCandidateRefreshDropsEditedSpansAndKeepsOtherOccurrencesThroughConsecutiveEdits() throws {
        let original = [segment("🎙 Проверили MapKit, CI/CD и ЛПР."), segment("Продолжили работу с MapKit.")]
        let initial = TranscriptTerms.candidates(in: original, vocabulary: "")
        let firstEdit = TranscriptTerms.matches("MapKit, CI/CD", in: original)
        XCTAssertEqual(firstEdit.count, 1)
        let edited = try XCTUnwrap(TranscriptTerms.replacing(firstEdit, with: "платформу", in: original))
        let candidates = TranscriptTerms.retainingCandidates(initial, afterReplacing: firstEdit, with: "платформу",
            in: Dictionary(uniqueKeysWithValues: edited.map { ($0.id, $0) }))
        XCTAssertEqual(Set(candidates.map(\.text)), ["MapKit", "ЛПР"])
        XCTAssertEqual(candidates.first { $0.text == "MapKit" }?.occurrences.map(\.segmentID), [original[1].id])

        let nextEdit = TranscriptTerms.matches("ЛПР", in: edited)
        let updated = try XCTUnwrap(TranscriptTerms.replacing(nextEdit, with: "команду", in: edited))
        XCTAssertEqual(TranscriptTerms.retainingCandidates(candidates, afterReplacing: nextEdit, with: "команду",
            in: Dictionary(uniqueKeysWithValues: updated.map { ($0.id, $0) })).map(\.text), ["MapKit"])
    }

    func testCorrectedFamilyIsResolvedIncludingItsAlreadyCorrectOccurrences() throws {
        let segments = [segment("🎙 Сравнили B2B, Б2Б'ом, битуби и API.")]
        let candidates = TranscriptTerms.candidates(in: segments, vocabulary: "")
        let business = try XCTUnwrap(candidates.first { $0.text == "B2B" })
        let revised = try XCTUnwrap(TranscriptTerms.replacing(business.occurrences, with: "B2B", in: segments))
        let revisedByID = Dictionary(uniqueKeysWithValues: revised.map { ($0.id, $0) })
        let retained = TranscriptTerms.retainingCandidates(candidates, afterReplacing: business.occurrences,
                                                         with: "B2B", in: revisedByID)
        XCTAssertEqual(retained.map(\.text), ["API"])
        let contexts = TranscriptTerms.correctedOccurrences(business.occurrences, with: "B2B", in: revisedByID)
        XCTAssertEqual(contexts.map(\.text), ["B2B", "B2B'ом", "B2B"])
        for occurrence in contexts {
            let range = try XCTUnwrap(Range(occurrence.range, in: revised[0].text))
            XCTAssertEqual(String(revised[0].text[range]), occurrence.text)
        }
    }

    func testCancelledReviewDiscardsCandidatesAndMatches() async {
        let segments = [segment("Обсудили B2B, ЛПР и договор.")]
        let scan = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return [
                TranscriptTerms.candidates(in: segments, vocabulary: "").count,
                TranscriptTerms.matches("B2B", in: segments).count,
                TranscriptTerms.matches("ЛПР", in: segments).count,
                TranscriptTerms.matches("договор", in: segments).count
            ]
        }
        let results = await scan.value
        XCTAssertEqual(results, [0, 0, 0, 0])
    }

    func testBuiltInMeetingTermsGroupObservedSpellingsAndKeepSearchRanges() throws {
        let segments = [segment("🎙 Для би ту би сравнили B2B и Б2Б'ом. Ещё работали с апишкой, GitHub и CI/CD. `битуби`.")]
        let candidates = TranscriptTerms.candidates(in: segments, vocabulary: "")
        XCTAssertEqual(Set(candidates.map(\.text)), ["B2B", "API", "GitHub", "CI/CD"])
        let found = TranscriptTerms.matches("B2B", in: segments)
        XCTAssertEqual(found.map(\.text), ["би ту би", "B2B", "Б2Б'ом"])
        XCTAssertEqual(candidates.first { $0.text == "B2B" }?.occurrences.map(\.id), found.map(\.id))
        XCTAssertEqual(TranscriptTerms.matches("B2B'ом", in: segments).map(\.text), [], "A declined query stays literal")
        let corrected = try XCTUnwrap(TranscriptTerms.replacing(found, with: "B2B", in: segments))
        XCTAssertEqual(corrected[0].text, "🎙 Для B2B сравнили B2B и B2B'ом. Ещё работали с апишкой, GitHub и CI/CD. `битуби`.")
        XCTAssertEqual(TranscriptTerms.matches("API", in: segments).map(\.text), ["апишкой"])
        XCTAssertEqual(TranscriptTerms.replacement(for: try XCTUnwrap(TranscriptTerms.matches("API", in: segments).first), with: "API"), "API'шкой")
    }

    func testBuiltInTermsHonorPersonalVocabularyAndSkipCommonEnglishWords() {
        let segments = [segment("It is a rest day. Обсудили внутренний апи, битуби и ДЖИ ПИ ТИ. В Store внутренний Pull Request, C++ и .NET.")]
        let candidates = TranscriptTerms.candidates(in: segments, vocabulary: "Битуби, внутренний апи")
        XCTAssertTrue(Set(candidates.map(\.text)).isSuperset(of: ["GPT", "pull request", "C++", ".NET"]))
        XCTAssertTrue(Set(candidates.map(\.text)).isDisjoint(with: ["B2B", "API", "IT", "REST", "Битуби"]))
        XCTAssertTrue(TranscriptTerms.matches("B2B", in: segments, vocabulary: "Битуби").isEmpty)
        XCTAssertTrue(TranscriptTerms.matches("B2B", in: [segment("Сравнили би ту би и би-ту-би'ом.")], vocabulary: "Битуби").isEmpty)
    }

    func testPersonalCanonicalTermKeepsBuiltInAliasesOutOfCandidates() {
        let segments = [segment("Сравнили B2C, Б2С и би ту си.")]
        let candidates = TranscriptTerms.candidates(in: segments, vocabulary: "")
        XCTAssertEqual(candidates.map(\.text), ["B2C"])
        XCTAssertEqual(candidates.first?.occurrences.map(\.text), ["B2C", "Б2С", "би ту си"])
        XCTAssertTrue(TranscriptTerms.candidates(in: segments, vocabulary: "B2C").isEmpty)
        XCTAssertEqual(TranscriptTerms.matches("B2C", in: segments, vocabulary: "B2C").map(\.text), ["B2C", "Б2С", "би ту си"])
        XCTAssertEqual(TranscriptTerms.matches("B2C", in: segments, vocabulary: "B2C, Б2С").map(\.text), ["B2C", "би ту си"])
    }

    func testInflectableBuiltInNameKeepsObservedEndingsInReview() throws {
        let segments = [segment("Сравнили HeadHunter и нашли резюме на хедхантере.")]
        let candidates = TranscriptTerms.candidates(in: segments, vocabulary: "")
        let candidate = try XCTUnwrap(candidates.first { $0.text == "HeadHunter" })
        XCTAssertEqual(candidate.occurrences.map(\.text), ["HeadHunter", "хедхантере"])
        let changed = try XCTUnwrap(TranscriptTerms.replacing(candidate.occurrences, with: "HeadHunter", in: segments))
        XCTAssertEqual(changed[0].text, "Сравнили HeadHunter и нашли резюме на HeadHunter.")
        let declined = try XCTUnwrap(candidate.occurrences.last)
        XCTAssertEqual(TranscriptTerms.replacement(for: declined, with: "HH"), "HH'е")
        XCTAssertEqual(TranscriptTerms.replacement(for: declined, with: "HeadHunter’ом"), "HeadHunter")
        XCTAssertEqual(TranscriptTerms.replacementSearchTerm(for: candidate.occurrences, with: "HeadHunter’ом"), "HeadHunter")
        XCTAssertEqual(TranscriptTerms.dictionaryTerm("HeadHunter’ом"), "HeadHunter")
        XCTAssertNil(TranscriptTerms.replacement(for: declined, with: "Площадка"))
    }

    func testPersonalInflectableNameSearchIncludesCanonicalSuffixedForms() throws {
        let segments = [segment("HeadHunter. Проверили профиль на HeadHunter'е и резюме на HeadHunter’е.")]
        let found = TranscriptTerms.matches("HeadHunter", in: segments, vocabulary: "HeadHunter")
        XCTAssertEqual(found.map(\.text), ["HeadHunter", "HeadHunter'е", "HeadHunter’е"])
        let changed = try XCTUnwrap(TranscriptTerms.replacing(found, with: "HH", in: segments))
        XCTAssertEqual(changed[0].text, "HH. Проверили профиль на HH'е и резюме на HH'е.")
        XCTAssertEqual(TranscriptTerms.matches("HeadHunter", in: segments, vocabulary: "HeadHunter, HeadHunter'е").map(\.text),
                       ["HeadHunter"])
    }

    func testBranchTargetBufferAndBusinessToBusinessAreSeparateMeetingTerms() {
        let segments = [segment("Проверили би ти би и BTB, потом обсудили би ту би и B2B.")]
        let candidates = TranscriptTerms.candidates(in: segments, vocabulary: "")
        XCTAssertEqual(candidates.first { $0.text == "BTB" }?.occurrences.map(\.text), ["BTB"])
        XCTAssertEqual(candidates.first { $0.text == "B2B" }?.occurrences.map(\.text), ["би ту би", "B2B"])
    }

    func testBuiltInReviewExcludesOrdinaryWordsSharingTheSameSpelling() {
        let segments = [segment("Используем REST и CI/CD. Обсудили компанию Apple."),
                        segment("It is a rest day. Grab the apple. CI/CD_internal. CI/CD/path. Pull\nRequest.")]
        let candidates = TranscriptTerms.candidates(in: segments, vocabulary: "")
        for term in ["REST", "CI/CD", "Apple"] {
            XCTAssertEqual(candidates.first { $0.text == term }?.occurrences.map(\.text), [term])
            XCTAssertEqual(TranscriptTerms.matches(term, in: segments).map(\.text), [term])
        }
        XCTAssertEqual(TranscriptTerms.matches("rest", in: segments).map(\.text), ["REST", "rest"])
        XCTAssertTrue(TranscriptTerms.matches("rest", in: [segment("Проверили REST'ом.")]).isEmpty)
    }

    func testBuiltInCompanyPronunciationsGroupWrittenAndSpokenOccurrences() {
        let segments = [segment("Для майкрософт, Microsoft и гугл обсудили интеграции. Сравнили компания озон и Naumen."),
                        segment("Рядом выбросили озон из уравнения. Прочитали «гугл». В проекте работает наумен.")]
        let candidates = TranscriptTerms.candidates(in: segments, vocabulary: "")
        XCTAssertEqual(candidates.first { $0.text == "Microsoft" }?.occurrences.map(\.text), ["майкрософт", "Microsoft"])
        XCTAssertEqual(candidates.first { $0.text == "Naumen" }?.occurrences.map(\.text), ["Naumen", "наумен"])
        XCTAssertEqual(TranscriptTerms.matches("Ozon", in: segments).map(\.text), ["озон"])
        XCTAssertEqual(TranscriptTerms.matches("Google", in: segments).map(\.text), ["гугл"])
    }

    func testAbbreviationFamiliesGroupFormsAndRecognizeKnownBase() {
        let segments = [segment("2ГИС'а, 2ГИС’е, 2ГИСом и 2ГИС. Также LLM'ки и LLM'ками.")]
        let candidates = TranscriptTerms.candidates(in: segments, vocabulary: "")
        XCTAssertEqual(Set(candidates.map(\.text)), ["2ГИС", "LLM"])
        XCTAssertEqual(candidates.first { $0.text == "2ГИС" }?.occurrences.count, 4)
        XCTAssertTrue(TranscriptTerms.candidates(in: segments, vocabulary: "2ГИС, LLM").isEmpty)
    }

    func testDerivedFamiliesAreRemovedOnAddAndReplacementsKeepTheirSuffixes() throws {
        let segments = [segment("Сравнили CNB’шниками, CNB‑шник, CNBшниц и MCP-шки. `CNB-шник`.")]
        let candidates = TranscriptTerms.candidates(in: segments, vocabulary: "")
        XCTAssertEqual(Set(candidates.map(\.text)), ["CNB", "MCP"])
        let candidate = try XCTUnwrap(candidates.first { $0.text == "CNB" })
        XCTAssertEqual(candidate.occurrences.map(\.text), ["CNB’шниками", "CNB‑шник", "CNBшниц"])
        XCTAssertEqual(TranscriptTerms.retainingCandidates(candidates, afterAdding: "CNB").map(\.text), ["MCP"])
        XCTAssertEqual(TranscriptTerms.candidates(in: segments, vocabulary: "CNB").map(\.text), ["MCP"])
        XCTAssertEqual(TranscriptTerms.adding("CNB-шниками", to: "CNB"), "CNB")
        let found = TranscriptTerms.matches("CNB", in: segments, vocabulary: "CNB")
        XCTAssertEqual(found.map(\.id), candidate.occurrences.map(\.id))
        let updated = try XCTUnwrap(TranscriptTerms.replacing(found, with: "ID-шник", in: segments))
        XCTAssertEqual(updated[0].text, "Сравнили ID'шниками, ID'шник, ID'шниц и MCP-шки. `CNB-шник`.")
        XCTAssertEqual(TranscriptTerms.matches("CNB", in: segments, vocabulary: "CNB, CNB‑шник").map(\.text),
                       ["CNB’шниками", "CNBшниц"])
        XCTAssertEqual(TranscriptTerms.matches("CNB‑шник", in: segments, vocabulary: "CNB").map(\.text), ["CNB‑шник"])
    }

    func testNumericAliasAndRussianNameAdjectivesAreKnownInReview() {
        let segments = [segment("Двагисовские карты, 2ГИС'овую схему и Яндексовский сервис сравнили.")]
        let vocabulary = "2ГИС, Яндекс"
        XCTAssertEqual(TranscriptTerms.matches("2ГИС", in: segments, vocabulary: vocabulary).map(\.text),
                       ["Двагисовские", "2ГИС'овую"])
        XCTAssertTrue(TranscriptTerms.candidates(in: segments, vocabulary: vocabulary).isEmpty)
        let forms = TranscriptTerms.matches("2ГИС", in: segments, vocabulary: vocabulary)
        XCTAssertEqual(forms.map { TranscriptTerms.replacement(for: $0, with: "2ГИС") },
                       ["2ГИС'овские", "2ГИС'овую"])
    }

    func testBuiltInAcronymSearchIncludesHyphenatedSuffixesFromSavedTranscripts() throws {
        let segments = [segment("Есть примеры API-шником, API-шниц и API-шником-комментатором.")]
        let found = TranscriptTerms.matches("API", in: segments)
        XCTAssertEqual(found.map(\.text), ["API-шником", "API-шниц"])
        let edited = try XCTUnwrap(TranscriptTerms.replacing(found, with: "API", in: segments))
        XCTAssertEqual(edited[0].text, "Есть примеры API'шником, API'шниц и API-шником-комментатором.")
        XCTAssertEqual(TranscriptTerms.matches("API", in: segments, vocabulary: "API, API-шниц").map(\.text),
                       ["API-шником"])
    }

    func testBaseSearchAndReplacementPreserveEachObservedEnding() throws {
        let segments = [segment("2GIS'a, 2GIS'е, 2GISом, 2GIS и Супер2GIS. `2GIS'у`.")]
        let found = TranscriptTerms.matches("2GIS", in: segments)
        XCTAssertEqual(found.map(\.text), ["2GIS'a", "2GIS'е", "2GISом", "2GIS"])
        let changed = try XCTUnwrap(TranscriptTerms.replacing(found, with: "2ГИС", in: segments))
        XCTAssertEqual(changed[0].text, "2ГИС'а, 2ГИС'е, 2ГИС'ом, 2ГИС и Супер2GIS. `2GIS'у`.")
        XCTAssertEqual(TranscriptTerms.matches("2GIS'е", in: segments).map(\.text), ["2GIS'е"])
    }

    func testApostrophizedReplacementPreservesEachObservedEnding() throws {
        let segments = [segment("Позвали ЛПДов и обсудили с ЛПДом. Слово взял ЛПД.")]
        let found = TranscriptTerms.matches("ЛПД", in: segments)
        XCTAssertEqual(found.map(\.text), ["ЛПДов", "ЛПДом", "ЛПД"])

        let straight = "ЛПР'ов"
        XCTAssertEqual(found.map { TranscriptTerms.replacement(for: $0, with: straight) },
                       ["ЛПР'ов", "ЛПР'ом", "ЛПР"])
        let changed = try XCTUnwrap(TranscriptTerms.replacing(found, with: straight, in: segments))
        XCTAssertEqual(changed[0].text, "Позвали ЛПР'ов и обсудили с ЛПР'ом. Слово взял ЛПР.")
        let nextSearch = TranscriptTerms.replacementSearchTerm(for: found, with: straight)
        XCTAssertEqual(TranscriptTerms.matches(nextSearch, in: changed).map(\.text), ["ЛПР'ов", "ЛПР'ом", "ЛПР"])
        XCTAssertEqual(found.map { TranscriptTerms.replacement(for: $0, with: "ЛПР’ов") },
                       ["ЛПР'ов", "ЛПР'ом", "ЛПР"])
        XCTAssertNil(TranscriptTerms.replacing(found, with: "ЛПР'слово", in: segments))

        let exact = TranscriptTerms.matches("ЛПДом", in: segments)
        XCTAssertEqual(exact.map { TranscriptTerms.replacement(for: $0, with: straight) }, ["ЛПР'ов"])
        XCTAssertEqual(TranscriptTerms.replacementSearchTerm(for: exact, with: straight), straight)
    }

    func testAddingInflectedAbbreviationStoresOnlyBase() {
        XCTAssertEqual(TranscriptTerms.adding("2ГИС'ом", to: "API"), "API\n2ГИС")
        XCTAssertEqual(TranscriptTerms.adding("2ГИС'е", to: "2ГИС"), "2ГИС")
        XCTAssertEqual(TranscriptTerms.adding("LLM'ками", to: ""), "LLM")
        XCTAssertEqual(TranscriptTerms.adding("Марины", to: ""), "Марины")
    }

    func testCandidatesPreferMarkedTermsAndIgnoreKnownWordsAndLiterals() {
        let segments = [
            segment("Сегодня обсудили API, Геопэй и 7АБВ. Потом повторили Геопэй."),
            segment("Обычное слово, обычное слово. API и 7АБВ. `FAKE` и https://example.com/NOPE")
        ]
        let candidates = TranscriptTerms.candidates(in: segments, vocabulary: "api")
        XCTAssertEqual(Set(candidates.map(\.text)), ["Геопэй", "7АБВ"])
        XCTAssertEqual(candidates.first { $0.text == "7АБВ" }?.occurrences.count, 2)
    }

    func testCandidatesSkipOrdinaryRussianWordFormsDespiteCapitalizationAndHyphens() {
        let segments = [
            segment("Так, Давайте обсудим Семь Новогодних задач, потом Новогодний график и Послезавтрашнюю встречу."),
            segment("Ну, Во-первых, что-то и как-то, во-первых, почему-то и какие-то. Во‑вторых, с кем-нибудь."),
            segment("Спросили, почему-то снова что-то, как-то и какие-то. Во-вторых, с кем-нибудь и по-русски."),
            segment("Договорились работать по‑русски. Ну, Давай-ка и скажи-ка, давай-ка. Упомянули ДАО, ИДП, ЛПР, СДП, Иви, Геопэй и Qwen3-ASR.")
        ]

        let candidates = TranscriptTerms.candidates(in: segments, vocabulary: "")
        XCTAssertEqual(Set(candidates.map(\.text)), ["ДАО", "ИДП", "ЛПР", "СДП", "Иви", "Геопэй", "Qwen3-ASR"])
        XCTAssertEqual(TranscriptTerms.matches("Давайте", in: segments).count, 1)
        XCTAssertEqual(TranscriptTerms.matches("что-то", in: segments).count, 2)
    }

    func testCandidatesSkipOrdinaryEnglishRepliesDespiteRepetitionAndCapitalization() {
        let segments = [
            segment("Well, Right, Good. I think PostgreSQL works well."),
            segment("I think you are right. We have a good API. I think so too.")
        ]

        XCTAssertEqual(Set(TranscriptTerms.candidates(in: segments, vocabulary: "").map(\.text)), ["PostgreSQL", "API"])
        XCTAssertEqual(TranscriptTerms.matches("think", in: segments).count, 3)
    }

    func testHyphenatedDescriptionsDoNotCompeteWithTermCandidates() {
        let descriptions = ["HR-департамент", "HR-история", "KPI-таблиц", "KPI‐таблицам", "KPI‑таблице",
                            "KPI-таблицу", "ЗП-таблица", "3D-элементы", "Product-лидом", "топ-5", "TOP‑100"]
        let segments = [segment("Обсудили " + descriptions.joined(separator: ", ") + "."),
                        segment("Ещё созвонимся-синканёмся, завтра созвонимся-синканёмся."),
                        segment("Проверили Wi-Fi, Qwen3-ASR, 1-Wire и сервис Пиксель-Пэй.")]

        for vocabulary in ["", "HR, KPI, ЗП"] {
            let candidates = TranscriptTerms.candidates(in: segments, vocabulary: vocabulary)
            let noise = Set(candidates.map(\.observedLabel)).intersection(descriptions + ["созвонимся-синканёмся"])
            XCTAssertTrue(noise.isEmpty, "\(noise)")
            XCTAssertTrue(Set(["Wi-Fi", "Qwen3-ASR", "1-Wire", "Пиксель-Пэй"]).isSubset(of: candidates.map(\.text)))
            for word in descriptions {
                XCTAssertEqual(TranscriptTerms.matches(word, in: segments, vocabulary: vocabulary).map(\.text), [word])
            }
        }
    }

    func testEnglishAcknowledgementsInSavedTranscriptsAreSearchableButNotSuggested() {
        let segments = [segment("Mm-hmm. Mm-hmm, mm-hmm. Uh‑huh. Uh‑huh. А потом Hmm.")]
        XCTAssertTrue(TranscriptTerms.candidates(in: segments, vocabulary: "").isEmpty)
        XCTAssertEqual(TranscriptTerms.matches("mm-hmm", in: segments).map(\.text), ["Mm-hmm", "Mm-hmm", "mm-hmm"])
    }

    func testCandidatesSkipSystemPlanningTermsAndKeepManualSearch() {
        let segments = [segment("Обсудили Q1, Q2, Q3 и q4, затем Roadmap и Challenge. Сравнили роудмап, челлендж и кью три. Открыли API и Qwen3-ASR.")]
        XCTAssertEqual(Set(TranscriptTerms.candidates(in: segments, vocabulary: "").map(\.text)), ["API", "Qwen3-ASR"])
        XCTAssertEqual(TranscriptTerms.matches("Q3", in: segments).map(\.text), ["Q3", "кью три"])
        XCTAssertEqual(TranscriptTerms.matches("roadmap", in: segments).map(\.text), ["Roadmap", "роудмап"])
        XCTAssertEqual(TranscriptTerms.matches("challenge", in: segments).map(\.text), ["Challenge", "челлендж"])
    }

    func testCandidatesSkipRussianOrdinalNumeralsWithoutDroppingModelNames() {
        let segments = [segment("Встречи с 21-го по 25-го, к 3‐му и на 4‑й день. Обсудили 1-е и 5-х, 6-м и 7-ми, а также 8-я, 9-ю и 10-МУ. Проверили Qwen3-ASR, 2ГИС, Wi-Fi 6 и 1-Wire.")]
        XCTAssertEqual(Set(TranscriptTerms.candidates(in: segments, vocabulary: "").map(\.text)), ["Qwen3-ASR", "2ГИС", "Wi-Fi", "1-Wire"])
        XCTAssertEqual(TranscriptTerms.matches("21-го", in: segments).map(\.text), ["21-го"])
    }

    func testCandidatesKeepRussianFunctionWordsOutOfAcronymGroups() {
        let segments = [
            segment("По дороге поговорили по сути и по старинке. Решили делать по-новому, а не по-старому."),
            segment("Работали по‑новому и по‑старому. Позвонили до встречи и при необходимости."),
            segment("Обновили ПО. Его проверил PO. Отчёты отправили в ДО и ПРИ.")
        ]
        let candidates = TranscriptTerms.candidates(in: segments, vocabulary: "")
        XCTAssertEqual(Set(candidates.map(\.text)), ["ПО", "PO", "ДО", "ПРИ"])
        for acronym in ["ПО", "PO", "ДО", "ПРИ"] {
            XCTAssertEqual(candidates.first { $0.text == acronym }?.occurrences.map(\.text), [acronym])
        }
    }

    func testRussianAcronymSearchSkipsFunctionWordsWithOrWithoutDictionaryEntry() {
        let segments = [segment("По дороге и по сути. Проверили ПО, ПО'ки и PO. Повторили по-старому.")]
        for vocabulary in ["", "ПО, PO"] {
            XCTAssertEqual(TranscriptTerms.matches("ПО", in: segments, vocabulary: vocabulary).map(\.text), ["ПО", "ПО'ки"])
            XCTAssertEqual(TranscriptTerms.matches("PO", in: segments, vocabulary: vocabulary).map(\.text), ["PO"])
        }
    }

    func testCandidatesSkipRegularInflectionsOfDictionaryTerms() {
        let text = "Для Сбера и со Сбером обсуждали API. Рассказали о Сбере."
        let segments = [segment(text)]
        let vocabulary = "Сбер"
        XCTAssertEqual(TranscriptTerms.candidates(in: segments, vocabulary: vocabulary).map(\.text), ["API"])
        XCTAssertEqual(TranscriptTerms.matches("Сбером", in: segments, vocabulary: vocabulary).map(\.text), ["Сбером"])
        XCTAssertEqual(RecognitionVocabulary.apply(to: "Для сбера и со сбером обсуждали API. Рассказали о сбере.",
                                                   vocabulary: vocabulary), text)
    }

    func testCandidatesSkipNamesOfPeopleAndPlacesInRussian() {
        let segments = [
            segment("Про это говорили Дима, Макс, Анфиса, Кирилл и Алексей. По России, из Армении и Москвы."),
            segment("Мы звонили Диме, Максу, Анфисе, Кириллу и Алексею из Новосибирска и Армении."),
            segment("Команда показала ДФА, MapKit, Геопэй и Яндекс. Встретились в США и Санкт-Петербурге.")
        ]
        let candidates = TranscriptTerms.candidates(in: segments, vocabulary: "")
        XCTAssertEqual(Set(candidates.map(\.text)), ["ДФА", "MapKit", "Геопэй", "Яндекс"])
        XCTAssertEqual(TranscriptTerms.matches("Дима", in: segments).map(\.text), ["Дима"])
        XCTAssertEqual(TranscriptTerms.matches("Москвы", in: segments).map(\.text), ["Москвы"])
    }

    func testCandidatesSkipColloquialRussianNamesInEveryCase() {
        let segments = [
            segment("Слово взял Илюха. Для Илюхи подготовили бриф, к Илюхе вопросов нет."),
            segment("Позвали илюху, а потом и Илюху. С Илюхой обсудили API и поговорили об Илюхе."),
            segment("С Илюхою договорились. Слушай, Илюх, пришли ссылку на Depsy."),
            segment("Работали с Антохой и Ксюхой, передали Антохе и Ксюхе. Созвонились с Вованом и Максиком.")
        ]
        let candidates = TranscriptTerms.candidates(in: segments, vocabulary: "")
        XCTAssertEqual(Set(candidates.map(\.text)), ["API", "Depsy"])
        XCTAssertEqual(TranscriptTerms.matches("Илюху", in: segments).map(\.text), ["илюху", "Илюху"])
    }

    func testCandidatesSkipTheNamedSpeakersEvenWithoutNameContext() {
        let segments = [
            TranscriptSegment(start: 0, end: 2, speaker: "Спикер 1", text: "Отдельно обсудили Куделька, куделька и ДФА."),
            TranscriptSegment(start: 2, end: 4, speaker: "Анфиса Куделька", text: "Продолжим завтра.")
        ]
        XCTAssertEqual(TranscriptTerms.candidates(in: segments, vocabulary: "").map(\.text), ["ДФА"])
        XCTAssertEqual(TranscriptTerms.matches("Куделька", in: segments).count, 2)
        XCTAssertEqual(TranscriptTerms.adding("Куделька", to: ""), "Куделька")
    }

    func testCandidatesSkipUnlistedSurnameFormsAndKeepSurnameBasedBrand() {
        let segments = [segment("Затем выступил Лазуркин. Встретились с Лазуркиным и Световым. Обсудили Лабораторию Касперского."),
                        segment("Сравнили Лаборатория Касперского, Positive Technologies и ЛПР.")]
        let candidates = TranscriptTerms.candidates(in: segments, vocabulary: "")
        XCTAssertEqual(Set(candidates.map(\.text)), ["Лаборатория Касперского", "Positive Technologies", "ЛПР"])
        XCTAssertEqual(TranscriptTerms.matches("Лазуркин", in: segments).map(\.text), ["Лазуркин"])
        XCTAssertEqual(TranscriptTerms.matches("Лазуркиным", in: segments).map(\.text), ["Лазуркиным"])
        XCTAssertEqual(TranscriptTerms.adding("Лазуркин", to: "API"), "API\nЛазуркин")
    }

    func testCandidateKeepsSurnameShapedProductIntroducedAsAService() {
        let segments = [segment("Затем выступил Лазуркин. Встретились с Лазуркиным."),
                        segment("Затем объявили сервис Лазуркин.")]
        let candidate = TranscriptTerms.candidates(in: segments, vocabulary: "").first
        XCTAssertEqual(candidate?.text, "Лазуркин")
        XCTAssertEqual(candidate?.occurrences.map(\.segmentID), [segments[1].id])
    }

    func testCandidatesSkipContextualNameVariantsAndJoinsWithPersonWords() {
        let segments = [
            segment("Решили, Тэд, подробнее обсудить вечером."),
            segment("Спросили у Кирилла-дизайнера, Антона-продакта и Игоря-тимлида о прототипе."),
            segment("Тогда выступал Вадимон после обеда, и он ответил."),
            segment("Затем обсудили сервис Вадимон и API.")
        ]
        let candidates = TranscriptTerms.candidates(in: segments, vocabulary: "")
        XCTAssertEqual(Set(candidates.map(\.text)), ["Вадимон", "API"])
        XCTAssertEqual(candidates.first { $0.text == "Вадимон" }?.occurrences.map(\.segmentID), [segments[3].id])
        XCTAssertEqual(TranscriptTerms.matches("Кирилла-дизайнера", in: segments).map(\.text), ["Кирилла-дизайнера"])
        XCTAssertEqual(TranscriptTerms.matches("Антона-продакта", in: segments).map(\.text), ["Антона-продакта"])
        XCTAssertEqual(TranscriptTerms.matches("Игоря-тимлида", in: segments).map(\.text), ["Игоря-тимлида"])
    }

    func testCandidatesRequireEvidenceForCommonAdjacentWords() {
        let ordinary = [segment("Сдали план. Факт проверим завтра. Ввели код безопасности. На холодильнике висит магнит, рядом стоит самокат."),
                        segment("Снова поменяли Отчёт-План. Проверили би - ту би.")]
        XCTAssertTrue(TranscriptTerms.candidates(in: ordinary, vocabulary: "").isEmpty)
        XCTAssertTrue(TranscriptTerms.candidates(in: [segment("Сдали план."), segment("Факт проверим завтра.")], vocabulary: "").isEmpty)
        let names = [segment("Обсудили компанию Код Безопасности, Positive Technologies и pull request. Проверили би-ту-би."),
                     segment("Выбрали компанию Магнит и сервис Самокат.")]
        let candidates = TranscriptTerms.candidates(in: names, vocabulary: "")
        XCTAssertEqual(Set(candidates.map(\.text)), ["Код Безопасности", "Магнит", "Самокат", "Positive Technologies", "pull request", "B2B"])
        XCTAssertEqual(candidates.first(where: { $0.text == "B2B" })?.occurrences.map(\.text), ["би-ту-би"])
        XCTAssertEqual(TranscriptTerms.candidates(in: [segment("Выбрали ПланФакт.")], vocabulary: "").map(\.text), ["ПланФакт"])
    }

    func testKnownNumericBrandIsNotOfferedWithCompetingCatalogSpelling() {
        let segments = [segment("Проверили ту гис, 2ГИС'ом, 2GIS'е и 2GS. Другая запись — 2GX.")]
        let vocabulary = "2GIS"
        let candidates = TranscriptTerms.candidates(in: segments, vocabulary: vocabulary)
        XCTAssertEqual(candidates.map(\.text), ["2GX"])
        XCTAssertEqual(TranscriptTerms.matches("2GIS", in: segments, vocabulary: vocabulary).map(\.text),
                       ["ту гис", "2ГИС'ом", "2GIS'е", "2GS"])
        XCTAssertEqual(TranscriptTerms.matches("2GS", in: segments, vocabulary: vocabulary + ", 2GS").map(\.text),
                       ["2GS"])
        XCTAssertEqual(TranscriptTerms.matches("2GIS", in: segments, vocabulary: vocabulary + ", 2GS").map(\.text),
                       ["ту гис", "2ГИС'ом", "2GIS'е"])
    }

    func testAddingTheLatinSpellingResolvesTheCachedCatalogFamily() {
        let segments = [segment("Сравнили ту гис и 2GS после обновления.")]
        let candidates = TranscriptTerms.candidates(in: segments, vocabulary: "")
        XCTAssertEqual(Set(candidates.map(\.text)), ["2ГИС", "2GS"])
        let retained = TranscriptTerms.retainingCandidates(candidates, afterAdding: "2GIS")
        XCTAssertEqual(retained.map(\.id), candidates.filter { $0.text == "2GS" }.map(\.id))
        XCTAssertEqual(retained.first?.occurrences.map(\.text), ["2GS"])
    }

    func testCandidatesSkipMultiwordNamesInEnglish() {
        let segments = [segment("The team met Alice Smith in London and flew to New York with Bob. Later we tested PostgreSQL and the API.")]
        let candidates = TranscriptTerms.candidates(in: segments, vocabulary: "")
        XCTAssertEqual(Set(candidates.map(\.text)), ["PostgreSQL", "API"])
    }

    func testFullFormSearchRemainsLiteralWhileBaseSearchFindsFamily() throws {
        let segments = [segment("LLM, LLM'ки и LLM’ки, а также API.")]
        let base = TranscriptTerms.matches("LLM", in: segments)
        XCTAssertEqual(base.map(\.text), ["LLM", "LLM'ки", "LLM’ки"])
        XCTAssertTrue(TranscriptTerms.matches("ки", in: segments).isEmpty)
        let full = TranscriptTerms.matches("LLM'ки", in: segments)
        XCTAssertEqual(full.map(\.text), ["LLM'ки", "LLM’ки"])
        let edited = try XCTUnwrap(TranscriptTerms.replacing(full, with: "ИИ", in: segments))
        XCTAssertEqual(edited[0].text, "LLM, ИИ и ИИ, а также API.")
        let candidates = TranscriptTerms.candidates(in: segments, vocabulary: "Внутренний API")
        XCTAssertTrue(candidates.contains { $0.text == "API" })
        XCTAssertEqual(candidates.first { $0.text == "LLM" }?.occurrences.count, 3)
        XCTAssertFalse(candidates.contains { $0.text == "LLM'ки" })
    }

    func testSelectedWholeTermReplacementPreservesOtherTextAndMetadata() throws {
        let segments = [
            segment("🎙 гео пэй и гео\u{00a0}пэй. Супергео пэй. `гео пэй`."),
            segment("Открыли Гео Пэй.")
        ]
        let occurrences = TranscriptTerms.matches("гео пэй", in: segments)
        XCTAssertEqual(occurrences.count, 3)
        let changed = try XCTUnwrap(TranscriptTerms.replacing(Array(occurrences.prefix(2)), with: "Геопэй", in: segments))
        XCTAssertEqual(changed.map(\.text), ["🎙 Геопэй и Геопэй. Супергео пэй. `гео пэй`.", "Открыли Гео Пэй."])
        var restored = changed
        restored[0].text = segments[0].text
        XCTAssertEqual(restored, segments)

        var stale = segments
        stale[0].text = "Сдвиг: " + stale[0].text
        XCTAssertNil(TranscriptTerms.replacing(occurrences, with: "Геопэй", in: stale))
    }

    func testDictionaryPreservesExistingEntriesAndAvoidsDuplicatesAndSeparators() {
        let vocabulary = "API, Северный Атлас\nЯндекс"
        XCTAssertEqual(TranscriptTerms.adding("северный\u{00a0}атлас", to: vocabulary), vocabulary)
        XCTAssertEqual(TranscriptTerms.adding("  Геопэй  ", to: vocabulary), vocabulary + "\nГеопэй")
        XCTAssertEqual(TranscriptTerms.adding("Одно, другое", to: vocabulary), vocabulary)
    }

    func testMultiWordProperNamesExtractAsWholePhraseCandidates() throws {
        let segments = [
            segment("В DM Tower будет. Собственно, у меня на этом всё."),
            segment("Был AI Journey, как вы помните, мы на нем заявились."),
            segment("Бот-звонильщик супер залетел, потому что AI Journey — про космос."),
            segment("Прошла большая выставка российская, агентство, называется Travel Hub. От ней присутствовал."),
            segment("Вечером ещё раз упомянули travel hub на встрече.")
        ]
        for vocabulary in ["", "AI"] {
            let candidates = TranscriptTerms.candidates(in: segments, vocabulary: vocabulary)
            XCTAssertEqual(Set(candidates.map(\.text)), ["DM Tower", "AI Journey", "Travel Hub"])
            XCTAssertTrue(Set(candidates.map(\.text)).isDisjoint(with: ["DM", "Tower", "Journey", "Travel", "Hub"]))
            XCTAssertEqual(candidates.first { $0.text == "DM Tower" }?.occurrences.count, 1)
            XCTAssertEqual(candidates.first { $0.text == "AI Journey" }?.occurrences.count, 2)
            let travelHub = try XCTUnwrap(candidates.first { $0.text == "Travel Hub" })
            XCTAssertEqual(travelHub.occurrences.count, 2)
            XCTAssertEqual(travelHub.observedLabel, "Travel Hub")
            XCTAssertEqual(travelHub.occurrences.map(\.text), ["Travel Hub", "travel hub"])
        }
        let candidates = TranscriptTerms.candidates(in: segments, vocabulary: "")
        let travelHub = try XCTUnwrap(candidates.first { $0.text == "Travel Hub" })
        let normalized = try XCTUnwrap(TranscriptTerms.replacing(travelHub.occurrences, with: "Travel Hub", in: segments))
        XCTAssertEqual(normalized[4].text, "Вечером ещё раз упомянули Travel Hub на встрече.")
        let retained = TranscriptTerms.retainingCandidates(candidates, afterAdding: "AI Journey")
        XCTAssertEqual(Set(retained.map(\.text)), ["DM Tower", "Travel Hub"])
        XCTAssertTrue(TranscriptTerms.candidates(in: segments, vocabulary: "AI Journey, Travel Hub, DM Tower").isEmpty)
    }

    func testStandaloneAndPhraseOccurrencesCoexistIndependently() throws {
        let segments = [segment("Был AI Journey, а сам AI мы используем каждый день.")]
        let both = TranscriptTerms.candidates(in: segments, vocabulary: "")
        XCTAssertEqual(Set(both.map(\.text)), ["AI Journey", "AI"])
        XCTAssertEqual(both.first { $0.text == "AI Journey" }?.occurrences.count, 1)
        XCTAssertEqual(both.first { $0.text == "AI" }?.occurrences.count, 1)
        XCTAssertEqual(TranscriptTerms.candidates(in: segments, vocabulary: "AI").map(\.text), ["AI Journey"])
        XCTAssertEqual(TranscriptTerms.candidates(in: segments, vocabulary: "AI Journey").map(\.text), ["AI"])

        let mixed = [segment("Был AI Journey."), segment("Отдельный Journey.")]
        let mixedCandidates = TranscriptTerms.candidates(in: mixed, vocabulary: "")
        XCTAssertEqual(Set(mixedCandidates.map(\.text)), ["AI Journey", "Journey"])
        let retained = TranscriptTerms.retainingCandidates(mixedCandidates, afterAdding: "AI Journey")
        XCTAssertEqual(retained.map(\.text), ["Journey"])
        XCTAssertEqual(retained.first?.occurrences.map(\.segmentID), [mixed[1].id])

        let unmerged = [segment("Внутренний Journey."), segment("Отдельный Journey.")]
        let unmergedCandidates = TranscriptTerms.candidates(in: unmerged, vocabulary: "")
        let kept = TranscriptTerms.retainingCandidates(unmergedCandidates, afterAdding: "Внутренний Journey")
        XCTAssertEqual(kept.map(\.text), ["Journey"])
        XCTAssertEqual(kept.first?.occurrences.map(\.segmentID), [unmerged[1].id])
    }

    func testMultiWordExtractionSkipsSentenceStopwordsAndInflectedNeighbors() {
        XCTAssertEqual(
            Set(TranscriptTerms.candidates(in: [segment("In PostgreSQL we trust. Check API.")], vocabulary: "").map(\.text)),
            ["PostgreSQL", "API"]
        )
        XCTAssertEqual(
            Set(TranscriptTerms.candidates(in: [segment("С 2ГИС'ом MapKit проверили.")], vocabulary: "").map(\.text)),
            ["2ГИС", "MapKit"]
        )
    }

    func testHomogeneousAbbreviationEndingsAllowOrdinaryWordReplacement() throws {
        let single = [segment("Спросили у ЛЗ'ов про воронку.")]
        let singleCandidates = TranscriptTerms.candidates(in: single, vocabulary: "")
        let singleCandidate = try XCTUnwrap(singleCandidates.first { $0.text == "ЛЗ" })
        XCTAssertEqual(singleCandidate.observedLabel, "ЛЗ'ов")
        XCTAssertEqual(singleCandidate.occurrences.map(\.text), ["ЛЗ'ов"])
        XCTAssertFalse(TranscriptTerms.preservesMixedEndings(in: singleCandidate.occurrences))
        XCTAssertEqual(TranscriptTerms.replacement(for: singleCandidate.occurrences[0], with: "сейлзов", in: singleCandidate.occurrences),
                       "сейлзов")
        XCTAssertEqual(TranscriptTerms.replacement(for: singleCandidate.occurrences[0], with: "ЛПР", in: singleCandidate.occurrences),
                       "ЛПР'ов")
        let replacedSingle = try XCTUnwrap(TranscriptTerms.replacing(singleCandidate.occurrences, with: "сейлзов", in: single))
        XCTAssertEqual(replacedSingle[0].text, "Спросили у сейлзов про воронку.")
        let singleByID = Dictionary(uniqueKeysWithValues: replacedSingle.map { ($0.id, $0) })
        XCTAssertTrue(TranscriptTerms.retainingCandidates(singleCandidates, afterReplacing: singleCandidate.occurrences,
                                                          with: "сейлзов", in: singleByID).isEmpty)
        XCTAssertEqual(TranscriptTerms.correctedOccurrences(singleCandidate.occurrences, with: "сейлзов", in: singleByID).map(\.text),
                       ["сейлзов"])

        let repeated = [segment("Позвали ЛЗ'ов, а потом ещё ЛЗ'ов.")]
        let repeatedCandidate = try XCTUnwrap(TranscriptTerms.candidates(in: repeated, vocabulary: "").first { $0.text == "ЛЗ" })
        XCTAssertFalse(TranscriptTerms.preservesMixedEndings(in: repeatedCandidate.occurrences))
        XCTAssertEqual(TranscriptTerms.replacing(repeatedCandidate.occurrences, with: "сейлзов", in: repeated)?.first?.text,
                       "Позвали сейлзов, а потом ещё сейлзов.")

        let mixed = [segment("Пришёл ЛЗ и спросил у ЛЗ'ов.")]
        let mixedCandidate = try XCTUnwrap(TranscriptTerms.candidates(in: mixed, vocabulary: "").first { $0.text == "ЛЗ" })
        XCTAssertTrue(TranscriptTerms.preservesMixedEndings(in: mixedCandidate.occurrences))
        XCTAssertEqual(TranscriptTerms.replacement(for: mixedCandidate.occurrences[0], with: "сейлзов", in: mixedCandidate.occurrences),
                       "сейлзов")
        XCTAssertNil(TranscriptTerms.replacement(for: mixedCandidate.occurrences[1], with: "сейлзов", in: mixedCandidate.occurrences))
        XCTAssertNil(TranscriptTerms.replacing(mixedCandidate.occurrences, with: "сейлзов", in: mixed))
    }

    func testMixedCaseAndAcronymCandidateSupportsPartialReplacementAndKeepsRemainingEnding() throws {
        let segments = [segment("Яком в рамках интеграции обсудили на встрече. Потом яком снова упомянули и поработали с ЯКОМ'ом.")]
        let candidates = TranscriptTerms.candidates(in: segments, vocabulary: "")
        let candidate = try XCTUnwrap(candidates.first { $0.occurrences.map(\.text) == ["Яком", "яком", "ЯКОМ'ом"] })
        XCTAssertTrue(TranscriptTerms.preservesMixedEndings(in: candidate.occurrences))

        let resolved = candidate.occurrences.filter {
            TranscriptTerms.replacement(for: $0, with: "Еком", in: candidate.occurrences) != nil
        }
        XCTAssertEqual(resolved.map(\.text), ["Яком", "яком"])
        let skipped = candidate.occurrences.filter {
            TranscriptTerms.replacement(for: $0, with: "Еком", in: candidate.occurrences) == nil
        }
        XCTAssertEqual(skipped.map(\.text), ["ЯКОМ'ом"])

        let edited = try XCTUnwrap(TranscriptTerms.replacing(resolved, with: "Еком", in: segments))
        XCTAssertEqual(edited[0].text, "Еком в рамках интеграции обсудили на встрече. Потом Еком снова упомянули и поработали с ЯКОМ'ом.")
        let editedByID = Dictionary(uniqueKeysWithValues: edited.map { ($0.id, $0) })
        let retained = TranscriptTerms.retainingCandidates(candidates, afterReplacing: resolved, with: "Еком", in: editedByID)
        let remaining = try XCTUnwrap(retained.first { $0.id == candidate.id })
        XCTAssertEqual(remaining.observedLabel, "ЯКОМ'ом")
        XCTAssertEqual(remaining.occurrences.map(\.text), ["ЯКОМ'ом"])
        XCTAssertFalse(TranscriptTerms.preservesMixedEndings(in: remaining.occurrences))
        XCTAssertEqual(TranscriptTerms.replacement(for: remaining.occurrences[0], with: "ЕКОМ", in: remaining.occurrences),
                       "ЕКОМ'ом")

        let final = try XCTUnwrap(TranscriptTerms.replacing(remaining.occurrences, with: "екомом", in: edited))
        XCTAssertEqual(final[0].text, "Еком в рамках интеграции обсудили на встрече. Потом Еком снова упомянули и поработали с екомом.")
    }

    func testCandidatesReturnAllQualifyingTermsBeyondSixteen() {
        let terms = (1...20).map { String(format: "ACME%02d", $0) }
        let segments = terms.map { segment("Проверили \($0).") }
        let candidates = TranscriptTerms.candidates(in: segments, vocabulary: "")
        XCTAssertEqual(candidates.count, 20)
        XCTAssertEqual(Set(candidates.map(\.text)), Set(terms))

        var retained = candidates
        var addedVocabulary = ""
        for term in terms.prefix(16) {
            addedVocabulary = TranscriptTerms.adding(term, to: addedVocabulary)
            retained = TranscriptTerms.retainingCandidates(retained, afterAdding: term)
        }

        XCTAssertEqual(retained.count, 4)
        let refreshed = TranscriptTerms.candidates(in: segments, vocabulary: addedVocabulary)
        XCTAssertEqual(retained.map(\.id), refreshed.map(\.id))
    }

    func testCandidatesSkipKnownApostropheInflectedBrandsAndExpandedEnglishStopwords() {
        let segments = [
            segment("Мы работали с OpenRouter'ом и обсудили AcmeBot maybe today maybe today."),
            segment("Снова проверили OpenRouter'ом и ClickHouse'а before after before after.")
        ]
        let candidatesWithOpenRouter = TranscriptTerms.candidates(in: segments, vocabulary: "OpenRouter\nClickHouse")
        let texts = Set(candidatesWithOpenRouter.map(\.text))
        XCTAssertTrue(texts.contains("AcmeBot"))
        XCTAssertFalse(texts.contains("OpenRouter'ом"))
        XCTAssertFalse(texts.contains("ClickHouse'а"))
        XCTAssertFalse(texts.contains("maybe"))
        XCTAssertFalse(texts.contains("today"))
        XCTAssertFalse(texts.contains("before"))
        XCTAssertFalse(texts.contains("after"))

        // Adding OpenRouter later removes OpenRouter'ом from retained candidates immediately.
        let initialCandidates = TranscriptTerms.candidates(in: segments, vocabulary: "ClickHouse")
        XCTAssertTrue(initialCandidates.contains { $0.text == "OpenRouter'ом" })
        let afterAdd = TranscriptTerms.retainingCandidates(initialCandidates, afterAdding: "OpenRouter")
        XCTAssertFalse(afterAdd.contains { $0.text == "OpenRouter'ом" })
    }

    func testDictionarySuggestionIndexRankingAndBestMatch() {
        let vocab = [
            "E-COM", "HRBP", "RND", "RPS", "Jira", "OpenRouter",
            "Белтадзе", "Ёлка", "Геопэй", "Сбер",
            "MapKit Enterprise", "База знаний", "База звонков"
        ].joined(separator: "\n")
        let index = TranscriptTerms.DictionarySuggestionIndex(
            vocabulary: vocab,
            learnedHints: ["E-COM": ["Яковом"]]
        )

        // Prefix matches preserve exact original dictionary order.
        XCTAssertEqual(index.suggestions(for: "Баз"), ["База знаний", "База звонков"])
        XCTAssertEqual(index.suggestions(for: "MapKit"), ["MapKit Enterprise"])

        // Smart bestMatch covers learned hints, ё↔е, inflections, homoglyphs, phonetics, acronyms, and 1-edit typos.
        XCTAssertEqual(index.bestMatch(for: "Яковом"), "E-COM")
        XCTAssertEqual(index.bestMatch(for: "Елка"), "Ёлка")
        XCTAssertEqual(index.bestMatch(for: "Геопэем"), "Геопэй")
        XCTAssertEqual(index.bestMatch(for: "Сбером"), "Сбер")
        XCTAssertEqual(index.bestMatch(for: "рps"), "RPS")
        XCTAssertEqual(index.bestMatch(for: "Екома"), "E-COM")
        XCTAssertEqual(index.bestMatch(for: "Екомом"), "E-COM")
        XCTAssertEqual(index.bestMatch(for: "Яком"), "E-COM")
        XCTAssertEqual(index.bestMatch(for: "Якомовское"), "E-COM")
        XCTAssertEqual(index.bestMatch(for: "Джирой"), "Jira")
        XCTAssertEqual(index.bestMatch(for: "Опенроутером"), "OpenRouter")
        XCTAssertEqual(index.bestMatch(for: "HRPP"), "HRBP")
        XCTAssertEqual(index.bestMatch(for: "HRP"), "HRBP")
        XCTAssertEqual(index.bestMatch(for: "RD"), "RND")
        XCTAssertEqual(index.bestMatch(for: "Билтадзе"), "Белтадзе")

        // Negative controls: exact matches, loose prefix expansions, common Russian words, unrelated fragments, curated acronyms.
        XCTAssertNil(index.bestMatch(for: "E-COM"))
        XCTAssertNil(index.bestMatch(for: "Сбер"))
        XCTAssertNil(index.bestMatch(for: "MapKit"))
        XCTAssertNil(index.bestMatch(for: "База"))
        XCTAssertNil(index.bestMatch(for: "Лунограф"))
        XCTAssertNil(index.bestMatch(for: "аза з"))
        XCTAssertNil(index.bestMatch(for: "сбор"))
        XCTAssertNil(index.bestMatch(for: "HR"))
        XCTAssertTrue(index.suggestions(for: "аза з").isEmpty)
    }

    func testDictionarySuggestionIndexGuardsHomographAcronymsAndMatchesNumericAndSplitBrands() {
        let vocab = [
            "СТО", "ЛПР", "КЭДО", "DAU", "RND", "2ГИС", "2GIS", "DeepSeek", "DevOps", "Дептранс"
        ].joined(separator: "\n")
        let index = TranscriptTerms.DictionarySuggestionIndex(vocabulary: vocab)

        // Numeral homograph СТО and common/IT words must never produce false 1-edit quick-binds.
        XCTAssertNil(index.bestMatch(for: "СТОР"))
        XCTAssertNil(index.bestMatch(for: "СТОЛ"))
        // Uppercase English stopwords must never match Latin acronyms at 1 edit.
        XCTAssertNil(index.bestMatch(for: "AND"))

        // True Cyrillic acronym 1-edit, Latin acronym, numeric acronym (preferring same script),
        // and hyphenated Latin brand splits all resolve cleanly.
        XCTAssertEqual(index.bestMatch(for: "ЛПН"), "ЛПР")
        XCTAssertEqual(index.bestMatch(for: "КЭД"), "КЭДО")
        XCTAssertEqual(index.bestMatch(for: "DAO"), "DAU")
        XCTAssertEqual(index.bestMatch(for: "2DIS"), "2GIS")
        XCTAssertEqual(index.bestMatch(for: "2ДИС"), "2ГИС")
        XCTAssertEqual(index.bestMatch(for: "Deep-C"), "DeepSeek")
        XCTAssertEqual(index.bestMatch(for: "D-PC"), "DeepSeek")

        // When only Cyrillic 2ГИС is in dictionary, 2DIS resolves to 2ГИС.
        let cyrillicOnly = TranscriptTerms.DictionarySuggestionIndex(vocabulary: "2ГИС")
        XCTAssertEqual(cyrillicOnly.bestMatch(for: "2DIS"), "2ГИС")
    }

    func testDictionarySuggestionIndexPreventsDigitPhoneticCollisionsWhileKeepingNumericTerms() {
        let vocab = [
            "ЦИАН", "Дзен", "CTO", "CEO-1", "CEO-2", "Q1", "Q2", "Qwen",
            "Самокат", "Swift", "VPN", "CDN", "OpenAI", "Ozon", "Asana",
            "n8n", "Т1", "T2", "1С", "2ГИС", "B2B", "B2E", "C2C", "P2P",
            "3D", "2FA", "K8s", "GPT-4", "152-ФЗ", "ДЗО 1"
        ].joined(separator: "\n")
        let index = TranscriptTerms.DictionarySuggestionIndex(vocabulary: vocab)

        // Exact reported regression & Cyrillic + digit false collisions.
        let withoutDzo1 = TranscriptTerms.DictionarySuggestionIndex(vocabulary: "ЦИАН\nДзен")
        XCTAssertTrue(withoutDzo1.suggestions(for: "ДЗО 1").isEmpty)
        XCTAssertNil(withoutDzo1.bestMatch(for: "ДЗО 1"))
        XCTAssertNil(withoutDzo1.bestMatch(for: "ЦА 1"))
        XCTAssertNil(withoutDzo1.bestMatch(for: "ТЗ 1"))
        XCTAssertFalse(index.suggestions(for: "ДЗО 1").contains("ЦИАН"))
        XCTAssertFalse(index.suggestions(for: "ДЗО 1").contains("Дзен"))
        XCTAssertFalse(index.suggestions(for: "ЦА 1").contains("ЦИАН"))
        XCTAssertFalse(index.suggestions(for: "ТЗ 1").contains("ЦИАН"))

        // Catalog pairwise & suffix-digit false collisions.
        XCTAssertFalse(index.suggestions(for: "CEO-2").contains("CTO"))
        XCTAssertFalse(index.suggestions(for: "CTO").contains("CEO-2"))
        XCTAssertFalse(index.suggestions(for: "Q1").contains("Qwen"))
        XCTAssertFalse(index.suggestions(for: "Qwen").contains("Q1"))
        XCTAssertNil(index.bestMatch(for: "Самокат 2"))
        XCTAssertNil(index.bestMatch(for: "Swift 2"))
        XCTAssertNil(index.bestMatch(for: "VP 1"))
        XCTAssertNil(index.bestMatch(for: "IP 1"))
        XCTAssertNil(index.bestMatch(for: "iOS 1"))
        XCTAssertNil(index.bestMatch(for: ".NET 1"))
        XCTAssertNil(index.bestMatch(for: "2ГИС-1"))
        XCTAssertNil(index.bestMatch(for: "B2B 1"))

        // Reverse direction: digit-bearing dictionary entries must not catch unrelated non-digit words.
        XCTAssertNil(index.bestMatch(for: "Тон"))
        XCTAssertNil(index.bestMatch(for: "Тан"))
        XCTAssertFalse(index.suggestions(for: "Сити").contains("CEO-2"))
        XCTAssertNil(index.bestMatch(for: "Тофу"))
        XCTAssertNil(index.bestMatch(for: "Бит"))
        XCTAssertNil(index.bestMatch(for: "Бета"))

        // Real numeric dictionary terms keep matching across Tier 2, Tier 3, curated aliases, and Tier 4.
        for query in ["двагис", "двагисом", "тугис", "тугисом", "твагис", "твагисом", "2 гис", "2 гиз", "2ДИС", "2DIS", "2ГИС'ом"] {
            XCTAssertEqual(index.bestMatch(for: query), "2ГИС", query)
        }
        for query in ["битуби", "бетуби", "би 2 би", "би два би"] {
            XCTAssertEqual(index.bestMatch(for: query), "B2B", query)
        }
        XCTAssertEqual(index.bestMatch(for: "ситуси"), "C2C")
        XCTAssertEqual(index.bestMatch(for: "си 2 си"), "C2C")
        XCTAssertEqual(index.bestMatch(for: "питупи"), "P2P")
        XCTAssertEqual(index.bestMatch(for: "пи 2 пи"), "P2P")
        for query in ["один эс", "одинэс"] {
            XCTAssertEqual(index.bestMatch(for: query), "1С", query)
        }
        XCTAssertEqual(index.bestMatch(for: "тэ один"), "Т1")
        XCTAssertEqual(index.bestMatch(for: "тэ 1"), "Т1")
        XCTAssertEqual(index.bestMatch(for: "тэ два"), "T2")
        XCTAssertEqual(index.bestMatch(for: "цео минус два"), "CEO-2")
        XCTAssertEqual(index.bestMatch(for: "кью один"), "Q1")
        XCTAssertEqual(index.bestMatch(for: "кью 1"), "Q1")
        XCTAssertEqual(index.bestMatch(for: "кьюту"), "Q2")
        XCTAssertEqual(index.bestMatch(for: "джипити четыре"), "GPT-4")
        XCTAssertEqual(index.bestMatch(for: "джипити фор"), "GPT-4")
        XCTAssertEqual(index.bestMatch(for: "триди"), "3D")
        XCTAssertEqual(index.bestMatch(for: "3 дэ"), "3D")
        XCTAssertEqual(index.bestMatch(for: "туэфэй"), "2FA")
        XCTAssertEqual(index.bestMatch(for: "кейэйтэс"), "K8s")
        XCTAssertEqual(index.bestMatch(for: "эн восемь эн"), "n8n")
        XCTAssertEqual(index.bestMatch(for: "сто пятьдесят два эф зэ"), "152-ФЗ")
        XCTAssertEqual(index.bestMatch(for: "дзо один"), "ДЗО 1")
    }

    private func segment(_ text: String) -> TranscriptSegment {
        var segment = TranscriptSegment(start: 2, end: 4, speaker: "Участник", text: text)
        segment.audioFile = "recording.wav"
        segment.embedding = [0.5]
        return segment
    }
}
